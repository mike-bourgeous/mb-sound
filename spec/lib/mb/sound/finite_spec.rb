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
    rest = Array.new(26) { graph.sample(800).dup }.last(17).reduce(:concatenate)
    expect(rest.isfinite.all?).to eq(true)
    expect(rest.abs.max).to be > 0.05
  end
end
