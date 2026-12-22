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
        # How a path was named (Knob::Cell#kind): the instrument's panel,
        # a node named in the code, a node by its DSL word.
        KINDS = [:panel, :named, :role].freeze

        # One parameter path: its +knob+ (the cell, or the knob a panel
        # param or `knob(:x)` passed in), its +kind+ (KINDS, or :signal for
        # a parameter a signal drives, :per_channel for one the code gave
        # each channel its own number: nothing to turn there yet), the
        # +nodes+ reading it ([node, param name] pairs, every member's),
        # and the node's declaration.
        Entry = Struct.new(:path, :kind, :knob, :refs, :declaration, keyword_init: true) do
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
        # couldn't keep (Dropped); #lines says it at the console.
        Rerun = Data.define(:name, :kept, :dropped, :turns) do
          def initialize(name:, kept:, dropped:, turns: [])
            super
          end

          def empty? = kept.empty? && dropped.empty?

          # Turns the knobs the new code set (+turns+: [[knob, value], ...])
          # at whole note +time+, where the new definition lands (now when
          # nil), so the sound playing until then keeps its values.
          def land(session, time = nil)
            turns.each do |k, v|
              next session.rejoin(k, v, time) if v.is_a?(GraphNode::Knob) # (a unison copy, with its group again)
              # (a tempo length's cell keeps whole notes, and `turn` takes
              # lengths only: as a plain number it was refused, and
              # house_bass after acid kept acid's 7.n2 decay)
              v = Sequence::Duration.new(Rational(v).rationalize(Rational(1, 1_000_000))) if v.is_a?(Numeric) && k.spec.param&.type == :duration
              session.turn(k.name, v, start_time: time)
            end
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

        def initialize(session, name, inner: false)
          @session = session
          @name = name.to_sym
          @inner = inner
          @overrides = {}
          @candidates = []
          @entries = {}
          @aliases = {}
          @offs = {} # (settings that can't turn as their builder's call was written: BuilderSection#off)
          @own_paths = ObjectSpace::WeakKeyMap.new # (a node => { its parameter => its own path, a unison copy's by index })
          @first_numbers = {} # (this build's: a path the copies of a unison share => the first copy's number)
          @set_apart = {} # (this build's: a copy's path => whether it keeps a cell of its own)
          @old_lanes = [] # (this build's voices' keys by an old set's rule: #legacy_paths!)
          @lock = Mutex.new
          # (weak: a container never keeps a build alive; research-knobs-s1
          # found every build's synth kept, 430 KB a lane each)
          @lane_keys = ObjectSpace::WeakKeyMap.new
          @adopted = ObjectSpace::WeakMap.new # (synths whose lanes were adopted as they built; live knobs M4 wires member cables into their lanes)
          @seen = nil
          @last_seen = []
          @comparing = nil
          @cables = []
          @same_sound = false
          @saved = Set.new
        end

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
        # A new instrument (#reset!) ends it.  This is exactly as right as
        # the old load was: the old lines were written from the live build.
        #
        # +rule+ :ungrouped is for a set of format 37, whose routes counted
        # every copy of a unison, and the nodes inside a builder, apart.
        def legacy!(rule = :calls)
          @lock.synchronize { @legacy = rule; @legacy_map ||= {}; @legacy_build ||= {} }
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

        # Runs the block with +container+ adopting what builds in it: a
        # Synth's lanes as it makes them (#adopt_lane), and the block's
        # result (#adopt).  Returns the block's value.
        def self.adopting(container)
          return yield if container.nil?
          result = Internal.with_local(:mb_sound_container, container) {
            container.begin_build
            yield
          }
          container.adopt(result) if result.respond_to?(:sample) || result.is_a?(Array) || result.respond_to?(:outputs)
          container.end_build
          result
        end

        # Starts collecting the paths one build reads (see #end_build).
        def begin_build
          drop_joined
          @lock.synchronize {
            @seen = []
            @overrides = {}
            @candidates = []
            @first_numbers = {}
            @set_apart = {}
            @old_lanes = []
            @legacy_build = {}
            @legacy_overrides_done = nil
          }
        end

        # Notes +path+ as one a `with` could name (for its errors).
        def note_candidate(path)
          path = Container.group_of(path)
          @lock.synchronize { (@candidates ||= []) << Container.normal(path).to_s if @overrides.any? && !@candidates&.include?(Container.normal(path).to_s) }
        end

        # The paths the build just finished read (the latest definition's,
        # for #rerun!).  Raises ArgumentError for a `with` path no node of
        # the build has (Library::Variants: entries' paths resolve).
        def end_build
          panel_scan
          missed = nil
          routed = nil
          @lock.synchronize {
            @last_seen = @seen if @seen
            @seen = nil
            missed = @overrides.reject { |_, o| o[:used] }
            routed = @overrides.select { |_, o| o[:route] }
            @overrides = {}
          }
          have = @lock.synchronize { @candidates.dup }
          have = entries.keys if have.empty?
          have = have.map(&:to_s)
          routed.each do |p, o|
            ends = have.select { |c| c == p || c.end_with?("/#{p}") }.uniq
            next if ends.length <= 1
            raise Knobs::AmbiguousPath, "#{@name}: with(...) names #{Container.nested_text(p)}, the end of #{ends.map { |e| Container.nested_text(e) }.join(' and of ')}: " \
                                        'give more of its route'
          end
          if legacy?
            # (an old set's: the track plays without it, and says so)
            missed.each { |path, o| not_placed!(Name.join(@name, path), GraphNode::Knob.number(o[:value]), o[:value]) }
            return
          end
          return if missed.empty?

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
        def override(values)
          @lock.synchronize {
            values.each { |path, v| @overrides[Container.normal(path).to_s] = { value: v, used: false } }
          }
          self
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

        # The knob +path+ (relative or full) turns: its entry's, or a
        # unison copy's own (Container#member_knob), or nil.  Raises for a
        # setting the builder's call can't turn as written
        # (BuilderSection#off).
        def cell_at(path)
          k = entry(path)&.knob
          # (an entry of a build that is gone keeps its knob)
          k = nil unless k && @session.knob_named(k.name).equal?(k)
          k ||= member_knob(path)
          return k if k
          why = @lock.synchronize { @offs[relative(path)] } or return nil
          raise ArgumentError, "#{Name.join(@name, relative(path)).inspect} doesn't turn as the code wrote it: #{why}"
        end

        # The other names of this container's paths ({ alias => path }):
        # an ADSR's :"amp_env/segment[0]/time" for :"amp_env/attack", a
        # segment list's :"env/attack" (GraphNode::Declared's aliases).
        def aliases
          @lock.synchronize { @aliases.dup }
        end

        # True if +rest+ is only the setting of a family's or a unison's
        # member in +path+ (`gain` in `eq/band[3]/gain`): too little to name
        # it.
        def inside_member?(path, rest)
          word = path.delete_suffix("/#{rest}")[/([A-Za-z_]\w*)\[\d+\]\z/, 1]
          !word.nil? && Container.member_word?(word)
        end
        private :inside_member?

        # +path+ relative to the container (:"filter/drive"), with `[0]`
        # dropped (the first of a kind is its word alone).
        def relative(path)
          s = path.to_s
          s = s.delete_prefix("#{@name}/")
          Container.normal(s).to_sym
        end

        # A path with `[0]` dropped where it counts nodes of one word
        # (:"lp4[0]/x" is :"lp4/x").  A family's or a unison's first member
        # keeps it (:"band[0]/gain", :"unison[0]/pwm": the word alone is
        # every copy, or no path).
        def self.normal(path)
          path.to_s.gsub(/([A-Za-z_]\w*)\[0\]/) { member_word?($1) ? $& : $1 }
        end

        # Words whose `[n]` names a member: the declared families'
        # (GraphNode::Declared.family_words) and the unisons'
        # (Routes; `unison2` is a second one).
        GROUP_WORDS = %w[unison].freeze

        def self.member_word?(word)
          GraphNode::Declared.family_words.include?(word) || group_word?(word)
        end

        # +path+ as the copies of a unison share it: without their indexes
        # (:"unison[3]/lp4/cutoff" is :"unison/lp4/cutoff"; a second wire's
        # word, `input/unison[1].level`, is no copy).
        def self.group_of(path)
          path.to_s.gsub(/([A-Za-z_]\w*)\[\d+\](?=\/|\z)/) { group_word?($1) ? $1 : $& }
        end

        # The paths that name +path+'s place among a unison's copies, its own
        # first, the shared one last: nested unisons may be named by either
        # index.
        def self.own_paths(path)
          parts = Name[path.to_sym].parts.map(&:to_s)
          at = parts.each_index.select { |i| parts[i].match?(/\A[A-Za-z_]\w*\[\d+\]\z/) && group_word?(parts[i][/\A\w+/]) }
          (0...(1 << at.length)).sort_by { |bits| bits.digits(2).sum }.map { |bits|
            p = parts.dup
            at.each_with_index { |i, k| p[i] = p[i][/\A\w+/] if bits[k] == 1 }
            p.join('/')
          }
        end

        # True for a unison's word (`unison`, `unison2`).
        def self.group_word?(word) = GROUP_WORDS.include?(word.sub(/\d+\z/, ''))

        # The cells (knobs) of this container, in path order.
        def knobs
          entries.values.map(&:knob).compact.uniq
        end

        # Adopts +graph+ (a node, an Array of nodes, or a bundle): every
        # declared node in it that a Synth's lanes don't already hold gets
        # its cells (see the class description).  Synths built outside a
        # container (a console player's) have their lanes adopted here, and
        # their plans told (Plan.changed).
        def adopt(graph)
          roots = graph.respond_to?(:outputs) && !graph.respond_to?(:sample) ? graph.outputs : Array(graph)
          roots = roots.select { |r| r.respond_to?(:sample) }
          return self if roots.empty?

          order = Container.walk(roots)
          synths = order.grep(MB::Sound::Synth)
          inside = {}.compare_by_identity
          # (a Synth built outside a container, a console player's: its
          # lanes stay as they are; changing a built Synth's lanes under its
          # idle-skipping and plan bookkeeping broke it (wavetable_song: a
          # NoteEnvelope's GM time branch destroyed while read).  Its voices
          # get cells when a designed track builds them, as M1b does for
          # every track.)
          synths.each do |syn|
            graphs = syn.lane_graphs
            graphs.each { |g| g.each { |n| inside[n] = true } }
          end
          return self unless @inner || overriding?
          lanes = synths.flat_map { |syn| (@lane_keys[syn] || []).map(&:last) }
          adopt_nodes(order.reject { |n| inside.key?(n) }, nil, replan: true, taken: lanes)
          self
        end

        # +keys+ ([[node, key], ...]) with each unnamed node's key that a
        # Synth's voice already holds (+taken+: lane 0's keys) numbered on
        # at its place (`lp4` after the voice's `lp4` is `lp4[1]`), so a
        # track's chain after its synth (`synth { ... }.lp4(3000)`) has
        # cells of its own: before, both read the voice's.
        def past_lanes(keys, taken)
          return keys if taken.empty?
          used = taken.to_set
          keys.map { |n, k|
            next [n, k] unless used.include?(k) && !(n.respond_to?(:named?) && n.named?)
            place, _, leaf = k.rpartition('/')
            word = leaf.sub(/\[\d+\]\z/, '')
            i = leaf[/\[(\d+)\]\z/, 1].to_i
            i += 1 while used.include?(Container.normal([place, i == 0 ? word : "#{word}[#{i}]"].reject(&:empty?).join('/')))
            nk = [place, i == 0 ? word : "#{word}[#{i}]"].reject(&:empty?).join('/')
            used << nk
            [n, nk]
          }
        end

        # True while the build has `with` values to place (#override).
        def overriding?
          @lock.synchronize { !@overrides.empty? }
        end

        # Adopts lane +idx+ of +synth+ (its outputs +outputs+, as the Synth
        # builds it): lane 0 names the declared nodes, and every lane's
        # nodes read the same cells, matched by build order (the same
        # recorded calls in the same order; a lane of another shape raises,
        # the guard over the library's synths).
        def adopt_lane(synth, outputs, idx, replan: false)
          return unless @inner || overriding?
          @adopted[synth] = true
          order = Container.walk(Array(outputs))
          keys = keys_for(order)
          lane0 = (@lane_keys[synth] ||= keys.map { |n, k| [n.class, k] }) if idx == 0
          lane0 ||= @lane_keys[synth]
          if lane0 && idx > 0
            mine = keys.map { |n, k| [n.class, k] }
            unless mine == lane0
              if mine.map(&:first) == lane0.map(&:first)
                # (the same nodes in the same order, counted from another
                # place: a lane built after the patch's counting ended, a
                # live monitor's, numbers its calls on; voice 0's keys)
                keys = keys.each_with_index.map { |(n, _), i| [n, lane0[i][1]] }
              else
                # (a voice of another shape keeps its numbers: its knobs
                # can't be shared with voice 0's, and since every track's
                # inner numbers are cells (live knobs M3b) a refusal would
                # refuse the track; the other voices turn)
                @lock.synchronize { (@uneven ||= Set.new) << idx }
                return
              end
            end
          end
          legacy_paths!(keys, order) if idx == 0
          adopt_keyed(keys, replan: replan, order: order)
          wire_member_cables(synth, idx, order)
        end

        # Member cables (live knobs M4, GraphNode::Knob::MemberCable) on
        # the knobs lane +idx+ of +synth+ reads reach it as it builds
        # (a re-run, a new instrument with the same parameter), before its
        # plans install.
        def wire_member_cables(synth, idx, order)
          order.each do |node|
            next unless node.is_a?(GraphNode::Declared)

            node.declared.each do |pname, d|
              next if d.option? || !d.writer

              kn = GraphNode::Declared.knob_of(node.declared_value(pname)) or next
              at = [node, pname]
              kn.cables.each do |cb|
                next unless cb.member? && cb.attached?

                # (a second cable on the knob nests around the first: on its map node's base)
                l = cb.add_lane(*at, synth.lanes[idx], synth.sample_rate, synth)
                at = [l.map, :base] if l
              end
            end
          end
        end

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
        # (`flanger/depth`), and a unison's copies share the keys of what
        # its block builds (`unison/lp4`), each a member by index: see
        # Routes.
        def keys_for(order)
          routes = Routes.new(order) { |n| keyable?(n) }
          sections = {}.compare_by_identity
          keys = order.flat_map { |n|
            sec = n.respond_to?(:builder_section) ? n.builder_section : nil
            next [[Container.holder(n), routes.keys[n]]] if keyable?(n) && routes.keys.key?(n) && sec.nil?
            next [] if sec.nil? || sections.key?(sec) || !routes.keys.key?(sec)
            sections[sec] = true
            [[sec, routes.keys[sec]]]
          }
          # (a unison's copies in their order: the first one's numbers are
          # the group's, #cell, as its block prints them)
          keys.each_with_index.sort_by { |(_, k), i| [k.include?('[') ? copy_indexes(k) : [], i] }.map(&:first)
        end

        # The indexes of the unison copies key +key+ is in, outer first.
        def copy_indexes(key)
          key.scan(/([A-Za-z_]\w*)\[(\d+)\](?=\/|\z)/).filter_map { |w, i| i.to_i if Container.group_word?(w) }
        end
        private :copy_indexes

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
          # (a node with several outputs: its record is its bundle's)
          call = (GraphNode::Recipe.record_of(node) || ((b = GraphNode::Recipe.bundle_of(node)) && GraphNode::Recipe.record_of(b)))&.call
          call = Arrangement::LiteralBinding.call_of(node.channel_group.bundle) if call&.name == :[] && node.channel_group&.bundle
          call&.name&.to_s || Container.word_of(node)
        end

        # The keys today's rule before K40 gave the declared nodes of
        # +order+ (#key_of: names, else call ordinals, else build order;
        # flat), as [[node, key], ...]: a set saved before format 37 names
        # its inner cells so (see #translate).
        #
        # A set of formats 37 (+rule+ :ungrouped) named them by today's
        # routes, but every copy of a unison and every node a builder
        # wired inside apart (`lp4[3]`); format 38 groups them.
        def legacy_keys_for(order)
          if legacy_rule == :ungrouped
            keys = Routes.new(order, old: true) { |n| keyable?(n) }.keys
            return order.filter_map { |n| [n, keys[n]] if keys.key?(n) }
          end
          counts = Hash.new(0)
          keyed = {}.compare_by_identity
          order.filter_map { |n|
            next unless keyable?(n) && Routes.old_settings(n)
            twin = channel_copies(n).find { |m| keyed.key?(m) }
            keyed[n] = twin ? keyed[twin] : key_of(n, counts)
            [n, keyed[n]]
          }
        end

        # The other channel copies of +node+ (the members of its
        # ChannelGroup of its class), or an empty Array.
        def channel_copies(node)
          group = node.channel_group or return EMPTY
          group.members.select { |m| !m.equal?(node) && m.instance_of?(node.class) }
        end
        EMPTY = [].freeze
        private_constant :EMPTY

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
          return a == b if a.nil? || b.nil? || a.is_a?(Numeric) || b.is_a?(Numeric)

          ka = GraphNode::Declared.knob_of(a)
          kb = GraphNode::Declared.knob_of(b)
          return ka.equal?(kb) if ka || kb

          ma = map_node_of(a)
          mb = map_node_of(b)
          return ma.equal?(mb) if ma || mb

          a.respond_to?(:sample) && b.respond_to?(:sample)
        end

        # A node's key in its container by the rule before K40 (a set saved
        # before format 37 names cells so; see #legacy_keys_for): the name
        # the code gave it (.named('filter')), else its DSL word with its
        # place among calls of that word in its scope (`lp4`, then `lp4[1]`:
        # counted from 0, the maintainer's answer, 2026-12-19), else its
        # class's word counted in build order.
        def key_of(node, counts = Hash.new(0))
          return node.instance_variable_get(:@graph_node_name).to_s if node.named?
          if node.is_a?(GraphNode::Strip)
            # (a sum: its word is `sum`, counted in build order, never its
            # operator's)
            ord = counts['sum']
            counts['sum'] += 1
            return ord == 0 ? 'sum' : "sum[#{ord}]"
          end

          call = GraphNode::Recipe.record_of(node)&.call
          # (a channel copy's record is the bundle's `[0]`: its word is the
          # call that made the bundle)
          call = Arrangement::LiteralBinding.call_of(node.channel_group.bundle) if call&.name == :[] && node.channel_group&.bundle
          word = call&.name&.to_s || Container.word_of(node)
          ord = call&.ordinal
          unless ord
            ord = counts[word]
            counts[word] += 1
          end
          ord.to_i == 0 ? word : "#{word}[#{ord}]"
        end

        # The class word of a declared node without a recorded call.
        def self.word_of(node)
          case node
          when GraphNode::FourPole then node.kernel_filter.mode == :diode ? 'diode' : 'lp4'
          when GraphNode::MapNode then 'around'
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
            next if done[k] && seen.include?(e.path)
            done[k] = true if seen.include?(e.path)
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
              if (k.edited? || c.defined != c.written) && dropped.none? { |d| d.path == k.name }
                dropped << Dropped.new(path: k.name, was: k.latest_value, now: nil,
                                       reason: 'the new code has no such parameter', line: "turn #{k.name.inspect}, #{number(k.latest_value, k)}")
              end
              next
            end

            edited = !same?(k.latest_value, c.written) || !same?(c.defined, c.written)
            if c.next_written && !same?(c.next_written, c.written)
              new = c.next_written
              if edited && !same?(k.latest_value, new)
                dropped << Dropped.new(path: k.name, was: k.latest_value, now: new, reason: "the code changed it to #{number(new, k)}",
                                       line: "turn #{k.name.inspect}, #{number(k.latest_value, k)}")
              end
              c.written = new
              c.defined = new
              c.next_written = nil
              fit!(k, new) if c.literal? && new.is_a?(Numeric)
              turns << [k, new] unless same?(k.latest_value, new)
            elsif c.role? && edited && !@same_sound
              dropped << Dropped.new(path: k.name, was: k.latest_value, now: c.written, reason: "an unnamed node starts fresh at #{number(c.written, k)}",
                                     line: "turn #{k.name.inspect}, #{number(k.latest_value, k)}")
              c.defined = c.written
              if (g = group_knob(k)) && printed_for(k).nil? then turns << [k, g]
              elsif !same?(k.latest_value, c.written) then turns << [k, c.written]
              end
            elsif edited
              kept << "#{k.name.to_s.delete_prefix("#{@name}/")} #{number(k.latest_value, k)}"
            end
            c.next_written = nil
          end
          written_cables(entries, seen).each { |k, cb| k.remove_cable(cb.name); kept << "#{k.name.to_s.delete_prefix("#{@name}/")}/#{cb.name} (in the code now)" }
          # (live cables stay with their knobs: listed too, ux-test of M1a)
          entries.each_value.filter_map(&:knob).uniq.each { |k| k.cables.each { |cb| kept << "#{k.name.to_s.delete_prefix("#{@name}/")}/#{cb.name} (a live cable)" } }
          r = Rerun.new(name: @name, kept: @same_sound ? [] : kept, dropped: dropped, turns: turns)
          defer ? r : r.land(@session)
        end

        # A new instrument on the track (see Arrangement#track): every
        # cell's definition becomes what the new build wrote, edits and
        # all, nothing said.  Returns a Rerun whose turns start the cells
        # the new build reads at its numbers (the panel's knobs start at
        # its values through TrackKnobs); Arrangement#track lands them
        # where the new instrument lands, in its command, so undo turns
        # them back.  (The maintainer's Linux test of M2/M3, note 3: after
        # `track :lead, L.inst.acid` the cells jungle_keys had made, its
        # `lead/env/attack` among them, kept their values: "This is not
        # the acid instrument's default settings".)
        def reset!
          seen = @lock.synchronize { @legacy = false; @last_seen.to_set }
          turns = []
          entries.each_value do |e|
            k = e.knob
            c = k&.cell
            next unless c&.container.equal?(self)
            c.written = c.next_written unless c.next_written.nil?
            c.defined = c.written
            c.next_written = nil
            next if c.kind == :panel || !seen.include?(e.path) || turns.any? { |t, _| t.equal?(k) }
            next unless c.written.is_a?(Numeric) && k.latest_value.is_a?(Numeric)
            if (g = group_knob(k)) && printed_for(k).nil?
              turns << [k, g] unless k.joined_group
              next
            end
            # (the knob's range widened to hold the new instrument's number;
            # live knobs M3b)
            fit!(k, c.written)
            next if same?(k.latest_value, c.written)
            turns << [k, c.written]
          end
          comparing.clear
          Rerun.new(name: @name, kept: [], dropped: [], turns: turns)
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
          begin_build
          adopt(nodes)
          end_build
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
          all = paths.map(&:to_s)
          all += all.filter_map { |p| p.sub(/\.(amount|level)\z/, '') if p.match?(/\.(amount|level)\z/) }
          # (an alias's ending is the ending of the path it names)
          ends = ->(p) { p != rest && p.end_with?("/#{rest}") && !inside_member?(p, rest) }
          found = all.uniq.select(&ends)
          return found unless found.empty?
          aliases.select { |a, _| ends.(a.to_s) }.map { |_, p| p.to_s }.uniq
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
          r = k.spec.param.magnitude_range
          return if r.nil? || r.cover?(value)
          p = Container.widened(k.spec.param, value)
          k.respec(range: p.range, curve: p.curve)
        rescue StandardError
          nil
        end

        def adopt_nodes(order, _lane, replan:, taken: [])
          keys = past_lanes(keys_for(order), taken)
          legacy_paths!(keys, order, after: true)
          adopt_keyed(keys, replan: replan, order: order)
        end

        # For a #legacy? container: maps the old keys of +order+'s nodes
        # (#legacy_keys_for) to their routes (+keys+), and renames the set's
        # knob lines (#saved!) and the build's `with` paths by it.
        #
        # +after+: +order+ is the chain after a synth, whose keys count on
        # from its voices' (#past_lanes), then as now.
        def legacy_paths!(keys, order, after: false)
          return unless legacy?

          list = legacy_keys_for(order)
          after ? list = past_lanes(list, @old_lanes) : @old_lanes.concat(list.map(&:last))
          old = list.to_h { |n, k| [n, k] }.compare_by_identity
          map = {}
          # (a unison copy's old key was its own, and so is its new one; copies
          # that shared a name shared a cell, and share one now)
          keys.group_by { |n, _| old[n] && Container.normal(old[n]) }.each { |o, list|
            next if o.nil?
            news = list.map { |_, k| k }.uniq
            map[o] = news.length > 1 && news.map { |k| Container.group_of(k) }.uniq.length == 1 ? Container.group_of(news[0]) : news[0]
          }
          slot_moves(order, old, keys).each { |o, n| map[o] ||= n }
          renames = []
          @lock.synchronize {
            # (one map per build, the first node of an old key winning: a
            # synth's voice and the chain after it shared one key under the
            # old rule, and the voice adopts first; a later build's map
            # stands for #translate; review 2, finding 6)
            @legacy_build.merge!(map) { |_, a, _| a }
            @legacy_map = @legacy_map.merge(@legacy_build)
            done = (@legacy_overrides_done ||= Set.new)
            prior = done.dup
            @overrides = @overrides.to_h { |p, o|
              next [p, o] if prior.include?(p)
              # (one no node here has waits for the rest of the build: the
              # chain after a synth)
              t = Container.translated(p, @legacy_build) or next [p, o]
              done << t
              [t, o]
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
          rename_permutation(renames)
          inside_builders!(order, keys, old)
        end

        # { old path => path } of the numbers inside written sums
        # (`mix/saw.level`) that are named by what the sum feeds, where that
        # is another place now: an input that wasn't a parameter then
        # (`env/t2_level/punch.level` is `env/segment[1]/level/punch.amount`),
        # a node that had no key (a sum into a formant), or a sum inside one
        # of those.
        def slot_moves(order, old, keys)
          was = slot_paths(order, old) { |n, port| (Routes.old_settings(n) || []).include?(port) ? port : nil }
          now = slot_paths(order, keys.each_with_object({}.compare_by_identity) { |(n, k), h| h[n] = k }) { |n, port| n.port_parameter(port) }
          was.filter_map { |slot, path| [Container.normal(path), now[slot]] if now[slot] && now[slot] != path }.to_h
        end

        # { [a sum's or map node's id, its number] => path } for nodes keyed
        # by +keys+, in the order #adopt_keyed takes them (the first to reach
        # a number names it); the block gives the parameter an input feeds,
        # or nil.
        def slot_paths(order, keys)
          roots = []
          order.each do |n|
            key = keys[n] or next
            next if n.is_a?(GraphNode::MapNode) || n.is_a?(GraphNode::Strip) || !n.respond_to?(:sources)
            n.sources.each do |port, x|
              a = affine_root(x) or next
              param = yield(n, port)
              roots << [a, "#{key}/#{param || port}", param ? 'amount' : 'level']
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
            terms.each do |src, n, name, _|
              w = Container.source_word(src)
              i = seen[w]
              seen[w] += 1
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

          @lock.synchronize { (@gone_keys ||= Set.new).merge(gone) }
          lost = @lock.synchronize {
            @saved.to_a.select { |name| gone.any? { |g| name.start_with?("#{@name}/#{g}/") } }.each { |name| @saved.delete(name); @saved_written&.delete(name) }
          }
          lost.each do |name|
            k = @session.knob_named(name.to_sym) or next
            not_placed!(name.to_sym, number(k.latest_value, k), k.latest_value)
            @session.forget_knobs([name.to_sym])
          end
        end

        # Lists a line of an old set for +path+ (at +shown+, its value as
        # typed) that names nothing in the sound now (#mismatches), saying so
        # once at the console.
        def not_placed!(path, shown, was = nil, why: "was for a number inside this sound that has no path of its own any more (knobs #{@name.inspect}, :all lists what turns)")
          d = Lost.new(path: path, was: was, now: nil, line: nil, reason: "the set's #{shown} #{why}: not applied")
          @lock.synchronize { (@mismatches ||= []) << d }
          Container.say(Rerun.new(name: @name, kept: [], dropped: [d]))
        end
        public :not_placed!

        # True if +path+ (relative or full) is one a set before format 38 gave
        # a node that has none now.
        def gone?(path)
          rel = Container.normal(path.to_s.delete_prefix("#{@name}/"))
          @lock.synchronize { (@gone_keys || []).any? { |g| rel.start_with?("#{g}/") } } && translate(rel) == rel
        end
        public :gone?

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
            next if leaf == k.name.to_s || leaf.include?('/')
            next if Arrangement::TrackKnobs.written_value(k).nil? && !k.cell

            note(leaf, :alias, k, n, nil, panel: true)
          end
        end

        # Adopts the keyed declared nodes (see #keys_for): first the nodes
        # that aren't map nodes, each parameter a map node drives naming
        # that chain's cells by its cable path; then map nodes no
        # parameter reached, by their own keys.
        def adopt_keyed(keys, replan:, order: nil)
          panel_readers(order) if order
          done = {}.compare_by_identity
          split = per_channel(keys)
          keys.each do |node, key|
            next if node.is_a?(GraphNode::MapNode) || node.is_a?(GraphNode::Strip)
            node.container_path = Name.join(@name, key)
            kind = node.named? ? :named : :role
            node.declared.each_value do |d|
              path = "#{key}/#{d.name}"
              d.option? ? adopt_option(node, d, path, kind) : adopt_param(node, d, path, kind, done, replan, split)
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
        end

        # An option of +node+ at +path+: a cell stepping through its choices
        # (GraphNode::Declared's `option`), unless the node can't change it
        # (no writer) or holds a value that isn't one of them.
        def adopt_option(node, d, path, kind)
          return unless d.writer && (@inner || overriding?)

          v = node.declared_value(d.name)
          return if v.nil?
          param = d.param_for(node)
          choices = param.range
          return unless choices.is_a?(Array) && choices.length > 1 && (at = choices.index(v))

          note_candidate(path)
          o = take_override(path)
          return if o.nil? && !@inner
          unless o.nil?
            base = at.to_f
            at = o.is_a?(Numeric) ? o : choices.index(o)
            raise ArgumentError, "#{@name}: with(...) sets #{Container.nested_text(path)} to #{o.inspect}, which isn't one of #{choices.map(&:inspect).join(', ')}" if at.nil? || !at.between?(0, choices.length - 1)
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

            names = node.declared.each_value.filter_map { |d| d.name if !d.option? && per_channel?(node, d.name) }
            split[node] = names unless names.empty?
          end
          split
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
          o = take_override(path)
          if o.nil? && !@inner
            # (a panel-only container: only the chains a with reaches)
            m = map_node_of(v)
            adopt_chain(m, path, kind, done, replan, split, param || d.param_for(node)) if m
            return
          end
          unless o.nil?
            if (pk = GraphNode::Declared.knob_of(v))
              # (named: ux-test of live knobs M1b, friction 10)
              leaf = pk.name.to_s.delete_prefix("#{@name}/")
              raise ArgumentError, "#{@name}: with(...) sets #{Container.nested_text(path)}, which the panel's #{leaf} holds: give it by its panel name, with(#{leaf}: #{GraphNode::Knob.number(o)})"
            end
            if v.is_a?(Numeric)
              k = cell(path, param || d.param_for(node), o.to_f, kind, base: v.to_f)
              node.attach_cell(d.name, k, k.get_sampler) unless k.nil?
              note(path, kind, k, node, d)
              return
            end
            if v.is_a?(MB::Sound::Sequence::Duration)
              k = cell(path, Container.length_param(d, v), Container.length_override(path, v, o), kind, base: v.whole_notes.to_f)
              node.attach_cell(d.name, k, k.get_sampler) unless k.nil?
              note(path, kind, k, node, d)
              return
            end
            raise ArgumentError, "#{@name}: with(...) sets #{Container.nested_text(path)}, which a signal drives in its code (#{(v.class.name || "node").split('::').last})" unless map_node_of(v)
            take_override(path, put_back: o)
          end

          if split[node]&.include?(d.name)
            note(path, :per_channel, nil, node, d)
          elsif (k = GraphNode::Declared.knob_of(v))
            note(path, :alias, k, node, d, panel: true)
          elsif (a = affine_root(v))
            adopt_affine(a, path, kind, done, replan, split, param || d.param_for(node), node: node, d: d)
          elsif (m = map_node_of(v))
            adopt_chain(m, path, kind, done, replan, split, param || d.param_for(node))
          elsif v.respond_to?(:sample)
            note(path, :signal, nil, node, d)
          elsif v.is_a?(Numeric)
            k = cell(path, param || d.param_for(node), v.to_f, kind)
            node.attach_cell(d.name, k, k.get_sampler) unless k.nil?
            note(path, kind, k, node, d)
          elsif v.is_a?(MB::Sound::Sequence::Duration)
            # (a time written as a tempo length, `env(0.002, 1.n8, 0, 0.2)`:
            # a cell holding the length in whole notes, read in seconds at
            # the current tempo; live knobs M3b item 8)
            k = cell(path, Container.length_param(d, v), v.whole_notes.to_f, kind)
            node.attach_cell(d.name, k, k.get_sampler) unless k.nil?
            note(path, kind, k, node, d)
          end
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
          names = Hash.new(0)
          while m
            done[m] = true
            src = Container.source_word(m.source)
            n = names[src]
            names[src] += 1
            cable = n == 0 ? "#{path}/#{src}" : "#{path}/#{src}[#{n}]"
            m.container_path ||= Name.join(@name, cable)
            adopt_param(m, m.declared[:amount], "#{cable}.amount", kind, done, replan, split, param: Container.amount_param(param, m))
            if (a = affine_root(m.base))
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
        # alone reads: a shared LFO keeps its range.
        def tone_cable(node, d, v)
          return nil unless v.respond_to?(:sample) && !v.is_a?(GraphNode::MapNode)
          t = GraphNode.climb_tee_tree(v)
          return nil unless t.is_a?(MB::Sound::Tone) && t.respond_to?(:range_cable!)
          return t.range_cable if t.range_cable
          tee = t.instance_variable_get(:@internal_tee)
          return nil unless v.is_a?(GraphNode::Tee::Branch) && tee && tee.branches.length == 1 && tee.branches[0].equal?(v)

          m = t.range_cable!(v) or return nil
          GraphNode::Recipe.quietly { node.instance_exec(m, &d.writer) }
          Plan.changed(node, structure: true) if defined?(Plan) && Plan.respond_to?(:changed)
          m
        end

        # The written arithmetic +v+ is (through Tees: a linear map node of
        # an operator or a plain `at(lo..hi)`, or a Strip), or nil.
        def affine_root(v)
          return nil unless v.respond_to?(:sample)
          n = GraphNode.climb_tee_tree(v)
          Container.affine?(n) ? n : nil
        end

        # True for written arithmetic the container composes (see
        # #adopt_affine).
        def self.affine?(n)
          (n.is_a?(GraphNode::MapNode) && n.arithmetic? && n.curve == :linear && n.amount.is_a?(Numeric) && !n.derived?) ||
            n.is_a?(GraphNode::Strip)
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
        def adopt_affine(root, path, kind, done, replan, split, param, node: nil, d: nil, names: nil, input: false)
          consts = []
          terms = []
          affine_walk(root, 1.0, consts, terms, done)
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
              o = take_override(path)
              kk = cell(path, param, o.nil? ? total : o.to_f, kind, base: o.nil? ? nil : total)
              attach_slot(k_slot, kk, total) unless kk.nil?
              note(path, kind, kk, k_slot[0], d || k_slot[0].declared[k_slot[1]], at: k_slot[1])
            end
          end

          names ||= Hash.new(0)
          terms.each do |src, n, nm, f|
            word = Container.source_word(src)
            i = names[word]
            names[word] += 1
            leaf = i == 0 ? word : "#{word}[#{i}]"
            cable = "#{path}/#{leaf}"
            ap = "#{cable}.#{input ? 'level' : 'amount'}"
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
            o = take_override(ap)
            ak = cell(ap, input ? Container.level_param(amt) : Container.span_param(param, amt), o.nil? ? amt : o.to_f, kind, base: o.nil? ? nil : amt)
            next if ak.nil?
            attach_slot([n, nm, f], ak, amt)
            note(ap, kind, ak, n, n.declared[nm])
          end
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
        def affine_walk(n, f, consts, terms, done, depth = 0)
          n = GraphNode.climb_tee_tree(n)
          raise ArgumentError, "#{@name}: arithmetic nested too deep to compose" if depth > 32
          done[n] = true
          case n
          when GraphNode::Strip
            consts << [n, :offset, f, true] if n.offset? && slot_number?(n, :offset)
            n.wires.each_with_index do |w, i|
              lv = slot_value(n, :"level[#{i}]")
              src = GraphNode.climb_tee_tree(w)
              if Container.affine?(src) && !src.named? && lv.is_a?(Numeric) && lv != 0
                affine_walk(src, f * lv, consts, terms, done, depth + 1)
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
            if Container.affine?(src) && !src.named? && a.is_a?(Numeric) && a != 0
              affine_walk(src, f * a, consts, terms, done, depth + 1)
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
          Container.own_paths(Container.normal(path)).none? { |p| k.name == Name.join(@name, p) }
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
        def self.level_param(level)
          m = [2.0, level.abs].max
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
          node.input_strip! if @inner && node.respond_to?(:input_strip!) && !affine_root(node.sources[:input])
          node.sources.each do |input, src|
            next if node.declared.key?(input)
            a = affine_root(src) or next
            next if done.key?(a)
            adopt_affine(a, "#{key}/#{input}", kind, done, replan, split, nil, input: true)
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
        def self.source_word(src, depth = 0)
          n = GraphNode.climb_tee_tree(src)
          # (a knob through arithmetic, `300 + bright * 2000`: a macro's
          # cable, named by the knob's leaf; live knobs M3)
          k = n.is_a?(GraphNode::Knob::Reader) ? n.knob : n
          return Name[k.name].parts.last.to_s.sub(/\[\d+\]\z/, '') if k.is_a?(GraphNode::Knob) && k.name
          call = GraphNode::Recipe.record_of(n)&.call
          w = call&.name&.to_s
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
            return source_word(first, depth + 1) if first && !first.equal?(src) && depth < 8
          end
          w || word_of(n)
        end

        # Records +path+'s entry (one node reading it: every member's are
        # gathered).
        #
        # +path+ is the node's own; what the copies of a unison share is
        # noted once, by the path of the cell they read.  +at+ is the
        # parameter of +node+ that reads the cell where it isn't +d+ (a map
        # node's base stands for the filter's cutoff it drives).
        def note(path, kind, knob, node, d, panel: false, at: d&.name)
          own = Container.normal(path)
          path = (knob&.cell&.container.equal?(self) && knob.cell.kind != :panel ? knob.name.to_s.delete_prefix("#{@name}/") : Container.group_of(own)).to_sym
          (@own_paths[node] ||= {})[at || :__panel] = own if own.include?('[')
          @lock.synchronize {
            unless (e = @entries[path])
              refs = ObjectSpace::WeakMap.new
              e = @entries[path] = Entry.new(path: path, kind: kind, knob: knob, refs: refs, declaration: d)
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
          r = k.range
          return unless k.spec.curve == :linear && k.name.to_s.start_with?("#{@name}/") && r.begin.to_f > 0

          k.respec(curve: :exp)
        end

        # A panel knob (the instrument's param, :"lead/cutoff") as a cell:
        # what its instrument wrote is its baseline.
        def panel_cell(k)
          return if k.cell
          return unless k.name.to_s.start_with?("#{@name}/")
          w = Arrangement::TrackKnobs.written_value(k)
          # (a knob deeper than the panel's top level is the panel's only
          # when the instrument made it: a kit voice's :"drums/kick/decay")
          return if w.nil? && k.name.to_s.delete_prefix("#{@name}/").include?('/')

          w = k.latest_value if w.nil?
          k.cell = GraphNode::Knob::Cell.new(container: self, path: k.name, kind: :panel, written: w, defined: w)
        end

        # Stands for the place of a choice a list no longer has.
        NO_CHOICE = -1.0

        # The cell for +path+: the Session knob :"name/path" (made at
        # +written+ with the declaration's range, widened to hold it), or
        # the existing one (another member's, or an earlier build's: its
        # value kept, the new code's number noted for #rerun!).
        #
        # The one place that decides which cell a unison's copies read
        # (+path+ the node's own, :"unison[3]/lp4/cutoff"): the one they
        # share, unless this copy has one of its own (a knob its hand or a
        # set's line turned, a `with`), or its code writes another number
        # than the first copy's.
        def cell(path, param, written, kind, base: nil)
          path = Container.normal(path)
          group = Container.group_of(path)
          return cell_at_path(path, param, written, kind, base: base) if group == path

          first = @lock.synchronize { @first_numbers.key?(group) ? @first_numbers[group] : (@first_numbers[group] = written) }
          alike = same?(first, written)
          own = Container.own_paths(path)[0..-2].find { |p| own_cell?(p) }
          # (decided once a build: every voice's copy reads the same cell)
          if own && alike
            apart = @set_apart.fetch(own) { @set_apart[own] = turned_alone?(own) }
            own = nil unless apart
          end
          shared = cell_at_path(group, param, first, kind, base: base) if alike
          own || !alike ? cell_at_path(own || path, param, written, kind, base: base) : shared
        end

        # True if the path has a cell, a set's knob line, or a `with` value
        # of its own already.
        def own_cell?(path)
          full = Name.join(@name, path)
          return true if @session.knob_named(full)&.cell&.container.equal?(self)
          @lock.synchronize { @saved.include?(full.to_s) || @overrides.key?(path.to_s) }
        end

        # True if +path+'s own cell is one a hand, a line, or a `with` set
        # apart: not one that follows its group, nor one an older build made
        # because its code wrote another number.
        def turned_alone?(path)
          k = @session.knob_named(Name.join(@name, path))
          k.nil? || k.cell.nil? || (k.joined_group.nil? && (k.edited? || !k.cables.empty? || !same?(k.cell.defined, k.cell.written)))
        end

        # (#cell for exactly +path+)
        def cell_at_path(path, param, written, kind, base: nil)
          path = Container.normal(path)
          kname = Name.join(@name, path)
          k = @session.knob_named(kname)
          if k
            c = k.cell
            saved = c.nil? && @lock.synchronize { @saved.delete?(kname.to_s) }
            sw = @lock.synchronize { @saved_written&.delete(kname.to_s) } if saved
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
              return k
            end
            return k unless c&.container.equal?(self) # (a knob of that name the user made: read it)
            c.next_written = written unless same?(c.written, written)
            c.base = base
            retype(k, param, written)
            return k
          end

          p = Container.widened(param, written).with(name: kname)
          k = @session.knob(kname, nil, param: p) or return nil
          # (the code's number exactly: a default in dB reads back rounded)
          k.start_at(written)
          k.cell = GraphNode::Knob::Cell.new(container: self, path: kname, kind: kind, written: written, defined: written, base: base)
          k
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

        # A new build's declaration +param+ for an existing cell +k+ of
        # another kind (an instrument whose decay is a tempo length where
        # the last one's was in seconds, or the other way): the knob takes
        # the new kind's range and unit, so the new number lands on it
        # (Container#reset!; live knobs M3b, every track's inner numbers
        # with item 8's length cells).
        def retype(k, param, written)
          old = k.spec.param
          return if param.nil? || old.nil? || param.type == old.type

          p = Container.widened(param, written)
          k.respec(range: p.range, curve: p.curve, unit: p.unit, default: p.default)
        rescue StandardError
          nil
        end

        # The `with` value for +path+ in this build (#override), marked
        # used, or nil.  +put_back+ unmarks it (a map node's path whose base
        # takes it).
        def take_override(path, put_back: nil)
          key = Container.normal(path).to_s
          @lock.synchronize {
            own = Container.own_paths(key).find { |p| @overrides.key?(p) }
            unless (o = own && @overrides[own])
              # (a path given as the shortest ending of a route, with(env: {
              # attack: 0.3 }) for filter/cutoff/env/attack, as turns take
              # it; the first route it ends claims it, and #end_build
              # refuses one that ends two: review 2 of K40, finding 5)
              _, o = @overrides.find { |kk, oo| key.end_with?("/#{kk}") && (oo[:route].nil? || oo[:route] == key) }
              return nil unless o
              o[:route] = key
            end
            o[:used] = put_back.nil?
            put_back.nil? ? o[:value] : nil
          }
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
      # Which sounds are containers in M1a (chosen overnight, 2026-12-19;
      # every track joins in M1b): a track the sound-design screen opened
      # (`design :lead`: the voice under your hands), and a named player
      # played at the console (live) whose graph loads no graph document
      # (`bg :wah, midi.hz.ramp.lp4(800)`; not a Synth's voices, built
      # before the player was named: design a track for those).  Song
      # scripts' players stay as they were (the golden set's songs moved
      # when they were containers).  Library instruments elsewhere keep their
      # numbers as numbers, so they play bit for bit as before: a cell is a
      # knob, and plans read knobs as float32 registers until the double
      # scalar C path (Linux's pass) reads a holding cell exactly.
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

        # The Container named +name+ (a track or player), made if new.
        def container(name)
          @containers_lock.synchronize { @containers[name.to_sym] ||= Container.new(self, name) }
        end

        # The Container named +name+, or nil.
        def container?(name)
          @containers_lock.synchronize { @containers[name.to_sym] }
        end

        # Every container ({ name => Container }).
        def containers
          @containers_lock.synchronize { @containers.dup }
        end

        # Takes the container named +name+ out (a refused track's check made
        # it; Arrangement#track), unless `design` opened it.
        def forget_container(name)
          @containers_lock.synchronize { @containers.delete(name.to_sym) unless @container_tracks.include?(name.to_sym) }
        end

        # Takes the container named +name+ out, designed or not (#untrack:
        # the track's knobs go with it), in the running command, so undo
        # puts the same Container back (its overrides and cables with it)
        # and redo takes it out again.  Returns the Container, or nil.
        def drop_container(name)
          name = name.to_sym
          was = @containers_lock.synchronize {
            c = @containers.delete(name) or next nil
            [c, @container_tracks.delete?(name) ? true : false]
          }
          note_undo_extra(ContainerDrop.new(self, name), was, nil) if was
          was&.first
        end

        # The undo participant of #drop_container: puts a container back
        # ([Container, designed?]) or takes it out (nil).
        class ContainerDrop
          def initialize(session, name)
            @session = session
            @name = name
          end

          def restore_undo_state(state)
            @session.send(:restore_container, @name, state)
          end
        end

        # (ContainerDrop's step)
        def restore_container(name, state)
          @containers_lock.synchronize {
            if state
              @containers[name] = state[0]
              @container_tracks << name if state[1]
            else
              @containers.delete(name)
              @container_tracks.delete(name)
            end
          }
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
