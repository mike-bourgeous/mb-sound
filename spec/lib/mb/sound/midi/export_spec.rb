require 'midilib'

RSpec.describe(MB::Sound::MIDI::Export) do
  let(:ppqn) { 960 }

  # The midilib Sequence of the file at +path+.
  def read_seq(path)
    seq = ::MIDI::Sequence.new
    File.open(path, 'rb') { |f| seq.read(f) }
    seq
  end

  # [tick, class name, bytes] of a midilib track's events (meta events
  # by type).
  def rows_of(track)
    track.events.map { |e| [e.time_from_start, e.class.name.split('::').last, e.data_as_bytes] }
  end

  # [start, length, value, velocity] of a clip's events.
  def notes_of(clip)
    clip.events.map { |e| [e.start, e.length, e.value, e.velocity] }
  end

  # The notes of a clip as MIDI writes them: velocities as 1..127.
  def midi_notes(clip)
    notes_of(clip).map { |s, l, v, vel| [s, l, v, MB::M.clamp((vel * 127).round, 1, 127)] }
  end

  def imported_notes(path, **options)
    notes_of(MB::Sound.midi_clip(path, **options)).map { |s, l, v, vel| [s, l, v, (vel * 127).round] }
  end

  describe 'clips' do
    it 'writes notes, rests, chords, and velocities that midi_clip reads back exactly' do
      riff = MB::Sound.seq(MB::Sound::A2, MB::Sound::Rest, [MB::Sound::C3, MB::Sound::E3], MB::Sound::G3.n8, MB::Sound::Tie, MB::Sound::A3).n16.vel(0.6).loop
      path = tmp_path('riff.mid')
      r = riff.save_midi(path)
      expect(r.tracks).to eq([['riff', 1, 5]])
      expect(r.length).to eq(riff.length)
      expect(r.to_s).to include('wrote', 'riff (ch 1): 5 notes')

      expect(imported_notes(path, bars: 1)).to eq(midi_notes(riff))
      seq = read_seq(path)
      expect(seq.ppqn).to eq(960)
      expect(seq.tracks.map(&:name)).to eq(%w[Conductor riff])
      tempo = seq.tracks[0].events.grep(::MIDI::Tempo).first
      expect(tempo.tempo).to eq(500_000) # (120 BPM, the session's)
      sig = seq.tracks[0].events.grep(::MIDI::TimeSig).first
      expect([sig.numerator, sig.denominator]).to eq([4, 2])
      # (the track ends where the loop does)
      expect(seq.tracks[1].events.last.time_from_start).to eq(riff.length * 4 * ppqn)
    end

    it 'writes accents as velocity and slides as the overlap midi_clip reads as a slide' do
      riff = MB::Sound.seq(MB::Sound::A1, ~MB::Sound::A2, MB::Sound::C2, !MB::Sound::E2, MB::Sound::G1).n16.loop
      path = tmp_path('acid.mid')
      riff.save_midi(path)
      back = MB::Sound.midi_clip(path, bars: 1)
      expect(back.events.map(&:value)).to eq([33, 45, 36, 40, 31])
      expect(back.events.map { |e| e.slid ? true : false }).to eq([false, true, false, false, false])
      expect(back.events.map { |e| (e.velocity * 127).round }).to eq([95, 95, 95, 127, 95])
      # A slid note's length is its overlap into the next, to the nearest tick
      expect(back.events[1].length).to eq(Rational((240 * MB::Sound::Sequence::Seq::SLIDE_LEGATO).round, 3840))
    end

    it 'writes a flam as a grace note before the hit, which stays on its step' do
      MB::Sound.bpm(120)
      beat = MB::Sound.seq(MB::Sound::D2, MB::Sound::D2.flam, MB::Sound::D2.flam(0.03)).n4.loop
      path = tmp_path('flams.mid')
      r = beat.save_midi(path)
      expect(r.tracks[0][2]).to eq(5)
      back = MB::Sound.midi_clip(path, bars: 1)
      grace = Rational((MB::Sound::Drums::Machine::DEFAULT_FLAM * 0.5 * 3840).round, 3840)
      starts = back.events.map(&:start)
      expect(starts).to eq([0r, 1/4r - grace, 1/4r, 1/2r - Rational((0.03 * 0.5 * 3840).round, 3840), 1/2r])
      expect(back.events.map { |e| (e.velocity * 127).round }).to eq([95, 57, 95, 57, 95])
    end

    it 'writes pitch marks as bends at a range of 24 set by RPN 0, giving the next note its bend back' do
      clip = MB::Sound.events([0r, 1/4r, 48, 0.8, { pitch: 7 }], [1/4r, 1/4r, 50, 0.8], [1/2r, 1/4r, 52, 0.8, { pitch: -12 }], length: 1r, loop: true)
      path = tmp_path('marks.mid')
      clip.save_midi(path)
      rows = rows_of(read_seq(path).tracks[1]).reject { |_, k, _| k == 'MetaEvent' }
      cc = rows.select { |_, k, _| k == 'Controller' }.map { |t, _, b| [t, b[1], b[2]] }
      expect(cc).to eq([[0, 101, 0], [0, 100, 0], [0, 6, 24], [0, 38, 0], [0, 101, 127], [0, 100, 127]])
      bends = rows.select { |_, k, _| k == 'PitchBend' }.map { |t, _, b| [t, b[1] | (b[2] << 7)] }
      up = MB::Sound::MIDI::Event.bend_raw(7 / 24.0)
      down = MB::Sound::MIDI::Event.bend_raw(-12 / 24.0)
      expect(bends).to eq([[0, up], [960, 8192], [1920, down]])
      # Each bend comes just before its note-on
      ons = rows.each_index.select { |i| rows[i][1] == 'NoteOn' && rows[i][2][2] > 0 }
      expect(ons.map { |i| rows[i - 1][1] }).to all(eq('PitchBend'))

      back = MB::Sound.midi_clip(path, bars: 1)
      expect(back.events.map(&:value)).to eq([48, 50, 52])
      lane = back.controls.find { |l| l.name == :bend }
      expect(lane.range).to eq(24)
    end

    it 'writes controller lanes, and channel and drums options' do
      clip = MB::Sound.events([0r, 1/2r, 60, 0.5], length: 1r, loop: true, controls: { cc1: [[0r, 0.0], [1/4r, 0.5], [1/2r, 1.0]] })
      path = tmp_path('cc.mid')
      r = clip.save_midi(path, channel: 3)
      expect(r.tracks[0][1]).to eq(3)
      back = MB::Sound.midi_clip(path, bars: 1)
      lane = back.controls.find { |l| l.name == :cc1 }
      expect(lane.points.map { |p, v| [p, (v * 127).round] }).to eq([[0r, 0], [1/4r, 64], [1/2r, 127]])
      expect(MB::Sound.midi_tracks(path).to_a[1].channels).to eq([3])

      drums = tmp_path('drums.mid')
      expect(clip.save_midi(drums, drums: true).tracks[0][1]).to eq(10)
      expect { clip.save_midi(drums) }.to raise_error(MB::Sound::IOMethods::FileExists, /overwrite: true/)
      expect(clip.save_midi(drums, overwrite: true, bpm: 90).tracks[0][1]).to eq(1)
      expect(read_seq(drums).tracks[0].events.grep(::MIDI::Tempo).first.tempo).to eq((60_000_000r / 90).round)
      expect { clip.save_midi(tmp_path('x.wav')) }.to raise_error(ArgumentError, /not a MIDI file name/)
    end

    it 'saves cycles or bars of a loop, generators making each cycle anew' do
      gen = MB::Sound.seq(MB::Sound::C3, MB::Sound::E3, MB::Sound::G3, MB::Sound::B3).n8.loop.permute(vary: true, seed: 3)
      path = tmp_path('gen.mid')
      r = gen.save_midi(path, cycles: 3)
      expect(r.length).to eq(3 * gen.length)
      expected = (0...3).flat_map { |c| gen.events_for(c).map { |e| [e.start + c * gen.length, e.length, e.value, 95] } }
      expect(imported_notes(path, bars: 2).first(12)).to eq(expected.sort_by(&:first))
      expect(imported_notes(path, bars: 2).map(&:first).uniq.length).to eq(12)

      path2 = tmp_path('bars.mid')
      expect(gen.save_midi(path2, bars: 2).length).to eq(2r)
      expect(gen.save_midi(tmp_path('dur.mid'), bars: 3.n4).length).to eq(3/4r)
      expect { gen.save_midi(tmp_path('both.mid'), bars: 1, cycles: 1) }.to raise_error(ArgumentError, /not both/)
    end

    it 'writes a grid on channel 10 that midi_kit reads back row by row' do
      kit = MB::Sound.grid(16, kick: 'x...x...', snare: '....x...', closed_hat: 'x.x.X.x.').loop
      path = tmp_path('beat.mid')
      r = kit.save_midi(path)
      expect(r.tracks).to eq([['beat', 10, 7]])
      back = MB::Sound.midi_kit(path, bars: 1)
      kit.rows.each do |name, clip|
        expect(back[name].events.map(&:start)).to eq(clip.events.map(&:start)), name.to_s
      end
      # A grid row on its own is drums too
      expect(kit[:snare].save_midi(tmp_path('snare.mid')).tracks[0][1]).to eq(10)
    end

    it 'saves a stream through its transforms without reading the one given' do
      riff = MB::Sound.seq(MB::Sound::C4, MB::Sound::Rest, MB::Sound::Rest, MB::Sound::Rest).n8.loop
      stream = riff.stream.echo(1.n8, 2, velocity: 0.5)
      reader = stream.reader
      path = tmp_path('echo.mid')
      stream.save_midi(path)
      expect(reader.cursor).to eq(0)
      back = MB::Sound.midi_clip(path, bars: 1)
      expect(back.events.map(&:start)).to eq([0r, 1/8r, 1/4r])
      expect(back.events.map(&:value)).to eq([60, 60, 60])

      notes = riff.notes
      expect(notes.save_midi(tmp_path('notes.mid')).tracks[0][2]).to eq(1)
      merged = MB::Sound::MIDI::Stream.new(MIDIListSource.new(MB::Sound::MIDI::Event.note_on(60)))
      expect { merged.save_midi(tmp_path('live.mid')) }.to raise_error(ArgumentError, /can't be saved.*clip.save_midi/)
    end
  end

  # Random clips with marks, chords, ties, feel, and generators, saved and
  # read back through midi_clip: the notes come back at their positions
  # and lengths (to the nearest tick), with their velocities (to MIDI's
  # 1..127), cut where MIDI can't hold them (a key struck again, the
  # window's end).  FUZZ=N runs N clips, FUZZ_SEED=n one.
  describe 'round trip sweep' do
    def random_clip(rng)
      notes = [MB::Sound::C3, MB::Sound::D3, MB::Sound::E3, MB::Sound::G3, MB::Sound::A3, MB::Sound::C4]
      steps = Array.new(rng.rand(3..12)) do
        case rng.rand(10)
        when 0 then MB::Sound::Rest
        when 1 then MB::Sound::Tie
        when 2 then notes.sample(2, random: rng)
        when 3 then ~notes.sample(random: rng)
        when 4 then !notes.sample(random: rng)
        when 5 then notes.sample(random: rng).pitch(rng.rand(-12..12)) rescue notes.sample(random: rng)
        else notes.sample(random: rng)
        end
      end
      steps[0] = notes[0] if steps[0].equal?(MB::Sound::Tie)
      clip = MB::Sound.seq(*steps).public_send(%i[n8 n16 n12].sample(random: rng))
      clip = clip.vel(rng.rand(0.2..1.0).round(2)) if rng.rand(2) == 0
      clip = clip.loop
      clip = clip.humanize(1.n64, velocity: 0.2, seed: rng.rand(1000), vary: true) if rng.rand(3) == 0
      clip = clip.permute(seed: rng.rand(1000), vary: true) if rng.rand(3) == 0
      clip
    end

    # What midi_clip should read back: [start, length, value, velocity]
    # in ticks' whole notes.
    def expected(clip, cycles)
      len = clip.length * cycles
      t = ->(x) { Rational((x * 3840).round, 3840) }
      evs = (0..cycles).flat_map { |c|
        clip.events_for(c).map { |e| [[t.(e.start + c * clip.length), 0r].max, t.(e.start + c * clip.length + e.length), e.value.to_i, MB::M.clamp((e.velocity * 127).round, 1, 127)] }
      }.select { |s, _, _, _| s < t.(len) }
      evs.sort_by!.with_index { |(s, *), i| [s, i] }
      evs.each_with_index.map { |(s, e, v, vel), i|
        again = evs[(i + 1)..].find { |s2, _, v2, _| v2 == v && s2 >= s }
        e = [e, again[0]].min if again && again[0] < e
        e = [e, t.(len)].min
        [s, e - s, v, vel]
      }.sort
    end

    it 'gives back the notes of random clips' do
      count = ENV['FUZZ'] ? ENV['FUZZ'].to_i : 24
      seeds = ENV['FUZZ_SEED'] ? [ENV['FUZZ_SEED'].to_i] : (1..count).to_a
      seeds.each do |seed|
        rng = Random.new(seed)
        clip = random_clip(rng)
        cycles = rng.rand(1..2)
        path = tmp_path("sweep_#{seed}.mid")
        clip.save_midi(path, cycles: cycles)
        bars = clip.length * cycles
        # (no flams here; the window is the saved length)
        window = MB::Sound.midi_clip(path, bars: bars.ceil, loop: false).events.select { |e| e.start < bars }
        got = window.map { |e| [e.start, [e.length, bars - e.start].min, e.value, (e.velocity * 127).round] }.sort
        want = expected(clip, cycles)
        expect(got).to eq(want), "seed #{seed} (FUZZ_SEED=#{seed}): #{clip}, #{cycles} cycles\n  got  #{got}\n  want #{want}"
      end
    end
  end
end
