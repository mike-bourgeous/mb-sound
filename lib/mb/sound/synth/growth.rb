module MB
  module Sound
    class Synth
      # The number of voices turned while the synth plays (`turn
      # :"lead/synth/voices", 12` under a held chord): voices join and leave,
      # and the ones that sound go on sample for sample.
      #
      # **Joining.**  New voices are built aside (#build_batch: the voice
      # block again, in the track's own context, its numbers on the track's
      # cells, its plan compiled), touching nothing that plays: what they read
      # of the playing graph, they read by branches that its Tees don't know
      # yet (Tee.parked).  Between two blocks they are taken in (#join_batch),
      # idle, so nothing fades.  Voice i has the seed it has in a synth built
      # with that many.
      #
      # **Leaving.**  A lower count stops notes at once (.stop_order), and
      # takes no more notes on the voices past it (Allocator#voices=).  Those go
      # once they are quiet and the count has rested (#let_voices_go).
      #
      # **When.**  A `turn` typed at the console builds first and lands with
      # the voices there (Knob#prepare_delivery), on the very frame it says.  A
      # count that comes as the synth plays (a fader, an LFO, `undo`, a scene)
      # finds them unbuilt: fewer voices are at once, more come LATENCY after the
      # turn (a fixed time, so that a take replays the same), built once the
      # count has rested REST or has moved for LONGEST.  A Session that doesn't
      # render in real time builds them there and then.
      module Growth
        # The most voices.
        MOST = 32

        # Seconds a turned count rests before its voices are built, at most
        # LONGEST after it asked for more than there are (an LFO never rests).
        REST = 0.08
        LONGEST = 0.5

        # Seconds from there to the new voices' first note, whatever the build
        # takes, and as many more for each voice it builds.  A build that is late
        # joins when it is done, and there a take's replay may differ: at 0.17
        # half of them were (4 voices took 40 to 441 ms, 24 up to 1.2 s, on a
        # laptop busy with other work, 2026-12-25).
        LATENCY = 0.3
        LATENCY_PER_VOICE = 0.04

        # A synth that hasn't rendered for this long (seconds of the clock) builds
        # nothing ahead: an older build that `undo` keeps.
        PREPARED_WITHIN = 5

        # Seconds a synth fades, at most, where a line typed again takes over.
        FADED = 0.02

        # Seconds the count rests before voices past it go.
        LEAVE = 2

        # Seconds between looks at the voices that only ring out.
        LOOK = 0.05

        # How many go in one block: letting go of 24 took 5 to 10 ms of it.
        LEAVE_AT_ONCE = 4

        # Which of the active voices +states+ (MIDI::Allocator::LaneStates) stop
        # first where there are more than the count: the oldest, those let go
        # of before those held (CI4 a; `->(_) { [] }` lets all ring, and only
        # new notes find fewer: CI4 b).
        def self.stop_order(states) = states.sort_by { |s| [s.state == :sounding ? 1 : 0, s.on_seq || -1] }

        # Whether voices whose block spread values over the count
        # (`per_voice(0.1..0.9)`) are built again for a new one: true, and the
        # new ones take the new notes while the old ones ring out (CI5 a); false
        # keeps the old ones, with new ones beside them.
        SPREAD_ANEW = true

        # Voices built aside for +target+ of them: the new ones (+fresh+, { place
        # => Voice }), their Tee branches (a Tee::Parking), the Notes nodes and
        # timeline nodes in them, and what #current? compares.
        # (+makers+: Synth#place_ports.)
        Batch = Data.define(:target, :fresh, :parking, :notes, :timeline, :made, :peers, :cables, :serial, :makers)

        # The count asked for (a knob's, before its voices are there), or
        # #voices.
        def wanted_voices = @wanted || voices

        # Why the number of voices can't be turned, or nil.
        def fixed_voices_reason
          return 'it plays one note at a time (voices: 1 in its line)' if mono?
          return 'it is in the voices of another synth' if @outer_branches
          return 'another synth is in its voices' if @voice_list[0].graph&.any?(Synth)
          nil
        end

        # For panels: the count, by its knob, where it turns.
        def param_info
          k = attached_cell(:voices) or return super
          super.merge(voices: GraphNode::Traversable.describe_param(k, k.spec.param&.range)).freeze
        end

        # Asks for +count+ voices (GraphNode::Declared: the setting's writer).
        # On the render thread it is noted, and #follow_count does it; a synth
        # that hasn't played has them when this returns.
        def ask_voices(count)
          count = count.round.clamp(1, MOST)
          return if @faded_at && @time_frames < @faded_at # (#handed_on)

          # (a line typed again: until it lands its knob has the count that plays,
          # and as it lands glides from there for a block.  One that hasn't
          # played has the count it was typed with, or where the knob goes)
          if !rendered? && (k = attached_cell(:voices)) && (to = k.cell&.next_written || k.latest_value).is_a?(Numeric)
            count = to.round.clamp(1, MOST)
          end
          # (asked, not had: a track's keys bring more voices than its knob says,
          # Allocator#open_reserve, and a turn from there glides from the knob's)
          return if count == @asked

          @asked = @wanted = count
          @wanted_moved = true
          return if rendered? || !@prepared || attached_cell(:voices)&.delivering? || held? # (not prepared yet: #prepare_lanes does it)

          @wanted = nil
          @wanted_moved = false
          grow_now(count)
        end

        # Its voices went on in another synth, which has the count from here:
        # this one only fades (or comes back later, by `undo`, with its own).
        def handed_on = @faded_at = @time_frames + FADED * @sample_rate

        # Turns to +count+ voices as a line does, and plays on with the block until
        # the old ones have left (Session::Warming's exercise: a synth of no track,
        # so no knob does it).
        def exercise_voices(count)
          prepare_setting(:voices, count)
          @asked = @wanted = count
          @wanted_moved = true
          12.times { yield }
        end

        # Builds what a turn to +count+ voices will need, before the turn (see
        # Knob#prepare_delivery).  On the thread that turns it.
        def prepare_setting(name, count)
          return unless name == :voices
          # (one built and not heard yet, `bg :x; turn ...` on one line, has them
          # too, if a Session has it to play: a line is tried out on a build of
          # its own, which never does)
          return unless rendered? ? rendered_lately?(PREPARED_WITHIN) : @prepared && @timeline_list

          count = count.round.clamp(1, MOST)
          @build_id += 1 # (what a thread is still building for an older turn isn't wanted now)
          @land_at = nil
          batch = Internal.yielding_to_render(@home&.session) { GCQuiet.during { build_batch(count) } } if missing(count).any?
          raise batch if batch.is_a?(Exception)
          have_batch(batch) if batch
        end

        private

        # +batch+ joins next, in place of any that waits.
        def have_batch(batch)
          old = @batch
          @batch = batch
          @unused << old if old.is_a?(Batch)
        end

        # True while no voice may join or leave: a line typed again waits for its
        # bar, and which voice goes on as which is settled (Session#carry_waits?).
        # The replacement has the count from its first block.
        def held? = !!@home&.session&.carry_waits?(@home.name)

        # The places among +count+ voices (and the spares) that need a new voice.
        def missing(count)
          target = count + @allocator.max_spares
          anew = SPREAD_ANEW && @voice_list.any?(&:spread)
          (0...target).reject { |i| (v = @voice_list[i]) && (!anew || v.built_for == target) }
        end

        # Builds the voices for +count+ and takes them in: only for a synth
        # that isn't rendering now, or a Session that waits for it.
        def grow_now(count)
          if missing(count).any?
            batch = build_batch(count)
            raise batch if batch.is_a?(Exception)
            join_batch(batch)
          end
          limit_voices(count)
        end

        # A Batch for +count+ voices, or the error their block raised.  One at a
        # time: the console and a fader may both ask.
        def build_batch(count) = @building.synchronize { build_voices(count) }

        def build_voices(count)
          target = count + @allocator.max_spares
          # (first: what joins or lands from here on isn't in it)
          serial = @joins
          cables = cables_now
          places = missing(count)
          fresh = made = notes = timeline = peers = makers = nil
          parking = GraphNode::Tee.parked {
            GraphNode::Tee.collect_branches {
              made = GraphNode::Tee.collecting
              building {
                fresh = places.to_h { |i| [i, Voice.new(MIDI::Allocator::Lane.new(@allocator, i), @outer)] }
                list = fresh.values
                comes(list, made)
                # (the block inside a call, as the first voices' ran inside the one
                # that made the synth: a library sound's own synth, `sq80(...)`,
                # noted no calls in it.  Run bare it noted them, and the new
                # voices read knobs of their own under other words.  One the
                # player typed notes its calls all the same: Recipe.wrap_block.
                # Only the block: what adopts the voices ran after the call)
                GraphNode::Recipe.quietly { list.each { |voice| build_voice(voice, @adds, target, &@voice_block) } }
                if (odd = list.find { |v| v.outputs.length > @channels })
                  raise ArgumentError, "voice #{odd.index + 1} has #{odd.outputs.length} channels, the others #{@channels}"
                end
                @home&.adopt_voices(self, list)
                peers, makers = prepare_voices(list)
                nodes = list.flat_map(&:graph).uniq(&:__id__).reject { |n| @voice_list.any? { |v| v.node_ids.key?(n.__id__) } }
                notes = nodes.grep(Notes::Node)
                timeline = nodes.grep(Sequence::TimelineNode)
              }
            }
          }
          Batch.new(target: target, fresh: fresh, parking: parking, notes: notes, timeline: timeline, made: made, peers: peers, cables: cables, serial: serial, makers: makers)
        rescue StandardError, ScriptError => e
          fresh&.each_value { |v| v.ports.each { |p| p.inlet.unclaim } }
          came(made)
          e
        end

        # Voices +list+ are being built, with Tee branches +made+: #came once they
        # have joined, or never will.  Several sets may be on their way, one
        # built while another waits.
        def comes(list, made) = @coming_lock.synchronize { @coming = [*@coming, [list, made]].freeze }
        def came(made) = @coming_lock.synchronize { @coming = @coming.reject { |_, m| m.equal?(made) }.freeze }

        # Runs the block as the track builds its sound (its knobs' names, its
        # Session).
        #
        # From the top, as its build ran, whoever asks: a turn on a playing synth
        # comes from there, but a set that loads, or a turn before the first
        # block, writes the setting inside a call (Declared#write_setting), where
        # adopting the voices noted nothing, and a folded sum got another name.
        def building(&block) = GraphNode::Recipe.from_top { GraphNode::Recipe.unlisted { @home ? @home.building_voices(&block) : yield } }

        # The live cables that a voice built now has: a Batch that has others is
        # built again (as one is that another has joined since: +serial+; or
        # where voices it counted on have left).
        def cables_now = @home&.cables_on(self)

        # Idle skipping and plans for the new voices +list+, as #prepare_lanes
        # and #setup_idle_skipping do for all of them.  Off the render thread.
        def prepare_voices(list)
          list.each do |voice|
            voice.roots = nil
            voice.building { prepare_skipping(voice.outputs, voice.notes) } if @skip_idle
          end
          graphs = list.to_h { |voice| [voice, lane_graph(voice.outputs)] }.compare_by_identity
          makers = place_ports(list, graphs, coming: [])
          list.each { |voice| read_graph(voice, graphs[voice]) }
          # (branches read by another of the new ones: until they are all in)
          peers = list.dup
          unread = unread_beside(peers)
          list.each do |voice|
            voice.building {
              attach_parts(voice, unread)
              voice.plan = install_plan(voice, unread)
            }
          end
          all = @voice_list + list
          shared = shared_ids(all)
          base = all.map { |voice| voice.node_ids && sleeps?(voice, shared) }
          base = Synth.prefer_lane_groups(base, all.map(&:graph), all.map(&:parts))
          list.each_with_index do |voice, i|
            voice.skippable_base = base[@voice_list.length + i]
            start_run(voice)
            note_idle_nodes(voice, shared)
          end
          list.each { |voice| voice.through = {} }
          list.each { |voice| keep_boundary(voice, find_boundary(voice, all)) }
          [peers, makers]
        end

        # Says of a branch whether nothing reads it, the new voices +peers+
        # counted.  (A method of its own: a plan keeps the Proc, and with it
        # every local where it was made.)
        def unread_beside(peers) = ->(b) { unread_branch?(b) && peers.none? { |v| v.node_ids.key?(b.__id__) } }

        # At the start of a block: does what a turned count asks (see the module).
        def follow_count
          drop_batch(@unused.pop) until @unused.empty?
          count = @wanted
          if @wanted_moved
            @wanted_moved = false
            @moved_at = @time_frames
            limit_voices(count) if count < voices # (at once, whatever is still to come)
          end
          held = held?
          let_retired_go if @retired && !held
          return (let_voices_go unless held) if count.nil?
          return counted(count) if @batch.nil? && @land_at.nil? && missing(count).empty?
          return if held

          if (batch = @batch)
            return if @land_at && @time_frames < @land_at

            @batch = @land_at = @asked_at = @peak = nil
            take_built(batch)
            return if @wanted.nil? # (#refused)
          end
          return if @land_at # (its thread is still at it)

          return counted(count) if missing(count).empty?

          limit_voices(MB::M.min(count, @voice_list.length - @allocator.max_spares)) # (those there are)
          ask_builder(count)
        end

        # The count is there: nothing more to build.
        def counted(count)
          limit_voices(count)
          @wanted = @asked_at = @peak = nil
        end

        # Has voices built for +count+ once it has rested, or for the most asked
        # for since, if it goes on moving.
        def ask_builder(count)
          @asked_at ||= @time_frames
          @peak = MB::M.max(@peak || count, count)
          rested = @time_frames - @moved_at >= REST * @sample_rate
          return unless rested || (@time_frames - @asked_at >= LONGEST * @sample_rate && @peak + @allocator.max_spares > @voice_list.length)

          count = @peak unless rested
          @land_at = @time_frames + ((LATENCY + LATENCY_PER_VOICE * missing(count).length) * @sample_rate).round
          build_aside(count)
        end

        # Builds the voices for +count+: on a thread of their own while a
        # Session renders in real time, else here (they wait for @land_at all the
        # same, so a take plays the same notes on the same voices), or where time
        # stands still for them (a NullOutput's virtual clock runs ahead of any
        # thread).
        def build_aside(count)
          session = @home&.session
          out = session&.instance_variable_get(:@output)
          return have_batch(build_batch(count)) if Plan.deferral&.mode != :thread || (out.is_a?(NullOutput) && out.virtual?)

          id = @build_id += 1
          thread = Thread.new {
            batch = Internal.yielding_to_render(session) { GCQuiet.during { build_batch(count) } }
            if id == @build_id then have_batch(batch)
            elsif batch.is_a?(Batch) then @unused << batch
            end
          }
          thread.name = 'MB::Sound::Synth voices'
          thread.priority = Plan::Worker::THREAD_PRIORITY
        end

        # Takes in what #build_aside built.
        def take_built(batch)
          return refused(batch) if batch.is_a?(Exception)
          return join_batch(batch) if batch.cables == cables_now && batch.serial == @joins && (0...batch.target).all? { |i| batch.fresh.key?(i) || @voice_list[i] }

          drop_batch(batch) # (a cable landed or left meanwhile: once more, with it)
        end

        # The voices couldn't be built: the old count plays on.
        def refused(error)
          @wanted = nil
          # (said, not raised, in a script too: raised here it stops the player)
          warn "#{@home ? "#{@home.name.inspect}: " : ''}no new voices, #{voices} play on: #{error.message}"
        end

        # Takes the voices of +batch+ in.  Between blocks, or before the first.
        # The voices are in the order of their places, and those past the count
        # after them (another voice in the place of one whose values were
        # spread over another count).
        def join_batch(batch)
          now = stream_time
          kept = @voice_list.reject { |v| batch.fresh.key?(v.index) || v.index >= batch.target }
          past = @voice_list - kept
          gone = past.select { |v| over?(v) }.first(LEAVE_AT_ONCE)
          past -= gone
          kept = kept.to_h { |v| [v.index, v] }
          list = Array.new(batch.target) { |i| batch.fresh[i] || kept[i] }
          batch.notes.each { |n| n.begin_at(now) }
          batch.parking.take_in
          fresh = batch.fresh.values
          fresh.each { |v|
            v.run.reset(@skip_position)
            v.made = batch.made
            join_ports(v)
          }
          past.each { |v| v.retired = true if v.index < batch.target }
          @retired = past.any?(&:retired)
          @built_branches = [*@built_branches, batch.made].freeze
          @allocator.arrange((list + past).map(&:lane), fresh.map(&:lane))
          have(list + past)
          let_go(gone) unless gone.empty?
          batch.peers.clear
          came(batch.made)
          resettle(batch.makers)
          start_timeline(batch.timeline)
          @joins += 1
        end

        # The voices are +list+ from here on.
        def have(list)
          list.each_with_index { |v, i| v.index = i }
          @voice_list = list.freeze
          @lane_data = @joined_data = nil
          @lanes_holding = nil
          if @planned
            all = plans.freeze
            all.each { |p| p&.batch = self }
            @shared_inputs = all.any? ? Plan::SharedInputs.new(all) : nil
            if @lane_groups
              @lane_groups.groups.each(&:dissolve)
              @lane_groups = Plan::LaneGroups.new(all)
            end
            update_skippable
          end
          GraphNode.structure_changed(self, only: true)
        end

        # Voices +makers+ made something that a new voice reads too (`x ||= dust(3)`
        # in the block): it is the synth's from here on, and they read it through
        # Ports.
        def resettle(makers)
          makers = makers.select { |v| @voice_list.include?(v) }
          return if makers.empty?

          graphs = @voice_list.to_h { |voice| [voice, rest_graph(voice)] }.compare_by_identity
          place_ports(@voice_list, graphs)
          shared = shared_ids(@voice_list)
          makers.each do |voice|
            read_graph(voice)
            note_idle_nodes(voice, shared, slept: voice.slept)
            voice.through = {}
            keep_boundary(voice, find_boundary(voice, @voice_list))
          end
        end

        # Has the timeline nodes +nodes+ of new voices go on with those that
        # play: from here, launched where they were, and with every seek and
        # tempo change (the Session has them all in one list, #timeline_list).
        def start_timeline(nodes)
          return if nodes.empty? || @timeline_list.nil?

          like = @timeline_list.find(&:timeline_launch)
          tween = @timeline_list.find { |n| n.is_a?(Sequence::Tween) && n.began }
          @timeline_list.concat(nodes)
          span = Thread.current[:mb_sound_span]
          return unless like && span&.pos

          nodes.each { |n| n.carry_adopt(tween) if tween && n.is_a?(Sequence::Tween) }
          nodes.each { |n| n.start_at(span.pos, origin: like.timeline_origin, launch: like.timeline_launch, transport: like.transport) }
        end

        # At most +count+ voices play from now on.
        def limit_voices(count)
          return if count == voices

          @allocator.limit(count) { |states| Growth.stop_order(states) }
          @left_at = @time_frames
        end

        # Voices past the count go, once they are quiet and the count rests.
        def let_voices_go
          keep = voices + @allocator.max_spares + @allocator.reserve
          return if @voice_list.length <= keep || @left_at.nil? || @time_frames < @left_at + LEAVE * @sample_rate

          gone = @voice_list.drop(keep).select { |v| over?(v) }
          # (the rest at the next block, or once they may be over)
          return @left_at = @time_frames - (LEAVE - 0.5) * @sample_rate if gone.empty?

          leave(gone.first(LEAVE_AT_ONCE))
        end

        # Those that only ring out go as soon as they are quiet, whatever else is
        # being built: a fader that kept moving left 69 of them for a count of
        # 4, and the longer a block took, the longer the next voices did.
        def let_retired_go
          return if @time_frames < (@look_at || 0)

          list = @voice_list.select(&:retired)
          gone = list.select { |v| over?(v) }
          # (more at the next block while some are quiet)
          @look_at = @time_frames + LOOK * @sample_rate if gone.length <= LEAVE_AT_ONCE
          @retired = list.length > MB::M.min(gone.length, LEAVE_AT_ONCE)
          leave(gone.first(LEAVE_AT_ONCE)) unless gone.empty?
        end

        def leave(gone)
          stay = @voice_list - gone
          catch_up_sleepers
          @allocator.arrange(stay.map(&:lane))
          have(stay)
          let_go(gone)
        end

        # True if nothing of +voice+, which gets no more notes, sounds.
        def over?(voice)
          state = @allocator.lane_state(voice.index)
          state.state != :sounding && voice.quiet && voice.notes.voice_idle? && (voice.skipping || voice.done || !voice.skippable) &&
            voice.lane.first_pending_time(stream_time, @allocator.read_to).nil? && (voice.skipping || NodeTraits.all_idle?(NodeTraits.idle_checked(voice.graph)))
        end

        # The plans, branches, and followers of voices +gone+.
        def let_go(gone)
          Plan.changes_as(:branch) {
            gone.each do |voice|
              if (plan = voice.plan)
                plan.uninstall
                plan.shared = plan.batch = nil # (what it shared with the others leads to every voice since)
              end
              rest_graph(voice).each { |n| n.destroy if n.is_a?(GraphNode::Tee::Branch) && n.reader && read_elsewhere?(voice, n) && !voice.outside?(n) }
              voice.close_ports
            end
          }
          # (what follows a cable on a node that all voices read goes on with the others)
          shared = gone.flat_map { |v| v.followers.to_a }.select { |n| @voice_list.any? { |v| v.node_ids.key?(n.__id__) } }
          @voice_list[0].followers = [*@voice_list[0].followers, *shared].uniq(&:__id__) unless shared.empty?
          first, *more = @built_branches
          @built_branches = [first, *more.select { |m| @voice_list.any? { |v| v.made.equal?(m) } }].freeze unless more.empty?
          @home&.forget_lanes(gone.map(&:lane))
          return unless @timeline_list

          nodes = gone.flat_map { |v| v.graph.grep(Sequence::TimelineNode) }
          @timeline_list.reject! { |n| nodes.any? { |x| x.equal?(n) } && @voice_list.none? { |v| v.node_ids.key?(n.__id__) } } unless nodes.empty?
        end

        # Lets go of a Batch that never joined, with what its cables hold in it.
        # On the render thread.
        def drop_batch(batch)
          @home&.forget_lanes(batch.fresh.values.map(&:lane))
          batch.parking.branches.each(&:destroy)
          batch.fresh.each_value { |v| v.ports.each { |p| p.inlet.unclaim } }
          came(batch.made)
        end
      end
    end
  end
end
