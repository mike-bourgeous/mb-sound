module MB
  module Sound
    module GraphNode
      # Shared by Dust and Drift: a rate given as Hz (a number, a Pitch, or a
      # node of Hz that may move every sample) or as the time between events
      # (a Length such as `2.seconds` or `480.samples`, or a Duration such as
      # `1.beat`, which follows the tempo).
      module TextureRate
        # The settings Dust and Drift share (GraphNode::Declared): the rate
        # where it is Hz (a length between events stays as written), and the
        # ends of the range.
        def self.included(base)
          base.include Declared
          base.param :rate, -> { (0.01.hz..1000.0.hz).at(1.0.hz) }, role: :time, place: 0, description: 'Events a second',
            read: -> { @rate_value || @rate_node }, write: ->(n) { read_rate(n) }
          base.param :low, ->(n) { n.value_bounds.at(n.range.begin) }, role: :level, place: [:range, 0], deliver: true, description: 'Lowest value',
            read: -> { @range.begin }, write: ->(v) { @range = v.to_f..@range.end }
          base.param :high, ->(n) { n.value_bounds.at(n.range.end) }, role: :level, place: [:range, 1], deliver: true, description: 'Highest value',
            read: -> { @range.end }, write: ->(v) { @range = @range.begin..v.to_f }
          base.exempt :seed, 'a new seed is a new take'
        end

        # The lowest and highest value (Dust's impulse heights), a Range.
        attr_reader :range

        # How far a hand moves the ends: -1..1, or past what the code wrote
        # where that is more (200..2000 of a cutoff).
        def value_bounds
          m = [@range.begin.abs, @range.end.abs].max
          m <= 1 ? (-1.0..1.0) : ((@range.begin < 0 || @range.end < 0 ? -2.0 * m : 0.0)..2.0 * m)
        end

        # Call +c+ with the range as it is now (Session::ContainerPrinter).
        def print_setting_call(c, values)
          c.dup.tap { |d| d.kwargs = c.kwargs.merge(range: (values[:low] || @range.begin)..(values[:high] || @range.end)) }
        end

        private

        def init_rate(rate, what)
          @rate = rate
          @rate_value = nil
          @rate_node = nil
          @rate_period = nil

          case rate
          when MB::Sound::Pitch
            f = rate.oscillator_frequency
            f.is_a?(Numeric) ? (@rate_value = f.to_f) : (@rate_node = f.get_sampler)
          when Length::Seconds, Length::Samples, Sequence::Duration
            @rate_period = Length::Source.new(rate)
          when Numeric
            raise ArgumentError, "#{what} rate must be a real number (got #{rate})" unless rate.real?
            @rate_value = rate.to_f
          else
            unless rate.respond_to?(:sample)
              raise ArgumentError, "#{what} rate must be Hz (a number, Pitch, or node) or a length between events (e.g. 2.seconds, 1.beat; got #{rate.inspect})"
            end
            @rate_node = rate.get_sampler
          end
        end

        def read_rate(node)
          @rate_value = nil
          @rate_node = Held.source(node, @sample_rate)
        end

        # +count+ samples of the rate in Hz (a Float or an NArray), or nil
        # once a rate node has ended.
        def rate_hz(count)
          return @rate_value if @rate_value
          return Held.read(@rate_node, count) if @rate_node

          period = @rate_period.samples(count, @sample_rate)
          return nil if period.nil?
          period.is_a?(Numeric) ? @sample_rate / period.to_f : @sample_rate / Numo::DFloat.cast(period)
        end

        def rate_sources
          return { rate: @rate_node } if @rate_node
          return { rate: @rate_period.node } if @rate_period&.node?
          {}
        end

        def rate_text
          return "#{MB::M.sigfigs(@rate_value, 4)} Hz" if @rate_value
          return 'every ' + @rate.to_s if @rate_period
          'node Hz'
        end

        def init_seed(seed)
          @seed = seed.nil? ? MB::Sound.next_seed : Integer(seed)
        end
      end

      # Dust: sparse random single-sample impulses, about +rate+ per second
      # at random times (Poisson-like; SuperCollider's Dust and Dust2), each
      # with a random height spread evenly over +range+ (0..1 by default,
      # -1..1 with +bipolar+).  As triggers they strike resonators and
      # envelopes at random velocities (`dust(3).ping(880, decay: 0.4)`,
      # `adsr(..., trigger: dust(2))`); through a filter they are crackle and
      # rain.
      #
      # Every sample draws one number from a splitmix64 generator seeded with
      # +seed+ (or a sub-seed drawn from MB::Sound's root generator when the
      # node is made; see MB::Sound.seed), so renders repeat and the impulses
      # land on the same samples at any buffer size.  The rate may be a
      # number, a Pitch, a node of Hz moving every sample (a swell of
      # density), or a length between impulses on average (`1.beat`).  Plays
      # until its rate node ends (forever for a fixed rate).
      #
      # +min_gap+ (seconds, a Length, or a Duration) keeps impulses at least
      # that far apart, like a struck object that has to swing back before
      # it can be hit again; the rate stays the average (each allowed
      # sample's chance grows to make up for the time shut out), up to one
      # impulse per gap, where they come like clockwork.
      #
      # C kernel MB::Sound::FastTexture.dust, exact Ruby mirror
      # Dust.process_ruby.
      #
      #     play dust(8).ping(2000, decay: 0.05).at(-6.db)                     # sparse ticks
      #     play dust(400, bipolar: true).filter(:highpass, cutoff: 1500).at(-18.db)  # vinyl crackle
      class Dust
        include GraphNode
        include SampleRateHelper
        include TextureRate
        # (one draw per sample, caught up by sleepers: #catch_up_draws)
        node_traits memory: :short, random: :catch_up_draws

        param :min_gap, -> { (0.0.seconds..5.0.seconds).at(0.0.seconds) }, role: :time, off: 0.0, deliver: true, description: 'Shortest time between impulses',
          read: -> { gap_seconds }, write: ->(v) { @gap = v > 0 ? Length::Source.new(v.to_f) : nil }
        exempt :bipolar, 'where the range starts when none is given'

        # The random seed.
        attr_reader :seed

        # Creates a dust source (see the class description).  +range+ (a
        # Range of numbers) overrides the heights' range; +bipolar+ makes
        # the default -1..1 instead of 0..1.
        def initialize(rate, bipolar: false, range: nil, min_gap: nil, seed: nil, sample_rate: 48000)
          init_rate(rate, 'Dust')
          @min_gap = min_gap
          @gap = nil
          case min_gap
          when nil
          when Numeric
            raise ArgumentError, "Dust min_gap must be a time of 0 or more (got #{min_gap})" unless min_gap.real? && min_gap >= 0 && min_gap.finite?
            @gap = Length::Source.new(min_gap.to_f) if min_gap > 0
          when Length::Seconds, Length::Samples, Sequence::Duration
            @gap = Length::Source.new(min_gap)
          else
            raise ArgumentError, "Dust min_gap must be seconds, a Length (e.g. 120.ms), or a Duration (e.g. 1.n16; got #{min_gap.inspect})"
          end
          range ||= bipolar ? -1.0..1.0 : 0.0..1.0
          unless range.is_a?(Range) && range.begin.is_a?(Numeric) && range.end.is_a?(Numeric)
            raise ArgumentError, "Dust range must be a Range of numbers (got #{range.inspect})"
          end
          @range = range.begin.to_f..range.end.to_f
          init_seed(seed)
          @sample_rate = sample_rate.to_f
          @buf = nil
          @last_rate = nil # (the inputs' last values, for #catch_up_draws)
          @last_gap = nil
          @node_type_name = 'Dust'
          reset
        end

        # Restarts the random sequence from the seed.
        def reset
          @rng = Numo::UInt64[@seed & Tone::MASK64]
          @since = Numo::DFloat[Float::INFINITY]
          self
        end

        def sample(count)
          r = rate_hz(count)
          return nil if r.nil? || (r.is_a?(Numo::NArray) && r.empty?)
          count = r.length if r.is_a?(Numo::NArray)

          gap = @gap ? @gap.samples(count, @sample_rate) : 0
          return nil if gap.nil?

          @buf = Numo::SFloat.zeros(count) if @buf.nil? || @buf.length != count
          @last_rate = NodeTraits.held(r)
          @last_gap = NodeTraits.held(gap)
          Kernels.dust(@buf, r, @rng, @sample_rate, @range.begin, @range.end, gap, @since)
        end

        # The least gap in seconds, or nil where it isn't a fixed time.
        def gap_seconds
          case @min_gap
          when nil then 0.0
          when Sequence::Duration, Length::Samples then nil
          when Length::Seconds then @min_gap.fixed? ? @min_gap.to_r.to_f : nil
          else @min_gap.to_f
          end
        end

        # NodeTraits' catch-up: draws (and drops) +frames+ samples of
        # impulses at the rate and gap last read, so a voice that slept
        # draws what it would have drawn awake (exact while they hold
        # still, as constants do).
        def catch_up_draws(frames)
          return if @last_rate.nil?

          Kernels.dust(NodeTraits.scratch(frames), @last_rate, @rng, @sample_rate, @range.begin, @range.end, @last_gap, @since)
          nil
        end

        # The random stream and the samples since the last impulse (for a
        # graph that replaces this one; Session::Carry).
        # (with the inputs the catch-up holds: see Drift#plan_snapshot)
        def plan_snapshot
          { rng: @rng.dup, since: @since.dup, held: [@last_rate, @last_gap] }
        end

        def plan_restore(snapshot)
          return unless snapshot
          @rng[0..] = snapshot[:rng]
          @since[0..] = snapshot[:since]
          @last_rate, @last_gap = snapshot[:held] if snapshot[:held]
        end

        def sources
          s = rate_sources
          s[:min_gap] = @gap.node if @gap&.node?
          s
        end

        def to_s
          g = @gap ? ", min gap #{@min_gap}" : ''
          "Dust #{rate_text}, #{MB::M.sigfigs(@range.begin, 3)}..#{MB::M.sigfigs(@range.end, 3)}#{g}"
        end

        # The exact Ruby mirror of MB::Sound::FastTexture.dust (same arguments;
        # see ext/mb/sound/fast_texture/fast_texture.c).
        def self.process_ruby(out, rate, rng, sample_rate, lo, hi, gap, since)
          fs = sample_rate.to_f
          raise ArgumentError, 'The sample rate must be positive' unless fs > 0

          n = out.length
          rs = Drift.signal_values(rate, n)
          gs = Drift.signal_values(gap, n)
          seed = [rng[0].to_i]
          lo = lo.to_f
          span = hi.to_f - lo
          s = since[0]

          n.times do |i|
            p = Drift.increment(rs.is_a?(Array) ? rs[i] : rs, fs)
            u = Tone.noise_random(seed)
            g = gs.is_a?(Array) ? gs[i] : gs
            g = 0.0 unless g > 0
            dead = g > 1.0 ? (g.finite? ? g.ceil.to_f : g) - 1.0 : 0.0
            y = 0.0
            s += 1.0
            if s >= g
              q = p
              q = p * dead < 1.0 ? p / (1.0 - p * dead) : 1.0 if dead > 0
              if u < q
                y = lo + span * (u / q)
                s = 0.0
              end
            end
            out[i] = y
          end

          since[0] = s
          rng[0] = seed[0]
          out
        end
      end

      Kernels.register :dust, c: FastTexture.method(:dust), ruby: Dust.method(:process_ruby)
    end
  end
end
