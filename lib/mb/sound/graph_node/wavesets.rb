module MB
  module Sound
    module GraphNode
      # Waveset distortion after Trevor Wishart, behind GraphNode#wavesets.
      # A waveset is the stretch of signal between two upward zero
      # crossings, found by the signal events core (SignalEvents::Detector,
      # with +hysteresis+ and sub-sample times); treating each as a unit and
      # rearranging, reshaping, or replacing them gives stuttering, glassy,
      # granular-without-windows sounds that follow the input's own cycles.
      # Several operations follow the descriptions of the Composers Desktop
      # Project's DISTORT programs (named below); no CDP code is used.
      #
      # Segmenting:
      # - +hysteresis+ (linear or Decibels, -60.db by default): an upward
      #   crossing counts only after the signal went that far below zero;
      # - +detect+: a node to find crossings in instead of the input (e.g. a
      #   lowpassed copy, for longer, steadier wavesets on noisy material);
      # - +min+ (default 0) and +max+ (default 40 ms) waveset lengths
      #   (seconds or Lengths): a crossing sooner than +min+ after the last
      #   is ignored (the two wavesets merge), and a waveset reaching +max+
      #   without one is cut there;
      # - +group+ N (default 1): N consecutive wavesets form one unit, which
      #   every operation below treats as a whole.
      #
      # Operations, applied to each unit in this order:
      # 1. +replace+ N: in each run of N units, the loudest unit's shape
      #    fills every unit of the run (CDP REPLACE);
      # 2. +shuffle+ K: units are permuted within local windows of up to K
      #    units spanning at most +shuffle_span+ (25 ms by default); a unit
      #    longer than +shuffle_max+ (12 ms by default) stays where it is
      #    and starts a new window (his Bench note: shuffled units were "too
      #    far apart and too large");
      # 3. +omit_every+ / +omit_chance+: the unit becomes silence (CDP OMIT);
      #    +band+ (a Range of frequencies: Hz numbers or Pitches): a unit
      #    whose frequency (wavesets per second) is outside it becomes
      #    silence (CDP FILTER, keeping time);
      # 4. +average+ N: the unit's shape becomes the mean of the last N
      #    units' shapes (each read at this unit's length; CDP AVERAGE);
      # 5. +substitute+: one cycle of a waveform of the same length (:sine,
      #    :triangle, :square, :saw, or a Numo array holding one cycle) at
      #    the unit's peak level, its phase following the sub-sample
      #    crossing times (with +group+ 2, an octave below; CDP REFORM);
      # 6. +quirk+ p: each sample raised to the power p against the unit's
      #    peak, keeping its sign (above 1 spikier, below 1 squarer; CDP
      #    QUIRK);
      # 7. +harmonics+ [a1, a2, ...]: the unit plus copies squeezed to 1/2,
      #    1/3, ... of its length, at those amplitudes (CDP HARMONIC);
      #    +multiply+ k: the unit squashed to 1/k of its length and played
      #    k times (an octave up for 2); +divide+ k: stretched to k times
      #    its length (an octave down);
      # 8. +reverse_every+ / +reverse_chance+: the unit plays backwards (CDP
      #    REVERSE);
      # 9. +envelope+ (:rise, :fall, :trough, or :peak) over each run of
      #    +envelope_units+ units (4 by default): a level ramp across the
      #    run (CDP ENVEL);
      # 10. +repeat+ N: the unit plays N times (CDP REPEAT2), with
      #     +interpolate+ morphing the repeats from this unit's shape toward
      #     the next one's (CDP INTERPOLATE).
      #
      # Fractions are keywords (the maintainer, 2026-12-04): +*_every+ n
      # picks one unit of every n (the last), [a, b] the last a of every b;
      # +*_chance+ a probability drawn per unit from +seed+.  Given both, a
      # unit picked by either counts.
      #
      # Time: by default the output keeps the input's timeline: units that
      # repeat, divide, or otherwise run long push the output ahead, and
      # the following units are skipped until the input catches up (so
      # `repeat: 3` stutters each kept unit three times and drops the two
      # after it).  The output is then #latency samples late (the longest
      # unit, the replace and shuffle windows, the interpolation's next
      # unit, plus a margin).  +stretch:+ true instead plays everything,
      # pulling input as it needs it: the output grows longer (a waveset
      # time stretch) and has no latency.
      #
      # The same output at any buffer size.  Ends when the input has ended
      # and everything it left has played.  No allocation per unit: units
      # are read from the input ring through position mappings.
      class Wavesets
        include GraphNode
        include SampleRateHelper
        # (holds up to a second or more of input and output; random draws per
        # unit)
        node_traits memory: :long, random: :blocks, fresh: 'the waveset rings start empty, as a new listen to the input'

        # Waveforms for +substitute+.
        WAVEFORMS = %i[sine triangle square saw].freeze

        # Declared parameters (live knobs M5; GraphNode::Declared), read at
        # each unit: what doesn't change how far it looks ahead.  A setting
        # that needs a number to act on (a quirk, a band, a wave put in) turns
        # where the code gave one.
        include Declared
        %i[omit reverse].each do |what|
          ivar = :"@#{what}_chance"
          param :"#{what}_chance", -> { (0.0..1.0).at(0.0) }, role: :mod, deliver: true, description: "Share of units #{what == :omit ? 'left silent' : 'played backwards'}",
            read: -> { instance_variable_get(ivar) || 0.0 }, write: ->(v) { instance_variable_set(ivar, v > 0 ? v : nil) }
        end
        param :repeat, -> { (1..16).at(1) }, role: :tone, deliver: true, place: [:repeat], description: 'Times each unit plays', write: ->(v) { @repeat = v.round.clamp(1, 16) }
        param :multiply, -> { (1..16).at(1) }, role: :pitch, deliver: true, place: [:multiply], description: 'Cycles in the time of one (its pitch times this)',
          read: -> { @multiply unless @harmonics || @divide > 1 }, write: ->(v) { @multiply = v.round.clamp(1, 16) }
        param :quirk, -> { (0.1..8.0).at(1.0) }, role: :shape, curve: :exp, deliver: true, description: 'Power each unit is raised to', write: ->(v) { @quirk = v }
        param :band_low, -> { (20.0.hz..20000.0.hz).at(80.0.hz) }, role: :tone, deliver: true, place: [:band], description: 'Units lower than this are silent',
          read: -> { @band && @band[0] > 0 ? @band[0] : nil }, write: ->(v) { @band = [v, @band[1]] }
        param :band_high, -> { (20.0.hz..20000.0.hz).at(400.0.hz) }, role: :tone, deliver: true, place: [:band], description: 'Units higher than this are silent',
          read: -> { @band && @band[1].finite? ? @band[1] : nil }, write: ->(v) { @band = [@band[0], v] }
        param :envelope_units, -> { (1..32).at(4) }, role: :time, deliver: true, place: [:envelope_units], description: 'Units in a rise or fall', read: -> { @envelope_units if @envelope }, write: ->(v) { @envelope_units = v.round.clamp(1, 32) }
        option :substitute, -> { WAVEFORMS }, role: :tone, description: 'The wave put in place of each unit', read: -> { @substitute if @substitute.is_a?(Symbol) }, write: ->(w) { @substitute = w }
        option :envelope, -> { ENVELOPES }, role: :shape, description: 'How levels move across the units', write: ->(e) { @envelope = e }
        exempt :seed, 'a new seed is a new take'
        exempt :harmonics, 'a list of amplitudes: data'
        exempt :detect, 'a signal'
        exempt :omit_every, :reverse_every, 'one of every n, or a of every b: a pair, not a number'

        # Call +c+ with its counts whole and its band, for printing
        # (Session::Container).  (A band turned upside down passes nothing,
        # and the call takes none: a line says it.)
        def print_setting_call(c, values)
          return nil unless c.name == :wavesets
          kwargs = c.kwargs.dup
          { repeat: 1, multiply: 1, envelope_units: 4 }.each { |k, default|
            v = values[k]&.round
            kwargs[k] = v if v && v != (c.kwargs[k] || default)
          }
          if (r = c.kwargs[:band]).is_a?(Range)
            was = %i[band_low band_high].map { |n| cell_of(n)&.cell&.written }
            fit_pair(values, :band_low, :band_high, *was) { |lo, hi| lo.nil? || hi.nil? || lo < hi }
            low = turned_value(values, :band_low)
            high = turned_value(values, :band_high)
            kwargs[:band] = (low || r.begin)..(high || r.end) if low || high
          end
          c.dup.tap { |d| d.kwargs = kwargs }
        end

        # Envelopes for +envelope+.
        ENVELOPES = %i[rise fall trough peak].freeze

        # Extra latency beyond the longest unit (samples), for crossings
        # known after their hysteresis.
        MARGIN = 64

        # The ring buffers' size in samples.
        CAPACITY = 1 << 19

        # Units in flight at once (the pool reused round robin).
        POOL = 256

        # The most units a replace or shuffle window holds.
        MAX_WINDOW = 64

        # One unit: input samples a...b, crossing times t0..t1, and the
        # span its shape is read from (the unit itself unless replaced).
        Unit = Struct.new(:a, :b, :t0, :t1, :src_a, :src_b)

        # Settings by name (see the class description).
        attr_reader :input, :repeat, :shuffle, :shuffle_span, :shuffle_max, :average, :substitute, :multiply, :divide,
          :harmonics, :replace, :quirk, :band, :envelope, :envelope_units, :interpolate,
          :omit_every, :omit_chance, :reverse_every, :reverse_chance,
          :group, :min, :max, :hysteresis, :seed, :latency

        # See the class description.
        def initialize(input, repeat: 1, omit_every: nil, omit_chance: nil, reverse_every: nil, reverse_chance: nil,
            shuffle: 1, shuffle_span: 0.025, shuffle_max: 0.012, average: 1, substitute: nil, multiply: 1, divide: 1,
            harmonics: nil, replace: 1, quirk: nil, band: nil, envelope: nil, envelope_units: 4, interpolate: false,
            group: 1, min: 0, max: 0.04, hysteresis: SignalEvents::Detector::HYSTERESIS, detect: nil, stretch: false,
            seed: nil, sample_rate: nil)
          raise ArgumentError, "Wavesets input must be a graph node (got #{input.inspect})" unless input.respond_to?(:sample)

          @input = input.get_sampler
          @detect = detect.nil? ? nil : detect.get_sampler
          @sample_rate = (sample_rate || input.sample_rate).to_f

          @repeat = count(repeat, :repeat)
          @shuffle = count(shuffle, :shuffle)
          @average = count(average, :average)
          @multiply = count(multiply, :multiply)
          @divide = count(divide, :divide)
          @group = count(group, :group)
          @replace = count(replace, :replace)
          @envelope_units = count(envelope_units, :envelope_units)
          raise ArgumentError, "Wavesets shuffle must be at most #{MAX_WINDOW}" if @shuffle > MAX_WINDOW
          raise ArgumentError, "Wavesets replace must be at most #{MAX_WINDOW}" if @replace > MAX_WINDOW
          raise ArgumentError, "Wavesets average must be at most #{MAX_WINDOW}" if @average > MAX_WINDOW
          raise ArgumentError, 'Wavesets: give multiply or divide, not both' if @multiply > 1 && @divide > 1
          @omit_every = every(omit_every, :omit_every)
          @omit_chance = chance(omit_chance, :omit_chance)
          @reverse_every = every(reverse_every, :reverse_every)
          @reverse_chance = chance(reverse_chance, :reverse_chance)
          @substitute = waveform(substitute)
          @harmonics = harmonic_list(harmonics)
          raise ArgumentError, 'Wavesets: give harmonics or multiply/divide, not both' if @harmonics && (@multiply > 1 || @divide > 1)
          @quirk = quirk.nil? ? nil : positive(quirk, :quirk)
          @band = band_range(band)
          @envelope = envelope.nil? ? nil : envelope
          if @envelope && !ENVELOPES.include?(@envelope)
            raise ArgumentError, "Wavesets envelope must be one of #{ENVELOPES.map(&:inspect).join(', ')} (got #{envelope.inspect})"
          end
          @interpolate = !!GraphNode.build_setting(interpolate)
          hysteresis = GraphNode.build_setting(hysteresis)
          @hysteresis = Decibels.gain_of(hysteresis, 'Wavesets hysteresis', zero: true)
          @stretch = !!stretch

          @min = min
          @max = max
          @shuffle_span = shuffle_span
          @shuffle_max = shuffle_max
          @min_len = length_samples(min)
          @max_len = length_samples(max)
          @span_len = length_samples(shuffle_span)
          @shuffle_max_len = length_samples(shuffle_max)
          raise ArgumentError, "Wavesets max must be at least 2 samples (got #{max.inspect})" if @max_len < 2
          raise ArgumentError, "Wavesets min (#{min.inspect}) must be below max (#{max.inspect})" if @min_len >= @max_len

          @seed = seed.nil? ? MB::Sound.next_seed : Integer(seed)
          @dice = Generative::Dice.new(@seed)

          unit = @group * @max_len
          @latency = if @stretch
            0
          else
            unit + MARGIN +
              (@replace > 1 ? @replace * unit : 0) +
              (@shuffle > 1 ? @span_len : 0) +
              (@interpolate ? unit : 0)
          end
          stretch_len = MB::M.max(@divide, 1) * @repeat
          if 2 * (@latency + unit * (stretch_len + 2) + (@average + 2) * unit) > CAPACITY
            raise ArgumentError, "Wavesets settings need more than #{CAPACITY} samples of buffer (lower max, group, shuffle, replace, average, or repeat)"
          end

          @node_type_name = 'Wavesets'
          @buf = nil
          @det_times = []
          @det_knowns = []
          @sink = CrossingSink.new(@det_times, @det_knowns)
          reset
        end

        # Collects upward crossings from the detector (times and the input
        # sample each became known).
        class CrossingSink
          def initialize(times, knowns)
            @times = times
            @knowns = knowns
          end

          def signal_event(kind, n, _idx, t, _value, _amplitude, _slope, _accel)
            return unless kind == :up
            @times << t
            @knowns << n
          end
        end

        # Restarts segmenting and empties the buffers.
        def reset
          @in = Numo::SFloat.zeros(CAPACITY) # (the input's precision; copied without views)
          @out = Numo::DFloat.zeros(CAPACITY)
          @mask = CAPACITY - 1
          @in_n = 0           # input samples received
          @w = 0              # output samples written (output timeline, before latency)
          @r = 0              # output samples read
          @detector = SignalEvents::Detector.new(@sink, hysteresis: @hysteresis, sample_rate: @sample_rate)
          @det_times.clear
          @det_knowns.clear
          @b_prev = 0         # the current waveset's first sample
          @unit_b = 0         # the current unit's first sample and time
          @unit_t = 0.0
          @unit_sets = 0      # wavesets in the current unit
          @unit_index = 0     # units processed
          @pool = Array.new(POOL) { Unit.new(0, 0, 0.0, 0.0, 0, 0) }
          @pool_i = 0
          @replace_win = []
          @shuffle_win = []
          @shuffle_win_len = 0
          @shuffle_index = 0
          @order = Array.new(MAX_WINDOW, 0)
          @keys = Array.new(MAX_WINDOW, 0.0)
          @pending = nil      # a unit waiting for the next (interpolate)
          @history = []       # recent units, for +average+ (their spans in the input ring)
          @run_pos = 0        # the unit's place in its envelope run
          @nominal = 0        # the input position of the next unit through the pipeline
          @ended = false
          @in_end = nil
          @stats = { wavesets: 0, units: 0, dropped: 0, forced: 0 }
          self
        end

        # Counts so far (wavesets found, units processed, units dropped to
        # keep time, wavesets cut at +max+).
        def stats
          @stats.dup
        end

        def sample(count)
          if @stretch
            while !@ended && @w < @r + count
              pull(MB::M.max(count, 512))
            end
            avail = @w - @r
          else
            pull(count) unless @ended
            avail = @ended ? MB::M.max(@w, @in_end) + @latency - @r : count
          end

          return nil if avail <= 0
          n = MB::M.min(count, avail)
          @buf = Numo::SFloat.zeros(n) if @buf.nil? || @buf.length != n
          read_out(@buf, n)
          @r += n
          @buf
        end

        def sources
          @detect ? { input: @input, detect: @detect } : { input: @input }
        end

        def to_s
          ops = []
          ops << "replace #{@replace}" if @replace > 1
          ops << "shuffle #{@shuffle}" if @shuffle > 1
          ops << "omit" if @omit_every || @omit_chance
          ops << "band" if @band
          ops << "average #{@average}" if @average > 1
          ops << "substitute #{@substitute.is_a?(Symbol) ? @substitute : 'table'}" if @substitute
          ops << "quirk #{@quirk}" if @quirk
          ops << "harmonics" if @harmonics
          ops << "multiply #{@multiply}" if @multiply > 1
          ops << "divide #{@divide}" if @divide > 1
          ops << "reverse" if @reverse_every || @reverse_chance
          ops << "envelope #{@envelope}" if @envelope
          ops << "repeat #{@repeat}" if @repeat > 1
          ops << "group #{@group}" if @group > 1
          "Wavesets #{ops.empty? ? 'pass' : ops.join(', ')}"
        end

        private

        def length_samples(len)
          Integer(Length.samples(GraphNode.build_setting(len), sample_rate: @sample_rate).round)
        end

        def count(v, name)
          v = GraphNode.build_setting(v)
          raise ArgumentError, "Wavesets #{name} must be a whole number >= 1 (got #{v.inspect})" unless v.is_a?(Integer) && v >= 1
          v
        end

        def positive(v, name)
          v = GraphNode.build_setting(v)
          raise ArgumentError, "Wavesets #{name} must be a number above 0 (got #{v.inspect})" unless v.is_a?(Numeric) && v.real? && v > 0
          v.to_f
        end

        # nil, or [a, b] (the last a units of every b).
        def every(v, name)
          v = GraphNode.build_setting(v)
          return nil if v.nil? || v == false
          v = v.map { |x| GraphNode.build_setting(x) } if v.is_a?(Array) # (params in a graph document)
          a, b = v.is_a?(Array) ? v : [1, v]
          unless a.is_a?(Integer) && b.is_a?(Integer) && b >= 1 && a >= 1 && a <= b && (!v.is_a?(Array) || v.length == 2)
            raise ArgumentError, "Wavesets #{name} is a whole number n (one unit of every n) or [a, b] (a units of every b; got #{v.inspect})"
          end
          [a, b].freeze
        end

        # nil, or a probability above 0.
        def chance(v, name)
          v = GraphNode.build_setting(v)
          return nil if v.nil? || v == false || v == 0
          unless v.is_a?(Numeric) && v.real? && v > 0 && v <= 1
            raise ArgumentError, "Wavesets #{name} is a probability from 0 to 1 (got #{v.inspect})"
          end
          v.to_f
        end

        def waveform(v)
          return nil if v.nil? || v == false
          return v if WAVEFORMS.include?(v)
          return Numo::DFloat.cast(v) if v.is_a?(Numo::NArray) && v.ndim == 1 && v.length >= 2
          raise ArgumentError, "Wavesets substitute must be one of #{WAVEFORMS.map(&:inspect).join(', ')} or a Numo array of one cycle (got #{v.inspect})"
        end

        # nil, or the amplitudes (Floats), scaled down so they sum to at
        # most 1 in magnitude.
        def harmonic_list(v)
          return nil if v.nil?
          v = v.map { |a| GraphNode.build_setting(a) } if v.is_a?(Array) # (params in a graph document)
          unless v.is_a?(Array) && !v.empty? && v.all? { |a| a.is_a?(Numeric) && a.real? }
            raise ArgumentError, "Wavesets harmonics is an Array of amplitudes for the unit and its harmonics, e.g. [1, 0.5, 0.25] (got #{v.inspect})"
          end
          total = v.sum { |a| a.abs.to_f }
          raise ArgumentError, 'Wavesets harmonics needs a nonzero amplitude' if total == 0
          scale = total > 1 ? 1.0 / total : 1.0
          v.map { |a| a.to_f * scale }.freeze
        end

        # nil, or [lo, hi] in Hz.
        def band_range(v)
          return nil if v.nil?
          raise ArgumentError, "Wavesets band is a Range of frequencies, e.g. 80..400 or 80.hz..400.hz (got #{v.inspect})" unless v.is_a?(Range)
          lo = hz(v.begin)
          hi = hz(v.end)
          raise ArgumentError, "Wavesets band must go up (got #{v.inspect})" unless lo.nil? || hi.nil? || lo < hi
          [lo || 0.0, hi || Float::INFINITY].freeze
        end

        def hz(v)
          v = GraphNode.build_setting(v)
          return nil if v.nil?
          v = v.frequency if v.respond_to?(:frequency) && !v.is_a?(Numeric)
          raise ArgumentError, "Wavesets band ends are frequencies (got #{v.inspect})" unless v.is_a?(Numeric) && v.real? && v >= 0
          v.to_f
        end

        # True if [a, b] or the chance picks unit +i+ (+key+ separates the
        # random draws of different operations).
        def pick?(every, chance, key, i)
          if every
            a, b = every
            return true if (i % b) >= b - a
          end
          chance ? @dice.rand(key, i) < chance : false
        end

        # Reads +count+ input samples (fewer at its end), segments them, and
        # processes every unit completed.
        def pull(count)
          data = @input.sample(count)
          n = data.nil? ? 0 : data.length
          det = nil
          if @detect && n > 0
            det = @detect.sample(n)
            if det.nil? || det.length < n
              n = det.nil? ? 0 : det.length
            end
          end

          if n > 0
            data = data.real if data.is_a?(Numo::SComplex) || data.is_a?(Numo::DComplex)
            start = @in_n & @mask
            if start + n <= CAPACITY
              Kernels.copy_range(@in, start, data, 0, n) || (@in[start...(start + n)] = n == data.length ? data : data[0...n])
            else
              first = CAPACITY - start
              Kernels.copy_range(@in, start, data, 0, first) || (@in[start...CAPACITY] = data[0...first])
              Kernels.copy_range(@in, 0, data, first, n - first) || (@in[0...(n - first)] = data[first...n])
            end
            @in_n += n

            @det_times.clear
            @det_knowns.clear
            src = det || data
            @detector.run(src, n)
            segment(@in_n)
          end

          finish if n < count
        end

        # Turns the crossings found (and +max+ cuts) into wavesets up to
        # scan position +limit+.
        def segment(limit)
          times = @det_times
          j = 0
          while j < times.length
            force_until(@det_knowns[j])
            t = times[j]
            b = t.ceil
            boundary(b, t) if b > @b_prev && b - @b_prev >= @min_len
            j += 1
          end
          force_until(limit)
        end

        # Cuts wavesets at +max+ while that comes before sample +known+.
        def force_until(known)
          while @b_prev + @max_len < known
            b = @b_prev + @max_len
            @stats[:forced] += 1
            boundary(b, b.to_f)
          end
        end

        # A waveset ends at sample +b+ (crossing time +t+).
        def boundary(b, t)
          @stats[:wavesets] += 1
          @b_prev = b
          @unit_sets += 1
          return if @unit_sets < @group
          unit_done(@unit_b, b, @unit_t, t)
          @unit_b = b
          @unit_t = t
          @unit_sets = 0
        end

        def finish
          return if @ended
          @ended = true
          @in_end = @in_n
          if @in_n > @unit_b
            unit_done(@unit_b, @in_n, @unit_t, @in_n.to_f)
            @unit_b = @in_n
          end
          flush_replace
          flush_shuffle
          if @pending
            u = @pending
            @pending = nil
            process(u, nil)
          end
        end

        # A unit of input samples a...b (times t0..t1) is complete.
        def unit_done(a, b, t0, t1)
          return if b <= a
          @stats[:units] += 1
          u = @pool[@pool_i]
          @pool_i = (@pool_i + 1) % POOL
          u.a = a
          u.b = b
          u.t0 = t0
          u.t1 = t1
          u.src_a = a
          u.src_b = b
          if @replace > 1
            @replace_win << u
            flush_replace if @replace_win.length >= @replace
          else
            to_shuffle(u)
          end
        end

        # The loudest unit of the window lends its shape to every unit in it.
        def flush_replace
          win = @replace_win
          return if win.empty?
          best = nil
          best_peak = -1.0
          win.each do |u|
            p = peak(u.a, u.b)
            if p > best_peak
              best_peak = p
              best = u
            end
          end
          ba = best.a
          bb = best.b
          win.each do |u|
            u.src_a = ba
            u.src_b = bb
            to_shuffle(u)
          end
          win.clear
        end

        def to_shuffle(u)
          return to_interp(u) if @shuffle <= 1

          len = u.b - u.a
          if len > @shuffle_max_len
            # (a long unit stays in place: the window before it plays first)
            flush_shuffle
            return to_interp(u)
          end
          flush_shuffle if @shuffle_win_len + len > @span_len && !@shuffle_win.empty?
          @shuffle_win << u
          @shuffle_win_len += len
          flush_shuffle if @shuffle_win.length >= @shuffle
        end

        def flush_shuffle
          win = @shuffle_win
          return if win.empty?
          k = win.length
          keys = @keys
          order = @order
          i = 0
          while i < k
            keys[i] = @dice.rand(:shuffle, @shuffle_index, i)
            order[i] = i
            i += 1
          end
          @shuffle_index += 1
          # (insertion sort by key: no Array per window)
          i = 1
          while i < k
            j = i
            while j > 0 && keys[order[j - 1]] > keys[order[j]]
              order[j - 1], order[j] = order[j], order[j - 1]
              j -= 1
            end
            i += 1
          end
          i = 0
          while i < k
            to_interp(win[order[i]])
            i += 1
          end
          win.clear
          @shuffle_win_len = 0
        end

        def to_interp(u)
          return process(u, nil) unless @interpolate
          if @pending
            prev = @pending
            @pending = u
            process(prev, u)
          else
            @pending = u
          end
        end

        # The largest magnitude of input samples a...b.
        def peak(a, b)
          m = 0.0
          k = a
          inb = @in
          mask = @mask
          while k < b
            v = inb[k & mask].abs
            m = v if v > m
            k += 1
          end
          m
        end

        # The shape of span a...b read at fraction +p+ (0...1) of its length.
        def read_span(a, b, p)
          len = b - a
          pos = p * len
          i0 = pos.floor
          f = pos - i0
          i0 = len - 1 if i0 > len - 1
          i1 = i0 + 1 > len - 1 ? len - 1 : i0 + 1
          y0 = @in[(a + i0) & @mask]
          return y0 if f == 0
          y0 + (@in[(a + i1) & @mask] - y0) * f
        end

        # The unit's shape at fraction +p+ before the output operations:
        # the averaged or plain source shape, substituted or quirked.
        def shape(u, p, pk)
          v = if @average > 1 && @history.length > 1
            sum = 0.0
            @history.each { |h| sum += read_span(h.src_a, h.src_b, p) }
            sum / @history.length
          else
            read_span(u.src_a, u.src_b, p)
          end

          if @substitute
            span = u.t1 - u.t0
            n = u.b - u.a
            span = n.to_f if span <= 0
            ph = (u.a + p * n - u.t0) / span
            ph -= ph.floor
            v = pk * wave(@substitute, ph)
          end

          if @quirk && pk > 0
            m = v.abs / pk
            v = (v < 0 ? -pk : pk) * m**@quirk
          end
          v
        end

        def wave(wf, ph)
          case wf
          when :sine then Math.sin(2.0 * Math::PI * ph)
          when :triangle then ph < 0.25 ? 4.0 * ph : (ph < 0.75 ? 2.0 - 4.0 * ph : 4.0 * ph - 4.0)
          when :square then ph < 0.5 ? 1.0 : -1.0
          when :saw then ph < 0.5 ? 2.0 * ph : 2.0 * ph - 2.0
          else
            pos = ph * wf.length
            i0 = pos.floor
            f = pos - i0
            wf[i0 % wf.length] * (1.0 - f) + wf[(i0 + 1) % wf.length] * f
          end
        end

        # The unit's value at fraction +p+ after harmonics or multiply.
        def multiplied(u, p, pk)
          if @harmonics
            sum = 0.0
            h = 0
            while h < @harmonics.length
              a = @harmonics[h]
              if a != 0
                q = p * (h + 1)
                sum += a * shape(u, q - q.floor, pk)
              end
              h += 1
            end
            sum
          elsif @multiply > 1
            q = p * @multiply
            shape(u, q - q.floor, pk)
          else
            shape(u, p, pk)
          end
        end

        # Runs the operations on one unit (+nxt+: the next one, for
        # interpolate) and writes it to the output.
        def process(u, nxt)
          a = u.a
          n = u.b - a
          return if n <= 0
          s = @nominal
          @nominal += n
          i = @unit_index
          @unit_index += 1

          if @average > 1
            @history << u
            @history.shift while @history.length > @average
          end

          run_pos = @run_pos
          @run_pos = (run_pos + 1) % @envelope_units

          if !@stretch && @w >= s + n
            @stats[:dropped] += 1
            return
          end

          omit = pick?(@omit_every, @omit_chance, :omit, i)
          if !omit && @band
            f = @group * @sample_rate / n
            omit = f < @band[0] || f > @band[1]
          end
          out_len = n * @divide
          if omit
            write_zeros(out_len * @repeat)
            return
          end

          pk = @substitute || @quirk ? peak(u.src_a, u.src_b) : 0.0
          npk = nxt && @interpolate && (@substitute || @quirk) ? peak(nxt.src_a, nxt.src_b) : 0.0
          rev = pick?(@reverse_every, @reverse_chance, :reverse, i)
          env = @envelope
          eu = @envelope_units.to_f

          out = @out
          mask = @mask
          rep = 0
          while rep < @repeat
            wn = nxt && @interpolate ? rep.to_f / @repeat : 0.0
            w = @w
            k = 0
            while k < out_len
              p = (rev ? out_len - 1 - k : k).to_f / out_len
              v = multiplied(u, p, pk)
              v = v * (1.0 - wn) + multiplied(nxt, p, npk) * wn if wn > 0
              if env
                e = (run_pos + k.to_f / out_len) / eu
                v *= case env
                     when :rise then e
                     when :fall then 1.0 - e
                     when :trough then (2.0 * e - 1.0).abs
                     else 1.0 - (2.0 * e - 1.0).abs
                     end
              end
              out[(w + k) & mask] = v
              k += 1
            end
            @w = w + out_len
            rep += 1
          end
        end

        def write_zeros(n)
          w = @w
          if n > 0
            start = w & @mask
            if start + n <= CAPACITY
              BufferHelper.fill(@out, 0, start, start + n)
            else
              BufferHelper.fill(@out, 0, start, CAPACITY)
              BufferHelper.fill(@out, 0, 0, n - (CAPACITY - start))
            end
          end
          @w = w + n
        end

        # Fills +buf+ with output samples @r... (zeros where nothing was
        # written: the start of the latency, or after the end).
        def read_out(buf, n)
          lat = @latency
          w = @w
          base = @r - lat
          k = 0
          while k < n
            idx = base + k
            buf[k] = idx >= 0 && idx < w ? @out[idx & @mask] : 0.0
            k += 1
          end
        end
      end
    end
  end
end
