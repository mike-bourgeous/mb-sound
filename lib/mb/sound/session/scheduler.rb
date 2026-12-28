module MB
  module Sound
    class Session
      # Runs blocks at times on a Session's timeline and applies timed
      # changes (Session#at_time).  Created by Session; use
      # Session#schedule, #cancel, #scheduled, and #at_time (or
      # ScheduleMethods) instead of using this class directly.
      #
      # Blocks run a little ahead of their time (on a scheduler thread for a
      # realtime session, or inline when rendering; see #lookahead), inside a context (see
      # Session.with_context) where the #bg, #stop, #resume, and #bpm commands
      # are collected and then take effect exactly at the scheduled time.  If
      # a block takes so long that its time has already passed, its commands
      # are skipped with a warning.
      #
      # Schedules follow the timeline, which only moves while something is
      # playing.  A block whose time has already come runs as soon as
      # possible.
      class Scheduler
        # A block scheduled to run at +time+ (whole notes on the timeline),
        # repeating every +period+ whole notes if +period+ is set.
        # With an +epoch+, it runs only while Session#epoch is that number
        # (the timeline between two seeks; see Session::Seeks), so a take's
        # lines run at their time in the right pass over the timeline.
        # With +exact+ (a take replay's console lines; see Take::Replay), a
        # rendering (not realtime) session runs it at the start of the
        # buffer span containing its time, before the span's tempo is read
        # (see #dispatch_exact), like a line typed between two buffers,
        # instead of a lookahead ahead.
        #
        # +owner+ says who scheduled it: :user (ScheduleMethods, at_marker),
        # :form (a song form's own blocks), :take (a take's replayed lines),
        # or :script (a script's end of --bars).  #cancel with no ids
        # cancels :user blocks; #reset everything but :take lines.
        # +typed+ is its place in the order typed (Changes::Change; nil for a
        # take's line, whose changes are typed as it runs).  +turn+ is the
        # thread that builds it now, +dropped+ true once somebody else canceled
        # it meanwhile, and +gone+ the timeline's generation when it was canceled
        # (#take_out).  +seq+ is its place among what was typed, for `undo` (nil
        # for a block nobody typed: Undo#last_typed_line).  +raised+ counts how
        # often in a row a repeating one raised, +fine+ how often it didn't, and
        # +said+ is the error printed last (#note_raise).
        # +label+ is the command for display (e.g. "at_bar 9"), +status+
        # :pending (waiting for its time), :due (handed to the runner),
        # :running, :ran, or :cancelled.  +held+ (a take's line typed while
        # the transport was paused; Session::TransportPause) is the frames
        # into the pause where it runs: only then, while paused.
        Entry = Struct.new(:id, :time, :period, :block, :description, :epoch, :owner, :label, :status, :exact, :held, :typed, :turn, :dropped, :gone, :seq, :raised, :fine, :said, keyword_init: true)

        # A repeating block that raises this often in a row stops.
        RAISES = 3

        # A printable handle for a scheduled block, returned by
        # ScheduleMethods#at_bar, #after, #every (and Session#schedule):
        # prints the command and when it runs (e.g. `at_bar 9 runs 9:1`),
        # and #cancel cancels it.
        class Handle
          def initialize(scheduler, entry)
            @scheduler = scheduler
            @entry = entry
          end

          # The schedule id (Session#cancel accepts it too).
          def id
            @entry.id
          end

          # When the block runs, as a description (e.g. "bar 9").
          def description
            @entry.description
          end

          # Its place among what was typed, or nil (Undo#last_typed_line).
          def seq = @entry.seq

          # Who scheduled it: :user, :form, :take, or :script (see Entry).
          def owner
            @entry.owner
          end

          # True if the block's code calls a method named +name+ (read from
          # its bytecode: one typed at the console has no file to read).
          def calls?(name)
            RubyVM::InstructionSequence.of(@entry.block)&.disasm&.match?(/<calldata!mid:#{name},/) || false
          end

          # The command that scheduled it (e.g. "at_bar 9"), or the
          # description.
          def label
            @entry.label || @entry.description
          end

          # :pending, :due (about to run, ahead of its time), :running,
          # :ran, or :cancelled.
          def status
            @entry.status
          end

          def pending?
            [:pending, :due].include?(status)
          end

          def cancelled?
            status == :cancelled
          end

          def ran?
            status == :ran
          end

          # True for blocks that repeat (ScheduleMethods#every).
          def repeating?
            !@entry.period.nil?
          end

          # The timeline position (whole notes) the block runs at next (for
          # a repeating block, the next occurrence not yet handed to the
          # runner), or the last one once it ran or was cancelled.
          def time
            @entry.time
          end

          # The time as a Session::Stamp (prints as bar:beat).
          def stamp
            @scheduler.stamp(@entry.time)
          end

          # Cancels the block (if it hasn't run yet), one undo step.  Returns
          # self, which then prints as cancelled.
          def cancel
            @scheduler.session.cancel(self)
            self
          end

          # (Cancels)
          def take_out = @scheduler.take_out(@entry)
          def put_back = @scheduler.put_back(@entry)

          # E.g. "at_bar 9 runs 9:1", "every 4 bars runs next 4:1",
          # "after 2 ran 3:1", "at_bar 9 cancelled".
          def to_s
            case status
            when :pending, :due then "#{label} runs #{repeating? ? 'next ' : ''}#{stamp}"
            when :running then "#{label} running (for #{stamp})"
            when :ran then "#{label} ran #{stamp}"
            when :cancelled then "#{label} cancelled"
            else "#{label} #{status}"
            end
          end

          # E.g. "#<Schedule 2: every 1.beat runs next 248:2 (cancel 2 stops it)>"
          def inspect
            "#<Schedule #{id}: #{self}#{" (cancel #{id} #{repeating? ? 'stops it' : 'takes it back'})" if pending? && owner == :user}>"
          end

          def pretty_print(q)
            q.text(inspect)
          end

          def ==(other)
            other.is_a?(Handle) && other.entry.equal?(@entry)
          end
          alias eql? ==

          def hash
            @entry.object_id.hash
          end

          protected

          attr_reader :entry
        end

        # Raised into a stuck scheduler thread by #reset.
        class Reset < Exception; end # rubocop:disable Lint/InheritException

        # A one-line summary of a #reset report (see
        # Session#reset_scheduler), or nil if it did nothing.
        def self.reset_message(report)
          parts = []
          parts << 'stopped the song form' if report[:form]
          c = report[:cancelled].reject { |h| h.owner == :form } # "stopped the song form" covers those
          unless c.empty?
            labels = c.map(&:label).uniq
            labels = labels.first(5) + ["#{labels.length - 5} more"] if labels.length > 6
            parts << "cancelled #{c.length} scheduled block#{'s' unless c.length == 1} (#{labels.join(', ')})"
          end
          parts << report[:restarted] if report[:restarted]
          parts.empty? ? nil : parts.join('; ')
        end

        # How long (seconds) #reset waits for a running block to finish
        # before it stops the scheduler thread and starts a fresh one.
        RESET_WAIT = 1.0

        # Raised (through MB::Sound.live_error) when a scheduled block
        # finishes after its time (see #lookahead).
        class LateBlock < RuntimeError; end

        # The scheduler thread's Ruby priority: below the render thread, so
        # a long block (building a scene's graphs) gets shorter time slices
        # and the render thread waits less for the GVL between buffers
        # (with RUBY_THREAD_TIMESLICE=10, a busy thread at priority 0 can
        # hold it for 10 ms, several 128-frame buffers; audio_io.md).
        THREAD_PRIORITY = -3

        # How long ahead (bars) blocks run at least: half a bar.
        MIN_LOOKAHEAD = 1/2r

        # The longest lookahead (bars) the adaptive lookahead grows to.
        MAX_LOOKAHEAD = 2

        # The grid :auto lookaheads are rounded up to (whole notes).
        LOOKAHEAD_GRID = 65536

        # The adaptive lookahead (see #lookahead) runs blocks at least this
        # many times their recent slowest run ahead, plus SAFETY_SECONDS.
        SAFETY_FACTOR = 2
        SAFETY_SECONDS = 0.1

        # How many recent block durations the adaptive lookahead remembers.
        RECENT_BLOCKS = 16

        def initialize(session, realtime:, raise_errors:)
          @session = session
          @transport = session.transport
          @realtime = realtime
          @raise_errors = raise_errors

          @entries = {}
          @next_id = 0
          @timed_changes = []
          @ran_ahead = nil
          @ran_ahead_once = nil
          @mutex = Mutex.new
          @queue = nil
          @thread = nil
          @handed = [] # (queued [entry, time, deadline] items not yet started; see #wait_handed)
          @handed_cv = ConditionVariable.new

          @lookahead = :auto
          @lookahead_cache = nil # (see #lookahead_whole_notes)
          @recent = []
          @late = []
          @running = nil
        end

        # How far ahead of their time blocks run: :auto (the default) or a
        # fixed number of bars (a Rational, or a Duration in whole notes as
        # bars of the current meter).  Rendering (not realtime) always runs
        # them half a bar ahead, so renders don't depend on how long blocks
        # take.  :auto runs them MIN_LOOKAHEAD (half a bar) ahead, or
        # SAFETY_FACTOR times the slowest of the last RECENT_BLOCKS blocks
        # plus SAFETY_SECONDS if that is longer (a scene change that builds
        # graphs for 0.4 s gets ~0.9 s), up to MAX_LOOKAHEAD bars.
        #
        # Changes made by a block land at their exact time as long as the
        # block finishes before it.  A block still running at its time
        # (listed in #late) goes through MB::Sound.live_error:
        # - live mode (bin/sound.rb): changes it makes directly after its
        #   time (a form's scene launch) warn and land right away, late; when
        #   it ends, a LateBlock warning, and the commands it collected for
        #   its time (bg, stop, ... inside at_bar) are skipped.
        # - scripts and specs: the first change it makes after its time
        #   raises Session::LateChange before landing (changes made before
        #   its time stay), its collected commands are skipped, and a block
        #   that only finishes late raises LateBlock.  On a realtime
        #   session's scheduler thread the error is printed (raised with
        #   +raise_errors+).
        attr_reader :lookahead

        # See #lookahead.
        def lookahead=(value)
          unless value == :auto || (value.is_a?(Numeric) && value.real? && value > 0) || (value.is_a?(Sequence::Duration) && value.positive?)
            raise ArgumentError, "Lookahead must be :auto, a positive number of bars, or a Duration (got #{value.inspect})"
          end
          @lookahead = value
        end

        # The lookahead used now, in whole notes (see #lookahead).
        def lookahead_whole_notes
          bar = @transport.bar_length
          return bar * MIN_LOOKAHEAD unless @realtime

          case @lookahead
          when Sequence::Duration then return @lookahead.to_r
          when Numeric then return bar * @lookahead.to_r
          end

          slow = @mutex.synchronize { @recent.max } || 0
          wnps = @transport.whole_notes_per_second
          # (the same answer while its inputs hold: it runs every buffer,
          # and Float#to_r makes a Rational and a Bignum; dropouts-2)
          c = @lookahead_cache
          return c[3] if c && c[0] == bar && c[1] == slow && c[2] == wnps

          min = bar * MIN_LOOKAHEAD
          wanted = @transport.whole_notes_of(slow * SAFETY_FACTOR + SAFETY_SECONDS)
          # (rounded up to LOOKAHEAD_GRID: Float#to_r's power-of-two
          # denominator made every horizon a Rational of Bignums, and each
          # comparison with an entry's time made more, about 20 a buffer
          # in a demo song; jit-gc-1)
          wanted = Rational((wanted * LOOKAHEAD_GRID).ceil, LOOKAHEAD_GRID)
          value = MB::M.clamp(wanted, min, bar * MAX_LOOKAHEAD)
          @lookahead_cache = [bar, slow, wnps, value]
          value
        end

        # Blocks that finished after their time (the newest RECENT_BLOCKS):
        # Hashes with :description, :time (whole notes), :late (seconds),
        # :seconds (how long the block ran).
        def late
          @mutex.synchronize { @late.dup }
        end

        # See Session#schedule.  Returns a Handle.
        def schedule(time, period: nil, description: nil, epoch: nil, owner: :user, label: nil, exact: false, held: nil, seq: nil, &block)
          raise ArgumentError, 'Pass a block to schedule' unless block
          raise ArgumentError, "Period must be positive (got #{period.inspect})" if period && period <= 0

          time = time.to_r
          seq = @session.typed_seq(block) if seq.nil? && owner == :user # (false: known to be nobody's)
          entry = @mutex.synchronize {
            @next_id += 1
            @entries[@next_id] = Entry.new(
              id: @next_id,
              time: time,
              period: period&.to_r,
              block: block,
              description: description || "bar #{@transport.bar_at(time).floor}",
              epoch: epoch,
              typed: owner == :take ? nil : seq || @session.journal.last_seq + 0.5,
              seq: seq || nil,
              owner: owner,
              label: label,
              status: :pending,
              exact: exact && !@realtime,
              held: held&.to_i
            )
          }
          Handle.new(self, entry)
        end

        attr_reader :session

        # Cancels block +e+ if it waits (see Cancels), or still builds: what it
        # built is dropped (#run), but for what a block that cancels itself does.
        def take_out(e)
          @mutex.synchronize {
            own = e.turn.equal?(Thread.current)
            next false if !@entries[e.id].equal?(e) || (e.status == :running && (own || e.turn.nil?))
            e.dropped = !e.turn.nil? && !own
            e.gone = @transport.generation
            !!cancel_entry(e)
          }
        end

        # Has the canceled block +e+ wait again (or go on building), a repeating
        # one from its next turn on.  False if its time has passed.
        def put_back(e)
          now = @session.now
          @mutex.synchronize {
            next true unless e.status == :cancelled
            e.time = now + (e.time - now) % e.period if e.period && (e.time < now || e.gone != @transport.generation)
            next false if e.time < now
            e.dropped = false
            e.raised = e.said = nil
            e.status = e.turn && e.period.nil? ? :running : :pending
            @entries[e.id] = e
            true
          }
        end

        # The id given last (0 before any).
        def last_id = @mutex.synchronize { @next_id }

        # Cancels the blocks scheduled after the one with +id+, whoever did.
        def cancel_since(id)
          @mutex.synchronize { @entries.values.select { |e| e.id > id }.each { |e| cancel_entry(e) } }
        end

        # See Session#scheduled: Handles for the blocks that haven't run
        # yet (and repeating ones), soonest first.
        def scheduled
          @mutex.synchronize { @entries.values.sort_by { |e| [e.time, e.id] } }.map { |e| Handle.new(self, e) }
        end

        # A Stamp for timeline position +time+ (for Handle#to_s).
        def stamp(time)
          Stamp.at(time, @transport)
        end

        # Returns true if a scheduled block's time has come.
        def due?
          @mutex.synchronize { @entries.each_value.any? { |e| e.status == :pending && e.time <= @transport.position && (e.epoch.nil? || e.epoch == @session.epoch) } }
        end

        # The latest time a block ran for (it may have run ahead of it), or
        # nil (none since the last seek).
        def ran_ahead_time
          @mutex.synchronize { @ran_ahead }
        end

        # Returns true if a block is still to come at or after timeline
        # position +position+ (see Session#schedule_waiting?): a block waiting
        # to run in the current epoch (any, or only one-shot blocks if
        # +repeating+ is false; with +before+, only blocks timed before that
        # position), a block that ran ahead of a time still to come (with
        # the same filters), or a timed change (e.g. a tempo change) still to
        # apply (before +before+).
        def waiting?(position, repeating: true, before: nil)
          @mutex.synchronize {
            ahead = repeating ? @ran_ahead : @ran_ahead_once
            (ahead && ahead > position && (before.nil? || ahead < before)) ||
              @timed_changes.any? { |time, _| before.nil? || time < before } ||
              @entries.each_value.any? { |e|
                e.status == :pending && (e.epoch.nil? || e.epoch == @session.epoch) &&
                  (repeating || e.period.nil?) && (before.nil? || e.time < before)
              }
          }
        end

        # The scheduler's panic button (see PlaybackMethods#panic and
        # ScheduleMethods#reset_scheduler): cancels every block except a
        # take's replayed lines (+keep+ owners), including blocks handed to
        # the runner ahead of their time, and on a realtime session, if the
        # scheduler thread died or a block has been running for longer than
        # +wait+ seconds more, stops that thread (Thread#raise, then
        # Thread#kill) and starts a fresh one for the blocks still queued.
        # Called from the scheduler thread itself (a scheduled block or a
        # take line), it only cancels.
        #
        # Returns a Hash: :cancelled (the Handles cancelled), :restarted (nil,
        # or what was wrong with the thread).
        def reset(wait: RESET_WAIT, keep: [:take])
          cancelled = @mutex.synchronize {
            @entries.values.reject { |e| keep.include?(e.owner) }.each { |e| cancel_entry(e) }
          }.map { |e| Handle.new(self, e) }
          report = { cancelled: cancelled, restarted: nil }

          thread = @thread
          return report if !@realtime || thread.nil? || thread.equal?(Thread.current)

          unless thread.alive?
            @thread = nil
            start_thread if @queue && !@queue.empty?
            report[:restarted] = 'the scheduler thread had stopped; started a new one'
            return report
          end

          running = @mutex.synchronize { @running }
          return report if running.nil?

          deadline = MB::U.clock_now + wait
          sleep 0.01 while @mutex.synchronize { @running.equal?(running) } && MB::U.clock_now < deadline
          return report unless @mutex.synchronize { @running.equal?(running) }

          entry, started = running
          seconds = MB::U.clock_now - started
          thread.raise(Reset, 'scheduler reset')
          thread.kill unless thread.join(0.2)
          thread.join(0.2)
          @mutex.synchronize {
            @running = nil
            entry.status = :cancelled
            # (stopped before #run took it off the handed list)
            @handed.reject! { |item| item[0].equal?(entry) }
            @handed_cv.broadcast
          }
          @thread = nil
          start_thread
          report[:restarted] = format('the block for %s had run %.1f s; stopped it and started a new scheduler thread', entry.description, seconds)
          report
        end

        # See Session#at_time.
        def at_time(time, &action)
          raise ArgumentError, 'Pass a block to run at the time' unless action
          @mutex.synchronize { @timed_changes << [time.to_r, action] }
          nil
        end

        # Applies timed changes (see #at_time) whose
        # time has come, in time order.  Called by Session at the start of
        # each buffer.
        def apply_timed_changes
          return if @timed_changes.empty? # (most buffers: no Arrays; one queued meanwhile lands next buffer, as it would after the lock)

          due = @mutex.synchronize {
            now, @timed_changes = @timed_changes.partition { |time, _| time <= @transport.position }
            now
          }
          due.sort_by(&:first).each { |_, action| action.call }
        end

        # Moves repeating entries to their next time at or after +from+ after
        # the timeline jumps.
        def seeked(from)
          @mutex.synchronize {
            @ran_ahead = @ran_ahead_once = nil
            @entries.each_value do |e|
              e.time = from + (e.time - from) % e.period if e.period
            end
          }
        end

        # True if +entry+ may run now as far as pauses go: an entry for a
        # point inside a pause (+held+ frames into it; Session::
        # TransportPause) runs only once the transport has been paused that
        # long; others always.
        def held_due?(entry)
          h = entry.held
          return true if h.nil?
          now = @session.pause_held_frames
          !now.nil? && now >= h
        end

        # Starts blocks whose time is before +to+ plus half a bar of
        # lookahead while +playing+, or whose time has come while idle.
        def dispatch(from, to, playing:)
          hand_over(from, playing ? to + lookahead_whole_notes : from, here: !@realtime)
        end

        # Runs, on this thread, the blocks that a render runs before its first
        # frame, while the clock stands at a song file's opening lines
        # (Session::Opening): those whose time has come, and with something to
        # play those of the lookahead too.  A block's own blocks for then run
        # as well.
        def run_opening
          from = @transport.position
          loop do
            playing = !@session.idle? || @session.form_keeps_time?(from)
            break unless hand_over(from, playing ? from + @transport.bar_length * MIN_LOOKAHEAD : from, here: true)
          end
        end

        # Starts the blocks whose time is at or before +horizon+ (see
        # #dispatch), the timeline standing at +from+: on this thread (+here+),
        # or handed to the scheduler's.  Returns true if there were any.
        private def hand_over(from, horizon, here:)
          due = @mutex.synchronize {
            list = nil # (made only when something is due: most buffers)
            epoch = @session.epoch
            @entries.each_value do |e|
              next if e.exact || (e.epoch && e.epoch != epoch)
              next unless e.status == :pending
              next unless held_due?(e)
              while e.time <= horizon
                (list ||= []) << [e, e.time]
                break e.status = :due unless e.period
                e.time += e.period
              end
            end
            list
          }
          return false if due.nil?

          # The latest time blocks ran ahead for (any, and one-shot only),
          # for #waiting?
          due.each do |e, time|
            next unless time > from
            @ran_ahead = time if @ran_ahead.nil? || time > @ran_ahead
            @ran_ahead_once = time if e.period.nil? && (@ran_ahead_once.nil? || time > @ran_ahead_once)
          end

          due.sort_by { |e, time| [time, e.id] }.each do |e, time|
            # Blocks for times still ahead must finish in time; blocks whose
            # time has already come run as soon as possible
            deadline = time > from ? time : nil
            if !here
              start_thread
              item = [e, time, deadline]
              @mutex.synchronize { @handed << item }
              @queue << item
            else
              run(e, time, deadline)
            end
          end
          true
        end

        # Runs the exact entries (see Entry) whose time is before +to+ (or
        # has come), at the start of the span [+from+, +to+), before
        # Session#process_buffer reads the span's tempo.  Returns true if any
        # ran.
        def dispatch_exact(from, to)
          due = @mutex.synchronize {
            epoch = @session.epoch
            list = nil # (made only when something is due)
            @entries.each_value { |e| (list ||= []) << e if e.exact && e.status == :pending && (e.epoch.nil? || e.epoch == epoch) && (e.time <= from || e.time < to) && held_due?(e) }
            list&.each { |e| e.status = :due }
            list
          }
          return false if due.nil?

          ran = false
          due.sort_by { |e| [e.time, e.id] }.each do |e|
            # A line that paused the transport leaves later lines of the
            # span for after the resume (see Session::TransportPause): the
            # timeline won't reach their time until then
            if e.time > from && @session.transport_paused? && e.held.nil?
              @mutex.synchronize { e.status = :pending }
              next
            end
            run(e, e.time, e.time > from ? e.time : nil)
            ran = true
          end
          ran
        end

        # The fewest frames into the current pause at which an entry for
        # it is still to run (entries with +held:+, lines typed while
        # paused, replayed by takes), or nil.  Session#process_buffer ends
        # a span there, so the entry runs on its frame at any buffer size.
        def next_held_frame(held_now)
          @mutex.synchronize {
            epoch = @session.epoch
            best = nil
            @entries.each_value do |e|
              next unless e.held && e.status == :pending && (e.epoch.nil? || e.epoch == epoch)
              next unless e.held > held_now
              best = e.held if best.nil? || e.held < best
            end
            best
          }
        end

        # Queues +block+ to run on the scheduler thread between scheduled
        # blocks (generator cycles computed ahead, see Generative::Ahead).
        # Returns false without queuing for a session that renders (no
        # scheduler thread) or a closed scheduler.
        def background(&block)
          return false unless @realtime && !@queue&.closed?
          start_thread
          @queue << [:background, block]
          true
        rescue ClosedQueueError
          false
        end

        # True while blocks handed to the scheduler thread (realtime) wait
        # in its queue, not yet started.
        def handed?
          @mutex.synchronize { !@handed.empty? }
        end

        # True while any block is scheduled (waiting for its time, handed
        # over, or running) or handed over: what #dispatch could still hand
        # to the scheduler thread (Internal.wait_audio steps its virtual
        # clock only then).
        def blocks?
          @mutex.synchronize { !@entries.empty? || !@handed.empty? }
        end

        # Waits (by the wall clock, at most +timeout+ seconds) until the
        # scheduler thread has started every block handed to it (see
        # #dispatch), for a waiter that moves a virtual clock
        # (Internal.wait_audio on a NullOutput with sleep: :virtual): the
        # virtual timeline moves only as the waiter consumes, while blocks
        # run on the scheduler thread a lookahead before their time, so a
        # scheduler thread that starts late (a loaded machine) would see
        # the timeline carried past their time, which wall time would not
        # have done (fixes-25, fixes-26).  Returns true at once for a
        # rendering session, from the scheduler thread itself, or once the
        # thread or its queue is gone (nothing would start them); false
        # after the timeout.
        def wait_handed(timeout)
          return true unless @realtime
          return true if Thread.current.equal?(@thread)

          deadline = MB::U.clock_now + timeout
          @mutex.synchronize do
            until @handed.empty?
              thread = @thread
              return true if @queue.nil? || @queue.closed? || thread.nil? || !thread.alive?

              left = deadline - MB::U.clock_now
              return false if left <= 0

              # (rechecks the thread now and then: one that died says
              # nothing)
              @handed_cv.wait(@mutex, left < 0.05 ? left : 0.05)
            end
          end
          true
        end

        # Stops the scheduler thread.
        def close
          Generative::Ahead.detach(self)
          @queue&.close
          @thread&.join(5)
        end

        private

        # Marks +entry+ cancelled and drops it (with @mutex held).
        def cancel_entry(entry)
          entry.status = :cancelled
          @entries.delete(entry.id)
        end

        # Runs a scheduled block, collecting its commands and then applying
        # them if the block finished before +deadline+.  Skips blocks
        # cancelled after they were handed over (see #dispatch).
        def run(entry, time, deadline)
          return if @mutex.synchronize {
            unless @handed.empty?
              # (started: see #wait_handed)
              @handed.reject! { |item| item[0].equal?(entry) && item[1] == time }
              @handed_cv.broadcast
            end
            # (or ran: one canceled and put back was handed over twice)
            next true if entry.status == :cancelled || (entry.period.nil? && entry.status != :due)
            entry.status = :running unless entry.period
            entry.turn = Thread.current
            false
          }

          epoch = @session.epoch
          started = MB::U.clock_now
          @session.send(:warm_block_starts)
          batch = Batch.new
          begin
            # (builds allocate in bursts: no major GC stopping the render
            # thread meanwhile; see GCQuiet)
            GCQuiet.during do
              # Changes the block makes directly whose time has passed by
              # then are late (see Changes#check_late)
              Session.with_context_fields(deadline: deadline && [@session, entry.description]) do
                Session.with_context(session: @session, time: time, batch: batch, source: :schedule) do
                  Session.with_context_fields(typed: entry.typed, repeats: !entry.period.nil?) { entry.block.call }
                end
              end
            end
          ensure
            note_duration(MB::U.clock_now - started)
            dropped = @mutex.synchronize { entry.turn = nil; entry.dropped }
          end

          return if dropped
          if deadline && (pos = @transport.position) >= deadline && @session.epoch != epoch
            # (a seek or a new form moved the timeline past the block while it
            # ran: that isn't late, and "2117 ms after its time" was the jump.
            # What a form scheduled belongs to the pass that is over.)
            if entry.owner == :user && entry.epoch.nil? && !batch.empty?
              MB::Sound.live_error(LateBlock.new("Scheduled block for #{entry.description}: the timeline jumped while it ran, so its commands were skipped"))
            end
          elsif deadline && pos >= deadline
            message = note_late(entry, time, pos, MB::U.clock_now - started)
            message += batch.empty? ? '' : '; its commands were skipped'
            MB::Sound.live_error(LateBlock.new(message))
          else
            # The block's commands are one undo step (see Session#undo)
            GCQuiet.during do
              Session.with_context(session: @session, time: time, source: :schedule) do
                Session.with_context_fields(typed: entry.typed, repeats: !entry.period.nil?) { @session.command(entry.description) { batch.each(&:call) } }
              end
            end
          end
          note_fine(entry)

        rescue StandardError, ScriptError => e
          raise if @raise_errors
          note_raise(entry, e)
        ensure
          @mutex.synchronize {
            if !entry.period && entry.status == :running
              entry.status = :ran
              @entries.delete(entry.id)
            end
          }
        end

        # Prints error +e+ of block +entry+, but not the one it printed last again
        # until it has run RAISES times without one.  A repeating block that raised
        # RAISES times in a row stops: his `every(1.beat) { plot :bass }` of
        # 2026-12-27 printed 1,000 lines over everything he read.
        def note_raise(entry, e)
          said = "#{e.class}: #{e.message}"
          new = entry.said != said || @session.old_blocks
          entry.said = said
          entry.fine = 0
          entry.raised = entry.raised.to_i + 1
          warn "Scheduled block for #{entry.description} raised #{said}\n\t#{e.backtrace&.first(5)&.join("\n\t")}" if new
          return if !entry.period || entry.raised < RAISES || @session.old_blocks

          stopped = @mutex.synchronize { @entries[entry.id].equal?(entry) && cancel_entry(entry) }
          warn "#{entry.label || entry.description} raised #{RAISES} times in a row, so it stopped (type its line again to run it again)" if stopped
        end

        def note_fine(entry)
          entry.raised = 0
          entry.fine = entry.fine.to_i + 1
          entry.said = nil if entry.fine >= RAISES
        end

        # Remembers how long a block ran, for the adaptive lookahead.
        def note_duration(seconds)
          @mutex.synchronize {
            @recent << seconds
            @recent.shift while @recent.length > RECENT_BLOCKS
          }
        end

        # Notes that the block for +entry+ (at +time+) finished after its
        # time (the timeline at +pos+).  Returns a message for LateBlock.
        def note_late(entry, time, pos, seconds)
          late = @transport.seconds_of(pos - time).to_f
          @mutex.synchronize {
            @late << { description: entry.description, time: time, late: late, seconds: seconds }
            @late.shift while @late.length > RECENT_BLOCKS
          }
          format('Scheduled block for %s ran %.0f ms and finished %.0f ms after its time (lookahead %.2f bars)',
            entry.description, seconds * 1000, late * 1000, (lookahead_whole_notes / @transport.bar_length).to_f)
        end

        # Starts the thread that runs scheduled blocks for a realtime session.
        def start_thread
          return if @thread&.alive?

          @queue ||= Queue.new
          @thread = Thread.new do
            while (item = @queue.pop)
              if item[0] == :background
                run_background(item[1])
                next
              end

              running = [item[0], MB::U.clock_now]
              @mutex.synchronize { @running = running }
              begin
                run(*item)
              ensure
                @mutex.synchronize { @running = nil if @running.equal?(running) }
              end
            end
          rescue Reset
            # #reset stopped a stuck block; a fresh thread takes the queue
          end
          @thread.name = 'MB::Sound::Session scheduler'
          @thread.priority = THREAD_PRIORITY
          # (hands the GVL to the render thread whenever that wakes: a
          # scheduled block held it up to 75 ms on the Mac i9 with the
          # tiles up; ui-perf-2.  Thread switches change nothing a block
          # computes: changes still land under the lock.)
          MB::Sound::UI::Yielding.join(@thread, render: @session.render_thread) if defined?(MB::Sound::UI::Yielding)
          Generative::Ahead.attach(self)
        end

        # Runs a background job (see #background), reporting errors.
        def run_background(job)
          job.call
        rescue StandardError => e
          warn "Background job failed on the scheduler thread: #{e.class}: #{e.message}"
        end
      end
    end
  end
end
