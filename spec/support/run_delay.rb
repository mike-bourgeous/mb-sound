# Time threads spent runnable but waiting for a CPU: Linux's per-thread
# run delay (the second field of /proc/<pid>/task/<tid>/schedstat, in
# nanoseconds; counted by the scheduler's sched_info, no switch needed).
#
# Timing specs that bound how late a thread wakes (yielding_spec's GVL
# handover) measured the machine's load as much as the code: under 16 busy
# loops on the Mac container's 16 CPUs every run failed (fixes-25: wakes
# 5-100 ms late), most of it time the threads spent on a run queue.  They
# subtract that share (#mark before a wait, #since after), so what is left
# is what the code controls: a thread holding the GVL too long.
#
#     rd = RunDelay.new(render_thread, busy_thread)
#     mark = rd.mark
#     ... the wait ...
#     late -= rd.since(mark)
#
# Elsewhere (macOS has no per-thread run delay: ProcessStats.schedstat_path
# is nil) #since is always 0.0, and the bounds are measured raw as before.
class RunDelay
  # +threads+: the threads whose waits count (their native ids are read
  # now, so they must be running).
  def initialize(*threads)
    @files = threads.filter_map { |t|
      path = MB::Sound::ProcessStats.schedstat_path(t.native_thread_id)
      File.open(path) if path
    }
    @buf = String.new(capacity: 128)
  end

  # True if the run delay is measured (Linux).
  def available?
    !@files.empty?
  end

  # Each thread's run delay so far (nanoseconds; nil for a thread that
  # ended), into +into+ (reused if given).
  def mark(into = Array.new(@files.length))
    @files.each_with_index { |f, i| into[i] = read(f) }
    into
  end

  # The longest any of the threads waited for a CPU since +mark+
  # (seconds).  The longest, not the sum: two threads waiting at once
  # overlap, and subtracting their sum could hide a late handover.
  def since(mark)
    max = 0
    @files.each_with_index do |f, i|
      v = read(f)
      next unless v && mark[i]

      d = v - mark[i]
      max = d if d > max
    end
    max / 1e9
  end

  # Closes the schedstat files.
  def close
    @files.each(&:close)
    @files = []
  end

  private

  # The second field of a schedstat file, or nil once its thread ended.
  def read(f)
    f.pread(127, 0, @buf)
    i = @buf.index(' ') or return nil
    j = @buf.index(' ', i + 1) || @buf.length
    @buf[(i + 1)...j].to_i
  rescue Errno::ESRCH
    nil
  end
end
