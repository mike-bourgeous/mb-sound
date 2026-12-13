RSpec.describe(MB::Sound::Surface::RingStyle) do
  def kind(*args, **opts) = described_class.kind(MB::Sound::Param.declare(*args, **opts))

  it 'gives each kind of param its ring kind' do
    expect(kind(:cutoff, 2400.hz)).to eq(:cutoff)
    expect(kind(:resonance, 0.3)).to eq(:resonance)
    expect(kind(:pan, 0.0, range: -1.0..1.0)).to eq(:pan)
    expect(kind(:offset, 0.0, range: -1.0..1.0)).to eq(:pan)
    expect(kind(:width, 1.0, range: 0.0..2.0)).to eq(:width)
    expect(kind(:level, -6.db)).to eq(:level)
    expect(kind(:damping, 0.5, range: 0.0..1.0)).to eq(:damping)
    expect(kind(:voices, 4)).to eq(:steps)
    expect(kind(:mode, :tape, range: %i[tape bbd])).to eq(:steps)
    expect(kind(:attack, 0.01)).to eq(:generic)
    expect(described_class.kind(:spread)).to eq(:width)
    expect(described_class.kind(:anything)).to eq(:generic)
  end
end
