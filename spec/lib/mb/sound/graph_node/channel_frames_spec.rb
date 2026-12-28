require_relative '../../../../support/channel_frames_sweep'

RSpec.describe(MB::Sound::GraphNode::ChannelFrames, :aggregate_failures) do
  # A node of +n+ channels that counts: channel c's frame i is i + c / 10.
  class Counting
    include MB::Sound::GraphNode::MultiOutput
    attr_reader :outputs, :pieces

    Side = Struct.new(:owner, :index) do
      include MB::Sound::GraphNode
      def sample(count) = owner.frames.take(index, count) { |n| owner.make(n) }
      def sample_rate = 48_000.0
      def sources = {}
    end

    def initialize(n, length: nil)
      @outputs = Array.new(n) { |i| Side.new(self, i) }
      @frames = MB::Sound::GraphNode::ChannelFrames.new(@outputs)
      @pieces = []
      @at = 0
      @length = length
    end

    def frames = @frames

    def make(count)
      count = [count, @length - @at].min if @length
      return nil if count == 0

      @pieces << count
      # (one reused buffer a channel, as nodes have)
      @bufs = Array.new(@outputs.length) { Numo::SFloat.zeros(count) } unless @bufs && @bufs[0].length == count
      @bufs.each_with_index { |b, c| b[true] = Numo::SFloat.new(count).seq(@at) + c * 0.1 }
      @at += count
      @bufs
    end
  end

  def run(from, count, channel) = Numo::SFloat.new(count).seq(from) + channel * 0.1

  it 'gives the buffers of the node as they are while the channels take turns' do
    n = Counting.new(2)
    3.times do |i|
      l, r = n.outputs.map { |o| o.sample(100) }
      expect(l).to eq(run(i * 100, 100, 0))
      expect(r).to eq(run(i * 100, 100, 1))
      expect(l).to equal(n.instance_variable_get(:@bufs)[0])
    end
    expect(n.pieces).to eq([100] * 3)
  end

  it 'gives each channel every frame once, whichever is asked, and for how many' do
    rng = Random.new(5)
    n = Counting.new(3)
    at = [0, 0, 0]
    400.times do
      c = rng.rand(3)
      c = at.index(at.min) if at.max - at.min > 9000
      count = rng.rand(1..900)
      expect(n.outputs[c].sample(count)).to eq(run(at[c], count, c))
      at[c] += count
    end
    expect(n.pieces.sum).to eq(at.max)
  end

  it 'gives each channel the rest at the end, then nil' do
    n = Counting.new(2, length: 250)
    l, r = n.outputs
    expect([l.sample(100), l.sample(200)].map(&:length)).to eq([100, 150])
    expect(l.sample(100)).to be_nil
    expect(r.sample(200)).to eq(run(0, 200, 1))
    expect(r.sample(200)).to eq(run(200, 50, 1))
    expect(r.sample(200)).to be_nil
    expect(l.sample(100)).to be_nil
  end

  it 'makes nothing more than a channel lacks' do
    n = Counting.new(2)
    n.outputs[0].sample(100)
    n.outputs[1].sample(130)
    n.outputs[0].sample(130)
    expect(n.pieces).to eq([100, 30, 100])
  end

  it 'gives the buffers of the node again once the channels have been level for a while' do
    n = Counting.new(2)
    n.outputs[0].sample(100)
    2.times { n.outputs[0].sample(100) }
    n.outputs[1].sample(300)
    at = 300
    80.times do
      expect(n.outputs.map { |o| o.sample(100)[0] }).to eq([at, at + 0.1.to_f].map { |v| Numo::SFloat[v][0] })
      at += 100
    end
    expect(n.outputs[0].sample(100)).to equal(n.instance_variable_get(:@bufs)[0])
  end

  it 'keeps KEEP at most for a channel, which then goes on from where the others are' do
    n = Counting.new(2)
    n.outputs[1].sample(100)
    470.times { n.outputs[0].sample(100) }
    expect(n.frames.waiting(1)).to eq(46_900)
    100.times { n.outputs[0].sample(100) }
    expect(n.frames.waiting(1)).to eq(100) # (the latest piece, which the other has had)
    expect { expect(n.outputs[1].sample(100)).to eq(run(56_900, 100, 1)) }.to output(/read long after the other channels/).to_stderr
    expect(n.outputs[0].sample(100)).to eq(run(57_000, 100, 0))
  end

  # (it went on forever: what it had was let go before there was enough)
  it 'gives a channel more than KEEP at once' do
    n = Counting.new(2)
    5.times { n.outputs[0].sample(100) }
    expect(n.outputs[1].sample(100_000)).to eq(run(0, 100_000, 1))
    expect(n.outputs[0].sample(100)[0]).to be >= 500
  end

  it 'keeps little for a channel that nothing reads, and soon nothing' do
    n = Counting.new(12)
    l = n.outputs[3].get_sampler
    n.outputs[4].get_sampler.destroy
    40.times { l.sample(100) }
    expect(n.frames.waiting(4)).to eq(4000)
    200.times { l.sample(100) }
    expect(n.frames.instance_variable_get(:@kept)[4..].map(&:buffer_size)).to all(be <= described_class::ROOM)
    expect(l.sample(100)).to equal(n.instance_variable_get(:@bufs)[3])
  end

  it 'starts a reader that comes later where the other channels are heard' do
    n = Counting.new(2)
    l = n.outputs[0].get_sampler
    20.times { l.sample(100) }
    r = n.outputs[1].get_sampler
    expect(l.sample(100)[0]).to eq(2000)
    expect(r.sample(100)[0]).to be_within(1e-3).of(2000.1)
  end

  it 'starts it as late as the others are heard, where they are read ahead' do
    n = Counting.new(2)
    dry = n.outputs[0].get_sampler
    ahead = (n.outputs[0] * 1).oversample(2)
    20.times { dry.sample(100); ahead.sample(100) }
    expect(n.pieces.sum).to be > 2000
    r = n.outputs[1].get_sampler
    expect(r.sample(100)[0]).to be_within(1e-3).of(2000.1)
    expect(dry.sample(100)[0]).to eq(2000)
  end

  # (a mono synth had no readers, so its sleeping voices fell behind what they share)
  it "gives a Tee's readers: its own, or those of every channel of its source's node" do
    n = Counting.new(2)
    l, r = n.outputs.map(&:get_sampler)
    expect(l.owner_tee.readers).to eq([l, r])
    mono = MB::Sound.seq(60).synth(voices: 1) { |v| v.hz.sine }
    b = mono.get_sampler
    expect(b.owner_tee.readers).to eq([b])
  end

  it 'is up to date for a cable that starts again where another channel is read' do
    y = 110.hz.sine.pan(0.2)
    l, r = y.outputs.map(&:get_sampler)
    above = y.outputs[0].original_source.sources[:input_1]
    expect(above).to be_a(MB::Sound::GraphNode::Tee::Branch)
    expect(above).not_to receive(:catch_up)
    MB::Sound::GraphNode::Knob.catch_up(r, { l.__id__ => 1 })
  end

  it 'forgets what was made with #clear' do
    n = Counting.new(2)
    n.outputs[0].sample(100)
    n.frames.clear
    expect(n.outputs[1].sample(50)[0]).to be_within(1e-3).of(100.1)
    n.outputs[1].sample(50)
    n.frames.clear
    expect(n.outputs[0].sample(50)[0]).to eq(200)
  end

  # (each class of maker in the first two graphs of the graph sweep that have it)
  it 'gives each side of every node that makes several all of its frames, asked unevenly' do
    seen = Hash.new { |h, k| h[k] = [] }
    GraphSweep.factories.each { |name, factory|
      ChannelFramesSweep.makers(factory).each_with_index { |f, i|
        f.outputs.map(&:class).uniq.each { |k|
          seen[k] << [name, factory, i] if seen[k].length < 2 && seen[k].none? { |n, _| n == name }
        }
      }
    }
    bad = seen.flat_map { |klass, graphs|
      graphs.filter_map { |name, factory, i| (f = ChannelFramesSweep.failure(factory, i)) && "#{klass} in #{name}: #{f}" }
    }
    expect(bad).to eq([])

    missing = ChannelFramesSweep.channel_classes.reject { |c| seen.key?(c) || ChannelFramesSweep::OWN_WAY.key?(c.name) }
    expect(missing.map(&:name)).to eq([]), "give them ChannelFrames, and a graph in spec/support/graph_sweep.rb that makes one: #{missing.map(&:name)}"
  end
end
