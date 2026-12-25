module MB
  module Sound
    module Plan
      # The operations of a plan (an audio-specific virtual machine's
      # instruction set): each op computes one Value (#dst) from Values and
      # Consts for a whole block of samples.  Ops are plain Ruby objects, so
      # a plan can be listed (Program#to_s), inspected, and tested; the C
      # executor (MB::Sound::FastPlan.run) runs the lowered form (see
      # Program#lower), and #run_ruby is the exact Ruby mirror of each op
      # (Numo arithmetic, or the node's own Ruby kernel).
      #
      # Arithmetic follows Numo (and FastArithmetic, its allocation-free
      # twin): float32 operations in the order the node does them, a Const
      # cast to float32 (or complex float32) as fill casts it, and a real
      # operand promoted to (x, +0.0) when the result is complex, with
      # complex products written out as (ar br - ai bi, ar bi + ai br).
      # So arithmetic ops are bit-exact with the nodes they describe (on
      # platforms where Numo doesn't contract products into FMAs; see
      # fast_arithmetic.c).
      #
      # Every op records the graph node that described it (#node) for
      # listings and errors.
      module Op
        # Base class of ops.
        class Base
          # The Value this op computes.
          attr_reader :dst

          # The graph node whose #plan_describe emitted this op.
          attr_reader :node

          def initialize(dst, node)
            @dst = dst
            @node = node
          end

          # The Values this op reads (Consts aren't listed).
          def operands = NO_OPERANDS

          NO_OPERANDS = [].freeze
          private_constant :NO_OPERANDS

          # The listing line's right-hand side.
          def expression
            raise NotImplementedError
          end

          # The node's settings this op passes to C as numbers (an Array of
          # a fixed length), for an op whose node can change them while it
          # plays (GraphNode::Declared#deliver_setting): lowered with
          # Lowering#settings, and written again before the next block
          # after a change (Program#refresh_settings).
          def live_settings = nil

          # The same for settings lowered as words, a kernel's type or
          # shape number: { index in the op's words => number }, always the
          # same indexes.
          def live_words = nil

          def to_s
            "#{@dst} = #{expression}"
          end

          def inspect
            "#<#{self.class.name} #{self}>"
          end

          # The opcode name in the C executor (see Program#lower).
          def opcode
            raise NotImplementedError
          end

          # The registered kernels with a tolerance (MB::Sound::Kernels)
          # that this op's #run_ruby calls (directly or through its node's
          # Ruby path), as Symbols: the plan kernels' check compares within
          # the largest of their tolerances (Program#mirror_tolerance;
          # plan-check-tolerance-1).  Exact kernels need not be listed.  The
          # guard in kernels_check_spec.rb records the kernels every op
          # kind's mirror calls over the graph sweep and fails for a
          # toleranced one an op kind doesn't list.
          def mirror_kernels
            NO_KERNELS
          end

          NO_KERNELS = [].freeze

          # This op's part of its program's check tolerance: the largest
          # registered tolerance of #mirror_kernels (an op whose kernel's
          # tolerance depends on the receiver, as the Tone's, overrides this).
          def mirror_tolerance
            MB::Sound::Kernels.composed_tolerance(mirror_kernels)
          end

          # The toleranced kernels this op's mirror calls that it is exact
          # despite, as { kernel name => reason } (the second form of the
          # rule: the compare stays exact, and a spec proves the exactness
          # over a sweep, named in the reason).  The guard accepts a
          # toleranced kernel listed here or in #mirror_kernels; an op
          # whose exact compare holds today keeps it rather than loosening
          # it (plan-check-tolerance-1).
          def mirror_exact_despite
            NO_EXCEPTIONS
          end

          NO_EXCEPTIONS = {}.freeze

          private

          # A new NArray for this op's result.
          def result_buffer(count)
            (@dst.complex? ? Numo::SComplex : Numo::SFloat).zeros(count)
          end

          # The buffer of +operand+ (a Value in +env+) or a Const filled
          # into a buffer of +count+ samples of +type+.
          def operand_buffer(env, operand, count, complex)
            if operand.is_a?(Const)
              buf = (complex ? Numo::SComplex : Numo::SFloat).new(count)
              buf.fill(operand.complex? || complex ? Complex(*operand.parts) : operand.parts[0])
            else
              env.fetch(operand)
            end
          end

          # The number +operand+ (a Value) holds in this block (a held
          # param's, see Param#held?; FastPlan's REG_HELD), or nil: the
          # mirror's side of what operands that take a number read.
          def held_number(env, operand)
            held = env[HELD]
            held && held[operand]
          end

          # A parameter an op takes as a number or a register: a Const's
          # number, a held param's number (#held_number), else its buffer.
          def number_or_buffer(env, operand)
            return operand.parts[0] if operand.is_a?(Const)

            held_number(env, operand) || env.fetch(operand)
          end
        end

        # The key of Program#run_ruby's env under which held params' numbers
        # are (a Hash of Value => Float; see Base#held_number).
        HELD = :held

        # A boundary input: a node outside the region (or one the region
        # mustn't fuse), read through the handles the region's nodes already
        # hold (Tee branches), once per block before the ops run.
        class Input < Base
          # The node read (the origin of the handles).
          attr_reader :source

          # The handles (Tee::Branch objects) the region reads each block;
          # the first gives the data, the others keep the Tee in lockstep.
          attr_reader :handles

          # Why this node is a boundary (for listings).
          attr_reader :reason

          # The input's index in the region's input list.
          attr_reader :index

          # True if the input may end (return nil) without ending the
          # region (e.g. a tone's reset trigger).
          attr_reader :optional

          def initialize(dst, node, source:, handles:, reason:, index:, optional: false)
            super(dst, node)
            @source = source
            @handles = handles
            @reason = reason
            @index = index
            @optional = optional
            @held = dst.real? && GraphNode::Held.exact?(source)
            @held_index = nil
            @ended_for = []
          end

          # The nodes that have this input as ended (Builder#ended): they read
          # a number, and the region tells them when it is back.
          attr_reader :ended_for

          # True if the node read is a knob or Constant whose number, while
          # it holds for the block, operands that take a number read as that
          # number (GraphNode::Held.exact?), as a held Param's: the region
          # passes the number beside the buffer (params[#held_index]), and
          # its register is REG_INPUT_HELD.
          def held?
            @held
          end

          # Where in the params the region gives a held input's number (a
          # Float while it holds, else nil): after the program's params, in
          # input order (Program#initialize sets it).
          attr_accessor :held_index

          def expression
            "input #{@index}#{@optional ? ' (optional)' : ''}: #{Plan.node_label(@source)} [#{@reason}]#{' held' if @held}"
          end

          def opcode
            :input
          end
        end

        # A Constant node's value, read live every block: a steady value is
        # filled into the register, a changing one (timed or smoothed
        # changes) is the Constant's own buffer (see
        # GraphNode::Constant#plan_param).
        class Param < Base
          # The Constant.
          attr_reader :constant

          # The param's index in the region's param list.
          attr_reader :index

          def initialize(dst, node, constant:, index:)
            super(dst, node)
            @constant = constant
            @index = index
            @held = dst.real? && GraphNode::Held.exact?(constant)
            @as_samples = false
          end

          # True if the number this param holds over a block is read as that
          # number (the double) by operands that take a number (a knob; see
          # GraphNode::Held.exact?): its register is REG_HELD.
          def held?
            @held
          end

          # In a feedback loop: a knob at rest here gives the float its
          # samples hold, as a number written for an input that is a node
          # does (a filter's `quality: 0.7071`, a Constant;
          # Plan::Loop::Builder#samples).
          attr_accessor :as_samples

          def expression
            "param #{@index}: #{Plan.node_label(@constant)} (#{@constant.value_string})#{' held' if @held}"
          end

          def opcode
            :param
          end
        end

        # A Const filled into every sample.
        class Fill < Base
          attr_reader :value

          def initialize(dst, node, value)
            super(dst, node)
            @value = value
          end

          def expression
            "fill #{@value}"
          end

          def opcode
            :fill
          end

          def run_ruby(env, count)
            env[@dst] = operand_buffer(env, @value, count, @dst.complex?).dup
          end
        end

        # Shared by the two-operand arithmetic ops: +a+ is a Value or Const
        # (Numo's fill(a) then op b, e.g. a Multiplier's constant times its
        # first input), +b+ a Value or a Const (b's fill, e.g. a Mixer's
        # gain).  At most one is a Const.
        class Binary < Base
          attr_reader :a, :b

          def initialize(dst, node, a, b)
            super(dst, node)
            raise ArgumentError, 'An op needs at least one Value operand' if a.is_a?(Const) && b.is_a?(Const)

            @a = a
            @b = b
          end

          def operands
            return [@a] unless @b.is_a?(Value)
            @a.is_a?(Value) ? [@a, @b] : [@b]
          end

          def expression
            "#{@a} #{symbol} #{@b}"
          end

          # Numo: fill the result with a, then apply the in-place operator
          # with b.
          def run_ruby(env, count)
            out = result_buffer(count)
            out[true] = operand_buffer(env, @a, count, @dst.complex?)
            out.inplace!
            numo(out, @b.is_a?(Const) ? operand_buffer(env, @b, count, @dst.complex?) : env.fetch(@b))
            env[@dst] = out.not_inplace!
          end
        end

        # a * b (Multiplier: the constant times each input in turn; Mixer:
        # the gain times an input).
        class Mul < Binary
          def symbol = '*'
          def opcode = :mul

          def numo(out, b)
            out * b
          end
        end

        # A length in seconds as samples (+a+ times the sample rate +b+, a
        # Const): Mul's float product, and for a held param (Param#held?)
        # the held number times the rate, in double, so an envelope reads a
        # holding knob's time exactly as Length::Source#constant_samples
        # reads a number (Envelope#plan_length).  Not a Mul, so folds and
        # ScaleMatch leave it alone.
        class LengthSamples < Binary
          def initialize(dst, node, a, b)
            super
            raise ArgumentError, 'A length scale is a real Value times a Const' unless a.is_a?(Value) && a.real? && b.is_a?(Const) && b.real?
          end

          def symbol = '*'
          def opcode = :length_samples

          def numo(out, b)
            out * b
          end

          def run_ruby(env, count)
            super
            h = held_number(env, @a)
            env[HELD][@dst] = h * @b.parts[0] if h
          end
        end

        # a + b (Mixer: the constant plus each term in turn).
        class Add < Binary
          def symbol = '+'
          def opcode = :add

          def numo(out, b)
            out + b
          end
        end

        # a / b, real only (the / of GraphNode arithmetic: Kernels.divide).
        class Div < Binary
          def symbol = '/'
          def opcode = :div

          def run_ruby(env, count)
            out = Numo::SFloat.zeros(count)
            out[true] = operand_buffer(env, @a, count, false)
            out.inplace!
            b = @b.is_a?(Const) ? @b.value : env.fetch(@b)
            MB::Sound::Kernels.divide(out, b) || (out / b)
            env[@dst] = out.not_inplace!
          end
        end

        # a ** b, real only, both Values (the ** of GraphNode arithmetic:
        # Kernels.power, C's double pow rounded to float32).
        class Pow < Binary
          # True when this op uses the vectorized 2^(b log2 a) (see
          # Plan::VecExp2): MB::Sound.precision :fast and a Constant or Knob
          # base (a patch constant, so the per-block cost doesn't depend on
          # the notes played), decided by the node as its unfused block
          # decides (BinaryOperation#fast_power_base), so the op is exact at either
          # precision.
          attr_reader :fast

          def initialize(dst, node, a, b)
            super
            @fast = Precision.fast? && a.is_a?(Value) && !!(node.respond_to?(:fast_power_base) && node.fast_power_base)
          end

          def symbol = '**'
          def opcode = @fast ? :powf : :pow

          def run_ruby(env, count)
            if @fast
              a = operand_buffer(env, @a, count, false)
              env[@dst] = VecExp2.pow(a.length > count ? a[0...count] : a, env.fetch(@b))
              return env[@dst]
            end

            out = Numo::SFloat.zeros(count)
            out[true] = operand_buffer(env, @a, count, false)
            out.inplace ** env.fetch(@b)
            env[@dst] = out.not_inplace!
          end
        end

        # A copy of a Value (a region whose output is one of its inputs).
        class Copy < Base
          attr_reader :a

          def initialize(dst, node, a)
            super(dst, node)
            @a = a
          end

          def operands
            [@a]
          end

          def expression
            "copy #{@a}"
          end

          def opcode = :copy

          def run_ruby(env, count)
            env[@dst] = env.fetch(@a).dup
          end
        end

        # A waveshaper (GraphNode::Shaper: softclip, clip, abs, quantize,
        # antialiased or plain) on a real Value, with the node's own state
        # Array (the kernel shared with FastClip.shape through
        # mb_clip_shape.h).  Antialiased shapers delay by half a sample
        # (a feedback loop would count that as latency).
        class Shape < Base
          # Mode numbers of the C executor (enum clip_mode).
          MODES = { softclip: 0, clip: 1, abs: 2, quantize: 3 }.freeze

          attr_reader :a, :shaper

          def initialize(dst, node, a, shaper)
            super(dst, node)
            raise Unsupported.new(shaper, 'complex input') if a.complex?

            @a = a
            @shaper = shaper
          end

          def operands
            [@a]
          end

          def expression
            args = case @shaper.mode
                   when :softclip then "#{@shaper.p1}, #{@shaper.p2}"
                   when :clip then "#{@shaper.p1}..#{@shaper.p2}"
                   when :quantize then @shaper.p1.to_s
                   else ''
                   end
            "#{@shaper.antialias ? '' : 'a'}#{@shaper.mode}(#{@a}#{args.empty? ? '' : ", #{args}"})"
          end

          def opcode = :shape

          def live_settings
            [MODES.fetch(@shaper.mode), @shaper.p1, @shaper.p2, @shaper.antialias ? 1 : 0]
          end

          def run_ruby(env, count)
            env[@dst] = Kernels.shape(env.fetch(@a).dup, @shaper.mode, @shaper.p1, @shaper.p2, @shaper.antialias, @shaper.plan_state)
          end
        end

        # Note numbers to frequencies in a Tuning as it is when each block
        # runs (Tuning#freq's node: FastSound.number_to_freq).
        class NoteFreq < Base
          attr_reader :a, :tuning

          # True when this op uses the vectorized 2^x (MB::Sound.precision
          # :fast; see Plan::VecExp2), as FastSound.number_to_freq does
          # unfused then (exact at either precision).
          attr_reader :fast

          def initialize(dst, node, a, tuning)
            super(dst, node)
            raise Unsupported.new(node, 'complex note numbers') if a.complex?

            @a = a
            @tuning = tuning
            @fast = Precision.fast?
          end

          def operands
            [@a]
          end

          def expression
            "note_freq(#{@a}, #{@tuning})"
          end

          def opcode = :note_freq

          def run_ruby(env, count)
            if @fast
              env[@dst] = VecExp2.note_freq(env.fetch(@a), @tuning.note, @tuning.frequency)
              return env[@dst]
            end

            v = Numo::SFloat.cast(env.fetch(@a)).dup.inplace!
            env[@dst] = MB::Sound::Kernels.number_to_freq(v, @tuning.note, @tuning.frequency).not_inplace!
          end
        end

        # The real or imaginary part of a complex Value (ComplexNode).
        class Part < Base
          attr_reader :a, :part

          def initialize(dst, node, a, part)
            super(dst, node)
            raise ArgumentError, "Unknown part #{part.inspect}" unless part == :real || part == :imag

            @a = a
            @part = part
          end

          def operands
            [@a]
          end

          def expression
            "#{@part}(#{@a})"
          end

          def opcode = :part

          def run_ruby(env, count)
            env[@dst] = Numo::SFloat.cast(@part == :real ? env.fetch(@a).real : env.fetch(@a).imag)
          end
        end

        # A function of each sample (GraphNode::UnaryFunction: MathFunction
        # and ComplexNode's :abs and :arg), giving a real Value, as Numo and
        # FastSound compute it on float32 buffers.  The mirror runs the
        # node's own Ruby (UnaryFunction#apply).
        class Unary < Base
          # The functions with the C executor's numbers (fast_plan.c's
          # enum unary_fn) and whether each takes a complex operand.
          FUNCTIONS = {
            floor: [0, false],    # (float)floor(x)
            ceil: [1, false],     # (float)ceil(x)
            round: [2, false],    # (float)round(x) (halves away from zero)
            ln: [3, false],       # logf(x)
            log2: [4, false],     # log2f(x)
            log10: [5, false],    # log10f(x)
            abs: [6, false],      # (float)fabs(x)
            sign_arg: [7, false], # pi for a set sign bit, else 0 (ComplexNode :arg of a real signal)
            cabs: [8, true],      # (float)hypot(re, im)
            carg: [9, true],      # (float)atan2(im, re)
          }.freeze

          # The toleranced kernels each function's mirror calls (see
          # Base#mirror_kernels): the logs run Numo's double log rounded to
          # float32 (Kernels.narray_log* in Ruby), the C logf, log2f, and
          # log10f, which differ by one float32 ulp on about 1% of inputs;
          # Ruby has no float logarithm to mirror them exactly, and libm's
          # float logs differ between platforms anyway.
          MIRROR_KERNELS = {
            ln: [:narray_log].freeze, log2: [:narray_log2].freeze, log10: [:narray_log10].freeze,
          }.freeze

          attr_reader :a, :function

          def initialize(dst, node, a, function)
            super(dst, node)
            id, complex = FUNCTIONS[function]
            raise ArgumentError, "Unknown unary function #{function.inspect}" unless id
            raise Unsupported.new(node, "#{function} of a #{a.complex? ? 'complex' : 'real'} signal") unless a.complex? == complex
            raise ArgumentError, 'A unary op takes a Value' unless a.is_a?(Value)

            @a = a
            @function = function
          end

          def operands = [@a]
          def expression = "#{@function}(#{@a})"
          def opcode = :unary

          def mirror_kernels
            MIRROR_KERNELS.fetch(@function, NO_KERNELS)
          end

          # The executor's function number.
          def function_id
            FUNCTIONS.fetch(@function)[0]
          end

          def run_ruby(env, count)
            a = env.fetch(@a)
            a = a[0...count] if a.length > count
            # (UnaryFunction nodes apply their own function; others, e.g. a
            # GraphNode::Quantize, describe rounds as Numo computes them)
            env[@dst] = Numo::SFloat.cast(@node.respond_to?(:apply) ? @node.apply(a) : a.public_send(@function))
          end
        end
      end
    end
  end
end
