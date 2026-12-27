module MB
  module Sound
    module GraphNode
      class Dynamics
        # A very simple envelope follower: instant rise and exponential
        # decay (peaks fall +decay_db+ every +decay_s+ seconds), as a Filter
        # (`sig.filter(Dynamics::SimpleEnvelopeFollower.new(sample_rate:
        # 48000))`).
        #
        # The maintainer's 2021 code, the base GraphNode#envelope grew from:
        # it runs that one's kernel (FastDynamics.follower) with no attack,
        # so there is one follower.  Values are float32, as sound is.
        class SimpleEnvelopeFollower < MB::Sound::Filter
          # (its level moves to a rebuilt follower: #carry_adopt; effects-4,
          # since the flanger's :jet preset hisses through one per side)
          node_traits memory: :short, carry: :adopt

          attr_reader :decay_db, :decay_s, :decay_per_sample, :sample_rate

          # The kernel's settings: peaks, one channel, linear.
          PARAMS = Numo::DFloat[0, 1, 0].freeze

          # The phase difference network's coefficients, which peaks don't
          # use (one section a chain is the kernel's least).
          NO_NETWORK = Numo::DFloat[0, 0].freeze

          # Initializes a simple envelope follower.  Peaks decay +:decay_db+
          # decibels every +decay_s+ seconds, with the given +:sample_rate+.
          def initialize(sample_rate:, decay_db: -5.0, decay_s: 0.1)
            @decay_db = decay_db.is_a?(Decibels) ? decay_db.db_value : decay_db.to_f
            @decay_s = decay_s.to_f
            self.sample_rate = sample_rate
            reset
          end

          # Keeps the decay time in seconds at a new sample rate.
          def sample_rate=(rate)
            @sample_rate = rate.to_f
            @decay_per_sample = @decay_db.db ** (1.0 / (@decay_s * @sample_rate))
            # (attack, release, and rms in samples: the kernel's factor is
            # exp(-1 / release))
            @times = [0.0, -1.0 / Math.log(@decay_per_sample), 0.0]
          end

          # Session::Carry's adoption (NodeTraits' +carry+ :adopt): true if
          # follower +old+ is a follower (its level fits any decay).
          def carry_fits?(old)
            old.class == self.class
          end

          # Takes over follower +old+'s level (the old one gets this one's).
          def carry_adopt(old)
            NodeTraits.swap_ivars(self, old, ADOPT_IVARS)
          end

          # The running state #carry_adopt swaps.
          ADOPT_IVARS = %i[@state].freeze

          # Resets the envelope to 0, or to the given value.
          def reset(initial_value = 0)
            @state = Numo::DFloat.zeros(EnvelopeFollower::STATES + 2 * NO_NETWORK.length + 1)
            @state[0] = initial_value
          end

          # Processes the given array of samples, updating the state of the
          # envelope along the way.  Supports in-place processing of NArray.
          def process(samples)
            return samples if samples.empty?

            in_place = samples.is_a?(Numo::NArray) && samples.inplace?
            direct = in_place && samples.is_a?(Numo::SFloat) && samples.contiguous?
            out = direct ? samples : Numo::SFloat.zeros(samples.length)
            Kernels.follower([out], [samples.is_a?(Numo::NArray) ? samples : Numo::SFloat.cast(samples)], PARAMS, @times, NO_NETWORK, @state)
            return out if direct || (!in_place && samples.is_a?(Numo::SFloat))
            return samples.class.cast(out) unless in_place

            samples[true] = out
            samples
          end
        end
      end
    end
  end
end
