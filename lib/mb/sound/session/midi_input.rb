module MB
  module Sound
    class Session
      # A Session's MIDI input (one per input name; see MidiIn): reads a
      # MIDI::Stream (live input, or anything Stream.for takes) once per
      # rendered span, before anything else in the Session uses it, and
      # puts every event on an exact session frame and timeline position.
      # Everything in the Session that plays or records live MIDI reads it
      # from here, so it all agrees on where each event landed:
      #
      # - taps (#stream): MIDI::Sources for graphs (console `midi`, the
      #   monitors of armed tracks) that give each span's events on the same
      #   frames, with no added latency;
      # - knobs listening to controllers (GraphNode::Knob#listen);
      # - the recent history, which `rec` and `capture` turn into clips
      #   (see MIDI::Capture and Recording);
      # - the Session's MIDI log, which takes save and replay (see Take);
      # - the journal: each controller gesture becomes a :cc entry.
      #
      # While a take replays, the input is the take's recorded events
      # (#replay), placed on the same timeline positions, so everything
      # above happens again on the same frames.
      #
      # Events that arrive while the timeline is stopped all have the
      # position where it stopped; a replay gives them in one span.
      #
      # More sources can play into the same input beside it (#add_source:
      # the terminal UI's virtual keyboard next to a hardware keyboard);
      # their events merge into each span in time order.
      #
      # A track's wire input (named Session::Name.wire(track), e.g.
      # :"lead/wire") plays a MIDI stream wired into the track instead of
      # live input (`wire :lead, riff.stream.echo(1.n8, 3)`, `arm :lead,
      # input: stream`; see #wire_to and design/notes/arrangement.md,
      # Wires): it is read after the other inputs (it may read their taps),
      # and its wire changes land inside the span on their exact frames
      # (Session::MidiIn#pump_midi cuts the span there).
      class MidiInput
        # An event as it landed: the session +frame+, the timeline +pos+
        # (whole notes; the position of the frame), the Session's +epoch+
        # (see Seeks), and the MIDI::Event.
        Stamped = Data.define(:frame, :pos, :epoch, :event)

        # The events of one rendered span (see #pump).
        Span = Data.define(:id, :frame, :count, :events)

        # Whole notes of history kept for captures and recordings (64 bars
        # of 4/4).
        HISTORY = 64

        # The most events kept in the history.
        HISTORY_LIMIT = 100_000

        # Controller moves further apart than this (seconds) are separate
        # gestures in the journal.
        GESTURE_GAP = 0.25

        attr_reader :session, :name

        # The Stream being read (live input or a stand-in), or nil.
        attr_reader :input

        # The events of the last span read (a Span), or nil.
        attr_reader :span

        # The sample rate of the frames (the Session's).
        attr_reader :sample_rate

        def initialize(session, name = nil)
          @session = session
          @name = name
          @input = nil
          @reader = nil
          @replay = nil
          @span = nil
          @span_id = 0
          @history = []
          @gestures = {}
          @sample_rate = 48000
          @lock = Monitor.new
          @bends = nil
          @detached_frame = 0
          @extras = {}.compare_by_identity
          @cc_old = {} # [channel or nil, cc] => raw value of controllers dropped from the history
          @live_lock = nil # the Session's input lock while it maps (see #locked)
          @labels = {}.compare_by_identity
          # Notes held now (see #held_notes): { [channel, note] => HeldNote }
          @held = {}
          @held_list = [].freeze
          # The Session's MIDI::Chart (controller values and note
          # velocities), written beside the held notes (see #track_held)
          @chart = session.respond_to?(:midi_chart) ? session.midi_chart : nil
          # RPNs, NRPNs, and 14-bit controller pairs decoded from each
          # span's events (#param_decoder; midi-params-1): one decoder for live
          # input and take replays alike, on the frames the events landed
          # on, so a replay decodes what was decoded live; the chart hears
          # how controller pairs are classified
          @param_decoder = MIDI::ParamDecoder.new
          @param_decoder.pair_sink = @chart
          @params_window = @param_decoder.window
          @stamp_quantum = 0r
          @reset_pairs = false # (#reset_pairs!)
          # The wired stream (see #wire_to), where it was wired, its
          # timeline nodes, the epoch they follow, events owed when a wire
          # ends (note-offs, pedal up), and the frame a segmented read
          # starts at (see #pump)
          @wire_input = !Session::Name.wired(name).nil?
          @wired = nil
          @wire_origin = nil
          @wire_nodes = nil
          @wire_epoch = nil
          @wire_pedal = false
          @pending_offs = nil
          # (a held track's wire input drops its stream's events: Session::Holds)
          @wire_track = Session::Name.wired(name)
          @wire_held = false
          # What stands off its rest now (#standing_at): pedals, wheels, and
          # aftertouch, by Hands.item, and the same before the last span
          @standing = @stood = {}.freeze
          # Every controller that stands, for graphs that start (#standing_controls)
          @stands = nil
          @standing_epoch = 0 # (see MIDI::Source#standing_epoch)
        end

        # The MIDI::ParamDecoder adding :param Events (RPN, NRPN, 14-bit
        # controller pairs) to every span's events: what taps, knobs, the
        # chart, and captures read beside the controllers.  The input's own
        # stream decodes too, but its :param Events are left out here and
        # decoded again from the span, the same live and in replays.
        #
        #     midi_in.param_decoder.pair(1)   # CC 1 with 33 as one 14-bit value
        attr_reader :param_decoder

        # Makes the next span start with the decoder's controller pairs
        # unclassified (MIDI::ParamDecoder#reset_pairs; on the render
        # thread, before the span is read).  A take's start calls it: the
        # take's replay decodes from an empty decoder, so a knob following
        # a pair detected before the take would otherwise replay its first
        # values as 7 bits where it played 14 (midi-params-1).  Controllers
        # that moved before it don't stand for the graphs it starts, for the
        # same reason.
        def reset_pairs!
          @reset_pairs = true
        end

        # True for a track's wire input (see the class comment).
        def wire_input?
          @wire_input
        end

        # The stream wired into this input (see #wire_to), or nil.
        def wired
          @wired
        end

        # Plays +stream+ (a MIDI::Stream, or anything MIDI::Stream.for
        # takes; nil for none) into this wire input from now on, in place of
        # the stream wired before: called under the render lock by a :wire,
        # :unwire, or undo :restore change as it lands (between buffers, or
        # inside a span on its frame; see #pump).  The new stream's timeline
        # nodes (clip sources, arps, scheduled transforms) start following
        # the Session's timeline at +pos+, as a launched graph's do (looping
        # clips in phase), and again after every seek.  Notes the old stream
        # left held end on the landing frame (note-offs, and the sustain
        # pedal up), so the track's monitor never hangs; a take replay plays
        # those from its log instead.  Returns the Stream (or nil).
        def wire_to(stream, pos:)
          @lock.synchronize {
            old = @wired
            if old
              @extras.delete(old)&.close
              @labels.delete(old)
              owe_offs unless @replay
            end

            st = stream && MIDI::Stream.for(stream)
            @wired = st
            @wire_pedal = false
            if st
              @extras[st] = st.reader
              @labels[st] = :wire
              @wire_origin = pos.to_r
              @wire_epoch = @session.epoch
              @wire_nodes = [st, *st.graph].grep(Sequence::TimelineNode).uniq
              start_wire(@wire_origin)
            else
              @wire_origin = @wire_nodes = @wire_epoch = nil
            end
            st
          }
        end

        # The raw value (0..127) of controller +number+ (on 0-based
        # +channel+, or any) at or before timeline position +pos+ in the
        # current epoch (or from an earlier pass), or nil if it hasn't
        # moved: what MIDI::Param::CC falls back to.
        def cc_at(number, pos, channel: nil)
          @lock.synchronize {
            ep = @session.epoch
            @history.reverse_each do |st|
              e = st.event
              next unless e.type == :cc && e.note == number && (channel.nil? || e.channel == channel)
              next if st.epoch == ep && st.pos > pos
              return e.raw
            end
            @cc_old[[channel, number]]
          }
        end

        # Adds +stream+ (a MIDI::Stream, or anything MIDI::Stream.for
        # takes) as another source of this input: its events merge with the
        # input's in every span, in time order (while a take replays, they
        # are read and dropped).  +label+ names it in #held_notes (e.g.
        # :keyboard for the terminal UI's virtual keyboard).  Returns the
        # Stream.
        def add_source(stream, label: :extra)
          stream = MIDI::Stream.for(stream)
          @lock.synchronize {
            @extras[stream] ||= stream.reader
            @labels[stream] = label
          }
          stream
        end

        # Stops reading +stream+ (see #add_source).  Returns nil.
        def remove_source(stream)
          @lock.synchronize {
            if stream.equal?(@wired)
              wire_to(nil, pos: @session.transport.position)
              return nil
            end
            @extras.delete(stream)&.close
            label = @labels.delete(stream)
            # Its held notes end with it (the source can't send their offs)
            if label && @held.any? { |_, h| h.source == label } && @labels.none? { |_, l| l == label }
              unless @replay # (a replay has them in its log)
                (@pending_offs ||= []).concat(@held.each_value.filter_map { |h| MIDI::Event.parse([0x80 | (h.channel & 15), h.note, 0], time: 0r) if h.source == label })
              end
              @held.delete_if { |_, h| h.source == label }
              @held_list = @held.values.freeze
            end
          }
          nil
        end

        # The notes held now on this input and its added sources (frozen
        # UI::HeldNote values, for the terminal UI's keyboard pane): updated
        # on the render thread from each span's events, read by any thread
        # without a lock (one frozen Array per change).
        def held_notes
          @held_list
        end

        # Owes note-offs for every note held on this input now (keys, added
        # sources, the wired stream; and the wired stream's pedal), sent at
        # the start of the next read: the transport's pause releases
        # sounding notes (Session::TransportPause; a key still down plays
        # nothing more until pressed again).  A replay has them in its log.
        # Returns the number of notes released.
        def release_held!
          return 0 if @replay || @held.empty?

          offs = @held.each_value.map { |h| MIDI::Event.parse([0x80 | (h.channel & 15), h.note, 0], time: 0r) }
          offs << MIDI::Event.parse([0xB0, 64, 0], time: 0r) if @wire_pedal
          @live_lock&.release(:wire)
          (@pending_offs ||= []).concat(offs)
          n = @held.length
          @held.clear
          @held_list = @held.values.freeze
          n
        end

        # Where Stamped event +st+ of the span being read came from (see
        # Session#midi_log_sources): :take while a take replays, else the
        # label of the source it came from (#add_source's +label+, :wire for
        # the wired stream), :input for the input itself.  Valid while the
        # span is read (until its held notes are tracked).
        def source_of(st)
          return :take if @replay
          @span_sources&.[](st) || (@wire_input ? :wire : :input)
        end

        # The names of the ports connected to this input's live source (on
        # JACK its connections; with RtMidi the source it opened), or an
        # empty Array when it reads no live input or nothing is connected.
        # For the terminal UI's MIDI monitor (it calls this a few times a
        # second, never the render thread).
        def live_port_names
          inp = @input&.source
          inp = inp.input if inp.respond_to?(:input)
          return [] unless inp.respond_to?(:connections) && inp.respond_to?(:port)
          own = inp.port
          inp.connections.reject { |n| n == own }
        rescue StandardError
          []
        end

        # The streams added with #add_source (and the wired stream, see
        # #wire_to).
        def sources
          @lock.synchronize { @extras.keys }
        end

        # Reads +stream+ (a MIDI::Stream, or anything MIDI::Stream.for
        # takes; nil to stop) from the next span on.
        def input=(stream)
          @lock.synchronize {
            @reader&.close
            @input = stream && MIDI::Stream.for(stream)
            @reader = @input&.reader
          }
        end

        # Plays +events+ (an Array of [epoch, pos, bytes], sorted; see
        # Take) instead of an input, each on the frame of its position in
        # its epoch (epochs counted from the replay's start).
        def replay(events, base_epoch: 0)
          @lock.synchronize {
            @reader&.close
            @reader = nil
            @input = nil
            @replay = events.map { |epoch, pos, bytes| [epoch + base_epoch, pos.to_r, bytes] }
            @replay_index = 0
            @bends = MIDI::Stream::BendTracker.new(Interval.semitones(MIDI::Event::DEFAULT_BEND_RANGE))
            # (a replay starts with no selection or values, as its bend
            # ranges start at the default)
            @param_decoder.reset
          }
        end

        # Stops playing a take's events (see #replay); the input is empty
        # until #input= gives it one.
        def end_replay
          @lock.synchronize { @replay = nil; @bends = nil; @param_decoder.reset }
        end

        # True while playing a take's events (see #replay).
        def replaying?
          !@replay.nil?
        end

        # True while a take's events (see #replay) are still to play.
        def replay_pending?
          @lock.synchronize { !@replay.nil? && @replay_index < @replay.length }
        end

        # True if the input was closed (live input closed with
        # MidiMethods#close_midi).
        def closed?
          src = @input&.source
          !!(src.respond_to?(:closed?) && src.closed?)
        end

        # A new MIDI::Stream of this input's events for one graph (see Tap).
        def stream
          # (the input decoded the span's parameters already)
          MIDI::Stream.new(Tap.new(self), params: false)
        end

        # Counts the times it forgot what stands: a take's start.
        attr_reader :standing_epoch

        # The controllers that stand on this input at session frame +frame+ in
        # the span being rendered (MIDI::Stream::Standing#controls), whether or
        # not a graph read them.
        def standing_controls(frame)
          now = @span ? @span.events.select { |s| s.frame < frame }.map(&:event) : []
          return @stands&.controls || [] if now.empty?
          (@stands ? @stands.dup : MIDI::Stream::Standing.new).note(now).controls
        end

        # The span counter (see Span).
        def span_id
          @span_id
        end

        # The first frame the Session is rendering for the player being
        # rendered (see Session#player_frame), or nil.
        def player_frame
          @session.player_frame
        end

        # True if graphs should read the input themselves: a realtime
        # Session whose render thread isn't running (e.g. `play` in the
        # foreground before anything plays in the background).
        def detached?
          @session.realtime? && !@session.running? && !replaying?
        end

        # Reads the input for the span of +count+ frames starting at session
        # frame +frame+ and timeline position +from+ (+per_sample+ whole
        # notes per frame), in the Session's +epoch+.  Called by the Session
        # once per span, before its changes land and graphs render.
        #
        # +cuts+ (a wire input's; see Session::MidiIn#pump_midi): [offset,
        # callable] pairs in frame order, each a wire change landing inside
        # the span: the span is read in pieces, the change landing between
        # them on its frame, so the old stream plays up to that frame and
        # the new one from it at any buffer size.  Returns the Span.
        def pump(frame, count, from, per_sample, epoch, rate, cuts = nil)
          @lock.synchronize {
            @sample_rate = rate
            if @reset_pairs
              @reset_pairs = false
              @param_decoder.reset_pairs
              forget = true
            end
            rewire_after_seek(from) if @wired && @wire_epoch != epoch
            @span_sources = nil
            events =
              if cuts.nil?
                read_span(frame, count, from, per_sample, epoch, rate)
              else
                read_cut(frame, count, from, per_sample, epoch, rate, cuts)
              end
            events = decode_params(events, frame, count, from, per_sample, epoch, rate, cuts.nil?)
            @span = Span.new(id: @span_id += 1, frame: frame, count: count, events: events.freeze)
            @stood = @standing
            @standing = stand(@standing, events) unless events.empty?
            if forget # (a take doesn't know what moved before it)
              @stands = nil
              @standing_epoch += 1
            elsif !events.empty?
              (@stands ||= MIDI::Stream::Standing.new).note(events.map(&:event))
            end

            unless events.empty?
              @history.concat(events)
              @session.send(:log_midi, self, events)
              track_held(events) if cuts.nil? # (read_cut tracks each piece)
            end
            trim_history(from)
            follow_gestures(events, frame, rate)
            @span
          }
        end

        # Events from the history as [pos, MIDI::Event] pairs with positions
        # in [+from+, +to+) in the current epoch, for MIDI::Capture.
        def history(from, to, epoch: @session.epoch)
          @lock.synchronize {
            @history.select { |s| s.epoch == epoch && s.pos >= from && s.pos < to }.map { |s| [s.pos, s.event] }
          }
        end

        # The positions of the notes in the history (current epoch), for
        # finding the last phrase played (see Recording#capture).
        def note_positions(epoch: @session.epoch)
          @lock.synchronize {
            @history.select { |s| s.epoch == epoch && (s.event.type == :note_on || s.event.type == :note_off) }.map { |s| [s.pos, s.event.type] }
          }
        end

        # True while Tap item +item+ (Tap.item: a note, a pedal) is held down
        # on this input, as of the last span read.
        def holding?(item)
          ch = (item >> 7) & 15
          return @held.key?([ch, item & 127]) if item < Tap::PEDAL_ITEMS
          (cc_at(item & 127, @session.transport.position, channel: ch) || 0) >= 64
        end

        # The pedals down, bent wheels, and pressed aftertouch as session
        # frame +frame+ (in the span read last) begins: { Hands.item =>
        # MIDI::Event }.
        def standing_at(frame)
          s = @span
          return @standing if s.nil? || s.events.empty? || frame >= s.frame + s.count
          stand(@stood, s.events) { |st| st.frame < frame }
        end

        # Reads the input directly for graphs reading it outside a running
        # Session (see #detached?): the events of the next +duration+
        # seconds, timed from +from+.
        def detached_events(from, duration)
          @lock.synchronize {
            readers.flat_map { |r|
              start = r.cursor
              r.next(duration).filter_map { |e|
                e.at(from + (e.time - start)) if e.is_a?(MIDI::Event) && !(e.type == :system && MIDI::Input.timing_message?(e.bytes))
              }
            }.sort_by.with_index { |e, i| [e.time, i] }
          }
        end

        def to_s
          "MIDI input#{@name ? " #{@name.inspect}" : ''}#{replaying? ? ' (replay)' : @input || @wired ? '' : ' (none)'}"
        end

        private

        # +standing+ (see #standing_at) after +events+ (Stamped; those the
        # block takes).
        def stand(standing, events)
          out = nil
          events.each { |st|
            next if block_given? && !yield(st)
            k = Hands.item(st.event)
            next unless k.is_a?(Integer) && k >= Tap::PEDAL_ITEMS
            out ||= standing.dup
            Hands.ends?(st.event) ? out.delete(k) : out[k] = st.event
          }
          out ? out.freeze : standing
        end

        # One span's (or piece's) events: the input's or the take's, any
        # events owed by a wire that ended, and (wire inputs) read with the
        # Session's player frame at the piece's start, so taps of other
        # inputs read in pieces give each piece its own events (see Tap).
        def read_span(frame, count, from, per_sample, epoch, rate)
          check_wire_hold if @wire_input
          offs = @pending_offs ? stamp_offs(frame, from, epoch, rate) : nil
          if @wire_input
            events = @session.send(:reading_from, frame) { read_events_for(frame, count, from, per_sample, epoch, rate) }
          else
            events = read_events_for(frame, count, from, per_sample, epoch, rate)
          end
          offs ? offs.concat(events) : events
        end

        def read_events_for(frame, count, from, per_sample, epoch, rate)
          drain_extras(count, rate) if @replay && !@extras.empty?
          @replay ? replay_events(frame, count, from, per_sample, epoch) : input_events(frame, count, from, per_sample, epoch, rate)
        end

        # A span read in pieces around the wire changes landing in it (see
        # #pump).  The held notes follow each piece before the change after
        # it lands, so an unwire owes note-offs for the notes held on its
        # frame (fix-fuzz-1110: they were the span's first frame's, so a
        # note started earlier in the span hung and one it ended got a
        # second note-off, only at buffer sizes putting the unwire inside
        # a span).
        def read_cut(frame, count, from, per_sample, epoch, rate, cuts)
          out = []
          at = 0
          cuts.each do |off, action|
            if off > at
              out.concat(read_piece(frame + at, off - at, Sequence::Transport.position_at(from, at, per_sample), per_sample, epoch, rate))
              at = off
            end
            action.call
          end
          out.concat(read_piece(frame + at, count - at, Sequence::Transport.position_at(from, at, per_sample), per_sample, epoch, rate)) if count > at
          out
        end

        # One piece of a cut span (see #read_cut), its held notes tracked.
        def read_piece(frame, count, from, per_sample, epoch, rate)
          events = read_span(frame, count, from, per_sample, epoch, rate)
          track_held(events) unless events.empty?
          events
        end

        # Follows the track's hold (Session::Holds): while held, the wired
        # stream's events are read and dropped (#input_events); the notes it
        # holds when the hold is first read end there (note-offs, the pedal
        # up; a take replay has them in its log).
        def check_wire_hold
          held = @session.send(:wire_held?, @wire_track)
          return if held == @wire_held
          @wire_held = held
          owe_offs if held && @wired && !@replay
        end

        # Starts the wired stream's timeline nodes at +pos+ (see #wire_to).
        def start_wire(pos)
          t = @session.transport
          @wire_nodes.each { |n| n.start_at(pos, origin: @wire_origin, launch: @wire_origin, transport: t) }
        end

        # After a seek (a new epoch), the wired stream's timeline nodes move
        # to the new position, as a playing graph's clips do; notes it held
        # end there.
        def rewire_after_seek(from)
          @wire_epoch = @session.epoch
          start_wire(from)
        end

        # Owes note-offs for the notes the wired stream holds now (and the
        # sustain pedal up), to be sent at the start of the next read (see
        # #read_span).
        def owe_offs
          offs = @held.each_value.filter_map { |h|
            next unless h.source == :wire
            MIDI::Event.parse([0x80 | (h.channel & 15), h.note, 0], time: 0r)
          }
          if @wire_pedal
            offs << MIDI::Event.parse([0xB0, 64, 0], time: 0r)
          end
          @live_lock&.release(:wire) # (the lock never sees these notes' offs)
          return if offs.empty?
          (@pending_offs ||= []).concat(offs)
          @held.delete_if { |_, h| h.source == :wire }
          @held_list = @held.values.freeze
        end

        # The owed events (see #owe_offs) stamped on +frame+.
        def stamp_offs(frame, from, epoch, rate)
          offs = @pending_offs
          @pending_offs = nil
          offs.map { |e| Stamped.new(frame: frame, pos: from, epoch: epoch, event: e.at(Rational(frame, rate))) }
        end

        # The readers of the input and of the added sources.
        def readers
          @extras.empty? ? [@reader].compact : [@reader, *@extras.values].compact
        end

        # Events of the input (and added sources) for one span, stamped,
        # in frame order (the input's first at equal frames).
        def input_events(frame, count, from, per_sample, epoch, rate)
          list = readers
          return [] if list.empty?

          out = []
          list.each do |reader|
            start = reader.cursor
            label = reader.equal?(@reader) ? :input : (@labels[@extras.key(reader)] || :extra)
            drop = @wire_held && label == :wire
            reader.next(Rational(count, rate)).each { |e|
              # (parameters are decoded again from the span; see
              # #param_decoder; timing messages, MIDI::Input.timing_message?,
              # have no reader here, so they are never stamped, tapped, or
              # logged into takes: midi-clock-flood-1)
              next if drop || !e.is_a?(MIDI::Event) || e.type == :param || (e.type == :system && MIDI::Input.timing_message?(e.bytes))
              off = ((e.time - start) * rate).floor.clamp(0, count - 1)
              st = Stamped.new(frame: frame + off, pos: Sequence::Transport.position_at(from, off, per_sample), epoch: epoch, event: e.at(Rational(frame + off, rate)))
              (@span_sources ||= {}.compare_by_identity)[st] = label unless label == :input
              out << st
            }
          end
          out = out.sort_by.with_index { |st, i| [st.frame, i] } if list.length > 1
          locked(out)
        end

        # +stamped+ through the Session's input lock (`lock :play`; see
        # MIDI::Lock::Live), each note at its own timeline position.  Takes
        # log the locked events, so replays don't lock them again.
        def locked(stamped)
          style = @session.input_lock
          if style.nil?
            @live_lock = nil if @live_lock && !@live_lock.holding?
            return stamped if @live_lock.nil?
          end
          return stamped if stamped.empty?

          @live_lock ||= MIDI::Lock::Live.new(style)
          @live_lock.style = style || MIDI::Lock::Style.new(:off)
          t = @session.transport
          stamped.flat_map { |st|
            # (the mapped events keep their source, so #track_held knows a
            # wired stream's notes and a wire's end owes their note-offs;
            # fix-wire-lock-1110: they counted as the input's, and hung)
            label = @span_sources&.[](st)
            @live_lock.process(st.event, st.pos, transport: t, source: label || :input).map { |e|
              out = st.with(event: e)
              @span_sources[out] = label if label
              out
            }
          }
        end

        # The span's +events+ (Stamped, in frame order) with the decoded
        # parameters (see #param_decoder) in place, each on the frame it was
        # decided on: a pair's or step's on its last half's, a half that
        # waited out the window on the window's end (a half whose window
        # ends after the span goes out in a later span).  +tracked+ false
        # (a span read in pieces, whose pieces were charted already) charts
        # the decoded ones here.
        def decode_params(events, frame, count, from, per_sample, epoch, rate, tracked)
          d = @param_decoder
          widen_params_window
          return events if !d.pending? && events.none? { |st| d.reads?(st.event) }

          out = []
          events.each do |st|
            e = st.event
            stamp_params(out, frame, count, from, per_sample, epoch, rate) if d.pending? && d.expire(e.time) > 0
            out << st
            next unless d.reads?(e)
            d.feed(e)
            stamp_params(out, frame, count, from, per_sample, epoch, rate) unless d.emitted.empty?
          end
          stamp_params(out, frame, count, from, per_sample, epoch, rate) if d.pending? && d.expire(Rational(frame + count, rate)) > 0
          if !tracked && @chart
            out.each { |st| @chart.event(st.event, st.frame) if st.event.type == :param }
          end
          out
        end

        # Appends the decoder's #emitted Events to +out+ as Stamped, on the
        # frame each was decided on (within the span).
        def stamp_params(out, frame, count, from, per_sample, epoch, rate)
          @param_decoder.emitted.each do |pe|
            off = ((pe.time * rate).floor - frame).clamp(0, count - 1)
            out << Stamped.new(frame: frame + off, pos: Sequence::Transport.position_at(from, off, per_sample), epoch: epoch, event: pe.at(Rational(frame + off, rate)))
          end
        end

        # Widens the decoder's window by the live input's stamp quantum
        # (MIDI::LiveSource#stamp_quantum: :asap timing stamps a read's
        # messages together); kept while a take replays, so the replay
        # decodes with the window the take was recorded with.
        def widen_params_window
          src = @input&.source
          return unless src.respond_to?(:stamp_quantum)
          q = src.stamp_quantum
          return if q == @stamp_quantum
          @stamp_quantum = q
          @param_decoder.window = @params_window + q
        end

        # Updates the held notes (see #held_notes) and the Session's
        # MIDI::Chart from a span's events.
        def track_held(events)
          changed = false
          chart = @chart
          events.each do |st|
            e = st.event
            chart&.event(e, st.frame)
            case e.type
            when :note_on, :note_off
              key = [e.channel, e.note]
              if e.type == :note_on && e.velocity.to_f > 0
                @held[key] = UI::HeldNote.new(
                  note: e.note, velocity: (e.velocity.to_f * 127).round.clamp(1, 127), channel: e.channel,
                  source: @span_sources&.[](st) || :input, input: @name, frame: st.frame, pos: st.pos
                )
              else
                @held.delete(key)
              end
              changed = true
            when :cc
              # (the wired stream's sustain pedal, released when it ends)
              @wire_pedal = e.raw.to_i >= 64 if e.note == 64 && @wire_input && @span_sources&.[](st) == :wire
              # All notes off (123) and all sound off (120) end held notes
              if e.note == 123 || e.note == 120
                changed ||= @held.any? { |(ch, _), _| ch == e.channel }
                @held.delete_if { |(ch, _), _| ch == e.channel }
              end
            end
          end
          @span_sources = nil
          @held_list = @held.values.freeze if changed
        end

        # Reads the added sources for a span and drops their events (while a
        # take replays: live sources must not pile up for later).
        def drain_extras(count, rate)
          @extras.each_value { |r| r.next(Rational(count, rate)) }
        end

        # Recorded events due in this span: the epoch's events before its
        # end (and any from earlier epochs left behind, at its start).
        # On a standing timeline (+per_sample+ 0: paused or idle; see
        # Session::MidiIn#pump_midi) the events at or before its position
        # play on the span's first frame.
        def replay_events(frame, count, from, per_sample, epoch)
          standing = per_sample.zero?
          to = Sequence::Transport.position_at(from, count, per_sample)
          out = []
          while @replay_index < @replay.length
            ep, pos, bytes = @replay[@replay_index]
            break if ep > epoch || (ep == epoch && (standing ? pos > from : pos >= to))
            @replay_index += 1

            # (takes saved before midi-clock-flood-1 may hold clock: it
            # played nothing then, and #input_events drops it now)
            next if MIDI::Input.timing_message?(bytes)

            off = ep == epoch && !standing ? Sequence::Transport.frame_at(pos, from, per_sample).clamp(0, count - 1) : 0
            MIDI::Event.parse_all(bytes).each do |e|
              e = @bends.process(e)
              out << Stamped.new(frame: frame + off, pos: Sequence::Transport.position_at(from, off, per_sample), epoch: epoch, event: e.at(Rational(frame + off, @sample_rate)))
            end
          end
          out
        end

        # Drops history older than HISTORY whole notes before +pos+ (and
        # anything over HISTORY_LIMIT events).
        def trim_history(pos)
          limit = pos - HISTORY
          drop = @history.index { |s| s.pos >= limit && s.epoch == @session.epoch } || @history.length
          drop = MB::M.max(drop, @history.length - HISTORY_LIMIT)
          return unless drop > 0
          @history.shift(drop).each do |st|
            e = st.event
            @cc_old[[nil, e.note]] = @cc_old[[e.channel, e.note]] = e.raw if e.type == :cc
          end
        end

        # Journals controller gestures (see GESTURE_GAP): a :cc entry for
        # each one once it has been still for the gap.
        def follow_gestures(events, frame, rate)
          gap = (GESTURE_GAP * rate).round

          events.each do |s|
            e = s.event
            key = case e.type
                  when :cc then [e.channel, e.note]
                  when :bend then [e.channel, :bend]
                  when :channel_pressure then [e.channel, :pressure]
                  end
            next if key.nil?

            g = @gestures[key]
            if g && s.frame - g[:last] > gap
              close_gesture(key, g)
              g = nil
            end
            g ||= @gestures[key] = { first: s, from: e.raw, moves: 0 }
            g[:to] = e.raw
            g[:moves] += 1
            g[:last] = s.frame
          end

          @gestures.each { |key, g| close_gesture(key, g) if frame - g[:last] > gap }
          @gestures.reject! { |_, g| g[:closed] }
        end

        def close_gesture(key, g)
          return if g[:closed]
          g[:closed] = true
          channel, control = key
          knobs = control.is_a?(Integer) ? @session.knobs_on_cc(self, control) : []
          subject = knobs.length == 1 ? knobs.first : (control.is_a?(Integer) ? :"cc#{control}" : control)
          first = g[:first]
          data = { control: control, channel: channel, from: g[:from], to: g[:to], moves: g[:moves], knobs: knobs }
          data[:input] = @name if @name
          @session.journal.note_entry(kind: :cc, subject: subject, lands: @session.stamp(first.pos, frame: first.frame), data: data, source: :midi)
        end

        # A MIDI::Source of a MidiInput's events for one graph (see
        # MidiInput#stream): each read gives the events of the span the
        # Session read last, on the same frames (the first read in a span
        # starts at the player's first frame, Session#player_frame, or else
        # is taken to cover the end of the span: a graph that started
        # partway through it starts there, and events before that are left
        # out; a graph may read the span in pieces, e.g. a Synth split at
        # its grid points).  Events of spans the graph
        # didn't read (asleep, not started yet) are dropped, but what they
        # ended ends when it reads again (#end_missed).  Outside a
        # running realtime Session it reads the input itself (see
        # MidiInput#detached?).
        class Tap
          include MIDI::Source

          # The controllers held down like keys: sustain, sostenuto, soft, and
          # hold 2.
          PEDALS = [64, 66, 67, 69].freeze

          # Where the pedals' items start (.item), after every channel's notes.
          PEDAL_ITEMS = 16 << 7

          # What event +e+ holds down or lets go (an Integer: a note's or a
          # pedal's channel and number), :notes_off for all of a channel's, or
          # nil.
          def self.item(e)
            case e.type
            when :note_on, :note_off then ((e.channel.to_i & 15) << 7) | (e.note.to_i & 127)
            when :cc
              return :notes_off if e.note == 123 || e.note == 120
              PEDALS.include?(e.note) ? PEDAL_ITEMS + (((e.channel.to_i & 15) << 7) | e.note) : nil
            end
          end

          # True if +e+ lets its item go.
          def self.ends?(e) = e.type == :note_off || (e.type == :cc ? e.raw.to_i < 64 : e.velocity.to_f <= 0)

          # The event that lets +item+ go.
          def self.ending(item) = MIDI::Event.parse([(item < PEDAL_ITEMS ? 0x80 : 0xB0) | ((item >> 7) & 15), item & 127, 0], time: 0r)

          attr_reader :hub

          def initialize(hub)
            @hub = hub
            @last_id = hub.span_id
            @history = nil # (see #history)
            @pending = []
            @down = {} # (the items given to the graph and not let go: .item; see #hand_out)
            @node_type_name = 'MIDI Input'
          end

          # A Session's MIDI input is real-time input, also while a take
          # replays it, so replays allocate the same way (see
          # Source#realtime_input?).
          def realtime_input?
            true
          end

          # Live input has no content position (see LiveSource).
          def seek(_time)
            self
          end

          def restart
            self
          end

          def closed?
            @hub.closed?
          end

          # Goes on for +old+, which read the same input: its keys down end here.
          def go_on_for(old)
            return if old.equal?(self)
            @down = old.instance_variable_get(:@down).dup
            @sounding = old.instance_variable_get(:@sounding)&.dup
            shift = position - old.position
            @history = old.history.map { |k, list| [k, list.map { |e| e.at(e.time + shift) }] }.to_h
          end

          # What is down, as it came: { [channel, note] => [its note-on, and its
          # note-off if a pedal may still hold it] }, and the pedals'
          # { [channel, :pedal, cc] => [event] }.
          def history = (@history ||= {})

          # The keys and pedals that are down, as they came before stream time
          # +time+ (MIDI::ClipSource#past).
          def past(time, _seconds)
            late = position - time # (a stream that starts behind the input)
            history.each_value.to_a.flatten.sort_by.with_index { |e, i| [e.time, i] }.map { |e| e.at(e.time - late) }
          end

          def standing_epoch = @hub.standing_epoch

          # What stands on the input as a graph starts to read it.
          def standing_controls
            frame = @hub.player_frame
            frame ? @hub.standing_controls(frame) : []
          end

          # The source of the input being read (e.g. a MIDI::LiveSource),
          # or nil.
          def live_source
            @hub.input&.source
          end

          # Does nothing: the input belongs to the Session's MidiInput.
          def close
            nil
          end

          def to_s
            "MIDI #{@hub}"
          end

          private

          def read_events(from, to)
            return @hub.detached_events(from, to - from) if @hub.detached?

            span = @hub.span
            if span && span.id != @last_id
              missed = span.id > @last_id + 1 || !@pending.empty?
              @last_id = span.id
              rate = @hub.sample_rate
              pf = @hub.player_frame
              base = pf && pf >= span.frame && pf < span.frame + span.count ? pf : span.frame + span.count - ((to - from) * rate).round
              @pending = span.events.filter_map { |s|
                s.event.at(from + Rational(s.frame - base, rate)) if s.frame >= base
              }
              end_missed(from) if missed && !@down.empty?
            end

            hand_out(to)
          end

          # The pending events before +to+.  Only now do they count as given: the
          # graph may stop reading inside a span (a mute's ramp ends there), and a
          # key let go in the rest of it has to end when it reads again.
          def hand_out(to)
            n = @pending.index { |e| e.time >= to } || @pending.length
            given = @pending.shift(n)
            note_down(given) unless given.empty?
            given
          end

          # What was let go in spans, or the rest of one, that the graph didn't
          # read ends at +from+, where it reads again.  An undo brings back an
          # armed track's earlier voice, stopped with a key down: let go
          # meanwhile, it rang for good.
          def end_missed(from)
            gone = @down.keys.reject { |k|
              first = @pending.find { |e| Tap.item(e) == k }
              first ? Tap.ends?(first) : @hub.holding?(k)
            }
            gone.each { |k| @down.delete(k) }
            @pending.unshift(*gone.map { |k| Tap.ending(k).at(from) })
          end

          # Keeps #history in step with event +e+.
          def remember(e)
            ch = e.channel
            case e.type
            when :note_on then history[[ch, e.note]] = [e]
            when :note_off
              list = history[[ch, e.note]] or return
              history.key?([ch, :pedal, 64]) || history.key?([ch, :pedal, 66]) ? history[[ch, e.note]] = [list[0], e] : history.delete([ch, e.note])
            when :cc
              return history.delete_if { |k, _| k[0] == ch && k[1] != :pedal } if e.note == 120 || e.note == 123
              return unless PEDALS.include?(e.note)
              return history[[ch, :pedal, e.note]] ||= [e] if e.raw.to_i >= 64
              history.delete([ch, :pedal, e.note])
              history.delete_if { |k, list| k[0] == ch && list.length > 1 } unless history.key?([ch, :pedal, 64]) || history.key?([ch, :pedal, 66])
            end
          end

          def note_down(events)
            events.each { |e|
              remember(e)
              k = Tap.item(e) or next
              if k == :notes_off then @down.delete_if { |i, _| i < PEDAL_ITEMS && (i >> 7) == (e.channel.to_i & 15) }
              elsif Tap.ends?(e) then @down.delete(k)
              else @down[k] = true
              end
            }
          end
        end
      end
    end
  end
end
