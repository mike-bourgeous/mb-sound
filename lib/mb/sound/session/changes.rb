module MB
  module Sound
    class Session
      # The Session's change queue: every change to what plays (#add,
      # #remove, #resume, #swap, #master, #mute, #solo, undo, ...) goes
      # through #change, which resolves it to an exact landing time, records
      # it in the journal (see Journal), and either applies it right away
      # (when it lands now) or queues it until the buffer that holds its
      # time, where the render thread hands it to the Session on the exact
      # sample.
      #
      # Queuing future changes, instead of handing them to players early,
      # lets any number of changes wait for one player: e.g. a swap for bar 9
      # and another for the next bar both happen (a clip source only holds
      # one pending swap, so the earlier code silently dropped one).  Changes
      # landing at the same time apply in the order they were issued.
      #
      # Changes are applied under the render lock, between buffers, so a
      # change made from the console while a buffer renders lands exactly at
      # the start of the next one, and the returned journal entry says where.
      module Changes
        # Raised (through MB::Sound.live_error) by a change made by a
        # scheduled block that finished after its time, when the change's
        # time has already passed (see #change and Scheduler#lookahead).
        class LateChange < RuntimeError; end

        # The Session's render lock: a Monitor that raises
        # Warming::LockOrderError when a warm-up thread of its own session
        # takes it (fix-warm-deadlock-1107: the thread waiting for a
        # warm-up may hold the lock, as a scheduled block in an offline
        # render does, so a warm-up thread taking it would deadlock; the
        # waiting thread destroys the warm-up's stale branches instead, see
        # Warming#warm).  A sandbox's lock is its own, so a warm-up still
        # renders its sandbox.
        class RenderLock < Monitor
          def initialize(session)
            super()
            @session = session
          end

          def synchronize(&)
            if Thread.current[:mb_sound_warming_for].equal?(@session)
              raise Warming::LockOrderError, "a warm-up thread took its session's render lock (the thread waiting for the warm-up may hold it: a deadlock)"
            end
            super
          end
        end

        # A change waiting in the queue (or applied).  +time+ is the landing
        # position in whole notes (nil for "now").  +action+ is called with
        # the landing time to apply it.  +before+ and +after+ are snapshots
        # of the subject around the change, for undo.  +starts+ is the
        # timeline nodes of a graph the change starts (for swaps queued
        # behind it).  +graph+ is the graph input a :bg change starts, or
        # the Master::ChainGraph of a master chain a :master (or master
        # :restore) change starts (kept in step with shared nodes while it
        # waits; see Strip#catch_up_waiting).  +split+ is true for a change
        # that splits the buffer on its frame (a graph swap carrying
        # running state; see Carry).  +spill+ is true for a graph swap whose
        # replaced graph spills over (Session#add_now), so its undo spills
        # back (Undo#restore_player).
        # +hold+ is a Warming::WarmHold while the graph it starts warms in
        # the background (it waits in the queue, past its time if need be,
        # until the warm-up is done; see Warming).  +given+ is the time its
        # action gets when a held change was issued for a time already past
        # (a lead: track launched now), as a change landing at once gets it.
        # +carries+ is the graph input a carrying rebuild's running state
        # comes from (Carry::Plan#old_input; it is dropped where it lands
        # if that graph isn't playing then), and +base+ the snapshot of its
        # subject when it was issued (the state it would replace, for undo
        # if it is cancelled before it lands).  +recarry+ finds again what goes on
        # as what, where voices joined or left since (Undo#reissue_change).
        # +reissued+ is the change an
        # undo or redo issued this cancelled change again as (see
        # Undo#reissue_change).  +sound+ is a SoundEdits::Landing for a turn a
        # new sound queued to land with it, and for an undo's restore of a
        # knob: what a line typed before it lands builds on
        # (SoundEdits#landing_turn).  +clip+ is the clip the graph it starts
        # was built for (Session#built_clip), and +line+ what the line that a
        # carrying rebuild is for gives of its clips (Session#waiting_line).  +knob+ is the knob a turn moves
        # or a cable's change is on: its name may be another's by the time it
        # lands or is undone, or nobody's.  +cable+ is the cable a `wire` line's
        # change lands (a member cable is prepared for it, and canceled with
        # it: #drop_queued).  +failed+ is true once its action raised.
        # +under+ are the undos of its cable that waited for their bar as it
        # was issued, and +target+ the state such an undo puts its cable in
        # (SoundEdits#restore_cable_change), or of an `unwire` or `mute` the
        # state of the cable it is about.  +through+ is the last change to a
        # cable's name in the undo step this one is the first of (`unwire` and
        # `wire` in one block).  +container+ is the
        # sound whose graph a start (or an undo of one) plays (Sounds), and
        # +waiting+ the starts queued for its player as it landed, where it
        # stopped it (Undo#started_since).  +keeps+ is true for an undo that
        # leaves what plays or waits (a mute's): of START_KINDS, it keeps the
        # timeline moving until it lands, and starts nothing.  +aims+ are the
        # MIDI inputs that play the track once it lands (TrackKeys#aim_keys).
        # +rest+ is, for a swap or an undo of a player, the silent clip that its
        # clip sources play once it lands, false where they play another or none,
        # nil where it leaves them (TrackKeys#rest_after_queue).
        # +restores+ is the change whose +before+ an undo of the session key
        # puts back (KeyChanges#planned_key_at reads the key it will bring
        # while both still wait).  +known_at+ is, for a change a replayed take
        # line made, where the line was typed ([epoch, position]): the line
        # runs ahead of it, and what read the queue ahead live before then
        # didn't know the change (KeyChanges#planned_key_at).  +typed+ is, for a
        # change a scheduled block made, the seq given last when the block was
        # written: its place among the lines of its time (LaterLines).
        Change = Struct.new(
          :seq, :kind, :subject, :time, :action, :entry, :before, :after, :lands, :starts, :graph, :split, :spill, :hold, :follows, :given, :carries, :base,
          :reissued, :sound, :clip, :knob, :cable, :failed, :under, :target, :through, :container, :waiting, :keeps, :aims, :restores, :known_at, :line, :rest, :typed, :recarry,
          keyword_init: true
        ) do
          # Its place in the order things were typed.
          def order = typed || seq
        end

        # Change kinds that start a player (so a queued one keeps the
        # timeline moving while nothing else plays).
        START_KINDS = [:bg, :resume, :restore, :launch].freeze # (:launch: a cue player becoming the name; see Cue)

        # Change kinds whose subject isn't a player or :master (no undo
        # snapshots; e.g. scene launches, whose players' changes are
        # separate).
        NO_SNAPSHOT_KINDS = [:scene, :skip, :rec, :arm, :disarm, :learn, :unlearn, :columns, :record, :stop_record, :pause, :play_on, :keys, :compare].freeze

        # The Journal of changes made to this Session.
        attr_reader :journal

        # The session frame: how many frames have been rendered since the
        # Session was created (see Stamp).
        attr_reader :frame

        # The session frame the latest queued change landed on (0 before
        # any): an idle render keeps time for queued changes (#schedule_waiting?),
        # so it ends on the frame the last one landed, at any buffer size
        # (PlaybackMethods#render; fix-batch-1102b: session fuzz seed 13's
        # `at_bar(1, beat: 4) { level :t2, 0, on: :bar }` ended at the start
        # of the buffer holding bar 2, 91200 frames at 800, 91383 at 367).
        attr_reader :change_landed_frame

        # The session frame a change landing now lands on (for its action).
        def landing_frame = @landing_frame || @frame

        # The Stamp of the next frame to render: the frame counter and
        # timeline position where a change made right now lands (see also
        # #transport_record).
        def clock
          @render_lock.synchronize { Stamp.at(@transport.position, @transport, frame: @frame) }
        end

        # The per-buffer transport record (contract K1): the frame and
        # timeline position of the next buffer, the tempo, the bar length,
        # and whether the timeline is moving.
        def transport_record
          @transport_record
        end

        # A Stamp for timeline position +pos+ (frame unknown unless given).
        def stamp(pos, frame: nil)
          Stamp.at(pos, @transport, frame: frame)
        end

        # The timeline position that commands resolve their launch points
        # from: the scheduled time inside a scheduled block (so `on: :beat`
        # in `at_bar(5) { ... }` means the beat at or after bar 5), the
        # recorded issue time while a take replays, and the transport
        # position otherwise.
        def now
          Session.context&.now_for(self) || @transport.position
        end

        # Records a change to the subject +subject+ (a player name, :master,
        # ...) landing at +time+ (whole notes; nil or a past time for now),
        # and applies it with +action+ (called with the landing time, under
        # the render lock) now or when the timeline reaches it.  Returns the
        # Change; its +entry+ is the journal entry (updated in the journal
        # as the change lands).
        #
        # While a take replays, the landing time comes from the take instead
        # (see Take).
        #
        # With +hold+ (a Warming::WarmHold), the change waits in the queue
        # until the hold is released, even if its time comes first; with
        # +follows+ (a queued Change), until that has landed, no earlier than
        # it.
        def change(kind, subject, time, data: {}, undoes: nil, starts: nil, graph: nil, split: false, spill: false, hold: nil, follows: nil, knob: nil,
          restores: nil, rest: nil, &action)
          raise IOError, 'Session is closed' if @closed
          raise ArgumentError, 'Pass a block to apply the change' unless action

          context = Session.context
          performing = context&.perform_session.equal?(self) # (a take replay or undo of this Session)
          # (a track line's routing lands with the change it follows: takes have
          # no landing of its own, see Take.note_change)
          queue = performing && kind != :route ? context.forced : nil
          if queue
            forced = queue.shift
            if forced.nil?
              warn "Replay: #{kind} #{subject.inspect} wasn't in the take; it lands where it resolves now" unless queue.warned
              queue.warned = true
            elsif forced.is_a?(Array)
              # Landed at forced[0] for an earlier time forced[1] (e.g. a
              # track with lead: launched now): the action gets the
              # earlier time, as it did live (see Take.note_change)
              time, given = forced
              given = given.to_r
              inner = action
              action = ->(_t) { inner.call(given) }
            else
              time = forced
            end
          end
          time = time&.to_r

          source = context ? context.source_for(self) : :console
          line = Take.current_line_id

          c = nil
          @render_lock.synchronize {
            # Changes already queued for a time this one would land at or
            # after land first, in queue order (see #commit_queued_due)
            # (a seek waiting for its form's lock, Seeks#hold_form, keeps
            # this one queued behind it)
            behind = (time.nil? || time <= @transport.position) && commit_queued_due == false
            pos = @transport.position
            check_late(kind, subject, time, pos) unless queue
            seq = @journal.next_seq
            c = Change.new(seq: seq, kind: kind, subject: subject, time: time, action: action, starts: starts, graph: graph, split: split, spill: spill, hold: hold,
                           follows: follows, knob: knob, restores: restores, rest: rest, known_at: queue && context.now ? [epoch, context.now].freeze : nil, typed: context&.typed)

            c.entry = @journal.add(Journal::Entry.new(
              seq: seq, kind: kind, subject: subject,
              issued: Stamp.at((performing ? context.now : nil) || now_unlocked(pos), @transport, frame: @frame),
              commits: nil,
              lands: stamp(time.nil? || time < pos ? pos : time),
              status: :queued, source: source, line: line, data: data.freeze, undoes: undoes
            ))
            note_turned(c)
            c.under = waiting_restores(cable_undo_subject(c)) if SoundEdits::CABLE_KINDS.include?(kind)

            # (what a line that waited does, all of it on its frame: LaterLines)
            here = landing_line? && time && time <= @landing_line.time
            now = (time.nil? || time <= pos || here) && !hold && !behind && !held?(c)
            # (a seek or its undo takes the playing form's lock without
            # waiting, or is queued: Form::Playback::Lock)
            form = now && form_change?(c) ? hold_form(c) : nil
            if now && form != false
              begin
                commit_change(c, land_pos: here ? MB::M.max(time, pos) : pos, land_frame: @frame, commits: stamp(pos, frame: @frame), immediate: !here)
              ensure
                form&.release_hold
              end
            else
              # (held: waits for its warm-up, its action seeing a past time
              # as if it landed now)
              c.given = time if hold && time && time < pos
              c.time = pos if time.nil? || time < pos
              queue_change(c)
            end
            lead_landings(c) if graph && START_KINDS.include?(kind)
          }

          Session.note_command_change(self, c)
          Take.note_change(self, c)
          c
        end

        # The queued Change that starts player +name+ (the last of several),
        # or nil.
        def queued_start(name)
          @render_lock.synchronize { @changes.reverse_each.find { |c| c.subject == name && START_KINDS.include?(c.kind) } }
        end

        # Entries for the changes still waiting in the queue, and the lines
        # that wait for their bar (LaterLines), for +name+ only if given,
        # soonest first.
        def queued(name = nil)
          @render_lock.synchronize {
            list = name.nil? ? @changes : @changes.select { |c| c.subject == name }
            wait = name.nil? ? @later_lines : @later_lines.select { |l| l.subject == name }
            next list.map(&:entry) if wait.empty?
            (list + wait).sort_by { |x| [x.time, x.seq] }.map { |x| x.is_a?(Change) ? x.entry : @journal[x.seq] }
          }
        end

        # Removes queued changes and waiting lines (by +seq+ or Change) before
        # they land, recording them as cancelled.  Returns the cancelled
        # entries.
        def cancel_changes(*seqs)
          seqs = seqs.map { |s| s.respond_to?(:seq) ? s.seq : s }
          @render_lock.synchronize {
            cancelled = @changes.select { |c| seqs.include?(c.seq) }
            drop_queued(cancelled)
            gone = @later_lines.empty? ? [] : drop_lines(@later_lines.select { |l| seqs.include?(l.seq) })
            cancelled.map(&:entry) + gone.map { |l| @journal[l.seq] }
          }
        end

        # Cancels the queued changes of +subject+ (of +kind+ only, if
        # given) before they land, as one undo step labeled +label+ (undo
        # issues them again; ScheduleMethods#cancel's `queued:`, the queue
        # pane's x).  Changes the set made itself (source :set: a song
        # form's launches, scene blocks) stay: steer the form instead.
        # Returns [cancelled entries, kept set entries].
        def cancel_queued(subject, kind: nil, label: 'cancel')
          list, own, lines = @render_lock.synchronize {
            own, list = @changes.select { |c| c.subject == subject && (kind.nil? || c.kind == kind) }.partition { |c| c.entry&.source == :set }
            # (what lands with a start goes with it)
            list += @changes.select { |c| landing?(c) && list.any? { |x| x.equal?(c.follows) } }
            [list, own, @later_lines.select { |l| l.subject == subject && (kind.nil? || l.word == kind) }]
          }
          lines, = cancel_waiting(label, lines, list)
          [list.reject { |c| landing?(c) && c.subject != subject }.map(&:entry) + lines.map { |l| @journal[l.seq] }, own.map(&:entry)]
        end

        # Takes +list+ out of the queue, canceled: every cancel passes here
        # (an undo's, a `cancel`'s, a superseded start's).  Called with
        # @render_lock held.
        private def drop_queued(list)
          @changes -= list
          note_replayed_cancel(list)
          list.each do |c|
            c.entry = @journal.add(c.entry.with(status: :cancelled))
            c.cable&.cancel!
          end
        end

        # Runs the block under the render lock (between buffers), e.g. to
        # move the timeline and launch what plays there as one step (see
        # Form::Playback#seek).  Returns the block's value.
        def with_render_lock(&block)
          @render_lock.synchronize(&block)
        end

        # True if the current thread holds the render lock (for lock-order
        # checks: Form::Playback::Lock).
        def render_lock_owned?
          @render_lock.mon_owned?
        end

        private

        # Sets up the change queue and journal.  Called by Session#initialize.
        def init_changes
          @render_lock = RenderLock.new(self)
          @changes = []
          @journal = Journal.new
          @frame = 0
          @transport_record = transport_record_for(false)
          @change_landed_frame = 0
          @landing_frame = nil # (while a change lands: its frame)
          @landing_change = nil # (and the Change)
          # (seeks waiting for their form's lock: Seeks#hold_form)
          @seek_tried_frame = nil
          @seek_deferred_seq = nil
          @seek_deferred_pos = nil
          @seek_deferred_frame = nil
          @seek_late = nil
        end

        # The transport position or a scheduled block's time, without the
        # lock (see #now).
        def now_unlocked(pos)
          Session.context&.time_for(self) || pos
        end

        def transport_record_for(playing)
          {
            frame: @frame, pos: @transport.position, bpm: @transport.bpm,
            bar_length: @transport.bar_length, playing: playing, paused: @tp_paused
          }.freeze
        end

        # True if a change that starts a player is queued, or a line waits that
        # may start one (with @render_lock or @mutex held, or for an estimate).
        def queued_start?(name = nil)
          return true if name.nil? && @later_lines.any?(&:keeps_time?)
          @changes.any? { |c| START_KINDS.include?(c.kind) && !c.split && (name.nil? || c.subject == name) && !knob_change?(c) }
        end

        # True if nothing plays and every queued start waits for a hold
        # (Warming::WarmHold: graphs still building or warming), so an idle
        # timeline stays where it is until they land, together, first notes
        # included (form-start-1; see Warming#group_hold).  Called with the
        # render lock held.
        def timeline_idle?
          return false unless @mutex.synchronize { @players.empty? } && @later_lines.none?(&:keeps_time?)
          @changes.none? { |c| START_KINDS.include?(c.kind) && !c.split && !knob_change?(c) && (c.hold.nil? || c.hold.released?) }
        end

        # Lands queued changes whose time has come (at or before the
        # current position) now, in queue order, before a change that lands
        # now (see #change): when the position reaches a queued change's
        # time between buffers (a buffer ending on its bar line, or a seek
        # landing now), it is due, and was issued first, so it lands first,
        # as #commit_due and #commit_due_seeks order changes of the same
        # time (fixes-ui-specs, 2026-10-17: `go :both` queued for 2:1, then
        # `seek 2` and `go :none` landing at 2:1 now: :none stopped :y,
        # and the scene's swap of :y failed on the next buffer).  Called
        # with the render lock held, outside any console command's undo
        # step (the changes belong to whoever queued them).
        def commit_queued_due
          # (a line's own changes land after what came before it, and those of
          # the console behind a line whose time has come)
          return true if landing_line?
          return false if (l = @later_lines.first) && l.time <= @transport.position && !@tp_paused
          return true if @changes.empty? || @changes.first.time > @transport.position
          without_command do
            i = 0
            while (c = @changes[i]) && c.time <= @transport.position
              if held?(c) # (warming: see Warming)
                i += 1
                next
              end
              pb = form_change?(c) ? hold_form(c) : nil
              return false if pb == false # (the form's lock is busy: see Seeks#commit_due_seeks)

              @changes.delete_at(i)
              followed = i > 0 && lead_followers(c)
              land_form_change(c, pb)
              i = 0 if followed
            end
          end
          true
        end

        # Inserts +c+ into the queue in time order (issue order for the
        # same time).  Called with the render lock held.
        def queue_change(c)
          idx = @changes.bsearch_index { |q| q.time > c.time || (q.time == c.time && q.seq > c.seq) } || @changes.length
          @changes.insert(idx, c)
        end

        # True if queued change +c+ waits for a background warm-up (see
        # Warming::WarmHold), or for the queued change it +follows+ to land
        # (a rebuild planned against the graph a queued rebuild starts:
        # Session#add).
        def held?(c)
          h = c.hold
          return true if !h.nil? && !h.released?
          f = c.follows
          !f.nil? && @changes.include?(f)
        end

        # True if a warm-up holds queued change +c+, or the start it follows.
        def warm_held?(c)
          h = c.hold
          return true if !h.nil? && !h.released?
          f = c.follows
          !f.nil? && @changes.any? { |x| x.equal?(f) } && warm_held?(f)
        end

        # Applies queued changes whose time is before +to+, each on its
        # exact sample.  Called by #process_buffer with the render lock held,
        # after scheduled blocks run (they may queue changes for this
        # buffer).
        def commit_due(from, to, per_sample)
          # Timeline changes wait for the start of a span (see
          # #process_buffer and Seeks); later changes wait behind them
          i = 0
          while (c = @changes[i]) && !timeline_change?(c)
            break if !@tp_paused && line_first?(c) # (that line waits for a lock)
            unless c.time < to
              # (a paused transport's span is empty: a monitor whose warm-up
              # held it lands anyway, later changes at the paused position
              # stay queued; TransportPause#lands_while_paused?)
              break unless @tp_paused && c.time <= from
              unless lands_while_paused?(c, from)
                i += 1
                next
              end
            end
            if held?(c) # (warming: see Warming)
              i += 1
              next
            end
            @changes.delete_at(i)
            followed = i > 0 && lead_followers(c)
            idx = MB::M.max(Sequence::Transport.frame_at(c.time, from, per_sample), 0)
            commit_change(c, land_pos: MB::M.max(c.time, from), land_frame: @frame + idx, commits: stamp(from, frame: @frame), immediate: false)
            i = 0 if followed
          end
        end

        # True if change +c+ is one that undo restores a subject for (an arm
        # aims a track's keys: TrackKeys).
        def snapshot?(c) = !NO_SNAPSHOT_KINDS.include?(c.kind) || !keys_undo_subject(c).nil?

        # Called as queued change +c+ lands: what follows it (its graph's numbers
        # and routing, a later line's start) lands no earlier than it.  Returns
        # true if anything does: what is before it in the queue was passed over
        # while +c+ was held, so the caller goes from the start of the queue
        # again.  #commit_queued_due didn't: a warm-up let a track line's start
        # go right on the next line's bar, both starts and the second line's
        # cutoff landed, and then the first line's cutoff over it (heard, and
        # what an undo went back to).
        def lead_followers(c)
          any = false
          @changes.each do |x|
            next unless x.follows.equal?(c)
            any = true
            x.time = c.time if x.time < c.time
          end
          any
        end

        # The queued changes that start a graph of player +name+, or nil for none.
        # (@render_lock held)
        def waiting_starts(name)
          list = @changes.select { |x| x.subject == name && START_KINDS.include?(x.kind) && !x.keeps && (x.starts || x.graph || x.kind != :restore) }
          list unless list.empty?
        end

        # Applies a change, snapshotting its subject before and after (see
        # Undo) and recording that it landed.  Errors from changes applied
        # now are raised to the caller (with the change marked failed);
        # errors from queued changes on the render thread are printed (or
        # raised with +raise_errors+).
        def commit_change(c, land_pos:, land_frame:, commits:, immediate:)
          c.lands = stamp(land_pos, frame: land_frame)
          c.knob = landing_knob(c.knob) if c.kind == :turn && !immediate # (its sound may have left since: Sounds)
          @change_landed_frame = land_frame if !immediate && land_frame > @change_landed_frame
          snapshot = snapshot?(c)
          @landing_change = c # (before the snapshot: #aside_before; and for what is mapped to the timeline: KeyChanges)
          # For ramps that start on the landing sample (see Strip), and the
          # snapshot: what landed on this very frame, inside a buffer, is
          # before this change (`undo 2`, then `redo!`, off the buffer's grid)
          @landing_frame = land_frame
          c.before = undo_snapshot(snapshot_subject(c)) if snapshot
          # A past time (e.g. a scheduled block that ran late) is passed on,
          # so launch-aligned clips keep their anchor, as before the queue
          c.action.call(c.given || c.time || land_pos)
          c.after = undo_snapshot(snapshot_subject(c)) if snapshot
          # (nothing plays after it, and something waits: a `stop`)
          c.waiting = waiting_starts(c.subject) if c.after.is_a?(Undo::PlayerState) && c.after.player.nil?
          sounds_changed! if snapshot && !knob_change?(c) && !snap_change?(c)
          @landing_frame = @landing_change = nil
          phrase_meets_start(c) if @phrase_watch && START_KINDS.include?(c.kind) && !knob_change?(c)

          if immediate
            c.entry = @journal.add(c.entry.with(status: :landed, commits: commits, lands: c.lands))
          else
            @journal.note_landed(c.seq, commits: commits, lands: c.lands)
          end

        rescue => e
          @landing_frame = @landing_change = nil
          c.failed = true
          if immediate
            c.entry = @journal.add(c.entry.with(status: :failed, commits: commits, lands: c.lands, data: c.entry.data.merge(error: e.message)))
            raise
          end

          @journal.note_landed(c.seq, commits: commits, lands: c.lands, error: e.message)
          raise if @raise_errors
          warn "#{c.kind} #{c.subject.inspect} at #{c.lands} failed: #{e.class}: #{e.message}"
        end

        # A change made by a scheduled block that runs after its time (see
        # Scheduler#run) whose own time has passed would land late: in live
        # mode it warns and lands now (late); in scripts and specs it raises
        # LateChange (MB::Sound.live_error) before landing, so the block
        # stops there and the scheduler reports it (or raises it with
        # +raise_errors+).  Changes of blocks that run when their time has
        # already come (nothing was playing) land now as usual.
        def check_late(kind, subject, time, pos)
          late = Session.context&.deadline
          return unless late && late[0].equal?(self) && time && time < pos

          ms = (@transport.seconds_of(pos - time) * 1000).to_f.round
          MB::Sound.live_error(LateChange.new(
            "#{kind} #{subject.inspect} for #{Stamp.at(time, @transport)} would land #{ms} ms late: the scheduled block for #{late[1]} " \
            "was still running at its time (lookahead #{MB::M.sigfigs((@scheduler.lookahead_whole_notes / @transport.bar_length).to_f, 3)} bars; " \
            'see Session#lookahead)'
          ))
        end
      end
    end
  end
end
