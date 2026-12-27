module MB
  module Sound
    # The library: presets at every scale in one index (library-core-1,
    # 2026-10-26; the maintainer's design is in the workbench,
    # research/library-design/; the notes in design/notes/library.md).
    #
    # - Library::Entry: one frozen value per named thing (a reverb preset,
    #   an instrument, a graph document, a drum machine, a clip)
    # - Library::Index (Library.index): every entry, from the class presets
    #   (Presettable), entries registered in code, and the shelves' library
    #   files and graph documents, searched in SHELF_ORDER; #find
    # - Presettable: `extend Presettable` and `preset :hall, ...` lines in a
    #   class body
    # - library files (FileLoader): Ruby files on a shelf (presets/fx/reverb.rb
    #   holding `reverb :plate, decay: 2, tags: %i[bright]`), read like graph
    #   documents (Prism, no eval)
    # - console commands (LibraryMethods): find, save!, collect, promote,
    #   shelves; heads under MB::Sound::L (L.fx.reverb.hall)
    module Library
      # The head words under MB::Sound::L and the kinds they list (the
      # word heads are provisional: maintainer, 2026-10-26; `mfx` for note
      # effects and `analyze` for audio-to-notes/control racks were `notes`
      # and `listen` until library-2: maintainer, 2026-10-30; `gen` for
      # clip generators and `flow` for section chains since lib-gen-1:
      # maintainer, 2026-10-31, "L.gen + L.flow (rename form to flow) for
      # now"; L.gen may later merge into L.seq, so the head is only a word
      # over its kind).
      HEADS = {
        inst: :instrument, fx: :effect, mfx: :note_fx, analyze: :listener, mod: :modulator,
        kit: :kit, seq: :clip, gen: :generator, flow: :flow, master: :master, set: :set, env: :envelope, edit: :sample_edit,
      }.freeze

      # The library file format's version (`library 2` at the top of a file;
      # optional, a file without it is read as the current format).
      # Format 2 (fixes-21, 2026-12-01): `tween` plays once unless given
      # `loop: true` (GraphIO::FORMATS 17); format 1 files' tweens without
      # `loop:` load looping, as they played then, and statements copied
      # out of them gain `loop: true` (FileLoader.upgrade).
      # Format 3 (voice-ends-1, 2026-12-05): sampler instruments end voices
      # with their sound by default (GraphIO::FORMATS 19); older files'
      # `sf2(...)` (with a preset), `sfz(...)`, `Sampler::Instrument.new`
      # and `.layered` calls without `ends:` load with `ends: :sample`, and
      # statements copied out of them gain it (FileLoader.upgrade).
      # Format 4 (sf2-dc-1, 2026-12-07): SoundFont instruments remove DC
      # by default (GraphIO::FORMATS :sf2_dc); older files' `sf2(...)`
      # calls with a preset and without `dc:` load with `dc: :keep`, and
      # statements copied out of them gain it (FileLoader.upgrade).
      # Format 5 (seq-key-1, 2026-12-14; the maintainer on library clips:
      # "Key them"): clips carry the key they are written in
      # (Sequence::Keyed, GraphIO::FORMATS :clip_keys): saved clips print
      # it (`clip :walk, seq(A2, C3, key: :a).n8.loop`), and a seq without
      # key: is written in the key where the shelf is read, in older files
      # too (no special case: "Use consistent behavior").
      # Format 7 (filter-drive-output-1, 2026-12-23; 6 is gen-harmony-2's): lp4's and the diode's
      # drive saturates after the filter by default (GraphIO::FORMATS
      # :drive_after_filter); older files' calls with a drive and without
      # drive_mode: load with `drive_mode: :input`, and statements copied
      # out of them gain it (FileLoader.upgrade).
      #
      # Format 8 (his RV2, 2026-12-24; 6 is gen-harmony-2's): the
      # :shimmer reverb makes its octaves once (GraphIO::FORMATS
      # :spectral_shimmer); older files' `reverb(:shimmer)` calls load with
      # the settings it had, and statements copied out of them gain them
      # (FileLoader.upgrade).
      #
      # Format 10 (GraphIO::FORMATS :even_reverbs): a reverb's `mix:` and
      # `wet:` count from the dry sound's loudness; older files' reverbs and
      # reverb presets keep the levels they had, and statements copied out
      # of them gain a `level:` that says so (FileLoader.upgrade).
      #
      # Format 11 (GraphIO::FORMATS :echoes_keep_dry): a `delay` with
      # `feedback:` plays the dry sound too; older files' load with `dry: 0`,
      # and statements copied out of them gain it (FileLoader.upgrade).
      #
      # Format 12 (GraphIO::FORMATS :legato_notes) replaced format 9, a rule
      # for notes that touch: they are legato, and the words for it are
      # others; older files' load as those (GraphIO::Loader.legato_word),
      # and statements copied out of them have them (FileLoader.upgrade).
      FORMAT = 12

      # Words of graph document names that become tags (the genre prefix of
      # the persona panel's presets: dnb_reese is tagged dnb).
      GENRE_WORDS = %i[dnb jungle ambient funk house techno sq80].freeze

      class << self
        # The process's Index.
        def index
          @index ||= Index.new
        end

        # The families by name (see Family).
        def families
          index.families
        end

        # The shelf of mb-sound's own entries (class presets and its
        # presets/ folder).
        def builtin_shelf
          @builtin_shelf ||= Shelf.new(name: :builtin, dir: File.expand_path('../../../presets', __dir__), label: 'built-in')
        end

        # The shelf of the current Session's named racks.
        def session_shelf
          @session_shelf ||= Shelf.new(name: :session, label: 'session')
        end

        # The shelves in search order (SHELF_ORDER): the Session's racks,
        # the running lesson's folder (while a lesson runs),
        # $MB_SOUND_PRESETS or else the project's presets/, the user shelf,
        # gems naming a shelf (metadata 'mb_sound_shelf', a directory in
        # the gem), mb-sound's built-ins.  The first match wins.
        #
        # Remembered until the working directory, the environment
        # ($MB_SOUND_PRESETS, $MB_SOUND_USER_PRESETS, $XDG_DATA_HOME,
        # $HOME), the running lesson, or the bundle's gems change, or
        # .reload!.
        def shelves
          lesson = GraphIO.lesson_presets_dir
          key = [Dir.pwd, ENV['MB_SOUND_PRESETS'], ENV['MB_SOUND_USER_PRESETS'], ENV['XDG_DATA_HOME'], ENV['HOME'], Gem.loaded_specs.size, lesson]
          cached = @shelves
          return cached[1] if cached && cached[0] == key

          first = File.expand_path(GraphIO.presets_dir)
          user = File.expand_path(GraphIO.user_presets_dir)
          gems = gem_shelves

          list = [session_shelf]
          list << Shelf.new(name: :lesson, dir: lesson, label: "lesson #{lesson}") if lesson
          env = ENV['MB_SOUND_PRESETS']
          if first != user
            name = !env.to_s.empty? && File.expand_path(env) == first ? :env : :project
            list << Shelf.new(name: name, dir: first, label: "#{name == :env ? '$MB_SOUND_PRESETS' : 'project'} #{first}")
          end
          list << Shelf.new(name: :user, dir: user, label: "user #{user}")
          gems.each { |s| list << s unless list.any? { |o| o.dir == s.dir } }
          list << builtin_shelf
          list.freeze
          @shelves = [key, list]
          list
        end

        # The shelf named +name+ (:lesson, :env, :project, :user, :gem,
        # :builtin; the first of that name), or nil.
        def shelf(name)
          shelves.find { |s| s.name == name }
        end

        # The shelf saves go to: the running lesson's (see
        # GraphIO.lesson_presets_dir), else $MB_SOUND_PRESETS, else the
        # project's, else the user's (GraphIO.save_dir).
        def save_shelf
          shelves.find { |s| %i[lesson env project user].include?(s.name) }
        end

        # The user shelf's directory: $MB_SOUND_USER_PRESETS, else the user
        # data directory (see GraphIO.user_presets_dir).
        def user_dir
          GraphIO.user_presets_dir
        end

        # Shelves of gems in the bundle whose gemspec metadata names one
        # (`spec.metadata['mb_sound_shelf'] = 'presets'`).
        def gem_shelves
          specs = Gem.loaded_specs
          return @gem_shelves[1] if @gem_shelves && @gem_shelves[0] == specs.size
          list = specs.values.filter_map { |spec|
            rel = spec.metadata && spec.metadata['mb_sound_shelf']
            next if rel.to_s.empty? || spec.name == 'mb-sound'
            dir = File.expand_path(rel, spec.full_gem_path)
            Shelf.new(name: :gem, dir: dir, label: "gem #{spec.name} #{dir}")
          }.sort_by(&:label).freeze
          @gem_shelves = [specs.size, list]
          list
        rescue StandardError
          []
        end

        # Library files under +dir+: Ruby files that aren't graph documents
        # (*.mbg.rb) or inside bundles (*.mbg/), sorted.
        def library_files(dir)
          Dir.glob('**/*.rb', base: dir).reject { |p|
            p.end_with?(GraphIO::EXTENSION) || p.split('/').any? { |part| part.end_with?('.mbg') || part.start_with?('.') }
          }.sort.map { |p| File.join(dir, p) }
        end

        # Graph document files directly in +dir+ (plain documents, then
        # bundles of names without a plain document), sorted by name.
        def document_paths(dir)
          # (each time the library is named at the console: one name and one
          # path a document)
          plain = {}
          names = []
          Dir.each_child(dir) do |file|
            next if file.start_with?('.')

            path = File.join(dir, file)
            if file.end_with?(GraphIO::EXTENSION)
              plain[file.delete_suffix(GraphIO::EXTENSION)] = path if File.file?(path)
            elsif file.end_with?('.mbg')
              names << file.delete_suffix('.mbg') if File.directory?(path)
            end
          end
          (plain.keys | names).sort.filter_map { |n| plain[n] || document_path(dir, n) }
        end

        # The document for preset +name+ in +dir+ (a plain document, else a
        # bundle's), or nil: GraphIO.find_preset's rule for one directory.
        def document_path(dir, name)
          plain = File.join(dir, "#{name}#{GraphIO::EXTENSION}")
          return plain if File.file?(plain)
          bundle = GraphIO.bundle_dir(plain)
          File.directory?(bundle) ? GraphIO.bundle_document(bundle) : nil
        end

        # An Entry for the graph document at +path+ on +shelf+ (header only):
        # kind from the header (synths are instruments, rack documents by
        # their rack), tags from the header's tags: and a genre word
        # starting the name (GENRE_WORDS), about from description:.
        def document_entry(path, shelf)
          doc = GraphIO.parse(path)
          name = (doc.name || File.basename(path).delete_suffix(GraphIO::EXTENSION)).to_s
          name = File.basename(path).delete_suffix(GraphIO::EXTENSION) unless name.match?(/\A[\w.-]+\z/)
          kind = document_kind(doc)
          tags = Array(doc.header[:tags]).select { |t| t.is_a?(Symbol) || t.is_a?(String) }
          first = name.split('_').first&.to_sym
          tags = [first, *tags] if first && GENRE_WORDS.include?(first) && name.include?('_')
          params = doc.declarations rescue {}
          about = doc.description&.then { |d| d.split(/(?<=\.)\s/).first }
          inputs = doc.inputs
          Entry.new(
            name: name.to_sym, kind: kind, family: :preset, tags: tags, about: about, params: params.is_a?(Hash) ? params.select { |_, v| v.is_a?(MB::Sound::Param) } : {},
            shelf: shelf, location: path, settings: { inputs: inputs, document: true }, builder: document_builder(path, inputs),
            meta: doc.meta.without(*GraphIO::Document::STAMP_KEYS) # (description, not index: Entry#meta)
          )
        end

        # The builder of a graph document's Entry: `entry.(midi: clip)`, or
        # with the main input positional (`entry.(clip)`, `track(:bass,
        # &entry)`, `sig.then(&entry)`): MB::Sound.preset(path, ...).
        def document_builder(path, inputs)
          main = Array(inputs).first
          lambda do |*args, **kw|
            if args.length == 1 && main && !kw.key?(main)
              kw = { main => args.first, **kw }
            elsif !args.empty?
              raise ArgumentError, "preset #{File.basename(path, GraphIO::EXTENSION)} takes #{main ? "its #{main} (one positional) and " : ''}params as keywords (got #{args.length} positional)"
            end
            MB::Sound.preset(path, **kw)
          end
        end

        # The kind of a parsed graph Document.
        def document_kind(doc)
          if doc.rack?
            ctor = doc.header[:rack]
            return :instrument if %i[irack instrument_rack].include?(ctor)
            return :listener if %i[lrack amrack listener_rack].include?(ctor)
            types = doc.input_types
            return Rack::KINDS[[types.values.first, doc.outputs.first]] || Rack::DEFAULT_KINDS[types.values.first] || :effect
          end
          case doc.kind
          when :set then :set
          when :effect then :effect
          when :synth, :instrument then :instrument
          else
            doc.input_types.values.first == :audio ? :effect : :instrument
          end
        end

        # The kind of an Entry for Rack +r+.
        def rack_kind(r)
          k = r.kind
          KINDS.include?(k) ? k : :effect
        end

        # Words of a find query (a String, Symbol, or Array of them),
        # lowercased.
        def terms(query)
          Array(query).flat_map { |q| q.to_s.downcase.split(/[\s,]+/) }.reject(&:empty?).map { |t| t.delete_prefix(':') }
        end

        # "\nDid you mean?  :x" for +name+ among +names+ (or "").
        def suggest(name, names)
          require 'did_you_mean'
          found = DidYouMean::SpellChecker.new(dictionary: names.map(&:to_s)).correct(name.to_s).map { |n| n.to_sym.inspect }
          found.empty? ? '' : "\nDid you mean?  #{found.join("\n                ")}"
        end

        # A deep-frozen copy of +v+ (Hashes, Arrays, Strings).
        def deep_freeze(v)
          case v
          when Hash then v.to_h { |k, x| [deep_freeze(k), deep_freeze(x)] }.freeze
          when Array then v.map { |x| deep_freeze(x) }.freeze
          when String then v.frozen? ? v : v.dup.freeze
          else v
          end
        end

        # Defines +rack+ (a library file's instrument or chain) in the
        # current Session under its name, as `preset` does with rack
        # documents (GraphIO.place_rack: the same definition reuses the
        # session's; a different one settles as a rack conflict).  Returns
        # the rack to use.
        def place(rack, source: nil)
          session = Session.context&.session || Session.current
          GraphIO.place_rack(session, rack, source: source)
        end

        # The Rack of a library-file rack entry (see #remember_rack), or nil.
        def rack_of(entry)
          RACKS[entry]
        end

        # Remembers +rack+ as +entry+'s (FileLoader).
        def remember_rack(entry, rack)
          RACKS[entry] = rack
        end

        # Params of a rack's block (a Prism BlockNode): its literal `knob
        # :name, default, ...` lines, read as graph-document knob lines.
        def rack_params(block)
          lines = []
          stack = [block.body]
          until stack.empty?
            n = stack.pop
            next if n.nil?
            if n.is_a?(Prism::CallNode) && n.name == :knob && n.receiver.nil? && n.block.nil? &&
               (a = n.arguments&.arguments) && a.length >= 2 && a[0].is_a?(Prism::SymbolNode)
              lines << n.slice
            end
            n.compact_child_nodes.each { |c| stack << c }
          end
          return {} if lines.empty?
          doc = GraphIO.parse(lines.reverse.uniq.join("\n") + "\n")
          doc.declarations
        rescue StandardError
          {}
        end

        # Reads the shelves' files again on next use (see Index#reload!;
        # +saved+: only that file changed).
        def reload!(saved: nil)
          @shelves = nil
          GraphIO.forget_project_dirs
          index.reload!(saved: saved && File.expand_path(saved))
          changed!
        end

        # A number that changes whenever the same entry may make something
        # else than before (#reload!, a library document read again), so
        # what is kept under an entry's Ruby text (clips sharing their
        # counts: Sequence::Clip::CycleCounters.share_key) is kept apart.
        def generation
          @generation || 0
        end

        # Moves #generation on (see there).
        def changed!
          @generation = generation + 1
        end

      end
    end
  end
