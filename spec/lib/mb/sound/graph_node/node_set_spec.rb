# GraphNode::NodeSet: a graph's node set that follows announced structural
# changes edge by edge (knobs-fx2-landing), checked against fresh walks.
RSpec.describe(MB::Sound::GraphNode::NodeSet, :aggregate_failures) do
  # A node with settable sources (anything with #sources is walked).
  let(:node_class) do
    Class.new do
      attr_reader :name
      attr_accessor :inputs

      def initialize(name, inputs = [])
        @name = name
        @inputs = inputs
      end

      def sources
        @inputs.each_with_index.to_h { |n, i| [:"in#{i}", n] }
      end

      def inspect = "N#{@name}"
    end
  end

  def node(name, *inputs) = node_class.new(name, inputs)

  # Changes +n+'s inputs and announces it, as Plan.changed(n, structure:
  # :follow) does (only n's own sources changed).
  def edit(n, inputs)
    n.inputs = inputs
    MB::Sound::GraphNode.structure_changed(n, only: true)
  end

  def fresh_ids(root) = MB::Sound::GraphNode.graph(root).map(&:__id__).sort

  it 'adds what a new input reaches and removes what nothing reaches anymore, keeping shared nodes' do
    a = node(:a)
    b = node(:b, a)
    c = node(:c, a)
    root = node(:root, b, c)
    set = described_class.of(root)
    count = MB::Sound::GraphNode.structure_changes
    expect(set.nodes.map(&:name)).to contain_exactly(:root, :b, :c, :a)

    d = node(:d, node(:e))
    edit(b, [d])
    expect(set.follow(MB::Sound::GraphNode.structure_changed_since(count))).to equal(set)
    expect(set.nodes.map(&:name)).to contain_exactly(:root, :b, :c, :a, :d, :e) # (a: c still reads it)
    expect(set.ids.keys.sort).to eq(fresh_ids(root))

    count = MB::Sound::GraphNode.structure_changes
    edit(c, [])
    set.follow(MB::Sound::GraphNode.structure_changed_since(count))
    expect(set.nodes.map(&:name)).to contain_exactly(:root, :b, :c, :d, :e)
    expect(set.ids.keys.sort).to eq(fresh_ids(root))

    upstream = []
    set.each_upstream(b) { |u| upstream << u.name }
    expect(upstream).to contain_exactly(:d, :e)
  end

  # (a pad's reader on a lead's cutoff goes on to another knob with every
  # instrument the lead is given; nobody asks for the list meanwhile)
  it 'keeps no node that came and went between two looks at the list' do
    reader = node(:reader, node(:first))
    set = described_class.of(node(:root, reader))
    set.nodes
    20.times { |i|
      count = MB::Sound::GraphNode.structure_changes
      edit(reader, [node(:"n#{i}")])
      set.follow(MB::Sound::GraphNode.structure_changed_since(count))
    }
    kept = set.instance_variables.map { |v| set.instance_variable_get(v) }.grep(Array).flatten.map(&:name)
    expect(kept.grep(/\An\d/).uniq).to contain_exactly(:n19, :n18) # (the last one taken out: #removed)
    expect(set.nodes.map(&:name)).to contain_exactly(:root, :reader, :n19)
  end

  it 'ignores changes to nodes it doesn\'t list, and gives up where a new edge makes the sources loop' do
    a = node(:a)
    b = node(:b, a)
    root = node(:root, b)
    set = described_class.of(root)
    count = MB::Sound::GraphNode.structure_changes
    stranger = node(:x)
    MB::Sound::GraphNode.watch_structure([stranger])
    edit(stranger, [a])
    expect(set.follow(MB::Sound::GraphNode.structure_changed_since(count))).to equal(set)
    expect(set.nodes.length).to eq(3)

    count = MB::Sound::GraphNode.structure_changes
    edit(a, [b]) # (b reads a, a now reads b)
    expect(set.follow(MB::Sound::GraphNode.structure_changed_since(count))).to be_nil
  end

  it 'says nil for changes older than it remembers, and for a change that may have changed other nodes\' sources' do
    count = MB::Sound::GraphNode.structure_changes
    n = node(:n)
    MB::Sound::GraphNode.watch_structure([n])
    (MB::Sound::GraphNode::STRUCTURE_LOG + 1).times { MB::Sound::GraphNode.structure_changed(n, only: true) }
    expect(MB::Sound::GraphNode.structure_changed_since(count)).to be_nil
    expect(MB::Sound::GraphNode.structure_changed_since(count + 1).length).to eq(MB::Sound::GraphNode::STRUCTURE_LOG)

    count = MB::Sound::GraphNode.structure_changes
    MB::Sound::GraphNode.structure_changed(n, only: true)
    expect(MB::Sound::GraphNode.structure_changed_since(count)).to eq([n.__id__])
    MB::Sound::GraphNode.structure_changed(n) # (Plan.changed(n): structure: true)
    expect(MB::Sound::GraphNode.structure_changed_since(count)).to be_nil
  end

  # The sweep: random edits to random graphs (inputs from lower-numbered
  # nodes, so the graph never loops), the followed set compared with a
  # fresh walk after every batch.
  it 'matches a fresh walk after every batch of random edits' do
    gave_up = 0
    batches = 0
    [1, 2, 3, 4, 5].each do |seed|
      rng = Random.new(seed) # (spec-local: the edits, not a sound)
      nodes = (0...40).map { |i| node(i) }
      nodes.each_with_index { |n, i| n.inputs = i == 0 ? [] : Array.new(rng.rand(0..3)) { nodes[rng.rand(i)] } }
      nodes.each_with_index { |n, i| n.inputs << 1.5 if i % 7 == 3 } # (numbers are nodes of the walk too)
      root = node(:root, nodes[-1], nodes[-2])
      set = described_class.of(root)
      count = MB::Sound::GraphNode.structure_changes
      60.times do
        rng.rand(1..3).times do
          i = rng.rand(1...nodes.length)
          edit(nodes[i], Array.new(rng.rand(0..3)) { nodes[rng.rand(i)] })
        end
        batches += 1
        changed = MB::Sound::GraphNode.structure_changed_since(count)
        count = MB::Sound::GraphNode.structure_changes
        before = set.ids.keys
        if set.follow(changed)
          expect(set.ids.keys.sort).to eq(fresh_ids(root)), "seed #{seed}: followed set differs from a fresh walk"
          expect(set.nodes.map(&:__id__).sort).to eq(set.ids.keys.sort)
          # (what it says it gained and lost)
          expect((before - set.removed.map(&:__id__) + set.added.map(&:__id__)).sort).to eq(set.ids.keys.sort)
          expect(set.added.map(&:__id__) & before).to be_empty
          expect(set.removed.map(&:__id__) - before).to be_empty
        else
          gave_up += 1
          set = described_class.of(root)
        end
      end
    end
    expect(batches).to be > 100
    expect(gave_up).to eq(0)
  end
end
