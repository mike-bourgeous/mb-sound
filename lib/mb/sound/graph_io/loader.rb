require 'prism'
require 'set'

module MB
  module Sound
    module GraphIO
      # Builds a graph from a graph document (a Ruby subset, see GraphIO) by
      # walking its Prism syntax tree: literals and unit values become
      # values, calls go through Registry and public_send, local variables
      # live in Scopes, build blocks become procs that walk their bodies
      # again for each call.  Nothing is evaluated as Ruby code (the one
      # exception is the opt-in trust: :code for runtime blocks outside the
      # safe subset, in TrustedCode).
      class Loader
        # Variables of one block scope (or the document's top level).
        class Scope
          attr_reader :vars, :parent

          # The object a block without parameters runs on (a drum kit's
          # builder or hit, see Drums::Machine), where receiverless calls go
          # before MB::Sound.
          attr_writer :implicit_self

          # Names bound per application of a rack document (its ports and
          # knobs), read where the body names them; nil elsewhere.
          attr_accessor :bindings

          def initialize(parent = nil)
            @parent = parent
            @vars = {}
            @implicit_self = nil
            @bindings = nil
          end

          # The scope binding +name+ (see #bindings), or nil.
          def binding_scope(name)
            return self if @bindings&.key?(name)
            @parent&.binding_scope(name)
          end

          # The innermost implicit self (see #implicit_self=), or nil.
          def implicit_self
            @implicit_self || @parent&.implicit_self
          end

          # The scope +depth+ levels up (Prism's depth of a local).
          def up(depth)
            s = self
            depth.times { s = s.parent }
            s
          end

          def key?(name)
            @vars.key?(name) || @parent&.key?(name)
          end

          def [](name)
            return @vars[name] if @vars.key?(name)
            @parent&.[](name)
          end

          # Every name visible here (for did_you_mean).
          def names
            (@vars.keys + (@parent&.names || [])).uniq
          end
        end

        # Friendlier names for syntax that documents can't use.
        FORBIDDEN_NODES = {
          'IfNode' => 'if (no flow control in graph documents; use per_voice/per_channel for variations)',
          'UnlessNode' => 'unless (no flow control in graph documents)',
          'CaseNode' => 'case (no flow control in graph documents)',
          'CaseMatchNode' => 'case/in (no flow control in graph documents)',
          'WhileNode' => 'while (no loops in graph documents; use per_voice/per_channel or unison for copies)',
          'UntilNode' => 'until (no loops in graph documents)',
          'ForNode' => 'for (no loops in graph documents)',
          'DefNode' => 'def (no method definitions in graph documents)',
          'ClassNode' => 'class (no class definitions in graph documents)',
          'SingletonClassNode' => 'class << (no class definitions in graph documents)',
          'ModuleNode' => 'module (no module definitions in graph documents)',
          'XStringNode' => 'backticks (no shell commands in graph documents)',
          'InterpolatedXStringNode' => 'backticks (no shell commands in graph documents)',
          'GlobalVariableReadNode' => 'global variables',
          'GlobalVariableWriteNode' => 'global variables',
          'InstanceVariableReadNode' => 'instance variables',
          'InstanceVariableWriteNode' => 'instance variables',
          'ClassVariableReadNode' => 'class variables',
          'ClassVariableWriteNode' => 'class variables',
          'ConstantWriteNode' => 'constant assignment',
          'ConstantPathWriteNode' => 'constant assignment',
          'InterpolatedStringNode' => 'string interpolation',
          'InterpolatedSymbolNode' => 'symbol interpolation',
          'InterpolatedRegularExpressionNode' => 'regular expressions',
          'RegularExpressionNode' => 'regular expressions',
          'AndNode' => '&& / and (no flow control in graph documents)',
          'OrNode' => '|| / or (no flow control in graph documents)',
          'BeginNode' => 'begin/rescue',
          'RescueModifierNode' => 'rescue',
          'YieldNode' => 'yield',
          'ReturnNode' => 'return',
          'BreakNode' => 'break',
          'NextNode' => 'next',
          'RedoNode' => 'redo',
          'RetryNode' => 'retry',
          'SuperNode' => 'super',
          'ForwardingSuperNode' => 'super',
          'SelfNode' => 'self',
          'AliasMethodNode' => 'alias',
          'UndefNode' => 'undef',
          'DefinedNode' => 'defined?',
          'SplatNode' => 'splats (*args)',
          'AssocSplatNode' => 'double splats (**opts)',
          'MultiWriteNode' => 'multiple assignment (a, b = ...)',
          'LocalVariableOperatorWriteNode' => 'operator assignment (x += ...)',
          'LocalVariableOrWriteNode' => 'x ||= ...',
          'LocalVariableAndWriteNode' => 'x &&= ...',
          'CallOperatorWriteNode' => 'operator assignment',
          'IndexOperatorWriteNode' => 'operator assignment',
          'FlipFlopNode' => 'flip-flops',
          'MatchWriteNode' => 'regular expressions',
          'PreExecutionNode' => 'BEGIN { }',
          'PostExecutionNode' => 'END { }',
          'NumberedReferenceReadNode' => 'regular expression matches',
          'SourceFileNode' => '__FILE__',
          'SourceLineNode' => '__LINE__',
          'SourceEncodingNode' => '__ENCODING__',
          'StringConcatNode' => 'string concatenation',
        }.freeze

        attr_reader :path, :document

        # +text+ is the document; +path+ its file (for errors and relative
        # file names); +inputs+ binds the document's inputs by name;
        # +params+ overrides its param defaults; +trust+ :code allows
        # runtime blocks outside the safe subset (TrustedCode); +limits+
        # overrides GraphIO::LIMITS.
        def initialize(text, path: nil, inputs: {}, params: {}, trust: nil, limits: {}, base_dir: nil, session: nil, seeds: :saved, racks: nil)
          @text = text
          @session = session
          unless racks.nil? || Rack::Conflict::CHOICES.include?(racks)
            raise ArgumentError, "racks: must be :session, :saved, or :rename (got #{racks.inspect})"
          end
          @racks_choice = racks
          @rack_aliases = {}
          raise ArgumentError, "seeds: must be :saved or :fresh (got #{seeds.inspect})" unless %i[saved fresh].include?(seeds)
          @fresh_seeds = seeds == :fresh
          # Whether the document marks drawn seeds (format 2 and later; see
          # GraphIO::FORMAT); otherwise :fresh counts every seed as drawn
          @seed_marks = false
          # Whether bare dynamics levels and gains keep their dB meaning
          # (documents before format 3; see GraphIO::FORMAT)
          @old_db = false
          @old_db_warned = false
          # Whether sums end with their first input (documents before
          # format 4; see GraphIO::FORMAT)
          @old_ring = false
          # Whether clips' #shift means #rotate (documents before format 6;
          # see GraphIO::FORMAT)
          @old_shift = false
          # Whether scene and section `bpm:` values and scene blocks' `bpm`
          # lines change the tempo where they land (documents before
          # format 9, read as tempo: and tempo; see GraphIO::FORMAT)
          @old_tempo = false
          # Whether a set's inner paths name cells by the rule before K40
          # (documents before format 37: names, else call ordinals; see
          # #legacy_tracks)
          @legacy_paths = false
          # The rule a set's inner paths follow (see #legacy_tracks): nil
          # for today's, :calls before format 37, :routes for 37
          @old_routes = nil
          # Whether scales without a root are fixed on the key at load
          # (documents before format 12, whose rootless scales didn't follow
          # the session key; see GraphIO::FORMAT)
          @old_scales = false
          # Whether library words renamed since are followed to their new
          # names (documents before format 14, which named
          # L.gen.techno_beat; Library::Heads::RENAMED)
          @old_names = false
          # Whether MIDI channel and program arguments count from 0
          # (documents before format 16, shifted at load; MIDI::Channel)
          @old_midi = false
          # Whether tweens without loop: loop (documents before format 17,
          # when tweens looped by default; see #old_tween_arguments)
          @old_tween = false
          # Whether sampler instruments made without ends: keep their
          # voices until their samples end (documents before format 19,
          # when ends: :sample was the default; see #old_ends_arguments)
          @old_ends = false
          # Whether SoundFont instruments made without dc: keep their DC
          # (documents before format 22, when no DC filter existed; see
          # #old_dc_arguments)
          @old_dc = false
          # Whether the :shimmer reverb is the one before format 48 (see
          # #old_shimmer_arguments)
          @old_shimmer = false
          # Whether a Sample's #instrument without one_shot: plays each
          # note to its end (documents before format 24, when it had no
          # release; see #old_release_arguments)
          @old_release = false
          # Whether an lp4's or diode's drive without drive_mode: sits
          # before the filter (documents before format 46, when :input was
          # the default; see #old_drive_arguments)
          @old_drive = false
          @path = path
          @label = path || '(graph document)'
          @given_inputs = inputs.transform_keys(&:to_sym)
          @overrides = params.transform_keys(&:to_sym)
          @trust = trust
          @limits = GraphIO::LIMITS.merge(limits)
          @base_dir = base_dir || (path && File.dirname(File.expand_path(path)))
          @parse_result = nil # (#parse)
          @fx_lambdas = nil # (#set_command: a track line's effect blocks)
          @header_offsets = nil # (#header_args: where the graph line's keys sit)
          @note_comments = nil # (#load: GraphIO::Comments, nil without comments)
          @comment_notes = true # (#read_header: false for documents before format 11)
          @arg_comments = nil
          @lost = @scans = nil # (#lost, #misprinted)
          # (set as the document loads; here first, so every loader has one
          # order of variables: Ruby warns about a class with 8 orders, and
          # reads its variables slower)
          @document = @comments = @knob_nodes = @loaded = @inputs = @knobs = @reopened = @calls = @own_sounds = nil
          @started = @header = @bound = @cabled = @file_context = nil
          raise ArgumentError, "trust: must be nil or :code (got #{trust.inspect})" unless trust.nil? || trust == :code
        end

        # Parses the document and builds its graph.  Returns the graph (with
        # GraphIO.document_of(graph) giving its Document).
        def load
          tree = parse
          stmts = tree.statements.body
          @document = Document.new(path: @path)
          @document.read_comments(@comments)
          fresh_limits! # (header values may call value methods: `param :x, 1.constant` failed with a NoMethodError)
          index = read_header(stmts)
          body = stmts[index..] || []
          return load_set(body) if set?
          raise error(tree, 'the document has no graph (only a header)') if body.empty?
          # (inline comments as notes on what each statement and link builds:
          # Comments; nil, and nothing checked while building, without any)
          @note_comments, @arg_comments = Comments.collect(@parse_result, body) if @comment_notes
          return load_rack(body) if @document.rack?

          bind_inputs
          bind_params

          fresh_limits!
          scope = Scope.new
          result = nil
          GraphNode::Mixer.with_ring(@old_ring ? :first : GraphNode::Mixer.ring_mode) {
            body.each { |s| result = eval_node(s, scope) }
          }
          unless GraphNode::Recipe.graph_object?(result) || result.is_a?(MB::Sound::Synth) || graph_array?(result)
            raise error(body.last, "the document's last line must be a graph (got #{describe(result)})")
          end

          @document.knob_nodes = @knob_nodes
          result.instance_variable_set(:@graph_io_document, @document) unless result.frozen?
          @loaded = true
          result
        end

        # Loads a rack document (`graph 4, ..., rack: :arack`; see
        # RackWriter): returns its Rack, whose block walks the body for each
        # application with the ports bound to the values given and the
        # knob lines made as the rack's knobs (RackMethods#rack_knob, so they
        # are named and shared like any rack's).  With the inputs given,
        # returns the Rack applied to them.  The Rack is named after the
        # document (registered in a Session only by `preset` or a graph's
        # definition).
        def load_rack(body)
          types = @document.input_types
          raise LoadError.new("#{@label}: a rack document needs typed inputs (inputs sig: :audio)", path: @path) if types.empty?
          unless @document.params.values.all? { |p| p[:knob] }
            raise LoadError.new("#{@label}: rack documents keep settings in knob lines, not param lines", path: @path)
          end
          constructor = @document.header[:rack]
          unless constructor.is_a?(Symbol) && Rack::CONSTRUCTORS.include?(constructor)
            raise LoadError.new("#{@label}: rack: must name a rack constructor (#{Rack::CONSTRUCTORS.to_a.join(', ')}), not #{constructor.inspect}", path: @path)
          end

          main_name, main_type = types.first
          ports = types.drop(1).to_h
          defaults = @document.input_defaults
          rack_knobs = @document.params.select { |_, p| p[:knob] }
          out = @document.outputs.first
          listener = %i[lrack amrack listener_rack].include?(constructor)
          out = nil if listener
          out = :audio if %i[irack instrument_rack].include?(constructor)

          @inputs = {}
          @knobs = {}
          @knob_nodes = {}
          loader = self
          last = nil
          pr = proc do |main, **kw|
            loader.fresh_limits! if loader.loaded?
            unknown = kw.keys - ports.keys
            raise ArgumentError, "unknown keyword#{'s' if unknown.length > 1}: #{unknown.map(&:inspect).join(', ')}" unless unknown.empty?
            scope = Scope.new
            b = { main_name => main }
            ports.each_key do |k|
              if kw.key?(k)
                b[k] = kw[k]
              elsif defaults.key?(k)
                b[k] = defaults[k]
              else
                raise ArgumentError, "missing keyword: :#{k}"
              end
            end
            rack_knobs.each do |n, spec|
              opts = spec.slice(*Document::KNOB_KEYS, *Document::RACK_KNOB_KEYS).except(:description)
              b[n] = MB::Sound.knob(n, spec[:param] ? spec[:param].typed(spec[:value]) : spec[:value], description: spec[:description], **opts)
            end
            scope.bindings = b
            last = scope
            loader.walk_statements(body, scope)
          end
          params = [[:opt, main_name]]
          ports.each_key { |k| params << [defaults.key?(k) ? :key : :keyreq, k] }
          pr.define_singleton_method(:arity) { 1 }
          pr.define_singleton_method(:parameters) { |**| params }
          pr.define_singleton_method(:lambda?) { false }
          default_text = defaults.transform_values { |v| v.nil? ? 'nil' : v.inspect }
          pr.define_singleton_method(:graph_io_defaults) { default_text }
          pr.define_singleton_method(:graph_io_locals) { last ? last.vars.dup : {} }

          name = @document.name&.to_sym
          slot = @document.header[:slot]
          unless slot.nil? || slot == true || slot == false
            raise LoadError.new("#{@label}: slot: is true or false (instance slots; got #{slot.inspect})", path: @path)
          end
          rack = begin
            Rack.new(name, in: main_type, out: out, constructor: constructor, block: pr, ports: ports.to_h { |k, t| [k, t] }, listener: listener, quiet: true, slot: slot == true)
          rescue ArgumentError => e
            raise LoadError.new("#{@label}: #{e.message}", path: @path)
          end
          check_rack_slots(rack)
          @document.rack = rack
          GraphIO.remember_rack_document(rack, @document)
          @loaded = true
          return rack if @given_inputs.empty?

          missing = [main_name, *ports.keys.reject { |k| defaults.key?(k) }] - @given_inputs.keys
          unless missing.empty?
            raise LoadError.new("#{@label}: missing input#{'s' if missing.length > 1} #{missing.join(', ')} (give #{missing.map { |m| "#{m}: ..." }.join(', ')}, or none for the Rack)", path: @path)
          end
          extra = @given_inputs.keys - types.keys
          raise LoadError.new("#{@label}: no input#{'s' if extra.length > 1} #{extra.join(', ')} (the rack's inputs: #{types.keys.join(', ')})#{GraphIO.suggest(extra[0], types.keys)}", path: @path) unless extra.empty?
          rack.call(@given_inputs[main_name], **@given_inputs.except(main_name))
        end

        # Checks a rack document's `slot` lines against the slots its body
        # makes (built once on stand-ins, when the document mentions slots).
        def check_rack_slots(rack)
          return unless GraphIO.since?(@document.format, :rack_slots)
          return if @document.slots.empty? && !@text.to_s.include?('.slot(')
          _, _, app = rack.build_on_stand_ins
          made = app.slots.to_h { |n, sl| [n, sl.notes? ? :notes : :audio] }
          return if made == @document.slots
          lines = made.map { |n, t| "slot #{n.inspect}, #{t.inspect}" }
          raise LoadError.new("#{@label}: the slot lines (#{@document.slots.empty? ? 'none' : @document.slots.keys.join(', ')}) don't match the slots the rack makes (#{made.empty? ? 'none' : made.keys.join(', ')}; #{lines.empty? ? 'remove the slot lines' : lines.join('; ')})", path: @path)
        end

        # Walks the top-level statements +body+ in +scope+ (a rack
        # document's application).  Returns the last value.
        def walk_statements(body, scope)
          result = nil
          body.each { |st| result = eval_node(st, scope) }
          result
        end

        # A named rack constructor in the document (a graph's embedded
        # definition, see RubyWriter.rack_definition): defines the rack, or
        # settles a conflict with the session's rack of that name
        # (GraphIO.place_rack); a rack loaded under a new name (:rename)
        # is what this document's rack(:dub) means from then on.
        def define_named_rack(node, receiver, ctor, args, kwargs, block)
          name = args[0]
          # (`slot: true` goes with a name, given after the anonymous build)
          slot = kwargs.key?(:slot) ? kwargs[:slot] : false
          saved = receiver.public_send(ctor, *args[1..], **kwargs.except(:slot), &block).renamed(name, slot: slot)
          rack = GraphIO.place_rack(@session || Session.current, saved, racks: @racks_choice, source: @label.to_s) { |msg| error(node, msg) }
          @rack_aliases[name] = rack.name unless rack.name == name
          rack
        end

        # rack(:name) in a document: the Session's rack, else a rack
        # document among the presets of that name (loaded and defined in
        # the Session), else a LoadError.
        def rack_reference(node, scope)
          name = node.arguments.arguments[0].unescaped.to_sym
          name = @rack_aliases.fetch(name, name)
          session = @session || Session.current
          found = session.racks[name]
          return found if found

          path = name.to_s.match?(/\A[\w.-]+\z/) ? GraphIO.find_preset(name) : nil
          doc = path && (GraphIO.parse(path) rescue nil)
          unless doc&.rack?
            names = session.racks.names
            raise error(node, "rack #{name.inspect} isn't defined here, and no rack document of that name is among the presets#{GraphIO.suggest(name, names)}")
          end
          rack = GraphIO.load(path)
          Session.with_context(session: session) { session.racks.define(rack) }
          rack
        end

        # Set commands of `kind: :set` documents (see #load_set), called
        # with their evaluated arguments on the set's Session.
        # (`meta`: the metadata lines at a set document's end, see
        # MetaMethods#meta; plain values only, like every argument here)
        SET_COMMANDS = %i[bpm key meter master_gain quant master bus track feed bind sidechain wire unwire mute assign turn link snap captures big big_scope fx scene mutes section flow playing meta].freeze

        # Commands a scene block may hold (they land at the scene's launch
        # point, as in an #at_bar block): meter and tempo, knob turns and
        # snapshots, background players, mutes and solos.
        SCENE_COMMANDS = %i[meter tempo turn recall xfade bg stop swap mute unmute solo unsolo].freeze

        # Loads a set document (kind: :set, see SetWriter) into the
        # Session (the current one unless given): knob lines become the
        # session's knobs, and the body is set commands (SET_COMMANDS) and
        # local variables (clips, graphs).  Returns the Document, whose
        # #form is the flow (not playing; `play_form doc.form`).
        def load_set(body)
          @session ||= Session.current
          unless @given_inputs.empty? && @document.inputs.empty?
            raise LoadError.new("#{@label}: set documents have no inputs", path: @path)
          end
          @inputs = {}
          whole = false
          Session.with_context(session: @session, **issuing_context) do
            @own_sounds = sounds_of(body)
            # (lines of a set whose block raised, or came too late, wait for nothing)
            @session.lines_done!(failed: true) if Session.context&.batch.nil?
            bind_params
            legacy_tracks(body)
            reopen_designed(body)
            # The header's clocks (after its knobs, which speeds may name)
            @document.clocks.each { |n, spec| @session.define_clock(n, spec[:base], speed: spec[:speed] || 1) }
            fresh_limits!
            scope = Scope.new
            # Graphs built here (graph tracks, clips' sums) keep the
            # first-input endings of documents before format 4 (patches:
            # see #build_proc)
            load = -> {
              body.each do |s|
                if s.is_a?(Prism::LocalVariableWriteNode)
                  eval_node(s, scope)
                elsif s.is_a?(Prism::CallNode) && s.receiver.nil? && SET_COMMANDS.include?(s.name)
                  set_command(s, scope)
                else
                  raise error(s, "a set document holds set commands (#{SET_COMMANDS.join(', ')}) and assignments")
                end
              end
            }
            # (the document's knob lines are the user's: no patch change in
            # this load drops one or moves it to an instrument's value;
            # take-friction-3, Arrangement::TrackKnobs.owning)
            owned = @document.params.filter_map { |n, spec| n if spec[:knob] }
            # (and before format 46 a library sound's lp4 keeps its drive
            # before the filter, on a track for every later build too:
            # Arrangement#take_drive_mode)
            run = @old_drive ? -> { Filter::FourPole.with_drive_mode(:input, &load) } : load
            # (and before 49 acid's touching notes are one: said on its track)
            held = @old_legato ? -> { Library::Former.holding(&run) } : run
            Arrangement::TrackKnobs.owning(owned) { @old_ring ? GraphNode::Mixer.with_ring(:first, &held) : held.call }
            legacy_osc_levels if @legacy_paths
            # (the track line may have given the lines to a sound of its own)
            @reopened&.each { |c| (@session.container?(c.name) || c).list_unplaced! }
            @knob_nodes.each_key { |n| (k = @session.knob_named(n)) && @knob_nodes[n] = [k] }
            whole = true
          ensure
            # (the lines a scheduled block queues run after it)
            batch = whole ? Session.context&.batch : nil
            batch ? batch << -> { @session.lines_done! } : @session.lines_done!(failed: !whole)
          end
          # (a set saved without a track says so again: SetWriter#left_out_lines)
          @comments.each { |_, text| puts "#{@label}: #{text.delete_prefix('# ')}" if text.start_with?('# LEFT OUT: track ') }
          @document.knob_nodes = @knob_nodes
          @document.session = @session
          @loaded = true
          @document
        end

        # The init voice's crossfade `mix` (OSC1 0 .. OSC2 1) became two
        # levels, level1 and level2 (his K18, 2026-12-20: "Give osc1 and
        # osc2 independent gains"; format 37): a set before it with a
        # track's `mix` knob line whose track has those levels turns them
        # to 1 - mix and mix, and takes the old knob out.
        def legacy_osc_levels
          @document.params.each do |name, spec|
            next unless spec[:knob]
            nm = Session::Name[name]
            next unless nm.parts.length == 2 && nm.leaf.to_s == 'mix'
            l1 = Session::Name.join(nm.owner, :level1)
            l2 = Session::Name.join(nm.owner, :level2)
            next if @document.params.key?(l1) || @document.params.key?(l2)
            next unless (m = @session.knob_named(name)) && @session.knob_named(l1) && @session.knob_named(l2)

            v = m.latest_value.to_f
            @session.turn(l1, 1.0 - v, smooth: 0)
            @session.turn(l2, v, smooth: 0)
            @session.forget_knobs([name])
          end
        end

        # The names of the sounds set body +body+ defines: its tracks, buses, and
        # master.
        def sounds_of(body)
          body.filter_map { |s| sound_of(s) }
        end

        # The name of the sound that statement +s+ of a set defines (a track's,
        # a bus's, or the master's), or nil.
        def sound_of(s)
          return nil unless s.is_a?(Prism::CallNode) && s.receiver.nil?
          return Session::ChainSounds::MASTER if s.name == :master
          return nil unless %i[track bus].include?(s.name)
          arg = s.arguments&.arguments&.first
          arg.unescaped.to_sym if arg.is_a?(Prism::SymbolNode)
        end

        # Marks every track's container of a set before format 38 as
        # naming its inner cells by its format's rule
        # (Session::Container#legacy!), before anything builds.  A later set
        # may hold a `with` of one before it (#old_withs!).
        def legacy_tracks(body)
          body.each do |s|
            next unless s.is_a?(Prism::CallNode) && s.receiver.nil? && s.name == :track
            arg = s.arguments&.arguments&.first
            next unless arg.is_a?(Prism::SymbolNode)
            c = @session.container_track(arg.unescaped)
            @old_routes ? c.legacy!(@old_routes) : c.old_withs!
          end
        end

        # Opens again the block tracks the set saved designed (`design :a`:
        # every inner number a cell): a track whose name owns knob lines
        # below one of its nodes (:"a/lp4/cutoff", a cell's path; the
        # track's own knobs are one level down, :"a/cutoff") builds with
        # cells again, each reading its knob line's value (what was saved
        # plays and turns) with the code's number as its definition (COMPARE
        # and REVERT go back to the code; on a re-run the code wins).
        # Before, it played the code's numbers with its knobs connected to
        # nothing until `design` again (ux-test of live knobs M3, bugs 2-3).
        #
        # From format 33 (:saved_definitions) every track's inner numbers
        # are cells and its code holds their definitions: a knob line
        # below one of its nodes is that cell's live value (an unnamed
        # node's too), on any track, and nothing opens designed.
        def reopen_designed(body)
          names = @document.params.filter_map { |n, spec| n.to_s if spec[:knob] }
          return if names.empty?

          definitions = GraphIO.since?(@document.format || GraphIO::FORMAT, :saved_definitions)
          body.each do |s|
            name = sound_of(s) or next
            next unless definitions || (s.name == :track && s.block.is_a?(Prism::BlockNode))

            prefix = "#{name}/"
            cells = names.select { |n| n.start_with?(prefix) && n.delete_prefix(prefix).include?('/') }
            next if cells.empty?
            c = definitions ? @session.container_track(name) : @session.container_track!(name)
            # (each line's `written:`, the code's number it was saved
            # against: a cell whose code writes another number now keeps
            # the code's, and the line is listed; K40 E)
            written = cells.to_h { |n| [n, @document.params.dig(n.to_sym, :written)] }.compact
            c.saved!(cells, written: written)
            (@reopened ||= []) << c
          end
        end

        # The time, batch, and source of the context a set document loads
        # in when it issues commands to the set's Session (a scheduled
        # block's, or a scene's: its commands and knob lines land at that
        # time, as the same lines typed in the block do; fix-knob-reload,
        # batch 42's soak seed 789008), else none (a load into another
        # Session, or from the console: now).
        def issuing_context
          c = Session.context
          return {} unless c&.time && Session.current.equal?(@session)
          { time: c.time, batch: c.batch, source: c.source }
        end

        # Reads only the header (no graph is built).  Returns a Document.
        def read_document
          tree = parse
          @document = Document.new(path: @path)
          @document.read_comments(@comments)
          fresh_limits! # (header values may call value methods: (0.0..1.0).at(0.5))
          read_header(tree.statements.body)
          @document
        end

        # Parses the text with Prism, checking size, syntax, and depth.
        # Returns the ProgramNode.
        def parse
          if @text.bytesize > @limits[:bytes]
            raise LoadError.new("#{@label}: the document is #{@text.bytesize} bytes (the limit is #{@limits[:bytes]})", path: @path)
          end

          result = Prism.parse(@text, filepath: @path || '(graph document)')
          unless result.errors.empty?
            e = result.errors.first
            raise LoadError.new("#{@label}:#{e.location.start_line}: syntax error: #{e.message}", path: @path, line: e.location.start_line)
          end
          @comments = result.comments.map { |c| [c.location.start_line, c.location.slice] }
          @parse_result = result
          check_shape(result.value)
          result.value
        end

        # True once #load returned (set documents' patches build later).
        def loaded?
          @loaded
        end

        # Starts counting calls and build time anew (see LIMITS).
        def fresh_limits!
          @calls = 0
          @started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        end

        # Walks a build block's body in +scope+ (called by the procs that
        # #build_proc makes).
        # The value of a build block keyword's default (a rack's optional
        # port, `|sig, depth: 0.5|`), in the block's scope.
        def keyword_default(node, scope)
          eval_node(node, scope)
        end

        def walk_block(body, scope)
          eval_statements(body, scope)
        end

        # Runs a runtime block body (already checked by #runtime_problem;
        # called by the procs that #runtime_proc makes, while sampling).
        def run_runtime(node, scope)
          case node
          when nil then nil
          when Prism::StatementsNode
            r = nil
            node.body.each { |s| r = run_runtime(s, scope) }
            r
          when Prism::ParenthesesNode then run_runtime(node.body, scope)
          when Prism::LocalVariableWriteNode then scope.vars[node.name] = run_runtime(node.value, scope)
          when Prism::LocalVariableReadNode then scope.vars[node.name]
          when Prism::ItLocalVariableReadNode then scope[:it]
          when Prism::ConstantReadNode, Prism::ConstantPathNode
            Registry::RUNTIME_CONSTANTS.fetch(node.slice) { Registry::VALUE_CONSTANTS.fetch(node.slice) }
          when Prism::ArrayNode then node.elements.map { |e| run_runtime(e, scope) }
          when Prism::RangeNode then Range.new(run_runtime(node.left, scope), run_runtime(node.right, scope), node.exclude_end?)
          when Prism::CallNode
            args = (node.arguments&.arguments || []).map { |a| run_runtime(a, scope) }
            if node.receiver.nil?
              Complex(*args)
            else
              run_runtime(node.receiver, scope).public_send(node.name, *args)
            end
          when Prism::StringNode then node.unescaped
          when Prism::SymbolNode then node.unescaped.to_sym
          when Prism::NilNode then nil
          when Prism::TrueNode then true
          when Prism::FalseNode then false
          else node.value
          end
        end

        private

        # Checks node count and nesting depth without recursion (so a
        # deeply nested hostile file can't overflow the stack), and rejects
        # forbidden syntax anywhere in the document before anything runs.
        def check_shape(root)
          count = 0
          stack = [[root, 0]]
          until stack.empty?
            node, depth = stack.pop
            count += 1
            raise error(node, "the document has more than #{@limits[:nodes]} syntax nodes") if count > @limits[:nodes]
            raise error(node, "the document nests deeper than #{@limits[:depth]} levels") if depth > @limits[:depth]

            kind = node.class.name.split('::').last
            if (what = FORBIDDEN_NODES[kind])
              raise error(node, "#{what} isn't allowed")
            end
            if node.is_a?(Prism::CallNode)
              check_call_name(node)
            end
            node.compact_child_nodes.each { |c| stack << [c, depth + 1] }
          end
        end

        def check_call_name(node)
          name = node.name
          if Registry::FORBIDDEN.include?(name) || (node.receiver.nil? && Registry::KERNEL.include?(name))
            raise error(node, "`#{name}` is never allowed in graph documents")
          end
          if node.call_operator == '&.'
            raise error(node, 'safe navigation (&.) is flow control and isn\'t allowed')
          end
        end

        ### Header

        # Reads the leading header statements (graph, inputs, param);
        # returns the index of the first body statement.
        def read_header(stmts)
          i = 0
          while i < stmts.length && header_call?(stmts[i])
            node = stmts[i]
            args, kwargs = header_args(node)
            case node.name
            when :graph
              raise error(node, 'graph must come first') unless i == 0
              version = args[0]
              raise error(node, "graph needs a format version (graph #{GraphIO::FORMAT})") unless version.is_a?(Integer)
              if version > GraphIO::FORMAT
                raise error(node, "the document is format #{version}, newer than this mb-sound reads (#{GraphIO::FORMAT}); update mb-sound")
              end
              @document.format = version
              @seed_marks = GraphIO.since?(version, :seed_marks)
              @old_db = !GraphIO.since?(version, :linear_gains)
              @old_ring = !GraphIO.since?(version, :ring_all_typed_inputs)
              @old_shift = !GraphIO.since?(version, :clip_shift)
              @old_tempo = !GraphIO.since?(version, :tempo_live)
              @legacy_paths = !GraphIO.since?(version, :route_paths)
              @old_routes = @legacy_paths ? :calls : (:routes unless GraphIO.since?(version, :builder_paths))
              @old_words = !GraphIO.since?(version, :player_words)
              @old_scales = !GraphIO.since?(version, :following_scales)
              @old_names = !GraphIO.since?(version, :beat_family)
              @old_midi = !GraphIO.since?(version, :midi_one_based)
              @old_tween = !GraphIO.since?(version, :tween_one_shot)
              @old_ends = !GraphIO.since?(version, :voice_ends)
              @old_dc = !GraphIO.since?(version, :sf2_dc)
              @old_shimmer = !GraphIO.since?(version, :spectral_shimmer)
              @old_release = !GraphIO.since?(version, :sample_release)
              @old_drive = !GraphIO.since?(version, :drive_after_filter)
              @old_legato = !GraphIO.since?(version, :touching_strikes)
              @comment_notes = GraphIO.since?(version, :metadata)
              @document.read_graph_line(kwargs, offsets: @header_offsets || {})
            when :inputs
              bad = args.reject { |a| a.is_a?(Symbol) }
              raise error(node, "inputs takes Symbols (inputs :midi), not #{bad.map(&:inspect).join(', ')}") unless bad.empty?
              # Untyped names (before format 4): midi is notes, others audio
              args.each { |a| @document.input_types[a] = a == :midi ? :notes : :audio }
              kwargs.each do |k, t|
                type, default = t.is_a?(Array) ? t : [t]
                unless Rack::DEFAULT_KINDS.key?(type) && (!t.is_a?(Array) || t.length == 2)
                  raise error(node, "input #{k}: needs a port type (:notes, :audio, :control; [:control, 0.5] for an optional port), not #{t.inspect}")
                end
                @document.input_types[k] = type
                @document.input_defaults[k] = default if t.is_a?(Array)
              end
              @document.inputs.concat(args + kwargs.keys)
            when :outputs
              bad = args.reject { |a| Rack::DEFAULT_KINDS.key?(a) }
              raise error(node, "outputs takes port types (:notes, :audio, :control), not #{bad.map(&:inspect).join(', ')}") unless bad.empty? && kwargs.empty? && !args.empty?
              @document.outputs.concat(args)
            when :param
              name, value = args
              raise error(node, 'param needs a name and a value (param :drive, 1.0)') unless name.is_a?(Symbol) && args.length == 2
              value, kwargs = unpack_ranged(node, name, value, kwargs)
              raise error(node, "param #{name} needs a number or a unit value like 2400.hz (got #{value.inspect})") unless header_number?(value)
              unknown = kwargs.keys - Document::PARAM_KEYS
              raise error(node, "unknown param option#{'s' if unknown.length > 1} #{unknown.join(', ')} (#{Document::PARAM_KEYS.join(', ')})") unless unknown.empty?
              raise error(node, "#{name} is declared twice") if @document.params.key?(name)
              decl = declaration(node, name, value, kwargs)
              # (the value as a number in its base unit: params bind as
              # Constants; the Param keeps the typed declaration)
              @document.params[name] = kwargs.merge(value: base_number(decl.default), param: decl)
            when :knob
              name, value = args
              raise error(node, 'knob needs a name and a value (knob :cut, (100.hz..8000.hz).at(800.hz))') unless name.is_a?(Symbol) && args.length == 2
              value, kwargs = unpack_ranged(node, name, value, kwargs)
              if @old_legato && kwargs[:range] == [false, true] && Loader.old_legato_path?(name)
                value = :touching if value == true
                kwargs = kwargs.merge(range: MIDI::Touching::MODES)
                kwargs[:written] = :touching if kwargs[:written] == true
              end
              raise error(node, "knob #{name} needs a number or a unit value like 2400.hz (got #{value.inspect})") unless header_number?(value) || (kwargs[:range].is_a?(Array) && kwargs[:range].include?(value))
              keys = Document::KNOB_KEYS + (@document.rack? ? Document::RACK_KNOB_KEYS : []) + (@document.kind == :set ? Document::SET_KNOB_KEYS : [])
              unknown = kwargs.keys - keys
              raise error(node, "unknown knob option#{'s' if unknown.length > 1} #{unknown.join(', ')} (#{keys.join(', ')}#{'; share: and follow: are for rack documents\' knobs' if (unknown & Document::RACK_KNOB_KEYS).any?})") unless unknown.empty?
              raise error(node, "#{name} is declared twice") if @document.params.key?(name)
              spec = begin
                GraphNode::Knob::Spec.new(name: name, default: value, **kwargs.except(*Document::RACK_KNOB_KEYS, *Document::SET_KNOB_KEYS))
              rescue ArgumentError => e
                raise error(node, "knob #{name}: #{e.message}")
              end
              @document.params[name] = kwargs.merge(value: spec.choices? || spec.param.default.nil? ? spec.default : base_number(spec.param.default), knob: true, param: spec.param)
            when :slot
              # (rack documents: the rack's slots, declared; the body's
              # slot calls hold their defaults; racks-r3-2)
              name, type = args
              raise error(node, 'slot lines belong to rack documents (graph ..., rack: :arack)') unless @document.rack?
              unless args.length == 2 && name.is_a?(Symbol) && %i[audio notes].include?(type) && kwargs.empty?
                raise error(node, 'slot takes a name and the type its content takes (slot :color, :audio; slot :keys, :notes)')
              end
              raise error(node, "slot #{name} is declared twice") if @document.slots.key?(name)
              @document.slots[name] = type
            when :clock
              name, base = args
              raise error(node, 'clock needs a name and a tempo, ratio, or period (clock :tide, 31.1.seconds)') unless name.is_a?(Symbol) && args.length == 2
              unknown = kwargs.keys - [:speed]
              raise error(node, "unknown clock option#{'s' if unknown.length > 1} #{unknown.join(', ')} (speed)") unless unknown.empty?
              raise error(node, "clock #{name} is declared twice") if @document.clocks.key?(name)
              speed = kwargs[:speed]
              unless speed.nil? || speed.is_a?(Symbol) || (speed.is_a?(Numeric) && speed.real? && speed >= 0)
                raise error(node, "clock #{name}: speed: is a number or a knob's name (got #{speed.inspect})")
              end
              begin
                MB::Sound::Clock.new(base)
              rescue ArgumentError => e
                raise error(node, "clock #{name}: #{e.message}")
              end
              @document.clocks[name] = { base: base, speed: speed }
            when :asset
              name = args[0]
              unless args.length == 1 && name.is_a?(String) && kwargs.keys.all? { |k| k == :sha256 }
                raise error(node, 'asset takes a file name and its sum (asset "assets/pad.flac", sha256: "...")')
              end
              sum = kwargs[:sha256]
              raise error(node, "asset #{name.inspect}: sha256: must be 64 hex digits") unless sum.nil? || (sum.is_a?(String) && sum.match?(/\A[0-9a-f]{64}\z/))
              raise error(node, "asset #{name.inspect} is listed twice") if @document.assets.key?(name)
              @document.assets[name] = sum
            end
            i += 1
          end
          stmts[i..].each do |s|
            raise error(s, "#{s.name} belongs in the header, before the graph") if header_call?(s)
          end
          i
        end

        def header_call?(node)
          node.is_a?(Prism::CallNode) && node.receiver.nil? && Document::HEADER.include?(node.name) && node.block.nil? &&
            !(node.name == :inputs && node.arguments.nil?)
        end

        # Header arguments: values only (no DSL calls).
        def header_args(node)
          @header = true
          args = []
          kwargs = {}
          (node.arguments&.arguments || []).each do |a|
            if a.is_a?(Prism::KeywordHashNode)
              a.elements.each do |el|
                key = value_key(el.key)
                (@header_offsets ||= {})[key] = el.location.start_offset if node.name == :graph
                # (`graph ..., meta: { ... }`: metadata, read as plain values, never run)
                kwargs[key] = key == :meta && node.name == :graph ? meta_literal(el.value) : eval_node(el.value, Scope.new)
              end
            else
              args << eval_node(a, Scope.new)
            end
          end
          [args, kwargs]
        ensure
          @header = false
        end

        ### Inputs and params

        def bind_inputs
          declared = @document.inputs
          if declared.empty? && @document.comment_inputs
            declared.concat(@document.comment_inputs)
          end
          missing = declared - @given_inputs.keys
          unless missing.empty?
            notes = missing.select { |m| @document.input_types[m] == :notes || (m == :midi && !@document.input_types.key?(m)) }
            hint = notes.empty? ? '' : "; an instrument plays notes: `#{@document.name || 'x'}` on a track gets the track's clip (track :x, :#{@document.name || 'x'})"
            raise LoadError.new("#{@label}: missing input#{'s' if missing.length > 1} #{missing.join(', ')} (give #{missing.map { |m| "#{m}: ..." }.join(', ')}#{hint})", path: @path)
          end

          extra = @given_inputs.keys - declared
          # Overrides of params can arrive mixed with inputs (preset :x, input: a, drive: 2)
          extra -= @document.params.keys
          unless extra.empty?
            params = @document.params.keys
            known = "the document's inputs: #{declared.empty? ? 'none' : declared.join(', ')}"
            known += "; params and knobs: #{params.join(', ')}" unless params.empty?
            hint = extra.flat_map { |e| DidYouMean::SpellChecker.new(dictionary: (declared + params).map(&:to_s)).correct(e.to_s) }.uniq
            hint = hint.empty? ? '' : " (did you mean #{hint.map { |h| "#{h}:" }.join(', ')}?)"
            warn "#{@label}: ignoring #{extra.map { |e| "#{e}:" }.join(', ')} (#{known})#{hint}"
          end
          @inputs = @given_inputs.slice(*declared)
        end

        # Knobs: each use of a param's name is a new Constant named after
        # it, as scripts make them, so loaded documents render like their
        # scripts (a Constant shared with an oversample region is read
        # through a resampling Tee branch since omnibus4, correct but not
        # the same graph).  Document#set changes them all.
        def bind_params
          baked = (@document.header[:options] || {})
          @overrides.each_key do |k|
            next if @document.params.key?(k)
            if baked.respond_to?(:key?) && baked.key?(k)
              raise LoadError.new("#{@label}: #{k} was baked into this patch when it was saved (a script option, not a knob); change it in the script and save again", path: @path)
            end
            hint = GraphIO.suggest(k, @document.params.keys)
            raise LoadError.new("#{@label}: no param #{k}#{hint} (params: #{@document.params.keys.join(', ').then { |s| s.empty? ? 'none' : s }})", path: @path)
          end

          @knobs = {}
          @knob_nodes = {}
          @bound = {}
          @document.params.each do |name, spec|
            spec[:given] = true if @overrides.key?(name) # (not a player's knob: TrackKnobs.follow_params)
            value = @overrides.fetch(name, spec[:value])
            decl = spec[:param]
            if decl && @overrides.key?(name) && header_number?(value) && !value.is_a?(Numeric) && MB::Sound::Param.type_of(value) == decl.type
              value = MB::Sound::Param.magnitude(value) # (a typed override: 3000.hz for a frequency param)
            end
            if (node = bound_param(name, value))
              # Bound to a node or a Session knob by the caller: every use
              # reads it (consumers branch it with get_sampler), and the
              # document's own default stays the param's value
              @bound[name] = node
              spec[:bound] = value.is_a?(Symbol) ? value : node
              @knobs[name] = spec[:value]
              next
            end
            raise LoadError.new("#{@label}: param #{name} needs a number, a graph node, or a knob name (got #{value.inspect})", path: @path) unless value.is_a?(Numeric) && value.real?
            if @overrides.key?(name) && decl
              # (a Param check: raises in scripts and specs; live, warns
              # and limits the value to the range)
              value = base_number(decl.check(value, what: "#{@label}: param #{name}"))
            end
            spec[:value] = value
            @knobs[name] = value
            if spec[:knob]
              # One GraphNode::Knob per knob line, read by every use (each
              # consumer gets its own Knob::Reader)
              opts = spec.slice(*Document::KNOB_KEYS)
              typed = decl ? (decl.choices? ? decl.range[value.round] : decl.typed(value)) : value
              @knob_nodes[name] = [set? ? session_knob(name, typed, opts) : GraphNode::Knob.new(name, typed, **opts)]
            end
          end
        end

        # True for a header line's value: a real number or a unit value
        # (format 5 documents write typed values: 2400.hz, -12.db).
        def header_number?(v)
          (v.is_a?(Numeric) && v.real?) || MB::Sound::Param::UNIT_TYPES.include?(MB::Sound::Param.type_of(v))
        end

        # +v+ as a number in its base unit (plain numbers as written).
        def base_number(v)
          v.is_a?(Numeric) && !v.is_a?(MB::Sound::Decibels) ? v : MB::Sound::Param.magnitude(v)
        end

        # A header line's value and keywords with a ranged default
        # (`param :drive, (0.0..24.0).at(11.0)`, the canonical spelling,
        # which documents accept but don't write yet) unpacked into
        # value and range:.
        def unpack_ranged(node, name, value, kwargs)
          return [value, kwargs] unless value.is_a?(MB::Sound::Param::Ranged)
          raise error(node, "#{name}: give the range once, in (lo..hi).at(value) or in range:") if kwargs.key?(:range)
          [value.default, kwargs.merge(range: value.range)]
        end

        # The MB::Sound::Param of a `param` line (a LoadError at the line
        # for a mistake: a value outside its range, mixed range ends, an
        # unknown curve).  A range written high to low (an inverted
        # controller's, saved by older scripts) declares the span low to
        # high; the line keeps it as written.
        def declaration(node, name, value, kwargs)
          Document.declaration(name, value, kwargs)
        rescue ArgumentError => e
          raise error(node, "param #{name}: #{e.message.delete_prefix("#{name}: ")}")
        end

        # The node param +name+ is bound to when the caller's +value+ (never
        # document text: params in the document are numbers) is a graph node
        # or a Symbol naming a knob of the Session (the loader's, else the
        # current context's or default one, never created here), else nil.
        def bound_param(name, value)
          return nil unless value.is_a?(Symbol) || value.is_a?(GraphNode) || value.is_a?(GraphNode::Channels)
          ValueSource.coerce(value, "param #{name}", numbers: false, names: :knob, knobs: @session || Session.existing, channels: true)
        rescue ArgumentError => e
          raise LoadError.new("#{@label}: #{e.message}", path: @path)
        end

        # True for a set document (kind: :set).
        def set?
          @document.kind == :set
        end

        # The Session's knob for a set document's `knob` line: made, or
        # given the document's options and value if the session has it.
        # The value is the redeclared knob's default, read through its
        # Spec as a fresh declaration reads it (a typed value like
        # 2400.hz, the document's own, as the knob's number; fixes-15:
        # a second demo declaring :cut in Hz raised a NoMethodError).  The
        # options and value of a knob the session has land as one change
        # at the load's time (a scheduled block's exact frame; see
        # Session::Knobs#redefine_knob).  A number of a track, a bus, or the
        # master the document defines, where its sound has it already, waits for
        # its line (Session::Sounds#line_knob).
        def session_knob(name, value, opts)
          k = if @own_sounds&.include?(@session.sound_owner(name)) && @session.knob_named(name)&.sound then @session.line_knob(name, value, **opts)
              else @session.redefine_knob(name, value, **opts)
              end
          raise LoadError.new("#{@label}: knob #{name} can't be made (its name is taken in the session)", path: @path) unless k
          k
        end

        # Runs set command +node+ (see SET_COMMANDS) on the set's Session.
        def set_command(node, scope)
          name = node.name
          return picture_fx(node, scope) if name == :fx

          @fx_lambdas = name == :track ? fx_lambdas(node) : nil
          begin
            args, kwargs = call_args(node, scope)
          ensure
            @fx_lambdas = nil
          end
          check_limits(node, MB::Sound, name, args, kwargs)
          if @old_routes || @old_words
            return if gone_line(name, args)
            args, kwargs = legacy_paths(name, args, kwargs)
          end
          if @legacy_paths && name == :wire && (wires = legacy_mix_wire(args))
            begin
              wires.each { |w| MB::Sound.wire(*w, **kwargs) }
            rescue StandardError => e
              raise error(node, "wire raised #{e.class}: #{e.message}")
            end
            return
          end
          return if gone_send?(name, args, kwargs)
          b = node.block
          if b && !b.is_a?(Prism::BlockNode)
            raise error(b, "#{name} takes a literal block here")
          end
          if cable_command?(name, args)
            [args, *twin_lines(name, args)].each { |a| cable_command(node, name, a, kwargs) }
            return
          end

          if b && !%i[master bus track sidechain flow scene].include?(name)
            raise error(b, "#{name} takes no block in set documents")
          end

          begin
            case name
            when :meter
              beats, unit = args
              unit ||= 4
              unless beats.is_a?(Integer) && unit.is_a?(Integer) && beats > 0 && unit > 0 && kwargs.empty?
                raise error(node, 'meter takes beats and a note unit (meter 7, 8)')
              end
              @session.transport.bar_length = Rational(beats, unit)
            when :master
              preset = args.length == 1 && Mastering.preset?(args[0])
              composed = args.length == 1 && args[0].is_a?(MB::Sound::Library::Composed) && kwargs.empty? && !b # (format 23)
              unless (b && args.empty? && kwargs.empty?) || preset || composed
                raise error(node, "master takes a block (master { |mix| ... }), a mastering preset (master :club, lufs: -8; " \
                                  "#{Mastering.names.map(&:inspect).join(', ')}), or a library effect with its methods (master L.fx.room_smash.limit)")
              end
              kwargs = old_hot_arguments(args, kwargs) if @old_tween
              MB::Sound.master(*args, **kwargs, &(b && build_proc(b, scope)))
            when :track
              MB::Sound.track(*args, **kwargs, &(b && build_proc(b, scope)))
            when :feed
              # (format 41: a bus's send; a track's are on its line)
              unless args.length == 3 && args[0].is_a?(Symbol) && args[1].is_a?(Symbol) && kwargs.empty?
                raise error(node, 'feed in a set document takes a bus, the bus it feeds, and a level (feed :slap, :verb, -6.db)')
              end
              @session.feed(*args, smooth: 0)
            when :mute
              # (format 41: a send off with its level kept, by its name)
              unless args.length == 1 && kwargs.empty? && @session.send_name?(args[0])
                raise error(node, 'mute in a set document names a send (mute :"keys>verb")')
              end
              @session.send_on(args[0], false)
            when :bind
              # (format 39: a number of a library instrument's code read from a knob)
              unless args.length.between?(1, 2) && args.all?(Symbol) && (args.length == 2) ^ !(kwargs.keys - %i[nth as]).empty? && kwargs.values.all? { |v| v.is_a?(Symbol) || v.is_a?(Integer) || v.is_a?(Hash) }
                raise error(node, 'bind in a set document takes a track and a method and its number (bind :lead, saw: :phase, nth: 1, as: :"lead/warp")')
              end
              saved_bind(args, kwargs)
            when :sidechain
              unless args.length == 1 && args[0].is_a?(Symbol) && (kwargs.keys - %i[q fade nudge]).empty? && b
                raise error(node, 'sidechain takes a name, q:, fade:, nudge:, and a block in set documents (sidechain(:pump) { |clip| clip.trigger })')
              end
              MB::Sound.sidechain(*args, **kwargs, &build_proc(b, scope))
            when :bus
              unless args.length == 1 && args[0].is_a?(Symbol) && (kwargs.keys - %i[to]).empty? && (b || kwargs.key?(:to))
                raise error(node, 'bus takes a name, to:, and a block (bus(:hall, to: :verb) { |sig| ... }, or bus :drums, to: :master)')
              end
              MB::Sound.bus(*args, **kwargs, &(b && build_proc(b, scope)))
            when :scene
              MB::Sound.scene(*args, **old_tempo_values(kwargs), &(b && scene_proc(b, scope)))
            when :section
              MB::Sound.section(*args, **old_tempo_values(kwargs))
            when :playing
              # (format 36: the tracks the next start starts, as saved)
              unless !args.empty? && args.all?(Symbol) && kwargs.empty?
                raise error(node, 'playing in a set document names tracks (playing :drums, :bass)')
              end
              MB::Sound.playing(*args)
            when :captures
              # (format 35: the session's captures, clips by name)
              unless args.empty? && !kwargs.empty? && kwargs.values.all? { |v| v.is_a?(Sequence::Clip) || v.is_a?(Sequence::Kit) }
                raise error(node, 'captures in a set document takes names and clips (captures lead_1: lead_1)')
              end
              MB::Sound.captures(**kwargs)
            when :turn
              # (format 34: a knob following a node or a knob by name;
              # values are knob lines)
              unless args.length == 2 && args[0].is_a?(Symbol) && kwargs.empty? && (args[1].is_a?(Symbol) || args[1].is_a?(GraphNode))
                raise error(node, 'turn in a set document makes a knob follow a node or another knob (turn :"pad/cutoff", 2.bars.lfo.at(400..900), turn :cut, :sweep); knob lines hold values')
              end
              MB::Sound.turn(*args)
            when :big, :big_scope
              # (format 47: a picture as it was saved, whatever is there)
              unless args.length == (name == :big ? 2 : 1) && args[0].is_a?(Symbol) && (name == :big_scope || args[1].is_a?(String) || args[1] == :typed) && (kwargs.keys - %i[color]).empty?
                raise error(node, "#{name} in a set document takes a name#{', a text,' if name == :big} and color:")
              end
              Stage.check_color(kwargs[:color]) if kwargs[:color]
              Stage::Board.of(@session).put(args[0], name, text: args[1], color: kwargs[:color], declared: @document.params.keys)
            when :link
              # (format 42: knobs that follow another, as it is or across a range)
              unless args.length > 0 && args.all?(Symbol) && (args.length > 1) ^ !kwargs.empty? && kwargs.all? { |k, v| k.is_a?(String) && v.is_a?(Range) }
                raise error(node, 'link in a set document takes a knob and those that follow it (link :"keys/dub/space", :"pad/dub/space"), or ranges (link :bright, "pad/cutoff" => 400.hz..8000.hz)')
              end
              in_order { @session.link(*args, **kwargs) }
            when :snap
              # (format 45: a snapshot, each knob it has with its value)
              unless args.length == 1 && args[0].is_a?(Symbol) && kwargs.keys.all?(String)
                raise error(node, 'snap in a set document takes a name and knobs with their values (snap :dark, "pad/cutoff" => 400.hz)')
              end
              kwargs = kwargs.to_h { |k, v| [k, v == true && Loader.old_legato_path?(k) ? :touching : v] } if @old_legato
              in_order {
                gone = @session.load_snap(args[0], kwargs)
                unless gone.empty?
                  $stdout.puts("#{@label}: snap #{args[0].inspect} names #{Session::SetClear.count_part(gone.length, 'knob', gone)} the set doesn't have: `recall` leaves #{gone.length == 1 ? 'it' : 'them'} out")
                end
              }
            when :flow
              raise error(node, 'flow takes a block (flow do ... end)') unless b && args.empty? && kwargs.empty?
              raise error(b, 'flow blocks take no parameters') if b.parameters
              loader = self
              body = b.body
              @document.form = @session.arrangement.build_form { loader.walk_flow(body, self, scope) }
            else
              MB::Sound.public_send(name, *args, **kwargs)
            end
            twin_lines(name, args).each { |a| MB::Sound.public_send(name, *a, **kwargs) }
          rescue GraphIO::LoadError
            raise
          rescue StandardError => e
            raise error(node, "#{name} raised #{e.class}: #{e.message}") unless gone_path?(name, args[0])
            @session.container?(Session::Name[args[0]].owner.to_sym).not_placed!(args[0], "#{name} line", why: 'names no knob of the sound')
          end
        end

        # A set's `fx` line: the effects of a picture (format 47; a track's
        # are on its line), a Proc whose body calls effects one after another
        # on its parameter (Stage::Effects::Chain).
        def picture_fx(node, scope)
          args = node.arguments&.arguments || []
          name = args[0].is_a?(Prism::SymbolNode) ? args[0].unescaped.to_sym : nil
          lam = args[1]
          param = lam.is_a?(Prism::LambdaNode) && lam.parameters.is_a?(Prism::BlockParametersNode) ? lam.parameters.parameters&.requireds&.first : nil
          body = lam.body.body if param && lam.body.is_a?(Prism::StatementsNode)
          unless name && args.length == 2 && node.block.nil? && param.is_a?(Prism::RequiredParameterNode) && body&.length == 1
            raise error(node, 'fx in a set document takes a picture and its effects (fx :title, ->(pic) { pic.fuzz(0.1).tear })')
          end

          calls = []
          at = body[0]
          while at.is_a?(Prism::CallNode) && at.receiver
            raise error(at, "no effect on a picture is called #{at.name} (#{Stage::Effects::NAMES.join(', ')})") unless Stage::Effects::NAMES.include?(at.name) && at.block.nil?
            calls.unshift(at)
            at = at.receiver
          end
          raise error(at, "a picture's effects are called on #{param.name}") unless at.is_a?(Prism::LocalVariableReadNode) && at.name == param.name

          chain = calls.reduce(Stage::Effects::Chain.new) { |c, call|
            a, kw = call_args(call, scope)
            c.public_send(call.name, *a, **kw)
          }
          raise error(node, "fx #{name.inspect}: there is no such picture") if Stage::Board.of(@session).fx(name, chain).nil?
        rescue ArgumentError, KeyError => e
          raise error(node, "fx: #{e.message}")
        end

        # Binds what a set's `bind` line says (ArrangementMethods#bind) to the
        # knob its `knob` line made.  Where the library's sound has no such
        # number now, the line is said and left out, as a knob line for a path
        # that is gone is.
        def saved_bind(args, kwargs)
          track, what = args
          what ||= kwargs.except(:nth, :as)
          @session.arrangement.bind_literal(track, what, nth: kwargs[:nth] || 0, as: kwargs[:as], saved: true)
        rescue Arrangement::LiteralBinding::Error => e
          c = @session.container?(track) or raise
          knob = kwargs[:as] || (Session::Name.param(track, what.is_a?(Hash) ? what.values.first : what))
          c.not_placed!(knob.to_sym, 'bind line', why: e.message)
        end

        # True where a set's line +name+ failed because its path +path+ is of
        # a sound that no longer has it (a cable onto a filter whose shared LFO
        # has no knob now): that line is said and left out, as a `knob` line
        # for such a path is, and the rest of the set loads.
        def gone_path?(name, path)
          return false unless %i[turn wire assign].include?(name) && path.is_a?(Symbol) && path.to_s.include?('/')
          c = @session.container?(Session::Name[path].owner.to_sym) or return false
          @session.knob_named(path).nil? && c.entry(path)&.knob.nil?
        end

        # True for a line about a send that isn't there: a set saved by a test
        # build before knobs-land-1 kept those of a track it left out
        # (`untrack`, `save without:`).  It is said and left out.
        def gone_send?(name, args, kwargs)
          paths = case name
                  when :mute, :unmute, :unwire, :assign, :turn, :wire then args.first(1)
                  when :link then args + kwargs.keys
                  else return false
                  end
          gone = paths.select { |p|
            next unless (p.is_a?(Symbol) || p.is_a?(String)) && Session::Name[p.to_sym].send_to

            # (or a track, or a knob, someone gave such a name)
            first = Session::Name[p.to_sym].parts.first.to_sym
            !@session.send_name?(first) && !@session.knob_named(first) && @session.names.kind(first).nil?
          }
          return false if gone.empty?

          $stdout.puts("#{@label}: left out `#{name} #{gone.map(&:inspect).join(', ')}`: there is no such send")
          return true if name == :link && gone.include?(args.first)
          args.reject! { |p| gone.include?(p) } if name == :link
          kwargs.reject! { |p, _| gone.include?(p) } if name == :link
          name != :link || (args.length < 2 && kwargs.empty?)
        end

        # True for a line about a live cable: `wire` with a knob's path and
        # a source (`wire :"lead/cutoff", 3.hz.lfo, 1.oct`), not a track and
        # a MIDI stream; `unwire` always; and `mute` but for a send's name
        # (`mute :"keys>verb"`: #set_command).
        def cable_command?(name, args)
          return !(args.length == 1 && @session.send_name?(args[0])) if %i[mute unwire].include?(name)
          return false unless name == :wire && args.length > 1 && args[0].is_a?(Symbol)

          args[1].is_a?(GraphNode) || args[1].is_a?(Symbol)
        end

        # Runs a live cable's line (see #cable_command?).  One that can't be
        # made (its track plays another sound now, which has no such
        # parameter) is said with its line, and the rest of the set loads,
        # in a script too: one cable is no reason to refuse a song.  The set says a knob's cables: those the
        # session had on it go as the first is wired (a set loaded again).
        def cable_command(node, name, args, kwargs)
          unless kwargs.except(:curve).empty? && (name == :wire || (args.any? && args.all? { |a| a.is_a?(Symbol) && a.to_s.include?('/') }))
            raise error(node, "#{name} in a set document is about a live cable (wire :\"lead/cutoff\", 3.hz.lfo, 1.oct; mute :\"lead/cutoff/lfo\")")
          end

          s, time = @session, Session.context&.time
          keep = ->(amount) { !!@document.params[amount]&.[](:knob) }
          run = lambda do
            s.command("#{name} #{args[0].inspect}") {
              case name
              when :wire
                k = s.param_knob(args[0])
                s.unwire_all(k, start_time: time) unless (@cabled ||= {}.compare_by_identity)[k]
                @cabled[k] = true
                s.wire_param(k.name, *args[1..], **kwargs, start_time: time, keep: keep, loaded: true)
              when :mute then args.each { |a| s.cable_on(a, false, start_time: time) }
              when :unwire then args.each { |a| s.unwire_param(a, start_time: time) }
              end
            }
          rescue StandardError => e
            next @session.container?(Session::Name[args[0]].owner.to_sym).not_placed!(args[0], "#{name} line", why: 'names no knob of the sound') if e.is_a?(ArgumentError) && gone_path?(name, args[0])

            # (the console's yellow line, or a script's plain one)
            said = error(node, "#{name} raised #{e.class}: #{e.message}")
            MB::Sound.live? ? MB::Sound.live_error(said) : warn("#{said.message.chomp('.')}; the rest of the set loads without it")
          end
          batch = Session.context&.batch
          batch ? batch << run : run.call
        end

        # Runs the block, a line about knobs of the set's: now, or in a scheduled
        # block after the bus and master lines it queued, whose sounds have them.
        def in_order(&run)
          batch = Session.context&.batch
          batch ? batch << run : run.call
        end

        # The arguments of set command +name+ with the inner paths a set
        # before format 38 wrote by its own rule (:"a/env[1]/attack" before
        # 37, :"a/lp4[3]/cutoff" in 37) as their routes now
        # (Session::Container#translate, against the track's build): a
        # `wire`, `assign`, or `turn` line's path (a turn's source knob
        # too), and scene and section values by path.
        def legacy_paths(name, args, kwargs)
          tr = method(:legacy_path)
          case name
          when :wire, :turn, :mute, :unmute, :unwire then [args.map(&tr), kwargs]
          when :assign
            args = args.map(&tr)
            if @legacy_paths && args[0].is_a?(Symbol) && (lv = old_mix_levels(args[0]))
              # (one controller moved the old crossfade: it moves OSC2's
              # level now, OSC1's holding 1 - mix as loaded; review 2,
              # finding 4b)
              say_legacy("assign #{args[0].inspect} (the init voice's old crossfade) moves #{lv[1].inspect} now, OSC2's level; #{lv[0].inspect} holds where the set left it")
              args = [lv[1], *args[1..]]
            end
            [args, kwargs]
          when :scene, :section
            out = {}
            kwargs.each do |k, v|
              next if k.is_a?(Symbol) && gone_path(k, v)
              v = v.reject { |p, x| gone_path(Session::Name.join(k, p), x) } if v.is_a?(Hash) && k.is_a?(Symbol)
              if v.is_a?(Hash) && k.is_a?(Symbol)
                # (a track hash: its keys are paths under the track)
                h = {}
                v.each do |p, x|
                  full = tr.(Session::Name.join(k, p))
                  if (lv = old_mix_levels(full)) && x.is_a?(Numeric)
                    h[Session::Name[lv[0]].leaf.to_sym] = 1.0 - x
                    h[Session::Name[lv[1]].leaf.to_sym] = x
                  else
                    h[full == Session::Name.join(k, p) ? p : full.to_s.delete_prefix("#{k}/").to_sym] = x
                    twin_paths(full).each { |t| h[t.to_s.delete_prefix("#{k}/").to_sym] = x }
                  end
                end
                out[k] = h
              elsif (lv = old_mix_levels(tr.(k))) && v.is_a?(Numeric)
                out[lv[0]] = 1.0 - v
                out[lv[1]] = v
              else
                out[tr.(k)] = v
                twin_paths(tr.(k)).each { |t| out[t] = v }
              end
            end
            [args, out]
          else [args, kwargs]
          end
        end

        # True for a `turn`, `wire`, `assign`, or `mute` line of an old set
        # whose path names a node that has none now (inside a builder): it is
        # listed, and the rest of the set loads.
        def gone_line(name, args)
          return false unless %i[wire turn mute unmute unwire assign].include?(name)
          args.grep(Symbol).any? { |p| gone_path(p, name == :turn ? args[1] : "#{name} line") }
        end

        # Lists path +p+ of an old set, given +value+, if it names nothing now
        # (Session::Container#gone?).
        def gone_path(p, value)
          return false unless p.to_s.include?('/')
          c = @session.container?(Session::Name[p].owner.to_sym)
          return false unless c&.legacy? && c.gone?(p)
          c.not_placed!(p, value.is_a?(Numeric) ? GraphNode::Knob.number(value) : (value.is_a?(String) ? value : 'line'), (value if value.is_a?(Numeric)))
          true
        end

        # Inner path +p+ (a Symbol) of a set before format 37 as its route
        # now (Session::Container#translate); anything else as it is.
        def legacy_path(p)
          return p unless p.is_a?(Symbol) && p.to_s.include?('/')
          c = @session.container?(Session::Name[p].owner.to_sym)
          unless c&.legacy?
            now = c&.current(c.relative(p))
            return now ? Session::Name.join(c.name, now).to_sym : p
          end
          t = c.translate(p)
          # (a number only the track's second synth has)
          rel = c.relative(t).to_s
          c.path?(rel) || c.ending_paths(rel).any? ? t : (c.twins(t).first || t)
        end

        # The other numbers path +p+ (as #legacy_path gave it) moved in an old
        # set: the second synth's in a track, which has its own now
        # (Session::Container#twins).
        def twin_paths(p)
          return [] unless @old_routes && p.is_a?(Symbol) && p.to_s.include?('/')
          c = @session.container?(Session::Name[p].owner.to_sym)
          c&.legacy? ? c.twins(p) : []
        end

        # The arguments of an old set's line +name+ again for each of its
        # path's #twin_paths.
        def twin_lines(name, args)
          return [] unless @old_routes && %i[wire turn mute unmute unwire assign].include?(name)
          twins = twin_paths(args[0])
          if name == :assign && !twins.empty?
            # (one controller moves one knob)
            say_legacy("assign #{args[0].inspect} moves the first synth's now; #{twins.map(&:inspect).join(', ')} #{twins.length == 1 ? 'is a knob' : 'are knobs'} of #{twins.length == 1 ? 'its' : 'their'} own")
            return []
          end
          twins.map { |t| [t, *args[1..]] }
        end

        # [level1, level2] of the track whose old init voice crossfade
        # +path+ names (:"lead/mix", K18, format 37: OSC1 0 .. OSC2 1 became
        # two levels), or nil: the track has both levels and nothing of its
        # sound is named +path+.
        def old_mix_levels(path)
          return nil unless path.is_a?(Symbol)
          nm = Session::Name[path]
          return nil unless nm.parts.length == 2 && nm.leaf.to_s == 'mix'
          l1 = Session::Name.join(nm.owner, :level1)
          l2 = Session::Name.join(nm.owner, :level2)
          return nil unless @session.knob_named(l1) && @session.knob_named(l2)
          k = @session.knob_named(path)
          return nil if k&.cell
          [l1, l2]
        end

        # A set before format 37's `wire` on the init voice's old crossfade
        # (`wire :"lead/mix", lfo, 0.3`): two wires, OSC2's level by the
        # amount and OSC1's the other way, so the LFO crossfades as before
        # (review 2 of K40, finding 4d); else nil.
        def legacy_mix_wire(args)
          path, source, amount, *rest = args
          lv = old_mix_levels(path) or return nil
          return [[lv[1], source, amount, *rest]] unless amount.is_a?(Numeric)
          [[lv[0], source, -amount, *rest], [lv[1], source, amount, *rest]]
        end

        # Says +line+ about a set before format 37 read in the new form.
        def say_legacy(line)
          $stdout.puts(MB::Sound.live? ? "\e[2m#{line}\e[0m" : line)
        end

        # Keywords of a library instrument's `with` (or call) in a set before
        # format 37 with the init voice's old crossfade `mix:` (K18): as its
        # two levels, OSC1 1 - mix and OSC2 mix (review 2 of K40, finding 4c).
        def old_mix_arguments(receiver, name, kwargs)
          return kwargs unless kwargs.key?(:mix) && %i[with call].include?(name) && receiver.is_a?(Library::Entry) && receiver.kind == :instrument
          params = receiver.copy(given: {}).params
          return kwargs unless params.key?(:level1) && params.key?(:level2) && !params.key?(:mix) && kwargs[:mix].is_a?(Numeric)
          m = kwargs[:mix]
          kwargs.except(:mix).merge(level1: 1.0 - m, level2: m)
        end

        # The lambda literals a track line gives as its effect insert
        # (`fx: ->(sig) { sig.lp4(900) }`, alone or in a list; format 27,
        # fx-recipes-1): they build graphs on the track's signal like a
        # patch block (#build_proc), where other lambdas are runtime blocks
        # in the safe subset.  A Set of the LambdaNodes (by identity).
        def fx_lambdas(node)
          kw = (node.arguments&.arguments || []).grep(Prism::KeywordHashNode).last or return nil
          el = kw.elements.find { |e| e.is_a?(Prism::AssocNode) && e.key.is_a?(Prism::SymbolNode) && e.key.unescaped == 'fx' } or return nil
          list = el.value.is_a?(Prism::ArrayNode) ? el.value.elements : [el.value]
          found = list.grep(Prism::LambdaNode)
          found.empty? ? nil : Set.new(found).compare_by_identity
        end

        # Scene and section values of a document before format 9, whose
        # `bpm:` changed the tempo where they landed: as `tempo:`.
        def old_tempo_values(kwargs)
          return kwargs unless @old_tempo && kwargs.key?(:bpm) && !kwargs.key?(:tempo)
          kwargs.transform_keys { |k| k == :bpm ? :tempo : k }
        end

        public

        # True for documents before format 4, whose sums end with their
        # first input (see GraphIO::FORMAT).
        def old_ring?
          @old_ring
        end

        # A scene block: a proc that runs the block's statements when the
        # scene launches (assignments, and SCENE_COMMANDS with values and
        # graphs as arguments; no blocks), keeping its text for saving.
        def scene_proc(b, outer)
          names, rest = block_params(b)
          (b.body&.body || []).each do |st|
            next if st.is_a?(Prism::LocalVariableWriteNode)
            if st.is_a?(Prism::CallNode) && st.receiver.nil? && st.name == :bpm && !@old_tempo
              raise error(st, "a scene block changes the tempo where the scene lands with tempo (bpm sets the song's base tempo)")
            end
            unless st.is_a?(Prism::CallNode) && st.receiver.nil? && (SCENE_COMMANDS.include?(st.name) || (@old_tempo && st.name == :bpm)) && st.block.nil?
              raise error(st, "a scene block holds assignments and the commands #{SCENE_COMMANDS.join(', ')} (without blocks)")
            end
          end

          loader = self
          count = names.length
          body = b.body
          source = b.slice
          pr = proc do |*args|
            loader.fresh_limits!
            scope = Scope.new(outer)
            names.each_with_index { |n, i| scope.vars[n] = args[i] }
            scope.vars[rest] = args[count..] || [] if rest
            loader.run_scene(body, scope)
          end
          arity = rest ? -(count + 1) : count
          params = names.map { |n| [:opt, n] }
          params << [:rest, rest] if rest
          pr.define_singleton_method(:arity) { arity }
          pr.define_singleton_method(:parameters) { |**| params }
          old = !!@old_routes
          pr.define_singleton_method(:graph_io_source) { old ? loader.new_scene_text(b) : source }
          pr
        end

        public

        # The text of an old set's scene block +b+ with its commands' paths as
        # they are named now, so it saves as it plays (#legacy_paths): a line
        # that moved two synths' numbers once for each.
        def new_scene_text(b)
          text = b.slice
          start = b.location.start_offset
          put = ->(s, from, len, with) { s.byteslice(0, from) + with + s.byteslice(from + len..) }
          (b.body&.body || []).grep(Prism::CallNode).reverse_each do |st|
            next unless %i[turn mute unmute].include?(st.name)
            node = st.arguments&.arguments&.first
            next unless node.is_a?(Prism::SymbolNode)
            path = node.unescaped.to_sym
            loc = st.location
            if st.arguments.arguments.grep(Prism::SymbolNode).any? { |n| gone_path(n.unescaped.to_sym, block_value(st)) }
              # (a number the sound has no more: said, and not saved again)
              rest = text.byteslice(loc.end_offset - start..)[/\A[ \t]*(?:;[ \t]*|\n[ \t]*)?/]
              text = put.(text, loc.start_offset - start, loc.length + rest.bytesize, '')
              next
            end
            now = legacy_path(path)
            others = twin_paths(now)
            next if now == path && others.empty?
            nl = node.location
            lines = [now, *others].map { |p| put.(st.slice, nl.start_offset - loc.start_offset, nl.length, p.inspect) }
            text = put.(text, loc.start_offset - start, loc.length, lines.join('; '))
          end
          text
        end

        # What a scene block's command +st+ gives its path, as #gone_line says it.
        def block_value(st)
          v = st.arguments.arguments[1]
          return "#{st.name} line" if st.name != :turn || v.nil?
          return v.unescaped.to_sym if v.is_a?(Prism::SymbolNode)
          v.is_a?(Prism::FloatNode) || v.is_a?(Prism::IntegerNode) ? v.value : v.slice
        end

        # Runs a scene block's statements (see #scene_proc).
        def run_scene(body, scope)
          (body&.body || []).each do |st|
            if st.is_a?(Prism::LocalVariableWriteNode)
              eval_node(st, scope)
              next
            end
            args, kwargs = call_args(st, scope)
            name = @old_tempo && st.name == :bpm ? :tempo : st.name # (format 9: a scene's tempo is a change)
            check_limits(st, MB::Sound, name, args, kwargs)
            args = [args[0], :touching] if @old_legato && name == :turn && args[1] == true && Loader.old_legato_path?(args[0])
            # (a set before format 37: a scene block's paths by the old rule
            # too, against the build at its launch; review 2 of K40, finding 10)
            if @old_routes || @old_words
              next if gone_line(name, args)
              args, kwargs = legacy_paths(name, args, kwargs)
            end
            begin
              MB::Sound.public_send(name, *args, **kwargs)
              twin_lines(name, args).each { |a| MB::Sound.public_send(name, *a, **kwargs) }
            rescue GraphIO::LoadError
              raise
            rescue StandardError => e
              raise error(st, "#{st.name} raised #{e.class}: #{e.message}") unless gone_path?(name, args[0])
              # (as at the top of a set: said, and the scene plays without it)
              @session.container?(Session::Name[args[0]].owner.to_sym).not_placed!(args[0], "#{name} line", why: 'names no knob of the sound')
            end
          end
          nil
        end

        # Why +source+ (a scene block's text, `{ |t| ... }` or `do ... end`)
        # can't be a scene block of a set document, or nil (see SetWriter).
        def self.scene_block_problem(source)
          new("graph 1, kind: :set\nscene(:x) #{source}\n").scene_block_check
          nil
        rescue LoadError => e
          e.message.sub(/\A\(graph document\):\d+: /, '')
        end

        # Parses a one-scene document made by .scene_block_problem and
        # checks its block (raises LoadError).
        def scene_block_check
          node = parse.statements.body[1]
          raise LoadError, 'not a scene block' unless node.is_a?(Prism::CallNode) && node.block.is_a?(Prism::BlockNode)
          scene_proc(node.block, Scope.new)
        end

        # Builds a flow's steps from +body+ (the statements of a `flow do`,
        # `repeat n do`, or pick option block) on Form::Builder +builder+:
        # sections and the steps repeat, fill, label, goto, and pick, with
        # values only (goto Procs are code).
        def walk_flow(body, builder, scope)
          (body&.body || []).each do |s|
            unless s.is_a?(Prism::CallNode) && s.receiver.nil?
              raise error(s, 'a flow holds sections and steps (verse 8, repeat 2 do ... end, label, goto, pick, fill)')
            end
            name = s.name
            args, kwargs = call_args(s, scope)
            @calls += 1
            if (args + kwargs.values).any? { |a| a.is_a?(Proc) }
              raise error(s, "#{name} takes values in a set document (goto Procs are code)")
            end
            b = s.block
            raise error(b, 'flow blocks are literal blocks') if b && !b.is_a?(Prism::BlockNode)
            if name.to_s.start_with?('__') || (BasicObject.public_instance_methods.include?(name) && name != :!)
              raise error(s, "#{name} can't be a section name")
            end

            begin
              case name
              when :repeat
                raise error(s, 'repeat takes a block of sections') unless b && b.parameters.nil?
                builder.repeat(*args, **kwargs) { walk_flow(b.body, builder, scope) }
              when :pick
                if b
                  params, = block_params(b)
                  raise error(b, 'a pick block takes one parameter (pick do |p| p.option(2) { ... } end)') unless params.length == 1
                  builder.pick(*args, **kwargs) { |opts| walk_options(b.body, params[0], opts, builder, scope) }
                else
                  builder.pick(*args, **kwargs)
                end
              else
                raise error(b, "#{name} takes no block") if b
                FLOW_CALL.bind_call(builder, name, *args, **old_tempo_values(kwargs))
              end
            rescue GraphIO::LoadError
              raise
            rescue StandardError, NoMethodError => e
              raise error(s, "#{name}: #{e.message}")
            end
          end
          nil
        end

        # A pick block's `p.option(weight) { sections }` lines.
        def walk_options(body, param, opts, builder, scope)
          (body&.body || []).each do |s|
            ok = s.is_a?(Prism::CallNode) && s.name == :option &&
              (s.receiver.is_a?(Prism::LocalVariableReadNode) && s.receiver.name == param || s.receiver.is_a?(Prism::ItLocalVariableReadNode) && param == :it)
            raise error(s, "a pick block holds #{param}.option(weight) { sections } lines") unless ok
            args, kwargs = call_args(s, scope)
            b = s.block
            raise error(s, 'option takes a literal block') if b && !(b.is_a?(Prism::BlockNode) && b.parameters.nil?)
            if b
              opts.option(*args, **kwargs) { walk_flow(b.body, builder, scope) }
            else
              opts.option(*args, **kwargs)
            end
          end
        end

        # Calls a flow step or section by name on a Form::Builder (a
        # BasicObject, which has no public_send of its own).
        FLOW_CALL = Kernel.instance_method(:public_send)

        private

        # The node for a use of param +name+: a new Constant named after it
        # (see #bind_params), or the knob of a `knob` line.
        def knob(name)
          return @bound[name] if @bound&.key?(name)
          return @knob_nodes[name][0] if @document.params[name][:knob]

          # (a param's unit rides on its Constant: `param :fenv, ..., unit: "oct"`
          # moves a map node's cable in pitch; GraphNode::MapNode.curve_of)
          unit = @document.params[name][:unit]
          c = (unit ? @knobs[name].constant(unit: unit) : @knobs[name].constant).named(name.to_s)
          c.param_of = @document # (a named bg player's knob may take it over: TrackKnobs.follow_params)
          (@knob_nodes[name] ||= []) << c
          c
        end

        ### Evaluation

        def eval_node(node, scope)
          case node
          when Prism::IntegerNode
            check_integer(node, node.value)
          when Prism::FloatNode, Prism::RationalNode, Prism::ImaginaryNode
            node.value
          when Prism::StringNode
            # Registered, so library file readers keep it inside the
            # document's directory (FileGuard)
            FileGuard.register(node.unescaped.dup, file_context)
          when Prism::SymbolNode
            node.unescaped.to_sym
          when Prism::NilNode then nil
          when Prism::TrueNode then true
          when Prism::FalseNode then false
          when Prism::ArrayNode
            node.elements.map { |e| eval_node(e, scope) }
          when Prism::HashNode, Prism::KeywordHashNode
            node.elements.to_h { |el| [eval_node(el.key, scope), eval_node(el.value, scope)] }
          when Prism::RangeNode
            b = node.left && eval_node(node.left, scope)
            e = node.right && eval_node(node.right, scope)
            Range.new(b, e, node.exclude_end?)
          when Prism::ParenthesesNode
            eval_statements(node.body, scope)
          when Prism::StatementsNode
            eval_statements(node, scope)
          when Prism::LocalVariableWriteNode
            raise error(node, "#{node.name} is an input or param and can't be assigned") if bound?(node.name)
            v = scope.up(node.depth).vars[node.name] = eval_node(node.value, scope)
            Comments.note(v, @note_comments[node]) if @note_comments&.key?(node)
            v
          when Prism::LocalVariableReadNode
            s = scope.up(node.depth)
            raise error(node, "#{node.name} is used before it is assigned") unless s.vars.key?(node.name)
            s.vars[node.name]
          when Prism::ItLocalVariableReadNode
            # (the innermost block written with `it` binds it)
            raise error(node, 'it is used outside a block') unless scope.key?(:it)
            scope[:it]
          when Prism::ConstantReadNode, Prism::ConstantPathNode
            constant(node)
          when Prism::CallNode
            v = eval_call(node, scope)
            say_new_shimmer(v) if @old_shimmer && v.is_a?(Library::Entry)
            if @note_comments
              Comments.note(v, @note_comments[node]) if @note_comments.key?(node)
              Comments.args(v, @arg_comments[node]) if @arg_comments.key?(node)
            end
            v
          when Prism::LambdaNode
            # (a track's effect blocks build graphs: #fx_lambdas)
            @fx_lambdas&.include?(node) ? build_proc(node, scope, lambda: true) : runtime_proc(node, scope, lambda: true)
          else
            raise error(node, "#{node.class.name.split('::').last.delete_suffix('Node')} isn't allowed in graph documents")
          end
        end

        def eval_statements(node, scope)
          return nil if node.nil?
          result = nil
          node.body.each { |s| result = eval_node(s, scope) }
          result
        end

        def check_integer(node, v)
          if v.bit_length > 64
            raise error(node, "the number #{v.to_s[0, 20]}... is too large (#{v.bit_length} bits; the limit is 64)")
          end
          v
        end

        def constant(node)
          text = node.slice
          # (a header line has values, notes too: `knob :cut, (C2..C4).at(200.hz)`)
          v = !@header || MB::Sound::Note.name?(text.to_sym) ? Registry.constant(text) : Registry::VALUE_CONSTANTS[text]
          return v unless v.nil?
          hint = GraphIO.suggest(text, Registry.constants.keys)
          raise error(node, "unknown constant #{text}#{hint} (documents may name the library's node, filter, and value classes, notes like A3, and Float::INFINITY)")
        end

        # True if +node+ names MB::Sound itself (`MB::Sound`, `::MB::Sound`).
        def sound_module?(node)
          (node.is_a?(Prism::ConstantPathNode) || node.is_a?(Prism::ConstantReadNode)) && node.slice.delete_prefix('::') == 'MB::Sound'
        end

        def bound?(name)
          @inputs&.key?(name) || @knobs&.key?(name)
        end

        # What may be called on `track` in a wire line: what a voice's Notes
        # and the nodes made from it take.
        def voice_names
          @voice_names ||= MB::Sound.seq(60).notes.then { |v| [v, v.hz, v.hz.lfo, v.velocity].map { |n| Registry.names_for(n).to_set }.reduce(:|) }
        end

        # A call: a value method, a DSL call through the registry, or a
        # name bound to an input or param.
        def eval_call(node, scope)
          name = node.name

          if node.receiver.nil?
            if node.variable_call?
              if (bs = scope.binding_scope(name))
                return bs.bindings[name]
              end
              return @inputs[name] if @inputs&.key?(name)
              return knob(name) if @knobs&.key?(name)
            end
            return complex(node, scope) if name == :Complex
            return rack_reference(node, scope) if name == :rack && node.block.nil? && node.arguments&.arguments&.length == 1 && node.arguments.arguments[0].is_a?(Prism::SymbolNode)
            return named_proc(node, scope) if name == :named_proc
            return bus_reader(node, scope) if name == :bus
            return drawn_seed(node, scope) if name == :drawn_seed
            # (`track.hz.lfo` in a wire line: the voice; containers trial)
            return Session::Container::PerVoice.new if name == :track && node.variable_call? && Session::Container::Run.enabled
            # knob(:"bass/resonance") reads a knob the header defined whose name
            # isn't a Ruby identifier (as a bare name reads the others)
            if name == :knob && !@header && !MB::Sound::Rack.application && node.block.nil? && (a = node.arguments&.arguments)&.length == 1 && a[0].is_a?(Prism::SymbolNode) && @knobs&.key?(a[0].unescaped.to_sym)
              return knob(a[0].unescaped.to_sym)
            end
            # (knob inside a rack's block is the rack's own knob: RackMethods#rack_knob)
            if Document::HEADER.include?(name) && !(name == :knob && MB::Sound::Rack.application)
              raise error(node, "#{name} belongs in the header, before the graph")
            end
            if @header
              raise error(node, "the header holds values only (#{name} isn't one)")
            end
            implicit = scope.implicit_self
            if implicit && Registry.allowed?(implicit, name)
              receiver = implicit
            elsif !(Registry.top_level.include?(name) && MB::Sound.respond_to?(name))
              if node.variable_call?
                known = scope.names + (@inputs&.keys || []) + (@knobs&.keys || [])
                hint = GraphIO.suggest(name, known + Registry.top_level.to_a)
                raise error(node, "undefined name #{name}#{hint}#{" (the document's inputs: #{@document.inputs.join(', ')})" unless @document.inputs.empty?}")
              end
              hint = GraphIO.suggest(name, Registry.top_level.to_a + (implicit ? Registry.names_for(implicit).to_a : []))
              raise error(node, "#{name} isn't a graph method#{hint}")
            else
              receiver = MB::Sound
            end
          elsif sound_module?(node.receiver)
            # MB::Sound.noise is the top-level noise (console code written
            # out in full, as fits print kit voices; fit-patch-2)
            raise error(node, "the header holds values only (#{name} isn't one)") if @header
            unless Registry.top_level.include?(name) && MB::Sound.respond_to?(name)
              raise error(node, "#{name} isn't a graph method of MB::Sound#{GraphIO.suggest(name, Registry.top_level.to_a)}")
            end
            receiver = MB::Sound
          else
            receiver = eval_node(node.receiver, scope)
            if @header && !receiver.is_a?(Numeric) && !(receiver.is_a?(Range) && name == :at)
              raise error(node, "the header holds values only (#{name} isn't one)")
            end
            if @old_names && receiver.is_a?(Library::Heads::Query) && (moved = Library::Heads.renamed_word(receiver, name))
              receiver, name = moved
            end
            unless Session::Container::PerVoice === receiver ? voice_names.include?(name) : Registry.allowed?(receiver, name)
              names = Registry.names_for(receiver)
              hint = GraphIO.suggest(name, names.to_a)
              hint = "#{Library::Heads.renamed_hint(receiver.kind, name)}#{hint}" if receiver.is_a?(Library::Heads::Query)
              raise error(node, "#{name} isn't a graph method of #{describe(receiver)}#{hint}")
            end
          end

          args, kwargs = call_args(node, scope)
          block = call_block(node, scope)
          if receiver.equal?(MB::Sound) && Rack::CONSTRUCTORS.include?(name) && args[0].is_a?(Symbol) && block
            return define_named_rack(node, receiver, name, args, kwargs, block)
          end
          check_limits(node, receiver, name, args, kwargs)
          check_file(node, name, args) if Registry::FILE_METHODS.include?(name)
          drawn = kwargs[:seed].is_a?(DrawnSeed) ? kwargs.delete(:seed) : nil
          if (args + kwargs.values).any?(DrawnSeed)
            raise error(node, 'drawn_seed(n) goes only in seed:')
          end
          if @fresh_seeds && (drawn || !@seed_marks)
            # seeds: :fresh draws new random seeds instead of the ones the
            # save drew (all seeds in documents that don't mark them)
            kwargs.delete(:seed)
            drawn = nil
          elsif drawn
            kwargs[:seed] = drawn.seed
          end

          args, kwargs = old_db_arguments(receiver, name, args, kwargs) if @old_db
          args, kwargs = old_midi_arguments(receiver, name, args, kwargs) if @old_midi
          if @old_tween
            kwargs = old_tween_arguments(receiver, name, kwargs)
            kwargs = old_hot_arguments(args, kwargs) if %i[master mastering].include?(name) && !receiver.equal?(MB::Sound)
          end
          kwargs = old_ends_arguments(receiver, name, args, kwargs) if @old_ends
          kwargs = old_dc_arguments(receiver, name, args, kwargs) if @old_dc
          kwargs = old_shimmer_arguments(name, args, kwargs) if @old_shimmer
          kwargs = old_release_arguments(receiver, name, kwargs) if @old_release
          kwargs = old_drive_arguments(name, kwargs) if @old_drive
          args, kwargs = old_legato_arguments(receiver, name, args, kwargs) if @old_legato
          kwargs = old_mix_arguments(receiver, name, kwargs) if @legacy_paths
          # (before format 38 `lp4(800, quality: 4)` was saved with its cell's
          # resonance: beside it, the same setting twice, which lp4 refuses)
          kwargs = kwargs.except(:quality) if @old_routes && kwargs.key?(:quality) && kwargs.key?(:resonance)
          args, kwargs = misprinted(node, receiver, name, args, kwargs) if @document&.kind == :set
          # (before format 6, clip shift was rotate's alias)
          name = :rotate if @old_shift && name == :shift && receiver.is_a?(Sequence::Clip)

          begin
            # Documents load without the dynamics "above full scale"
            # warnings, and keep delay(seconds:) loading, so loading them
            # doesn't warn
            result = Decibels.quietly do
              GraphNode::DelayMethods.quiet_seconds do
                if drawn
                  # Recorded as drawn, so saving the graph again marks it again
                  GraphNode::Recipe.given_drawn_seed(drawn.seed) { receiver.public_send(name, *args, **kwargs, &block) }
                else
                  receiver.public_send(name, *args, **kwargs, &block)
                end
              end
            end
          rescue GraphIO::FileError => e
            raise error(node, e.message)
          rescue GraphIO::LoadError
            raise
          rescue StandardError => e
            raise error(node, "#{name} raised #{e.class}: #{e.message}")
          end
          result = result.legato(:touching) if @old_legato && name == :acid_env && result.is_a?(MB::Sound::Envelope)
          check_result(node, result) if receiver.is_a?(Numeric) || result.is_a?(Integer)
          # (before format 12 a scale without a root was the session key's
          # root when loaded, a fixed scale; gen-ux-1)
          result = result.with_root(result.root) if @old_scales && name == :scale && result.is_a?(Scale) && result.follows_key?
          result
        end

        # Calls whose MIDI channel arguments documents before format 16
        # wrote counted from 0: channel filters on streams, Notes, and clips
        # (positional), and +channel:+ of these methods.  midi_out came
        # after channels counted from 1, so it is not here.
        OLD_MIDI_FILTERS = %i[channel rechannel to_channel].freeze
        OLD_MIDI_CHANNEL_KWARGS = %i[stream cc to_midi midi_clip note_stats].freeze

        # Arguments for a call in a document older than format 16, whose
        # 0-based MIDI channels become the 1-based ones they meant
        # (MIDI::Channel).
        # Keywords for a `tween` call in a document older than format 17,
        # when tweens looped unless given `loop: false`: `loop: true` where
        # it gave no `loop:` (so it plays as it did, and saves again with
        # the flag).
        def old_tween_arguments(receiver, name, kwargs)
          return kwargs unless name == :tween && receiver.equal?(MB::Sound) && !kwargs.key?(:loop)
          kwargs.merge(loop: true)
        end

        # Keywords for a call making a sampler instrument in a document
        # older than format 19, when instruments kept their voices until
        # their samples ended unless given `ends: :envelope`: `ends: :sample`
        # where it gave no `ends:` (so it plays as it did, and saves again
        # with it).  sf2 with only a path is the font, not an instrument.
        def old_ends_arguments(receiver, name, args, kwargs)
          return kwargs if kwargs.key?(:ends)
          made = if receiver.equal?(MB::Sound)
                   name == :sfz || (OLD_ENDS_FONTS.include?(name) && (args.length > 1 || !kwargs.empty?))
                 else
                   receiver.equal?(Sampler::Instrument) && OLD_ENDS_CLASS_METHODS.include?(name)
                 end
          made ? kwargs.merge(ends: :sample) : kwargs
        end
        OLD_ENDS_FONTS = %i[sf2 soundfont].freeze

        # Keywords for a call making a SoundFont instrument in a document
        # older than format 22, when its summed voices kept the samples' DC:
        # `dc: :keep` where it gave no `dc:` (so it plays as it did, and
        # saves again with it).  sf2 with only a path is the font, not an
        # instrument (as for #old_ends_arguments).
        def old_dc_arguments(receiver, name, args, kwargs)
          return kwargs if kwargs.key?(:dc)
          made = receiver.equal?(MB::Sound) && OLD_ENDS_FONTS.include?(name) && (args.length > 1 || !kwargs.empty?)
          made ? kwargs.merge(dc: :keep) : kwargs
        end
        OLD_ENDS_CLASS_METHODS = %i[new layered].freeze

        # Keywords for `reverb(:shimmer)` in a document older than format 48,
        # when the preset's octaves went round in its loops: its settings of
        # then where the call gave none (so it plays as it did, and saves
        # again with them).
        def old_shimmer_arguments(name, args, kwargs)
          return kwargs unless name == :reverb && args[0] == :shimmer
          kwargs.merge(GraphNode::Reverb::OLD_SHIMMER) { |_, given, _| given }
        end

        # `L.fx.shimmer` in such a document has no place for settings: it is
        # the new one, and this says how to have the old.
        def say_new_shimmer(entry)
          return if @said_shimmer || entry.family != :reverb || entry.name != :shimmer || entry.settings[:shimmer_mode] != :spectral
          @said_shimmer = true
          say_legacy("L.fx.shimmer makes its octaves once now, before the reverb; as it was: " \
                     "->(s) { s.reverb(:shimmer, #{GraphNode::Reverb::OLD_SHIMMER.map { |k, v| "#{k}: #{v.inspect}" }.join(', ')}) }")
        end

        # Keywords for a Sample's #instrument in a document older than
        # format 24, when each note played the sample to its end:
        # `one_shot: true` where it gave no `one_shot:` (so it plays as it
        # did, and saves again with it).
        def old_release_arguments(receiver, name, kwargs)
          return kwargs unless name == :instrument && receiver.is_a?(Sample) && !kwargs.key?(:one_shot) && !kwargs.key?(:release)
          kwargs.merge(one_shot: true)
        end

        # Keywords for an lp4 or diode call in a document older than format
        # 46, when a drive saturated before the filter unless given a
        # `drive_mode:`: `drive_mode: :input` where it gave none and has a
        # drive (so it plays as it did, and saves again with it); without
        # one the modes sound alike.  A set's tracks keep the mode for every
        # filter, since its drive may be turned (Session::Container
        # #drive_mode).
        def old_drive_arguments(name, kwargs)
          return kwargs if !OLD_DRIVE_CALLS.include?(name) || kwargs[:drive_mode]
          return kwargs unless kwargs[:drive] || kwargs[:self_oscillate]
          kwargs.merge(drive_mode: :input)
        end
        OLD_DRIVE_CALLS = %i[lp4 four_pole lowpass4 diode diode_ladder].freeze

        # Arguments for a call making an envelope legato in a document older
        # than format 49, when that held through touching notes as through
        # overlapping ones: `:touching`, which does now (so it plays as it
        # did, and saves again with it).  (#acid_env, legato without a word
        # for it, gets it after the call.)
        def old_legato_arguments(receiver, name, args, kwargs)
          if name == :legato && receiver.is_a?(MB::Sound::Envelope)
            args = [:touching] if args.empty? || args == [true]
          elsif kwargs[:legato] == true && ENV_CALLS.include?(name)
            kwargs = kwargs.merge(legato: :touching)
          elsif name == :with && receiver.is_a?(MB::Sound::Library::Entry)
            kwargs = old_legato_with(kwargs)
          end
          [args, kwargs]
        end

        # A library sound's `with` settings, each envelope's `legato: true` as
        # #old_legato_arguments has it.
        def old_legato_with(settings, at = nil)
          settings.to_h { |k, v|
            path = at ? "#{at}/#{k}" : k.to_s
            [k, v.is_a?(Hash) ? old_legato_with(v, path) : v == true && Loader.old_legato_path?(path) ? :touching : v]
          }
        end

        # Whether knob path +path+ is an envelope's legato: not a glide's,
        # whose true was always the overlapping notes, nor a synth's.
        def self.old_legato_path?(path) = path.to_s.match?(%r{/legato\z}) && !path.to_s.match?(%r{(\A|/)(glide|synth)(\[\d+\])?/legato\z})
        ENV_CALLS = %i[env amp_env fm_env filter_env filt_env adsr].freeze

        # Arguments for call +name+ of +receiver+ where a set saved before
        # filter-type-save-1 (2026-12-23) printed them wrong: a number of the
        # node's at the argument where another call takes it
        # (GraphNode::Declared's place), over or beside what the code gave.
        # Only forms that no call takes as meant are changed.  What the text
        # still says loads as it was, without a word; what it lost is a
        # warning (#lost).
        def misprinted(node, receiver, name, args, kwargs)
          case name
          when :filter then misprinted_filter(node, args, kwargs)
          when :lp4, :four_pole, :lowpass4, :diode, :diode_ladder
            # (its resonance beside the quality: that said it)
            [args, kwargs[:quality] && kwargs[:resonance] ? kwargs.except(:quality) : kwargs]
          when :env, :amp_env, :fm_env, :filter_env, :adsr
            # (a drum hit's env is `env(decay, attack:)`)
            return [args, kwargs] if receiver.is_a?(Drums::Hit)
            # (`amp_env(0.005, 0.2, nil, 0.5, release: 0.5)`: the first is
            # what the envelope was set to)
            twice = ENV_ARGUMENTS.each_with_index.filter_map { |k, i| k if !args[i].nil? && !args[i].is_a?(Array) && kwargs.key?(k) }
            args = args.each_with_index.map { |v, i| said_as(v, kwargs[ENV_ARGUMENTS[i]]) }
            [args, twice.empty? ? kwargs : kwargs.except(*twice)]
          when :acid_env
            # (`acid_env(0.003, nil, 0.0, 0.02, decay: 0.3)`: it takes keywords)
            said = ENV_ARGUMENTS.zip(args).to_h.compact
            sustain = said.delete(:sustain)
            lost(node, "acid_env takes no sustain, so this one plays without the one it was set to, #{RubyValue.text(sustain)}: turn its sustain knob there again") if sustain.is_a?(Numeric) && sustain != 0
            [[], kwargs.merge(said.to_h { |k, v| [k, said_as(v, kwargs[k])] })]
          when :then
            # (a rack ending in a filter: `then(900.0, resonance: 0.3) { ... }`,
            # whose block says them, but for what was set since)
            given = args.map { |v| RubyValue.text(v) } + kwargs.map { |k, v| "#{k}: #{RubyValue.text(v)}" }
            inside = node.block&.slice.to_s
            unless given.empty? || (kwargs.empty? && args.all? { |v| v.is_a?(Numeric) && inside.match?(/(?<![\d.])#{Regexp.escape(RubyValue.text(v).delete_suffix('.0'))}(?!\d)/) })
              lost(node, "a bug wrote settings of the rack's last filter here, where they can't be read: it plays as the rack has it, not #{given.join(', ')}; where that differs, turn its knobs there again")
            end
            [[], {}]
          when *SCANLESS
            # (`saw(scan: 0.4).wavetable(:basic, scan: 0.4)`: the
            # wavetable's, given to it)
            return [args, kwargs] unless kwargs.key?(:scan)
            (@scans ||= {}.compare_by_identity)[node] = kwargs[:scan]
            [args, kwargs.except(:scan)]
          when :wavetable
            scan = @scans && node.receiver && @scans.delete(node.receiver)
            [args, scan ? kwargs.merge(scan: scan) : kwargs]
          when :[]
            misprinted_channel(node, receiver, args, kwargs)
          else [args, kwargs]
          end
        end
        ENV_ARGUMENTS = %i[attack decay sustain release].freeze
        # (waves, which take no scan:)
        SCANLESS = %i[tone lfo sine triangle square saw ramp pulse].freeze

        # Number +v+ as the code said the setting (+was+): a tempo length's
        # cell holds whole notes.
        def said_as(v, was)
          v.is_a?(Numeric) && was.is_a?(MB::Sound::Sequence::Duration) ? Session::Container.length(v) : v
        end

        # See #misprinted: the cutoff over the type, `filter(900.0, cutoff:
        # 900)` for `filter(:lp4, cutoff: 900)`.  A slope says the type was
        # :lowpass; any other is lost, and the filter plays a plain lowpass.
        # (A cutoff that is a node was never printed so: `filter(800,
        # cutoff: lfo)` is code someone wrote.)
        def misprinted_filter(node, args, kwargs)
          kwargs = kwargs.except(:quality) if kwargs[:quality] && kwargs[:resonance]
          cutoff = kwargs[:cutoff]
          number = cutoff.is_a?(Numeric) || (cutoff.is_a?(Pitch) && !cutoff.is_a?(Tone) && cutoff.constant?)
          typeless = args.length == 1 && args[0].is_a?(Float) && (number || (!kwargs.key?(:cutoff) && (kwargs[:resonance] || kwargs[:drive])))
          drive = kwargs[:drive]
          # (an updated drive, printed where filter takes none)
          kwargs = kwargs.except(:drive)
          if typeless
            # (the number over the type is what the cutoff was set to)
            kwargs = kwargs.merge(cutoff: args[0]) unless cutoff == args[0]
            args = [:lowpass]
            unless kwargs.key?(:slope)
              lost(node, "a bug lost this filter's type when the set was saved (it was one of #{GraphNode::FilterMethods::FOUR_POLE_TYPES.map(&:inspect).join(', ')})" \
                         "#{" and its drive, #{RubyValue.text(drive)}" if drive}.  It plays a plain lowpass at #{RubyValue.text(kwargs[:cutoff])} now#{turned_filter_note}; " \
                         "give the type again in its code: filter(:type, cutoff: #{RubyValue.text(kwargs[:cutoff])}, ...)")
              return [args, kwargs]
            end
          end
          lost(node, "filter takes no drive:, so this filter's plays without the drive it was set to, #{RubyValue.text(drive)}: turn its drive knob there again") if drive
          [args, kwargs]
        end

        # What a set's knob lines hold for its filters made by type, which a
        # filter without its type doesn't read, as a clause for #misprinted_filter.
        def turned_filter_note
          names = (@knobs || {}).keys.select { |k| k.to_s.match?(%r{/filter(\[\d+\])?/(cutoff|resonance|drive)\z}) }
          names.empty? ? '' : ", without the values turned on it (of #{names.map(&:inspect).join(', ')})"
        end

        # See #misprinted: a channel of a bundle by its cutoff, `[900]` for
        # `[1]` (`.left` and `.right` too), past any channel it has.
        def misprinted_channel(node, receiver, args, kwargs)
          return [args, kwargs] unless receiver.is_a?(GraphNode::Channels) && args[0].is_a?(Numeric)
          interval = args.length == 2 && args[1].is_a?(Interval)
          return [args, kwargs] unless interval || (args.length == 1 && (args[0].is_a?(Float) || args[0] >= receiver.channel_count))

          lost(node, "a bug wrote a setting's value over which channel this was when the set was saved.  It plays the first now, that setting as its code has it; give the channel again in its code: [0], or [1] for the right")
          [[0], {}]
        end

        # Warns that a document lost something its text can't give back
        # (+text+), once for each call however often it builds.
        def lost(node, text)
          at = node.message_loc
          return unless (@lost ||= Set.new).add?(at.start_offset)
          call = node.slice.byteslice((at.start_offset - node.location.start_offset)..).lines.first.strip
          warn "#{@label}:#{at.start_line}: warning: #{call.length > 70 ? "#{call[0, 67]}..." : call}: #{text}"
        end

        # Keywords for a :hot mastering call (`master :hot`, `mix.master(:hot)`)
        # in a document older than format 17, when :hot's softclipper sat at
        # full scale: `clip_limit: 0.db` where it gave none (the preset's
        # is 3 dB since; fixes-21), so it plays and saves as it did.
        def old_hot_arguments(args, kwargs)
          return kwargs unless args.first == :hot && !kwargs.key?(:clip_limit)
          kwargs.merge(clip_limit: 0.db)
        end

        def old_midi_arguments(receiver, name, args, kwargs)
          if OLD_MIDI_FILTERS.include?(name) && !args.empty? && (receiver.is_a?(MIDI::Stream) || receiver.is_a?(MB::Sound::Notes) || receiver.is_a?(Sequence::Clip))
            args = [old_midi_shift(args[0]), *args.drop(1)]
          end
          if OLD_MIDI_CHANNEL_KWARGS.include?(name) && kwargs.key?(:channel)
            kwargs = kwargs.merge(channel: old_midi_shift(kwargs[:channel]))
          end
          [args, kwargs]
        end

        # A 0-based channel (Integer, Array, or Range) counted from 1;
        # other values stay as they are (and raise where they're used).
        def old_midi_shift(c)
          case c
          when Integer then c + 1
          when Array then c.map { |x| old_midi_shift(x) }
          when Range then (c.begin.is_a?(Integer) && c.end.is_a?(Integer)) ? Range.new(c.begin + 1, c.end + 1, c.exclude_end?) : c
          else c
          end
        end

        # Arguments for a call in a document older than format 3, whose
        # bare dB values become the Decibels they meant (OldDecibels), with
        # one warning per document.
        def old_db_arguments(receiver, name, args, kwargs)
          args, kwargs, changed = OldDecibels.convert(receiver, name, args, kwargs)
          if changed && !@old_db_warned
            @old_db_warned = true
            warn "#{@label}: warning: format #{@document.format} document: bare dB values (like makeup: 9 or accent: 6) are read as dB, as when it was saved; " \
              "save it again to write them as 9.db (bare numbers are linear gains since format #{GraphIO::FORMAT})"
          end
          [args, kwargs]
        end

        def call_args(node, scope)
          return meta_args(node) if META_CALLS.include?(node.name)
          args = []
          kwargs = {}
          (node.arguments&.arguments || []).each do |a|
            if a.is_a?(Prism::KeywordHashNode)
              a.elements.each do |el|
                key = eval_node(el.key, scope)
                # (a `meta:` keyword anywhere, e.g. a library line's or
                # Sample[..., meta: {...}]: metadata, read as plain values)
                kwargs[key] = key == :meta ? meta_literal(el.value) : eval_node(el.value, scope)
              end
            elsif a.is_a?(Prism::BlockArgumentNode)
              raise error(a, 'block arguments go last') # Prism keeps &blk in #block
            else
              args << eval_node(a, scope)
            end
          end
          [args, kwargs]
        end

        # Calls whose arguments are metadata (Meta::Carrier#with_meta and
        # #note, the set documents' `meta` lines): read as plain values from
        # the syntax tree (Meta.literal), never evaluated, so nothing in
        # them can build, call, or read anything (metadata-2: metadata
        # never acts as data).
        META_CALLS = %i[with_meta note meta].freeze

        # The arguments of metadata call +node+ (see META_CALLS), as
        # call_args returns them.
        def meta_args(node)
          args = []
          kwargs = {}
          check_meta_size(node.arguments) if node.arguments
          (node.arguments&.arguments || []).each do |a|
            if a.is_a?(Prism::KeywordHashNode)
              a.elements.each do |el|
                raise error(el, "#{node.name} takes plain values (no ** in its arguments)") unless el.is_a?(Prism::AssocNode)
                kwargs[meta_value(el.key)] = meta_value(el.value)
              end
            elsif a.is_a?(Prism::BlockArgumentNode)
              raise error(a, "#{node.name} takes no block")
            else
              args << meta_value(a)
            end
          end
          [args, kwargs]
        end

        # The plain value of metadata syntax +node+, within the size limit.
        def meta_literal(node)
          check_meta_size(node)
          meta_value(node)
        end

        def meta_value(node)
          MB::Sound::Meta.literal(node)
        rescue ArgumentError => e
          raise error(node, "metadata holds plain values only, written out (numbers, Strings, Symbols, true, false, nil, Arrays, Hashes): #{e.message.sub(/\Ametadata text holds plain values only ?/, '')}")
        end

        def check_meta_size(node)
          n = node.location.length
          return if n <= @limits[:meta_bytes]
          raise error(node, "metadata of #{n} bytes is over the limit of #{@limits[:meta_bytes]} (GraphIO::LIMITS[:meta_bytes])")
        end

        # The block for a call: a build block (walked per call), a runtime
        # block (safe subset, or trusted code), or &named_proc(:name).
        def call_block(node, scope)
          b = node.block
          return nil if b.nil?

          if b.is_a?(Prism::BlockArgumentNode)
            raise error(b, 'a block argument needs a value (&named_proc(:name))') unless b.expression
            pr = eval_node(b.expression, scope)
            # A rack applied with then(&rack) (MB::Sound::Rack#to_proc)
            pr = pr.to_proc if pr.is_a?(MB::Sound::Rack)
            raise error(b, "a block argument must be a proc or a rack (got #{describe(pr)})") unless pr.is_a?(Proc)
            return pr
          end

          if Registry::BUILD_BLOCKS.include?(node.name)
            build_proc(b, scope)
          else
            runtime_proc(b, scope, lambda: false, call_name: node.name)
          end
        end

        # Proc#parameters for a loaded block's positional +names+ (see
        # #block_params), as Ruby gives them for the written block: a block
        # written with `it` has one unnamed parameter ([[:opt]]), so it
        # prints back as `it` (RubyWriter#block_params).
        def self.proc_params(names, type)
          return [[type]] if names == [:it]
          names.map { |n| [type, n] }
        end

        # Block parameter names (required, optional without defaults
        # aren't allowed, a rest parameter is).
        def block_params(b, keywords: false)
          params = b.parameters
          return [[], nil, []] if params.nil?
          # Implicit parameters (fx-recipes-1, the maintainer's "as
          # written"): `it` binds :it (read by ItLocalVariableReadNode),
          # `_1`, `_2` bind :_1, :_2 (plain local reads)
          return [[:it], nil, []] if params.is_a?(Prism::ItParametersNode)
          return [(1..params.maximum).map { |i| :"_#{i}" }, nil, []] if params.is_a?(Prism::NumberedParametersNode)
          list = params.is_a?(Prism::BlockParametersNode) ? params.parameters : params
          return [[], nil, []] if list.nil?
          unless list.optionals.empty? && list.posts.empty? && (keywords || list.keywords.empty?) && list.keyword_rest.nil? && list.block.nil?
            raise error(b, "block parameters may only be plain names (|v, i|)#{', keywords (|sig, side:|),' if keywords} and a *rest")
          end
          names = list.requireds.map { |r|
            raise error(r, 'destructuring block parameters aren\'t allowed') unless r.is_a?(Prism::RequiredParameterNode)
            r.name
          }
          rest = list.rest&.name
          # Keywords of build blocks (a rack's ports): [name, default node or nil]
          kws = list.keywords.map { |k| [k.name, k.respond_to?(:value) ? k.value : nil] }
          [names, rest, kws]
        end

        # A build block: a proc that walks the block's body for each call,
        # with its parameters bound in a new scope.  It answers arity,
        # parameters, and lambda? like the literal block, and gives the
        # recorder its locals (GraphNode::Recipe.trace_locals).
        #
        # With +lambda+ (a track's effect block, #fx_lambdas), the proc
        # answers lambda? and Proc#parameters as the written lambda does
        # (required parameters), so it saves again as a lambda.
        def build_proc(b, outer, lambda: false)
          names, rest, kws = block_params(b, keywords: true)
          loader = self
          count = names.length
          last = nil
          pr = proc do |*args, **kw|
            args = args[0] if count > 1 && args.length == 1 && args[0].is_a?(Array)
            # A set's patches build again long after the load: each build
            # gets the limits afresh
            loader.fresh_limits! if loader.loaded?
            scope = Scope.new(outer)
            # Run with instance_exec (a drum kit's parameterless blocks):
            # receiverless calls go to that object first
            scope.implicit_self = self unless self.equal?(loader)
            names.each_with_index { |n, i| scope.vars[n] = args[i] }
            scope.vars[rest] = args[count..] || [] if rest
            kws.each do |k, default|
              if kw.key?(k)
                scope.vars[k] = kw[k]
              elsif default
                scope.vars[k] = loader.keyword_default(default, scope)
              else
                raise ArgumentError, "missing keyword: :#{k}"
              end
            end
            unknown = kw.keys - kws.map(&:first)
            raise ArgumentError, "unknown keyword#{'s' if unknown.length > 1}: #{unknown.map(&:inspect).join(', ')}" unless unknown.empty?
            last = scope
            # Blocks of documents before format 4 (set patches built when a
            # track launches, synth lanes built later) keep their sums'
            # first-input endings like the document's graph (see #load)
            if loader.old_ring?
              GraphNode::Mixer.with_ring(:first) { loader.walk_block(b.body, scope) }
            else
              loader.walk_block(b.body, scope)
            end
          end
          params = Loader.proc_params(names, lambda ? :req : :opt)
          params << [:rest, rest] if rest
          kws.each { |k, default| params << [default ? :key : :keyreq, k] }
          arity = rest ? -(count + 1) : count
          pr.define_singleton_method(:arity) { arity }
          pr.define_singleton_method(:parameters) { |**| params }
          pr.define_singleton_method(:lambda?) { lambda }
          source = b.slice
          pr.define_singleton_method(:graph_io_source) { source }
          pr.define_singleton_method(:graph_io_locals) { last ? last.vars.reject { |k, _| names.include?(k) || k == rest || kws.any? { |kk, _| kk == k } } : {} }
          pr
        end

        # A runtime block (or lambda value): checked against the safe
        # subset now, then interpreted each time it's called (while
        # sampling).  Outside the subset it needs trust: :code.
        def runtime_proc(b, outer, lambda:, call_name: nil)
          names, rest = block_params(b)
          source = lambda ? b.slice : b.slice
          problem = runtime_problem(b.body, Set.new(names + [rest].compact))
          if problem
            if @trust == :code
              return TrustedCode.block(source, lambda: lambda, path: @label, line: b.location.start_line)
            end
            raise error(problem[0], "the #{lambda ? 'lambda' : "#{call_name} block"} #{problem[1]}, outside the safe subset for runtime blocks " \
              '(arithmetic and math on its own parameters); register it with MB::Sound.named_proc(:name) { ... } and write ' \
              "&named_proc(:name), or load with trust: :code")
          end

          loader = self
          count = names.length
          body = b.body
          run = ->(args) {
            args = args[0] if !lambda && count > 1 && args.length == 1 && args[0].is_a?(Array)
            scope = Scope.new
            names.each_with_index { |n, i| scope.vars[n] = args[i] }
            scope.vars[rest] = args[count..] || [] if rest
            loader.run_runtime(body, scope)
          }
          pr = lambda ? ->(*args) { run.(args) } : proc { |*args| run.(args) }
          params = Loader.proc_params(names, lambda ? :req : :opt)
          params << [:rest, rest] if rest
          arity = rest ? -(count + 1) : count
          pr.define_singleton_method(:arity) { arity }
          pr.define_singleton_method(:parameters) { |**| params }
          pr.define_singleton_method(:lambda?) { lambda }
          pr.define_singleton_method(:graph_io_source) { source }
          pr
        end

        # Why +body+ is outside the runtime safe subset ([node, reason]),
        # or nil.  +locals+ are the block's parameters.
        def runtime_problem(body, locals)
          locals = locals.dup
          stack = [body].compact
          until stack.empty?
            n = stack.pop
            case n
            when Prism::StatementsNode, Prism::ParenthesesNode, Prism::ArgumentsNode, Prism::IntegerNode, Prism::FloatNode,
                 Prism::RationalNode, Prism::ImaginaryNode, Prism::NilNode, Prism::TrueNode, Prism::FalseNode,
                 Prism::SymbolNode, Prism::ArrayNode, Prism::RangeNode
            when Prism::LocalVariableWriteNode
              return [n, "assigns #{n.name} outside the block"] if n.depth > 0
              locals << n.name
            when Prism::LocalVariableReadNode
              return [n, "reads #{n.name} from the code around it"] if n.depth > 0
            when Prism::ItLocalVariableReadNode
            when Prism::ConstantReadNode, Prism::ConstantPathNode
              return [n, "names #{n.slice}"] unless Registry::RUNTIME_CONSTANTS.key?(n.slice) || Registry::VALUE_CONSTANTS.key?(n.slice)
              next
            when Prism::CallNode
              if n.receiver.nil?
                return [n, "calls #{n.name}"] unless n.name == :Complex
              elsif !Registry::RUNTIME.include?(n.name)
                return [n, "calls #{n.name}"]
              end
              return [n, "passes a block to #{n.name}"] if n.block
            else
              return [n, "uses #{n.class.name.split('::').last.delete_suffix('Node')}"]
            end
            stack.concat(n.compact_child_nodes)
          end
          nil
        end

        def complex(node, scope)
          args, kwargs = call_args(node, scope)
          raise error(node, 'Complex takes two numbers') unless kwargs.empty? && args.length.between?(1, 2) && args.all? { |a| a.is_a?(Numeric) && a.real? }
          Complex(*args)
        end

        # A seed drawn when the graph was saved (see GraphIO::FORMAT), for
        # seed: only.
        DrawnSeed = Struct.new(:seed)

        # seed: drawn_seed(n): a seed the save drew (GraphIO.dump marks
        # them), which seeds: :fresh leaves out.
        def drawn_seed(node, scope)
          args, kwargs = call_args(node, scope)
          unless kwargs.empty? && args.length == 1 && args[0].is_a?(Integer)
            raise error(node, 'drawn_seed takes an Integer (seed: drawn_seed(1234))')
          end
          DrawnSeed.new(args[0])
        end

        # &named_proc(:name): a block from GraphIO.procs.
        # bus(:drums) or bus(:drums, only: :kick): a node reading a bus or
        # track of the Session that plays the graph (GraphNode::BusTap).
        # Documents only read buses; defining one (a block, to:) is the
        # console's or a set's.
        def bus_reader(node, scope)
          raise error(node, 'documents read buses (bus(:name)); define them in the console or a set') if node.block
          args, kwargs = call_args(node, scope)
          only = kwargs.delete(:only)
          unless args.length == 1 && args[0].is_a?(Symbol) && kwargs.empty? && (only.nil? || only.is_a?(Symbol))
            raise error(node, 'bus takes a bus or track name and only: a node name (bus(:drums, only: :kick))')
          end
          check_limits(node, MB::Sound, :bus, args, {})
          GraphNode::BusTap.new(args[0], only: only, channels: Session.existing&.channels || 2).node
        end

        def named_proc(node, scope)
          args, = call_args(node, scope)
          name = args[0]
          raise error(node, 'named_proc takes a Symbol (named_proc(:square))') unless args.length == 1 && name.is_a?(Symbol)
          GraphIO.procs.fetch(name) {
            hint = GraphIO.suggest(name, GraphIO.procs.keys)
            raise error(node, "no named proc #{name.inspect}#{hint}; register it with MB::Sound.named_proc(#{name.inspect}) { |buf| ... } before loading")
          }
        end

        ### Limits

        def check_limits(node, receiver, name, args, kwargs)
          @calls += 1
          raise error(node, "the document makes more than #{@limits[:calls]} calls") if @calls > @limits[:calls]
          if @calls % 64 == 0 && Process.clock_gettime(Process::CLOCK_MONOTONIC) - @started > @limits[:build_seconds]
            raise error(node, "building took longer than #{@limits[:build_seconds]} seconds")
          end

          if receiver.is_a?(Array) && name == :* && args[0].is_a?(Integer) && receiver.length * args[0] > @limits[:steps]
            raise error(node, "an Array of #{receiver.length} repeated #{args[0]} times is longer than #{@limits[:steps]}")
          end
          if receiver.is_a?(Integer) && name == :** && args[0].is_a?(Integer) && receiver.abs > 1 && args[0] > 64
            raise error(node, "#{receiver} ** #{args[0]} is too large")
          end

          case name
          when :delay, :feedback_delay
            seconds(node, name, args[0]) if args[0]
            seconds(node, name, kwargs[:seconds]) if kwargs[:seconds]
            seconds(node, name, kwargs[:max_delay], 'max_delay:') if kwargs.key?(:max_delay)
          when :multitap, :multitap_delay
            args.each { |a| seconds(node, name, a) }
          when :with_buffer
            count(node, name, samples_of(args[0]), :buffer_samples)
          when :silence, :until
            seconds(node, name, args[0], nil, :render_seconds) if args[0]
          when :wavetable_of
            count(node, name, kwargs[:size], :wavetable_size) if kwargs.key?(:size)
          when :oversample
            count(node, name, args[0], :oversample) if args[0].is_a?(Numeric)
          when :resample
            count(node, name, args[0], :sample_rate) if args[0].is_a?(Numeric)
          when :synth
            count(node, name, kwargs[:voices], :voices) if kwargs.key?(:voices)
          when :new
            count(node, name, kwargs[:voices], :voices) if receiver.is_a?(Class) && receiver <= MB::Sound::Synth && kwargs.key?(:voices)
          when :unison, :swarm
            count(node, name, args[0], :copies) if args[0].is_a?(Numeric)
          when :bursts
            count(node, name, args[0], :copies) if receiver.is_a?(MB::Sound::Drums::Hit)
          when :melody, :motifs
            count(node, name, args[1], :steps) if receiver.equal?(MB::Sound)
          when :repeat, :loop, :ratchet, :roll, :every, :euclid, :grid, :*
            if receiver.is_a?(MB::Sound::Sequence::Clip) || receiver.is_a?(MB::Sound::Sequence::Seq) || name != :*
              args.each { |a| count(node, name, a, :repeats) if a.is_a?(Numeric) }
            end
          end
        end

        def count(node, name, value, key)
          return unless value.is_a?(Numeric)
          if value > @limits[key]
            raise error(node, "#{name}(#{value}) is over the limit of #{@limits[key]} (GraphIO::LIMITS[:#{key}])")
          end
        end

        def samples_of(v)
          v = v.value if v.is_a?(MB::Sound::Length::Samples)
          v
        end

        # Checks a time argument against the delay (or render) limit.
        def seconds(node, name, value, label = nil, key = :delay_seconds)
          s =
            case value
            when MB::Sound::Length::Samples
              value.value.is_a?(Numeric) ? value.value / 48000.0 : nil
            when MB::Sound::Length::Seconds
              value.value.is_a?(Numeric) ? value.value : nil
            when MB::Sound::Sequence::Duration
              # At the slowest tempo the transport allows
              value.whole_notes * 4 * 60.0 / MB::Sound::Sequence::TempoNode::SLOWEST_BPM
            when Numeric then value.real? ? value : nil
            end
          return unless s
          if s > @limits[key]
            raise error(node, "#{name}#{" #{label}" if label} of #{s.round(3)} seconds is over the limit of #{@limits[key]} (GraphIO::LIMITS[:#{key}])")
          end
        end

        def check_result(node, result)
          check_integer(node, result) if result.is_a?(Integer)
        end

        # Files: only relative names inside the document's directory (see
        # FileGuard, which also catches file names reaching other readers).
        def check_file(node, name, args)
          file = args[0]
          return unless file.is_a?(String)
          resolved = FileGuard.check(file, file_context, name.to_s)
          args[0] = resolved unless Registry::KEEP_NAME.include?(name)
        rescue GraphIO::FileError => e
          raise error(node, e.message)
        end

        # Where this document's file names point (see FileGuard).
        def file_context
          @file_context ||= FileGuard::Context.new(@base_dir, @label, @document)
        end

        ### Helpers

        def graph_array?(v)
          v.is_a?(Array) && !v.empty? && v.all? { |x| GraphNode::Recipe.graph_object?(x) }
        end

        def value_key(node)
          raise error(node, 'header keys must be symbols') unless node.is_a?(Prism::SymbolNode)
          node.unescaped.to_sym
        end

        def describe(v)
          case v
          when nil then 'nil'
          when Numeric then "a number (#{v})"
          when Module then v.name || 'a class'
          else "a #{v.class.name&.delete_prefix('MB::Sound::') || v.class}"
          end
        end

        def error(node, message)
          line = node.respond_to?(:location) ? node.location.start_line : nil
          LoadError.new("#{@label}:#{line}: #{message}", path: @path, line: line)
        end
      end
    end
  end
end
