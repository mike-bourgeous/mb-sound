# Cables on the knobs that are no track's own number (live knobs M6): the
# set's (`knob :cut`), a rack's, a track's level, a send's amount, a macro.
RSpec.describe('cables on set and rack knobs', :aggregate_failures) do
  before { @sessions = [] }

  after do
    @sessions.each(&:close)
    MB::Sound.rewind
  end

  def run(s, &block) = MB::Sound::Session.with_context(session: s) { MB::Sound.instance_exec(&block) }
  def go(s, blocks = 6) = blocks.times { s.process_buffer }
  def cables(s, name) = s.knob_named(name).cables.map(&:name)
  def rms(s) = Array.new(60) { Math.sqrt((Numo::DFloat.cast(s.process_buffer[0])**2).mean) }.minmax

  def session
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 800)
    @sessions << s
    s
  end

  # A synth of two voices whose filters read the block's cutoff.
  def voices(track, &cutoff)
    proc { track(track, seq(MB::Sound::C3, MB::Sound::E3).n8.loop) { |c| c.synth(voices: 2, seed: 3) { |v| v.hz.saw.lp4(cutoff.(v)) * v.amp_env } } }
  end

  it 'moves a set\'s knob in each voice by its own velocity, as the cable written in the code does' do
    sound = [true, false].map { |wired|
      MB::Sound.rewind
      MB::Sound.seed(1)
      s = session
      run(s) { knob :cut, 800.0, range: 100.0..8000.0, curve: :exp }
      run(s, &voices(:c) { |v| wired ? MB::Sound.knob(:cut) : v.velocity.around(MB::Sound.knob(:cut), 1.oct) })
      run(s) { wire :cut, :velocity, 1.oct } if wired
      run(s) { bg :c }
      go(s, 10)
      SpecBuffers.join(Array.new(40) { s.process_buffer[0].dup })
    }
    expect(sound[0].abs.max).to be > 0.05
    expect((sound[0] - sound[1]).abs.max).to eq(0)
  end

  it 'reaches every track that reads the knob, one added later too, saves, loads, and comes out whole' do
    s = session
    run(s) { knob :cut, 800.0, range: 100.0..8000.0, curve: :exp }
    %i[c d].each { |t| run(s, &voices(t) { |_| MB::Sound.knob(:cut) }) }
    run(s) { bg :c; bg :d }
    go(s, 250)
    run(s) { wire :cut, :velocity, 1.oct; wire :cut, cc(74), 1.oct; wire :cut, 3.hz.lfo, 0.5.oct }
    go(s)
    lanes = -> { s.knob_named(:cut).cables.first.places.map { |l| l.synth.__id__ }.uniq.length }
    before = lanes.()
    run(s, &voices(:e) { |_| MB::Sound.knob(:cut) })
    run(s) { bg :e }
    go(s, 250)
    expect(lanes.()).to be > before
    text = MB::Sound::GraphIO.dump(s.arrangement)
    expect(text).to include("wire :cut, :velocity, 1.0.oct\nwire :cut, :cc74, 1.0.oct\nwire :cut, 3.hz.lfo, 0.5.oct\n")
    o = session
    MB::Sound::GraphIO.load(text, session: o)
    expect(cables(o, :cut)).to eq(%i[velocity cc74 lfo])
    run(s) { unwire :cut }
    go(s)
    expect(cables(s, :cut)).to eq([])
    run(s) { undo 1, on: :now }
    go(s)
    expect(cables(s, :cut)).to eq(%i[velocity cc74 lfo])
  end

  it 'moves a rack\'s knob in one use, or by its short name in every use' do
    s = session
    run(s) {
      dub = arack(:dub) { |sig| sig.lp4(knob(:cut, 900.0, range: 200.0..8000.0, curve: :exp)) * knob(:space, 0.3) }
      %i[keys pad].each { |n| track(n, seq(MB::Sound::C3).n8.loop) { |c| dub.(c.tone.saw) }; bg n }
    }
    go(s, 250)
    run(s) { wire :'dub/cut', 3.hz.lfo, 1.oct; wire :'pad/dub/cut', 5.hz.lfo, 0.2.oct }
    go(s)
    expect([cables(s, :'keys/dub/cut'), cables(s, :'pad/dub/cut')]).to eq([[:lfo], [:lfo, :'lfo[1]']])
    run(s) { unwire :'dub/cut' }
    go(s)
    expect([cables(s, :'keys/dub/cut'), cables(s, :'pad/dub/cut')]).to eq([[], []])
  end

  # (the review of knobs-m6-knobs-1)
  describe 'a rack in a synth\'s voices' do
    # Track +name+ through rack :dub inside its one voice, or (+inside+ false)
    # after it.
    # (outside a voice, after a drum kit: no notes a cable could follow)
    def dubbed(name, inside: true, level: 1)
      proc {
        dub = arack(:dub) { |sig| sig.lp4(knob(:cut, 900.0, range: 200.0..8000.0, curve: :exp)) }
        track(name, seq(MB::Sound::C3).n8.loop) { |c| (inside ? c.synth(voices: 1, seed: 3) { |v| dub.(v.hz.saw) * v.amp_env } : dub.(tr808(c))) * level }
      }
    end

    def lanes(s, name) = s.knob_named(name).cables.map { |c| [c.name, c.places.length] }

    it 'has its per-note cable after a load and after its line is typed again' do
      s = session
      run(s, &dubbed(:keys))
      run(s) { bg :keys }
      go(s)
      run(s) { wire :'dub/cut', :velocity, 1.oct }
      go(s)
      expect(lanes(s, :'dub/cut')).to match([[:velocity, be > 0]])
      text = MB::Sound::GraphIO.dump(s.arrangement)
      o = session
      run(o, &dubbed(:other)) # (the rack is defined there)
      MB::Sound::GraphIO.load(text, session: o)
      run(o) { bg :keys }
      go(o)
      name = o.knobs.keys.find { |n| n.to_s.end_with?('dub/cut') && o.knob_named(n).cables.any? }
      expect(lanes(o, name)).to match([[:velocity, be > 0]])
      run(s, &dubbed(:keys, level: 0.5))
      go(s, 250)
      expect(s.knob_named(:'dub/cut').cables.first.places.map { |l| l.synth.__id__ }.uniq.length).to be >= 1
      expect(lanes(s, :'dub/cut')).to match([[:velocity, be > 0]])
    end

    it 'is wired where a use can take it, saying which can\'t, as one undo step' do
      s = session
      run(s, &dubbed(:keys))
      run(s, &dubbed(:pad, inside: false))
      run(s) { bg :keys; bg :pad }
      go(s, 250)
      run(s) { turn :'pad/dub/cut', 2000 }
      go(s)
      expect { run(s) { wire :'dub/cut', :velocity, 1.oct } }.to output(/wire :"pad\/dub\/cut", :velocity: no notes play what reads it/).to_stderr
      go(s)
      expect([cables(s, :'keys/dub/cut'), cables(s, :'pad/dub/cut')]).to eq([[:velocity], []])
      run(s) { undo 1, on: :now }
      go(s)
      expect([cables(s, :'keys/dub/cut'), s.knob_named(:'pad/dub/cut').value]).to eq([[], 2000])
    end
  end

  it 'mutes, turns, and takes out a rack\'s cable by the short name, and keeps its amount from one use to two' do
    s = session
    use = ->(n) { proc { dub = arack(:dub) { |sig| sig.lp4(knob(:cut, 900.0, range: 200.0..8000.0, curve: :exp)) }; track(n, seq(MB::Sound::C3).n8.loop) { |c| dub.(c.tone.saw) }; bg n } }
    run(s, &use.(:keys))
    go(s)
    run(s) { wire :'dub/cut', 3.hz.lfo, 1.oct; turn :'dub/cut/lfo.amount', 2 }
    go(s)
    run(s, &use.(:pad))
    go(s, 250)
    expect(s.knob_named(:'keys/dub/cut/lfo.amount').value).to eq(2)
    run(s) { wire :'pad/dub/cut', 3.hz.lfo, 1.oct }
    go(s)
    run(s) { mute :'dub/cut/lfo'; turn :'dub/cut/lfo.amount', 0.5 }
    go(s)
    uses = %i[keys pad].map { |n| s.knob_named(:"#{n}/dub/cut") }
    expect(uses.map { |k| k.cables.map(&:muted?) }).to eq([[true], [true]])
    expect(uses.map { |k| k.cables.first.amount.value }).to eq([0.5, 0.5])
    run(s) { unwire :'dub/cut/lfo' }
    go(s)
    expect(uses.map { |k| k.cables.length }).to eq([0, 0])
  end

  # (older than the cables, found with them)
  describe 'a rack in two tracks' do
    def rack!(s) = run(s) { arack(:dub) { |sig| sig.lp4(knob(:cut, 900.0, range: 200.0..8000.0, curve: :exp)) } }

    def tracks(s, level: { keys: 1, pad: 1 })
      dub = rack!(s)
      run(s) { level.each { |n, k| track(n, seq(MB::Sound::C3).n8.loop) { |c| dub.(c.tone.saw) * k } } }
    end

    it 'keeps its knobs and cables when one track\'s line is typed again' do
      s = session
      tracks(s)
      run(s) { bg :keys; bg :pad }
      go(s, 250)
      run(s) { turn :'keys/dub/cut', 2000; wire :'keys/dub/cut', 3.hz.lfo, 1.oct }
      go(s)
      tracks(s, level: { keys: 0.5 })
      go(s, 250)
      expect([s.knob_named(:'keys/dub/cut').value, cables(s, :'keys/dub/cut')]).to eq([2000, [:lfo]])
    end

    it 'loads and starts both, each at its own value with its cables' do
      s = session
      tracks(s)
      run(s) { bg :keys; bg :pad }
      go(s, 250)
      run(s) { turn :'keys/dub/cut', 2000; turn :'pad/dub/cut', 3000; wire :'dub/cut', 3.hz.lfo, 1.oct }
      go(s)
      o = session
      rack!(o)
      MB::Sound::GraphIO.load(MB::Sound::GraphIO.dump(s.arrangement), session: o)
      run(o) { bg :keys }
      go(o)
      run(o) { bg :pad }
      go(o, 250)
      expect(%i[keys pad].map { |n| [o.knob_named(:"#{n}/dub/cut").value.round, cables(o, :"#{n}/dub/cut")] }).to eq([[2000, [:lfo]], [3000, [:lfo]]])
      run(o) { turn :'dub/cut', 1000 }
      go(o)
      expect(%i[keys pad].map { |n| o.knob_named(:"#{n}/dub/cut").value }).to eq([1000, 1000])
    end

    it 'starts again after wired players of it are gone' do
      s = session
      dub = rack!(s)
      2.times do
        run(s) { bg :k, dub.(110.hz.saw); wire :'dub/cut', 3.hz.lfo, 1.oct; bg :p, dub.(220.hz.saw) }
        go(s)
        expect(s.knob_named(:'k/dub/cut')).not_to be_nil
        run(s) { stop :k, fade: 0; stop :p, fade: 0; forget :k; forget :p }
        go(s)
      end
    end
  end

  # (the second read of knobs-m6-knobs-1)
  describe 'a cable that waits for its bar' do
    it 'moves the voices an undo brings back after it landed' do
      s = session
      line = ->(k) { proc { track(:c, seq(MB::Sound::C3).n8.loop) { |c| c.synth(voices: 2, seed: 3) { |v| v.hz.saw.lp4(knob(:cut)) * v.amp_env } * k } } }
      run(s) { knob :cut, 800.0, range: 100.0..8000.0, curve: :exp }
      run(s, &line.(1))
      run(s) { bg :c }
      go(s, 5)
      run(s) { wire :cut, :velocity, 1.oct, on: :bar }
      [0.9, 0.8].each { |k| run(s, &line.(k)); go(s, 2) }
      go(s, 250)
      run(s) { undo }
      go(s, 250)
      playing = s.send(:held_synths, kept: false).keys
      wired = s.knob_named(:cut).cables.first.places.map(&:synth)
      expect(playing).not_to be_empty
      expect(playing.all? { |y| wired.any? { |w| w.equal?(y) } }).to be(true)
    end

    it 'says nothing at the bar when it was undone and redone before it' do
      s = session
      run(s) { knob :cut, 800.0, range: 100.0..8000.0, curve: :exp }
      run(s, &voices(:c) { |_| MB::Sound.knob(:cut) })
      run(s) { bg :c }
      go(s, 5)
      run(s) { wire :cut, 3.hz.lfo, 1.oct, on: :bar }
      go(s, 2)
      expect {
        run(s) { undo }
        go(s, 2)
        run(s) { redo! }
        go(s, 250)
      }.not_to output(/failed/).to_stderr
      expect(cables(s, :cut)).to eq([:lfo])
    end

    it 'has an amount that the rack\'s short name turns, its second use typed before the bar' do
      s = session
      dub = run(s) { arack(:dub) { |sig| sig.lp4(knob(:cut, 900.0, range: 200.0..8000.0, curve: :exp)) } }
      use = ->(n) { run(s) { track(n, seq(MB::Sound::C3).n8.loop) { |c| dub.(c.tone.saw) }; bg n } }
      use.(:keys)
      go(s, 5)
      run(s) { wire :'dub/cut', 3.hz.lfo, 1.oct, on: :bar }
      use.(:pad)
      go(s, 250)
      run(s) { turn :'dub/cut/lfo.amount', 3 }
      go(s)
      expect(s.knob_named(:'keys/dub/cut').cables.map { |c| [c.name, c.amount.value] }).to eq([[:lfo, 3]])
    end
  end

  it 'lands at a launch point, takes a source by its ends, and lets old voices go' do
    s = session
    run(s) { knob :cut, 800.0, range: 100.0..8000.0, curve: :exp }
    run(s, &voices(:c) { |_| MB::Sound.knob(:cut) })
    run(s) { bg :c }
    go(s)
    run(s) { wire :cut, 1.hz.lfo.at(400.hz..900.hz), on: :bar }
    go(s)
    expect(cables(s, :cut)).to eq([])
    go(s, 130)
    expect(cables(s, :cut)).to eq([:lfo])
    run(s) { unwire :cut, on: :bar }
    go(s)
    expect(cables(s, :cut)).to eq([:lfo])
    go(s, 130)
    expect(cables(s, :cut)).to eq([])
    run(s) { wire :cut, :velocity, 1.oct }
    go(s)
    synths = -> { s.knob_named(:cut).cables.first.places.map { |l| l.synth.__id__ }.uniq.length }
    counts = Array.new(16) { |i|
      run(s) { track(:c, seq(MB::Sound::C3).n8.loop) { |c| c.synth(voices: 2, seed: 3) { |v| v.hz.saw.lp4(knob(:cut)) * v.amp_env } * (0.5 + i * 0.01) } }
      go(s, 130)
      synths.()
    }
    expect(counts.last).to be <= counts[11] # (undo holds some)
  end

  it 'moves a level nobody had turned, a send, and a macro' do
    s = session
    run(s) { bus(:v) { |x| x }; track(:n, seq(MB::Sound::C3).n1.loop, send: { v: 0.5 }) { |_| 440.hz.sine }; bg :n }
    go(s, 5)
    whole = rms(s)[1]
    run(s) { wire :'n>v', 2.hz.lfo, 0.5 } # (dry 1, the send 0..1)
    go(s)
    expect(rms(s)).to match([be_within(0.02).of(whole * 1 / 1.5), be_within(0.02).of(whole * 2 / 1.5)])
    run(s) { unwire :'n>v/lfo'; wire :'n/level', 2.hz.lfo, 0.5 }
    go(s)
    expect(rms(s)).to match([be_within(0.02).of(whole * 0.5), be_within(0.02).of(whole * 1.5)])
    run(s) { unwire :'n/level'; link :m, 'n/level' => 0.0..2.0; wire :m, 2.hz.lfo, 0.25 }
    go(s)
    # (even along the level's taper: 0..2 is its positions 0..0.707, the gain 4 times their square)
    top = Math.sqrt(0.5)
    gain = ->(m) { 4 * (m * top)**2 }
    expect(rms(s)).to match([be_within(0.03).of(whole * gain.(top - 0.25)), be_within(0.03).of(whole * gain.(top + 0.25))])
  end

  # (the amount went with the old instrument's knobs: the cable played on, and
  # nothing could turn it)
  it 'keeps the amount of a level\'s cable when the track gets a new sound, landed or waiting for its bar' do
    [nil, :bar].each do |on|
      s = session
      run(s, &voices(:n) { |_| 800 })
      run(s) { bg :n }
      go(s)
      run(s) { wire :'n/level', 2.hz.lfo, 0.5, on: on }
      expect { run(s) { track :n, seq(MB::Sound::C3).n8.loop, MB::Sound::L.inst.init } }.not_to output(/lfo.amount/).to_stdout
      go(s, 150)
      expect(cables(s, :'n/level')).to eq([:lfo])
      run(s) { turn :'n/level/lfo.amount', 0.1 }
      go(s)
      expect(s.knob_named(:'n/level').cable('lfo').amount_value).to be_within(1e-6).of(0.1)
    end
  end

  it 'leaves the words for streams as they were' do
    s = session
    run(s, &voices(:c) { |_| 800 })
    expect { run(s) { wire :c, :velocity } }.to raise_error(ArgumentError, /takes a stream/)
    expect { run(s) { wire :nothing, :velocity, 1.oct } }.to raise_error(ArgumentError, /takes a stream|no parameter/)
    expect { run(s) { unwire :nothing } }.to raise_error(ArgumentError, /No stream is wired/)
  end
end
