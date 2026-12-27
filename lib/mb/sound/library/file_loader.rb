module MB
  module Sound
    module Library
      # Reads a library file: Ruby on a shelf (presets/fx/reverb.rb,
      # presets/ins/reese.rb, any file name) holding entries one statement
      # each, read like a graph document (Prism-walked through
      # GraphIO::Loader's rules: values, recorded DSL calls, build blocks;
      # no eval, no flow control):
      #
      #     library 2                                   # the format (optional)
      #     reverb :big_plate, room_size: 0.6, decay: 3.5, damping: 0.4, seed: 2,
      #       tags: %i[bright big], about: 'A big bright plate'
      #     chorus :slow_juno, rates: [0.3], min: 0.00166, max: 0.00535, tags: %i[gentle]
      #     instrument :glass_keys, tags: %i[keys bright], about: 'Two detuned triangles' do |midi|
      #       cut = knob :cut, (300.hz..8000.hz).at(2400.hz)
      #       midi.synth { |v| (v.hz.triangle + v.hz.transpose(0.07).triangle).lp4(cut) * v.amp_env * 0.3 }
      #     end
      #     chain :dub, tags: %i[echo] do |sig|
      #       sig + sig.delay(3.n16, feedback: 0.4, wet: 0.3)
      #     end
      #     clip :walk_a, seq(A2, C3, E3, G3).n8.loop, tags: %i[bass walking]
      #
      # The verbs: every Presettable family (reverb, chorus, resonator,
      # envelope, env_curve, lofi, squeeze, mastering, sq80; the line a
      # class body uses), +instrument+ (an irack: notes in, audio out),
      # +chain+ (an arack: an effect chain), +note_fx+ (an mrack), and
      # +clip+, and the generators' +generator+ (a clip generator, L.gen)
      # and +flow+ (a section chain, L.flow; `flow :x, bars: { a: 8 } do
      # |seed: 1| markov(...) end`, see Library::Generators).  Each takes
      # +tags:+ and +about:+; racks take port
      # declarations like their constructors (`chain :pump, side: :audio
      # do |sig, side:| ... end`) and knobs inside (`knob :space, 0.3`).
      # Local variables may hold values shared by later lines.
      class FileLoader < GraphIO::Loader
        # Rack verbs: [rack constructor, main input type, output type].
        RACKS = {
          instrument: [:irack, :notes, :audio],
          chain: [:arack, :audio, nil],
          note_fx: [:mrack, :notes, nil],
        }.freeze

        # Keywords every entry line takes (index data the library searches
        # and resolves), beside `meta: { ... }` (the entry's description,
        # Entry#meta: plain values, never read to find or build).
        ENTRY_KEYS = %i[tags about facets aliases].freeze

        # Generator verbs (Library::Generators): their settings.
        GENERATORS = { generator: %i[instrument], flow: %i[bars sections genre] }.freeze

        # The format version of library file text +text+: its `library N`
        # line, or the current Library::FORMAT without one.
        def self.version_of(text)
          text[/\A(?:\s*#[^\n]*\n|\s*\n)*\s*library\s+(\d+)/, 1]&.to_i || Library::FORMAT
        end

        # Library file text of format +version+ with its meaning kept in
        # the current format: tweens without `loop:` gain `loop: true`
        # before format 2 (tweens looped by default then), calls making
        # sampler instruments without `ends:` gain `ends: :sample` before
        # format 3 (see GraphIO::Loader#old_ends_arguments), SoundFont
        # instruments without `dc:` gain `dc: :keep` before format 4 (see
        # GraphIO::Loader#old_dc_arguments), driven lp4 and diode calls
        # without `drive_mode:` gain `drive_mode: :input` before format 7
        # (see GraphIO::Loader#old_drive_arguments), `reverb(:shimmer)` its
        # settings before format 8 (GraphIO::Loader#old_shimmer_arguments), legato
        # envelopes hold through touching notes before format 9
        # (GraphIO::Loader#old_legato_arguments), reverbs and reverb presets
        # the `level:` they had before format 10
        # (GraphNode::Reverb::OldLevels), delays with `feedback:` and
        # neither `dry:` nor `mix:` gain `dry: 0` before format 11
        # (GraphIO::Loader#old_delay_arguments), and a
        # `library N` line names the current format.  Text without changes to make
        # comes back as it was.  +old_reverbs+: whether its reverbs are from
        # before format 10, which a newer document's `graph` line can say.
        # +old_samples+: whether a `Sample[...].instrument` without `one_shot:`
        # played each note to its end (GraphIO::Loader#old_release_arguments:
        # documents before format 24; library files had no version for it).
        def self.upgrade(text, version, old_reverbs: version < 10, old_samples: false)
          return text if version >= Library::FORMAT && !old_reverbs && !old_samples
          inserts = []
          with_done = []
          stack = [Prism.parse(text).value]
          until stack.empty?
            n = stack.pop
            next unless n
            if n.is_a?(Prism::CallNode)
              args = n.arguments&.arguments || []
              kw = args.last.is_a?(Prism::KeywordHashNode) ? args.last : nil
              if version < 2 && n.name == :tween && n.receiver.nil? && n.closing_loc && !keyword?(kw, 'loop')
                inserts << (args.empty? ? [n.closing_loc.start_offset, 'loop: true'] : [n.arguments.location.end_offset, ', loop: true'])
              end
              if version < 3 && old_ends_call?(n, args, kw) && !keyword?(kw, 'ends')
                inserts << if !args.empty?
                             [n.arguments.location.end_offset, ', ends: :sample']
                           elsif n.closing_loc
                             [n.closing_loc.start_offset, 'ends: :sample']
                           else
                             [n.message_loc.end_offset, '(ends: :sample)']
                           end
              end
              if version < 4 && old_dc_call?(n, args, kw) && !keyword?(kw, 'dc')
                inserts << [n.arguments.location.end_offset, ', dc: :keep']
              end
              if old_samples && old_sample_call?(n) && !keyword?(kw, 'one_shot') && !keyword?(kw, 'release')
                inserts << if args.empty? && !n.closing_loc then [n.message_loc.end_offset, '(one_shot: true)', 0, true]
                           else [args.empty? ? n.closing_loc.start_offset : n.arguments.location.end_offset, "#{', ' unless args.empty?}one_shot: true"]
                           end
              end
              if version < 7 && OLD_DRIVE_CALLS.include?(n.name) && (keyword?(kw, 'drive') || keyword?(kw, 'self_oscillate')) && !keyword?(kw, 'drive_mode')
                inserts << [n.arguments.location.end_offset, ', drive_mode: :input']
              end
              if version < 8 && n.name == :reverb && args[0].is_a?(Prism::SymbolNode) && args[0].unescaped == 'shimmer'
                GraphNode::Reverb::OLD_SHIMMER.each do |k, v|
                  inserts << [n.closing_loc ? n.closing_loc.start_offset : n.arguments.location.end_offset, ", #{k}: #{v.inspect}"] unless keyword?(kw, k.to_s)
                end
              end
              inserts.concat(old_legato_calls(n, args, kw)) if version < 9
              inserts.concat(old_reverb_calls(n, args, kw, with_done, text)) if old_reverbs
              inserts.concat(old_delay_calls(n, kw)) if version < 11
            end
            stack.concat(n.compact_child_nodes)
          end
          # (right after the last argument, before a trailing comma or a
          # comment; Prism counts bytes, not characters)
          out = text.b
          # (inserts at one place keep the order they were found in: ends:
          # before dc:, as instruments print them)
          # (and what belongs to a call goes right after it, before an option
          # added to the call around it)
          inserts.each_with_index.sort_by { |(at, _, _, inner), i| [-at, inner ? 1 : -i] }.each { |(at, s, cut), _| out[at, cut || 0] = s.b }
          out.force_encoding(text.encoding)
          # (never a file that no longer loads in place of one that did)
          raise ArgumentError, "couldn't bring library format #{version} text to format #{Library::FORMAT}: #{Prism.parse(out).errors.first&.message}" if Prism.parse(out).failure?
          out.sub(/^(\s*library\s+)\d+/) { "#{$1}#{Library::FORMAT}" }
        end

        # Whether +kw+ (a Prism::KeywordHashNode or nil) gives keyword
        # +name+.
        def self.keyword?(kw, name)
          !!kw&.elements&.any? { |e| e.respond_to?(:key) && e.key.is_a?(Prism::SymbolNode) && e.key.unescaped == name }
        end

        # Whether Prism call +n+ makes a sampler instrument whose ends:
        # format 3 changed (GraphIO::Loader#old_ends_arguments): sfz, sf2
        # with more than a path, Sampler::Instrument.new and .layered.
        def self.old_ends_call?(n, args, kw)
          if n.receiver.nil?
            n.name == :sfz || (%i[sf2 soundfont].include?(n.name) && (args.length > 1 || !kw.nil?))
          else
            %i[new layered].include?(n.name) && n.receiver.slice.delete_prefix('::').sub(/\AMB::Sound::/, '') == 'Sampler::Instrument'
          end
        end

        # Whether Prism call +n+ makes a SoundFont instrument whose dc:
        # format 4 changed (GraphIO::Loader#old_dc_arguments): sf2 with more
        # than a path.
        def self.old_dc_call?(n, args, kw)
          n.receiver.nil? && %i[sf2 soundfont].include?(n.name) && (args.length > 1 || !kw.nil?)
        end

        # Whether Prism call +n+ plays a sample on the keys
        # (`Sample[...].instrument`, a `region`'s or a `slice`'s too).
        def self.old_sample_call?(n)
          return false unless n.name == :instrument && n.receiver
          at = n.receiver
          at = at.receiver while at.is_a?(Prism::CallNode) && at.receiver
          at.slice.delete_prefix('::').sub(/\AMB::Sound::/, '') == 'Sample'
        end

        # What keeps Prism call +n+'s envelopes legato by the rule before
        # format 9 (GraphIO::Loader#old_legato_arguments): [the offset, the
        # text to put there, how many bytes it takes the place of, whether it
        # goes right after the call, before what else goes there] each.  (A
        # clip's `legato` takes a number.)
        def self.old_legato_calls(n, args, kw)
          if n.name == :legato && n.receiver
            return [n.closing_loc ? [n.closing_loc.start_offset, ':touching'] : [n.message_loc.end_offset, '(:touching)', 0, true]] if args.empty?
            return args.length == 1 && args[0].is_a?(Prism::TrueNode) ? [in_place(args[0])] : []
          end
          if n.name == :acid_env
            return [[n.location.end_offset, '.legato(:touching)', 0, true]] if n.closing_loc || args.empty?
            open = n.message_loc.end_offset
            return [[open, '(', n.arguments.location.start_offset - open], [n.location.end_offset, ').legato(:touching)', 0, true]]
          end
          return old_legato_settings(kw, nil) if n.name == :with
          return [] unless GraphIO::Loader::ENV_CALLS.include?(n.name) && kw

          kw.elements.filter_map { |e| in_place(e.value) if e.respond_to?(:key) && e.key.is_a?(Prism::SymbolNode) && e.key.unescaped == 'legato' && e.value.is_a?(Prism::TrueNode) }
        end

        # The same for a library sound's `with` settings (+hash+, at knob path
        # +at+).
        def self.old_legato_settings(hash, at)
          return [] unless hash
          hash.elements.flat_map { |e|
            next [] unless e.respond_to?(:key) && e.key.respond_to?(:unescaped)
            path = [at, e.key.unescaped].compact.join('/')
            next old_legato_settings(e.value, path) if e.value.is_a?(Prism::HashNode)
            e.value.is_a?(Prism::TrueNode) && GraphIO::Loader.old_legato_path?(path) ? [in_place(e.value)] : []
          }
        end

        # What keeps Prism call +n+ at the level reverbs had before format 10,
        # as .old_legato_calls gives it: the `level:` in numbers for a reverb or
        # a library file's own reverb preset, in the `with` of a shipped one
        # (`L.fx.hall`).  A comment on its line says so where the decay, the mix,
        # or the room isn't a plain number.  +done+ holds the calls a `with` spoke for.
        def self.old_reverb_calls(n, args, kw, done, text)
          levels = GraphNode::Reverb::OldLevels
          shipped = ->(c) {
            c.is_a?(Prism::CallNode) && c.arguments.nil? && c.receiver && fx_head?(c.receiver) && GraphNode::Reverb::OLD_LEVELS_OF.include?(c.name)
          }
          given, unread = plain_settings(kw)
          if n.name == :with && shipped.(n.receiver) && kw
            done << n.receiver
            preset = n.receiver.name
          elsif shipped.(n)
            return [] if done.any? { |c| c.equal?(n) }
            return [[n.message_loc.end_offset, ".with(level: #{MB::Sound::RubyValue.text(levels.level(n.name, {}))})", 0, true]]
          elsif n.name == :reverb && !(n.receiver && fx_head?(n))
            line = n.receiver.nil? # (`reverb :mine, room_size: 0.6`, a preset's line)
            preset = args[0].is_a?(Prism::SymbolNode) && !line ? args[0].unescaped.to_sym : nil
            preset = GraphNode::Reverb.preset_of(preset, line ? { room_size: 0.5 } : given.merge(unread.to_h { |k| [k, 0] }))
            return [] unless levels.shipped?(preset)
            # (what a preset's line leaves out was the default's)
            given = { wet: GraphNode::Reverb::OLD_LEVELS[nil][:wet], **given } if line && !unread.include?(:wet)
          else
            return []
          end
          # (one that can't be read is there: the preset's isn't)
          given = { **unread.intersection(%i[wet level]).to_h { |k| [k, 1] }, **given }
          level = MB::Sound::RubyValue.text(levels.level(preset, given))
          edits = []
          if unread.intersect?(%i[decay mix room_size damping])
            at = text.byteindex("\n", n.location.end_offset) || text.bytesize
            edits << [at, "#{' #' unless text.byteslice(n.location.end_offset...at).include?('#')} #{levels::MOVES}"]
          end
          if (e = kw&.elements&.find { |x| x.respond_to?(:key) && x.key.is_a?(Prism::SymbolNode) && x.key.unescaped == 'level' })
            l = e.value.location
            return edits << [l.start_offset, unread.include?(:level) ? "(#{e.value.slice}) * #{level}" : level, l.length]
          end
          return edits << [n.message_loc.end_offset, "(level: #{level})", 0, true] if args.empty? && !n.closing_loc
          at = args.empty? ? n.closing_loc.start_offset : args.last.is_a?(Prism::BlockArgumentNode) ? nil : n.arguments.location.end_offset
          at ? edits << [at, "#{', ' unless args.empty?}level: #{level}"] : edits
        end

        # The keywords +kw+ gives as plain numbers, Symbols, and true or false
        # (a Hash), and the names of its others.
        def self.plain_settings(kw)
          unread = []
          given = (kw&.elements || []).each_with_object({}) { |e, h|
            next unless e.respond_to?(:key) && e.key.is_a?(Prism::SymbolNode)
            name = e.key.unescaped.to_sym
            next unless GraphNode::Reverb::OPTIONS.include?(name)
            v = case (t = e.value.slice)
                when /\A-?\d[\d_]*\z/ then t.delete('_').to_i
                when /\A-?\d[\d_]*(\.\d+)?(e-?\d+)?\z/i then Float(t)
                when /\A(-?\d+(\.\d+)?)\.db\z/ then $1.to_f.db
                when /\A(\d+(\.\d+)?)\.(hz|seconds|ms)\z/ then $3 == 'ms' ? $1.to_f / 1000 : $1.to_f
                when /\A:(\w+)\z/ then $1.to_sym
                when 'true' then true
                when 'false' then false
                end
            v.nil? ? unread << name : h[name] = v
          }
          [given, unread]
        end

        # True for `L.fx` and `L.fx.reverb`.
        def self.fx_head?(n)
          n = n.receiver if n.is_a?(Prism::CallNode) && n.name == :reverb && n.arguments.nil?
          n.is_a?(Prism::CallNode) && n.name == :fx && n.receiver.is_a?(Prism::ConstantReadNode) && n.receiver.name == :L
        end

        # What keeps Prism call +n+ an echo without its dry sound, as before
        # format 11 (GraphIO::Loader#old_delay_arguments), as
        # .old_legato_calls gives it.
        def self.old_delay_calls(n, kw)
          return [] unless n.receiver && GraphNode::DelayMethods::ECHO_CALLS.include?(n.name) && kw
          said = kw.elements.select { |e| e.respond_to?(:key) && e.key.is_a?(Prism::SymbolNode) }.to_h { |e| [e.key.unescaped, e.value] }
          given = said.reject { |_, v| v.is_a?(Prism::NilNode) }
          return [] if !given.key?('feedback') || given['feedback'].is_a?(Prism::FalseNode) || given.key?('dry') || given.key?('mix')
          return [[said['dry'].location.start_offset, '0', said['dry'].location.length]] if said.key?('dry') # (`dry: nil`)
          [[kw.location.end_offset, ', dry: 0']]
        end

        def self.in_place(node) = [node.location.start_offset, ':touching', node.location.length]
        private_class_method :keyword?, :old_ends_call?, :old_dc_call?, :old_sample_call?, :old_legato_calls, :old_legato_settings, :old_reverb_calls, :plain_settings, :old_delay_calls, :in_place

        # Library entry +entry+'s statement with its meaning in the current
        # format: what anything but this loader reads of it (printing, copying),
        # since `Entry#source` is the file's own text and doesn't say its format.
        def self.current_source(entry)
          path = entry.location.to_s.sub(/:\d+\z/, '')
          upgrade(entry.source, File.file?(path) ? version_of(File.read(path)) : Library::FORMAT)
        end

        # The entries of the library file at +path+ on +shelf+ (an Array);
        # its `pin` lines (Library::Pins) are added to +pins+ if given.
        def self.load(path, shelf:, pins: nil)
          loader = new(File.read(path), path: path)
          loader.entries(shelf).tap { pins&.concat(loader.pins) }
        end

        # The file's `pin` lines (Library::Pins::Pin), once #entries has
        # read it.
        def pins = @pins || []

        # Parses the file and returns its entries.  Raises GraphIO::LoadError
        # (with the line) for anything outside the format.
        def entries(shelf)
          tree = parse
          @document = GraphIO::Document.new(path: @path)
          @shelf = shelf
          @pins = []
          fresh_limits!
          scope = Scope.new
          @assigns = {}
          stmts = tree.statements.body
          out = []
          stmts.each_with_index do |st, i|
            if st.is_a?(Prism::CallNode) && st.receiver.nil? && st.name == :library
              raise error(st, 'library goes first') unless i == 0
              v = st.arguments&.arguments&.first
              version = v.is_a?(Prism::IntegerNode) ? v.value : nil
              raise error(st, "library needs a format version (library #{Library::FORMAT})") unless version
              raise error(st, "the file is library format #{version}, newer than this mb-sound reads (#{Library::FORMAT}); update mb-sound") if version > Library::FORMAT
              # (format 1 tweens looped unless given loop: false)
              @old_tween = version < 2
              # (format 2 instruments kept voices until their samples ended)
              @old_ends = version < 3
              # (format 3 SoundFont instruments kept their samples' DC)
              @old_dc = version < 4
              # (format 6 moved the drive after the filter)
              @old_drive = version < 7
              # (format 7's :shimmer reverb shifted in its loops)
              @old_shimmer = version < 8
              # (format 8 legato envelopes held through touching notes)
              @old_legato = version < 9
              # (format 9 reverbs played at their networks' own levels)
              @old_reverb = version < 10
              # (format 10 delays with feedback: left the dry sound out)
              @old_delay = version < 11
              next
            end
            if st.is_a?(Prism::LocalVariableWriteNode)
              eval_node(st, scope)
              @assigns[st.name] = st.slice
              next
            end
            if st.is_a?(Prism::CallNode) && st.receiver.nil? && st.name == :pin
              @pins << pin(st, scope)
              next
            end
            unless st.is_a?(Prism::CallNode) && st.receiver.nil? && verb?(st.name)
              raise error(st, "a library file holds entries (#{verbs.join(', ')}) and local variables#{GraphIO.suggest(st.respond_to?(:name) ? st.name : '', verbs)}")
            end
            out << entry(st, scope)
          end
          @loaded = true
          out
        end

        private

        def verbs
          Library.families.values.select { |f| f.owner.is_a?(Module) && f.owner.respond_to?(:preset_family_name) }.map(&:name) + RACKS.keys + GENERATORS.keys + %i[clip pin]
        end

        # A `pin :family, :name, mb_sound: "...", fingerprint: "..."` line
        # (see Library::Pins).
        def pin(node, scope)
          args, kwargs = call_args(node, scope)
          unless args.length == 2 && args.all? { |a| a.is_a?(Symbol) } && (kwargs.keys - %i[mb_sound fingerprint]).empty? && kwargs[:mb_sound].is_a?(String) &&
                 (kwargs[:fingerprint].nil? || kwargs[:fingerprint].is_a?(String)) && node.block.nil?
            raise error(node, 'pin :family, :name, mb_sound: "version", fingerprint: "hex" (lines collect writes)')
          end
          Pins::Pin.new(family: args[0], name: args[1], mb_sound: String.new(kwargs[:mb_sound]), fingerprint: kwargs[:fingerprint] && String.new(kwargs[:fingerprint]),
                        location: "#{@path}:#{node.location.start_line}")
        end

        def verb?(name)
          RACKS.key?(name) || GENERATORS.key?(name) || name == :clip || (f = Library.families[name]) && f.owner.respond_to?(:preset_family_name)
        end

        def entry(node, scope)
          args, kwargs = call_args(node, scope)
          name = args.shift
          raise error(node, "#{node.name} needs a name (#{node.name} :name, ...)") unless name.is_a?(Symbol)
          raise error(node, "#{name}: entry names are words (#{name.inspect})") unless name.to_s.match?(/\A[a-z_][a-z0-9_]*\z/)
          # (the entry's index fields: data the library searches and
          # resolves; `meta:` is its description, Entry#meta, never read
          # to find or build)
          index = kwargs.slice(*ENTRY_KEYS)
          given = kwargs[:meta] # (read as plain values: Loader#call_args)
          kwargs = kwargs.except(*ENTRY_KEYS, :meta)
          tags = Array(index[:tags])
          raise error(node, "#{name}: tags: are words (%i[dark wide])") unless tags.all? { |t| t.is_a?(Symbol) || t.is_a?(String) }
          about = index[:about]
          raise error(node, "#{name}: about: is a String") unless about.nil? || about.is_a?(String)
          location = "#{@path}:#{node.location.start_line}"
          described = begin
            MB::Sound::Meta::Value.of(given)
          rescue ArgumentError => e
            raise error(node, "#{name}: meta: #{e.message}")
          end
          common = { name: name, tags: tags, about: about && String.new(about), facets: index[:facets] || {}, shelf: @shelf, location: location, source: source_of(node), meta: described }

          if RACKS.key?(node.name)
            rack_entry(node, scope, name, args, kwargs, common)
          elsif GENERATORS.key?(node.name)
            generator_entry(node, scope, name, args, kwargs, common)
          elsif node.name == :clip
            raise error(node, "clip #{name} needs a clip (clip :#{name}, seq(C3, E3).n8)") unless args.length == 1 && kwargs.empty? && node.block.nil?
            value = args[0]
            raise error(node, "clip #{name}: #{describe(value)} isn't a clip") unless value.is_a?(MB::Sound::Sequence::Clip) || value.respond_to?(:to_clip)
            value = value.named(name) if value.respond_to?(:named) && value.respond_to?(:name) && value.name.nil?
            Entry.new(kind: :clip, family: :clip, builder: ->(*) { value }, **common)
          else
            raise error(node, "#{node.name} #{name}: settings are keywords (#{node.name} :#{name}, decay: 3)") unless args.empty?
            raise error(node, "#{node.name} #{name} takes no block") if node.block
            owner = Library.families[node.name].owner
            keys = owner.preset_keys
            asked = kwargs.keys
            kwargs = old_reverb_arguments(nil, node.name, kwargs) if @old_reverb
            if keys && !(bad = asked - keys).empty?
              raise error(node, "#{node.name} #{name.inspect}: unknown setting#{'s' if bad.length > 1} #{bad.map(&:inspect).join(', ')}#{GraphIO.suggest(bad[0], keys)}")
            end
            family = node.name
            Array(index[:aliases]).each { |a| Library.index.add_alias(family, a, name) }
            Entry.new(
              kind: Library.families[family].kind, family: family, settings: kwargs,
              params: -> { PresetHelpers.params_for(owner.preset_params, kwargs) },
              builder: PresetHelpers.builder(family, name), **common
            )
          end
        end

        # The statement's text, after the top-level local variables it
        # reads (what collect and promote copy).
        def source_of(node)
          reads = []
          stack = [node]
          until stack.empty?
            n = stack.pop
            reads << n.name if n.is_a?(Prism::LocalVariableReadNode)
            n.compact_child_nodes.each { |c| stack << c }
          end
          used = @assigns.select { |k, _| reads.include?(k) }.values
          (used + [node.slice]).join("\n")
        end

        # A `generator :x, instrument: :tr909 do |seed: 1, energy: 0.5| ...
        # end` or `flow :x, bars: { ... } do |seed: 1| markov(...) end` line
        # (see Library::Generators): block keywords (each with a default)
        # and leading `param :x, default, ...` lines are the params; the
        # rest of the block is walked for each build.
        def generator_entry(node, scope, name, args, kwargs, common)
          kind = node.name
          b = node.block
          raise error(node, "#{kind} #{name} needs a block (#{kind} :#{name} do |seed: 1| ... end)") unless b.is_a?(Prism::BlockNode)
          raise error(node, "#{kind} #{name}: settings are keywords (#{GENERATORS[kind].map { |k| "#{k}:" }.join(', ')})") unless args.empty?
          unless (bad = kwargs.keys - GENERATORS[kind]).empty?
            raise error(node, "#{kind} #{name}: unknown setting #{bad.map { |k| "#{k}:" }.join(', ')}#{GraphIO.suggest(bad[0], GENERATORS[kind])}")
          end
          if kind == :flow
            bars = kwargs[:bars]
            raise error(node, "flow #{name} needs bars: (each section's length: bars: { intro: 8, drop: [16, 32] })") unless bars.is_a?(Hash) && !bars.empty?
            bars.each { |n, spec| Form.check_length_spec(n, spec) }
          elsif kwargs.key?(:instrument) && !kwargs[:instrument].is_a?(Symbol)
            raise error(node, "generator #{name}: instrument: is an instrument or kit name (instrument: :tr909)")
          end

          names, rest, kws = block_params(b, keywords: true)
          if !names.empty? || rest || kws.any? { |_, d| d.nil? }
            raise error(b, "#{kind} #{name}: params are keywords with defaults (do |seed: 1, energy: 0.5|)")
          end
          defaults = kws.to_h { |k, d| [k, keyword_default(d, scope)] }
          params = Generators.declare(defaults)
          body = b.body.is_a?(Prism::StatementsNode) ? b.body.body : [b.body].compact
          lines = body.take_while { |st| st.is_a?(Prism::CallNode) && st.receiver.nil? && st.name == :param && st.block.nil? }
          lines.each do |st|
            a, kw = call_args(st, scope)
            pname = a.shift
            raise error(st, "param needs a name and a default (param :energy, (0.0..1.0).at(0.5))") unless pname.is_a?(Symbol) && a.length == 1
            raise error(st, "#{kind} #{name}: param #{pname.inspect} is given twice") if params.key?(pname)
            kw = { description: Generators::DESCRIPTIONS[pname], **kw } unless kw.key?(:description)
            params[pname] = begin
              MB::Sound::Param.declare(pname, a[0], **kw)
            rescue ArgumentError => e
              raise error(st, "param #{pname.inspect}: #{e.message}")
            end
          end
          rest_body = body.drop(lines.length)
          raise error(b, "#{kind} #{name}: the block builds nothing (end it with the #{kind == :flow ? 'markov(...) or lsystem(...)' : 'clip'})") if rest_body.empty?

          loader = self
          run = proc do |**values|
            loader.build_generator(rest_body, scope, values)
          end
          settings = kind == :flow ? { bars: kwargs[:bars], sections: kwargs[:sections], genre: kwargs[:genre] } : { instrument: kwargs[:instrument] }
          Generators.entry(kind, name, params: params.freeze, settings: settings, block: run, **common.except(:name))
        end

        # Walks a library generator's statements with +values+ bound (see
        # #generator_entry).
        def build_generator(statements, outer, values)
          fresh_limits! if loaded?
          sc = Scope.new(outer)
          values.each { |k, v| sc.vars[k] = v }
          sc.bindings = values # (param lines' names are bare calls to Prism)
          result = nil
          statements.each { |st| result = eval_node(st, sc) }
          result
        end
        public :build_generator

        def rack_entry(node, scope, name, args, kwargs, common)
          ctor, main, out = RACKS[node.name]
          raise error(node, "#{node.name} #{name} needs a block (#{node.name} :#{name} do |#{main == :audio ? 'sig' : 'midi'}| ... end)") unless node.block.is_a?(Prism::BlockNode)
          raise error(node, "#{node.name} #{name}: ports are keywords (side: :audio)") unless args.empty?
          block = build_proc(node.block, scope)
          rack = begin
            Rack.new(name, in: main, out: out, constructor: ctor, block: block, ports: kwargs, quiet: true)
          rescue ArgumentError => e
            raise error(node, "#{node.name} #{name}: #{e.message}")
          end
          path = @path
          params = -> { Library.rack_params(node.block) }
          Entry.new(
            kind: Library.rack_kind(rack), family: :preset, settings: { rack: ctor, ports: kwargs }, params: params,
            builder: ->(*a, **k, &b) { Library.place(rack, source: path).call(*a, **k, &b) }, **common
          ).tap { |e| Library.remember_rack(e, rack) }
        end
      end
    end
  end
end
