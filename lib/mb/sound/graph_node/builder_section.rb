require 'weakref'

module MB
  module Sound
    module GraphNode
      # A builder's settings as one place in a sound (live knobs M5; the
      # maintainer's K60 a, 2026-12-21: "a builder's settings live on the
      # builder, `lead/flanger/depth`").  A builder (`.flanger(:jet)`,
      # `.compress(...)`) is a DSL method that wires several nodes and
      # spreads each of its settings over them; its section holds the
      # settings by the builder's own words, and each number among them is
      # a Setting node the inner nodes read, so a turn moves all of them:
      #
      #     def self.build(input, **options)
      #       ...
      #       cells = BuilderSection.new(self, :flanger, input)
      #       depth = cells.live(:depth, depth)       # a number becomes a node (or stays one)
      #       feedback = cells.live(:feedback, feedback)
      #       ...
      #       cells.built(output)                     # the output carries the section
      #     end
      #
      # The settings' ranges, units, and descriptions are the builder's
      # Presettable params (`param :depth, 1.0, range: 0.0..1.0`), whose
      # lines also say +tier:+, +role:+, and +off:+ as GraphNode::Declared's
      # do; a setting without a +param+ line can't be live.
      #
      # Outside a track's build and the console (BuilderSection.live?),
      # #live gives numbers back as they are, so a song script's graph is
      # what it was.  A held Setting plays bit for bit as its number
      # (GraphNode::Held): builders pass Settings through the arithmetic
      # they do with nodes, never through GraphNode.build_setting, which
      # reads a number once.
      #
      # A setting of 0 that leaves a path out at build (`noise: 0`) stays a
      # number if the path is costly (say so with #off): it has no cell,
      # and a turn of it says why.
      class BuilderSection
        include Declared

        # A number one of a builder's settings holds, as a node: a Constant
        # that can follow a knob (#attach_cell), and never read once while
        # building (GraphNode.build_param?).
        class Setting < Constant
          include Declared

          # The section, and the setting's name in it.
          attr_reader :section, :setting

          # +value+ is a number, or a node passed through (a knob, an LFO).
          def initialize(section, setting, value, sample_rate:)
            super(value.is_a?(Numeric) ? value : 0.0, smoothing: false, sample_rate: sample_rate)
            @section = section
            @setting = setting
            @through = nil
            @declared = nil
            read_from(value) unless value.is_a?(Numeric)
          end

          # { setting => Declaration }: its one setting, as the section
          # declares it, read and written here, so a cable into it lands
          # on this node.
          def declared
            @declared ||= { @setting => @section.declared.fetch(@setting).on(reader: -> { declared_value }, writer: ->(node) { read_from(node) }) }.freeze
          end

          def declared_value(_name = nil)
            @through || @follow || @constant
          end

          # The number it holds now (a knob's, followed), or 0 while a signal
          # passes through.
          def held_number
            return 0.0 if @through
            (@follow ? @follow.knob.latest_value : @constant).to_f
          end

          # Reads +node+ from its next block on: a cell's reader, which
          # plans read in place of the number with no re-plan, or a
          # cable's map node (a cable written as the sound builds, or a live
          # member cable), passed through.
          def read_from(node)
            reader = GraphNode.climb_tee_tree(node)
            if reader.is_a?(Knob) || reader.is_a?(Knob::Reader)
              through = @through
              @through = nil
              @follow = reader.is_a?(Knob) ? node.get_sampler : reader
              @follow.sample_rate = @sample_rate
              @param_state[0] = 0
              Plan.settings_changed!
              Plan.changed(self, structure: true) if through
            else
              @through = node.get_sampler
              Plan.changed(self, structure: true)
            end
            @derived&.each(&:source_changed)
            self
          end

          # (a builder inside .oversample: what it reads runs at its rate)
          def at_rate(rate)
            super
            src = @through || @follow
            src.sample_rate = @sample_rate if src.respond_to?(:sample_rate=)
            self
          end
          alias sample_rate= at_rate

          # Notes +node+ (a Derived), whose plan changes when this setting
          # starts or stops passing a signal through.
          def derives(node)
            (@derived ||= []) << node
            node
          end

          # True while it passes a signal through.
          def through? = !@through.nil?

          # The knob followed, or nil.
          def following = @through ? nil : super

          def sources = { value: @through || @follow || @constant }

          def sample(count)
            return super unless @through
            @held = nil
            @through.sample(count)
          end

          def held_value = @through ? nil : super

          def plan_describe(p) = @through ? p[@through] : super
          def plan_inputs = @through ? [@through] : super

          def to_s = "#{@section.word} #{@setting} (#{@through || @follow || @constant})"
        end

        # A number worked out from a Setting (`1 - mix`; BuilderSection#derive).
        # While the setting rests it is the block's number for it, as the
        # builder works it out from a written number; while a turn moves it,
        # the block on its samples; while a signal passes through it, the
        # block's nodes.  (Nodes alone are a float32 step off at rest: 1 -
        # 0.6 in float32 isn't 0.4's.)
        class Derived < Constant
          # +values+ are Settings, or plain numbers beside one.
          def initialize(*values, &number)
            @values = values
            @settings = values.grep(Setting)
            super(number.(*values.map { |v| v.is_a?(Setting) ? v.held_number : v }), smoothing: false, sample_rate: @settings.first.sample_rate)
            @number = number
            @from = nil
            @held = nil
            @readers = Array.new(values.length) # (its own readers of the settings' knobs)
            @nodes = nil
            @param_state[0] = 0 # (asked every block: #plan_param)
            source_changed
          end

          # A setting started or stopped passing a signal through.
          def source_changed
            was = @nodes
            @nodes = @settings.any?(&:through?) ? (@nodes || Recipe.quietly { @number.(*@values) }.get_sampler) : nil
            @nodes.sample_rate = @sample_rate if @nodes && @nodes.sample_rate != @sample_rate
            Plan.changed(self, structure: true) unless was.equal?(@nodes)
          end

          def sources = @nodes ? { value: @nodes } : @settings.each_with_index.to_h { |x, i| [i == 0 ? :value : :"value_#{i}", x] }

          def sample(count)
            v = plan_param(count)
            v.is_a?(Numeric) ? steady_buffer(count) : v
          end

          def held_value = @held

          # This block's number while the settings rest, else its samples.
          def plan_param(count)
            if @nodes
              @held = nil
              return @nodes.sample(count)
            end
            now = @values.each_with_index.map { |v, i| read_value(v, i, count) }
            unless now.all?(Numeric)
              @held = nil
              return @number.(*now)
            end
            unless now == @from
              @from = now
              @constant = @number.(*now)
            end
            @held = @constant.to_f
          end

          def plan_describe(p) = @nodes ? p[@nodes] : super
          def plan_inputs = @nodes ? [@nodes] : super
          def plan_snapshot = [@constant, @from, @readers.map { |r| r&.plan_snapshot }]

          def plan_restore(snapshot)
            @constant, @from, readers = snapshot
            @readers.zip(readers) { |r, st| r&.plan_restore(st) }
          end

          def at_rate(rate)
            super
            [*@readers.compact, *@nodes].each { |r| r.sample_rate = @sample_rate }
            self
          end
          alias sample_rate= at_rate

          private

          def read_value(v, i, count)
            return v unless v.is_a?(Setting)
            k = v.following or return v.constant
            r = @readers[i]
            r = @readers[i] = k.get_sampler.tap { |x| x.sample_rate = @sample_rate } unless r && r.knob.equal?(k)
            r.plan_param(count)
          end
        end

        # True where a builder's numbers become Settings: where written
        # arithmetic does (MapNode.operands_here?: a track's build, the
        # console).
        def self.live? = MapNode.operands_here?

        # The builder's DSL word (:flanger), the module declaring its params
        # (extends Presettable), and its audio inputs (nodes).
        attr_reader :word, :builder, :inputs

        # Why each setting without a cell has none ({ setting => why }; see
        # #off): what the builder said, else that nothing here moves it, so
        # every declared setting turns or says why.
        def offs
          declared.keys.to_h { |n| [n, @offs[n] || "#{@word} reads #{n}: once, when it is built"] }.reject { |n, _| setting(n) }
        end

        def initialize(builder, word, input)
          @builder = builder
          @word = word
          list = BuilderSection.channels(input)
          @inputs = list.map { |x| GraphNode.climb_tee_tree(x) }
          @sample_rate = list.first.sample_rate
          @live = BuilderSection.live?
          @values = {}
          @offs = {}
          @blocks = []
          @declared_cells = nil
          @container_path = nil
          @graph_node_name = nil
          @output = nil
        end

        # True if this call's settings are live (BuilderSection.live?).
        def live? = @live

        # +value+ of setting +name+ for the inner nodes, where settings are
        # live, by what it is:
        #
        # - a number, a gain in dB (its gain), a frequency (`0.5.hz`, its Hz):
        #   a Setting holding that number;
        # - a knob, a `param` of the instrument, or a signal: a Setting
        #   passing it on, so it moves without a rebuild and an LFO's range is
        #   a cable's;
        # - anything else (a musical length whose number means something
        #   else here, `rate: 2.bars`; a word; nil): the value itself, and no
        #   cell.  A length that is a time is the builder's to turn into
        #   seconds first.
        #
        # Elsewhere the value itself, always.
        def live(name, value)
          return value unless @live

          raise ArgumentError, "#{@word} #{name}: no param line declares it (param #{name.inspect}, ... in #{@builder})" unless declared.key?(name)
          number = case value
                   when Pitch then value.constant? ? value.frequency.to_f : nil
                   when Decibels then value.to_f
                   when Numeric then value.real? ? value : nil
                   end
          unless number || (value.is_a?(GraphNode) && !value.is_a?(Pitch))
            off(name, "#{RubyValue.text(value) || value.inspect} isn't a number it can turn from") unless value.nil?
            return value
          end
          @values[name] = Setting.new(self, name, number || value, sample_rate: @sample_rate)
        end

        # What the block works out from +value+ (#live's result), for a
        # number that is a setting's by arithmetic:
        #
        #     dry = cells.derive(mix) { |m| 1 - m }
        #
        # The block takes a number, a node, or a block of samples (Numo), and
        # gives the same: at rest a cell plays the number the written one
        # would.
        #
        # From several settings, `cells.derive(level, drive) { |l, d| l / d }`:
        # the block takes them in order, numbers and samples mixed.
        def derive(*values, &block)
          settings = values.grep(Setting)
          return block.(*values) if settings.empty?
          raise ArgumentError, "#{@word}: derive takes settings and numbers (got #{values.map(&:class).join(', ')})" unless values.all? { |v| v.is_a?(Setting) || v.is_a?(Numeric) }
          d = Derived.new(*values, &block)
          settings.each { |x| x.derives(d) }
          d
        end

        # Notes that setting +name+ can't turn as this call was written (a
        # 0 that leaves a costly path out, a law with fixed ends), and
        # +why+ in words for a turn of it.  Returns nil.
        def off(name, why)
          @offs[name] = why if @live
          nil
        end

        # Notes nodes that user code built inside the builder (an insert
        # block's result): they are named under the section.
        def block(node)
          @blocks << node if node.respond_to?(:sample)
          node
        end

        # Gives +output+ (the node or bundle the builder returns) this
        # section, and returns it.
        def built(output)
          return output unless @live

          BuilderSection.channels(output).each { |o| o.builder_section = self unless @inputs.any? { |i| i.equal?(o) } }
          @output = WeakRef.new(output)
          output
        end

        # The nodes of +x+, a node or a bundle.
        def self.channels(x) = x.is_a?(MultiOutput) ? x.outputs.to_a : [x]

        # The settings' declarations ({ name => Declaration }), from the
        # builder's param lines.
        def declared
          @declared ||= BuilderSection.declarations(@builder)
        end

        def self.declarations(builder)
          (@declarations ||= {}.compare_by_identity)[builder] ||= builder.preset_params.to_h { |n, p|
            o = builder.param_settings(n)
            opt = p.choices? || p.type == :boolean
            [n, Declaration.new(name: n, declaration: p, kind: opt ? :option : :param, tier: o[:tier] || (opt ? :swap : :live), role: o[:role] || :mod, off: o[:off],
                                reader: -> { setting(n) ? setting(n).declared_value : @values[n] },
                                writer: ->(node) { setting(n).read_from(node) }, description: p.description, place: o[:place], owner: builder)]
          }.freeze
        end

        # The Setting of +name+, or nil (a number not live, a node given).
        def setting(name)
          v = @values[name]
          v if v.is_a?(Setting)
        end

        # The nodes given for settings ({ name => node }: an LFO into
        # `depth:`), numbers and knobs left out.
        def given_nodes
          @values.transform_values { |v| GraphNode.climb_tee_tree(v.is_a?(Setting) ? v.declared_value : v) if v.respond_to?(:sample) }
            .select { |_, v| v.respond_to?(:sample) && !v.is_a?(Knob) && !v.is_a?(Knob::Reader) }
        end

        # (see #block)
        def block_nodes = @blocks.map { |b| GraphNode.climb_tee_tree(b) }

        # The name the code gave the builder's output (`.named('wash')`).
        def named?
          o = output
          !o.nil? && [o, *(o.outputs if o.is_a?(Channels))].any? { |x| Recipe.config_of(x).any? { |c| c.name == :named } }
        end

        def graph_node_name
          return @word.to_s unless named?
          [output, *BuilderSection.channels(output)].find { |x| x.named? }&.graph_node_name || @word.to_s
        end

        def output
          @output&.weakref_alive? ? @output.__getobj__ : nil
        end

        def channel_group = nil

        def to_s = "#{@word} (#{@values.keys.join(', ')})"
        def inspect = "#<BuilderSection #{self}>"
      end

      IvarPreset.declare(self, :@builder_section)

      # The section of the builder this node is an output of, or nil (see
      # BuilderSection).
      attr_accessor :builder_section
    end
  end
end
