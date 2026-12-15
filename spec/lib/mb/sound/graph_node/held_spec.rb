# Holding = constant (live-params-2): a knob or Constant at rest in a
# number's place plays exactly as the number (GraphNode::Held), and a
# setting a node reads while building (quantize's increment) keeps the
# number's algorithm.
RSpec.describe(MB::Sound::GraphNode::Held, :aggregate_failures) do
  def run(node, buffers: 32)
    SpecBuffers.join(buffers.times.map { node.sample(128).dup })
  end

  def sig
    MB::Sound.seed(1)
    110.hz.saw.at(0.5)
  end

  it 'reads the number a knob or Constant held for the buffer, and nil while it moved' do
    c = 0.5.constant
    b = c.get_sampler
    b.sample(64)
    expect(described_class.value(b)).to eq(0.5)
    c.constant = 0.25
    b.sample(64)
    expect(described_class.value(b)).to be_nil
    b.sample(64)
    expect(described_class.value(b)).to eq(0.25)

    k = MB::Sound::GraphNode::Knob.new(:held_k, (0.0..1.0).at(0.005))
    r = k.get_sampler
    r.sample(64)
    expect(described_class.value(r)).to eq(0.005) # (the double, not the float32 sample)
    expect(described_class.value(110.hz.saw)).to be_nil
  end

  it 'plays inertia with a knob or Constant rate exactly as the number' do
    want = run(sig.inertia(0.005))
    expect(run(sig.inertia(0.005.constant))).to eq(want)
    expect(run(sig.inertia(MB::Sound::GraphNode::Knob.new(:held_rate, (0.0..1.0).at(0.005))))).to eq(want)
  end

  it "quantizes with a knob or Constant increment as the number does (antialiased)" do
    want = run(sig.quantize(0.1))
    expect(run(sig.quantize(0.1.constant))).to eq(want)
    expect(run(sig.quantize(0.2.hz.lfo.at(0.05..0.15)))).not_to eq(want) # (a moving increment: the plain quantizer)
  end
end
