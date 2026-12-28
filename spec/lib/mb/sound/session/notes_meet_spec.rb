# How notes meet (the maintainer, 2026-12-26: two cases, by the gap alone; "I
# feel like we can support legato on a part-by-part basis"): what each part of
# a mono sound does at a struck and at a legato note, unsaid and said.
RSpec.describe('how notes meet, part by part', :aggregate_failures) do
  let(:io) { MB::Sound::GraphIO }
  let(:sessions) { [] }

  after do
    sessions.each(&:close)
    MB::Sound.rewind
  end

  def session(**opts)
    MB::Sound.rewind
    MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 800, channels: 2, raise_errors: true, **opts).tap { |s| sessions << s }
  end

  def run(s, code) = MB::Sound::Session.with_context(session: s) { MB::Sound.module_eval(code) }

  # The level in dB of each of +n+ quarter seconds (an eighth at 120 BPM).
  def levels(s, n)
    x = Numo::DFloat.hstack(Array.new(n * 15) { s.process_buffer[0].dup })
    x.reshape(n, 12_000).then { |m| 10 * Numo::NMath.log10((m**2).mean(1) + 1e-12) }.to_a
  end

  def value(s, name) = s.knob_named(name).then { |k| k.spec.param&.choices? ? k.spec.choice(k.target || k.value) : k.target || k.value }

  def line = 'seq(D2, D2, F2, A1).n8.loop'

  # +seconds+ of the graph the block makes of +clip+'s one voice.
  def samples(clip, seconds: 0.75, size: 480, **voice, &block)
    MB::Sound.rewind
    g = MB::Sound.synth(clip, voices: 1, seed: 1, **voice, &block)
    SpecBuffers.join(Array.new((seconds * 48_000 / size).ceil) { g.sample(size).dup })
  end

  # Two notes, the second at 12,000 samples, meeting in each way.
  joins = {
    rest: ->(m) { m.seq(m::C3.n16, m::R.n16, m::C4.n8) }, gap: ->(m) { m.seq(m::C3, m::C4).n8 }, short: ->(m) { m.seq(m::C3, m::C4).n8.legato(0.5) },
    join: ->(m) { m.seq(m::C3, m::C4).n8.legato(1) }, overlap: ->(m) { m.seq(m::C3, m::C4).n8.legato(1.3) }, slide: ->(m) { m.seq(~m::C3, m::C4).n8 },
  }
  struck = %i[rest gap short]

  # Whether the second note starts anew: an envelope attacks again (it falls
  # to 0.6 or 0 before), a wave starts at 0, a glide is there at once.
  parts = {
    'an envelope with a sustain' => [->(v, **o) { v.env(0.001, 0.05, 0.6, 0.02, sensitivity: 1.0..1.0, gm: false, **o) }, ->(x) { x[12_100] > 0.8 }],
    'an envelope that dies away' => [->(v, **o) { v.env(0.001, 0.05, 0.0, 0.02, sensitivity: 1.0..1.0, gm: false, **o) }, ->(x) { x[12_100] > 0.8 }],
    'a glide' => [->(v, **o) { v.hz.glide(0.05, **o).freq }, ->(x) { x[12_010] > 250 }],
    'an LFO' => [->(v, **o) { v.env(0, 0, 1, 1, gm: false); v.lfo(1, shape: :saw, **o) }, ->(x) { x[12_010].abs < 0.01 }],
    'a wave' => [->(v, **o) { t = v.hz.sine.legato(o.fetch(:legato, true)); v.env(0.001, 0, 1, 0.005, gm: false); t }, ->(x) { x[12_000].abs < 0.01 }],
  }

  parts.each do |name, (part, anew)|
    it "#{name} starts anew at a struck note, and goes on through a legato one, unless it says otherwise" do
      joins.each do |how, clip|
        at = ->(**o) { anew.(samples(clip.(MB::Sound)) { |v| part.(v, **o) }) }
        # (a wave starts over only from silence: with 0.99 of a note a 5 ms
        # release still sounds)
        next expect(at.()).to eq(%i[rest short].include?(how)), "#{name}, #{how}" if name == 'a wave'
        expect(at.()).to eq(struck.include?(how)), "#{name}, #{how}"
        expect(at.(legato: false)).to eq(true), "#{name}, #{how}, legato: false"
        expect(at.(legato: true)).to eq(struck.include?(how)), "#{name}, #{how}, legato: true"
      end
    end
  end

  it "goes by the voice's word where a part has none, and by the part's where it has one" do
    e = ->(v, **o) { v.env(0.001, 0.05, 0.6, 0.02, sensitivity: 1.0..1.0, gm: false, **o) }
    joined = joins[:join].(MB::Sound)
    anew = ->(x) { x[12_100] > 0.8 }
    expect(anew.(samples(joined, legato: false) { |v| e.(v) })).to eq(true)
    expect(anew.(samples(joined, legato: false) { |v| e.(v, legato: true) })).to eq(false)
    expect(anew.(samples(joined, legato: true) { |v| v.env(0.001, 0.05, 0, 0.02, gm: false) })).to eq(false)

    # (how far down a struck note starts: the first is at 0.6 there)
    gap = joins[:gap].(MB::Sound)
    low = ->(x) { x[11_900...12_300].min }
    long = ->(v, **o) { v.env(0.004, 0.05, 0.6, 0.5, sensitivity: 1.0..1.0, gm: false, **o) }
    expect(low.(samples(gap) { |v| long.(v) })).to be > 0.55
    expect(low.(samples(gap, retrigger: 1) { |v| long.(v) })).to be < 0.01
    expect(low.(samples(gap, retrigger: 1) { |v| long.(v, retrigger: 0) })).to be > 0.55
    expect(low.(samples(gap, retrigger: 0.5) { |v| long.(v) })).to be_between(0.2, 0.4)
  end

  it 'strikes lower the slower the attack, where nothing says how far, and shows the number it comes to' do
    gap = joins[:gap].(MB::Sound)
    { 0.002 => 0, 0.01 => 0, 0.02 => 0.5, 0.1 => 0.9 }.each do |attack, from|
      env = nil
      x = samples(gap) { |v| env = v.env(attack, 0, 1, 1, sensitivity: 1.0..1.0, gm: false) }
      expect(env.retrigger_mode).to eq(nil)
      # (3 ms from full to nothing, along the choke's own curve)
      dip = x[11_880...12_300].min
      from.zero? ? (expect(dip).to be > 0.9) : (expect(dip).to be < 0.95)

      # (a fader starts from there; once turned it stays, whatever the attack)
      s = session
      run(s, "track(:x, #{line}) { |c| c.synth(voices: 1) { |v| v.hz.saw * v.env(#{attack}, 0, 1, 1) } }; bg :x")
      levels(s, 1)
      expect(value(s, :'x/env/retrigger')).to be_within(1e-6).of(from)
      expect(value(s, :'x/env/legato')).to eq(true)
    end
  end

  # (a wave that starts over under a volume that goes on steps by up to its
  # whole height: a click, for a sound that asks for it)
  it 'steps at a struck note with a wave that says retrigger, and at no other' do
    step = ->(x) { (x[12_001 - 200..12_600] - x[12_000 - 200..12_599]).abs.max }
    wave = ->(v) { v.hz.transpose(-12).sine }
    own = 2 * Math::PI * 131 / 48_000 # (a sine of the higher note)
    joins.each do |how, clip|
      c = clip.(MB::Sound)
      clicks = %i[gap].include?(how)
      [nil, 0, 0.5, 1].each do |from|
        [false, true].each do |again|
          x = samples(c) { |v| (again ? wave.(v).retrigger : wave.(v)) * v.amp_env(0.003, 0.4, 0.7, 0.05, gm: false).retrigger(from) }
          # (the choke's 3 ms and the 3 ms attack are the fastest things there)
          expect(step.(x)).to (again && clicks ? be > own + 0.1 : be < own + 0.035), "#{c.to_ruby} retrigger #{from.inspect}, wave #{again}"
        end
      end
    end
  end

  # (the end of each note that touches the next counted as a release: from the
  # third on, the wave thought it came from silence and started over)
  it 'goes on through a whole joined line, not its first two notes alone' do
    m = MB::Sound
    [1, 1.3].each do |share|
      [nil, 1].each do |from|
        clip = m.seq(m::C3, m::G3, m::Eb3, m::C3, m::C3).n8.legato(share)
        x = samples(clip, seconds: 1.2) { |v| v.hz.glide(0.035).sine * v.amp_env(0.003, 0.3, 0.9, 0.05, gm: false).retrigger(from) }
        bend = (x[2..] - x[1..-2] * 2 + x[0..-3]).abs
        [12_000, 24_000, 36_000, 48_000].each { |at| expect(bend[at - 300..at + 300].max).to be < 0.002, "legato(#{share}), retrigger #{from.inspect}, note at #{at}" }
      end
    end
  end

  it 'gives the same samples at any buffer size' do
    joins.each_value do |clip|
      voice = proc { |v| v.hz.glide(0.03, retrigger: 0.5).saw.retrigger.lp4(v.env(0.03, 0.2, 0, 0.1).around(500, 3.oct)) * v.amp_env(0.003, 0.4, 0.2, 0.05).retrigger + v.lfo(5, legato: false) * 0.1 }
      a = samples(clip.(MB::Sound), &voice)
      [97, 800].each { |size| expect((samples(clip.(MB::Sound), size: size, &voice)[0...30_000] - a[0...30_000]).abs.max).to be < 1e-4 }
    end
  end

  # (a free wave kept the trigger it had dropped, which nothing read to its
  # end: a synth played from a file rang on in silence for its ten seconds)
  it 'ends with its clip, also with waves that no note restarts' do
    m = MB::Sound
    [1, 2].each do |voices|
      s = m.seq(m::C3, m::G3).n16.synth(voices: voices) { |v| (v.hz.sine.free + v.hz.saw.reset(v.trigger)) * v.amp_env(0.001, 0.01, 0.5, 0.01) }
      40.times { s.sample(480) }
      GC.start
      5.times { s.sample(480) }
      expect(s.ended?).to eq(true), "#{voices} voices"
    end
  end

  it 'takes chords as they were: each voice strikes' do
    [0.99, 1, 1.2].each do |share|
      e = MB::Sound.synth(MB::Sound.seq([MB::Sound::C3, MB::Sound::E3], [MB::Sound::C3, MB::Sound::F3]).n8.legato(share), voices: 4) { |v| v.env(0.001, 0.02, 0.2, 0.01, gm: false) }
      x = SpecBuffers.join(Array.new(40) { e.sample(480).dup })
      expect(x[12_100]).to be > x[11_800] + 0.3, share.to_s
    end
  end

  # (it was -94 dB after nine seconds: "just has a 0 sustain level")
  it 'keeps an acid line going, joined, slid, or not' do
    [line, line.sub('.loop', '.legato(1).loop'), line.sub('.loop', '.legato(1.1).loop'), 'seq(~D2, ~D2, ~F2, ~A1).n8.loop'].each do |l|
      s = session
      run(s, "track :acid, #{l}, L.inst.acid; bg :acid")
      l = levels(s, 36)
      expect(l.min).to be > l.max - 4
    end
  end

  it "turns a part's own setting while it plays, from the next note, and a set keeps it" do
    s = session
    run(s, "track(:x, #{line.sub('.loop', '.legato(1).loop')}) { |c| c.synth(voices: 1) { |v| v.hz.saw * v.env(0.001, 0.05, 0, 0.01) } }; bg :x")
    levels(s, 4)
    expect(levels(s, 2).max).to be < -100
    run(s, 'turn :"x/env/legato", false')
    levels(s, 1)
    expect(levels(s, 4).min).to be > -40
    run(s, 'turn :"x/env/retrigger", 0.75')
    levels(s, 1)
    text = io.dump(s.arrangement, name: 'set')

    c = session
    io.load(text, session: c)
    run(c, 'bg :x')
    levels(c, 1)
    expect([value(c, :'x/env/legato'), value(c, :'x/env/retrigger')]).to eq([false, 0.75])

    run(s, 'turn :"x/env/legato", true')
    levels(s, 2)
    expect(levels(s, 2).max).to be < -100
  end

  it "puts each part's settings on its pages, after what they had, with the number it comes to" do
    s = session
    run(s, "track(:x, #{line}) { |c| c.synth(voices: 1) { |v| v.hz.glide(0.05).saw.lp4(v.env(0.02, 0.1, 0, 0.1).around(500, 2.oct)) * v.amp_env(0.04, 0.1, 0.6, 0.1) } }; bg :x")
    levels(s, 1)
    pages = MB::Sound::Session.with_context(session: s) { MB::Sound::Surface::SessionSide.new(s).pages(:x) }
    shown = pages.transform_values { |l| l.map { |c| c.bindings.compact.to_h { |b| [b.label, b.value] } } }
    expect(shown[:filter][0].keys).to eq(%w[cutoff resonance drive attack decay sustain release])
    expect(shown[:filter][1]).to match('retrigger' => be_within(1e-6).of(0.5), 'legato' => 1)
    expect(shown[:amp][0].keys).to eq(%w[attack decay sustain release])
    expect(shown[:amp][1]).to match('retrigger' => be_within(1e-6).of(0.75), 'legato' => 1)
    expect(shown[:source].reduce(:merge)).to include('saw retrigger' => 0, 'glide retrigger' => 1, 'legato' => 1)
  end

  it "writes each part's own words in a graph's code, and loads them" do
    code = 'synth(midi, voices: 1, legato: false, retrigger: 0.25) { |v| (v.hz.glide(0.05, retrigger: 0.5).saw.retrigger + v.hz.saw.legato(false)) * v.amp_env(0.003, 0.4, 0, 0.05).retrigger.legato * v.lfo(5, retrigger: false, legato: false) }'
    g = io.load("graph #{io::FORMAT}, name: \"s\"\ninputs :midi\n#{code}\n", inputs: { midi: MB::Sound.module_eval(line).notes })
    text = g.to_ruby
    expect(text).to include('legato: false', 'retrigger: 0.25', 'glide(0.05, retrigger: 0.5).saw.retrigger', 'saw.legato(false)', '.retrigger.legato', 'lfo(5, retrigger: false, legato: false)')
  end

  it 'takes live keys as they come: pressed as the last goes up strikes, before that slides' do
    ev = MB::Sound::MIDI::Event
    live = Class.new(MIDIListSource) { def realtime_input? = true }
    { [0.5, 0.5] => true, [0.45, 0.5] => true, [0.55, 0.5] => false }.each do |(up, down), strikes|
      events = [ev.note_on(40, 1.0), ev.note_off(40, time: up.rationalize(1/100r)), ev.note_on(43, 1.0, time: down.rationalize(1/100r)), ev.cc(99, 0, time: 100r)].sort_by(&:time)
      e = MB::Sound.synth(MB::Sound::Notes.new(live.new(events)), voices: 1) { |v| v.env(0, 0.1, 0, 0.01, gm: false) }
      x = SpecBuffers.join(40.times.map { e.sample(800).dup })
      expect(x[24_100] > 0.5).to eq(strikes), "up at #{up}, down at #{down}"
    end
  end

  # (it had no knob, as no number means :add: an older set's turn of a piano's
  # was lost; format38_names_spec)
  it "shows an adding envelope's retrigger as 0, and adds again when it comes back" do
    s = session
    run(s, "track(:x, #{line}) { |c| c.synth(voices: 2, retrigger: :add) { |v| v.hz.saw * v.amp_env(0.001, 0.2, 0.5, 0.01) } }; bg :x")
    levels(s, 1)
    k = s.knob_named(:'x/amp_env/retrigger')
    modes = -> { s.instance_variable_get(:@players).values.flat_map { |pl| pl.input.nodes.flat_map(&:graph) }.grep(MB::Sound::Notes::NoteEnvelope).map(&:retrigger_mode).uniq }
    expect(modes.()).to eq([:add])
    expect(k.latest_value).to eq(0)
    [[1, 1.0], [0, :add]].each do |to, mode|
      run(s, "turn :'x/amp_env/retrigger', #{to}")
      levels(s, 1)
      expect(modes.()).to eq([mode])
    end
  end

  # (what a note does is a setting of the line, never carried from the old one)
  it 'goes by the new line when a playing one is typed again' do
    over = line.sub('.loop', '.legato(1.1).loop')
    env = 'env(0.001, 0.05, 0, 0.01)'
    code = ->(voice) { "track(:x, #{over}) { |c| c.synth(voices: 1) { |v| v.hz.saw#{voice} } }" }
    {
      [" * v.#{env}", " * v.fm_#{env}.legato(false)"] => true, [" * v.#{env}.legato(false)", " * v.fm_#{env}"] => false,
      [" * v.#{env}", ".lp4(v.#{env}.legato(false) * 2000 + 200) * v.#{env}"] => false,
    }.each do |(old, new), strikes|
      s = session
      run(s, "#{code.(old)}; bg :x")
      levels(s, 5)
      run(s, code.(new))
      levels(s, 5)
      l = levels(s, 4)
      strikes ? (expect(l.min).to be > -40, "#{old} to #{new}: #{l}") : (expect(l.max).to be < -100, "#{old} to #{new}: #{l}")
    end
  end

  # (the maintainer, 2026-12-27: those words say "a struck thing")
  it 'strikes every note where the strikes add, joined or not, unless told to go on' do
    m = MB::Sound
    volume = ->(line, more = nil, **o) {
      x = samples(line, seconds: 1, **o) { |v| m.with_seed(1) { v.amp_env(0.002, 0.1, 0, 0.05).tap { |e| more&.call(e) } } }
      Array.new(4) { |i| x[(i * 12_000)...(i * 12_000 + 2400)].max > 0.3 }
    }
    joined = m.seq(m::C3, m::E3, m::G3, m::C3).n8.legato(1)
    # (three echoes a dotted eighth apart overlap the note and each other)
    echoed = m.seq(m::C4.n4, m::R.n2.dotted).echo(3.n16, 3)
    %i[add string ring bell].each do |kind|
      expect(volume.(joined, retrigger: kind)).to eq([true] * 4), kind.to_s
      x = samples(echoed, seconds: 1.4, retrigger: kind) { |v| v.amp_env(0.002, 0.1, 0, 0.05) }
      expect(Array.new(4) { |i| x[(i * 18_000)...(i * 18_000 + 2400)].max > 0.1 }).to eq([true] * 4), kind.to_s
      expect(volume.(joined, ->(e) { e.legato(true) }, retrigger: kind)).to eq([true, false, false, false]), kind.to_s
      expect(volume.(joined, retrigger: kind, legato: true)).to eq([true, false, false, false]), kind.to_s
    end
    expect(volume.(joined, ->(e) { e.retrigger(:add) })).to eq([true] * 4)
    expect(volume.(joined)).to eq([true, false, false, false])

    # (the pitch goes by its own setting: it slides)
    f = samples(joined, retrigger: :add) { |v| v.hz.glide(0.1).freq }
    expect(f[14_400]).to be_between(m::C3.frequency + 5, m::E3.frequency - 5)
  end

  # (talking_sub was 0.1 dB louder in a script than on a track)
  it 'goes by an attack that a node holds as by the number' do
    m = MB::Sound
    line = m.seq(m::C3, m::C3, m::C3).n16
    number, node = [0.05, 0.05.constant].map { |a| samples(line) { |v| v.amp_env(a, 0.1, 0.8, 0.2) } }
    expect(number[6100..6400].min).to be < 0.3 # (it dips before the strike)
    expect((number - node).abs.max).to be < 1e-5
  end

  it 'takes the last of a wave\'s free and retrigger, and says so' do
    m = MB::Sound
    sync = nil
    joined = m.seq(m::C3, m::E3).n8
    { free: :retrigger, retrigger: :free }.each do |first, last|
      expect { samples(joined, seconds: 0.1) { |v| v.hz.sine.public_send(first).public_send(last).tap { |t| sync = [t.free?, t.key_sync?] } } }
        .to output(/#{last} overrides #{first}/).to_stderr
      expect(sync).to eq(last == :free ? [true, false] : [false, true])
    end
    # (a synced wave starts over with its master: nothing to win)
    expect { samples(joined, seconds: 0.1) { |v| v.hz.saw.free.sync(ratio: 2).retrigger } }.not_to output(/overrides/).to_stderr
    expect { samples(joined, seconds: 0.1) { |v| v.hz.sine.free } }.not_to output(/overrides/).to_stderr
  end

  # (what nobody says goes by a rule; its knob, back where it was made, is
  # unsaid again.  A typed line had kept the depth of an attack that was gone.)
  it 'goes by its rule again once a turn is undone, or the line is typed again' do
    s = session
    run(s, "track(:x, #{line.sub('.loop', '.legato(1).loop')}) { |c| c.synth(voices: 1) { |v| v.hz.saw * v.env(0.002, 0.05, 0, 0.01) } }; bg :x")
    levels(s, 2)
    run(s, 'turn :"x/synth/legato", false')
    levels(s, 1)
    run(s, 'undo')
    levels(s, 2)
    expect(levels(s, 4).max).to be < -100

    env = -> { s.instance_variable_get(:@players).values.flat_map { |pl| pl.input.nodes.flat_map(&:graph) }.grep(MB::Sound::Notes::NoteEnvelope).last }
    run(s, 'turn :"x/env/retrigger", 0.8')
    levels(s, 1)
    expect(env.().retrigger_mode).to eq(0.8)
    run(s, 'undo; turn :"x/env/attack", 0.1')
    levels(s, 1)
    expect([env.().retrigger_mode, env.().strike_depth]).to match([nil, be_within(1e-6).of(0.9)])
    run(s, "track(:x, #{line}) { |c| c.synth(voices: 1) { |v| v.hz.square * v.env(0.002, 0.05, 0, 0.01) } }")
    levels(s, 12)
    expect([env.().retrigger_mode, env.().strike_depth, env.().legato_mode]).to eq([nil, 0, nil])
    expect(io.dump(s.arrangement, name: 's')).not_to include('retrigger')
  end

  # (its end was reckoned by the time as written: a slow lift or the release
  # knob, CC 72, makes it longer, and a wave restarted over it)
  it 'waits for the end of a release that the key or a controller makes longer' do
    ev = MB::Sound::MIDI::Event
    { lift: [[], 0.0, { lift: true, gm: false }], cc72: [[ev.cc_raw(72, 127)], 0.5, { gm: true }] }.each do |name, (before, lift, opts)|
      events = [*before, ev.note_on(60, 1.0), ev.note_off(60, lift, time: 3/10r), ev.note_on(67, 1.0, time: 45/100r), ev.cc(99, 0, time: 100r)]
      g = MB::Sound.synth(MB::Sound::Notes.new(MIDIListSource.new(events)), voices: 1) { |v| v.hz.sine * v.amp_env(0.003, 0.3, 0.8, 0.1, **opts) }
      x = SpecBuffers.join(Array.new(60) { g.sample(480).dup })
      expect((x[21_590..21_620] - x[21_589..21_619]).abs.max).to be < 0.06, name.to_s
    end
  end

  # (a wired time couldn't be told, so the voice never counted as silent and
  # its wave ran on where it had started over: a wire that moves nothing
  # changed the sound; cable_controllers_spec heard it)
  it 'knows how long an envelope lasts whose time a wire moves by nothing' do
    s = session
    run(s, "track(:x, #{line}) { |c| c.synth(voices: 1) { |v| v.hz.saw * v.amp_env(0.001, 0.05, 0, 0.02) } }; bg :x")
    levels(s, 1)
    env = -> { s.instance_variable_get(:@players).values.flat_map { |pl| pl.input.nodes.flat_map(&:graph) }.grep(MB::Sound::Notes::NoteEnvelope).last }
    run(s, 'wire :"x/amp_env/release", :velocity, 0; wire :"x/amp_env/decay", :velocity, 0')
    levels(s, 1)
    expect([env.().struck_seconds, env.().release_seconds]).to match([be_within(1e-6).of(0.051), be_within(1e-6).of(0.02)])
  end

  it 'keeps a slide through an echo or a strum' do
    clip = MB::Sound.seq(MB::Sound::A1, ~MB::Sound::A1, MB::Sound::C2, MB::Sound::A1).n8
    slid = ->(c) { c.events.select(&:slid).map(&:start) }
    expect([clip, clip.echo(1.n16, 1), clip.strum(5.ms)].map(&slid)).to eq([[1/8r], [3/16r, 1/4r], [1/8r]])
  end

  it 'restarts an LFO at every note of a chord voice, whatever its envelopes do' do
    ev = MB::Sound::MIDI::Event
    events = [ev.note_on(60, 1.0), ev.note_off(60, time: 1/4r), ev.note_on(60, 1.0, time: 3/10r), ev.cc(99, 0, time: 100r)]
    %i[string per_key reuse].each do |how|
      next unless MB::Sound::Synth::RETRIGGER_MODES.include?(how)
      g = MB::Sound.synth(MB::Sound::Notes.new(MIDIListSource.new(events)), voices: 1, mono: false, spares: 0, retrigger: how) { |v| v.lfo(2, shape: :saw) + v.amp_env(0.001, 2, 0.5, 2) * 0 }
      x = SpecBuffers.join(Array.new(40) { g.sample(480).dup })
      expect(x[14_400]).to be_within(0.01).of(x[0]), how.to_s
    end
  end

  # (his word, 2026-12-26: "breaking old files is fine if everything in-repo is
  # updated": an older one plays by today's rule, and bin/convert_saved.rb
  # gives it today's words: GraphIO::LegatoStep)
  describe 'the words older files have' do
    let(:first) { io::FORMATS.key(:legato_notes) }

    # +text+ as it is converted.
    def now(text, kind = :graph) = MB::Sound::GraphIO::Step.bring(text, kind, kind == :library ? 11 : first - 1)

    it 'are those that mean it now' do
      patch = "synth(midi, voices: 1, legato: :touching) { |v| v.hz.glide(0.05, legato: :touching).saw * v.env(0.001, 0.05, 0.0, 0.01, retrigger: :zero).legato(:touching) }\n"
      load = ->(text) { io.load(text, inputs: { midi: MB::Sound.module_eval(line).notes }) }
      text = ->(version) { "graph #{version}, name: \"s\"\ninputs :midi\n#{patch}" }
      expect(load.(now(text.(first - 1))).to_ruby).to include('glide(0.05, legato: true)', 'retrigger: 1', '.legato').and match(/\A(?!.*(touching|zero))/m)
      expect { load.(text.(first)) }.to raise_error(io::LoadError, /legato/)
      expect { load.(text.(first - 1)) }.to raise_error(io::LoadError, /is graph format #{first - 1}, older/)
    end

    it 'keep what a glide and a melodic 808 did by the words that mean another thing now' do
      code = "a = bass808(midi, :clean_808, retrigger: :legato)\nb = bass808(midi, :clean_808, retrigger: :always)\nc = synth(midi, voices: 1) { |v| v.hz.glide(0.1, legato: false).saw }\na + b + c\n"
      text = io.load(now("graph #{first - 1}, name: \"s\"\ninputs :midi\n#{code}"), inputs: { midi: MB::Sound.module_eval(line).notes }).to_ruby
      expect(text).to include('glide(0.1, retrigger: 0)', 'legato: false')
      expect(text).not_to include('legato: true')
    end

    it "leave a set's knob line for :add as a comment" do
      s = session
      run(s, "track(:x, #{line}) { |c| c.synth(voices: 1) { |v| v.hz.saw * v.env(0.001, 0.05, 0.5, 0.01) } }")
      was = io.dump(s.arrangement, name: 'set').sub(/^graph .*\n/, "graph #{first - 1}, name: \"s\", kind: :set\nknob :\"x/env/retrigger\", :add, range: [:restart, :add, :zero]\n")
      text = now(was)
      expect(text).to include("\n# (gone in format 54) knob :\"x/env/retrigger\", :add, range: [:restart, :add, :zero]\n")
      b = session
      io.load(text, session: b)
      expect(io.dump(b.arrangement, name: 'set')).to include('track(:x')
    end

    it 'are those of today in the knob lines, snapshots, scenes, and library settings of a set' do
      s = session
      run(s, "track(:x, #{line}) { |c| c.synth(voices: 1) { |v| v.hz.saw * v.env(0.001, 0.05, 0.5, 0.01) } }; track :y, #{line}, L.inst.dnb_reese.with(env: { legato: true }); bg :x; bg :y")
      levels(s, 1)
      text = io.dump(s.arrangement, name: 'set')
      was = text.sub(/^graph \d+/, "graph #{first - 1}").sub('env: { legato: true }', 'env: { legato: :touching }')
      was = was.sub(/^graph .*\n/, "\\0knob :\"x/env/legato\", :touching, range: [false, true, :touching], written: true\nknob :\"x/env/retrigger\", :zero, range: [:restart, :add, :zero], written: :restart\n")
      expect(now(was)).to include('knob :"x/env/legato", true, range: [false, true], written: true', 'knob :"x/env/retrigger", 1, range: 0.0..1.0, written: 0')
      was += "snap :one, \"x/env/legato\" => :touching\nscene(:off, x: :keep) { turn :\"x/env/legato\", false }\nscene(:on, x: :keep) { turn :\"x/env/legato\", :touching }\n"
      b = session
      io.load(now(was), session: b)
      run(b, 'bg :x; bg :y')
      levels(b, 1)
      expect([value(b, :'x/env/legato'), value(b, :'y/env/legato')]).to eq([true, true])
      { off: false, on: true }.each do |scene, has|
        run(b, "launch #{scene.inspect}, on: :now")
        levels(b, 1)
        expect(value(b, :'x/env/legato')).to eq(has)
      end
    end

    it 'are those of today in a library file' do
      up = ->(line) { now("library 11\n#{line}\n", :library).lines.last.chomp }
      expect(up.('v.env(0, 1, 0, 1).legato(:touching) * 2')).to eq('v.env(0, 1, 0, 1).legato(true) * 2')
      expect(up.('v.env(0, 1, legato: :touching, retrigger: :zero)')).to eq('v.env(0, 1, legato: true, retrigger: 1)')
      expect(up.('L.inst.sync_lead.with(glide: { legato: :overlap }, env: { legato: :touching })')).to eq('L.inst.sync_lead.with(glide: { legato: true }, env: { legato: true })')
      same = 'clip :a, seq(C3).n8.legato(0.5); v.hz.glide(1, legato: true); v.env.legato(false); synth(x, retrigger: :string)'
      expect(up.(same)).to eq(same)
      expect(up.('synth(x, voices: 1, legato: :touching) { |v| v.hz.glide(1, legato: false) }')).to eq('synth(x, voices: 1) { |v| v.hz.glide(1, retrigger: 0) }')
      expect(up.('bass808(x, :dirty_808, retrigger: :always, drive: 1)')).to eq('bass808(x, :dirty_808, legato: false, drive: 1)')
      expect(up.('bass808(x, retrigger: :legato, drive: 1)')).to eq('bass808(x, drive: 1)')
    end
  end
end
