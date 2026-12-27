# frozen_string_literal: true

module MB
  module Sound
    class DeviceOutput
      # What is known of each dropout while nothing probes (ui-waves-2: of
      # fifteen in one evening's take nobody could say why).  Every
      # DeviceOutput has one, told of each write (#wrote): it reads three
      # clocks (the time, Ruby's GC time, the writing thread's CPU time), so
      # when the sound card ran dry since the write before, it can say where
      # the time between went.  Take#save_debug writes the ones since its
      # start under the line they came after.
      #
      # A guess from sums: `dropouts` (DropoutProbe) watches the threads and
      # says who held what.  Allocates nothing on a write without a dropout.
      class DropoutLog
        # Dropouts kept, over all outputs.
        LIMIT = 1000

        # Seconds between writes past which the output was idle, not late.
        IDLE = 2.0

        # The share of the lost time that makes a cause.
        DOMINANT = 0.4

        # +count+ dropouts by +at+ (MB::U.clock_now) and their +cause+:
        # - :gc: garbage collection took much of the time
        # - :render: the writing thread computed for much of it
        # - :waiting: it stood between two writes without computing (Ruby's
        #   lock held by another thread, a lock, the system)
        # - :os_wake: it slept in the write, waiting for room, and woke late
        # - :unknown: no write was late by itself
        # Times in seconds: +away+ between the writes, +inside+ the write,
        # +gc+ and +cpu+ over both, +queue+ the output queue's length.
        Entry = Data.define(:at, :count, :cause, :away, :inside, :gc, :cpu, :queue) do
          # As a take's comment has it, +start+ being the take's:
          # "dropout at 139.21 s: gc (31 ms between two writes, 2 ms in the
          # write; GC 28 ms, computing 30 ms; queue 50 ms)".
          def text(start)
            ms = ->(s) { "#{(s * 1000).round} ms" }
            "#{count == 1 ? 'dropout' : "#{count} dropouts"} at #{format('%.2f', at - start)} s: #{cause} (#{ms.(away)} between two writes, " \
              "#{ms.(inside)} in the write; GC #{ms.(gc)}, computing #{ms.(cpu)}; queue #{ms.(queue)})"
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

          # The likely cause (see Entry).
          def cause(away:, inside:, gc:, cpu:, queue:)
            lost = away + inside
            return :gc if gc >= DOMINANT * lost && gc >= DOMINANT * queue
            return :unknown if lost < queue / 2
            return :os_wake if inside > away
            cpu >= DOMINANT * away ? :render : :waiting
          end
        end

        def initialize
          reset(0)
        end

        # Starts over (a reopened output, with +underruns+ so far).
        def reset(underruns)
          @underruns = underruns
          @left = nil
          @gc = @cpu = 0
        end

        # The writing thread, after each write: it +entered+ and +left+
        # #write then (MB::U.clock_now), the sound card has run dry
        # +underruns+ times in all, and the queue holds +queue+ seconds.
        def wrote(entered, left, underruns, queue)
          gc = GC.total_time
          cpu = Process.clock_gettime(Process::CLOCK_THREAD_CPUTIME_ID, :nanosecond)
          if underruns > @underruns && @left && left - @left < IDLE
            t = { away: entered - @left, inside: left - entered, gc: (gc - @gc) / 1e9, cpu: (cpu - @cpu) / 1e9, queue: queue }
            t[:cpu] = 0.0 if t[:cpu] < 0 # (another thread writes now)
            DropoutLog.add(Entry.new(at: left, count: underruns - @underruns, cause: DropoutLog.cause(**t), **t))
          end
          @underruns = underruns
          @left = left
          @gc = gc
          @cpu = cpu
        end
      end
    end
  end
end
