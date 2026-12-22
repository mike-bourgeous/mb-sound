require 'mb/sound/dsl'

# One name turns every copy of a unison, each keeping its distance (live knobs
# M5; the maintainer's K90 a, "all move and keep their spacing", and K91 a:
# a name that turns each copy's own knob, as a rack's name does).
RSpec.describe MB::Sound::Session::Copies, :aggregate_failures do
  COPIES_RIFF = MB::Sound.seq(MB::Sound::A3, MB::Sound::C4).n8.loop.named(:riff)

  before { @sessions = [] }

  after do
    @sessions.each(&:close)
    MB::Sound.rewind
  end

  def session
    MB::Sound.rewind
    MB::Sound.seed(1)
    @out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: 800)
    MB::Sound::Session.new(output: @out, realtime: false, buffer_size: 800).tap { |s| @sessions << s }
  end

  def run(s, &block) = MB::Sound::Session.with_context(session: s) { MB::Sound.instance_eval(&block) }
  def play(s, n = 3) = n.times { s.process_buffer }

  def playing(&voice)
    s = session
    run(s) { track(:x, COPIES_RIFF) { |c| synth(c, voices: 2) { |v| voice.(v) * v.amp_env(0.01, 0.2, 0.5, 0.2) } }; bg :x, COPIES_RIFF }
    play(s)
    s
  end

  def spaced = playing { |v| v.hz.unison(3, detune: 0.2) { |p, i| p.saw.lp4(600 + i * 300, resonance: 0.2 + i * 0.1) } }
  def values(s, path) = s.container?(:x).copies(path).map { |k| k.latest_value.round(6) }

  it 'moves a cutoff by the same ratio and a resonance by the same step, one undo step each, and hears it' do
    s = spaced
    before = Numo::DFloat.cast(@out.captured[0])[-2400..].dup
    run(s) { turn :'x/unison/lp4/cutoff', 1200 }
    play(s)
    expect(values(s, 'unison/lp4/cutoff')).to eq([1200.0, 1800.0, 2400.0])
    expect((Numo::DFloat.cast(@out.captured[0])[-2400..] - before).abs.max).to be > 1e-3
    run(s) { turn :'x/unison/lp4/resonance', 0.5 }
    play(s)
    expect(values(s, 'unison/lp4/resonance')).to eq([0.5, 0.6, 0.7])
    run(s) { undo }
    play(s)
    expect(values(s, 'unison/lp4/resonance')).to eq([0.2, 0.3, 0.4])
    run(s) { undo }
    play(s)
    expect(values(s, 'unison/lp4/cutoff')).to eq([600.0, 900.0, 1200.0])
    run(s) { redo! }
    play(s)
    expect(values(s, 'unison/lp4/cutoff')).to eq([1200.0, 1800.0, 2400.0])
  end

  it 'keeps the distance of a copy turned on its own, and stops together at the end of the range' do
    s = spaced
    run(s) { turn :'x/lp4[1]/cutoff', 2000 }
    play(s)
    run(s) { turn :'x/unison/lp4/cutoff', 300 }
    play(s)
    expect(values(s, 'unison/lp4/cutoff')).to eq([300.0, 1000.0, 600.0])
    expect { run(s) { turn :'x/unison/lp4/cutoff', 20_000 } }.to output(%r{stopped at 6000\.hz, where :"x/lp4\[1\]/cutoff"}).to_stderr
    play(s)
    expect(values(s, 'unison/lp4/cutoff')).to eq([6000.0, 20000.0, 12000.0])
    run(s) { turn :'x/unison/lp4/cutoff', 300 }
    play(s)
    expect(values(s, 'unison/lp4/cutoff')).to eq([300.0, 1000.0, 600.0])
  end

  it 'turns over a length, with units, and by the shortest ending' do
    s = spaced
    run(s) { turn :'x/unison/lp4/cutoff', 1200.hz, over: 1.n8 }
    play(s, 20)
    expect(values(s, 'unison/lp4/cutoff')).to eq([1200.0, 1800.0, 2400.0])
    run(s) { turn :'x/unison/lp4/mode', :hp4 }
    play(s)
    expect(s.container?(:x).copies('unison/lp4/mode').map { |k| k.spec.choice(k.latest_value) }).to eq(%i[hp4 hp4 hp4])
    expect { run(s) { turn :'x/unison/lp4/cutoff', 3.hz.lfo } }.to raise_error(ArgumentError, /takes a number: it turns 3 copies/)
  end

  it 'wires, unwires, and reverts them together' do
    s = spaced
    knobs = s.container?(:x).copies('unison/lp4/cutoff')
    run(s) { wire :'x/unison/lp4/cutoff', 3.hz.lfo, 1.oct }
    play(s, 6)
    # (what each filter reads, the cable's part included)
    now = knobs.map { |k| k.get_sampler.sample(800)[-1] }
    expect(now[1] / now[0]).to be_within(1e-3).of(1.5)
    expect(now[0]).not_to be_within(1).of(600)
    expect(knobs.map { |k| k.cables.length }).to eq([1, 1, 1])
    run(s) { unwire :'x/unison/lp4/cutoff/lfo' }
    play(s)
    expect(knobs.map { |k| k.cables.length }).to eq([0, 0, 0])
    run(s) { undo }
    play(s)
    expect(knobs.map { |k| k.cables.length }).to eq([1, 1, 1])
    run(s) { turn :'x/unison/lp4/resonance', 0.6; revert :'x/unison/lp4/resonance' }
    play(s)
    expect(values(s, 'unison/lp4/resonance')).to eq([0.2, 0.3, 0.4])
    expect { run(s) { wire :'x/unison/lp4/cutoff', 0.3.hz.lfo.at(400.hz..1600.hz) } }.to raise_error(ArgumentError, /give an amount/)
  end

  it 'names what each copy built, nested unisons and a second one too, and saves as each copy' do
    s = playing { |v| v.hz.unison(2, detune: 0.2) { |p| p.unison(2, detune: 0.1) { |q| q.saw.lp4(700) }.lp4(3000) } + v.hz.unison(2) { |p| p.square.lp4(900) } }
    c = s.container?(:x)
    groups = c.copy_groups.select { |g| g.end_with?('/lp4') }
    expect(groups.length).to eq(3)
    expect(groups.map { |g| c.copies("#{g}/cutoff").map(&:latest_value) }).to contain_exactly([3000.0] * 2, [700.0] * 4, [900.0] * 2)
    inner = groups.find { |g| c.copies("#{g}/cutoff").length == 4 }
    run(s) { turn :"x/#{inner}/cutoff", 1400 }
    play(s)
    l = session
    text = MB::Sound::GraphIO.dump(s.arrangement, name: 'copies')
    run(l) { MB::Sound::GraphIO.load(text, session: l); bg :x }
    play(l)
    expect(values(l, "#{inner}/cutoff")).to eq([1400.0] * 4)
  end

  it 'groups a node every copy reads (one envelope for all) under no copy, and a knob they share once' do
    s = playing { |v|
      e = v.env(0.01, 0.1, 0.3, 0.2)
      v.hz.unison(3, detune: 0.2) { |p| p.saw.lp4(e * 900 + 300).named('filt') }
    }
    c = s.container?(:x)
    expect(c.copy_groups.grep(/env/)).to eq([])
    expect(c.copies('unison/filt/cutoff')).to be_nil.or(have_attributes(length: 1))
    run(s) { turn :'x/filt/cutoff', 1000 }
    play(s)
    expect(s.knob_named(:'x/filt/cutoff').latest_value).to eq(1000.0)
  end

  it 'counts from what is queued: two turns before the first one lands' do
    s = spaced
    run(s) { turn :'x/unison/lp4/cutoff', 1200, in: 1 }
    run(s) { turn :'x/unison/lp4/cutoff', 700, in: 2 }
    play(s, 300)
    expect(values(s, 'unison/lp4/cutoff')).to eq([700.0, 1050.0, 1400.0])
  end

  it 'names nothing once the unison is gone from the code, and again after undo' do
    s = spaced
    run(s) { track(:x, COPIES_RIFF) { |c| synth(c, voices: 2) { |v| (v.hz.saw.lp4(500) + v.hz.square.lp4(800)) * v.amp_env(0.01, 0.2, 0.5, 0.2) } } }
    play(s, 130)
    expect(s.container?(:x).copies('unison/lp4/cutoff')).to be_nil
    expect { run(s) { turn :'x/unison/lp4/cutoff', 900 } }.to raise_error(ArgumentError, /No knob/)
    run(s) { undo }
    play(s, 130)
    expect(values(s, 'unison/lp4/cutoff')).to eq([600.0, 900.0, 1200.0])
  end

  it 'tells a unison in the voices from one in the chain after them' do
    s = session
    run(s) {
      track(:x, COPIES_RIFF) { |c|
        x = synth(c, voices: 2) { |v| v.hz.unison(2, detune: 0.2) { |p, i| p.saw.lp4(600 + i * 300) } * v.amp_env(0.01, 0.2, 0.5, 0.2) }
        x + 110.hz.unison(2, detune: 0.2) { |p, i| p.saw.lp4(2000 + i * 1000) } * 0.1
      }
      bg :x, COPIES_RIFF
    }
    play(s)
    c = s.container?(:x)
    all = c.copy_groups.select { |g| g.end_with?('/lp4') }.map { |g| c.copies("#{g}/cutoff").map(&:latest_value) }
    expect(all).to contain_exactly([600.0, 900.0], [2000.0, 3000.0])
  end

  it 'saves copies whose numbers differ, turned or not, and prints the turned ones' do
    [nil, 1200].each do |to|
      s = spaced
      run(s) { turn :'x/unison/lp4/cutoff', to } if to
      play(s)
      want = [values(s, 'unison/lp4/cutoff'), values(s, 'unison/lp4/resonance')]
      text = MB::Sound::GraphIO.dump(s.arrangement, name: 'copies')
      l = session
      run(l) { MB::Sound::GraphIO.load(text, session: l); bg :x }
      play(l)
      expect(l.container?(:x).mismatches).to eq([])
      expect([values(l, 'unison/lp4/cutoff'), values(l, 'unison/lp4/resonance')]).to eq(want)
      expect(s.container?(:x).to_ruby).to match(%r{^turn :"x/lp4\[2\]/cutoff", #{to ? 2400 : 1200}})
    end
  end

  it "leaves a copy's own cable when the name's is unwired" do
    s = spaced
    run(s) { wire :'x/lp4[1]/cutoff', 5.hz.lfo, 0.5.oct }
    run(s) { wire :'x/unison/lp4/cutoff', 3.hz.lfo, 1.oct }
    play(s)
    knobs = s.container?(:x).copies('unison/lp4/cutoff')
    expect(knobs.map { |k| k.cables.length }).to eq([1, 2, 1])
    own = knobs[1].cables.first
    run(s) { unwire :'x/unison/lp4/cutoff/lfo' }
    play(s)
    expect(knobs.map(&:cables)).to eq([[], [own], []])
  end
end
