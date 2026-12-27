module MB
  module Sound
    class Session
      # Lines that look at what plays, given a bar to come: `resume :kick, at:
      # bar(21)`, `outro at: bar(33)`, `swap :drums, b => a,
      # at: bar(9)`, `untrack :clap, at: bar(9)`.  They decide when they land,
      # not when they're typed (his answer, 2026-12-26): when they were typed,
      # the kick still played, a part added later wasn't there to fade, and
      # `b` still waited for its bar.  (`undo` and `redo!` take no bar.)
      #
      # Such a line isn't a change yet, nor an undo step: what it does isn't
      # known.  So the Session keeps it in a list of its own (#later_lines), beside
      # the change queue, until its time.  There the render thread splits the
      # buffer on its frame, lands what was typed before it for that time, and
      # runs it (#land_later_lines); what it does lands on that frame, as one undo
      # step.  Live, in a render, and in a take's replay the same: a take keeps
      # the line, not what it did.
      #
      # While it waits:
      # - `changes`, the queue pane, and `cancel queued:` show and take it with
      #   what waits in the queue (Changes#queued, #cancel_changes);
      # - a plain `undo` takes it back if it was typed last, and `redo!` lets it
      #   wait again (Undo#shift_steps); neither waiting nor landing clears the
      #   redo list;
      # - an `outro` typed at the console cancels it with all else that waits
      #   (Cancels);
      # - the clock runs for a line that may start something (KEEP_TIME), as for
      #   a queued start; not for one that only ends things.
      #
      # The render thread never waits for a lock here: a line that ends the
      # playing form takes its lock if it is free (Seeks#try_form), else tries
      # again a span later, and the journal says how late it was (:late_line).
      # Nor does it build a graph: see LineBuilds.
      module LaterLines
        # A line that waits: the command (+word+, +subject+) as the queue shows
        # it, its +time+ (whole notes), its +label+, and the Proc that +run+s it
        # there.  +seq+ is its place among all changes, in the order typed, and
        # +lands+ the Stamp of its time.  +needs+, +built+, +building+, and
        # +looked+ are LineBuilds'.
        Line = Struct.new(:seq, :word, :subject, :time, :label, :run, :lands, :due_frame, :needs, :built, :building, :looked, :session, keyword_init: true) do
          # (Cancels)
          def take_out = session.with_render_lock { session.send(:drop_lines, [self]).any? }
          def put_back = session.with_render_lock { session.send(:wait_again, self) }

          # True if it may start something, so the timeline moves on to it.
          def keeps_time? = KEEP_TIME.include?(word)

          # True if it ends the playing form.
          def form? = ENDS.include?(word)
        end

        # Raised at the end of a render some of whose lines failed at their bar.
        class Failed < RuntimeError; end

        # Words that may start something where nothing plays.
        KEEP_TIME = %i[resume fadein].freeze

        # Words that end the playing form (Form::Playback).
        ENDS = %i[outro stop].freeze

        # A line this late (ms) says so on the console; the journal has the others.
        LATE_MS = 20

        # The lines that wait, soonest first; those of one time in the order
        # typed.
        def later_lines = @render_lock.synchronize { @later_lines.dup }

        # Has +run+ (a Proc running the command without its launch point) wait
        # for +time+ (whole notes), as +label+.  +word+ and +subject+ are what
        # the queue shows and `cancel queued:` takes.  Returns its journal
        # entry; or nil, and nothing waits, for one that looks now: for +time+
        # nil or reached, or in a take from before lines waited
        # (Session#old_points).  +needs+ gives what it builds (LineBuilds).
        def later(word, subject, time, label: "#{word} #{subject.inspect}", needs: nil, &run)
          return nil if time.nil? || old_points || time <= now

          l = @render_lock.synchronize { wait_line(word, subject, time.to_r, label, run, needs) }
          if @realtime && l.keeps_time?
            output
            start_thread
          end
          @journal[l.seq]
        end

        # The lines that went wrong at their bar, with their errors: a render
        # ends with them (PlaybackMethods#render).
        attr_reader :failed_lines

        # True while a line that waited runs, on this thread.
        def landing_line? = !@landing_line.nil? && @render_lock.mon_owned?

        private

        def init_lines
          @later_lines = []
          @landing_line = nil
          @failed_lines = []
          @line_tried_frame = nil # (one try per span for a busy form)
        end

        # Puts a line into the list.  (@render_lock held)
        def wait_line(word, subject, time, label, run, needs)
          raise IOError, 'Session is closed' if @closed

          l = Line.new(seq: @journal.next_seq, word: word, subject: subject, time: time, label: label, run: run, lands: stamp(time), needs: needs, session: self)
          context = Session.context
          @journal.add(Journal::Entry.new(
            seq: l.seq, kind: :line, subject: subject, issued: Stamp.at(now_unlocked(@transport.position), @transport, frame: @frame), commits: nil,
            lands: l.lands, status: :queued, source: context ? context.source_for(self) : :console, line: Take.current_line_id,
            data: { word: word, line: label }.freeze, undoes: nil
          ))
          insert_line(l)
        end

        def insert_line(l)
          @later_lines.insert(@later_lines.index { |x| x.time > l.time || (x.time == l.time && x.seq > l.seq) } || @later_lines.length, l)
          l
        end

        # The canceled line +l+ waits again.  False if its time has passed.
        # (@render_lock held)
        def wait_again(l)
          return false if l.time < now
          (e = @journal[l.seq]) && @journal.add(e.with(status: :queued))
          insert_line(l)
          true
        end

        # Takes +list+ out before it lands.  Returns the lines that waited.
        # (@render_lock held)
        def drop_lines(list)
          gone, @later_lines = @later_lines.partition { |l| list.any? { |x| x.equal?(l) } }
          gone.each { |l| (e = @journal[l.seq]) && @journal.add(e.with(status: :cancelled)) }
        end

        # True if a line that waits for a time of change +c+ or before was typed
        # before it: +c+ lands after it.  (@render_lock held)
        def line_first?(c)
          (l = @later_lines.first) && (l.time < c.time || (l.time == c.time && l.seq < c.order))
        end

        # The frames (0 to +count+ - 1) before the next line inside the next
        # +count+ frames, or nil.
        def frames_before_line(count, per_sample)
          l = @later_lines.first or return nil
          return nil if @tp_paused
          k = Sequence::Transport.frame_at(l.time, @transport.position, per_sample)
          k < count ? MB::M.max(k, 0) : nil
        end

        # Runs the lines due on the next frame, each after what was typed before
        # it for that time.  Returns true if something landed (the caller looks
        # at the timeline again).  Called with the render lock held, at the
        # start of a span.
        def land_later_lines(per_sample)
          return false if @later_lines.empty? || @tp_paused || @line_tried_frame == @frame
          any = false
          while (l = @later_lines.first) && l.time < @transport.position + per_sample
            l.due_frame ||= @frame
            pb = l.form? ? try_form : nil
            if pb == false
              @line_tried_frame = @frame
              return any
            end
            begin
              # (a section that begins at its bar never plays)
              pb.end_at(l.time, ahead: true) if pb && !pb.ended?
              case land_before(l)
              when :moved then return true
              when :wait then return any
              end
              unless built_ahead?(l)
                @line_tried_frame = @frame
                return any
              end
              land_line(l)
            ensure
              pb&.release_hold
            end
            any = true
          end
          any
        end

        # Lands the queued changes that come before line +l+.  Returns :moved if
        # one moved the timeline, :wait if one has to wait, else nil.
        def land_before(l)
          pos = @transport.position
          i = 0
          while (c = @changes[i]) && c.time <= l.time
            if held?(c) || (c.time == l.time && c.order > l.seq)
              i += 1
              next
            end
            moves = timeline_change?(c)
            return :wait if moves && c.time > pos # (it splits the buffer on the next frame: Seeks#frames_before_seek)
            pb = form_change?(c) ? hold_form(c) : nil
            return :wait if pb == false

            @changes.delete_at(i)
            followed = i > 0 && lead_followers(c)
            if moves
              without_command { land_form_change(c, pb) }
              return :moved
            end
            commit_change(c, land_pos: MB::M.max(c.time, pos), land_frame: @frame, commits: stamp(pos, frame: @frame), immediate: false)
            i = 0 if followed
          end
          nil
        end

        # Runs line +l+ on this frame.  One that raises is told once, and is
        # gone; the sound goes on.
        def land_line(l)
          @later_lines.shift
          pos = @transport.position
          here = stamp(pos, frame: @frame)
          lands = stamp(MB::M.max(l.time, pos), frame: @frame)
          @landing_line = l
          error = nil
          begin
            Session.with_context_fields(session: self, time: l.time, source: :schedule, batch: nil, command: nil, take_line: nil, forced: nil, now: nil) {
              Internal.strictly { command(l.label) { l.run.call } }
            }
          rescue StandardError, ScriptError => e
            error = e.message.to_s
            @failed_lines << "#{l.label}, at #{lands}: #{error}"
            warn @failed_lines.last
          end
          @change_landed_frame = @frame if @frame > @change_landed_frame
          @journal.note_landed(l.seq, commits: here, lands: lands, error: error)
          note_late_line(l, lands) if @frame > l.due_frame
        ensure
          @landing_line = nil
        end

        def note_late_line(l, lands)
          late = @frame - l.due_frame
          @journal.note_entry(kind: :late_line, subject: l.subject, lands: lands, data: { frames: late, seq: l.seq, line: l.label })
          ms = 1000.0 * late / output.sample_rate
          warn "#{l.label} landed #{ms.round} ms late (what it needs wasn't ready at its bar)" if ms >= LATE_MS
        end
      end
    end
  end
end
