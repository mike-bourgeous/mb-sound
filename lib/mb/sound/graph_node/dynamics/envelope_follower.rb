module MB
  module Sound
    module GraphNode
      class Dynamics
        # An envelope follower: how loud a sound is at each moment, as a
        # signal that moves anything (DynamicsMethods#envelope).
        #
        # Each sample:
        # 1. The detector reads the sound: :peak (|x|), :rms (the root of a
        #    one-pole mean square over +rms+), or :hilbert (the magnitude of
        #    the analytic signal, Filter::HilbertIIR's network: one sine
        #    reads as one steady number; harmonics beat with each other, so
        #    a saw ripples, and may read above 1).  Linked (default), the
        #    loudest channel's.
        # 2. A held peak rises to it at once and falls over +release+.
        # 3. The level rises to the held peak over +attack+ and falls with
        #    it, so each time moves its own direction only.
        #
        # The output is that level: linear (a full-scale sine is about 1, or
        # 0.71 by :rms), or in dB with +db+ (FLOOR_DB in silence).  Linked it
        # has one channel whatever the input has; unlinked one per channel.
        #
        # Times are one-pole time constants, as the companders' (numbers in
        # seconds, Lengths, Durations, or nodes read every sample).  No
        # latency; the output is the same at any buffer size.  A complex
        # input is read by its magnitude.  Kernel
        # MB::Sound::FastDynamics.follower, exact Ruby mirror .process_ruby.
        # SimpleEnvelopeFollower is the same kernel as a Filter, with no
        # attack and its fall given in dB.
        class EnvelopeFollower < Channels
          include Framed
          # (its levels: #carry_adopt)
          node_traits memory: :short, carry: :adopt

          # What it can measure, in the kernel's order (enum ef_detector).
          DETECTORS = %i[peak rms hilbert].freeze

          # The kernel's states per detector (EF_STATE).
          STATES = 3

          # Levels under this are silence (DYN_FLUSH in fast_dynamics.c).
          FLUSH = 1e-30
          private_constant :FLUSH

          # One level of a follower: of every input channel (linked), or of
          # its own.
          class Output < Dynamics::Output
            node_traits memory: :short

            def initialize(owner:, index:, inputs:)
              super(owner: owner, index: index, input: inputs[0])
              @inputs = inputs
            end

            def sources
              return super if @inputs.length == 1
              @inputs.each_with_index.to_h { |n, i| [:"input_#{i + 1}", n] }.merge(@owner.time_sources)
            end
          end

          # Settings.
          attr_reader :detector, :link, :db

          # Creates a follower of +inputs+ (a node or bundle, or an Array of
          # them).
          def initialize(inputs, attack: 0.005, release: 0.1, detector: :peak, rms: 0.01, link: true, db: false)
            inputs = Array(inputs).flat_map { |n| GraphNode.dynamics_channels(n, 'Envelope follower inputs') }
            raise ArgumentError, 'An envelope follower needs at least one channel' if inputs.empty?

            @inputs = inputs.map(&:get_sampler)
            @sample_rate = @inputs[0].sample_rate.to_f
            @times = { attack: Length::Source.new(attack), release: Length::Source.new(release), rms: Length::Source.new(rms) }
            @link = !!link
            @db = !!db
            self.detector = detector
            @times_list = []
            @sampled = Array.new(frame_channels, false)
            @frame = nil
            @buffer_sets = nil # (Framed.next_buffers)
            @frame_data = Array.new(@inputs.length) # (Framed#next_frame)
            @buffer_index = nil
            @ended = false
            @flushing = false
            @flushed = 0
            @coeffs = network
            reset_state

            super(Array.new(frame_channels) { |i| Output.new(owner: self, index: i, inputs: @link ? @inputs : [@inputs[i]]) })
          end

          # Another detector from the next block on.
          def detector=(detector)
            unless DETECTORS.include?(detector)
              raise ArgumentError, "Detector must be one of #{DETECTORS.map(&:inspect).join(', ')} (got #{detector.inspect})"
            end
            @detector = detector
            @params = Numo::DFloat[DETECTORS.index(detector), @link ? 1 : 0, @db ? 1 : 0]
          end

          # No latency.
          def latency
            0
          end

          # Plan layer: envelope followers stay unfused (see
          # Output#plan_unsupported_reason).
          def plan_unsupported_output(_output)
            'an envelope follower (its kernel is not a plan op yet)'
          end

          # The sidechain (none).
          def sidechain_inputs
            nil
          end

          # The times' nodes, for graph traversal.
          def time_sources
            @times.select { |_, s| s.node? }.transform_values(&:node)
          end

          def sample_rate=(rate)
            @inputs.each { |i| i.sample_rate = rate }
            time_sources.each_value { |s| s.sample_rate = rate if s.respond_to?(:sample_rate=) && s.sample_rate != rate }
            @sample_rate = rate.to_f
            @coeffs = network
          end
          alias at_rate sample_rate=

          # Session::Carry's adoption (NodeTraits' +carry+ :adopt): true if
          # follower +old+ has as many levels and channels.
          def carry_fits?(old)
            old.class == self.class && old.link == @link && old.instance_variable_get(:@state).shape == @state.shape
          end

          # Takes over follower +old+'s levels and ending.
          def carry_adopt(old)
            NodeTraits.swap_ivars(self, old, ADOPT_IVARS)
          end

          ADOPT_IVARS = %i[@state @ended].freeze

          # Back to silence.
          def reset_state
            @state = Numo::DFloat.zeros(frame_channels * STATES + @inputs.length * 2 * @coeffs.length + 2)
            self
          end

          def to_s
            "EnvelopeFollower #{@detector}#{', in dB' if @db}"
          end

          private

          def frame_channels
            @link ? 1 : @inputs.length
          end

          # The phase difference network's coefficients at this rate.
          def network
            MB::Sound::Filter::HilbertIIR.new(sample_rate: @sample_rate).allpass_coefficients
          end

          def process(outs, data, n)
            params = @params
            if data.any? { |d| d.is_a?(Numo::SComplex) || d.is_a?(Numo::DComplex) }
              data.map! { |d| d.is_a?(Numo::SComplex) || d.is_a?(Numo::DComplex) ? d.abs : d }
              # (it is analytic already: its magnitude is what :hilbert is after)
              params = Numo::DFloat[0, @link ? 1 : 0, @db ? 1 : 0] if @detector == :hilbert
            end
            @times_list.clear
            @times.each_value { |s| @times_list << time_signal(s, n) }
            Kernels.follower(outs, data, params, @times_list, @coeffs, @state)
          end

          public

          # The exact Ruby mirror of FastDynamics.follower (same arguments):
          # the same double operations in the same order, inputs read as
          # float32 values.
          def self.process_ruby(outs, ins, params, times, coeffs, state)
            n = outs[0].length
            nch = ins.length
            detector = DETECTORS.fetch(params[0].to_i)
            link = params[1] != 0
            db = params[2] != 0
            ndet = link ? 1 : nch
            raise ArgumentError, "Expected #{ndet} outputs (got #{outs.length})" unless outs.length == ndet
            raise ArgumentError, 'Expected 3 times' unless times.length == 3
            raise ArgumentError, 'The coefficients must be two chains of 1 to 16 values' unless coeffs.length.even? && (2..32).cover?(coeffs.length)

            net = coeffs.length * 2
            count = ndet * STATES + nch * net
            raise ArgumentError, "State must have at least #{count + 2} elements" if state.length < count + 2

            Finite.state!(state)
            if state[count + 1] != params[0].to_i
              state[count + 1] = params[0].to_i
              ndet.times { |d| state[d * STATES + 2] = state[d * STATES + 1] * state[d * STATES + 1] }
              state[(ndet * STATES)...count] = 0
            end
            levels = Array.new(ndet) { |d| state[(d * STATES)...((d + 1) * STATES)].to_a }
            nets = Array.new(nch) { |c| state[(ndet * STATES + c * net)...(ndet * STATES + (c + 1) * net)].to_a }
            grid = Filter::SVF::FLUSH_GRID
            fk = state[count] >= 0 && state[count] < grid ? state[count].to_i : 0
            co = coeffs.to_a
            xs = ins.map { |v| Dynamics.signal_values(v, n) }
            ts = times.map { |v| Dynamics.signal_values(v, n) }
            lv = Array.new(nch, 0.0)

            n.times do |i|
              attack, release, rms = ts.map { |t|
                v = t.is_a?(Array) ? t[i] : t
                v > 0 ? Math.exp(-1.0 / v) : 0.0
              }

              nch.times do |c|
                x = xs[c].is_a?(Array) ? xs[c][i] : xs[c]
                lv[c] = case detector
                        when :hilbert
                          re, im = FrequencyShifter.network_ruby(nets[c], co, co.length / 2, x)
                          Math.sqrt(re * re + im * im)
                        when :rms then x * x
                        else x.abs
                        end
              end

              ndet.times do |d|
                l = 0.0
                (link ? (0...nch) : (d..d)).each { |c| l = lv[c] if lv[c] > l && lv[c].finite? }

                s = levels[d]
                if detector == :rms
                  ms = s[2] * rms + (1.0 - rms) * l
                  ms = 0.0 if ms < FLUSH
                  s[2] = ms
                  l = Math.sqrt(ms)
                end

                p = s[0] * release
                p = l if l > p
                y = s[1]
                y = p > y ? p + (y - p) * attack : p
                p = 0.0 if p < FLUSH
                y = 0.0 if y < FLUSH
                s[0] = p
                s[1] = y
                outs[d][i] = db ? (y > FLOOR_LIN ? 20.0 * Math.log10(y) : FLOOR_DB) : y
              end

              fk += 1
              if fk >= grid
                fk = 0
                nets.each { |s| s.map! { |v| !v.finite? || v.abs < Filter::SVF::FLUSH ? 0.0 : v } }
              end
            end

            state[0...count] = levels.flatten + nets.flatten
            state[count] = fk.to_f
            outs
          end
        end
      end

      Kernels.register :follower, c: FastDynamics.method(:follower), ruby: Dynamics::EnvelopeFollower.method(:process_ruby)
    end
  end
end
