require 'prism'

module MB
  module Sound
    module Sequence
      # A drum map (drum-grid-1): which MIDI note plays which drum on a
      # kit, by name, both ways: #note for playing a grid row named :kick on
      # the kit, #name_of for reading a played note back as a row name
      # (Clip#to_grid).  General MIDI is built in (DrumMap.gm, from
      # Grid::GM_DRUMS); other kits load by name from drum map files.
      #
      # A name may list several notes, the kit's variants of that drum:
      # `kick: [48, 36, 37]` names 48 :kick, 36 :kick2, and 37 :kick3, so
      # every note reads back as its own row and plays again as the same
      # note.  Labels say what a note plays on the kit (`48 => 'tight
      # kick'`), for people reading a grid.  Names GM knows (and the grid
      # row aliases: :bd, :hh, :hat, ...) find the kit's note through the
      # GM drum they stand for, so `hat:` plays a kit's :closed_hat.
      #
      # Files: `<name>.rb` in a drum map folder: the folders in
      # $MB_SOUND_DRUM_MAPS (separated like PATH), then the user data
      # directory's drum_maps folder (Internal.user_data_dir).  A file holds
      # one Ruby Hash of plain values, read from its Prism tree and never
      # run (RubyValue.literal, as bar statistics sidecars are read), so a
      # map file can't do anything but name notes:
      #
      #     # A kit with GM's layout an octave up (comments are fine)
      #     {
      #       title: 'Studio kit',             # optional
      #       notes: 'where the map came from', # optional
      #       drums: { kick: [48, 36], snare: [50, 52], closed_hat: 54, open_hat: 58 },
      #       labels: { 36 => 'kick, tight' },  # optional
      #     }
      #
      # The map's name is the file's base name (`studio.rb` is :studio).
      #
      #     MB::Sound::Sequence::DrumMap.names      # => [:studio, ...]
      #     m = MB::Sound::Sequence::DrumMap[:studio]
      #     m.note(:kick)        # => 48
      #     m.note(:kick2)       # => 36
      #     m.note(:hat)         # => 54 (GM's hat is its closed hat)
      #     m.name_of(52)        # => :snare2
      #     grid(16, kick: 'x...', snare: '....x...', map: :studio)
      #     beat.remap(:studio)  # a GM grid's rows on the studio kit's notes
      class DrumMap
        # The environment variable listing drum map folders.
        ENV_VAR = 'MB_SOUND_DRUM_MAPS'

        # Map names (and drum names) are lower-case words.
        NAME = /\A[a-z][a-z0-9_]*\z/

        # The keys a map file may hold.
        FILE_KEYS = %i[title notes drums labels].freeze

        # The names of the built-in General MIDI map.
        GM_NAMES = %i[gm general_midi].freeze

        class << self
          # Folders searched instead of the search path when not nil (an
          # Array): spec_helper sets [] so specs never read the user's maps,
          # and specs give their own folders.
          attr_reader :only

          def only=(dirs)
            @only = dirs
            @cache_lock.synchronize { @cache.clear }
          end

          # The General MIDI map (Grid::GM_DRUMS, each note under its first
          # name there; the other names are aliases).
          def gm
            @gm ||= begin
              drums = {}
              Grid::GM_DRUMS.each { |name, n| drums[name] = n unless drums.value?(n) }
              new(:gm, drums, title: 'General MIDI', gm: true)
            end
          end

          # The folders searched for map files, in order (existing ones).
          def dirs
            env = ENV[ENV_VAR].to_s.split(File::PATH_SEPARATOR).reject(&:empty?)
            (only || (env + [Internal.user_data_dir('drum_maps')])).filter_map { |d|
              full = File.expand_path(d) rescue next
              full if File.directory?(full)
            }.uniq
          end

          # The names of the maps on the search path (and :gm), sorted.
          def names
            found = dirs.flat_map { |d| Dir.children(d).filter_map { |f| f.delete_suffix('.rb') if f.end_with?('.rb') } }
            ([:gm] + found.select { |n| n.match?(NAME) }.map(&:to_sym).sort).uniq
          end

          # The path of the map file named +name+ (a Symbol), or nil.
          def find(name)
            return nil unless name.to_s.match?(NAME)
            dirs.each do |d|
              path = File.join(d, "#{name}.rb")
              return path if File.file?(path)
            end
            nil
          end

          # The DrumMap for +spec+: a DrumMap, nil or :gm for General MIDI,
          # a Symbol (or String) naming a map file on the search path, or a
          # Hash of drum names to notes (a map of its own, as a file's
          # +drums:+).  File paths load with .load.
          def of(spec)
            case spec
            when DrumMap then spec
            when nil then gm
            when Hash then new(:custom, spec)
            when Symbol, String
              name = spec.to_sym
              return gm if GM_NAMES.include?(name)
              if spec.is_a?(String) && (spec.include?('/') || spec.end_with?('.rb'))
                raise ArgumentError, "Drum maps go by name (map: :studio); load a file elsewhere with MB::Sound::Sequence::DrumMap.load(#{spec.inspect})"
              end
              raise ArgumentError, "Drum map names are lower-case words (got #{spec.inspect})" unless name.to_s.match?(NAME)
              path = find(name)
              unless path
                where = dirs.empty? ? "no drum map folders (set $#{ENV_VAR} or use #{Internal.user_data_dir('drum_maps')})" : "folders #{dirs.join(', ')}"
                raise ArgumentError, "No drum map #{name.inspect} (#{where}; maps: #{names.map(&:inspect).join(', ')})#{Form.suggest(name, names)}"
              end
              load(path)
            else
              raise ArgumentError, "A drum map is a name (:gm, a map file's name), a DrumMap, or a Hash of drum names to notes (got #{spec.class})"
            end
          end
          alias [] of

          # The map in the file at +path+ (see DrumMap), read again when the
          # file changes.
          def load(path)
            full = File.expand_path(path)
            stat = File.stat(full)
            key = [stat.mtime, stat.size]
            @cache_lock.synchronize do
              hit = @cache[full]
              return hit[1] if hit && hit[0] == key
            end
            map = parse(File.read(full, encoding: 'UTF-8'), name: File.basename(full, '.rb'), path: full)
            @cache_lock.synchronize { @cache[full] = [key, map] }
            map
          end

          # The map +text+ spells (a map file's contents; see DrumMap),
          # named +name+.  Raises ArgumentError for anything but a Hash of
          # plain values with the file keys.
          def parse(text, name:, path: nil)
            result = Prism.parse(text.to_s)
            where = path ? File.basename(path) : 'drum map text'
            raise ArgumentError, "#{where} doesn't parse as Ruby: #{result.errors.first.message}" unless result.errors.empty?
            body = result.value.statements.body
            raise ArgumentError, "#{where} holds one Hash (got #{body.length} statements)" unless body.length == 1
            h = begin
              RubyValue.literal(body[0])
            rescue ArgumentError => e
              raise ArgumentError, "#{where} holds plain values only (#{e.message})"
            end
            raise ArgumentError, "#{where} holds a Hash (got #{h.class})" unless h.is_a?(Hash)
            unknown = h.keys - FILE_KEYS
            unless unknown.empty?
              raise ArgumentError, "#{where}: unknown #{unknown.length == 1 ? 'key' : 'keys'} #{unknown.map(&:inspect).join(', ')} (keys: #{FILE_KEYS.map(&:inspect).join(', ')})" \
                                   "#{Form.suggest(unknown.first, FILE_KEYS) if unknown.first.is_a?(Symbol)}"
            end
            raise ArgumentError, "#{where} needs drums: { name => note or [notes] }" unless h[:drums].is_a?(Hash)
            new(name.to_sym, h[:drums], labels: h[:labels] || {}, title: h[:title], notes: h[:notes], path: path)
          end
        end
        @only = nil
        @cache = {}
        @cache_lock = Mutex.new

        # The map's name (a Symbol: the file's base name, :gm, or :custom).
        attr_reader :name

        # A title for people (a String or nil).
        attr_reader :title

        # Free text about the map, e.g. where it came from (or nil).
        attr_reader :notes

        # The file it came from, or nil.
        attr_reader :path

        # Drum names to their notes as given (Symbol => Array of Integers,
        # frozen): the first note is the name's own, later ones its
        # variants (see #entries).
        attr_reader :drums

        # Labels of notes (Integer => String, frozen).
        attr_reader :labels

        # +drums+ is a Hash of drum names (lower-case Symbols) to a note or
        # an Array of notes (0..127; see DrumMap), +labels+ notes to text.
        # +gm: true+ is for the built-in GM map: its notes are GM's own, so
        # every grid row name (aliases too) plays its GM note.
        def initialize(name, drums, labels: {}, title: nil, notes: nil, path: nil, gm: false)
          @name = name
          @title = title&.to_s&.freeze
          @notes = notes&.to_s&.freeze
          @path = path&.freeze
          @gm = gm
          raise ArgumentError, 'A drum map needs at least one drum' if drums.empty?

          @drums = drums.to_h { |n, v|
            raise ArgumentError, "Drum names are lower-case Symbols (got #{n.inspect})" unless n.is_a?(Symbol) && n.to_s.match?(NAME)
            list = Array(v).map { |x| DrumMap.check_note(x, n) }
            raise ArgumentError, "Drum #{n.inspect} needs at least one note" if list.empty?
            [n, list.freeze]
          }.freeze
          @labels = labels.to_h { |k, v|
            raise ArgumentError, "Drum map labels go by note number (got #{k.inspect} => #{v.inspect})" unless k.is_a?(Integer) && v.is_a?(String)
            [k, v.dup.freeze]
          }.freeze

          @index = {}
          @entries = []
          @drums.each { |n, list|
            list.each_with_index { |note, i|
              key = i == 0 ? n : :"#{n}#{i + 1}"
              raise ArgumentError, "Drum map #{name.inspect} names #{key.inspect} twice (a variant of #{n.inspect} and a drum of its own)" if @index.key?(key)
              @index[key] = note
              @entries << [key, note]
            }
          }
          @entries.freeze
          @by_note = {}
          @entries.each { |k, note| @by_note[note] ||= k }
          freeze
        end

        # A note number checked for a map: an Integer 0..127.
        def self.check_note(x, name)
          x = x.number if x.is_a?(MB::Sound::Note)
          raise ArgumentError, "Drum #{name.inspect} plays MIDI notes 0..127 (got #{x.inspect})" unless x.is_a?(Integer) && x.between?(0, 127)
          x
        end

        # Every name with its note, in the map's order: each drum, then its
        # variants numbered from 2 (`kick: [48, 36]` gives [:kick, 48],
        # [:kick2, 36]).
        def entries
          @entries
        end

        # Every name (see #entries).
        def names
          @entries.map(&:first)
        end

        # True for the built-in General MIDI map.
        def gm?
          @gm
        end

        # The note for +drum+: a name of this map (variants too), a name GM
        # or the grid rows know (through the GM drum it stands for), a
        # Note, or a number (as it is).  Returns nil for a name the map
        # doesn't have.
        def note(drum)
          case drum
          when Integer then drum
          when Numeric then drum
          when MB::Sound::Note then drum.number
          when Symbol
            return @index[drum] if @index.key?(drum)
            gm = Grid::GM_DRUMS[drum] || Grid::ROW_ALIASES[drum]
            return nil unless gm
            return gm if @gm
            Grid::GM_DRUMS.each { |n, v| return @index[n] if v == gm && @index.key?(n) }
            nil
          end
        end

        # The note for +drum+ (see #note), raising ArgumentError with the
        # map's names (and a guess) for a name it doesn't have.
        def note!(drum)
          n = note(drum)
          return n if n

          hint = drum.is_a?(Symbol) ? Form.suggest(drum, @gm ? Grid::GM_DRUMS.keys + Grid::ROW_ALIASES.keys : names) : ''
          hint = "\nDid you mean?  #{Grid::ROW_GUESSES[drum].inspect}" if hint.empty? && Grid::ROW_GUESSES.key?(drum)
          if @gm
            raise ArgumentError, "Unknown grid row #{drum.inspect}; use a GM drum name (#{names.first(6).join(', ')}, ...), a Note, a number, or map: {}#{hint}"
          end
          shown = names.first(8).map(&:to_s).join(', ')
          raise ArgumentError, "Drum map #{@name.inspect} has no drum #{drum.inspect} (#{shown}#{names.length > 8 ? ", ... #{names.length} names" : ''})#{hint}"
        end

        # The name of +note+ on this map (the first name for it in map
        # order), or nil.
        def name_of(note)
          @by_note[note]
        end

        # What +note+ plays on the kit (a label, else nil).
        def label(note)
          @labels[note]
        end

        # How grids and recipes print the map: its name (`:studio`), which
        # MB::Sound#grid's +map:+ loads again.
        def to_ruby
          @name.inspect
        end

        # The map as a map file's text (see DrumMap), which .parse reads
        # back to an equal map.
        def file_text
          lines = ['{']
          lines << "  title: #{@title.inspect}," if @title
          lines << "  notes: #{@notes.inspect}," if @notes
          lines << '  drums: {'
          w = @drums.keys.map { |k| k.to_s.length }.max + 1
          @drums.each { |k, list| lines << "    #{"#{k}:".ljust(w)} #{list.length == 1 ? list[0] : "[#{list.join(', ')}]"}," }
          lines << '  },'
          unless @labels.empty?
            lines << '  labels: {'
            @labels.sort.each { |n, l| lines << "    #{n} => #{l.inspect}," }
            lines << '  },'
          end
          lines << '}'
          lines.join("\n") << "\n"
        end

        def ==(other)
          other.is_a?(DrumMap) && other.name == @name && other.drums == @drums && other.labels == @labels
        end
        alias eql? ==

        def hash
          [@name, @drums, @labels].hash
        end

        def to_s
          "drum map #{@name.inspect}#{" (#{@title})" if @title}: #{@entries.first(6).map { |k, n| "#{k} #{n}" }.join(', ')}#{@entries.length > 6 ? ", ... #{@entries.length} names" : ''}"
        end

        def inspect
          "#<#{self}>"
        end
      end

      class Clip
        # A clip with each note moved to the note of the same drum on
        # another kit (drum-grid-1): read by name on the +from:+ drum map
        # (General MIDI by default), played by that name's note on +map+
        # (a DrumMap, or a map file's name, see DrumMap.of).  Notes +from:+
        # doesn't name, or +map+ has no drum for, stay as they are (a
        # warning lists them).  So a GM capture plays on a kit with its own
        # layout: `take.remap(:studio)`.
        def remap(map, from: :gm)
          to = DrumMap.of(map)
          source = DrumMap.of(from)
          missing = []
          moved = map_clip { |e|
            v = e.value
            next e unless v.is_a?(Integer)
            name = source.name_of(v)
            n = name && to.note(name)
            next e.with(value: n) if n
            missing << v
            e
          }
          unless missing.empty?
            warn "remap: #{missing.uniq.sort.map { |v| "note #{v}#{" (#{source.name_of(v)})" if source.name_of(v)}" }.join(', ')} " \
                 "#{missing.uniq.length == 1 ? 'stays' : 'stay'} as played (#{source.name.inspect} doesn't name it or #{to.name.inspect} has no drum for it)"
          end
          moved
        end

        track_derivations(:remap)
      end

      class Kit
        # A Kit whose rows play their drum's note on another kit
        # (drum-grid-1): each row named by a drum (a name of +map+, or a GM
        # name or grid alias it knows; see DrumMap#note) plays that name's
        # note on +map+ (a DrumMap, or a map file's name).  Rows named by a
        # Note or number stay as they are; a name the map doesn't have
        # raises with the map's names.  So a beat written in GM names plays
        # on a kit with its own layout:
        #
        #     beat = grid(16, kick: 'x...x...', snare: '....x...', hat: 'x.x.x.x.').loop
        #     bg :drums, beat.remap(:studio)      # a track playing that kit
        def remap(map)
          to = DrumMap.of(map)
          Kit.new(@rows.to_h { |name, c|
            next [name, c] unless name.is_a?(Symbol)
            n = to.note!(name)
            [name, c.send(:map_clip) { |e| e.value.is_a?(Numeric) || e.value.is_a?(MB::Sound::Pitch) ? e.with(value: n) : e }]
          })
        end
      end
    end
  end
end
