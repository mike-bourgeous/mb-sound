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
            @target = on ? 1.0 : 0.0
            @level = fade_in ? 0.0 : @target
            knob.add_state_mirror(self)
          end

          # One consumer (the lane's map node): no Tee.
          def get_sampler = self

          def plan_param_state = @st

          # True unless switched off (see #on=; it may still be fading).
          def on? = @target == 1.0

          # True while it fades (from or to off).
          def fading? = @level != @target

          # Switches the cable on or off: a fade over the next read.
          def on=(v)
            @target = v ? 1.0 : 0.0
            @st[0] = 0 if fading?
          end

          # Ends a fade at once: nothing reads this while its voice sleeps,
          # so there is no sound to fade, and the fade would be heard on the
          # note that wakes it instead.
          def settle!
            return unless fading?

            @level = @target
            mirror(@knob.plan_param_state)
          end

          # Copies the amount knob's plan state (Knob#begin_span, #end_span):
          # read in C as the knob is while on, 0 while off, in Ruby while
          # it fades.
          def mirror(state)
            if fading?
              @st[0] = 0
            elsif @level == 1.0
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
              return v if @level == 1.0

              @held = 0.0
              return 0.0
            end
            ramp = Numo::SFloat.linspace(@level, @target, count)
            @level = @target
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
        # what the written one plays, bit for bit, once its fade-in (the
        # landing span) is over.
        #
        # Landing never waits for a re-plan: the reader the lane's current
        # plan reads follows the new map node (Reader#follow!), so the plan
        # keeps running, fused, with the cable in it, while the plan worker
        # fuses the map node off the render thread (Plan.changed with
        # +structure: :follow+); once no plan reads the old reader the knob
        # holds for plans again (#fused?).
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
          # +followers+ are the source's Notes nodes (see #commit_lane), and
          # +pressures+ two of them (#pressures).
          Lane = Struct.new(:node, :pname, :old, :map, :amount, :stream, :rate, :synth, :rendered, :plan, :kept, :followers, :pressures)

          # Per-note sources a member cable takes by name, each a method of
          # a lane's Notes (velocity, key tracking in octaves from C4, poly
          # or channel aftertouch).
          SOURCES = {
            velocity: :velocity, keytrack: :keytrack, key: :keytrack, aftertouch: :aftertouch, pressure: :aftertouch,
          }.freeze

          attr_reader :name, :word, :amount, :curve, :knob
          attr_accessor :defined

          # +knob+ the parameter's knob (a cell), +name+ the cable's word
          # under it (:velocity, or :"velocity[1]"), +word+ the source's
          # (a SOURCES key), +amount+ its amount knob, +curve+ :linear,
          # :pitch, or :db, +lanes+ a callable returning [node, param name,
          # the lane's note stream, its sample rate] for each lane's node
          # to wire (see #attach!).
          def initialize(knob:, name:, word:, amount:, curve:, lanes:)
            @knob = knob
            @name = name.to_sym
            @word = word.to_sym
            @amount = amount
            @curve = curve
            @lanes_of = lanes
            @lanes = nil
            @on = true
            @muted = false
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

          # Switches it off (fading to the knob's value over a span, its
          # amount kept) or on.
          def on=(v)
            @on = !!v
            @lanes&.each do |l|
              l.amount.on = @on
              l.amount.settle! if asleep?(l)
            end
          end

          def amount_value
            @amount.is_a?(Knob) ? @amount.latest_value : @amount
          end

          # The source as code (`ruby :lead` prints `wire ..., :velocity, ...`).
          def source_text = @word.inspect

          def attached? = !@lanes.nil?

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
          def prepare!(fade_in: true, locked: nil)
            @prepared = prepare_all(fade_in)
            plan_lanes(@prepared, locked) if locked
            @prepared.length
          end

          def attach!(fade_in: true)
            return self if @lanes

            list = @prepared || prepare_all(fade_in)
            @prepared = nil
            @lanes = []
            list.each { |l| commit_lane(l) }
            # (the lanes whose old reader follows the map node: #fused?)
            @watched = @lanes.select { |l| l.old.is_a?(Reader) }
            @prev_frame = nil
            @knob.follows_begin(self) unless @watched.empty?
            self
          end

          # Wires one more lane (a voice built after the cable: a re-run,
          # a new instrument with the same parameter), before its plans
          # install, so nothing follows.
          def add_lane(node, pname, stream, rate, synth = nil)
            return unless @lanes

            l = prepare_lane(node, pname, stream, rate, notes_for(stream, rate), false, synth) or return
            commit_lane(l, follow: false)
            l
          end

          # Takes the map nodes out: each lane fades to the knob's value
          # over a span (the plan running now keeps the map node until the
          # worker's rebuild lands), then reads the knob again.  Call with
          # the render lock held.
          #
          # What the writer replaces or drops (an envelope time's GM scaling
          # node around the map node, and its branch of the controller's
          # Tee) stays until no plan reads it (Retiring), so an envelope
          # time unwires without rebuilding every lane on the render thread
          # (knobs fixes 3: 51 ms at 8 voices before).
          def detach!
            list = @lanes or return self

            @lanes = nil
            retiring = []
            list.each do |l|
              l.amount.on = false
              l.amount.settle! if asleep?(l)
              l.amount.release!
              l.synth&.unfollow_lane(l.stream.index, l.followers)
              # (some parameters read what they are given through a Tee:
              # an envelope's sustain, a filter's drive, a glide's time)
              next unless GraphNode.climb_tee_tree(l.node.declared_value(l.pname)).equal?(l.map)

              kept = Tee.keeping_destroyed {
                Plan.changes_as(:follow, l.node) { rewire(l, @knob.get_sampler) }
              }
              l.synth&.retain_branches(l.stream.index, kept)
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

                # (what took their place wasn't read until the rebuild
                # landed, so it was behind by as long, for good: a moving
                # controller 10 ms late, and in a one-voice synth, whose
                # rests pass such a branch by, a rest late)
                branches_of(l.node, kept.map(&:owner_tee)).each { |b| bring_up(b, l.synth) }
                Plan.changes_as(:branch) { kept.each(&:destroy) }
                true
              end
              @list.empty?
            end

            private

            # Reads branch +b+ of a controller up to where its voice is
            # (Synth#stream_time).
            def bring_up(b, synth)
              src = GraphNode.climb_tee_tree(b)
              return unless synth && src.is_a?(MB::Sound::Notes::Node)

              behind = ((synth.stream_time - src.cursor) * src.sample_rate.to_r).round + b.unread
              b.sample(behind) if behind > 0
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
            found = nil
            seen = {}.compare_by_identity
            todo = node.respond_to?(:sources) ? node.sources.values : []
            until todo.empty?
              n = todo.pop
              next if seen.key?(n)

              seen[n] = true
              if n.is_a?(Reader)
                next unless n.knob.equal?(@knob)
                return nil if found

                found = n
                next
              end
              next if n.is_a?(MapNode) || n.is_a?(Knob) || !n.respond_to?(:sources)

              todo.concat(n.sources.values)
            end
            found
          end

          # (true while nothing reads lane +l+'s node: its voice, or the
          # layer of it that the node is in, sleeps)
          def asleep?(l) = !!l.synth&.asleep?(l.stream.index, l.node)

          # (every lane's new nodes, one fresh Notes per lane)
          def prepare_all(fade_in)
            notes = {}.compare_by_identity
            @lanes_of.call.filter_map { |node, pname, stream, rate, synth|
              prepare_lane(node, pname, stream, rate, (notes[stream] ||= notes_for(stream, rate)), fade_in, synth)
            }
          end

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

          # (a lane's new nodes; nil for a node that doesn't read the knob)
          def prepare_lane(node, pname, stream, rate, notes, fade_in, synth)
            old = node.declared_value(pname)
            return nil unless Declared.knob_of(old).equal?(@knob)

            src = notes.public_send(SOURCES.fetch(@word))
            ar = AmountReader.new(@amount, on: @on, fade_in: fade_in && @on)
            m = MapNode.new(src, base: @knob, amount: ar, curve: @curve)
            m.container_path = Session::Name.join(@knob.name, @name)
            reader = GraphNode.climb_tee_tree(old)
            # (a parameter that keeps the knob itself: the reader its own
            # nodes read it through follows the map node instead)
            reader = inner_reader(node) || reader if reader.equal?(@knob)
            followers = [src, *src.graph(include_tees: true)].grep(MB::Sound::Notes::Node).uniq
            Lane.new(node, pname, reader, m, ar, stream, rate, synth, nil, nil, nil, followers, pressures(followers, stream, synth))
          end

          # [an :aftertouch cable's channel pressure node, the one its voice
          # reads itself (`v.pressure`)], or nil (found off the render
          # thread, for #start_pressure).
          def pressures(followers, stream, synth)
            own = followers.find { |n| n.is_a?(MB::Sound::Notes::Pressure) } or return nil
            voices = synth&.lane_graphs&.[](stream.index)&.find { |n| n.is_a?(MB::Sound::Notes::Pressure) && n.stream.equal?(own.stream) && !n.equal?(own) }
            voices && [own, voices]
          end

          # Has the cable start at the pressure held now where its voice
          # reads that itself.
          def start_pressure(l)
            own, voices = l.pressures
            own.start_from(voices) if own && l.synth.reads?(l.stream.index, voices)
          end

          # Has lane +l+'s node read +value+ (see Synth#rewire_lane).
          def rewire(l, value)
            write = -> { Recipe.quietly { l.node.instance_exec(value, &l.node.declared.fetch(l.pname).writer) } }
            l.synth ? l.synth.rewire_lane(l.stream.index, l.node, &write) : write.call
          end

          # (puts a prepared lane's map node in its reader's place)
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
          def commit_lane(l, follow: true)
            l.rendered = l.synth&.rendered_frames
            l.synth&.follow_lane(l.stream.index, l.followers, l.node)
            start_pressure(l)
            l.amount.settle! if asleep?(l)
            write = -> { rewire(l, l.map) }
            if !l.old.is_a?(Reader)
              # (no reader to follow with: the regions computing the node
              # run unfused, reading the map node, until the worker's
              # rebuild lands)
              Plan.changes_as(:inputs, l.node, &write)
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
              l.old.follow!(l.map)
              l.kept = Tee.keeping_destroyed { Plan.changes_as(:follow, l.node, &write) }
              l.synth&.retain_branches(l.stream.index, l.kept)
              l.kept = nil if l.kept.empty?
            else
              write.call
              Plan.changed(l.node)
            end
            @lanes << l
          end
        end
      end
    end
  end
end
