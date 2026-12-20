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
            turns.each { |k, v| session.turn(k.name, v, start_time: time) }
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
          @lock = Mutex.new
          # (weak: a container never keeps a build alive; research-knobs-s1
          # found every build's synth kept, 430 KB a lane each)
          @lane_keys = ObjectSpace::WeakKeyMap.new
          @adopted = ObjectSpace::WeakKeyMap.new # (synths whose lanes were adopted as they built)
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
        def saved!(names)
          @lock.synchronize { names.each { |n| @saved << n.to_s } }
          self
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
          @lock.synchronize {
            @seen = []
            @overrides = {}
            @candidates = []
          }
        end

        # Notes +path+ as one a `with` could name (for its errors).
        def note_candidate(path)
          @lock.synchronize { (@candidates ||= []) << Container.normal(path).to_s if @overrides.any? && !@candidates&.include?(Container.normal(path).to_s) }
        end

        # The paths the build just finished read (the latest definition's,
        # for #rerun!).  Raises ArgumentError for a `with` path no node of
        # the build has (Library::Variants: entries' paths resolve).
        def end_build
          panel_scan
          missed = nil
          @lock.synchronize {
            @last_seen = @seen if @seen
            @seen = nil
            missed = @overrides.reject { |_, o| o[:used] }
            @overrides = {}
          }
          return if missed.empty?

          have = @lock.synchronize { @candidates.dup }
          have = entries.keys if have.empty?
          p = missed.keys.first
          raise ArgumentError, "#{@name}: with(...) names #{Container.nested_text(p)}, which #{@name}'s sound doesn't have" \
                               "#{GraphIO.suggest(p.to_s, have.map(&:to_s))} (a node named in its code takes a Hash: filter: { drive: 6.db })"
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
          @lock.synchronize { @entries[rel] }
        end

        # +path+ relative to the container (:"filter/drive"), with `[0]`
        # dropped (the first of a kind is its word alone).
        def relative(path)
          s = path.to_s
          s = s.delete_prefix("#{@name}/")
          Container.normal(s).to_sym
        end

        # A path with `[0]` segments dropped (:"lp4[0]/x" is :"lp4/x").
        def self.normal(path)
          path.to_s.gsub('[0]', '')
        end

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
          adopt_nodes(order.reject { |n| inside.key?(n) }, nil, replan: true)
          self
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
          adopt_keyed(keys, replan: replan, order: order)
        end

        # The nodes of +roots+' graphs in build order (inputs before the
        # nodes reading them), Tees passed through.
        def self.walk(roots)
          seen = {}.compare_by_identity
          roots.each { |r| r.graph(include_tees: true).reverse_each { |n| seen[n] = true } }
          seen.keys
        end

        # [[node, key], ...] for the declared nodes of +order+ (see #key_of).
        # The channel copies of one call (a bundle's `.lp4(800)`, run once
        # per channel: a ChannelGroup) share their first copy's key, as a
        # Synth's lanes do, so one turn reaches every channel (train 123:
        # :dnb_reese's stereo lp4 made `lp4` and `lp4[1]`, each turning one
        # side); a parameter the code gave per-channel numbers stays as
        # written (see #per_channel?).
        def keys_for(order)
          counts = Hash.new(0)
          keyed = {}.compare_by_identity
          order.filter_map { |n|
            next unless n.is_a?(GraphNode::Declared)
            next if n.container_path && !n.container_path.to_s.start_with?("#{@name}/") # (another container's)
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

        # A node's key in its container: the name the code gave it
        # (.named('filter')), else its DSL word with its place among calls
        # of that word in its scope (`lp4`, then `lp4[1]`: counted from 0,
        # the maintainer's answer, 2026-12-19), else its class's word
        # counted in build order.
        def key_of(node, counts = Hash.new(0))
          return node.instance_variable_get(:@graph_node_name).to_s if node.named?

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
          else node.class.name.split('::').last.gsub(/([a-z])([A-Z])/, '\1_\2').downcase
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
              if k.edited? || c.defined != c.written
                dropped << Dropped.new(path: Name.join(@name, e.path), was: k.latest_value, now: nil,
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
              turns << [k, c.written] unless same?(k.latest_value, c.written)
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
        # cell's definition becomes what the new build wrote, edits and all
        # (its knobs start at its values: TrackKnobs), nothing said.
        # Returns { knob => value } for the inner cells (not the panel's,
        # TrackKnobs' own) whose values move to the new build's numbers,
        # which land with the new instrument (live knobs M3b: they are
        # shared by path with the build playing until then).
        def reset!
          moves = {}.compare_by_identity
          entries.each_value do |e|
            k = e.knob
            c = k&.cell
            next unless c&.container.equal?(self)
            c.written = c.next_written unless c.next_written.nil?
            c.defined = c.written
            c.next_written = nil
            next unless c.literal? && c.written.is_a?(Numeric)
            fit!(k, c.written)
            moves[k] = c.written unless same?(k.latest_value, c.written)
          end
          comparing.clear
          moves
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

        def adopt_nodes(order, _lane, replan:)
          adopt_keyed(keys_for(order), replan: replan, order: order)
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
            next if node.is_a?(GraphNode::MapNode)
            node.container_path = Name.join(@name, key)
            named = node.named?
            node.declared.each_value do |d|
              next if d.option?
              adopt_param(node, d, "#{key}/#{d.name}", named ? :named : :role, done, replan, split)
            end
            adopt_strip(node, key, named ? :named : :role, done, replan, split)
          end
          keys.each do |node, key|
            next unless node.is_a?(GraphNode::MapNode) && !done.key?(node)
            # (written arithmetic driving no parameter keeps its numbers:
            # an output level, an AM depth; live knobs M3)
            next if node.arithmetic?
            node.container_path = Name.join(@name, key)
            adopt_map(node, key, node.named? ? :named : :role, done, replan, split)
          end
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
            raise ArgumentError, "#{@name}: with(...) sets #{Container.nested_text(path)}, which a signal drives in its code (#{v.class.name.split('::').last})" unless map_node_of(v)
            take_override(path, put_back: o)
          end

          if split[node]&.include?(d.name)
            note(path, :per_channel, nil, node, d)
          elsif (k = GraphNode::Declared.knob_of(v))
            note(path, :alias, k, node, d, panel: true)
          elsif (m = map_node_of(v))
            adopt_chain(m, path, kind, done, replan, split, param || d.param_for(node))
          elsif v.respond_to?(:sample)
            note(path, :signal, nil, node, d)
          elsif v.is_a?(Numeric)
            k = cell(path, param || d.param_for(node), v.to_f, kind)
            node.attach_cell(d.name, k, k.get_sampler) unless k.nil?
            note(path, kind, k, node, d)
          end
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
            adopt_param(m, m.declared[:amount], "#{cable}.amount", kind, done, replan, split)
            inner = map_node_of(m.base)
            break adopt_param(m, m.declared[:base], path, kind, done, replan, split, param: param) unless inner
            m = inner
          end
        end

        # The levels on +node+'s audio inputs (live knobs M3, plan.md section
        # 1: "into an audio input, a cable is a level on that input's mixer
        # strip"): each wire of a sum into an input that isn't a declared
        # parameter, written as an operator with a number (`saw * 0.6 +
        # square * 0.4` into lp4), is a cell at <key>/<input>/<wire>.level,
        # the wire's map node's amount (:"lead/lp4/input/saw.level").
        def adopt_strip(node, key, kind, done, replan, split)
          node.sources.each do |input, src|
            next if node.declared.key?(input)
            words = Hash.new(0)
            strip_wires(src).each do |w|
              next if done.key?(w)
              word = Container.source_word(w.source)
              n = words[word]
              words[word] += 1
              done[w] = true
              path = "#{key}/#{input}/#{n == 0 ? word : "#{word}[#{n}]"}.level"
              w.container_path ||= Name.join(@name, path.delete_suffix('.level'))
              adopt_param(w, w.declared[:amount], path, kind, done, replan, split)
            end
          end
        end

        # The wires of a sum into an audio input (+src+, through Tees and
        # sums with gains of 1) that are levels: map nodes of an operator
        # with a number (base 0, a number amount).
        def strip_wires(src, depth = 0)
          n = GraphNode.climb_tee_tree(src)
          return [n] if n.is_a?(GraphNode::MapNode) && n.arithmetic? && n.spelling == :ops && n.base.is_a?(Numeric) && n.base == 0 && n.amount.is_a?(Numeric)
          return [] unless n.is_a?(GraphNode::Mixer) && depth < 16

          gains = n.instance_variable_get(:@gains)
          samps = n.instance_variable_get(:@orig_to_samp)
          n.summands.flat_map { |m| gains[samps[m]] == 1 ? strip_wires(m, depth + 1) : [] }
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
        def self.source_word(src)
          n = GraphNode.climb_tee_tree(src)
          # (a knob through arithmetic, `300 + bright * 2000`: a macro's
          # cable, named by the knob's leaf; live knobs M3)
          k = n.is_a?(GraphNode::Knob::Reader) ? n.knob : n
          return Name[k.name].parts.last.to_s.sub(/\[\d+\]\z/, '') if k.is_a?(GraphNode::Knob) && k.name
          call = GraphNode::Recipe.record_of(n)&.call
          w = call&.name&.to_s
          w = 'lfo' if w.nil? && n.is_a?(MB::Sound::Tone) && n.respond_to?(:lfo?) && n.lfo?
          w || word_of(n)
        end

        # Records +path+'s entry (one node reading it: every member's are
        # gathered).
        def note(path, kind, knob, node, d, panel: false)
          path = Container.normal(path).to_sym
          @lock.synchronize {
            unless (e = @entries[path])
              refs = ObjectSpace::WeakMap.new
              e = @entries[path] = Entry.new(path: path, kind: kind, knob: knob, refs: refs, declaration: d)
            end
            e.knob = knob
            e.kind = kind
            e.note_node(node, d&.name)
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

        # The cell for +path+: the Session knob :"name/path" (made at
        # +written+ with the declaration's range, widened to hold it), or
        # the existing one (another member's, or an earlier build's: its
        # value kept, the new code's number noted for #rerun!).
        def cell(path, param, written, kind, base: nil)
          path = Container.normal(path)
          kname = Name.join(@name, path)
          k = @session.knob_named(kname)
          if k
            c = k.cell
            saved = c.nil? && @lock.synchronize { @saved.delete?(kname.to_s) }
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
            return k
          end

          p = Container.widened(param, written).with(name: kname)
          k = @session.knob(kname, nil, param: p) or return nil
          k.cell = GraphNode::Knob::Cell.new(container: self, path: kname, kind: kind, written: written, defined: written, base: base)
          k
        end

        # The `with` value for +path+ in this build (#override), marked
        # used, or nil.  +put_back+ unmarks it (a map node's path whose base
        # takes it).
        def take_override(path, put_back: nil)
          key = Container.normal(path).to_s
          @lock.synchronize {
            o = @overrides[key] or return nil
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
          r = param.magnitude_range
          return param.with(default: param.typed(value)) if r.nil? || r.cover?(value)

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
