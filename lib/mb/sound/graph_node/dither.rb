module MB
  module Sound
    module GraphNode
      # Dither for the quantizers (#crush, #quantize, #aquantize): random
      # noise added before rounding, so the rounding error becomes hiss
      # instead of tones that follow the sound.  Not a node: a quantizer
      # with +dither:+ holds one of these.
      #
      #     play 110.hz.sine.at(-30.db).crush(bits: 8, dither: 1)      # all hiss
      #     play 110.hz.sine.at(-30.db).crush(bits: 8, dither: 0.5)    # some aliasing left
      #     play 110.hz.sine.at(-30.db).quantize(8.bits, dither: 0.1.hz.lfo.at(0..1))
      #
      # The noise is triangular (two uniform random numbers added; small
      # values are the likeliest) and peaks at +amount+ steps of the
      # quantizer either way.  At 1, a full step, the average error is zero
      # whatever the sound does, so no tone is left in it, and in #crush and
      # #aquantize its power is constant too: that takes a full step, and
      # more only adds hiss (about 5 dB over the undithered error at 1).
      # (The antialiased #quantize averages a little of the hiss away where
      # the sound moves fast: up to 2 dB.)  In between, what
      # is left of the error's strongest tones is (sin(pi a) / (pi a))^2 for
      # an amount of a: -8 dB at 0.5, -21 dB at 0.75.
      #
      # The amount is a number from 0 to 1 or a node (an LFO, a knob, an
      # envelope), read at every sample, or at every held one in a crusher,
      # whose noise steps with the hold.  A node outside 0..1 is limited to
      # it.  At 0 the samples are the undithered quantizer's, bit for bit.
      #
      # The hiss stops with the sound: HOLD seconds after the input falls
      # below -90 dB (or 1/64 of a step, if that is lower) it fades over
      # FADE seconds, and it is back with the next louder sample.  So a
      # crushed drum ends, and a silent voice can sleep.
      #
      # The noise repeats from its seed (+seed:+, or a sub-seed drawn from
      # MB::Sound's generator) and is indexed by time, so it is the same at
      # any buffer size.  The channels of a bundle share the seed but not
      # the noise (#channel=), so the hiss is wide.
      #
      # A dithered #quantize can't run inside a feedback loop or a delay's
      # insert block, where #crush and #aquantize can't either.
      #
      # The kernels are FastLofi.crush and FastClip.shape_dither (mb_dither.h);
      # the exact Ruby mirrors are .crush_ruby and MB::Sound::Shaper.shape_dither_ruby.
      class Dither
        # How long the noise goes on after the input falls silent, and its
        # fade after that (seconds).
        HOLD = 0.02
        FADE = 0.05

        # The input's floor: this, or DEPTH steps if that is lower.
        QUIET = MB::Sound::QuietRun::QUIET
        DEPTH = 1.0 / 64

        # Keeps the noise apart from a crusher's jitter and from noise
        # sources given the same seed, which count from the seed itself.
        SEED_SALT = 0xD17BE4D17BE4D17B

        # How far apart the channels of a bundle count (see #channel=).
        CHANNEL_SALT = 0xA24BAED4963EE407

        # The methods taking +dither:+, for ChannelDispatch.
        METHODS = %i[crush bitcrush quantize aquantize].freeze

        # The amount as a Param record: ranges for the inspector and help.
        PARAM = MB::Sound::Param.declare(:dither, 0.0, range: 0.0..1.0, description: 'Noise before rounding, in steps (1: no tones left in the error)')

        # The amount (0..1): a Float or a node (a sampler branch, or a knob's
        # reader).
        attr_reader :amount

        # The random seed.
        attr_reader :seed

        # The kernels' state: [noise in use, samples since the last loud
        # one] and the random counter.
        attr_reader :state, :rng

        # The options of a dithered call on several channels (+args+ its
        # positional arguments): with one drawn seed for all of them, so the
        # call prints with it (graph documents write a call's seed only if it
        # drew one).  Calls with jitter draw a seed for each channel's hold
        # clock, as without dither, and calls that round nothing draw none.
        def self.channel_options(args, options)
          return options if options[:seed] || !given?(options[:dither]) || (options[:jitter] || 0) != 0
          return options if args[0] == 0 || (options.key?(:bits) && options[:bits].nil?)

          options.merge(seed: MB::Sound.next_seed)
        end

        # True if +amount+ (any +dither:+ value) is something to draw for.
        def self.given?(amount)
          return amount.values.any? { |a| given?(a) } if amount.is_a?(ChannelValues)

          !(amount.nil? || amount == false || (amount.is_a?(Numeric) && amount == 0))
        end

        # A Dither for +amount+ (a number from 0 to 1, a node, true for 1),
        # or nil if there is none (0, nil, or false): then no seed is drawn.
        # +who+ is for errors.
        def self.build(amount, seed, who)
          check(amount, who)
          return nil unless given?(amount)

          new(amount == true ? 1.0 : amount, seed)
        end

        # Raises unless +amount+ is something .build takes.
        def self.check(amount, who)
          ok = case amount
               when nil, true, false then true
               when Numeric then amount.real? && amount >= 0 && amount <= 1
               when Array then false # (Array#sample picks an element)
               else amount.respond_to?(:sample)
               end
          return if ok

          raise ArgumentError, "#{who} dither must be a number from 0 to 1 (1: a full step) or a node (got #{amount.inspect})"
        end

        def initialize(amount, seed)
          @amount = amount.is_a?(Numeric) ? amount.to_f : amount.get_sampler
          @seed = seed.nil? ? MB::Sound.next_seed : Integer(seed)
          @channel = 0
          reset
        end

        # Another amount from the next block on: a node, a knob's reader as it is.
        def amount=(node)
          @amount = node.is_a?(Knob::Reader) ? node : node.get_sampler
        end

        # Gives this dither the noise of channel +index+ of a bundle: the
        # same seed, other numbers (channel 0's are a single channel's).
        # Restarts it.
        def channel=(index)
          @channel = index
          reset
        end

        # Restarts the noise from the seed.
        def reset
          @rng = Numo::UInt64[((@seed ^ SEED_SALT) + @channel * CHANNEL_SALT) & Tone::MASK64]
          @state = Numo::DFloat[0.0, Float::INFINITY]
          self
        end

        # True if the amount is a node.
        def node?
          !@amount.is_a?(Numeric)
        end

        # The amount for the next +count+ samples: the number, or the node's
        # samples (maybe fewer), or nil when the node has ended.
        def read(count)
          return @amount unless node?

          a = @amount.sample(count)
          a.nil? || a.empty? ? nil : a
        end

        # Moves on by the +frames+ samples a voice slept, its input holding
        # its last value (NodeTraits' catch-up): the gate stays open if that
        # was loud.
        def skip(frames)
          @rng[0] = (@rng[0].to_i + frames * Tone::NOISE_GAMMA) & Tone::MASK64
          @state[1] += frames if @state[1] > 0
          nil
        end

        # For Session::Carry and the kernels' check mode.
        def snapshot
          [@state.to_a, @rng[0].to_i]
        end

        def restore(snapshot)
          return unless snapshot

          @state[0..] = snapshot[0]
          @rng[0] = snapshot[1]
        end

        # The amount as a number, or the node given (for params).
        def value
          node? ? GraphNode.climb_tee_tree(@amount) : @amount
        end

        def to_s
          node? ? 'node dither' : "dither #{MB::M.sigfigs(@amount, 3)}"
        end

        # Raises for complex +data+, which a dithered quantizer can't take.
        def self.check_real(data)
          return unless data.is_a?(Numo::SComplex) || data.is_a?(Numo::DComplex)

          raise ArgumentError, "A dithered quantizer can't process complex data (take .real, .imag, or .abs first)"
        end

        # Moves the noise's +state+ (an Array) and +counter+ (an Array of
        # one Integer) on by a sample of magnitude +level+ (mb_dither_tick).
        def self.tick(state, counter, level, step)
          low = step * DEPTH
          low = QUIET unless low < QUIET
          counter[0] = (counter[0] + Tone::NOISE_GAMMA) & Tone::MASK64
          state[1] = level > low ? 0.0 : state[1] + 1.0
        end

        # Takes this sample's random number at +amount+ (mb_dither_draw).
        def self.draw(state, counter, amount, sample_rate)
          a = Numo::SFloat[amount][0]
          a = 1.0 if a > 1.0
          past = state[1] - HOLD * sample_rate
          fade = FADE * sample_rate
          return state[0] = 0.0 if !(a > 0) || past >= fade

          a *= 1.0 - past / fade if past > 0

          z = counter[0]
          z = ((z ^ (z >> 30)) * Tone::NOISE_MIX1) & Tone::MASK64
          z = ((z ^ (z >> 27)) * Tone::NOISE_MIX2) & Tone::MASK64
          z ^= z >> 31
          state[0] = ((z >> 32) * 2.0**-32 + (z & 0xFFFFFFFF) * 2.0**-32 - 1.0) * a
        end

        # Rounds +x+ to a multiple of +step+ with +noise+ (mb_dither_round).
        def self.round(x, noise, step)
          return x unless step > 0 && step.finite?

          x = Numo::SFloat[x + noise * step][0] if noise != 0
          (Numo::SFloat[x] / step).round[0] * step
        end

        # The exact Ruby mirror of MB::Sound::FastLofi.crush (same arguments;
        # see ext/mb/sound/fast_lofi/fast_lofi.c).
        def self.crush_ruby(out, input, rate, step, amount, state, rng, dither_state, dither_rng, sample_rate, jitter, mode)
          fs = sample_rate.to_f
          raise ArgumentError, 'The sample rate must be positive' unless fs > 0

          n = out.length
          held = rate && Numo::SFloat.zeros(n)
          taken = nil
          targets = nil
          if held
            taken = Array.new(n)
            targets = Array.new(n)
            xs = signal(input, n)
            rs = signal(rate, n)
            one = Numo::SFloat.zeros(1)
            n.times do |i|
              taken[i] = state[0] >= 1.0 - Decimator::EDGE
              Decimator.process_ruby(one, xs.is_a?(Array) ? xs[i] : xs, rs.is_a?(Array) ? rs[i] : rs, state, rng, fs, jitter, mode)
              held[i] = one[0]
              targets[i] = state[1].abs
            end
          end

          vs = held ? held.to_a : signal(input, n)
          ss = signal(step, n)
          as = signal(amount, n)
          ds = dither_state.to_a
          counter = [dither_rng[0].to_i]

          n.times do |i|
            v = vs.is_a?(Array) ? vs[i] : Numo::SFloat[vs][0]
            s = Numo::SFloat[ss.is_a?(Array) ? ss[i] : ss][0].abs
            level = v.abs
            level = targets[i] unless !targets || level > targets[i]
            tick(ds, counter, level, s)
            draw(ds, counter, as.is_a?(Array) ? as[i] : as, fs) if !taken || taken[i]
            out[i] = round(v, ds[0], s)
          end

          dither_state[0..] = ds
          dither_rng[0] = counter[0]
          out
        end

        # A signal input as the kernels read it (Decimator.signal_values).
        def self.signal(value, n)
          Decimator.send(:signal_values, value, n)
        end
        private_class_method :signal
      end

      Kernels.register :crush, c: FastLofi.method(:crush), ruby: Dither.method(:crush_ruby)
    end
  end
end
