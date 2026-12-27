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

  # (what a take from before, or a block, has: a typed one takes no bar)
  def undo_waits(**point) = run { MB::Sound::Session.current.undo(**(point.empty? ? { on: :bar } : point)) }

  def redo!
    run { redo! }
    listed
  end

  # The cables on the cutoff, in order, and what waits.
  def listed
    k = @s.knob_named(:"lead/lp4/cutoff")
    coming = @s.cables_to_come.filter_map { |x, c, _| c if x.equal?(k) && !k.cables.include?(c) }
    k.cables.map { |c| c.muted? ? :"#{c.name} muted" : c.name } + coming.map { |c| :"#{c.name} waits" }
  end

  # The voices that read the cable's amount with map nodes.
  def readers(ses) = (ses.knob_named(:"lead/lp4/cutoff/velocity.amount")&.instance_variable_get(:@state_mirrors) || []).length

  it 'undoes an unwire and a wire of one name in one line' do
    s = started
    run { wire path, 1.hz.lfo, 1.oct }
    blocks(1)
    old = s.knob_named(path).cables[0]
    s.command('swap') { s.unwire_param(:"lead/lp4/cutoff/lfo"); run { wire path, 2.hz.lfo, 0.5.oct } }
    blocks(1)
    now = s.knob_named(path).cables[0]
    2.times do
      run { undo on: :now }
      blocks(1)
      expect(s.knob_named(path).cables).to eq([old])
      run { redo! on: :now }
      blocks(1)
      expect(s.knob_named(path).cables).to eq([now])
    end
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
    expect(readers(s)).to eq(s.knob_named(path).cables[0].places.length) unless containers?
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
    undo_waits
    expect(listed).to eq([:'velocity waits'])
    run { redo! }
    expect(listed).to eq([])
    blocks(200)
    expect(listed).to eq([])
  end

  # (the first landed at the bar, over the second, for good)
  it 'brings an undo that waits for the bar forward to one of an older line' do
    s = started
    s.wire_param(path, :velocity, 1.oct)
    s.unwire_param(:"#{path}/velocity")
    undo_waits
    expect(listed).to eq([:'velocity waits'])
    expect(undo).to eq([])
    expect(s.queued).to be_empty
    expect(redo!).to eq([:velocity])
    expect(redo!).to eq([])
    2.times { undo_waits }
    blocks(200)
    expect(listed).to eq([])
    # (at bars of their own: each at its own)
    2.times { redo! }
    undo_waits
    bar = (s.now / 1r).floor + 3
    undo_waits(at: MB::Sound.bar(bar + 1))
    blocks(200)
    expect(listed).to eq([:velocity])
    blocks(400)
    expect(listed).to eq([])
  end

  # (two cables that had the name, one after the other)
  it 'takes back a cable wired in the place of another, at once or at the bar' do
    [%i[bar now], %i[bar bar], %i[now now], %i[now bar]].each do |first, second|
      s = started
      s.wire_param(path, :velocity, 1.oct)
      s.unwire_param(:"#{path}/velocity")
      s.wire_param(path, :velocity, 300)
      undo_waits(on: first)
      undo_waits(on: second)
      blocks(200)
      k = s.knob_named(path)
      expect(k.cables.map { |c| [c.name, c.curve] }).to eq([[:velocity, :pitch]]), "#{first}, #{second}: #{listed}"
      expect(k.waiting_cables).to be_empty
      expect(undo).to eq([])
    end
  end

  # (undone at that bar or after it, the newer line put the cable back)
  it 'leaves the last word to an undo that waited as a line was typed' do
    %i[now bar after].each do |at|
      s = started
      s.wire_param(path, :velocity, 1.oct)
      undo_waits
      run { mute :"lead/lp4/cutoff/velocity" }
      if at == :after
        blocks(200)
        undo
      else
        undo_waits(on: at)
        expect(listed).to eq([at == :now ? :velocity : :'velocity muted'])
        blocks(200)
      end
      expect(listed).to eq([])
      expect(s.queued).to be_empty
    end
  end

  it 'leaves a cable out that was unwired while the undo of its mute waited' do
    s = started
    s.wire_param(path, :velocity, 1.oct)
    run { mute :"lead/lp4/cutoff/velocity" }
    undo_waits
    s.unwire_param(:"#{path}/velocity")
    blocks(200)
    expect(listed).to eq([])
    expect(undo).to eq([:velocity])
  end

  # (each line's undo takes back its own, though both landed on one frame)
  it 'takes back a cable and a key that changed on one bar one by one, typed in either order' do
    mute_cable = proc { mute :"lead/lp4/cutoff/velocity", on: :bar }
    change_key = proc { key :fs, on: :bar }
    %i[now bar].product([[mute_cable, change_key], [change_key, mute_cable]]).each do |on, lines|
      s = started
      run { key :c, :major, at: :now }
      s.wire_param(path, :velocity, 1.oct)
      state = -> { [listed, s.transport.key_at(s.now).to_s] }
      lines.each { |l| run(&l) }
      expect(s.queued.map { |e| e.lands.pos }.uniq.length).to eq(1)
      blocks(200)
      expect(state.()).to eq([[:'velocity muted'], 'F# major'])
      undo_waits(on: on)
      blocks(200)
      expect(state.()).to eq(lines[0].equal?(mute_cable) ? [[:'velocity muted'], 'C major'] : [[:velocity], 'F# major'])
      undo_waits(on: on)
      blocks(200)
      expect(state.()).to eq([[:velocity], 'C major'])
      2.times { run { redo! } }
      blocks(200)
      expect(state.()).to eq([[:'velocity muted'], 'F# major'])
    end
  end

  it 'keeps one set of lanes for a cable that two undos bring back' do
    s = started
    s.wire_param(path, :velocity, 1.oct)
    blocks(2)
    places = s.knob_named(path).cables[0].places.length
    run { mute :"lead/lp4/cutoff/velocity" }
    s.unwire_param(:"#{path}/velocity")
    3.times do
      2.times { undo_waits }
      expect(readers(s)).to be <= places
      run { redo! 2 }
      expect([listed, readers(s)]).to eq([[], 0])
    end
  end

  it 'names a cable beside one that waits, its own wire or an undo' do
    s = started
    s.wire_param(path, :velocity, 300, start_time: 2r)
    expect(s.wire_param(path, :velocity, 1.oct)).to eq(:"#{path}/velocity[1]")
    s.unwire_param(:"#{path}/velocity[1]")
    undo_waits
    expect(s.wire_param(path, :velocity, 2.oct)).to eq(:"#{path}/velocity[2]")
    blocks(400)
    expect(listed.sort).to eq(%i[velocity velocity[1] velocity[2]])
    3.times { undo }
    expect(listed).to eq([])
  end

  it 'leaves a cable alone that a line for a later bar no longer means' do
    # (refused at its bar)
    s = started
    s.instance_variable_set(:@raise_errors, false)
    s.wire_param(path, :velocity, 1.oct)
    s.wire_param(path, :velocity, 300, start_time: 2r)
    asked = 0
    allow_any_instance_of(MB::Sound::GraphNode::Knob::Reader).to receive(:follow!).and_wrap_original do |original, node|
      raise ArgumentError, 'refused' if (asked += 1) == 1

      original.call(node)
    end
    unless containers? # (where no voice refuses a source it runs itself)
      expect { blocks(400) }.to output(/refused/).to_stderr
      expect(listed).to eq([:velocity])
      expect([undo, undo]).to eq([[:velocity], []])
    end

    # (unwired by another line before its bar, and one of its name wired)
    started
    @s.wire_param(path, :velocity, 1.oct)
    @s.unwire_param(:"#{path}/velocity", start_time: 2r)
    @s.unwire_param(:"#{path}/velocity")
    @s.wire_param(path, :velocity, 300)
    blocks(400)
    k = @s.knob_named(path)
    expect(k.cables.map { |c| [c.name, c.curve] }).to eq([[:velocity, :linear]])
    expect(undo).to eq([])
    expect(undo).to eq([:velocity])
    expect(k.cables[0].curve).to eq(:pitch)
    expect(undo).to eq([:velocity])
    expect(undo).to eq([])
  end

  it 'brings a cable back on, though COMPARE had it off' do
    s = started
    s.wire_param(path, :velocity, 1.oct)
    on = -> { s.knob_named(path).cables.map(&:on?) }
    run { compare :lead }
    undo
    run { compare :lead }
    redo!
    expect(on.()).to eq([true])
    run { compare :lead }
    expect(on.()).to eq([false])
    s.unwire_param(:"#{path}/velocity")
    undo
    expect(on.()).to eq([false]) # (still comparing)
    run { compare :lead }
    expect(on.()).to eq([true])
  end

  # (another sound's knob may have the name by the time a line is undone)
  it 'finds its knob by the change, not by the name' do
    s = started
    s.wire_param(path, :velocity, 1.oct)
    s.wire_param(path, :keytrack, 300, start_time: 2r)
    k = s.knob_named(path)
    other = MB::Sound::GraphNode::Knob.new(path, 500, session: s, range: 20..20000)
    knobs = s.instance_variable_get(:@knobs)
    lock = s.instance_variable_get(:@knob_lock)
    lock.synchronize { s.send(:change_walk, k, other) { knobs[path] = other } }
    run { undo }
    run { undo }
    expect(k.cables + k.waiting_cables).to eq([])
    run { redo! }
    run { redo! }
    blocks(400)
    expect(k.cables.map(&:name)).to eq(%i[velocity keytrack])
    expect(other.cables).to eq([])
  ensure
    lock&.synchronize { s.send(:change_walk, k, other) { knobs[path] = k } }
  end

  it 'keeps what update! made of a cable, and lands at once with an amount of an earlier one' do
    s = started
    s.wire_param(path, :velocity, 1.oct)
    run { update! :lead }
    s.unwire_param(:"#{path}/velocity")
    expect(undo).to eq([:velocity])
    expect(s.knob_named(path).cables[0].defined).to be(true)
    redo!
    s.wire_param(path, :velocity, 2.oct)
    blocks(2)
    expect(undo).to eq([])
  end

  it 'keeps nothing of a cable that a voice refuses as it comes back', map_nodes: 'no voice refuses a source it runs itself' do
    s = started
    s.wire_param(path, :velocity, 1.oct)
    undo
    blocks(4) # (until then it fades, still in the voices)
    asked = 0
    allow_any_instance_of(MB::Sound::GraphNode::Knob::Reader).to receive(:follow!).and_wrap_original do |original, node|
      raise ArgumentError, 'refused' if (asked += 1) == 3

      original.call(node)
    end
    expect { run { redo! } }.to raise_error(ArgumentError, 'refused')
    expect(listed).to eq([])
    expect(s.knob_named(:"#{path}/velocity.amount").instance_variable_get(:@state_mirrors) || []).to be_empty
  end

  # (a take from before a cable's undo was a change of its own has one
  # landing for a knob's cables in `revert`, and none in an undo: they come
  # where they were, and after the rest)
  it 'changes the cables after the rest of a line, where an older take has no landing for them' do
    s = started
    s.wire_param(:"lead/amp_env/attack", :velocity, 0.01)
    s.wire_param(:"lead/amp_env/attack", :keytrack, 0.01)
    run { turn :"lead/lp4/cutoff", 1500 }
    blocks(2)
    news = ->(&b) {
      last = s.journal.changes.last.seq
      run(&b)
      s.journal.changes.select { |e| e.seq > last }.map { |e| [e.kind, e.subject.to_s.delete_prefix('lead/')] }
    }
    expect(news.() { revert :lead }).to eq([[:unwire_param, 'amp_env/attack'], [:turn, 'lp4/cutoff'], [:unwire_param, 'amp_env/attack']])
    expect(news.() { undo }.map(&:last)).to eq(%w[lp4/cutoff amp_env/attack/velocity amp_env/attack/keytrack])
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
