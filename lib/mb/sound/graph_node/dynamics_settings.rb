module MB
  module Sound
    module GraphNode
      # The live settings of the companders (GraphNode#compress, #expand,
      # #noise_gate, #duck, #swell, #compand; :"drums/compress/threshold"): the
      # times and the mix are read per sample; what shapes the transfer curve
      # (threshold, ratio, knee, range, makeup ...) is handed over once a
      # block, and the node goes on from the gain it has (Dynamics#turn).
      module DynamicsSettings
        # The param lines the companders share.
        module Lines
          private

          def threshold_line(default)
            param :threshold, default, range: -80.db..0.db, tier: :live, role: :level, description: 'Level where it starts to act'
          end

          def knee_line(default) = param(:knee, default, range: 0.0..24.0, role: :shape, description: 'Width of the bend around the threshold in dB (0 a corner)')

          def time_lines(attack:, release:, hold:)
            param :attack, attack, range: 0.0001..1.0, unit: 's', clamp: false, role: :time, description: 'How fast it acts'
            param :release, release, range: 0.001..4.0, unit: 's', clamp: false, role: :time, description: 'How fast it lets go'
            param :hold, hold, range: 0.0..1.0, unit: 's', clamp: false, role: :time, description: 'How long it waits before it lets go'
          end

          def detector_lines
            param :detector, :peak, range: Dynamics::DETECTORS, tier: :switch, role: :tone, description: 'What it measures: peaks, or the power over rms:'
            param :rms, 0.01, range: 0.001..1.0, unit: 's', clamp: false, role: :time, description: 'Averaging time of detector: :rms'
            param :link, true, tier: :swap, description: 'One gain for every channel'
            param :lookahead, 0.0, range: 0.0..0.05, unit: 's', tier: :swap, role: :time, description: 'How far it looks ahead (delays the sound as long)'
          end

          def makeup_line = param(:makeup, 0.db, range: -24.db..36.db, role: :level, description: 'Level added after')
          def mix_line = param(:mix, 1.0, range: 0.0..1.0, role: :mix, description: 'Dry/wet crossfade (below 1: parallel)')
        end

        # Makes +cells+' compander on +input+: +fixed+ are Dynamics.new's
        # arguments that no turn changes (the live times among them), +values+
        # the settings handed over once a block, by name; the block gives the
        # rest of the arguments for them ({ transfer:, makeup:, ... }).
        def self.compander(input, cells, fixed, values)
          node = Dynamics.new(input.outputs, **fixed, **yield(values))
          values.each do |name, value|
            cells.hand(name, value) { |v|
              was = values[name]
              begin
                values[name] = v
                node.turn(**yield(values))
              rescue StandardError
                values[name] = was
                raise
              end
            }
          end
          cells.built(node.channel_count == 1 ? node.outputs[0] : node)
        end

        # The section's output over +node+, whose settings +values+ (numbers and
        # nodes by name) are handed to its #turn, all of them each time.
        def self.turning(node, cells, values)
          values.each do |name, value|
            cells.hand_time(name, value) { |v|
              was = values[name]
              begin
                node.turn(**values, name => v)
                values[name] = v
              rescue StandardError
                node.turn(**values, name => was)
                raise
              end
            }
          end
          cells.built(node.channel_count == 1 ? node.outputs[0] : node)
        end

        # The nodes of sidechain +side+ (a node, a bundle, or several), named
        # where the input's are.
        def self.side(cells, side)
          Array(side).each { |n| EffectSection.channels(n).each { |x| cells.beside(x) } } unless side.nil? || side.is_a?(Symbol)
          side
        end

        # :"x/compress".
        module Compress
          extend MB::Sound::Presettable
          extend Lines
          threshold_line(-20.db)
          param :ratio, 4.0, range: 1.0..100.0, curve: :exp, role: :level, description: 'dB in for each dB out above the threshold'
          knee_line(6.0)
          time_lines(attack: 0.005, release: 0.1, hold: 0.0)
          makeup_line
          param :auto_makeup, false, range: [false, true], tier: :switch, role: :level, description: 'Makes up the gain the curve takes at -18 dB'
          mix_line
          param :upward_threshold, nil, range: -80.db..-6.db, role: :level, description: 'Level below which it raises quiet sounds'
          param :upward_ratio, 2.0, range: 1.0..20.0, curve: :exp, role: :level, description: 'dB in for each dB out below upward_threshold'
          param :upward_attack, 0.001, range: 0.0001..1.0, unit: 's', clamp: false, role: :time, description: 'How fast the upward gain falls'
          param :max_gain, 24.db, range: 0.db..48.db, role: :level, description: 'Most gain of the upward side'
          detector_lines
        end

        # :"x/expand".
        module Expand
          extend MB::Sound::Presettable
          extend Lines
          threshold_line(-40.db)
          param :ratio, 2.0, range: 1.0..100.0, curve: :exp, role: :level, description: 'dB out for each dB in below the threshold'
          knee_line(6.0)
          param :range, -40.db, range: -120.db..0.db, role: :level, description: 'The most it turns down'
          time_lines(attack: 0.001, release: 0.1, hold: 0.0)
          makeup_line
          mix_line
          detector_lines
        end

        # :"x/noise_gate".
        module NoiseGate
          extend MB::Sound::Presettable
          extend Lines
          threshold_line(-50.db)
          param :ratio, 20.0, range: 1.0..100.0, curve: :exp, role: :level, description: 'dB out for each dB in below the threshold'
          knee_line(0.0)
          param :range, -80.db, range: -120.db..0.db, role: :level, description: 'The most it turns down'
          time_lines(attack: 0.0005, release: 0.05, hold: 0.02)
          makeup_line
          mix_line
          detector_lines
        end

        # :"x/duck".
        module Duck
          extend MB::Sound::Presettable
          extend Lines
          param :amount, -18.db, range: -80.db..0.db, either_sign: true, role: :level, description: 'The most it turns down while the sidechain is loud'
          threshold_line(-30.db)
          knee_line(6.0)
          time_lines(attack: 0.001, release: 0.125, hold: 0.02)
          detector_lines
        end

        # :"x/swell".
        module Swell
          extend MB::Sound::Presettable
          extend Lines
          param :amount, 12.db, range: 0.db..36.db, either_sign: true, role: :level, description: 'The most it turns up while the sidechain is loud'
          threshold_line(-30.db)
          knee_line(6.0)
          time_lines(attack: 0.001, release: 0.125, hold: 0.02)
          detector_lines
        end

        # :"x/limit".
        module Limit
          extend MB::Sound::Presettable
          param :ceiling, -1.db, range: -36.db..0.db, role: :level, description: 'The level nothing passes'
          param :release, 0.1, range: 0.001..2.0, unit: 's', clamp: false, role: :time, description: 'How fast it lets go'
          param :lookahead, 0.0015, range: 0.0..0.05, unit: 's', tier: :swap, role: :time, description: 'How far it looks ahead (delays the sound as long)'
          param :true_peak, true, tier: :swap, description: 'Measures the peaks between samples'
          param :link, true, tier: :swap, description: 'One gain for every channel'
        end

        # :"x/transients".
        module Transients
          extend MB::Sound::Presettable
          param :attack, 0.db, range: -24.db..24.db, role: :level, description: 'Level of the attacks'
          param :sustain, 0.db, range: -24.db..24.db, role: :level, description: 'Level of the tails'
          param :attack_time, 0.01, range: 0.001..0.2, unit: 's', clamp: false, role: :time, description: 'How long an attack is'
          param :sustain_time, 0.3, range: 0.01..3.0, unit: 's', clamp: false, role: :time, description: 'How long a tail is'
          param :release, 0.05, range: 0.001..1.0, unit: 's', clamp: false, role: :time, description: 'How fast its level followers fall'
          param :link, true, tier: :swap, description: 'One gain for every channel'
        end

        # :"x/envelope".
        module Follower
          extend MB::Sound::Presettable
          param :attack, 0.005, range: 0.0001..1.0, unit: 's', clamp: false, role: :time, description: 'How fast the level rises'
          param :release, 0.1, range: 0.001..4.0, unit: 's', clamp: false, role: :time, description: 'How fast the level falls'
          param :detector, :peak, range: Dynamics::EnvelopeFollower::DETECTORS, tier: :switch, role: :tone, description: 'What it measures: peaks, power, or the Hilbert magnitude'
          param :rms, 0.01, range: 0.001..1.0, unit: 's', clamp: false, role: :time, description: 'Averaging time of detector: :rms'
          param :link, true, tier: :swap, description: 'One level for every channel'
          param :db, false, tier: :swap, description: 'The level in dB, not linear'
        end

        # :"x/mono_below".
        module MonoBelow
          extend MB::Sound::Presettable
          param :frequency, 120.0, range: 20.0..1000.0, unit: 'Hz', role: :tone, place: 0, description: 'Everything below is mono'
          param :order, 4, tier: :swap, description: 'How steep the split is'
        end

        # :"x/bands/edge[0]".
        module Bands
          extend MB::Sound::Presettable
          param :frequency, 1000.0, range: 20.0..16000.0, unit: 'Hz', role: :tone, each: :edge, description: 'Where two bands meet'
        end

        # :"x/squeeze".
        module Squeeze
          extend MB::Sound::Presettable
          param :frequency, 1000.0, range: 30.0..16000.0, unit: 'Hz', role: :tone, each: :split, description: 'Where two bands meet'
          param :depth, 0.5, range: 0.0..1.0, role: :mix, description: 'How much of the squeezed sound is mixed in'
          param :time, 1.0, range: 0.1..10.0, curve: :exp, role: :time, description: 'Scale on every attack and release'
          param :upward, 1.0, range: 0.0..1.0, role: :level, description: 'How much quiet sounds are raised'
          param :downward, 1.0, range: 0.0..1.0, role: :level, description: 'How much loud sounds are held down'
          param :gain, 0.db, range: -24.db..24.db, role: :level, description: 'Level after'
          param :max_gain, 24.db, range: 0.db..48.db, role: :level, description: 'Most gain of the upward side'
          param :lookahead, 0.002, range: 0.0..0.05, unit: 's', tier: :swap, role: :time, description: 'How far it looks ahead (delays the sound as long)'
          param :auto_makeup, false, tier: :swap, description: 'Makes up all the gain the curves take, not half'
        end

        # :"x/ride".
        module Ride
          extend MB::Sound::Presettable
          param :target, -14.0, range: -36.0..-5.0, role: :level, place: 0, description: 'Loudness it rides to (LUFS)'
          param :range, 9.db, range: 0.db..24.db, either_sign: true, role: :level, description: 'The most it moves from its start, up or down'
          param :down, 3.0, range: 0.1..60.0, role: :time, description: 'Seconds to turn down'
          param :up, 10.0, range: 0.1..60.0, role: :time, description: 'Seconds to turn up'
          param :gate, 10.0, range: 0.0..40.0, role: :level, description: 'Leaves passages this many LU under the program alone'
          param :start, 0.db, range: -24.db..24.db, tier: :note, role: :level, description: 'The gain it starts from'
        end

        # :"x/compand".
        module Compand
          extend MB::Sound::Presettable
          extend Lines
          time_lines(attack: 0.005, release: 0.1, hold: 0.0)
          param :interpolation, :linear, range: %i[linear cubic], tier: :switch, role: :shape, description: 'The curve between its points'
          makeup_line
          param :auto_makeup, false, range: [false, true], tier: :switch, role: :level, description: 'Makes up the gain the curve takes at -18 dB'
          mix_line
          param :min_gain, nil, range: -120.db..0.db, role: :level, description: 'The most it turns down'
          param :max_gain, nil, range: 0.db..48.db, role: :level, description: 'The most it turns up'
          param :upward_attack, nil, range: 0.0001..1.0, unit: 's', clamp: false, role: :time, description: 'How fast gain above 1 falls'
          detector_lines
        end
      end
    end
  end
end
