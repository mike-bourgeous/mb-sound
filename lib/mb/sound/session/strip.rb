module MB
  module Sound
    class Session
      # Mute and solo for Session players: the mute/solo stage of each
      # player's strip (contract K7: fade, then gain (Faders), then mute/solo).
      #
      # Mutes and solos belong to player names, so a graph replacing a muted
      # one starts muted.  An armed track's monitor player follows its
      # track's mute and solo.  They apply right away with a short declick ramp
      # (DECLICK_SECONDS), or at a launch point (+:at+) and over a +:fade+
      # in bars, through the change queue like every other change.
      #
      # A player that is silent because of a mute or solo sleeps: its graph
      # isn't rendered at all (no CPU), so its state goes stale.  When it
      # wakes, its clips and tempo-synced oscillators move to the timeline
      # like after a seek, so they come back in time; free-running
      # oscillators, envelopes, delays, and reverbs carry on from where they
      # stopped.
      module Strip
        # A Session method `(name) -> true, false, or nil` deciding whether
        # player name +name+ is heard (true or false), or leaving it to the
        # next rule (nil), tried in +order+ (see #audible_unlocked?).
        Rule = Data.define(:name, :order)

        # A Session method `(frame, length)` that ramps the mute/solo levels
        # of what it owns toward #audible_unlocked? from +frame+ over
        # +length+ frames, run in +order+ (see #apply_strip).
        Step = Data.define(:name, :order)

        @rules = [].freeze
        @steps = [].freeze

        class << self
          # Strip registry (session-2, the maintainer's "Registry",
          # 2026-10-31; design/notes/arrangement.md "Mute and solo"): each
          # module with its own audibility rule or strip ramps registers
          # them here, next to the methods, like Undo.claim, instead of
          # extending #audible_unlocked? and #apply_strip through super
          # (which worked in one include order only).  A guard
          # (spec/lib/mb/sound/session/strip_registry_spec.rb) fails a
          # *_strip_rule or *_strip_step method that isn't registered and a
          # module defining the dispatching methods again.
          def rule(method, order:)
            raise ArgumentError, "#{method.inspect} is already a strip rule" if @rules.any? { |r| r.name == method }
            @rules = (@rules + [Rule.new(name: method, order: order)]).sort_by(&:order).freeze
          end

          # Registers +method+ as a strip step (see Step).
          def step(method, order:)
            raise ArgumentError, "#{method.inspect} is already a strip step" if @steps.any? { |r| r.name == method }
            @steps = (@steps + [Step.new(name: method, order: order)]).sort_by(&:order).freeze
          end

          # The rules in order.
          attr_reader :rules

          # The steps in order.
          attr_reader :steps
        end

        # Strip's own rules: mutes (20), then solos (30); Cue's rule for cue
        # players comes first (10), Buses' solo-in-place reach after (40).
        # A name no rule answers for is silent (a solo elsewhere).
        rule :mute_strip_rule, order: 20
        rule :solo_strip_rule, order: 30
        step :player_strip_step, order: 10

        # Undo subject of changes to every mute and solo flag at once
        # (subject :strip, e.g. `solo` with no names): an Undo::StripState.
        StripSubject = Data.define
        Undo.subject StripSubject, snapshot: :strip_undo_snapshot, restore: :restore_strip_change, symbol: :strip

        # A graph kept for #resume or #undo that still reads its branches of
        # shared nodes (see #read_kept_graphs): +read_to+ is the session
        # frame it has read up to, +asleep_reads+ the cache of
        # #asleep_reads.
        KeptGraph = Struct.new(:input, :read_to, :asleep_reads)

        # A graph waiting to start (see #catch_up_waiting): +asleep_reads+
        # is the cache of #asleep_reads.
        WaitingGraph = Struct.new(:input, :asleep_reads)

        # Raised by the structure check (Strip.structure_check) when a
        # Session graph's nodes changed without Plan.changed(node): the
        # node-set caches (#graph_node_set) refresh only on
        # GraphNode.structure_changes, so such an edit leaves them stale.
        class UnannouncedStructureChange < RuntimeError; end

        class << self
          # True to check that each cached node set (#graph_node_set)
          # still matches a fresh walk of its graph while
          # GraphNode.structure_changes says nothing changed (omnibus10: a
          # guard for ux-fix-2's caches, which trust every structural edit
          # to call Plan.changed), every STRUCTURE_CHECK_SPANS spans and
          # when the Session closes (an edit stays, so it is found; every
          # span tripled the time of Session-heavy specs).  On in specs
          # (spec_helper) and with MB_SOUND_CHECK_STRUCTURE=1; off by
          # default.
          attr_accessor :structure_check

          # True (default) to bring a cached node set (#graph_node_set) up
          # to date by following the structural changes to its own nodes
          # (GraphNode::NodeSet#follow), false to list the graph again
          # after any change (before knobs-fx2-landing; for comparing).
          # MB_SOUND_FOLLOW_STRUCTURE=0 turns it off.
          attr_accessor :follow_structure
        end
        self.structure_check = !['', '0', nil].include?(ENV['MB_SOUND_CHECK_STRUCTURE'])
        self.follow_structure = ENV['MB_SOUND_FOLLOW_STRUCTURE'] != '0'

        # Spans between structure checks (see Strip.structure_check).
        STRUCTURE_CHECK_SPANS = 16

        # Mutes the players named +names+ (or mute groups; see #mute_group).
        # Returns the changes (see Changes#change).
        def mute(*names, at: nil, on: nil, in: nil, fade: nil, start_time: nil)
          point = LaunchPoint.of(binding) or return nil
          strip_change(:mute, names, at: point, fade: fade, start_time: start_time) { |n| @muted << n }
        end

        # Unmutes the named players (all muted players if none are named:
        # those muted when the change lands).
        def unmute(*names, at: nil, on: nil, in: nil, fade: nil, start_time: nil)
          point = LaunchPoint.of(binding) or return nil
          return strip_all_change(:unmute, at: point, fade: fade, start_time: start_time) { @muted.clear } if names.empty?
          strip_change(:unmute, names, at: point, fade: fade, start_time: start_time) { |n| @muted.delete(n) }
        end

        # Solos the named players: while any player is soloed, players that
        # aren't are silent.  With no names, clears every solo (see #unsolo).
        def solo(*names, at: nil, on: nil, in: nil, fade: nil, start_time: nil)
          point = LaunchPoint.of(binding) or return nil
          return unsolo(at: point, fade: fade, start_time: start_time) if names.empty?
          strip_change(:solo, names, at: point, fade: fade, start_time: start_time) { |n| @soloed << n }
        end

        # Clears the solo of the named players (all solos if none are named:
        # those soloed when the change lands, so a queued solo isn't missed).
        def unsolo(*names, at: nil, on: nil, in: nil, fade: nil, start_time: nil)
          point = LaunchPoint.of(binding) or return nil
          return strip_all_change(:unsolo, at: point, fade: fade, start_time: start_time) { @soloed.clear } if names.empty?
          strip_change(:unsolo, names, at: point, fade: fade, start_time: start_time) { |n| @soloed.delete(n) }
        end

        # Defines a mute group: +name+ stands for the players +names+ in
        # #mute, #unmute, #solo, and #unsolo (an MPC-style mute group, e.g.
        # `mute_group :breakdown, :drums, :bass` and then `mute :breakdown`).
        # Pass no names to remove the group.  Returns the group's names.
        def mute_group(name, *names)
          names = names.flatten
          return nil unless names.empty? || @names.claim(name, :group)

          @render_lock.synchronize {
            if names.empty?
              @mute_groups.delete(name)
            else
              @mute_groups[name] = names.freeze
            end
          }
          names
        end

        # The mute groups (a Hash from group name to player names).
        def mute_groups
          @render_lock.synchronize { @mute_groups.dup }
        end

        # True if +name+ is muted (once queued changes have landed, if
        # +projected+).
        def muted?(name)
          @render_lock.synchronize { @muted.include?(name) }
        end

        # True if +name+ is soloed.
        def soloed?(name)
          @render_lock.synchronize { @soloed.include?(name) }
        end

        # True if a player named +name+ would be heard (not muted, and
        # soloed if anything is).
        def audible?(name)
          @render_lock.synchronize { audible_unlocked?(name) }
        end

        # The mute and solo state: a Hash with the +:muted+ and +:soloed+
        # names, the mute +:groups+, and +:queued+ mute/solo changes.
        def strip_info
          @render_lock.synchronize {
            {
              muted: @muted.to_a,
              soloed: @soloed.to_a,
              groups: @mute_groups.dup,
              queued: @changes.select { |c| STRIP_KINDS.include?(c.kind) }.map(&:entry),
            }
          }
        end

        # Change kinds for mutes and solos.
        STRIP_KINDS = [:mute, :unmute, :solo, :unsolo].freeze

        private

        def init_strip
          @muted = ::Set.new
          @soloed = ::Set.new
          @mute_groups = {}
          @landing_frame = nil
          @cable_reads = nil
          @cable_reads_frame = nil
          @left_knobs = [] # (#note_left_knobs)
          @left_generation = nil # (the #walk_generation they were looked for at)
          @kept_graphs = {}.compare_by_identity
          @waiting_graphs = {}.compare_by_identity
          @graph_node_sets = {}.compare_by_identity # (#graph_node_set)
          @structure_check_spans = 0 # (Strip.structure_check)
          @asleep_index = nil # (#asleep_index)
          @together = nil # (#catch_up_together)
        end

        # Expands mute group names.
        def expand_mute_groups(names)
          names.flat_map { |n| @mute_groups.key?(n) ? @mute_groups[n] : [n] }.uniq
        end

        # Queues one mute/solo change per name at the launch point (now by
        # default), each calling +update+ with the name when it lands.
        def strip_change(kind, names, at:, fade:, start_time:, &update)
          names = expand_mute_groups(names.flatten)
          fade = fade_or_nil(fade) if fade
          time = start_time ? start_time.to_r : launch_time(at, [], default: nil)

          names.map { |n|
            change(kind, n, time, data: { fade: fade }) { |_t|
              update.call(n)
              apply_strip(fade)
            }
          }
        end

        # Queues one change to every player's mute or solo flags (subject
        # :strip), calling +update+ when it lands.  Returns the changes.
        def strip_all_change(kind, at:, fade:, start_time:, &update)
          fade = fade_or_nil(fade) if fade
          time = start_time ? start_time.to_r : launch_time(at, [], default: nil)
          [change(kind, :strip, time, data: { fade: fade, all: true }) { |_t| update.call; apply_strip(fade) }]
        end

        # Every mute and solo flag, for undo.
        def strip_undo_snapshot(_subject)
          Undo::StripState.new(muted: @muted.dup, soloed: @soloed.dup)
        end

        # Puts the flags back to before +original+ at +time+.
        def restore_strip_change(_subject, original, time)
          change(:restore, :strip, time, data: {}, undoes: original.seq) { |_t| restore_strip(original.before) }
        end

        # Puts every mute and solo flag back to a StripState (for undo).
        def restore_strip(state, fade = nil)
          @muted.replace(state.muted)
          @soloed.replace(state.soloed)
          apply_strip(fade)
        end

        # True if a player named +name+ should be heard.  Called with
        # @render_lock held.  An armed track's monitor (:"lead/live"; see
        # Arrangement::Recording) follows its track's flags as well as its
        # own: `mute :lead` silences the keyboard through :lead's patch
        # too, and `solo :lead` keeps it (omnibus6, agreed 2026-10-12).
        #
        # The registered rules decide in order (see Strip.rule): the first
        # true or false wins, and a name none decides is silent.
        def audible_unlocked?(name)
          rules = Strip.rules
          i = 0
          while i < rules.length
            v = __send__(rules[i].name, name)
            return v unless v.nil?
            i += 1
          end
          false
        end

        # Ramps every player and bus whose mute/solo level should change,
        # starting at the frame where the current change lands (see
        # Changes#commit_change), over +fade+ bars or DECLICK_SECONDS,
        # through the registered steps (see Strip.step).
        def apply_strip(fade)
          frame = @landing_frame || @frame
          rate = output.sample_rate.to_f
          length = fade_length(fade, rate)
          Strip.steps.each { |st| __send__(st.name, frame, length) }
        end

        # Strip rule: a muted name (or a monitor of a muted track) is
        # silent.
        def mute_strip_rule(name)
          track = Session::Name.monitored(name)
          @muted.include?(name) || (track && @muted.include?(track)) ? false : nil
        end

        # Strip rule: with no solo, or soloed (itself or its monitor's
        # track), a name is heard.
        def solo_strip_rule(name)
          return true if @soloed.empty? || @soloed.include?(name)
          track = Session::Name.monitored(name)
          !track.nil? && @soloed.include?(track) ? true : nil
        end

        # Strip step: the players' mute/solo ramps.
        def player_strip_step(frame, length)
          @mutex.synchronize { @players.values }.each do |p|
            target = audible_unlocked?(p.name) ? 1.0 : 0.0
            current_target = p.strip_ramp ? p.strip_ramp.to : p.strip_level
            next if current_target == target

            p.strip_ramp = Fades::Ramp.after(p.strip_ramp, p.strip_level, target, frame, length)
          end
        end
        private :mute_strip_rule, :solo_strip_rule, :player_strip_step

        # Reads sleeping player +p+'s branches of nodes that other players
        # also play (see #asleep_reads) for +frames+ frames, so their Tees
        # keep it in step: before, the Tee left it a whole CircularBuffer
        # behind after a second asleep, and unmuting raised
        # BranchBufferOverflow.  The player's own nodes still sleep.
        def read_while_asleep(p, frames)
          return if frames <= 0

          asleep_reads(p).each { |b| b.pass(frames, sample_rate) }
        end

        # Has player +p+'s graph read on from where it is to session frame
        # +frame+ without playing: muted or solo, held by a pause, waiting for its
        # start again after a seek or rewind to before it (which left its side of a
        # shared sound late for good, and stopped the track after a second), or
        # before the frame inside the span that it plays from.
        def read_on_to(p, frame)
          return if p.read_to && p.read_to >= frame

          read_while_asleep(p, frame - p.read_to) if p.read_to
          p.read_to = frame
        end

        # What sleeping player +p+ (or a kept graph; see #read_kept_graphs)
        # still reads (like a skipped Synth lane; see Synth#boundary), and
        # what a graph waiting to start skips (see #catch_up_waiting): its
        # own branches of Tees with a branch in another graph in the Session
        # (another player's, sleeping or not, or a graph kept for #resume or
        # #undo), less those that another of these reads through.  Branches
        # nothing in the Session plays (an unused `lfo * 2`, or a graph not
        # started yet) don't count: reading for them would run the node
        # while the player sleeps, so a muted player's sound would depend on
        # unused nodes.  Cached until one of its Tees gains or loses a
        # branch (GraphNode::BranchWatch), the Session's graphs change, or
        # one of their nodes changes structure (GraphNode.structure_changes).
        #
        # Each graph's nodes are listed once (#graph_node_set) and counted
        # once per set of graphs (#asleep_index), not once per sleeping,
        # kept, or waiting graph; and branches made elsewhere (the next
        # scene's graphs, built on the scheduler thread) leave the cache
        # alone.  Before (ux-fix-2), every new branch anywhere rebuilt every
        # such cache by walking every graph, each buffer while a scene was
        # built: up to 45 ms of a 10.7 ms buffer at night_bus_flow's drop.
        #
        # After a structural change that every node set followed
        # (#graph_node_set), the counts change by what the sets gained and
        # lost (#asleep_index), and only branches of Tees with a branch
        # among those are checked again here, so a live cable landing in
        # every lane costs what it changed, not what the graphs hold
        # (knobs-fx2-landing: listing and checking all of them took 5-10 ms
        # of a 5.3 ms block at 16 voices after the walks were gone).
        def asleep_reads(p)
          graphs = span_graphs
          structure = GraphNode.structure_changes
          cache = p.asleep_reads
          cables = cable_reads(structure)
          return cache[6] if cache && cache[0].equal?(graphs) && cache[1] == structure && cache[2].current? && cache[5].equal?(cables)

          input = p.input
          counts, members = asleep_index(graphs, structure)
          own_set = graph_node_ids(input, structure)
          # Nodes in another graph than this one
          mine = members.key?(input)
          other = ->(n) { id = n.__id__; (counts[id] || 0) - (mine && own_set[id] ? 1 : 0) > 0 }

          # Branches only this graph reads (a branch inside a node another
          # graph also plays, e.g. the LFO branch in `x = lfo * 2` shared
          # by both, is read through that node), of Tees with another
          # branch in another graph: before fixes-11 a Tee counted only if
          # one of its branches was outside this graph, so a graph playing
          # `x * 0.1 + lfo * 0.1` while another played `x` left its own
          # `lfo` branch unread, and unmuting it after a second raised
          # BranchBufferOverflow
          qualifies = ->(n) { !other.(n) && n.owner_tee.readers.any? { |b| !b.equal?(n) && (other.(b) || cables.key?(b)) } }
          followed = cache && cache[5].equal?(cables) && followed_asleep_reads(cache, input, structure)
          if followed
            branches, watch, tees, gone = followed
            candidates = cache[4].reject { |n| gone&.key?(n) || tees.key?(n.owner_tee) }
            branches.each { |n| candidates << n if tees.key?(n.owner_tee) && qualifies.(n) }
          else
            branches = graph_node_set(input, structure)[0].select { |n| n.is_a?(GraphNode::Tee::Branch) && n.reader }
            watch = GraphNode::BranchWatch.new(branches.map(&:owner_tee)) # (before reading their branches)
            candidates = branches.select(&qualifies)
          end
          shared = candidates.dup
          unless shared.empty?
            upstream = {}
            set = node_set_of(input, structure)
            shared.each do |n|
              # (through the cached sources where the set has them: no walk
              # from each shared branch on the render thread)
              if set
                set.each_upstream(n) { |u| upstream[u.__id__] = true }
              else
                n.graph(include_tees: true).each { |u| upstream[u.__id__] = true unless u.equal?(n) }
              end
            end
            shared.reject! { |n| upstream[n.__id__] }
          end

          # (shared last: specs read it as #last)
          p.asleep_reads = [graphs, structure, watch, branches, candidates, cables, shared]
          shared
        end

        # What is read now or keeps its place, by __id__, for a live cable that
        # starts again (Knob::Cable#catch_up): the nodes of the Session's
        # graphs (#span_graphs: also asleep and kept ones, which read on),
        # and the branches that cables other than +except+ read, but not
        # those of cables that are off.  Called between spans.
        def read_now(except: nil)
          structure = GraphNode.structure_changes
          counts, = asleep_index(span_graphs, structure)
          set = {}.compare_by_identity
          each_cabled_knob { |k| k.cable_branches(set, now: @frame, except: except) }
          set.empty? ? counts : counts.merge(set.each_key.to_h { |b| [b.__id__, 1] })
        end
        public :read_now

        # Calls the block with the Session's knobs that have live cables of
        # their own, and with those that left it but are still read
        # (#note_left_knobs).
        def each_cabled_knob(&block)
          cabled_knobs.each(&block)
          @left_knobs.each(&block)
        end

        # Keeps the knobs with cables that left the Session as long as a graph
        # reads them: a track whose code was run again without the knob plays
        # on to its bar.  Without them a muted track read, beside the cable,
        # what the cable reads, twice as fast as the rest.
        def note_left_knobs
          if @left_generation != @walk_generation
            @left_generation = @walk_generation
            was = @left_knobs
            # (any other is let go of below)
            gone = left_the_walk.select(&:cables_itself?)
            @left_knobs = @knob_lock.synchronize { (was + gone).uniq(&:__id__).reject { |k| walked?(k) } } unless was.empty? && gone.empty?
            GraphNode::Knob.cable_changes += 1 unless was.empty? && @left_knobs.empty?
          end
          return if @left_knobs.empty?

          n = @left_knobs.length
          @left_knobs = @left_knobs.select { |k| k.cables_read_to?(@frame) }
          GraphNode::Knob.cable_changes += 1 if @left_knobs.length != n
        end

        # What cables read in the span that starts, for #cable_reads.  Called
        # after its changes, before anything reads.
        def note_cables
          note_left_knobs
          @cable_reads_frame = nil
          cable_reads(GraphNode.structure_changes)
          @cable_reads_frame = @frame
        end

        # The Tee branches that knobs' live cables read (identity Hash): their
        # sources are in no player's graph.  A track that read an LFO also
        # wired to a knob of another stopped reading it while muted, and
        # stopped the player as it came back.  The same Hash while nothing
        # changed, and one for a whole span, taken before the knobs read it
        # (#note_cables): a cable that fades out as it is muted reads that
        # span, and is off after it.
        def cable_reads(structure)
          c = @cable_reads
          return c[3] if @cable_reads_frame == @frame

          changes = GraphNode::Knob.cable_changes
          return c[3] if c && c[0] == structure && c[1] == changes && c[2] == @cabled_generation

          generation = @cabled_generation # (before the knobs are listed)
          set = {}.compare_by_identity
          each_cabled_knob { |k| k.cable_branches(set) }
          set = c[3] if c && c[3].length == set.length && set.each_key.all? { |b| c[3].key?(b) }
          @cable_reads = [structure, changes, generation, set]
          set
        end

        # For #asleep_reads: what changed for +cache+ (a graph's last
        # [graphs, structure, watch, branches, candidates, shared]) if the
        # index and the graph's own node set followed exactly the changes
        # since it (#asleep_index, #graph_node_set): [branches now, the
        # BranchWatch, the Tees whose branches' counts may have changed
        # (identity Hash), the branches the graph lost (identity Hash or
        # nil)], else nil.
        def followed_asleep_reads(cache, input, structure)
          return nil unless Strip.follow_structure && cache[4]

          index = @asleep_index
          return nil unless index && index[1] == structure && index[3] == cache[1] && index[5].equal?(cache[0])

          added = removed = NO_NODES
          unless structure == cache[1] # (else only the Session's graphs changed)
            entry = @graph_node_sets[input]
            return nil unless entry && entry[0] == structure && entry[3] == cache[1]

            added = entry[4]
            removed = entry[5]
          end

          branches = cache[3]
          watch = cache[2]
          tees = index[4]
          gone = nil
          # Tees of this graph that gained or lost a branch (a live cable's
          # new Notes#aftertouch reading the channel pressure Tee every
          # lane reads; knobs-fixes-3, cause D): only their branches are
          # checked again, as for those whose branches the sets followed
          # (before, any such branch listed and checked every branch of
          # the graph on the render thread)
          unless watch.current?
            tees = tees.dup
            # (the new watch first, so a branch added in between is
            # compared, not absorbed)
            later = GraphNode::BranchWatch.new(branches.map(&:owner_tee))
            watch.moved_tees(later).each { |t| tees[t] = true }
            watch = later
          end
          unless added.empty? && removed.empty?
            tees = tees.dup
            unless removed.empty?
              gone = {}.compare_by_identity
              removed.each do |n|
                next unless n.is_a?(GraphNode::Tee::Branch)

                gone[n] = true
                tees[n.owner_tee] = true
              end
              branches = branches.reject { |n| gone.key?(n) } unless gone.empty?
            end
            fresh = added.select { |n| n.is_a?(GraphNode::Tee::Branch) && n.reader }
            unless fresh.empty?
              fresh.each { |n| tees[n.owner_tee] = true }
              branches += fresh
              watch = GraphNode::BranchWatch.new(branches.map(&:owner_tee))
            end
          end
          [branches, watch, tees, gone]
        end

        # (an empty list of nodes gained or lost; see #followed_asleep_reads)
        NO_NODES = [].freeze

        # How many of +graphs+ (#span_graphs) hold each node (by __id__),
        # and the graphs as an identity Hash: [counts, members], kept while
        # the graphs and +structure+ (GraphNode.structure_changes) stay.
        #
        # When one changes, the counts change by what did (see
        # #follow_asleep_index); listing every graph again is for a node
        # set that couldn't be followed.
        #
        # @asleep_index is [graphs, structure, [counts, members], then, for
        # #followed_asleep_reads: the structure it followed from (nil if
        # counted afresh), the Tees with a branch whose count changed, the
        # graphs it followed from].
        def asleep_index(graphs, structure)
          index = @asleep_index
          return index[2] if index && index[0].equal?(graphs) && index[1] == structure

          if index && Strip.follow_structure && (followed = follow_asleep_index(index, graphs, structure))
            @asleep_index = followed
            return followed[2]
          end

          members = {}.compare_by_identity
          graphs.each { |g| members[g] = true }
          counts = {}
          members.each_key do |g|
            graph_node_ids(g, structure).each_key { |id| counts[id] = (counts[id] || 0) + 1 }
          end
          # Forget node sets of graphs that left (waiting graphs ask again)
          @graph_node_sets.select! { |g, _| members.key?(g) || @waiting_graphs.key?(g) }
          @asleep_index = [graphs, structure, [counts, members], nil, nil, nil]
          [counts, members]
        end

        # +index+ (@asleep_index) brought to +graphs+ and +structure+: the
        # nodes each graph's set gained and lost (#graph_node_set) are
        # counted, and the nodes of graphs that joined or left the Session
        # (typed-lines-1: each typed line's graph joins when it lands and
        # leaves when undo forgets it, and every graph undo keeps was
        # listed and counted again then, 5-20 ms of the render thread after
        # a few `fx` lines).  Returns the new index, or nil (+index+
        # untouched) if a graph's set couldn't be followed.
        def follow_asleep_index(index, graphs, structure)
          counts, members = index[2]
          moved = index[1] != structure
          entries = nil
          if moved
            entries = members.each_key.map { |g| node_set_entry(g, structure) }
            return nil unless entries.all? { |e| e[0] == structure && e[3] == index[1] }
          end
          joined = left = NO_NODES
          unless index[0].equal?(graphs)
            now = {}.compare_by_identity
            graphs.each { |g| now[g] = true }
            joined = now.each_key.reject { |g| members.key?(g) }
            left = members.each_key.reject { |g| now.key?(g) }
            return nil unless moved || left.all? { |g| (e = @graph_node_sets[g]) && e[0] == structure }
          end

          # (listed before anything is counted: a listing that raises leaves
          # +index+ as it was)
          joined = joined.map { |g| graph_node_ids(g, structure) }
          left_ids = left.map { |g| graph_node_ids(g, structure) }

          tees = {}.compare_by_identity
          count = ->(id, n, by) {
            c = (counts[id] || 0) + by
            c > 0 ? counts[id] = c : counts.delete(id)
            n.owner_tee.with_channels { |t| tees[t] = true } if n.is_a?(GraphNode::Tee::Branch)
          }
          entries&.each do |e|
            e[4].each { |n| count.(n.__id__, n, 1) }
            e[5].each { |n| count.(n.__id__, n, -1) }
          end
          joined.each { |ids| ids.each { |id, n| count.(id, n, 1) } }
          left_ids.each { |ids| ids.each { |id, n| count.(id, n, -1) } }
          unless index[0].equal?(graphs)
            members = {}.compare_by_identity
            graphs.each { |g| members[g] = true }
            left.each { |g| @graph_node_sets.delete(g) unless @waiting_graphs.key?(g) }
          end
          [graphs, structure, [counts, members], index[1], tees, index[0]]
        end

        # The nodes of +graph+ (with Tees) and a Hash of their __ids__:
        # [nodes, ids], kept while +structure+ (GraphNode.structure_changes)
        # stays (a Tee gaining a branch doesn't change what a graph reads
        # through its sources).
        #
        # A graph listed before follows the structural changes to its own
        # nodes since (GraphNode::NodeSet#follow), so a change touching a
        # few nodes (a live cable landing in every lane) lists those, not
        # every node of every Session graph again on the render thread
        # (knobs-fx2-landing: 14-16 ms of a 5.3 ms block at each wire and
        # unwire in the maintainer's 2026-12-20 test, notes 17-18).
        def graph_node_set(graph, structure)
          entry = node_set_entry(graph, structure)
          entry[1] || [entry[2].nodes, entry[2].ids]
        end

        # The ids Hash (__id__ => node) of #graph_node_set, without listing
        # a followed set's nodes again (GraphNode::NodeSet#nodes).
        def graph_node_ids(graph, structure)
          entry = node_set_entry(graph, structure)
          entry[1] ? entry[1][1] : entry[2].ids
        end

        # #graph_node_set's cache entry for +graph+ at +structure+:
        # [structure, [nodes, ids] (nil where the NodeSet has them), the
        # GraphNode::NodeSet (nil for a graph of several roots, or one
        # whose sources loop), the structure it followed from (nil if
        # listed afresh), the nodes it gained, the nodes it lost] (see
        # #asleep_index).
        def node_set_entry(graph, structure)
          entry = @graph_node_sets[graph]
          return entry if entry && entry[0] == structure

          set = entry && entry[2]
          if set && Strip.follow_structure && (changed = GraphNode.structure_changed_since(entry[0])) && set.follow(changed)
            return @graph_node_sets[graph] = [structure, nil, set, entry[0], set.added, set.removed]
          end

          # (listed already where it was built; see GraphNodeInput#prime)
          set = graph.respond_to?(:primed_node_set) && graph.primed_node_set(structure)
          # (a GraphNodeInput's graph is GraphNode.graph from it; master and
          # bus chains, and slot contents, list several roots' graphs)
          set ||= GraphNode::NodeSet.of(graph) if graph.is_a?(GraphNodeInput)
          if set
            return @graph_node_sets[graph] = [structure, nil, set, nil, nil, nil] if set.followable?

            return @graph_node_sets[graph] = [structure, [set.nodes, set.ids], nil, nil, nil, nil]
          end

          nodes = graph.graph(include_tees: true)
          GraphNode.watch_structure(nodes)
          ids = {}
          nodes.each { |n| ids[n.__id__] = n }
          @graph_node_sets[graph] = [structure, [nodes, ids], nil, nil, nil, nil]
        end

        # The GraphNode::NodeSet #graph_node_set keeps for +graph+ at
        # +structure+, or nil (a graph of several roots, or one whose
        # sources loop).
        def node_set_of(graph, structure)
          entry = @graph_node_sets[graph]
          entry && entry[0] == structure ? entry[2] : nil
        end

        # Raises UnannouncedStructureChange if a cached node set (see
        # #graph_node_set) no longer matches its graph while
        # GraphNode.structure_changes hasn't moved (Strip.structure_check).
        #
        # Then the same for each cached #asleep_reads current in this span:
        # it must read what a fresh listing reads (the caches follow
        # structural changes since knobs-fx2-landing; see #asleep_index).
        def check_structure!
          structure = GraphNode.structure_changes
          walked = {}.compare_by_identity
          @graph_node_sets.each do |graph, entry|
            next unless entry[0] == structure

            nodes, ids = entry[1] || [entry[2].nodes, entry[2].ids]

            now = walked[graph] = graph.graph(include_tees: true)
            next if now.length == nodes.length && now.all? { |n| ids.key?(n.__id__) }

            fresh = {}
            now.each { |n| fresh[n.__id__] = true }
            added = now.reject { |n| ids.key?(n.__id__) }
            removed = nodes.reject { |n| fresh.key?(n.__id__) }
            names = ->(list) { list.first(4).map { |n| n.class.name.sub('MB::Sound::', '') }.join(', ') + (list.length > 4 ? ', ...' : '') }
            raise UnannouncedStructureChange,
                  "A Session graph (#{graph.class.name.sub('MB::Sound::', '')}) changed its nodes without Plan.changed(node) " \
                  "(#{added.length} added#{added.empty? ? '' : ": #{names.(added)}"}; #{removed.length} removed#{removed.empty? ? '' : ": #{names.(removed)}"}): " \
                  'call MB::Sound::Plan.changed(node) after changing a node\'s inputs, so caches of graph node sets (Session::Strip) refresh'
          end
          check_asleep_reads!(structure, walked)
          nil
        end

        # For #check_structure!: compares each cached #asleep_reads that is
        # current (this span's graphs, +structure+, its Tees' branches)
        # with a fresh listing from walks (+walked+: graph => nodes, those
        # already walked).
        def check_asleep_reads!(structure, walked)
          graphs = span_graphs
          cables = cable_reads(structure)
          holders = @mutex.synchronize { @players.values }
          holders.concat(@kept_graphs.values).concat(@waiting_graphs.values)
          holders.select! { |p| (c = p.asleep_reads) && c[0].equal?(graphs) && c[1] == structure && c[2].current? && c[5].equal?(cables) }
          return if holders.empty?

          walk = ->(g) { walked[g] ||= g.graph(include_tees: true) }
          members = {}.compare_by_identity
          graphs.each { |g| members[g] = true }
          counts = {}
          members.each_key do |g|
            ids = {}
            walk.(g).each { |n| ids[n.__id__] = true }
            ids.each_key { |id| counts[id] = (counts[id] || 0) + 1 }
          end
          holders.each do |p|
            input = p.input
            own = walk.(input)
            own_set = {}
            own.each { |n| own_set[n.__id__] = true }
            mine = members.key?(input)
            other = ->(n) { id = n.__id__; (counts[id] || 0) - (mine && own_set[id] ? 1 : 0) > 0 }
            shared = own.select { |n|
              n.is_a?(GraphNode::Tee::Branch) && n.reader && !other.(n) && n.owner_tee.readers.any? { |b| !b.equal?(n) && (other.(b) || cables.key?(b)) }
            }
            upstream = {}
            shared.each { |n| n.graph(include_tees: true).each { |u| upstream[u.__id__] = true unless u.equal?(n) } }
            shared.reject! { |n| upstream[n.__id__] }
            cached = p.asleep_reads[6]
            next if cached.map(&:__id__).sort == shared.map(&:__id__).sort

            raise UnannouncedStructureChange,
                  "A cached list of what a sleeping, kept, or waiting graph reads (#{p.class.name.sub('MB::Sound::', '')}: #{cached.length} branches) " \
                  "differs from a fresh listing (#{shared.length}): Session::Strip#asleep_reads followed a structural change wrongly"
          end
        end

        # The inputs of the Session's graphs (players' and kept graphs', and
        # the ChainGraphs of master chains: running, spilling over, or
        # landed and starting in this span; fixes-12; and of bus chains,
        # asleep or not; fixes-13): one list per span,
        # the same object while they stay the same (for the caches of
        # #asleep_reads).
        def span_graphs
          @span_graphs ||= begin
            # (gathered into a reused Array and compared by identity with
            # the last list: no Arrays a span while the graphs hold;
            # dropouts-2)
            list = (@span_graph_scratch ||= [])
            list.clear
            players = @span_players || @mutex.synchronize { @players.values }
            players.each { |p| list << p.input }
            @kept_graphs.each_key { |k| list << k } unless @kept_graphs.empty?
            chains = @master_chains
            chains&.each { |c| list << c.chain_graph unless c.bypass? }
            bus_chain_graphs.each { |g| list << g } # (fixes-13; see Buses)
            prev = @asleep_graphs
            if prev && prev.length == list.length && same_graphs?(prev, list)
              prev
            else
              @asleep_graphs = list.dup
            end
          end
        end

        # True if Arrays +a+ and +b+ (as long) hold the same objects in order.
        def same_graphs?(a, b)
          i = 0
          while i < a.length
            return false unless a[i].equal?(b[i])
            i += 1
          end
          true
        end

        # Moves the branches of shared nodes in graphs waiting to start (see
        # #asleep_reads) to their Tees' leaders: graphs queued by #add
        # (a `bg` while playing lands on the next bar; scene builds run up
        # to two bars ahead) and players that start later in this span.
        # Before, nothing read a waiting graph's branch while a playing
        # graph's branch read on, so it started with the shared node late
        # by its wait, and after a second (the Tee's CircularBuffer) its
        # first read raised BranchBufferOverflow (fixes-10 found it).  Called
        # at the start of every span, after changes land and before players
        # render, when every played branch is at the span's first frame, so
        # a waiting graph starts reading the node on the frame it starts at
        # any buffer size (#catch_up_started reads the frames of the span
        # before that).  Graphs kept for #resume or #undo read instead (see
        # #read_kept_graphs).
        #
        # Master chains waiting to start (queued by #master, or an undo's
        # restore, and chains that landed in this span) do the same since
        # fixes-12 (2026-10-14): before, `master { |mix| mix * lfo }` queued
        # for the next bar played the LFO late by its wait and raised
        # BranchBufferOverflow after a second.  A chain reads its first
        # span from the span's first frame (its input is silent before its
        # start), so it needs no #catch_up_started.  Bus chains waiting to
        # start do the same since fixes-13 (their :bus changes carry their
        # ChainGraphs); one starting in a later segment of the span reads
        # the frames before it first (see Buses#bus_read_shared).
        def catch_up_waiting(players)
          if Strip.structure_check && (@structure_check_spans += 1) % STRUCTURE_CHECK_SPANS == 0
            check_structure!
          end
          waiting = nil
          @changes.each { |c| (waiting ||= []) << c.graph if c.graph }
          players.each { |p| (waiting ||= []) << p.input unless p.started }
          chains = @master_chains
          chains&.each { |c| (waiting ||= []) << c.chain_graph unless c.started || c.bypass? }
          bus_chain_graphs(waiting: true).each { |g| (waiting ||= []) << g }
          undo_waiting_graphs.each { |g| (waiting ||= []) << g } # (cancelled changes undo or redo may issue again: Undo#undo_waiting_graphs)
          slot_waiting_graphs.each { |g| (waiting ||= []) << g } unless @waiting_slots.empty? # (racks R3; see Slots)
          if waiting.nil?
            drop_waiting_graphs(nil) unless @waiting_graphs.empty?
            @together = nil # (it holds the graphs)
            return
          end

          live = {}.compare_by_identity
          waiting.each do |input|
            next if @kept_graphs.key?(input)

            live[input] = true
            w = (@waiting_graphs[input] ||= WaitingGraph.new(input, nil))
            asleep_reads(w).each(&:catch_up)
          rescue => e
            raise if @raise_errors
            warn "A graph waiting to start couldn't keep in step with shared nodes: #{e.class}: #{e.message}"
          end
          drop_waiting_graphs(live) if @waiting_graphs.size > live.size
          catch_up_together(live)
        end

        # Forgets the waiting graphs that aren't in +live+ (an identity
        # Hash, or nil for none), and the node sets of those that aren't
        # among the Session's graphs either: a line superseded or undone
        # before its bar never joins them, so #follow_asleep_index never
        # sees it leave (its nodes were kept for good otherwise).
        def drop_waiting_graphs(live)
          playing = nil
          @waiting_graphs.delete_if do |input, _|
            next false if live && live[input]

            playing ||= span_graphs.each_with_object({}.compare_by_identity) { |g, h| h[g] = true }
            @graph_node_sets.delete(input) unless playing.key?(input)
            true
          end
        end

        # Skips the branches that only graphs starting in this span hold,
        # two or more of them, to where the graphs that play have read their
        # Tees (`$m = $l * 0.5` in two tracks started at once, while a third
        # plays $l).  #asleep_reads leaves a branch that another graph holds
        # too to that graph, which keeps it in step only once it has started:
        # $m played late by as long as $l had, and past a second its first
        # read raised BranchBufferOverflow (shared-start-1).  +waiting+:
        # { input => true } (#catch_up_waiting).
        def catch_up_together(waiting)
          return @together = nil if waiting.size < 2

          graphs = span_graphs
          structure = GraphNode.structure_changes
          counts, members = asleep_index(graphs, structure)
          cables = cable_reads(structure)
          # (kept while it holds: a paused set's graphs wait for many spans)
          kept = @together
          unless kept && kept[0].equal?(graphs) && kept[1] == structure && kept[2].equal?(cables) && kept[3].current? && starts_same?(kept[4], waiting, members)
            starting = waiting.each_key.select { |g| members.key?(g) }
            kept = @together = [graphs, structure, cables, *together_reads(starting, counts, structure, cables)]
          end
          kept[5].each(&:catch_up)
        rescue => e
          raise if @raise_errors
          warn "Graphs starting together couldn't keep in step with shared nodes: #{e.class}: #{e.message}"
        end

        # True if +starting+ are those of +waiting+ that are among +members+.
        def starts_same?(starting, waiting, members)
          n = 0
          waiting.each_key { |g| n += 1 if members.key?(g) }
          n == starting.length && starting.all? { |g| waiting.key?(g) }
        end

        # What #catch_up_together keeps: [watch, starting, branches], the
        # branches that two or more of +starting+ hold, no other graph does,
        # and whose Tee another graph (or a cable) reads.  A branch one graph
        # holds is #asleep_reads', so this looks no further at a track's own,
        # hundreds with many voices, and once at each Tee of the others.
        def together_reads(starting, counts, structure, cables)
          mine = {}
          if starting.length > 1
            starting.each { |g| @waiting_graphs[g].asleep_reads&.[](3)&.each { |n| mine[n.__id__] = n if (counts[n.__id__] || 0) > 1 } }
          end
          return [GraphNode::BranchWatch.new([]), starting, []] if mine.empty?

          ids = starting.map { |g| graph_node_ids(g, structure) }
          played = ->(id) { (c = counts[id]) && c > ids.count { |set| set.key?(id) } }
          branches = mine.values.reject { |n| played.(n.__id__) }
          tees = branches.map(&:owner_tee).uniq(&:__id__)
          watch = GraphNode::BranchWatch.new(tees) # (before reading their branches)
          read = tees.to_h { |t| [t.__id__, t.readers.any? { |b| cables.key?(b) || played.(b.__id__) }] }
          [watch, starting, branches.select { |n| read[n.owner_tee.__id__] }]
        end

        # Reads the first +offset+ frames of the span on the shared
        # branches of player +p+'s graph if it waited to start (see
        # #catch_up_waiting), so it starts reading them on its first frame.
        # They are read at the Tees' own rate (a branch pinned to an
        # oversample region's rate starts its resampler there).
        def catch_up_started(p, offset)
          catch_up_graph(p.input, offset)
        end

        # #catch_up_started for a master or bus chain starting +offset+
        # frames into its first buffer (see Master#render_master_chain_from).
        def catch_up_chain(c, offset)
          catch_up_graph(c.chain_graph, offset)
        end

        # Reads the shared branches of waiting graph +input+ for the
        # +offset+ frames before it starts inside a buffer.
        def catch_up_graph(input, offset)
          w = @waiting_graphs.delete(input) unless @waiting_graphs.empty?
          return unless w && offset > 0

          asleep_reads(w).each { |b|
            # (the node may run faster than the Session, inside `.oversample`)
            b.pass(offset, sample_rate)
          }
        end

        # Notes that player +p+ has left the Session's players (stopped,
        # replaced, or ended), so #read_kept_graphs can keep its graph in
        # step while it is kept for #resume or #undo.  Called on the
        # rendering thread or with @render_lock held.
        def note_retired(p)
          return unless p.read_to

          k = (@kept_graphs[p.input] ||= KeptGraph.new(p.input, p.read_to, nil))
          k.read_to = p.read_to
        end

        # Reads the branches of shared nodes (see #asleep_reads) of graphs
        # kept for #resume or #undo (stopped, replaced, or forgotten graphs
        # the undo list still holds) up to session frame +frame+ (the end
        # of the span), like sleeping players: a kept graph sharing a node
        # with a playing graph fell a whole CircularBuffer behind after a
        # second, and resuming it raised BranchBufferOverflow (fixes-9
        # reproduced it).  Each graph reads exactly the frames since it
        # stopped, so it comes back in step at any buffer size.  Graphs no
        # longer kept, or playing again, are dropped; a graph waiting to
        # start reads up to its first frame in #catch_up_kept.  Called once
        # per span after the players, on the rendering thread.
        def read_kept_graphs(frame)
          return if @kept_graphs.empty?

          kept = (@kept_scratch ||= {}.compare_by_identity) # (reused every span)
          kept.clear
          @mutex.synchronize {
            @stopped.each_value { |s| kept[s.input] = true }
            @players.each_value { |o| kept[o.input] = false if o.started }
          }
          undo_inputs.each { |i| kept[i] = true unless kept.key?(i) }
          @kept_graphs.select! { |input, _| kept[input] }

          @kept_graphs.each_value do |k|
            read_while_asleep(k, frame - k.read_to)
            k.read_to = frame
          rescue => e
            @kept_graphs.delete(k.input)
            raise if @raise_errors
            warn "A kept graph stopped keeping in step with an error: #{e.class}: #{e.message}"
          end
        end

        # Reads a kept graph's shared branches (see #read_kept_graphs) up to
        # player +p+'s first frame, +frame+, when +p+ plays it again
        # (#resume, #undo).
        def catch_up_kept(p, frame)
          k = @kept_graphs.delete(p.input) unless @kept_graphs.empty?
          p.read_to = frame
          return unless k

          read_while_asleep(p, frame - k.read_to)
        end

        # The mute/solo level a new player named +name+ starts at.
        def initial_strip_level(name)
          audible_unlocked?(name) ? 1.0 : 0.0
        end
      end
    end
  end
end
