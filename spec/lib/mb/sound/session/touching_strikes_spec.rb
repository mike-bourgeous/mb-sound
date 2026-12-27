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

  def line = 'seq(D2, D2, F2, A1).n8.legato(1).loop'

  it 'keeps his acid line going, and a slid one falling as one note' do
    s = session
    run(s, "track :acid, #{line}, L.inst.acid; bg :acid")
    l = levels(s, 36)
    expect(l.min).to be > l.max - 3 # (it was -94 dB after nine seconds)

    s = session
    run(s, "track :acid, #{line.sub('legato(1)', 'legato(1.1)')}, L.inst.acid; bg :acid")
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
    over = line.sub('legato(1)', 'legato(1.1)')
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

  describe 'what was saved before' do
    let(:first) { io::FORMATS.key(:touching_strikes) }
    let(:patch) { "synth(midi, voices: 1) { |v| v.hz.saw.lp4(2 ** v.acid_env(decay: 0.3) * 300) * v.env(0.001, 0.05, 0.0, 0.01).legato }\n" }

    def graph(version)
      io.load("graph #{version}, name: \"s\"\ninputs :midi\n#{patch}", inputs: { midi: MB::Sound.module_eval(line).notes })
    end

    it 'holds through touching notes, and saves again saying so' do
      now, old = graph(first), graph(first - 1)
      env = ->(g) { g.graph.grep(MB::Sound::Envelope).map(&:legato_mode).uniq }
      expect(env.(now)).to eq([true])
      expect(env.(old)).to eq([:touching])
      expect(old.to_ruby).to include('acid_env(decay: 0.3).legato(:touching)', '0.01).legato(:touching)')
      expect(now.to_ruby).to include('acid_env(decay: 0.3) * 300', '0.01).legato')
      expect(now.to_ruby).not_to include('touching')
    end

    # Levels in dB of each quarter second, recorded from retyped-line-1
    # ce31a60d4 (format 48): notes that touch were one, and acid was 1.1 dB
    # louder.
    it "keeps acid's touching notes and level in an older set, also saved again and updated" do
      was = [-14.45, -15.58, -13.01, -14.99, -19.35, -21.8, -21.93, -24.49]
      set = ->(format) { "graph #{format}, name: \"s\", kind: :set\nbpm 120\nline = seq(C2, C2, !E2, G2, key: :c).n8.legato(1).loop\ntrack :lead, L.inst.acid\nscene :a, lead: line\n" }
      heard = ->(text) {
        s = session(master_gain: 1)
        MB::Sound::Session.with_context(session: s) { io.load(text, session: s); MB::Sound.go(:a, at: :now) }
        [levels(s, 8), s]
      }
      far = ->(l) { l.zip(was).map { |a, b| (a - b).abs }.max }
      [46, 48].each do |format|
        l, s = heard.(set.(format))
        expect(far.(l)).to be < 0.05, "format #{format}: #{l}"
        again = io.dump(s.arrangement, name: 's')
        expect(again).to match(/^track :lead, lead, L\.inst\.acid\.with\(.*env: { legato: :touching }/)
        expect(far.(heard.(again).first)).to be < 0.05, again
      end
      expect(far.(heard.(set.(io::FORMAT)).first)).to be > 5

      # (a snapshot's true meant that too)
      snapped = set.(48).sub("scene :a", "snap :one, \"lead/env/legato\" => true, \"lead/diode/cutoff/acid_env/legato\" => true\nscene :a")
      s = heard.(snapped).last
      run(s, 'recall :one')
      levels(s, 1)
      expect([mode(s, :'lead/env/legato'), mode(s, :'lead/diode/cutoff/acid_env/legato')]).to eq(%i[touching touching])

      # (one that had its volume strike has the level of then)
      l, s = heard.(set.(48).sub('L.inst.acid', 'L.inst.acid.with(env: { legato: false })'))
      expect(l[0]).to be_within(0.05).of(was[0])
      expect(io.dump(s.arrangement, name: 's')).to match(/env: { legato: false }.*acid_env: { legato: :touching }/)

      # (written into the `with` alone it would change the level too)
      _, s = heard.(set.(io::FORMAT))
      run(s, 'turn :"lead/env/legato", :touching')
      levels(s, 1)
      expect(run(s, 'update! :lead')).to include('nothing written').and include('stays an edit')
      expect(io.dump(s.arrangement, name: 's')).to match(%r{^knob :"lead/env/legato", :touching.*written: true})
    end

    it 'has its knob lines, scenes, and library settings turned to the new words' do
      s = session
      run(s, "track(:x, #{line}) { |c| c.synth(voices: 1) { |v| v.hz.saw * v.env(0.001, 0.05, 0.5, 0.01) } }; track :y, #{line}, L.inst.sync_lead.with(env: { legato: true }); bg :x; bg :y")
      levels(s, 1)
      run(s, 'turn :"x/env/legato", true')
      levels(s, 1)
      text = io.dump(s.arrangement, name: 'set')
      expect(text).to match(%r{knob :"x/env/legato", true, range: \[false, true, :touching\]})
      text += "scene(:off, x: :keep) { turn :\"x/env/legato\", false }\nscene(:on, x: :keep) { turn :\"x/env/legato\", true }\n"
      was = text.sub(/^graph \d+/, "graph #{first - 1}").gsub('[false, true, :touching]', '[false, true]')

      b = session
      run(b, 'nil')
      io.load(was, session: b)
      run(b, 'bg :x; bg :y')
      levels(b, 1)
      expect(mode(b, :'x/env/legato')).to eq(:touching)
      expect(mode(b, :'y/env/legato')).to eq(:touching)
      { off: false, on: :touching }.each do |scene, has|
        run(b, "launch #{scene.inspect}, on: :now")
        levels(b, 1)
        expect(mode(b, :'x/env/legato')).to eq(has)
      end

      c = session
      io.load(text, session: c)
      run(c, 'bg :x; bg :y')
      levels(c, 1)
      expect(mode(c, :'x/env/legato')).to eq(true)
      expect(mode(c, :'y/env/legato')).to eq(true)
    end

    it 'is kept in statements copied out of an older library file' do
      f = MB::Sound::Library::FileLoader
      up = ->(line) { f.upgrade("library 8\n#{line}\n", 8).lines.last.chomp }
      expect(up.('x = v.env(0, 1, 0, 1).legato * 2')).to eq('x = v.env(0, 1, 0, 1).legato(:touching) * 2')
      expect(up.('v.env.legato()')).to eq('v.env.legato(:touching)')
      expect(up.('v.acid_env(decay: 2) * 3')).to eq('v.acid_env(decay: 2).legato(:touching) * 3')
      expect(up.('v.env(0, 1, legato: true)')).to eq('v.env(0, 1, legato: :touching)')
      expect(up.('v.acid_env decay: 0.3')).to eq('v.acid_env(decay: 0.3).legato(:touching)')
      expect(up.('v.acid_env * 3')).to eq('v.acid_env.legato(:touching) * 3')
      # (with what earlier formats changed at the same place)
      up6 = ->(line) { f.upgrade("library 6\n#{line}\n", 6).lines.last.chomp }
      expect(up6.('s.lp4(300, drive: 2, resonance: v.acid_env(decay: 1))')).to eq('s.lp4(300, drive: 2, resonance: v.acid_env(decay: 1).legato(:touching), drive_mode: :input)')
      expect(up6.('s.lp4(300, drive: v.env(0, 1, 0, 1).legato)')).to eq('s.lp4(300, drive: v.env(0, 1, 0, 1).legato(:touching), drive_mode: :input)')
      expect(up.('v.env(0, 1, :legato => true)')).to eq('v.env(0, 1, :legato => :touching)')
      expect(up.('v.filt_env legato: true')).to eq('v.filt_env legato: :touching')
      expect(up.('v.env.legato(true) * 2')).to eq('v.env.legato(:touching) * 2')
      expect(up.('L.inst.sync_lead.with(glide: { legato: true }, env: { legato: true })')).to eq('L.inst.sync_lead.with(glide: { legato: true }, env: { legato: :touching })')
      same = 'clip :a, seq(C3).n8.legato(0.5); v.hz.glide(1, legato: true); v.trigger(legato: true); v.env.legato(false)'
      expect(up.(same)).to eq(same)
      expect(f.upgrade("library 9\nv.env.legato\n", 9)).to include('v.env.legato' "\n")
    end
  end
end
