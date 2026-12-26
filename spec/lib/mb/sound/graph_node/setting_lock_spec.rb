# A build gives a new node its cells one at a time while the render thread
# already hands over the ones it has (GraphNode::Declared#write_setting):
# `play L.kit.modeled...` while something plays printed "KeyError: key not
# found ... what it sets stays as it was" about the snare's filter banks.
RSpec.describe('a node set by a build and the render thread', :aggregate_failures) do
  let(:session) { MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false) }

  before { allow(MB::Sound).to receive(:live?).and_return(true) }

  after {
    session.close
    MB::Sound.rewind
  }

  # Renders a block on another thread each time the building thread is in the
  # middle of a bank's settings (its first slot of a new layout).
  def blocks_in_the_middle
    main = Thread.current
    inside = false
    forced = 0
    allow_any_instance_of(MB::Sound::GraphNode::FilterBank).to receive(:keep_signal).and_wrap_original do |m, branch, signals, index|
      if signals.empty? && Thread.current.equal?(main) && !inside
        inside = true
        forced += 1
        Thread.new { session.process_buffer }.join(10) or raise 'the render thread waited for the build'
        inside = false
      end
      m.call(branch, signals, index)
    end
    yield
    forced
  end

  def banks(node) = MB::Sound::GraphNode.graphs([node]).grep(MB::Sound::GraphNode::FilterBank)

  [
    ['the steel snare', -> { MB::Sound::L.kit.modeled.(MB::Sound.grid(16, electric_snare: 'x...x...').loop, seed: 1) }],
    ['a formant', -> { 110.hz.saw.formant(:a, :o, morph: 0.3) }],
    ['a peq', -> { 110.hz.saw.peq({ 300 => 3.db, 2000 => -3.db }) }],
  ].each do |what, build|
    it "takes a block in the middle of building #{what}, says nothing, and ends with the same settings" do
      MB::Sound::Session.with_context(session: session) do
        MB::Sound.bg(:drone, 110.hz.sine.at(0.01), fade: 0)
        3.times { session.process_buffer }
        plain = build.call
        MB::Sound.bg(:x, plain)
        node = build.call
        forced = 0
        expect { forced = blocks_in_the_middle { MB::Sound.bg(:y, node) } }.not_to output(/KeyError|stays as it was/).to_stderr
        expect(forced).to be > 0
        4.times { session.process_buffer }
        expect(banks(node).length).to be > 0
        expect(banks(node).map { |b| b.config.to_a }).to eq(banks(plain).map { |b| b.config.to_a })
      end
    end
  end

  # (a track run again copies its note nodes' state: the lock is none of it, and
  # `track :x, L.inst.init` twice raised "no _dump_data is defined for class
  # Thread::Mutex")
  it "isn't part of a note node's state" do
    MB::Sound::Session.with_context(session: session) do
      MB::Sound.track(:x, MB::Sound.seq(MB::Sound::C3).n8.loop, MB::Sound::L.inst.init)
      MB::Sound.bg(:x)
      3.times { session.process_buffer }
      expect { MB::Sound.track(:x, MB::Sound::L.inst.init) }.not_to raise_error
      nodes = MB::Sound::GraphNode.graphs(MB::Sound::UI::Inspect.roots(session.ui_graphs[:x])).grep(MB::Sound::Notes::Node).select { |n| n.instance_variable_get(:@setting_lock) }
      expect(nodes).not_to be_empty
      nodes.each { |n| n.plan_restore(n.plan_snapshot) }
    end
  end

  # A node whose two settings are one value, read and written whole.
  let(:pair_class) do
    Class.new do
      include MB::Sound::GraphNode
      include MB::Sound::GraphNode::Declared

      attr_reader :pair
      attr_accessor :between, :refuse

      option :kind, %i[a b], role: :tone, description: 'one', read: -> { @pair[0] }, write: ->(v) { put(0, v) }
      param :amount, 0.0, range: 0.0..1.0, role: :tone, description: 'two', read: -> { @pair[1] }, write: ->(n) { put(1, n) }

      def initialize = (@pair = [:a, 0.0])
      def sample_rate = 48000.0
      def sources = {}
      def sample(count) = Numo::SFloat.zeros(count)

      def put(i, v)
        raise ArgumentError, 'not that one' if refuse && v == :b
        pair = @pair.dup
        between&.call
        pair[i] = v
        @pair = pair
      end
    end
  end

  # (the review: the knob kept the choice, as if the node had taken it)
  it 'puts a switch back that the node refuses after a block that found it taken' do
    node = pair_class.new
    kind = session.knob(:kind, param: node.declared[:kind].param)
    node.attach_cell(:kind, kind)
    session.process_buffer
    session.turn(:kind, :b)
    node.refuse = true
    node.between = -> { node.between = nil; Thread.new { session.process_buffer }.join(10) }
    node.attach_cell(:amount, session.knob(:amount, 0.5, range: 0..1))
    expect { 3.times { session.process_buffer } }.to output(/not that one; what it sets stays as it was/).to_stderr
    expect(kind.value_string).to eq(':a')
  end

  it 'loses neither setting when the two meet, and the render thread never waits' do
    node = pair_class.new
    kind = session.knob(:kind, param: node.declared[:kind].param)
    node.attach_cell(:kind, kind)
    session.turn(:kind, :b)
    node.between = -> { node.between = nil; Thread.new { session.process_buffer }.join(10) or raise 'the render thread waited' }
    node.attach_cell(:amount, session.knob(:amount, 0.5, range: 0..1))
    expect(node.pair[0]).to eq(:a) # (the block found the node taken)
    2.times { session.process_buffer }
    expect(node.pair[0]).to eq(:b)
    expect(node.pair[1]).to respond_to(:sample)
  end
end
