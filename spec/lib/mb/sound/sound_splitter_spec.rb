# Cutting at silences (record-split-1): bin/split.rb and bin/record.rb --split.
RSpec.describe(MB::Sound::SoundSplitter, :aggregate_failures) do
  # Bursts at [start, length, level] in +frames+ of silence.
  def bursts(frames, *list)
    x = Numo::SFloat.zeros(frames)
    list.each { |at, n, level| x[at...(at + n)] = level }
    x
  end

  # [[first frame, frame after the last, data], ...] of +channels+ given in
  # blocks of +sizes+ frames, in turn.
  def pieces(channels, sizes = [800], **opts)
    s = described_class.new(sample_rate: 48000, **opts)
    out = []
    take = ->(event, v) {
      case event
      when :start then out << [v, nil, []]
      when :data then out.last[2] << v
      when :stop then out.last[1] = v
      end
    }
    at = 0
    sizes.cycle do |n|
      break if at >= channels[0].length
      s.push(channels.map { |c| c[at...[at + n, c.length].min] }, &take)
      at += n
    end
    s.finish(&take)
    out.map { |a, b, d| [a, b, Array.new(channels.length) { |c| Numo::SFloat[*d.flat_map { |x| x[c].to_a }] }] }
  end

  it 'gives the same pieces at every block size, each the audio between its frames' do
    r = Random.new(5)
    x = bursts(200_000, [30_000, 5_000, 0.3], [36_000, 9_000, 0.05], [120_100, 20_003, 0.9]) + Numo::SFloat[*Array.new(200_000) { r.rand(-1e-4..1e-4) }]
    y = Numo::SFloat.new(200_000).seq / 1e9
    all = [[800], [97, 4000, 3], [240], [200_000]].map { |sizes| pieces([x, y], sizes) }
    expect(all[0].map { |a, b, _| [a, b] }).to eq([[27_600, 49_920], [117_600, 144_960]])
    all.each { |list| expect(list.map { |a, b, _| [a, b] }).to eq(all[0].map { |a, b, _| [a, b] }) }
    all << pieces([x[25_000...45_000], y[25_000...45_000]], [1]).map { |a, b, d| [a + 25_000, b + 25_000, d] }
    all.flatten(1).each do |a, b, data|
      expect(data[0]).to eq(x[a...b])
      expect(data[1]).to eq(y[a...b])
    end
  end

  it 'keeps a sound together over gaps shorter than gap:, and through a fall to the release level' do
    x = bursts(96_000, [10_000, 4_800, 0.5], [30_000, 4_800, 0.5])
    expect(pieces([x]).length).to eq(1)
    expect(pieces([x], gap: 0.2).length).to eq(2)
    fading = bursts(96_000, [10_000, 4_800, 0.5], [14_800, 48_000, 10**(-55 / 20.0)])
    expect(pieces([fading])[0][1]).to be > 62_000
    expect(pieces([fading], release: -52)[0][1]).to be < 22_000
  end

  it 'takes a sound on any channel, and leaves out clicks and what stays under the threshold' do
    quiet = Numo::SFloat.zeros(48_000)
    expect(pieces([quiet, bursts(48_000, [10_000, 4_800, -0.5])]).length).to eq(1)
    expect(pieces([bursts(48_000, [10_000, 20, 0.9])])).to be_empty
    expect(pieces([bursts(48_000, [10_000, 20_000, 10**(-51 / 20.0)])])).to be_empty
  end

  it 'starts at the first frame and ends at the last when sound is there' do
    x = bursts(10_001, [0, 10_001, 0.5])
    expect(pieces([x], [333]).map { |a, b, d| [a, b, d[0].length] }).to eq([[0, 10_001, 10_001]])
  end

  it 'takes decibels either way and refuses levels over 0 dB and negative times' do
    expect(described_class.new(sample_rate: 48000, threshold: -40.db).threshold).to be_within(1e-9).of(-40)
    expect(described_class.new(sample_rate: 48000, threshold: -40).release).to eq(-50)
    expect { described_class.new(sample_rate: 48000, threshold: 3) }.to raise_error(ArgumentError, /0 or under/)
    expect { described_class.new(sample_rate: 48000, gap: -1) }.to raise_error(ArgumentError, /gap: is a number of seconds/)
    expect { described_class.new(sample_rate: 48000, threshold: -40, release: -30) }.to raise_error(ArgumentError, /not under/)
  end
end
