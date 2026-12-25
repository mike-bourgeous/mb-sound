module MB
  module Sound
    class Session
      # A container (live knobs M1a; plan.md §1): the named scope a sound
      # lives in, a track's instrument or a console player (`bg :wah,
      # ...`), whose every declared parameter (GraphNode::Declared) is a
      # cell reachable by a path:
      #
      #     :"lead/cutoff"                 # the panel: a param of the instrument's code
      #     :"lead/filter/drive"           # a node named in the code (.named('filter'))
      #     :"wah/lp4/resonance"           # a node by its DSL word (lp4[1] is the second)
      #     :"lead/filter/cutoff/env.amount" # a cable written in code: its amount
      #
      # A cell is a Session knob named by its path, at the value the code
      # wrote (or the class's default), with a GraphNode::Knob::Cell
      # beside it holding what was written and what the definition holds.
      # Every node of the sound that the path names reads it: a Synth's
      # lanes are the container's members (the first group: one cell every
      # lane reads, matched by build order), so `turn :"lead/filter/drive",
      # 2` turns all eight voices at the next block, with no re-plan.  A
      # parameter the code gave a knob (the instrument's panel param, a
      # `knob(:x)`) is that knob: no second cell.
      #
      # The container is a scope beside the graph, not a node in it (S2:
      # plans and fusions untouched).  It grows into the shared core for
      # bundles, spreads, and unison copies (the maintainer's answer,
      # 2026-12-19): members are an index into the same paths, and a
      # parameter's sharing rule (shared here; spread and per-member later)
      # says how a member reads its cell.
      class Container
        # One parameter path: its +knob+ (the cell, or the knob a panel
        # param or `knob(:x)` passed in), its +kind+ (how the path
        # was named, Knob::Cell#kind: :panel, the instrument's; :named, a node
        # named in the code; :role, a node by its DSL word; or :signal for
        # a parameter a signal drives, :per_channel for one the code gave
        # each channel its own number: nothing to turn there yet), the
        # +nodes+ reading it ([node, param name] pairs, every member's),
        # and the node's declaration.  +home+ is the container's name.
        Entry = Struct.new(:path, :kind, :knob, :refs, :declaration, :home, keyword_init: true) do
          # (another track's knob that the path reads, :"pad/lp4/cutoff" on
          # :"lead/cutoff", is the one that track has now)
          def knob
            k = self[:knob]
            k&.sound && k.sound.name != home ? k.now : k
          end

          # The nodes reading the path that are still alive ([[node, param
          # name], ...]): held weakly, so a container never keeps an old
          # build (a patch check's, a redefined track's) alive.
          def nodes
            list = []
            refs.each { |n, p| list << [n, p == :__panel ? nil : p] }
            list
          end

          # Notes +node+ reading the path as parameter +pname+.
          def note_node(node, pname)
            refs[node] = pname || :__panel
          end
        end

        # One thing a re-run couldn't keep (see #rerun!): the +path+, what
        # it was (+was+), what it is now (+now+), the +reason+, and the console
        # +line+ that puts it back.
        Dropped = Data.define(:path, :was, :now, :reason, :line) do
          def to_s = "#{path}: #{reason} (#{line} puts it back)"
        end

        # One line of an old set that names nothing now: no line puts it back.
        Lost = Data.define(:path, :was, :now, :reason, :line) do
          def to_s = "#{path}: #{reason}"
        end

        # What a re-run kept (paths of edited cells it carried) and what it
        # couldn't keep (Dropped); #lines says it at the console.  +turns+
        # are the knobs the new code moves.
        Rerun = Data.define(:name, :kept, :dropped, :turns) do
          def initialize(name:, kept:, dropped:, turns: [])
            super
          end

          def empty? = kept.empty? && dropped.empty?

          # Turns the knobs the new code set (+turns+: [[knob, value], ...])
          # at whole note +time+, where the new definition lands (now when
          # nil), so the sound playing until then keeps its values.
          # +after+: see Session#turn_with_sound.
          def land(session, time = nil, after: nil)
            turns.each { |k, v| session.turn_with_sound(k, v, time, after: after) }
            self
          end

          # One line for what was kept, one per thing dropped.
          def lines
            out = []
            out << "#{name.inspect} kept your #{kept.length == 1 ? 'edit' : 'edits'}: #{kept.join(', ')}" unless kept.empty?
            dropped.each { |d| out << "#{name.inspect} #{d}" }
            out
          end
        end

        # The container's name (a track or player name).
        attr_reader :name

        # The Session.
        attr_reader :session

        # True when every declared parameter of the sound is a cell (a
        # track `design` opened, a console player); else the container holds
        # its panel only (the track's knobs) and the parameters a `with`
        # writes (live knobs M1b: every track is a container, its inner
        # numbers stay numbers until it is designed).
        attr_accessor :inner

        # The knobs this sound owns ({ name => GraphNode::Knob }; Sounds): its
        # panel, its cells, and its live cables' amounts.  (The Session's
        # knob lock guards it.)
        attr_reader :table

        # True once a start of a graph built with it was queued (Session#add).
        attr_accessor :had_start

        # +after+ is the sound the track has when it gets this one: a controller
        # a knob of its name follows comes along, and with +cables+ (the same
        # instrument with other settings) its live cables do (#knob_made).
        # +lines+: it takes the lines a set document loading now gave the one
        # before (#take_lines).
        def initialize(session, name, inner: false, after: nil, cables: false, lines: false)
          @session = session
          @name = name.to_sym
          @inner = inner
          @table = {}
          @had_start = false
          @wanted = nil # (see #wants)
          @lines = nil # (see #take_lines)
          @after = after
          @keeps_cables = cables
          @overrides = {}
          @with_places = {} # (#with_places)
          @late = {}
          @made = {}
          @held_lines = {}
          @prior = nil
          @sound_step = nil
          @candidates = []
          @entries = {}
          @aliases = {}
          @offs = {} # (settings that can't turn as their builder's call was written: BuilderSection#off)
          @old_lanes = [] # (this build's voices' keys by an old set's rule: #legacy_paths!)
          @lock = Mutex.new
          # (weak: a container never keeps a build alive; research-knobs-s1
          # found every build's synth kept, 430 KB a lane each)
          @lane_keys = ObjectSpace::WeakKeyMap.new
          @adopted = ObjectSpace::WeakMap.new # (synths whose lanes were adopted; live knobs M4 wires member cables into their lanes)
          @seen = nil
          @last_seen = []
          @voiced = nil # (the knobs the voices of the build read, or what is after them: #voiced?)
          @shared_builds = nil
          @sharing = nil # (#voices_share?)
          @last_voiced = nil
          @comparing = nil
          @cables = []
          @same_sound = false
          @drive_mode = nil # (see #drive_mode)
          @saved = Set.new
          @read_names = Set.new # (knobs of the track's that its code reads itself: #list_unplaced!)
          # (all of them set here, nil until used, so every container has one
          # shape)
          @saved_written = @mismatches = @gone_keys = @gone_numbers = @uneven = nil
          @twins = @lined = nil # (#twin_of)
          @legacy = @legacy_map = @legacy_build = @legacy_overrides_done = @legacy_translated = nil
          @old_withs = false # (#old_withs!)
          @kit = nil
          @copies = nil # (#note_copies)
          @new_copies = nil # (the build's under way)
          @loops = nil # (the feedback loops of the graph being adopted)
          @shown = @defined = nil # (while it prints: container_printer.rb)
          take_lines(after) if lines && after
        end

        # The sound is the track's now (Session#take_sound): it lets go of the
        # one before.
        def made!
          was = @after
          @after = nil
          take_in!(was)
        end

        # True while it is built, before its line is accepted (#made!).
        def aside? = !@after.nil?

        # The knob +k+ of name +n+ that a build of this sound goes on with, or
        # nil where it makes its own: a set document's line, and the Session's
        # knobs once the sound is the track's.  Another sound's of the name, and
        # one of the user's while this sound is built aside (it is there again
        # when the line is undone), aren't.
        def usable(n, k)
          return @lines[n] if @lines&.key?(n)
          return k if k.nil? || @table[n].equal?(k)
          return nil if k.sound || aside? && !Arrangement::TrackKnobs.owned?(n)
          k
        end

        # A build of this sound reads knob +k+ as one of its own (its panel's, from
        # a set document's line): #take_in! takes it.
        def wants(k)
          @lock.synchronize { (@wanted ||= []) << k } unless k.sound
          k
        end

        # The Session's knobs that are cells of this sound (a set document's lines
        # for it, a bound number, one of the user's that its code reads) are its
        # own from here: called once a build of it is accepted.  One that takes the
        # place of a knob of +was+, the sound before, follows its controller, as
        # one made for this sound does (#knob_made).
        def take_in!(was = nil)
          prefix = "#{@name}/"
          wanted, lines = @lock.synchronize { [@wanted || [], @lines || {}].tap { @wanted = @lines = nil } }
          lines.each { |n, k| @session.share_knob(k, self) unless @table.key?(n) }
          @session.loose_knobs.each { |k|
            next unless k.name.to_s.start_with?(prefix) && !k.of_track
            next unless k.cell&.container.equal?(self) || wanted.any? { |w| w.equal?(k) }

            before = was&.table&.[](k.name)
            k.take_controller(before) if before && k.cc.nil?
            @session.own_knob(k, self)
          }
          self
        end

        # Knob +k+ is new in this sound (Session#knob): it follows the
        # controller the knob of its name followed in the sound before (or the
        # user's of that name), and its live cables ride on it too when the
        # instrument is the same.
        def knob_made(k)
          return k unless @after
          was = @after.table[k.name] || @session.loose_knob(k.name) or return k
          k.take_controller(was)
          return k unless @keeps_cables
          was.cables.each { |cb| copy_cable(cb, k) }
          k
        end

        # A cable on +k+ like +cb+, on the knob before it: the same source, so an
        # LFO goes on in phase, and an amount of its own.
        def copy_cable(cb, k)
          a = cb.amount
          amount = a.is_a?(GraphNode::Knob) ? @session.knob(Name.join(k.name, "#{cb.name}.amount"), nil, own: self, param: a.spec.param) : a
          if a.is_a?(GraphNode::Knob)
            amount.cable_amount = true
            amount.start_at(GraphNode::Knob.as_edited { a.latest_value })
          end
          mine = if cb.is_a?(Wire)
                   Wire.new(knob: k, name: cb.name, source: cb.source, amount: amount, curve: cb.curve)
                 elsif cb.member?
                   GraphNode::Knob::MemberCable.new(knob: k, name: cb.name, word: cb.word, amount: amount, curve: cb.curve, lanes: @session.member_lanes(k),
                                                      builds: @session.cable_builds(k)).attach_unbuilt!
                 else
                   GraphNode::Knob::Cable.new(name: cb.name, source: cb.origin, amount: amount, curve: cb.curve)
                 end
          k.add_cable(mine)
          mine.defined = cb.defined
          # (one that COMPARE had off is on: the new sound isn't compared)
          mine.on = false unless cb.on? || @after&.comparing&.each_value&.any? { |x| x.cables.include?(cb) }
          mine.muted = true if cb.muted?
        end
        private :copy_cable

        # Takes what a set document's lines say of the track's inner numbers
        # (#saved!, #legacy!), noted before its track line made this sound, and
        # the knobs its lines gave the sound of an earlier track line of it.
        def take_lines(from)
          @lines = from.table.select { |n, _| Arrangement::TrackKnobs.owned?(n) && @session.loose_knob(n).nil? }
          from.instance_exec { @lock.synchronize { [@saved, @saved_written, @legacy, @old_withs].tap { @saved = Set.new; @saved_written = @legacy = nil; @old_withs = false } } }.then { |saved, written, legacy, old_withs|
            @saved = saved
            @saved_written = written
            legacy!(legacy) if legacy
            @old_withs = old_withs
          }
        end
        private :take_lines

        # Notes knobs a set document's knob lines made for this container's
        # cells (+names+: :"a/lp4/cutoff", a designed track saved; the
        # loader's #reopen_designed): the build makes each a cell at the
        # code's number with the knob's value live, unnamed nodes' too.
        #
        # +written+ ({ name => number }, format 37's `written:`) is the
        # number the code wrote at each path when the set was saved: a
        # build whose code writes another number there keeps the code's,
        # and the line is listed (#mismatches, said at the console) rather
        # than landing on a node it wasn't turned on (K40 E, knobs fixes 3).
        def saved!(names, written: {})
          @lock.synchronize {
            names.each { |n| @saved << n.to_s }
            written.each { |n, v| (@saved_written ||= {})[n.to_s] = v }
          }
          self
        end

        # The saved knob lines a build of this container didn't apply,
        # because the code writes another number at their paths than the
        # set was saved against (Dropped: what the code writes now, what the
        # line was saved against, the `turn` that puts the value back).
        def mismatches
          @lock.synchronize { (@mismatches || []).dup }
        end

        # Marks this container's paths as a set saved before format 37
        # names them (the rule before K40: names, else call ordinals, else
        # build order; #legacy_keys_for): each build maps those keys to
        # the routes that name the same nodes now, gives the set's knob
        # lines (#saved!) and a library entry's `with` paths their new
        # paths, and #translate does the same for the set's other lines.
        # Another instrument is another sound, without it.  This is exactly as right as
        # the old load was: the old lines were written from the live build.
        #
        # +rule+ :routes is for a set of format 37 (OldNames.routes), :calls
        # for one before it (OldNames.calls).
        def legacy!(rule = :calls)
          @lock.synchronize { @legacy = rule; @legacy_map ||= {}; @legacy_build ||= {} }
          self
        end

        # Where the drive of this track's lp4 and diode filters that don't
        # say sits (Filter::FourPole.default_drive_mode): nil (the
        # default) or :input, on a track of a set saved before format 46,
        # so a library sound whose drive that set turned plays as it did.
        # Each definition of the track sets it (Arrangement#track), and undo
        # brings it back with the sound (#sound_state).
        def drive_mode = @lock.synchronize { @drive_mode }
        def drive_mode=(mode)
          mode = MB::Sound::Filter::FourPole.drive_mode_value(mode) unless mode.nil?
          @lock.synchronize { @drive_mode = mode }
        end

        # Marks this container's sound as the one a set of format 38 or later
        # plays.  A set from before 38, loaded and saved until 2026-12-24, could
        # keep in its `with` a name of its own format that nothing has now
        # (`L.inst.clean_808.with(env: { sustain: 0.0 })`), and was refused.
        # Such a name is told from a mistyped one by the old rules: one they
        # gave a number of this very sound that has no name now
        # (#note_old_withs) is said and left out, as in the old set, and any
        # other is an error.
        def old_withs!
          @lock.synchronize { @old_withs = true }
          self
        end

        # The rule a #legacy? container's old keys followed (see #legacy!).
        def legacy_rule = @lock.synchronize { @legacy }

        # True while this container reads paths by the rule before format
        # 37 (see #legacy!).
        def legacy? = @lock.synchronize { !!@legacy }

        # +path+ (:"a/env[1]/attack", or relative) as the path the node it
        # named before format 37 has now (:"a/filter/cutoff/env/attack"),
        # the same Symbol form as given; +path+ itself when this container
        # isn't #legacy? or its builds so far have no node of that old key.
        def translate(path)
          s = path.to_s
          full = s.start_with?("#{@name}/")
          rel = full ? s.delete_prefix("#{@name}/") : s
          map = @lock.synchronize { @legacy ? @legacy_map.dup : nil } or return path
          t = Container.translated(rel, map) or return path
          t = full ? "#{@name}/#{t}" : t
          path.is_a?(Symbol) ? t.to_sym : t
        end

        # The other paths +path+ (as #translate gave it) named in an old set,
        # those of the second synth in a track (#legacy_paths!).
        def twins(path)
          s = path.to_s
          rel = Container.normal(s.delete_prefix("#{@name}/"))
          heads = @lock.synchronize { @twins ? @twins.dup : EMPTY_TWINS }
          return [] if heads.empty?
          known = route_paths
          rel = ending_paths(rel).then { |e| e.length == 1 ? e[0] : rel } unless known.include?(rel)
          heads.filter_map { |n, first|
            next unless rel == first || rel.start_with?("#{first}/")
            t = "#{n}#{rel[first.length..]}"
            next unless known.include?(t) && @lock.synchronize { twin_of(t) } == rel
            Name.join(@name, t)
          }.uniq
        end
        EMPTY_TWINS = {}.freeze
        private_constant :EMPTY_TWINS

        # +rel+ (a relative path by the rule before format 37) with its
        # node key (its first segment) given its route from +map+ ({ old
        # key => new key }), or nil when +map+ has no such key or it maps
        # to itself.
        def self.translated(rel, map)
          rel = normal(rel)
          return map[rel] == rel ? nil : map[rel] if map.key?(rel)
          # (the longest beginning the map knows: a key may be a route,
          # :"lp4/cutoff/env")
          head = rel
          while (at = head.rindex('/'))
            head = head[0...at]
            next unless map.key?(head)
            return map[head] == head ? nil : "#{map[head]}#{rel[head.length..]}"
          end
          nil
        end

        # True inside #same_sound.
        def same_sound? = @same_sound

        # Runs the block (a save playing the entry it just wrote,
        # Library::TrackSound.play_saved) with this container's re-runs
        # keeping every edit, unnamed nodes' too, and saying nothing about
        # what they kept: the new definition plays the values it plays now.
        def same_sound
          @same_sound = true
          yield
        ensure
          @same_sound = false
        end

        # True inside #same_sound.
        def same_sound? = @same_sound

        # Prints a Rerun's lines at the console (dim live; plain in
        # scripts), if it has any.
        def self.say(rerun)
          return rerun if rerun.nil? || rerun.empty?
          rerun.lines.each { |l| $stdout.puts(MB::Sound.live? ? "\e[2m#{l}\e[0m" : l) }
          rerun
        end

        # The container adopting on this thread (see .adopting), or nil.
        def self.current
          Thread.current[:mb_sound_container]
        end

        # Runs the block with +container+ adopting the graph it returns, and
        # the lanes of the Synths built for it (#adopt).  Returns the block's
        # value.
        #
        # The Synths wait for the finished graph (.wait), which alone knows
        # which of them the track has: a build may try several and keep one,
        # and names counted as they were built gave a redefined track
        # :"t/lp4[4]/drive" (synth-names-1).
        def self.adopting(container)
          return yield if container.nil?
          container.building {
            waiting = []
            result = Internal.with_local(:mb_sound_container, container) {
              Internal.with_local(:mb_sound_waiting_synths, waiting) { yield }
            }
            graph = result if result.respond_to?(:sample) || result.is_a?(Array) || result.respond_to?(:outputs)
            container.adopt(graph || [], waiting)
            result
          }
        end

        # Has Synth +synth+ wait for its names and its plans until the build
        # under way on this thread is over (see .adopting).  False, with
        # nothing done, outside one.
        def self.wait(synth)
          !!Thread.current[:mb_sound_waiting_synths]&.push(synth)
        end

        # Runs the block as one build of the container's sound.  One that
        # raises leaves the container as it was (#abandon_build).
        def building
          begin_build
          result = yield
          end_build
          result
        rescue Exception # rubocop:disable Lint/RescueException
          abandon_build
          raise
        end

        # Lists the knobs that the track's effect insert made: it is built
        # after the patch, whose build's list (#end_build) hasn't them, and
        # they are part of the sound that a check which plays has built
        # (PatchCheck#check_build).
        def insert_built!(graph)
          @lock.synchronize { @seen = (@last_seen || []).dup }
          panel_scan
          @lock.synchronize {
            @last_seen = @seen if @seen
            @seen = nil
          }
          wire_insert!(graph)
        end

        # Gives the notes' cables on the settings of a track's effect insert
        # their places in +graph+, the patch through its insert: #adopt had the
        # patch alone, so such a cable went dead as the track was built again.
        def wire_insert!(graph)
          roots = (graph.respond_to?(:outputs) && !graph.respond_to?(:sample) ? graph.outputs : Array(graph)).select { |x| x.respond_to?(:sample) }
          all = Container.walk(roots)
          insert = Arrangement::Fx.insert_nodes(roots, all: all)
          wire_shared_cables(all.select { |n| insert.key?(n) }, all: all) unless insert.empty?
        end

        # Puts back what the container held before its latest build, which
        # was refused: its routes, and what its cells' code wrote (a number
        # a refused `with` gave played the next time the track's line ran;
        # review of knobs-exact-route-1, finding 4).  Nothing when that is
        # done already.
        def abandon_build
          prior = @lock.synchronize { @wanted = nil; @prior.tap { @prior = @seen = nil } } or return
          restore_sound(prior)
        end

        # What the container holds of its sound, for #restore_sound: its
        # routes, each cell's numbers and declaration, and which of the
        # track's knobs are cells, with what TrackKnobs noted for its panel,
        # and its filters' drive mode (not the knobs' values: those are turns,
        # with their own undo; but a switch's place in its list, #rechoose).
        def sound_state
          noted = Arrangement::TrackKnobs.noted(@session, @name)
          @lock.synchronize {
            cells = {}.compare_by_identity
            @entries.each_value do |e|
              k = e.knob
              c = k&.cell or next
              cells[k] ||= [c, c.written, c.defined, c.next_written, c.base, k.spec, k.spec.choices? ? k.latest_value : nil, c.kind] if c.container.equal?(self)
            end
            { copies: @copies, seen: @last_seen, voiced: @last_voiced, entries: @entries.transform_values { |e| [e, e.kind, e.knob, e.declaration] }, cells: cells, noted: noted, drive_mode: @drive_mode, owned: noted.keys.map { |k| [k, k.cell] } }
          }
        end

        # Puts back +state+ (#sound_state).  An undo leaves the knobs' Specs
        # (+specs+ false): they land with the sound it brings back
        # (SoundEdits::Landing).
        def restore_sound(state, specs: true)
          @lock.synchronize {
            @last_seen = state[:seen]
            @drive_mode = state[:drive_mode]
            @copies = state[:copies]
            @new_copies = nil
            @last_voiced = state[:voiced]
            @entries = state[:entries].transform_values { |e, kind, knob, declaration|
              e.kind = kind
              e.knob = knob
              e.declaration = declaration
              e
            }
          }
          Arrangement::TrackKnobs.restore_noted(state[:noted])
          # (a knob of the user's that the refused patch took for its panel)
          state[:owned].each { |k, c| k.cell = nil if c.nil? && k.cell&.container.equal?(self) }
          state[:cells].each do |k, (c, written, defined, next_written, base, spec, place, kind)|
            k.cell = c unless k.cell.equal?(c)
            c.written = written
            c.defined = defined
            c.next_written = next_written
            c.base = base
            c.kind = kind
            next if !specs || k.spec.equal?(spec)
            k.land_spec(spec)
            k.start_at(place) if place
          end
          self
        end

        # The undo participant of a change of the track's sound (a new
        # instrument or patch; Arrangement#track): puts back the
        # container's state before or after it (#sound_state).
        class SoundStep
          def initialize(container)
            @container = container
          end

          def restore_undo_state(state)
            @container.restore_sound(state, specs: false)
          end
        end

        # The container's one SoundStep (Session#note_undo_extra knows a
        # participant by identity).
        def sound_step
          @sound_step ||= SoundStep.new(self)
        end

        # Starts collecting the paths one build reads (see #end_build).
        def begin_build
          prior = sound_state
          @lock.synchronize {
            @prior = prior
            @seen = []
            @new_copies = {}
            @voiced = nil
            @overrides = {}
            @late = {}
            @made = {}
            @held_lines = {}
            @candidates = []
            @old_lanes = []
            @old_names = nil # (#note_old_withs)
            @legacy_build = {}
            @legacy_overrides_done = nil
          }
        end

        # Notes +path+ as one a `with` could name (for its errors).
        def note_candidate(path)
          @lock.synchronize { (@candidates ||= []) << Container.normal(path).to_s if @overrides.any? && !@candidates&.include?(Container.normal(path).to_s) }
        end

        # The paths the build just finished read (the latest definition's,
        # for #rerun!).  Raises ArgumentError for a `with` path no node of
        # the build has (Library::Variants: entries' paths resolve).
        #
        # A `with` path that is no route of the build is placed here, as
        # the shortest ending of one (with(env: { attack: 0.3 }) for
        # filter/cutoff/env/attack, as turns take it): only now is every
        # route known, so a path that is a route itself is always that
        # route's, whichever was adopted first (train 127: ladder_lead's
        # `env/decay` went to its `lp4/cutoff/env/decay`, and a set saved
        # with its own env turned didn't load).  An ending of two routes is
        # refused naming both.
        def end_build
          panel_scan
          missed = placed = late = held = have = nil
          @lock.synchronize {
            @last_seen = @seen if @seen
            @copies = @new_copies if @new_copies
            @new_copies = nil
            @last_voiced = @voiced if @seen
            @seen = nil
            # (what is inside a part: a kit's panel knobs, `snare/level`, are
            # there for every drum)
            built = (@last_seen || []).filter_map { |x| Name[x].parts.then { |a| a[0].to_s if a.length > 2 } }.to_set
            missed = @overrides.reject { |x, o| o[:used] || (o[:part] && !built.include?(Name[x.to_sym].parts.first.to_s)) }
            placed = @overrides.each_value.select { |o| o[:used] }
            late = @late || {}
            held = @held_lines || {}
            have = @candidates.dup
            @overrides = {}
            @late = {}
            @held_lines = {}
          }
          routed = missed.filter_map { |p, o|
            next if legacy? && gone?(p) # (an old set's name, whole: not the end of another's)
            ends = late.keys.select { |c| ends?(c, p) || ends?(old_path(c), p) }
            next if ends.empty?
            firsts = own_paths(ends)
            if firsts.length > 1
              raise Knobs::AmbiguousPath, "#{@name}: with(...) names #{Container.nested_text(p)}, the end of #{firsts.map { |e| Container.nested_text(e) }.join(' and of ')}: " \
                                          'give more of its route'
            end
            [p, ends, o[:value], o]
          }
          missed = missed.except(*routed.map(&:first))
          # (an old set's: the track plays without them, and says so)
          old = @lock.synchronize { @old_names }
          nowhere = legacy? ? missed : missed.select { |path, _| old&.include?(path) }
          missed = missed.except(*nowhere.keys)
          if missed.empty?
            @lock.synchronize {
              placed.each { |o| o[:given].each { |g| @with_places[g] = o[:at] } }
              routed.each { |_, routes, _, o| o[:given].each { |g| @with_places[g] = routes } }
              nowhere.each_value { |o| o[:given].each { |g| @with_places[g] = [] } }
            }
            nowhere.each { |path, o| not_placed!(Name.join(@name, path), o[:value].is_a?(Numeric) ? GraphNode::Knob.number(o[:value]) : o[:value].inspect, o[:value]) }
            routed.each { |_, routes, v| routes.each { |route| late[route].each { |place| place.call(v) } } }
            held.each_value(&:call)
            return
          end
          have = entries.keys if have.empty?
          have = have.map(&:to_s)

          p = missed.keys.first
          near = Container.ending_suggestions(p, have)
          hint = near.empty? ? GraphIO.suggest(p.to_s, have) : " (did you mean #{near.map { |n| Container.nested_text(n) }.join(', or ')}?)"
          raise ArgumentError, "#{@name}: with(...) names #{Container.nested_text(p)}, which #{@name}'s sound doesn't have" \
                               "#{hint} (a node named in its code takes a Hash: filter: { drive: 6.db })"
        end

        # Up to 3 of paths +have+ whose last segments are near +path+ (as
        # many segments as it has: `env/atack` is near
        # `filter/cutoff/env/attack`), the nearest first.
        def self.ending_suggestions(path, have, max: 3)
          p = path.to_s
          n = p.count('/') + 1
          limit = [1, p.length / 4].max
          have.filter_map { |c|
            tail = c.split('/').last(n).join('/')
            d = DidYouMean::Levenshtein.distance(p, tail)
            [d, c.length, c] if d <= limit && c != p
          }.sort.first(max).map(&:last)
        end

        # Values a `with` writes into this build by path ({ "filter/drive"
        # => 2.0 }; Library::Variants): each parameter at +path+ is a cell
        # at that value, written (the definition is the entry with them),
        # its code's own number kept as the cell's +base+ for printing.
        #
        # +parts+ are the first words of paths a build may lack (a kit's drums,
        # built where the clip plays them): a value for one that isn't there
        # waits for a build that has it.
        def override(values, parts = [])
          @lock.synchronize {
            values.each { |path, v|
              rel = Container.normal(path).to_s
              @overrides[rel] = { value: v, used: false, part: parts.include?(Name[rel.to_sym].parts.first.to_s), given: [rel], at: [] }
            }
          }
          self
        end

        # The paths that `with` path +path+ (as it was given) turned out to be
        # when the sound was built: none where it is from an old set and names
        # nothing any more (#not_placed!), nil where no build has had it yet (a
        # drum the clip doesn't play).
        def with_places(path)
          @lock.synchronize { @with_places[Container.normal(path).to_s]&.dup }
        end

        # :"filter/drive" as the with text that names it ("filter: { drive: ... }").
        def self.nested_text(path)
          *nodes, param = Name[path.to_sym].parts
          nodes.reverse.reduce("#{param}:") { |inner, n| "#{n}: { #{inner} }" }
        end

        # The entries by path ({ path => Entry }).
        def entries
          @lock.synchronize { @entries.dup }
        end

        # The Entry for +path+ (relative, :"filter/drive", or the full
        # :"lead/filter/drive"; `lp4[0]` is `lp4`), or nil.
        def entry(path)
          rel = relative(path)
          @lock.synchronize { @entries[rel] || @entries[@aliases[rel]] }
        end

        # The knob +path+ (relative or full) turns: its entry's, or nil.
        # Raises for a setting the builder's call can't turn as written
        # (BuilderSection#off).
        def cell_at(path)
          k = entry(path)&.knob
          # (an entry of a build that is gone keeps its knob)
          k = nil unless k && @session.knob_named(k.name).equal?(k)
          return k if k
          # (a scene's or section's, typed or in a take, from before format 44)
          k = @session.knob_named(Name.join(@name, path.to_s.delete_prefix("#{@name}/"))) if path.to_s.match?(PlayerWords::ANY)
          return k if k
          why = @lock.synchronize { @offs[relative(path)] } or return nil
          raise ArgumentError, "#{Name.join(@name, relative(path)).inspect} doesn't turn as the code wrote it: #{why}"
        end

        # Why the setting at relative path +path+ has no knob, or nil: what the
        # class of the node there says (Declared's exempt), or that its
        # builder's call takes it once (`turn :"pad/reverb/output_channels", 4`).
        def exempt_reason(path)
          at, _, leaf = Container.normal(path).rpartition('/')
          return nil if at.empty?
          e = entries.find { |p, _| p.to_s.rpartition('/').first == at }&.last or return nil
          node = e.nodes.first&.first
          section = node.is_a?(GraphNode::BuilderSection)
          holder = section ? node.builder : node.class
          why = holder.exempt_settings[leaf.to_sym] if holder.respond_to?(:exempt_settings)
          return why if why || !section || !GraphNode.method_defined?(node.word)
          m = GraphNode.instance_method(node.word)
          m = m.super_method || m # (past the wrapper that records calls)
          return nil unless m.parameters.any? { |t, n| t == :key && n == leaf.to_sym }
          "#{node.word} reads #{leaf}: once, as the sound is built; change it in the code"
        end

        # The other names of this container's paths ({ alias => path }):
        # an ADSR's :"amp_env/segment[0]/time" for :"amp_env/attack", a
        # segment list's :"env/attack" (GraphNode::Declared's aliases).
        def aliases
          @lock.synchronize { @aliases.dup }
        end

        # True if +rest+ is only the setting of a family's member in +path+ (`gain` in `eq/band[3]/gain`): too little to name
        # it.
        def inside_member?(path, rest)
          word = path.delete_suffix("/#{rest}")[/([A-Za-z_]\w*)\[\d+\]\z/, 1]
          !word.nil? && GraphNode::Declared.family_words.include?(word)
        end
        private :inside_member?

        # True if path +path+ ends with +rest+, at a segment, and +rest+ says
        # which member of a family it names (#inside_member?).
        def ends?(path, rest) = path.end_with?("/#{rest}") && !inside_member?(path, rest)
        private :ends?

        # +path+ relative to the container (:"filter/drive"), with `[0]`
        # dropped (the first of a kind is its word alone).
        def relative(path)
          s = path.to_s
          s = s.delete_prefix("#{@name}/")
          Container.normal(s).to_sym
        end

        # A path with `[0]` dropped where it counts nodes of one word
        # (:"lp4[0]/x" is :"lp4/x").  A family's first member keeps it
        # (:"band[0]/gain": the word alone is no path).
        def self.normal(path)
          path.to_s.gsub(/([A-Za-z_]\w*)\[0\]/) { GraphNode::Declared.family_words.include?($1) ? $& : $1 }
        end

        # [[knob, cable], ...] of its live cables.
        def live_cables = @table.values.flat_map { |k| k.cables.map { |cb| [k, cb] } }

        # True for a sound with a drum kit in it, whose voices are built as
        # they play.
        def kit? = !!@kit

        # The cells (knobs) of this container, in path order.
        def knobs
          entries.values.map(&:knob).compact.uniq
        end

        # Adopts +graph+ (a node, an Array of nodes, or a bundle): every
        # declared node in it gets its cells (see the class description), the
        # lanes of the Synths +waiting+ (.wait) among them, which then
        # install their plans.
        #
        # Each synth has names of its own.  The first in the graph, from the
        # output, has the ones it would have alone; the chain after them
        # counts on from what each would have alone (#past_lanes); and
        # another synth's names count on where one is taken (`synth(c) {
        # ...lp4(9000) } + synth(c) { ...lp4(500) }`: :"lead/lp4/cutoff" and
        # :"lead/lp4[1]/cutoff").  So adding a synth never renames another's
        # numbers, and code printed from the graph names it alike (a chain
        # after them does count past a word only the new one has).  A synth
        # built inside another's voices is one synth, a copy in each voice.
        def adopt(graph, waiting = [])
          roots = graph.respond_to?(:outputs) && !graph.respond_to?(:sample) ? graph.outputs : Array(graph)
          roots = roots.select { |r| r.respond_to?(:sample) }
          order = roots.empty? ? [] : Container.walk(roots)
          synths = order.grep(MB::Sound::Synth)
          @kit ||= order.any? { |n| n.is_a?(MB::Sound::Drums::Kit) } # (its voices build as they play: #list_unplaced!)
          unless @inner || overriding?
            waiting.each(&:prepare_lanes)
            return self
          end

          # (one the graph doesn't have was built and thrown away; where it
          # has none of them, what the patch returned may hide them, so they
          # are named too, after everything it shows)
          here = synths.each_with_object({}.compare_by_identity) { |s, h| h[s] = true }
          mine = waiting.select { |s| here.key?(s) }
          mine = waiting if (hidden = mine.empty?)
          mine.each(&:release_lanes)
          lanes = VoiceLanes.new(self, mine)
          inside = lanes.nodes
          # (a Synth built outside a container, a console player's: its
          # lanes stay as they are; changing a built Synth's lanes under its
          # idle-skipping and plan bookkeeping broke it (wavetable_song: a
          # NoteEnvelope's GM time branch destroyed while read).  Its voices
          # get cells when a designed track builds them, as M1b does for
          # every track.)
          synths.each { |s| s.lane_graphs.each { |g| g.each { |n| inside[n] = true } } if s.prepared? }
          chain = order.reject { |n| inside.key?(n) }
          routes = routes_of(chain)
          keys = past_lanes(keys_for(chain, routes), hidden ? [] : lanes.alone)
          lanes.name(routes.places.keys.grep(MB::Sound::Synth) | mine, keys, hidden: hidden)
          words = PlayerWords.new([*lanes.keys.values, keys], [*lanes.places, routes.places])
          lanes.rename(words)
          keys = keys.map { |n, k| [n, words.name(k)] }
          renamed!(words)
          # (every synth's old names before any takes a line by its new one)
          lanes.keys.each { |s, list| legacy_paths!(list, lanes.orders(s)[0], whole: lanes.whole(s)) if lanes.first?(s) }
          legacy_paths!(keys, chain, after: true)
          note_old_withs(mine.map { |s| lanes.whole(s) }, chain, [*lanes.keys.values.flatten(1), *keys].map(&:first))
          adopt_lanes(lanes)
          adopt_keyed(keys, replan: true, order: chain) unless chain.empty?
          wire_shared_cables(order)
          # (the rest too, if something the graph doesn't show plays one)
          waiting.each(&:prepare_lanes)
          self
        end

        # The Routes of the nodes +order+ (see #keys_for).
        def routes_of(order, **others) = Routes.new(order, **others) { |n| keyable?(n) }

        # +keys+ ([[node, key], ...]) with each unnamed node's key that a
        # Synth's voice already holds (+taken+: lane 0's keys) numbered on
        # at its place (`lp4` after the voice's `lp4` is `lp4[1]`), so a
        # track's chain after its synth (`synth { ... }.lp4(3000)`) has
        # cells of its own: before, both read the voice's.
        #
        # +apart+ numbers the channel copies of one call apart, as format 37
        # did here by accident (#legacy_paths!).
        def past_lanes(keys, taken, apart: false)
          return keys if taken.empty?
          used = taken.to_set
          # (the names the chain's own nodes keep: of `synth { ...lp4 }.lp4(600)
          # .lp4(700)`, the first is lp4[1] by itself, and the second counted
          # on to that name too; the two disagreed, and neither had a knob)
          kept = Set.new
          done = {}.compare_by_identity
          keys.map { |n, k|
            if !apart && (twin = Container.channel_twin(n, done))
              next [n, done[twin]]
            end
            # (a name the code gave stays; a label a library's words gave, `aclip
            # 40..110`, is none: a filter's clip after the synth had the knobs
            # of the one inside its voices)
            unless used.include?(k) && Container.anchor_name(n, NO_TOPS).nil?
              kept << k unless apart
              next [n, done[n] = k]
            end
            place, _, leaf = k.rpartition('/')
            word = leaf.sub(/\[\d+\]\z/, '')
            i = leaf[/\[(\d+)\]\z/, 1].to_i
            name = -> { [place, i == 0 ? word : "#{word}[#{i}]"].reject(&:empty?).join('/') }
            i += 1 while (try = Container.normal(name.())) && (used.include?(try) || kept.include?(try))
            used << (nk = name.())
            [n, done[n] = nk]
          }
        end

        # True while the build has `with` values to place (#override).
        def overriding?
          @lock.synchronize { !@overrides.empty? }
        end

        # Adopts every lane of the Synths of +lanes+ (a VoiceLanes, named), in
        # the order of their names, then has each install its plans, one in
        # another's voices first, as they were built.
        def adopt_lanes(lanes)
          lanes.keys.each do |synth, keys|
            @adopted[synth] = true
            lane0 = @lane_keys[synth] = keys.map { |n, k| [n.class, k] }
            # (what the first voice found holds for the others: SharedLane)
            shared = SharedLane.new unless overriding?
            made = GraphNode::Tee.collect_branches {
              lanes.orders(synth).each_with_index { |order, idx| adopt_lane(synth, order, idx, lane0, shared) }
            }
            synth.built_branches(made)
          end
          lanes.synths.each(&:prepare_lanes)
        end

        # Adopts lane +idx+ of +synth+ (its nodes +order+): +lane0+ ([class,
        # key] of each declared node) is the first lane's, and every lane's
        # nodes read the same cells, matched by build order (the same
        # recorded calls in the same order).
        # +shared+ is the SharedLane of this synth's voices (nil: each looks
        # everything up).
        def adopt_lane(synth, order, idx, lane0, shared = nil)
          keys = shared&.nodes(order) { |n| keyable?(n) }
          if keys.nil?
            keys = keys_for(order)
            shared&.first(order, keys)
          end
          unless keys.map { |n, _| n.class } == lane0.map(&:first)
            # (a voice of another shape keeps its numbers: its knobs
            # can't be shared with voice 0's, and since every track's
            # inner numbers are cells (live knobs M3b) a refusal would
            # refuse the track; the other voices turn)
            @lock.synchronize { (@uneven ||= Set.new) << idx }
            return
          end
          keys = keys.each_with_index.map { |(n, _), i| [n, lane0[i][1]] }
          adopt_keyed(keys, replan: false, order: order, shared: shared)
          # (adopting gave a filter's plain input a strip with a level)
          strips = order.select { |n| n.respond_to?(:input_strip!) }.map { |n| GraphNode.climb_tee_tree(n.sources[:input]) }
          wire_member_cables(synth, idx, order | strips)
        end

        # Member cables (live knobs M4, GraphNode::Knob::MemberCable) on
        # the knobs lane +idx+ of +synth+ reads reach it as it builds
        # (a re-run, the same instrument with other settings), before its
        # plans install.
        # +only+ ({ knob => true }) leaves out parameters that read another.
        def wire_member_cables(synth, idx, order, only: nil)
          each_place(order) do |node, at, v|
            next if voices_share?(synth, node)

            wire_place(node, at, v, only) { [synth.lanes[idx], synth.sample_rate, synth] }
          end
        end

        # The same for what reads a knob after the voices, or in a sound
        # without a synth: +nodes+ are the graph's, those in voices among them
        # or not.
        def wire_shared_cables(nodes, only: nil, all: nodes)
          inside = @session.in_voices(all)
          places = {}.compare_by_identity
          # (the level of a filter's plain input is a strip of its own)
          strips = nodes.select { |n| n.respond_to?(:input_strip!) }.map { |n| GraphNode.climb_tee_tree(n.sources[:input]) }
          each_place((nodes | strips).reject { |n| inside.key?(n) }) do |node, at, v|
            # (another sound's: it hears the knob, not its cables)
            r = GraphNode.climb_tee_tree(v)
            next if r.is_a?(GraphNode::Knob::Reader) && r.by_name? && r.knob.sound

            wire_place(node, at, v, only) {
              place = places.fetch(node) { places[node] = GraphNode::Knob::SharedPlace.at(node, all, inside) }
              place && [place.stream, place.rate, place]
            }
          end
          @sharing = nil
          list = places.each_value.compact.map(&:__id__)
          @lock.synchronize { @shared_builds = [*@shared_builds, *list].last(SHARED_BUILDS) } unless list.empty?
        end

        # True for a node that several voices of +synth+ read (kept for the
        # synth asked about last: its lanes are asked one after another).
        def voices_share?(synth, node)
          sharing = @sharing
          sharing = @sharing = [synth, @session.between_voices(synth)] unless sharing && sharing[0].equal?(synth)
          sharing[1].key?(node)
        end
        private :voices_share?

        # How many builds' places after the voices are remembered as there.
        SHARED_BUILDS = 64

        # The ids of the places after the voices of the latest builds
        # (Session#cable_builds).
        def shared_builds = @lock.synchronize { @shared_builds.to_a }

        # The places of +nodes+ (MemberCable.places), all found before the
        # first is wired: a cable that lands changes what a parameter reads.
        def each_place(nodes, &)
          list = []
          GraphNode::Knob::MemberCable.places(nodes) { |node, at, v| list << [node, at, v] if GraphNode::Declared.knob_of(v) }
          list.each(&)
        end
        private :each_place

        # Wires the cables of the knob that place +at+ of +node+ reads
        # (+value+), if it reads one; the block gives the lane there ([note
        # stream, rate, Synth]), or nil where no notes play.
        def wire_place(node, at, value, only)
          kn = GraphNode::Declared.knob_of(value) or return
          return if only && !only.key?(kn)

          lane = yield or return
          return if Run.enabled && !lane[2].is_a?(MB::Sound::Synth) # (a voice holds them, nothing after the voices yet)

          @lock.synchronize { (@voiced ||= {}.compare_by_identity)[kn] = true }
          at = [node, at, *lane]
          waiting = kn.waiting_cables
          if Run.enabled
            v = lane[2].voice(lane[0].index)
            v.session_here = @session
            (kn.cables + waiting).each { |cb| v.placed(cb) if cb.is_a?(Wire) && cb.member? }
            return
          end
          # (one that lands meanwhile is attached by now)
          late = waiting.reject { |cb| cb.prepare_more(*at) }
          (kn.cables + late).uniq.each do |cb|
            # (a second cable on the knob goes inside the first's map node: MemberCable#place)
            cb.add_lane(*at) if cb.member? && cb.attached? && !(waiting - late).include?(cb)
          end
        end
        private :wire_place

        # False if nothing of the latest build reads knob +k+ where a cable
        # of the notes' can enter (MemberCable.places), so that one on it moves
        # nothing there and can't be wired again (Session#wire_member): the
        # number is taken as the sound is built.  True too for a build whose
        # voices this container didn't adopt.
        def voiced?(k) = @last_voiced.nil? || @last_voiced.key?(k)

        # The Synths whose lanes this container adopted (live ones and
        # older builds still alive).
        def synths
          list = []
          @adopted.each { |syn, _| list << syn }
          list
        end

        # The nodes of +roots+' graphs in build order (inputs before the
        # nodes reading them), Tees passed through.
        def self.walk(roots)
          seen = {}.compare_by_identity
          roots.each { |r| r.graph(include_tees: true).reverse_each { |n| seen[n] = true } }
          seen.keys
        end

        # [[node, key], ...] for the declared nodes of +order+: each keyed by
        # its route (K40 C, knobs fixes 3, decided on his delegation from
        # the comparison of names and graph structure): the nearest name
        # downstream (a node the code named, `.named('filter')`; a kit
        # voice's library name, :kick; else the output) and the parameters
        # the route enters on the way, as cables are named:
        #
        #     filter                      # a node the code named
        #     filter/cutoff/env           # the envelope in the filter's cutoff
        #     amp_env                     # a recorded call at the output
        #     kick/mix, snare/env[2]      # inside a kit voice
        #
        # Signal inputs are transparent (a node in the filter's input is
        # `filter/lp4`); nodes of one word at one place are numbered
        # depth-first from the output, inputs in port order (`env`, then
        # `env[1]`, counted from 0).  A node two routes reach is named by
        # the first.  So a path follows the graph's shape, not the order the
        # code called things: a kit that built only the voices its scene
        # plays, or code printed into a set document, names each node as
        # the live build did (K40 b, his answer 2026-12-20).
        #
        # The channel copies of one call (a bundle's `.lp4(800)`, run once
        # per channel: a ChannelGroup) share their first copy's key, as a
        # Synth's lanes do, so one turn reaches every channel (train 123:
        # :dnb_reese's stereo lp4 made `lp4` and `lp4[1]`, each turning one
        # side); a parameter the code gave per-channel numbers stays as
        # written (see #per_channel?).
        #
        # A builder's section stands for the nodes it built
        # (`flanger/depth`): see Routes.
        #
        # +routes+ are the nodes' Routes when they are there already
        # (#routes_of).
        def keys_for(order, routes = routes_of(order))
          sections = {}.compare_by_identity
          order.flat_map { |n|
            sec = n.respond_to?(:builder_section) ? n.builder_section : nil
            next [[Container.holder(n), routes.keys[n]]] if keyable?(n) && routes.keys.key?(n) && sec.nil?
            next [] if sec.nil? || sections.key?(sec) || !routes.keys.key?(sec)
            sections[sec] = true
            [[sec, routes.keys[sec]]]
          }
        end

        # The node that declares node +n+'s settings: itself, or the one
        # behind a router (a filter bank with pans plays through its
        # FilterBank::Router; #declared_node).
        def self.holder(n) = n.respond_to?(:declared_node) ? n.declared_node : n

        # True for a node this container keys: a declared node that isn't a
        # derived map node (a slot this container made: never a path) or
        # another container's.
        def keyable?(n)
          n = Container.holder(n)
          n.is_a?(GraphNode::Declared) && !n.is_a?(GraphNode::BuilderSection::Setting) &&
            !(n.is_a?(GraphNode::MapNode) && n.derived?) &&
            !(n.container_path && !n.container_path.to_s.start_with?("#{@name}/"))
        end

        # The first channel copy of +n+ already keyed in +keys+, or nil.
        def self.channel_twin(n, keys)
          group = n.respond_to?(:channel_group) && n.channel_group or return nil
          group.members.find { |m| !m.equal?(n) && m.instance_of?(n.class) && keys.key?(m) }
        end

        # The name +n+ anchors a route with: the name its code gave it
        # when it is a path word (`.named('filter')`, `.named(:osc1)`), else
        # nil.  A label (`'clip 20..16000'`, `'key octaves'`, `'Accent
        # sweep'`: a library's words for a display) is no anchor: its node
        # is named by its route as an unnamed one is.  Nor is a kit voice's
        # graph top (+tops+; the voice's name is its anchor) or a Tee.
        def self.anchor_name(n, tops)
          return nil unless n.respond_to?(:named?) && n.named? && !tops.key?(n)
          return nil if n.is_a?(GraphNode::Tee) || n.is_a?(GraphNode::Tee::Branch)
          nm = n.is_a?(GraphNode::BuilderSection) ? n.graph_node_name.to_s : n.instance_variable_get(:@graph_node_name).to_s
          nm.match?(/\A[A-Za-z_]\w*\z/) ? nm : nil
        end

        # The word of an unnamed declared node in a route: its recorded
        # call's (`lp4`, `env`, `amp_env`; a channel copy's, the call that
        # made its bundle), a sum's `mix` (his K18, 2026-12-20: "use mix for
        # mix levels", `lead/mix/lp4.level`; `sum` before format 37), else
        # its class's (.word_of).
        def self.route_word(node)
          return 'mix' if node.is_a?(GraphNode::Strip)
          return node.word.to_s if node.is_a?(GraphNode::BuilderSection)
          rec = GraphNode::Recipe.record_of(node)
          # (a node behind a router, .holder: the call is its bundle's)
          rec ||= (b = GraphNode::Recipe.bundle_of(node)) && GraphNode::Recipe.record_of(b) unless Container.holder(node).equal?(node)
          call = rec&.call
          call = Arrangement::LiteralBinding.call_of(node.channel_group.bundle) if call&.name == :[] && node.channel_group&.bundle
          call&.name&.to_s || Container.word_of(node)
        end

        # [[node, key], ...] for the nodes of +order+ by the rule this
        # container's set was saved under (#legacy!; OldNames).
        def legacy_keys_for(order)
          keys = legacy_rule == :routes ? OldNames.routes(order, @name) : OldNames.calls(order, @name)
          order.filter_map { |n| [n, keys[n]] if keys.key?(n) }
        end

        # The other channel copies of +node+ (the members of its
        # ChannelGroup of its class), or an empty Array.
        def channel_copies(node)
          group = node.channel_group or return EMPTY
          group.members.select { |m| !m.equal?(node) && m.instance_of?(node.class) }
        end
        EMPTY = [].freeze
        NO_TOPS = {}.freeze
        private_constant :EMPTY, :NO_TOPS

        # True if the channel copies of +node+ read parameter +name+
        # differently (`.lp4(800, drive: channels(1, 2))`): one cell would
        # lose the difference, so the parameter stays as the code wrote it
        # (per-member cells are later: plan.md's shared core).
        def per_channel?(node, name)
          v = node.declared_value(name)
          channel_copies(node).any? { |m| !same_reading?(v, m.declared_value(name)) }
        end

        # True if declared values +a+ and +b+ read one path alike: the same
        # number, the same knob, the same map node, or both a signal
        # (nothing to turn).
        def same_reading?(a, b)
          return a == b unless a.respond_to?(:sample) && b.respond_to?(:sample)

          ka = GraphNode::Declared.knob_of(a)
          kb = GraphNode::Declared.knob_of(b)
          return ka.equal?(kb) if ka || kb

          ma = map_node_of(a)
          mb = map_node_of(b)
          return ma.equal?(mb) if ma || mb

          a.respond_to?(:sample) && b.respond_to?(:sample)
        end

        # The class word of a declared node without a recorded call.
        def self.word_of(node)
          case node
          when GraphNode::FourPole then node.kernel_filter.mode == :diode ? 'diode' : 'lp4'
          when GraphNode::MapNode then 'around'
          when GraphNode::PitchShifter then 'pitch_shift'
          when MB::Sound::Envelope then 'env'
          # (an anonymous class, a spec's or a script's own node: no name to
          # make a word of; every track's sums have wires named so since
          # live knobs M3b)
          else (node.class.name || 'node').split('::').last.gsub(/([a-z])([A-Z])/, '\1_\2').downcase
          end
        end

        # Applies the re-run rules after a new definition (the track's new
        # code, or `bg :wah, ...` again; plan.md §1, the maintainer's
        # answers 3 and 4): a panel, named-node, or cable parameter whose
        # value differs from what the old code wrote keeps it, unless the
        # new code changed that number (the code wins); the rest start
        # fresh at the new code's values.  Returns a Rerun: what was kept,
        # and what couldn't be (Dropped), each with the line that puts it
        # back.
        #
        # With +panel: :carry+ (a track `design` didn't open) the panel's
        # knobs are TrackKnobs' to carry, as before every track's inner
        # numbers were cells: their cells only learn the new code's
        # numbers, nothing turns, and nothing is said about them.
        def rerun!(defer: false, panel: nil)
          dropped = []
          kept = []
          turns = []
          seen, entries = @lock.synchronize { [@last_seen.to_set, @entries.dup] }
          done = {}.compare_by_identity # (a knob several paths name: the panel's cutoff is filter/cutoff too)
          entries.each_value do |e|
            k = e.knob
            c = k&.cell
            next unless c && c.container.equal?(self)
            # (a knob this line dropped, a kit's voice its clip doesn't
            # play: nothing to turn; its raise lost the line's undo step)
            next if seen.include?(e.path) && !@session.knob_named(k.name).equal?(k)
            next if done[k] && seen.include?(e.path)
            done[k] = true if seen.include?(e.path)
            now = sound_value(k)
            if panel == :carry && c.kind == :panel
              unless c.next_written.nil?
                c.written = c.next_written
                c.defined = c.written
                c.next_written = nil
              end
              next
            end

            unless seen.include?(e.path)
              # (a knob no longer in the Session was dropped with an
              # earlier instrument or by this re-run, which said so; and
              # each knob is named once, by its own name: the maintainer's
              # `preset :m2_try` listed jungle_keys' `lead/env[1]/attack`
              # after acid had replaced it, and `lead/amp_env/decay` with
              # `turn :"lead/decay"`; his Linux test of M2/M3)
              next unless @session.knob_named(k.name).equal?(k)
              dropped << gone_from_code(k, now) if (!same?(now, c.defined) || c.defined != c.written) && dropped.none? { |d| d.path == k.name }
              next
            end

            link = @session.link_of(k) && @session.link_lines([k]).first # (wiring, as a cable: kept, unless the code types another number)
            what, drop = again(k, c.kind, now, c.next_written, link)
            dropped << drop if drop
            case what
            when :code
              new = c.next_written
              c.written = new
              c.defined = new
              c.next_written = nil
              fit!(k, new) if c.literal? && new.is_a?(Numeric)
              turns << [k, new] unless same?(now, new)
            when :fresh
              c.defined = c.written
              turns << [k, c.written] unless same?(now, c.written)
            when :kept
              kept << "#{k.name.to_s.delete_prefix("#{@name}/")} #{link ? "(#{link})" : number(now, k)}"
            end
            c.next_written = nil
            rename_kind!(e)
          end
          # (a path of the last code's that another path's knob answered, init's
          # `filter/cutoff` for its panel's cutoff, goes when other code has a
          # cutoff of its own)
          live = seen.to_h { |path| [entries[path]&.knob, true] }.compare_by_identity
          prune(seen) { |e| e.knob&.cell&.container.equal?(self) && !live.key?(e.knob) && @session.knob_named(e.knob.name).equal?(e.knob) }
          written_cables(entries, seen).each { |k, cb| k.remove_cable(cb.name, fade: false); kept << "#{k.name.to_s.delete_prefix("#{@name}/")}/#{cb.name} (in the code now)" }
          # (live cables stay with their knobs: listed too, ux-test of M1a)
          entries.each_value.filter_map(&:knob).uniq.each { |k| k.cables.each { |cb| kept << "#{k.name.to_s.delete_prefix("#{@name}/")}/#{cb.name} (a live cable)" } }
          r = Rerun.new(name: @name, kept: @same_sound ? [] : kept, dropped: dropped, turns: turns)
          defer ? r : r.land(@session)
        end

        # This sound, just built from new code, goes on with the edits of the one
        # before it, +was+: what #rerun! keeps, for effects, whose new code is a
        # sound of its own (Session::ChainSounds) while the old one still rings.
        # Nobody hears this one yet, so its knobs start there.  Returns a Rerun,
        # with nothing left to land.
        def go_on_from(was)
          kept = []
          dropped = []
          was.panel_scan
          was.knobs.each do |w|
            c = w.cell
            next unless c&.container.equal?(was)
            path = w.name.to_s.delete_prefix("#{@name}/")
            now = was.sound_value(w)
            k = @table[w.name]
            if k&.cell.nil?
              dropped << gone_from_code(w, now) if edited_now?(w, now)
              next
            end
            link = @session.link_of(w) && @session.link_lines([w]).first
            new = k.cell.written
            what, drop = again(w, k.cell.kind, now, same?(new, c.written) ? nil : new, link)
            dropped << drop if drop
            unless what == :kept
              kept.concat(k.cables.map { |cb| "#{path}/#{cb.name} (a live cable)" })
              next
            end
            k.cell.defined = c.defined
            how, v = GraphNode::Knob.as_edited { @session.edit_state(w) }
            how == :follow ? k.refollow(v, frame: @session.frame) : (fit!(k, v); k.start_at(v))
            kept << "#{path} #{link ? "(#{link})" : number(now, w)}"
          end
          Rerun.new(name: @name, kept: kept, dropped: dropped)
        end

        # What becomes of knob +k+'s value +now+ where its code runs again and
        # writes +new+ there (nil: the number it wrote): :code (the code's new
        # number wins), :fresh (an unnamed node's edit goes back to the code's),
        # :kept, or :same, with a Dropped for an edit that goes.  +kind+ is the
        # new cell's, +link+ the `link` line it follows by, or nil.
        def again(k, kind, now, new, link)
          c = k.cell
          edited = edited_now?(k, now)
          if new && !same?(new, c.written)
            return :code unless (edited || link) && !same?(now, new)
            return [:code, Dropped.new(path: k.name, was: now, now: new, reason: "the code changed it to #{number(new, k)}",
                                       line: link || "turn #{k.name.inspect}, #{number(now, k)}")]
          end
          return :same unless edited
          return :kept unless kind == :role && !@same_sound && !link
          [:fresh, Dropped.new(path: k.name, was: now, now: c.written, reason: "an unnamed node starts fresh at #{number(c.written, k)}",
                               line: "turn #{k.name.inspect}, #{number(now, k)}")]
        end
        private :again

        def edited_now?(k, now) = !same?(now, k.cell.written) || !same?(k.cell.defined, k.cell.written)
        private :edited_now?

        def gone_from_code(k, now)
          Dropped.new(path: k.name, was: now, now: nil, reason: 'the new code has no such parameter', line: "turn #{k.name.inspect}, #{number(now, k)}")
        end
        private :gone_from_code

        # True if the latest build wrote a number a cell doesn't have yet.
        def new_numbers? = entries.any? { |_, e| (c = e.knob&.cell) && c.container.equal?(self) && !c.next_written.nil? }

        # The track was built again by a build knob's turn
        # (Arrangement#turn_build_knobs), or started after one: a cell nobody turned takes the
        # number the new build wrote (`tune` read once, and an oscillator's
        # frequency worked out from it: turning tune did nothing, the cell
        # holding its first number); a turned one keeps its value, with the
        # new number to go back to.  Returns a Rerun, to land with the graph.
        def rebuilt!
          turns = []
          entries.each_value do |e|
            k = e.knob
            c = k&.cell
            next unless c&.container.equal?(self) && !c.next_written.nil?
            new = c.next_written
            now = sound_value(k)
            still = c.literal? && same?(now, c.written) && same?(c.defined, c.written)
            c.written = c.defined = new
            c.next_written = nil
            next unless still && new.is_a?(Numeric) && !same?(now, new)
            fit!(k, new)
            turns << [k, new]
          end
          Rerun.new(name: @name, kept: [], dropped: [], turns: turns)
        end

        # Has entry +e+'s cell be named or not as the latest build's node is: a
        # new instrument's plain filter in the place of one the code named
        # `filter` starts fresh at a re-run, as its own does (Cell#kept?).
        def rename_kind!(e)
          c = e.knob.cell
          c.kind = e.kind if c.literal? && %i[named role].include?(e.kind)
        end
        private :rename_kind!

        # The value knob +k+ has in the sound the next line changes: the one
        # a line before it queued to land with its own, else its latest.
        def sound_value(k) = GraphNode::Knob.as_edited { @session.sound_number(k) }

        # Forgets the routes the latest build (its paths +seen+) doesn't
        # have, but for the entries the block keeps (a voice of the same kit
        # that this scene doesn't build, its cell still in the Session).
        # An earlier instrument's routes stayed, so `turn
        # :"lead/env/attack"` on init found no knob after a patch with an
        # envelope of its own, and a set printed the old one's `with` under
        # the new one (review of knobs-exact-route-1, findings 2 and 5).
        def prune(seen)
          entries.each { |path, e|
            next if seen.include?(path) || (block_given? && yield(e))
            @lock.synchronize { @entries.delete(path) }
          }
        end

        # Forgets the paths whose knob has left the Session (the track's new
        # patch doesn't read it: Arrangement#drop_track_knobs).
        def forget_gone!
          entries.each { |path, e|
            next if e.knob.nil? || @session.knob_named(e.knob.name).equal?(e.knob)
            @lock.synchronize { @entries.delete(path) }
          }
        end

        # The same instrument or code again on a track whose inner numbers
        # aren't cells (Containers.every_track off, the track not designed;
        # see Arrangement#track): a cell whose code wrote a new number
        # takes it as its definition (the code wins), the rest keep theirs;
        # the knobs' values are TrackKnobs' to carry, so nothing turns and
        # nothing is said.
        def sync!
          entries.each_value do |e|
            c = e.knob&.cell
            next unless c&.container.equal?(self)
            next if c.next_written.nil?
            c.written = c.next_written
            c.defined = c.written
            c.next_written = nil
          end
          self
        end

        # The live cables the new code now writes ([[knob, cable], ...]):
        # a map node in the latest build moving the same knob by the same
        # source and amount (`ruby :lead` prints a live cable in place, so
        # running that code writes it; the live one then goes).
        def written_cables(entries, seen)
          found = []
          entries.each_value do |e|
            next unless seen.include?(e.path) && e.path.to_s.end_with?('.amount')
            e.nodes.each do |m, pname|
              next unless m.is_a?(GraphNode::MapNode) && pname == :amount
              k = base_knob(m) or next
              k.cables.each do |cb|
                next if found.any? { |_, x| x.equal?(cb) }
                next unless cb.name.to_s == Container.source_word(m.source) && m.curve == cb.curve
                amt = m.amount.is_a?(Numeric) ? m.amount : GraphNode::Declared.knob_of(m.amount)&.latest_value
                next unless amt && same?(amt, cb.amount_value)
                next unless printed(m.source) == printed(cb.source)
                found << [k, cb]
              end
            end
          end
          found
        end

        # The knob at the bottom of a map node chain's base, or nil.
        def base_knob(m)
          b = m.base
          while (inner = map_node_of(b))
            b = inner.base
          end
          GraphNode::Declared.knob_of(b)
        end

        # A node's code (for telling sources apart by what they are).
        def printed(node)
          GraphNode::Recipe::RubyWriter.new(GraphNode.climb_tee_tree(node)).to_s
        rescue StandardError
          node.object_id.to_s
        end

        # A new definition (a console player's graph, `bg :wah, ...`
        # again): adopts +nodes+ as one build and applies the re-run rules
        # (#rerun!).  Returns the Rerun, whose turns the caller lands where
        # the new graph lands (Rerun#land).
        def define!(nodes)
          building { adopt(nodes) }
          rerun!(defer: true)
        end

        # What COMPARE flipped, by scope ({ :lead or :"lead/filter" =>
        # SoundEdits::Compared }).
        def comparing
          @comparing ||= {}
        end

        # Every cell's definition ({ knob => defined }), for undo of
        # `update!` (Session#note_undo_extra with the container).
        def undo_state
          knobs.select(&:cell).to_h { |k| [k, [k.cell.defined, k.cables.map { |cb| [cb, cb.defined] }]] }
        end

        def restore_undo_state(state)
          state.each { |k, (defined, cables)|
            k.cell.defined = defined if k.cell
            cables.each { |cb, d| cb.defined = d }
          }
        end

        # The paths this container holds, for errors and did-you-mean.
        def paths
          entries.keys
        end

        # The paths of this container (relative: cells' paths, and the
        # cables' own paths, `filter/cutoff/env` of its amount) that +rest+
        # is the ending of, at a segment (Session::Knobs#path_ending).
        def ending_paths(rest)
          found = route_paths.select { |p| p != rest && ends?(p, rest) }
          return own_paths(found) unless found.empty?
          # (an alias's ending is the ending of the path it names)
          aliases.select { |a, _| a.to_s != rest && ends?(a.to_s, rest) }.map { |_, p| p.to_s }.uniq
        end

        # +paths+ without those an old set named by another's line, when it
        # is among them (#twin_of): there one name stood for both.
        def own_paths(paths)
          return paths unless @twins
          @lock.synchronize { paths.reject { |p| (t = twin_of(p)) && paths.include?(t) } }
        end
        private :own_paths

        # True if +rest+ is a path of this container itself (see
        # #ending_paths).
        def path?(rest)
          route_paths.include?(rest)
        end

        # Every relative path, the cables' own among them (Strings).
        def route_paths
          all = paths.map(&:to_s)
          (all + all.filter_map { |p| p.sub(/\.(amount|level)\z/, '') if p.match?(/\.(amount|level)\z/) }).uniq
        end

        # 's' if knob +k+ is passed straight into a declared time of its
        # container (the init voice's fdecay is its filter envelope's
        # decay): it takes musical lengths as the envelope's other times
        # do.  Else nil.
        def self.time_unit(k)
          c = k.cell&.container or return nil
          c.entries.each_value.any? { |e| e.knob.equal?(k) && e.declaration&.role == :time } ? 's' : nil
        end

        def to_s
          "#<Container #{@name.inspect} #{entries.length} paths>"
        end
        alias inspect to_s

        private

        # +v+ as the console types it: in knob +k+'s unit (6.db, 900.hz;
        # Knob#typed_text), else the number.
        def number(v, k = nil) = k && v.is_a?(Numeric) ? k.typed_text(v) : GraphNode::Knob.number(v.is_a?(Numeric) ? MB::M.sigfigs(v, 6) : v)

        def same?(a, b)
          return a == b unless a.is_a?(Numeric) && b.is_a?(Numeric)
          (a - b).abs <= 1e-9 * [a.abs, b.abs, 1.0].max
        end

        # Widens cell knob +k+'s range to hold +value+ (a new build's
        # number, base unit), as #cell makes a new one (a new instrument's
        # attack of 0 on a knob made for another's 0.0001..10 exponential:
        # its landing turn was refused; live knobs M3b).
        def fit!(k, value)
          param = spec_of(k).param
          r = param.magnitude_range
          return if r.nil? || r.cover?(value)
          p = Container.widened(param, value)
          @session.respec_sound(k, range: p.range, curve: p.curve)
        rescue StandardError
          nil
        end

        # For a #legacy? container: maps the old keys of +order+'s nodes
        # (#legacy_keys_for) to their routes (+keys+), and renames the set's
        # knob lines (#saved!) and the build's `with` paths by it.
        #
        # +after+: +order+ is the chain after a synth, whose keys count on
        # from its voices' (#past_lanes), then as now.
        # +whole+ is the graph the old rule counted in where it is more than
        # +order+ (a voice with a synth in it).
        #
        # Synths added in one track shared their names then, a line of one
        # moving both: the second one's names here are noted as twins of the
        # first's (#twin_of), and take its lines too.
        def legacy_paths!(keys, order, after: false, whole: order)
          return unless legacy?

          list = legacy_keys_for(whole)
          unless whole.equal?(order)
            here = order.each_with_object({}.compare_by_identity) { |n, h| h[n] = true }
            list = list.select { |n, _| here.key?(n) }
          end
          after ? list = past_lanes(list, @old_lanes, apart: true) : @old_lanes.concat(list.map(&:last))
          old = list.to_h { |n, k| [n, k] }.compare_by_identity
          map = {}
          keys.each { |n, k|
            o = old[n] && Container.normal(old[n]) or next
            # (a sum's levels number by number, #slot_moves: another sum, in
            # the chain after the voices, may have had the same key)
            # (both of a chain's channels, whose shared level has one slot,
            # by their keys, which no voice has)
            if n.is_a?(GraphNode::Strip) && !(after && !@old_lanes.include?(o)) then map["#{o}/offset"] ||= "#{k}/offset"
            else map[o] ||= k
            end
          }
          slot_moves(order, old, keys).each { |o, n| map[o] ||= n }
          # (before the renames: a sum of the code's may take a gone node's name)
          inside_builders!(order, keys, old)
          renames = []
          @lock.synchronize {
            # (one map per build, the first node of an old key winning: a
            # synth's voice and the chain after it shared one key under the
            # old rule, and the voice adopts first; a later build's map
            # stands for #translate; review 2, finding 6)
            map.each { |o, n| (@twins ||= {})[n] = @legacy_build[o] if @legacy_build.fetch(o, n) != n } unless after
            @legacy_build.merge!(map) { |_, a, _| a }
            @legacy_map = @legacy_map.merge(@legacy_build)
            done = (@legacy_overrides_done ||= Set.new)
            prior = done.dup
            @overrides = @overrides.each_with_object({}) { |(p, o), out|
              # (one no node here has waits for the rest of the build: the
              # chain after a synth)
              t = Container.translated(p, @legacy_build) unless prior.include?(p)
              done << t if t
              o = o.merge(given: out[t][:given] | o[:given]) if t && out.key?(t) # (two old names of one number)
              out[t || p] = o
            }
            # (each line's name once, all at once: a line already given its
            # route keeps it, and the renames form a permutation; review 2,
            # finding 2: renamed one after another, a pair of old keys that
            # swapped landed both lines on one node)
            translated = (@legacy_translated ||= Set.new)
            before = translated.dup
            @saved = @saved.to_set.map { |name|
              next name if before.include?(name)
              rel = name.delete_prefix("#{@name}/")
              t = Container.translated(rel, @legacy_build) or next name
              to = "#{@name}/#{t}"
              translated << to
              renames << [name, to]
              to
            }.to_set
            renames.each { |from, to| @saved_written[to] = @saved_written.delete(from) if @saved_written&.key?(from) }
          }
          rename_permutation(one_line_each(renames))
        end

        # Notes the names that format 37 and those before it gave the numbers of
        # this build that have none now, being inside a builder, where a set's
        # `with` may hold one (#old_withs!).  +wholes+ are the graphs of its
        # synths' voices, +chain+ what comes after them, and +kept+ the nodes
        # with a name now: an old name of one of those stays an error, since
        # what else the `with` names may have moved too.
        def note_old_withs(wholes, chain, kept)
          return unless @lock.synchronize { @old_withs && !@overrides.empty? }

          here = kept.each_with_object({}.compare_by_identity) { |n, h| h[n] = true }
          gone = {}
          named = Set.new
          %i[routes calls].each do |rule|
            lists = wholes.map { |order| OldNames.public_send(rule, order, @name).to_a }
            lists << past_lanes(OldNames.public_send(rule, chain, @name).to_a, lists.flatten(1).map(&:last), apart: true)
            lists.flatten(1).each do |n, key|
              OldNames.settings(n).each do |port|
                path = Container.normal("#{key}/#{port}")
                here.key?(n) ? named << path : gone[path] ||= n.public_send(port)
              end
            end
          end
          gone = gone.except(*named)
          @lock.synchronize {
            (@old_names ||= Set.new).merge(gone.keys)
            (@gone_numbers ||= {}).merge!(gone.select { |_, v| v.is_a?(Numeric) })
          }
        end

        # The path (relative) whose line in an old set moved the number at
        # +path+ too, or nil (#legacy_paths!).  (+@lock+ held)
        def twin_of(path)
          twins = @twins or return nil
          head = path.to_s
          rest = ''
          until twins.key?(head)
            at = head.rindex('/') or return nil
            rest = "#{head[at..]}#{rest}"
            head = head[0...at]
          end
          "#{twins[head]}#{rest}"
        end

        # The knob of an old set's line for the twin of +path+ that nothing
        # there took (the first synth has no such number), renamed +kname+;
        # or nil.
        def twin_line(path, kname)
          from = @lock.synchronize {
            t = twin_of(path) or return nil
            next if @entries.key?(t.to_sym)
            from = Name.join(@name, t).to_s
            next unless @saved.delete?(from)
            @saved << kname.to_s
            (@lined ||= {})[t] = path
            @saved_written[kname.to_s] = @saved_written.delete(from) if @saved_written&.key?(from)
            from
          } or return
          @session.knob_named(from.to_sym)&.tap { |k| @session.rename_knob(k, kname.to_sym, quiet: true) }
        end

        # Starts new cell +k+ at +path+ where its twin is, with its range: in
        # the old set the two were one, whatever the second synth's code said
        # (a default it left out, :amp_env's attack, was the first's).
        def start_as_twin(k, path, param)
          twin = @lock.synchronize { (t = twin_of(path)) && (@lined&.[](t) || t) } or return
          t = @session.knob_named(Name.join(@name, twin)) or return
          v = t.latest_value
          old = t.spec.param
          @session.respec_sound(k, range: old.range, curve: old.curve) if !param.choices? && old.type == param.type
          if param.choices?
            v = (t.spec.choices? && param.range.index(t.spec.choice(v))&.to_f) or return
          else
            fit!(k, v)
          end
          k.start_at(v)
        end

        # { old path => path } of the numbers inside written sums
        # (`mix/saw.level`) that are named by what the sum feeds, where that
        # is another place now: an input that wasn't a parameter then
        # (`env/t2_level/punch.level` is `env/segment[1]/level/punch.amount`),
        # a node that had no key (a sum into a formant), or a sum inside one
        # of those.  Those named alike now are there too: another synth's number
        # of the same old name isn't the first to claim it (#legacy_paths!).
        def slot_moves(order, old, keys)
          was = slot_paths(order, old, OldNames) { |n, port| (OldNames.settings(n) || []).include?(port) ? port : nil }
          now = slot_paths(order, keys.each_with_object({}.compare_by_identity) { |(n, k), h| h[n] = k }, Container) { |n, port| n.port_parameter(port) }
          was.filter_map { |slot, path| [Container.normal(path), now[slot]] if now[slot] }.to_h
        end

        # { [a sum's or map node's id, its number] => path } for nodes keyed
        # by +keys+, in the order #adopt_keyed takes them (the first to reach
        # a number names it); +words+ names its sources (.source_word), and
        # the block gives the parameter an input feeds, or nil.
        def slot_paths(order, keys, words)
          roots = []
          order.each do |n|
            key = keys[n] or next
            next if n.is_a?(GraphNode::MapNode) || n.is_a?(GraphNode::Strip) || !n.respond_to?(:sources)
            n.sources.each do |port, x|
              a = affine_root(x) or next
              param = yield(n, port)
              next if param.nil? && words.equal?(Container) && !Routes.input_levels?(n, port)
              roots << [a, "#{key}/#{param || port}", param || (words.equal?(Container) && !Routes.audio?(port)) ? 'amount' : 'level']
            end
          end
          order.each { |n| roots << [n, keys[n], 'level'] if n.is_a?(GraphNode::Strip) && keys[n] }
          out = {}
          done = {}.compare_by_identity
          roots.each do |sum, place, leaf|
            next if done.key?(sum)
            terms = []
            affine_walk(sum, 1.0, [], terms, done)
            seen = Hash.new(0)
            wires = PlayerWords::Wires.new.expect(terms.map(&:first)) if words.equal?(Container)
            terms.each do |src, n, name, _|
              if wires then w, i = wires.name(src)[0], 0
              else
                w = words.source_word(src)
                i = seen[w]
                seen[w] += 1
              end
              # (a level two sums share, one folded into the other, is one
              # cell: the first one's)
              twin = n.respond_to?(:twin_of) && n.twin_of(name)
              out[[n.__id__, name]] ||= (twin && out[[twin[0].__id__, twin[1]]]) || "#{place}/#{i == 0 ? w : "#{w}[#{i}]"}.#{leaf}"
            end
          end
          out
        end

        # Lists the set's lines for nodes a builder now holds inside (+old+:
        # { node => its key then }; format 38): the builder's own settings
        # are its cells, so such a line lands nowhere, and the code's
        # number plays (#mismatches).
        def inside_builders!(order, keys, old)
          kept = keys.each_with_object({}.compare_by_identity) { |(n, _), h| h[n] = true }
          gone = order.filter_map { |n| Container.normal(old[n]) if old[n] && !kept.key?(n) }.uniq
          gone -= keys.map { |n, _| old[n] && Container.normal(old[n]) }
          return if gone.empty?

          numbers = order.each_with_object({}) { |n, h|
            next unless old[n] && gone.include?(key = Container.normal(old[n]))
            (OldNames.settings(n) || []).each { |port| (v = n.public_send(port)).is_a?(Numeric) && h["#{key}/#{port}"] = v }
          }
          @lock.synchronize { (@gone_keys ||= Set.new).merge(gone); (@gone_numbers ||= {}).merge!(numbers) }
          lost = @lock.synchronize {
            @saved.to_a.select { |name| !@legacy_translated&.include?(name) && gone.any? { |g| name.start_with?("#{@name}/#{g}/") } }.each { |name| @saved.delete(name); @saved_written&.delete(name) }
          }
          lost.each do |name|
            k = @session.knob_named(name.to_sym) or next
            not_placed!(name.to_sym, number(k.latest_value, k), k.latest_value)
            @session.forget_knobs([name.to_sym])
          end
        end

        # Lists a line of an old set for +path+ (at +shown+, its value as
        # typed) that names nothing in the sound now (#mismatches), saying so
        # once at the console; nothing for one that says what the sound plays
        # there anyway (an 808's envelopes, whose sustain is 0: Linux's check of
        # trunk's sets, 2026-12-24).
        def not_placed!(path, shown, was = nil, whose: "the set's ", why: "was for a number inside this sound that has no path of its own any more (knobs #{@name.inspect}, :all lists what turns)")
          d = Lost.new(path: path, was: was, now: nil, line: nil, reason: "#{whose}#{shown} #{why}: not applied")
          return unless @lock.synchronize {
            plays = @gone_numbers&.[](Container.normal(path.to_s.delete_prefix("#{@name}/")))
            next false if plays && was.is_a?(Numeric) && same?(plays, was)
            next false if @mismatches&.any? { |m| m.path == d.path && m.reason == d.reason } # (each build looks again)
            (@mismatches ||= []) << d
          }
          Container.say(Rerun.new(name: @name, kept: [], dropped: [d]))
        end
        public :not_placed!

        # Lists the set's knob lines (#saved!) that nothing the loaded sound
        # built has taken: whatever the reason, a line is never lost without
        # a word.  Its knob stays (it saves again), and a later build that
        # has the number takes it.  Left out: knobs that are no number of
        # the code's (since format 37 a line of one says `written:`; a live
        # cable's amount before), ones the code reads itself, and a kit's
        # voices not played yet, which it builds as they come.
        def list_unplaced!
          names, wrote, read = @lock.synchronize { [@saved.to_a, @saved_written&.keys.to_a, @read_names.dup] }
          names = names.select { |n| wrote.include?(n) || (legacy_rule == :calls && !n.end_with?('.amount')) }
          return if names.empty?

          track = @session.arrangement.tracks[@name]
          kit = @kit || (track&.patch && Arrangement::InstrumentPatch.entry_of(track.patch)&.kind == :kit)
          heads = kit ? paths.map { |q| q.to_s[/\A[^\/]+/] }.uniq : []
          names.each do |n|
            k = @session.knob_named(n.to_sym) or next
            @session.own_knob(k, self) unless k.sound || k.of_track # (a line of this sound's, whatever comes to read it)
            next if k.cell || read.include?(k.name) || Arrangement::TrackKnobs.written_value(k)
            next if kit && !heads.include?(n.delete_prefix("#{@name}/")[/\A[^\/]+/])
            not_placed!(n.to_sym, k.typed_text, k.latest_value, why: 'names nothing the sound has built')
          end
        end
        public :list_unplaced!

        # True if +path+ (relative or full) is one a set before format 38 gave
        # a node that has none now.
        def gone?(path)
          rel = Container.normal(path.to_s.delete_prefix("#{@name}/"))
          @lock.synchronize { (@gone_keys || []).any? { |g| rel.start_with?("#{g}/") } } && translate(rel) == rel
        end
        public :gone?

        # +renames+ without the lines after the first that go to one name (the
        # two channels of a sum, which format 37 named apart): one that held
        # another value is listed.
        def one_line_each(renames)
          leaving = renames.map(&:first)
          renames.group_by(&:last).flat_map { |to, list|
            held = @session.knob_named(to.to_sym) unless leaving.include?(to)
            first = held || @session.knob_named(list[0][0].to_sym)
            extra = held ? list : list.drop(1)
            extra.each do |from, _|
              k = @session.knob_named(from.to_sym) or next
              not_placed!(from.to_sym, k.typed_text, k.latest_value, why: "was for one channel of #{to}, which both share now") unless first && same?(k.latest_value, first.latest_value)
              @session.forget_knobs([from.to_sym])
            end
            list - extra
          }
        end

        # Renames Session knobs by +renames+ ([[from, to], ...]) all at
        # once, through names of their own first, so a swap or a chain of
        # names (a -> b, b -> c) moves each knob to its own new name.  A
        # name a knob outside the renames holds already keeps that knob, and
        # the renamed one stays where it was.
        def rename_permutation(renames)
          moving = renames.filter_map { |from, to| (k = @session.knob_named(from.to_sym)) && [k, from.to_sym, to.to_sym] }
          return if moving.empty?
          leaving = moving.map { |_, from, _| from }.to_set
          moving.each_with_index { |(k, from, _), i| @session.rename_knob(k, :"#{from}~legacy#{i}", quiet: true) }
          moving.each do |k, from, to|
            held = @session.knob_named(to)
            target = held && !leaving.include?(to) ? from : to
            @session.rename_knob(k, target, quiet: true)
          end
        end

        # The panel's knobs the graph reads anywhere (:"lead/glide" read by
        # a glide, not a declared parameter yet): entries of their own, so
        # COMPARE, REVERT, `update!`, and printing see the whole panel.
        def panel_readers(order)
          order.each do |n|
            next unless n.is_a?(GraphNode::Knob::Reader) || n.is_a?(GraphNode::Knob)
            k = n.is_a?(GraphNode::Knob) ? n : n.knob
            leaf = k.name.to_s.delete_prefix("#{@name}/")
            @lock.synchronize { @read_names << k.name } if leaf != k.name.to_s
            next if leaf == k.name.to_s || leaf.include?('/')
            next if Arrangement::TrackKnobs.written_value(k).nil? && !k.cell

            note(leaf, :alias, k, n, nil, panel: true)
          end
        end

        # Adopts the keyed declared nodes (see #keys_for): first the nodes
        # that aren't map nodes, each parameter a map node drives naming
        # that chain's cells by its cable path; then map nodes no
        # parameter reached, by their own keys.
        def adopt_keyed(keys, replan:, order: nil, shared: nil)
          panel_readers(order) if order
          note_copies(keys, order) if order && @inner # (first: adoption adds nodes, a lone wire's level)
          @loops = order&.grep(GraphNode::FeedbackLoop)
          done = {}.compare_by_identity
          split = per_channel(keys)
          split_names(keys, split, done)
          keys.each do |node, key|
            next if node.is_a?(GraphNode::MapNode) || node.is_a?(GraphNode::Strip)
            node.container_path = Name.join(@name, key)
            kind = node.named? ? :named : :role
            node.declared.each_value do |d|
              path = "#{key}/#{d.name}"
              if shared
                value = node.value_of_declared(d)
                next if shared_cell?(shared, node, d, path, value, split)
              end
              d.option? ? adopt_option(node, d, path, kind, split) : adopt_param(node, d, path, kind, done, replan, split)
              share_cell(shared, node, d, path, value) if shared
            end
            note_aliases(node, key)
            if node.is_a?(GraphNode::BuilderSection)
              @lock.synchronize { node.offs.each { |n, why| @offs[Container.normal("#{key}/#{n}").to_sym] = why } }
              next
            end
            adopt_strip(node, key, kind, done, replan, split)
          end
          keys.each do |node, key|
            # (a sum feeding no declared parameter or input, a voice's mix
            # of two oscillators: its wires' levels by its own key,
            # :"lead/mix/saw.level"; his answer, every wire into a sum has
            # a level, live knobs M3b)
            next unless node.is_a?(GraphNode::Strip) && !done.key?(node) && !node.lone? && @inner
            adopt_affine(node, key, kind_for(node), done, replan, split, nil, input: true)
          end
          keys.each do |node, key|
            next unless node.is_a?(GraphNode::MapNode) && !done.key?(node)
            next if node.derived?
            # (written arithmetic driving no parameter keeps its numbers:
            # an output level, an AM depth; live knobs M3)
            next if node.arithmetic?
            node.container_path = Name.join(@name, key)
            adopt_map(node, key, node.named? ? :named : :role, done, replan, split)
          end
          @loops&.each(&:cells_attached!)
          @loops = nil
        end

        # Has +node+, in a voice after the first, read the cell that the first
        # voice's node there got for declaration +d+ (at +path+), if the code
        # wrote the same +value+ here: what #adopt_param and #adopt_option
        # would do, without finding it all again.
        def shared_cell?(shared, node, d, path, value, split)
          k, was, entry, length = shared.cell(d, path)
          return false if k.nil? || !value.eql?(was) || split[node]&.include?(d.name)
          node.attach_declared(d, k, length: length)
          @lock.synchronize { entry.note_node(node, d.name) }
          true
        end

        # Notes for the voices to come the cell that +node+'s declaration +d+
        # got at +path+, where the code wrote +value+, a number or a choice.
        # What an earlier voice's node got there is forgotten, so where voices
        # write different things each looks its own up in turn, and the last
        # leaves the entry its number.
        def share_cell(shared, node, d, path, value)
          shared.forget(path)
          return if d.per_node? || !(d.option? ? !value.nil? : value.is_a?(Numeric))
          k = node.attached_cell(d.name) or return
          entry = @lock.synchronize { @entries[Container.normal(path).to_sym] }
          return unless entry&.knob.equal?(k)
          shared.add(d, path, [k, value, entry, !d.option? && spec_of(k).param&.type == :duration])
        end

        # An option of +node+ at +path+: a cell stepping through its choices
        # (GraphNode::Declared's `option`), unless the node can't change it
        # (no writer) or holds a value that isn't one of them.
        def adopt_option(node, d, path, kind, split = {})
          return unless d.writer && (@inner || overriding?)

          v = node.declared_value(d.name)
          return if v.nil?
          param = d.param_for(node)
          choices = param.range
          return unless choices.is_a?(Array) && choices.length > 1 && (at = choices.index(v))

          return note(path, :per_channel, nil, node, d) if split[node]&.include?(d.name)

          note_candidate(path)
          given = ->(x) {
            i = x.is_a?(Numeric) ? x : choices.index(x)
            next i.to_f if i&.between?(0, choices.length - 1)
            raise ArgumentError, "#{@name}: with(...) sets #{Container.nested_text(path)} to #{x.inspect}, which isn't one of #{choices.map(&:inspect).join(', ')}"
          }
          base = nil
          place = ->(x) {
            k = cell(path, param, given.(x), kind, base: at.to_f) or next
            node.attach_cell(d.name, k) unless node.cell_of(d.name).equal?(k)
            note(path, kind, k, node, d)
          }
          o = take_override(path, late: place)
          return if o.nil? && !@inner
          unless o.nil?
            base = at.to_f
            at = given.(o)
          end
          k = cell(path, param, at.to_f, kind, base: base) or return
          node.attach_cell(d.name, k)
          note(path, kind, k, node, d)
        end

        # Notes the other names of +node+'s parameters (at +key+).
        def note_aliases(node, key)
          list = node.declared_aliases
          return if list.empty?
          @lock.synchronize {
            list.each { |a, n| @aliases[Container.normal("#{key}/#{a}").to_sym] = Container.normal("#{key}/#{n}").to_sym }
          }
        end

        # { node => [parameter names] } of +keys+' nodes whose channel
        # copies read those parameters differently (see #per_channel?),
        # found before any cell is attached.
        def per_channel(keys)
          split = {}.compare_by_identity
          keys.each do |node, _|
            next if channel_copies(node).empty?

            names = node.declared.each_value.filter_map { |d| d.name if per_channel?(node, d.name) }
            split[node] = names unless names.empty?
          end
          split
        end

        # Adds to +split+ the parameters (and audio inputs' levels) that
        # nodes sharing one key hold different numbers for: one name given
        # in every copy of a unison, `p.saw.lp4(600 + i * 300)
        # .named('filt')`.  One cell would play the first copy's number in
        # all of them, so those stay as the code wrote them, as channel
        # copies' do.
        def split_names(keys, split, done)
          keys.group_by(&:last).each_value do |list|
            nodes = list.map(&:first).uniq(&:__id__)
            next if nodes.length < 2

            ports = nodes.flat_map { |n| n.declared.keys + (n.respond_to?(:sources) ? n.sources.keys : []) }.uniq
            ports.each do |port|
              walked = {}.compare_by_identity
              next if nodes.map { |n| numbers_at(n, port, walked) }.uniq.length == 1
              nodes.each { |n| (split[n] ||= []) << port }
              done.merge!(walked)
            end
          end
        end

        # The numbers the code wrote at parameter or input +port+ of +n+: one,
        # or those of the arithmetic there (noted in +walked+).
        def numbers_at(n, port, walked)
          v = if n.declared.key?(port) then slot_value(n, port)
              elsif n.respond_to?(:sources) then n.sources[port]
              end
          return [v.to_f] if v.is_a?(Numeric)
          return [v] unless v.respond_to?(:sample) # (a switch's choice, a tempo length)
          if (a = affine_root(v))
            consts = []
            terms = []
            affine_walk(a, 1.0, consts, terms, walked)
            return consts.map { |c, nm, f, _| f * slot_number(c, nm) } + terms.map { |_, t, nm, f| f * slot_number(t, nm) }
          end
          m = map_node_of(v) or return []
          walked[m] = true
          m.source_node.equal?(n) ? [] : numbers_at(m, :base, walked) + numbers_at(m, :amount, walked)
        end

        # One declared parameter +d+ of +node+ at +path+: an alias for a
        # knob passed in, a cell for a number, a map node chain's cells by
        # their cable paths, or a signal (nothing to turn).  +param+ is the
        # cell's declaration when it isn't +d+'s (a map node's base is the
        # parameter the chain drives: see #adopt_chain).
        def adopt_param(node, d, path, kind, done, replan, split, param: nil)
          v = node.declared_value(d.name)
          return if v.nil?
          v = tone_cable(node, d, v) || v if @inner

          note_candidate(path)
          # (arithmetic and map nodes place an ending's value at their base:
          # #adopt_affine, #adopt_chain)
          late = ->(x) { place_override(node, d, path, kind, v, x, param) } unless affine_root(v, path) || map_node_of(v)
          o = take_override(path, late: late)
          if o.nil? && !@inner
            # (a panel-only container: only the chains a with reaches)
            m = map_node_of(v)
            adopt_chain(m, path, kind, done, replan, split, param || d.param_for(node)) if m
            return
          end
          unless o.nil?
            return if place_override(node, d, path, kind, v, o, param)
            take_override(path, put_back: o)
          end

          if split[node]&.include?(d.name)
            note(path, :per_channel, nil, node, d)
          elsif (k = GraphNode::Declared.knob_of(v))
            note(path, :alias, k, node, d, panel: true)
          elsif (a = affine_root(v, path))
            adopt_affine(a, path, kind, done, replan, split, param || d.param_for(node), node: node, d: d)
          elsif (m = map_node_of(v))
            adopt_chain(m, path, kind, done, replan, split, param || d.param_for(node))
          elsif v.respond_to?(:sample)
            note(path, :signal, nil, node, d)
          elsif v.is_a?(Numeric)
            k = cell(path, param || d.param_for(node), v.to_f, kind)
            attach(node, d.name, k) unless k.nil?
            note(path, kind, k, node, d)
          elsif v.is_a?(MB::Sound::Sequence::Duration)
            # (a time written as a tempo length, `env(0.002, 1.n8, 0, 0.2)`:
            # a cell holding the length in whole notes, read in seconds at
            # the current tempo; live knobs M3b item 8)
            k = cell(path, Container.length_param(d, v), v.whole_notes.to_f, kind)
            attach(node, d.name, k) unless k.nil?
            note(path, kind, k, node, d)
          end
        end

        # Places the `with` value +o+ at declared parameter +d+ of +node+
        # (+path+), written +v+ in the code: true once its cell holds it,
        # false for a map node chain or written arithmetic, a sum among it
        # (its base takes it: #adopt_chain, #adopt_affine).  Raises where
        # the panel or a signal holds the parameter.
        def place_override(node, d, path, kind, v, o, param)
          if (pk = GraphNode::Declared.knob_of(v))
            # (this path's own cell, placed already: the other channel of a
            # stereo call reads the same cable, `stereo.lp4(v.aftertouch.around(cut,
            # 1.5.oct))`, whose set didn't load with the amount turned)
            if pk.cell&.literal? && pk.cell.container.equal?(self) && pk.name.to_s == Name.join(@name, Container.normal(path)).to_s
              note(path, kind, pk, node, d)
              return true
            end
            # (named: ux-test of live knobs M1b, friction 10)
            leaf = pk.name.to_s.delete_prefix("#{@name}/")
            raise ArgumentError, "#{@name}: with(...) sets #{Container.nested_text(path)}, which the panel's #{leaf} holds: give it by its panel name, with(#{leaf}: #{GraphNode::Knob.number(o)})"
          end
          k = case v
              when Numeric then cell(path, param || d.param_for(node), with_number(path, o), kind, base: v.to_f)
              when MB::Sound::Sequence::Duration then cell(path, Container.length_param(d, v), Container.length_override(path, v, o), kind, base: v.whole_notes.to_f)
              else
                return false if affine_root(v, path) || map_node_of(v)
                raise ArgumentError, "#{@name}: with(...) sets #{Container.nested_text(path)}, which a signal drives in its code (#{(v.class.name || 'node').split('::').last})"
              end
          attach(node, d.name, k) unless k.nil? || node.cell_of(d.name).equal?(k)
          note(path, kind, k, node, d)
          true
        end

        # A `with` value +o+ for +path+, a parameter that holds a number.
        def with_number(path, o)
          return o.to_f if o.is_a?(Numeric)

          raise ArgumentError, "#{@name}: with(...) gives #{Container.nested_text(path)} a tempo length (#{MB::Sound::RubyValue.text(o) || o.inspect}); its code wrote a number, so give one (a time in seconds: 0.2)"
        end

        # The declaration of a cell holding tempo length +v+ (a
        # Sequence::Duration) written at declared parameter +d+: a knob
        # over the musical lengths in whole notes (Param.musical_knob_range;
        # one detent a straight, dotted, or triplet note), which
        # GraphNode::Declared#attach_cell gives the node in seconds at the
        # current tempo.
        def self.length_param(d, v)
          MB::Sound::Param.declare(d.name, MB::Sound::Param.musical_knob_range(v), description: d.description)
        end

        # A `with` value +o+ for +path+, a tempo-length time written +v+,
        # in whole notes: a length; a number or seconds raise naming both
        # forms (Session::Knobs.length_refusal).
        def self.length_override(path, v, o)
          return o.whole_notes.to_f if o.is_a?(MB::Sound::Sequence::Duration)

          raise MB::Sound::Param::Error, Knobs.length_refusal(Container.nested_text(path), v, o)
        end

        # A map node chain driving parameter +path+: the innermost base is
        # the parameter's knob (+path+), and each map node a cable named
        # by its source (+path+/env, its amount +path+/env.amount).  The
        # knob keeps the driven parameter's declaration (+param+: its range
        # and unit, lp4's resonance 0..1), whatever the map node's base
        # would guess (ux-test of live knobs M3, bug 1: a resonance written
        # `lfo.at(0.1..0.6)` got a knob of 0.35..20000 Hz).
        def adopt_chain(m, path, kind, done, replan, split, param = nil)
          names = PlayerWords::Wires.new
          sources = []
          at = m
          while at
            sources << at.source
            at = affine_root(at.base, path) ? nil : map_node_of(at.base)
          end
          names.expect(sources)
          while m
            done[m] = true
            src, was = names.name(m.source)
            cable = "#{path}/#{src}"
            wire_renamed!(path, src, was)
            m.container_path ||= Name.join(@name, cable)
            adopt_param(m, m.declared[:amount], "#{cable}.amount", kind, done, replan, split, param: Container.amount_param(param, m))
            if (a = affine_root(m.base, path))
              # (a base written as arithmetic: its knob and cables compose,
              # live knobs M3b)
              break adopt_affine(a, path, kind, done, replan, split, param, names: names)
            end
            inner = map_node_of(m.base)
            break adopt_param(m, m.declared[:base], path, kind, done, replan, split, param: param) unless inner
            m = inner
          end
        end

        # An oscillator's plain `at(lo..hi)` read straight by declared
        # parameter +d+ of +node+ (`resonance: 0.3.hz.lfo.at(0.1..0.6)`), as
        # the map node Tone#range_cable! hands its range to, now what the
        # parameter reads; else nil.  Only an oscillator this parameter
        # alone reads so far: a shared LFO keeps its range, and one shared
        # later is read through the map node.
        def tone_cable(node, d, v)
          return nil unless v.respond_to?(:sample) && !v.is_a?(GraphNode::MapNode)
          t = GraphNode.climb_tee_tree(v)
          return nil unless t.is_a?(MB::Sound::Tone) && t.respond_to?(:range_cable!)
          return t.range_cable if t.range_cable
          tee = t.instance_variable_get(:@internal_tee)
          return nil unless v.is_a?(GraphNode::Tee::Branch) && tee && tee.branches.length == 1 && tee.branches[0].equal?(v)

          m = t.range_cable!(v) or return nil
          # (through its Tee: voices still to be built may read it too, Tone#get_sampler)
          GraphNode::Recipe.quietly { node.instance_exec(m.get_sampler, &d.writer) }
          Plan.changed(node, structure: true) if defined?(Plan) && Plan.respond_to?(:changed)
          m
        end

        # The written arithmetic +v+ is (through Tees: a linear map node of
        # an operator or a plain `at(lo..hi)`, or a Strip), or nil.
        def affine_root(v, path = nil)
          return nil unless v.respond_to?(:sample)
          n = GraphNode.climb_tee_tree(v)
          Container.affine?(n, path && within(path)) ? n : nil
        end

        # The beginning of the names of parameter +path+'s own cells' cables.
        def within(path) = "#{Name.join(@name, Container.normal(path))}/"
        private :within

        # True for written arithmetic the container composes (see
        # #adopt_affine).
        #
        # +within+ (:"lead/lp4/cutoff/", a String) is the parameter being
        # adopted: an amount that a cell of its own took is still the number
        # written there.  The other channel of a stereo call walks the same
        # arithmetic after the first, and took `knob * 7800` in `9000 - knob *
        # 7800` for a signal, so the cutoff went to -36 MHz: silence.  For
        # any other reader (`x = env * 3000`, `9000 - x` and `5000 - x`) it is a
        # signal, whose own number it doesn't share.
        def self.affine?(n, within = nil)
          return true if n.is_a?(GraphNode::Strip)
          return false unless n.is_a?(GraphNode::MapNode) && n.arithmetic? && n.curve == :linear && !n.derived?
          n.amount.is_a?(Numeric) || (!within.nil? && !!n.instance_variable_get(:@slot_cells)&.dig(:amount, 0)&.name&.start_with?(within))
        end

        # Written arithmetic +root+ driving parameter +path+ (its
        # declaration +param+), composed into one knob plus one cable per
        # source (the maintainer's answer, 2026-12-19, design item 3 / K15):
        # `2000 - env * 1500` is the knob at 2000 and env's amount -1500,
        # `env * 1500 + lfo * 200 + 400` the knob at 400 with env's 1500 and
        # lfo's 200, `(env * 1500 + 250) * 2` the knob at 500 and env's
        # 3000.  Each exposed value is a cell; the number it stands for in
        # the arithmetic (a map node's base or amount, a strip's offset or
        # level) reads the cell straight where it is the same number, else
        # through a slot that is exact while the cell holds its written
        # value (#slot_node), so the arithmetic plays its float steps.  With
        # +input:+, the strip's levels feed an audio input: each wire is a
        # level (`lp4/input/saw.level`) and no knob is made.
        def adopt_affine(root, path, kind, done, replan, split, param, node: nil, d: nil, names: nil, input: false, leaf: input ? 'level' : 'amount')
          consts = []
          terms = []
          affine_walk(root, 1.0, consts, terms, done, within: within(path))
          return if terms.empty? && consts.empty?

          unless input
            k_slot = consts.find { |c| c[3] && c[2] == 1.0 } || consts.find { |c| c[3] } || consts.find { |c| c[2] == 1.0 } || consts.first
            if k_slot.nil? && root.is_a?(GraphNode::Strip) && !root.offset?
              # (a sum of cables with no number added: the knob is an
              # offset at 0 added last, exact)
              root.offset!(0.0)
              k_slot = [root, :offset, 1.0, false]
              consts << k_slot
            end
            if k_slot && !slot_taken?(k_slot, path)
              total = consts.sum { |n, nm, f, _| slot_number(n, nm) * f }
              # (a `with` value is the cell's written value; the slot keeps
              # the code's number as its reference)
              o = take_override(path, late: ->(x) { cell(path, param, with_number(path, x), kind, base: total) })
              kk = cell(path, param, o.nil? ? total : with_number(path, o), kind, base: o.nil? ? nil : total)
              attach_slot(k_slot, kk, total) unless kk.nil?
              note(path, kind, kk, k_slot[0], d || k_slot[0].declared[k_slot[1]], at: k_slot[1])
            end
          end

          names = (names || PlayerWords::Wires.new).expect(terms.map(&:first))
          # (wires that come around a feedback loop: their levels together are
          # its gain, so they share what is left up to 1)
          gains = {}
          if input && leaf == 'level' && @loops&.any?
            terms.each { |src, n, nm, f| gains[[n, nm]] = (slot_number(n, nm) * f).abs if @loops.any? { |l| l.on_loop?(src) } }
          end
          terms.each do |src, n, nm, f|
            word, was = names.name(src)
            wire_renamed!(path, word, was)
            cable = "#{path}/#{word}"
            ap = "#{cable}.#{leaf}"
            n.container_path ||= Name.join(@name, cable)
            v = slot_value(n, nm)
            if (k = GraphNode::Declared.knob_of(v))
              # (a panel knob as the amount: the cable's amount is it)
              note(ap, :alias, k, n, n.declared[nm], panel: true) if f == 1.0
              next
            end
            next unless v.is_a?(Numeric)
            if (tw = twin_cell(n, nm))
              # (a level another strip shares, folded from or into this one:
              # its cell, review 2 of K40, finding 14)
              k, f2, exposed = tw
              attach_slot([n, nm, f2], k, exposed)
              note(k.name.to_s.delete_prefix("#{@name}/"), k.cell&.kind || kind, k, n, n.declared[nm])
              next
            end
            # (a slot an earlier root adopted already, a nested strip keyed
            # before the strip that wires it in, `tone + (a * h2 + b * h3)`:
            # it reads that root's cell, so a second cell here would be a
            # knob that turns nothing; train 127, sine_sub's sum[2]/sine[1])
            next if slot_taken?([n, nm, f], ap)

            amt = v * f
            around = gains[[n, nm]]
            ap_param = input || around ? Container.level_param(amt, most: around ? around + [1.0 - gains.values.sum, 0.0].max / gains.length : 2.0) : Container.span_param(param, amt)
            o = take_override(ap, late: ->(x) { cell(ap, ap_param, with_number(ap, x), kind, base: amt) })
            ak = cell(ap, ap_param, o.nil? ? amt : with_number(ap, o), kind, base: o.nil? ? nil : amt)
            next if ak.nil?
            loop_gain!(ak, ap_param) if around
            attach_slot([n, nm, f], ak, amt)
            note(ap, kind, ak, n, n.declared[nm])
          end
        end

        # Keeps level +k+ on a feedback loop within +param+'s range: past 1
        # what comes around grows without end.  A set saved before these
        # turned (live knobs M5) may hold more, which was never heard.
        def loop_gain!(k, param)
          most = param.range.end.to_f
          return if spec_of(k).range.end <= most
          was = sound_value(k)
          @session.respec_sound(k, range: param.range, default: param.default)
          return if was.abs <= most
          @session.hold_sound(k, was.clamp(param.range.begin.to_f, most))
          not_placed!(k.name, number(was, k), was, whose: '', why: "is a level inside a feedback loop now, which goes to #{number(most, k)} (more would grow without end)")
        end

        # [knob, factor, exposed] of the cell the twin of strip +n+'s level
        # +nm+ reads (GraphNode::Strip#twin_of), where it has one already and
        # writes the same number; else nil.
        def twin_cell(n, nm)
          return nil unless n.respond_to?(:twin_of)
          tw = n.twin_of(nm) or return nil
          other, onm = tw
          m = other.instance_variable_get(:@slot_cells)&.[](onm) or return nil
          k, f, exposed, written = m
          return nil unless k.cell&.container.equal?(self) && same?(written, slot_number(n, nm))
          [k, f, exposed]
        end

        # Walks written arithmetic +n+ (scaled by +f+): its numbers added
        # (+consts+: [node, param, factor, written?]) and its sources
        # (+terms+: [source, node, param, factor]), each node marked done.
        def affine_walk(n, f, consts, terms, done, depth = 0, within: nil)
          n = GraphNode.climb_tee_tree(n)
          raise ArgumentError, "#{@name}: arithmetic nested too deep to compose" if depth > 32
          done[n] = true
          case n
          when GraphNode::Strip
            consts << [n, :offset, f, true] if n.offset? && slot_number?(n, :offset)
            n.wires.each_with_index do |w, i|
              lv = slot_value(n, :"level[#{i}]")
              src = GraphNode.climb_tee_tree(w)
              if Container.affine?(src, within) && !src.named? && lv.is_a?(Numeric) && lv != 0
                affine_walk(src, f * lv, consts, terms, done, depth + 1, within: within)
              else
                terms << [src, n, :"level[#{i}]", f]
              end
            end
          when GraphNode::MapNode
            b = slot_value(n, :base)
            consts << [n, :base, f, n.spelling == :at || b != 0] if b.is_a?(Numeric)
            a = slot_value(n, :amount)
            src = GraphNode.climb_tee_tree(n.source_node)
            # (a node the code named is one source, `.named('Accent sweep')`:
            # its numbers stay its own)
            if Container.affine?(src, within) && !src.named? && a.is_a?(Numeric) && a != 0
              affine_walk(src, f * a, consts, terms, done, depth + 1, within: within)
            else
              terms << [src, n, :amount, f]
            end
          end
        end

        # The number (or node) slot +nm+ of +n+ stands for: its cell's
        # written value where this container attached one (#attach_slot),
        # else what the code wrote.
        def slot_value(n, nm)
          m = n.instance_variable_get(:@slot_cells)&.[](nm)
          return m[3] if m
          n.declared_value(nm)
        end

        def slot_number?(n, nm) = slot_value(n, nm).is_a?(Numeric)

        def slot_number(n, nm)
          v = slot_value(n, nm)
          v.is_a?(Numeric) ? v : 0.0
        end

        # True if slot +s+ ([node, param, factor]) reads the cell of a path
        # other than +path+ (see #attach_slot: the first adoption keeps
        # the slot; adopting the same path again still updates its cell).
        def slot_taken?(s, path)
          map = s[0].instance_variable_get(:@slot_cells) or return false
          k = map[s[1]]&.first or return false
          k.name != Name.join(@name, Container.normal(path))
        end

        # Has slot +s+ ([node, param, factor]) read cell +k+, exposed at
        # +exposed+ (the slot's number times factor): straight for a
        # factor of 1, else through #slot_node.  Notes the mapping on the
        # node for printing (@slot_cells: { param => [knob, factor,
        # exposed, written] }).
        def attach_slot(s, k, exposed)
          n, nm, f = s
          map = n.instance_variable_get(:@slot_cells) || n.instance_variable_set(:@slot_cells, {})
          return if map[nm] # (adopted already: this build's lanes share it)

          w = slot_number(n, nm)
          map[nm] = [k, f, exposed, w]
          # (straight where the slot is the exposed number; else the knob's
          # change lands on this one number, scaled: other numbers added
          # in the arithmetic stay as written)
          node = f == 1.0 && w == exposed ? k.get_sampler : slot_node(k, f, exposed, w)
          n.attach_cell(nm, k, node)
        end

        # A slot reading cell +k+ scaled by 1 / +f+: `w + (k - exposed) / f`,
        # as two map nodes, so it is exactly +w+ (the code's number) while
        # the cell holds +exposed+ (`(env * 1500 + 250) * 2`: the knob 500
        # sets the 250 as 250 + (knob - 500) / 2).
        def slot_node(k, f, exposed, w)
          # (one multiply where it is exact: a factor of a power of two, -1
          # among them, scales by its inverse exactly, so the cell's written
          # value gives the code's number back, `2000 - e * 1500`'s env
          # amount; a plan does one op instead of three)
          inv = 1.0 / f
          if w * f == exposed && exposed * inv == w && Math.frexp(f.abs)[0] == 0.5
            return GraphNode::MapNode.new(k.get_sampler, base: 0.0, amount: inv, curve: :linear, spelling: :derived, arithmetic: true)
          end
          d = GraphNode::MapNode.new(k.get_sampler, base: -exposed, amount: 1.0, curve: :linear, spelling: :derived, arithmetic: true)
          GraphNode::MapNode.new(d, base: w, amount: inv, curve: :linear, spelling: :derived, arithmetic: true)
        end

        # An amount's declaration for a linear cable on +param+ (live knobs
        # M3b, the maintainer's answer: "an amount's range comes from the
        # span of the parameter it moves"): -span..span of the parameter's
        # range, widened to hold +amount+; a parameter without a range
        # guesses (four times the amount).
        def self.span_param(param, amount)
          r = param&.magnitude_range
          m = r ? (r.end - r.begin).abs : 0.0
          m = [amount.abs * 4, 1.0].max unless m.finite? && m > 0
          m = amount.abs if amount.abs > m
          MB::Sound::Param.declare(:amount, (-m..m).at(amount))
        end

        # A level's declaration (a wire into a sum on an audio input): 0..2,
        # widened to hold +level+ (-2..2 for a wire subtracted).
        def self.level_param(level, most: 2.0)
          m = [most, level.abs].max
          MB::Sound::Param.declare(:level, ((level < 0 ? -m : 0.0)..m).at(level))
        end

        # The amount's declaration for map node +m+ on +param+ (a cable
        # written with `around` or `at`): for a pitch curve, plus or minus
        # the parameter's span in octaves; for a linear one, its span (see
        # .span_param); dB as the map node declares it.  nil keeps the
        # map node's own.
        def self.amount_param(param, m)
          a = m.amount
          return nil unless a.is_a?(Numeric) && param
          r = param.magnitude_range or return nil
          case m.curve
          when :pitch
            return nil unless r.begin > 0 && r.end > r.begin
            o = Math.log2(r.end / r.begin)
            o = a.abs if a.abs > o
            MB::Sound::Param.declare(:amount, (-o..o).at(a))
          when :linear then span_param(param, a)
          end
        end

        # How a path under +node+ is named (Knob::Cell#kind): :named for a
        # node the code named, else :role.
        def kind_for(node) = node.named? ? :named : :role

        # The levels on +node+'s audio inputs (live knobs M3, M3b; plan.md
        # section 1: "into an audio input, a cable is a level on that
        # input's mixer strip"): a sum into an input that isn't a declared
        # parameter (a Strip) gives each wire a level cell,
        # <key>/<input>/<wire>.level (:"lead/lp4/input/saw.level"), at 1
        # where the code wrote none (printing nothing while at 1).
        def adopt_strip(node, key, kind, done, replan, split)
          # (a lone wire into lp4's input: a strip of one, so it has a level
          # too; his answer, live knobs M3b)
          node.input_strip! if @inner && node.respond_to?(:input_strip!) && !affine_root(node.sources[:input], "#{key}/input")
          node.sources.each do |input, src|
            # (a declared input that answers nil isn't a setting on this node, a
            # tone's pitch where it plays a note: its sum keeps its knobs)
            next if (node.declared.key?(input) && !node.declared_value(input).nil?) || !Routes.input_levels?(node, input)
            a = affine_root(src, "#{key}/#{input}") or next
            next if done.key?(a)
            # (into a parameter, declared or not, an amount, so its name
            # stays when the class declares it)
            adopt_affine(a, "#{key}/#{input}", kind, done, replan, split, nil, input: true, leaf: Routes.audio?(input) ? 'level' : 'amount')
          end
        end

        # A map node not driving any declared parameter: its base and
        # amount by its own key.
        def adopt_map(m, key, kind, done, replan, split)
          done[m] = true
          adopt_param(m, m.declared[:base], "#{key}/base", kind, done, replan, split)
          adopt_param(m, m.declared[:amount], "#{key}/amount", kind, done, replan, split)
        end

        # The MapNode +v+ is (through Tees), or nil.
        def map_node_of(v)
          return nil unless v.respond_to?(:sample)
          n = GraphNode.climb_tee_tree(v)
          n.is_a?(GraphNode::MapNode) ? n : nil
        end

        # The word naming a cable by its source: the source's DSL call
        # (env, keytrack, lfo), else its class's word.
        #
        # +old+: as format 38 named it, words of classes and all (PlayerWords).
        def self.source_word(src, depth = 0, old: false)
          n = GraphNode.climb_tee_tree(src)
          # (a knob through arithmetic, `300 + bright * 2000`: a macro's
          # cable, named by the knob's leaf; live knobs M3)
          k = n.is_a?(GraphNode::Knob::Reader) ? n.knob : n
          return Name[k.name].parts.last.to_s.sub(/\[\d+\]\z/, '') if k.is_a?(GraphNode::Knob) && k.name
          # (made by `new` where a loaded set reads the bus first)
          return word_of(n) if n.is_a?(GraphNode::BusTap)
          # (what a bus or the master is given; a save builds its block with one
          # of its own)
          return 'mix_source' if n.is_a?(GraphNode::MixSource::Channel) || n.is_a?(GraphNode::MixSource)
          call = GraphNode::Recipe.record_of(n)&.call
          w = call&.name&.to_s
          w = PlayerWords.call_word(n) if !old && PlayerWords::OLD.include?(w)
          w = 'lfo' if w.nil? && n.is_a?(MB::Sound::Tone) && n.respond_to?(:lfo?) && n.lfo?
          operator = w&.match?(/\A(\*|\+|-|\/|\*\*)\z/)
          # (a name the code gave, `E3.saw.named(:sw2)`, a recorded call)
          named_here = n.respond_to?(:named?) && n.named? && GraphNode::Recipe.config_of(n).any? { |c| c.name == :named }
          return w if w && !operator && !named_here # (the DSL word the code called: env, keytrack, lfo)

          if n.respond_to?(:named?) && n.named?
            # (a node the code named, or a library method named inside, made
            # by an operator, `.named('Accent sweep')`: by its name, as a
            # path word; live knobs M3b)
            nw = n.graph_node_name.to_s.downcase.gsub(/[^a-z0-9]+/, '_').gsub(/\A_+|_+\z/, '')
            return nw unless nw.empty?
          end
          product = n.is_a?(GraphNode::Multiplier) || n.is_a?(GraphNode::BinaryOperation) || (n.is_a?(GraphNode::Mixer) && !n.is_a?(GraphNode::Strip))
          if (w.nil? && product) || operator
            # (a product or power of signals, `env * velocity`, `2 ** x`: named
            # by its first signal, live knobs M3b; never by its operator)
            first = (n.respond_to?(:sources) ? n.sources.values : []).find { |x|
              x.respond_to?(:sample) && !GraphNode.climb_tee_tree(x).is_a?(GraphNode::Constant)
            }
            return source_word(first, depth + 1, old: old) if first && !first.equal?(src) && depth < 8
          end
          w || (old ? word_of(n) : PlayerWords.of(n, word_of(n)))
        end

        # Records +path+'s entry (one node reading it: every member's are
        # gathered).
        #
        # +at+ is the parameter of +node+ that reads the cell where it isn't
        # +d+ (a map node's base stands for the filter's cutoff it drives).
        def note(path, kind, knob, node, d, panel: false, at: d&.name)
          path = Container.normal(path).to_sym
          @lock.synchronize {
            unless (e = @entries[path])
              refs = ObjectSpace::WeakMap.new
              e = @entries[path] = Entry.new(path: path, kind: kind, knob: knob, refs: refs, declaration: d, home: @name)
            end
            e.knob = knob
            e.kind = kind
            e.note_node(node, at)
            @seen << path if @seen && !@seen.include?(path)
          }
          panel_cell(knob) if panel && knob
          time_curve(knob) if panel && knob && d&.role == :time
        end

        # A panel knob passed straight into a time (fdecay) moves on the
        # exponential curve the instrument's other times have, when its
        # range allows one.
        def time_curve(k)
          spec = spec_of(k)
          return unless spec.curve == :linear && k.name.to_s.start_with?("#{@name}/") && spec.range.begin.to_f > 0

          @session.respec_sound(k, curve: :exp)
        end

        # Knob +k+'s Spec in the sound being built (Session#sound_spec).
        def spec_of(k) = @session.sound_spec(k)

        # Has parameter +name+ of +node+ read cell +k+, in seconds where the
        # sound being built holds a tempo length there.
        def attach(node, name, k)
          node.attach_cell(name, k, length: spec_of(k).param&.type == :duration)
        end

        # A panel knob (the instrument's param, :"lead/cutoff") as a cell:
        # what its instrument wrote is its baseline.
        #
        # It is this sound's from here, unless it is the track's: a knob of its
        # effects or its clip stays while its sounds change, so its cell is in
        # whichever is there (Sounds::TrackSound).
        def panel_cell(k)
          return if k.sound && !k.sound.equal?(self)
          # (the cell of a build that was refused is nobody's)
          return if k.cell && (k.sound || k.of_track || k.cell.container.equal?(self))
          return unless k.name.to_s.start_with?("#{@name}/")
          w = Arrangement::TrackKnobs.written_value(k)
          # (a knob deeper than the panel's top level is the panel's only
          # when the instrument made it: a kit voice's :"drums/kick/decay")
          return if w.nil? && k.name.to_s.delete_prefix("#{@name}/").include?('/')

          w = k.latest_value if w.nil?
          k.cell = GraphNode::Knob::Cell.new(container: k.of_track ? Sounds::TrackSound.new(session: @session, name: @name) : self, path: k.name, kind: :panel, written: w, defined: w)
        end

        # Stands for the place of a choice a list no longer has.
        NO_CHOICE = -1.0

        # The cell for +path+: the Session knob :"name/path" (made at
        # +written+ with the declaration's range, widened to hold it), or
        # the existing one (another member's, or an earlier build's: its
        # value kept, the new code's number noted for #rerun!).
        def cell(path, param, written, kind, base: nil)
          path = Container.normal(path)
          kname = Name.join(@name, path)
          k = usable(kname, @session.knob_named(kname)) || twin_line(path, kname) || old_word_line(path, kname)
          if k
            c = k.cell
            return k if !base.nil? && c&.container.equal?(self) && rewrite!(k, path, param, written, base)
            saved = c.nil? && @lock.synchronize {
              @mismatches&.reject! { |d| d.is_a?(Lost) && d.path == kname }
              @saved.delete?(kname.to_s)
            }
            sw = saved ? @lock.synchronize { @saved_written&.delete(kname.to_s) } : nil
            if param.choices? && k.spec.choices? && c.nil? && saved
              # (a switch's line: by its choices, whatever order or list the
              # class has now; one it no longer has is listed, not applied)
              was = k.spec.choice(k.latest_value)
              at = param.range.index(was)
              wrote = sw.nil? || sw.is_a?(Numeric) ? sw : param.range.index(sw)&.to_f || NO_CHOICE
              k.respec(range: param.range, default: param.range[(at || written).round])
              if at.nil?
                k.start_at(written)
                k.cell = GraphNode::Knob::Cell.new(container: self, path: kname, kind: kind, written: written, defined: written, base: base)
                not_placed!(kname, was.inspect, k.latest_value, why: "isn't one of its choices any more (#{param.range.map(&:inspect).join(', ')})")
                return k
              end
              k.start_at(at.to_f)
              sw = wrote
            end
            if sw && base.nil? && ending?(path)
              # (a `with` ending may still write this number: the line is
              # compared once the build is over, #end_build)
              line = sw
              sw = nil
              @lock.synchronize { @held_lines[path] = -> { mismatch!(k, kname, path, param, k.cell.written, line, kind, k.cell.base) unless same?(line, k.cell.written) } }
            end
            if sw && written.is_a?(Numeric) && !same?(sw, written)
              # (the code writes another number here than the line was
              # saved against: the line was turned on another node, or the
              # code changed; the code's number plays, the line is listed)
              mismatch!(k, kname, path, param, written, sw, kind, base)
              return k
            end
            if c.nil? && (kind != :role || saved) && Arrangement::TrackKnobs.written_value(k).nil?
              # (a set document's knob line for the path: the live value of
              # a cell the track's build now makes; live knobs M1b; an
              # unnamed node's too when the set saved the track designed,
              # ux-test of live knobs M3, bugs 2-3)
              k.cell = GraphNode::Knob::Cell.new(container: self, path: kname, kind: kind, written: written, defined: written, base: base)
              @lock.synchronize { @made[path] = :saved if @made }
              return k
            end
            return k unless c&.container.equal?(self) # (a knob of that name the user made: read it)
            c.next_written = written unless same?(c.written, written)
            c.base = base
            retype(k, param, written)
            return k
          end

          p = Container.widened(param, written).with(name: kname)
          k = @session.knob(kname, nil, own: self, param: p) or return nil
          # (the code's number exactly: a default in dB reads back rounded)
          k.start_at(written)
          k.cell = GraphNode::Knob::Cell.new(container: self, path: kname, kind: kind, written: written, defined: written, base: base)
          @lock.synchronize { @made[path] = :new if @made }
          start_as_twin(k, path, param)
          k
        end

        # Has cell +k+, which this build already made or read at the code's
        # number +base+, take the `with` value +written+ (an ending placed
        # by #end_build): as if #cell had been given it at first.  False,
        # changing nothing, for a cell that needs no such care (another
        # lane's reading of the same value).
        def rewrite!(k, path, param, written, base)
          made = @lock.synchronize { @made&.[](path) }
          c = k.cell
          return true if made && same?(c.written, written)
          return false if made && !same?(c.written, base)
          if made.nil?
            # (an earlier build's cell: its next number, as #cell notes it)
            c.next_written = same?(c.written, written) ? nil : written
            c.base = base
            retype(k, param, written)
            return true
          end

          c.written = c.defined = written
          c.base = base
          if made == :new
            unless param.choices?
              p = Container.widened(param, written)
              @session.respec_sound(k, range: p.range, curve: p.curve, unit: p.unit, default: p.default)
            end
            k.start_at(written)
          end
          true
        end

        # Knob +k+ (a set's knob line for +path+, saved against +saved+)
        # becomes the cell at the code's number +written+ instead of its
        # line's value, and the line is listed (see #mismatches).
        def mismatch!(k, kname, path, param, written, saved, kind, base)
          was = k.latest_value
          k.cell = GraphNode::Knob::Cell.new(container: self, path: kname, kind: kind, written: written, defined: written, base: base)
          retype(k, param, written)
          fit!(k, written)
          @session.turn(kname, written) unless same?(was, written)
          line = "turn #{kname.inspect}, #{number(was, k)}"
          d = Dropped.new(path: kname, was: was, now: written,
                          reason: "the set's #{number(was, k)} was saved where the code wrote #{saved == NO_CHOICE ? 'a choice it no longer has' : number(saved, k)}, and the code here writes #{number(written, k)}: not applied",
                          line: line)
          @lock.synchronize { (@mismatches ||= []) << d }
          Container.say(Rerun.new(name: @name, kept: [], dropped: [d]))
        end

        # Switch +k+ takes the list of another class's switch at its path (an
        # instrument whose `filter` is another filter): what it held by word
        # where the new list has it, else the code's choice (at +written+).
        # Each sound's nodes follow it while it holds their list
        # (Knob#deliver_to): its words aren't the others'.
        def rechoose(k, param, written)
          list = param.range
          spec = spec_of(k)
          at = ->(v) { v.is_a?(Numeric) && list.index(spec.choice(v))&.to_f || written }
          c = k.cell
          held, c.written, c.defined = [sound_value(k), c.written, c.defined].map(&at)
          c.next_written = same?(c.written, written) ? nil : written
          @session.respec_sound(k, range: list, default: list[written.round])
          @session.hold_sound(k, held)
        end

        # A new build's declaration +param+ for an existing cell +k+ of
        # another kind (an instrument whose decay is a tempo length where
        # the last one's was in seconds, or the other way): the knob takes
        # the new kind's range and unit, so the new number lands on it
        # (live knobs M3b, every track's inner numbers with item 8's length
        # cells).
        def retype(k, param, written)
          old = spec_of(k).param
          return if param.nil? || old.nil?
          return rechoose(k, param, written) if param.choices? && old.choices? && param.range != old.range
          return if param.type == old.type

          p = Container.widened(param, written)
          @session.respec_sound(k, range: p.range, curve: p.curve, unit: p.unit, default: p.default)
        rescue StandardError
          nil
        end

        # The `with` value for +path+ in this build (#override), marked
        # used, or nil.  +put_back+ unmarks it (a map node's path whose base
        # takes it).  Only a path given as this very route is taken here;
        # +late+ (called with the value) places one given as an ending of
        # it, once the build is over and every route is known (#end_build).
        def take_override(path, put_back: nil, late: nil)
          key = Container.normal(path).to_s
          was = old_path(key)
          @lock.synchronize {
            unless (o = @overrides[key] || ((t = twin_of(key)) && @overrides[t]) || (was != key && @overrides[was]))
              (@late[key] ||= []) << late if late && (ending_of?(key) || (was != key && ending_of?(was)))
              return nil
            end
            o[:used] = put_back.nil?
            put_back.nil? ? o[:at] |= [key] : o[:at] -= [key]
            @overrides[was][:used] = o[:used] if was != key && @overrides.key?(was) # (given by both names)
            put_back.nil? ? o[:value] : nil
          }
        end

        # True if a `with` path of this build is the ending of +path+, and
        # +path+ isn't given itself.
        def ending?(path)
          key = Container.normal(path).to_s
          @lock.synchronize { !@overrides.key?(key) && ending_of?(key) }
        end

        # (see #ending?; +@lock+ held)
        def ending_of?(key)
          @overrides.each_key.any? { |kk| ends?(key, kk) }
        end

        # Notes every knob the track's instrument made (TrackKnobs: its
        # entry's params, a kit's voices, :"drums/kick/decay", a build knob
        # such as the init voice's sync) and every bound literal's knob as
        # the panel (live knobs M1b: a track's knobs are its panel until
        # M5), whether or not a node reads it.
        def panel_scan
          prefix = "#{@name}/"
          @session.knobs.each_value do |k|
            next unless k.name.to_s.start_with?(prefix)
            next if k.cell && !k.cell.container.equal?(self)
            next if k.cell && k.cell.kind != :panel
            next if Arrangement::TrackKnobs.written_value(k).nil?

            note(k.name.to_s.delete_prefix(prefix), :alias, k, k, nil, panel: true)
          end
        end
        public :panel_scan

        # +param+ with its range widened to hold +value+ (a number in its
        # base unit) and +value+ as its default.
        def self.widened(param, value)
          return param.with(default: param.range[value.round.clamp(0, param.range.length - 1)]) if param.choices?
          r = param.magnitude_range
          return param.with(default: param.typed(value)) if r.nil? || r.cover?(value)

          # (a time of 0 s, or a value past 0, on an exponential range of a
          # param that may leave it (clamp: false, an envelope's attack):
          # the range stays, so a hand on it moves evenly in ratio from 0.1
          # ms, and the cell holds the code's number exactly; the knob is at
          # the bottom: Param::Scale.position.  knobs-fixes-1, his "attack
          # curve jumps too quickly at the start from the kronos control":
          # widened to 0..10 s, linear, a 7-bit slider's first step was 79
          # ms)
          if param.curve == :exp && !param.clamp && value * r.begin <= 0
            return param.with(default: param.typed(value))
          end

          lo = [r.begin, value].min
          hi = [r.end, value].max
          hi = lo + 1.0 if hi <= lo
          begin
            param.with(range: param.typed(lo)..param.typed(hi), default: param.typed(value))
          rescue MB::Sound::Param::Error
            # (0 on an exponential range, an attack of 0 s: the range from 0,
            # linear, so the code's number stays what it was)
            param.with(range: param.typed(lo)..param.typed(hi), default: param.typed(value), curve: :linear)
          end
        end
      end

      # A Session's containers by name (see Container).
      #
      # Every track is one, and so is a named player played at the console
      # (live) whose graph loads no graph document (`bg :wah,
      # midi.hz.ramp.lp4(800)`; not a Synth's voices, built before the player
      # was named).  Song scripts' players stay as they were (the golden set's
      # songs moved when they were containers).
      module Containers
        class << self
          # True (the default since live knobs M3b, his K2/K4) when every
          # track's inner numbers are cells from its first build; false
          # puts back M1b's rule (cells once `design` opens a track, or
          # where a `with` writes them).  The switch back for his review,
          # not public API.
          attr_accessor :every_track
        end
        self.every_track = true

        # Sets up the containers (Session#initialize: every Session has its
        # instance variables from the start; ivar_layout_spec).
        def init_containers
          @containers_lock = Mutex.new
          @containers = {}
          @container_tracks = Set.new
        end
        private :init_containers

        # The Container that +name+ (a track or player) means here (its newest
        # sound, or the one heard: Sounds#sound_meant), made if there is none.
        def container(name)
          name = name.to_sym
          container?(name) || begin
            c = @containers_lock.synchronize { @containers[name] ||= Container.new(self, name) }
            sounds_changed!
            c
          end
        end

        # The Container +name+ means here, or nil.
        def container?(name) = sound_meant(name.to_sym)

        # The containers here ({ name => Container }).
        def containers
          sounds_meant.to_h { |c| [c.name, c] }
        end

        # Takes the container named +name+ out (a refused track's check made
        # it; Arrangement#track), unless `design` opened it.
        def forget_container(name)
          name = name.to_sym
          newest_sound!(name, nil) unless @containers_lock.synchronize { @container_tracks.include?(name) }
        end

        # Takes the container named +name+ out, designed or not (#untrack:
        # the track's knobs go with it), in the running command, so undo
        # puts the same Container back (its knobs and cables with it)
        # and redo takes it out again.  Its knobs named in +keep+ stay, as the
        # Session's.  Returns the Container, or nil.
        def drop_container(name, keep: [])
          name = name.to_sym
          designed = @containers_lock.synchronize { @container_tracks.include?(name) }
          c = container?(name) or return nil
          drop = ContainerDrop.new(self, name, c, designed, c.table.slice(*keep).values)
          drop.restore_undo_state(nil)
          note_undo_extra(drop, c, nil)
          c
        end

        # The undo participant of #drop_container: puts +sound+ back (with
        # +designed+, as one `design` opened), or takes it out (nil), its knobs
        # +kept+ the Session's meanwhile.
        class ContainerDrop
          def initialize(session, name, sound, designed, kept)
            @session = session
            @name = name
            @sound = sound
            @designed = designed
            @kept = kept
          end

          def restore_undo_state(state)
            @session.send(:restore_container, @name, state, @designed)
            @kept.each { |k| state ? @session.own_again(k, @sound) : @session.keep_knob(k) }
          end
        end

        # (ContainerDrop's step)
        def restore_container(name, sound, designed)
          @containers_lock.synchronize { sound && designed ? @container_tracks << name : @container_tracks.delete(name) }
          newest_sound!(name, sound)
        end
        private :restore_container

        # Marks track +name+ designed (UI::Design#open: the sound screen
        # opened it; `ruby :name` prints its built graph with its values in
        # place) and returns its Container.  Its inner numbers are cells
        # whether or not it is designed (live knobs M3b).
        def container_track!(name)
          @containers_lock.synchronize { @container_tracks << name.to_sym }
          c = container(name)
          c.inner = true
          c
        end

        # The Container of track +name+ (every track is one: live knobs
        # M1b), or nil for no name.  Its panel is the track's knobs, and
        # every inner number of its sound a cell, designed or not (live
        # knobs M3b, his K2/K4: "every track's inner numbers are knobs
        # now"; listings show them at their "all" zoom).
        def container_track(name)
          return nil if name.nil?
          c = container(name)
          c.inner = true if !c.inner && (Containers.every_track || @containers_lock.synchronize { @container_tracks.include?(name.to_sym) })
          c
        end

        # The Container of console player +name+: every declared number
        # of its graph a cell (M1a's console players).
        def player_container(name)
          c = container(name)
          c.inner = true
          c
        end

        # True if `design` opened track +name+ (see #container_track!).
        def designed_track?(name)
          @containers_lock.synchronize { @container_tracks.include?(name.to_sym) }
        end

        # True if +nodes+ (a console player's graph) load a graph document
        # (a library instrument: not a container in M1a).
        def self.document_in?(nodes)
          Array(nodes).any? { |n|
            (n.respond_to?(:graph) ? [n, *n.graph] : [n]).any? { |x| x.is_a?(GraphNode::Constant) && x.param_of }
          }
        end
      end
    end
  end
end
