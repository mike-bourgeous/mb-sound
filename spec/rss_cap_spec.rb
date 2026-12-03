# The per-process resident memory cap of spec runs (spec/support/rss_cap.rb).
RSpec.describe(RssCap) do
  def rss_mb = File.read('/proc/self/status')[/^VmRSS:\s+(\d+)/, 1].to_i / 1024

  # Each example runs its own watcher in place of the process's one
  around do |ex|
    RssCap.stop
    ex.run
  ensure
    RssCap.stop
    RssCap.start(RssCap.cap_mb) if RssCap.cap_mb
  end

  it 'reads its cap from the environment, off under memcheck' do
    expect(RssCap.cap_mb({})).to eq(RssCap::DEFAULT_MB)
    expect(RssCap.cap_mb({ 'MB_SOUND_SPEC_RSS_CAP' => '8192' })).to eq(8192)
    expect(RssCap.cap_mb({ 'MB_SOUND_SPEC_RSS_CAP' => 'off' })).to be_nil
    expect(RssCap.cap_mb({ 'MB_SOUND_MEMCHECK' => '1' })).to be_nil
    expect { RssCap.cap_mb({ 'MB_SOUND_SPEC_RSS_CAP' => '6 GB' }) }.to raise_error(ArgumentError)
  end

  # (examples counting GC.stat(:total_allocated_objects) see every thread)
  it 'reads resident memory without allocating' do
    io = File.open('/proc/self/statm')
    buf = String.new(capacity: 256)
    pages = RssCap.resident_pages(io, buf)
    expect(pages * Etc.sysconf(Etc::SC_PAGESIZE) / 1024 / 1024).to be_within(20).of(rss_mb)
    10.times { RssCap.resident_pages(io, buf) } # (the first calls fill method caches)
    # (a window's first GC.stat may count one object of its own)
    counts = Array.new(3) do
      GC.disable
      a = GC.stat(:total_allocated_objects)
      1000.times { RssCap.resident_pages(io, buf) }
      GC.stat(:total_allocated_objects) - a
    ensure
      GC.enable
    end
    expect(counts.min).to eq(0), counts.inspect
  ensure
    GC.enable
    io&.close
  end

  it 'fails the running example once the process passes the cap' do
    cap = (rss_mb / 1.2).to_i
    expect {
      expect {
        RssCap.current = RSpec.current_example
        RssCap.start(cap, interval: 0.005)
        500.times { sleep 0.01 }
      }.to raise_error(RssCap::Exceeded, /passed the spec cap of #{cap} MB .*rss_cap_spec\.rb:\d+ \(RssCap fails the running example/)
    }.to output(/passed the spec cap/).to_stderr
  end

  it 'exits the process past the hard limit' do
    codes = Queue.new
    expect {
      RssCap.start(1, interval: 0.005, exit: ->(code) { codes << code; RssCap.instance_variable_set(:@stop, true) })
      expect(codes.pop(timeout: 5)).to eq(3)
      RssCap.thread.join(5)
    }.to output(/passed the spec cap of 1 MB.*the process exits/).to_stderr
  end
end
