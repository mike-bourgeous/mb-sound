RSpec.describe(MB::Sound::GraphNode::Wavesets, :aggregate_failures) do
  def collect(node, total = 1e9, size = 800)
    sizes = Array(size).cycle
    out = []
    n = 0
    while n < total
      len = [sizes.next, total - n].min
      buf = node.sample(len)
      break if buf.nil? || buf.empty?
      out << buf.dup
      n += buf.length
    end
    SpecBuffers.join(out)
  end

  # Up-crossings of zero in +data+ (sample indices where it goes from <= 0 to > 0).
  def ups(data)
    (1...data.length).count { |i| data[i - 1] <= 0 && data[i] > 0 }
  end

  def rms(a) = Math.sqrt((a.cast_to(Numo::DFloat)**2).mean)

  let(:sine) { -> { 110.hz.sine.at(0.8).until(0.5) } }

  it 'passes the input through, delayed by its latency, with no operations' do
    w = sine.().wavesets
    out = collect(w)
    dry = collect(sine.())
    expect(w.latency).to eq(1920 + 64) # (40 ms max + the margin)
    expect(out.length).to eq(dry.length + w.latency)
    expect(out[0...w.latency].abs.max).to eq(0)
    expect(out[w.latency..]).to eq(dry)
  end

  it 'passes the input through without latency when stretching' do
    w = sine.().wavesets(stretch: true)
    expect(w.latency).to eq(0)
    expect(collect(w)).to eq(collect(sine.()))
  end

  it 'finds one waveset per cycle on the core detector, cutting long ones at max and merging short ones below min' do
    w = sine.().wavesets
    collect(w)
    expect(w.stats[:wavesets]).to be_within(1).of(55)
    expect(w.stats[:forced]).to eq(0)

    w = 20.hz.sine.until(0.5).wavesets(max: 0.01)
    collect(w)
    expect(w.stats[:forced]).to be_between(40, 50) # (50 ms cycles cut every 10 ms: 4 or 5 cuts each)

    w = sine.().wavesets(min: 0.02)
    collect(w)
    expect(w.stats[:wavesets]).to be_within(1).of(18) # (9.1 ms cycles merge in threes to reach 20 ms)
  end

  it 'repeats each kept unit and skips the next ones to keep time' do
    w = sine.().wavesets(repeat: 3)
    out = collect(w)
    expect(out.length).to be_between(24000 + w.latency, 24000 + w.latency + 2 * 437)
    expect(w.stats[:dropped]).to be_within(2).of(36) # (two of every three)
    # The first unit (samples 0...437, to the first crossing) plays three times
    lat = w.latency
    dry = collect(sine.())
    3.times { |k| expect(out[(lat + 437 * k)...(lat + 437 * (k + 1))]).to eq(dry[0...437]) }
  end

  it 'substitutes a sine of the same length, phase, and peak' do
    w = sine.().wavesets(substitute: :sine)
    out = collect(w)
    lat = w.latency
    expect((out[lat + 500...lat + 23000] - collect(sine.())[500...23000]).abs.max).to be < 0.01
  end

  it 'makes an octave-down square with substitute: :square, group: 2' do
    out = collect(sine.().wavesets(substitute: :square, group: 2))
    expect(ups(out)).to be_within(1).of(28)
    expect(out.abs.max).to be_within(0.01).of(0.8)
  end

  it 'changes the pitch by octaves with multiply and divide' do
    expect(ups(collect(sine.().wavesets(multiply: 2)))).to be_within(2).of(110)
    expect(ups(collect(sine.().wavesets(divide: 2)))).to be_within(2).of(28)
  end

  it 'omits units by keyword fractions: one of every n, a of every b, or a seeded chance' do
    quiet = ->(opts) {
      w = sine.().wavesets(**opts)
      out = collect(w)
      (out[w.latency...(w.latency + 24000)].abs < 1e-9).count / 24000.0
    }
    expect(quiet.(omit_every: 2)).to be_within(0.03).of(0.5)
    expect(quiet.(omit_every: 3)).to be_within(0.03).of(1 / 3.0)
    expect(quiet.(omit_every: [2, 3])).to be_within(0.03).of(2 / 3.0)
    expect(quiet.(omit_chance: 0.3, seed: 1)).to be_within(0.1).of(0.3)

    a = collect(sine.().wavesets(omit_chance: 0.3, seed: 1))
    b = collect(sine.().wavesets(omit_chance: 0.3, seed: 1))
    c = collect(sine.().wavesets(omit_chance: 0.3, seed: 2))
    expect(a).to eq(b)
    expect(a).not_to eq(c)
  end

  it 'reverses units' do
    w = 110.hz.ramp.at(0.5).until(0.2).wavesets(reverse_every: 1, hysteresis: 0.1)
    out = collect(w)
    lat = w.latency
    seg = out[(lat + 1000)...(lat + 1400)].cast_to(Numo::DFloat)
    falling = (1...seg.length).count { |i| seg[i] < seg[i - 1] }
    expect(falling).to be > 350 # (a rising ramp played backwards falls)
  end

  it 'shuffles only nearby, short units' do
    # A 2 kHz sine with a 50 Hz tone burst every 0.1 s: the short units
    # shuffle within 25 ms windows, the long ones stay where they were
    src = -> { (2000.hz.sine.at(0.3) + 50.hz.sine.at(0.6) * (10.hz.square.at(0..1))).until(0.5) }
    w = src.().wavesets(shuffle: 8, seed: 3)
    out = collect(w)
    dry = collect(src.())
    lat = w.latency
    expect(w.latency).to eq(1920 + 64 + 1200)
    # The loudness envelope stays in place (no unit moved further than
    # the window): RMS per 10 ms matches the dry's
    10.upto(45) do |k|
      d = rms(dry[(k * 480)...((k + 1) * 480)])
      o = rms(out[(lat + k * 480)...(lat + (k + 1) * 480)])
      expect(o).to be_within(0.25 * d + 0.02).of(d)
    end
    expect(out[lat...(lat + 24000)]).not_to eq(dry[0...24000])
  end

  it 'replaces each run of units with its loudest (CDP REPLACE)' do
    # Alternating loud and quiet cycles: with replace: 2 every cycle is loud
    src = -> { (100.hz.sine * 50.hz.square.at(0.2..1)).until(0.4) }
    plain = collect(src.().wavesets)
    rep = collect(src.().wavesets(replace: 2))
    expect(rms(rep)).to be > rms(plain) * 1.2
  end

  it 'adds harmonics to each unit (CDP HARMONIC)' do
    out = collect(sine.().wavesets(harmonics: [0, 1]))
    expect(ups(out)).to be_within(2).of(110) # (only the second harmonic: an octave up)
    mixed = sine.().wavesets(harmonics: [1, 1])
    m = collect(mixed)
    expect(m.abs.max).to be <= 0.8 + 1e-6 # (amplitudes scaled to sum to 1)
  end

  it 'silences units outside a band of frequencies (CDP FILTER)' do
    src = -> { 100.hz.sine.until(0.25).and_then(400.hz.sine.until(0.25)) }
    w = src.().wavesets(band: 50..200)
    out = collect(w)
    lat = w.latency
    expect(rms(out[(lat + 1000)...(lat + 11000)])).to be > 0.5
    expect(out[(lat + 13000)...(lat + 23000)].abs.max).to eq(0)
    w2 = src.().wavesets(band: 200.hz..1000.hz)
    out2 = collect(w2)
    expect(out2[(w2.latency + 1000)...(w2.latency + 11000)].abs.max).to eq(0)
  end

  it 'shapes each unit by a power curve (CDP QUIRK)' do
    w = sine.().wavesets(quirk: 3)
    out = collect(w)
    expect(out.abs.max).to be_within(0.01).of(0.8)
    # (a sine cubed: RMS sqrt(5/16) / sqrt(1/2) = 0.79 of the sine's)
    expect(rms(out[(w.latency + 1000)...(w.latency + 23000)]) / rms(collect(sine.())[1000...23000])).to be_within(0.01).of(0.79)
  end

  it 'ramps runs of units (CDP ENVEL)' do
    w = sine.().wavesets(envelope: :rise, envelope_units: 4)
    out = collect(w)
    lat = w.latency
    # The first unit of each run is quiet, the last loud
    first = out[(lat + 437 * 4)...(lat + 437 * 5)]
    last = out[(lat + 437 * 7)...(lat + 437 * 8)]
    expect(rms(last)).to be > rms(first) * 3
  end

  it 'morphs repeats toward the next unit (CDP INTERPOLATE)' do
    src = -> { 100.hz.sine.at(0.2).until(0.2).and_then(100.hz.sine.at(0.8).until(0.2)) }
    hard = src.().wavesets(repeat: 4, stretch: true)
    soft = src.().wavesets(repeat: 4, stretch: true, interpolate: true)
    h = collect(hard)
    s = collect(soft)
    # Around the jump the morph has in-between levels
    peaks = ->(d) { (0...(d.length / 480)).map { |k| d[(k * 480)...((k + 1) * 480)].abs.max.round(2) } }
    expect(peaks.(s).uniq.length).to be > peaks.(h).uniq.length
  end

  it 'gives the same output at any buffer size' do
    sets = [
      { repeat: 3 }, { substitute: :sine, group: 2 }, { reverse_chance: 0.5, shuffle: 4, seed: 3 },
      { average: 4, omit_every: 3 }, { multiply: 2 }, { divide: 3 }, { repeat: 2, stretch: true },
      { replace: 3, harmonics: [1, 0.5], quirk: 2, envelope: :trough, band: 50..2000, interpolate: true, repeat: 2 },
    ]
    sets.each do |opts|
      build = -> { (110.hz.saw.lp4(900) + 0.37.hz.lfo.at(0.2)).until(0.3).wavesets(**opts) }
      ref = collect(build.(), 1e9, 800)
      [[1], [128], *slow_tier([[37, 800, 5]])].each do |sizes|
        total = sizes == [1] ? 3000 : 1e9 # (one-sample buffers over the start)
        expect(collect(build.(), total, sizes)).to eq(total == 3000 ? ref[0...3000] : ref), "#{opts} at #{sizes}"
      end
    end
  end

  it 'cuts at crossings of a detect node and accepts Decibels hysteresis' do
    noisy = -> { (110.hz.sine.at(0.5) + MB::Sound.noise(seed: 3).at(0.05)).until(0.5) }
    plain = noisy.().wavesets
    collect(plain)
    steady = noisy.().wavesets(detect: 110.hz.sine.until(0.5))
    collect(steady)
    hyst = noisy.().wavesets(hysteresis: -20.db)
    collect(hyst)
    expect(plain.stats[:wavesets]).to be > 100
    expect(steady.stats[:wavesets]).to be_within(1).of(55)
    expect(hyst.stats[:wavesets]).to be_within(2).of(55)
  end

  it 'runs per channel on a stereo bundle' do
    st = 110.hz.saw.stereo.wavesets(repeat: 2)
    expect(st.channel_count).to eq(2)
    expect(st[0].sample(800).length).to eq(800)
  end

  it 'explains bad settings, naming the working form of a guess' do
    expect { 1.hz.sine.wavesets(omit: 0.3) }.to raise_error(ArgumentError, /omit_every: 3.*omit_chance: 0.3/)
    expect { 1.hz.sine.wavesets(reverse: true) }.to raise_error(ArgumentError, /reverse_every/)
    expect { 1.hz.sine.wavesets(repeats: 2) }.to raise_error(ArgumentError, /did you mean repeat:/)
    expect { 1.hz.sine.wavesets(omit_every: 0) }.to raise_error(ArgumentError, /whole number n/)
    expect { 1.hz.sine.wavesets(omit_chance: 2) }.to raise_error(ArgumentError, /probability/)
    expect { 1.hz.sine.wavesets(repeat: 0) }.to raise_error(ArgumentError, /whole number/)
    expect { 1.hz.sine.wavesets(substitute: :noise) }.to raise_error(ArgumentError, /sine/)
    expect { 1.hz.sine.wavesets(min: 0.05) }.to raise_error(ArgumentError, /below max/)
    expect { 1.hz.sine.wavesets(band: 400..100) }.to raise_error(ArgumentError, /go up/)
    expect { 1.hz.sine.wavesets(envelope: :wobble) }.to raise_error(ArgumentError, /:rise/)
    expect { 1.hz.sine.wavesets(harmonics: [1], multiply: 2) }.to raise_error(ArgumentError, /not both/)
  end

  it 'prints and loads back as Ruby' do
    g = 110.hz.saw.until(0.2).wavesets(repeat: 2, omit_every: [1, 3], band: 50..400, seed: 4)
    expect(g.to_ruby).to eq('110.hz.saw.until(0.2).wavesets(repeat: 2, omit_every: [1, 3], band: 50..400, seed: 4)')
    g2 = MB::Sound::GraphIO.load(MB::Sound::GraphIO.dump(g, name: 'wavesets'))
    expect(collect(g2)).to eq(collect(110.hz.saw.until(0.2).wavesets(repeat: 2, omit_every: [1, 3], band: 50..400, seed: 4)))
  end
end
