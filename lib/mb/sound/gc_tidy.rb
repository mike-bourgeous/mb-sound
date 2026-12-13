module MB
  module Sound
    # Scheduled minor collections on the render thread, right after it
    # wrote a buffer (jit-gc-1, 2026-12-12: an arm of the GC study at
    # `latency :low`; off by default).
    #
    # Ruby collects when an allocation finds no free slot, on whichever
    # thread allocated: often a console line's build or the render thread
    # in the middle of a buffer.  With MB_SOUND_GC_TIDY=N (or
    # GCTidy.free_slots = N), the render thread, after each write, starts a
    # minor collection itself once fewer than N slots are free, at most
    # every MIN_INTERVAL seconds and only while no collection is under way,
    # so the collection lands where the output queue is fullest.  It asks
    # for lazy sweeping and incremental marking (immediate_sweep: false,
    # immediate_mark: false), so a major Ruby has decided on (a full heap
    # after the last minor, an old-object or malloc limit) starts there
    # too and marks in steps.  Writes from other threads (offline renders)
    # never collect.
    module GCTidy
      # Seconds between two scheduled collections at least.
      MIN_INTERVAL = 0.1

      @free_slots = nil
      @last = 0.0
      @count = 0

      class << self
        # The free-slot threshold (nil: off).
        attr_reader :free_slots

        # Collections started so far.
        attr_reader :count

        # Sets the free-slot threshold (nil or 0 turns it off).
        def free_slots=(n)
          n = n&.to_i
          @free_slots = n && n > 0 ? n : nil
        end

        # The threshold from MB_SOUND_GC_TIDY (a slot count), read at load.
        def from_env(env = ENV)
          v = env['MB_SOUND_GC_TIDY'].to_s.strip
          n = v.empty? ? nil : Integer(v, 10, exception: false)
          warn "MB_SOUND_GC_TIDY is a count of free slots (got #{v.inspect}); scheduled collections stay off" if n.nil? && !v.empty?
          self.free_slots = n
        end

        # Called by the render thread after each write (Session#write_output).
        def after_write
          n = @free_slots or return
          return if GC.stat(:heap_free_slots) >= n
          return unless GC.latest_gc_info(:state) == :none

          now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          return if now - @last < MIN_INTERVAL

          @last = now
          @count += 1
          GC.start(full_mark: false, immediate_mark: false, immediate_sweep: false)
        end
      end

      from_env
    end
  end
end
