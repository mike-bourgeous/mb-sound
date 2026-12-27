# A sound without sustain strikes again when notes touch (the maintainer,
# 2026-12-24: "Yes, strike again", of an acid line that "just has a 0 sustain
# level" and died away), and what was saved before plays as it did.
RSpec.describe('a sound without sustain and notes that touch', :aggregate_failures) do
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

  def mode(s, name) = s.knob_named(name).then { |k| k.spec.choice(k.target || k.value) }

  def line = 'seq(D2, D2, F2, A1).n8.loop'

  it 'keeps his acid line going, and a slid one falling as one note' do
    s = session
    run(s, "track :acid, #{line}, L.inst.acid; bg :acid")
    l = levels(s, 36)
    expect(l.min).to be > l.max - 3 # (it was -94 dB after nine seconds)

    s = session
    run(s, "track :acid, #{line.sub('.loop', '.legato(1.1).loop')}, L.inst.acid; bg :acid")
    l = levels(s, 16)
    expect(l.last).to be < l.first - 40
  end

  it "keeps a sound with sustain as it was, and turns to the other rule while it plays" do
    s = session
    run(s, "track :x, #{line}, L.inst.dnb_reese; bg :x")
    levels(s, 2)
    expect(mode(s, :'x/env/legato')).to eq(:touching)

    s = session
    run(s, "track(:x, #{line}) { |c| c.synth(voices: 1) { |v| v.hz.saw * v.env(0.001, 0.05, 0, 0.01).legato(:touching) } }; bg :x")
    levels(s, 4)
    expect(levels(s, 2).max).to be < -100
    run(s, 'turn :"x/env/legato", true')
    levels(s, 1)
    expect(levels(s, 4).min).to be > -40
    run(s, 'turn :"x/env/legato", :touching')
    levels(s, 2)
    expect(levels(s, 2).max).to be < -100
  end

  it 'strikes live keys pressed in turn, on the next one or as it goes up, and not with two down' do
    ev = MB::Sound::MIDI::Event
    { [0.5, 0.5] => true, [0.45, 0.5] => true, [0.55, 0.5] => false }.each do |(up, down), strikes|
      events = [ev.note_on(40, 1.0), ev.note_off(40, time: up.rationalize(1/100r)), ev.note_on(43, 1.0, time: down.rationalize(1/100r)), ev.cc(99, 0, time: 100r)].sort_by(&:time)
      e = MB::Sound.synth(MB::Sound::Notes.new(MIDIListSource.new(events)), voices: 1) { |v| v.env(0, 0.1, 0, 0.01, gm: false).legato }
      x = SpecBuffers.join(40.times.map { e.sample(800).dup })
      expect(x[24_100] > 0.5).to eq(strikes), "up at #{up}, down at #{down}"
    end
  end

  # (the strike rule is a setting of the line, never carried from the old one:
  # `fm_env` for `env.legato` went silent for good)
  it 'goes by the new line when a playing one is typed again' do
    over = line.sub('.loop', '.legato(1.1).loop')
    env = 'env(0.001, 0.05, 0, 0.01)'
    code = ->(voice) { "track(:x, #{over}) { |c| c.synth(voices: 1) { |v| v.hz.saw#{voice} } }" }
    {
      [" * v.#{env}.legato", " * v.fm_#{env}"] => true, [" * v.#{env}", " * v.fm_#{env}.legato"] => false,
      [" * v.#{env}.legato(:touching)", " * v.fm_#{env}.legato"] => false,
      [" * v.#{env}.legato", ".lp4(v.#{env} * 2000 + 200) * v.#{env}.legato"] => false,
    }.each do |(old, new), strikes|
      s = session
      run(s, "#{code.(old)}; bg :x")
      levels(s, 5)
      run(s, code.(new))
      levels(s, 5)
      l = levels(s, 4)
      strikes ? (expect(l.min).to be > -40, "#{old} to #{new}: #{l}") : (expect(l.max).to be < -100, "#{old} to #{new}: #{l}")
      envs = s.instance_variable_get(:@players).values.flat_map { |pl| pl.input.nodes.flat_map(&:graph) }.uniq.grep(MB::Sound::Notes::NoteEnvelope)
      envs.each { |e| expect(e.instance_variable_get(:@strikes).legato).to eq(e.legato_mode == true) }
    end
  end

  it 'plays touching notes as one long one, at acid\'s level then, in a take that doesn\'t say they strike' do
    heard = ->(line, **opts) {
      r = MB::Sound::Take::Replay.new(bpm: 120, bar_length: 1r, master_gain: 1, fade_in: nil, fade_out: nil, rng: nil, ends: 2r, midi_one_based: true, **opts) { |rp| rp.line(0r, [0r], line) }
      out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: 800)
      r.render(out, tail: 0)
      x = Numo::DFloat.cast(out.captured[0])
      Array.new(8) { |i| p = (x[(i * 24_000)...((i + 1) * 24_000)]**2).mean; 10 * Math.log10(p + 1e-12) }
    }
    clip = 'seq(C2, C2, E2, G2).n8.loop'
    ["track :a, L.inst.acid; bg :a, #{clip}", "bg :a, L.inst.acid.(#{clip})"].each do |line|
      was, now = heard.(line), heard.(line, touching_strikes: true)
      expect(was[6]).to be < was[0] - 15
      expect(now[6]).to be > now[0] - 3
      expect(was[0] - now[0]).to be_between(-4, 1.2)
    end
    env = "bg :a, #{clip}.synth(voices: 1) { |v| v.hz.saw * v.env(0.001, 0.1, 0, 0.01).legato }"
    expect(heard.(env)[3]).to be < -100
    # (turned off and on again as it plays, by a knob that writes outside
    # the Session's context)
    turned = "track(:a, #{clip}) { |c| c.synth(voices: 1) { |v| v.hz.saw * v.env(0.001, 0.1, 0, 0.01).legato } }; bg :a; " \
             "at_bar(1, beat: 3) { turn :'a/env/legato', false }; at_bar(2) { turn :'a/env/legato', true }"
    l = heard.(turned)
    expect(l[3]).to be > -40
    expect(l[6]).to be < -100
    expect(heard.(env, touching_strikes: true)[3]).to be > -40
  end
end
