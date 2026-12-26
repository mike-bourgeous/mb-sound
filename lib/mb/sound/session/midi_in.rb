require_relative 'midi_input'
require_relative 'hands'
require_relative 'live_clip'

module MB
  module Sound
    class Session
      # MIDI input on a Session (see MidiInput and design/notes/arrangement.md,
      # Recording): one MidiInput per input name (nil for the default live
      # input), read once per span before changes land and graphs render, and
      # the Session's MIDI log, which takes save so replays play the same
      # MIDI on the same frames.
      module MidiIn
        # Undo subject of a wire input's changes (:wire, :unwire, and their
        # restores; subject the input's name, :"lead/wire"): the stream
        # wired into it.
        WireSubject = Data.define(:name)
        Undo.subject WireSubject, snapshot: :wire_undo_snapshot, restore: :restore_wire_change
        Undo.claim :wire_undo_subject, order: 50

        # The MidiInput named +name+ (nil for the default), created when
        # first needed (without an input: see MidiInput#input=, or the
        # console's MidiMethods#midi, which attaches live input).
        def midi_in(name = nil)
          @midi_lock.synchronize {
            @midi_inputs[name] || begin
              m = @midi_inputs[name] = MidiInput.new(self, name)
              m.replay([], base_epoch: @replay_epoch || 0) if @replay_mode
              # Wire inputs read after the others: their streams may read
              # the others' taps (`wire :lead, midi.arp(:up)`); the default
              # input reads after the named ones, since a stream merged
              # into it may read their taps (`wire midi("x").arp(:up)`,
              # Session::DeviceWires)
              plain, wires = @midi_inputs.values.partition { |i| !i.wire_input? }
              named, default = plain.partition { |i| !i.name.nil? }
              @midi_pump = (named + default + wires).freeze
              m
            end
          }
        end

        # Wires +stream+ (a MIDI::Stream or anything MIDI::Stream.for takes:
        # a transform chain, a Notes, a clip's stream, a MIDI file; nil to
        # unwire) into the wire input named +name+ (see
        # Session::Name.wire) at timeline position +time+ (nil or a past
        # time for now), as a :wire change (an :unwire one for nil): the
        # stream's events play into the input from the exact frame where
        # the change lands, at any buffer size, and what reads the input
        # (a track's monitor, `rec`, `capture`, the MIDI log takes keep)
        # hears it as live input.  Undoable (WireSubject).  Returns the
        # Change.
        def wire_midi(name, stream, time, data: {})
          raise ArgumentError, "#{name.inspect} isn't a wire input name (Session::Name.wire(:lead))" unless Name.wired(name)
          hub = midi_in(name)
          stream = MIDI::Stream.for(stream) if stream
          change(stream ? :wire : :unwire, name, time, data: data) { |t| hub.wire_to(stream, pos: t) }
        end

        # Watches for the first note from anywhere but player +name+ (a
        # phrase `design` plays on a track with no clip:
        # UI::Design::Phrase): a key on any MIDI input from timeline
        # position +from+ on, or another player's start (monitors aside).
        # The phrase then stops there and rings out, outside any undo step,
        # and +stopped+ is called with the player's name.  Nil watches none.
        def watch_phrase(name, from: now, &stopped)
          @phrase_watch = name && [name, from.to_r, epoch, stopped].freeze
        end

        # Stops the watched phrase now (`design` moved on to another track).
        def drop_phrase
          name = phrase_watched or return
          @phrase_watch = nil
          Session.with_context_fields(command: nil) { silence_phrase(name, nil) }
        end

        # The player #watch_phrase watches for, or nil.
        def phrase_watched = @phrase_watch&.first

        # The MidiInputs (a Hash from name to MidiInput).
        def midi_inputs
          @midi_lock.synchronize { @midi_inputs.dup }
        end

        # The notes held now on every MIDI input (frozen UI::HeldNotes; see
        # MidiInput#held_notes), for the terminal UI's keyboard pane.
        def held_notes
          inputs = @midi_lock.synchronize { @midi_inputs.values }
          return [].freeze if inputs.empty?
          return inputs[0].held_notes if inputs.length == 1
          inputs.flat_map(&:held_notes).freeze
        end

        # Every MIDI event the Session's inputs read, oldest first: [input
        # name, epoch, pos, bytes] (see Take).
        def midi_log(from = 0)
          @midi_lock.synchronize { @midi_log[from..] || [] }
        end

        # Where each #midi_log row came from, from row +from+ on (one per
        # row, for the terminal UI's MIDI monitor; not saved in takes):
        # :input (the input's live source), :keyboard (the terminal UI's
        # keyboard), :wire (a stream wired into it), :take (a replay), or
        # another label MidiInput#add_source was given.
        def midi_log_sources(from = 0)
          @midi_lock.synchronize { @midi_log_sources[from..] || [] }
        end

        # The Session frame each #midi_log row landed on, from row +from+
        # on (one per row, like #midi_log_sources: for the terminal UI's
        # MIDI monitor, which shows seconds while the timeline stands; not
        # saved in takes).
        def midi_log_frames(from = 0)
          @midi_lock.synchronize { @midi_log_frames[from..] || [] }
        end

        # The last value of every MIDI controller and the last velocity of
        # every note on any of this Session's MIDI inputs (a MIDI::Chart,
        # written by the render thread, read without a lock; the terminal
        # UI's :midi_ccs and :midi_notes panes).
        def midi_chart
          @midi_chart
        end

        # Timing messages (clock, active sensing, MIDI time code) each MIDI
        # input dropped as they arrived, so far: { input name => count }
        # (nil the default input's name; MIDI::Input#timing_dropped,
        # midi-clock-flood-1), inputs that count none left out.  For the
        # terminal UI's MIDI monitor (its r key); reads counters only.
        def midi_timing_dropped
          inputs = @midi_lock.synchronize { @midi_inputs.dup }
          out = {}
          inputs.each do |name, m|
            src = m.input.respond_to?(:source) ? m.input.source : nil
            n = src.respond_to?(:timing_dropped) ? src.timing_dropped.to_i : 0
            out[name] = n if n > 0
          end
          out
        end

        # The number of events in #midi_log so far.
        def midi_log_length
          @midi_lock.synchronize { @midi_log.length }
        end

        # Puts this (fresh) Session in replay mode: every MidiInput, now or
        # later, plays recorded events (see Take::Replay) instead of
        # reading live input; +epoch+ is the epoch the replay starts in.
        def replay_midi!(epoch = 0)
          @replay_mode = true
          @replay_epoch = epoch
          midi_inputs.each_value { |m| m.replay([], base_epoch: epoch) unless m.replaying? }
        end

        # True in replay mode (#replay_midi!).
        def midi_replaying? = @replay_mode

        # Ends replay mode (see #replay_midi!): inputs read live input again
        # once it is attached (e.g. by the console's MidiMethods#midi).
        def end_replay_midi!
          @replay_mode = false
          midi_inputs.each_value(&:end_replay)
        end

        # The names of knobs listening to +input+ that follow controller
        # +cc+ (for :cc journal entries).
        def knobs_on_cc(input, cc)
          @controls.targets_on(input, cc)
        end

        private

        def init_midi_in
          @midi_lock = Mutex.new
          @midi_inputs = {}
          @midi_pump = [].freeze # (#midi_inputs in the order #pump_midi reads them)
          @phrase_watch = nil # (#watch_phrase)
          @midi_log = []
          @midi_log_sources = [] # (#midi_log_sources)
          @midi_log_frames = [] # (#midi_log_frames)
          @midi_chart = MIDI::Chart.new
          @replay_mode = false
        end

        # Reads every MidiInput for the span (called by #render_span).
        # While the timeline stands (paused, or idle), every event gets the
        # position where it stands (ux-friction-6: events in a paused span
        # were placed up to a buffer past the pause, at the moving tempo's
        # rate, so a take replayed them after the resume).
        def pump_midi(frame, count, from, per_sample)
          return if @midi_inputs.empty? # (no Array a span without inputs)
          inputs = @midi_pump
          return if inputs.empty?
          rate = output.sample_rate.round
          per_event = @span.moving ? per_sample : 0r
          inputs.each { |m|
            cuts = m.wire_input? && !@changes.empty? ? wire_cuts(m.name, frame, count, from, per_sample) : nil
            m.pump(frame, count, from, per_event, epoch, rate, cuts)
          }
        end

        # Ends the watched phrase at the first note-on of the span (called
        # by render_span once the inputs were read, before changes land).
        def end_phrase_at_note
          _, from, ep, = @phrase_watch
          first = nil
          @midi_pump.each { |m|
            m.span&.events&.each { |st|
              next unless st.event.type == :note_on && st.event.velocity.to_f > 0
              next if st.epoch == ep && st.pos < from
              first = st if first.nil? || st.frame < first.frame
              break
            }
          }
          end_phrase(first.pos) if first
        end

        # Ends the watched phrase at timeline position +pos+.
        def end_phrase(pos)
          name, _, _, stopped = @phrase_watch
          @phrase_watch = nil
          Session.with_context_fields(command: nil, take_line: nil) {
            waiting = @changes.select { |c| c.subject == name && START_KINDS.include?(c.kind) }
            cancel_changes(*waiting) unless waiting.empty? # (it hadn't started)
            silence_phrase(name, pos)
          }
          stopped&.call(name)
        end

        # Stops the phrase on +name+ at +pos+ (nil: now); a synth the keys play
        # plays on for them (Arrangement::OneSynth#rest_clip).
        def silence_phrase(name, pos) = @arrangement&.rest_clip(name, pos) || remove(name, time: pos, ring: true)

        # A player's start landing ends another's watched phrase (but not a
        # monitor or a cue: they play nobody's notes on MAIN).
        def phrase_meets_start(c)
          name = @phrase_watch[0]
          return if c.subject == name || !c.subject.is_a?(Symbol) && !c.subject.is_a?(Integer)
          return if Name.monitored(c.subject) || Name.cued(c.subject)
          end_phrase(c.lands.pos)
        end

        # The wire changes for wire input +name+ landing in this span, taken
        # from the change queue as [offset, lander] pairs for
        # MidiInput#pump, which lands each between the pieces of the span it
        # reads (so the stream changes on the change's frame, where
        # #commit_due would land it; nil if none).  Called with the render
        # lock held.
        def wire_cuts(name, frame, count, from, per_sample)
          to = Sequence::Transport.position_at(from, count, per_sample)
          return nil if @changes.first.time >= to
          cuts = nil
          i = 0
          track = Session::Name.wired(name)
          while (c = @changes[i]) && c.time < to && !timeline_change?(c)
            # (a hold of the wired track lands between the pieces too: its
            # stream stops on the hold's frame; Session::Holds)
            unless (c.subject.equal?(name) || hold_of?(c, track)) && !held?(c)
              i += 1
              next
            end
            @changes.delete_at(i)
            idx = MB::M.max(Sequence::Transport.frame_at(c.time, from, per_sample), 0)
            land = MB::M.max(c.time, from)
            (cuts ||= []) << [idx, wire_lander(c, land, frame + idx, from, frame)]
          end
          cuts
        end

        # True if change +c+ holds or releases track +track+ (or every
        # held track).
        def hold_of?(c, track)
          (Holds::KINDS.include?(c.kind) || (c.kind == :restore && c.entry.data[:hold])) && (c.subject.equal?(track) || c.subject.equal?(:hold))
        end

        # Lands wire change +c+ at +land_frame+ when called (see #wire_cuts;
        # a method, so each Proc keeps its own change).
        def wire_lander(c, land_pos, land_frame, from, frame)
          -> { commit_change(c, land_pos: land_pos, land_frame: land_frame, commits: stamp(from, frame: frame), immediate: false) }
        end

        # Runs the block with #player_frame at +frame+: a wire input reading
        # another input's taps in pieces (see MidiInput#pump), or a graph that
        # starts there asking what stands on one (Notes::Arrivals).
        public def reading_from(frame)
          old = @player_frame
          @player_frame = frame
          yield
        ensure
          @player_frame = old
        end

        # The undo subject of a wire input's change (see WireSubject), or
        # nil.
        def wire_undo_subject(c)
          Name.wired(c.subject) ? WireSubject.new(c.subject) : nil
        end

        # The stream wired into a wire input, for undo.  Called with the
        # render lock held.
        def wire_undo_snapshot(subject)
          @midi_lock.synchronize { @midi_inputs[subject.name] }&.wired
        end

        # Wires a wire input back to the stream it had before +original+,
        # at +time+.
        def restore_wire_change(subject, original, time)
          stream = original.before
          hub = midi_in(subject.name)
          change(:restore, subject.name, time, data: { wire: true }, undoes: original.seq) { |t| hub.wire_to(stream, pos: t) }
        end

        # Appends a MidiInput's stamped events to the MIDI log.
        def log_midi(input, events)
          rows = []
          sources = []
          frames = []
          events.each do |s|
            next unless s.event.bytes
            rows << [input.name, s.epoch, s.pos, s.event.bytes.bytes.freeze].freeze
            sources << input.source_of(s)
            frames << s.frame
          end
          @midi_lock.synchronize {
            @midi_log.concat(rows)
            @midi_log_sources.concat(sources)
            @midi_log_frames.concat(frames)
          }
        end
      end
    end
  end
end
