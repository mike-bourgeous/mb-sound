module MB
  module Sound
    module GraphNode
      # Parameters a node class declares (live knobs M1a; the maintainer's
      # pick, 2026-12-18: `param` and `option` on the class, as ChannelMixer
      # declares its own): what the node's settings are, with their range,
      # unit, and curve (an MB::Sound::Param), when a change lands (+tier:+),
      # how panels group them (+role:+), and the value that means "off" where
      # 0 is special (+off:+).
      #
      #     class FourPole
      #       include Declared
      #       param :cutoff, -> { (20.hz..20000.hz).at(1000.hz) }, role: :tone
      #       param :drive, -> { (0.0..16.0).at(0.0) }, role: :tone, off: 0.0,
      #         read: -> { @drive || @filter.drive }, write: ->(node) { ... }
      #     end
      #
      #     lp = 110.hz.saw.lp4(800)
      #     lp[:cutoff]          # => #<Parameter lp4 cutoff 800.0>
      #     lp[:cutoff].value    # => 800.0
      #     lp.declared.keys     # => [:cutoff, :resonance, :drive]
      #
      # A node built outside a container keeps its numbers as it always has.
      # Inside one (a track's instrument, a console player: Session::Container)
      # every declared parameter gets a cell, a Session knob named by its
      # path (:"lead/filter/drive"), and the node reads it (#attach_cell):
      # a turn lands at the next block without a re-plan.  A parameter
      # given a knob reader in the code (the panel's :"lead/cutoff") is that
      # knob already: no second cell.
      #
      # The declaration (a Proc returning a default or a ranged default,
      # built on first read so units exist) goes through MB::Sound::Param,
      # the one declaration record (params.md).  +read:+ gives the node's
      # current value as written (a number, or a node such as a knob reader
      # or an LFO); +write:+ makes the node read a graph node (a cell's
      # reader) instead.  The defaults read and write @name.
      module Declared
        # When a change of a parameter lands (plan.md §1): :live (the next
        # block, sample by sample), :switch (a kernel switch, next block),
        # :note (the next note), :swap (a rebuild, crossfaded).
        TIERS = [:live, :switch, :note, :swap].freeze

        # How panels group parameters.
        ROLES = [:pitch, :tone, :level, :time, :mix, :shape, :mod].freeze

        # One declared parameter of a class.  +param+ builds (and caches)
        # the MB::Sound::Param.
        class Declaration
          attr_reader :name, :kind, :tier, :role, :off, :reader, :writer, :description

          # Where the DSL call that makes the node takes this parameter: an
          # argument index (lp4's cutoff, 0) or a keyword (its resonance:),
          # so a container prints its values in place (Session::Container#to_ruby).
          # A node several calls make says it by call (#place_in); an
          # argument index is right only for the calls named with it.
          attr_reader :place

          # Another keyword that says this parameter (lp4's quality:, a
          # resonance by its Q) and what it says, [:quality, ->(node, q) {
          # resonance }], or nil: a changed value takes its place.
          attr_reader :instead_of

          def initialize(name:, declaration:, kind:, tier:, role:, off:, reader:, writer:, description:, options: {}, place: nil, instead_of: nil)
            raise ArgumentError, "Unknown tier #{tier.inspect} (#{TIERS.join(', ')})" unless TIERS.include?(tier)
            raise ArgumentError, "Unknown role #{role.inspect} (#{ROLES.join(', ')})" unless ROLES.include?(role)
            @name = name
            @declaration = declaration
            @kind = kind
            @tier = tier
            @role = role
            @off = off
            @reader = reader
            @writer = writer
            @description = description
            @options = options
            @place = place || name
            @instead_of = instead_of
            @param = nil
          end

          # The MB::Sound::Param (range, unit, curve, default), built on
          # first read; a declaration Proc taking the node (a map node's
          # base, whose units are the node's) builds one per node
          # (#param_for).
          def param
            raise ArgumentError, "#{@name}'s declaration depends on the node: use #param_for(node)" if per_node?
            @param ||= build(@declaration.respond_to?(:call) ? @declaration.call : @declaration)
          end

          # The Param for +node+ (see #param).
          def param_for(node)
            per_node? ? build(@declaration.call(node)) : param
          end

          # True if the declaration Proc takes the node.
          def per_node?
            @declaration.respond_to?(:call) && @declaration.arity == 1
          end

          private def build(d)
            MB::Sound::Param.declare(@name, d, description: @description, **@options)
          end

          # Where call +word+ takes this parameter (#place; `filter(:lp4,
          # cutoff: 800)` takes by keyword what `lp4(800)` takes first): a
          # Hash place says it by word (nil: this call has no place for it,
          # and a turned value prints as a line of its own), its nil key
          # the rest.
          def place_in(word)
            # (`fx[0]`, a channel of a bundle: an index, not a setting's place)
            return nil if word == :[]
            return @place unless @place.is_a?(Hash)
            @place.key?(word) ? @place[word] : @place.fetch(nil, @name)
          end

          def option? = @kind == :option
          def live? = @tier == :live

          def inspect
            "#<Declaration #{@kind} #{@name} #{@tier} #{@role}>"
          end
        end

        def self.included(base)
          base.extend(ClassMethods)
        end

        # Every class that declares parameters (for guards and sweeps).
        def self.classes
          @classes ||= []
        end

        # Raises ArgumentError saying where a value for +node+'s declared
        # parameter +name+ goes, for its reader given one (+given+:
        # `lp4(1500).resonance(0.3)`, a guess at the console; live knobs
        # M1a's UX test): the keyword where the node is made, or a turn of
        # its path while it plays.
        def self.reader_given(node, name, given)
          v = given.first
          shown = MB::Sound::RubyValue.text(v) || v.inspect
          d = node.declared[name]
          word = Session::Container.word_of(node)
          # (the call as typed, where it takes the setting: `filter(:lp4,
          # cutoff: 500)`, whose drive only lp4 takes)
          call = Recipe.record_of(node)&.call
          typed = call&.name
          typed = word.to_sym if d.nil? || typed.nil? || d.place_in(typed).nil? || call.args.first.is_a?(MB::Sound::Filter)
          place = d&.place_in(typed)
          word = typed.to_s
          made = place.is_a?(Integer) ? "#{word}'s argument #{place + 1}" : "#{word}(..., #{name}: #{shown})"
          at = node.respond_to?(:container_path) && node.container_path
          live = if at
                   "turn #{Session::Name.join(at, name).inspect}, #{shown}"
                 else
                   key = node.named? ? node.graph_node_name : word
                   "on a player named at the console (bg :pad, ...), turn :\"pad/#{key}/#{name}\", #{shown}"
                 end
          raise ArgumentError, "#{name} reads the setting; give it where the node is made, #{made}, or while it plays #{live}"
        end

        module ClassMethods
          # Declares a parameter (see the module description): +declaration+
          # is a default or a ranged default (`(0.0..1.0).at(0.2)`), or a
          # Proc returning one.
          # +options+ go to the Param (+clamp: false+ for times that may
          # be 0 on an exponential range).
          def param(name, declaration, role:, tier: :live, off: nil, description: nil, read: nil, write: nil, place: nil, instead_of: nil, **options)
            Declared.classes << self unless Declared.classes.include?(self)
            own_declared[name] = Declaration.new(
              name: name, declaration: declaration, kind: :param, tier: tier, role: role, off: off,
              reader: read || default_reader(name), writer: write || default_writer(name), description: description,
              options: options, place: place, instead_of: instead_of
            )
          end

          # Declares an option: a setting chosen from a list, or one that
          # lands as a kernel switch (+tier: :switch+) or at a swap.
          def option(name, declaration, role:, tier: :switch, description: nil, read: nil, write: nil)
            Declared.classes << self unless Declared.classes.include?(self)
            own_declared[name] = Declaration.new(
              name: name, declaration: declaration, kind: :option, tier: tier, role: role, off: nil,
              reader: read || default_reader(name), writer: write, description: description
            )
          end

          # The parameters and options declared by this class and its
          # superclasses, in declaration order ({ name => Declaration }).
          def declared
            (superclass.respond_to?(:declared) ? superclass.declared : {}).merge(own_declared)
          end

          private

          def own_declared
            @own_declared ||= {}
          end

          def default_reader(name)
            ivar = :"@#{name}"
            -> { instance_variable_get(ivar) }
          end

          def default_writer(name)
            ivar = :"@#{name}"
            ->(node) { instance_variable_set(ivar, node) }
          end
        end

        # { name => Declaration } (see ClassMethods#declared).
        def declared
          self.class.declared
        end

        # The Parameter named +name+ (a Symbol), or raises naming the ones
        # declared.  (Multiplier, Mixer, and Channels keep their own #[]:
        # none of them declares parameters yet.)
        def [](name)
          d = declared[name.to_sym] if name.respond_to?(:to_sym)
          unless d
            raise ArgumentError, "#{graph_node_name} has no parameter #{name.inspect} (it has #{declared.keys.map(&:inspect).join(', ')})"
          end
          Parameter.new(self, d)
        end

        # The value parameter +name+ holds as written: a number, or a node
        # (a knob's reader, an LFO, a Tee branch of either).
        def declared_value(name)
          instance_exec(&declared.fetch(name).reader)
        end

        # Makes the node read +node+ (a cell's reader) for parameter +name+
        # from its next block on, and remembers +cell+ (the GraphNode::Knob)
        # as the parameter's cell.  Called by Session::Container before the
        # node's plans are installed (or with Plan.changed after), so a turn
        # never re-plans.
        def attach_cell(name, cell, node = cell.get_sampler)
          d = declared.fetch(name)
          raise ArgumentError, "#{graph_node_name}'s #{name} is an option: it takes no cell" unless d.writer
          # (unrecorded: the cell is the container's, not a call the code
          # made, so the node still prints as written, `env(0.002, 0.3, 0,
          # 0.2)`, not with `.set_time(:attack, knob(...))` chains; ux-test of
          # live knobs M3, friction 6 and bug 3)
          Recipe.quietly { instance_exec(Declared.length_seconds(cell, node), &d.writer) }
          (@declared_cells ||= {})[name] = cell
          Plan.changed(self) if defined?(Plan) && Plan.respond_to?(:changed)
          self
        end

        # +node+ (a reader of +cell+) as the node a parameter reads: a cell
        # holding a tempo length (a :duration knob, in whole notes; a time
        # written `1.n8`, Session::Container#length_param) in seconds at the
        # current tempo: the reader times a Sequence::TempoNode of a whole
        # note in seconds, so a turn and a tempo change both land at the
        # next block without a rebuild or a re-plan (live knobs M3b item 8;
        # his "decay time should never be a rebuild trigger").  Both are
        # plan params, so the product is planned (a TempoNode counting the
        # reader, `count:`, isn't: 1.3x a designed voice's cost); measured
        # bit for bit against the fixed length it replaced at 97, 120, and
        # 143 bpm.  Any other cell's reader as it is.
        def self.length_seconds(cell, node)
          return node unless cell.respond_to?(:spec) && cell.spec.param&.type == :duration

          node * MB::Sound::Sequence::TempoNode.new(MB::Sound::Sequence::Duration.new(1), mode: :seconds)
        end

        # The cell (GraphNode::Knob) parameter +name+ reads, or nil: the
        # cell a container attached, or the knob a reader in the code reads
        # (directly or through a Tee).
        def cell_of(name)
          c = @declared_cells&.[](name)
          return c if c
          Declared.knob_of(declared_value(name))
        end

        # The GraphNode::Knob that +value+ reads directly (a Knob, a Knob
        # reader, or a Tee branch of either), or nil.
        def self.knob_of(value)
          return nil unless value.respond_to?(:sample)
          v = GraphNode.climb_tee_tree(value)
          case v
          when Knob then v
          when Knob::Reader then v.knob
          end
        end

        # The path a container gave this node (:"lead/filter"), or nil.
        attr_accessor :container_path
      end

      # One declared parameter of one node (GraphNode::Declared#[]): its
      # declaration, the value it holds, and its cell.
      class Parameter
        attr_reader :node, :declaration

        def initialize(node, declaration)
          @node = node
          @declaration = declaration
        end

        def name = @declaration.name

        # The MB::Sound::Param (range, unit, curve).
        def param = @declaration.param_for(@node)

        # What the node holds as written: a number, or a node.
        def written
          @node.declared_value(name)
        end

        # The cell (a GraphNode::Knob) the parameter reads, or nil.
        def cell
          @node.cell_of(name)
        end

        # The parameter's number now: its cell's latest value, the number
        # written, or nil while a signal drives it.
        def value
          c = cell
          return c.latest_value if c
          w = written
          w.is_a?(Numeric) ? w : nil
        end

        # The parameter's path (:"lead/filter/drive"), or nil outside a
        # container.
        def path
          base = @node.container_path
          base && Session::Name.join(base, name)
        end

        def to_s
          v = value
          w = written
          text = if !v.nil? && cell&.spec&.param&.type == :duration then MB::Sound::RubyValue.text(Session::Container.length(v))
                 elsif !v.nil? then Knob.number(MB::M.sigfigs(v, 6))
                 elsif w.is_a?(MB::Sound::Sequence::Duration) then MB::Sound::RubyValue.text(w)
                 elsif w.nil? then '(not a live parameter here)'
                 else '(a signal)'
                 end
          "#{path || "#{label} #{name}"} #{text}"
        end

        # The node as the code wrote it: its name, else the call that made
        # it (lp4), else its class.
        def label
          return @node.instance_variable_get(:@graph_node_name) if @node.named?
          Recipe.record_of(@node)&.call&.name&.to_s || @node.class.name.split('::').last
        end

        def inspect
          "#<Parameter #{self}>"
        end
      end
    end
  end
end
