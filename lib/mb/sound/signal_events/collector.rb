module MB
  module Sound
    module SignalEvents
      # A Detector's sink that keeps the events of some kinds as Hits (for
      # SignalEvents.find and NoteSource): it adds the detector, its
      # levels, and the latency from the options, and places each Hit on
      # its output frame.
      class Collector
        # The Hits collected (when no block was given).
        attr_reader :hits

        attr_reader :detector, :latency, :kinds, :sample_rate

        # +kinds+ base kinds (see SignalEvents.kinds_of).  +lookahead+ a
        # length (or a whole number of frames with +frames: true+);
        # +hysteresis+ a linear amount or Decibels; +holdoff+ a length;
        # +level+ for level kinds (a number or Decibels; the onset level
        # too), +jump+ (a ratio or Decibels) and +hold+ (a length) for
        # onsets; +cycles+ the cycles +hz+ is measured over.  With a block,
        # each Hit is yielded as it is found instead of kept.
        def initialize(kinds, sample_rate:, lookahead:, hysteresis: Detector::HYSTERESIS, holdoff: 0, level: 0.5,
                       jump: ONSET_JUMP, hold: ONSET_HOLD, cycles: 1, frames: false, &block)
          @kinds = kinds
          @sample_rate = sample_rate.to_f
          @latency = frames ? Integer(lookahead) : Length.samples(lookahead, sample_rate: @sample_rate).round
          raise ArgumentError, "lookahead must not be negative (got #{lookahead.inspect})" if @latency < 0
          hyst = Decibels.gain_of(GraphNode.build_setting(hysteresis), 'hysteresis', zero: true, above_one: true).to_f
          holdoff = Length.samples(holdoff, sample_rate: @sample_rate).to_f
          raise ArgumentError, "holdoff must not be negative (got #{holdoff.inspect})" if holdoff < 0

          @detector = Detector.new(self, hysteresis: hyst, holdoff: holdoff, window: @latency > 2 ? @latency - 2 : nil,
                                         sample_rate: @sample_rate, turns: kinds.any? { |k| TURN_KINDS.include?(k) })
          if kinds.any? { |k| LEVEL_KINDS.include?(k) }
            lv = Decibels.gain_of(GraphNode.build_setting(level), 'level', above_one: true).to_f
            @detector.add_level(lv) if kinds.include?(:level_up) || kinds.include?(:level_down)
            @detector.add_limit(lv) if kinds.include?(:above) || kinds.include?(:below)
            if kinds.include?(:onset)
              j = SignalEvents.ratio(jump, 'An onset jump')
              h = Length.samples(hold, sample_rate: @sample_rate).round
              @detector.add_onset(lv, jump: j, hold: h)
            end
          end
          @cycles = cycles == 1 ? nil : kinds.to_h { |k| [k, Cycles.new(cycles)] }
          @block = block
          @hits = block ? nil : []
        end

        # Runs the detector over +data+ (a Numo array or an Array).
        def run(data, length = data.length)
          @detector.run(data, length)
          self
        end

        # Ends the input (see Detector#finish).
        def finish
          @detector.finish
          self
        end

        # The next input frame the detector reads.
        def position
          @detector.position
        end

        # Detector sink.
        def signal_event(kind, n, idx, t, value, amplitude, slope, accel)
          base = SignalEvents.base_kind(kind)
          release = false
          if base == :above_end || base == :below_end
            base = base == :above_end ? :above : :below
            release = true
          end
          return unless @kinds.include?(base)

          frame = idx + @latency
          late = 0
          if frame < n
            late = n - frame
            frame = n
          end
          hz = @detector.last_hz
          if @cycles && !release
            p = @cycles[base].push(t)
            hz = p && @sample_rate / p
          end
          d = @detector
          hit = Hit.new(
            kind: base, frame: frame, time: t, value: value, amplitude: amplitude, slope: slope, accel: accel, swing: d.last_swing,
            interval: d.last_interval, hz: hz, count: d.last_count, late: late, release: release,
          )
          @block ? @block.call(hit) : @hits << hit
        end
      end
    end
  end
end
