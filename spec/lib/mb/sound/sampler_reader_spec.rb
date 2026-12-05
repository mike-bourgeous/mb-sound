RSpec.describe('Sampler reads: 2x levels and the 6-point interpolator (sampler-reader-1)', :aggregate_failures) do
  let(:w) { MB::Sound::Wavetable }
  let(:mirror) { MB::Sound::Sampler::KernelRuby }

  # A Hann-windowed sine of +freq+ Hz at +rate+ (no edges to ring).
  def windowed_sine(freq, n: 40000, rate: 44100.0)
    t = Numo::DFloat.new(n).seq
    Numo::NMath.sin(t * (2 * Math::PI * freq / rate)) * (0.5 - 0.5 * Numo::NMath.cos(t * (2 * Math::PI / n)))
  end

  # The RMS error in dB (re a full-scale sine) of +interp+ reading a table
  # of windowed_sine(+freq+) at +speed+, against the exact values.
  def read_error(freq, interp, speed: 0.737, rate: 44100.0)
    n = 40000
    table = w.new(mode: :sample, data: Numo::SFloat.cast(windowed_sine(freq, n: n, rate: rate)), root: 261.6, sample_rate: rate)
    spec = table.kernel_spec(48000, interp)
    code = w::INTERPOLATIONS.fetch(interp)
    sum = 0.0
    count = 1500
    count.times do |i|
      u = 15000 + i * speed + 0.123
      v = w::KernelRuby.value(spec, u, speed, 0.0, code)
      ex = Math.sin(2 * Math::PI * freq / rate * u) * (0.5 - 0.5 * Math.cos(2 * Math::PI * u / n))
      sum += (v - ex)**2
    end
    20 * Math.log10(Math.sqrt(sum / count) / Math.sqrt(0.5))
  end

  it 'reads the emphasized 2x levels within -105 dB, better than :optimal reads 4x levels' do
    # (measured 2026-12-05: :optimal6 -127/-116/-108/-107 dB, :optimal
    # -118/-102/-99/-100 dB at 1, 9, 15, 18 kHz of 44.1 kHz data)
    [1000, 9000, 15000, 18000].each do |f|
      e6 = read_error(f, :optimal6)
      e4 = read_error(f, :optimal)
      expect(e6).to be < -105, "#{f} Hz: #{e6.round(1)} dB"
      expect(e6).to be < e4 + 1, "#{f} Hz: #{e6.round(1)} vs #{e4.round(1)} dB"
    end
  end

  it 'has a DC gain of one at every position, to the rounding of the printed coefficients' do
    # (the printed coefficients are rounded: their DC gain is off by up to
    # 6e-8, -144 dB, varying with the position)
    k = w::KernelRuby::OPTIMAL6
    expect(2 * (k[0][0] + k[0][1] + k[0][2])).to be_within(1e-7).of(1.0)
    row = Numo::SFloat.ones(1, 2 * w::GUARD + 8)
    [0.0, 0.25, 0.5, 0.9].each do |t|
      expect(w::KernelRuby.interpolate(row, 0, nil, 0.0, 2 + t, 5, w::GUARD)).to be_within(1e-7).of(1.0)
    end
  end

  it 'stores sample levels at 2x for :optimal6 and at 4x for every other interpolation' do
    table = w.new(mode: :sample, data: Numo::SFloat.cast(windowed_sine(500, n: 10000)), root: 261.6, sample_rate: 44100)
    l6 = table.levels(:optimal6)
    l4 = table.levels(:optimal)
    expect(l6[0].rate).to be_within(0.01).of(2.0)
    expect(l4[0].rate).to be_within(0.01).of(4.0)
    expect(table.levels(:cubic)[0].rate).to be_within(0.01).of(4.0)
    expect(l6.map(&:bandwidth)).to eq(l4.map(&:bandwidth))
    expect(l6.sum { |l| l.data.size }).to be < 0.55 * l4.sum { |l| l.data.size }

    # Cycle-mode levels keep OVERSAMPLE (4x) for any interpolation
    cyc = w.from_harmonics([1.0, 0.5, 0.25])
    expect(cyc.levels(:optimal6)[0].count).to eq(cyc.levels(:optimal)[0].count)

    # The kernel spec cache keeps the readers apart
    expect(table.kernel_spec(48000, :optimal6)[4][0]).to be_within(0.01).of(2.0)
    expect(table.kernel_spec(48000, :optimal)[4][0]).to be_within(0.01).of(4.0)
    fresh = MB::Sound::Sample[Numo::SFloat.cast(windowed_sine(500, n: 10000))].audio.table(0)
    part = fresh.kernel_spec(48000, :optimal6, reach: 1.0)
    expect(part).to be_a(w::PartialSpec)
    expect(part[4][0]).to be_within(0.01).of(2.0)
    expect(fresh.kernel_spec(48000, :optimal, reach: 1.0)[4][0]).to be_within(0.01).of(4.0)
  end

  it 'is the sampler default; interpolation: :optimal is the 4x 4-point read' do
    expect(MB::Sound::Sampler::INTERPOLATION).to eq(:optimal6)
    s = MB::Sound::Sample[Numo::SFloat.cast(windowed_sine(700, n: 6000))]
    inst = MB::Sound::Sampler::Instrument.new { |i| i.region(s) }
    specs, regions = inst.kernel_tables(0, 48000)
    expect(regions[0, mirror::INTERP]).to eq(5)
    expect(specs[0][4][0]).to be_within(0.01).of(2.0)
    specs, regions = inst.kernel_tables(0, 48000, interpolation: :optimal)
    expect(regions[0, mirror::INTERP]).to eq(3)
    expect(specs[0][4][0]).to be_within(0.01).of(4.0)
  end

  # Plays +inst+'s first region through the kernel with +interp+ at note
  # +note+ for +n+ samples (one note-on at 0).
  def play(inst, interp, note, n)
    specs, regions = inst.kernel_tables(0, 48000, interpolation: interp)
    code = w::INTERPOLATIONS.fetch(interp)
    st = Numo::DFloat.zeros(mirror::STATE_LENGTH)
    st[mirror::LAST_REGION] = -1
    trig = Numo::SFloat.zeros(n)
    trig[0] = 1
    out = Numo::SFloat.zeros(n)
    MB::Sound::FastSampler.play(out, specs, regions, st, Numo::DFloat.zeros(128), Numo::UInt64[1], [trig, note.to_f, nil, nil, 0.0, 0.0, nil],
                                [440.0, 64, -1, code, nil, 0.0, 144, 0])
    Numo::DFloat.cast(out)
  end

  it 'differs from the 4x read by -100 dB or less at and away from the recorded pitch' do
    # Noise band-limited to 20 kHz at 44.1 kHz (recordings seldom fill the
    # last kHz below Nyquist, where both readers' levels roll off alike)
    r = Random.new(3)
    n = 30000
    x = Numo::DFloat.cast(Array.new(n) { r.rand * 2 - 1 })
    spec = Numo::Pocketfft.rfft(x)
    spec[(20000.0 * n / 44100).ceil..] = 0
    x = Numo::Pocketfft.irfft(spec)[0...n]
    x = x * (0.5 / x.abs.max) * (0.5 - 0.5 * Numo::NMath.cos(Numo::DFloat.new(n).seq * (2 * Math::PI / n)))
    s = MB::Sound::Sample.new(Numo::SFloat.cast(x), sample_rate: 44100)
    inst = MB::Sound::Sampler::Instrument.new { |i| i.region(s, root: 60) }
    [60, 57, 53, 48, 63, 67].each do |note|
      len = 20000
      a = play(inst, :optimal, note, len)
      b = play(inst, :optimal6, note, len)
      db = 10 * Math.log10(((b - a)**2).sum / (a**2).sum)
      expect(db).to be < -100, "note #{note}: #{db.round(1)} dB"
    end
  end
end