end

require_relative 'library/entry'
require_relative 'library/composed'
require_relative 'library/kit_entry'
require_relative 'library/variants'
require_relative 'library/former'
require_relative 'library/index'
require_relative 'library/presettable'
require_relative 'library/saving'
require_relative 'library/track_sound'
require_relative 'library/pins'
require_relative 'library/methods'
require_relative 'library/heads'
require_relative 'library/finder'
require_relative 'library/audition'
require_relative 'library/bench'
require_relative 'library/source'
require_relative 'library/generators'
require_relative 'library/generator_morph'

module MB
  module Sound
    module Library
      # Racks of library-file entries (see .rack_of).
      RACKS = ObjectSpace::WeakKeyMap.new

      autoload :FileLoader, File.expand_path('library/file_loader', __dir__)

      # Everything `preset :x` loads: graph documents, rack documents,
      # library-file instruments and chains, the Session's named racks.
      index.define_family(:preset, kind: :instrument, about: 'Graph documents and library racks: preset :dnb_reese, midi: riff',
                                   code: ->(e) { "preset(#{e.name.inspect})" })
      # Clips in library files (`clip :walk_a, seq(A2, C3).n8.loop`).
      index.define_family(:clip, kind: :clip, about: 'Clips: clip :walk_a, seq(...)', code: ->(e) { "L.seq.#{e.name}" })
    end
  end
end
