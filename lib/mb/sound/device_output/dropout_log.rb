# frozen_string_literal: true

module MB
  module Sound
    class DeviceOutput
      # What is known of each dropout while nothing probes (ui-waves-2: of
      # fifteen in one evening's take nobody could say why).  Every
      # DeviceOutput has one, told of each write (#wrote): it reads a few
      # clocks (the time, Ruby's GC time, the writing thread's and the
      # process's CPU time), so when the sound card ran dry, it can say where
      # the time went since the queue was last full.  Take#save_debug writes
      # the ones since its start under the line they came after.
      #
      # A guess from sums: `dropouts` (DropoutProbe) watches the threads and
      # says who held what.  Allocates nothing on a write without a dropout.
      class DropoutLog
        # Dropouts kept, over all outputs.
        LIMIT = 1000

        # Seconds between two writes past which the output was idle, not late.
        IDLE = 2.0

        # Seconds in a write that mean it waited for room: the queue was full.
        WAITED = 0.0002

        # The share of the time that makes a cause.
        DOMINANT = 0.4

        # +count+ dropouts by +at+ (MB::U.clock_now) and their +cause+:
        # - :gc: garbage collection took much of the time
        # - :render: the writing thread computed for much of it (one slow
        #   buffer, or many a little too slow)
        # - :gvl: it didn't, and another thread of this process did, probably
        #   holding Ruby's lock
        # - :os_wake: it slept in a write, waiting for room, and woke late
        # - :waiting: nothing computed between two writes (a lock, the
        #   system, or a pause between sounds)
        # - :unknown: too little time passed to empty the queue
        # Times in seconds since the queue was last full (or ran dry):
        # +away+ outside of writes, +inside+ them, +gc+, +cpu+ (the writing
        # thread's), +others+ (the process's other threads'); +queue+ is the
        # output queue's length.
        Entry = Data.define(:at, :count, :cause, :away, :inside, :gc, :cpu, :others, :queue) do
          # As a take's comment has it, +start+ being the take's:
          # "dropout at 139.21 s: gc (31 ms outside of writes, 2 ms in them;
          # GC 28 ms, computing 30 ms, other threads 0 ms; queue 50 ms)".
          def text(start)
            ms = ->(s) { "#{(s * 1000).round} ms" }
            "#{count == 1 ? 'dropout' : "#{count} dropouts"} at #{format('%.2f', at - start)} s: #{cause} (#{ms.(away)} outside of writes, " \
              "#{ms.(inside)} in them; GC #{ms.(gc)}, computing #{ms.(cpu)}, other threads #{ms.(others)}; queue #{ms.(queue)})"
          end
        end

        @entries = []
        @lock = Mutex.new

        class << self
          # Keeps +entry+ (the writing thread, after a dropout).
          def add(entry)
            @lock.synchronize {
              @entries << entry
              @entries.shift if @entries.length > LIMIT
            }
          end

          # The entries from +time+ (MB::U.clock_now) on, oldest first.
          def since(time) = @lock.synchronize { @entries.select { |e| e.at >= time } }

          # The likely cause (see Entry); +room+ is how much sound was queued
          # at the start of the times.
          def cause(away:, inside:, gc:, cpu:, others:, room:)
            lost = away + inside
            return :gc if gc >= DOMINANT * lost && gc >= DOMINANT * room
            return :unknown if lost < room / 2
            return :render if cpu >= DOMINANT * lost
            return :gvl if others >= DOMINANT * lost
            inside > away ? :os_wake : :waiting
          end
        end

        def initialize
          reset(0)
        end

        # Starts over (a reopened output, with +underruns+ so far).
        def reset(underruns)
          @underruns = underruns
          @left = nil
          @away = @inside = @room = 0.0
          @gc = @cpu = @all = 0
        end

        # The sound ends here on purpose: what runs dry before the next write
        # is no dropout.
        def pause
          @left = nil
        end

        # The writing thread, after each write: it +entered+ and +left+
        # #write then (MB::U.clock_now), the sound card has run dry
        # +underruns+ times in all, and the queue holds +queue+ seconds.
        def wrote(entered, left, underruns, queue)
          gc = GC.total_time
          cpu = Process.clock_gettime(Process::CLOCK_THREAD_CPUTIME_ID, :nanosecond)
          all = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID, :nanosecond)
          fresh = @left.nil? || left - @left >= IDLE
          unless fresh
            @away += entered - @left
            @inside += left - entered
          end
          dry = underruns - @underruns
          if dry > 0 && !fresh
            mine = (cpu - @cpu) / 1e9
            mine = 0.0 if mine < 0 # (another thread writes now)
            others = (all - @all) / 1e9 - mine
            others = 0.0 if others < 0
            t = { away: @away, inside: @inside, gc: (gc - @gc) / 1e9, cpu: mine, others: others }
            DropoutLog.add(Entry.new(at: left, count: dry, cause: DropoutLog.cause(**t, room: @room), **t, queue: queue))
          end
          @underruns = underruns
          @left = left
          full = left - entered >= WAITED
          return unless fresh || dry > 0 || full
          # (the times start over: from a full queue, or an empty one)
          @room = full ? queue : 0.0
          @away = @inside = 0.0
          @gc = gc
          @cpu = cpu
          @all = all
        end
      end
    end
  end
end
