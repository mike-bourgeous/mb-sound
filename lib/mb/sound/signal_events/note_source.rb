module MB
  module Sound
    module SignalEvents
      # A MIDI::Source whose notes are the Hits a Detector finds in a graph
      # node (the audio-to-note bridge behind GraphNode::SignalDetector#notes).
      # When a Stream reads it up to stream time +to+, it samples the node up
      # to the frame +to+ falls on and turns each Hit into note events:
      #
      # - a note-on at the Hit's frame (stream time = frame / rate exactly,
      #   so Notes nodes put it on that very sample at any buffer size),
      #   with the kind's note (+notes:+, NOTES by default) or, with
      #   +note: :pitch+, the note of the Hit's frequency (fractional), and
      #   velocity from +velocity:+ (an attribute, see ATTRIBUTES) over
      #   +scale:+, clamped;
      # - a poly pressure event at the same time when +pressure:+ names an
      #   attribute, for a second per-note value
      #   (`v.poly_pressure(smooth: false)` in a voice);
      # - a note-off +length+ later (a Length or seconds; :next holds the
      #   note until the next Hit of its kind), or at the excursion's end
      #   for limits (:above, :below).
      #
      # A pitch follower (+note: :pitch+ with +length: :next+) holds its
      # note while the pitch stays within FOLLOW_TOLERANCE semitones of it
      # (a new note every cycle would restart the voice's envelope every
      # few milliseconds: the maintainer did not hear prototype 2's
      # sub-octave square), and ends it once no crossing came for
      # FOLLOW_GAP.
      #
      # Latency: every Hit lands +latency+ frames after its sample (see
      # Collector), so the node is read no further ahead than the stream;
      # the sound the events belong to is the node delayed as much
      # (SignalDetector#delayed).  The source can't seek (a signal has no
      # content position): seeks and restarts only end sounding notes.
      class NoteSource
        include MIDI::Source

        attr_reader :latency, :kinds, :sample_rate

        # The lowest velocity an event plays at (MIDI's 1 of 127).
        MIN_VELOCITY = 1 / 127.0

        # How far a pitch follower's pitch moves (semitones) before it
        # plays a new note, and how long it holds a note after the last
        # crossing (seconds).
        FOLLOW_TOLERANCE = 0.5
        FOLLOW_GAP = 0.05

        # +node+ the detection signal (one channel); +kinds+ base kinds;
        # +latency+ in frames; +detector+ the Collector options
        # (hysteresis, holdoff, level, jump, hold); the rest as
        # SignalDetector#notes describes them.
        def initialize(node, kinds, latency:, detector: {}, notes: nil, note: nil, velocity: :amplitude, scale: nil, pressure: nil,
                       pressure_scale: nil, length: LENGTH, channel: 1)
          @node = node.get_sampler
          @sample_rate = node.sample_rate.to_i
          @kinds = kinds
          @latency = latency
          @collector = Collector.new(kinds, sample_rate: @sample_rate, lookahead: latency, frames: true, **detector) { |h| add(h) }
          @notes = note_map(notes, note)
          @velocity, @scale = SignalEvents.attribute(velocity, scale, 'velocity')
          @pressure, @pressure_scale = pressure.nil? ? [nil, nil] : SignalEvents.attribute(pressure, pressure_scale, 'pressure')
          @length = length == :next ? :next : Length.samples(Length.check_time(length, 'A signal event note length'), sample_rate: @sample_rate).round
          raise ArgumentError, "A signal event note length must be at least one sample (got #{length.inspect})" if @length != :next && @length < 1

          @channel = MIDI::Channel.of(channel)
          @frame = 0            # input frames read from the node
          @pending = []         # [frame, order, seq, Event], sorted
          @seq = 0
          @open = {}            # kind => [note, frame, last frame] of the note held until the next Hit (length: :next)
          @follow = @length == :next && @notes.value?(:pitch)
          @gap = (FOLLOW_GAP * @sample_rate).round
          @limit_notes = {}     # kind => note of the open excursion
          @signal_ended = false
          @end_frame = nil
          @hits = nil           # Array when recording (#record_hits)
          @tuning = Tuning.current
        end

        # Starts keeping every Hit (for EventStream#hits); returns the Array.
        def record_hits
          @hits ||= []
        end

        # The graph node read (a branch of the detection signal).
        def sources
          { signal: @node }
        end

        def ended?
          @signal_ended && @pending.empty?
        end

        def music_end
          @signal_ended ? Rational(@end_frame, @sample_rate) : nil
        end

        def to_s
          "signal events #{@kinds.join('/')}"
        end

        def node_type_name
          'SignalEvents'
        end

        private

        def read_events(_from, to)
          stop = (to * @sample_rate).ceil
          pull(stop)
          return MIDI::Stream::NO_EVENTS if @pending.empty? || @pending[0][0] >= stop

          out = []
          out << @pending.shift[3] while !@pending.empty? && @pending[0][0] < stop
          out
        end

        # Samples the node up to (not including) frame +stop+.
        def pull(stop)
          while @frame < stop && !@signal_ended
            want = stop - @frame
            buf = @node.sample(want)
            if buf.nil? || buf.length == 0
              finish
              break
            end

            @collector.run(buf)
            @frame += buf.length
            end_quiet_notes if @follow
            finish if buf.length < want
          end
        end

        def finish
          @signal_ended = true
          @collector.finish
          @open.each_value { |note, f, last| queue([@frame, f + 1, last + 1].max, 0, MIDI::Event.note_off(note, channel: @channel)) }
          @open.clear
          @limit_notes.each_value { |note| queue(@frame, 0, MIDI::Event.note_off(note, channel: @channel)) }
          @limit_notes.clear
          @end_frame = @pending.empty? ? @frame : MB::M.max(@frame, @pending[-1][0])
        end

        # Turns Hit +h+ into queued events.
        def add(h)
          @hits << h if @hits

          if h.release
            note = @limit_notes.delete(h.kind)
            queue(h.frame, 0, MIDI::Event.note_off(note, channel: @channel)) if note
            return
          end

          note = note_for(h)
          # (no frequency yet for note: :pitch)
          return if note.nil?

          # (never 0: a velocity 0 note-on is a note-off)
          vel = MB::M.clamp(value_of(h, @velocity, @scale), MIN_VELOCITY, 1.0)
          on = MIDI::Event.note_on(note, vel, channel: @channel)
          f = h.frame

          if h.kind == :above || h.kind == :below
            @limit_notes[h.kind] = note
          elsif @length == :next
            prev = @open[h.kind]
            if prev && @follow && (note - prev[0]).abs <= FOLLOW_TOLERANCE
              # (a pitch follower holds its note while the pitch stays)
              prev[2] = f
              return
            end
            # (the held note ends just after the next starts, so mono synths
            # glide on legato instead of restriking every event)
            queue(f, 3, MIDI::Event.note_off(prev[0], channel: @channel)) if prev
            @open[h.kind] = [note, f, f]
          else
            queue(f + @length, 0, MIDI::Event.note_off(note, channel: @channel))
          end

          queue(f, 1, on)
          if @pressure
            p = MB::M.clamp(value_of(h, @pressure, @pressure_scale), 0.0, 1.0)
            queue(f, 2, MIDI::Event.poly_pressure(note, p, channel: @channel))
          end
        end

        # Ends a pitch follower's notes once no crossing came for the gap
        # (in the input read so far).
        def end_quiet_notes
          @open.delete_if do |_kind, (note, _, last)|
            next false if @frame - (last - @latency) < @gap
            queue(MB::M.max(last + @gap, @frame), 0, MIDI::Event.note_off(note, channel: @channel))
            true
          end
        end

        # Inserts +event+ at +frame+ (note-offs before note-ons before
        # pressure at one frame, then the note-offs of held notes (+length:
        # :next+), else in the order queued).
        def queue(frame, order, event)
          @seq += 1
          item = [frame, order, @seq, event.at(Rational(frame, @sample_rate))]
          i = @pending.bsearch_index { |e| ((e[0] <=> frame).nonzero? || (e[1] <=> order).nonzero? || (e[2] <=> @seq)) > 0 } || @pending.length
          @pending.insert(i, item)
        end

        def note_for(h)
          n = @notes[h.kind]
          return n unless n == :pitch
          return NOTES[h.kind] if h.kind == :above || h.kind == :below

          hz = h.pitch || (h.kind == :up ? nil : h.hz)
          hz && @tuning.number_of(hz)
        end

        def value_of(h, attr, scale)
          return attr.to_f if attr.is_a?(Numeric)

          v = h.public_send(attr)
          return 0.0 if v.nil?
          if attr == :hz
            return Math.log(MB::M.clamp(v, 20.0, 20000.0) / 20.0) / Math.log(1000.0)
          end
          v.abs / scale
        end

        # The note for each base kind from +notes+ (a Hash of kind names,
        # group names, or :default) and +note+ (one note for every kind).
        def note_map(notes, note)
          map = NOTES.dup
          if note
            check_note(note)
            map.transform_values! { note_value(note) }
          end
          (notes || {}).each do |name, n|
            check_note(n)
            SignalEvents.kinds_of([name]).each { |k| map[k] = note_value(n) }
          end
          map
        end

        def check_note(n)
          return if n == :pitch || n.is_a?(Numeric) || n.respond_to?(:number)

          raise ArgumentError, "A signal event note is a note number, a Note (C2), or :pitch (the detected frequency; got #{n.inspect})"
        end

        def note_value(n)
          n.respond_to?(:number) ? n.number : n
        end

        # Signals can't seek: only the notes end (see MIDI::Source#seek).
        def seek_to(_time)
        end
      end
    end
  end
end
