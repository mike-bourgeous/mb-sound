module MB
  module Sound
    module GraphNode
      class ChannelMixer
        # Pans a mono signal into stereo.  +position+ goes from -1 (left)
        # through 0 (center) to 1 (right); +law+ picks the gain curve (see
        # PanLaws::LAWS).
        #
        # Created with GraphNode#pan on a single-channel node.
        class Pan < ChannelMixer
          include Turns
          channels 1 => 2
          param :position, default: 0, range: -1.0..1.0, role: :mix, place: 0, description: 'Where it sits (-1 left, 1 right)'
          option :law, default: :equal_power, values: PanLaws::LAWS, role: :mix, description: 'How loud it is on the way across'

          def gains_for(position:)
            left, right = PanLaws.gains(option(:law), position)
            [[left], [right]]
          end

          # A moving position: the law's gains (Plan::Op::PanGain) times the
          # input, as Kernels.pan computes them.
          def plan_moving_reason = nil

          def plan_describe_moving(p, terms)
            pos = p[@param_values[:position]]
            [p.pan_gain(pos, self, 0) * terms[0], p.pan_gain(pos, self, 1) * terms[0]]
          end

          private

          # Law numbers for MB::Sound::Kernels.pan.
          FAST_LAWS = { equal_power: 0, linear: 1, minus_4_5db: 2 }.freeze

          # A moving position with single-precision buffers pans in C
          # without allocating (the same values as #gains_for and #mix).
          def mix_params(values, data)
            position = values[:position]
            input = data[0]
            return nil unless position.is_a?(Numo::SFloat) && input.is_a?(Numo::SFloat)

            length = input.length
            if @pan_gains.nil? || @pan_gains[0].length != length
              @pan_gains = Array.new(2) { Numo::SFloat.zeros(length) }
              @pan_rows = @pan_gains.map { |g| [g] }
              # Two sets of outputs alternate, so the last frame's stay
              # valid while a Tee shares them (see ChannelMixer#sample_internal)
              @pan_output_sets = Array.new(2) { Array.new(2) { Numo::SFloat.zeros(length) } }
            end
            @pan_outputs = @pan_output_sets.reverse!.first

            return nil unless MB::Sound::Kernels.pan(FAST_LAWS.fetch(option(:law)), position, input, @pan_gains, @pan_outputs)

            @last_gains = @pan_rows
            @pan_outputs
          end
        end

        # Balances (pans) a stereo signal, as most DAWs' stereo track pan
        # controls do: +position+ from -1 (left) through 0 (center) to 1
        # (right); +law+ picks how (see PanLaws::STEREO_LAWS).  The default
        # :balance keeps the favored side at full level and fades the other
        # out (see PanLaws.balance); ACID's laws (:constant_power,
        # :balance_0db, :balance_3db, :balance_6db, :add_channels) are the
        # alternatives.
        #
        # Created with Channels#balance (and Channels#pan on stereo bundles).
        class Balance < ChannelMixer
          include Turns
          channels 2 => 2
          param :position, default: 0, range: -1.0..1.0, role: :mix, place: 0, description: 'Which side is favored (-1 left, 1 right)'
          option :law, default: :balance, values: PanLaws::STEREO_LAWS, role: :mix, description: 'What the other side does'

          def gains_for(position:)
            PanLaws.stereo(option(:law), position)
          end

          # A moving position: the law's matrix (Plan::Op::PanGain, a cell
          # each) times each channel, each output summed as #mix sums it.
          def plan_moving_reason = nil

          def plan_describe_moving(p, terms)
            pos = p[@param_values[:position]]
            gain = ->(cell) { p.pan_gain(pos, self, cell, stereo: true) * terms[cell % 2] }
            return [gain.(0), gain.(3)] unless option(:law) == :add_channels || turns?(:law)

            [gain.(0) + gain.(1), gain.(2) + gain.(3)]
          end
        end

        # Changes stereo width by scaling the side (L - R) signal: 0 is
        # mono, 1 is unchanged, and larger values are wider.  The mid/side
        # conversion and back collapse into one matrix:
        # L' = L (1 + w) / 2 + R (1 - w) / 2, and the mirror image for R'.
        #
        # Created with Channels#width.
        class Width < ChannelMixer
          include Turns
          channels 2 => 2
          param :amount, default: 1, role: :mix, knob: 0.0..2.0, place: 0, description: 'Stereo width (0 mono, 1 as it is)'

          def gains_for(amount:)
            same, other = Width.gains(amount)
            [[same, other], [other, same]]
          end

          # A side's own gain and the other's at width +amount+ (a number or
          # NArray).
          def self.gains(amount)
            [(amount + 1) * 0.5, (1 - amount) * 0.5]
          end

          # A moving width: its gains (Plan::Op::PanGain) times the channels.
          def plan_moving_reason = nil

          def plan_describe_moving(p, terms)
            amount = p[@param_values[:amount]]
            same, other = [0, 1].map { |side| p.pan_gain(amount, :width, side) }
            [same * terms[0] + other * terms[1], other * terms[0] + same * terms[1]]
          end
        end

        # Converts left/right stereo to mid/side: mid is (L + R) / 2 and side
        # is (L - R) / 2.  See FromMidSide.
        class MidSide < ChannelMixer
          channels 2 => 2

          def gains_for
            [[0.5, 0.5], [0.5, -0.5]]
          end
        end

        # Converts mid/side back to left/right stereo: left is M + S and
        # right is M - S.  See MidSide.
        class FromMidSide < ChannelMixer
          channels 2 => 2

          def gains_for
            [[1, 1], [1, -1]]
          end
        end

        # Swaps the left and right channels.
        class Swap < ChannelMixer
          channels 2 => 2

          def gains_for
            [[0, 1], [1, 0]]
          end
        end

        # Mixes any number of channels into one, averaging them so levels
        # stay the same for correlated channels.
        class Mono < ChannelMixer
          channels :any => 1

          def gains_for
            [Array.new(inputs.length, 1.0 / inputs.length)]
          end

          # For Session::Carry, when this goes on for +old+, a mean of another
          # number of channels: the taps of a multitap that went on start as
          # loud as they were there.
          def carry_from(old)
            level = inputs.length.to_f / old.inputs.length
            return if level == 1

            inputs.each { |i| (t = GraphNode.climb_tee_tree(i)).is_a?(MultitapDelay) && t.carry_level = level }
          end
        end
      end
    end
  end
end
