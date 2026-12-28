RSpec.describe(MB::Sound::GraphNode::Dynamics::SimpleEnvelopeFollower) do
  it 'rises instantly to each peak and falls by decay_db every decay_s seconds' do
    f = described_class.new(sample_rate: 1000, decay_db: -6.0, decay_s: 0.1)
    out = f.process(Numo::DFloat[0.5, -1.0] .concatenate(Numo::DFloat.zeros(100)))
    expect(out[0]).to eq(0.5)
    expect(out[1]).to eq(1.0) # (the absolute value)
    expect(out[101]).to be_within(1e-7).of(-6.0.db.to_f)
    expect(out[51]).to be_within(1e-7).of(-3.0.db.to_f)
  end

  it 'reads Decibels decays and resets' do
    f = described_class.new(sample_rate: 48000, decay_db: -12.db)
    expect(f.decay_db).to eq(-12.0)
    f.process(Numo::DFloat[1.0])
    f.reset
    expect(f.process(Numo::DFloat[0.0])[0]).to eq(0.0)
  end

  it 'holds its peak with no decay' do
    expect(described_class.new(sample_rate: 48000, decay_db: 0).process(Numo::SFloat[1, 0, 0]).to_a).to eq([1, 1, 1])
    expect(described_class.new(sample_rate: 48000, decay_s: Float::INFINITY).process(Numo::SFloat[1, 0, 0]).to_a).to eq([1, 1, 1])
  end

  it 'reads Arrays, integers, other shapes, and complex values, in their own kind' do
    run = ->(x) { described_class.new(sample_rate: 48000, decay_db: 0).process(x) }
    expect(run.([0.5, -1.0, 0.0])).to eq([0.5, 1.0, 1.0])
    expect(run.(Numo::Int32[1, -3, 0])).to eq(Numo::Int32[1, 3, 3])
    expect(run.(Numo::SFloat[[0.5, 0], [-1, 0]])).to eq(Numo::SFloat[[0.5, 0.5], [1, 1]])
    expect(run.(Numo::SComplex[0.5i, 0])).to eq(Numo::SComplex[0.5, 0.5])
    d = Numo::DFloat[0.5, 0]
    run.(d.inplace)
    expect(d).to eq(Numo::DFloat[0.5, 0.5])
  end
end
