# Graph-io phase 3: set documents (kind: :set), the Set layer saved and
# loaded so a set can be reopened.
require_relative '../../../support/graph_sweep'
require_relative '../../../support/midi_writer'

# Sets for the spec below, written in MB::Sound so note names resolve as in
# the console.
module MB::Sound
  module GraphIOSetSpec
    def self.const_missing(name)
      MB::Sound.const_get(name)
    end

    # A set with knobs, a master chain, patch and graph tracks, named and
    # captured clips, scenes with knob values, a mute group, a section, and
    # a flow with labels, gotos, picks, and repeats.  With +drums+, an 808
    # track (its voices draw random seeds).
    def self.build(drums: true)
      MB::Sound.instance_exec do
        bpm 132
        knob :cut, 900, range: 100..8000, curve: :exp, unit: 'Hz'
        master { |mix| mix.softclip(0.5, 0.97) }
        bass_a = acid(A1, R, !A1, ~C2, R, G1, E1, R).loop.named(:bass_a)
        bass_b = bass_a.transpose(5).named(:bass_b)
        lead = events([0r, 1/8r, 69, 0.8], [3/8r, 1/8r, 72, 0.6], length: 1r/2, loop: true).named(:lead_1)
        track(:bass) { |clip|
          v = clip.synth(voices: 1) { |n| n.hz.saw.lp4(knob(:cut), resonance: 0.3) * n.amp_env(0.003, 0.2, 0.4, 0.1) }
          v * 0.5
        }
        track(:lead, lead: 0.5.attack) { |c| c.synth(voices: 2) { |v| v.hz.saw.at(-12.db) * v.amp_env(0.05, 0.1, 0.6, 0.3) }.delay(3.n16, feedback: 0.3, wet: 0.3) }
        track :drone, 55.hz.triangle.at(-24.db)
        drop = { bass: bass_b, lead: lead, drone: :on, cut: [2600, { over: 2 }] }
        if drums
          beat = grid(16, kick: 'x...x...x...x...', hat: '..x...x...x...x.').loop.named(:beat)
          track(:drums, q: 4) { |kit| tr808(kit, accent: 6.db) * 0.8 }
          drop[:drums] = beat
          scene :fill, drums: beat, others: :keep
          mutes :rhythm, :drums, :bass
        end
        scene :intro, bass: bass_a, drone: :on, cut: 600
        scene :drop, **drop
        section :outro, 2, scene: :intro, fade: 1
        flow(play: false) do
          intro 2
          label :top
          drop 2
          pick do |p|
            p.option(2) { intro }
            p.option(1) { }
          end
          repeat 2 do
            drop times: 1
          end
          goto :top, times: 1
          outro
        end
      end
    end
  end
end

