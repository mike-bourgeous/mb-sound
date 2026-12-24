module MB
  module Sound
    module Plan
      # The DSL a node's #plan_describe uses to describe its per-sample work
      # (the +p+ in the examples): look up inputs with #[] and combine the
      # resulting Values with Ruby operators, or with the node ops
      # (#tone, #param).  The node returns the Value of its output.
      #
      #     # GraphNode::Multiplier
      #     def plan_describe(p)
      #       @multiplicands.keys.reduce(p.const(@constant, complex: complex_buffer?)) { |product, m| product * p[m] }
      #     end
      #
      #     # GraphNode::Mixer
      #     def plan_describe(p)
      #       @gains.reduce(p.const(@constant, complex: ...)) { |sum, (m, gain)|
      #         sum + (gain == 1 ? p[m] : p[m] * gain)
      #       }
      #     end
      #
      #     # GraphNode::ComplexNode (:real and :imag)
      #     def plan_describe(p) = @mode == :real ? p[@input].real : p[@input].imag
      #
      # p[handle] describes the node behind +handle+ (a Tee branch) inside
      # the same plan when the region owns it, and otherwise reads it as a
      # boundary input; a number gives a Const.  Each node is described once
      # per plan, so fan-out costs nothing.
      class Builder
        # The ops emitted so far, in order.
        attr_reader :ops

        # The boundary inputs (Op::Input) and Constant params (Op::Param).
        attr_reader :inputs, :params

        # The node being described (innermost first).
        attr_reader :node_stack

        # +resolver+ is called with (builder, handle, consumer) for each
        # input handle and returns a Value (see Region#compile); nil makes a
        # standalone builder for specs, where #[] only takes Values, Consts,
        # and numbers.
        def initialize(resolver = nil)
          @resolver = resolver
          @ops = []
          @inputs = []
          @params = []
          @feed_inputs = []
          @node_stack = []
          @next_id = 0
        end

        # The node whose #plan_describe is running.
        def node
          @node_stack.last
        end

        # Runs +node+'s #plan_describe with this builder, returning its
        # output Value.
        def describe(node)
          @node_stack.push(node)
          v = node.plan_describe(self)
          v = const(v) if v.is_a?(Numeric)
          v = fill(v) if v.is_a?(Const)
          raise Unsupported.new(node, "#plan_describe returned #{v.inspect} instead of a Plan::Value") unless v.is_a?(Value)

          v
        ensure
          @node_stack.pop
        end

        # Runs a multi-output node's #plan_describe (see MultiDescribable),
        # returning one Value per output.
        def describe_outputs(node)
          @node_stack.push(node)
          list = node.plan_describe(self)
          unless list.is_a?(Array) && !list.empty?
            raise Unsupported.new(node, "#plan_describe returned #{list.inspect} instead of an Array of Plan::Values")
          end

          list.map { |v|
            v = const(v) if v.is_a?(Numeric)
            v = fill(v) if v.is_a?(Const)
            raise Unsupported.new(node, "#plan_describe returned #{v.inspect} instead of a Plan::Value") unless v.is_a?(Value)

            v
          }
        ensure
          @node_stack.pop
        end

        # The Value (or Const) for +input+: a node handle (a Tee branch,
        # resolved by the region: described inside the plan or read as a
        # boundary input), a number (a Const), or a Value/Const (returned
        # as is).
        def [](input)
          case input
          when Value, Const
            input
          when Numeric
            const(input)
          else
            raise ArgumentError, "No plan resolver for #{input.inspect}" unless @resolver
            @resolver.call(self, input, node, false)
          end
        end

        # Like #[], but an input the region doesn't own is read as an
        # optional boundary input (one that may end; see #boundary), e.g. a
        # tone's reset trigger, which is described inside the plan when it
        # is a Notes trigger the region owns.
        def optional(handle)
          raise ArgumentError, "No plan resolver for #{handle.inspect}" unless @resolver

          @resolver.call(self, handle, node, false, true)
        end

        # Has the region go on reading +handle+, an optional input the node
        # being described has as ended (EndedInputs), and tell the node if it
        # gives something again.  False, with nothing read, if the region
        # computes the node behind it.
        def ended(handle)
          op = optional(handle).op
          return false unless op.is_a?(Op::Input)

          op.ended_for << node unless op.ended_for.any? { |n| n.equal?(node) }
          true
        end

        # Like #[], but always reads +handle+ as a boundary input, never
        # described inside the plan.  +optional: true+ for inputs that may
        # end without ending the node (the Value is then missing for the
        # rest of the block and the plan; see Region).
        def boundary(handle, optional: false)
          raise ArgumentError, "No plan resolver for #{handle.inspect}" unless @resolver

          @resolver.call(self, handle, node, true, optional)
        end

        # A boundary input (see #boundary) the describing node reads in its
        # own feed (Notes::Node#plan_feed, Ruby before the program runs)
        # rather than in an op: each block, after the boundary inputs are
        # read and before the feeds run, the region hands the node the
        # buffer and, while it holds, its number (#plan_feed_input; a knob
        # or Constant, Op::Input#held?), as the node's own #sample would
        # have read them.  E.g. Notes::Glide's time node, read on a note-on's
        # sample.  Returns the input's Value (nothing else need read it).
        def feed_input(handle)
          v = boundary(handle)
          raise Unsupported.new(node, "a feed input that isn't a boundary input (#{v.inspect})") unless v.is_a?(Value) && v.op.is_a?(Op::Input)

          @feed_inputs << [node, v.op] unless @feed_inputs.any? { |n, op| n.equal?(node) && op.equal?(v.op) }
          v
        end

        # Pairs of [node, Op::Input] from #feed_input, in the order asked.
        attr_reader :feed_inputs

        # A Const for +value+ (forced complex with +complex: true+, as a
        # node whose buffer has been promoted to complex computes).
        def const(value, complex: false)
          Const.new(self, value, complex: complex)
        end

        # A new Value of +type+ (:real or :complex) computed by the op the
        # caller emits next (see #emit).
        def value(type)
          @next_id += 1
          Value.new(self, type, @next_id)
        end

        # Appends +op+ (whose dst is a new Value), returning its dst.
        def emit(op)
          op.dst.op = op
          @ops << op
          op.dst
        end

        # A boundary input op (for Region and specs): +handles+ are read
        # every block (the first gives the data).
        def input(type, source:, handles:, reason:, optional: false)
          op = Op::Input.new(value(type), node, source: source, handles: handles, reason: reason, index: @inputs.length, optional: optional)
          @inputs << op
          emit(op)
        end

        # A Constant node's value, read live every block (see Op::Param).
        def param(constant, complex: constant.constant.is_a?(Complex))
          op = Op::Param.new(value(complex ? :complex : :real), node, constant: constant, index: @params.length)
          @params << op
          emit(op)
        end

        # A Const filled into a register.
        def fill(c)
          c = const(c) unless c.is_a?(Const)
          emit(Op::Fill.new(value(c.type), node, c))
        end

        # a * b (see Op::Mul).
        def mul(a, b)
          binary(Op::Mul, a, b)
        end

        # A length in seconds +a+ (a real Value) as samples at +rate+ (see
        # Op::LengthSamples).
        def length_samples(a, rate)
          a, b = operands(a, rate)
          emit(Op::LengthSamples.new(value(:real), node, a, b))
        end

        # A length in seconds +a+ (a real Value) as samples at +rate+: a
        # held param's or input's (#held?) through #length_samples, so the
        # held number reaches the kernel as a number written there would
        # (Length::Source#constant_samples); any other Value's product
        # (a Mul) as the node's buffer is computed.
        def seconds_to_samples(a, rate)
          held?(a) ? length_samples(a, rate) : a * rate
        end

        # True if +v+ is a held param's or boundary input's Value (a knob
        # or Constant whose number operands that take one read while it
        # holds: Op::Param#held?, Op::Input#held?).
        def held?(v)
          v.is_a?(Value) && (v.op.is_a?(Op::Param) || v.op.is_a?(Op::Input)) && v.op.held?
        end

        # a + b (see Op::Add).
        def add(a, b)
          binary(Op::Add, a, b)
        end

        # a / b (see Op::Div); real only.
        def div(a, b)
          a, b = operands(a, b)
          raise Unsupported.new(node, 'complex division') if a.complex? || b.complex?
          raise Unsupported.new(node, 'a constant numerator') if a.is_a?(Const)

          emit(Op::Div.new(value(:real), node, a, b))
        end

        # a ** b (see Op::Pow); real Values only.  A Float exponent
        # (GraphNode#** of a number, e.g. a drum accent's velocity curve)
        # is filled into a register first: Kernels.power raises an
        # SFloat to (float)e with C's double pow, as OP_POW does with a
        # filled exponent.  Integer exponents stay unsupported (Numo raises
        # to them by repeated multiplication).
        def pow(a, b)
          a, b = operands(a, b)
          raise Unsupported.new(node, 'complex power') if a.complex? || b.complex?
          b = fill(b) if b.is_a?(Const) && b.value.is_a?(Float) && a.is_a?(Value)
          raise Unsupported.new(node, 'a constant exponent') unless b.is_a?(Value)
          raise Unsupported.new(node, 'a constant base') unless a.is_a?(Value)

          emit(Op::Pow.new(value(:real), node, a, b))
        end

        # +shaper+ (a GraphNode::Shaper) applied to +a+ (see Op::Shape).
        def shape(shaper, a)
          emit(Op::Shape.new(value(:real), node, self[a], shaper))
        end

        # The frequencies of note numbers +a+ in +tuning+ (see
        # Op::NoteFreq).
        def note_freq(a, tuning)
          emit(Op::NoteFreq.new(value(:real), node, self[a], tuning))
        end

        # The output of an event-driven node (see Plan::EventList), rendered
        # from the list +feeder+'s #plan_feed records each block; +port+
        # names one of several outputs (e.g. Notes::EnvelopeInputs'
        # :trigger).
        def events(feeder, port = nil)
          emit(Op::Events.new(value(:real), node, feeder: feeder, port: port))
        end

        # +a+ smoothed by +smoother+ (a Notes::Smoother) with the jump
        # offsets in +jumps+, or jumping at every nonzero sample of +reset+
        # (see Op::Smooth).
        def smooth(a, smoother, jumps, reset: nil)
          emit(Op::Smooth.new(value(:real), node, self[a], smoother, jumps, reset && self[reset]))
        end

        # The larger of +a+ and +b+ (see Op::Max).
        def max(a, b)
          a, b = operands(a, b)
          emit(Op::Max.new(value(:real), node, a, b))
        end

        # Stores the last sample of +a+ in +target+'s instance variable
        # +ivar+ (a Symbol like :@value) or, for a Hash +target+, under key
        # +ivar+, after each block (see Op::Keep).
        def keep_last(a, target, ivar)
          emit(Op::Keep.new(value(:real), node, self[a], target, ivar))
        end

        # An envelope generator (see Op::Envelope) for +envelope+ (an
        # MB::Sound::Envelope), with its parameters and inputs as Values,
        # Consts, or numbers (nil inputs read as the kernel's defaults).
        def envelope(envelope, times:, curves:, levels:, hold:, gate:, trigger:, velocity:, choke:, lift:, octaves:)
          vals = ->(list) { list.map { |v| v.nil? ? nil : self[v] } }
          emit(Op::Envelope.new(
            value(:real), node, envelope,
            times: vals.(times), curves: vals.(curves), levels: vals.(levels), hold: hold && self[hold],
            gate: gate && self[gate], trigger: trigger && self[trigger], velocity: velocity && self[velocity],
            choke: choke && self[choke], lift: lift && self[lift], octaves: octaves && self[octaves]
          ))
        end

        # The weighted sum 0 + w[0] a[0] + w[1] a[1] + ... of real Values
        # +terms+ with real number weights (see Op::Mix).
        def mix(terms, weights)
          terms = terms.map { |t| self[t] }
          terms = terms.map { |t| t.is_a?(Const) ? fill(t) : t }
          raise Unsupported.new(node, 'a complex input') if terms.any?(&:complex?)

          emit(Op::Mix.new(value(:real), node, terms, weights))
        end

        # Copies +a+ out as output +index+ of a multi-output region (see
        # Op::Output and MultiDescribable).
        def output(a, index)
          emit(Op::Output.new(value(a.type), node, self[a], index))
        end

        # A copy of +a+ in a new register.
        def copy(a)
          emit(Op::Copy.new(value(a.type), node, a))
        end

        # The real or imaginary part of a complex Value.
        def part(a, which)
          emit(Op::Part.new(value(:real), node, a, which))
        end

        # +function+ (a key of Op::Unary::FUNCTIONS) of each sample of +a+,
        # computed by the node being described (its #apply is the mirror).
        def unary(function, a)
          emit(Op::Unary.new(value(:real), node, self[a], function))
        end

        # An oscillator (see Op::Tone): +tone+ (a Tone) with its inputs as
        # Values or Consts (+reset+ and +target+ boundary inputs or nil;
        # +scan+ a wavetable tone's scan).
        def tone(tone, frequency:, phase_mod:, width: nil, reset: nil, target: nil, gain: nil, scan: nil)
          complex = Tone::BUFFER_CLASS[tone.wave_type] == Numo::SComplex
          emit(Op::Tone.new(
            value(complex ? :complex : :real), node, tone,
            frequency: self[frequency], phase_mod: self[phase_mod], width: width && self[width],
            reset: reset, target: target, gain: gain && self[gain], scan: scan && self[scan]
          ))
        end

        private

        def operands(a, b)
          a = self[a] unless a.is_a?(Value) || a.is_a?(Const)
          b = self[b] unless b.is_a?(Value) || b.is_a?(Const)
          [a, b]
        end

        def binary(klass, a, b)
          a, b = operands(a, b)
          type = a.complex? || b.complex? ? :complex : :real
          emit(klass.new(value(type), node, a, b))
        end
      end
    end
  end
end
