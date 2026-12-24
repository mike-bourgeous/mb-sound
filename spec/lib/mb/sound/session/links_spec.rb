# `link` (Session::Links, live knobs M6): knobs that follow another as it is
# or across a range of their own; and `snap` of a section.
RSpec.describe(MB::Sound::Session::Links, :aggregate_failures) do
  before { @sessions = [] }

  after do
    @sessions.each(&:close)
    MB::Sound.rewind
  end

  LINK_LEAD = :'a/lp4/cutoff'
  LINK_CUTOFF = :'b/lp4/cutoff'
  LINK_RESONANCE = :'b/lp4/resonance'

  def run(s, &block) = MB::Sound::Session.with_context(session: s) { MB::Sound.instance_exec(&block) }
  def go(s, blocks = 6) = blocks.times { s.process_buffer }
  def value(s, name) = s.knob_named(name).value
  def linked?(s, name) = !s.link_of(s.knob_named(name)).nil?
  def text(s) = MB::Sound::GraphIO.dump(s.arrangement)

  def empty(size = 800)
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: size)
    @sessions << s
    s
  end

  # Tracks :a and :b, a saw through a filter each (cutoff 800), playing.
  def session
    s = empty
    run(s) { %i[a b].each { |t| track(t, seq(MB::Sound::C3).n8.loop) { |c| c.tone.saw.lp4(800, resonance: 0.2) }; bg t } }
    go(s)
    s
  end

  # Track :b's line again, with cutoff +hz+ and a level.
  def again(hz) = proc { track(:b, seq(MB::Sound::C3).n8.loop) { |c| c.tone.saw.lp4(hz, resonance: 0.2) * 0.5 } }

  it 'makes one knob play another one\'s value until it is turned itself, and undo links it again' do
    s = session
    expect(run(s) { link LINK_LEAD, LINK_CUTOFF }).to eq(':"b/lp4/cutoff" follows :"a/lp4/cutoff"')
    run(s) { turn LINK_LEAD, 2000 }
    go(s)
    expect(value(s, LINK_CUTOFF)).to eq(2000)
    run(s) { turn LINK_CUTOFF, 300 }
    go(s)
    run(s) { turn LINK_LEAD, 1000 }
    go(s)
    expect([value(s, LINK_LEAD), value(s, LINK_CUTOFF)]).to eq([1000, 300])
    run(s) { undo 2, on: :now }
    go(s)
    expect([value(s, LINK_LEAD), value(s, LINK_CUTOFF)]).to eq([2000, 2000])
    expect(linked?(s, LINK_CUTOFF)).to eq(true)
  end

  # (he typed `links`, `wires` (`{}` with two links on), and `cables`: "plural
  # should list", 2026-12-23)
  it 'are listed by `links`, as their lines have them; `wires` lists streams and cables, and names `links` when there are only those' do
    s = session
    expect([run(s) { links }, run(s) { wires }]).to eq([{}, {}])
    run(s) { link :bright, 'a/lp4/cutoff' => 400.hz..6000.hz, 'b/lp4/cutoff' => 1800.hz..150.hz }
    run(s) { link :'a/lp4/resonance', LINK_RESONANCE }
    go(s)
    expect(run(s) { links }).to eq(bright: '"a/lp4/cutoff" => 400.hz..6000.hz, "b/lp4/cutoff" => 1800.hz..150.hz', 'a/lp4/resonance': ':"b/lp4/resonance"')
    expect { expect(run(s) { wires }).to eq({}) }.to output(/`links` lists/).to_stdout
    run(s) { wire :'a/lp4/drive', 3.hz.lfo, 0.5 }
    go(s, 150)
    expect(run(s) { wires }.to_a).to match([[:'a/lp4/drive/lfo', /\Alfo .*0\.5/]])
    expect(MB::Sound::ErrorFormat.word_guess(:cables).call).to match(/wires .* links/)
  end

  # (the file had no `link` line: until the bar, the leader's name is the new
  # instrument's knob)
  it 'is in a set saved while a new instrument of its leader waits for the bar' do
    s = empty
    run(s) { %i[a b].each { |t| track(t, seq(MB::Sound::C3).n8.loop, MB::Sound::L.inst.init); bg t } }
    go(s)
    run(s) { link :'a/cutoff', :'b/cutoff' }
    go(s)
    expect(text(s)).to include('link :"a/cutoff", :"b/cutoff"')
    run(s) { track :a, seq(MB::Sound::C3).n8.loop, MB::Sound::L.inst.acid }
    go(s, 1)
    expect(s.queued).not_to be_empty
    saved = text(s)
    expect(saved).to include('link :"a/cutoff", :"b/cutoff"')
    expect(saved).not_to include("isn't in the set")
    go(s, 150)
    expect(s.link_of(s.knob_named(:'b/cutoff'))&.first).to equal(s.knob_named(:'a/cutoff'))
    l = empty
    run(l) { MB::Sound::GraphIO.load(saved, session: l) }
    expect(l.link_of(l.knob_named(:'b/cutoff'))&.first).to equal(l.knob_named(:'a/cutoff'))
  end

  # (at the bar a link goes on by name: the two stopped the player there, and a
  # set saved before it didn't load)
  it 'is refused where it would be a loop once a waiting instrument lands' do
    s = empty
    run(s) { knob :cut, 900.0, range: 100.0..8000.0; %i[a b].each { |t| track(t, seq(MB::Sound::C3).n8.loop, MB::Sound::L.inst.init); bg t } }
    go(s)
    run(s) { link :'a/cutoff', :'b/cutoff', :cut }
    go(s)
    run(s) { track :a, seq(MB::Sound::C3).n8.loop, MB::Sound::L.inst.acid }
    expect { run(s) { link :'b/cutoff', :'a/cutoff' } }.to raise_error(ArgumentError, /follows it already/)
    expect { run(s) { link :cut, 'a/cutoff' => 400.hz..3000.hz } }.to raise_error(ArgumentError, /follows it already/)
    l = empty
    expect { run(l) { MB::Sound::GraphIO.load(MB::Sound::GraphIO.dump(s.arrangement), session: l) } }.not_to raise_error
    go(s, 150)
    expect(s.knob_named(:'b/cutoff').value).to eq(s.knob_named(:'a/cutoff').value)
  end

  # (the macro's undo waited for the bar, and landed over the other's)
  it 'is undone at once, a macro over linked knobs and then their link, within one bar' do
    s = session
    run(s) { link LINK_LEAD, LINK_CUTOFF }
    go(s)
    run(s) { link :bright, 'a/lp4/cutoff' => 400.hz..6000.hz, 'b/lp4/cutoff' => 3000.hz..500.hz }
    go(s)
    2.times { run(s) { undo } }
    expect([LINK_LEAD, LINK_CUTOFF].map { |k| linked?(s, k) }).to eq([false, false])
    go(s)
    expect([LINK_LEAD, LINK_CUTOFF].map { |k| linked?(s, k) }).to eq([false, false])
    expect([value(s, LINK_CUTOFF), s.knob_named(:bright)]).to eq([800, nil])
    2.times { run(s) { redo! } }
    go(s)
    expect([LINK_LEAD, LINK_CUTOFF].map { |k| s.link_of(s.knob_named(k))&.first&.name }).to eq(%i[bright bright])
  end

  it 'makes a macro that starts at its first target and moves each across its range, in its own scale' do
    s = session
    run(s) { link :bright, 'b/lp4/cutoff' => 400.hz..8000.hz, 'b/lp4/resonance' => 0.9..0.1 }
    go(s)
    expect(value(s, LINK_CUTOFF)).to be_within(1e-6).of(800) # (it doesn't jump; the resonance moves to match)
    expect(value(s, :bright)).to be_within(1e-6).of(Math.log(2) / Math.log(20))
    { 0.5 => [Math.sqrt(400 * 8000), 0.5], 1.0 => [8000.0, 0.1], 0.0 => [400.0, 0.9] }.each do |at, (hz, res)|
      run(s) { turn :bright, at }
      go(s)
      expect(value(s, LINK_CUTOFF)).to be_within(1e-6).of(hz)
      expect(value(s, LINK_RESONANCE)).to be_within(1e-6).of(res)
    end
    run(s) { turn :bright, 1.0, over: 1 }
    go(s, 60) # (half the bar: half way in octaves, sample by sample)
    expect(value(s, LINK_CUTOFF)).to be_within(20).of(Math.sqrt(400 * 8000))
    run(s) { undo 5, on: :now }
    go(s)
    expect(s.knob_named(:bright)).to be_nil
    expect(value(s, LINK_CUTOFF)).to eq(800)
  end

  it 'plays a follower of a resting knob as a number, the same sound as the number itself' do
    sound = ->(s) { SpecBuffers.join(Array.new(40) { s.process_buffer[0].dup }) }
    linked, turned = [true, false].map { |l|
      MB::Sound.rewind
      s = session
      run(s) { l ? (link LINK_LEAD, LINK_CUTOFF; turn LINK_LEAD, 1500) : (turn LINK_LEAD, 1500; turn LINK_CUTOFF, 1500) }
      go(s, 20)
      sound.(s)
    }
    expect((linked - turned).abs.max).to be < 1e-6
  end

  it 'refuses a loop, a range outside the knob\'s, a taken name, and what is no parameter' do
    s = session
    run(s) { link LINK_LEAD, LINK_CUTOFF }
    go(s)
    { -> { run(s) { link LINK_CUTOFF, LINK_LEAD } } => /follows it already/, -> { run(s) { link LINK_LEAD, LINK_LEAD } } => /the same knob/,
      -> { run(s) { link :x, 'b/lp4/cutoff' => 5..90_000 } } => /goes from 20\.hz to 20000\.hz/,
      -> { run(s) { link :a, 'b/lp4/cutoff' => 400..900 } } => /:a is a track/,
      -> { run(s) { link :x, 'b/lp4/nope' => 1..2 } } => /no parameter/,
      -> { run(s) { link LINK_LEAD } } => /takes the knobs that follow/ }.each { |line, why| expect(&line).to raise_error(ArgumentError, why) }
    expect(s.knob_named(:x)).to be_nil
  end

  it 'stays over the follower\'s line typed again and COMPARE, and gives way to another number' do
    s = session
    run(s) { link LINK_LEAD, LINK_CUTOFF; turn LINK_LEAD, 2000 }
    go(s)
    run(s) { compare :b }
    go(s)
    expect(value(s, LINK_CUTOFF)).to eq(800)
    run(s) { compare :b }
    go(s)
    expect([value(s, LINK_CUTOFF), linked?(s, LINK_CUTOFF)]).to eq([2000, true])
    expect { run(s, &again(800)) }.to output(/kept your edit: lp4\/cutoff \(link /).to_stdout
    go(s, 250)
    expect([value(s, LINK_CUTOFF), linked?(s, LINK_CUTOFF)]).to eq([2000, true])
    expect { run(s, &again(500)) }.to output(/changed it to 500\.hz \(link :"a\/lp4\/cutoff", :"b\/lp4\/cutoff" puts it back\)/).to_stdout
    go(s, 250)
    expect([value(s, LINK_CUTOFF), linked?(s, LINK_CUTOFF)]).to eq([500, false])
  end

  it 'is saved while COMPARE plays the definition' do
    s = session
    run(s) { link LINK_LEAD, LINK_CUTOFF; turn LINK_LEAD, 2000 }
    go(s)
    before = text(s).lines.drop(3)
    run(s) { compare :b }
    go(s)
    expect(value(s, LINK_CUTOFF)).to eq(800)
    expect(text(s).lines.drop(3)).to eq(before)
    expect(before.join).to include('link :"a/lp4/cutoff", :"b/lp4/cutoff"')
  end

  it 'saves as link lines that load to the same text and move the same' do
    s = session
    run(s) { link :bright, 'b/lp4/cutoff' => 400.hz..8000.hz, 'b/lp4/resonance' => 0.9..0.1; link LINK_LEAD, :'b/lp4/drive' }
    go(s)
    t = text(s)
    expect(t).to include('link :bright, "b/lp4/cutoff" => 400.hz..8000.hz, "b/lp4/resonance" => 0.9..0.1', 'link :"a/lp4/cutoff", :"b/lp4/drive"')
    expect(t).not_to include('WARNING')
    o = empty
    MB::Sound::GraphIO.load(t, session: o)
    expect(text(o).lines.drop(3).sort).to eq(t.lines.drop(3).sort)
    run(o) { bg :b; turn :bright, 1.0 }
    go(o)
    expect(value(o, LINK_CUTOFF)).to eq(8000)
  end

  # (the review of knobs-m6-sharing-1)
  it 'saves ends exactly, lengths as lengths, and links of a library sound\'s inner numbers at their definitions' do
    s = empty
    run(s) {
      %i[i1 i2].each { |t| track(t, seq(MB::Sound::C3).n8.loop, MB::Sound::L.inst.init); bg t }
      track(:z, seq(MB::Sound::C3).n8.loop) { |c| c.tone.saw.delay(3.n16, feedback: 0.3) }
      bg :z
      knob :cut, 200.hz, range: 100.hz..261.6255653.hz
    }
    go(s)
    run(s) {
      link :'i1/osc2/gain', :'i2/osc2/gain'
      link :mac, 'i1/osc2/scan' => 0.25..0.75
      link :br, 'cut' => 100.hz..261.6255653.hz
      link :echo, 'z/delay/delay' => 1.n16..1.n4
    }
    go(s)
    t = text(s)
    expect(t).to include('link :"i1/osc2/gain", :"i2/osc2/gain"', 'link :mac, "i1/wave2" => 0.25..0.75', '"cut" => 100.hz..261.6255653.hz', '"z/delay/delay" => 1.n16..1.n4')
    o = empty
    MB::Sound::GraphIO.load(t, session: o)
    go(o, 2)
    expect(text(o).lines.grep(/^link/).sort).to eq(t.lines.grep(/^link/).sort)
  end

  it 'starts a macro at the value a turn just gave' do
    s = session
    run(s) { turn LINK_CUTOFF, 2000; link :bright, 'b/lp4/cutoff' => 400.hz..8000.hz }
    go(s)
    expect(value(s, LINK_CUTOFF)).to be_within(1e-6).of(2000)
  end

  it 'stops a loop where it would begin, for turn too, and the sound goes on' do
    s = session
    run(s) { link LINK_LEAD, LINK_CUTOFF }
    go(s)
    expect { run(s) { turn LINK_LEAD, LINK_CUTOFF }; go(s) }.to output(/can't follow .*which follows it; it stays at 800\.hz/).to_stderr
    expect { run(s) { turn LINK_LEAD, knob(LINK_CUTOFF) * 0.5 }; go(s) }.to output(/can't follow .*which follows it/).to_stderr
    run(s) { turn LINK_LEAD, 900 }
    go(s)
    expect(value(s, LINK_CUTOFF)).to eq(900)
  end

  it 'turns around in a scene, and back with undo and redo!' do
    s = session
    run(s) { link LINK_CUTOFF, LINK_LEAD; scene(:x) { turn LINK_LEAD, 500; turn LINK_CUTOFF, LINK_LEAD } }
    go(s)
    run(s) { launch :x, on: :now }
    go(s)
    expect([value(s, LINK_LEAD), value(s, LINK_CUTOFF)]).to eq([500, 500])
    run(s) { undo 1, on: :now }
    go(s)
    expect([value(s, LINK_LEAD), linked?(s, LINK_LEAD)]).to eq([800, true])
    run(s) { redo! 1, on: :now }
    go(s)
    expect([value(s, LINK_CUTOFF), linked?(s, LINK_LEAD)]).to eq([500, false])
  end

  it 'keeps to a range made narrower since, and saves so' do
    s = session
    run(s) { knob :cut, 800, range: 100..10_000; link :br, 'cut' => 400..8000 }
    go(s)
    run(s) { knob :cut, range: 100..4000; turn :br, 1.0 }
    go(s)
    expect(value(s, :cut)).to eq(4000)
    t = text(s)
    expect(t).to match(/^link :br, "cut" => 400(\.0)?\.\.4000(\.0)?$/)
    o = empty
    MB::Sound::GraphIO.load(t, session: o)
    expect(linked?(o, :cut)).to eq(true)
  end

  it 'goes on across the whole range of a knob given another one' do
    s = session
    run(s) { link :br, 'b/lp4/cutoff' => 400.hz..1600.hz; knob :br, range: 0..10; turn :br, 5 }
    go(s)
    expect(value(s, LINK_CUTOFF)).to be_within(1e-6).of(800)
  end

  it 'leaves no knob behind for a number it refuses' do
    s = empty
    run(s) { track(:p, seq(MB::Sound::C3).n8.loop, MB::Sound::L.inst.init); bg :p }
    go(s)
    expect { run(s) { link :hard, 'p/sync' => 0..1 } }.to raise_error(ArgumentError, /read as its sound is built/)
    expect(s.knob_named(:hard)).to be_nil
  end

  it 'replays in a take at any buffer size' do
    s = empty
    binding = MB::Sound::Take.console_binding
    take = MB::Sound::Take.new(session: s)
    MB::Sound::Session.with_context(session: s) {
      %w[a b].each { |n| take.line("track(:#{n}, seq(C3).n1.loop) { |_| 110.hz.saw.at(0.5).lp4(800) }; bg :#{n}", binding) }
      ["link :br, 'b/lp4/cutoff' => 400.hz..1600.hz, 'a/lp4/cutoff' => 900..300", 'turn :br, 0.9', 'snap :"b/lp4", :dark', 'turn :"b/lp4/cutoff", 500', 'link :"a/lp4/cutoff", :"b/lp4/cutoff"'].each { |l|
        go(s)
        take.line(l, binding)
      }
      go(s)
    }
    want = [value(s, LINK_LEAD), value(s, LINK_CUTOFF), s.snapshots[:dark].keys]
    [800, 256].each do |size|
      got = nil
      allow_any_instance_of(MB::Sound::Session).to receive(:close).and_wrap_original { |m| got ||= [value(m.receiver, LINK_LEAD), value(m.receiver, LINK_CUTOFF), m.receiver.snapshots[:dark]&.keys] if m.receiver.knob_named(LINK_LEAD); m.call }
      take.replay.render(MB::Sound::NullOutput.new(channels: 2, sleep: false), buffer_sizes: [size], tail: 0) { |_| }
      expect(got).to eq(want), "at #{size}: #{got}"
    end
  end

  describe 'sections' do
    # Two init voices: a filter whose cutoff is the panel's.
    def pads
      s = empty
      run(s) { %i[pad keys].each { |t| track(t, seq(MB::Sound::C3).n8.loop, MB::Sound::L.inst.init); bg t } }
      go(s)
      s
    end

    it 'link each parameter both have' do
      s = pads
      expect(run(s) { link :'pad/filter', :'keys/filter' }).to match(/\A\d+ parameters of :"keys\/filter" follow :"pad\/filter"\z/)
      run(s) { turn :'pad/cutoff', 3000; turn :'pad/attack', 0.7 }
      go(s)
      expect(value(s, :'keys/cutoff')).to eq(3000)
      expect(value(s, :'keys/attack')).not_to eq(0.7)
    end

    it 'are remembered by snap alone, the panel\'s cutoff with the filter, and links left out' do
      s = pads
      run(s) { snap :'pad/filter', :dark }
      go(s)
      expect(s.snapshots[:dark]).to include('pad/cutoff': 1200.0)
      expect(s.snapshots[:dark].keys.map(&:to_s)).not_to include('pad/attack', 'keys/cutoff')
      run(s) { turn :'pad/cutoff', 4000; turn :'pad/attack', 0.7 }
      go(s)
      run(s) { recall :dark }
      go(s)
      expect([value(s, :'pad/cutoff'), value(s, :'pad/attack')]).to eq([1200, 0.7])
      run(s) { link :bright, 'pad/filter/cutoff' => 400.hz..8000.hz; turn :bright, 1.0 }
      go(s)
      run(s) { recall :dark; snap :'pad/filter', :bare }
      go(s)
      expect([value(s, :'pad/cutoff'), linked?(s, :'pad/cutoff')]).to eq([8000, true])
      expect(s.snapshots[:bare]).not_to include(:'pad/cutoff')
      expect { run(s) { snap :'pad/nope', :x } }.to raise_error(ArgumentError, /"pad" has the sections .*:"pad\/filter"/)
    end
  end
end
