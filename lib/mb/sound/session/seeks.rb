module MB
  module Sound
    class Session
      # Timeline jumps through the change queue (maintainer, 2026-10-11:
      # seek takes launch points, returns a journal entry, is undoable, and
      # replays exactly from takes).  A seek is a :seek change; it lands on
      # the exact frame of its time: Session#process_buffer renders the
      # frames before it, applies it, and renders the rest from the new
      # position, so any buffer size jumps on the same frame.
      #
      # Targets: a bar number (counting from 1, through the meter map), a
      # section or label of the song form playing (the form plays on from
      # there, see Form::Playback#seek_now), or another marker.  Positions
      # are resolved when the seek lands; a position inside a playing form
      # plays the form on from the pass an uninterrupted run plays there
      # (Form::Playback#seek_position).
      #
      # Undo puts the timeline back where it was when the seek landed (and
      # the form back in the pass it was playing), through a :restore
      # change of subject :timeline, which also lands on its exact frame.
      module Seeks
        # The timeline before a seek (for undo): the position +pos+ and the
        # song form's state (+form+, see Form::Playback#seek_snapshot; nil
        # without a form).
        TimelineState = Struct.new(:pos, :form, keyword_init: true)

        # Undo subject of seeks and timeline restores (a TimelineState).
        TimelineSubject = Data.define
        Undo.subject TimelineSubject, snapshot: :timeline_snapshot, restore: :restore_timeline_change, symbol: :timeline
        Undo.claim :seek_undo_subject, order: 30

        # How many timeline changes (seeks and their undos) have landed: the
        # number of the current pass over the timeline, for take replays
        # (see Scheduler::Entry and Take::Replay).
        def epoch
          @epoch ||= 0
        end

        # Moves the timeline to +target+ (see the module comment) at the
        # launch point +at+ (now by default), or at +start_time+ (whole
        # notes) when +at+ gives none.  Returns the Change.
        def seek(target, at: nil, start_time: nil)
          target = LengthTarget.new(target) if target.is_a?(Sequence::Duration) || target.is_a?(MB::Sound::Length)
          check_seek_target(target)
          point = at || LaunchPoint::NONE
          time = start_time && !point.given? ? start_time.to_r : launch_time(point, [], default: :now)
          prepare_form_seek(target)
          change(:seek, target, time, data: { to: target }) { |_t| apply_seek(target) }
        end

        # Leaves out what would have ended by the position just sought, when
        # the next buffer runs what was scheduled before it (offline sessions:
        # RenderWindow.seek; a song played from there: ScriptRunner#seek_live).
        def skip_over_parts
          @drop_over = @transport.bpm # (the tempo everything before it starts with)
          self
        end

        private

        # True for changes that move the timeline (they land on exact frames
        # at the start of a span of a buffer; see #process_buffer).
        # True for a graph swap that carries running state (Carry): the
        # buffer splits on its frame, so the old graph's state is taken
        # exactly there, at any buffer size.
        def carry_change?(c)
          c.split
        end

        # Changes whose landing reads which players are playing, fading
        # out, or stopped (a swap's target, a resume's stopped player, the
        # stopped players a forget discards, whether a stop finds a player
        # already fading out; see #state_change?).
        STATE_KINDS = %i[swap resume forget stop].freeze

        # True for a change whose action depends on the players' state
        # where it lands (STATE_KINDS): the buffer splits on its frame, so
        # what played before it (a fade-out ending, a cut stop) has retired
        # there at any buffer size.  Changes land at the start of their
        # span, so without the split a swap landing inside a buffer saw
        # the players as they were at the buffer's start: a fade ending at
        # the swap's frame had retired its player to the stopped list at
        # 800-frame buffers (the fade ended with a buffer) but not at 367
        # (fix-808-fuzz, SessionFuzz seed 28 of tempo-2: a tr808 track
        # stopped with a fade, relaunched by its scene and swapped to
        # `.ratchet(2)` in the same bar played the ratchet at 367 frames,
        # since the swap fell through to the queued launch, and the plain
        # kit at 800, where it swapped the stopped player).
        #
        # A stop splits too (fix-fuzz-788022, batch 39's soak seed 788022):
        # landing at its span's start, a stop for a later frame of the span
        # moved the stop time of a player already fading out (one a
        # replacement's crossfade was handing over from) back to that
        # fade's start, so a cut ended the fade at the span's first frame,
        # up to a buffer before the stop, at 367 frames, and on the stop's
        # frame at 800, where the stop began a buffer.
        def state_change?(c)
          STATE_KINDS.include?(c.kind)
        end

        def timeline_change?(c)
          c.kind == :seek || c.kind == :tempo || c.kind == :tempo_base || c.kind == :pause || c.kind == :play_on || (c.kind == :restore && (c.subject == :timeline || c.subject == :tempo))
        end

        # The undo subject of a seek (see Undo#snapshot_subject).
        def seek_undo_subject(c)
          c.kind == :seek ? TimelineSubject.new : nil
        end

        # A seek target given as a length (`12.bars`, `32.seconds`), which
        # journal entries print as written.
        LengthTarget = Data.define(:length) do
          include MB::Sound::OneLinePrint # (pp prints the inspect below: Pry results in one line)
          def inspect = Seeks.seek_text(length)
          def to_s = inspect
        end

        # How a seek target prints in a journal label (`bar(11, beat: 2)`,
        # `12.bars`).
        def self.seek_text(target)
          case target
          when LengthTarget then seek_text(target.length)
          when LaunchPoint::Bar then target.beat == 1 ? "bar(#{target.bar})" : "bar(#{target.bar}, beat: #{target.beat})"
          when Sequence::Duration then (Form.ruby_value(target) rescue target.inspect)
          when MB::Sound::Length::Seconds, MB::Sound::Length::Samples
            v = target.fixed? ? target.to_f : nil
            v = v.to_i if v.is_a?(Float) && v == v.to_i
            v.is_a?(Numeric) ? "#{v}.#{target.is_a?(MB::Sound::Length::Seconds) ? 'seconds' : 'samples'}" : target.inspect
          else target.inspect
          end
        end

        # The timeline position (whole notes) of a seek +target+ that isn't
        # a name, through ArgTypes.classify: a bar number (:number, a
        # :ratio) counting from 1 or a LaunchPoint::Bar (`bar(12, beat:
        # 2)`), or a length from the start of the timeline (:duration;
        # :seconds and :samples at the current tempo): `12.bars` is the
        # start of bar 13, as a counter starting at 0 reads.  Raises for
        # anything else, listing the spellings.
        def seek_position(target)
          target = target.length if target.is_a?(LengthTarget)
          case target
          when LaunchPoint::Bar
            return target.whole_notes(@transport)
          end

          case ArgTypes.classify(target)
          when :number, :ratio
            return @transport.bar_position(target) if target >= 1
            # (ux-friction-1: the maintainer's `seek 0` for the start)
            raise ArgumentError, "seek #{target.inspect}: bars count from 1, so the start is seek 1 (or seek 0.bars, a length from the start)" if target >= 0
          when :duration, :seconds, :samples
            pos = target.to_whole_notes(sample_rate: output_open? ? sample_rate : 48000, transport: @transport).to_r
            return pos if pos >= 0
          end
          raise ArgumentError, "seek takes a bar (17, 2.5, seek 11, 2, bar(12, beat: 3)), a length from the start (12.bars = bar 13, 43.n16, 32.seconds), or a section, label, or marker name (got #{ArgTypes.describe_value(target)})"
        end

        # Raises unless +target+ can be sought now (it is resolved again when
        # the seek lands).  +form+ checks section and label names against a
        # Form about to play instead of the one playing (see
        # Arrangement#before_form).
        def check_seek_target(target, form: nil)
          if target.is_a?(Symbol)
            pb = arrangement.playback
            playing = form || (pb.form if pb && !pb.ended?)
            return if playing && (playing.sections.key?(target) || playing.labels.key?(target))
            return if markers[target]

            form ||= pb&.form
            sections = form ? form.sections.keys + form.labels.keys : []
            names = (sections + markers.to_h.keys).uniq
            known = []
            known << "sections and labels: #{sections.uniq.map(&:inspect).join(', ')}" unless sections.empty?
            known << "markers: #{markers.to_h.keys.map(&:inspect).join(', ')}" unless markers.to_h.empty?
            known << 'none yet' if known.empty?
            raise ArgumentError, "No section, label, or marker #{target.inspect} (#{known.join('; ')})#{Form.suggest(target, names)}"
          end

          seek_position(target)
          nil
        end

        # Stops the players that would have ended before timeline position
        # +from+ (RenderWindow::Ends), started late by a seek to it: the
        # schedule's blocks from before it all run there, each starting its
        # part from the beginning (carols-fixes-1: a render from bar 9 played
        # every earlier part at once).  Once, for #skip_over_parts.
        def drop_over_parts(from)
          seconds = @transport.bpm == @drop_over && @transport.tempo_map.static?
          @drop_over = nil
          over = @mutex.synchronize { @players.values }.select { |p|
            !p.heard? && p.start < from && p.input.respond_to?(:nodes) &&
              RenderWindow::Ends.new(@transport, seconds: seconds).over_by?(p.input.nodes, p.start, from)
          }
          over.each { |p| retire(p) }
        end

        # Works out a playing form's passes up to a position target here
        # (the console's thread), so the seek's landing on the render thread
        # finds them (Form::Playback#prepare_seek).
        def prepare_form_seek(target)
          pb = arrangement.playback
          return unless pb && pb.started? && !pb.ended?
          return pb.prepare_seek(target) if target.is_a?(Symbol) && (pb.form.sections.key?(target) || pb.form.labels.key?(target))
          pos = target.is_a?(Symbol) ? markers.position(target) : seek_position(target)
          pb.prepare_seek(pos) if pos
        rescue ArgumentError
          nil # (checked again when the seek lands)
        end

        # Moves the timeline to +target+ (the action of a :seek change).
        # Changes the form makes while restarting there belong to the seek,
        # not to the console command that issued it (so undo restores the
        # timeline, not each track).
        def apply_seek(target)
          @epoch = epoch + 1
          without_command_or_line {
            pb = arrangement.playback
            # (a seek landing late, its form's lock busy, lands that far past
            # its target: #land_form_change)
            late = @seek_late
            if target.is_a?(Symbol) && pb && !pb.ended? && (pb.form.sections.key?(target) || pb.form.labels.key?(target))
              pb.seek_now(target, late: late)
            else
              pos = target.is_a?(Symbol) ? markers.position(target) : seek_position(target)
              raise ArgumentError, "No marker #{target.inspect}" if pos.nil?
              pos += late if late
              if pb && pb.started? && !pb.ended? && pos >= pb.start_time
                # The form plays on from the pass playing there in an
                # uninterrupted run (G4; Form::Playback#seek_position)
                pb.seek_position(pos)
              else
                @transport.seek(pos)
              end
            end
          }
        end

        # Snapshots the timeline for undo (see TimelineState).
        def timeline_snapshot(_subject)
          TimelineState.new(pos: @transport.position, form: arrangement.playback&.seek_snapshot)
        end

        # Seeks back to before +original+ at +time+.
        def restore_timeline_change(_subject, original, time)
          change(:restore, :timeline, time, data: {}, undoes: original.seq) { |_t| restore_timeline(original.before) }
        end

        # Puts the timeline (and the form) back to +state+ (a TimelineState).
        def restore_timeline(state)
          raise 'Nothing to restore for the timeline' unless state.is_a?(TimelineState)
          @epoch = epoch + 1
          without_command_or_line {
            @transport.seek(@seek_late ? state.pos + @seek_late : state.pos)
            pb = arrangement.playback
            pb.restore_seek(state.form) if state.form && pb && !pb.ended?
          }
        end

        # #without_command, and outside the take line being typed (a seek
        # that lands right away restarts the form inside the line: the
        # scene launches it makes belong to the seek, in the next epoch,
        # and a replay makes them again when the seek lands, so the line
        # mustn't count them as its own landings, which would make the
        # replay run it early).
        # While a take replays the same holds for the replayed line: its
        # recorded landings and issue time aren't the form's.
        def without_command_or_line(&block)
          Session.with_context_fields(take_line: nil, forced: nil, now: nil) { without_command(&block) }
        end

        # Runs the block in a throwaway undo group: changes made inside it
        # (and commands nested in it, like a scene launch) are not undo
        # steps of their own or part of the console command around it.
        def without_command(&block)
          Session.with_context_fields(command: Undo::CommandGroup.new(self), &block)
        end

        # Commits timeline changes due at the current position (at the start
        # of a span; see #process_buffer), with the changes due before them
        # in queue order (so a change for the same time issued earlier lands
        # first, as in #commit_due).
        #
        # A seek or its undo reads and moves the playing form, so it takes
        # the form's lock, without waiting (Form::Playback::Lock: the
        # scheduler may hold it while it waits for the render lock); once
        # per span.  If the lock is busy (a section's scene launching), the
        # seek and what is queued after it wait for a later span, and the
        # seek lands late, that far past its target (#land_form_change).
        def commit_due_seeks
          while @changes.any? { |x| timeline_change?(x) && x.time <= @transport.position }
            while (c = @changes.first) && c.time <= @transport.position
              return if !@tp_paused && line_first?(c)
              pb = nil
              if form_change?(c)
                return if @seek_tried_frame == @frame # (one try per span)
                pb = hold_form(c)
                if pb == false
                  @seek_tried_frame = @frame
                  return
                end
              end
              @changes.shift
              land_form_change(c, pb)
              break if timeline_change?(c) # what is due now depends on the new position
            end
          end
        end

        # True for a change that reads and moves the playing form: a seek
        # or its undo (see #commit_due_seeks).
        def form_change?(c)
          c.kind == :seek || (c.kind == :restore && c.subject == :timeline)
        end

        # Takes the playing form's lock for change +c+ (see #form_change?)
        # without waiting.  Returns the Form::Playback (release it after),
        # nil if no form plays, or false if its lock is busy: the first
        # time, the change is remembered as deferred (where it was due, for
        # #land_form_change).  Allocates nothing.
        def hold_form(c)
          pb = try_form
          return pb unless pb == false

          unless @seek_deferred_seq == c.seq
            @seek_deferred_seq = c.seq
            @seek_deferred_pos = @transport.position
            @seek_deferred_frame = @frame
          end
          false
        end

        # Takes the playing form's lock if it is free: the Form::Playback, nil
        # if no form plays, or false.
        def try_form
          pb = @arrangement&.playback or return nil
          pb.try_hold && pb
        end

        # Lands due change +c+ now (at the span's start), with the form held
        # (+pb+, from #hold_form, released after).  A change deferred by a
        # busy form lands that much later: a seek's target moves as far
        # past (+@seek_late+, read by #apply_seek and #restore_timeline), so
        # the song is where an on-time landing would have put it, and the
        # render thread queues a :late_seek journal note with the frames.
        def land_form_change(c, pb)
          pos = @transport.position
          late = nil
          if @seek_deferred_seq == c.seq
            late = pos - @seek_deferred_pos
            frames = @frame - @seek_deferred_frame
            @seek_deferred_seq = nil
            @seek_late = late if late > 0
          end
          commit_change(c, land_pos: pos, land_frame: @frame, commits: stamp(pos, frame: @frame), immediate: false)
          if late
            @journal.note_entry(kind: :late_seek, subject: c.subject, lands: c.lands, data: { frames: frames, seq: c.seq, kind: c.kind })
          end
        ensure
          @seek_late = nil
          pb&.release_hold
        end

        # The number of frames (1 to +count+ - 1) before the next timeline
        # change inside the next +count+ frames, or nil if none lands there.
        # A carrying swap splits where its graph starts, on the floor sample
        # of its time as launches land (carry-1: with the ceiling, a swap
        # between samples landed inside the first piece, so the state was
        # copied up to a buffer before the old graph stopped; SessionFuzz's
        # :carry relation found it at 137.5 BPM).  Changes reading the
        # players' state (#state_change?: swaps, resumes, forgets, stops) split on
        # the floor sample too, so they land after the players that ended
        # before them retired (fix-808-fuzz).
        #
        # Every such change in the span counts, not only the first: a
        # carrying swap split off on the floor sample before its time is
        # due at the start of the next span (0 frames before it), and a
        # seek at the same time still needs its own split on the ceiling
        # sample (fix-batch-1101, SessionFuzz seed 768014: an fx swap and a
        # seek on bar 3 left the seek to the next buffer's start, a buffer
        # size's worth of frames late).
        def frames_before_seek(count, per_sample)
          from = @transport.position
          to = nil
          best = nil
          i = 0
          while (c = @changes[i])
            i += 1
            next unless (timeline_change?(c) || carry_change?(c) || state_change?(c) || gain_change?(c)) && c.time > from

            to ||= Sequence::Transport.position_at(from, count, per_sample)
            break unless c.time < to # (the queue is in time order)

            k = (c.time - from) / per_sample
            k = timeline_change?(c) ? k.ceil : k.floor
            best = k if k > 0 && k < count && (best.nil? || k < best)
          end
          best
        end
      end
    end
  end
end
