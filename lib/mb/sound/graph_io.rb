require 'pathname'

module MB
  module Sound
    # Graph documents: saving graphs as `.mbg.rb` files and loading them
    # back without running them as Ruby (design/notes/graph_io.md, phase 2).
    #
    # A document is the Ruby that GraphNode#to_ruby prints, after a short
    # header:
    #
    #     # mb-sound graph document: ...
    #     graph 54, name: "dark_hall", kind: :effect, saved: "2026-10-11T14:02:11Z", mb_sound: "0.12.0"
    #     inputs :input
    #     param :mix, 0.4, range: 0.0..1.0
    #
    #     input.reverb(:hall, mix: mix).softclip
    #
    # Loading parses it with Prism and walks the syntax tree (Loader):
    # literals, unit methods (.hz .db .ms .n8 .oct ...), Note constants,
    # the library's node classes, local variables, build blocks (synth
    # lanes, feedback loops, delay inserts), per_voice/per_channel, and DSL
    # calls checked against the recorded surface (Registry) and made with
    # public_send.  No if/case/loops/def/class, globals, instance
    # variables, backticks, send, eval, or const_get; anything else is a
    # GraphIO::LoadError naming the line, with a did_you_mean hint.
    #
    # Runtime blocks (`proc { |buf| buf * 0.5 }`) load when their bodies
    # stay within a safe subset (arithmetic and math on their own
    # parameters), else from named procs (`&named_proc(:fold)`, registered
    # with MB::Sound.named_proc), else only with `trust: :code`.
    #
    # Console (bin/sound.rb): `save :dark_hall, graph`, `preset :dark_hall,
    # input: mic, mix: 0.6`, `presets`, `ruby node` (to_ruby).
    module GraphIO
      # The format that GraphIO.dump writes on a document's `graph` line.  One
      # form is read: a branch that changes what a saved word means raises it
      # and adds a Step, which says how a file from before is brought to it;
      # the oldest format that loads follows (Step.oldest), and an older file is
      # refused (.too_old) with the commit that still reads it and the line that
      # converts it.  The maintainer, 2026-12-26: "breaking old files is fine if
      # everything in-repo is updated".
      #
      # FORMATS names the change each version made, for a loader that has to
      # tell two of them apart (GraphIO.since?).  What 1 to 52 changed is in
      # LAST_READER's copy of this file.
      FORMATS = {
        53 => :point_curves, # curves by their points, `Curve[0 => 0, 1 => 1]`
        54 => :legato_notes, # notes that touch are legato; `legato:` true or false, `retrigger:` 0 to 1
      }.freeze
      FORMAT = FORMATS.keys.max

      # The last commit that reads the formats before Step::FIRST, from 1 on, and
      # converts them to it (its GraphIO::Converter, which today's runs).
      LAST_READER = '65d4622af'

      # Whether documents of format +version+ have the change named
      # +feature+ (a FORMATS value).
      def self.since?(version, feature)
        first = FORMATS.key(feature) or raise KeyError, "no format change named #{feature.inspect}"
        version >= first
      end

      # What the error says of a file at +path+ (nil for text) that this
      # mb-sound doesn't read any more: +how+ ("is graph format 37"), then who
      # does (+reader+) and the line that converts it.
      def self.too_old(how, path = nil, reader: LAST_READER)
        "this #{how}, older than mb-sound reads now (commit #{reader} is the last that does): " \
          "bin/convert_saved.rb --to DIR #{path ? path.to_s.shellescape : 'FILE'} writes it in today's"
      end

      # The file extension of graph documents.
      EXTENSION = '.mbg.rb'

      # Resource limits for loading (override per load with +limits:+):
      # document bytes, syntax nodes, nesting depth, DSL calls made, build
      # time, delay times (positional, seconds:, max_delay:), silence and
      # until lengths, with_buffer sizes, oversampling factors, synth
      # voices, unison/swarm copies, and clip repeat counts, and the text of
      # one call's metadata (`meta:`, `.with_meta(...)`, `.note(...)`,
      # `meta :name, ...`; bytes of source).
      LIMITS = {
        bytes: 1_000_000,
        nodes: 250_000,
        depth: 400,
        calls: 100_000,
        build_seconds: 30,
        delay_seconds: 60,
        render_seconds: 600,
        buffer_samples: 1 << 20,
        oversample: 16,
        sample_rate: 768_000,
        voices: 64,
        copies: 64,
        repeats: 4096,
        steps: 4096,
        wavetable_size: 1 << 16,
        meta_bytes: 65_536,
      }.freeze

      # A document that can't be loaded: syntax outside the subset, an
      # unknown method or name, a missing input, or a limit.  +line+ is the
      # line in the document (nil for whole-document problems).
      class LoadError < StandardError
        attr_reader :path, :line

        def initialize(message, path: nil, line: nil)
          super(message)
          @path = path
          @line = line
        end
      end

      # A file of a format that mb-sound doesn't read any more (.too_old).
      class TooOld < LoadError; end

      # A graph that can't be saved (yet): +problems+ are the writer's
      # FIXMEs, +code+ what it printed.
      class DumpError < StandardError
        attr_reader :problems, :code

        def initialize(message, problems: [], code: nil)
          super(message)
          @problems = problems
          @code = code
        end
      end

      @procs = {}
      @rack_documents = ObjectSpace::WeakMap.new
      @rack_conflict_handler = ->(conflict) { $stdin.tty? ? conflict.ask : nil }

      class << self
        # Named procs for runtime blocks outside the safe subset (see
        # MB::Sound.named_proc).
        attr_reader :procs

        # Builds the graph a document describes.  +source+ is a path (a
        # Pathname, or a String naming an existing file), or the document
        # text.  +inputs+ binds the document's inputs by name (missing ones
        # raise, extra ones warn); +params+ overrides its param defaults;
        # +trust: :code+ runs runtime blocks outside the safe subset as
        # Ruby (off by default; warns); +limits+ overrides LIMITS;
        # +base_dir+ is where relative file names point for text documents.
        #
        #     GraphIO.load('presets/dark_hall.mbg.rb', inputs: { input: mic }, params: { mix: 0.6 })
        #     GraphIO.load(220.hz.saw.softclip.to_ruby)
        #
        # A set document (kind: :set, see SetWriter) loads into +session+
        # (the current one by default) and returns its Document.
        #
        # +seeds: :fresh+ leaves out every seed the save drew
        # (`seed: drawn_seed(N)`), so noise, random phases, and chance draw
        # new numbers (from the root random generator) instead of the saved
        # ones; a set's patches then draw anew each time a scene builds
        # them, like the set they were saved from.  Seeds the code gave
        # (e.g. `chance(0.5, seed: 7)`) stay.  Format 1 documents and text
        # without a header don't mark drawn seeds, so :fresh leaves out
        # every `seed:` they give.  The default, :saved, plays the same
        # every time.
        #
        # +racks:+ settles a named rack whose definition in the document
        # differs from the session's rack of that name: :session keeps the
        # session's, :saved replaces it with the document's (undoable),
        # :rename loads the document's as :dub_2 (the next free name) for
        # this document only.  Without it, a conflict asks
        # .rack_conflict_handler in live mode and raises elsewhere (see
        # MB::Sound.live_error).
        def load(source, inputs: {}, params: {}, trust: nil, limits: {}, base_dir: nil, session: nil, seeds: :saved, racks: nil, text: nil)
          read, path = read_source(source)
          loader = Loader.new(text || read, path: path, inputs: inputs, params: params, trust: trust, limits: limits, base_dir: base_dir, session: session, seeds: seeds, racks: racks)
          graph = loader.load
          loader.document.input_objects = inputs.transform_keys(&:to_sym).slice(*loader.document.inputs)
          graph
        end

        # Reads a document's header (format, metadata, inputs, params)
        # without building its graph.  Returns a Document.  (+text+: #load's.)
        def parse(source, text: nil)
          read, path = read_source(source)
          loader = Loader.new(text || read, path: path)
          loader.read_document
        end

        # The document text for +graph+ (a node, bundle, Synth, or Array of
        # nodes): a header (name, kind, saved time, mb-sound version, the
        # script it came from, baked script +options+), `inputs`, and a
        # `param` line for each of +params+ the graph uses as a knob (a
        # Constant named after the param with its value), a `knob` line for
        # each GraphNode::Knob in the graph (its held value; a moving knob
        # saves its current value after a comment), then the graph
        # as GraphNode#to_ruby prints it, with seeds.  +inputs+ names free
        # inputs ({ midi: notes }).  A loaded graph keeps its Document, so
        # its name, inputs, and params carry over.  Raises DumpError if
        # part of the graph can't be written yet.
        #
        # +assets+ (an Assets) names files for tables and sound or MIDI
        # files the graph reads (bundles; see .save); without it they raise
        # DumpError (tables) or keep their paths (file names).  +stand_ins+
        # (racks only) are options for the rack's stand-in build (see
        # Rack#build_on_stand_ins and Session::MasterRack).
        #
        # For sets, +without+ names tracks to leave out, and +leave_out: true+
        # also leaves out those that can't be written as code.  +left_out+ (a
        # Hash) gets every track the text is without: { name => why }.
        #
        # Knobs that COMPARE has at their definition are written as the
        # edits it put aside (GraphNode::Knob.as_edited): a save keeps what
        # was made, not what is listened to just then.
        def dump(graph, **options) = GraphNode::Knob.as_edited { dump_text(graph, **options) }

        private def dump_text(graph, name: nil, kind: nil, inputs: {}, params: {}, options: {}, from: nil, meta: {}, assets: nil, stand_ins: nil, without: nil, leave_out: false, left_out: nil)
          # (values that set a set up save as that set: Tracker::Set)
          graph = graph.to_arrangement if graph.respond_to?(:to_arrangement)
          if graph.is_a?(Rack)
            unless inputs.empty? && params.empty? && options.empty? && kind.nil?
              raise ArgumentError, 'rack documents take their inputs from the rack\'s ports (no inputs, params, options, or kind)'
            end
            return RackWriter.new(graph, name: name, from: from, meta: meta, assets: assets, stand_ins: stand_ins || {}).to_s
          end
          raise ArgumentError, 'stand_ins: goes with racks (how a rack document builds its body)' if stand_ins
          raise ArgumentError, 'without: goes with sets (the tracks to leave out)' unless without.nil? || graph.is_a?(Arrangement)
          if graph.is_a?(Arrangement)
            unless inputs.empty? && params.empty? && options.empty? && kind.nil?
              raise ArgumentError, 'set documents take no inputs, params, options, or kind'
            end
            w = SetWriter.new(graph, name: name, meta: meta, assets: assets, from: from, without: without, leave_out: leave_out)
            text = w.to_s
            left_out&.merge!(w.left_out)
            w.warnings.uniq.each { |m| warn "#{name || 'set'}: #{m}" } unless assets&.entries&.any?(&:sha256)
            return text
          end
          Writer.new(graph, name: name, kind: kind, inputs: inputs, params: params, options: options, from: from, meta: meta, assets: assets).to_s
        end

        # Writes +graph+'s document to +target+ (a preset name, saved in
        # .presets_dir, or a path ending in .mbg.rb).  Returns the path of
        # the document.
        #
        # A graph that reads files (wavetables and samples that aren't
        # library tables, MIDI files, sound files) is saved as a bundle: a
        # directory `name.mbg/` with `name.mbg.rb` and the files in
        # `assets/` (see Assets), replacing a plain document of the same
        # name and the other way around.  +bundle: true+ always makes a
        # bundle, +false+ never (raising DumpError if the graph reads
        # files).
        #
        # In live mode a set with tracks that can't be written as code is saved
        # without them (his K102; a script raises DumpError), unless the
        # document it would replace has one of them: then it raises DumpError
        # and changes nothing.  `without: :lead` leaves a track out on purpose,
        # that one's too, and `leave_out: false` never leaves one out.
        # +left_out+ (a Hash) gets { name => why }.
        def save(target, graph, bundle: nil, left_out: {}, **opts)
          opts[:leave_out] = MB::Sound.live? if !opts.key?(:leave_out) && (graph.is_a?(Arrangement) || graph.respond_to?(:to_arrangement))
          require 'fileutils'
          path = target_path(target)
          name = opts.delete(:name) || File.basename(path).delete_suffix(EXTENSION)
          assets = Assets.new
          text = dump(graph, name: name, assets: assets, left_out: left_out, **opts)
          dir = bundle_dir(path)
          keep_unreadable!(path)
          keep_tracks!(name, path, left_out.reject { |_, why| why == SetWriter::ASKED })

          if assets.empty? && bundle != true
            FileUtils.mkdir_p(File.dirname(path))
            Internal.replace_file(path, text)
            remove_bundle(dir)
            return path
          end
          if bundle == false
            raise DumpError.new("#{name} reads files (#{assets.entries.map { |e| File.basename(e.name) }.join(', ')}), which only a bundle can hold (save with bundle: true or nil)")
          end

          # Files first, in a new directory that replaces the old bundle
          # (whose files may be the sources)
          # (The sums go into the text there is: printed again, a patch that
          # makes its sample as it builds, `sampler(clip, Sample[...])`, makes
          # another, which would be a file of its own that nothing wrote.)
          stage = "#{dir}.saving-#{Process.pid}"
          FileUtils.rm_rf(stage)
          begin
            sums = assets.write(stage).to_h { |e| ["asset #{e.name.inspect}", e.sha256] }
            text = text.lines.map { |l| (sum = sums.delete(l.chomp)) ? "#{l.chomp}, sha256: #{sum.inspect}\n" : l }.join
            File.write(File.join(stage, File.basename(path)), text)
            swap_bundle(stage, dir)
          ensure
            FileUtils.rm_rf(stage)
          end
          FileUtils.rm_f(path)
          File.join(dir, File.basename(path))
        end

        # Raises +error+ if the document at +path+ (or its bundle) is there and
        # can't be read (a typo, half a file, a newer mb-sound's): a save in
        # its place would lose what it holds without a word (fit-keep-1).
        def keep_unreadable!(path, error: DumpError)
          [path, bundle_document(bundle_dir(path))].compact.each { |old| Internal.readable!(old, error: error) { parse(old) } }
        end

        # Raises DumpError if the set document at +path+ (or its bundle) has one
        # of the tracks +lost+ ({ name => why }) that a save in its place would
        # leave out.
        def keep_tracks!(name, path, lost)
          return if lost.empty?
          old = File.file?(path) ? path : bundle_document(bundle_dir(path))
          return unless old && File.file?(old)
          text = File.read(old)
          had = lost.select { |n, _| text.match?(/^(?:track|sidechain)[ (]#{Regexp.escape(n.inspect)}(?=[,) ]|$)/) }
          return if had.empty?
          names = had.keys.map(&:inspect)
          raise DumpError.new(
            "the saved #{name} has track#{'s' if had.length > 1} #{names.join(', ')}, which this save would lose: " \
            "#{had.map { |n, why| "#{n.inspect} can't be written as code (#{why})" }.join('; ')}. " \
            "Another name keeps both; without: #{names.length == 1 ? names[0] : "[#{names.join(', ')}]"} replaces it anyway"
          )
        end

        # The bundle directory for document path +path+ (x.mbg.rb -> x.mbg).
        def bundle_dir(path)
          path.delete_suffix('.rb')
        end

        # The document inside bundle directory +dir+: dir/<name>.mbg.rb,
        # else its only .mbg.rb file, else nil.
        def bundle_document(dir)
          own = File.join(dir, "#{File.basename(dir).delete_suffix('.mbg')}#{EXTENSION}")
          return own if File.file?(own)
          docs = Dir[File.join(dir, "*#{EXTENSION}")]
          docs.length == 1 ? docs[0] : nil
        end

        # The Document of a graph built by .load, or nil.
        def document_of(graph)
          return nil unless graph.instance_variable_defined?(:@graph_io_document)
          graph.instance_variable_get(:@graph_io_document)
        end

        # The directory presets are saved to: $MB_SOUND_PRESETS, else the
        # project's presets/ (see .project_dir), else the user data
        # directory (~/Library/Application Support/mb-sound/presets on
        # macOS, $XDG_DATA_HOME/mb-sound/presets or
        # ~/.local/share/mb-sound/presets elsewhere).
        def presets_dir
          env = ENV['MB_SOUND_PRESETS']
          return File.expand_path(env) unless env.to_s.empty?
          project = project_dir
          return File.join(project, 'presets') if project
          user_presets_dir
        end

        # The user data directory for presets (the user shelf):
        # $MB_SOUND_USER_PRESETS, else the platform's data directory.
        def user_presets_dir
          env = ENV['MB_SOUND_USER_PRESETS']
          return File.expand_path(env) unless env.to_s.empty?
          Internal.user_data_dir('presets')
        end

        # The song or album project around the working directory: the
        # nearest directory up with a Gemfile naming mb-sound (other than
        # the mb-sound checkout itself), or nil.
        #
        # Remembered per directory (the walk reads the file system up to
        # the root, about 0.25 ms, and the library's lookups ask often);
        # Library.reload! (after saves) forgets.
        def project_dir(from = Dir.pwd)
          dir = File.expand_path(from)
          memo = (@project_dirs ||= {})
          return memo[dir] if memo.key?(dir)
          memo.clear if memo.length > 64
          memo[dir] = find_project_dir(dir)
        end

        # Forgets the remembered project directories (see .project_dir).
        def forget_project_dirs
          @project_dirs = {}
        end

        private def find_project_dir(dir)
          loop do
            gemfile = File.join(dir, 'Gemfile')
            if File.file?(gemfile) && !File.exist?(File.join(dir, 'mb-sound.gemspec')) &&
                File.read(gemfile).match?(/^\s*gem\s+['"]mb-sound['"]/)
              return dir
            end
            parent = File.dirname(dir)
            return nil if parent == dir
            dir = parent
          end
        end

        # The presets that come with mb-sound (the checkout's or gem's
        # presets/ folder: the persona panel's patches and others made from
        # bin/ scripts with --save), searched after the user's own.
        def library_presets_dir
          File.expand_path('../../../presets', __dir__)
        end

        # The presets folder of the lesson running in this console
        # (Help::LessonRunner#presets_dir), or nil.  While a lesson runs,
        # saves go there and it is searched first (the lesson shelf), so a
        # lesson's `save` never writes to your own shelf.
        def lesson_presets_dir
          defined?(MB::Sound::Help::LessonRunner) ? MB::Sound::Help::LessonRunner.active&.presets_dir : nil
        end

        # The directory saves go to: the lesson shelf while a lesson runs
        # (.lesson_presets_dir), else .presets_dir.
        def save_dir
          lesson_presets_dir || presets_dir
        end

        # Directories searched for presets, in order (a running lesson's
        # folder, the save directory, then the user directory, then
        # mb-sound's own presets).
        def preset_dirs
          [lesson_presets_dir, presets_dir, user_presets_dir, library_presets_dir].compact.uniq
        end

        # The file of preset +name+ (the first found in .preset_dirs), or
        # nil.
        def find_preset(name)
          file = "#{name}#{EXTENSION}"
          preset_dirs.each do |d|
            plain = File.join(d, file)
            return plain if File.file?(plain)
            bundle = bundle_dir(plain)
            return bundle_document(bundle) if File.directory?(bundle) && bundle_document(bundle)
          end
          nil
        end

        # Preset names by directory ({ dir => [names] }), plain documents
        # and bundles alike.
        def presets
          preset_dirs.to_h { |d|
            plain = Dir[File.join(d, "*#{EXTENSION}")].select { |p| File.file?(p) }
            bundles = Dir[File.join(d, '*.mbg')].select { |p| File.directory?(p) && bundle_document(p) }
            names = plain.map { |p| File.basename(p).delete_suffix(EXTENSION) } + bundles.map { |p| File.basename(p).delete_suffix('.mbg') }
            [d, names.uniq.sort.map(&:to_sym)]
          }
        end

        # " (did you mean ...?)" for +name+ among +candidates+, or "".
        # How to use +name+ when it is a setting of a family of presets (a
        # chorus's :lush, a reverb's :hall) or a family's name, from the
        # Library index: "`:lush` is a chorus setting: `it.chorus(:lush)`
        # (L.fx.chorus.lush)"; nil otherwise.
        def family_hint(name)
          name = name.to_sym
          all = Library.index.entries.reject { |e| e.family == :preset }
          if (e = all.find { |x| x.name == name })
            use = GraphNode.method_defined?(e.family) ? "`it.#{e.family}(#{name.inspect})` in a chain or patch (#{e.head_path})" : e.head_path
            return "#{name.inspect} is a #{e.family} setting: #{use}"
          end
          fam = all.select { |x| x.family == name }
          return nil if fam.empty?
          example = GraphNode.method_defined?(name) ? "`it.#{name}(#{fam.first.name.inspect})`" : fam.first.head_path
          "#{name.inspect} is a family of #{fam.first.kind} settings (#{fam.map(&:name).first(6).join(', ')}#{fam.length > 6 ? ', ...' : ''}): #{example}, " \
            "or `L.#{Library::HEADS.key(fam.first.kind) || 'all'}.#{name}` lists them"
        rescue StandardError
          nil
        end

        # The console's line after `preset` loads set document +doc+: its
        # tracks and scenes, and what starts them (his hardware test,
        # 2026-12-20: "Loaded set hw_test_1: tracks wah", then `play`
        # said "nothing to start"): the tracks the next start plays, as
        # saved (format 36), else TransportMethods.what_to_start.
        def loaded_set_line(doc)
          arr = doc.session.arrangement
          scenes = arr.scenes.keys
          start = arr.start_tracks
          how = if !start.empty? then "play starts #{start.map(&:inspect).join(', ')}, as saved"
                elsif doc.form then 'play starts its flow'
                elsif !arr.tracks.empty? then "stopped: #{TransportMethods.what_to_start(arr).sub(/; or build a flow.*\z/, '')}"
                end
          "Loaded set #{doc.name}: tracks #{arr.tracks.keys.join(', ')}#{"; scenes #{scenes.join(', ')}" unless scenes.empty?}#{"; #{how}" if how}"
        end

        # How a document's body reads the knob its header's `knob` line
        # defines as +name+: the bare name, or knob(:"t1/release") for a
        # name that isn't a Ruby identifier (a track's panel knob, a bound
        # literal's :"bass/resonance"; the loader reads both).
        def knob_reference(name)
          name.to_s.match?(/\A[a-z_][A-Za-z0-9_]*\z/) ? name.to_s : "knob(#{name.to_sym.inspect})"
        end

        def suggest(name, candidates)
          require 'did_you_mean'
          found = DidYouMean::SpellChecker.new(dictionary: candidates.map(&:to_s)).correct(name.to_s)
          found.empty? ? '' : " (did you mean #{found.first(3).join(', ')}?)"
        rescue NameError, LoadError
          ''
        end

        # The `inputs` header line for +types+ ({ name => type, or [type,
        # default text] for an optional port }).
        def inputs_line(types)
          "inputs #{types.map { |n, t|
            key = n.to_s.match?(/\A[a-z_][a-zA-Z0-9_]*\z/) ? "#{n}:" : "#{n.to_s.inspect}:"
            t.is_a?(Array) ? "#{key} [#{t[0].inspect}, #{t[1] || 'nil'}]" : "#{key} #{t.inspect}"
          }.join(', ')}"
        end

        # The port type of free input +obj+ of a graph.
        def input_type(obj)
          case obj
          when MIDI::Stream, MB::Sound::Notes, Sequence::Clip, MIDI::Source then :notes
          when GraphNode::Constant, GraphNode::Knob, GraphNode::Knob::Reader then :control
          else
            t = GraphNode::Traversable.port_type_of(obj) rescue nil
            t == :notes ? :notes : :audio
          end
        end

        # `graph N, ...` with the metadata +parts+ (texts), on several lines
        # when long.
        # What a save writes on the `graph` line beside its own fields:
        # structural keys (Document::STRUCTURE_KEYS, top-level; a loaded
        # document +doc+ keeps its description: and tags:) and descriptive
        # metadata (a Meta::Value, written as `meta: { ... }`; +doc+'s kept,
        # less the stamps a save writes anew).  +meta+ is the caller's Hash:
        # structural keys go top-level, `meta:` and other keys to the
        # metadata, so a description given as metadata never becomes the
        # library's index word unless it is the top-level description:.
        def header_split(doc, meta)
          given = meta.to_h
          index = (doc ? doc.header.slice(:description, :tags) : {}).merge(given.slice(*Document::STRUCTURE_KEYS))
          described = doc ? doc.meta.without(*Document::STAMP_KEYS) : MB::Sound::Meta::EMPTY
          described = described.merge(given.except(*Document::STRUCTURE_KEYS, *Document::STAMP_KEYS, :meta)).merge(given[:meta] || {})
          [index, described]
        end

        def graph_line(parts)
          line = "graph #{FORMAT}, #{parts.join(', ')}"
          return line if line.length <= 120

          "graph #{FORMAT},\n  #{parts.join(",\n  ")}"
        end

        # Defines named rack +saved+ (a rack from a document) in +session+:
        # where the session has no rack of its name, defines it; where the
        # session's prints the same definition, returns the session's; else
        # a conflict (Rack::Conflict) settled by +racks+ (:session keeps
        # the session's rack, :saved replaces it with +saved+ (one undo
        # step; later applications everywhere use it), :rename defines
        # +saved+ under the next free name, :dub_2, ...), else the choice a
        # replaying take recorded, else .rack_conflict_handler in live mode,
        # else MB::Sound.live_error (raising the error the block makes from
        # a message; live without an answer, :session).  The choice is
        # recorded in the console's take.  Returns the rack to use.
        def place_rack(session, saved, racks: nil, source: nil)
          name = saved.name
          existing = session.racks[name]
          if existing.nil?
            Session.with_context(session: session) { session.racks.define(saved) }
            return saved
          end
          return existing if existing.equal?(saved) || same_rack_definition?(existing, saved)

          conflict = Rack::Conflict.new(name: name, session_rack: existing, saved_rack: saved, source: source.to_s, rename_to: session.racks.free_name(name))
          choice = racks || Take.replay_choice(:rack, name)
          choice = rack_conflict_handler&.call(conflict) if choice.nil? && MB::Sound.live?
          if choice.nil?
            msg = "#{conflict}; load with racks: :session (keep the session's), :saved (replace it), or :rename (load it as #{conflict.rename_to.inspect})"
            MB::Sound.live_error(block_given? ? yield(msg) : ArgumentError.new(msg))
            choice = :session
          end
          raise ArgumentError, "racks: must be :session, :saved, or :rename (got #{choice.inspect})" unless Rack::Conflict::CHOICES.include?(choice)
          Take.note_choice(:rack, name, choice)

          case choice
          when :saved
            session.racks.replace(name, saved, label: "rack #{name.inspect} from #{File.basename(source.to_s)}")
            saved
          when :rename
            r = saved.renamed(conflict.rename_to)
            Session.with_context(session: session) { session.racks.define(r) }
            puts "Rack #{name.inspect} from #{source} differs from the session's; loaded as #{r.name.inspect}"
            r
          else
            existing
          end
        end

        # True if racks +a+ and +b+ print the same definition (see
        # RubyWriter.rack_definition).
        def same_rack_definition?(a, b)
          GraphNode::Recipe::RubyWriter.rack_definition(a)[0] == GraphNode::Recipe::RubyWriter.rack_definition(b)[0]
        rescue StandardError
          false
        end

        # What settles a rack conflict in live mode (see .load's racks:): a
        # callable given a Rack::Conflict, returning :session, :saved,
        # :rename, or nil (no answer: MB::Sound.live_error, then :session).
        # The default asks on the console (Rack::Conflict#ask) when input
        # is a terminal; a UI picker can replace it.
        attr_accessor :rack_conflict_handler

        # The Document of rack +rack+ if it was loaded from a rack
        # document, else nil.
        def rack_document(rack)
          @rack_documents[rack]
        end

        # Remembers +doc+ as rack +rack+'s Document (Loader).
        def remember_rack_document(rack, doc)
          @rack_documents[rack] = doc
        end

        # mb-sound's version, with the commit it was loaded from when the
        # library is a checkout (Internal::LOADED_COMMIT).
        def library_version
          @library_version ||= begin
            commit = Internal::LOADED_COMMIT&.slice(0, 7)
            commit ? "#{MB::Sound::VERSION} (#{commit})" : MB::Sound::VERSION
          end
        end

        private

        # [text, path] for a load source.
        def read_source(source)
          case source
          when Pathname
            read_source(source.to_s)
          when String
            if !source.include?("\n") && File.directory?(source)
              doc = bundle_document(source)
              raise LoadError.new("no graph document in #{source} (a bundle holds name.mbg.rb)", path: source) unless doc
              [File.read(doc), doc]
            elsif !source.include?("\n") && source.end_with?('.rb') && File.file?(source)
              [File.read(source), source]
            elsif !source.include?("\n") && source.end_with?('.rb')
              raise LoadError.new("no graph document at #{source}", path: source)
            else
              [source, nil]
            end
          else
            raise ArgumentError, "GraphIO.load takes a path or document text (got #{source.class})"
          end
        end

        # Removes bundle directory +dir+ if it is one (a document and
        # assets/ only); raises for other directories.
        def remove_bundle(dir)
          FileUtils.rm_rf(dir) if check_bundle(dir)
        end

        # True if +dir+ is a bundle directory, false if there is nothing
        # there; raises for other directories.
        def check_bundle(dir)
          return false unless File.directory?(dir)
          extra = Dir.children(dir) - [Assets::DIR] - Dir.children(dir).grep(/#{Regexp.escape(EXTENSION)}\z/)
          raise DumpError.new("#{dir} holds other files (#{extra.first(3).join(', ')}); not replacing it") unless extra.empty?
          true
        end

        public

        # Puts the new bundle +stage+ in +dir+'s place (see #remove_bundle):
        # the old one is only renamed until the new one stands there.  With
        # +any+, whatever else the old one holds goes too.
        def swap_bundle(stage, dir, any: false)
          return File.rename(stage, dir) unless any ? File.exist?(dir) : check_bundle(dir)
          old = "#{dir}.replaced-#{Process.pid}"
          FileUtils.rm_rf(old)
          File.rename(dir, old)
          begin
            File.rename(stage, dir)
          rescue SystemCallError
            File.rename(old, dir)
            raise
          end
          FileUtils.rm_rf(old)
        end

        # The file GraphIO.save writes for +target+ (a preset name, in
        # .save_dir, or a path).
        def target_path(target)
          t = target.to_s
          if t.include?('/') || t.end_with?('.rb')
            t = "#{t}#{EXTENSION}" unless t.end_with?(EXTENSION)
            File.expand_path(t)
          else
            raise ArgumentError, "preset names are words (got #{target.inspect})" unless t.match?(/\A[\w.-]+\z/) && !t.start_with?('.')
            File.join(save_dir, "#{t}#{EXTENSION}")
          end
        end
      end
    end

    # The console's save, preset, presets, and named_proc (bin/sound.rb).
    module GraphIOMethods
      # Saves +graph+ as preset +name+ (a Symbol; or a path ending in
      # .mbg.rb) on the save shelf (Library.save_shelf: $MB_SOUND_PRESETS,
      # else the project's presets/, else the user shelf) and prints where.
      # Returns the path, or nil when nothing was saved.  Never replaces a
      # preset: when +name+ exists it warns and saves nothing (#save!
      # replaces it; +bump: true+ saves the next free version, :name_v2,
      # :name_v3, ...).  +tags:+ (words: adjectives and roles) and
      # +about:+ (one line) describe it for Library find and the heads.
      # Knobs the graph reads become knob lines (params); other options as
      # for GraphIO.dump (inputs:, params:, ...).  Saves to the user shelf
      # commit there (a git repository it makes on first use).
      #
      #     save :dark_hall, input.reverb(:hall).softclip, tags: %i[dark big], about: 'A hall, clipped'
      #     save :dark_hall, g, bump: true     # => :dark_hall_v2
      def save(name, graph, bump: false, tags: nil, about: nil, **opts)
        Library::Saving.save(name, graph, replace: false, bump: bump, tags: tags, about: about, **opts)
      end

      # Saves like #save, replacing preset +name+ if it exists (the user
      # shelf's git history keeps the old one), unless its file can't be read
      # (a typo, half a file, a newer mb-sound's): then it says why and
      # changes nothing.
      #
      #     save! :dark_hall, g
      def save!(name, graph, tags: nil, about: nil, **opts)
        Library::Saving.save(name, graph, replace: true, bump: false, tags: tags, about: about, **opts)
      end

      # Loads preset +name+ (from GraphIO.preset_dirs; or a path) with the
      # document's inputs and param overrides given as keywords, e.g.
      # `preset :dark_hall, input: mic, mix: 0.6`.  +trust: :code+ allows
      # runtime blocks outside the safe subset.
      #
      # The document's knobs join +session+ right away (the session console
      # commands use, if one exists; false for none; see
      # Session::Knobs#adopt_knobs), so `turn :cut` works before the graph
      # plays; a knob with a MIDI controller (`cc:`) listens to live input.
      # An override of a knob that joins an existing Session knob turns
      # the shared knob now (a journaled, undoable turn, as `turn :cut,
      # 900` would).
      #
      # A set document (`save :gig, set`) loads into +session+ (the current
      # Session by default): its tempo, knobs, master chain, tracks,
      # scenes, mute groups, and flow, returning the Document (`play_form
      # doc.form`, or `go :intro`).
      #
      # +seeds: :fresh+ draws new random seeds instead of the saved ones
      # (see GraphIO.load; seeds the code gave stay).
      #
      # A rack document (`save :dub, rack(:dub)`) gives the Rack, defined in
      # the Session under its name (`preset :dub` then `bass.then(&rack(:dub))`),
      # or with its main input given, the rack applied to it (`preset :dub,
      # sig: mic, side: :drums`).
      #
      # +racks:+ (:session, :saved, :rename) settles named racks whose saved
      # definitions differ from the session's (see GraphIO.load); live, the
      # console asks instead.
      #
      # A library file's instrument or chain (`instrument :keys do |midi|
      # ... end` on a shelf; see Library::FileLoader) loads like a rack
      # document.  Names resolve through the shelves in search order (see
      # Library.shelves).
      #
      # A library entry works as its name (`preset L.set.knobs_test`, as
      # `preset :knobs_test`); a document's entry loads that very file, even
      # when another shelf's document of its name comes first.
      def preset(name, trust: nil, session: nil, seeds: :saved, racks: nil, **inputs_and_params)
        if name.is_a?(Library::Entry)
          entry = name
          unless entry.family == :preset
            raise ArgumentError, "preset loads documents, racks, and library instruments; #{entry.head_path} is a :#{entry.family} entry, used where a #{entry.family} goes"
          end
          name = entry.name
          entry_path = entry.location if entry.location && File.file?(entry.location)
        end
        # (a take replay keeps what its skipped saves would have written,
        # first in search order, as the save came last: Take::Replay::Saves)
        kept = Take::Replay.saves_for(Session.existing)&.document(name)
        if kept
          path = kept
        elsif entry_path
          path = entry_path
        elsif name.to_s.include?('/') || name.to_s.end_with?('.rb')
          path = name.to_s
        else
          kind, found = Library.index.preset_target(name)
          if kind == :entry
            Library.index.note_use(found)
            session = Session.existing if session.nil?
            rack = GraphIO.place_rack(session || Session.current, Library.rack_of(found), racks: racks, source: found.location)
            return rack if inputs_and_params.empty?
            return apply_preset_rack(rack, name, session || Session.current, session, inputs_and_params)
          end
          path = found
        end
        unless path
          names = GraphIO.presets.values.flatten + Library.index.entries(family: :preset, documents: false).map(&:name)
          if (hint = GraphIO.family_hint(name))
            # (`bus(:chorus) { preset :lush }`: a setting of an effect
            # family, not a document; omnibus15, from the take)
            raise GraphIO::LoadError, "no preset #{name}: #{hint}"
          end
          raise GraphIO::LoadError, "no preset #{name}#{Library::Heads.renamed_hint(nil, name)}#{GraphIO.suggest(name, names)} (looked in #{GraphIO.preset_dirs.join(', ')})"
        end
        Library.index.note_path(path) unless kept
        source = kept ? "#{name.inspect} (saved earlier in this replay)" : path

        # (a library sound tuned again since: its old text, where a set
        # says the drive's old place)
        text = Library::Former.document(path) unless kept
        doc = GraphIO.parse(path, text: text)
        if doc.kind == :set
          raise ArgumentError, "a set takes no inputs (got #{inputs_and_params.keys.join(', ')})" unless inputs_and_params.empty?
          # (what its bindings need is said once: #open_bound_inputs)
          doc = Internal.with_local(:mb_sound_loading_set, true) { GraphIO.load(path, trust: trust, session: session || Session.current, seeds: seeds, racks: racks) }
          puts GraphIO.loaded_set_line(doc)
          open_bound_inputs(doc.session)
          return doc
        end
        if doc.rack?
          # A rack document: the Rack (defined in the Session under the
          # document's name), or applied when its inputs are given
          session = Session.existing if session.nil?
          target = session || Session.current
          rack = GraphIO.load(path, trust: trust, seeds: seeds, racks: racks)
          rack = GraphIO.place_rack(target, rack, racks: racks, source: source) if rack.name
          return rack if inputs_and_params.empty?

          return apply_preset_rack(rack, name, target, session, inputs_and_params)
        end

        params = inputs_and_params.select { |k, _| doc.params.key?(k) }
        inputs = inputs_and_params.reject { |k, _| doc.params.key?(k) }
        # (params a live literal bound to knobs: Arrangement::LiteralBinding)
        bound = Arrangement::LiteralBinding.document_params(doc.name)
        params = params.merge(bound.slice(*doc.params.keys)) if bound
        # (in a track's patch, the params left become the track's knobs: Arrangement::TrackKnobs)
        params = params.merge(Arrangement::TrackKnobs.params_for(doc, params))
        load = -> { GraphIO.load(path, inputs: inputs, params: params, trust: trust, seeds: seeds, racks: racks, text: text) }
        # (an instrument's, not an effect's)
        graph = doc.input_types.value?(:notes) ? Arrangement::TrackKnobs.declaring(params, &load) : load.call

        session = Session.existing if session.nil?
        if session
          before = session.knobs
          session.adopt_clocks(graph)
          joined = session.adopt_knobs(graph)
          attach_knob_midi(session, joined)
          joined.each do |n, _k|
            next unless before[n] && params[n].is_a?(Numeric) # (knob names and nodes bind; see Loader#bound_param)
            if Session.context&.session.equal?(session)
              turn(n, params[n])
            else
              Session.with_context(session: session) { turn(n, params[n]) }
            end
          end
        end

        graph
      end

      # Applies a preset's +rack+ to the inputs in +inputs_and_params+ (its
      # main input by name, other ports and params as keywords) in
      # +target+ (a Session), joining its knobs to +session+ (if any).
      private def apply_preset_rack(rack, name, target, session, inputs_and_params)
        main = rack.input.name
        raise ArgumentError, "preset #{name} needs its main input #{main}: (#{rack.input.type}) to apply it, or nothing for the Rack" unless inputs_and_params.key?(main)
        graph = Session.with_context(session: target) { rack.call(inputs_and_params[main], **inputs_and_params.except(main)) }
        if session && (graph.is_a?(GraphNode) || graph.is_a?(GraphNode::Channels))
          attach_knob_midi(session, session.adopt_knobs(graph))
        end
        graph
      end

      # Lists the presets by directory (names with their inputs and params).
      # Returns the names.
      def presets
        all = GraphIO.presets
        all.each do |dir, names|
          puts "#{dir}:"
          puts '  (none)' if names.empty?
          names.each do |n|
            doc = GraphIO.parse(File.join(dir, "#{n}#{GraphIO::EXTENSION}")) rescue nil
            extra = []
            extra << "rack #{doc.kind}" if doc&.rack?
            extra << "inputs: #{doc.inputs.map { |i| doc.input_types[i] ? "#{i} (#{doc.input_types[i]})" : i }.join(', ')}" if doc && !doc.inputs.empty?
            extra << "knobs: #{doc.params.keys.join(', ')}" if doc&.rack? && !doc.params.empty?
            extra << "params: #{doc.param_values.map { |k, v| "#{k} #{v}" }.join(', ')}" if doc && !doc.params.empty? && !doc.rack?
            puts "  #{n}#{"  (#{extra.join('; ')})" unless extra.empty?}"
          end
        end
        all.values.flatten.uniq
      end

      # The set of the current Session (its Arrangement: tracks, scenes,
      # knobs, flow), for `save :gig, set`.  Also available as
      # #current_set.
      def set
        Session.current.arrangement
      end
      alias current_set set

      # Registers a runtime block under +name+ for graph documents
      # (`sig.proc(&named_proc(:fold))` saves and loads as that name), or
      # returns the registered block without one.
      #
      #     fold = named_proc(:fold) { |buf| (buf * 3).sin }
      #     220.hz.saw.proc(&fold)
      def named_proc(name, &block)
        name = name.to_sym
        if block
          GraphIO.procs[name] = block
        else
          GraphIO.procs.fetch(name) { raise ArgumentError, "no named proc #{name.inspect}#{GraphIO.suggest(name, GraphIO.procs.keys)}" }
        end
      end
    end
    extend GraphIOMethods
  end
end

require_relative 'graph_io/step'
require_relative 'graph_io/registry'
require_relative 'graph_io/number_only'
require_relative 'graph_io/document'
require_relative 'graph_io/loader'
require_relative 'graph_io/comments'
require_relative 'graph_io/trusted_code'
require_relative 'graph_io/file_guard'
require_relative 'graph_io/assets'
require_relative 'graph_io/set_writer'
require_relative 'graph_io/rack_writer'
require_relative 'graph_io/read_back'
