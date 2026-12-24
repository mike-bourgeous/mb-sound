# Each sound a track is given owns its knobs (Session::Sounds; the maintainer,
# 2026-12-22: "Each sound owns its knobs"): what is outside a sound (hands,
# controllers, other tracks, takes, set documents) finds the right one's.  What
# a line and the sound heard may touch is in swap_waits_spec; random histories
# in history_fuzz_spec.
RSpec.describe(MB::Sound::Session::Sounds, :aggregate_failures) do
  before do
    @sessions = []
    allow(MB::Sound::UI).to receive(:show).and_return(nil)
  end

  after do
    MB::Sound::Session.instance_variable_set(:@default, nil)
    @sessions.each(&:close)
    MB::Sound.rewind
  end

  # (a bar is 30 buffers)
  def session
    MB::Sound.rewind
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 800, raise_errors: true,
                               master_gain: 1, channels: 2, transport: MB::Sound::Sequence::Transport.new(bpm: 480))
    @sessions << s
    MB::Sound::Session.instance_variable_set(:@default, s)
    s
  end

  def quiet
    out, err = $stdout, $stderr
    $stdout = $stderr = StringIO.new
    yield
  ensure
    $stdout = out
    $stderr = err
  end

  def play(s, blocks) = blocks.times { quiet { s.process_buffer } }

  # Runs each line (a word is that instrument on the track), +blocks+ buffers
  # after each (past the next bar by default); +hand+ as a screen or a surface
  # does.
  def run(s, *lines, blocks: 36, hand: false)
    lines.map { |l|
      l = "track :x, seq(A2, C3, E3).n8.loop, L.inst.#{l}" if l.match?(/\A[a-z_]+\z/) && l != 'undo'
      r = quiet {
        hand ? MB::Sound::UI.run_line(l, s) : MB::Sound::Session.with_context(session: s) { MB::Sound.module_eval(l) }
      }
      play(s, blocks)
      r
    }.last
  end

  def playing(instrument) = session.tap { |s| run(s, instrument, 'bg :x') }
  def knob(s, path) = s.knob_named(:"x/#{path}")
  def heard(s, path) = s.heard_view { s.knob_named(:"x/#{path}") }

  # What knob +k+ gave its readers in the last buffer, its cables in.
  def gave(s, k) = k.read(s.frame - 800, 800).then { |v| v.is_a?(Numeric) ? Array.new(800, v) : v.to_a }

  # Plays to a block after a bar begins (what is typed right on a bar lands
  # there).
  def to_bar(s)
    play(s, 1)
    play(s, 1) until (s.now % 1).between?(0.02, 0.06)
  end

  # The last sample played on the left.
  def out(s) = quiet { s.process_buffer }[0][-1].to_f

  describe 'whose a knob is' do
    it 'is the sound that made it; the track\'s level, an effect\'s, and the user\'s are the session\'s' do
      s = playing('acid')
      run(s, 'level :x, -3.db', 'fx :x, L.fx.dub_echo', 'knob :mine, 0.5')
      acid = s.container?(:x)
      expect(knob(s, 'cutoff').sound).to equal(acid)
      expect(knob(s, 'diode/resonance').sound).to equal(acid)
      expect(acid.table.keys).to include(:'x/cutoff', :'x/diode/resonance')
      insert = s.knobs.keys.grep(/\Ax\/fx\//)
      expect(insert).not_to be_empty
      [:'x/level', :mine, *insert].each { |n| expect(s.knob_named(n).sound).to be_nil, n.inspect }
      before = insert.to_h { |n| [n, s.knob_named(n)] }
      run(s, 'house_bass')
      expect(insert.to_h { |n| [n, s.knob_named(n)] }).to eq(before)
      expect(knob(s, 'cutoff').sound).to equal(s.container?(:x))
      expect(s.container?(:x)).not_to equal(acid)
      expect(s.names.kind(:'x/cutoff')).to eq(:knob)
      expect(s.names.kind(:'x/env_mod')).to be_nil # (acid's)
    end

    it 'is the new sound\'s own beside one of the user\'s with its name, which follows the same controller and is there again by undo' do
      s = playing('acid')
      run(s, 'knob :"x/body", 0.4, range: 0.0..1.0, cc: 22')
      k = knob(s, 'body')
      expect(k.sound).to be_nil
      expect { run(s, 'track :x, seq(A2).n8.loop, L.inst.house_bass, to: :no_such_bus') }.to raise_error(ArgumentError)
      expect([knob(s, 'body'), k.sound, k.cell, k.latest_value, k.range]).to eq([k, nil, nil, 0.4, 0.0..1.0])
      run(s, 'house_bass')
      n = knob(s, 'body')
      expect([n.sound, n.latest_value, n.cc]).to eq([s.container?(:x), 0.7, 22])
      expect(k.latest_value).to eq(0.4)
      run(s, 'undo')
      expect(knob(s, 'body')).to equal(k)
      run(s, 'redo!')
      expect(knob(s, 'body')).to equal(n)
    end

    it 'is the sound\'s where its first line, or a block, reads one of the user\'s' do
      s = session
      run(s, 'knob :"x/cutoff", 700, range: 40.0..2000.0', 'house_bass', 'bg :x')
      expect(knob(s, 'cutoff').sound).to equal(s.container?(:x))
      expect(s.loose_knobs.map(&:name).grep(/\Ax\/cutoff/)).to eq([])
    end

    it 'goes with an untracked track, but for one that another track reads' do
      s = playing('acid')
      run(s, 'track :pad, knob(:"x/cutoff") / 1000.0', 'bg :pad')
      k = knob(s, 'cutoff')
      run(s, 'untrack :x')
      expect(s.knobs.keys.grep(/\Ax\//)).to eq([:'x/cutoff'])
      expect([knob(s, 'cutoff'), k.sound]).to eq([k, nil])
      run(s, 'undo')
      expect([knob(s, 'cutoff'), k.sound]).to eq([k, s.container?(:x)])
      expect(knob(s, 'env_mod')).not_to be_nil
    end
  end

  it 'keeps a knob that a controller moves, with it, through an instrument that has none of the name' do
    s = playing('acid')
    s.bind_cc(:'x/env_mod', 74)
    k = knob(s, 'env_mod')
    run(s, 'house_bass')
    expect(knob(s, 'env_mod')).to equal(k)
    run(s, 'acid')
    expect(knob(s, 'env_mod')).not_to equal(k)
    expect([knob(s, 'env_mod').cc, knob(s, 'env_mod').sound]).to eq([74, s.container?(:x)])
  end

  describe 'a hand' do
    it 'finishes its turn on the sound it began on, and begins another on the one that lands' do
      s = playing('acid')
      old = knob(s, 'cutoff')
      run(s, 'house_bass', blocks: 2)
      lines = []
      left = lambda { |n| lines << s.gesture_line(n) and MB::Sound::UI.run_line(lines.last, s) }
      40.times { |i|
        quiet { s.preview_turn(:'x/cutoff', 400.0 + i * 10, &left) }
        play(s, 1)
      }
      new = heard(s, 'cutoff')
      expect(new).not_to equal(old)
      expect(lines.length).to eq(1)
      lines << s.gesture_line(:'x/cutoff')
      run(s, lines.last, hand: true)
      expect(lines).to all(start_with('turn :"x/cutoff"'))
      expect(new.latest_value).to eq(790.0)
      expect(old.latest_value).to be_between(400.0, 789.0)
      was = old.latest_value
      # (three steps: the turn on the new one, the one on the old, the swap)
      run(s, 'undo')
      expect([new.latest_value, old.latest_value]).to eq([200.0, was])
    end

    it 'on a controller turns the sound heard, and the new one from the frame it lands on' do
      s = playing('acid')
      run(s, %q(surface 'K', profile: :kronos_127; assign :"x/cutoff", cc: 74, input: 'K'))
      cc = lambda { |*values|
        list = values.each_with_index.map { |v, i| MB::Sound::MIDI::Event.parse([0xb0, 74, v], time: i / 100r) }
        s.midi_in('K').input = MB::Sound::MIDI::Stream.new(MIDIListSource.new(*list))
      }
      up = (1..12).map { |i| (127 * i / 12.0).round }
      to_bar(s)
      cc.(*up)
      play(s, 12)
      old = knob(s, 'cutoff')
      top = old.range.end
      expect(old.latest_value).to eq(top)
      run(s, 'house_bass', blocks: 2)
      cc.(*up.reverse, 0)
      play(s, 12)
      expect(old.latest_value).to eq(old.range.begin)
      expect(knob(s, 'cutoff').latest_value).to eq(200.0)
      to_bar(s)
      play(s, 2)
      cc.(*up)
      play(s, 12)
      expect(old.latest_value).to eq(old.range.begin)
      expect(knob(s, 'cutoff').latest_value).to eq(knob(s, 'cutoff').range.end)
    end
  end

  describe 'a line typed after the instrument that waited is gone' do
    # (:"x/cutoff" as the graph that plays reads it)
    def read(s) = s.ui_graph(:x).graph.grep(MB::Sound::GraphNode::Knob::Reader).map(&:knob).find { |k| k.name == :'x/cutoff' }

    it 'is for the sound heard, once the start it waited for is canceled' do
      s = playing('acid')
      to_bar(s)
      run(s, 'house_bass', 'cancel(queued: :x)', 'turn :"x/cutoff", 777', blocks: 2)
      expect([read(s), read(s).latest_value]).to eq([heard(s, 'cutoff'), 777.0])
      expect(s.sound_waiting?(:x)).to eq(true) # (the track is house_bass: its line again plays it)
      run(s, 'house_bass')
      expect([read(s), read(s).latest_value]).to eq([knob(s, 'cutoff'), 200.0])
    end

    ['mute :x', 'solo :x', 'stop :x, at: :now'].each do |line|
      it "is for the new one where `#{line}`, typed while it waited, is undone, before its bar or after" do
        [2, 40].each do |blocks|
          s = playing('acid')
          to_bar(s)
          run(s, 'house_bass', blocks: 2)
          run(s, line, blocks: blocks)
          run(s, 'undo')
          expect(read(s)).to equal(knob(s, 'cutoff')), "#{blocks} blocks"
          expect(heard(s, 'cutoff')).to equal(knob(s, 'cutoff'))
          expect([s.muted?(:x), s.soloed?(:x), read(s).latest_value]).to eq([false, false, 200.0])
          run(s, 'turn :"x/cutoff", 777', blocks: 2)
          expect(read(s).latest_value).to eq(777.0)
          run(s, 'undo', 'undo')
          expect(heard(s, 'env_mod')).not_to be_nil
        end
      end
    end
  end

  it 'means the new instrument, typed while a `stop` or `untrack` of the one before is on its way' do
    ['untrack :x', 'stop :x, on: :bar'].each do |line|
      s = playing('acid')
      to_bar(s)
      old = knob(s, 'cutoff')
      run(s, line, 'house_bass', 'turn :"x/cutoff", 777', 'turn :"x/body", 0.3', 'wire :"x/env/attack", :velocity, 0.2', blocks: 1)
      expect([old.latest_value, knob(s, 'cutoff').latest_value]).to eq([300.0, 777.0]), line
      run(s, 'bg :x')
      expect([heard(s, 'cutoff').value, heard(s, 'body').value, heard(s, 'env/attack').cables.map(&:name)]).to eq([777.0, 0.3, [:velocity]]), line
    end
  end

  # (what plays and what the track is, and muted or not, after each line)
  {
    'a mute in the wait, and both undone' => [['house_bass', 0], ['mute :x', 40], ['undo', 40], ['undo', 40]],
    'both redone in one bar' => [['house_bass', 0], ['mute :x', 2], ['undo', 0], ['undo', 40], ['redo!', 0], ['redo!', 40]],
    'a mute while an undo of an instrument waits' => [['house_bass', 40], [:bar], ['undo', 0], ['mute :x', 40], ['undo', 40]],
    'a mute while its redo waits' => [['house_bass', 40], ['undo', 40], [:bar], ['redo!', 0], ['mute :x', 40], ['undo', 40]],
  }.each do |what, lines|
    it "plays the track's own instrument after #{what}, muted as the last line left it" do
      s = playing('acid')
      to_bar(s)
      lines.each { |l, blocks|
        next to_bar(s) if l == :bar
        run(s, l, blocks: blocks)
        next if blocks < 40
        name = MB::Sound::Arrangement::InstrumentPatch.entry_of(s.arrangement.tracks[:x].patch).name
        plays = s.ui_graph(:x).graph.grep(MB::Sound::GraphNode::Knob::Reader).any? { |r| r.knob.name == :'x/env_mod' } ? :acid : :house_bass
        expect([plays, s.muted?(:x)]).to eq([name, lines[..lines.index([l, blocks])].reverse.find { |x, _| x == 'mute :x' || x == 'undo' || x == 'redo!' }&.first.then { |x| x == 'mute :x' || x == 'redo!' }]), l
      }
    end
  end

  # (what plays is the same before and after: only the track took it back)
  it 'lists its knobs where undo of an `untrack` finds it still playing' do
    s = playing('acid')
    to_bar(s)
    run(s, 'house_bass', blocks: 1)
    run(s, 'untrack :x')
    expect(s.knobs.keys).to eq([])
    run(s, 'undo', blocks: 0)
    expect(s.knobs.keys).to include(:'x/cutoff', :'x/body')
  end

  # (that undo leaves what plays: taken for one that stops it, it had the next
  # line start nothing)
  it 'plays an instrument typed while the undo of a `mute` or `solo` waits' do
    ['mute :x', 'solo :x'].each do |line|
      s = playing('acid')
      to_bar(s)
      run(s, line, 'undo', 'house_bass', blocks: 1)
      expect(s.queued(:x).map(&:kind)).to eq(%i[restore bg])
      play(s, 40)
      expect([heard(s, 'body').nil?, s.muted?(:x), s.soloed?(:x)]).to eq([false, false, false]), line
    end
  end

  # (the waiting undo stood between the two: the second carried from a graph
  # gone by the bar, and was dropped)
  it 'plays the last of several blocks typed around a `mute` or `solo` and its undo' do
    block = ->(wave) { "track(:x, seq(A2, C3, E3).n8.loop) { |c| c.synth { |v| v.hz.#{wave}.lp4(700) * v.env(0.01, 0.2, 0.7, 0.2) } }" }
    waves = ->(s) { s.ui_graph(:x).graph.grep(MB::Sound::Tone).map(&:wave_type).uniq }
    %w[mute solo].each do |word|
      s = playing('acid')
      run(s, block.('saw'))
      to_bar(s)
      run(s, block.('square'), "#{word} :x", 'undo', block.('triangle'), blocks: 1)
      play(s, 80)
      expect([waves.(s), s.muted?(:x), s.soloed?(:x)]).to eq([[:triangle], false, false]), word
      run(s, 'undo')
      play(s, 40)
      expect(waves.(s)).to eq([:square]), word
    end
  end

  it 'plays an instrument typed after the undo of a `mute` was itself undone and made again' do
    [['mute :x', 'undo', 'redo!', 'undo'], ['solo :x', 'undo', 'redo!', 'undo']].each do |lines|
      s = playing('acid')
      to_bar(s)
      run(s, *lines, 'house_bass', blocks: 1)
      play(s, 80)
      expect([heard(s, 'body').nil?, s.muted?(:x), s.soloed?(:x)]).to eq([false, false, false]), lines.join('; ')
    end
  end

  it 'resumes a stopped track while the undo of a `mute` waits' do
    s = playing('acid')
    run(s, 'stop :x, at: :now')
    run(s, 'mute :x')
    run(s, 'undo', 'resume :x', blocks: 1)
    play(s, 80)
    expect([s.players.key?(:x), s.muted?(:x)]).to eq([true, false])
  end

  it "takes back what a step changed of a track's flags, and only that" do
    flags = ->(s) { [s.muted?(:x), s.soloed?(:x), s.players.key?(:x)] }
    s = playing('acid')
    run(s, 'at_bar(3) { stop :x; mute :x }', blocks: 80)
    expect(flags.(s)).to eq([true, false, false])
    run(s, 'undo')
    expect(flags.(s)).to eq([false, false, true])

    # (a mute undone before two definitions typed in one bar stays undone)
    to_bar(s)
    run(s, 'house_bass', 'acid', blocks: 1)
    run(s, 'mute :x')
    3.times { run(s, 'undo') }
    expect(flags.(s)).to eq([false, false, true])

    # (a solo typed while the undo of a mute waits)
    to_bar(s)
    run(s, 'mute :x', 'undo', 'solo :x', blocks: 1)
    play(s, 40)
    expect(flags.(s)).to eq([false, true, true])
    run(s, 'undo')
    expect(flags.(s)).to eq([false, false, true])
  end

  describe 'a reader outside the sound' do
    # What plays as :pad, all its output :"x/cutoff" / 10000.
    {
      'a track' => ['track :pad, knob(:"x/cutoff") / 10000.0', 'bg :pad'],
      'arithmetic in a player' => ['bg :pad, (knob(:"x/cutoff") * 2) / 20000.0'],
      'a knob that follows it' => ['knob :mine, 100.0, range: 0.0..20000.0', 'turn :mine, follow: :"x/cutoff"', 'bg :pad, knob(:mine) / 10000.0'],
      'a cable from it' => ['knob :mine, 0.0, range: 0.0..20000.0', 'wire :mine, knob(:"x/cutoff"), 1.0', 'bg :pad, knob(:mine) / 10000.0'],
      'an effect on the master' => ['bg :pad, 1.constant', 'master { |m| m * 0 + knob(:"x/cutoff") / 10000.0 }'],
    }.each do |what, lines|
      it "goes on to the knob of the sound that lands, gliding, and back by undo (#{what})" do
        s = playing('acid')
        run(s, 'mute :x', *lines)
        play(s, 40)
        to_bar(s)
        scale = out(s) / 300.0
        expect(scale).to be > 0
        run(s, 'house_bass', blocks: 0)
        expect(out(s)).to be_within(1e-4 * scale).of(300 * scale)
        run(s, 'turn :"x/cutoff", 450', hand: true, blocks: 2)
        expect(out(s)).to be_within(1e-3 * scale).of(450 * scale)
        blocks = Array.new(36) { quiet { s.process_buffer }[0].to_a }
        moved = blocks.reject { |b| b.minmax.reduce(:-).abs < 1e-7 }
        expect(moved.length).to eq(1)
        expect(moved[0].each_cons(2).map { |a, b| (b - a).abs }.max).to be < 5 * scale # (no step)
        expect(blocks[-1][-1]).to be_within(1e-3 * scale).of(200 * scale)
        run(s, 'turn :"x/cutoff", 1000', blocks: 2)
        expect(out(s)).to be_within(1e-3 * scale).of(1000 * scale)
        run(s, 'undo', blocks: 2)
        run(s, 'undo', 'undo')
        expect(out(s)).to be_within(1e-3 * scale).of(300 * scale)
      end
    end

    it 'goes on from a knob of the user\'s to the one of the instrument that has the name' do
      s = playing('acid')
      run(s, 'mute :x', 'knob :"x/body", 0.4, range: 0.0..2.0', 'bg :pad, knob(:"x/body") * 0.5')
      play(s, 40)
      scale = out(s) / 0.4
      run(s, 'house_bass')
      expect(out(s)).to be_within(1e-3 * scale).of(0.7 * scale)
      run(s, 'undo')
      expect(out(s)).to be_within(1e-3 * scale).of(0.4 * scale)
    end

    it 'keeps the knob it reads when the new sound has none of the name' do
      s = playing('acid')
      run(s, 'mute :x', 'bg :pad, knob(:"x/env_mod") * 0.5')
      play(s, 40)
      was = out(s)
      k = knob(s, 'env_mod')
      run(s, 'house_bass')
      expect(out(s)).to eq(was)
      expect(knob(s, 'env_mod')).to equal(k)
      run(s, 'turn :"x/env_mod", 1.0')
      expect(k.latest_value).to eq(1.0)
    end
  end

  describe 'live cables of the same instrument with other settings' do
    it 'are copies on the new sound, an LFO in phase, a muted one muted; undo has the old ones back' do
      s = playing('acid')
      run(s, 'wire :"x/cutoff", 0.5.hz.lfo, 0.5.oct', 'wire :"x/diode/resonance", :velocity, 0.2', 'mute :"x/diode/resonance/velocity"')
      old = knob(s, 'cutoff')
      run(s, "track :x, seq(A2, C3, E3).n8.loop, L.inst.acid.with(cutoff: 300, env_mod: 0.3)", blocks: 2)
      new = knob(s, 'cutoff')
      expect(new).not_to equal(old)
      expect(new.cables.map(&:name)).to eq([:lfo])
      expect(new.cables[0]).not_to equal(old.cables[0])
      expect(knob(s, 'diode/resonance').cables.map { |c| [c.name, c.muted?] }).to eq([[:velocity, true]])
      expect(knob(s, 'cutoff/lfo.amount').sound).to equal(s.container?(:x))
      play(s, 60)
      # (the very LFO: a session that never changed is where this one is, but
      # for the settings: the same cutoff)
      t = playing('acid')
      run(t, 'wire :"x/cutoff", 0.5.hz.lfo, 0.5.oct', 'wire :"x/diode/resonance", :velocity, 0.2', 'mute :"x/diode/resonance/velocity"')
      play(t, 62)
      want = gave(t, knob(t, 'cutoff'))
      expect(want.uniq.length).to be > 1
      expect(gave(s, new).zip(want).map { |a, b| (a - b).abs }.max).to be < 0.01
      run(s, 'undo')
      expect(heard(s, 'cutoff')).to equal(old)
      play(t, 36)
      expect(gave(s, old).zip(gave(t, knob(t, 'cutoff'))).map { |a, b| (a - b).abs }.max).to be < 0.01
    end
  end

  it 'moves a cable copied to the same instrument with other settings by the new sound\'s own knobs' do
    s = playing('acid')
    run(s, 'wire :"x/cutoff", 2.hz.lfo * knob(:"x/env_mod"), 1.oct', 'track :x, seq(A2, C3, E3).n8.loop, L.inst.acid.with(cutoff: 400)')
    expect(gave(s, knob(s, 'cutoff')).uniq.length).to be > 1
    run(s, 'turn :"x/env_mod", 0.0')
    expect(gave(s, knob(s, 'cutoff')).minmax).to all(be_within(0.01).of(400.0))
  end

  it 'has the amount of a cable wired by hand, while another waits, on a knob that both keep' do
    s = playing('acid')
    s.bind_cc(:'x/env_mod', 74)
    to_bar(s)
    before = s.knobs.keys
    run(s, 'house_bass', blocks: 2)
    run(s, 'wire :"x/env_mod", 2.hz.lfo, 0.2', 'turn :"x/env_mod/lfo.amount", 0.1', hand: true, blocks: 2)
    k = heard(s, 'env_mod')
    expect(k.cables.map { |c| c.amount.latest_value }).to eq([0.1])
    run(s, 'unwire :"x/env_mod/lfo"', hand: true, blocks: 2)
    [s.knobs, s.heard_view { s.knobs }].each { |l| expect(l.keys.grep(/lfo.amount/)).to eq([]) }
    expect(before).to include(:'x/env_mod')
  end

  it 'has a knob that stays for another track with its cable, whose amount turns, saves, and undoes' do
    s = playing('acid')
    run(s, 'bg :pad, knob(:"x/env_mod") * 0.5', 'wire :"x/env_mod", 2.hz.lfo, 0.2', 'house_bass')
    k = knob(s, 'env_mod')
    expect([k.sound, k.cables.map(&:name)]).to eq([s.container?(:x), [:lfo]])
    run(s, 'turn :"x/env_mod/lfo.amount", 0.1')
    expect(k.cables[0].amount.latest_value).to eq(0.1)
    # (and one wired since)
    run(s, 'wire :"x/env_mod", 3.hz.lfo, 0.3', 'turn :"x/env_mod/lfo[1].amount", 0.15')
    expect(k.cables.map { |c| c.amount.latest_value }).to eq([0.1, 0.15])
    run(s, 'undo', 'undo', 'undo', 'undo')
    expect([heard(s, 'env_mod'), k.sound, k.cables.map { |c| c.amount.latest_value }]).to eq([k, s.container?(:x), [0.2]])
    expect(heard(s, 'cutoff').latest_value).to eq(300.0)
  end

  it 'keeps the knobs of a sound that rings out moving until it is gone' do
    s = playing('init')
    run(s, 'turn :"x/release", 3.0', 'wire :"x/cutoff", 2.hz.lfo, 1.oct')
    old = knob(s, 'cutoff')
    run(s, 'house_bass', blocks: 0)
    play(s, 1) until heard(s, 'cutoff').equal?(knob(s, 'cutoff'))
    going = s.instance_variable_get(:@players).values.find { |p| p.container.equal?(old.sound) }
    expect(going).not_to be_nil
    lasts = Array.new(5) { play(s, 1); gave(s, old).last }
    expect(lasts.uniq.length).to eq(5)
  end

  describe 'with `design` open on the inspector and a surface' do
    # A surface's DESIGN on :x (made-up MIDI: its model's controls), and what
    # moves it: [mapper, a mover of the control of a knob].
    def surface(s)
      now = [100.0]
      model = MB::Sound::Surface::Model.new(MB::Sound::BControl::Profile.new.controls, shift: :user4, clock: -> { now[0] })
      side = MB::Sound::Surface::SessionSide.new(s)
      mapper = MB::Sound::Surface::Mapper.new(model, side, track: :x, worker: false, clock: -> { now[0] }, out: ->(_) {}, rings_out: ->(*) {})
      tick = lambda { |t|
        now[0] += t
        model.tick(now[0])
        mapper.tick(now[0])
      }
      find = lambda { |name|
        mapper.focus.pages.each_index { |i|
          mapper.page = i
          n, = mapper.instance_variable_get(:@bindings)[:faders]&.find { |_, b| b.knob == name }
          return n if n
        }
        nil
      }
      move = lambda { |name, *positions|
        n = find.(name) or raise "no fader has #{name.inspect}"
        positions.each { |pos|
          tick.(0.05)
          model.input(:"fader#{n}", :value, pos)
          play(s, 1)
        }
        tick.(2.0) # (the hand let go: its line)
      }
      [tick, find, move, side]
    end

    it 'shows and turns the sound heard while another waits, then the one that lands' do
      s = playing('acid')
      MB::Sound::Session.with_context(session: s) do
        tick, find, move, side = surface(s)
        gatherer = MB::Sound::UI::Inspect::Gatherer.new
        shown = -> { gatherer.call(s, { track: :x, node: nil }).nodes.flat_map(&:entries).filter_map { |e| [e.name, e.value] if e.name }.to_h }
        old = knob(s, 'cutoff')
        quiet { move.(:'x/cutoff', 0.5, 0.6, 0.7) }
        expect(old.latest_value).to be > 300.0
        was = old.latest_value
        to_bar(s)

        run(s, 'house_bass', blocks: 1)
        new = knob(s, 'cutoff')
        tick.(0.1)
        expect(side.position(:'x/cutoff')).to be_within(0.02).of(old.spec.position(was))
        expect(shown.()[:'x/cutoff']).to be_within(1).of(was)
        expect(find.(:'x/env_mod')).not_to be_nil # (acid's)
        quiet { move.(:'x/cutoff', 0.8, 0.6, 0.3) } # (past where it is, to pick it up)
        expect(old.latest_value).to be < was
        expect(new.latest_value).to eq(200.0)
        turned = old.latest_value

        play(s, 36)
        tick.(0.1)
        expect(side.position(:'x/cutoff')).to be_within(0.02).of(new.spec.position(200.0))
        expect(shown.()[:'x/cutoff']).to eq(200.0)
        expect(find.(:'x/env_mod')).to be_nil
        expect(find.(:'x/body')).not_to be_nil # (house_bass's)
        quiet { move.(:'x/cutoff', 0.5, 0.6, 0.8) }
        expect(new.latest_value).to be > 500.0
        expect(old.latest_value).to eq(turned)
        # (the hand's lines undo on their sounds, those of the one that left after
        # it is back: Undo#sink_left_turns)
        run(s, 'undo')
        expect(new.latest_value).to eq(200.0)
        run(s, 'undo')
        expect([heard(s, 'cutoff'), old.latest_value]).to eq([old, turned])
        run(s, 'undo')
        expect(old.latest_value).to eq(was)
      end
    end
  end

  describe 'takes' do
    # A take of +lines+ ([code, buffers after it, by a hand?]) on an acid that
    # plays; returns [the take, the session].
    def take_of(*lines)
      s = session
      take = MB::Sound::Take.new(session: s)
      b = MB::Sound::Take.console_binding
      [['track :x, seq(A2, C3, E3).n8.loop, L.inst.acid', 36], ['bg :x', 36], *lines].each { |code, n, hand|
        MB::Sound::Session.with_context(session: s) {
          MB::Sound::Session.with_context_fields(hand: (:heard if hand)) { quiet { take.line(code, b, hand: !!hand) } }
        }
        play(s, n)
      }
      [take, s]
    end

    # +text+ (a take's code) replayed to its end; returns the session.
    def replay(text)
      r = session
      live = MB::Sound.live?
      quiet {
        MB::Sound.live = true
        play = eval(text.sub(/\.main\(ARGV, __FILE__\)\n\z/, "\n")[/^MB::Sound::Take::Replay\.new.*/m], TOPLEVEL_BINDING) # rubocop:disable Security/Eval
        play.schedule(r)
        400.times {
          r.advance_idle = true
          r.process_buffer
        }
      }
      r
    ensure
      MB::Sound.live = live
    end

    HAND = [['track :x, seq(A2, C3, E3).n8.loop, L.inst.house_bass', 4], ['turn :"x/cutoff", 800', 4, true], ['turn :"x/cutoff", 1500', 36]].freeze

    it 'say which lines a hand ran, and replay each on its sound' do
      take, s = take_of(*HAND)
      expect([knob(s, 'cutoff').latest_value]).to eq([1500.0])
      text = take.to_ruby
      expect(text.scan('hand: true').length).to eq(1)
      expect(text).to match(/^  r\.line .*hand: true$\n\s+turn :"x\/cutoff", 800$/).or match(/turn :"x\/cutoff", 800'?, hand: true/)
      expect(text).to include('hands: true')
      r = replay(text)
      expect(knob(r, 'cutoff').latest_value).to eq(1500.0)
      turned = r.undo_steps.flat_map(&:changes).select { |c| c.kind == :turn }.map(&:knob)
      expect(turned.map { |k| [k.sound.equal?(r.container?(:x)), k.latest_value] }).to eq([[false, 800.0], [true, 1500.0]])
      run(r, 'undo')
      expect(knob(r, 'cutoff').latest_value).to eq(200.0)
    end

    it 'replay a hand\'s line typed right where the new sound lands on the one before' do
      s = session
      take = MB::Sound::Take.new(session: s)
      b = MB::Sound::Take.console_binding
      type = lambda { |code, hand = false|
        MB::Sound::Session.with_context(session: s) { MB::Sound::Session.with_context_fields(hand: (:heard if hand)) { quiet { take.line(code, b, hand: hand) } } }
      }
      type.('track :x, seq(A2, C3, E3).n8.loop, L.inst.acid')
      type.('bg :x')
      to_bar(s)
      type.('track :x, seq(A2, C3, E3).n8.loop, L.inst.house_bass')
      at = s.journal.changes.select { |e| e.kind == :bg }.last.lands.pos
      play(s, 1) until s.now >= at
      expect(s.now).to eq(at) # (the case: a bar on a block's edge)
      type.('turn :"x/cutoff", 800', true)
      play(s, 36)
      expect(knob(s, 'cutoff').latest_value).to eq(200.0)
      expect(knob(replay(take.to_ruby), 'cutoff').latest_value).to eq(200.0)
    end

    it 'from before they said so give a line typed right on a landing to the sound that lands, as they did' do
      s = session
      take = MB::Sound::Take.new(session: s)
      b = MB::Sound::Take.console_binding
      type = ->(code) { MB::Sound::Session.with_context(session: s) { quiet { take.line(code, b) } } }
      type.('track :x, seq(A2, C3, E3).n8.loop, L.inst.acid')
      type.('bg :x')
      to_bar(s)
      type.('track :x, seq(A2, C3, E3).n8.loop, L.inst.house_bass')
      at = s.journal.changes.select { |e| e.kind == :bg }.last.lands.pos
      play(s, 1) until s.now >= at
      type.('turn :"x/cutoff", 800')
      play(s, 36)
      expect(knob(replay(take.to_ruby.sub(/^ *hands: true,\n/, '')), 'cutoff').latest_value).to eq(800.0)
    end

    it 'from before they said so turn the sound heard, as they did' do
      take, = take_of(['track :x, seq(A2, C3, E3).n8.loop, L.inst.house_bass', 4], ['turn :"x/cutoff", 800', 36, true])
      r = replay(take.to_ruby.sub(/^ *hands: true,\n/, '').gsub(', hand: true', ''))
      expect(knob(r, 'cutoff').latest_value).to eq(200.0)
      run(r, 'undo', 'undo')
      expect(knob(r, 'cutoff').latest_value).to be_between(300.0, 800.0)
    end
  end

  describe 'a set document' do
    it 'gives its lines to the sound its track line makes, over a track that plays another' do
      a = playing('house_bass')
      run(a, 'turn :"x/cutoff", 700', 'turn :"x/sustain", 0.4')
      text = quiet { MB::Sound::GraphIO.dump(a.arrangement, name: 'own') }
      s = playing('acid')
      run(s, 'turn :"x/cutoff", 1234')
      old = knob(s, 'cutoff')
      quiet { MB::Sound::Session.with_context(session: s) { MB::Sound::GraphIO.load(text, session: s) } }
      expect([knob(s, 'cutoff').latest_value, knob(s, 'sustain').latest_value]).to eq([700.0, 0.4])
      expect(old.latest_value).to eq(1234.0)
      play(s, 40)
      expect(heard(s, 'cutoff').value).to eq(700.0)
      # (and over the same instrument)
      quiet { MB::Sound::Session.with_context(session: s) { MB::Sound::GraphIO.load(text, session: s) } }
      play(s, 40)
      expect([heard(s, 'cutoff').value, knob(s, 'sustain').latest_value]).to eq([700.0, 0.4])
      expect(s.knobs.values.select { |k| k.sound.nil? && k.name.to_s.start_with?('x/') }.map(&:name) - %i[x/level x/pan x/key x/auto]).to eq([])
    end
  end

  it 'leaves nothing of a set document that doesn\'t load' do
    s = playing('acid')
    text = quiet { MB::Sound::GraphIO.dump(s.arrangement, name: 'own') }
    bad = text.sub(/^track :x, x, :acid.*$/, 'track :x, x, :no_such_instrument')
    expect(bad).not_to eq(text)
    expect { quiet { MB::Sound::Session.with_context(session: s) { MB::Sound::GraphIO.load(bad, session: s) } } }.to raise_error(StandardError, /no_such_instrument/)
    expect(s.loose_knobs.map(&:name).grep(/\Ax\//)).to eq([])
    run(s, 'house_bass')
    expect(s.knobs.keys).not_to include(:'x/env_mod', :'x/drive')
  end

  it 'reads a scene\'s number for a track as the sound at its bar' do
    s = playing('acid')
    run(s, 'scene :up, x: :on, "x/cutoff": 900', 'house_bass')
    run(s, 'launch :up')
    expect(heard(s, 'cutoff').value).to eq(900.0)
  end
end
