module MB
  module Sound
    module GraphNode
      class Knob
        # A reader of a member cable's amount knob for one lane (live knobs
        # M4; see MemberCable): the lane's map node reads the amount through
        # it, so the cable can fade off and on by itself, keeping the
        # amount.  It holds for plans as its knob does (Knob#add_state_mirror
        # copies the knob's plan state each span), so a cable that is on
        # and settled reads exactly what a reader of the amount reads (a
        # written cable's), in C; off and settled it holds 0.
        class AmountReader < Reader
          def initialize(knob, on: true, fade_in: false)
            super(knob)
            @st = Numo::DFloat[0, 0]
            @gate = Gate.new(open: on && !fade_in)
            @gate.turn(on)
            knob.add_state_mirror(self)
          end

          # One consumer (the lane's map node): no Tee.
          def get_sampler = self

          def plan_param_state = @st

          # True unless switched off (see #on=; it may still be fading).
          def on? = @gate.open?

          # True while it fades (from or to off).
          def fading? = @gate.moving?

          # True once it passes nothing (see Gate).
          def shut? = @gate.shut?

          # Switches the cable on or off, fading.
          def on=(v)
            @gate.turn(!!v)
            @st[0] = 0 if fading?
          end

          # Ends a fade at once: nothing reads this while its voice sleeps,
          # so there is no sound to fade, and the fade would be heard on the
          # note that wakes it instead.
          def settle!
            return unless fading?

            @gate.turn(on?, glide: false)
            mirror(@knob.plan_param_state)
          end

          # Copies the amount knob's plan state (Knob#begin_span, #end_span):
          # read in C as the knob is while on, 0 while off, in Ruby while
          # it fades.
          def mirror(state)
            if fading?
              @st[0] = 0
            elsif on?
              @st[1] = state[1]
              @st[0] = state[0]
            else
              @st[1] = 0.0
              @st[0] = 1
            end
          end

          # Stops copying the knob's state (the cable left the graph).
          def release!
            @knob.remove_state_mirror(self)
          end

          def plan_param(count)
            faded(super, count)
          end

          def sample(count)
            v = super
            return v if v.nil?

            out = faded(v, count)
            return out if out.is_a?(Numo::NArray)

            (@zeros = Numo::SFloat.zeros(count).freeze) if @zeros.nil? || @zeros.length != count
            @zeros
          end

          private

          def faded(v, count)
            unless fading?
              return v if on?

              @held = 0.0
              return 0.0
            end
            ramp = @gate.glide(count, sample_rate)
            mirror(@knob.plan_param_state)
            @held = nil
            v.is_a?(Numo::NArray) ? ramp * v : ramp * v.to_f
          end
        end

        # A live cable from a source inside the voice to a parameter its
        # lanes read (live knobs M4; plan.md §1, "a source inside the group
        # cables member to member, one map node per lane"):
        #
        #     wire :"lead/lp4/cutoff", :velocity, 2.oct
        #
        # Each lane gets its own map node (GraphNode::MapNode, the node a
        # cable written in code is: `v.velocity.around(cutoff, 2.oct)`),
        # reading that lane's source, the knob as its base, and the cable's
        # amount knob (:"lead/lp4/cutoff/velocity.amount") through an
        # AmountReader, in place of the knob's reader.  So a live cable plays
        # what the written one plays, bit for bit, once its fade-in
        # (Gate) is over.
        #
        # Landing never waits for a re-plan: the reader the lane's current
        # plan reads follows the new map node (Reader#follow!), so the plan
        # keeps running, fused, with the cable in it, while the plan worker
        # fuses the map node off the render thread (Plan.changed with
        # +structure: :follow+); once no plan reads the old reader the knob
        # holds for plans again (#fused?).
        #
        # Cables on one knob nest, each lane's map nodes in the order of the
        # knob's cables, the first outermost, the last on the knob: a chain
        # from the lane's own parameter (Lane#root).  A cable finds its
        # place in the chain as it lands, and one taken out leaves what is
        # inside it where it was (#place, #detach!), so cables come and go
        # in any order (two-cables-1: unwiring the first of two silenced
        # the second).
        #
        # It lives in the knob's cables (Knob#cables) beside the broadcast
        # ones (Cable), so COMPARE switches it off, REVERT removes it, and
        # `update!` keeps it, as for those; it never moves the knob's own
        # value (#active? is false there).
        class MemberCable
          # One lane's wiring: the +node+ reading the knob as parameter
          # +pname+, the reader it read (+old+), the +map+ node put in its
          # place, and its +amount+ reader.
          # +synth+ is the lane's Synth (nil if not known) and +rendered+ its
          # Synth#rendered_frames when the cable landed (see #fused?).
          # +plan+ is the map node's own transient plan (see #prepare!), or
          # nil.
          # +kept+ lists the Tee branches the writer dropped that the old
          # plan may still read (Tee.keeping_destroyed), destroyed once it
          # doesn't (Retiring).
          # +root+ is the voice's own [node, parameter name] the cables'
          # chain starts from; +node+ and +pname+ are the place in the chain
          # where +map+ went (the cable's before it, once there is one).
          # +followers+ are the source's Notes nodes (see #commit_lane), and
          # +pressures+ two of them (#pressures).
          Lane = Struct.new(:node, :pname, :old, :map, :amount, :stream, :rate, :synth, :rendered, :plan, :kept, :followers, :pressures, :root) do
            # The number of its voice (0 after the voices: SharedPlace).
            # (a voice's lane says which one it is: others may join or leave)
            def index = stream.respond_to?(:index) ? stream : 0
          end

          # Sources a member cable takes by name, each a method of a lane's
          # Notes and its arguments: per-note ones (velocity, key tracking in
          # octaves from C4, poly or channel aftertouch, and whether the key is
          # down, which moves as smoothly as a controller), then the
          # controllers of the track's own notes, which every voice hears
          # alike (his note of 2026-12-22: "I would like it as an alias, along
          # with other non-key-specific events"), 0..1, the bend -1..1.
          SOURCES = {
            velocity: [:velocity], keytrack: [:keytrack], key: [:keytrack], aftertouch: [:aftertouch], pressure: [:aftertouch], gate: [:newest, :gate],
            modwheel: [:cc, 1], mod: [:cc, 1], breath: [:cc, 2], foot: [:cc, 4], expression: [:cc, 11], sustain: [:cc, 64], bend: [:bend],
          }.freeze

          # The Notes call for source +word+ (a SOURCES key, or :cc74 for any
          # controller), or nil.
          def self.source(word)
            SOURCES[word] || (n = word.to_s[/\Acc(\d{1,3})\z/, 1]&.to_i and n < 128 ? [:cc, n] : nil)
          end

          # Calls the block with [node, place, value] for each place of +nodes+
          # (those of a voice, or of the graph after the voices) that a cable
          # can enter by: a declared parameter (its name), or an input of
          # arithmetic that reads a knob (its number: WiredInputs).  None for a
          # cable's own node, nor for arithmetic a parameter does itself on the
          # knob it was given (an envelope time's GM scaling): the cable enters
          # by the parameter.  A cable that is in an input already isn't seen
          # here (its Lane#root says where).
          def self.places(nodes)
            own = nil
            nodes.each do |node|
              next if node.is_a?(MapNode) && node.live_cable

              if node.is_a?(Declared)
                node.declared.each { |pname, d| yield node, pname, node.declared_value(pname) unless d.option? || !d.writer }
              end
              next unless node.is_a?(WiredInputs)

              node.wired_inputs.each_with_index do |v, i|
                next unless GraphNode.climb_tee_tree(v).is_a?(Reader)

                own ||= own_nodes(nodes)
                yield node, i, v unless own.key?(node)
              end
            end
          end

          # The nodes that parameters of +nodes+ given a knob read it through
          # ({ node => true }): what is between the knob and the node, by the
          # port of the parameter's name, or by any where none has it (an
          # envelope stage's `segment[3]/time` is port t4).
          def self.own_nodes(nodes)
            found = {}.compare_by_identity
            nodes.each do |node|
              next unless node.is_a?(Declared)

              ports = nil
              node.declared.each do |pname, d|
                next if d.option? || !d.writer

                v = GraphNode.climb_tee_tree(node.declared_value(pname))
                next unless v.is_a?(Reader) || v.is_a?(Knob)

                ports ||= node.sources
                from = ports.key?(pname) ? [ports[pname]] : ports.values
                # (read as it is: nothing between)
                next if from.any? { |n| n.respond_to?(:sample) && GraphNode.climb_tee_tree(n).equal?(v) }

                seen = {}.compare_by_identity
                from.each { |n| between(n, v, seen, found) }
              end
            end
            found
          end

          # Adds to +found+ the nodes from +node+ down to +knob+ (a Knob, or the
          # one Reader of it); true if +node+ reads it.
          def self.between(node, knob, seen, found)
            return node.equal?(knob) || (knob.is_a?(Knob) && node.knob.equal?(knob)) if node.is_a?(Reader)
            return node.equal?(knob) if node.is_a?(Knob)
            return false if node.is_a?(MapNode) || !node.respond_to?(:sources)
            return seen[node] if seen.key?(node)

            seen[node] = false # (a loop)
            reads = node.sources.each_value.map { |s| between(s, knob, seen, found) }.any?
            found[node] = true if reads
            seen[node] = reads
          end

          # The readers of knob +knob+ below +node+ (other cables' map nodes
          # aren't searched).
          def self.readers_below(node, knob)
            found = []
            seen = {}.compare_by_identity
            todo = node.respond_to?(:sources) ? node.sources.values : []
            until todo.empty?
              n = todo.pop
              next if seen.key?(n)

              seen[n] = true
              if n.is_a?(Reader)
                found << n if n.knob.equal?(knob)
                next
              end
              next if n.is_a?(MapNode) || n.is_a?(Knob) || !n.respond_to?(:sources)

              todo.concat(n.sources.values)
            end
            found
          end

          include Printed
          include TakenOut

          attr_reader :name, :word, :amount, :curve, :knob
          attr_accessor :defined, :wired

          # +knob+ the parameter's knob (a cell), +name+ the cable's word
          # under it (:velocity, or :"velocity[1]"), +word+ the source's
          # (see .source), +amount+ its amount knob, +curve+ :linear,
          # :pitch, or :db, +lanes+ a callable returning [node, place (.places),
          # the lane's note stream, its sample rate, its Synth or the
          # SharedPlace after the voices] for each lane's node
          # (+builds+: a callable returning the ids of the builds there are)
          # to wire (see #attach!).
          def initialize(knob:, name:, word:, amount:, curve:, lanes:, builds: nil)
            @knob = knob
            @name = name.to_sym
            @word = word.to_sym
            @amount = amount
            @curve = curve
            @lanes_of = lanes
            @builds_of = builds
            @builds = nil # (those looked in: #new_builds?)
            @lanes = nil
            @prepared = nil # (built lanes that wait to land: #prepare!)
            @lock = Mutex.new # (@prepared: a build may add to it)
            @on = true
            @muted = false
            @leaves = false # (TakenOut)
            @defined = false
            @prev_frame = nil
          end

          def member? = true

          # Never moves the knob's own value (see the class description).
          def active? = false

          def on? = @on

          # True while `mute` holds it off (Session#cable_on), as a
          # broadcast cable's.
          def muted? = @muted

          # Mutes it (off, its amount kept) or unmutes it.
          def muted=(v)
            @muted = !!v
            self.on = !@muted
          end

          # The amount in its units ("2.0 oct"), as a broadcast cable's.
          def amount_text
            n = Knob.number(amount_value)
            case @curve
            when :pitch then "#{n} oct"
            when :db then "#{n} dB"
            else n.to_s
            end
          end

          # Switches it off (fading to the knob's value, its
          # amount kept) or on.
          def on=(v)
            @on = !!v && !@leaves
            still = @lanes && unheard?
            @lanes&.each do |l|
              l.amount.on = @on
              l.amount.settle! if still || asleep?(l)
            end
          end

          def amount_value
            @amount.is_a?(Knob) ? @amount.latest_value : @amount
          end

          # The source as code (`ruby :lead` prints `wire ..., :velocity, ...`).
          def source_ruby = @word.inspect

          def attached? = !@lanes.nil?

          # True while its lanes are built and wait to land.
          def prepared? = !@prepared.nil?

          # Where it moves the knob: each voice it is wired in, by the source
          # there (Cable::Place).
          def places = lanes.map { |l| Cable::Place.new(synth: l.synth, lane: l.stream.index, source: l.map.source_node) }

          # True once nothing of it is heard in any voice.
          def gone?(frames) = frames >= Leaving::LONGEST * @knob.sample_rate || lanes.all? { |l| l.amount.shut? || asleep?(l) }

          # True while it fades on or off in a voice that plays.
          def fading? = lanes.any? { |l| l.amount.fading? }

          # The lanes wired (see Lane).
          def lanes = @lanes || []

          # Wires a map node into every lane (+fade_in+: from silence over
          # the first span).  Call with the Session's render lock held.
          # Builds the lanes' map nodes and readers without touching the
          # graph (off the render thread, before the change lands: see
          # #attach!).  Returns the number of lanes.
          #
          # With +locked+ (a method running a block under the Session's
          # render lock, Session#with_render_lock), each lane's map node gets
          # a plan of its own (transient: Plan::Installation#transient),
          # built one lane at a time under the lock, so the reader it
          # replaces follows it in C until the lane's rebuild fuses it into
          # the lane's plan and drops this one (knobs-m4-fuse: a Ruby
          # follow cost +37% a block at 16 and 32 voices and made 30
          # objects a lane a block, a minor GC every ~100 blocks; this one
          # +17-30% and about none).
          #
          # With +again+ (a canceled change issued again), the landing adds
          # the lanes missing here: the voices there are now may be out of
          # the set, or a build that doesn't play, and others come back with
          # an undo before the bar.  (Those built from now on come through
          # #prepare_more, also while the cable lands.)
          def prepare!(fade_in: true, locked: nil, again: false)
            @builds = @builds_of&.call
            list = prepare_all(fade_in)
            plan_lanes(list, locked) if locked
            was = @lock.synchronize {
              was = @prepared
              @prepared = list
              @again = again
              was
            }
            was&.each { |l| l.amount.release! } # (two undos that wait bring it back)
            @knob.cable_waiting(self)
            list.length
          end

          # Lets go of the lanes prepared for a landing that won't come: the
          # change was canceled.  (Until then every voice built went on
          # getting lanes for it, and each lane's amount cost time in every
          # block.)
          def cancel!
            list = @lock.synchronize {
              was = @prepared
              @prepared = nil
              was
            }
            list&.each { |l| l.amount.release! }
            @knob.cable_done(self)
            self
          end

          # Prepares one more lane while the cable waits to land (a voice
          # built meanwhile: a track's code run again before the bar), and
          # returns it; nil if the cable has landed or the node doesn't
          # read the knob.
          def prepare_more(node, pname, stream, rate, synth)
            return nil unless @prepared

            l = prepare_lane(node, pname, stream, rate, notes_for(stream, rate), false, synth) or return nil
            added = @lock.synchronize {
              next unless @prepared

              @builds |= [synth.__id__] if @builds
              @prepared << l
            }
            return l if added

            l.amount.release! # (landed or canceled meanwhile)
            nil
          end

          # Puts the lanes' map nodes in their places: after the cables on
          # the knob now, before those of +inside+ (cables listed after this
          # one: an undo puts one back among others).
          def attach!(fade_in: true, inside: [])
            return self if @lanes

            list = @lock.synchronize {
              was = @prepared
              @prepared = nil
              @lanes = []
              was
            }
            list = @again && list && new_builds? ? list + prepare_all(fade_in, except: list) : list || prepare_all(fade_in)
            @knob.cable_done(self)
            list.each { |l| l.amount.settle! } if unheard?
            list.each do |l|
              commit_lane(l, inside: inside)
            rescue StandardError
              # (nothing of it stays in the voices, nor of the lanes to come)
              list.each { |x| x.amount.release! }
              l.synth&.unfollow_lane(l.index, l.followers)
              detach!
              raise
            end
            # (the lanes whose old reader follows the map node: #fused?)
            @watched = @lanes.select { |l| l.old.is_a?(Reader) }
            @prev_frame = nil
            @knob.follows_begin(self) unless @watched.empty?
            self
          end

          # Attached with no lanes yet: a cable of a sound whose voices aren't
          # built (Session::Container#knob_made), each wired as it is
          # (#add_lane).
          def attach_unbuilt!
            @lanes ||= []
            @watched ||= []
            self
          end

          # Wires one more lane (a voice built after the cable: a re-run,
          # the same instrument with other settings), before its plans
          # install, so nothing follows.
          def add_lane(node, pname, stream, rate, synth = nil)
            return unless @lanes

            l = prepare_lane(node, pname, stream, rate, notes_for(stream, rate), false, synth) or return
            commit_lane(l, follow: false)
            l
          end

          # Lets go of the lanes the block is false for (a build nothing plays
          # any more, or never will: Session::SoundEdits#prune_cable_voices):
          # their graph is left as it is.  Call with the render lock held.
          def keep_lanes
            # (those prepared for a landing to come: #prepare_more)
            left = @lock.synchronize {
              keep, gone = (@prepared || []).partition { |l| yield l }
              unless gone.empty?
                @prepared = keep
                # (undo may bring those voices back before it lands: it looks again)
                @again = true
                @builds = nil
              end
              gone
            }
            left.each { |l| l.amount.release! }
            return unless @lanes
            gone = @lanes.reject { |l| yield l }
            return if gone.empty?

            gone.each { |l| l.amount.release! }
            ids = gone.to_h { |l| [l.__id__, true] }
            @lanes = @lanes.reject { |l| ids.key?(l.__id__) }
            @watched = @watched&.reject { |l| ids.key?(l.__id__) }
          end

          # Takes the map nodes out, once they are silent (#leave!): each lane
          # reads the knob again, or the next
          # cable's map node inside this one's.  Call with the render lock
          # held.
          #
          # What the writer replaces or drops (an envelope time's GM scaling
          # node around the map node, and its branch of the controller's
          # Tee) stays until no plan reads it (Retiring), so an envelope
          # time unwires without rebuilding every lane on the render thread
          # (knobs fixes 3: 51 ms at 8 voices before).
          def detach!
            list = @lanes or return self

            @lanes = nil
            @on = !@muted # (#leave! had it off; an undo's lanes are made with it on)
            retiring = []
            list.each do |l|
              l.amount.on = false
              l.amount.settle! if asleep?(l)
              l.amount.release!
              l.synth&.unfollow_lane(l.index, l.followers)
              at = chain(l) { |v| v.equal?(l.map) } or next

              l.node, l.pname = at
              inner = l.map.base
              inner = @knob.get_sampler unless cable_map?(inner)
              kept = Tee.keeping_destroyed { Plan.changes_as(:follow, l.node) { rewire(l, at, inner) } }
              hand_over(l, kept)
              retiring << [l, kept] unless kept.empty?
            end
            retire(retiring)
            self
          end

          # The Tee branches lanes' writers dropped (see #commit_lane,
          # #detach!: an envelope time's old GM scaling node and its branch
          # of the controller's Tee), destroyed once no plan can read them:
          # the lane's installation rebuilt after the change (a program
          # built before may read the old node itself, as a direct source,
          # or wake with a sleeping lane and read it), and no installed
          # region reads one as an input.  Polled by the knob each span as
          # a following cable's #fused? is (Knob#follows_begin); a lane
          # whose rebuild hasn't started (it sleeps) starts it
          # (Plan.start_rebuild), as in #fused?.
          class Retiring
            # +list+: [lane, branches] pairs.
            def initialize(list, knob)
              @list = list
              @knob = knob
            end

            def fused?(_frame = nil)
              @list.reject! do |l, kept|
                inst = Plan.holding_region(l.node)&.installation
                if inst && (inst.stale_here? || inst.job)
                  Plan.start_rebuild(inst, @knob.session&.plan_deferral_now, later: true)
                  next false
                end
                next false if kept.any? { |b| Plan.reading_installation(b) }

                Plan.changes_as(:branch) { kept.each(&:destroy) }
                true
              end
              @list.empty?
            end
          end

          # True once no plan reads the readers the lanes read before the
          # cable landed (they follow the map nodes until then).  A lane is
          # done when no installed region holds its old reader (a rebuild
          # without it landed: Plan.holding_region), or when it wasn't read
          # in the span before +frame+ and its Synth hasn't rendered since
          # the cable landed (a build no Session plays now).  Polled by the
          # knob each span (Knob#follows_begin).
          #
          # A sleeping lane (an idle voice Synth#skip_lane skips) reads
          # nothing, yet its plan still holds the old reader and reads it
          # when a note wakes the lane: before (knobs-fx2-exact) an unread
          # reader counted as fused, so a cable wired while the init voice's
          # lanes slept stopped following before any rebuild landed, and
          # under Plan.rebuilds :background its first notes played without
          # it (max 0.32 off; voices whose lanes run in lane groups never
          # sleep, which is why M4's chords stayed exact).  A lane still
          # held but unread starts the rebuild it waits for here
          # (Plan.start_rebuild), on the Session's plan worker where it has
          # one, so a sleeping lane fuses without waiting for a note and a
          # build that isn't playing is rebuilt before it plays again
          # without holding the knob back meanwhile.
          def fused?(frame)
            prev = @prev_frame
            @prev_frame = frame
            return false if prev.nil?

            list = @watched || []
            waiting = false
            kicked = nil
            list.each do |l|
              region = Plan.holding_region(l.old)
              read = (c = l.old.last_clock) && c >= prev
              if read
                waiting = true
                next
              end
              next unless region

              # (its Synth rendered since the cable landed: the lane sleeps
              # and its plan reads the old reader when it wakes)
              r = l.synth&.rendered_frames
              playing = r && r != l.rendered
              waiting = true if playing
              inst = region.installation
              next if kicked&.key?(inst)

              (kicked ||= {}.compare_by_identity)[inst] = true
              # (a build no Session plays waits behind those that play)
              Plan.start_rebuild(inst, @knob.session&.plan_deferral_now, later: !playing)
            end
            return false if waiting

            list.each { |l| l.old.unfollow! if l.old.follow.equal?(l.map) }
            retire(list.filter_map { |l| (kept = l.kept) && (l.kept = nil; [l, kept]) })
            @watched = nil
            true
          end

          def to_s
            "#{@name} #{amount_text}#{@muted ? ' (muted)' : (@on ? '' : ' (off)')}"
          end

          private

          # (each lane's map node planned on its own, the knobs it reads left
          # to where they play; see #prepare!)
          def plan_lanes(list, locked)
            leaves = [@knob, @amount].select { |k| k.is_a?(Knob) }
            list.each do |l|
              # (a build no Session plays now reads nothing until it plays,
              # and the worker rebuilds it before then: Synth#rendered_lately?)
              next if l.synth && !l.synth.rendered_lately?

              locked.call { l.plan = Plan.install(l.map, lanes: false, leaves: leaves, transient: true) }
            end
          end

          # (the branches lanes' writers dropped, [lane, branches] pairs:
          # destroyed once no plan can read them; see Retiring)
          def retire(pairs)
            @knob.follows_begin(Retiring.new(pairs, @knob)) unless pairs.empty?
          end

          # (the one reader of the knob below +node+, which a parameter that
          # keeps the knob itself reads through nodes of its own, e.g. an
          # envelope time's GM scaling; nil unless there is exactly one;
          # other cables' map nodes aren't searched)
          def inner_reader(node)
            found = MemberCable.readers_below(node, @knob)
            found[0] if found.length == 1
          end

          # (true while nothing reads lane +l+'s node: its voice, or the
          # layer of it that the node is in, sleeps)
          def asleep?(l) = !!l.synth&.asleep?(l.index, l.root[0])

          # (its sound is stopped, or has yet to start: nothing fades)
          def unheard? = !@knob.session.nil? && !@knob.session.knob_heard?(@knob)

          # Has lane +l+'s Synth keep the branches of controllers that its
          # node read (+kept+) and those it reads instead in step until a
          # plan is rebuilt (Synth#follow_handover).
          def hand_over(l, kept)
            old = kept.select { |b| GraphNode.climb_tee_tree(b).is_a?(MB::Sound::Notes::Node) }
            return if l.synth.nil? || old.empty?

            l.synth.follow_handover(l.index, l.root[0], old, branches_of(l.root[0], old.map(&:owner_tee)))
          end

          # The branches of +tees+ that +node+ reads through what scales
          # its parameters (NoteEnvelope#gm_time).
          def branches_of(node, tees)
            found = []
            list = node.sources.values
            4.times do
              list = list.flat_map { |n|
                found << n if n.is_a?(Tee::Branch) && tees.any? { |t| t.equal?(n.owner_tee) }
                n.is_a?(Tee::Branch) ? [n.owner_tee] : (n.respond_to?(:sources) && !n.is_a?(MB::Sound::Notes::Node) ? n.sources.values : [])
              }
            end
            found
          end

          # (every lane's new nodes, one fresh Notes per lane; not those of
          # the lanes in +except+)
          def prepare_all(fade_in, except: [])
            have = except.to_h { |l| [[l.root[0].__id__, l.root[1]], true] }
            notes = {}.compare_by_identity
            @lanes_of.call.filter_map { |node, pname, stream, rate, synth|
              next if have.key?([node.__id__, pname])

              prepare_lane(node, pname, stream, rate, (notes[stream] ||= notes_for(stream, rate)), fade_in, synth)
            }
          end

          # (true unless every build of the sound there is now was there as the
          # lanes were prepared, or gave its own since: looking again takes
          # the render thread 3-5 ms at 8 voices)
          def new_builds? = @builds.nil? || !(@builds_of.call - @builds).empty?

          # (a Notes of its own on a lane's note stream: the lane's own
          # source nodes may be fused in its plan, where a second reader
          # would advance their stream twice).  Its channel-wide nodes (the
          # channel pressure in :aftertouch) are the lane's own too: from
          # the stream's shared nodes a cable got the node an unwired one
          # had left behind, if the garbage collector hadn't run since
          # (gc-exact-1), and a Tee among lanes that sleep apart falls out
          # of step.
          def notes_for(stream, rate)
            MB::Sound::Notes.new(stream, sustain: false, sample_rate: rate).own_controls
          end

          # (true for a map node a live cable on this knob made)
          def cable_map?(node) = node.is_a?(MapNode) && !node.live_cable.nil? && node.live_cable.knob.equal?(@knob)

          # The place ([node, parameter name]) in lane +l+'s chain of cables
          # (see the class description) whose value the block accepts, from
          # its root inward, or nil once a value is no cable's map node.
          def chain(l)
            at = l.root
            loop do
              v = value_at(at)
              return at if yield(v)
              return nil unless cable_map?(v)

              at = [v, :base]
            end
          end

          # Where this cable's map node goes in lane +l+'s chain: after the
          # cables there, before those of +inside+; nil if the voice's
          # parameter no longer reads the knob, or this cable is there
          # already (a build that ended as the cable landed: its lanes came
          # through #add_lane, and are in the list #attach! makes too).
          def place(l, inside = [])
            return nil if chain(l) { |v| cable_map?(v) && v.live_cable.equal?(self) }

            at = chain(l) { |v| !cable_map?(v) || inside.any? { |c| c.equal?(v.live_cable) } }
            v = value_at(at)
            cable_map?(v) || Declared.knob_of(v).equal?(@knob) ? at : nil
          end

          # What parameter +at+ ([node, name]) reads: a cable's map node
          # itself where it is read through a Tee (an envelope's sustain, a
          # filter's drive, a glide's time), else the value as it is.
          def value_at(at)
            v = at[1].is_a?(Integer) ? at[0].wired_inputs[at[1]] : at[0].declared_value(at[1])
            m = GraphNode.climb_tee_tree(v)
            cable_map?(m) ? m : v
          end

          # Has parameter +at+ of lane +l+ read +value+ (see
          # Synth#rewire_lane).
          def rewire(l, at, value)
            return write(at, value) unless l.synth

            l.synth.rewire_lane(l.index, at[0]) { write(at, value) }
          end

          # (makes parameter +at+ ([node, name]) read +value+)
          def write(at, value)
            Port.at_rate(value, at[0].sample_rate, at[0]) # (a knob's reader back in its place: made at the session's)
            Recipe.quietly {
              next at[0].rewire_input(at[1], value) if at[1].is_a?(Integer)

              # (a filter bank's router has its bank's settings)
              node = at[0].respond_to?(:declared_node) ? at[0].declared_node : at[0]
              node.write_setting(node.declared.fetch(at[1]), value)
            }
          end

          # The node lane +l+'s map node takes the place of at +at+: the
          # reader the running plan reads there, or another cable's map node.
          def replaced(at)
            node = at[0]
            old = value_at(at)
            return old if cable_map?(old)

            reader = GraphNode.climb_tee_tree(old)
            # (a parameter that keeps the knob itself: the reader its own
            # nodes read it through follows the map node instead)
            reader.equal?(@knob) ? inner_reader(node) || reader : reader
          end

          # (a lane's new nodes; nil for a node that doesn't read the knob)
          def prepare_lane(node, pname, stream, rate, notes, fade_in, synth = nil)
            l = Lane.new(nil, nil, nil, nil, nil, stream, rate, synth)
            l.root = [node, pname]
            at = place(l) or return nil

            l.node, l.pname = at
            l.old = replaced(at)

            src = synth.is_a?(SharedPlace) ? synth.source(notes, @word) : notes.public_send(*MemberCable.source(@word))
            ar = AmountReader.new(@amount, on: @on, fade_in: fade_in && @on)
            m = MapNode.new(src, base: @knob, amount: ar, curve: @curve)
            m.container_path = Session::Name.join(@knob.name, @name)
            m.live_cable = self
            l.map = m
            l.amount = ar
            l.followers = [src, *src.graph(include_tees: true)].grep(MB::Sound::Notes::Node).uniq
            l.pressures = pressures(l.followers, stream, synth)
            l
          end

          # [an :aftertouch cable's channel pressure node, the one its voice
          # reads itself (`v.pressure`)], or nil (found off the render
          # thread, for #start_pressure).
          def pressures(followers, stream, synth)
            own = followers.find { |n| n.is_a?(MB::Sound::Notes::Pressure) } or return nil
            voices = synth&.graph_of(stream)&.find { |n| n.is_a?(MB::Sound::Notes::Pressure) && n.stream.equal?(own.stream) && !n.equal?(own) }
            voices && [own, voices]
          end

          # Has what follows the newest note start from those that sound now.
          def start_newest(l)
            list = l.followers.grep(MB::Sound::Notes::Newest)
            return if list.empty? || l.synth.nil?

            now = l.synth.notes_now(l.index)
            list.each { |n| n.start_from(now) }
          end

          # Has the cable start at the pressure held now where its voice
          # reads that itself.
          def start_pressure(l)
            own, voices = l.pressures
            own.start_from(voices) if own && l.synth.reads?(l.index, voices)
          end

          # (puts a prepared lane's map node in its place in the lane's chain
          # of cables: found again here, since others may have landed or gone
          # since it was prepared)
          #
          # The source starts reading here, where its lane is now, not where
          # its stream was when it was built (gc-exact-1).  Before, a cable
          # built for a later bar, or while the render thread went on,
          # played its source late by the wait for as long as it was wired;
          # and one wired again after an unwire started where the unwired
          # one had stopped, unless the garbage collector had taken that
          # one's readers by then.
          #
          # Where the lane is: its Synth's own time (Synth#stream_time),
          # never what some reader of its stream says; and the Synth keeps
          # the source there while nothing reads it (Synth#follow_lane: the
          # lane asleep, or its plan rebuilding after an unwire).
          def commit_lane(l, follow: true, inside: [])
            at = place(l, inside) or return l.amount.release!
            Port.at_rate(l.map, at[0].sample_rate, at[0]) # (made at the session's; the voice may be inside `.oversample`)
            l.rendered = l.synth&.rendered_frames
            l.synth&.follow_lane(l.index, l.followers, l.root[0])
            start_pressure(l)
            start_newest(l)
            l.amount.settle! if asleep?(l)
            v = value_at(at)
            unless l.node.equal?(at[0]) && (v.equal?(l.old) || GraphNode.climb_tee_tree(v).equal?(l.old) || v.equal?(@knob))
              l.node, l.pname = at
              l.old = replaced(at)
              write([l.map, :base], l.old) if cable_map?(l.old)
            end
            put = -> { rewire(l, at, l.map) }
            if !l.old.is_a?(Reader)
              # (no reader to follow with, or going in before another
              # cable: the regions computing the node run unfused, reading
              # the map node, until the worker's rebuild lands)
              Plan.changes_as(:inputs, l.node, &put)
            elsif follow
              # The plan running now keeps running, fused, with the cable:
              # the old reader passes the map node on, and what the writer
              # replaced or dropped (an envelope time's GM scaling node and
              # its branch of the controller's Tee) stays until no plan
              # reads it (#fused?).  Before (knobs fixes 3, the round's
              # second adversarial review, finding 13), an envelope time
              # that keeps its knob itself had no reader to follow, and its
              # writer's structural changes rebuilt every lane on the
              # render thread (`wire :"lead/decay", :velocity, 0.5` on the
              # init voice: a 29 ms block).
              #
              # (Where a voice reads one reader of the knob in several places,
              # `lp4(cut).hp1(cut * 0.5)`, they all pass on the last one's map
              # node until then; nothing hears the others fade in.)
              if (other = l.old.follow)
                @lanes.find { |x| x.map.equal?(other) }&.amount&.settle!
              end
              l.old.follow!(l.map)
              l.kept = Tee.keeping_destroyed { Plan.changes_as(:follow, l.node, &put) }
              hand_over(l, l.kept)
              l.kept = nil if l.kept.empty?
            else
              put.call
              Plan.changed(l.node)
            end
            @lanes << l
          end
        end
      end
    end
  end
end
