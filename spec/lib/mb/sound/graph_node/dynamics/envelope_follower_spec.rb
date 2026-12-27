RSpec.describe(MB::Sound::GraphNode::Dynamics::EnvelopeFollower, :aggregate_failures) do
  let(:klass) { MB::Sound::GraphNode::Dynamics::EnvelopeFollower }

  def arr(*data)
    MB::Sound::ArrayInput.new(data: data)
  end

  def noise(length, seed: 1, level: 1.0)
    rng = Random.new(seed)
    Numo::SFloat.cast(Array.new(length) { (rng.rand * 2 - 1) * level })
  end

  # Every output of +node+ rendered in buffers cycling through +sizes+ until
  # it ends; one SFloat per channel.
  def render(node, sizes = [800], limit = 200_000)
    outs = node.outputs
    lists = outs.map { [] }
    n = i = 0
    while n < limit
      bufs = outs.map { |o| o.sample(sizes[i % sizes.length]) }
      break if bufs.any?(&:nil?)
      bufs.each_with_index { |b, k| lists[k] << b.dup }
      n += bufs[0].length
      i += 1
    end
    lists.map { |l| SpecBuffers.join(l) }
  end

  def db(ratio) = 20 * Math.log10(ratio)

  describe 'kernel' do
    # Runs +ins+ in two calls through C and the mirror, comparing outputs and
    # states.
    def compare(ins, detector: :peak, link: true, in_db: false, times: [240.0, 4800.0, 480.0], coeffs: MB::Sound::Filter::HilbertIIR.new.allpass_coefficients)
      n = ins.find { |x| x.is_a?(Numo::NArray) }.length
      count = link ? 1 : ins.length
      params = Numo::DFloat[klass::DETECTORS.index(detector), link ? 1 : 0, in_db ? 1 : 0]
      size = count * 3 + ins.length * 2 * coeffs.length + 2
      st_c = Numo::DFloat.zeros(size)
      st_r = Numo::DFloat.zeros(size)
      cut = ->(v, r) { v.is_a?(Numo::NArray) ? v[r].dup : v }
      [0...(n / 3), (n / 3)...n].each do |r|
        c, ruby = Array.new(2) { Array.new(count) { Numo::SFloat.zeros(r.size) } }
        MB::Sound::FastDynamics.follower(c, ins.map { |x| cut.(x, r) }, params, times.map { |t| cut.(t, r) }, coeffs, st_c)
        klass.process_ruby(ruby, ins.map { |x| cut.(x, r) }, params, times.map { |t| cut.(t, r) }, coeffs, st_r)
        expect(c).to eq(ruby)
        expect(st_c).to eq(st_r)
      end
    end

    klass = MB::Sound::GraphNode::Dynamics::EnvelopeFollower
    klass::DETECTORS.each do |detector|
      it "matches the Ruby mirror with detector: :#{detector}, linked and not, linear and dB, with moving and zero times" do
        l = noise(2500)
        r = noise(2500, seed: 2, level: 0.3)
        l[900..1900] = 0
        moving = Numo::SFloat.linspace(-5, 900, 2500)
        compare([l], detector: detector)
        compare([l, r], detector: detector, in_db: true)
        compare([l, r, nil], detector: detector, link: false, times: [moving, moving.reverse.dup, moving])
        compare([l], detector: detector, times: [0, 0, 0])
      end
    end

    it 'recovers from values that are not finite' do
      x = noise(2500)
      x[100] = Float::NAN
      x[200] = Float::INFINITY
      klass::DETECTORS.each { |d| compare([x], detector: d) }
      klass::DETECTORS.each { |d| expect(render(arr(x).envelope(detector: d), [400])[0].isfinite.all?).to eq(true) }
    end

    it 'refuses arguments of the wrong shape' do
      ok = [[Numo::SFloat.zeros(8)], [0.5], Numo::DFloat[0, 1, 0], [0, 0, 0], Numo::DFloat[0, 0], Numo::DFloat.zeros(9)]
      expect(MB::Sound::FastDynamics.follower(*ok)[0].to_a).to eq([0.5] * 8)
      {
        0 => [Numo::SFloat.zeros(8), Numo::SFloat.zeros(8)], 1 => [], 2 => Numo::DFloat[0], 3 => [0],
        4 => Numo::DFloat[0, 0, 0], 5 => Numo::DFloat.zeros(8),
      }.each do |i, bad|
        args = ok.dup
        args[i] = bad
        expect { MB::Sound::FastDynamics.follower(*args) }.to raise_error(ArgumentError), "argument #{i}"
      end
      expect { MB::Sound::FastDynamics.follower(*ok[0..3], Numo::DFloat.zeros(34), Numo::DFloat.zeros(73)) }.to raise_error(ArgumentError, /two chains/)
    end
  end

  it 'reads a full-scale sine as 1 by peaks and by the Hilbert magnitude, and 0.71 by power' do
    { peak: 0.98..1.0, hilbert: 0.998..1.002, rms: 0.69..0.74 }.each do |detector, range|
      out = render(440.hz.sine.at(1).until(1).envelope(detector: detector))[0][24_000..]
      expect(out.min).to be >= range.begin, "#{detector} #{out.min}"
      expect(out.max).to be <= range.end, "#{detector} #{out.max}"
    end
  end

  it 'holds still on a low note with a fast release only by the Hilbert magnitude' do
    ripple = %i[peak hilbert].to_h { |d|
      out = render(55.hz.sine.at(1).until(1).envelope(attack: 0, release: 5.ms, detector: d))[0][24_000..]
      [d, db(out.max / out.min)]
    }
    expect(ripple[:hilbert]).to be < 0.05
    expect(ripple[:peak]).to be > 6
  end

  it 'rises over attack: and falls over release:, each as a time constant' do
    x = Numo::SFloat.zeros(48_000)
    x[4800...24_000] = 1
    out = render(arr(x).envelope(attack: 20.ms, release: 50.ms))[0]
    expect(out[4799]).to eq(0)
    expect(out[4800 + 960 - 1]).to be_within(0.001).of(1 - Math.exp(-1))
    expect(out[23_999]).to be_within(1e-6).of(1)
    expect(out[24_000 + 2400 - 1]).to be_within(0.001).of(Math.exp(-1))

    # (a slow attack doesn't slow the fall)
    slow = render(arr(x).envelope(attack: 0.2, release: 5.ms))[0]
    expect(slow[24_000 + 239]).to be_within(0.001).of(Math.exp(-1))
  end

  it 'gives one level for both sides, or one each with link: false' do
    l = 220.hz.sine.at(0.2).until(0.5)
    r = 330.hz.sine.at(0.8).until(0.5)
    linked = [l, r].channels.envelope
    expect(linked.channel_count).to eq(1)
    expect(render(linked)[0][12_000..].mean).to be_within(0.03).of(0.8)

    each = render([220.hz.sine.at(0.2).until(0.5), 330.hz.sine.at(0.8).until(0.5)].channels.envelope(link: false))
    expect(each.map { |o| o[12_000..].mean.round(1) }).to eq([0.2, 0.8])
  end

  it 'follows a sound through wavesets, whose own setting has that name' do
    expect(440.hz.sine.wavesets(envelope: :rise).envelope(release: 0.2).original_source).to be_a(klass)
  end

  it 'names every channel it reads as a source' do
    a = 220.hz.sine.named('a')
    b = 330.hz.sine.named('b')
    n = [a, b].channels.envelope(release: 2.hz.lfo.at(0.1..0.3).named('time'))
    expect(%w[a b time].map { |name| !n.find_by_name(name).nil? }).to all(eq(true))
  end

  it 'gives dB with db: true, -200 in silence' do
    out = render(arr(Numo::SFloat.ones(9600) * 0.1).envelope(db: true))[0]
    expect(out[-1]).to be_within(0.001).of(-20)
    expect(render(arr(Numo::SFloat.zeros(800)).envelope(db: true))[0].to_a.uniq).to eq([-200.0])
  end

  it 'reads a complex signal by its magnitude' do
    %i[peak hilbert].each do |d|
      out = render(440.hz.sine.at(1).until(0.5).hilbert.envelope(attack: 0, release: 0, detector: d))[0][12_000..]
      expect(out.minmax).to all(be_within(0.002).of(1))
    end
    imaginary = (440.hz.sine.at(1).until(0.5) * 1i).envelope(detector: :hilbert)
    expect(render(imaginary)[0][-1]).to be > 0.9
  end

  it 'gives the same output at any buffer size' do
    make = ->(d) { [arr(noise(9000)), arr(noise(9000, seed: 3, level: 0.2))].channels.envelope(detector: d, release: 20.hz.lfo.at(0.001..0.1)) }
    klass::DETECTORS.each { |d| expect(render(make.(d), [1, 37, 800, 129])).to eq(render(make.(d), [800])) }
  end

  it 'follows its times as nodes as it does numbers' do
    make = ->(a, r) { arr(noise(9600)).envelope(attack: a, release: r) }
    expect(render(make.(0.003.constant, 0.07.constant))).to eq(render(make.(0.003, 0.07)))
    fast = render(make.(0.001, Numo::SFloat.linspace(0.001, 0.2, 9600).then { |t| arr(t) }))[0]
    expect(fast[0..2000].stddev).to be > fast[-2000..-1].stddev
  end

  it 'goes on from its level when the detector turns, not from where that one was left' do
    { rms: :peak, hilbert: :peak, peak: :rms }.each do |first, other|
      node = arr(noise(4000).concatenate(noise(40_000, seed: 2, level: 0.001))).envelope(detector: first, release: 0.01)
      follower = node.original_source
      5.times { node.sample(800) }
      follower.detector = other
      30.times { node.sample(800) }
      follower.detector = first
      expect(node.sample(800).max).to be < 0.003, "#{first} after #{other}"
    end
  end

  it 'steadies a rich low note best by power' do
    ripple = %i[peak rms hilbert].to_h { |d|
      out = render(55.hz.saw.at(1).until(1).envelope(attack: 0, release: 5.ms, detector: d))[0][24_000..]
      [d, db(out.max / out.min)]
    }
    expect(ripple.min_by(&:last)[0]).to eq(:rms)
  end

  it 'refuses a detector it does not know' do
    expect { 440.hz.sine.envelope(detector: :loud) }.to raise_error(ArgumentError, /:peak, :rms, :hilbert/)
  end

  it 'prints itself as Ruby' do
    code = 440.hz.sine.envelope(detector: :hilbert, release: 0.2).to_ruby
    expect(code).to include('.envelope(', 'detector: :hilbert', 'release: 0.2')
    expect(440.hz.sine.hilbert.abs.to_ruby).to include('.hilbert_iir')
  end

  it 'is the kernel under SimpleEnvelopeFollower' do
    simple = MB::Sound::GraphNode::Dynamics::SimpleEnvelopeFollower.new(sample_rate: 48_000, decay_db: -5, decay_s: 0.1)
    x = noise(4800)
    tau = -1.0 / (48_000 * Math.log(simple.decay_per_sample))
    expect(simple.process(x)).to eq(render(arr(x).envelope(attack: 0, release: tau))[0])

    # (the 2021 loop, which compared with the level before its decay, so a
    # sample just under a peak read one sample's decay low)
    v = 0.0
    loop2021 = x.to_a.map { |s| v = s.abs > v ? s.abs : v * simple.decay_per_sample }
    simple.reset
    y = simple.process(x)
    expect((y / Numo::SFloat.cast(loop2021) - 1).abs.max).to be < 1.01 * (1 - simple.decay_per_sample) + 1e-7

    simple.reset
    z = x.dup
    expect(simple.process(z.inplace)).to eq(y)
    expect(z).to eq(y)
  end
end
