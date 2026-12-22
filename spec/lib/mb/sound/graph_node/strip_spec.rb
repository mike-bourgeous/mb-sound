# A mixer strip (live knobs M3b): the sum the Mixer computed, in its float
# steps, with each wire's level and the offset as parameters.
RSpec.describe(MB::Sound::GraphNode::Strip, :aggregate_failures) do
  let(:strip) { MB::Sound::GraphNode::Strip }
  let(:map) { MB::Sound::GraphNode::MapNode }

  def live
    was = MB::Sound.instance_variable_get(:@live)
    MB::Sound.live = true
    yield
  ensure
    MB::Sound.live = was
  end

  def samples(g, n = 12)
    Array.new(n) { |i| g.sample([256, 100, 7][i % 3]).to_a }.flatten
  end

  # Shapes whose sums and numbers compose into strips at the console, each
  # against the Mixer and Multiplier built elsewhere
  SHAPES = {
    'two wires' => -> { 110.hz.saw + 165.hz.square },
    'levels' => -> { 110.hz.saw * 0.6 + 165.hz.square * 0.4 - 220.hz.triangle * 0.25 },
    'offset last' => -> { 0.5.hz.lfo * 1500.3 + 3.hz.lfo * 200.7 + 400.1 },
    'offset first' => -> { 400.1 + 0.5.hz.lfo * 1500.3 + 3.hz.lfo * 200.7 },
    'offset between' => -> { 0.5.hz.lfo * 1500.3 + 400.1 + 3.hz.lfo * 200.7 },
    'subtracted' => -> { 2000.3 - (0.5.hz.lfo * 1500.7 + 0.3.hz.lfo * 0.1) },
    'scaled sum' => -> { (0.5.hz.lfo * 1500.3 + 250.1) * 3.3 },
    'right nested' => -> { 110.hz.saw + (165.hz.square + 220.hz.sine * 0.3) },
    'complex' => -> { 110.hz.saw.hilbert_iir * 0.5 + 165.hz.square.hilbert_iir },
  }.freeze

  SHAPES.each do |name, make|
    it "computes what today's Mixer computes for #{name}, in Ruby and in plans" do
      MB::Sound.rewind
      plain = samples(MB::Sound::GraphNode::MapNode.plain_operands { make.() })
      MB::Sound.rewind
      g = live { make.() }
      expect(g).to be_a(strip).or be_a(map)
      expect(samples(g)).to eq(plain)
      MB::Sound.rewind
      planned = live { make.() }
      MB::Sound::Plan.install(planned) if MB::Sound::Plan.respond_to?(:install)
      expect(samples(planned)).to eq(plain)
    end
  end

  it 'folds x * a, x * a + b, and a strip nothing reads yet into one strip' do
    live do
      s = 0.5.hz.lfo * 1500 + 3.hz.lfo * 200 + 400
      expect(s).to be_a(strip)
      expect([s.levels, s.offset, s.offset_at]).to eq([[1500.0, 200.0], 400.0, 2])
      t = 400 + 0.5.hz.lfo * 1500 + 3.hz.lfo * 200
      expect([t.levels, t.offset, t.offset_at]).to eq([[1500.0, 200.0], 400.0, 1])
    end
  end

  # (K40, knobs fixes 3: a script folding `mix + 1` before reading `mix`
  # and its printed code reading `mix` first built two graphs, so a set's
  # document had other cells than its script)
  it 'folds a strip whether or not something read it first, and both orders play the same samples' do
    shape = ->(read_first) {
      MB::Sound.rewind
      live do
        mix = 110.hz.sine * 0.3 + 165.hz.square * 0.2
        early = mix * 2 if read_first
        plus = mix + 1
        early ||= mix * 2
        [plus, early, plus + early]
      end
    }
    a_plus, a_early, a = shape.(true)
    b_plus, b_early, b = shape.(false)
    [a_plus, b_plus].each do |p|
      expect(p).to be_a(strip)
      expect([p.levels, p.offset]).to eq([[0.3, 0.2], 1.0])
    end
    expect(a_early.source_node).to be_a(strip)
    expect(b_early.source_node).to be_a(strip)
    expect(samples(a)).to eq(samples(b))
  end

  it 'builds a Mixer for a node wired twice, and outside the console' do
    live do
      a = 110.hz.saw
      expect(a + a).to be_an_instance_of(MB::Sound::GraphNode::Mixer)
    end
    expect(110.hz.saw + 165.hz.square).to be_an_instance_of(MB::Sound::GraphNode::Mixer)
  end

  it 'rings until every wire ends, as a Mixer does' do
    make = -> { 110.hz.saw.for(0.01) + 165.hz.square.for(0.02) * 0.5 }
    MB::Sound.rewind
    a = []
    g = MB::Sound::GraphNode::MapNode.plain_operands { make.() }
    while (b = g.sample(256)) do a.concat(b.to_a) end
    MB::Sound.rewind
    s = []
    g = live { make.() }
    while (b = g.sample(256)) do s.concat(b.to_a) end
    expect(s).to eq(a)
  end

  it 'takes a node as a level and as the offset' do
    s = live { 110.hz.saw * 0.5 + 165.hz.square }
    k = MB::Sound::GraphNode::Constant.new(0.25, sample_rate: s.sample_rate)
    s.send(:set_level_node, 1, k)
    expect(s.levels[1]).to respond_to(:sample)
    expect(s[:"level[1]"].param.range).to eq(0.0..2.0)
    expect(s.sample(64).length).to eq(64)
  end

  it 'reads a lone wire exactly (a level the code did not write)' do
    src = 110.hz.saw
    s = strip.new([[src, 1.0]], sample_rate: 48000, lone: true)
    MB::Sound.rewind
    ref = samples(110.hz.saw)
    MB::Sound.rewind
    expect(samples(strip.new([[110.hz.saw, 1.0]], sample_rate: 48000, lone: true))).to eq(ref)
    expect(s).to be_lone
  end
end
