RSpec.describe(MB::Sound::TapTempo) do
  it 'gives the tempo from the fourth tap, averaging the last eight, and starts again after a pause' do
    taps = []
    expect([0.0, 0.5, 1.0].map { |t| described_class.tap(taps, t) }).to eq([nil, nil, nil])
    expect(described_class.tap(taps, 1.5)).to eq(120.0)
    10.times { |i| described_class.tap(taps, 2.0 + i * 0.48) }
    expect(taps.length).to eq(8)
    expect(described_class.tap(taps, 2.0 + 10 * 0.48)).to eq(125.0)
    expect(described_class.tap(taps, 20.0)).to be_nil # (a pause: one tap again)
    expect(taps).to eq([20.0])
  end

  it 'sets the tempo from the console with tap_tempo' do
    MB::Sound.rewind
    s = MB::Sound::Session.new(realtime: false)
    MB::Sound::Session.with_context(session: s) do
      now = [100.0]
      allow(MB::U).to receive(:clock_now) { now[0] }
      expect(3.times.map { now[0] += 0.4; MB::Sound.tap_tempo }).to eq([1, 2, 3])
      now[0] += 0.4
      expect(MB::Sound.tap_tempo).to eq(150.0)
      expect(MB::Sound.bpm.to_f).to eq(150.0)
    end
  ensure
    s&.close
    MB::Sound::Sequence.transport.bpm = 120
    MB::Sound.rewind
  end
end
