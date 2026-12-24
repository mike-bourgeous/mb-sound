RSpec.describe(MB::Sound::GraphNode::Crusher, :aggregate_failures) do
  # Samples +node+ in buffers of +size+ (an Integer or an Array cycled)
  # until +total+ samples.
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

  it 'crushes to 8 bits at 8000 Hz by default: a decimator, then a quantizer' do
    got = collect(110.hz.saw.at(0.7).crush, 4800)
    expect(got).to eq(collect(110.hz.saw.at(0.7).decimate(8000).aquantize(8.bits), 4800))
    expect(got.to_a.uniq.all? { |v| (v * 128).round == v * 128 }).to eq(true)
    steps = got.to_a.chunk_while { |a, b| a == b }.map(&:length)
    expect(steps.max).to be >= 6
  end

  it 'takes bits: and rate:, nil turning either off, and the jitter, seed, and interpolation of decimate' do
    expect(collect(220.hz.saw.crush(bits: 4, rate: 3000), 4800)).to eq(collect(220.hz.saw.decimate(3000).aquantize(4.bits), 4800))
    expect(collect(220.hz.saw.crush(bits: nil, rate: 3000), 4800)).to eq(collect(220.hz.saw.decimate(3000), 4800))
    expect(collect(220.hz.saw.crush(bits: 5, rate: nil), 4800)).to eq(collect(220.hz.saw.aquantize(5.bits), 4800))
    expect(collect(220.hz.saw.crush(bits: nil, rate: nil), 4800)).to eq(collect(220.hz.saw, 4800))
    jit = collect(220.hz.saw.crush(bits: 6, rate: 5000, jitter: 0.3, seed: 4, interpolation: :linear), 4800)
    expect(jit).to eq(collect(220.hz.saw.decimate(5000, jitter: 0.3, seed: 4, interpolation: :linear).aquantize(6.bits), 4800))
    expect(collect(220.hz.saw.crush(rate: 3000.hz), 2000)).to eq(collect(220.hz.saw.crush(rate: 3000), 2000))
  end

  it 'blends after both reductions' do
    dry = collect(220.hz.saw, 4800)
    wet = collect(220.hz.saw.crush(bits: 3, rate: 4000), 4800)
    half = collect(220.hz.saw.crush(bits: 3, rate: 4000, mix: 0.4), 4800)
    expect((half - (wet * 0.4 + dry * 0.6)).abs.max).to be < 1e-6
    expect((collect(220.hz.saw.crush(bits: 3, rate: 4000, mix: 0), 4800) - dry).abs.max).to be < 1e-7
  end

  it 'takes nodes for its settings, the same at any buffer size, a whole moving depth matching the fixed one' do
    make = -> { 110.hz.saw.crush(bits: 0.5.hz.lfo.at(2..10), rate: 0.7.hz.lfo.at(500..9000), jitter: 0.4, seed: 7, mix: 0.3.hz.lfo.at(0..1)) }
    a = collect(make.(), 9600, 800)
    b = collect(make.(), 9600, [1, 7, 128, 33])
    expect(b).to eq(a)
    node = make.()
    expect(node.sources.keys).to eq(%i[input rate bits mix])
    expect(node.param_info.keys).to eq(%i[bits rate mix dither])
    expect(collect(220.hz.saw.crush(bits: 6.constant, rate: 4000), 4800)).to eq(collect(220.hz.saw.crush(bits: 6, rate: 4000), 4800))
  end

  it 'declares its settings as Params, the ranges the inspector shows' do
    node = 220.hz.saw.crush
    expect(described_class::PARAMS.values).to all(be_a(MB::Sound::Param))
    expect(node.param_info[:bits].value).to eq(8.0)
    expect(node.param_info[:bits].range).to eq(1.0..24.0)
    expect(node.param_info[:rate].value).to eq(8000.0)
    expect(node.params).to eq(bits: 8.0, rate: 8000.0, mix: 1.0, dither: 0.0)
    expect(220.hz.saw.crush(rate: nil).params.keys).to eq(%i[bits mix dither])
  end

  it 'has the alias bitcrush, prints back as crush, and describes itself' do
    expect(collect(220.hz.saw.bitcrush(bits: 4), 1000)).to eq(collect(220.hz.saw.crush(bits: 4), 1000))
    expect(220.hz.saw.bitcrush(bits: 4, rate: 6000, mix: 0.5).to_ruby).to include('220.hz.saw.crush(bits: 4, rate: 6000, mix: 0.5)')
    expect(220.hz.saw.crush.to_s).to eq('Crusher 8 bits, 8000 Hz')
    expect(220.hz.saw.crush(rate: nil, mix: 0.5).to_s).to eq('Crusher 8 bits, mix 0.5')
  end

  it 'runs per channel on bundles and ends with its input' do
    out = MB::Sound.stereo(220.hz.saw, 330.hz.saw).crush(bits: MB::Sound.channels(4, 8))
    expect(out).to be_a(MB::Sound::GraphNode::Channels)
    expect(out.outputs.map(&:bits)).to eq([4.0, 8.0])

    input = MB::Sound::ArrayInput.new(data: [Numo::SFloat.ones(1000) * 0.3])
    expect(collect(input.crush, 5000).length).to eq(1000)
  end

  it 'rejects bad settings, naming the bit depth when given a step' do
    expect { 220.hz.saw.crush(bits: 8.bits) }.to raise_error(ArgumentError, /bits: is a bit depth: crush\(bits: 8\)/)
    expect { 220.hz.saw.crush(bits: :x) }.to raise_error(ArgumentError, /bits/)
    expect { 220.hz.saw.crush(rate: :x) }.to raise_error(ArgumentError, /rate/)
    expect { 220.hz.saw.crush(jitter: 2) }.to raise_error(ArgumentError, /jitter/)
  end
end
