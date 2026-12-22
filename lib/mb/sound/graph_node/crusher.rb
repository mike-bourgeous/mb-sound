module MB
  module Sound
    module GraphNode
      # A bitcrusher (fx-entries-1; the maintainer's pick of 2026-12-09
      # after a console take reached for `it.crush`): a sample-rate reducer
      # (a Decimator's hold, +rate+ Hz) followed by a bit-depth reducer
      # (+bits+ bits, as #aquantize does with `8.bits`), then blended with
      # the input by +mix+.  One node, so the classic "8 bits at 8 kHz"
      # crunch is one call with both settings as knobs:
      #
      #     play 110.hz.saw.at(-12.db).crush                       # 8 bits, 8000 Hz
      #     play drums.crush(bits: 4, rate: 6000, mix: 0.5)
      #     play 220.hz.square.crush(bits: 0.5.hz.lfo.at(3..10))    # the depth moving
      #
      # Plain (aliasing on purpose, no antialiasing), like #decimate and
      # #aquantize: both halves of a crusher alias by design, and the held
      # staircase is what gets quantized, so there is no smooth signal for
      # an antialiased quantizer to work on.
      #
      # +bits+ is a bit depth (a number, fractional ones in between, or a
      # node of bit depths; nil for no bit reduction): the step is
      # 0.5 ** (bits - 1), so 8 bits round full scale to 1/128.  +rate+ is a
      # hold rate in Hz (a number, a Pitch, or a node; nil for no rate
      # reduction).  +jitter+, +seed+, and +interpolation+ are the
      # Decimator's.  +mix+ (0..1, a number or a node) is the crushed share,
      # applied after both reductions.
      #
      # The output is the same at any buffer size.  Ends when the input or
      # a node setting ends.
      class Crusher < Decimator
        # (the hold clock's state, as the Decimator's: #plan_snapshot)
        node_traits memory: :short, random: false

        # The bit depth, declared as the Decimator declares the rest (live
        # knobs M5; its rate and what goes with it only where it holds).  A
        # knob's step and mix are worked out once while it rests (FromHeld),
        # so a crusher in a track is planned as one with numbers is.
        param :bits, -> { (1.0..24.0).at(8.0) }, role: :tone, description: 'Bit depth (8: steps of 1/128 of full scale)',
          write: ->(n) { read_bits(n) }
        param :mix, -> { (0.0..1.0).at(1.0) }, role: :mix, description: 'Crushed share (1: all crushed)', write: ->(n) { read_mix(n) }

        def holds? = @hold

        def sample_rate=(rate)
          super
          [@step_node, @wet_node, @dry_node].each { |n| n.sample_rate = @sample_rate if n }
          self
        end
        alias at_rate sample_rate=

        # The settings that move (numbers or nodes), as Param records: the
        # inspector's knob ranges (#param_range) and help.  (Hz as plain
        # numbers typed :frequency: Pitch loads after the graph nodes.)
        PARAMS = {
          bits: MB::Sound::Param.declare(:bits, 8.0, range: 1.0..24.0, description: 'Bit depth (8: steps of 1/128 of full scale)'),
          rate: MB::Sound::Param.declare(:rate, 8000.0, range: 100.0..48000.0, type: :frequency, description: 'Hold rate (the crushed sample rate)'),
          mix: MB::Sound::Param.declare(:mix, 1.0, range: 0.0..1.0, description: 'Crushed share (1: all crushed)'),
        }.freeze

        # The fewest bits (a step of 2, the whole range in one step); fewer
        # is a mistake, such as giving `8.bits` (an increment) for 8.
        MIN_BITS = 1

        # The bit depth: a Float, a node (a sampler branch), or nil (no bit
        # reduction).
        attr_reader :bits

        # The step of a depth of +bits+ (a number, or a block of them).
        def self.step(bits)
          return 0.5 ** ([bits, MIN_BITS].max - 1) if bits.is_a?(Numeric)
          Numo::SFloat::Math.exp2(-(Numo::SFloat.cast(bits).clip(MIN_BITS, Float::INFINITY) - 1.0))
        end

        # Creates a crusher on +input+ (see the class description).
        def initialize(input, bits: 8, rate: 8000, jitter: 0, seed: nil, mix: 1, interpolation: :hold, sample_rate: nil)
          @bits = nil
          @step = nil
          @inc = nil
          @hold = !rate.nil?
          @step_node = @wet_node = @dry_node = nil # (#read_bits, #read_mix)
          super(input, rate: rate.nil? ? 48000 : rate, jitter: rate.nil? ? 0 : jitter, seed: seed, mix: mix, interpolation: interpolation, sample_rate: sample_rate)
          @rate = nil unless @hold

          case bits
          when nil
          when Numeric
            b = GraphNode.build_setting(bits)
            unless b.is_a?(Numeric) && b.real? && b.to_f.finite? && b >= MIN_BITS
              hint = b.is_a?(Numeric) && b > 0 && b < MIN_BITS ? " (bits: is a bit depth: crush(bits: 8); 8.bits is the step aquantize takes)" : ''
              raise ArgumentError, "Crusher bits must be a number of bits from #{MIN_BITS} (got #{bits.inspect})#{hint}"
            end
            @bits = b.to_f
            @step = 0.5 ** (@bits - 1)
          else
            raise ArgumentError, "Crusher bits must be a number of bits, a node, or nil (got #{bits.inspect})" unless bits.respond_to?(:sample)
            @bits = bits.get_sampler
          end
          @node_type_name = 'Crusher'
        end

        def sample(count)
          x = @input.sample(count)
          return nil if x.nil? || x.empty?

          r = @rate
          if r.respond_to?(:sample)
            r = r.sample(x.length)
            return nil if r.nil? || r.empty?
            x = x[0...r.length] if r.length < x.length
          end

          b = @bits
          if @step_node
            b = @step_node.sample(x.length)
            return nil if b.nil? || b.empty?
            x = x[0...b.length] if b.length < x.length
          elsif b.respond_to?(:sample)
            b = b.sample(x.length)
            return nil if b.nil? || b.empty?
            x = x[0...b.length] if b.length < x.length
          end

          m = @mix
          if @wet_node
            m = @wet_node.sample(x.length)
            dry = @dry_node.sample(x.length)
            return nil if m.nil? || m.empty? || dry.nil? || dry.empty?
            n = [m.length, dry.length].min
            x = x[0...n] if n < x.length
          elsif m.respond_to?(:sample)
            m = m.sample(x.length)
            return nil if m.nil? || m.empty?
            x = x[0...m.length] if m.length < x.length
          end

          n = x.length
          r = r[0...n] if r.is_a?(Numo::NArray) && r.length > n
          r = held_or(r, @rate, n)
          b = b[0...n] if b.is_a?(Numo::NArray) && b.length > n
          m = m[0...n] if m.is_a?(Numo::NArray) && m.length > n

          @buf = Numo::SFloat.zeros(n) if @buf.nil? || @buf.length != n
          out =
            if @hold
              Kernels.decimate(@buf, x, r, @state, @rng, @sample_rate, @jitter, @mode)
            else
              @buf[0..] = x.is_a?(Numo::SComplex) || x.is_a?(Numo::DComplex) ? x.real : x
              @buf
            end

          if @step_node
            out.inplace / b
            out.inplace.round
            out.inplace * b
          elsif b.is_a?(Numo::NArray)
            quantize_by(out, b)
          elsif @step
            out.inplace / @step
            out.inplace.round
            out.inplace * @step
          end

          return m == 1.0 ? out : Decimator.mix(out, x, m) unless @wet_node

          out.inplace * m
          out.inplace + (x.is_a?(Numo::SComplex) || x.is_a?(Numo::DComplex) ? x.real : x) * dry[0...n]
          out
        end

        def sources
          s = { input: @input }
          s[:rate] = @rate if @rate.respond_to?(:sample)
          s[:bits] = @bits if @bits.respond_to?(:sample)
          s[:mix] = @mix unless @mix.is_a?(Numeric)
          s
        end

        # The settings by name (Traversable#params): numbers, or the nodes
        # given; a setting that is off (nil) is left out.
        def params
          h = {}
          h[:bits] = @bits.nil? ? nil : GraphNode.climb_tee_tree(@bits)
          h[:rate] = @hold ? (@rate.is_a?(Numeric) ? @rate : GraphNode.climb_tee_tree(@rate)) : nil
          h[:mix] = @mix.is_a?(Numeric) ? @mix : GraphNode.climb_tee_tree(@mix)
          h.compact
        end

        # #params with their declared ranges (see Traversable#param_info).
        def param_info
          params.to_h { |name, v| [name, Traversable.describe_param(v, param_range(name))] }.freeze
        end

        # The declared range of setting +name+ (PARAMS).
        def param_range(name)
          PARAMS[name]&.range
        end

        def to_s
          parts = []
          parts << (@bits.nil? ? nil : @bits.is_a?(Numeric) ? "#{@bits == @bits.round ? @bits.round : MB::M.sigfigs(@bits, 3)} bits" : 'node bits')
          parts << (@hold ? (@rate.is_a?(Numeric) ? "#{MB::M.sigfigs(@rate, 4)} Hz" : 'node Hz') : nil)
          parts << "jitter #{MB::M.sigfigs(@jitter, 3)}" if @jitter > 0
          parts << 'linear' if @hold && @mode == 1
          parts << (@mix.is_a?(Numeric) ? (@mix == 1 ? nil : "mix #{MB::M.sigfigs(@mix, 3)}") : 'mix node')
          "Crusher #{parts.compact.join(', ')}".rstrip
        end

        # Plan layer (see MB::Sound::Plan): the hold (Op::Decimate, no
        # blend), the bit depth as the division, round, and product #sample
        # computes, and the blend as Decimator.mix computes it.  A moving
        # bit depth stays unfused.
        def plan_unsupported_reason
          return 'a moving bit depth' if @bits.respond_to?(:sample) && @step_node.nil?
          return 'a moving mix' if @mix.respond_to?(:sample) && @wet_node.nil?

          nil
        end

        def plan_describe(p)
          x = p[@input]
          out = @hold ? p.decimate(self, x, @rate, nil) : x
          if @step_node
            step = p[@step_node]
            out = p.unary(:round, p.div(out, step)) * step
          elsif @step
            out = p.unary(:round, p.div(out, @step)) * @step
          end
          return out * p[@wet_node] + x * p[@dry_node] if @wet_node
          return out if @mix == 1.0

          out * @mix + x * (1.0 - @mix)
        end

        private

        # Reads +node+ as the bit depth: a knob's reader through the step
        # worked out from it, another node per sample.
        def read_bits(node)
          @bits = setting_node(node)
          @step = nil
          @step_node = @bits.is_a?(Knob::Reader) ? FromHeld.new(@bits, sample_rate: @sample_rate) { |b| Crusher.step(b) } : nil
        end

        # The same for the mix: the crushed share and the rest.
        def read_mix(node)
          @mix = setting_node(node)
          @wet_node, @dry_node = @mix.is_a?(Knob::Reader) ? [FromHeld.new(@mix, sample_rate: @sample_rate, &:itself), FromHeld.new(@mix.knob.get_sampler, sample_rate: @sample_rate) { |m| 1.0 - m }] : nil
        end

        # Rounds +out+ in place to steps of 0.5 ** (bits - 1), +bits+ an
        # array of bit depths (one per sample; below MIN_BITS reads as
        # MIN_BITS).
        def quantize_by(out, bits)
          @inc = Numo::SFloat.zeros(out.length) if @inc.nil? || @inc.length != out.length
          inc = @inc
          inc[0..] = bits.is_a?(Numo::SComplex) || bits.is_a?(Numo::DComplex) ? bits.real : bits
          inc.inplace.clip(MIN_BITS, Float::INFINITY)
          inc.inplace - 1.0
          inc.inplace * -1.0
          Numo::SFloat::Math.exp2(inc.inplace) # (exact for whole bit depths, as a fixed depth's step is)
          out.inplace / inc
          out.inplace.round
          out.inplace * inc
          out
        end
      end
    end
  end
end
