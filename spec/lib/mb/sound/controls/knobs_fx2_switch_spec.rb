# Knobs fix round 2, stepped knobs (his hardware test of live knobs M4,
# notes 8-10): a track's declared param whose range is Integers
# (Knob#steps?: the init voice's `param :sync, (0..1).at(0)`) holds whole
# steps from every turn, a fader's and a slider's with hysteresis past the
# midpoint, so a build knob rebuilds only when its step changes.  Offline
# Sessions, a fake KRONOS input.
RSpec.describe('knobs fix round 2: stepped knobs', :aggregate_failures) do
  let(:ev) { MB::Sound::MIDI::Event }
  let(:kronos) { MB::Sound::Controls::Profile.kronos_127 }

  before do
    @sessions = []
    allow(MB::Sound::UI).to receive(:show).and_return(nil)
  end

  after do
    MB::Sound::Session.instance_variable_set(:@default, nil)
    @sessions.each(&:close)
    MB::Sound.rewind
  end

  def session
    MB::Sound.rewind
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 1, sleep: false), transport: MB::Sound::Sequence::Transport.new(bpm: 120),
                               channels: 1, master_gain: 1, realtime: false, buffer_size: 800, raise_errors: true)
    @sessions << s
    MB::Sound::Session.instance_variable_set(:@default, s)
    s
  end

  def run(s, code, frames: 3200)
    MB::Sound::Session.with_context(session: s) { MB::Sound.module_eval(code) }.tap { render(s, frames) }
  end

  def render(s, frames) = (frames / 800).times { s.process_buffer(800) }

  def rebuilds(s, track) = s.journal.changes.count { |e| e.kind == :bg && e.subject == track }

  describe 'Knob::Spec#stepped_value' do
    let(:spec) { MB::Sound::GraphNode::Knob::Spec.new(name: :n, default: 0, range: 0..1) }

    it 'rounds to whole steps, past the midpoint by a tenth of a step from where it is' do
      expect(spec).to be_stepped
      expect([0.0, 0.3887, 0.5, 0.8183, 1.0].map { |v| spec.stepped_value(v) }).to eq([0.0, 0.0, 1.0, 1.0, 1.0])
      expect([0.55, 0.6, 0.61, 0.9].map { |v| spec.stepped_value(v, from: 0.0) }).to eq([0.0, 0.0, 1.0, 1.0])
      expect([0.45, 0.4, 0.39, 0.1].map { |v| spec.stepped_value(v, from: 1.0) }).to eq([1.0, 1.0, 0.0, 0.0])
      expect(spec.stepped_value(0.95, from: 0.0)).to eq(1.0)

      many = MB::Sound::GraphNode::Knob::Spec.new(name: :v, default: 4, range: 1..8)
      expect(many.stepped_value(5.55, from: 4.0)).to eq(6.0) # (more than a step away: the nearest)
      expect(many.stepped_value(4.58, from: 4.0)).to eq(4.0)
      expect(many.stepped_value(4.62, from: 4.0)).to eq(5.0)
    end

    it 'leaves continuous knobs and values that are not numbers as they are' do
      cont = MB::Sound::GraphNode::Knob::Spec.new(name: :c, default: 0.5, range: 0.0..1.0)
      expect(cont).not_to be_stepped
      expect(cont.stepped_value(0.3887, from: 0.0)).to eq(0.3887)
      expect(spec.stepped_value(nil)).to be_nil
    end
  end

  it 'turns the init voice\'s sync to whole steps from the console, rebuilding only when the step changes' do
    s = session
    run(s, 'track :lead, seq(C4).n4.loop, :init; bg :lead')
    sync = s.knob_named(:"lead/sync")
    base = rebuilds(s, :lead)
    run(s, 'turn :"lead/sync", 0.3887', frames: 96_000)
    expect([sync.value, rebuilds(s, :lead) - base]).to eq([0.0, 0])
    run(s, 'turn :"lead/sync", 0.8183', frames: 96_000)
    expect([sync.value, rebuilds(s, :lead) - base]).to eq([1.0, 1])
    run(s, 'turn :"lead/sync", 0.6', frames: 96_000)
    expect([sync.value, rebuilds(s, :lead) - base]).to eq([1.0, 1])
    run(s, 'turn :"lead/sync", 0', frames: 96_000)
    expect([sync.value, rebuilds(s, :lead) - base]).to eq([0.0, 2])
  end

  # (a slider's path through +positions+ on the fake KRONOS, rendered in)
  def slide(s, *positions)
    a = kronos.control(:slider1).address
    events = positions.each_with_index.flat_map { |p, i| a.messages(p).map { |b| ev.parse(b, time: 0.01r + i * 0.02r) } }
    s.midi_in('KRONOS').input = MB::Sound::MIDI::Stream.new(MIDIListSource.new(*events))
    render(s, 24_000)
  end

  it 'steps a declared switch from a slider with hysteresis, and a step a click from an encoder; a knob keeps its fractions' do
    s = session
    run(s, 'track :lead, seq(C4).n4.loop, :init') # (not playing: the knob moves, the next build reads it)
    sync = s.knob_named(:"lead/sync")
    expect(sync.steps?).to eq(true)
    sync.respec(smooth: 0)
    s.controls.device('KRONOS', profile: kronos)
    s.assign(:"lead/sync", kronos.control(:slider1).address, input: 'KRONOS')
    seen = []
    s.add_tap { seen << sync.value }
    # (up to 0.55, back down, up past 0.6, down to 0.45, then past 0.4)
    slide(s, 0.0, 0.2, 0.4, 0.55, 0.3, 0.5, 0.65, 0.9, 0.6, 0.45, 0.42, 0.35, 0.1)
    expect(seen.chunk_while { |x, y| x == y }.map(&:first)).to eq([0.0, 1.0, 0.0])
    expect(sync.value).to eq(0.0)

    # (a stepping encoder, an NRPN's Data Increment: a whole step a click)
    seen.clear
    [1, 1, -1].each { |d| sync.controller_move(0, nil, delta: d * MB::Sound::GraphNode::Knob::PARAM_STEP, takeover: :jump, source: [:enc, :x]) }
    render(s, 1600)
    expect(sync.value).to eq(0.0)
    expect(seen.uniq).to eq([0.0]) # (the three steps land in one buffer: on, on, off)

    sync.controller_move(0, nil, delta: MB::Sound::GraphNode::Knob::PARAM_STEP, takeover: :jump, source: [:enc, :x])
    render(s, 1600)
    expect(sync.value).to eq(1.0)

    # (a knob made by `knob`, whatever its range's type: every value)
    t = session
    level = t.knob(:"t/energy", 0, range: 0..1, smooth: 0)
    expect(level.steps?).to eq(false)
    t.controls.device('KRONOS', profile: kronos)
    t.assign(:"t/energy", kronos.control(:slider1).address, input: 'KRONOS')
    slide(t, 0.0, 0.2, 0.4, 0.55)
    expect(level.value).to be_within(1.0 / 127).of(0.55)
    run(t, 'turn :"t/energy", 0.3887')
    expect(level.value).to eq(0.3887)
  end
end