RSpec.describe('set documents', :aggregate_failures) do
  let(:io) { MB::Sound::GraphIO }
  let(:sessions) { [] }

  after { sessions.each(&:close) }
  after { MB::Sound::Library.reload! } # (examples stub the preset directories)

  def session
    MB::Sound::Session.new(
      master_gain: 1, output: MB::Sound::NullOutput.new(channels: 2, sleep: false), transport: MB::Sound::Sequence::Transport.new(bpm: 120),
      channels: 2, buffer_size: 800, realtime: false, raise_errors: true
    ).tap { |s| sessions << s }
  end

  def within(s, &block)
    MB::Sound::Session.with_context(session: s, &block)
  end

  # The set's flow from the start (seeded chance), +buffers+ x 800 frames.
  def play(s, form, buffers)
    within(s) { MB::Sound.play_form(form, on: :now, seed: 5) }
    Array.new(buffers) { s.process_buffer.map(&:dup) }.transpose.map { |c| SpecBuffers.join(c) }
  end

  def stable(text)
    text.sub(/saved: "[^"]*"/, '')
  end

  # (a set with such a knob saved, and then didn't load)
  it 'loads a knob whose range is two notes' do
    s = session
    doc = MB::Sound::GraphIO.load("graph 37, kind: :set\nknob :cut, (C2..C4).at(200.hz)\n", session: s)
    expect(doc).not_to be_nil
    expect(s.knob_named(:cut).spec.range.begin).to be_within(1e-9).of(MB::Sound::C2.frequency)
  end

  # Every kind of knob a header line can print, as defined and turned to a
  # number that isn't round: saved, loaded, and saved again.
  describe 'a knob of any kind' do
    n = MB::Sound
    knobs = {
      'notes' => [(n::C2..n::C4).at(200.hz), (n::Bb2..n::Gb4).at(200.hz), (n::Cs2..n::Fs4).at(n::A3), (n::C2..2000.hz).at(200.hz), [200.hz, { range: n::C2..n::C4 }]],
      'Hz' => [(100.hz..8000.hz).at(1234.56789.hz), (0.1.hz..20.hz).at(Math::PI.hz)],
      'dB' => [(-60.db..0.db).at(-12.db), (-60.db..6.db).at(-7.3.db), (-24.db..24.db).at(0.db), -12.db],
      'tempo lengths' => [(1.n16..1.n4).at(1.n8), (1.n32..2.bars).at(3.n8), (1.n16..1.n4).at(1.n8.triplet), 1.n4],
      'seconds' => [(1.ms..500.ms).at(20.ms)],
      'intervals' => [(-1.oct..1.oct).at(0.5.oct), (0.oct..4.oct).at(1.7.oct), (-12.semitones..12.semitones).at(7.semitones)],
      'plain numbers' => [0.2, 1.0 / 3, (0.0..1.0).at(0.1 + 0.2), [1e-7, { range: 0.0..1e-6 }], [123456789.123, { range: 0.0..1e9 }], [-0.5, { range: -1.0..1.0 }],
                          [500.5, { range: 100..900 }], [100, { range: 100..900 }], [900, { range: 100..900 }]],
      'whole steps' => [(0..1).at(0), (0..1).at(1), (1..8).at(3), [4, { range: 1..8 }]],
      'options' => [[500, { range: 100..900, curve: :exp }], [0.3, { unit: 'x' }], [0.3, { step: 0.05 }], [0.3, { smooth: 0 }], [0.3, { smooth: 0.25 }],
                    [0.3, { cc: 74 }], [0.3, { cc: 20, bits: 7 }], [0.3, { cc: [1, 33], takeover: :jump }], [0.3, { cc: { nrpn: 151 } }], [0.3, { cc: { rpn: 0 } }]],
      'note arithmetic' => [(n::C2..n::C4.up(1.oct)).at(200.hz), (n::Note.new(36)..n::Note.new(60)).at(200.hz), (n::C4..n::Note.new(125)).at(300.hz), [20.hz, { range: n::Note.new('C-1')..n::C4 }],
                            [200.hz, { range: n::Note.new('C2+20')..n::C4 }], (n::C2.transpose(0.5)..n::C4).at(n::C3), (n::C2..n::C4).at(n::C3.transpose(0.37)), [n::C3.up(1.oct), { range: n::C2..n::C6 }]],
      'phases' => [(0.cycles..1.cycles).at(0.25.cycles), (0.radians..3.radians).at(1.radians), (-180.degrees..180.degrees).at(90.degrees)]
    }

    facts = ->(k) {
      sp = k.spec
      { range: [sp.range.begin, sp.range.end].map { |x| MB::Sound::Param.magnitude(x).to_f }, curve: sp.curve, unit: sp.unit, type: sp.param.type, step: sp.step, steps: k.steps?,
        smooth: sp.smooth, takeover: sp.takeover, cc: k.cc, bits: k.bits }
    }

    define_method(:dump) { |s| within(s) { MB::Sound::GraphIO.dump(s.arrangement, name: 'knobs') } }

    same = ->(example, value, options, turned) {
      example.instance_exec do
        a, b = session, session
        k = a.knob(:k, value, **(options || {}))
        k.set(k.spec.value(turned), frame: a.frame, smooth: 0) if turned
        a.process_buffer
        text = dump(a)
        line = text[/^knob :k.*/]
        MB::Sound::GraphIO.load(text, session: b)
        b.process_buffer
        loaded = b.knob_named(:k)
        expect(facts.(loaded)).to eq(facts.(k)), line
        expect(loaded.latest_value).to be_within(1e-9 * [k.latest_value.abs, 1e-3].max).of(k.latest_value), line
        expect(loaded.spec.value(0.3)).to be_within(1e-9 * [k.spec.value(0.3).abs, 1e-3].max).of(k.spec.value(0.3)), line
        expect(dump(b)[/^knob :k.*/]).to eq(line)
        [a, b].each(&:close)
      end
    }

    knobs.each do |kind, list|
      it "saves and loads the same: #{kind}" do
        list.product([nil, 0.37]).each { |(value, options), turned| same.(self, value, options, turned) }
      end
    end

    # (the knob goes up to an end its range leaves out, and saved itself out of
    # its range there)
    it 'saves and loads a knob on the end its range leaves out, as the range it has' do
      [(0.degrees...360.degrees).at(0.degrees), (0.0...1.0).at(0.5), (0...8).at(3), (-60.db...0.db).at(-12.db), (-60.db...-7.3.db).at(-12.db), (n::C2...n::C4).at(n::C3), (n::C2...n::C4.up(1.oct)).at(n::C3),
       (1.n16...1.n4).at(1.n8), (1.ms...500.ms).at(20.ms), (-1.oct...1.oct).at(0.oct)].each do |value|
        same.(self, value, nil, 0.999)
        a, b = session, session
        k = a.knob(:k, value)
        k.set(k.range.end, frame: a.frame, smooth: 0)
        a.process_buffer
        line = dump(a)[/^knob :k.*/]
        MB::Sound::GraphIO.load(dump(a), session: b)
        b.process_buffer
        expect(b.knob_named(:k).latest_value).to eq(k.latest_value), line
        expect(b.knob_named(:k).range).to eq(k.range), line
        [a, b].each(&:close)
      end
    end

    # A range of two random ends of each kind, at a random number in it.  (dB
    # ends of 9 places at most: a number typed in dB is rounded to 9, and at an
    # end with more of them it is outside its range; Param.retype.)
    it 'saves and loads the same with random ends' do
      r = Random.new(20261223)
      note = -> { n::Note.new(r.rand(12..120) + [0, 0, r.rand.round(3)].sample(random: r)) }
      ends = {
        notes: note, named: -> { n.const_get("#{%w[C Cs D Eb E F Fs G Ab A Bb B].sample(random: r)}#{r.rand(0..8)}") }, up: -> { n::Note.new(r.rand(36..84)).up(r.rand(-12..12).semitones) },
        hz: -> { (10**r.rand(-1.0..4.0)).hz }, db: -> { r.rand(-90.0..12.0).round(9).db }, lengths: -> { n::Sequence::Duration.new(Rational(r.rand(1..64), [3, 4, 16, 32, 48].sample(random: r))) },
        seconds: -> { (10**r.rand(-3.0..1.0)).seconds }, intervals: -> { r.rand(-24.0..24.0).semitones }, numbers: -> { r.rand(-1e3..1e3) }, steps: -> { r.rand(-20..200) },
        cycles: -> { r.rand(-2.0..2.0).cycles }, radians: -> { r.rand(-7.0..7.0).radians }, degrees: -> { r.rand(-360.0..360.0).degrees }
      }
      size = ->(x) { MB::Sound::Param.magnitude(x) }
      ends.each_value do |make|
        12.times do
          lo, at, hi = [make.(), make.(), make.()].sort_by(&size)
          range = Range.new(lo, hi, r.rand < 0.3)
          same.(self, range.at(size.(at) < size.(hi) ? at : lo), nil, [nil, r.rand, 1.0].sample(random: r)) if size.(hi) > size.(lo)
        end
      end
    end
  end

  # knobs fixes 2: in a track's build sums are strips, and an offset added
  # after a strip's wires printed as `+ 0` (the writer read a Mixer's
  # constant), so re-saving night_bus and tunnel_vision lost `sig4 + 1` and
  # `lfo * 1.5 + 3.5`
  # (a set with such a knob saved, and then didn't load)
  it 'loads a knob whose range is two notes' do
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 800)
    doc = MB::Sound::GraphIO.load("graph 41, kind: :set\nknob :cut, (C2..C4).at(200.hz)\n", session: s)
    expect(doc).not_to be_nil
    expect(s.knob_named(:cut).spec.range.begin).to be_within(1e-9).of(MB::Sound::C2.frequency)
  ensure
    s&.close
  end

  it 'saves an offset added or subtracted after a sum in a track' do
    s = session
    within(s) {
      MB::Sound.track(:t, MB::Sound.seq(MB::Sound::C3, MB::Sound::G3).n4.loop) { |c|
        c.synth(voices: 2) { |v|
          lfo = v.lfo(1.n16)
          v.hz.saw * (v.velocity * 4 + lfo * 1.5 + 3.5) * (v.velocity + v.number * 0.01 - 0.25) * 0.01
        }
      }
    }
    2.times { s.process_buffer }
    text = io.dump(s.arrangement, name: 'sums')
    expect(text).to include('(sig * 4 + lfo * 1.5 + 3.5) * (sig + v.number * 0.01 - 0.25) * 0.01')
    loaded = session
    io.load(text, session: loaded)
    expect(stable(io.dump(loaded.arrangement, name: 'sums'))).to eq(stable(text))
  end

  it 'saves a set as its console commands' do
    s = session
    within(s) { MB::Sound.seed(3); MB::Sound::GraphIOSetSpec.build }
    text = io.dump(s.arrangement, name: 'demo')
    expect(text).to start_with('# mb-sound set document')
    expect(text).to include(%(graph #{io::FORMAT}, name: "demo", kind: :set))
    expect(text).to include(<<~RUBY)
      knob :cut, (100..8000).at(900), curve: :exp, unit: "Hz"

      bpm 132
      key :c, :major
      master_gain 1.0
      bass_a = acid(A1, Rest, !A1, ~C2, Rest, G1, E1, Rest, key: :c).loop.named(:bass_a)
      bass_b = bass_a.transpose(5).named(:bass_b)
      lead_1 = events([0r, 1/8r, 69, 0.8], [3/8r, 1/8r, 72, 0.6], length: 1/2r, loop: true).named(:lead_1)
      beat = grid(16, kick: "x...x...x...x...", hat: "..x...x...x...x.").loop.named(:beat)
      master { |mix|
        mix.softclip(0.5, 0.97)
      }
      track(:bass) { |clip|
        v = clip.synth(voices: 1) { |n|
          n.hz.saw.lp4(cut, resonance: 0.3) * n.amp_env(0.003, 0.2, 0.4, 0.1)
        }
        v * 0.5
      }
      track(:lead, lead: 0.5.attack) { |c|
    RUBY
    expect(text).to include("track :drone, 55.hz.triangle.at(-24.db)\n")
    expect(text).to match(/track\(:drums, q: 4\) \{ \|kit\|\n  tr808\(kit, accent: 6.db, seed: drawn_seed\(\d+\)\) \* 0.8\n\}/)
    expect(text).to include(<<~RUBY)
      scene :fill, drums: beat, others: :keep
      scene :intro, bass: bass_a, drone: :on, cut: 600
      scene :drop, bass: bass_b, lead: lead_1, drone: :on, cut: [2600, { over: 2 }], drums: beat
      mutes :rhythm, :drums, :bass
      section :outro, 2, scene: :intro, fade: 1
      flow do
        intro 2
        label :top
        drop 2
        pick do |p|
          p.option(2) { intro }
          p.option(1) { }
        end
        repeat 2 do
          drop times: 1
        end
        goto :top, times: 1
        outro 2, scene: :intro, fade: 1
      end
    RUBY
  end

  # form-knobs-1: a track's knob values print as its track hash, load
  # back to the same scenes and sections, and older quoted keys still load
  it 'saves scenes and sections with track hashes and loads quoted keys too' do
    a = session
    within(a) {
      MB::Sound.knob(:"t/energy", 0, range: 0..1)
      MB::Sound.knob(:"t/fill", 0, range: 0..1)
      MB::Sound.track(:t) { |c| c.synth { |n| n.hz.saw * MB::Sound.knob(:"t/energy") * MB::Sound.knob(:"t/fill") } }
      beat = MB::Sound.seq(MB::Sound::C3).loop.named(:beat)
      MB::Sound.scene(:one, t: { clip: beat, energy: 0.2, fill: [0.5, over: :section] })
      MB::Sound.scene(:two, t: { energy: 0.7 })
      MB::Sound.scene(:three, t: :off, "t/energy": 0.1)
      MB::Sound.flow(play: false) { one 2; two 4, t: { fill: [1, over: :section] } }
    }
    text = io.dump(a.arrangement, name: 'hashes')
    expect(text).to include(<<~RUBY)
      scene :one, t: { clip: beat, energy: 0.2, fill: [0.5, { over: :section }] }
      scene :two, t: { energy: 0.7 }
      scene :three, t: { clip: :off, energy: 0.1 }
    RUBY
    expect(text).to include("  two 4, t: { fill: [1, { over: :section }] }\n")

    b = session
    io.load(text, session: b)
    plain = ->(s) { s.arrangement.scenes.transform_values { |sc| sc.values.transform_values { |v| v.respond_to?(:events) ? :clip : v } } }
    expect(plain.(b)).to eq(plain.(a))
    expect(plain.(b)[:two]).to eq({ t: :keep, "t/energy": 0.7 })
    expect(io.dump(b.arrangement, name: 'hashes').sub(/saved: "[^"]*"/, '')).to eq(text.sub(/saved: "[^"]*"/, ''))

    # Quoted keys (documents before track hashes) load to the same scene
    c = session
    old = text.sub("scene :two, t: { energy: 0.7 }", 'scene :two, t: :keep, "t/energy": 0.7')
    expect(old).not_to eq(text)
    io.load(old, session: c)
    expect(plain.(c)).to eq(plain.(a))
  end

  it 'saves and loads a post-chain master gain' do
    a = session
    within(a) { MB::Sound.master_gain(-3.db, post: true) }
    text = io.dump(a.arrangement, name: 'post')
    expect(text).to include("master_gain -3.db, post: true\n")

    b = session
    io.load(text, session: b)
    expect(b.master_gain_post?).to eq(true)
    expect(b.master_gain).to eq(-3.db.to_f)
  end

  it 'loads a set into a session that plays it like the original' do
    a = session
    within(a) { MB::Sound.seed(3); MB::Sound::GraphIOSetSpec.build(drums: false) }
    text = io.dump(a.arrangement, name: 'demo')

    b = session
    doc = io.load(text, session: b)
    expect(doc.kind).to eq(:set)
    expect(doc.session).to equal(b)
    expect(b.arrangement.tracks.keys).to eq(%i[bass lead drone])
    expect(b.arrangement.scenes.keys).to eq(%i[intro drop])
    expect(b.knobs[:cut].target).to eq(900)
    expect(b.transport.bpm).to eq(132)
    expect(b.master_gain).to eq(1.0)
    expect(doc.inspect).to include('set: tracks bass, lead, drone; scenes intro, drop; a flow')

    ref = play(a, a.arrangement.last_form, 400)
    got = play(b, doc.form, 400)
    expect(ref[0].abs.max).to be > 0.05
    expect(RecipeHelpers.max_diff(ref, got)).to eq(0)
  end

  # The M3 UX test: a set with no scenes printed "scenes " with nothing
  # after it.
  it 'leaves the scenes out of a loaded set\'s inspect when it has none' do
    a = session
    within(a) { MB::Sound.track :drone, 55.hz.triangle.at(-24.db) }
    doc = io.load(io.dump(a.arrangement, name: 'bare'), session: session)
    expect(doc.inspect).to eq('#<GraphIO::Document "bare" set: tracks drone>')
  end

  # fixes-15 (the maintainer's 2026-11-16 note: a second demo raised a
  # NoMethodError from Knob::Spec#clamp): knob lines loaded into a session
  # that has those knobs give them their new ranges and typed values, read
  # as a fresh declaration reads them (Hz, dB, and seconds)
  it 'loads typed knob values over knobs the session already has' do
    s = session
    doc = ->(cut, lvl, time) { "graph #{io::FORMAT}, name: \"k\", kind: :set\nknob :cut, #{cut}\nknob :lvl, #{lvl}\nknob :time, #{time}\n" }
    io.load(doc.('(200.hz..6000.hz).at(700.hz)', '(-24.db..0.db).at(-6.db)', '(0.01.seconds..1.seconds).at(0.25.seconds)'), session: s)
    io.load(doc.('(150.hz..8000.hz).at(2400.hz)', '(-30.db..6.db).at(-12.db)', '(10.ms..2.seconds).at(500.ms)'), session: s)
    s.process_buffer(800)
    expect(s.knobs[:cut].spec.range).to eq(150.0..8000.0)
    expect(s.knobs[:cut].value).to eq(2400.0)
    expect(s.knobs[:lvl].value).to be_within(1e-12).of(-12.db.to_f)
    expect(s.knobs[:time].value).to be_within(1e-12).of(0.5)

    # (the same document again: nothing to change)
    io.load(doc.('(150.hz..8000.hz).at(2400.hz)', '(-30.db..6.db).at(-12.db)', '(10.ms..2.seconds).at(500.ms)'), session: s)
    s.process_buffer(800)
    expect(s.knobs[:cut].value).to eq(2400.0)
  end

  # fixes-16: a knob following another holds the float32 value its buffer
  # read, which lands just past a range end without an exact float32
  # ((-0.3..0.3).at(0.30000001192092896)); the saved line failed to load.
  # Declarations print values limited to their range.  Since format 34
  # (knobs fixes 2, his note 14) the follow saves as its turn line and the
  # knob line holds the knob's default, so the loaded knob follows again.
  it 'saves a knob following another at its range ends so that it loads' do
    [[-0.3, -0.3..0.3], [0.3, -0.3..0.3], [0.1, 0.0..0.1]].each do |at, range|
      s = session
      within(s) {
        MB::Sound.knob(:src, at, range: range)
        MB::Sound.knob(:dst, 0, range: range)
        MB::Sound.turn(:dst, follow: :src)
      }
      4.times { s.process_buffer }
      text = io.dump(s.arrangement, name: 'k')
      expect(text).to include("knob :dst, (#{range}).at(0")
      expect(text).to include("\nturn :dst, :src\n")
      loaded = session
      expect { io.load(text, session: loaded) }.not_to raise_error
      loaded.process_buffer
      expect(loaded.knobs[:dst].value).to be_within(1e-6).of(at)
    end
  end

  # track-strip-2: a turn made before anything renders (a song script's
  # `level :vox, -14.db` saved by bin/save_presets.rb) saved the value the
  # knob had before it, with an "about to move" comment; it lands on the
  # knob's next frame, so it is the knob's value.  Moves landing later are
  # still moves (graph_io_spec's sweep round trips keep their comments).
  it 'saves a turn landing before anything rendered as the value, and later turns as moves' do
    s = session
    within(s) {
      MB::Sound.knob(:cut, 900, range: 100..8000)
      MB::Sound.knob(:res, 0.2, range: 0.0..1.0)
      MB::Sound.knob(:amt, 0.5, range: 0.0..1.0)
      MB::Sound.turn(:cut, 1200)
      MB::Sound.turn(:res, 0.4, over: 2)
      MB::Sound.turn(:amt, 0.7)
      MB::Sound.turn(:amt, 0.9, start_time: 4r)
      MB::Sound.track(:vox, 1.constant)
      MB::Sound.level(:vox, -14.db)
    }
    text = io.dump(s.arrangement, name: 'k')
    expect(text).to include("knob :cut, (100..8000).at(1200)\n")
    expect(text).to include("knob :res, (0.0..1.0).at(0.4)\n") # (a ramp starting now: its target)
    expect(text).to include("knob :amt, (0.0..1.0).at(0.7)\n") # (the turn at bar 3 waits in the Session's queue: a move, for takes)
    expect(text).not_to include(' was ')
    loaded = session
    io.load(text, session: loaded)
    loaded.process_buffer
    expect(loaded.level(:vox)).to eq(-14.db)
  end

  # fix-knob-reload (batch 42's soak seed 789008): scheduled blocks run a
  # lookahead early, and a set document loaded in one set its knob values
  # (and ran its commands) then, landing on the first frame of the buffer
  # running the block; its lines land at the block's time, as the same
  # lines typed in the block do
  it "lands a set document's knob values and tempo at the time of the scheduled block loading it, at any buffer size" do
    text = "graph #{io::FORMAT}, name: \"k\", kind: :set\nknob :cut, (100.hz..5000.hz).at(600.hz)\nbpm 150\n"
    outs = [367, 800].map { |size|
      s = session
      within(s) {
        MB::Sound.knob :cut, 1200.0, range: 200.0..4000.0
        MB::Sound.bg :k, MB::Sound.knob(:cut) * 0.0001, on: :now
      }
      s.schedule(1/2r) { io.load(text, session: s) }
      out = Array.new((60000.0 / size).ceil) { s.process_buffer(size)[0].dup }
      out = SpecBuffers.join(out)[0...60000]

      turn = s.journal.changes.find { |e| e.kind == :turn && e.subject == :cut }
      expect(turn&.lands&.pos).to eq(1/2r), "#{size}-frame buffers"
      expect(s.journal.changes.find { |e| e.kind == :tempo_base }&.lands&.pos).to eq(1/2r), "#{size}-frame buffers"
      expect(s.knobs[:cut].spec.range).to eq(100.0..5000.0)
      expect(s.knobs[:cut].value).to eq(600.0)
      out
    }
    # (bar 1 beat 3 at 120 BPM: frame 48000, where the 5 ms glide starts)
    expect(outs[0][47999]).to be_within(1e-6).of(0.12)
    expect(outs[0][48001]).to be < 0.12
    expect(outs[0][48300]).to be_within(1e-6).of(0.06)
    expect(RecipeHelpers.max_diff([outs[0]], [outs[1]])).to eq(0)
  end

  it 'saves a loaded set again to the same text, playing bit for bit' do
    a = session
    within(a) { MB::Sound.seed(3); MB::Sound::GraphIOSetSpec.build }
    text = io.dump(a.arrangement, name: 'demo')
    b = session
    doc = io.load(text, session: b)
    again = io.dump(b.arrangement, name: 'demo')
    expect(stable(again)).to eq(stable(text))

    c = session
    doc2 = io.load(again, session: c)
    x = play(b, doc.form, 300)
    y = play(c, doc2.form, 300)
    expect(x[0].abs.max).to be > 0.05
    expect(RecipeHelpers.max_diff(x, y)).to eq(0)
  end

  # fx-recipes-1, the maintainer's "as written": blocks written with `it` or
  # `_1` printed as `{ || .synth }` and `{ |_1| ... }`, so such sets didn't
  # load.
  it 'saves patch, master, and bus blocks written with it and _1 as written, loading them to play like the original' do
    build = -> {
      MB::Sound.instance_exec do
        clip = seq(MB::Sound::A2, MB::Sound::C3, MB::Sound::E3, nil).n8.loop.named(:riff)
        master { it.softclip(0.5, 0.97) }
        bus(:verb) { it.lp4(1200) * 0.5 }
        track(:pad, clip, send: { verb: 0.5 }) { it.synth(voices: 2) { it.hz.saw.at(-12.db) * it.amp_env(0.01, 0.1, 0.5, 0.1) } }
        track(:bass, clip) { _1.synth(voices: 1) { |v| v.hz.transpose(-12).triangle * v.amp_env } }
        bg :pad, clip
        bg :bass, clip
      end
    }
    a = session
    within(a, &build)
    text = io.dump(a.arrangement, name: 'implicit')
    expect(text).to include("master {\n  it.softclip(0.5, 0.97)\n}")
    expect(text).to include("bus(:verb) {\n  it.lp4(1200) * 0.5\n}")
    expect(text).to include("{\n  it.synth(voices: 2) {\n    it.hz.saw.at(-12.db) * it.amp_env(0.01, 0.1, 0.5, 0.1)\n  }\n}")
    expect(text).to include("{\n  _1.synth(voices: 1) { |v|\n")
    b = session
    io.load(text, session: b)
    expect(stable(io.dump(b.arrangement, name: 'implicit'))).to eq(stable(text))
    within(b) { MB::Sound.bg(:pad, b.arrangement.tracks[:pad].clip); MB::Sound.bg(:bass, b.arrangement.tracks[:bass].clip) }
    x = Array.new(60) { a.process_buffer.map(&:dup) }.transpose.map { |c| SpecBuffers.join(c) }
    y = Array.new(60) { b.process_buffer.map(&:dup) }.transpose.map { |c| SpecBuffers.join(c) }
    expect(x[0].abs.max).to be > 0.01
    expect(RecipeHelpers.max_diff(x, y)).to eq(0)
  end

  it 'names an it parameter that a block inside it refers to (that block has an it of its own)' do
    a = session
    within(a) {
      MB::Sound.instance_exec do
        track(:pad, seq(MB::Sound::A2, MB::Sound::C3).n8.loop) { c = it; it.synth(voices: 1) { it.hz.saw * c.velocity } }
      end
    }
    text = io.dump(a.arrangement, name: 'shadow')
    expect(text).to include("{ |clip|\n  clip.synth(voices: 1) {\n    it.hz.saw * clip.velocity\n  }\n}")
    b = session
    io.load(text, session: b)
    expect(stable(io.dump(b.arrangement, name: 'shadow'))).to eq(stable(text))
  end

  it 'prints Rationals as 3/4r and whole ones as 3r, which load again as Rationals (printers-1)' do
    a = session
    within(a) {
      MB::Sound.instance_exec do
        bpm 132
        track :lead, 220.hz.triangle.at(-24.db)
        scene :a, lead: :on, q: 1/2r
        scene :b, lead: :on, fade: 2r
        flow(play: false) do
          a 3/2r
          b 2r
          a 4
        end
      end
    }
    text = io.dump(a.arrangement, name: 'rationals')
    expect(text).to include('a 3/2r').and include('b 2r').and include('a 4')
    expect(text).to include('q: 1/2r').and include('fade: 2r')
    expect(text).not_to match(%r{\d+r/\d})

    b = session
    doc = io.load(text, session: b)
    again = io.dump(b.arrangement, name: 'rationals')
    expect(stable(again)).to eq(stable(text))
    expect(b.arrangement.scenes[:a].q).to eql(1/2r)
    expect(b.arrangement.scenes[:b].fade).to eql(2r)
    expect(doc.form.to_ruby).to include('b 2r')
  end

  it 'saves the base tempo and scene and section tempo changes, which load again (tempo-3: "bpm = base, tempo = live")' do
    a = session
    within(a) {
      MB::Sound.instance_exec do
        bpm 132
        track :lead, 220.hz.triangle.at(-24.db)
        scene :a, lead: :on, tempo: [150, over: 2]
        scene(:b, lead: :on) { tempo 100 }
        section :c, 4, tempo: 140
        flow(play: false) { a 2; b 2 }
      end
    }
    a.transport.tempo_change { |m, _| m.step(160, at: 3) } # (a change later in the song: performance, not setup)
    text = nil
    expect { text = io.dump(a.arrangement, name: 'tempos') }.to output(/tempo changes after the start aren't saved/).to_stderr
    expect(text).to include("bpm 132\n").and include('tempo: [150, { over: 2 }]').and include('{ tempo 100 }').and include('tempo: 140')
    expect(text).to include("# WARNING(graph-io): tempo changes after the start aren't saved (1; the base tempo is)")
    expect(text).to match(/\Agraph #{MB::Sound::GraphIO::FORMAT},|^graph #{MB::Sound::GraphIO::FORMAT},/)

    b = session
    io.load(text, session: b)
    expect(b.transport.bpm).to eq(132)
    expect(b.arrangement.scenes[:a].values[:tempo]).to eq([150, { over: 2 }])
    expect(stable(io.dump(b.arrangement, name: 'tempos'))).to eq(stable(text.sub(/^# WARNING\(graph-io\): tempo.*\n/, '')))
  end

  it 'loads the scene and section bpm: values and scene-block bpm lines of documents before format 9 as tempo changes' do
    old = %(graph 8, kind: :set\nbpm 120\ntrack :lead, 220.hz.triangle.at(-24.db)\nscene :a, lead: :on, bpm: [150, over: 2]\nscene(:b, lead: :on) { bpm 100 }\nsection :c, 4, bpm: 140\n)
    b = session
    io.load(old, session: b)
    expect(b.arrangement.scenes[:a].values).to eq({ lead: :on, tempo: [150, { over: 2 }] })
    expect(b.arrangement.sections[:c].knobs).to eq({ tempo: 140 })
    within(b) { MB::Sound.bg(:hum, 0.01.constant) } # (the timeline moves while something plays)
    b.process_buffer(800)
    expect(b.transport.position).to be > 0
    within(b) { b.arrangement.go(:b, at: :now) }
    b.process_buffer(800)
    expect(b.transport.bpm).to eq(100)
    expect(b.transport.tempo_map.base).to eq(120) # (a change where the scene landed, not the base)

    expect { io.load(old.sub('graph 8', 'graph 9'), session: session) }.to raise_error(io::LoadError, /:4: .*bpm: would set the song's base tempo/)
    expect { io.load(%(graph 9, kind: :set\nscene(:b) { bpm 100 }), session: session) }.to raise_error(io::LoadError, /:2: a scene block changes the tempo where the scene lands with tempo/)
  end

  it 'saves buses, sends (gains and knob names), and to: routes, loading them to play bit for bit like the original' do
    build = -> {
      MB::Sound.instance_exec do
        bpm 128
        knob :space, 0.4
        bus(:verb) { |sig| sig.delay(0.05, feedback: 0.3) * 0.7 }
        bus(:group, to: :verb) { |sig| sig.softclip(0.5, 0.97) }
        bus :plain, to: :master
        beat = grid(16, kick: 'x...x...x...x...', snare: '....x.......x...').loop.named(:beat)
        line = seq(MB::Sound::A2, MB::Sound::C3, MB::Sound::E3, MB::Sound::R).n8.loop.named(:line)
        track(:drums, to: :group, send: { verb: -12.db }) { |kit| tr808(kit, seed: 4) * 0.5 }
        track(:keys, send: { verb: :space, plain: 0.5 }) { |c|
          c.synth(voices: 2) { |v| v.hz.triangle * v.amp_env(0.01, 0.1, 0.5, 0.1) }.duck(:drums, only: :kick, amount: -6.db) * 0.3
        }
        scene :a, drums: beat, keys: line
        flow(play: false) { a 4 }
      end
    }
    a = session
    within(a) { MB::Sound.seed(3); build.() }
    text = io.dump(a.arrangement, name: 'routed')
    expect(text).to include("bus(:verb) { |sig|\n  sig.delay(0.05, feedback: 0.3) * 0.7\n}")
    expect(text).to include('bus(:group, to: :verb) { |sig|', 'bus :plain, to: :master')
    expect(text.index('bus(:verb)')).to be < text.index('bus(:group')
    expect(text).to include('track(:drums, to: :group, send: { verb: -12.db }) { |kit|')
    expect(text).to include('track(:keys, send: { verb: :space, plain: 0.5 }) { |c|')
    expect(text).to include('duck(:drums, only: :kick, amount: -6.db)')

    b = session
    doc = io.load(text, session: b)
    expect(b.bus_names).to eq(%i[verb group plain])
    expect(b.route_definitions).to eq({ drums: { to: :group, send: { verb: -12.db.to_f } }, keys: { to: nil, send: { verb: :space, plain: 0.5 } } })
    expect(stable(io.dump(b.arrangement, name: 'routed'))).to eq(stable(text))

    ref = play(a, a.arrangement.last_form, 120)
    got = play(b, doc.form, 120)
    expect(ref[0].abs.max).to be > 0.05
    expect(RecipeHelpers.max_diff(ref, got)).to eq(0)
  end

  # fix-batch-1102b (found by gen-knobs-1): `track :drums, L.gen.beat.techno`
  # saved as `track :drums, :tr909`, so the loaded track had no clip; only
  # scenes carried clips.  Each track's own clip (the one track, bg, swap,
  # or a scene gave it last) is saved with it.
  it "saves each track's own clip (generator, seq, kit grid, swapped), so the loaded tracks play what the original's held" do
    riff = MB::Sound.events([0r, 1/8r, 45, 0.8], [3/8r, 1/8r, 48, 0.6], length: 1r, loop: true)
    define = ->(drums, bass, kit, lead) {
      MB::Sound.instance_exec do
        bpm 128
        track :drums, drums, :tr909
        track(:bass, bass) { |clip| clip.synth(voices: 1) { |n| n.hz.saw * n.amp_env(0.003, 0.2, 0.4, 0.1) } * 0.3 }
        track(:kit, kit) { |k| tr808(k, seed: 3) * 0.5 }
        track(:lead, lead) { |clip| clip.synth(voices: 1) { |n| n.hz.triangle * n.amp_env(0.003, 0.1, 0.4, 0.1) } * 0.3 }
      end
    }
    grid = MB::Sound.grid(16, kick: 'x...x...', hat: '..x...x.').loop

    a = session
    within(a) {
      define.(MB::Sound::L.gen.beat.techno, riff, grid, nil)
      MB::Sound.bg(:lead, riff.transpose(12))
      4.times { a.process_buffer }
      MB::Sound.swap(:lead, riff.transpose(7))
      MB::Sound.turn(:"drums/energy", 0.8)
      8.times { a.process_buffer }
    }
    text = io.dump(a.arrangement, name: 'held')
    expect(text).to include(
      "drums = L.gen.beat.techno(seed: 5)\n", "bass = events([0r, 1/8r, 45, 0.8], [3/8r, 1/8r, 48, 0.6], length: 1r, loop: true)\n",
      "kit = grid(16, kick: \"x...x...\", hat: \"..x...x.\").loop\n", "lead = bass.transpose(7)\n",
      "track :drums, drums, :tr909\n", 'track(:bass, bass) { |clip|', 'track(:kit, kit) { |k|', 'track(:lead, lead) { |clip|',
      'knob :"drums/energy", (0.0..1.0).at(0.8)'
    )

    b = session
    io.load(text, session: b)
    held = ->(s) { s.arrangement.tracks.transform_values { |t| t.clip&.to_ruby } }
    expect(held.(b)).to eq(held.(a))
    expect(held.(b).values).to all(be_a(String))
    expect(MB::Sound::Library::Generators.knobs_of(b.arrangement.tracks[:drums].clip).transform_values(&:value)).to eq({ energy: 0.8 })
    expect(MB::Sound::Library::Generators.knobs_of(b.arrangement.tracks[:drums].clip)[:energy]).to equal(b.knobs[:"drums/energy"])
    expect(stable(io.dump(b.arrangement, name: 'held'))).to eq(stable(text))

    # The loaded tracks play the clips: like tracks given them directly
    r = session
    within(r) {
      define.(MB::Sound::L.gen.beat.techno, riff, grid, riff.transpose(7))
      MB::Sound.turn(:"drums/energy", 0.8)
      r.process_buffer
    }
    b.process_buffer
    out = [b, r].map { |s|
      within(s) {
        MB::Sound.seed(7)
        %i[drums bass kit lead].each { |n| MB::Sound.bg(n) }
      }
      Array.new(120) { s.process_buffer.map(&:dup) }.transpose.map { |c| SpecBuffers.join(c) }
    }
    expect(out[1][0].abs.max).to be > 0.05
    expect(RecipeHelpers.max_diff(*out)).to eq(0)
  end

  it "saves a trigger track's clip as a track(..., trigger: true), which doesn't start it (sidechain(:pump, clip) would)" do
    a = session
    within(a) {
      MB::Sound.sidechain(:pump) { |c| c.trigger }
      MB::Sound.bg(:pump, MB::Sound.seq(MB::Sound::C4, MB::Sound::R).n8.loop)
      2.times { a.process_buffer }
    }
    text = io.dump(a.arrangement, name: 'pump')
    expect(text).to include("pump = seq(C4, Rest, key: :c).n8.loop\ntrack(:pump, pump, trigger: true) { |c|\n  c.trigger\n}\n")

    b = session
    io.load(text, session: b)
    expect(b.arrangement.tracks[:pump]).to have_attributes(trigger: true)
    expect(b.arrangement.tracks[:pump].clip.to_ruby).to eq(a.arrangement.tracks[:pump].clip.to_ruby)
    expect(b.players).to be_empty
    expect(stable(io.dump(b.arrangement, name: 'pump'))).to eq(stable(text))
  end

  it 'saves wires whose streams print as Ruby, comments live ones, and loads them to play like the original (wire-1)' do
    lines = [
      'track(:lead, q: 1) { |c| c.number * c.gate * 0.001 }',
      'track(:keys, q: 1) { |c| c.number * c.gate * 0.001 }',
      'track(:pad, q: 1) { |c| c.number * c.gate * 0.001 }',
      'riff = seq(C4, E4, G4, nil, key: :c).n4.loop.named(:riff)',
      'wire :lead, riff.stream.echo(1.n8, 2, pitch: 7.st).transpose(2)',
      'wire :keys, MB::Sound::Session.current.midi_in.stream.arp(:up, 16)',
      "wire :pad, midi_file(#{MidiWriter.reese_song(tmp_path('reese.mid')).inspect}, loop: true).transpose(-12)",
    ]
    a = session
    b = MB::Sound::Take.console_binding
    within(a) { lines.each { |l| b.eval(l) } }
    text = nil
    expect { text = io.dump(a.arrangement, name: 'wired') }.to output(/track :keys's wire \(live MIDI arp\(:up, n16\)\) is a live stream/).to_stderr
    expect(text).to include("riff = seq(C4, E4, G4, nil, key: :c).n4.loop.named(:riff)\n")
    expect(text).to include("\nwire :lead, riff.stream.echo(1.n8, 2, pitch: 7.st).transpose(2)\n")
    expect(text).to match(/^# wire :keys, \.\.\. \(live MIDI arp\(:up, n16\): a live stream, not saved; takes replay it\)$/)
    expect(text).to include("# WARNING(graph-io): track :keys's wire (live MIDI arp(:up, n16)) is a live stream; set documents don't save it")
    expect(text).to match(/^wire :pad, midi_file\(".*reese\.mid", loop: true\)\.transpose\(-12\)$/)

    # (the file's absolute path isn't one a document may read: load without it)
    c = session
    doc = io.load(text.lines.grep_v(/\Awire :pad/).join, session: c)
    expect(doc.kind).to eq(:set)
    expect(c.arrangement.wires).to eq({ lead: 'riff.stream.echo(1.n8, 2, pitch: 7.st).transpose(2)' })
    within(a) { b.eval('unwire :pad') }
    ref = Array.new(240) { a.process_buffer.map(&:dup) }.transpose.map { |x| SpecBuffers.join(x) }
    got = Array.new(240) { c.process_buffer.map(&:dup) }.transpose.map { |x| SpecBuffers.join(x) }
    expect(ref[0].abs.max).to be > 0.05
    expect(RecipeHelpers.max_diff(ref, got)).to eq(0)
  end

  it 'saves MIDI channels counted from 1, and shifts 0-based ones of documents before format 16 (midi-one-based-1)' do
    lines = [
      'track(:lead, q: 1) { |c| c.number * c.gate * 0.001 }',
      'track(:keys, q: 1) { |c| c.number * c.gate * 0.001 }',
      'riff = seq(C4, E4, G4, nil, key: :c).n4.loop.named(:riff)',
      'wire :lead, riff.stream(channel: 2).channel(2).rechannel(10).chance(cc(1, channel: 3, default: 127))',
      'wire :keys, riff.stream.channel([1, 3]).to_channel(1)',
    ]
    a = session
    b = MB::Sound::Take.console_binding
    within(a) { lines.each { |l| b.eval(l) } }
    text = io.dump(a.arrangement, name: 'channels')
    expect(io::FORMAT).to be >= 16
    expect(text).to include(%(graph #{io::FORMAT}, name: "channels"))
    expect(text).to include("\nwire :lead, riff.stream(channel: 2).channel(2).rechannel(10).chance(cc(1, default: 127, channel: 3))\n")
    expect(text).to include("\nwire :keys, riff.stream.channel([1, 3]).to_channel(1)\n")

    # The same set as format 15 wrote it, counted from 0: loads shifted,
    # plays the same, and saves again as the text above
    old = text.sub(/graph #{io::FORMAT},/, 'graph 15,')
              .sub('riff.stream(channel: 2).channel(2).rechannel(10)', 'riff.stream(channel: 1).channel(1).rechannel(9)')
              .sub('channel: 3', 'channel: 2')
              .sub('riff.stream.channel([1, 3]).to_channel(1)', 'riff.stream.channel([0, 2]).to_channel(0)')
    expect(old).not_to eq(text)
    c = session
    io.load(old, session: c)
    expect(io.dump(c.arrangement, name: 'channels').sub(/saved: [^,]*,/, '')).to eq(text.sub(/saved: [^,]*,/, ''))
    ref = Array.new(120) { a.process_buffer.map(&:dup) }.transpose.map { |x| SpecBuffers.join(x) }
    got = Array.new(120) { c.process_buffer.map(&:dup) }.transpose.map { |x| SpecBuffers.join(x) }
    expect(ref[0].abs.max).to be > 0.0001
    expect(RecipeHelpers.max_diff(ref, got)).to eq(0)

    # A format 16 document with channel 0 raises at its line
    expect { io.load(text.sub('riff.stream(channel: 2)', 'riff.stream(channel: 0)'), session: session) }.to raise_error(io::LoadError, /channels count from 1/)
  end

  it 'builds patches to save them without a TracePoint (YJIT would drop its code)' do
    a = session
    within(a) { MB::Sound::GraphIOSetSpec.build }
    expect(TracePoint).not_to receive(:new)
    text = io.dump(a.arrangement, name: 'demo')
    expect(text).to include("track(:bass) { |clip|\n  v = clip.synth(voices: 1) { |n|")
  end

  it 'plays the saved seeds, or fresh ones with seeds: :fresh' do
    a = session
    within(a) { MB::Sound.seed(3); MB::Sound::GraphIOSetSpec.build }
    text = io.dump(a.arrangement, name: 'demo')
    expect(text).to match(/tr808\(kit, accent: 6.db, seed: drawn_seed\(\d+\)\)/)

    build = ->(s, **opts) {
      io.load(text, session: s, **opts)
      within(s) { s.arrangement.tracks[:drums].patch.call(s.arrangement.scenes[:drop].values[:drums]) }
    }
    saved = [build.(session), build.(session)].map { |g| g.to_ruby(seeds: true)[/seed: \d+/] }
    expect(saved.uniq.length).to eq(1)
    MB::Sound.seed(10)
    fresh = [build.(session, seeds: :fresh), build.(session, seeds: :fresh)].map { |g| g.to_ruby(seeds: true)[/seed: \d+/] }
    expect(fresh.uniq.length).to eq(2)
    expect(fresh).not_to include(saved[0])
    expect { io.load(text, session: session, seeds: :new) }.to raise_error(ArgumentError, /seeds: must be :saved or :fresh/)
  end

  it 'keeps the random state while building patches to save them' do
    a = session
    within(a) { MB::Sound.seed(3); MB::Sound::GraphIOSetSpec.build }
    before = MB::Sound.next_seed
    within(a) { MB::Sound.seed(3); MB::Sound::GraphIOSetSpec.build }
    io.dump(a.arrangement, name: 'demo')
    expect(MB::Sound.next_seed).to eq(before)
  end

  it 'prints a drawn seed of its own for each patch, also when saved inside with_seed, so a load plays the same after other draws' do
    a = session
    text = nil
    MB::Sound.with_seed(0) do
      within(a) {
        MB::Sound.track(:n1) { |c| MB::Sound.noise.at(0.1) * c.env }
        MB::Sound.track(:n2) { |c| MB::Sound.noise.at(0.1) * c.env }
        MB::Sound.scene :a, n1: MB::Sound.seq(MB::Sound::C4).n4.loop, n2: MB::Sound.seq(MB::Sound::E4).n4.loop
      }
      text = io.dump(a.arrangement, name: 'demo')
    end
    seeds = text.scan(/noise\(seed: drawn_seed\((\d+)\)\)/).flatten
    expect(seeds.length).to eq(2)
    expect(seeds.uniq.length).to eq(2) # (each block drew its own; they once all drew the same)

    play = -> {
      s = session
      io.load(text, session: s)
      within(s) { s.arrangement.tracks[:n1].patch.call(s.arrangement.scenes[:a].values[:n1]).sample(800).dup }
    }
    first = play.()
    MB::Sound.next_seed
    MB::Sound.noise.sample(100)
    expect(play.()).to eq(first)
  end

  it 'saves sets with save :name, set and loads them with preset' do
    dir = File.dirname(tmp_path('presets/x'))
    FileUtils.mkdir_p(dir)
    allow(io).to receive(:presets_dir).and_return(dir)
    allow(io).to receive(:user_presets_dir).and_return(dir)
    MB::Sound::Library.reload! # (the library's shelves follow the stubbed directories)
    a = session
    path = nil
    within(a) {
      MB::Sound::GraphIOSetSpec.build(drums: false)
      expect(MB::Sound.set).to equal(a.arrangement)
      expect { path = MB::Sound.save(:gig, MB::Sound.set) }.to output(/Saved gig to .*gig.mbg.rb/).to_stdout
    }
    b = session
    doc = nil
    within(b) { expect { doc = MB::Sound.preset(:gig) }.to output(/Loaded set gig: tracks bass, lead, drone; scenes intro, drop; play starts its flow\n/).to_stdout }
    expect(doc.session).to equal(b)
    expect(io.parse(path).kind).to eq(:set)

    # (hardware test 2 of live knobs M4: `preset L.set.knobs_test` raised
    # NoMethodError to_sym; `load L.set.knobs_test`, Ruby's Kernel#load,
    # raised a TypeError with no hint)
    entry = MB::Sound::L.set.gig
    expect(entry).to be_a(MB::Sound::Library::Entry)
    c = session
    within(c) { expect { doc = MB::Sound.preset(entry) }.to output(/Loaded set gig: tracks bass, lead, drone/).to_stdout }
    expect(doc.session).to equal(c)
    expect { MB::Sound.preset(MB::Sound::L.fx.reverb.hall) }.to raise_error(ArgumentError, /preset loads documents, racks, and library instruments; L\.fx\.hall is a :reverb entry, used where a reverb goes/)
    e = (MB::Sound.module_eval('load MB::Sound::L.set.gig') rescue $!)
    expect(e).to be_a(TypeError)
    expect(MB::Sound::ErrorFormat.summary(e)).to include("did you mean preset L.set.name (preset loads a library entry: sets, graphs, racks; load is Ruby's own file loader)")
  end

  it 'saves sets with set.save :name, as save :name, set does' do
    dir = File.dirname(tmp_path('presets/x'))
    FileUtils.mkdir_p(dir)
    allow(io).to receive(:presets_dir).and_return(dir)
    allow(io).to receive(:user_presets_dir).and_return(dir)
    MB::Sound::Library.reload!
    a = session
    paths = []
    within(a) {
      MB::Sound::GraphIOSetSpec.build(drums: false)
      expect { paths << MB::Sound.set.save(:gig_a, about: 'one') }.to output(/Saved gig_a to .*gig_a.mbg.rb/).to_stdout
      expect { paths << MB::Sound.save(:gig_b, MB::Sound.set, about: 'one') }.to output(/Saved gig_b to .*gig_b.mbg.rb/).to_stdout
      # (it never replaces a preset, as save doesn't)
      expect { expect(MB::Sound.set.save(:gig_a)).to eq(nil) }.to output(/gig_a/).to_stderr
    }
    # (the saved: times may straddle a second under load: spec:quick on
    # knobs-fx2-sums, 20:13:59 and 20:14:00)
    expect(stable(File.read(paths[0]).gsub('gig_a', 'gig_b'))).to eq(stable(File.read(paths[1])))
  end

  it 'has console names that collide with nothing' do
    require 'pry'
    %i[set current_set].each do |n|
      expect(MB::Sound.method(n).owner).to eq(MB::Sound::GraphIOMethods)
      expect(Object.new.respond_to?(n, true)).to eq(false)
      expect(Pry::Commands.keys.map(&:to_s)).not_to include(n.to_s)
      expect(MB::Sound::GraphNode.method_defined?(n)).to eq(false)
    end
  end

  it 'saves scene blocks of set commands, and refuses other blocks and goto Procs' do
    a = session
    within(a) {
      MB::Sound.track(:drone) { |c| c.tone.saw }
      MB::Sound.scene(:gap) { MB::Sound.meter 2, 4 }
      MB::Sound.scene(:lift, others: :keep) { |_t|
        MB::Sound.bg :riser, MB::Sound.noise.at(0.12), fade: 0
      }
    }
    expect { io.dump(a.arrangement, name: 'x') }.to raise_error(io::DumpError, /scene :gap's block can't be saved: a scene block holds/)

    # As typed in the console or written in MB::Sound
    file = tmp_path('scene_blocks.rb')
    File.write(file, <<~RUBY)
      module MB::Sound
        scene(:gap) { meter 2, 4 }
        scene(:lift, others: :keep) { |_t|
          bg :riser, noise.at(0.12), fade: 0
        }
      end
    RUBY
    within(a) { load file }
    text = nil
    expect { text = io.dump(a.arrangement, name: 'x') }.not_to output.to_stderr
    expect(text).to include("scene(:gap) { meter 2, 4 }\nscene(:lift, others: :keep) { |_t|\n  bg :riser, noise.at(0.12), fade: 0\n}\n")

    b = session
    io.load(text, session: b)
    expect(stable(io.dump(b.arrangement, name: 'x'))).to eq(stable(text))
    within(b) { b.arrangement.go(:gap, on: :now) }
    3.times { b.process_buffer }
    expect(b.transport.meters.last.bar_length).to eq(1/2r)
    within(b) { b.arrangement.go(:lift, on: :now) }
    3.times { b.process_buffer }
    expect(b.instance_variable_get(:@players).values.map(&:name)).to include(:riser)

    # A block reading the code around it can't be saved: live_error raises
    # in scripts, and live, the scene is saved without it
    riser = MB::Sound.noise
    within(a) { MB::Sound.scene(:lift, others: :keep) { |_t| MB::Sound.bg :riser, riser } }
    expect { io.dump(a.arrangement) }.to raise_error(io::DumpError, /scene :lift's block can't be saved: it uses riser from the code around it/)
    allow(MB::Sound).to receive(:live?).and_return(true)
    expect { text = io.dump(a.arrangement, name: 'x') }.to output(/scene :lift's block can't be saved/).to_stderr
    expect(text).to include("# WARNING(graph-io): scene :lift's block was left out (it uses riser from the code around it)")
    expect(text).to include("scene :lift, others: :keep\n")
    allow(MB::Sound).to receive(:live?).and_call_original

    within(a) {
      MB::Sound.scene(:lift, others: :keep)
      MB::Sound.flow(play: false) { lift 1; goto ->(_f) { :next } }
    }
    expect { io.dump(a.arrangement) }.to raise_error(io::DumpError, /goto Proc/)
  end

  it 'builds patches of sets saved before format 4 with first-input sum endings, and saves them as .ring(:first)' do
    # A format 3 set: its sums ended with their first input when it was saved
    old = <<~RUBY
      graph 3, name: "old", kind: :set
      bpm 120
      riff = seq(A2, C3).n8.loop
      track(:keys) { |clip|
        hit = clip.synth(voices: 1) { |v| v.hz.saw * v.amp_env(0.001, 0.05, 0, 0.01) }
        110.hz.sine.at(0.1) + hit
      }
      track :pad, 55.hz.triangle.at(0.1) + 82.5.hz.triangle.at(0.1)
      scene :a, keys: riff
    RUBY

    s = session
    io.load(old, session: s)
    graph = within(s) { s.arrangement.tracks[:keys].patch.call(s.arrangement.scenes[:a].values[:keys]) }
    expect(graph).to be_a(MB::Sound::GraphNode::Mixer)
    expect(graph).to be_stop_early

    # Saved again as format 4: the sum says how it ends
    text = io.dump(s.arrangement, name: 'old')
    expect(text).to include(%(graph #{io::FORMAT}, name: "old", kind: :set))
    expect(text).to include('(110.hz.sine.at(0.1) + hit).ring(:first)')
    expect(text).to include('track :pad, (55.hz.triangle.at(0.1) + 82.5.hz.triangle.at(0.1)).ring(:first)')

    c = session
    io.load(text, session: c)
    again = within(c) { c.arrangement.tracks[:keys].patch.call(c.arrangement.scenes[:a].values[:keys]) }
    expect(again).to be_stop_early

    # The same text as format 4 rings
    s4 = session
    io.load(old.sub('graph 3', 'graph 4'), session: s4)
    ringing = within(s4) { s4.arrangement.tracks[:keys].patch.call(s4.arrangement.scenes[:a].values[:keys]) }
    expect(ringing).not_to be_stop_early
  end

  it 'loads only set commands and assignments' do
    expect { io.load(%(graph 1, kind: :set\n220.hz.saw), session: session) }.to raise_error(io::LoadError, /:2: a set document holds set commands/)
    expect { io.load(%(graph 1, kind: :set\nscene(:a) { |t| 1 }), session: session) }.to raise_error(io::LoadError, /:2: a scene block holds assignments and the commands meter, tempo, turn/)
    expect { io.load(%(graph 1, kind: :set\nscene(:a) { play 220.hz }), session: session) }.to raise_error(io::LoadError, /a scene block holds/)
    expect { io.load(%(graph 1, kind: :set\nscene(:a) { bg(:x, 1.constant) { 2 } }), session: session) }.to raise_error(io::LoadError, /without blocks/)
    expect { io.load(%(graph 1, kind: :set\nmutes(:a, :b) { 2 }), session: session) }.to raise_error(io::LoadError, /mutes takes no block/)
    expect { io.load(%(graph 1, kind: :set\nmeter 7.5, 8), session: session) }.to raise_error(io::LoadError, /meter takes beats and a note unit/)
    expect { io.load(%(graph 1, kind: :set\nflow do\n  verse\nend), session: session) }.to raise_error(io::LoadError, /:3: verse: undefined section 'verse'/)
    expect { io.load(%(graph 1, kind: :set\nflow do\n  instance_exec 2\nend), session: session) }.to raise_error(io::LoadError, /never allowed/)
    expect { io.load(%(graph 1, kind: :set\nflow do\n  __form__ 2\nend), session: session) }.to raise_error(io::LoadError, /can't be a section name/)
    expect { io.load(%(graph 1, kind: :set\nflow do\n  goto ->(f) { :x }\nend), session: session) }.to raise_error(io::LoadError, /goto Procs are code/)
    s = session
    doc = io.load(%(graph 1, kind: :set\nmeter 7, 8\nquant 2\nmutes :g, :a), session: s)
    expect(s.transport.bar_length).to eq(7/8r)
    expect(s.arrangement.quant).to eq(2)
    expect(s.mute_groups).to eq({ g: [:a] })
    expect(doc.form).to be_nil
  end
end
