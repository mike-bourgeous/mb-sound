# jit-gc-1: scheduled minor collections on the render thread, an arm of the
# GC study at `latency :low` (off by default).
RSpec.describe(MB::Sound::GCTidy) do
  after { described_class.free_slots = nil }

  it 'is off by default and reads its threshold from MB_SOUND_GC_TIDY' do
    expect(described_class.from_env({})).to eq(nil)
    expect(described_class.free_slots).to eq(nil)
    expect(described_class.from_env({ 'MB_SOUND_GC_TIDY' => '200000' })).to eq(200_000)
    expect { described_class.from_env({ 'MB_SOUND_GC_TIDY' => 'lots' }) }.to output(/MB_SOUND_GC_TIDY is a count of free slots/).to_stderr
    expect(described_class.free_slots).to eq(nil)
  end

  it 'starts a minor collection after a write when few slots are free, at most every MIN_INTERVAL' do
    described_class.free_slots = 2**40
    described_class.instance_variable_set(:@last, 0.0) # (an earlier example's collection)
    GC.start # (no collection under way)
    count = GC.count
    n = described_class.count
    described_class.after_write
    expect(GC.count).to eq(count + 1)
    expect(described_class.count).to eq(n + 1)
    described_class.after_write
    expect(described_class.count).to eq(n + 1) # (too soon)

    described_class.free_slots = nil
    expect { described_class.after_write }.not_to change { GC.count }
  end

  it "collects on a realtime Session's render thread, not on other threads' writes" do
    described_class.free_slots = 2**40
    offline = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 1, sleep: false, buffer_size: 256), realtime: false,
      transport: MB::Sound::Sequence::Transport.new(bpm: 120))
    offline.add(0.1.constant, name: :hum)
    described_class.instance_variable_set(:@last, 0.0) # (the interval since an earlier example's collection)
    n = described_class.count
    5.times { offline.process_buffer }
    expect(described_class.count).to eq(n)

    out = MB::Sound::NullOutput.new(channels: 1, sleep: :virtual, buffer_size: 256)
    session = MB::Sound::Session.new(output: out, realtime: true)
    # (no collection under way: an incremental one started earlier in the
    # process, e.g. by the example above, would hold scheduled ones off)
    GC.start
    session.add(0.1.constant, name: :hum)
    expect(wait_until { out.consume(0.05); described_class.count > n }).to eq(true)
  ensure
    described_class.free_slots = nil
    offline&.close
    session&.close
    MB::Sound.rewind
  end
end
