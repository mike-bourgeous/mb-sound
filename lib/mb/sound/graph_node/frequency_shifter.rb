module MB
  module Sound
    module GraphNode
      # A single-sideband frequency shifter (freq-shift-1; the Bode
      # frequency shifter of analog modular systems): every frequency in
      # the input moves by the same number of Hz, up for a positive +hz+ and
      # down for a negative one.  Unlike a pitch shift, which multiplies
      # frequencies and keeps harmonics in tune, a shift adds to them, so a
      # harmonic sound becomes inharmonic (a few Hz: a slow beating chorus
      # against the dry signal; tens to hundreds of Hz: metallic, bell-like
      # partials).
      #
      # The input passes through Filter::HilbertIIR's phase difference
      # network (two chains of six first-order allpasses whose outputs are
      # 90 degrees apart over the audio band) to become an analytic signal,
      # I + jQ, which is multiplied by a quadrature oscillator; the real
      # part, I cos - Q sin, keeps only the upper sideband.  The lower
      # sideband (the mirror image a ring modulator would also make) is
      # what the network's error lets through: under -55 dB from 50 Hz to
      # 15 kHz, about -24 dB at 20 Hz and 20 kHz (design/notes/modulation.md).
      #
      # +hz+ is a number or a node of Hz, read every sample; the oscillator
      # integrates it, so a node may pass through zero and the shift turns
      # around smoothly (through-zero frequency shifting).  +direction+
      # :down shifts by -hz (the lower sideband).  +mix+ (0..1, a number or
      # node) crossfades linearly from the input (0) to the shifted signal
      # (1, the default).  Frequencies shifted past Nyquist fold back down;
      # frequencies shifted below 0 Hz fold back up (as on analog shifters).
      #
      # +dc_block+ (freq-shift-dc-1; default false) highpasses the input
      # before the network: a constant offset would otherwise come out as
      # a tone at the shift (0.1 of DC through a 100 Hz shift: a -17 dBFS
      # 100 Hz tone), and inside feedback loops it would climb each pass.
      # true blocks below DC_CUTOFF (5 Hz, the one-pole highpass #hp1 and
      # #chebyshev use), a number below that many Hz.  The dry part of
      # +mix+ is the blocked input too (one filter, in and out of loops).
      #
      # The kernel is MB::Sound::FastFilter.freq_shift (Ruby mirror
      # .process_ruby); the output is the same at any buffer size.  Ends
      # when the input or a node setting ends.  A plan boundary.
      #
      #     play 110.hz.saw.at(-12.db).freq_shift(7)     # beating, chorus-like with mix: 0.5
      #     play 110.hz.saw.at(-12.db).freq_shift(-150)  # metallic, down
      class FrequencyShifter
        include GraphNode
        include SampleRateHelper
        # (the allpass states and the oscillator's phase move to a rebuilt
        # shifter: #carry_adopt)
        node_traits memory: :short, carry: :adopt

        # The cutoff (Hz) of `dc_block: true`: a one-pole highpass
        # (Filter::SVF :highpass1p), as GraphNode::Chebyshev's DC blocker.
        DC_CUTOFF = Chebyshev::DC_CUTOFF

        # Shift directions: :up adds +hz+, :down subtracts it.
        DIRECTIONS = %i[up down].freeze

        # The settings' declarations (see #params, #param_info).
        PARAMS = {
          hz: MB::Sound::Param.declare(:hz, 0.0, range: -2000.0..2000.0, unit: 'Hz',
            description: 'Shift in Hz: up if positive, down if negative (a node may pass through zero)'),
          mix: MB::Sound::Param.declare(:mix, 1.0, range: 0.0..1.0, description: 'Linear dry/shifted crossfade (1: shifted only)'),
        }.freeze

        include Declared
        param :hz, -> { PARAMS[:hz] }, role: :pitch, place: { nil => 0, :[] => nil }, description: 'Shift in Hz'
        param :mix, -> { PARAMS[:mix] }, role: :mix, place: { nil => :mix, :[] => nil }, description: 'Linear dry/shifted crossfade'
        option :direction, -> { DIRECTIONS }, role: :pitch, place: { nil => :output, :[] => nil }, description: 'Which way hz shifts',
          write: ->(d) { @direction = d; @sign = d == :down ? -1.0 : 1.0 }
        exempt :back, "only a freq_shift with a block shifts back"
        exempt :output, 'the direction by its name in the call'

        # The input node (a sampler branch).
        attr_reader :input

        # :up or :down.
        attr_reader :direction

        # The DC blocker's cutoff in Hz, or nil when off (see the class
        # description).
        attr_reader :dc_block

        # Creates a shifter moving +input+'s frequencies by +hz+ (see the
        # class description; a Pitch is its frequency).
        def initialize(input, hz, direction: :up, mix: 1.0, dc_block: false, sample_rate: nil)
          raise ArgumentError, "Frequency shifter input must be a graph node (got #{input.inspect})" unless input.respond_to?(:sample)
          unless DIRECTIONS.include?(direction)
            raise ArgumentError, "Frequency shifter direction is #{DIRECTIONS.map(&:inspect).join(' or ')} (got #{direction.inspect})"
          end

          @input = input.get_sampler
          @sample_rate = (sample_rate || input.sample_rate).to_f
          @direction = direction
          @sign = direction == :down ? -1.0 : 1.0
          @hz = setting(hz, 'hz')
          @mix = setting(mix, 'mix')
          raise ArgumentError, "Frequency shifter mix is 0..1 (got #{@mix})" if @mix.is_a?(Float) && !(0..1).cover?(@mix)

          @dc_block = self.class.dc_cutoff(dc_block)
          @dc_filter = @dc_block && MB::Sound::Filter::SVF.new(:highpass1p, @sample_rate, @dc_block)
          @dc_buf = nil

          @hilbert = MB::Sound::Filter::HilbertIIR.new(sample_rate: @sample_rate)
          @coeffs = @hilbert.allpass_coefficients
          # (each section's last input and output, the phase, the flush grid count)
          @state = Numo::DFloat.zeros(2 * @coeffs.length + 2)
          @out = nil
          @node_type_name = 'FrequencyShifter'
        end

        def sample(count)
          x = @input.sample(count)
          return nil if x.nil? || x.empty?
          n = x.length

          # (a knob or Constant at rest as the number it holds: Held)
          f = Held.read(@hz, n)
          m = Held.read(@mix, n)
          # (no Arrays, no return from a block: every buffer; dropouts-2)
          return nil if ended_input?(f) || ended_input?(m)
          n = shortest_length(n, f)
          n = shortest_length(n, m)
          x = x[0...n] if x.length > n
          f = trimmed(f, n)
          m = trimmed(m, n)

          x = block_dc(x) if @dc_filter
          @out = Numo::SFloat.zeros(n) if @out.nil? || @out.length != n
          Kernels.freq_shift(@out, x, f, @sign, m, @coeffs, @state, @sample_rate)
        end

        # Feedback loops (GraphNode::FeedbackLoop, Plan::Loop; freq-shift-2):
        # the shifter runs one sample at a time inside a loop
        # (Plan::Loop::Op::FreqShift, the same kernel step as #sample, on
        # this node's state), so `fb.delay(0.25).freq_shift(30)` shifts each
        # repeat once more.  Outside loops the shifter stays a plan
        # boundary.
        def loop_describe(p)
          a = p[@input]
          if @dc_filter
            f = @dc_filter
            a = p.svf(f, a, cutoff: p[f.cutoff], quality: p[f.quality], gain: p[f.gain || 1.0])
          end
          p.freq_shift(self, a, hz: p[@hz], mix: p[@mix])
        end

        # The kernel's settings and state for loop programs: [sign,
        # coefficients (DFloat), state (DFloat, stepped in place), sample
        # rate].
        def loop_kernel_args
          [@sign, @coeffs, @state, @sample_rate]
        end

        # Takes over shifter +old+'s allpass states and phase (Session::Carry's
        # adoption, NodeTraits' +carry+ :adopt), so a rebuilt shifter goes on
        # without a click.  The contents change hands and each state DFloat
        # stays with its node, since a feedback loop's lowered program holds
        # this node's state object (freq-shift-2).
        def carry_adopt(old)
          return unless old.state_size == @state.length
          NodeTraits.swap_contents(@state, old.loop_kernel_args[2])
          old_dc = old.instance_variable_get(:@dc_filter)
          if @dc_filter && old_dc
            NodeTraits.swap_contents(@dc_filter.instance_variable_get(:@state), old_dc.instance_variable_get(:@state))
          end
        end

        # The DC blocker's cutoff in Hz for +value+ (false or nil: off,
        # true: DC_CUTOFF, or a positive number of Hz), or nil when off.
        def self.dc_cutoff(value)
          case value
          when nil, false then nil
          when true then DC_CUTOFF
          when Numeric
            hz = value.to_f
            return hz if value.real? && hz.finite? && hz > 0
            raise ArgumentError, "freq_shift dc_block: is true or a positive cutoff in Hz (got #{value.inspect})"
          else
            raise ArgumentError, "freq_shift dc_block: is true (#{DC_CUTOFF} Hz) or a cutoff in Hz, e.g. dc_block: 20 (got #{value.inspect})"
          end
        end

        # The length of the kernel state (for #carry_adopt).
        def state_size
          @state.length
        end

        # Changes the sample rate, rebuilding the network's coefficients.
        def sample_rate=(rate)
          super
          @hilbert.sample_rate = @sample_rate
          @coeffs = @hilbert.allpass_coefficients
          @dc_filter&.sample_rate = @sample_rate
          self
        end

        def sources
          s = { input: @input }
          s[:hz] = @hz unless @hz.is_a?(Float)
          s[:mix] = @mix unless @mix.is_a?(Float)
          s
        end

        # The settings by name (Traversable#params): numbers, or the nodes
        # given.
        def params
          {
            hz: @hz.is_a?(Float) ? @hz : GraphNode.climb_tee_tree(@hz),
            mix: @mix.is_a?(Float) ? @mix : GraphNode.climb_tee_tree(@mix),
          }
        end

        # #params with their declared ranges (see Traversable#param_info).
        def param_info
          params.to_h { |name, v| [name, Traversable.describe_param(v, param_range(name))] }.freeze
        end

        # The declared range of setting +name+ (PARAMS).
        def param_range(name)
          PARAMS[name]&.range
        end

        # Clears the network's states and restarts the oscillator at phase 0.
        def reset
          @state.fill(0)
          @dc_filter&.reset
          self
        end

        def to_s
          hz = @hz.is_a?(Float) ? "#{MB::M.sigfigs(@hz, 4)} Hz" : 'node Hz'
          mix = @mix.is_a?(Float) ? (@mix == 1 ? '' : ", mix #{MB::M.sigfigs(@mix, 3)}") : ', mix node'
          dc = @dc_block ? ", DC block #{MB::M.sigfigs(@dc_block, 3)} Hz" : ''
          "FrequencyShifter #{@direction} #{hz}#{mix}#{dc}"
        end

        # The Ruby mirror of MB::Sound::FastFilter.freq_shift (same
        # arguments; see ruby_freq_shift in ext/mb/sound/fast_filter): the
        # same double operations in the same order, inputs read as float32
        # values.  Math.sin and Math.cos are libm's, as in C, but a compiler
        # may merge the C calls into one sincos, so specs compare the two
        # within a tolerance.
        def self.process_ruby(out, x, hz, sign, mix, coeffs, state, sample_rate)
          rate = sample_rate.to_f
          raise ArgumentError, 'Sample rate must be positive and finite' unless rate > 0 && rate.finite?
          unless coeffs.is_a?(Numo::DFloat) && coeffs.length >= 2 && coeffs.length <= 32 && coeffs.length.even?
            raise ArgumentError, 'The coefficients must be a contiguous DFloat of 2 to 32 values (two chains of equal length)'
          end
          sections = coeffs.length / 2
          unless state.is_a?(Numo::DFloat) && state.length == 4 * sections + 2
            raise ArgumentError, "The frequency shifter state must be a contiguous DFloat of #{4 * sections + 2} values (four per coefficient pair, the phase, and the flush grid count)"
          end

          n = out.length
          xs = signal_values(x, n)
          hs = signal_values(hz, n)
          ms = signal_values(mix, n)
          cb = coeffs.to_a
          st = state.to_a
          st[4 * sections] = 0.0 unless st[4 * sections] >= 0.0 && st[4 * sections] < 1.0
          fk = st[4 * sections + 1]
          st[4 * sections + 1] = fk >= 0 && fk < Filter::SVF::FLUSH_GRID ? fk.to_i : 0

          step = sign.to_f / rate
          i = 0
          while i < n
            out[i] = step_ruby(st, cb, sections, value_at(xs, i), value_at(hs, i), value_at(ms, i), step)
            i += 1
          end

          state[0...(4 * sections + 1)] = st[0...(4 * sections + 1)]
          state[4 * sections + 1] = st[4 * sections + 1].to_f
          out
        end

        # One sample +xi+ through the phase difference network
        # (mb_hilbert_step in ext/mb/sound/include/mb_freq_shift.h; +st+,
        # +cb+, and +sections+ as for .step_ruby): [I, Q].  Shared with the
        # envelope follower's mirror.
        def self.network_ruby(st, cb, sections, xi)
          u = xi
          j = 0
          while j < sections
            y = cb[j] * (st[sections + j] - u) + st[j]
            st[j] = u
            st[sections + j] = y
            u = y
            j += 1
          end
          re = u

          u = xi
          s0 = 2 * sections
          s1 = 3 * sections
          j = 0
          while j < sections
            y = cb[sections + j] * (st[s1 + j] - u) + st[s0 + j]
            st[s0 + j] = u
            st[s1 + j] = y
            u = y
            j += 1
          end
          [re, u]
        end

        # One sample of the shifter (mb_freq_shift_step in
        # ext/mb/sound/include/mb_freq_shift.h, the same double operations):
        # +st+ is the state as a Ruby Array (4 * +sections+ allpass values,
        # the phase in cycles, the flush grid count as an Integer), changed
        # in place; +cb+ the coefficients (the cosine chain's, then the sine
        # chain's), +xi+ the input, +f+ the shift in Hz (NaN reads as 0), +m+
        # the mix, +step+ the direction over the sample rate.  Returns the
        # output in double.  Shared by .process_ruby and the reverb's mirror
        # (Reverb::Network::RubyKernel).
        def self.step_ruby(st, cb, sections, xi, f, m, step)
          re, im = network_ruby(st, cb, sections, xi)

          phase = st[4 * sections]
          angle = 2.0 * Math::PI * phase
          w = re * Math.cos(angle) - im * Math.sin(angle)
          out = (1.0 - m) * xi + m * w

          f = 0.0 if f.nan?
          phase = phase + f * step
          phase = phase - Finite.floor(phase)
          phase = 0.0 unless phase >= 0.0 && phase < 1.0
          st[4 * sections] = phase

          fk = st[4 * sections + 1] + 1
          if fk >= Filter::SVF::FLUSH_GRID
            fk = 0
            flush = Filter::SVF::FLUSH
            k = 0
            while k < 4 * sections
              v = st[k]
              st[k] = 0.0 if !v.finite? || v.abs < flush
              k += 1
            end
          end
          st[4 * sections + 1] = fk
          out
        end

        # Value +i+ of a signal read by .signal_values.
        def self.value_at(values, i)
          values.is_a?(Array) ? values[i] : values
        end
        private_class_method :value_at

        # A signal input as the kernel reads it: a Float, or an Array of
        # float32 values (real parts of complex inputs).
        def self.signal_values(value, n)
          case value
          when nil then 0.0
          when Numeric then value.to_f
          when Numo::NArray
            raise ArgumentError, 'array length does not match sample buffer length' unless value.length == n
            v = value.is_a?(Numo::SComplex) || value.is_a?(Numo::DComplex) ? value.real : value
            Numo::SFloat.cast(v).to_a
          else
            raise ArgumentError, "Expected a number or NArray (got #{value.class})"
          end
        end
        private_class_method :signal_values

        private

        def setting(value, name)
          # (a Pitch plays as a sine where a node is expected: here it is its frequency)
          value = value.frequency if value.is_a?(MB::Sound::Pitch)
          value = GraphNode.build_setting(value) unless value.respond_to?(:sample)
          return value.to_f if value.is_a?(Numeric) && value.real? && value.finite?
          return value.get_sampler if value.respond_to?(:sample)
          raise ArgumentError, "Frequency shifter #{name} must be a finite number or a node (got #{value.inspect})"
        end

        # +x+ highpassed by the DC blocker, in a buffer of this node's own
        # (the input's buffer may be shared and frozen).
        def block_dc(x)
          n = x.length
          @dc_buf = Numo::SFloat.zeros(n) if @dc_buf.nil? || @dc_buf.length != n
          Kernels.copy(@dc_buf, x.is_a?(Numo::SComplex) || x.is_a?(Numo::DComplex) ? x.real : x)
          @dc_filter.process(@dc_buf.inplace!)
          @dc_buf.not_inplace!
        end

        def ended_input?(v)
          !v.is_a?(Float) && (v.nil? || v.empty?)
        end

        def shortest_length(n, v)
          !v.is_a?(Float) && v.length < n ? v.length : n
        end

        def trimmed(v, n)
          v.is_a?(Float) || v.length == n ? v : v[0...n]
        end
      end

      Kernels.register :freq_shift, c: FastFilter.method(:freq_shift), ruby: FrequencyShifter.method(:process_ruby)
    end
  end
end
