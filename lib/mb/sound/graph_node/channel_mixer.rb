require 'forwardable'

module MB
  module Sound
    module GraphNode
      # Mixes N input channels into M output channels with an M×N matrix of
      # gains: output j is the sum of gain[j][i] times input i.  Gains may be
      # numbers, complex numbers, or per-sample arrays computed from graph
      # nodes.
      #
      # Each mixing law is a subclass (Pan, Balance, Width, Mono, MidSide,
      # FromMidSide, Swap, Matrix, Position) that declares its channel
      # counts, parameters, and options, and computes the gains:
      #
      #     class Pan < ChannelMixer
      #       channels 1 => 2
      #       param :position, default: 0, range: -1.0..1.0
      #       option :law, default: :equal_power, values: PanLaws::LAWS
      #
      #       def gains_for(position:)
      #         left, right = PanLaws.gains(option(:law), position)
      #         [[left], [right]]
      #       end
      #     end
      #
      # Parameters are numbers or graph nodes (read every sample).  When every
      # parameter is a number, the gains are computed once; otherwise
      # #gains_for receives one NArray per node parameter for each buffer, so
      # gain formulas should work on both (see .math).
      #
      # Complex gains (phase positioning, matrix surround) need complex
      # inputs: real inputs pass through a Filter::HilbertIIR to become
      # analytic signals, and the outputs are their real parts.  If any input
      # is already complex, the outputs stay complex.
      #
      # The mixer itself holds the outputs (see #outputs); the DSL methods
      # (GraphNode#pan, #balance, #width, #mono, #matrix, #position, ...)
      # return them as a Channels bundle, or the single output node.
      class ChannelMixer
        include MultiOutput
        include Nameable
        node_traits memory: :none

        # One output channel of a ChannelMixer.
        class Output
          extend Forwardable

          include GraphNode
          include GraphNode::SampleRateHelper
          include GraphNode::NodeOutput
          node_traits memory: :none

          def_delegators :@mixer, :sample_rate

          # The index of this output.
          attr_reader :index

          def initialize(mixer:, index:)
            @owner = mixer
            @mixer = mixer
            @index = index
          end

          def sample(count)
            @mixer.sample_internal(count, @index)
          end

          # Sets the sample rate of the whole mixer and its inputs.
          def sample_rate=(rate)
            @mixer.sample_rate = rate
            self
          end

          def sources
            { mixer: @mixer }
          end

          def to_s
            "#{@mixer} output #{@index + 1} of #{@mixer.outputs.length}"
          end

          # The mixer, which the plan layer computes in a region of its own
          # (see MB::Sound::Plan::MultiDescribable): this output is planned
          # while the mixer is.
          def plan_owner
            @mixer
          end
        end

        # Passes complex input through, and converts real input to an
        # analytic signal with Filter::HilbertIIR (for complex gains).
        class Analytic
          include GraphNode
          include GraphNode::SampleRateHelper
          # (its Hilbert filter: #carry_adopt)
          node_traits memory: :short, carry: :adopt

          # Takes over +old+'s Hilbert filter (Session::Carry's adoption).
          def carry_adopt(old)
            NodeTraits.swap_ivars(self, old, ADOPT_IVARS)
          end

          ADOPT_IVARS = %i[@hilbert @complex_input].freeze

          def initialize(source, sample_rate:)
            @source = source.get_sampler
            @sample_rate = sample_rate.to_f
            @hilbert = nil
            @complex_input = false
            @node_type_name = 'Analytic'
          end

          # True once a complex buffer has come through (the input was
          # already analytic).
          def complex_input?
            @complex_input
          end

          def sample(count)
            data = @source.sample(count)
            return nil if data.nil?

            if data.is_a?(Numo::SComplex) || data.is_a?(Numo::DComplex)
              @complex_input = true
              data
            else
              @hilbert ||= MB::Sound::Filter::HilbertIIR.new(sample_rate: @sample_rate)
              @hilbert.process(data)
            end
          end

          def sample_rate=(rate)
            super
            @hilbert&.sample_rate = rate
            self
          end

          def sources
            { input: @source }
          end
        end

        # The declaration words of mixer classes (.param, .option).
        module Settings
          # Declares a parameter: a number or graph node, given to #gains_for
          # by name.  +range+ documents (and checks, for numbers) the
          # expected values.  Builds an MB::Sound::Param (the record every
          # declaration form builds; checked where declared).
          #
          # A class that includes Turns gives a +role:+ too, and its
          # setting is a knob in every track (live knobs M5): +knob:+ its
          # range there where +range+ checks nothing (a width), +place:+
          # where the DSL call takes it.
          def param(name, default:, range: nil, role: nil, knob: nil, place: nil, description: nil)
            own_params[name] = MB::Sound::Param.declare(name, default, range: range)
            return unless role
            declare_setting(name, :param, MB::Sound::Param.declare(name, default.to_f, range: knob || range, description: description), role: role, place: place,
                            read: -> { @param_values[name] }, write: ->(node) { read_param(name, node) }, tier: :live)
          end

          # Declares an option: a fixed setting chosen when the mixer is
          # created, one of +values+ if given.  Builds an MB::Sound::Param
          # (its range the list of choices), as .param does.
          # With +role:+, a switch in every track (see .param).
          def option(name, default:, values: nil, role: nil, place: nil, description: nil)
            own_options[name] = MB::Sound::Param.declare(name, default, range: values)
            return unless role
            declare_setting(name, :option, MB::Sound::Param.declare(name, default, range: values, description: description), role: role, place: place,
                            read: -> { @options[name] }, write: ->(v) { turn_option(name, v) }, tier: :switch)
          end

          private

          def declare_setting(name, kind, param, role:, place:, read:, write:, tier:)
            note_declares
            own_declared[name] = Declared::Declaration.new(
              name: name, declaration: param, kind: kind, tier: tier, role: role, off: nil, reader: read, writer: write,
              description: param.description, place: place, owner: self
            )
          end
        end
        extend Settings

        # Included by the mixers whose settings are knobs in every track (live
        # knobs M5; GraphNode::Declared), before they declare them with the
        # words above.
        module Turns
          def self.included(base)
            base.include(Declared)
            base.singleton_class.prepend(Settings) # (over Declared's own words)
          end
        end

        class << self
          # Declares the channel counts as `inputs => outputs`: an Integer, or
          # :any for any number of channels (Integer outputs only).
          def channels(spec = nil)
            if spec
              raise ArgumentError, 'Declare channels as inputs => outputs' unless spec.is_a?(Hash) && spec.length == 1
              @channels = spec.first
            end
            @channels || superclass.instance_variable_get(:@channels)
          end

          # The parameters declared by this class and its superclasses.
          def params
            (superclass.respond_to?(:params) ? superclass.params : {}).merge(own_params)
          end

          # The options declared by this class and its superclasses.
          def options
            (superclass.respond_to?(:options) ? superclass.options : {}).merge(own_options)
          end

          # Returns Numo::NMath for an NArray and Math for a number, so gain
          # formulas work on both (e.g. `math(x).cos(x)`).
          def math(value)
            value.is_a?(Numo::NArray) ? Numo::NMath : Math
          end

          private

          def own_params
            @own_params ||= {}
          end

          def own_options
            @own_options ||= {}
          end
        end

        # The output nodes, one per output channel.
        attr_reader :outputs

        # The input nodes (sampler branches).
        attr_reader :inputs

        attr_reader :sample_rate

        # Creates a mixer for +inputs+ (a node, a Channels bundle or other
        # multi-output node, or an Array of nodes) with parameter and option
        # values by name (see .param and .option).
        def initialize(inputs, sample_rate: nil, **settings)
          inputs = input_list(inputs)
          @sample_rate = (sample_rate || inputs.first.sample_rate).to_f

          in_spec, out_spec = self.class.channels
          if in_spec.is_a?(Integer) && inputs.length != in_spec
            raise ArgumentError, "#{self.class.name.split('::').last} needs #{in_spec} input channel#{in_spec == 1 ? '' : 's'} (got #{inputs.length})"
          end

          @param_values = {}
          @options = {}

          # Set lazily or only in some configurations; nil here keeps one
          # object shape per class
          @fast_gains = nil
          @declared_cells = nil # (Declared's, for the classes that include it)
          @container_path = nil
          @held_values = @held_gains = @held_fast = nil # (#mix_held)
          @data_list = nil
          @value_list = nil
          @last_gains = nil
          @spare_output = nil
          @own_output = nil

          # Set by the plan layer (see MB::Sound::Plan::MultiDescribable;
          # GraphNodes preset these through GraphNode::IvarPreset)
          @plan_bypass = nil
          @plan_installations = nil
          @plan_member = nil
          @plan_region = nil
          @plan_observed = nil
          @plan_handoff = nil
          @plan_restart = nil
          @plan_excluded = nil

          setup(inputs, settings)

          self.class.params.each do |name, spec|
            set_param(name, settings.key?(name) ? settings.delete(name) : spec.default, spec)
          end
          self.class.options.each do |name, spec|
            # (Param checks: raise in scripts and specs, warn and use the
            # default live; unknown choices suggest the nearest)
            @options[name] = settings.key?(name) ? spec.check(settings.delete(name)) : spec.default
          end
          raise ArgumentError, "Unknown settings for #{self.class.name}: #{settings.keys.join(', ')}" unless settings.empty?

          @complex = complex_gains?
          @inputs = inputs.map { |inp|
            @complex ? Analytic.new(inp, sample_rate: @sample_rate) : inp.get_sampler
          }
          @inputs.each do |inp|
            inp.sample_rate = @sample_rate if inp.respond_to?(:sample_rate=) && inp.sample_rate != @sample_rate
          end

          @gains = numeric_params? ? gains_for(**@param_values) : nil

          # Real numeric gains mix single-precision inputs in C
          # (MB::FastSound.matrix_mix)
          @fast_gains = fast_gains_of(@gains)

          output_count = out_spec.is_a?(Integer) ? out_spec : output_channels
          @outputs = Array.new(output_count) { |idx| Output.new(mixer: self, index: idx) }.freeze

          @sampled = Set.new
          @output_data = nil
        end

        # (the settings of a bundle of these outputs, for printing:
        # Session::Container)
        def declared_node = self

        # (a mixer is one node whatever its channels)
        def channel_group = nil

        # The value of option +name+.
        def option(name)
          @options.fetch(name)
        end

        # The parameter values by name: numbers, or the graph nodes given.
        def params
          @param_values.transform_values { |v| v.respond_to?(:original_source) ? v.original_source : v }
        end

        # #params with the declared ranges (see Traversable#param_info).
        def param_info
          params.to_h { |name, v| [name, Traversable.describe_param(v, self.class.params[name]&.range)] }.freeze
        end

        # The current gain matrix (Arrays of rows; per-sample NArrays for
        # node parameters, from the last buffer).
        def gains
          @gains || @last_gains
        end

        # Returns the M×N gain matrix for the given parameter values (numbers
        # or NArrays).  Implemented by subclasses.
        def gains_for(**params)
          raise NotImplementedError, "#{self.class} must implement #gains_for"
        end

        # The inputs and node parameters (for graph traversal and sample rate
        # changes).
        def sources
          @inputs.map.with_index { |inp, idx| [:"input_#{idx + 1}", inp] }.to_h.merge(
            @param_values.select { |_, v| v.respond_to?(:sample) }
          )
        end

        # Sets the sample rate of the inputs and node parameters.
        def sample_rate=(rate)
          @sample_rate = rate.to_f
          sources.each_value do |src|
            src.sample_rate = @sample_rate if src.respond_to?(:sample_rate=)
          end
          self
        end
        alias at_rate sample_rate=

        # Called by Output#sample: computes a frame of every output (the first
        # time any output is sampled, or when an output is sampled again;
        # see #plan_frame), and returns output +index+.
        def sample_internal(count, index)
          if @sampled.include?(index) || @output_data.nil?
            if @sampled.length != 0 && @sampled.length != @outputs.length
              warn "#{self} output #{index} sampled again before other outputs"
            end
            @sampled.clear
            @output_data = plan_frame(count)
          end

          return nil if @output_data.nil?

          @sampled << index

          # A reused buffer, like most nodes return; it is overwritten two
          # frames later
          @output_data[index]
        end

        # Plan layer (see MB::Sound::Plan::MultiDescribable): a mixer with
        # real number gains computes each output as a weighted sum of its
        # inputs (Plan::Op::Mix, the steps of MB::FastSound.matrix_mix), in
        # a region of its own with the nodes only it reads (a unison's
        # oscillators and their pitch), copying out every output but the
        # first (Plan::Op::Output).  Its Output nodes stay outside, read by
        # other regions as boundary inputs.
        include Plan::MultiDescribable

        def plan_inputs
          @inputs + @param_values.values.select { |v| v.respond_to?(:sample) }
        end

        def plan_unsupported_reason
          return 'complex gains (an analytic input stage)' if @complex
          return nil if @fast_gains

          plan_moving_reason
        end

        def plan_describe(p)
          terms = @inputs.map { |inp| p[inp] }
          return plan_describe_moving(p, terms) unless @fast_gains

          rows, cols = @fast_gains.shape
          Array.new(rows) { |j| p.mix(terms, Array.new(cols) { |k| @fast_gains[j, k] }) }
        end

        # nil if a subclass describes its gains moving with node parameters
        # (#plan_describe_moving) in the current settings, else why not.
        def plan_moving_reason
          'gains moving with node parameters'
        end

        # The outputs' Values for gains moving with node parameters, from
        # the inputs' Values +terms+ (subclasses whose #plan_moving_reason is
        # nil: Pan, Balance, and Unison's spread; plan-fusion-2), computing
        # exactly what #gains_for and #mix (or #mix_params) give.
        def plan_describe_moving(p, terms)
          raise Plan::Unsupported.new(self, plan_moving_reason)
        end

        # One frame of every output (an Array of buffers, or nil once an
        # input ended): from the plan region rooted here while it plans,
        # else (unplanned, or the region running its nodes unfused) from
        # this mixer's own code.
        def plan_frame(count)
          unless @plan_bypass
            # A frame a lane group computed for this mixer's replaced region
            # (see Plan::LaneGroup#hand_off)
            if (handoff = @plan_handoff)
              @plan_handoff = nil
              buf = handoff[0].take_handoff(handoff[1], count)
              return handoff[1].planned_frame(buf) unless buf.equal?(Plan::LaneGroup::NO_HANDOFF)
            end

            region = @plan_region
            return region.sample_outputs(count) if region && !region.unfused
          end

          compute_frame(count)
        end

        # Samples the inputs and node parameters, and mixes them into new
        # output buffers (an Array), or returns nil if an input ended.
        def compute_frame(count)
          # Outputs are written into the output buffers of the frame
          # before last (two sets alternate, so the last frame's buffers
          # stay valid while a Tee shares them), so an input that is one
          # of them (e.g. a direct feedback loop) is copied first.  The
          # input and parameter lists are reused (no allocations per
          # buffer when the lengths match).
          data = (@data_list ||= Array.new(@inputs.length))
          length = nil
          ended = false
          idx = 0
          while idx < @inputs.length
            d = @inputs[idx].sample(count)
            d = d.dup if d && (@own_output&.any? { |o| o.equal?(d) } || @spare_output&.any? { |o| o.equal?(d) })
            data[idx] = d
            if d.nil?
              ended = true
            elsif length.nil? || d.length < length
              length = d.length
            end
            idx += 1
          end
          return nil if ended

          values = (@value_list ||= {})
          rest = true # (every parameter a number, or at rest)
          @param_values.each do |name, v|
            held = nil
            if v.respond_to?(:sample)
              node = v
              v = v.sample(count)
              held = held_param(node) if v.is_a?(Numo::NArray) && v.length >= count
            end
            values[name] = held || v
            rest = false if held.nil? && v.is_a?(Numo::NArray)
            if v.nil?
              ended = true
            elsif v.is_a?(Numo::NArray) && v.length < length
              length = v.length
            end
          end
          return nil if ended

          if data.any? { |d| d.length > length } || values.any? { |_, v| v.is_a?(Numo::NArray) && v.length > length }
            data = data.map { |d| d.length > length ? d[0...length] : d }
            values = values.transform_values { |v| v.is_a?(Numo::NArray) && v.length > length ? v[0...length] : v }
          end

          return mix(@gains, data) if @gains
          return mix_held(values, data) if rest

          mix_params(values, data) || mix(@last_gains = gains_for(**values), data)
        end

        # A description with the mixing law, options, and parameters.
        def to_s
          law = self.class.name.split('::').last
          opts = @options.map { |k, v| "#{k}: #{v}" }
          prms = params.map { |k, v| "#{k}: #{v.is_a?(Numeric) ? MB::M.sigfigs(v, 4) : v}" }
          details = (opts + prms).join(', ')
          details.empty? ? law : "#{law} (#{details})"
        end

        private

        # Called before parameters are read, with the input list and the
        # remaining settings; subclasses may add parameters (see #add_param)
        # or consume settings.
        def setup(inputs, settings)
        end

        # Subclasses may mix node parameters' buffers +values+ (by name) and
        # inputs +data+ without #gains_for and #mix, returning the outputs
        # (setting @last_gains for #gains), or nil to use them.  The results
        # must be exactly those of #gains_for and #mix.
        def mix_params(values, data)
          nil
        end

        # The number parameter node +node+ held for the whole of the buffer
        # last read from it, as every number operand reads a knob or Constant
        # at rest (GraphNode::Held), or nil.
        def held_param(node) = Held.exact_value(node)

        # Mixes with every parameter at rest: the gains of its numbers, worked
        # out once while they hold, as those of numbers written in the code.
        def mix_held(values, data)
          unless values == @held_values
            @held_values = values.dup
            @held_gains = gains_for(**values)
            @held_fast = fast_gains_of(@held_gains)
          end
          @last_gains = @held_gains
          mix(@held_gains, data, @held_fast)
        end

        # Real number gains as the matrix the C mixer takes, or nil.
        def fast_gains_of(gains)
          Numo::DFloat.cast(gains) if gains && !@complex && gains.flatten.all? { |g| g.is_a?(Numeric) && g.real? }
        end

        # The number of outputs, for classes declaring :any outputs.
        def output_channels
          raise NotImplementedError, "#{self.class} must declare its output channel count or implement #output_channels"
        end

        # True if the gains are complex (inputs then pass through Analytic).
        def complex_gains?
          false
        end

        # Adds an instance parameter (e.g. one per Matrix entry).
        def add_param(name, value)
          set_param(name, value, nil)
        end

        def set_param(name, value, decl)
          if value.respond_to?(:sample)
            node = value.get_sampler
            node.sample_rate = @sample_rate if node.respond_to?(:sample_rate=) && node.sample_rate != @sample_rate
            @param_values[name] = node
          elsif value.is_a?(Numeric)
            # (Param checks: raise in scripts and specs, live limit and warn)
            value = decl.check(value) if decl && value.real?
            @param_values[name] = value
          else
            raise ArgumentError, "#{name} must be a number or a graph node (got #{value.inspect})"
          end
        end

        # Reads +node+ for parameter +name+ from the next block on: a cell's
        # reader as it is (a plan reads it as its number).
        def read_param(name, node)
          node = node.get_sampler unless node.is_a?(Knob::Reader)
          node.sample_rate = @sample_rate if node.sample_rate != @sample_rate
          @param_values[name] = node
          @gains = @fast_gains = nil
        end

        # Another choice for option +name+ from the next block on.  (Gains
        # that move ask for it each block; fixed ones are worked out again.)
        def turn_option(name, value)
          return if @options[name] == value
          @options[name] = value
          @held_values = nil
          return if @gains.nil?
          @gains = gains_for(**@param_values)
          @fast_gains = fast_gains_of(@gains)
          Plan.changed(self, structure: true)
        end

        # True once a track may turn option +name+: its plan then has what
        # every choice needs.
        def turns?(name) = @declared_cells&.key?(name)

        def numeric_params?
          @param_values.values.all?(Numeric)
        end

        # Returns output data: each output is the sum of gain times input,
        # skipping zero gains, as real parts unless an input was complex.
        # Real numeric gains with single-precision inputs mix in C, into the
        # previous output buffers when they fit.
        def mix(gains, data, fast = @fast_gains)
          if fast && data.all? { |d| d.is_a?(Numo::SFloat) }
            # (no Arrays when every input is contiguous: every buffer)
            length = nil
            data.each { |d| length = d.length if length.nil? || d.length < length }
            data = data.map { |d| d.contiguous? ? d : d.dup } unless data.all?(&:contiguous?)
            # (into the buffers of the frame before last; see #compute_frame)
            into = @spare_output
            @spare_output = @own_output
            if into.nil? || into.length != fast.shape[0] || into.any? { |o| !o.is_a?(Numo::SFloat) || o.length != length }
              into = Array.new(fast.shape[0]) { Numo::SFloat.zeros(length) }
            end
            return @own_output = MB::Sound::Kernels.matrix_mix(fast, data, into)
          end

          real_out = @complex && @inputs.none? { |inp| inp.complex_input? }

          gains.map { |row|
            out = nil
            row.each_with_index do |g, i|
              next if g.is_a?(Numeric) && g == 0
              term = g * data[i]
              out = out.nil? ? term : out + term
            end
            out ||= data[0].class.zeros(data[0].length)
            out = out.real if real_out && (out.is_a?(Numo::SComplex) || out.is_a?(Numo::DComplex))
            out
          }
        end

        def input_list(inputs)
          list = if inputs.is_a?(Array)
                   inputs.flat_map { |i| i.respond_to?(:outputs) ? i.outputs : [i] }
                 elsif inputs.respond_to?(:outputs)
                   inputs.outputs
                 else
                   [inputs]
                 end
          raise ArgumentError, 'A mixer needs at least one input' if list.empty?
          raise ArgumentError, 'Mixer inputs must be graph nodes' unless list.all? { |i| i.respond_to?(:sample) }
          list
        end
      end
    end
  end
end
