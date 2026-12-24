# The maintainer's hardware test of live knobs M4 (2026-12-20, notes
# 17-18): every `wire`/`unwire` on the init voice dropped out.  In his order
# (`design :lead`, whose preview player stops when `arm :lead` takes the
# keys, so its graph is kept for undo and reads the track's shared nodes
# while asleep), each landing changed the structure of nodes in the kept
# graph, and the render thread listed every Session graph's nodes again
# (Session::Strip#asleep_index: two walks of 1775 nodes, 14-16 ms of a
# 5.3 ms block on the Mac).  A landing now updates the cached node sets by
# what changed, so nothing walks a whole graph on the render thread.
RSpec.describe('a live cable landing in a Session with a kept graph', :aggregate_failures) do
  before do
    @sessions = []
    allow(MB::Sound::UI).to receive(:show).and_return(nil)
    allow(MB::Sound::UI).to receive(:off).and_return(nil)
    allow(MB::Sound::UI::Design).to receive(:terminal?).and_return(true)
    allow(MB::Sound).to receive(:live?).and_return(true)
    MB::Sound::UI::Design.instance_variable_set(:@before, nil)
    MB::Sound::UI::Design.instance_variable_set(:@last, nil)
    # (no MIDI ports here: live input never opens)
    allow(MB::Sound).to receive(:attach_session_midi).and_return(nil)
    @rebuilds = MB::Sound::Plan.rebuilds
    MB::Sound::Plan.rebuilds = :next_span
  end

  after do
    MB::Sound::Plan.rebuilds = @rebuilds
    MB::Sound::UI::Inspect.target = nil
    MB::Sound::UI::Design.instance_variable_set(:@open, false)
    MB::Sound::UI::Design.instance_variable_set(:@last, nil)
    @sessions.each(&:close)
    MB::Sound.rewind
  end

  def run(s, code) = MB::Sound::Session.with_context(session: s) { MB::Sound.module_eval(code) }

  # His order: a new init-voice track by `design`, then `arm` (design's
  # preview stops at the next bar: its graph is kept for undo; with a second
  # copy for the keys, as then: one synth would play on for them).
  def his_session
    MB::Sound.rewind
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 256, raise_errors: true)
    s.arrangement.one_synth = false
    @sessions << s
    run(s, 'design :lead')
    40.times { s.process_buffer }
    run(s, 'arm :lead')
    (2.5 * 48000 / 256).ceil.times { s.process_buffer }
    expect(s.instance_variable_get(:@kept_graphs).length).to eq(1)
    s
  end

  # Walks of a whole graph from its root (GraphNode.graph and
  # .graph_with_sources) while the block runs, less the specs' own
  # structure check (Strip.structure_check; called after it instead).
  def walks
    n = 0
    check = MB::Sound::Session::Strip.structure_check
    MB::Sound::Session::Strip.structure_check = false
    allow(MB::Sound::GraphNode).to receive(:graph_with_sources).and_wrap_original { |m, *a, **k| n += 1; m.call(*a, **k) }
    yield
    n
  ensure
    allow(MB::Sound::GraphNode).to receive(:graph_with_sources).and_call_original
    MB::Sound::Session::Strip.structure_check = check
  end

  # What the kept graph reads while asleep, listed now from scratch.
  def fresh_asleep_reads(s)
    s.instance_variable_set(:@asleep_index, nil)
    s.instance_variable_get(:@graph_node_sets).clear
    s.instance_variable_get(:@kept_graphs).each_value.flat_map { |k| k.asleep_reads = nil; s.send(:asleep_reads, k) }
  end

  it 'walks no whole graph on the render thread when a wire, an unwire, an undo, and a redo land, and reads what a fresh listing reads' do
    s = his_session
    k = s.knob_named(:"lead/cutoff")
    before = fresh_asleep_reads(s)
    4.times { s.process_buffer }

    ["wire :'lead/cutoff', :velocity, 2.oct", "unwire :'lead/cutoff/velocity'", 'undo', 'redo!'].each do |code|
      run(s, code)
      n = walks { 4.times { s.process_buffer } }
      expect(n).to eq(0), "#{code}: #{n} walks of a whole graph on the render thread"
      # (the node sets it followed are each graph's nodes now)
      expect { s.send(:check_structure!) }.not_to raise_error
      cached = s.instance_variable_get(:@kept_graphs).each_value.flat_map { |k| k.asleep_reads.last }
      expect(cached.map(&:__id__).sort).to eq(fresh_asleep_reads(s).map(&:__id__).sort)
    end
    expect(k.cables).to be_empty
    expect(fresh_asleep_reads(s)).to eq(before)
  end
end
