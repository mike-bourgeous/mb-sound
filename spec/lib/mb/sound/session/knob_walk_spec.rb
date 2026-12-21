# Live knobs M5: a Session looks only at the knobs something woke
# (Session::Knobs#advance_knobs, GraphNode::Knob#wake).  A knob at rest is
# never touched; each thing that can move one wakes it; and what renders is
# bit for bit what looking at every knob each block renders.
RSpec.describe('the knob walk', :aggregate_failures) do
  before do
    @sessions = []
    @walk = MB::Sound::Session::Knobs.walk
  end

  after do
    MB::Sound::Session::Knobs.walk = @walk
    @sessions.each(&:close)
    MB::Sound.rewind
  end

  def run(s, &block) = MB::Sound::Session.with_context(session: s) { MB::Sound.instance_eval(&block) }

  def session(walk)
    MB::Sound::Session::Knobs.walk = walk
    MB::Sound.rewind
    MB::Sound.seed(3)
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 200, raise_errors: true)
    @sessions << s
    s
  end

  def awake(s) = s.instance_variable_get(:@awake_knobs).map(&:name)

  def play(s)
    run(s) {
      knob :a, 0.5, range: 0.0..1.0
      knob :b, 400.0, range: 100.0..4000.0, curve: :exp
      knob :c, 0.25, range: 0.0..1.0
      bg :p, 110.hz.saw.lp4(knob(:b)) * knob(:a) + 220.hz.sine * knob(:c), on: :now
    }
  end

  it 'puts knobs at rest to sleep and never looks at them again' do
    s = session(:woken)
    play(s)
    3.times { s.process_buffer }
    k = s.knobs
    expect(awake(s)).to eq([])
    expect(k.values.map(&:awake?)).to all(be(false))
    k.each_value { |x|
      expect(x).not_to receive(:begin_span)
      expect(x).not_to receive(:end_span)
    }
    20.times { s.process_buffer }
  end

  # What can move a knob: each { name => proc(session, buffer index) }, its
  # setup before the first buffer (:before) and its changes ({ buffer =>
  # proc }).  +wakes+ is the knob each first change wakes.
  walk_moves = {
    'a turn' => { at: { 20 => -> { turn :b, 900 } }, wakes: :b },
    'a ramp and a turn over it' => { at: { 20 => -> { turn :b, 3000, over: 1 }, 40 => -> { turn :b, 200 } }, wakes: :b },
    'a followed LFO, then a turn' => { at: { 20 => -> { turn :a, 3.hz.lfo.at(0.2..0.8) }, 60 => -> { turn :a, 0.4 } }, wakes: :a },
    'a knob following another, which turns' => { at: { 20 => -> { turn :a, :c }, 60 => -> { turn :c, 0.9 } }, wakes: :a },
    'a cable, its undo, and its redo' => { at: { 20 => -> { wire :b, 2.hz.lfo, 1.oct }, 60 => -> { undo }, 90 => -> { redo! } }, wakes: :b },
    'an undone turn' => { at: { 20 => -> { turn :b, 900 }, 60 => -> { undo } }, wakes: :b },
    'a controller' => { at: { 20 => ->(s) { s.knob_named(:b).controller_move(s.frame + 30, 0.0, takeover: :jump) } }, wakes: :b },
    'a controller step' => { at: { 20 => ->(s) { s.knob_named(:a).controller_move(s.frame + 30, nil, delta: 0.1) } }, wakes: :a },
    'a snapshot, recalled and crossfaded' => {
      at: { 5 => -> { snap :one }, 10 => -> { turn :a, 0.1; turn :b, 200 }, 30 => -> { snap :two }, 40 => -> { recall :one }, 80 => -> { xfade :one, :two, 1.0, over: 1 } }, wakes: :b,
    },
    'a knob made while others sleep' => { at: { 20 => -> { knob :d, 0.3, range: 0.0..1.0; bg :q, 330.hz.sine * knob(:d), on: :now }, 50 => -> { turn :d, 0.8 } }, wakes: :d },
  }

  def render(walk, moves, count: 130)
    s = session(walk)
    play(s)
    out = count.times.map { |i|
      m = moves[i]
      run(s) { m.arity == 1 ? instance_exec(s, &m) : instance_exec(&m) } if m
      s.process_buffer.map(&:dup)
    }
    [s, out]
  end

  walk_moves.each do |what, move|
    it "wakes for #{what}, and renders as looking at every knob does" do
      first = move[:at].keys.min
      s, = render(:woken, move[:at], count: first)
      expect(s.knob_named(move[:wakes])&.awake?).to be_falsey
      m = move[:at].values.first
      m = move[:at][10] if what.start_with?('a snapshot')
      run(s) { m.arity == 1 ? instance_exec(s, &m) : instance_exec(&m) }
      # (a turn lands with the next buffer; a controller wakes at once)
      s.process_buffer
      expect(s.knob_named(move[:wakes]).awake?).to be(true) unless s.knob_named(move[:wakes]).resting?

      _, all = render(:all, move[:at])
      _, woken = render(:woken, move[:at])
      _, checked = render(:check, move[:at])
      expect(all.flatten(1).map { |c| c.abs.max }.max).to be > 0.05
      expect(woken).to eq(all)
      expect(checked).to eq(all)
      expect(all[first..]).not_to eq(render(:all, {})[1][first..])
    end
  end

  it 'wakes a knob a member cable follows, and for learning and listening' do
    s = session(:check)
    play(s)
    3.times { s.process_buffer }
    k = s.knob_named(:b)
    expect(k.awake?).to be(false)
    k.follows_begin(Struct.new(:n) { def fused?(_f) = (self.n -= 1) <= 0 }.new(3))
    s.process_buffer
    expect(awake(s)).to eq([:b])
    4.times { s.process_buffer }
    expect(awake(s)).to eq([])

    k.listen(MB::Sound::MIDI::Stream.new(MIDIListSource.new))
    s.process_buffer
    expect(awake(s)).to eq([:b])
    k.learn
    s.process_buffer
    expect(awake(s)).to eq([:b])
    k.cc = nil
    k.listen(nil)
    2.times { s.process_buffer }
    expect(awake(s)).to eq([])
  end

  it 'keeps the walk right across drops, undo, and clear_set' do
    s = session(:check)
    play(s)
    3.times { s.process_buffer }
    k = s.knob_named(:c)
    dropped = s.drop_knobs([:c])
    expect(dropped.keys).to eq([:c])
    k.set(0.7, frame: s.frame) # (moved while out of the set)
    s.process_buffer
    expect(awake(s)).to eq([])
    s.send(:restore_dropped_knob, :c, k)
    s.process_buffer
    expect(k.value).to be > 0.25
    20.times { s.process_buffer }
    expect(k.value).to eq(0.7)
    expect(awake(s)).to eq([])

    run(s) { clear_set }
    3.times { s.process_buffer }
    expect(s.knobs).to eq({})
    run(s) { undo }
    3.times { s.process_buffer }
    run(s) { turn :a, 0.9 }
    s.process_buffer
    expect(awake(s)).to eq([:a])
  end

  it 'loses no wake from another thread' do
    s = session(:check)
    play(s)
    ks = %i[a b c].map { |n| s.knob_named(n) }
    stop = false
    t = Thread.new {
      i = 0
      until stop
        i += 1
        ks[i % 3].controller_move(0, (i % 7) / 7.0, takeover: :jump)
        Thread.pass
      end
      i
    }
    300.times { s.process_buffer; Thread.pass }
    stop = true
    expect(t.value).to be > 100
    ks.each_with_index { |k, i| k.controller_move(0, 0.25 * (i + 1), takeover: :jump) }
    30.times { s.process_buffer }
    expect(ks.map { |k| k.spec.position(k.value).round(6) }).to eq([0.25, 0.5, 0.75])
    expect(awake(s)).to eq([])
  end

  it 'fails in check mode when something moves a knob without waking it' do
    s = session(:check)
    play(s)
    3.times { s.process_buffer }
    k = s.knob_named(:a)
    k.instance_variable_get(:@pending) << MB::Sound::GraphNode::Knob::Hold.new(s.frame, 0.1)
    expect { s.process_buffer }.to raise_error(/:a doesn't rest but sleeps/)
  end
end
