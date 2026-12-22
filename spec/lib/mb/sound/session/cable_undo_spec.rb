# Undo and redo of live cables: each change carries its own cable's undo
# (Session::SoundEdits::CableSubject).  It was kept as the knob's whole list
# beside the change: redo! of a `wire` undone before its bar put the cable in
# at once, and the change failed at the bar.
RSpec.describe('undo of live cables', :aggregate_failures) do
  before do
    @sessions = []
    allow(MB::Sound::UI).to receive(:show).and_return(nil)
    allow(MB::Sound::UI).to receive(:off).and_return(nil)
    @rebuilds = MB::Sound::Plan.rebuilds
    MB::Sound::Plan.rebuilds = :next_span
  end

  after do
    MB::Sound::Plan.rebuilds = @rebuilds
    @sessions.each(&:close)
    MB::Sound.bpm(120)
    MB::Sound.rewind
  end

  path = :"lead/lp4/cutoff"

  # A playing track; a bar is 187.5 blocks.
  def started(blocks = 20)
    MB::Sound.rewind
    MB::Sound.bpm(240)
    MB::Sound.seed(1)
    @s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 256, raise_errors: true)
    @sessions << @s
    run { track(:lead, events([0r, 1/16r, 48, 0.9], [1/2r, 1/16r, 55, 0.5], length: 1r).loop) { |c| c.synth(voices: 2, seed: 3) { |v| v.hz.saw.lp4(700) * v.amp_env(0.002, 0.1, 0.2, 0.05) * 0.3 } }; bg :lead }
    blocks(blocks)
    @s
  end

  def run(&b)
    MB::Sound::Session.with_context(session: @s) { MB::Sound.instance_eval(&b) }
  end

  def blocks(n)
    n.times.map { @s.process_buffer[0].dup }
  end

  def undo
    run { undo }
    listed
  end

  def redo!
    run { redo! }
    listed
  end

  # The cables on the cutoff, in order, and what waits.
  def listed
    k = @s.knob_named(:"lead/lp4/cutoff")
    k.cables.map { |c| c.muted? ? :"#{c.name} muted" : c.name } + k.waiting_cables.map { |c| :"#{c.name} waits" }
  end

  it 'waits for its bar again with redo!, where it was undone before it' do
    s = started
    s.wire_param(path, :velocity, 1.oct, start_time: 2r)
    2.times do
      expect(undo).to eq([])
      expect(redo!).to eq([:'velocity waits'])
      blocks(5)
    end
    expect(blocks(400).length).to eq(400) # (it raised here)
    expect(listed).to eq([:velocity])
    expect(undo).to eq([])
    blocks(2)
    expect(redo!).to eq([:velocity])
    expect(s.queued).to be_empty
    expect(s.knob_named(:"#{path}/velocity.amount").instance_variable_get(:@state_mirrors).length).to eq(s.knob_named(path).cables[0].lanes.length)
  end

  it 'undoes the second of two that waited, and leaves the first' do
    s = started
    s.wire_param(path, :velocity, 1.oct, start_time: 2r)
    s.wire_param(path, :keytrack, 300, start_time: 2r)
    blocks(400)
    expect(listed).to eq(%i[velocity keytrack])
    expect(undo).to eq([:velocity])
    expect(undo).to eq([])
    expect(redo!).to eq([:velocity])
    expect(redo!).to eq(%i[velocity keytrack])
  end

  it 'undoes an unwire for a later bar, before the bar and after' do
    s = started
    s.wire_param(path, :velocity, 1.oct)
    s.unwire_param(:"#{path}/velocity", start_time: 2r)
    expect(undo).to eq([:velocity])
    expect(redo!).to eq([:velocity])
    expect(s.queued.map(&:kind)).to eq([:unwire_param])
    blocks(400)
    expect(listed).to eq([])
    expect(undo).to eq([:velocity])
  end

  # (octaves over hertz: 300 Hz added below or above an octave)
  it 'puts a cable back in the place it had, which is heard' do
    s = started
    s.wire_param(path, :keytrack, 300)
    s.wire_param(path, :velocity, 1.oct)
    want = blocks(200).last(190)
    s.unwire_param(:"#{path}/keytrack")
    expect(listed).to eq([:velocity])
    expect(undo).to eq(%i[keytrack velocity])
    got = blocks(175 + 200).last(190)
    started
    @s.wire_param(path, :velocity, 1.oct)
    @s.wire_param(path, :keytrack, 300)
    other = blocks(200).last(190)
    level = ->(list) { list.map { |b| b.abs.max } }
    expect(level.(other).zip(level.(want)).map { |a, b| (a - b).abs }.max).to be > 1e-3
    # (the same bar, one later)
    expect(got.length).to eq(want.length)
    peak = ->(list) { level.(list).max }
    expect(peak.(got)).to be_within(1e-4).of(peak.(want))
  end

  it 'takes back a line that wired a cable and turned a knob, once and as one step' do
    s = started
    decay = s.knob_named(:"lead/amp_env/decay")
    s.command('one line') {
      run { turn :"lead/amp_env/decay", 0.3 }
      s.wire_param(path, :velocity, 1.oct)
    }
    blocks(2)
    expect([listed, decay.value]).to eq([[:velocity], 0.3])
    undo
    blocks(2)
    expect([listed, decay.value]).to eq([[], 0.1])
    redo!
    blocks(2)
    expect([listed, decay.value]).to eq([[:velocity], 0.3])
    expect(run { redo! }).to be_nil
  end

  it 'brings a cable back as it was when it was undone' do
    s = started
    s.wire_param(path, :velocity, 1.oct)
    blocks(2)
    # (changed since by a hand on a surface, which is no undo step)
    amount = s.knob_named(:"#{path}/velocity.amount")
    amount.set(0.4, frame: s.frame)
    s.knob_named(path).cable(:velocity).muted = true
    blocks(2)
    expect(undo).to eq([])
    blocks(2)
    expect(redo!).to eq([:'velocity muted'])
    blocks(2)
    expect(amount.value).to be_within(1e-9).of(0.4)
  end

  it 'undoes mute and revert for the cables they changed' do
    s = started
    s.wire_param(path, :keytrack, 300)
    s.wire_param(path, :velocity, 1.oct)
    run { mute :"lead/lp4/cutoff/keytrack" }
    expect(listed).to eq([:'keytrack muted', :velocity])
    run { revert :lead }
    expect(listed).to eq([])
    expect(undo).to eq([:'keytrack muted', :velocity])
    expect(undo).to eq(%i[keytrack velocity])
    expect(redo!).to eq([:'keytrack muted', :velocity])
    expect(redo!).to eq([])
  end

  it 'lands at the bar with an undo that names it, and keeps nothing prepared if that is undone' do
    s = started
    s.wire_param(path, :velocity, 1.oct)
    s.unwire_param(:"#{path}/velocity")
    run { undo on: :bar }
    expect(listed).to eq([:'velocity waits'])
    run { redo! }
    expect(listed).to eq([])
    blocks(200)
    expect(listed).to eq([])
  end

  it 'replays from a take, with undo and redo! of wires that waited' do
    MB::Sound.rewind
    MB::Sound.bpm(240)
    @s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 800, raise_errors: true)
    @sessions << @s
    lines = {
      0 => ['track(:lead, events([0r, 1/16r, 48, 0.9], [1/2r, 1/16r, 55, 0.5], length: 1r).loop) { |c| c.synth(voices: 2, seed: 3) { |v| v.hz.saw.lp4(700) * v.amp_env(0.002, 0.1, 0.2, 0.05) * 0.3 } }', 'bg :lead'],
      10 => ['MB::Sound::Session.current.wire_param(:"lead/lp4/cutoff", :velocity, 2.oct, start_time: 2r)'],
      20 => ['undo'], 30 => ['redo!'], 40 => ['wire :"lead/lp4/cutoff", :keytrack, 0.5.oct'], 50 => ['undo', 'undo'], 60 => ['redo!', 'redo!'],
      150 => ['undo'], 170 => ['redo!']
    }
    console = MB::Sound::Take.console_binding
    MB::Sound.seed(5)
    take = MB::Sound::Take.new(session: @s)
    live = 240.times.map { |i|
      (lines[i] || []).each { |code| MB::Sound::Session.with_context(session: @s) { take.line(code, console) } }
      @s.process_buffer[0].dup
    }
    expect(listed).to eq(%i[keytrack velocity])
    out = []
    take.replay.render(MB::Sound::NullOutput.new(channels: 2, sleep: false), buffer_sizes: [800], tail: 0) { |mix| out << mix[0].dup }
    expect(out).to eq(live)
  end
end
