module MB
  module Sound
    module GraphNode
      # Signal events (MB::Sound::SignalEvents): moments of this signal's
      # shape as a bundle of outputs on one clock (#detect), a voice played
      # at every moment (#on), and thin shortcuts that return one output.
      # Handles bundles itself (one detection channel per channel;
      # ChannelDispatch::EXCLUDED), so it is included in GraphNode and
      # Channels.
      module SignalEventMethods
        # Moments in this signal's shape as outputs on one clock.
        #
        # Returns a GraphNode::SignalDetector; take its outputs by name:
        # +up+, +down+, +both+ (zero crossings), +peak+, +trough+,
        # +extremes+ (one per half-cycle), +local_peak+, +local_trough+,
        # +turns+ (changes of direction), +mid+, +mid_up+, +mid_down+ (the
        # fastest point of each swing), +level(x, :up)+ and +above(x)+
        # (level crossings and their gate), +limit(x)+ and +past(x)+
        # (excursions past +-x and their gate), +onset(x)+ (one per hit).
        #
        # Values and more: +gate+, +flip+, +divide(n)+, +count(n)+,
        # +period+, +hz+, +pitch+ (a follower for voices), +amplitude+,
        # +phase+, +sync+ (Tone#sync pulses), +delayed+ (alias +dry+:
        # this signal delayed to match), +detected+, and +notes(*kinds)+
        # (the events as a MIDI stream).
        #
        # +lookahead+ (a length, 50 ms by default) is the latency of every
        # output, so late-known moments (half-cycle peaks, turns) land on
        # their exact sample; +hysteresis+ (a linear amount or Decibels,
        # -60.db by default) is how far past a level a crossing must go to
        # count; +holdoff+ (a length) the shortest time between events of
        # one kind; +detect+ a sidechain to find events in (e.g. `detect:
        # sig.lp(300)`; a mono one links a bundle's channels); +impulse+
        # :sample or :bandlimited; +heights+ :values, :unit, or an
        # attribute (:amplitude, :slope, :accel, :swing).
        #
        #     ev = 55.hz.saw.lp(400).detect(hysteresis: -40.db)
        #     play ev.dry + ev.flip.lp4(700) * 0.3                 # an octave below
        #     play ev.dry + ev.peak.ping(1200, decay: 0.05)        # ticks at every peak
        def detect(detect: nil, hysteresis: SignalEvents::Detector::HYSTERESIS, holdoff: 0, lookahead: SignalEvents::LOOKAHEAD,
                   impulse: :sample, heights: :values)
          SignalDetector.new(outputs, detect: detect, hysteresis: hysteresis, holdoff: holdoff, lookahead: lookahead,
                                      impulse: impulse, heights: heights)
        end

        # Options of #on that go to #detect.
        ON_DETECT = %i[detect hysteresis holdoff lookahead].freeze

        # Plays a voice at each moment of this signal's shape, plus the
        # delayed input.
        #
        # +kinds+ name the moments (SignalEvents::KINDS: :up, :down, :both,
        # :peak, :trough, :extremes, :turns, :mid, :level, :above, :below,
        # :limit, :onset, ...).  The detection options (+lookahead+,
        # +hysteresis+, +holdoff+, +detect+) are #detect's, the note
        # options (+level+, +jump+, +hold+, +notes+, +note+,
        # +velocity+, +scale+, +pressure+, +length+, +channel+)
        # SignalDetector#notes's.  +dry+ is the gain of this signal delayed
        # by the latency (a linear gain or dB, or 0 for the voices alone).
        # The block builds one voice (a synth block: a Notes +e+ on the
        # events and the voice index +i+): `e.trigger` is an impulse as tall
        # as the velocity on the event's sample, `e.velocity` holds it,
        # `e.gate` lasts the note (or the excursion past a limit), `e.hz`
        # is the note's pitch (the detected frequency with `note: :pitch`).
        # +voices+ limits how many ring at once (the oldest is stolen);
        # +seed+ seeds the voices' randomness (drawn from
        # MB::Sound.next_seed by default, and saved with the graph);
        # +synth+ takes more Synth options.  Alias #on_event.
        #
        #     bass.on(:extremes) { |e| e.trigger.ping(2400, decay: 0.01) }        # a tick at every peak and trough
        #     brk.on(:onset, level: 0.2, detect: brk.lp(110)) { |e| kick.play(e) * e.velocity }   # a sample on every kick
        #     bass.on(:peak, dry: 0) { |e| e.trigger.resonate(:bell, 330) }       # only the voices
        def on(*kinds, voices: 8, dry: 1, seed: nil, synth: {}, **options, &block)
          raise ArgumentError, 'on needs a block that builds the voice played at each event: on(:peak) { |e| e.trigger.ping(800, decay: 0.05) }' unless block
          if options.key?(:latency)
            raise ArgumentError, 'on takes lookahead: for the latency of its events (e.g. lookahead: 10.ms)'
          end

          ev = detect(**options.slice(*ON_DETECT))
          wet = ev.notes(*kinds, **options.except(*ON_DETECT)).synth(voices: voices, seed: seed, **synth, &block)
          gain = dry == false ? 0 : Decibels.gain_of(GraphNode.build_setting(dry), 'on dry', zero: true)
          return wet if gain == 0

          d = ev.delayed
          d = d * gain unless gain == 1
          d + wet
        end
        alias on_event on

        # Impulses at zero crossings (+direction+ :up, :down, or :both).
        # Other options as for #detect (50 ms late by default: mix with the
        # detector's #dry, or give +lookahead: 0+).
        #
        #     play 110.hz.triangle.zero_crossings(:both, lookahead: 0).ping(2400, decay: 0.03)
        def zero_crossings(direction = :up, **options)
          ev = detect(**options)
          case direction
          when :up then ev.up
          when :down then ev.down
          when :both then ev.both
          else raise ArgumentError, "Zero crossing direction must be :up, :down, or :both (got #{direction.inspect})"
          end
        end

        # Impulses at peaks, one per positive half-cycle (+local+: every
        # local maximum).  Options as for #detect.
        #
        #     play kick.peaks.resonate(:bell, 330)
        def peaks(local: false, **options)
          ev = detect(**options)
          local ? ev.local_peak : ev.peak
        end

        # Impulses at troughs (see #peaks).
        def troughs(local: false, **options)
          ev = detect(**options)
          local ? ev.local_trough : ev.trough
        end

        # Impulses at the fastest point of every swing (mid-travel).  Options
        # as for #detect.
        def midpoints(**options)
          detect(**options).mid
        end

        # Impulses where this signal crosses +level+ going +direction+.
        # +direction+ is :up, :down, or :both; options as for #detect.
        #
        #     play lfo.level_crossings(0.5, lookahead: 0).ping(80, decay: 0.4)
        def level_crossings(level, direction = :up, **options)
          detect(**options).level(level, direction)
        end
      end
    end
  end
end
