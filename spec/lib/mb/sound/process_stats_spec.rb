RSpec.describe(MB::Sound::ProcessStats) do
  linux = described_class.linux?

  # +bytes+ of fresh, untouched memory: an anonymous mapping (IO::Buffer maps
  # buffers of a page or more).  A Numo array or String comes from the malloc
  # heap, which hands back memory freed earlier that is still resident, so
  # whether the resident set grows depended on what the process did before:
  # after 95 MB of 100 KB arrays were freed, filling a new 64 MB Numo array
  # grew it by 0 (batch55-fixes-1).
  def fresh_memory(bytes)
    old = Warning[:experimental]
    Warning[:experimental] = false # (IO::Buffer is experimental)
    IO::Buffer.new(bytes).tap { |b| raise "#{bytes} bytes weren't mapped" unless b.mapped? }
  ensure
    Warning[:experimental] = old
  end

  describe 'on this platform' do
    it 'reads the resident set size in bytes without allocating' do
      rss = described_class.rss
      expect(rss).to be_a(Integer)
      expect(rss).to be > 1048576
      expect(described_class.rss_mb).to be_within(50).of(rss / 1048576.0)

      10.times { described_class.rss } # (method caches)
      counts = Array.new(3) do
        GC.disable
        a = GC.stat(:total_allocated_objects)
        1000.times { described_class.rss }
        GC.stat(:total_allocated_objects) - a
      ensure
        GC.enable
      end
      expect(counts.min).to eq(0), counts.inspect
    end

    it 'sees a big allocation in the resident set size' do
      buf = fresh_memory(64 * 1048576)
      before = described_class.rss
      buf.clear(1)
      expect(described_class.rss - before).to be > 48 * 1048576
      expect(buf.get_value(:U8, 64 * 1048576 - 1)).to eq(1)
    ensure
      buf&.free
    end

    it 'reads available and total memory, the CPU model, load averages, and busy CPU time where the platform has them' do
      skip 'no machine readings on this platform' unless linux || described_class.darwin?

      expect(described_class.memory_total).to be > 256 * 1048576
      expect(described_class.memory_available).to be_between(0, described_class.memory_total)
      expect(described_class.load_average).to match([a_kind_of(Float), a_kind_of(Float), a_kind_of(Float)])
      expect(described_class.cpu_busy_seconds).to be > 0
      expect(described_class.cpu_model).to be_a(String).or(be_nil) # (no "model name" on some ARM kernels)
    end

    it 'reads run delay where the kernel counts it, nil elsewhere' do
      if linux && File.readable?('/proc/self/schedstat')
        expect(described_class.run_delay).to be >= 0
        expect(described_class.run_delay(Thread.current)).to be >= 0
        expect(described_class.schedstat_path(Thread.current.native_thread_id)).to eq("/proc/self/task/#{Thread.current.native_thread_id}/schedstat")
      else
        expect(described_class.run_delay).to be_nil
        expect(described_class.run_delay(Thread.current)).to be_nil
        expect(described_class.schedstat_path(Thread.current.native_thread_id)).to be_nil
      end
      expect(described_class.schedstat_path(nil)).to be_nil
    end
  end

  describe 'Linux' do
    before { skip 'Linux only' unless linux }

    it 'gives the same resident memory as /proc/self/status' do
      vm = File.read('/proc/self/status')[/^VmRSS:\s+(\d+)/, 1].to_i * 1024
      expect(described_class.rss).to be_within(16 * 1048576).of(vm)
    end

    it 'gives the same machine readings as /proc' do
      mem = File.read('/proc/meminfo')
      expect(described_class.memory_total).to eq(mem[/^MemTotal:\s+(\d+)/, 1].to_i * 1024)
      expect(described_class.memory_available).to be_within(512 * 1048576).of(mem[/^MemAvailable:\s+(\d+)/, 1].to_i * 1024)
      cpu = File.foreach('/proc/cpuinfo').find { |l| l.start_with?('model name') }&.split(':', 2)&.last&.strip
      expect(described_class.cpu_model).to eq(cpu)
      expect(described_class.psi?).to eq(File.readable?('/proc/pressure/cpu'))
    end

    # The child's growth, read in the child (a reading of the parent's
    # memory wouldn't move).  (Not the child's reading minus the parent's: a
    # forked child starts without the parent's resident file pages (shared
    # libraries, mapped files), 12 MB fewer in a bare process and more in a
    # spec process, so a 64 MB allocation once came out at 47.7 MB over the
    # parent's reading.)  Freed heap memory first, as an earlier example may
    # have left, which the child's allocation must not reuse.
    it 'reads a forked child its own resident memory' do
      r, w = IO.pipe
      pid = fork do
        r.close
        Array.new(300) { Numo::UInt8.new(100_000).fill(1) }.clear
        GC.start
        buf = fresh_memory(64 * 1048576)
        before = described_class.rss
        buf.clear(1)
        w.write("#{described_class.rss - before} #{buf.get_value(:U8, 0)}")
        w.close
        exit!(0)
      end
      w.close
      grew, one = r.read.split.map(&:to_i)
      r.close
      Process.wait(pid)
      expect(one).to eq(1)
      expect(grew).to be > 48 * 1048576
    end
  end

  # The macOS implementation, with FastLatency's macOS readings stubbed (the
  # real ones run in the maintainer's native suite)
  describe 'Darwin' do
    let(:darwin) { Object.new.extend(described_class::Darwin) }

    before do
      allow(MB::Sound::FastLatency).to receive(:system_sample).and_return(
        load1: 1.5, load5: 1.25, load15: 1.0,
        cpu_user: 1000, cpu_system: 500, cpu_nice: 100, cpu_idle: 9000,
        mem_available: 6 * 1024**3, mem_total: 16 * 1024**3
      )
      allow(MB::Sound::FastLatency).to receive(:cpu_model).and_return('Intel(R) Core(TM) i9-9880H CPU @ 2.30GHz')
    end

    it 'reads memory, load, CPU, and the CPU model through FastLatency' do
      expect(darwin.memory_available).to eq(6 * 1024**3)
      expect(darwin.memory_total).to eq(16 * 1024**3)
      expect(darwin.load_average).to eq([1.5, 1.25, 1.0])
      expect(darwin.cpu_busy_seconds).to eq(1600 / Float(Etc.sysconf(Etc::SC_CLK_TCK)))
      expect(darwin.cpu_model).to eq('Intel(R) Core(TM) i9-9880H CPU @ 2.30GHz')
      expect(darwin.rss).to eq(MB::Sound::FastLatency.rss_bytes).or be_within(16 * 1048576).of(MB::Sound::FastLatency.rss_bytes)
    end

    it 'has no run delay or PSI' do
      expect(darwin.run_delay).to be_nil
      expect(darwin.run_delay(Thread.current)).to be_nil
      expect(darwin.schedstat_path(Thread.current.native_thread_id)).to be_nil
      expect(darwin.psi?).to eq(false)
    end

    it 'returns nil for what the kernel did not give' do
      allow(MB::Sound::FastLatency).to receive(:system_sample).and_return({})
      allow(MB::Sound::FastLatency).to receive(:cpu_model).and_return(nil)
      expect([darwin.memory_available, darwin.memory_total, darwin.load_average, darwin.cpu_busy_seconds, darwin.cpu_model]).to all(be_nil)
    end
  end

  describe 'other platforms' do
    let(:other) { Object.new.extend(described_class::Other) }

    it 'returns nil for every machine reading' do
      expect([other.memory_available, other.memory_total, other.load_average, other.cpu_busy_seconds, other.cpu_model, other.run_delay]).to all(be_nil)
      expect(other.psi?).to eq(false)
    end
  end
end
