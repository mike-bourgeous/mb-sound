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

          # The class that declares it; for a member of a family (`param
          # :gain, per: :band`; ClassMethods#param), the family's word
          # (+family+, :band), the member's own setting (+member+, :gain),
          # and its +index+, counted from 0.  (#address: what a layout
          # places a setting by, never its path.)
          attr_reader :owner, :family, :member, :index

          # Other names of this parameter (an ADSR's attack is also
          # :"segment[0]/time"), each a path of the same cell.
          attr_reader :aliases

          # Where the DSL call that makes the node takes this parameter: an
          # argument index (lp4's cutoff, 0) or a keyword (its resonance:),
          # so a container prints its values in place (Session::Container#to_ruby).
          # A node several calls make says it by call (#place_in); an
          # argument index is right only for the calls named with it.
          attr_reader :place

          def initialize(name:, declaration:, kind:, tier:, role:, off:, reader:, writer:, description:, options: {}, place: nil,
                         owner: nil, family: nil, member: nil, index: nil, aliases: [], deliver: false, pace: nil, prepare: nil, either_sign: false, ivar: nil)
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
            @param = nil
            @owner = owner
            @family = family
            @member = member || name
            @index = index
            @aliases = aliases.freeze
            @deliver = deliver || kind == :option
            @pace = pace
            @prepare = prepare
            @either_sign = either_sign
            @ivar = ivar
          end

          # +value+ as the setting has it: a Decibels of the wrong sign turned
          # around where the sign says nothing (Presettable#param's
          # +either_sign:+: 6.db of ducking is -6.db), anything else as it is
          # (a plain number is a gain, which has no sign to turn around).
          def signed(value)
            return value unless @either_sign && value.is_a?(Decibels)
            down = param.range.end.db_value <= 0
            (down ? value.db_value > 0 : value.db_value < 0) ? Decibels.new(-value.db_value) : value
          end

          # The least seconds between two values of a moving knob, for one
          # that is worked out again from each (a curve's table), or nil for
          # every block.  Where the knob lands is given at once.
          attr_reader :pace

          # A Proc run (on the node) as its cell is made, off the render
          # thread and giving way to it: what a turn would else have to build.
          attr_reader :prepare

          # True if the node takes this setting as a value at the start of
          # a block (every option; a number declared with `deliver: true`),
          # not as a node it reads: the cell hands it over when it changes
          # (GraphNode::Knob#deliver_to), so it costs nothing at rest.
          def deliver? = @deliver

          # What the setting is, whatever its path: [class, setting, kind,
          # family index] ([FilterBank, :gain, :live, 3]; the index nil
          # outside a family; the kind is the tier).  Layouts place by it.
          def address = [@owner, @member, @tier, @index].freeze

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
            return param unless per_node?
            build(@declaration.arity == 2 ? @declaration.call(node, @index) : @declaration.call(node))
          end

          # True if the declaration Proc takes the node (and, for a family,
          # the member's index).
          def per_node?
            @declaration.respond_to?(:call) && @declaration.arity.positive?
          end

          # What the declaration says for +node+, before a Param is made of it
          # (nil unless it depends on the node): two nodes whose answers are
          # .alike? have the same range, unit, and choices.
          def said_for(node)
            return nil unless per_node?
            @declaration.arity == 2 ? @declaration.call(node, @index) : @declaration.call(node)
          end

          # See #said_for.
          def self.alike?(a, b)
            return a == b unless a.is_a?(MB::Sound::Param::Ranged) && b.is_a?(MB::Sound::Param::Ranged)
            r = a.range
            s = b.range
            r == s && r.begin.instance_of?(s.begin.class) && r.end.instance_of?(s.end.class) && a.default == b.default
          end

          private def build(d)
            return d if d.is_a?(MB::Sound::Param)
            if d.is_a?(Array)
              return MB::Sound::Param.declare(@name, @options.fetch(:default, d.first), range: d, description: @description, **@options.except(:default))
            end
            MB::Sound::Param.declare(@name, d, description: @description, **@options)
          end

          # The same declaration read and written on another object (a
          # builder's Setting node, for its section).
          def on(reader:, writer:)
            dup.tap { |d|
              d.instance_variable_set(:@reader, reader)
              d.instance_variable_set(:@ivar, nil)
              d.instance_variable_set(:@writer, writer)
            }
          end

          # Calls that hand on a node with settings but take none: `fx[0]`, a
          # channel of a bundle by its index, and a rack that ends in the
          # node (`then(&rack(:wob))`, `rack(:wob).(sig)`).
          NO_SETTINGS = %i[[] then call].freeze

          # Where call +word+ takes this parameter (#place; `filter(:lp4,
          # cutoff: 800)` takes by keyword what `lp4(800)` takes first): a
          # Hash place says it by word (nil: this call has no place for it,
          # and a turned value prints as a line of its own), its nil key
          # the rest.
          def place_in(word)
            return nil if NO_SETTINGS.include?(word)
            return @place unless @place.is_a?(Hash)
            @place.key?(word) ? @place[word] : @place.fetch(nil, @name)
          end

          # What +node+ holds for the setting: #reader run on it, or the
          # instance variable it reads where the declaration gave no reader
          # (asked for every setting of every node a sound builds; running a
          # block on another object makes one).
          def value_on(node) = @ivar ? node.instance_variable_get(@ivar) : node.instance_exec(&@reader)

          def option? = @kind == :option
          def live? = @tier == :live

          def inspect
            "#<Declaration #{@kind} #{@name} #{@tier} #{@role}>"
          end
        end

        # A family's declaration (`param :gain, ..., per: :band`): #at(i)
        # is the Declaration of member +i+, built once for every node.
        class Family
          attr_reader :word, :member, :count, :owner

          def initialize(owner:, word:, member:, declaration:, count:, read:, write:, place:, kind:, tier:, role:, off:, description:, deliver:, options:, named: nil)
            @owner = owner
            @word = word
            @member = member
            @declaration = declaration
            @count = count
            @read = read
            @write = write
            @place = place
            @named = named || ->(i) { :"#{word}[#{i}]/#{member}" }
            @settings = { kind: kind, tier: tier, role: role, off: off, deliver: deliver, options: options }
            @description = description
            @at = []
            # (a method, not the Proc run on the node: every build and landing
            # asks each node several times; the name of one makes no objects)
            @counter = count.is_a?(Symbol) ? count : :"declared count #{word}.#{member}"
            return if count.is_a?(Symbol)
            owner.define_method(@counter, &count)
            owner.send(:private, @counter)
          end

          # How many members +node+ has.
          def count_on(node) = node.__send__(@counter)

          def at(i)
            @at[i] ||= begin
              read = @read
              write = @write
              Declaration.new(
                name: @named.(i), declaration: @declaration, reader: -> { instance_exec(i, &read) },
                writer: write && ->(v) { instance_exec(v, i, &write) }, description: @description.respond_to?(:call) ? @description.(i) : @description && "#{@description} (#{@word} #{i})",
                place: @place.respond_to?(:call) ? @place.call(i) : @place, owner: @owner, family: @word, member: @member, index: i, **@settings
              )
            end
          end
        end

        IvarPreset.declare(self, :@declared_cells, :@setting_lock, :@container_path, :@family_declared) if defined?(IvarPreset)

        def self.included(base)
          base.extend(ClassMethods)
        end

        # The words of the families declared (`band`), whose members keep
        # their `[0]` in a path (Session::Container.normal).
        def self.family_words
          @family_words ||= Set.new
        end

        # Goes up with each declaration, so what a class has gathered from its
        # superclasses is gathered again (ClassMethods#declared).
        def self.version = @version ||= 0

        # Called where a class declares something.
        def self.declaring! = @version = version + 1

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
          #
          # +deliver: true+ is for a number the kernel reads once a block
          # rather than as a node: +write+ then takes the number, at the
          # start of each block it changed in (Declaration#deliver?), so a
          # ramp moves it in steps of a block (of +pace:+ seconds, for one
          # that costs much to work out: Declaration#pace).
          #
          # A family (+per: :band+) declares the setting once for every
          # member of a list the node holds, +count+ (a Proc, or a
          # method's name) saying how
          # many: :"band[0]/gain", :"band[1]/gain", ...  Its +declaration+,
          # +read+, +write+, and +place+ Procs take the member's index
          # (+read+ -> (i) { }, +write+ ->(node, i) { }, +place+ ->(i) { }).
          # +named+ (a Proc of the index) gives the members other names
          # (:"wave/3"), and +description+ may be one too.
          def param(name, declaration, role:, tier: :live, off: nil, description: nil, read: nil, write: nil, place: nil,
                    per: nil, named: nil, count: nil, aliases: [], deliver: false, pace: nil, **options)
            note_declares
            if per
              return declare_family(name, declaration, kind: :param, role: role, tier: tier, off: off, description: description,
                                    read: read, write: write, place: place, per: per, named: named, count: count, deliver: deliver, options: options)
            end
            declare_own name, Declaration.new(
              name: name, declaration: declaration, kind: :param, tier: tier, role: role, off: off,
              reader: read || default_reader(name), writer: write || default_writer(name), description: description,
              options: options, place: place, owner: self, aliases: aliases, deliver: deliver, pace: pace, ivar: read ? nil : :"@#{name}"
            )
          end

          # Declares an option: a setting chosen from a list, or true or
          # false (+declaration+ `%i[lp4 lp2]`, `[false, true]`, or a Proc
          # returning one; +default:+ when it isn't the first), its cell a
          # knob of whole steps through the choices.  +write+ takes the choice, at the start of the block
          # it lands in (Declaration#deliver?); without one the option can't
          # change on a built node and gets no cell.
          #
          # +tier: :switch+ is for a kernel that keeps its state across the
          # change; one that must start again is a +:swap+ (a rebuild,
          # crossfaded) until it can; +:note+ is read by the next note.
          # +prepare+ (a Proc) builds what its choices need as the cell is
          # made (Declaration#prepare).
          def option(name, declaration, role:, tier: :switch, description: nil, read: nil, write: nil, place: nil, per: nil, count: nil, prepare: nil, **options)
            note_declares
            if per
              return declare_family(name, declaration, kind: :option, role: role, tier: tier, off: nil, description: description,
                                    read: read, write: write, place: place, per: per, count: count, deliver: true, options: options)
            end
            declare_own name, Declaration.new(
              name: name, declaration: declaration, kind: :option, tier: tier, role: role, off: nil,
              reader: read || default_reader(name), writer: write, description: description, options: options, place: place, owner: self, prepare: prepare, ivar: read ? nil : :"@#{name}"
            )
          end

          # Says why the settings +names+ (constructor arguments, or words
          # of the class's DSL call) are not declared: the guard
          # (declared_guard_spec) asks for each.
          def exempt(*names, why)
            raise ArgumentError, "exempt #{names.map(&:inspect).join(', ')}: give the reason last, as a String" unless why.is_a?(String) && !names.empty?
            names.each { |n| own_exempt[n] = why }
          end

          # { setting => reason } of this class and its superclasses (see
          # #exempt).
          def exempt_settings
            (superclass.respond_to?(:exempt_settings) ? superclass.exempt_settings : {}).merge(own_exempt)
          end

          # The parameters and options declared by this class and its
          # superclasses, in declaration order ({ name => Declaration }).
          # Families are apart (#declared_families): their members depend
          # on the node (GraphNode::Declared#declared).
          def declared
            v, all = @all_declared
            return all if v == Declared.version
            all = (superclass.respond_to?(:declared) ? superclass.declared : {}).merge(own_declared).freeze
            @all_declared = [Declared.version, all].freeze
            all
          end

          # The families of this class and its superclasses ({ [family,
          # setting] => Family }).
          def declared_families
            v, all = @all_families
            return all if v == Declared.version
            all = (superclass.respond_to?(:declared_families) ? superclass.declared_families : {}).merge(own_families).freeze
            @all_families = [Declared.version, all].freeze
            all
          end

          # [+counts+, { name => Declaration }] for a node whose families
          # have +counts+ members, in their order: one for all nodes of the
          # class with as many (a voice's envelopes, every filter bank of
          # three bands).
          def declared_with(counts)
            v, by_counts = @family_sets
            @family_sets = [Declared.version, by_counts = {}] unless v == Declared.version
            by_counts[counts] ||= begin
              h = declared.dup
              declared_families.values.zip(counts).group_by { |f, _| f.word }.each_value do |list|
                list.map(&:last).max.times { |i| list.each { |f, n| (d = f.at(i)) && h[d.name] = d if i < n } }
              end
              [counts.freeze, h.freeze].freeze
            end
          end

          private

          # Keeps this class's declaration +name+ (a class gathers again once
          # it is there: Declared.version).
          def declare_own(name, declaration)
            own_declared[name] = declaration
            Declared.declaring!
            declaration
          end

          def note_declares
            Declared.classes << self unless Declared.classes.include?(self)
          end

          def declare_family(name, declaration, per:, count:, read:, **settings)
            raise ArgumentError, "param #{name.inspect}, per: #{per.inspect} needs count: (a Proc giving how many, or a method's name) and read:" unless count && read
            Declared.family_words << per.to_s
            own_families[[per, name]] = Family.new(owner: self, word: per, member: name, declaration: declaration, count: count, read: read, **settings)
            Declared.declaring!
          end

          def own_families
            @own_families ||= {}
          end

          def own_exempt
            @own_exempt ||= {}
          end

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

        # { name => Declaration } (see ClassMethods#declared), a family's
        # members by name (:"band[2]/gain"), member by member.
        def declared
          fams = self.class.declared_families
          return self.class.declared if fams.empty?

          # (a landing asks hundreds of times: nothing is made while the counts
          # are those of the last)
          if (kept = @family_declared)
            counts = kept[0]
            i = 0
            fams.each_value { |f|
              break unless f.count_on(self) == counts[i]
              i += 1
            }
            return kept[1] if i == counts.length
          end
          @family_declared = self.class.declared_with(fams.each_value.map { |f| f.count_on(self) })
          @family_declared[1]
        end

        # The declared parameter that input +port+ (a #sources key) feeds,
        # or nil for a signal input: a node there is named under it
        # (Session::Container::Routes).
        def port_parameter(port) = declared.key?(port) ? port : nil

        NO_ALIASES = {}.freeze
        private_constant :NO_ALIASES

        # Other names of this node's parameters ({ other name => name }):
        # the declarations' +aliases:+; a class whose names depend on the
        # node overrides it (Envelope).
        def declared_aliases
          h = nil
          declared.each_value { |d| d.aliases.each { |a| (h ||= {})[a] = d.name } unless d.aliases.empty? }
          h || NO_ALIASES
        end

        # The Parameter named +name+ (a Symbol), or raises naming the ones
        # declared.  (Multiplier, Mixer, and Channels keep their own #[]:
        # none of them declares parameters yet.)
        def [](name)
          d = declared[declared_aliases[name.to_sym]] || declared[name.to_sym] if name.respond_to?(:to_sym)
          unless d
            raise ArgumentError, "#{graph_node_name} has no parameter #{name.inspect} (it has #{declared.keys.map(&:inspect).join(', ')})"
          end
          Parameter.new(self, d)
        end

        # The value parameter +name+ holds as written: a number, or a node
        # (a knob's reader, an LFO, a Tee branch of either).
        def declared_value(name)
          value_of_declared(declared.fetch(name))
        end

        # #declared_value for a declaration of this node's at hand.
        def value_of_declared(d) = d.value_on(self)

        # Makes the node read +node+ (a cell's reader) for parameter +name+
        # from its next block on, and remembers +cell+ (the GraphNode::Knob)
        # as the parameter's cell.  Called by Session::Container before the
        # node's plans are installed (or with Plan.changed after), so a turn
        # never re-plans.
        #
        # +length+ says whether the cell holds a tempo length in the sound
        # being built, where its Spec doesn't say so yet
        # (Session::SoundEdits#sound_spec).
        def attach_cell(name, cell, node = nil, length: nil)
          attach_declared(declared.fetch(name), cell, node, length: length)
        end

        # #attach_cell for declaration +d+ of this node's (+node+ nil: a
        # reader of the cell, made only where the setting reads one).
        def attach_declared(d, cell, node = nil, length: nil)
          name = d.name
          raise ArgumentError, "#{graph_node_name}'s #{name} is an option: it takes no cell" unless d.writer
          if d.deliver?
            Internal.yielding_to_render { instance_exec(&d.prepare) } if d.prepare
            (@declared_cells ||= {})[name] = cell
            # (from here on the render thread hands this node the cell's
            # value, while the build may still be giving it other cells:
            # #write_setting)
            @setting_lock ||= Mutex.new
            cell.deliver_to(self, name)
            return self
          end
          # (unrecorded: the cell is the container's, not a call the code
          # made, so the node still prints as written, `env(0.002, 0.3, 0,
          # 0.2)`, not with `.set_time(:attack, knob(...))` chains; ux-test of
          # live knobs M3, friction 6 and bug 3)
          node ||= cell.get_sampler
          write_setting(d, Declared.length_seconds(cell, node, length))
          (@declared_cells ||= {})[name] = cell
          Plan.changed(self) if defined?(Plan) && Plan.respond_to?(:changed)
          self
        end

        # The cell a container attached to parameter +name+, or nil (#cell_of
        # finds the code's own knobs too).
        def attached_cell(name) = @declared_cells&.[](name)

        # The cells that hand this node their values (Declaration#deliver?).
        def delivered_cells
          return [] if @declared_cells.nil?
          @declared_cells.filter_map { |n, c| c if declared[n]&.deliver? }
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
        #
        # +length+: see #attach_cell.
        def self.length_seconds(cell, node, length = nil)
          length = cell.respond_to?(:spec) && cell.spec.param&.type == :duration if length.nil?
          return node unless length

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

        # Hands +value+ (a number, or an option's choice) to the setting
        # +name+ (Declaration#deliver?): called by its cell on the render
        # thread, at the start of the first block that holds the value.
        # Plans take the node's new settings before that block runs
        # (Plan.settings_changed!).  With +wait+ false, returns nil, with
        # nothing done, while another thread is setting this node.
        def deliver_setting(name, value, wait: true)
          d = declared[name] or return self
          write_setting(d, value, wait: wait) or return nil
          state_moved! if respond_to?(:state_moved!) # (Notes::Node: what it gives moved without an event)
          Plan.settings_changed! if defined?(Plan) && Plan.respond_to?(:settings_changed!)
          self
        end

        # Gives setting +d+ (a Declaration) +value+, a number or a node, with
        # one thread at a time setting this node: a node whose settings are
        # one value of several (a filter bank's bands) reads them all and
        # writes them all, and a build gives it a cell at a time while the
        # render thread hands over the cells it already has (kit-fixes-1:
        # a filter bank read slots that weren't laid out yet).  A node no
        # cell hands anything to has one writer, and no lock.  Returns true,
        # or false with +wait+ false while another thread has it: a knob
        # handing its value over on the render thread doesn't wait.  (A cable
        # taken out of a playing node there does, for one setting's time.)
        def write_setting(d, value, wait: true)
          lock = @setting_lock
          return write_unlocked(d, value) if lock.nil? || lock.owned?
          return lock.synchronize { write_unlocked(d, value) } if wait
          return false unless lock.try_lock
          begin
            write_unlocked(d, value)
          ensure
            lock.unlock
          end
        end

        private def write_unlocked(d, value)
          Recipe.quietly { instance_exec(value, &d.writer) }
          true
        end

        # Called before a turn that will hand +value+ to the setting +name+ is
        # put in line, on the thread that turns it: a node that has to build
        # something for it does so here (Synth::Growth).
        def prepare_setting(name, value) = nil

        # The path a container gave this node (:"lead/filter"), or nil.
        attr_accessor :container_path

        private

        # For #print_setting_call: +values+' number for setting +name+ where it
        # isn't what the code wrote, or nil.
        def turned_value(values, name)
          v = values[name]
          return nil if v.nil?
          was = cell_of(name)&.cell&.written
          was.is_a?(Numeric) && v.is_a?(Numeric) && (was - v).abs <= 1e-9 * [v.abs, 1.0].max ? nil : v
        end

        # For #print_setting_call: takes settings +a+ and +b+ out of +values+
        # where the call would refuse them together (a limit below its
        # threshold; the block says which pairs it takes; +was_a+ and +was_b+
        # are the code's).  They print as lines of their own (`turn`, a knob
        # line), where any pair plays; both, so the call keeps the code's
        # numbers: a knob's range may come from them (Integral#range_span), and
        # with one turned the other's line was past its end.
        def fit_pair(values, a, b, was_a, was_b)
          return if yield(values.fetch(a, was_a), values.fetch(b, was_b))
          values.delete(a)
          values.delete(b)
        end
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
