# Knobs that a track's effect block reads once, while it builds (fx-knob-1:
# `fx :o, ->(s) { s.shape_db({...}, mix: knob(:cross)) }`, where every `turn
# :cross` landed and changed nothing): a turn rebuilds the track at its launch
# point, as a knob its patch reads that way does (BuildKnobs).  A bus's and the
# master's effects did already.
RSpec.describe(MB::Sound::Arrangement::BuildKnobs, :aggregate_failures) do
  after do
    @session&.close
    MB::Sound.rewind
  end

  def run(&block) = MB::Sound::Session.with_context(session: @session) { MB::Sound.instance_eval(&block) }

  # 6 dB of gain, or none at 0: its share is a number read while it builds.
  LOUDER = ->(s) { s.shape_db({ -80.db => -74.db, -20.db => -14.db }, mix: MB::Sound.knob(:cross)) }

  def start(&block)
    MB::Sound.seed(1)
    @session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), channels: 2, buffer_size: 800, realtime: false, raise_errors: true, master_gain: 1)
    run do
      knob :cross, (0.0..1.0).at(1.0)
      # (each note over before the next bar, so a replaced graph is silent there)
      track(:o, seq(MB::Sound::A3, nil).n2.loop) { |c| c.synth(voices: 1) { |v| v.hz.sine * v.env(0.01, 0.1, 1, 0.05) } * 0.1 }
      bg :o
    end
    run(&block) if block
  end

  # How often the track's graph was given to the session.
  def builds = @session.journal.entries.select { |e| e.kind == :bg }.map(&:seq).uniq.length

  # The level of the note in the bar after next (what waits for its bar has
  # landed, and what it replaced has rung out), in dB against no effect.
  def level
    to = @session.now.ceil + 1
    @session.process_buffer while @session.now < to
    out = Array.new(40) { @session.process_buffer[0].dup }
    (20 * Math.log10(SpecBuffers.join(out)[8000..20_000].abs.max / 0.1) + 1.2).round(1) # (the note's velocity takes 1.2 dB)
  end

  { 'a block' => -> { LOUDER }, 'a chain with a library effect before it' => -> { [MB::Sound.arack { |s| s * 1 }, LOUDER] }, 'a rack' => -> { MB::Sound.arack(&LOUDER) } }.each do |what, chain|
    it "rebuilds the track once for a turn of a knob that #{what} in its fx reads while it builds" do
      start
      c = chain.call
      run { fx :o, c }
      expect(level).to be_within(0.2).of(6)
      expect(@session.arrangement.build_knob?(:cross)).to be(true)
      expect(@session.arrangement.build_knobs_of(:o)).to include(:cross)

      before = builds
      expect(run { turn :cross, 0.0 }.to_s).to include('turn :cross')
      expect(level).to be_within(0.2).of(0)
      expect(builds).to eq(before + 1)
      run { undo }
      expect(level).to be_within(0.2).of(6)
      expect(@session.knobs[:cross].value).to eq(1)
      run { redo! }
      expect(level).to be_within(0.2).of(0)
    end
  end

  it "rebuilds a bus's effects and the master's too" do
    start { bus(:b) { |s| LOUDER.(s) } }
    @session.route(:o, to: :b)
    expect(level).to be_within(0.2).of(6)
    run { turn :cross, 0.0 }
    expect(level).to be_within(0.2).of(0)

    @session.close
    start { master { |s| LOUDER.(s) } }
    expect(level).to be_within(0.2).of(6)
    run { turn :cross, 0.0 }
    expect(level).to be_within(0.2).of(0)
  end

  it 'reads the knob for these effects only: another chain, or none, is no rebuild, and an undo of it is again' do
    start { fx :o, LOUDER }
    expect(level).to be_within(0.2).of(6)
    run { fx :o, :off }
    expect(level).to be_within(0.2).of(0)
    expect(@session.arrangement.build_knob?(:cross)).to be(false)
    expect(@session.arrangement.build_knob_names).not_to include(:cross)
    # (a plain knob again: a ramp too)
    before = builds
    run { turn :cross, 0.5, over: 1 }
    @session.process_buffer
    expect(builds).to eq(before)
    run { undo }
    level

    run { undo }
    expect(level).to be_within(0.2).of(6)
    run { turn :cross, 0.0 }
    expect(level).to be_within(0.2).of(0)
    expect { run { turn :cross, 1, over: 1 } }.to raise_error(ArgumentError, /:cross is read when o builds, so it takes plain values/)
  end

  it 'takes a turn while the track is stopped, and saves and loads as a knob that turns' do
    start { fx :o, LOUDER }
    level
    run { stop :o }
    150.times { @session.process_buffer }
    run { turn :cross, 0.0 }
    run { bg :o }
    expect(level).to be_within(0.2).of(0)
    run { turn :cross, 1.0 }
    expect(level).to be_within(0.2).of(6)

    text = run { MB::Sound::GraphIO.dump(MB::Sound.set, name: 'x') }
    expect(text).to include('mix: cross)')
    @session.close
    @session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), channels: 2, buffer_size: 800, realtime: false, raise_errors: true, master_gain: 1)
    MB::Sound.rewind
    run do
      MB::Sound::GraphIO.load(text, session: MB::Sound::Session.current)
      bg :o, MB::Sound::Session.current.arrangement.tracks[:o].clip
    end
    expect(level).to be_within(0.2).of(6)
    run { turn :cross, 0.0 }
    expect(level).to be_within(0.2).of(0)
  end

  it 'goes back to where it is by a second turn before the bar' do
    start { fx :o, LOUDER }
    level
    run { turn :cross, 0.0 }
    run { turn :cross, 1.0 }
    expect(level).to be_within(0.2).of(6)
    expect(@session.knobs[:cross].value).to eq(1)
  end

  it 'takes a turn to where a later one goes at its own bar' do
    [->(s) { s.turn(:cross, 0.0) }, ->(s) { s.command('turn') { s.turn_knobs({ cross: 0.0 }) } }].each do |line|
      start { fx :o, LOUDER }
      level
      run { turn :cross, 0.0, in: 20 }
      run { line.call(MB::Sound::Session.current) }
      expect(level).to be_within(0.2).of(0)
      expect(@session.knobs[:cross].value).to eq(0)
      @session.close
      MB::Sound.rewind
    end
  end

  it 'turns once for a fader, as it rests' do
    start { fx :o, LOUDER }
    level
    side = MB::Sound::Surface::SessionSide.new(@session)
    before = builds
    [0.8, 0.5, 0.2, 0.0].each do |v|
      side.preview(:cross, v)
      @session.process_buffer
    end
    expect(builds).to eq(before)
    expect(side.commit(:cross)).to eq('turn :cross, 0')
    expect(builds).to eq(before + 1)
    expect(level).to be_within(0.2).of(0)
    run { undo }
    expect(level).to be_within(0.2).of(6)
  end

  it "lets the old effect ring out: an echo in the chain goes on through the turn" do
    start { fx :o, ->(s) { LOUDER.(s).delay(1.5, feedback: 0.6, smooth: false) } }
    level
    old = level
    before = builds
    at = @session.now.ceil
    @session.process_buffer while @session.now < at + 1 / 8r
    run { turn :cross, 0.0, on: :now }
    expect(builds).to eq(before + 1)
    # (the bar's own note comes 1.5 s late: until then only echoes from before the turn)
    out = Array.new(60) { @session.process_buffer[0].dup }
    expect(out.map { |b| b.abs.max }.max).to be > 0.02
    # (then with the new mix)
    expect(old - level).to be > 2
  end

  it 'replays from a take sample for sample' do
    @session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), channels: 2, buffer_size: 800, realtime: false, raise_errors: true)
    lines = {
      0 => ['knob :cross, (0.0..1.0).at(1.0)', 'track(:o) { |c| c.synth(voices: 2) { |v| v.hz.saw * v.env(0.01, 0.1, 0.5, 0.05) } * 0.1 }', 'bg :o, seq(A3, C4).n4.loop',
            'fx :o, ->(s) { s.shape_db({ -80.db => -74.db, -20.db => -14.db }, mix: knob(:cross)) }'],
      30 => ['turn :cross, 0.2'],
      200 => ['turn :cross, 0.9, on: :now'],
      260 => ['undo'],
    }
    b = MB::Sound::Take.console_binding
    MB::Sound.seed(5)
    t = MB::Sound::Take.new(session: @session)
    live = SpecBuffers.join(Array.new(460) { |i|
      lines.fetch(i, []).each { |code| MB::Sound::Session.with_context(session: @session) { t.line(code, b) } }
      @session.process_buffer[0].dup
    })
    # (the turns are heard: 6 dB's share, down, up, down again)
    a, b, c, d = [[60, 110], [130, 190], [210, 250], [380, 440]].map { |i, j| live[i * 800...j * 800].abs.max }
    expect([a / b, c / b, c / d].min).to be > 1.2
    MB::Sound.seed(5)
    data = []
    t.replay.render(MB::Sound::NullOutput.new(channels: 2, sleep: false), buffer_sizes: [800], tail: 0) { |mix| data << mix[0].dup }
    expect((SpecBuffers.join(data)[0...live.length] - live).abs.max).to eq(0)
  end

  # (`track :t, L.inst.reed_piano` after a bind or a fader on an effect's
  # number: "No knob :"t/fx/time"", the track unchanged)
  { 'a number read as it plays' => ['lp4: :cutoff', 'cutoff', 80, ->(s) { s.lp4(5000) }],
    'a number read while it builds' => ['shape_db: :mix', 'mix', 0.0, ->(s) { s.shape_db({ -80.db => -74.db, -20.db => -14.db }, mix: 1.0) }] }.each do |what, (which, param, to, effect)|
    it "keeps #{what} turnable through a new instrument, and through a save and load" do
      name = :"o/fx/#{param}"
      start { fx :o, effect }
      level
      method, arg = which.split(': :').map(&:to_sym)
      run { bind :o, method => arg }
      level
      reed = MB::Sound::L.inst.reed_piano
      expect { run { track :o, reed } }.not_to raise_error
      heard = level
      run { turn name, to }
      expect((level - heard).abs).to be > 3
      run { undo }
      run { undo }
      expect(@session.arrangement.tracks[:o].patch).not_to be_nil
      level
      run { redo! }
      expect((level - heard).abs).to be < 1.5 # (its long notes add up over the bars)
      # (its place among the patch's calls of that name is another now)
      run { track(:o) { |c| (c.synth(voices: 1) { |v| v.hz.sine * v.env(0.01, 0.1, 1, 0.05) } * 0.1).softclip(0.8, 1).shape_db({ -80.db => -80.db, 0.db => 0.db }, mix: 1.0) } }
      heard = level

      text = run { MB::Sound::GraphIO.dump(MB::Sound.set, name: 'x') }
      @session.close
      @session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), channels: 2, buffer_size: 800, realtime: false, raise_errors: true, master_gain: 1)
      MB::Sound.rewind
      run do
        MB::Sound::GraphIO.load(text, session: MB::Sound::Session.current)
        bg :o, MB::Sound::Session.current.arrangement.tracks[:o].clip
      end
      expect(level).to be_within(0.1).of(heard)
      expect { run { track :o, reed } }.not_to raise_error
      heard = level
      run { turn name, to }
      expect((level - heard).abs).to be > 3
      again = run { MB::Sound::GraphIO.dump(MB::Sound.set, name: 'x') }
      expect(again.scan(/^bind .*/)).to eq(what.include?('builds') ? ['bind :o, shape_db: :mix, as: :"o/fx/mix"'] : [])
      expect(text.scan(/^bind .*/)).to eq(what.include?('builds') ? ['bind :o, shape_db: :mix, nth: 1, as: :"o/fx/mix"'] : [])
    end
  end
end
