RSpec.describe(MB::Sound::Surface::RingStyle) do
  def kind(*args, filter: nil, **opts) = described_class.kind(MB::Sound::Param.declare(*args, **opts), filter: filter)

  it "gives each kind of param its ring kind, as the maintainer assigned them on the unit" do
    expect(kind(:cutoff, 2400.hz)).to eq(:generic) # (which filter is not known)
    expect(kind(:cutoff, 2400.hz, filter: :lowpass)).to eq(:lowpass)
    expect(kind(:cutoff, 2400.hz, filter: :lp4)).to eq(:lowpass)
    expect(kind(:cutoff, 2400.hz, filter: :highpass)).to eq(:highpass)
    expect(kind(:hp_cutoff, 200.hz)).to eq(:highpass)
    expect(kind(:low_cut, 200.hz)).to eq(:highpass) # (a low cut is a high-pass)
    expect(kind(:lpf, 2000.hz)).to eq(:lowpass)
    expect(kind(:resonance, 0.3)).to eq(:quality)
    expect(kind(:q, 0.7)).to eq(:quality)
    expect(kind(:pan, 0.0, range: -1.0..1.0)).to eq(:pan)
    expect(kind(:offset, 0.0, range: -1.0..1.0)).to eq(:pan)
    expect(kind(:width, 1.0, range: 0.0..2.0)).to eq(:width)
    expect(kind(:bandwidth, 1.0, range: 0.1..4.0)).to eq(:width)
    expect(kind(:level, -6.db)).to eq(:level)
    expect(kind(:damping, 0.5, range: 0.0..1.0)).to eq(:generic) # (a reverb's damping is a control: no reverse bar)
    expect(kind(:voices, 4)).to eq(:steps)
    expect(kind(:mode, :tape, range: %i[tape bbd])).to eq(:steps)
    expect(kind(:attack, 0.01)).to eq(:generic)
    expect(described_class.kind(:spread)).to eq(:width)
    expect(described_class.kind(:anything)).to eq(:generic)
  end

  it 'keeps the reverse bar for display only, and every kind has a B-Control style' do
    styles = MB::Sound::BControl::Profile::RING_STYLES
    expect(described_class::DISPLAY_KINDS.keys).to eq([:reduction])
    expect(styles.keys.sort).to eq((described_class::KINDS.keys + described_class::DISPLAY_KINDS.keys).sort)
    expect(styles.values_at(:generic, :steps, :level, :lowpass, :highpass, :width, :quality, :pan, :reduction))
      .to eq(%w[12dot 1dot bar bar cut spread qual pan damp])
    names = MB::Sound::BControl::Profile::RING_STYLE_NAMES
    expect(styles.values - names.keys).to eq([]) # (every style named as the unit shows it)
    expect(names.transform_values(&:first)).to eq(
      'off' => 'OFF', '1dot' => '1d', '1dot/off' => '1d-', '12dot' => '2d', '12dot/off' => '2d-', 'bar' => 'Bar', 'bar/off' => 'Bar-',
      'spread' => 'Sprd', 'pan' => 'Pan', 'qual' => 'Qual', 'cut' => 'Cut', 'damp' => 'Damp'
    )
    expect(names.keys.grep(%r{/off})).to eq(%w[1dot/off 12dot/off bar/off]) # (none at zero: the manual's "-")
  end
end
