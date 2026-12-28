module MB
  module Sound
    class Session
      # Undo and redo for a Session's changes (see Changes): every console
      # command (#bg, #stop, #swap, #resume, #master, #mute, scene launches,
      # ...) is one undo step, and undoing it launches the state from before
      # it, at the next bar by default (+on: :now+ for right away; a step
      # that only turned knobs lands at once).  Undo is
      # itself a change, so it is logged, quantized, and redoable.
      #
      # A step whose changes haven't landed yet is cancelled instead (right
      # away).
      #
      # Undo of a replaced or stopped graph brings back the same graph
      # object, so its node state is stale, as with #resume.  The undo and
      # redo lists keep at most UNDO_LIMIT steps, and drop the oldest steps
      # when they hold more than RETIRED_GRAPH_LIMIT graphs that are no
      # longer playing or resumable (graphs can be large).
      module Undo
        # The most undo steps kept (and redo steps).
        UNDO_LIMIT = 64

        # The most retired graphs (no longer playing or stopped for
        # #resume) the undo and redo lists may keep alive.
        RETIRED_GRAPH_LIMIT = 8

        # The state of one player name around a change: the current Player
        # (nil if not playing), the stopped Player kept for #resume, the clip
        # each clip source plays (or will play), and the mute/solo flags.
        PlayerState = Struct.new(:player, :stopped, :clips, :muted, :soloed, keyword_init: true)

        # The master effects around a change: the chain's block (nil for
        # bypass or a preset alone), mastering preset (nil for none), and
        # description.
        MasterState = Struct.new(:block, :description, :preset, :sound, :builds, keyword_init: true)

        # Every mute and solo flag around a change to all of them (subject
        # :strip, e.g. `solo` with no names).
        StripState = Struct.new(:muted, :soloed, keyword_init: true)

        # Undo subject of a player name's changes (#bg, #stop, #swap, ...):
        # its PlayerState.
        PlayerSubject = Data.define(:name)

        # The undo group of a running command (see #command, Context#command):
        # its Session, the changes it made, Set-level extras
        # ([participant, before, after]), and the queued changes of earlier
        # commands it cancelled (+cancelled+: a redefinition superseding a
        # queued one, a stop dropping a queued start; see
        # #note_command_cancel), which undoing it issues again.
        CommandGroup = Struct.new(:session, :changes, :extras, :warm_hold, :cancelled) do
          def initialize(session)
            super(session, [], [], nil, [])
          end
        end

        # A graph a cancelled change would have started (see
        # #restore_superseded), standing in for a Player in a PlayerState.
        # +entry+ is that of the player it would have replaced (Session::Player).
        PendingGraph = Data.define(:input, :description, :timeline_nodes, :container, :entry) do
          # (a rebuild of a track: in the mix, never a `play` beside it; Aside)
          def aside = nil
        end

        # How undo snapshots and restores one subject type: +snapshot+ and
        # +restore+ name Session methods, called as
        # `snapshot(subject)` (returns the state) and
        # `restore(subject, original_change, time)` (issues the change that
        # puts the state back; see #restore_change).
        SubjectKind = Data.define(:type, :snapshot, :restore)

        # A Session method `(change) -> subject or nil` that claims changes
        # for its subject type before the Symbol and player lookups (see
        # #snapshot_subject), tried in +order+.
        Claim = Data.define(:name, :order)

        @subject_kinds = {}
        @symbol_subjects = {}
        @claims = [].freeze

        # Undo subjects (session-core-1, design/notes/arrangement.md,
        # "Undo"): each module owning an undoable kind of state registers
        # its subject type here, next to the methods that snapshot and
        # restore it, so Undo dispatches through this table instead of
        # super chains (include order doesn't matter).  +symbol+ maps
        # changes whose subject is that Symbol (e.g. :master) to the
        # subject +type+.new.
        def self.subject(type, snapshot:, restore:, symbol: nil)
          raise ArgumentError, "#{type} is already an undo subject" if @subject_kinds.key?(type)
          @subject_kinds[type] = SubjectKind.new(type: type, snapshot: snapshot, restore: restore)
          @symbol_subjects[symbol] = type.new if symbol
        end

        # Registers +method+ as a claim (see Claim).
        def self.claim(method, order:)
          @claims = (@claims + [Claim.new(name: method, order: order)]).sort_by(&:order).freeze
        end

        # The registered SubjectKind of +subject+.
        def self.subject_kind(subject)
          @subject_kinds.fetch(subject.class) { raise ArgumentError, "Not an undo subject: #{subject.inspect}" }
        end

        # The registered subject for change subject +name+ if it is one of
        # the registered Symbols, else nil.
        def self.symbol_subject(name)
          name.is_a?(Symbol) ? @symbol_subjects[name] : nil
        end

        # The claims in order.
        def self.claims
          @claims
        end

        # The registered subject types (for specs).
        def self.subject_types
          @subject_kinds.keys
        end

        subject PlayerSubject, snapshot: :player_undo_snapshot, restore: :restore_player_change

        # One undo step: the changes one command made (see Changes::Change),
        # Set-level state around it (+extras+: [participant, before, after]
        # triples), and +cancelled+ changes: queued changes the step
        # cancelled (a step that undid queued changes, a `cancel queued:`,
        # or a command that superseded or dropped queued changes of earlier
        # commands), which reverting the step issues again.  +audition+ is true
        # for the steps a foreground `play` makes (see #note_audition).  +waited+
        # is true for one that puts back a line `undo` took back, which was no
        # step (LaterLines); +order+ is its place among what was typed.  +flip+ is what a
        # COMPARE of two versions left heard (Versions::Flip).  +typed+ is the place of the
        # repeating block that made it, if one did.
        Step = Struct.new(:label, :changes, :extras, :cancelled, :line, :audition, :waited, :order, :flip, :typed, keyword_init: true) do
          # The label and where the step's changes land, e.g. "go :drop
          # lands 9:1".
          def to_s
            stamps = changes.map { |c| c.lands || c.entry&.lands }.compact
            where = stamps.empty? ? '' : " lands #{stamps.min_by { |st| st.pos || 0 }}"
            where = ' (cancelled)' if stamps.empty? && (cancelled || waited)
            "#{label}#{where}"
          end

          def inspect
            "#<#{self}>"
          end

          def pretty_print(q)
            q.text(inspect)
          end
        end

        # The undo steps, oldest first.
        def undo_steps
          @undo_lock.synchronize { @undo_stack.dup }
        end

        # What `changes` lists: the undo steps, and after them the lines and
        # blocks (`every`, `at_bar`) that wait for their bar, which `undo` takes back too.
        def undo_list
          undo_steps + (later_lines + typed_blocks).sort_by(&:seq).map { |l| Step.new(label: l.is_a?(LaterLines::Line) ? "#{l.label} lands #{l.lands}" : l.to_s, changes: [], extras: []) }
        end

        # The redo steps, most recently undone last.
        def redo_steps
          @undo_lock.synchronize { @redo_stack.dup }
        end

        # Undoes the last undo step (or the last +count+), landing at the
        # launch point (+on:+, +in:+, +at:+; see LaunchPoint; the next bar
        # by default, +on: :now+ for right away; at once by default for a
        # step that only turned knobs, see #knob_step?).
        # Returns the steps that redo them (whose labels say what was undone
        # and where it lands), or nil if there is nothing to undo.
        def undo(count = 1, at: nil, on: nil, in: nil, start_time: nil)
          point = LaunchPoint.of(binding) or return nil
          shift_steps(@undo_stack, @redo_stack, 'undo', count, point, start_time).tap { @arrangement&.sync_copies; @arrangement&.sync_arms; @arrangement&.restart_lent }
        end

        # Redoes the last undone step (or the last +count+).  See #undo.
        def redo(count = 1, at: nil, on: nil, in: nil, start_time: nil)
          point = LaunchPoint.of(binding) or return nil
          shift_steps(@redo_stack, @undo_stack, 'redo', count, point, start_time).tap { @arrangement&.sync_copies; @arrangement&.sync_arms; @arrangement&.restart_lent }
        end

        # Runs the block as one undoable command labeled +label+: every
        # change made inside it (on this thread, to this session) becomes
        # one undo step.  Nested commands join the outer one.  Returns the
        # block's value and the changes made, as [value, changes].
        #
        # Copies of tracks (armed monitors, cue copies) are rebuilt at the
        # end, inside the step, when the command changed what their tracks
        # build from
        # (Arrangement::BuildCopies#sync_copies).
        def command(label)
          group = Session.context&.command
          return [yield, nil] if group && group.session.equal?(self)

          group = CommandGroup.new(self)
          value = Session.with_context_fields(command: group) { yield.tap { @arrangement&.sync_copies } }

          unless group.changes.empty? && group.extras.empty? && group.cancelled.empty?
            push_step(label, group.changes, group.extras, cancelled: group.cancelled.empty? ? nil : group.cancelled)
          end
          @arrangement&.sync_arms # (arm states follow the monitors' players; see Arrangement::Arm)
          [value, group.changes]
        end

        # Runs the block as #command does, but keeps no undo step (a deck's
        # slides: Stage::Show).  Returns [the block's value, the changes].
        def unkept_command
          group = Session.context&.command
          return [yield, group.changes] if group && group.session.equal?(self)

          group = CommandGroup.new(self)
          value = Session.with_context_fields(command: group) { yield.tap { @arrangement&.sync_copies } }
          @arrangement&.sync_arms
          [value, group.changes]
        end

        # Records Set-level state around the current command (see #command)
        # for undo: +participant+ must respond to #restore_undo_state(state).
        def note_undo_extra(participant, before, after)
          group = Session.context&.command
          return unless group && group.session.equal?(self)

          existing = group.extras.find { |p, _, _| p.equal?(participant) }
          if existing
            existing[2] = after
          else
            group.extras << [participant, before, after]
          end
        end

        # Adds the undo step of a foreground `play` that a take's replay
        # steps aside for: nothing changed, but an `undo` typed after it live
        # took the audition back, so the replay's does too, not the step
        # before it.
        def note_audition(label)
          Session.with_context_fields(audition: true) { push_step(label, [], []) }
        end

        # The Player objects held by the undo and redo lists that are no
        # longer playing or resumable (for memory measurements).
        def retired_graphs
          live = live_inputs
          @undo_lock.synchronize { retired_inputs(@undo_stack + @redo_stack, live) }
        end

        private

        # Records that the running command (see #command) cancelled queued
        # change +c+ (a carrying rebuild superseded by a newer one, a start
        # dropped by a stop for now; see Session#add, #remove), so undoing
        # the command issues it again: undo steps back exactly one command
        # (the maintainer, 2026-11-22: "Having undo step back only one step
        # seems ideal"), also to a definition that was queued but never got
        # to play.  A change the command itself made is just dropped from
        # its step.  Called with @render_lock held.
        def note_command_cancel(c)
          group = Session.context&.command
          return unless group && group.session.equal?(self)

          if (i = group.changes.index { |g| g.equal?(c) })
            group.changes.delete_at(i)
          else
            group.cancelled << c
          end
        end

        def init_undo
          @undo_stack = []
          @redo_stack = []
          @undo_lock = Mutex.new
          @undo_inputs = [].freeze
          @undo_waiting = [].freeze
          init_versions
        end

        # Graph inputs the undo and redo lists hold (playing, kept for
        # #resume, or retired), for Strip#read_kept_graphs.  Updated by
        # #prune_steps after every change to the lists.
        def undo_inputs
          @undo_inputs
        end

        # Graphs that cancelled changes held by the undo and redo lists
        # would start (a superseded redefinition's, a start a stop dropped,
        # one an undo cancelled), which undo or redo may issue again or
        # restore (see #revert_step): Strip#catch_up_waiting keeps them in
        # step with shared nodes like graphs waiting in the queue, so they
        # can start after more than a second.  Updated by #prune_steps.
        def undo_waiting_graphs
          @undo_waiting
        end

        # Adds a command's changes as an undo step and clears the redo list.
        def push_step(label, changes, extras, cancelled: nil)
          source = changes.first&.entry&.source
          return if source == :undo

          @undo_lock.synchronize {
            @undo_stack << Step.new(label: label, changes: changes, extras: extras, cancelled: cancelled, line: changes.first&.entry&.line, audition: Session.context&.audition,
                                    order: @journal.last_seq, typed: (Session.context.typed if Session.context&.repeats))
            @redo_stack.clear unless landing_line? # (nobody typed anything then)
          }
          prune_steps
        end

        # Drops the oldest steps beyond UNDO_LIMIT or RETIRED_GRAPH_LIMIT, never
        # the newest, whatever it holds (an `outro` that canceled nine parts).
        def prune_steps
          live = live_inputs
          @undo_lock.synchronize {
            [@undo_stack, @redo_stack].each do |stack|
              stack.shift while stack.length > UNDO_LIMIT
            end
            newest = [@redo_stack.last, @undo_stack.last].compact.max_by { |st| st.order || 0 }
            limit = MB::M.max(RETIRED_GRAPH_LIMIT, retired_inputs([newest].compact, live).length)
            while retired_inputs(@undo_stack + @redo_stack, live).length > limit
              stack = [@undo_stack, @redo_stack].find { |l| !l.empty? && !l.first.equal?(newest) } or break
              stack.shift
            end
            @undo_inputs = held_inputs(@undo_stack + @redo_stack).freeze
            @undo_waiting = cancelled_graphs(@undo_stack + @redo_stack).freeze
          }
          prune_versions
        end

        # Inputs of graphs that play on (not being replaced or stopped) or
        # are kept for #resume.
        def live_inputs
          @mutex.synchronize { (@players.values.select(&:current?) + @stopped.values).map(&:input) }
        end

        # Distinct graph inputs held by +steps+' snapshots that aren't in
        # +live+.
        def retired_inputs(steps, live)
          held_inputs(steps).reject { |i| live.any? { |l| l.equal?(i) } }
        end

        # Distinct graph inputs held by +steps+' snapshots, cancelled changes,
        # and starts that waited (Change#waiting).
        def held_inputs(steps)
          (steps.flat_map { |s|
            (s.changes + (s.cancelled || [])).flat_map { |c| [c.before, c.after, c.base, *c.waiting] }
              .flat_map { |st| st.is_a?(PlayerState) ? [st.player&.input, st.stopped&.input] : st.is_a?(Changes::Change) ? [st.graph] : [] }
          } + cancelled_graphs(steps)).compact.uniq(&:__id__)
        end

        # Distinct graphs that +steps+' cancelled changes would start (not
        # yet issued again).
        def cancelled_graphs(steps)
          steps.flat_map { |s| s.cancelled ? s.cancelled.map { |c| c.reissued ? nil : c.graph } : [] }.compact.uniq(&:__id__)
        end

        # Pops up to +count+ steps from +from+, launches the state from
        # before each one (cancelling changes that haven't landed), and
        # pushes the steps that do the reverse onto +to+.  An `undo` first takes
        # back a line or a block that waits for its bar, if that was typed last
        # (LaterLines, #typed_blocks).
        def shift_steps(from, to, verb, count, at, start_time)
          reverses = []
          count.times do
            undoes = from.equal?(@undo_stack)
            if undoes && (l = last_typed_line)
              reverse = Step.new(label: "undo #{l.label}", changes: [], extras: [[Cancels::Step.new(self, [l].select(&:take_out)), true, false]], waited: true, line: Take.current_line_id)
              @undo_lock.synchronize { to << reverse }
              reverses << reverse
              next
            end
            sink_left_turns if undoes
            step = @undo_lock.synchronize { from.pop }
            break if step.nil?

            reverse = revert_step(step, verb, at, start_time)
            reverse.order = @journal.last_seq
            # (a line that waits again is no undo step)
            @undo_lock.synchronize { to << reverse } unless step.waited
            reverses << reverse
          end
          prune_steps
          reverses.empty? ? nil : reverses
        end

        # The line or block that waits and was typed after everything the undo list
        # has, or nil.  What an `every` did has the place where the `every` was typed,
        # so it can be stopped while it plays; what a block with one bar did is as new
        # as its bar, so in a song pasted into the console `undo` takes back what was
        # heard last, not the bars to come.  Where the newest step is an `every`'s that still runs, it
        # is that `every`.  In a scheduled block, none is.
        def last_typed_line
          return nil if Session.context&.source == :schedule
          l = (later_lines + typed_blocks).max_by(&:seq) or return nil
          newest = @undo_lock.synchronize do
            return l if @undo_stack.all? { |st| st.typed ? st.typed <= l.seq : (st.order || 0) < l.seq }
            @undo_stack.last.typed
          end
          newest && typed_blocks.find { |b| b.seq == newest }
        end

        # The blocks that wait and that somebody typed (`every`, `at_bar`, `after`,
        # `at_marker`), as handles.
        def typed_blocks = scheduled.select(&:seq) + markers.waits.select(&:seq)

        # Puts the turns and cable edits at the top of the undo list that were made
        # on a sound which has left since (a fader moved while another instrument
        # waited for its bar) below the step that replaced it.  So `undo` brings that sound
        # back as the hands left it, his answer of 2026-12-21, and the next one
        # takes the turn back; in the order they were made, the first `undo`
        # changed a sound nobody heard.  While the other one still waits, the
        # turn is the last thing heard, and goes first.
        def sink_left_turns
          turned = @undo_lock.synchronize { @undo_stack.reverse_each.take_while { |st| left_turn_of(st) }.reverse }
          turned.each do |st|
            sound = left_turn_of(st)
            @undo_lock.synchronize {
              i = @undo_stack.rindex { |x| x.extras.any? { |p, before, _| p.is_a?(Sounds::NewestStep) && before.equal?(sound) } } or next
              at = @undo_stack.index { |x| x.equal?(st) }
              @undo_stack.insert(i, @undo_stack.delete_at(at)) if at && i < at
            }
          end
        end

        # The sound whose knobs +step+ turned, wired, or muted, and nothing else,
        # if it has left (Sounds#left_knob?); else nil.
        def left_turn_of(step)
          return nil if step.changes.empty? || step.cancelled&.any?
          sound = step.changes[0].knob&.sound or return nil
          return nil unless step.changes.all? { |c| c.knob&.sound.equal?(sound) && left_knob?(c.knob) }
          sound if step.extras.all? { |p, _, _|
            case p
            when Knobs::KnobDrop then p.sounds.each_value.all? { |l| l.any? { |c| c.equal?(sound) } }
            else p.is_a?(SoundEdits::KeptAmount) || p.equal?(sound.sound_step)
            end
          }
        end

        # Reverts one step (see #shift_steps).  Returns the step that would
        # revert this revert.
        #
        # One step back, always (undo-one-step-1; the maintainer,
        # 2026-11-22: "Having undo step back only one step seems ideal"):
        # the step's changes that landed restore their subjects from their
        # +before+ snapshots, those still waiting are cancelled, and the
        # queued changes of earlier commands the step cancelled (see
        # #note_command_cancel) are issued again, after the restores.  A
        # redefinition that superseded a queued one (Session#add) thus
        # steps back to that queued definition, whether or not it got to
        # play: re-queued while the newer one hadn't landed (still carrying
        # from the graph playing), else its graph restored in place of the
        # snapshot (#restore_superseded).  Before, undo restored what was
        # playing when the undone line ran, so lines faster than their
        # landings undid several redefinitions at once.
        def revert_step(step, verb, at, start_time)
          return revert_changes(step, verb, at, start_time) unless step.audition
          Session.with_context_fields(audition: true) { revert_changes(step, verb, at, start_time) }
        end

        def revert_changes(step, verb, at, start_time)
          # Changes count as landed by the logical time (see #now), so a take
          # replaying lines ahead of time undoes the same way as live.  A
          # change issued again by an earlier undo or redo is reverted as
          # that issue.  A cancelled carrying rebuild (superseded by a later
          # command, or cancelled by an undo or a stop) restores the state
          # it would have replaced (Change#base), as if it had landed.
          logical_now = now
          landed, waiting = @render_lock.synchronize {
            live = step.changes.map { |c| current_issue(c) }
            live.select! { |c| c.entry&.status != :cancelled || (c.before ||= c.base) }
            # (a cable refused at its bar, or unwired by another line before
            # it, changed nothing: the one that has its name is another line's)
            live.reject! { |c| cable_change?(c) && c.lands && (c.failed || c.before == c.after) }
            # (one that a warm-up holds past its bar hasn't landed)
            l, w = live.partition { |c| c.lands || c.entry&.status == :cancelled || c.time.nil? || (c.time <= logical_now && !warm_held?(c) && !behind_later?(c, logical_now)) }
            cancel_changes(*w)
            [l, w]
          }
          # (the launch point: restores land there, and changes issued again
          # whose own time has passed)
          point = nil
          # (a step of knob changes alone, a turn, a recall, an xfade,
          # lands at once unless the undo names its point: the hands may
          # have moved the knob since, and a bar later the undo would land
          # over them; knobs M3b item 9, his answer of 2026-12-19.
          # Structural steps keep the bar.)
          # (so does one whose changes are all of a sound's numbers and cables
          # while nothing plays, a stopped track's block typed again, or
          # `revert`: no bar is coming, and the set saved meanwhile held the
          # undone sound's numbers; and one of sends, routes, buses, and mutes:
          # only what starts or stops a sound waits for a bar then, which its
          # start brings)
          default = knob_step?(step) || (idle? && step.changes.none? { |c| snapshot_subject(c).is_a?(PlayerSubject) }) ? :now : :bar
          point_time = -> { point ||= start_time ? start_time.to_r : launch_time(at, [], default: default) }
          # (what a track's line did at once, its level: and pan:, comes back at
          # once where nothing else of it was heard: the rest still waits for
          # its bar, or the track plays a graph, or doesn't play)
          at_once = !start_time && landed.any? && landed.all? { |c| knob_change?(c) } &&
            (waiting.any? || step.extras.any? { |p, before, after| p.equal?(@arrangement) && p.unheard_line?(before, after) })
          time = if at_once then launch_time(at, [], default: :now)
                 elsif landed.any? || start_time then point_time.call
                 end

          restores = []
          reissues = issued_again(step)
          Session.with_perform(source: :undo) do
            # The newest carrying rebuild (a redefinition) the step
            # superseded, for each player name
            superseded = reissues.select { |c| carrying_rebuild?(c) }.group_by { |c| snapshot_subject(c) }
              .select { |subject, _| subject.is_a?(PlayerSubject) }.transform_values { |list| list.max_by(&:seq) }
            bring_back = lambda { |subject, k, list, t|
              reissues.reject! { |c| Changes::START_KINDS.include?(c.kind) && c.seq <= k.seq && snapshot_subject(c) == subject }
              restores << restore_superseded(subject, k, list, t)
            }

            # (cables last: a take saved before their undo was a change of
            # its own has the others' landings in this order)
            landed.select { |c| snapshot?(c) }.sort_by.with_index { |c, i| [cable_change?(c) ? 1 : 0, i] }.group_by { |c| snapshot_subject(c) }.each do |subject, list|
              first = list.min_by(&:seq)
              first.through = list.max_by(&:seq) if cable_change?(first)
              if (k = superseded.delete(subject))
                # (the newer definition landed: its graph replaced the one
                # the superseded rebuild would carry from)
                bring_back.call(subject, k, list, time)
              else
                restores << restore_change(subject, list, time)
              end
            end

            # A superseded rebuild is queued again where the graph it
            # carries from still plays (the newer definition never landed),
            # else its graph comes back in place of what plays
            superseded.each do |subject, k|
              bring_back.call(subject, k, [], point_time.call) unless carry_base_playing?(subject.name, k)
            end

            # Changes cancelled by the step (or undone by cancelling them)
            # are issued again, after the restores (a queued change lands
            # on the state from before the step)
            reissues.each do |c|
              restores << reissue_change(c, c.time && c.time > now ? c.time : point_time.call)
            end
          end

          extras = step.extras.map { |participant, before, after|
            participant.restore_undo_state(before)
            [participant, after, before]
          }

          label = step.label.start_with?("#{verb == 'undo' ? 'redo' : 'undo'} ") ? step.label.sub(/\A\w+ /, '') : "#{verb} #{step.label}"
          Step.new(label: label, changes: restores, extras: extras, cancelled: waiting.empty? ? nil : waiting, line: Take.current_line_id, audition: step.audition, flip: step.flip)
        end

        # True if +step+ changes knobs and their cables and nothing else
        # (turns, `wire` and `snap` lines, and their undos; no Set-level extras but an
        # amount's, no cancelled changes of other commands): #revert_step
        # lands it at once by default.
        def knob_step?(step)
          !step.changes.empty? && step.extras.all? { |participant, before, after| amount_extra?(participant, before, after) } &&
            (step.cancelled.nil? || step.cancelled.empty?) && step.changes.all? { |c| knob_change?(c) || cable_change?(c) || snap_change?(c) }
        end

        # True for what a `wire` or `unwire` line notes of its amount's knob:
        # an earlier one's number, or that the line made it or took it out;
        # and for the set's own knob that a `link` makes (:bright), whose undo
        # waited for the bar and landed over that of the link before it.
        def amount_extra?(participant, before, after)
          participant.is_a?(SoundEdits::KeptAmount) ||
            (participant.is_a?(Knobs::KnobDrop) && [*before.values, *after.values].compact.all? { |k| k.cable_amount || k.sound.nil? })
        end

        # True if queued change +c+ follows one that lands after +now+: in a take's
        # replay the start that a warm-up held past its bar waits by its landing,
        # with no hold, and what followed it live has its own time still.
        def behind_later?(c, now)
          f = c.follows
          !f.nil? && @changes.any? { |x| x.equal?(f) } && ((!f.time.nil? && f.time > now) || behind_later?(f, now))
        end

        # What sounds from a strike on, not as long as its note: striking it again
        # in the middle of a note would be heard as a note that isn't there.
        STRUCK = [GraphNode::FeedbackLoop, GraphNode::Resonator, GraphNode::SamplerVoice, GraphNode::Grains].freeze

        # (a feedback loop after the voices is an echo of theirs, a delay's or a
        # tape's: `fx :lead` with one, undone and redone in a held chord, was
        # silent until the next note)
        def struck?(input)
          nodes = graph_node_set(input, GraphNode.structure_changes)[0]
          held = nodes.select { |n| STRUCK.any? { |k| k === n } }
          return held.any? if held.none?(GraphNode::FeedbackLoop) || held.any? { |n| !n.is_a?(GraphNode::FeedbackLoop) }
          synths = nodes.grep(Synth)
          synths.empty? || synths.any? { |s| s.lane_graphs.any? { |g| g.any?(GraphNode::FeedbackLoop) } }
        end

        # The change +c+ is now: itself, or the change an undo or redo
        # issued it again as (Change#reissued), and so on.
        def current_issue(c)
          c = c.reissued while c.reissued
          c
        end

        # Issues cancelled change +c+ again at +time+, as it was (its graph,
        # timeline nodes, buffer split, spill-over, and the queued change it
        # follows), journaled as undoing it; +c+ points to the new change.
        def reissue_change(c, time)
          follows = c.follows && current_issue(c.follows)
          c.cable.prepare!(locked: method(:with_render_lock), again: true) if c.cable&.member? && !c.cable.attached?
          @planning_carry = c.subject if c.recarry # (from here on no voice joins or leaves: #carry_waits?)
          c.recarry&.call
          c.reissued = change(c.kind, c.subject, time, data: c.entry.data, undoes: c.seq, starts: c.starts, graph: c.graph, split: c.split, spill: c.spill,
                              follows: follows, knob: c.knob, restores: c.restores, rest: c.rest, &c.action)
          c.reissued.carries = c.carries
          c.reissued.recarry = c.recarry
          c.reissued.clip = c.clip
          c.reissued.container = c.container
          c.reissued.sound = c.sound
          c.reissued.base = c.base
          c.reissued.cable = c.cable
          c.reissued.under = c.under
          c.reissued.target = c.target
          c.reissued.keeps = c.keeps
          c.reissued.aims = c.aims
          c.reissued
        ensure
          @planning_carry = nil if c.recarry
        end

        # True for a carrying rebuild of a player's graph (a redefined
        # patch, a bind's or build knob's rebuild; Session#add).
        def carrying_rebuild?(c)
          c.kind == :bg && c.split && !c.graph.nil? && !c.carries.nil?
        end

        # True if carrying rebuild +k+, issued again now, would land on the
        # graph it carries from: that graph plays as +name+ and no other
        # start is queued for the name, or it follows a queued change that
        # starts that graph.
        def carry_base_playing?(name, k)
          @render_lock.synchronize {
            if (f = k.follows && current_issue(k.follows)) && @changes.any? { |c| c.equal?(f) }
              next f.graph.equal?(k.carries)
            end
            next false if @changes.any? { |c| c.subject == name && Changes::START_KINDS.include?(c.kind) && !c.keeps }

            cur = @mutex.synchronize { @players.each_value.find { |p| p.name == name && p.current? } }
            !cur.nil? && cur.input.equal?(k.carries)
          }
        end

        # Puts player +subject+ back to the definition +superseded+ (a
        # carrying rebuild that a later command superseded before it
        # landed, Session#add) at +time+: the graph it would have started
        # comes back like an undone graph (a declick crossfade, or the
        # graph replaced spilling over), its notes from that time.  The
        # mute and solo flags are the name's own, but those the step being
        # undone changed (+list+: its landed changes to the name).
        def restore_superseded(subject, superseded, list, time)
          original = list.min_by(&:seq)
          state = pending_state(superseded, flags: changed_state(list))
          spill = !!(original || superseded).spill
          look_at_drones(subject.name) if spill
          # (+graph+: kept in step with shared nodes while it waits, see
          # Strip#catch_up_waiting)
          change(:restore, subject.name, time, data: {}, undoes: (original || superseded).seq, starts: state.player.timeline_nodes, graph: superseded.graph,
                 rest: rest_in_state(state)) { |t|
            restore_player(subject.name, state, t, spill: spill)
          }.tap { |c| c.container = superseded.container }
        end

        # A PlayerState whose player is the graph queued change +c+ starts
        # (a PendingGraph), with +flags+' mute and solo flags (nil: left as
        # they are).  For #restore_superseded, and as Change#base of a
        # rebuild that follows +c+ (Session#add): the state it replaces.
        def pending_state(c, flags: nil)
          graph = PendingGraph.new(input: c.graph, description: c.entry.data[:description], timeline_nodes: c.starts || [], container: c.container,
                                   entry: (c.base.player&.entry if c.base.is_a?(PlayerState)))
          clips = graph.timeline_nodes.grep(MIDI::ClipSource).to_h { |n| [n, n.ring_clip || n.pending_clip || n.clip] }.compare_by_identity
          PlayerState.new(player: graph, stopped: nil, clips: clips, muted: flags&.muted, soloed: flags&.soloed)
        end

        # The subject whose state change +c+ snapshots for undo (a subject
        # type registered with Undo.subject): the first registered claim
        # that takes the change (CUE, buses and sends, seeks, knobs), else
        # the type registered for its subject Symbol (:master, :strip,
        # :timeline, :tempo, :key), else the player name (PlayerSubject).
        def snapshot_subject(c)
          Undo.claims.each do |claim|
            subject = __send__(claim.name, c)
            return subject if subject
          end
          Undo.symbol_subject(c.subject) || PlayerSubject.new(c.subject)
        end

        # Snapshots +subject+ (see #snapshot_subject) through its registered
        # snapshot method.  Called with @render_lock held.
        def undo_snapshot(subject)
          __send__(Undo.subject_kind(subject).snapshot, subject)
        end

        # Issues a change that puts +subject+ back the way it was before
        # +original+ (its +before+ snapshot, taken when it landed) at +time+,
        # through the subject's registered restore method.
        def restore_change(subject, list, time)
          return restore_player_change(subject, list, time) if subject.is_a?(PlayerSubject)
          __send__(Undo.subject_kind(subject).restore, subject, list.min_by(&:seq), time)
        end

        # A player name's state (see PlayerState).  Called with
        # @render_lock held.
        def player_undo_snapshot(subject)
          name = subject.name
          @mutex.synchronize {
            player = @players.values.select { |p| p.name == name && p.current? }.last
            stopped = @stopped[name]
            nodes = (player || stopped)&.timeline_nodes&.grep(MIDI::ClipSource) || []
            PlayerState.new(
              player: player,
              stopped: stopped,
              clips: nodes.to_h { |n| [n, n.ring_clip || n.pending_clip || n.clip] }.compare_by_identity,
              muted: @muted.include?(name),
              soloed: @soloed.include?(name)
            )
          }
        end

        # Restores what a step's changes +list+ to a player name changed (see
        # #restore_player): a mute's undo is its flag alone, whatever plays by
        # then.  (It was the whole state from before it: undoing `mute :x` typed
        # while another instrument waited brought back the one that had played,
        # and undoing the instrument afterward brought back the mute.)  A graph
        # that waited as a `stop` landed, and has started since, plays on.
        def restore_player_change(subject, list, time)
          first = list.min_by(&:seq)
          state = first.before
          known = state.is_a?(PlayerState)
          swaps = changed_graph?(list)
          later = swaps ? started_since(first) : nil
          spill = !!first.spill
          look_at_drones(subject.name) if spill
          sound = later ? later.container : state.player&.container if known && swaps
          # (+first+ may not have landed: a replay's lines run ahead)
          rest = if known then rest_in_state(swaps ? state : changed_state(list), all: state)
                 else @render_lock.synchronize { rest_before(subject.name, first) } || false
                 end
          c = change(:restore, subject.name, time, data: {}, undoes: first.seq, starts: (state.player.timeline_nodes if known && swaps && state.player), rest: rest) { |t|
            state = changed_state(list) || first.before
            restore_player(subject.name, state, t, spill: spill, graph: changed_graph?(list) && !later&.lands)
            list = first = state = later = nil # (this change stays in the redo list: no more graphs with it than #held_inputs counts)
          }
          c.container = sound
          c.keeps = known && !swaps
          c
        end

        # False if the landed changes +list+ to a player name left its graph as it
        # was (a mute, a clip); true too where they haven't landed yet.
        def changed_graph?(list)
          before = list.min_by(&:seq).before
          after = list.select { |c| c.after.is_a?(PlayerState) }.max_by(&:seq)&.after
          !before.is_a?(PlayerState) || after.nil? || !before.player&.input.equal?(after.player&.input)
        end

        # The PlayerState from before the changes +list+ to a player name, nil
        # for each flag they left alone, and with the clips they changed where they
        # left the graph; nil if there is none.
        def changed_state(list)
          before = list.min_by(&:seq)&.before
          return nil unless before.is_a?(PlayerState)
          after = list.select { |c| c.after.is_a?(PlayerState) }.max_by(&:seq)&.after
          before.dup.tap { |st|
            st.muted = nil if after.nil? || after.muted == before.muted
            st.soloed = nil if after.nil? || after.soloed == before.soloed
            next if changed_graph?(list)
            st.stopped = nil if after.stopped.equal?(before.stopped)
            st.clips = before.clips.reject { |n, clip| after.clips[n].equal?(clip) }
          }
        end

        # What Change#rest is for a change that puts back PlayerState +state+: the
        # silent clip its player's sources play, false for another or none, nil
        # where it touches no clip.  +all+: the whole state it is a part of.
        def rest_in_state(state, all: state)
          return nil if state.nil? || (state.clips.empty? && !state.equal?(all))
          rest_in(all.clips.select { |n, _| n.port }.values)
        end

        # The start of a graph that waited as change +original+ landed
        # (Change#waiting), as issued last, or nil if it was canceled.  One of a
        # later line (`go :b`, and `go :a` before its bar) has been undone by now.
        def started_since(original)
          original.waiting&.select { |c| c.seq < original.seq }&.map { |c| current_issue(c) }&.reject { |c| c.entry&.status == :cancelled }&.max_by(&:seq)
        end

        # Puts a player name back to +state+ at +time+ (applied by the change
        # queue).  Graphs switch with a declick crossfade, or, undoing a
        # change that spilled over (+spill+: a rebuild, a new instrument),
        # the graph replaced rings out under the one coming back (carry-1:
        # "Undo spills back"; a graph still spilling comes back as it is).
        # Without +graph+ what plays stays, and only the rest of +state+ is put
        # back.
        def restore_player(name, state, time, spill: false, graph: true)
          raise "Nothing to restore for #{name.inspect}" unless state.is_a?(PlayerState)
          declick = Fades::DECLICK

          @mutex.synchronize {
            current = @players.values.select { |p| p.name == name && p.current? }.last

            if !graph
              @stopped[name] = state.stopped if state.stopped && current.nil? && !@stopped.key?(name)
            elsif state.player
              unless current&.input.equal?(state.player.input)
                @stopped.delete(name) if @stopped[name]&.input.equal?(state.player.input)
                @players.each_value do |p|
                  next unless p.name == name && p.current?
                  if spill && p.heard? && spillable?(p) && !p.input.equal?(state.player.input)
                    start_ringing(p, time, choke: true, spill: true)
                    @spills += 1
                  elsif p.heard? # (see Session#add_now)
                    p.stop_at = time
                    p.fade_out = declick
                  else
                    @players.delete(p.serial)
                  end
                end

                # A graph still ringing out comes back as it is (see Tails)
                # (and so does one that a stop still fades: a second player of
                # the one graph took every other buffer of it, for as long as
                # the fade)
                old = state.player
                unless revive_ringing(name, time, input: old.input) || revive_fading(name, nil, input: old.input)
                  # (in the fade-in that both play in, it goes on along it)
                  along = current&.entry == old.entry && !old.entry.nil?
                  start_player(name: name, input: old.input, description: old.description, timeline_nodes: old.timeline_nodes, start: time, fade: (declick unless along), container: old.container, aside: old.aside)
                  if along
                    q = @players[@next_serial]
                    copy_player_fields(q, current, Session::CARRIED_FADE_FIELDS)
                    q.swap_in = declick
                  end
                  # (a held track's clip comes back with its next note)
                  old.timeline_nodes.each { |n| n.join_in(at_start: true) if n.is_a?(MIDI::ClipSource) || n.is_a?(MIDI::Transform::Place) } unless @held_tracks.include?(name) || struck?(old.input)
                end
              end
            elsif current && waits_for_keys?(current) && start_ringing(current, time, keys: true)
              # (a synth only the keys play: those down end where they began)
              current.keep = true
            elsif current
              current.keep = true
              @players.each_value do |p|
                next unless p.name == name && p.current?
                p.stop_at = time
                p.fade_out = declick
              end
            elsif state.stopped && !@stopped.key?(name)
              # Undo of #forget: resumable again
              @stopped[name] = state.stopped
            end
          }

          state.clips.each do |node, clip|
            node.swap_clip(clip, time: time) unless (node.ring_clip || node.pending_clip || node.clip).equal?(clip)
          end

          strip_changed = false
          [[@muted, state.muted], [@soloed, state.soloed]].each do |set, flag|
            next if flag.nil? || set.include?(name) == flag
            flag ? set << name : set.delete(name)
            strip_changed = true
          end
          apply_strip(nil) if strip_changed
        end
      end
    end
  end
end
