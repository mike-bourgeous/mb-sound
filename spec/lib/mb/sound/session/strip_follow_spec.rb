# Session::Strip's caches of what sleeping graphs read, following a
# structural change edge by edge (knobs-fx2-landing): a :follow change that
# takes a shared node's branch out of the awake graph makes the sleeping
# graph's branch of it no longer shared, as a fresh listing says.
RSpec.describe('Session::Strip following a structural change', :aggregate_failures) do
  def new_session
    MB::Sound::Session.new(master_gain: 1, output: MB::Sound::NullOutput.new(channels: 1, sleep: false),
      transport: MB::Sound::Sequence::Transport.new(bpm: 120), channels: 1, buffer_size: 800, realtime: false, raise_errors: true)
  end

  def sleeper(s, name) = s.instance_variable_get(:@players).values.find { |p| p.name == name }

  [true, false].each do |follow|
    it "drops a sleeping graph's read of a node the awake graph stops reading (follow_structure #{follow})" do
      was = MB::Sound::Session::Strip.follow_structure
      MB::Sound::Session::Strip.follow_structure = follow
      s = new_session
      lfo = 3.hz.lfo
      around = 0.5.hz.lfo.around(lfo, 0.1)
      s.add(around * 0.5, name: :a)
      s.add(lfo * 0.25, name: :b)
      4.times { s.process_buffer(800) }
      s.mute(:b)
      4.times { s.process_buffer(800) }
      b = sleeper(s, :b)
      expect(b.asleep).to eq(true)
      expect(b.asleep_reads.last.length).to eq(1) # (its branch of the LFO :a also reads)

      # :a's map node reads a number instead of the LFO, announced as a
      # live cable's change is (only its own sources changed)
      MB::Sound::GraphNode::Recipe.quietly { around.instance_exec(0.25, &around.declared.fetch(:base).writer) }
      MB::Sound::Plan.changed(around, structure: :follow)
      walks = 0
      allow(MB::Sound::GraphNode).to receive(:graph_with_sources).and_wrap_original { |m, *a, **k| walks += 1; m.call(*a, **k) }
      check = MB::Sound::Session::Strip.structure_check
      MB::Sound::Session::Strip.structure_check = false
      2.times { s.process_buffer(800) }
      MB::Sound::Session::Strip.structure_check = check
      allow(MB::Sound::GraphNode).to receive(:graph_with_sources).and_call_original

      expect(b.asleep_reads.last).to eq([])
      expect(walks).to eq(follow ? 0 : 2)
      # (the caches match fresh walks and a fresh listing of what :b reads)
      expect { s.send(:check_structure!) }.not_to raise_error
    ensure
      MB::Sound::Session::Strip.follow_structure = was
      s&.close
    end
  end
  # Knobs fixes 3 (cause D): a live cable's new Notes#aftertouch takes a
  # branch of a Tee the Session's graphs read (Tee#add_branch announces it
  # with Plan.changed's structure: :branch), then lands in an awake graph
  # as a :follow change: the caches follow both without walking a graph,
  # and say what a fresh listing says.
  [true, false].each do |follow|
    it "follows a Tee gaining a branch, then an awake graph reading it (follow_structure #{follow})" do
      was = MB::Sound::Session::Strip.follow_structure
      MB::Sound::Session::Strip.follow_structure = follow
      s = new_session
      lfo = 3.hz.lfo
      around = 0.5.hz.lfo.around(0.25, 0.1)
      s.add(around * 0.5, name: :a)
      s.add(lfo * 0.25, name: :b)
      s.add(lfo * 0.125, name: :c)
      4.times { s.process_buffer(800) }
      s.mute(:b)
      4.times { s.process_buffer(800) }
      b = sleeper(s, :b)
      expect(b.asleep).to eq(true)
      expect(b.asleep_reads.last.length).to eq(1) # (its branch of the LFO :c also reads)

      walks = 0
      allow(MB::Sound::GraphNode).to receive(:graph_with_sources).and_wrap_original { |m, *a, **k| walks += 1; m.call(*a, **k) }
      check = MB::Sound::Session::Strip.structure_check
      MB::Sound::Session::Strip.structure_check = false
      branch = lfo.get_sampler
      2.times { s.process_buffer(800) }
      expect(b.asleep_reads.last.length).to eq(1)
      MB::Sound::GraphNode::Recipe.quietly { around.instance_exec(branch, &around.declared.fetch(:base).writer) }
      MB::Sound::Plan.changed(around, structure: :follow)
      2.times { s.process_buffer(800) }
      MB::Sound::Session::Strip.structure_check = check
      allow(MB::Sound::GraphNode).to receive(:graph_with_sources).and_call_original

      expect(b.asleep_reads.last.length).to eq(1)
      follow ? expect(walks).to(eq(0)) : expect(walks).to(be > 0)
      expect { s.send(:check_structure!) }.not_to raise_error
    ensure
      MB::Sound::Session::Strip.follow_structure = was
      s&.close
    end
  end

  # typed-lines-1: each `fx` or `track` line's graph joins the Session's
  # graphs where it lands, and leaves once undo forgets it (8 graphs back).
  # Every graph undo kept was counted again at both, on the render thread:
  # 5-20 ms of a 5.3 or 10.7 ms block after a few lines.  Counted here, not
  # timed: a graph's nodes are counted when it joins and when it leaves.
  it 'counts only the graphs that joined or left where a typed line lands' do
    s = new_session
    lfo = 3.hz.lfo
    s.add(lfo * 0.25, name: :shared)
    counted = []
    fresh = 0
    s.singleton_class.prepend(Module.new {
      define_method(:asleep_index) { |graphs, structure|
        was = @asleep_index
        super(graphs, structure).tap {
          now = @asleep_index
          next if was.nil? || now.equal?(was)

          fresh += 1 if now[3].nil?
          a = was[2][1].keys
          b = now[2][1].keys
          counted << (a - b).length + (b - a).length
          tally = Hash.new(0)
          b.each { |g| graph_node_ids(g, structure).each_key { |id| tally[id] += 1 } }
          raise 'the followed counts differ from fresh ones' unless now[2][0] == tally
        }
      }
    })
    # (each graph reads the shared LFO too, so graphs waiting, kept by
    # undo, and forgotten all have a branch to keep in step)
    12.times do |i|
      s.command("line #{i}") { s.add((110 * (i + 1)).hz.sine * lfo * 0.1, name: :lead, start_time: s.transport.position + 1/8r) }
      20.times { s.process_buffer(800) }
      expect { s.send(:check_structure!) }.not_to raise_error
    end
    expect(s.instance_variable_get(:@kept_graphs).length).to be >= 7
    expect(counted.sum).to be > 12 # (each joined; the oldest left)
    expect(counted.max).to be <= 2
    expect(fresh).to eq(0)
  ensure
    s&.close
  end

  # (typed-lines-1's review: 300 such lines left 149 graphs' node sets)
  it 'forgets the nodes of lines superseded or undone before they landed' do
    s = new_session
    lfo = 3.hz.lfo
    s.add(lfo * 0.25, name: :shared)
    s.add(110.hz.sine * lfo * 0.1, name: :lead)
    4.times { s.process_buffer(800) }
    30.times do |i|
      s.command("line #{i}") { s.add((110 + i).hz.sine * lfo * 0.1, name: :lead, start_time: s.transport.position + 1) }
      2.times { s.process_buffer(800) }
      s.undo if i.odd?
      2.times { s.process_buffer(800) }
    end
    known = s.send(:span_graphs) + s.instance_variable_get(:@waiting_graphs).keys
    sets = s.instance_variable_get(:@graph_node_sets).keys
    expect(sets.reject { |g| known.any? { |k| k.equal?(g) } }).to be_empty
  ensure
    s&.close
  end

  it 'keeps its counts when listing a graph that joined raises' do
    s = new_session
    a, b, c = Array.new(3) { |i| MB::Sound::GraphNodeInput.new([(110 * (i + 1)).hz.sine]) }
    structure = MB::Sound::GraphNode.structure_changes
    s.send(:asleep_index, [a], structure)
    before = s.instance_variable_get(:@asleep_index)
    counts = before[2][0].dup
    allow(s).to receive(:graph_node_ids).and_wrap_original { |m, g, st| g.equal?(c) ? raise('unlisted') : m.call(g, st) }
    expect { s.send(:asleep_index, [a, b, c], structure) }.to raise_error('unlisted')
    expect(s.instance_variable_get(:@asleep_index)).to equal(before)
    expect(before[2][0]).to eq(counts)
  ensure
    s&.close
  end
end
