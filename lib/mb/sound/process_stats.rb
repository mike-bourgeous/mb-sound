require 'etc'
require_relative 'fast_latency'

module MB
  module Sound
    # Process and machine statistics with one implementation per platform
    # (proc-stats-1, 2026-12-10): the process's resident memory, available
    # and total memory, the CPU model, load averages, the machine's busy CPU
    # time, and scheduler run delay.  Linux reads /proc; macOS asks the
    # kernel through FastLatency (task_info, host_statistics64, sysctl).
    # Readings with no equivalent on a platform return nil, so the feature
    # using them turns itself off (macOS has no per-thread run delay).
    #
    # Every /proc path in lib/, spec/, and bin/ goes through here or names
    # its platform check in spec/proc_paths_spec.rb's allow-list.
    #
    #     MB::Sound::ProcessStats.rss        # => 412_000_256 (bytes)
    #     MB::Sound::ProcessStats.rss_mb     # => 392.9
    #     MB::Sound::ProcessStats.cpu_model  # => "Intel(R) Core(TM) i9-9880H CPU @ 2.30GHz"
    module ProcessStats
      # Readings common to every platform.
      module Common
        # The process's resident set size in bytes, or nil.  Allocates
        # nothing (the spec suite's memory cap thread calls it every 0.25 s
        # while examples count allocations; FastLatency.rss_bytes: Linux
        # /proc/self/statm, macOS task_info).
        def rss
          FastLatency.rss_bytes
        end

        # Scheduler run delay in seconds (time runnable but waiting for a
        # CPU) of +thread+, or of the whole process (every thread's sum)
        # without one; nil where the kernel doesn't count it.
        def run_delay(thread = nil)
          nil
        end

        # Makes this process the first one the system ends when memory runs
        # out (a helper whose work can be done again).  Returns true, or nil
        # where the system has no such order.
        def end_first!
          nil
        end

        # The path of a schedstat file holding the run delay of the thread
        # with native id +native_id+ in its second field (for readers that
        # keep the file open: spec/support/run_delay.rb), or nil.
        def schedstat_path(native_id)
          nil
        end

        # Machine-wide pressure stall information is readable (Linux PSI).
        def psi?
          false
        end
      end

      # Linux: /proc.
      module Linux
        include Common

        # Bytes of memory available for new work without swapping
        # (MemAvailable), or nil.
        def memory_available
          meminfo_kb('MemAvailable')&.*(1024)
        end

        # Bytes of physical memory (MemTotal), or nil.
        def memory_total
          meminfo_kb('MemTotal')&.*(1024)
        end

        # The CPU's model name, or nil (no "model name" line on some ARM
        # kernels).
        def cpu_model
          File.foreach('/proc/cpuinfo').find { |l| l.start_with?('model name') }&.split(':', 2)&.last&.strip
        rescue SystemCallError
          nil
        end

        # The 1, 5, and 15 minute load averages, or nil.
        def load_average
          File.read('/proc/loadavg').split.first(3).map(&:to_f)
        rescue SystemCallError
          nil
        end

        # Busy CPU seconds of the whole machine since boot (user, nice,
        # system, irq, softirq, steal), or nil.  In a container this is the
        # VM's or host's count: other containers' work counts too.
        def cpu_busy_seconds
          line = File.foreach('/proc/stat').first or return nil
          f = line.split.drop(1).map(&:to_i) # user nice system idle iowait irq softirq steal ...
          return nil if f.length < 8

          (f[0] + f[1] + f[2] + f[5] + f[6] + f[7]) / Float(Etc.sysconf(Etc::SC_CLK_TCK))
        rescue SystemCallError
          nil
        end

        def run_delay(thread = nil)
          if thread
            return nil unless thread.native_thread_id
            File.read("/proc/self/task/#{thread.native_thread_id}/schedstat").split[1].to_i / 1e9
          else
            # (the process: every thread's sum.  /proc/self/schedstat is
            # the main thread's alone, which the Mac's Docker VM once
            # counted as 8 s of delay in 8 s while it slept, at load 0.46)
            files = Dir.glob('/proc/self/task/*/schedstat')
            return nil if files.empty?
            files.sum { |f| (File.read(f).split[1].to_i rescue 0) } / 1e9
          end
        rescue SystemCallError, NoMethodError
          nil
        end

        def schedstat_path(native_id)
          return nil unless native_id
          path = "/proc/self/task/#{native_id}/schedstat"
          File.readable?(path) ? path : nil
        end

        def psi?
          File.readable?('/proc/pressure/cpu')
        end

        def end_first!
          File.write('/proc/self/oom_score_adj', '1000')
          true
        rescue SystemCallError
          nil
        end

        private

        def meminfo_kb(key)
          File.read('/proc/meminfo')[/^#{key}:\s+(\d+)/, 1]&.to_i
        rescue SystemCallError
          nil
        end
      end

      # macOS: the kernel through FastLatency (host_statistics64, sysctl,
      # getloadavg).  No per-thread run delay and no PSI (nil, false).
      module Darwin
        include Common

        # Bytes of free, inactive, speculative, and purgeable memory (what
        # vm_stat counts as reclaimable), or nil.
        def memory_available
          FastLatency.system_sample[:mem_available]
        end

        # Bytes of physical memory (sysctl hw.memsize), or nil.
        def memory_total
          FastLatency.system_sample[:mem_total]
        end

        # The CPU's brand string (sysctl machdep.cpu.brand_string), or nil.
        def cpu_model
          FastLatency.cpu_model
        end

        # The 1, 5, and 15 minute load averages (getloadavg), or nil.
        def load_average
          FastLatency.system_sample.values_at(:load1, :load5, :load15).then { |l| l.all? ? l : nil }
        end

        # Busy CPU seconds of the whole machine (user, system, and nice
        # ticks of HOST_CPU_LOAD_INFO), or nil.
        def cpu_busy_seconds
          s = FastLatency.system_sample
          return nil unless s[:cpu_user]

          (s[:cpu_user] + s[:cpu_system] + s[:cpu_nice]) / Float(Etc.sysconf(Etc::SC_CLK_TCK))
        end
      end

      # Elsewhere: resident memory if FastLatency can read it, nil for the
      # rest.
      module Other
        include Common

        def memory_available = nil
        def memory_total = nil
        def cpu_model = nil
        def load_average = nil
        def cpu_busy_seconds = nil
      end

      # :linux, :darwin, or :other.
      PLATFORM =
        case RUBY_PLATFORM
        when /linux/ then :linux
        when /darwin/ then :darwin
        else :other
        end

      extend({ linux: Linux, darwin: Darwin }.fetch(PLATFORM, Other))

      class << self
        # True on Linux (/proc is there).
        def linux?
          PLATFORM == :linux
        end

        # True on macOS.
        def darwin?
          PLATFORM == :darwin
        end

        # The process's resident set size in MB, or nil.
        def rss_mb
          (b = rss) && b / 1048576.0
        end
      end
    end
  end
end
