module MB
  module Sound
    module SignalEvents
      # The MIDI::Stream of a SignalEvents::NoteSource (what
      # GraphNode::SignalDetector#notes returns): every stream transform,
      # #synth, and anything taking a stream works on it.  It adds the
      # sound the events belong to (#dry: the detector's input delayed by
      # the latency, so a voice struck at a peak's event sounds with that
      # peak) and offline helpers (#hits, #clip) that read the signal ahead
      # of any playback.
      class EventStream < MIDI::Stream
        # +source+ a NoteSource; +dry+ the input delayed by the latency (the
        # detector's #delayed output).
        def initialize(source, dry)
          super(source)
          @dry = dry
        end

        # The latency in frames (every event lands this long after its
        # moment in the input).
        def latency
          @source.latency
        end

        # The input delayed by #latency: mix it with what the events play.
        attr_reader :dry

        # Reads the whole signal now (up to +max_seconds+) and returns its
        # Hits, sorted by frame.  The signal is used up: build another for
        # playback.
        def hits(max_seconds: 60)
          list = @source.record_hits
          read_all(max_seconds)
          list.sort_by { |h| [h.frame, h.time] }
        end

        # Captures the events into a looping Sequence::Clip +bars+ long
        # (whole notes at the session tempo; or a Duration like 2.bars),
        # reading the signal now, offline, from its start (events move back
        # by the latency, so the clip lines up with the input).  The signal
        # is used up: play the clip on any instrument.
        #
        #     riff = bass_line.detect.notes(:peak).clip(2)     # replay the peaks on a kit, a synth, a sampler
        def clip(bars = 1, loop: true, transport: Sequence.current_transport)
          whole = bars.is_a?(Sequence::Duration) ? bars.to_r : bars.to_r * transport.bar_length
          raise ArgumentError, "A clip of signal events needs a positive length (got #{bars.inspect})" unless whole > 0

          seconds = transport.seconds_of(whole)
          shift = Rational(latency, @source.sample_rate)
          r = reader
          events = r.events(0r, seconds + shift)
          r.close
          stamped = events.filter_map { |e|
            t = e.time - shift
            [transport.whole_notes_of(t), e.at(t)] unless t < 0
          }
          MIDI::Capture.clip(stamped, from: 0r, length: whole, grace: 0r, loop: loop, align: :launch)
        end

        private

        def read_all(max_seconds)
          r = reader
          step = Rational(4800, @source.sample_rate)
          t = 0r
          limit = max_seconds.to_r
          until r.ended? || t >= limit
            r.events(t, t + step)
            t += step
          end
          r.close
        end
      end
    end
  end
end
