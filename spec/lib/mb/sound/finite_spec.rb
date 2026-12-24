require_relative '../../../support/graph_sweep'

RSpec.describe(MB::Sound::Finite) do
  nan = Float::NAN
  inf = Float::INFINITY

  it 'takes a value that is not finite as 0' do
    expect([1.5, -0.0, nan, inf, -inf, Complex(nan, 1)].map { |v| described_class.value(v) }).to eq([1.5, -0.0, 0.0, 0.0, 0.0, 0.0])
    expect(described_class.floor(-1.5)).to eq(-2.0)
    expect(described_class.floor(inf)).to eq(inf)
  end

  it 'cleans a state in place, leaving what is not a number' do
    state = [1.0, nan, nil, -inf, 3]
    expect(described_class.state!(state)).to equal(state)
    expect(state).to eq([1.0, 0.0, nil, 0.0, 3])

    state = Numo::DFloat[nan, 2, inf]
    expect(described_class.state!(state)).to equal(state)
    expect(state).to eq(Numo::DFloat[0, 2, 0])
  end

  it 'returns a clean buffer itself and copies a bad one, frozen or not' do
    good = Numo::SFloat[1, 2].freeze
    expect(described_class.clean(good)).to equal(good)

    whole = Numo::Int32[1, 2]
    expect(described_class.clean(whole)).to equal(whole)

    bad = Numo::SFloat[1, nan, -inf].freeze
    expect(described_class.clean(bad)).to eq(Numo::SFloat[1, 0, 0])
    expect(bad[1]).to be_nan
  end

  it 'holds the last finite value of a buffer, or the one given before any' do
    good = Numo::SFloat[1, 2].freeze
    expect(described_class.hold(good, 5)).to equal(good)

    bad = Numo::SFloat[nan, 1, nan, inf, 2, -inf].freeze
    expect(described_class.hold(bad, 5)).to eq(Numo::SFloat[5, 1, 1, 1, 2, 2])
    expect(described_class.hold(bad, nan)[0]).to eq(0)
  end

  # The maintainer's line (nan-guard-1): a negative number has no 3.2 power
  it 'lets chebyshev, reverb, and a feedback delay go on after a power of a negative number' do
    MB::Sound.seed(1)
    position = 0
    source = 100.hz.sine.proc { |b|
      position += b.length
      position <= 4800 ? b**3.2 : b * 0.5
    }
    graph = source.chebyshev(h1: 1, h2: 0.06, h3: 0.28, h6: 0.23, h9: 0.02).delay(0.01, feedback: 0.5).reverb(:hall).outputs[0]
    expect((100.hz.sine**3.2).sample(800).isfinite.all?).to eq(false)
    rest = Numo::SFloat.hstack(Array.new(26) { graph.sample(800).dup }.last(17))
    expect(rest.isfinite.all?).to eq(true)
    expect(rest.abs.max).to be > 0.05
  end

  # (the loop's pitch track measures the filter with the same settings)
  it 'lets a feedback loop go on after a bad cutoff and quality in it, C and Ruby pitch tracks alike' do
    run = ->(kernel, value) do
      MB::Sound::Kernels.set(loop_pitch: kernel)
      bad = ->(ok) { ok.constant + GraphSweep::BadNumber.new(value, at: 900) }
      fc = bad.(1000)
      q = bad.(1)
      graph = 110.hz.saw.at(0.2).feedback(compensate: :pitch, sustain: true) { |fb, i| (i + fb * 0.8).filter(:lowpass, cutoff: fc, quality: q).delay(240.samples, smoothing: false) }
      Array.new(8) { graph.sample(800).dup }
    ensure
      MB::Sound::Kernels.set(loop_pitch: :c)
    end
    clean = run.(:c, 0.0)
    out = run.(:c, nan)
    expect(out).to all(satisfy { |b| b.isfinite.all? && b.abs.max < 0.4 })
    expect(out.last.abs.max).to be_within(0.05).of(clean.last.abs.max)
    expect(run.(:ruby, nan)).to eq(out)
  end

  # (a complex tone with one bad frequency, and any soft-synced tone with one
  # bad ratio, stayed NaN for good; check mode compares C and the mirrors)
  {
    'fm' => [0, ->(t, m) { t.fm(m) }],
    'pm' => [0, ->(t, m) { t.pm(m) }],
    'sync' => [2, ->(t, m) { t.sync(ratio: m) }],
    'softsync' => [2, ->(t, m) { t.softsync(ratio: m) }],
  }.each do |name, (value, build)|
    it "lets any wave go on after a bad number in its #{name}, C and Ruby alike" do
      %i[sine saw square triangle complex_sine complex_saw complex_square complex_triangle].each do |wave|
        [nan, inf, -inf].each do |bad|
          MB::Sound.kernels = :check
          graph = build.call(220.hz.send(wave), value.constant + GraphSweep::BadNumber.new(bad, at: 100))
          blocks = Array.new(3) { graph.sample(400).dup }
          expect(blocks[1..]).to all(satisfy { |b| b.isfinite.all? && b.abs.max > 0.1 }), "#{wave} #{bad}"
        ensure
          MB::Sound.kernels = :c
        end
      end
    end
  end
end
