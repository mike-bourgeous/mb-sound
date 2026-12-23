# The set's table of rows (Session::Rows, live knobs M6): a track's `to:` and
# `send:` land with its new sound, glide, and undo with it; a bus feeds
# another; rows leave the table when they are silent.
RSpec.describe(MB::Sound::Session::Rows, :aggregate_failures) do
  before { @sessions = [] }

  after do
    @sessions.each(&:close)
    MB::Sound.live = false
    MB::Sound.rewind
  end

  def run(s, &block) = MB::Sound::Session.with_context(session: s) { MB::Sound.instance_exec(&block) }

  # A 110 Hz sine track :a at 120 bpm (a bar is 96000 frames), buses :one
  # (inverted) and :two (half), playing from 0.
  def session(size: 800, **track)
    MB::Sound.rewind
    MB::Sound.seed(1)
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: size)
    @sessions << s
    run(s) {
      bus(:one) { |x| x * -1 }
      bus(:two) { |x| x * 0.5 }
      track(:a, seq(MB::Sound::C3).n1.loop, **track) { |_c| 110.hz.sine.at(0.5) }
      bg :a
    }
    s
  end

  # The left side of the next +frames+ frames.
  def left(s, frames)
    out = []
    while out.sum(&:length) < frames
      out << s.process_buffer[0].dup
    end
    Numo::DFloat.cast(out.reduce { |a, b| a.concatenate(b) })
  end

  # The largest step between neighboring samples (a 110 Hz sine at 0.5: 0.0072).
  def step(x) = (x[1..] - x[0...-1]).abs.max

  def rms(x) = Math.sqrt((x**2).mean)

  # The rms of the track straight to the master (a new track is at -10 dB).
  DRY = 0.5 * 10**(-0.5) / Math.sqrt(2)

  def again(**o) = proc { track(:a, seq(MB::Sound::C3).n1.loop, **o) { |_c| 110.hz.sine.at(0.5) } }

  it 'lands to: and send: given with a playing track at its launch point, with a glide' do
    s = session
    left(s, 8000)
    run(s, &again(to: :one, send: { two: 0.5 }))
    before = left(s, 80_000)
    expect(rms(before)).to be_within(1e-3).of(DRY) # (still straight to the master)
    after = left(s, 40_000)
    expect(step(before.concatenate(after))).to be < 0.02 # (a hard change of sign would step by up to 1)
    expect(rms(after[-9600..])).to be_within(1e-3).of(DRY * 0.75) # (-1 + 0.5 * 0.5)
    expect(s.routes[:a]).to eq(to: :one, send: { two: 0.5 })
  end

  it 'lands on the same frame at any buffer size' do
    a, b = [800, 128].map { |size|
      s = session(size: size)
      left(s, 6400)
      run(s, &again(to: :one))
      left(s, 112_000)[0...112_000]
    }
    expect((a - b).abs.max).to eq(0)
  end

  it 'brings the routing back with the sound in one undo, and again with redo' do
    s = session(send: { two: 0.25 })
    left(s, 8000)
    run(s, &again(to: :one, send: { one: 1.0 }))
    left(s, 110_000)
    expect(s.routes[:a]).to eq(to: :one, send: { one: 1.0 })
    run(s) { undo }
    x = left(s, 120_000)
    expect(s.routes[:a]).to eq(to: :master, send: { two: 0.25 })
    expect(step(x)).to be < 0.02
    run(s) { redo! }
    left(s, 120_000)
    expect(s.routes[:a]).to eq(to: :one, send: { one: 1.0 })
  end

  it 'undoes it before it lands, and leaves no rows behind once a change has landed' do
    s = session
    left(s, 8000)
    run(s, &again(to: :one, send: { two: 1.0 }))
    expect(s.route_definitions[:a]).to eq(to: :one, send: { two: 1.0 }) # (what a save says: what the line asked for)
    run(s) { undo }
    left(s, 120_000)
    expect(s.routes[:a] || { to: :master, send: {} }).to eq(to: :master, send: {})

    knobs = s.instance_variable_get(:@send_knobs)
    run(s, &again(to: :one))
    left(s, 110_000)
    run(s, &again(to: :two))
    left(s, 110_000)
    r = s.instance_variable_get(:@routes)[:a]
    expect(r.outs.map(&:to)).to eq([:two])
    expect(r.whole_out).not_to be_nil
    expect(knobs).to be_empty
  end

  it 'feeds a bus into another, glides it, undoes it, and refuses a loop' do
    s = session(to: :one)
    left(s, 8000)
    alone = rms(left(s, 9600))
    run(s) { feed :one, :two, 1.0 }
    x = left(s, 19_200)
    expect(rms(x[-9600..])).to be_within(1e-3).of(alone * 1.5) # (it did nothing: every bus went to its to: alone)
    expect(step(x)).to be < 0.03
    expect(s.bus_sends).to eq(one: { two: 1.0 })
    expect(s.bus_info[:one]).to match(/\(to master, two at 0\.0 dB\)/)
    expect { run(s) { feed :two, :one, 0.5 } }.to raise_error(ArgumentError, /would make a loop/)
    expect { run(s) { feed :one, :two, 0.5, pre: true } }.to raise_error(ArgumentError, /is a bus: it has no fader/)
    run(s) { undo } # (at the next bar)
    expect(rms(left(s, 110_000)[-9600..])).to be_within(1e-3).of(alone)
  end

  describe 'a send by its name' do
    it 'turns, undoes, and ramps as a knob, its fader at the middle for 0 dB' do
      s = session(send: { two: 0.5 })
      left(s, 8000)
      k = s.knob_named(:'a>two')
      expect(k.value).to eq(0.5)
      expect(k.spec.position(1.0)).to eq(0.5)
      expect(k.spec.position(-24.db.to_f)).to be_within(1e-3).of(0.25)
      run(s) { turn :'a>two', 1.0 }
      expect(rms(left(s, 19_200)[-9600..])).to be_within(1e-3).of(DRY * 1.5)
      expect(s.routes[:a]).to eq(to: :master, send: { two: 1.0 })
      run(s) { undo }
      left(s, 110_000)
      expect(s.routes[:a]).to eq(to: :master, send: { two: 0.5 })
      # (linear in gain, as before it was a knob on a taper: halfway at half time)
      run(s) { feed :a, :two, 0, over: 1 }
      left(s, 48_000)
      expect(k.value).to be_within(0.01).of(0.25)
    end

    it 'is muted with its level kept, on again, and taken out, each one undo' do
      s = session(send: { two: 1.0 })
      left(s, 8000)
      line = run(s) { mute :'a>two' }
      expect(line.to_s).to match(/mute :"a>two": off, its 0\.0 dB kept/)
      x = left(s, 19_200)
      expect(step(x)).to be < 0.02
      expect(rms(x[-9600..])).to be_within(1e-3).of(DRY)
      expect(s.routes[:a]).to eq(to: :master, send: { two: 1.0 })
      run(s) { turn :'a>two', 0.5 }
      left(s, 9600)
      run(s) { unmute :'a>two' }
      expect(rms(left(s, 19_200)[-9600..])).to be_within(1e-3).of(DRY * 1.25)
      run(s) { unwire :'a>two' }
      expect(rms(left(s, 19_200)[-9600..])).to be_within(1e-3).of(DRY)
      expect(s.routes[:a]).to eq(to: :master, send: {})
      expect(s.knob_named(:'a>two')).to be_nil
      run(s) { undo }
      expect(rms(left(s, 110_000)[-9600..])).to be_within(1e-3).of(DRY * 1.25)
    end

    it 'saves and loads feeds between buses, muted sends, and a send with a range of its own, to the same text and sound' do
      s = session(send: { one: 0.5, two: 1.0 })
      left(s, 8000)
      run(s) { feed :one, :two, -6.db; mute :'a>two'; knob :'a>one', range: 0.0..2.0 }
      left(s, 19_200)
      text = MB::Sound::GraphIO.dump(s.arrangement)
      expect(text).to match(/^graph 41,/)
      expect(text).to include("feed :one, :two, -6.db\nmute :\"a>two\"\n")
      expect(text).to match(/^knob :"a>one", .*0\.0\.\.2\.0/)
      expect(text).not_to match(/^knob :"a>two"/)
      o = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 800)
      @sessions << o
      MB::Sound::GraphIO.load(text, session: o)
      expect(MB::Sound::GraphIO.dump(o.arrangement).lines.drop(3)).to eq(text.lines.drop(3))
      run(o) { bg :a }
      left(o, 110_000)
      expect(rms(left(o, 9600))).to be_within(1e-3).of(rms(left(s, 19_200)[-9600..]))
    end
  end

  it 'saves sends beside live cables, a controller and one on a send too, and loads them to the same text' do
    s = session(send: { one: 0.5, two: 1.0 })
    run(s) {
      track(:b, seq(MB::Sound::C4).n1.loop, send: { two: 0.25 }) { |c| c.synth(voices: 2, seed: 3) { |v| v.hz.saw.lp4(500) * v.amp_env } }
      bg :b
    }
    left(s, 110_000)
    run(s) {
      wire :'b/lp4/cutoff', :modwheel, 1.oct
      wire :'b/lp4/cutoff', cc(74), 2.oct
      mute :'b/lp4/cutoff/modwheel'
      wire :'a>two', 3.hz.lfo, 0.2
      mute :'a>one'
      feed :one, :two, 0.5
    }
    left(s, 9600)
    text = MB::Sound::GraphIO.dump(s.arrangement)
    expect(text).to include('wire :"b/lp4/cutoff", :modwheel, 1.0.oct', 'wire :"b/lp4/cutoff", :cc74, 2.0.oct', 'mute :"b/lp4/cutoff/modwheel"',
                            'mute :"a>one"', 'feed :one, :two, 0.5')
    expect(text).to match(/^wire :"a>two", 3\.0?\.?hz\.lfo|^wire :"a>two", 3.*lfo/)
    o = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 800)
    @sessions << o
    MB::Sound::GraphIO.load(text, session: o)
    expect(MB::Sound::GraphIO.dump(o.arrangement).lines.drop(3)).to eq(text.lines.drop(3))
  end

  # What the review of knobs-m6-cables-1 found.
  describe 'while a line waits, and after it' do
    # The track lines a save has.
    def saved(s) = MB::Sound::GraphIO.dump(s.arrangement).lines.grep(/^(track|mute|feed)/).map { |l| l[/send: \{[^}]*\}|to: :\w+|^(mute|feed).*/] }

    it 'saves what will play: a line that landed counts no more, a waiting mute or unwire does' do
      s = session(send: { one: 0.5 })
      left(s, 8000)
      run(s, &again(send: { one: 0.25 }))
      expect(saved(s)).to eq(['send: { one: 0.25 }'])
      left(s, 110_000)
      run(s) { feed :a, :one, 0.75; feed :a, :two, 1.0 }
      expect(saved(s)).to eq(['send: { one: 0.75, two: 1.0 }'])
      left(s, 800)
      run(s) { mute :'a>two', at: :bar }
      expect(saved(s)).to eq(['send: { one: 0.75, two: 1.0 }', 'mute :"a>two"'])
      left(s, 110_000)
      run(s) { at_bar(8) { unwire :'a>two' } }
      left(s, 800_000)
      expect(saved(s)).to eq(['send: { one: 0.75 }'])
      run(s, &again(to: :one, send: { two: 0.25 })) # (waiting when the set is cleared)
      run(s) { clear_set; bus(:one) { |x| x }; track(:a, seq(MB::Sound::C3).n1.loop) { |_c| 110.hz.sine } }
      expect(saved(s)).to eq([nil])
    end

    it 'keeps a soloed track heard through the buses its line or a feed gives it' do
      s = session
      left(s, 8000)
      run(s) { solo :a }
      run(s, &again(to: :one))
      expect(rms(left(s, 110_000)[-9600..])).to be_within(1e-3).of(DRY)
      run(s) { feed :a, :two, 1.0 }
      expect(rms(left(s, 19_200)[-9600..])).to be_within(1e-3).of(DRY * 0.5) # (inverted, plus half)
    end

    it 'takes a send out whatever turns its knob meanwhile, and gives its undone turns the same knob' do
      s = session(send: { two: 0.5 })
      left(s, 8000)
      run(s) { snap :x; unwire :'a>two' }
      run(s) { s.knobs[:'a>two']&.set(0.7, frame: s.frame) } # (a controller, on its way out)
      expect(rms(left(s, 19_200)[-9600..])).to be_within(1e-3).of(DRY)
      expect(s.routes[:a]).to eq(to: :master, send: {})
      run(s) { undo }
      left(s, 110_000)
      run(s) { turn :'a>two', 1.0 }
      left(s, 9600)
      run(s) { unwire :'a>two' }
      left(s, 9600)
      2.times { run(s) { undo }; left(s, 110_000) }
      expect(s.routes[:a][:send]).to eq(two: 0.5)
    end

    it 'goes on following a knob after a recall' do
      s = session
      run(s) { knob :space, 0.2, range: 0..1; feed :a, :two, :space }
      left(s, 8000)
      run(s) { snap :x; recall :x }
      left(s, 9600)
      run(s) { turn :space, 1.0 }
      expect(rms(left(s, 19_200)[-9600..])).to be_within(1e-3).of(DRY * 1.5)
    end

    it 'leaves a send fed after the line as fed, and undo takes both back' do
      s = session(send: { one: 0.25 })
      left(s, 8000)
      run(s, &again(send: { one: 0.25, two: 1.0 }))
      left(s, 800)
      run(s) { feed :a, :two, 0.5 }
      left(s, 110_000)
      expect(s.routes[:a][:send]).to eq(one: 0.25, two: 0.5)
      2.times { run(s) { undo }; left(s, 110_000) }
      expect(s.routes[:a][:send]).to eq(one: 0.25)
      2.times { run(s) { redo! }; left(s, 110_000) }
      expect(s.routes[:a][:send]).to eq(one: 0.25, two: 0.5)
    end

    it 'saves what an undo or redo! that waits for its bar brings' do
      s = session(send: { two: 0.25 })
      left(s, 8000)
      run(s, &again(to: :one, send: { two: 1.0 }))
      left(s, 110_000)
      run(s) { undo }
      left(s, 800)
      expect(saved(s)).to eq(['send: { two: 0.25 }'])
      run(s) { feed :a, :one, 0.75 } # (and what is fed meanwhile stays)
      left(s, 110_000)
      expect(s.routes[:a]).to eq(to: :master, send: { two: 0.25, one: 0.75 })
    end

    it 'gives the line its say back when a turn typed after it is undone, and keeps an unwire' do
      s = session(send: { two: 0.25 })
      left(s, 8000)
      run(s, &again(send: { one: 1.0 }))
      left(s, 800)
      run(s) { turn :'a>two', 0.75 }
      left(s, 800)
      expect(saved(s)).to eq(['send: { one: 1.0, two: 0.75 }'])
      run(s) { undo }
      left(s, 110_000)
      expect(s.routes[:a][:send]).to eq(one: 1.0)
      run(s, &again(send: { one: 1.0 }))
      left(s, 800)
      run(s) { unwire :'a>one' }
      left(s, 110_000)
      expect(s.routes[:a][:send]).to eq({})
    end

    it 'loads a set with a muted send over a track playing without that send' do
      s = session(send: { two: 1.0 })
      run(s) { mute :'a>two'; scene :late, a: :on }
      text = MB::Sound::GraphIO.dump(s.arrangement)
      o = session
      left(o, 8000)
      MB::Sound::GraphIO.load(text, session: o)
      expect(MB::Sound::GraphIO.dump(o.arrangement)).to include('scene :late, a: :on')
      expect(saved(o)).to eq(['send: { two: 1.0 }', 'mute :"a>two"'])
      expect(rms(left(o, 110_000)[-9600..])).to be_within(1e-3).of(DRY)
      expect(o.send_names(muted: true)).to eq([:'a>two'])
    end

    it 'lets a bus feed go the other way once undone' do
      s = session
      left(s, 8000)
      run(s) { feed :one, :two, 0.5 }
      left(s, 9600)
      run(s) { undo }
      left(s, 110_000)
      expect(s.bus_sends).to eq({})
      run(s) { feed :two, :one, 0.5 }
      left(s, 9600)
      expect(s.bus_sends).to eq(two: { one: 0.5 })
    end
  end

  it 'moves a bus to another destination with a glide, with its new chain' do
    s = session(to: :one)
    left(s, 8000)
    run(s) { bus(:one, to: :two, on: :bar) { |x| x * -1 } }
    x = left(s, 120_000)
    expect(step(x)).to be < 0.02
    expect(rms(x[-9600..])).to be_within(1e-3).of(DRY * 0.5)
    expect(s.bus_info[:one]).to include('to two')
  end
end
