# Node traits (node-traits-1, arch-core finding 3): every node kind says what
# running state it keeps, whether it follows the timeline, and how it answers
# "may I sleep now?", on its own class (MB::Sound::NodeTraits), so idle
# skipping (Synth lanes, sub-lanes, drum voices) and Session::Carry ask the
# node instead of keeping class lists that new nodes are missing from (the
# multitap/ping_pong carry cut, research-snapshot-mutability).
#
# The guard: every GraphNode, multi-output, Filter, and timeline class in
# lib/ declares a memory trait (on itself or an ancestor), and its
# declarations agree with what the class does.
RSpec.describe(MB::Sound::NodeTraits, :aggregate_failures) do
  def self.library_classes
    LibraryFiles.require_all
    g = MB::Sound::GraphNode
    ObjectSpace.each_object(Class).select { |c|
      c.name&.start_with?('MB::Sound::') &&
        (c.include?(g) || c.include?(g::MultiOutput) || c <= MB::Sound::Filter || c.include?(MB::Sound::Sequence::TimelineNode))
    }.reject { |c| c.name.start_with?('MB::Sound::Plan') || c == MB::Sound::Filter }.sort_by(&:name)
  end

  describe 'guard over every node class' do
    classes = library_classes

    it 'finds the node classes' do
      expect(classes.length).to be > 150
      expect(classes).to include(MB::Sound::GraphNode::MultitapDelay, MB::Sound::GraphNode::DelayNetwork, MB::Sound::GraphNode::Reverb, MB::Sound::GraphNode::Chorus::Tail)
    end

    it 'has a memory declaration for every class (on the class or an ancestor)' do
      roots = [MB::Sound::GraphNode, MB::Sound::GraphNode::MultiOutput, MB::Sound::Sequence::TimelineNode]
      missing = classes.reject { |c| (o = described_class.declared_by(c)) && !roots.include?(o) }.map(&:name)
      expect(missing).to eq([]), "declare `node_traits memory: :none | :short | :long` on: #{missing.join(', ')}"
    end

    it 'carries by snapshot only classes that have one, and every class with running state in a snapshot says so' do
      owners = described_class.stateless_snapshot_owners
      classes.each do |c|
        t = c.node_traits
        own = c.method_defined?(:plan_snapshot) && !owners.include?(c.instance_method(:plan_snapshot).owner)
        if t.carry == :snapshot
          expect(own).to eq(true), "#{c} has carry :snapshot without a plan_snapshot of its own"
          expect(c.method_defined?(:plan_restore)).to eq(true), "#{c} has carry :snapshot without plan_restore"
        end
        # (a snapshot of values read from outside, a Constant's or a knob's,
        # is no running state: memory :none)
        expect(t.carry).to eq(:snapshot), "#{c} has a plan_snapshot but carry #{t.carry}" if own && t.memory != :none && c.instance_method(:plan_snapshot).owner != MB::Sound::Filter::SampleWrapper
      end
    end

    # (carry-1: a class with per-sample memory says how a rebuild keeps it,
    # adoption, a snapshot, its own path, or why it starts fresh)
    it 'says how every class with running state carries across a rebuild' do
      missing = classes.select { |c| (t = c.node_traits).memory != :none && t.carry == :fresh && t.fresh.nil? }.map(&:name)
      expect(missing).to eq([]), "declare `node_traits carry: :adopt` (with #carry_adopt) or `fresh: 'why'` on: #{missing.join(', ')}"
    end

    it 'defines carry_adopt for every adopting class' do
      classes.each do |c|
        next unless c.node_traits.adopt?
        expect(c.method_defined?(:carry_adopt)).to eq(true), "#{c} has carry :adopt without #carry_adopt"
        expect(c.instance_method(:carry_adopt).arity).to eq(1), "#{c}#carry_adopt takes the old node"
        expect(c.instance_method(:carry_fits?).arity).to eq(1) if c.method_defined?(:carry_fits?)
      end
    end

    it 'gives every timeline node a timeline trait, and only them' do
      tl = MB::Sound::Sequence::TimelineNode
      wrong = classes.select { |c| c.include?(tl) != (c.node_traits.timeline != false) }.map(&:name)
      expect(wrong).to eq([])
    end

    it 'names idle checks the class defines' do
      classes.each do |c|
        m = c.node_traits.idle_check or next
        expect(c.method_defined?(m)).to eq(true), "#{c}'s idle_check #{m} isn't a method of it"
      end
    end

    # Code that draws random numbers: a node class whose own code (in any
    # file reopening it, nested classes left out) matches must say how
    # sleepers keep its draws in step (NodeTraits' +random+ trait, on the
    # class or an ancestor), unless it keeps sleepers awake anyway
    # (delay-sleep-1: a voice that slept draws what it would have drawn
    # awake).
    RANDOM_CODE = /\b(noise_random|next_seed|splitmix|Random\.new|rand|@rng)\b/

    # The code of each class in lib/ (Prism; nested classes and modules
    # left out, comments dropped), by name.
    def self.class_code
      require 'prism'
      texts = Hash.new { |h, k| h[k] = +'' }
      walk = lambda do |node, prefix|
        case node
        when Prism::ClassNode, Prism::ModuleNode
          name = node.constant_path.slice
          full = name.start_with?('::') ? name[2..] : (prefix.empty? ? name : "#{prefix}::#{name}")
          (node.body&.compact_child_nodes || []).each do |ch|
            if ch.is_a?(Prism::ClassNode) || ch.is_a?(Prism::ModuleNode)
              walk.(ch, full)
            else
              texts[full] << ch.location.slice << "\n" if node.is_a?(Prism::ClassNode)
              ch.compact_child_nodes.each { |c| walk.(c, full) }
            end
          end
        else
          node.compact_child_nodes.each { |c| walk.(c, prefix) }
        end
      end
      Dir[File.expand_path('../../../../lib/mb/sound/**/*.rb', __dir__)].each { |f| walk.(Prism.parse(File.read(f)).value, '') }
      texts.transform_values { |t| t.lines.reject { |l| l.strip.start_with?('#') }.join }
    end

    it 'says how sleepers keep every random draw in step' do
      code = self.class.class_code
      declared = ->(c) { c.ancestors.any? { |a| described_class.declaration(a)&.key?(:random) } }
      drawing = classes.select { |c| code[c.name]&.match?(RANDOM_CODE) }
      expect(drawing.map(&:name)).to include('MB::Sound::Tone', 'MB::Sound::GraphNode::Dust', 'MB::Sound::GraphNode::Drift', 'MB::Sound::GraphNode::Grains')
      missing = drawing.reject { |c| declared.(c) || c.node_traits.blocks_sleep? }.map(&:name)
      expect(missing).to eq([]), "declare `node_traits random: false | :events | :blocks | :catch_up_method` on: #{missing.join(', ')}"
    end

    it 'names catch-up methods the class defines, taking a frame count' do
      classes.each do |c|
        m = c.node_traits.catch_up or next
        expect(c.method_defined?(m)).to eq(true), "#{c}'s random catch-up #{m} isn't a method of it"
        expect(c.instance_method(m).arity).to eq(1), "#{c}##{m} takes the frame count"
      end
    end

    it 'keeps the long-memory kinds that idle skipping and carries must know about' do
      long = classes.select { |c| c.node_traits.memory == :long }.map(&:name)
      expect(long).to include(
        'MB::Sound::GraphNode::Reverb', 'MB::Sound::GraphNode::MultitapDelay', 'MB::Sound::GraphNode::DelayNetwork',
        'MB::Sound::GraphNode::FeedbackLoop', 'MB::Sound::Filter::Delay', 'MB::Sound::Filter::FIR', 'MB::Sound::GraphNode::Resample'
      )
    end
  end

  describe '.of' do
    it 'answers for instances, with wrappers answering for their filter' do
      sig = 100.hz.saw
      delay = sig.delay(0.01)
      lowpass = sig.filter(:lowpass, cutoff: 500, quality: 0.7)
      fir = sig.filter(MB::Sound::Filter::FIR.new({ 0 => 1, 2000 => 1, 3000 => 0, 24000 => 0 }, filter_length: 64))
      expect(described_class.of(delay).memory).to eq(:long)
      expect(described_class.of(delay)).to be_adopt
      expect(described_class.of(delay)).not_to be_uncarried
      expect(described_class.of(lowpass).memory).to eq(:short)
      expect(described_class.of(lowpass)).to be_snapshot
      expect(described_class.of(fir).memory).to eq(:long)
      expect(described_class.of(1.5)).to eq(described_class::NONE)
    end

    it 'says which nodes block sleeping' do
      reverb = 100.hz.saw.reverb(:hall).outputs[0].graph.find { |n| n.is_a?(MB::Sound::GraphNode::Reverb) }
      expect(described_class.blocks_sleep?(reverb)).to eq(true)
      lfo = 1.beat.hz.lfo
      expect(described_class.blocks_sleep?(lfo)).to eq(false) # (a Tone reading a tempo node...)
      expect(described_class.blocks_sleep?(lfo.graph.find { |n| n.is_a?(MB::Sound::Sequence::TempoNode) })).to eq(true) # (...which follows the timeline)
      expect(described_class.blocks_sleep?(MB::Sound.seq(MB::Sound::C4).loop.notes.stream)).to eq(false)
      expect(described_class.blocks_sleep?(100.hz.saw)).to eq(false)
    end

    it 'answers random traits per instance where settings decide them' do
      noise = MB::Sound.noise
      expect(described_class.of(noise).catch_up).to eq(:catch_up_noise)
      expect(described_class.of(100.hz.saw).random).to eq(:events) # (random phases at resets only)
      expect(described_class.of(100.hz.saw).catch_up).to eq(nil)
      expect(described_class.blocks_sleep?(100.hz.saw.decimate(3000))).to eq(false)
      expect(described_class.blocks_sleep?(100.hz.saw.decimate(3000, jitter: 0.3))).to eq(true)
      expect(described_class.of(MB::Sound.dust(10)).catch_up).to eq(:catch_up_draws)
      expect(described_class.catching_up([noise, 100.hz.saw])).to eq([[noise, :catch_up_noise]])
      limited = 100.hz.saw.limit
      expect(described_class.catching_up([limited])).to eq([[limited, :slept]])
    end

    it 'checks declarations' do
      k = Class.new { include MB::Sound::GraphNode }
      expect { k.node_traits(random: 5) }.to raise_error(ArgumentError, /random trait must be one of/)
      expect { k.node_traits(memory: :forever) }.to raise_error(ArgumentError, /memory trait must be one of/)
      expect { k.node_traits(sleep: true) }.to raise_error(ArgumentError, /Unknown node traits/)
      expect(k.node_traits.memory).to eq(:short) # (undeclared: short, carried fresh)
      expect(k.node_traits).to be_uncarried
    end
  end
end
