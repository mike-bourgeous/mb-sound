module MB
  module Sound
    module Plan
      # A described plan: its ops (in order), boundary inputs, Constant
      # params, and output Value.  Prints as a listing (#to_s), runs in C
      # (#run_c, through MB::Sound::FastPlan.run on the lowered form) or in
      # Ruby (#run_ruby, each op's exact mirror).
      #
      # Lowering gives every Value a register: boundary inputs and changing
      # params point at their buffers, the output at the caller's buffer,
      # and everything else at a scratch slot, reused once the value is dead
      # (linear scan; an op's destination never shares a slot with its own
      # operands, so ops may read any operand sample after writing).
      class Program
        # Register kinds and opcodes of the C executor (see fast_plan.c;
        # specs compare them with FastPlan.constants).
        # (:held: a param whose number operands that take one read as the
        # double while it holds; Op::Param#held?)
        # (:held_input: a boundary input from a knob or Constant whose
        # number, while it holds, the region passes beside its buffer, at
        # params[its slot word]; Op::Input#held?)
        REG_KINDS = { slot: 0, input: 1, param: 2, out: 3, held: 4, held_input: 5 }.freeze
        OPCODES = { fill: 1, mul: 2, muls: 3, add: 4, adds: 5, div: 6, divs: 7, pow: 8, part: 9, tone: 10, copy: 11, shape: 12, note_freq: 13, events: 14, keep: 15, envelope: 16, smooth: 17, max: 18, powf: 19, svf: 20, four_pole: 21, biquad: 22, clip: 23, exp: 24, time_scale: 25, sample_hold: 26, unary: 27, tap: 28, dynamics: 29, mix: 30, decimate: 31, pan_gain: 32, resonator: 33, unison: 34, derivative: 35, integral: 36, filter_bank: 37, length_samples: 38 }.freeze

        attr_reader :ops, :inputs, :params, :output

        # A title for listings (e.g. the region's root node).
        attr_accessor :title

        # +ops+ from a Builder (in order), with its +inputs+ (Op::Input) and
        # +params+ (Op::Param), computing +output+ (a Value).
        def initialize(ops:, inputs:, params:, output:, title: nil)
          @ops = ops.freeze
          @inputs = inputs.freeze
          @params = params.freeze
          # (held inputs' numbers follow the params: Op::Input#held_index)
          @held_inputs = inputs.select(&:held?).freeze
          @held_inputs.each_with_index { |op, k| op.held_index = params.length + k }
          @output = output
          @title = title
          @lowered = nil
          @scratch = nil
          @taps = nil
          @signature = nil
          @scale_core = nil
          @mirror_tolerance = nil
        end

        # The boundary inputs whose numbers the region passes while they
        # hold (Op::Input#held?), in input order.
        attr_reader :held_inputs

        # The length of the params Array the program reads: its params,
        # then one number (or nil) per held input (Op::Input#held_index).
        def param_slots
          @params.length + @held_inputs.length
        end

        # ScaleMatch.core of this program (kept: LaneGroups#refresh asks
        # again after every rebuild, and a rebuild elsewhere computes it
        # ahead; see Plan::Rebuild).
        def scale_core
          @scale_core ||= ScaleMatch.core(self).freeze
        end

        # Every graph node with ops in this program (excluding boundary
        # inputs), in order.
        def nodes
          @ops.reject { |op| op.is_a?(Op::Input) }.map { |op| op.is_a?(Op::Param) ? op.constant : op.node }.compact.uniq
        end

        # The tone ops.
        def tones
          @ops.grep(Op::Tone)
        end

        # The tap ops (spied nodes; see Op::Tap).
        def taps
          @taps ||= @ops.grep(Op::Tap)
        end

        # The output type, :real or :complex.
        def output_type
          @output.type
        end

        # A listing of the ops, one per line, with the node that described
        # each (registers after lowering).
        def to_s
          lower
          lines = []
          lines << "Plan for #{@title}" if @title
          lines << "  #{@ops.length} ops (#{@inputs.length} inputs, #{@params.length} params), #{@nslots} scratch slots; output #{@output} (#{@output.type})"
          last_node = nil
          @ops.each do |op|
            label = op.node && !op.node.equal?(last_node) && !op.is_a?(Op::Input) ? "  # #{Plan.node_label(op.node)}" : ''
            last_node = op.node unless op.is_a?(Op::Input)
            lines << format('  %-6s %-58s%s', register_name(op.dst), op.to_s, label)
          end
          lines.join("\n")
        end

        def inspect
          "#<#{self.class.name} #{@ops.length} ops, #{@inputs.length} inputs, output #{@output}>"
        end

        # Lowers the ops to the C executor's words (see fast_plan.c):
        # [words (Int32), scalars (DFloat), objects (Array)].  Cached.
        def lower
          @lowered ||= begin
            low = Lowering.new(self)
            _, _, _, @nslots, @registers = low.result
            @setting_places = low.setting_places
            @word_places = low.word_places
            low.result
          end
        end

        # Writes the ops' settings as their nodes hold them now into the
        # lowered scalars (Op::Base#live_settings), with no compile: a
        # switch or a number a node reads once a block changed (live knobs
        # M5; Plan.settings_changed!, Region#prepare).
        def refresh_settings
          return if @lowered.nil?

          words, scalars = @lowered
          @word_places.each do |op, at|
            op.live_words.each do |i, v|
              next if words[at + i] == v
              words[at + i] = v
              @signature = nil # (regions lower to the same words again: LaneGroups#refresh)
            end
          end
          @setting_places.each do |op, at|
            v = op.live_settings
            i = 0
            while i < v.length
              scalars[at + i] = v[i].to_f
              i += 1
            end
          end
        end

        # The lowered words as a String (see #lower): programs with the same
        # signature have the same ops, registers, and scalar layout, and
        # differ at most in their scalars and objects (the nodes and states
        # they run on), so they can run together (Plan::LaneGroup).
        def signature
          @signature ||= lower[0].to_binary.freeze
        end

        # The register name of +value+ after lowering (for listings).
        def register_name(value)
          lower
          reg = @registers[value]
          return value.to_s unless reg

          kind, idx, _ = reg
          case kind
          when :input then "in#{idx}"
          when :param, :held then "p#{idx}"
          when :held_input then "in#{idx}"
          when :out then 'out'
          else "r#{idx}"
          end
        end

        # Runs the program in C for +count+ samples: +inputs+ are the
        # boundary inputs' buffers (in #inputs order; nil for an optional
        # input that ended), +params+ the Constant values or buffers (in
        # #params order), and +out+ an SFloat or SComplex of at least
        # +count+ samples (by #output_type) that receives the output.
        # Returns +out+.
        def run_c(count, inputs, params, out)
          words, scalars, objects, nslots = lower
          stride = 2 * count
          if nslots > 0 && (@scratch.nil? || @scratch.length < nslots * stride)
            @scratch_stride = [stride, @scratch_stride || 0].max
            @scratch = Numo::SFloat.zeros(nslots * @scratch_stride)
          end
          @scratch ||= Numo::SFloat.zeros(1)
          MB::Sound::FastPlan.run(words, scalars, objects, inputs, params, @scratch, out, count)
        end

        # Runs the program with each op's Ruby mirror for +count+ samples
        # (+inputs+ and +params+ as for #run_c), returning the output buffer.
        def run_ruby(count, inputs, params)
          env = {}
          @ops.each do |op|
            case op
            when Op::Input
              buf = inputs[op.index]
              env[op.dst] = buf && buf.length > count ? buf[0...count] : buf
              # (a held input's number, for operands that take one; FastPlan's REG_INPUT_HELD)
              if buf && op.held? && (h = params[op.held_index]).is_a?(Float)
                (env[Op::HELD] ||= {}.compare_by_identity)[op.dst] = h
              end
            when Op::Param
              v = params[op.index]
              if v.is_a?(Numeric)
                buf = (op.dst.complex? ? Numo::SComplex : Numo::SFloat).new(count)
                buf.fill(v)
                env[op.dst] = buf
                # (a held param's number, for operands that take one; FastPlan's REG_HELD)
                (env[Op::HELD] ||= {}.compare_by_identity)[op.dst] = v.to_f if op.held?
              else
                env[op.dst] = v.length > count ? v[0...count] : v
              end
            else
              if (seen = Thread.current[MIRROR_PROBE])
                Program.note_mirror_kernels(seen, op, MB::Sound::Kernels.probe { op.run_ruby(env, count) })
              else
                op.run_ruby(env, count)
              end
            end
          end
          env.fetch(@output)
        end

        # Thread-local Hash for .record_mirror_kernels.
        MIRROR_PROBE = :mb_sound_plan_mirror_probe

        # Runs the block, returning { op class => { called: [kernel names],
        # undeclared: [kernel names] } }: the registered kernels each kind of
        # op's mirror called inside check mode's Ruby halves (Kernels.probe),
        # and those with a tolerance (a number above 0, or a per-receiver
        # method) that the op lists neither in Op::Base#mirror_kernels nor in
        # #mirror_exact_despite.  For
        # the guard in kernels_check_spec.rb.
        def self.record_mirror_kernels
          outer = Thread.current[MIRROR_PROBE]
          seen = {}
          Thread.current[MIRROR_PROBE] = seen
          yield
          seen
        ensure
          Thread.current[MIRROR_PROBE] = outer
        end

        # Adds the kernels +names+ that +op+'s mirror called to +seen+ (see
        # .record_mirror_kernels).
        def self.note_mirror_kernels(seen, op, names)
          rec = (seen[op.class] ||= { called: [], undeclared: [] })
          rec[:called].concat(names).uniq!
          names.each do |n|
            t = MB::Sound::Kernels.entries.fetch(n).tolerance
            next if t == 0 || op.mirror_kernels.include?(n) || op.mirror_exact_despite.key?(n)

            rec[:undeclared] << n unless rec[:undeclared].include?(n)
          end
        end

        # The tolerance of this program's check (the :plan and :plan_lanes
        # kernels): the largest of its ops' (Op::Base#mirror_tolerance: the
        # registered tolerances of the kernels each op's mirror calls,
        # #mirror_kernels), 0 when every op is exact.
        def mirror_tolerance
          @mirror_tolerance ||= @ops.map(&:mirror_tolerance).max || 0
        end

        # Builds the lowered form (see Program#lower).
        class Lowering
          attr_reader :result

          # [[op, index of its first scalar], ...] of the ops whose settings
          # can change under the program (see Program#refresh_settings).
          attr_reader :setting_places

          # [[op, index of its first word], ...] of the ops that keep a
          # setting in their words (Op::Base#live_words).
          attr_reader :word_places

          def initialize(program)
            @program = program
            @scalars = []
            @setting_places = []
            @word_places = []
            @objects = []
            @regs = {}.compare_by_identity # Value => [kind, index, complex, slot]
            @reg_index = {}.compare_by_identity
            @order = []
            @free = []
            @nslots = 0
            @held_word = {}.compare_by_identity # held input Value => its params index

            allocate
            words = [@order.length, @nslots]
            @order.each do |v|
              kind, idx, complex, slot = @regs[v]
              slot = @held_word.fetch(v) if kind == :held_input
              words.push(REG_KINDS.fetch(kind), idx, complex ? 1 : 0, slot || -1)
            end
            @program.ops.each { |op|
              @word_places << [op, words.length] if op.live_words
              words.concat(encode(op))
            }

            @result = [
              Numo::Int32.cast(words),
              Numo::DFloat.cast(@scalars.empty? ? [0.0] : @scalars),
              @objects,
              @nslots,
              @regs.transform_values { |kind, idx, complex, _| [kind, kind == :slot ? @regs_slot_name[idx] : idx, complex] }
            ]
          end

          private

          # Linear-scan register allocation (see the Program description).
          def allocate
            ops = @program.ops
            @reserved = {}.compare_by_identity
            last_use = {}.compare_by_identity
            ops.each_with_index { |op, i| op.operands.each { |v| last_use[v] = i } }
            @regs_slot_name = {}

            ops.each_with_index do |op, i|
              v = op.dst
              case op
              when Op::Input
                # (a held input's slot word gives where its number is in
                # the params, not a slot)
                define(v, op.held? ? :held_input : :input, op.index, nil)
                @held_word[v] = op.held_index if op.held?
              when Op::Param
                # Params are filled before the ops run, so their slots are
                # their own for the whole program
                define(v, op.held? ? :held : :param, op.index, new_slot)
                @reserved[v] = true
              else
                if v.equal?(@program.output)
                  define(v, :out, 0, nil)
                else
                  define(v, :slot, nil, take_slot)
                end
                # Ops computing several Values (a multichannel Dynamics)
                # take a slot for each before their operands are freed
                extra = op.respond_to?(:extra_dsts) ? op.extra_dsts : nil
                extra&.each { |x| x.equal?(@program.output) ? define(x, :out, 0, nil) : define(x, :slot, nil, take_slot) }
              end

              # Free operands that die here (after the destination is taken)
              op.operands.uniq.each do |o|
                next unless last_use[o] == i
                next if @reserved[o]
                slot = @regs[o]&.last
                @free << slot if slot && !o.equal?(@program.output)
              end

              # A value nobody reads (other than the output) frees its slot
              (extra ? [v] + extra : [v]).each do |x|
                if !last_use.key?(x) && !x.equal?(@program.output) && !@reserved[x] && (slot = @regs[x].last)
                  @free << slot
                end
              end
            end
          end

          def take_slot
            return @free.shift unless @free.empty?

            new_slot
          end

          def new_slot
            @nslots += 1
            @nslots - 1
          end

          def define(v, kind, idx, slot)
            idx = slot if kind == :slot
            @regs_slot_name[slot] = slot if slot
            @regs[v] = [kind, idx, v.complex?, slot]
            @reg_index[v] = @order.length
            @order << v
          end

          def reg(v)
            @reg_index[v] || raise("Value #{v} has no register")
          end

          def scalar(*values)
            @scalars.concat(values.map(&:to_f))
            @scalars.length - values.length
          end

          def const(c)
            scalar(*c.parts)
          end

          # +op+'s settings (Op::Base#live_settings) as scalars, then
          # +rest+; Program#refresh_settings writes them again.
          def settings(op, *rest)
            @setting_places << [op, @scalars.length]
            scalar(*op.live_settings, *rest)
          end

          def encode(op)
            case op
            when Op::Input, Op::Param
              []
            when Op::Fill
              [OPCODES[:fill], reg(op.dst), const(op.value)]
            when Op::LengthSamples
              [OPCODES[:length_samples], reg(op.dst), reg(op.a), const(op.b)]
            when Op::Mul, Op::Add
              name = op.is_a?(Op::Mul) ? :mul : :add
              if op.a.is_a?(Const)
                [OPCODES[:"#{name}s"], reg(op.dst), reg(op.b), const(op.a)]
              elsif op.b.is_a?(Const)
                [OPCODES[:"#{name}s"], reg(op.dst), reg(op.a), const(op.b)]
              else
                [OPCODES[name], reg(op.dst), reg(op.a), reg(op.b)]
              end
            when Op::Div
              if op.b.is_a?(Const)
                [OPCODES[:divs], reg(op.dst), reg(op.a), const(op.b)]
              else
                [OPCODES[:div], reg(op.dst), reg(op.a), reg(op.b)]
              end
            when Op::Pow
              [OPCODES[op.fast ? :powf : :pow], reg(op.dst), reg(op.a), reg(op.b)]
            when Op::Part
              [OPCODES[:part], reg(op.dst), reg(op.a), op.part == :imag ? 1 : 0]
            when Op::Dynamics
              @objects << op.dynamics
              cnum = ->(v) { v.is_a?(Const) ? v.value.to_f : 0.0 }
              [OPCODES[:dynamics], reg(op.dst), op.channels.length, @objects.length - 1, scalar(*op.times.map(&cnum)), op.sides.length,
               *op.channels.map { |v| reg(v) }, *op.extra_dsts.map { |v| reg(v) }, *op.sides.map { |v| reg(v) }, *op.times.map { |v| value_reg(v) }]
            when Op::Tap
              @objects << op.holder
              [OPCODES[:tap], reg(op.dst), reg(op.a), @objects.length - 1]
            when Op::Mix
              [OPCODES[:mix], reg(op.dst), op.terms.length, scalar(*op.weights), *op.terms.map { |t| reg(t) }]
            when Op::PanGain
              [OPCODES[:pan_gain], reg(op.dst), reg(op.a), op.law_id, op.side, scalar(op.scale ? 1 : 0, op.scale || 0)]
            when Op::Decimate
              @objects << op.decimator
              cnum = ->(v) { v.is_a?(Const) ? v.value.to_f : 0.0 }
              [OPCODES[:decimate], reg(op.dst), reg(op.a), value_reg(op.rate), op.mix ? value_reg(op.mix) : -1, @objects.length - 1,
               scalar(cnum.(op.rate), op.mix ? cnum.(op.mix) : 1.0, op.mix ? 1 : 0)]
            when Op::Resonator
              @objects << op.resonator
              cnum = ->(v) { v.is_a?(Const) ? v.value.to_f : 0.0 }
              [OPCODES[:resonator], reg(op.dst), reg(op.a), value_reg(op.freq), value_reg(op.decay), @objects.length - 1,
               scalar(cnum.(op.freq), cnum.(op.decay)), op.modal? ? 1 : 0]
            when Op::Unary
              [OPCODES[:unary], reg(op.dst), reg(op.a), op.function_id]
            when Op::UnisonCopy
              f = op.frequency
              [OPCODES[:unison], reg(op.dst), reg(op.detune), value_reg(f), scalar(op.fraction, f.is_a?(Const) ? f.value.to_f : 0.0)]
            when Op::Copy
              [OPCODES[:copy], reg(op.dst), reg(op.a), 0]
            when Op::NoteFreq
              @objects << op.tuning
              [OPCODES[:note_freq], reg(op.dst), reg(op.a), @objects.length - 1, op.fast ? 1 : 0]
            when Op::Shape
              sh = op.shaper
              @objects << sh.plan_state
              [OPCODES[:shape], reg(op.dst), reg(op.a), @objects.length - 1,
               settings(op)]
            when Op::Tone
              encode_tone(op)
            when Op::Events
              @objects << op.list.data
              [OPCODES[:events], reg(op.dst), @objects.length - 1, 0]
            when Op::Keep
              @objects << [op.target, op.ivar].freeze
              [OPCODES[:keep], reg(op.dst), reg(op.a), @objects.length - 1]
            when Op::Envelope
              encode_envelope(op)
            when Op::Smooth
              @objects << [op.smoother, op.jumps].freeze
              [OPCODES[:smooth], reg(op.dst), reg(op.a), @objects.length - 1, op.reset ? reg(op.reset) : -1]
            when Op::Max
              [OPCODES[:max], reg(op.dst), reg(op.a), reg(op.b)]
            when Op::FilterSvf
              @objects << op.filter
              cnum = ->(v) { v.is_a?(Const) ? v.parts[0] : 0.0 }
              [OPCODES[:svf], reg(op.dst), reg(op.a), value_reg(op.cutoff), value_reg(op.quality), value_reg(op.gain),
               @objects.length - 1, scalar(cnum.(op.cutoff), cnum.(op.quality), cnum.(op.gain), op.gain_input ? 1 : 0)]
            when Op::Clip
              [OPCODES[:clip], reg(op.dst), reg(op.a), scalar(op.lo, op.hi)]
            when Op::Exp
              [OPCODES[:exp], reg(op.dst), reg(op.a), 0]
            when Op::TimeScale
              sc = op.scale
              [OPCODES[:time_scale], reg(op.dst), reg(op.a), scalar(sc.kind == :velocity ? 0 : 1, sc.time_seconds, sc.amount)]
            when Op::FilterBiquad
              @objects << op.filter
              [OPCODES[:biquad], reg(op.dst), reg(op.a), reg(op.cutoff), reg(op.quality), @objects.length - 1, op.type_id]
            when Op::Derivative
              @objects << op.derivative
              [OPCODES[:derivative], reg(op.dst), reg(op.a), @objects.length - 1]
            when Op::Integral
              @objects << op.integral
              [OPCODES[:integral], reg(op.dst), reg(op.a), op.reset ? reg(op.reset) : -1, @objects.length - 1]
            when Op::SampleHold
              @objects << op.hold
              [OPCODES[:sample_hold], reg(op.dst), reg(op.trigger), value_reg(op.source), @objects.length - 1]
            when Op::FourPole
              @objects << op.filter
              cnum = ->(v) { v.is_a?(Const) ? v.parts[0] : 0.0 }
              [OPCODES[:four_pole], reg(op.dst), reg(op.a), value_reg(op.cutoff), value_reg(op.resonance),
               @objects.length - 1, settings(op, cnum.(op.cutoff), cnum.(op.resonance)), value_reg(op.drive)]
            when Op::FilterBank
              @objects << op.bank
              cnum = ->(v) { v.is_a?(Const) ? Kernels::Arithmetic.f32(v.parts[0]) : 0.0 } # (as the node reads a constant node's buffer)
              [OPCODES[:filter_bank], reg(op.dst), op.bank.channels, @objects.length - 1, reg(op.a), op.signals.length,
               scalar(*op.signals.map(&cnum)), *op.extra_dsts.map { |v| reg(v) }, *op.signals.map { |v| value_reg(v) }]
            else
              raise ArgumentError, "No lowering for #{op.class}"
            end
          end

          # See run_tone in fast_plan.c.
          def encode_tone(op)
            tone = op.tone
            state = tone.state
            kernel = op.kernel
            gain, offset = tone.send(:gain_and_offset)
            fade = tone.instance_variable_get(:@fade_band) || [0.0, 0.0]
            wave = case kernel
                   when :synth then Op::Tone::BL_WAVES.fetch(tone.wave_type)
                   when :wavetable then 0
                   else Op::Tone::WAVES.fetch(tone.wave_type)
                   end
            width_value = op.width.is_a?(Const) ? Kernels::Arithmetic.f32(op.width.value) : nil # (as Tone#compute reads it)

            sc = scalar(
              op.frequency.is_a?(Const) ? op.frequency.value : 0,
              op.phase_mod.is_a?(Const) ? op.phase_mod.value : 0,
              width_value || 0.5,
              op.gain.is_a?(Const) ? op.gain.value : 1,
              tone.advance, tone.random_advance, gain, offset, fade[0], fade[1],
              tone.instance_variable_get(:@keep_dc) ? 0 : 1,
              op.width.is_a?(Const) ? 1 : 0,
              op.gain.nil? ? 0 : (op.gain.is_a?(Const) ? 1 : 2),
              op.fast ? 1 : 0,
              op.scan.is_a?(Const) ? op.scan.value : 0,
              tone.plan_pivot
            )

            @objects << [tone, state, op.frequency.is_a?(Const) ? op.frequency.value : nil, width_value].freeze
            [
              OPCODES[:tone], reg(op.dst), @objects.length - 1, Op::Tone::KERNELS.fetch(kernel), wave,
              value_reg(op.frequency), value_reg(op.phase_mod), value_reg(op.width),
              value_reg(op.reset), value_reg(op.target), value_reg(op.gain), value_reg(op.scan), sc
            ]
          end

          # See run_envelope in fast_plan.c.  Parameters filled with a
          # constant (an Op::Fill, e.g. a product folded to zero by
          # Plan::Fold) go to the kernel as numbers, as the float the fill
          # writes, so its runs apply (constants of the patch; see
          # mb_envelope.h).
          def encode_envelope(op)
            config = op.config
            nseg = op.times.length
            filled = ->(v) { v.is_a?(Value) && v.real? && v.op.is_a?(Op::Fill) && v.op.value.real? }
            cval = ->(v) {
              if v.is_a?(Const)
                v.value.to_f
              elsif filled.(v)
                Numo::SFloat[v.op.value.parts[0]][0]
              else
                0.0
              end
            }
            value_reg = ->(v) { filled.(v) ? -1 : value_reg(v) }
            sc = scalar(
              *config[0...9], config.length > 9 ? config[9] : -1,
              *op.times.flat_map.with_index { |t, i| [cval.(t), cval.(op.curves[i]), cval.(op.levels[i])] },
              cval.(op.hold),
              *Op::Envelope::INPUTS.map { |k| v = op.inputs[k]; v.nil? ? Op::Envelope::NIL_VALUES[k] : cval.(v) }
            )
            @objects << [op.envelope, op.envelope.plan_state].freeze
            shapes = op.shapes
            words = [OPCODES[:envelope], reg(op.dst), @objects.length - 1, sc, nseg]
            nseg.times do |i|
              words.push(value_reg.(op.times[i]), value_reg.(op.curves[i]), value_reg.(op.levels[i]), shapes[i])
            end
            words.push(value_reg.(op.hold))
            Op::Envelope::INPUTS.each { |k| words.push(value_reg.(op.inputs[k])) }
            words
          end

          def value_reg(v)
            v.is_a?(Value) ? reg(v) : -1
          end
        end
      end
    end
  end
end
