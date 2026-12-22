RSpec.describe(MB::Sound::MIDI::Lock, :midi_transforms) do
  let(:transport) { MB::Sound::Sequence::Transport.new(bpm: 120) }
  let(:white) { MB::Sound::MIDI::Lock::WHITE }

  # A cents scale (5-limit-ish, not 12-TET): pelog-like steps
  let(:cents) { MB::Sound::Scale.new([0, 120.cents, 270.cents, 540.cents, 670.cents, 790.cents, 950.cents], root: 0) }

  def scales
    {
      5 => MB::Sound::Scale[:minor_pentatonic],
      6 => MB::Sound::Scale[:blues],
      7 => MB::Sound::Scale[:dorian],
      8 => MB::Sound::Scale[:diminished],
      12 => MB::Sound::Scale[:chromatic],
      cents: cents,
    }
  end

  def map(m, note, pos = 0r)
    m.map(note, pos, transport: transport)
  end

  describe described_class::Degrees do
    it 'puts scale notes on every white key and passing notes between, for every root, size, and layout' do
      (0..11).each do |root|
        scales.each do |size, base|
          sc = base.with_root(root)
          [:flow, :fit].each do |layout|
            m = described_class.new(sc, layout: layout)
            (36..95).each do |key|
              n = map(m, key)
              within = key % 12
              where = "#{sc} #{layout} key #{key}"
              if white.include?(within)
                expect(sc.include?(n)).to eq(true), where
                next
              end
              lo = map(m, key - 1)
              hi = map(m, key + 1)
              if n.nil?
                expect(hi - lo).to be <= 1, "#{where}: silent between #{lo} and #{hi}"
              else
                expect(n).to be > lo, where
                expect(n).to be < hi, where
                expect(n).to eq(hi - 1) if hi - lo >= 3 && (hi - lo) == (hi - lo).round
                expect(n).to eq((lo + hi) / 2r) if (hi - lo) != (hi - lo).round
              end
            end
          end
        end
      end
    end

    it 'flows one degree per white key from the root on middle C' do
      scales.each_value do |sc|
        m = described_class.new(sc.with_root(2), layout: :flow)
        notes = (48..84).select { |k| white.include?(k % 12) }.map { |k| map(m, k) }
        steps = notes.each_cons(2).map { |a, b| sc.with_root(2).degree(b)[0] - sc.with_root(2).degree(a)[0] }
        expect(steps.uniq).to eq([1])
        expect(map(m, 60) % 12).to eq(2)
      end
    end

    it 'fits the root on every C' do
      (0..11).each do |root|
        scales.each_value do |base|
          sc = base.with_root(root)
          m = described_class.new(sc, layout: :fit)
          [36, 48, 60, 72, 84].each do |c|
            expect(map(m, c) % sc.period).to eq(sc.root_class), "#{sc} at #{c}"
            expect(map(m, c + 12) - map(m, c)).to eq(sc.period)
          end
        end
      end
    end

    it 'silences or lowers black keys on request' do
      sc = MB::Sound::Scale[:major]
      expect(map(described_class.new(sc, black: :silent), 61)).to be_nil
      expect(map(described_class.new(sc, black: :lower), 61)).to eq(60)
      expect(map(described_class.new(sc), 61)).to eq(61)
    end

    it 'gives cents notes as pitch marks by default' do
      m = described_class.new(cents)
      expect(m.micro).to eq(:mark)
      e = m.event(MB::Sound::MIDI::Event.note_on(61), 0r, transport: transport)
      expect(e.note).to be_a(Integer)
      expect(e.note + e.pitch).to be_within(1e-9).of(map(m, 61))
      expect(e.bytes).not_to be_nil
    end

    it 'gives cents notes as fractional notes with micro: :note' do
      m = described_class.new(cents, micro: :note)
      e = m.event(MB::Sound::MIDI::Event.note_on(61), 0r, transport: transport)
      expect(e.note).to be_within(1e-9).of(map(m, 61))
      expect(e.note).not_to be_a(Integer)
      expect(e.pitch).to be_nil
      expect(m.to_s).to include('micro: :note')
    end

    it 'follows the session key at each note' do
      transport.key_change(MB::Sound::MusicalKey.new(root: 2, mode: :dorian), at: 1r)
      m = described_class.new(layout: :fit)
      expect(map(m, 60, 0r)).to eq(60)
      expect(map(m, 60, 1r)).to eq(62)
      expect(map(described_class.new(:lydian, layout: :fit), 65, 1r)).to eq(68) # (D lydian's 4th degree on the F key: G#)
    end
  end

  describe described_class::Chord do
    # (a merge has several roots: snap raised NoMethodError on it)
    it 'snaps merged clips, each given as written' do
      a = MB::Sound.seq(60, 61).n8
      b = MB::Sound.seq(72, 75).n8
      merged = a.stream.merge(b.stream)
      expect { merged.snap(MB::Sound.scale(:major, :c)) }.not_to raise_error
      expect(merged.source.inputs.map { |s| s.source.follow_key }).to eq([false, false])
    end

    it 'snaps to chord tones, extends above the voicing, avoids, and adds a bass' do
      ch = [60, 64, 67] # C major
      plain = described_class.new(from: ch)
      expect((55..76).map { |k| map(plain, k) % 12 }.uniq.sort).to eq([0, 4, 7])

      above = described_class.new(from: ch, extend: :above)
      expect((60..67).map { |k| map(above, k) % 12 }.uniq.sort).to eq([0, 4, 7])
      high = (68..90).map { |k| map(above, k) % 12 }.uniq.sort
      expect(high).to include(11, 2, 9)   # maj7, 9, 13 in C major
      expect(high).not_to include(5)      # natural 11 over a major third is avoided
      expect((68..90).map { |k| map(described_class.new(from: ch, extend: :above, avoid: false), k) % 12 }.uniq).to include(5)

      bass = described_class.new(from: ch, bass: :root_fifth)
      expect((40..59).map { |k| map(bass, k) % 12 }.uniq.sort).to eq([0, 7])
    end

    it 'reads chords from degrees per bar and from clips' do
      m = described_class.new(from: [1, 4])
      expect(map(m, 60, 0r) % 12).to eq(0)
      expect([0, 5, 9]).to include(map(m, 60, 1r) % 12)
      clip = MB::Sound::Sequence::Clip.new([60, 64, 67].map { |n| MB::Sound::Sequence::Event.new(start: 0r, length: 1r, value: n) } +
        [57, 60, 64].map { |n| MB::Sound::Sequence::Event.new(start: 1r, length: 1r, value: n) }, length: 2, loop: true)
      c = described_class.new(from: clip)
      expect(map(c, 69, 0r)).to eq(67)
      expect(map(c, 69, 1r)).to eq(69)
      expect(map(c, 69, 3r)).to eq(69)
    end
  end

  describe described_class::Style do
    it 'names the intents and prints back, with overrides' do
      expect(described_class.new(:play).to_s).to eq('lock(:play)')
      expect(described_class.new(:chord, extend: true).to_s).to eq('lock(:chord, extend: true)')
      expect { described_class.new(:plya) }.to raise_error(ArgumentError, /did you mean :play/)
      expect(described_class.new(:off).off?).to eq(true)
    end

    it 'follows a param style' do
      clip = MB::Sound::Sequence::Clip.new([MB::Sound::Sequence::Event.new(start: 0r, length: 1r, value: :mash, velocity: 1.0), MB::Sound::Sequence::Event.new(start: 1r, length: 1r, value: :along, velocity: 1.0)], length: 2, loop: true)
      s = described_class.new(clip)
      expect(s.map_note(61, 0r, transport: transport)).to be_nil
      expect(s.map_note(61, 1r, transport: transport)).to eq(60)
      expect(s.to_s).to start_with('lock(Clip')
    end
  end

  describe 'stream transforms' do
    it 'keep a held note mapped when the key changes under it' do
      transport.key_change(MB::Sound::MusicalKey.new(root: 2, mode: :dorian), at: 1/4r)
      s = list_stream(ev.note_on(60, time: 0r), ev.note_off(60, time: 1r))
      out = read_all(s.lock(:play, transport: transport))
      expect(out.map { |e| e.first(2) }).to eq([[:note_on, 60], [:note_off, 60]])
      expect_balanced(out)
    end

    it 'drop silent keys and their note-offs' do
      out = read_all(list_stream(ev.note_on(61, time: 0r), ev.note_off(61, time: 1/8r)).lock(:mash, transport: transport))
      expect(out).to eq([])
    end

    it 'print through recipes and graph documents' do
      g = MB::Sound.seq(60, 61, 62).n8.loop.notes.lock(:chord, from: [1, 4], bass: :root_fifth).degrees(:dorian, layout: :fit).snap.synth { |v| v.hz.saw * v.amp_env }
      text = g.to_ruby
      expect(text).to include('.lock(:chord, from: [1, 4], bass: :root_fifth).degrees(:dorian, layout: :fit).snap')
      g2 = MB::Sound::GraphIO.load(MB::Sound::GraphIO.dump(g, name: :lock_test))
      expect(g2.to_ruby).to eq(text)
    end
  end

  describe 'the session input lock' do
    let(:session) { MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 1, sleep: false), channels: 1, realtime: false, raise_errors: true, transport: transport) }
    after { session.close }

    it 'maps live notes at their positions, keeping held notes, logging what sounded' do
      mi = session.midi_in
      mi.input = list_stream(ev.note_on(61, time: 0r), ev.note_on(62, time: 0r), ev.note_off(62, time: 1/50r), ev.note_off(61, time: 1/50r))
      MB::Sound::Session.with_context(session: session) { MB::Sound.lock(:mash) }
      session.process_buffer(800)
      expect(mi.span.events.map(&:event).select(&:note_on?).map(&:note)).to eq([62]) # (C#: silent in C major)
      MB::Sound::Session.with_context(session: session) { MB::Sound.key(:d) }
      session.process_buffer(800)
      # (D in D major would be E now; the held note ends as it sounded)
      expect(mi.span.events.map(&:event).map { |e| [e.type, e.note] }).to eq([[:note_off, 62]])
      expect(session.midi_log.map { |row| row.last[1] }).to eq([62, 62])
    end
  end

  describe 'knob choices and the mode walk' do
    let(:session) { MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 1, sleep: false), channels: 1, realtime: false, raise_errors: true, transport: transport) }
    after { session.close }

    it 'chooses by zones with hysteresis' do
      c = MB::Sound::MIDI::Param::Choice.new(0.5, [:a, :b, :c, :d])
      seq = [0.0, 0.24, 0.26, 0.31, 0.49, 0.51, 0.55, 0.57, 0.4, 0.99, 0.74, 0.70, 0.68, 0.0]
      expect(seq.map { |x| c.index_at(x) }).to eq([0, 0, 0, 0, 1, 1, 1, 2, 1, 3, 3, 3, 2, 0])
    end

    it 'chooses from a knob in its own scale' do
      k = session.knob(:style, 100, range: 10..1000, curve: :exp)
      c = k.choose(:mash, :play, :along)
      expect(c.value_at(0r)).to eq(:play)
      expect(c.to_s).to eq('knob(:style).choose(:mash, :play, :along)')
    end

    it 'chooses from a cc along its curve, as a knob learned on that cc would' do
      choices = %i[a b c d e]
      spec = MB::Sound::GraphNode::Knob::Spec.new(name: :style_cc, default: 100, range: 100..8000, curve: :exp)
      picks = (0..127).map { |raw|
        cc = MB::Sound::MIDI::Param::CC.new(1, 100..8000, curve: :exp, default: raw)
        kn = session.knob(:"style_cc#{raw}", spec.value(raw / 127.0), range: 100..8000, curve: :exp)
        [MB::Sound::MIDI::Param::Choice.new(cc, choices).value_at(nil), kn.choose(*choices).value_at(0r)]
      }
      expect(picks.map(&:first)).to eq(picks.map(&:last))
      # (the old linear mapping chose :a for raw 0..81)
      expect(picks.map(&:first).tally).to eq(choices.zip([26, 25, 26, 25, 26]).to_h)
    end

    it 'walks the modes one degree at a time by brightness' do
      list = MB::Sound::MusicalKey::BRIGHTNESS.map { |m| MB::Sound::Scale[m].offsets }
      list.each_cons(2) { |a, b| expect((a - b).length).to eq(1) }
      expect(MB::Sound.modes(:dorian..:phrygian, by: 0.5).choices).to eq([:dorian, :minor, :phrygian])
      expect(MB::Sound.modes(:phrygian..:dorian, by: 0.5).choices).to eq([:phrygian, :minor, :dorian])
      expect(MB::Sound.modes(by: MB::Sound.cc(1)).to_s).to eq('modes(by: cc(1))')
    end

    it 'lets the session mode follow a knob' do
      k = session.knob(:dark, 0)
      MB::Sound::Session.with_context(session: session) {
        MB::Sound.key(:d)
        MB::Sound.mode(k)
      }
      m = described_class::Degrees.new(layout: :fit)
      expect(m.map(65, 0r, transport: transport)).to eq(68) # D lydian: G#
      session.turn(:dark, 1, smooth: 0)
      session.process_buffer(800)
      expect(m.map(65, 1/1000r, transport: transport)).to eq(67) # D locrian: G
      expect(MB::Sound::Session.with_context(session: session) { MB::Sound.key.to_s }).to eq('D modes(by: knob(:dark))')
    end
  end

  describe 'state machines (random walks with invariants)' do
    it 'Choice: every (choice, position) pair moves only out of the zone plus the margin' do
      n = 4
      h = MB::Sound::MIDI::Param::Choice::HYSTERESIS
      # The transition table: from choice i, position x gives i while x is
      # within zone i widened by the margin, else x's own zone
      table = ->(i, x) {
        raw = (x * n).floor.clamp(0, n - 1)
        x >= (i - h) / n && x < (i + 1 + h) / n ? i : raw
      }
      c = MB::Sound::MIDI::Param::Choice.new(0.5, (0...n).to_a)
      rng = Random.new(5)
      last = nil
      2000.times do
        x = rng.rand < 0.5 ? rng.rand : ((rng.rand(n + 1)) + (rng.rand - 0.5) * 0.2) / n # (near borders half the time)
        x = x.clamp(0.0, 1.0)
        got = c.index_at(x)
        expect(got).to eq(last.nil? ? (x * n).floor.clamp(0, n - 1) : table.(last, x))
        last = got
      end
    end

    it 'Live: balanced output through random styles, keys, and notes, note-offs ending what sounded' do
      live = described_class::Live.new(described_class::Style.new(:play))
      rng = Random.new(7)
      down = {}
      sounding = Hash.new(0)
      styles = [:mash, :play, :along, :chord]
      600.times do |i|
        pos = i / 16r
        case rng.rand(10)
        when 0 then live.style = described_class::Style.new(styles.sample(random: rng))
        when 1 then transport.key_change(MB::Sound::MusicalKey.new(root: rng.rand(12), mode: [:major, :dorian, :minor_pentatonic, :blues].sample(random: rng)), at: pos)
        else
          k = 48 + rng.rand(24)
          e = down[k] ? ev.note_off(k, time: pos) : ev.note_on(k, time: pos)
          down[k] ? down.delete(k) : (down[k] = true)
          live.process(e, pos, transport: transport).each do |o|
            o.note_on? ? sounding[o.note] += 1 : sounding[o.note] -= 1 if o.note?
            expect(sounding[o.note]).to be >= 0
          end
        end
      end
      down.keys.each { |k| live.process(ev.note_off(k, time: 100r), 100r, transport: transport).each { |o| sounding[o.note] -= 1 } }
      expect(sounding.values.uniq - [0]).to eq([])
      expect(live.holding?).to eq(false)
    end

    it 'Live: keeps each source\'s held notes, and #release forgets one source\'s' do
      live = described_class::Live.new(described_class::Style.new(:play))
      transport.key_change(MB::Sound::MusicalKey.new(root: 2, mode: :dorian), at: 0r)
      wire_on = live.process(ev.note_on(60, time: 0r), 0r, transport: transport, source: :wire)
      input_on = live.process(ev.note_on(60, time: 0r), 0r, transport: transport, source: :input)
      expect(wire_on.map(&:note)).to eq(input_on.map(&:note))
      expect(wire_on.map(&:note)).not_to eq([60]) # (mapped into D dorian)

      live.release(:wire)
      expect(live.holding?).to eq(true)
      off = live.process(ev.note_off(60, time: 1r), 1r, transport: transport, source: :input)
      expect(off.map { |e| [e.type, e.note] }).to eq([[:note_off, input_on[0].note]])
      expect(live.holding?).to eq(false)
    end
  end
end
