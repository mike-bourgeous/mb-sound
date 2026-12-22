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
end
