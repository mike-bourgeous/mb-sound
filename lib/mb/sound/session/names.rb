module MB
  module Sound
    class Session
      # The Session's top-level names (contract K2 in
      # design/notes/arrangement.md): tracks, mute groups, and (later) knobs
      # share one namespace, so a scene can say `bass: bass_a, cut: 800`
      # without saying which is which.  +master+, +cue+, and +tempo+ are
      # reserved (scenes' and sections' `tempo:` changes the tempo; tempo-3).
      # Names are Symbols in Ruby; #path joins names into the
      # `player/node/lane` paths used for display and files.
      class Names
        # Names no track, group, or knob may take.
        RESERVED = [:master, :cue, :tempo].freeze

        # +knobs+ (a Session) answers for the knobs that sounds own
        # (Sounds#sound_knob?, #sound_knob_names), which claim no name: they
        # come and go with their sound.
        def initialize(knobs = nil)
          @kinds = {}
          @mutex = Mutex.new
          @knobs = knobs
        end

        # Claims +name+ for a +kind+ (:track, :group, :knob, ...).  Claiming
        # a name again for the same kind is fine.  A name that is already
        # another kind, or reserved, goes through MB::Sound.live_error
        # (raises in scripts and specs; warns and returns nil live).
        # Returns true if the name is claimed.
        def claim(name, kind)
          raise ArgumentError, "Names must be Symbols (got #{name.inspect})" unless name.is_a?(Symbol)

          error = @mutex.synchronize {
            if name == :tempo
              ":tempo is reserved (a scene's tempo: changes the tempo); name the #{kind} something else, like :pace (tempo :pace follows a knob)"
            elsif RESERVED.include?(name)
              "#{name.inspect} is reserved"
            elsif @kinds[name] && @kinds[name] != kind
              "#{name.inspect} is already a #{@kinds[name]}; pick another name for the #{kind}"
            else
              @kinds[name] = kind
              nil
            end
          }

          return true if error.nil?
          MB::Sound.live_error(ArgumentError.new(error))
          false
        end

        # The kind +name+ was claimed for, or nil.
        def kind(name)
          @mutex.synchronize { @kinds[name] } || (:knob if @knobs&.sound_knob?(name))
        end

        # Frees +name+.
        def release(name)
          @mutex.synchronize { @kinds.delete(name) }
        end

        # A Hash from name to kind.
        def to_h
          own = @knobs ? @knobs.sound_knob_names.to_h { |n| [n, :knob] } : {}
          own.merge(@mutex.synchronize { @kinds.dup })
        end

        # Joins name parts into a display path, e.g. `path(:bass, :cut, 3)`
        # is "bass/cut/3".  Paths are for display and files; Ruby code uses
        # Symbols and Arrays.
        def self.path(*parts)
          parts.join('/')
        end
      end

      # A name with structure (s-names, omnibus17): Session names join
      # parts with a slash, the first part being the owner (a track,
      # player, or rack), the last the leaf:
      #
      # | name                | what it is                                  |
      # |---------------------|---------------------------------------------|
      # | :"lead/live"        | track :lead's monitor player (#monitor?)    |
      # | :"lead/cue"         | track :lead's cue player (#cue?)            |
      # | :"lead/wire"        | track :lead's wire input (#wire?; a MIDI    |
      # |                     | input name, not a player)                   |
      # | :"bass/level"       | player :bass's level knob (#level?)         |
      # | :"kick/key"         | player :kick's key level knob (#key?)       |
      # | :"pad/pan"          | player :pad's pan knob (#pan?)              |
      # | :"bass/legato"      | track :bass's legato knob (#legato?)         |
      # | :"pad/auto"         | player :pad's automation level (#auto?)     |
      # | :"bass/cutoff"      | a track knob (a patch param, a live literal)|
      # | :"dub/space"        | rack :dub's knob :space                     |
      # | :"bass/dub/space"   | that knob's instance in player :bass        |
      #
      # Name[x] parses a Symbol (or passes an Integer player name through:
      # its owner and leaf are itself) into this frozen value, cached per
      # name, so render paths can ask without allocating.  Every place that
      # builds or takes apart such a name goes through here (a guard spec,
      # spec/lib/mb/sound/session/name_spec.rb, fails on hand parsing).
      class Name
        # The leaf of a track's monitor player (Arrangement::Recording).
        MONITOR = 'live'

        # The leaf of a track's cue player (Session::Cue).
        CUE = 'cue'

        # The leaf of a track's wire input: the private Session MIDI input
        # a stream wired into the track plays into (`wire :lead, stream`;
        # Arrangement::Recording, Session::MidiIn).
        WIRE = 'wire'

        # The leaf of a player's level knob (Session::Faders).
        LEVEL = 'level'

        # The leaf of a player's key level knob (Session::Faders): how hard
        # it drives the sidechain readers that read it.
        KEY = 'key'

        # The leaf of a player's pan knob (Session::Faders): where the
        # strip places it between left and right, with its level.
        PAN = 'pan'

        # The leaf of a player's automation level knob (Session::Faders):
        # the gain scenes and sections set, referenced to (multiplying) its
        # level, which the console's `level` sets.
        AUTO = 'auto'

        # The leaf of a track's legato knob (Session::Faders): how much of
        # their lengths its clip's notes sound for.
        LEGATO = 'legato'

        # (parsed names; cleared when it grows past CACHE_LIMIT)
        @cache = {}
        @cues = {} # (see .cue)
        CACHE_LIMIT = 4096

        class << self
          # The parsed Name of +name+ (a Symbol or Integer; Strings are
          # read as Symbols).
          def [](name)
            return name if name.is_a?(Name)
            hit = @cache[name]
            return hit if hit
            @cache.clear if @cache.size >= CACHE_LIMIT
            @cache[name] = new(name)
          end

          # --- names as text ---------------------------------------------
          #
          # What takes a name apart that isn't about one Name's parts: a path
          # given (a String or Symbol, maybe relative to its track), the names
          # below another, the words of one segment.  Nothing else in lib/ cuts
          # a name.

          # True for a name with an owner (:"lead/cutoff"), a path.
          def path?(name) = name.to_s.include?('/')

          # +name+ as a Symbol where it is a path typed as a String
          # ("lead/cutoff"); anything else as it is.
          def typed(name) = name.is_a?(String) && path?(name) ? name.to_sym : name

          # [owner, the rest] of path +name+, Strings (["lead", "lp4/cutoff"]
          # for :"lead/lp4/cutoff"); the rest is nil without a slash.
          def split(name)
            owner, rest = name.to_s.split('/', 2)
            [owner, rest]
          end

          # [everything before the leaf, the leaf] of +name+, Strings
          # (["lead/lp4", "cutoff"]); the first is "" without a slash.
          def cut(name) = name.to_s.rpartition('/').values_at(0, 2)

          # The segments of path +name+, Strings, as many as there are slashes
          # and one.
          def segments(name) = name.to_s.split('/')

          # How many slashes +name+ has.
          def depth(name) = name.to_s.count('/')

          # True if +name+ is below +path+ (:"lead/lp4/cutoff" below :lead and
          # below :"lead/lp4").
          def under?(name, path)
            # (asked of every knob: no String is made for two Symbols)
            s = name.is_a?(Symbol) ? name.name : name.to_s
            p = path.is_a?(Symbol) ? path.name : path.to_s
            s.start_with?(p) && s.getbyte(p.bytesize) == 47
          end

          # True if +path+ ends with +rest+, at a segment, and is longer.
          def ends?(path, rest) = path.to_s.end_with?("/#{rest}")

          # +name+ from below +path+ on, a String ("lp4/cutoff" for
          # :"lead/lp4/cutoff" below :lead); all of it where it isn't below.
          def below(name, path) = name.to_s.delete_prefix("#{path}/")

          # Path +name+ with its beginning +from+ now +to+, a String; as it is
          # where it is neither +from+ nor below it.
          def moved(name, from, to)
            s = name.to_s
            s == from.to_s || under?(s, from) ? "#{to}#{s[from.length..]}" : s
          end

          # The first of the beginnings of path +name+ (itself, then without its
          # leaf, ...) the block accepts and what follows it ("" or "/cutoff"),
          # or nil.
          def beginning(name)
            head = name.to_s
            rest = ''
            until yield(head)
              at = head.rindex('/') or return nil
              rest = "#{head[at..]}#{rest}"
              head = head[0...at]
            end
            [head, rest]
          end

          # Segment +word+ as the +i+th of its word: "lp4", "lp4[1]", ...
          def numbered(word, i) = i.zero? ? word.to_s : "#{word}[#{i}]"

          # The word of segment +seg+ without its number ("lp4" for "lp4[1]").
          def word(seg) = seg.to_s.sub(/(?<=.)\[\d+\]\z/, '')

          # True for a segment with a number ("lp4[1]").
          def numbered?(seg) = seg.to_s.match?(/[\w)]\[\d+\]\z/)

          # The number of segment +seg+ (1 for "lp4[1]", 0 for "lp4").
          def number(seg) = seg.to_s[/\[(\d+)\]\z/, 1].to_i

          # [source, setting] of leaf +leaf+ of a cable ("env.amount": "env" and
          # "amount"); the setting is nil for any other.
          def cable_leaf(leaf)
            source, setting = leaf.to_s.split('.', 2)
            [source, setting]
          end

          # True for the amount of a cable (:"lead/cutoff/lfo.amount").
          def amount?(name) = name.to_s.end_with?('.amount')

          # True for a name that may be a send's (:"keys>verb"): only a Session
          # knows it from a track someone called so (Session::Lookup#whose).
          def arrow?(name) = name.is_a?(Symbol) && name.name.include?('>')

          # The path of the cable that +name+ is the amount or level of
          # ("cutoff/lfo" for "cutoff/lfo.amount"), or nil.
          def cable_of(name) = (s = name.to_s).match?(/\.(amount|level)\z/) ? s.sub(/\.(amount|level)\z/, '') : nil

          # Joins +parts+ into a name: join(:bass, :cutoff) is
          # :"bass/cutoff" (an Integer player name joins as its digits).
          def join(first, *parts)
            return :"#{first}/#{parts[0]}" if parts.length == 1 && !first.is_a?(Array) && !parts[0].is_a?(Array)
            [first, *parts].join('/').to_sym
          end

          # The track whose monitor player +name+ is (:lead for
          # :"lead/live"), or nil (also for anything not a Symbol).
          def monitored(name)
            name.is_a?(Symbol) ? self[name].monitored : nil
          end

          # The name whose cue player +name+ is (:lead for :"lead/cue"), or
          # nil (also for anything not a Symbol).
          def cued(name)
            name.is_a?(Symbol) ? self[name].cued : nil
          end

          # Track +track+'s monitor player name (:"lead/live").
          def monitor(track)
            join(track, MONITOR)
          end

          # Player +name+'s cue player name (:"lead/cue"), kept per name (a
          # control surface asks for every track's four times a second).
          def cue(name)
            hit = @cues[name]
            return hit if hit
            @cues.clear if @cues.size >= CACHE_LIMIT
            @cues[name] = join(name, CUE)
          end

          # Track +track+'s wire input name (:"lead/wire"; a Session MIDI
          # input, see Session::MidiIn).
          def wire(track)
            join(track, WIRE)
          end

          # The track whose wire input +name+ is (:lead for :"lead/wire"),
          # or nil (also for anything not a Symbol).
          def wired(name)
            name.is_a?(Symbol) ? self[name].wired : nil
          end

          # Player +name+'s level knob name (:"bass/level").
          def level(name)
            join(name, LEVEL)
          end

          # Player +name+'s key level knob name (:"kick/key").
          def key(name)
            join(name, KEY)
          end

          # Player +name+'s pan knob name (:"pad/pan").
          def pan(name)
            join(name, PAN)
          end

          # Player +name+'s automation level knob name (:"pad/auto").
          def auto(name)
            join(name, AUTO)
          end

          # Track +name+'s legato knob name (:"bass/legato").
          def legato(name)
            join(name, LEGATO)
          end

          # Leaves that mean something of their own (#monitor?, #cue?,
          # #level?, #key?, #pan?, #auto?, #legato?), which a track param's knob
          # can't take.
          RESERVED_LEAVES = [MONITOR, CUE, LEVEL, KEY, PAN, AUTO, LEGATO].freeze

          # Track +track+'s knob for patch param +param+ (:"bass/cutoff"):
          # the one knob name rule for preset params, bound literals, and
          # library entry params (knobs-1, D5: knobs are named in full, so a
          # param written with a short alias of the Param names table, like
          # a document's `param :reso`, is :"bass/resonance"; #full_name).
          # A param named like a reserved leaf gets a prefix:
          # :"bass/patch_level", since :"bass/level" is the track's level.
          def param(track, param)
            leaf = MB::Sound::Param.full_name(param.to_sym).to_s
            join(track, RESERVED_LEAVES.include?(leaf) ? "patch_#{leaf}" : leaf)
          end

          # The leaf group of a track's effect insert knobs (#insert_param).
          INSERT = 'fx'

          # Track +track+'s knob for param +param+ of its effect insert
          # (:"pad/fx/cutoff"; fx-recipes-1): named like a patch param
          # (#param) under the insert, so it never meets the instrument's.
          def insert_param(track, param)
            join(join(track, INSERT), MB::Sound::Param.full_name(param.to_sym).to_s)
          end

          # The full knob name a short one stands for (:"bass/resonance"
          # for :"bass/reso": the leaf through Param::NAME_ALIASES), or nil
          # when +name+'s leaf is no alias (or +name+ is plain or not a
          # Symbol).  Session::Knobs resolves typed short names through it.
          def full_name(name)
            return nil unless name.is_a?(Symbol)
            nm = self[name]
            return nil if nm.plain?
            full = MB::Sound::Param::NAME_ALIASES[nm.leaf] or return nil
            join(nm.base, full)
          end

          # The name of the send from player or bus +name+ to bus +bus+, its
          # amount's knob (:"keys>verb"; Session::Rows).
          def send_knob(name, bus)
            :"#{name}>#{bus}"
          end

          # The hidden knob name of the mode of the send from player
          # +name+ to bus +bus+ (:"keys>verb/pre", 1 pre-fader, 0
          # post-fader; Session::Buses).
          def send_mode_knob(name, bus)
            :"#{name}>#{bus}/pre"
          end

          # The hidden knob name of what mutes the send from +name+ to +bus+
          # (:"keys>verb/on"; Session::Rows).
          def send_gate_knob(name, bus)
            :"#{name}>#{bus}/on"
          end
        end

        # The name as given (a Symbol, or an Integer player name).
        attr_reader :symbol

        # The parts (frozen Strings; one for a plain name).
        attr_reader :parts

        def initialize(name)
          name = name.to_sym if name.is_a?(String)
          raise ArgumentError, "Names are Symbols or Integers (got #{name.inspect})" unless name.is_a?(Symbol) || name.is_a?(Integer)
          @symbol = name
          @parts = (name.is_a?(Symbol) ? name.name.split('/', -1) : [name.to_s]).map(&:freeze).freeze
          @parts = [name.to_s.freeze].freeze if @parts.empty? || @parts.any?(&:empty?)
          @owner = @parts.length == 1 ? name : @parts.first.to_sym
          @leaf = @parts.length == 1 ? name : @parts.last.to_sym
          @base = @parts.length == 1 ? nil : @parts[0...-1].join('/').to_sym
          freeze
        end

        # The first part as a name (:bass for :"bass/dub/space"; the name
        # itself for a plain name).
        attr_reader :owner

        # The last part (:space for :"bass/dub/space"; the name itself for
        # a plain name).
        attr_reader :leaf

        # Everything before the leaf (:"bass/dub" for :"bass/dub/space"),
        # or nil for a plain name.
        attr_reader :base

        # True for a plain name (one part).
        def plain?
          @parts.length == 1
        end

        # True for a track's monitor player name (:"lead/live").
        def monitor?
          !plain? && @parts.last == MONITOR
        end

        # True for a cue player name (:"lead/cue").
        def cue?
          !plain? && @parts.last == CUE
        end

        # True for a track's wire input name (:"lead/wire").
        def wire?
          @parts.length == 2 && @parts.last == WIRE
        end

        # True for the name of a send, and of its amount's knob (:"keys>verb").
        def send?
          plain? && @symbol.is_a?(Symbol) && @symbol.name.include?('>')
        end

        # Whose this is: the track, player, bus, or rack that a set needs for a
        # line about it to mean something.  The #owner, but of a send and what
        # is on it (:"keys>verb", :"keys>verb/lfo") the sender, :keys.  Only a
        # Session knows a send from a track someone called :"a>b"
        # (Session::Lookup#whose).
        def whose
          first = @symbol.is_a?(Symbol) ? @parts.first : nil
          first&.include?('>') ? first[/\A[^>]*/].to_sym : @owner
        end

        # The bus the send this is, or is on, goes to (:verb), or nil.
        def send_to
          @symbol.is_a?(Symbol) ? @parts.first[/>(.*)\z/, 1]&.to_sym : nil
        end

        # True for a player's level knob name (:"bass/level").
        def level?
          @parts.length == 2 && @parts.last == LEVEL
        end

        # True for a player's key level knob name (:"kick/key").
        def key?
          @parts.length == 2 && @parts.last == KEY
        end

        # True for a player's pan knob name (:"pad/pan").
        def pan?
          @parts.length == 2 && @parts.last == PAN
        end

        # True for a player's automation level knob name (:"pad/auto").
        def auto?
          @parts.length == 2 && @parts.last == AUTO
        end

        # True for a track's legato knob name (:"bass/legato").
        def legato?
          @parts.length == 2 && @parts.last == LEGATO
        end

        # True for a knob of a player's strip, made when first set and kept
        # with the name (Session::Faders).
        def strip? = level? || auto? || key? || pan? || legato?

        # The track whose monitor player this is (:lead for :"lead/live"),
        # or nil.
        def monitored
          monitor? ? @base : nil
        end

        # The name whose cue player this is (:lead for :"lead/cue"), or nil.
        def cued
          cue? ? @base : nil
        end

        # The track whose wire input this is (:lead for :"lead/wire"), or
        # nil.
        def wired
          wire? ? @base : nil
        end

        # The player name whose strip (mute, solo, level, routes) this
        # player follows: a monitor's or cue player's track, else itself.
        def strip_owner
          monitored || cued || @symbol
        end

        def to_sym
          @symbol
        end

        def to_s
          @symbol.to_s
        end

        def inspect
          "#<Session::Name #{@symbol.inspect}>"
        end

        def ==(other)
          other.is_a?(Name) && other.symbol == @symbol
        end
        alias eql? ==

        def hash
          @symbol.hash
        end
      end
    end
  end
end
