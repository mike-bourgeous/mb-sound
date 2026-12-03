require 'etc'

# A per-process cap on resident memory for spec runs (fixes-22): a watcher
# thread reads /proc/self/statm every INTERVAL seconds and, once the process
# passes the cap, raises RssCap::Exceeded in the main thread, naming the
# running example, so it fails and the run goes on; past HARD_FACTOR times
# the cap (the main thread never got to the raise: GC off, a C loop) it
# prints the same and exits the process.  render_allocations_spec under
# MB_SOUND_KERNELS=check once grew to 27 GB before someone noticed; rake
# spec:parallel's growth list (support/rss_report.rb) shows only after a
# run ends.
#
#   MB_SOUND_SPEC_RSS_CAP=8192   # the cap in MB (default DEFAULT_MB)
#   MB_SOUND_SPEC_RSS_CAP=off    # no watcher (memcheck runs never start it)
#
# The watcher allocates nothing while it watches (a reused read buffer,
# digits parsed by hand), so allocation counts of examples that sample
# GC.stat across threads stay exact (meta_invariance_spec,
# render_allocations_spec).
module RssCap
  DEFAULT_MB = 6144
  INTERVAL = 0.25
  HARD_FACTOR = 1.5

  class Exceeded < RuntimeError; end

  @current = nil
  @thread = nil
  @ticks = 0

  class << self
    # The example running now (the watcher thread can't see RSpec's
    # thread-local current example).
    attr_accessor :current

    # How many times the watcher has read the process's memory.
    attr_reader :ticks, :thread

    # The cap in MB from the environment, or nil when off.
    def cap_mb(env = ENV)
      return nil if env['MB_SOUND_MEMCHECK'] == '1'

      v = env['MB_SOUND_SPEC_RSS_CAP'].to_s.strip
      return DEFAULT_MB if v.empty?
      return nil if %w[off 0 no false].include?(v.downcase)

      Integer(v, 10)
    end

    # Starts the watcher thread for +cap_mb+ (once).  +exit+ is what the
    # hard limit calls (a spec replaces it).
    def start(cap_mb, interval: INTERVAL, exit: ->(code) { Kernel.exit!(code) })
      return @thread if @thread&.alive?

      page = Etc.sysconf(Etc::SC_PAGESIZE)
      cap_pages = cap_mb * 1024 * 1024 / page
      hard_pages = (cap_pages * HARD_FACTOR).to_i
      io = File.open('/proc/self/statm')
      buf = String.new(capacity: 256)
      @stop = false
      @thread = Thread.new do
        raised = false
        until @stop
          pages = resident_pages(io, buf)
          @ticks += 1
          if pages > hard_pages
            $stderr.write("#{message(pages * page, cap_mb)}; past #{HARD_FACTOR} times the cap, the process exits\n")
            exit.call(3)
          elsif pages > cap_pages && !raised
            raised = true
            msg = message(pages * page, cap_mb)
            $stderr.write("#{msg}\n")
            Thread.main.raise(Exceeded, msg)
          end
          sleep interval
        end
      ensure
        io.close
      end
      @thread.name = 'spec rss cap'
      @thread.report_on_exception = true
      @thread
    end

    # Stops the watcher thread (specs of this module).
    def stop
      @stop = true
      @thread&.wakeup
      @thread&.join(5)
      @thread = nil
    rescue ThreadError
      @thread = nil
    end

    # Resident pages from /proc/self/statm's second field, read into +buf+
    # without allocating.
    def resident_pages(io, buf)
      io.pread(255, 0, buf)
      i = 0
      len = buf.bytesize
      i += 1 while i < len && buf.getbyte(i) != 32
      i += 1
      n = 0
      while i < len
        c = buf.getbyte(i)
        break if c < 48 || c > 57

        n = n * 10 + c - 48
        i += 1
      end
      n
    end

    def message(bytes, cap_mb)
      ex = @current
      where = ex ? "#{ex.location} (#{ex.full_description})" : 'outside an example'
      format('Resident memory %d MB passed the spec cap of %d MB (MB_SOUND_SPEC_RSS_CAP; spec/support/rss_cap.rb) in %s', bytes / 1024 / 1024, cap_mb, where)
    end
  end
end

if (cap = RssCap.cap_mb)
  RssCap.start(cap)
  RSpec.configure do |config|
    config.before(:each) { RssCap.current = RSpec.current_example }
    config.after(:each) { RssCap.current = nil }
  end
end
