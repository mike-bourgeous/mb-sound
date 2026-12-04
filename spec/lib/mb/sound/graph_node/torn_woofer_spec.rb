RSpec.describe(MB::Sound::GraphNode::TornWoofer, :aggregate_failures) do
  def collect(node, total, size = 800)
    sizes = Array(size).cycle
    out = []
    n = 0
    while n < total
      len = [sizes.next, total - n].min
      buf = node.sample(len)
      break if buf.nil?
      out << buf.dup
      n += buf.length
    end
    SpecBuffers.join(out)
  end

  def rms(a) = Math.sqrt((a.cast_to(Numo::DFloat)**2).mean)

  let(:sig) { -> { 40.hz.saw.lp4(300) * 0.8 } }

  it 'builds every preset and driver' do
    described_class.preset_names.each do |p|
      out = collect(sig.().torn_woofer(p, seed: 1), 4800)
      expect(out.length).to eq(4800)
      expect(out.abs.max).to be > 0.01
    end
    described_class::DRIVERS.each_key do |d|
      expect(collect(sig.().torn_woofer(:torn, driver: d, seed: 1), 4800).abs.max).to be > 0.01
    end
    expect(collect(sig.().blown_speaker(seed: 1), 4800)).to eq(collect(sig.().torn_woofer(:torn_cone, seed: 1), 4800))
  end

  it 'sums its parts, and plays every part of a wrecked speaker' do
    whole = collect(sig.().torn_woofer(:wrecked, seed: 4), 9600)
    parts = described_class::PARTS.to_h { |p| [p, collect(sig.().torn_woofer(:wrecked, port: 1, seed: 4, only: p), 9600)] }
    with_port = collect(sig.().torn_woofer(:wrecked, port: 1, seed: 4), 9600)
    expect((with_port - parts.values.reduce(:+)).abs.max).to be < 1e-5
    expect((whole - (with_port - parts[:port])).abs.max).to be < 1e-5
    parts.except(:cap).each { |p, d| expect(d.abs.max).to be > 0, p.to_s }
    expect(parts[:cap].abs.max).to eq(0) # (the wrecked preset has no dust cap)
  end

  it 'scales the damage parts by damage:, not the cone' do
    cone = collect(sig.().torn_woofer(:torn_cone, seed: 4, damage: 0), 24000)
    torn = collect(sig.().torn_woofer(:torn_cone, seed: 4), 24000) - cone
    more = collect(sig.().torn_woofer(:torn_cone, seed: 4, damage: 3), 24000) - cone
    expect(rms(torn)).to be > 0.003
    expect(rms(more) / rms(torn)).to be_within(0.01).of(3)
  end

  it 'takes every level live: numbers, dB, nodes, and knobs give the same samples' do
    num = collect(sig.().torn_woofer(:torn, rub: 0.5, flaps: 2, seed: 4), 9600)
    db = collect(sig.().torn_woofer(:torn, rub: -6.0206.db, flaps: 6.0206.db, seed: 4), 9600)
    node = collect(sig.().torn_woofer(:torn, rub: 0.5.constant, flaps: 2.constant, damage: 1.constant, seed: 4), 9600)
    expect((db - num).abs.max).to be < 1e-5
    expect((node - num).abs.max).to be < 1e-5

    allow(MB::Sound).to receive(:knob).with(:rattle).and_return(0.5.constant)
    knob = collect(sig.().torn_woofer(:torn, rub: :rattle, flaps: 2, seed: 4), 9600)
    expect((knob - num).abs.max).to be < 1e-5
  end

  it 'moves a level while playing' do
    step = 0.constant.until(0.1).and_then(1.constant)
    out = collect(sig.().torn_woofer(:wrecked, only: :screech, screech: step, seed: 4), 14400)
    expect(out[0...4800].abs.max).to eq(0)
    expect(out[7200..].abs.max).to be > 0.01
  end

  it 'screeches on low and high notes' do
    low = collect(40.hz.saw.lp4(1000).at(0.4).torn_woofer(:wrecked, only: :screech, seed: 4), 24000)
    high = collect(330.hz.saw.lp4(3000).at(0.4).torn_woofer(:wrecked, only: :screech, seed: 4), 24000)
    expect(20 * Math.log10(rms(low) / rms(high))).to be_within(9).of(0)
  end

  it 'gives the same output at any buffer size' do
    build = -> { sig.().torn_woofer(:kicked_in, port: 0.5, seed: 9) }
    ref = collect(build.(), 9600, 800)
    # (one-sample buffers over the first 2400 samples: the cone's start,
    # its first events, and the impulses' rings)
    expect(collect(build.(), 2400, 1)).to eq(ref[0...2400])
    [[128], *slow_tier([[37, 800, 5]])].each do |sizes|
      expect(collect(build.(), 9600, sizes)).to eq(ref), sizes.to_s
    end
  end

  it 'runs per channel on a stereo bundle' do
    st = 50.hz.saw.stereo.torn_woofer(:blown)
    expect(st.channel_count).to eq(2)
    expect(st[0].sample(800).length).to eq(800)
  end

  it 'names what it knows when given something it does not' do
    expect { 50.hz.sine.torn_woofer(:torn_cone, tears: 0.5) }.to raise_error(ArgumentError, /tears.*did you mean :tear/)
    expect { 50.hz.sine.torn_woofer(:shreded) }.to raise_error(ArgumentError, /shredded/)
    expect { 50.hz.sine.torn_woofer(only: :hiss) }.to raise_error(ArgumentError, /wind/)
    expect { 50.hz.sine.torn_woofer(:woofer_15) }.to raise_error(ArgumentError, /driver: :woofer_15/)
    expect { 50.hz.sine.torn_woofer(driver: :woofer_13) }.to raise_error(ArgumentError, /woofer_12|woofer_15/)
    expect { 50.hz.sine.torn_woofer(rub: -3) }.to raise_error(ArgumentError, /-3.db/)
  end

  it 'prints and loads back as Ruby' do
    g = (50.hz.saw * 0.5).torn_woofer(:blown, driver: :woofer_15, rub: 0.3.constant, seed: 2)
    code = g.to_ruby
    expect(code).to eq('(50.hz.saw * 0.5).torn_woofer(:blown, driver: :woofer_15, rub: 0.3.constant, seed: 2)')
    g2 = MB::Sound::GraphIO.load(MB::Sound::GraphIO.dump(g, name: 'woofer'))
    expect(g2.sample(4800).to_a).to eq(g.sample(4800).to_a)
  end

  it 'lists its presets in the library' do
    expect(MB::Sound::Library.index.find('torn cone').map(&:name)).to include(:torn_cone)
  end
end
