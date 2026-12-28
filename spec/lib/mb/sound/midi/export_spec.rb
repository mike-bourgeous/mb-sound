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
    clip.events.map { |e| [e.start, e.sounds, e.value, e.velocity] }
  end

  # The notes of a clip as MIDI writes them: velocities as 1..127.
  def midi_notes(clip)
    notes_of(clip).map { |s, l, v, vel| [s, l, v, MB::M.clamp((vel * 127).round, 1, 127)] }
  end

  def imported_notes(path, **options)
    notes_of(MB::Sound.midi_clip(path, **options)).map { |s, l, v, vel| [s, l, v, (vel * 127).round] }
  end

  # (it raised NoMethodError at the merge, which has several roots)
  it 'finds no single root source for merged streams' do
    a = MB::Sound.seq(60).stream
    expect(MB::Sound::MIDI::Export::Recorder.root_source(a.transpose(1))).to equal(a.source)
    expect(MB::Sound::MIDI::Export::Recorder.root_source(a.merge(MB::Sound.seq(62).stream).transpose(1))).to be_nil
  end

  it 'takes merged grid rows for drums' do
    kick, hat = MB::Sound.grid(16, kick: 'x...', hat: '..x.').rows.values.map(&:stream)
    rec = MB::Sound::MIDI::Export::Recorder
    expect(rec.drums?([], [kick])).to eq(true)
    expect(rec.drums?([], [kick.merge(hat).vel(0.5)])).to eq(true)
    expect(rec.drums?([], [MB::Sound.seq(60).stream.merge(MB::Sound.seq(62).stream)])).to eq(false)
  end

  describe 'clips' do
    it 'writes notes, rests, chords, and velocities that midi_clip reads back exactly' do
      riff = MB::Sound.seq(MB::Sound::A2, MB::Sound::Rest, [MB::Sound::C3, MB::Sound::E3], MB::Sound::G3.n8, MB::Sound::Tie, MB::Sound::A3).n16.legato(1).vel(0.6).loop
      path = tmp_path('riff.mid')
      r = riff.save_midi(path)
      expect(r.tracks).to eq([['riff', 1, 5]])
      expect(r.length).to eq(riff.length)
      expect(r.to_s).to include('wrote', 'riff (ch 1): 5 notes')

      expect(imported_notes(path, bars: 1)).to eq(midi_notes(riff))
      # (as they sound: a written note a hundredth short, to the tick)
      MB::Sound.seq(MB::Sound::A2).n4.save_midi(tmp_path('short.mid'))
      expect(imported_notes(tmp_path('short.mid'), bars: 1)).to eq([[0r, 950/3840r, 45, 95]])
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
      gen = MB::Sound.seq(MB::Sound::C3, MB::Sound::E3, MB::Sound::G3, MB::Sound::B3).n8.legato(1).loop.permute(vary: true, seed: 3)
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

    # The brief's guess, `L.gen.acid_bass.save_midi('acid.mid', bars: 8)`:
    # generator entries save what they make
    it 'saves what a library generator makes, beats on channel 10' do
      r = MB::Sound::L.gen.acid_rhythm.save_midi(tmp_path('acid.mid'), bars: 2)
      expect(r.tracks.map { |n, ch, _| [n, ch] }).to eq([['acid_rhythm', 1]])
      expect(r.length).to eq(2r)
      expect(MB::Sound::L.gen.house.save_midi(tmp_path('house.mid'), bars: 1).tracks[0][1]).to eq(10)
      expect(MB::Sound.save_midi(tmp_path('acid2.mid'), MB::Sound::L.gen.acid_rhythm).tracks[0][0]).to eq('acid_rhythm')
      expect { MB::Sound::L.fx.reverb.hall.save_midi(tmp_path('fx.mid')) }.to raise_error(ArgumentError, /is an? effect: save_midi saves what a generator makes/)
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

  describe 'songs' do
    # A track whose patch only reads its clip's notes (cheap to render).
    def number_track(set, name)
      set.track(name) { |c| c.notes.number * 0 }
    end

    it 'writes what each track played, launched partway through buffers, with tempo and meter changes' do
      path = tmp_path('song.mid')
      lead = MB::Sound.seq(MB::Sound::C4, MB::Sound::D4, MB::Sound::E4).n8
      r = MB::Sound.save_midi(path, bars: 4) do
        MB::Sound.bpm(123)
        set = MB::Sound::Session.current.arrangement
        number_track(set, :bass)
        number_track(set, :lead)
        MB::Sound.bg(:bass, MB::Sound.seq(MB::Sound::A1, MB::Sound::E2).n4.loop)
        MB::Sound.bg(:pad, MB::Sound.noise.at(0.01))
        MB::Sound.at_bar(1, beat: 2) { MB::Sound.bg(:lead, lead) }
        MB::Sound.at_bar(3) { MB::Sound.tempo(150) }
        MB::Sound.meter(3, 4, at: MB::Sound.bar(4))
      end
      expect(r.skipped).to include(['pad', a_string_including('no MIDI notes')])
      seq = read_seq(path)
      expect(seq.tracks.map(&:name)).to eq(%w[Conductor bass lead])
      tempos = seq.tracks[0].events.grep(::MIDI::Tempo).map { |e| [e.time_from_start, e.tempo] }
      expect(tempos).to eq([[0, (60_000_000r / 123).round], [2 * 3840, 400_000]])
      sigs = seq.tracks[0].events.grep(::MIDI::TimeSig).map { |e| [e.time_from_start, e.numerator] }
      expect(sigs).to eq([[0, 4], [3 * 3840, 3]])

      lead_back = MB::Sound.midi_clip(path, track: 'lead', bars: 4, loop: false)
      expect(lead_back.events.map { |e| [e.start, e.value] }).to eq([[1/4r, 60], [3/8r, 62], [1/2r, 64]])
      bass_back = MB::Sound.midi_clip(path, track: 'bass', bars: 4, loop: false)
      expect(bass_back.events.first(3).map { |e| [e.start, e.value] }).to eq([[0r, 33], [1/4r, 40], [1/2r, 33]])
      expect(MB::Sound.midi_tracks(path).to_a.map(&:channels)).to eq([[], [1], [2]])
    end

    # A set with a looping flow: :a one bar, then :b two bars and back.
    def looping_set
      set = MB::Sound::Session.current.arrangement
      number_track(set, :x)
      number_track(set, :y)
      set.scene(:a, x: MB::Sound.seq(MB::Sound::C4).n4.loop)
      set.scene(:b, x: MB::Sound.seq(MB::Sound::E4, MB::Sound::G4).n4.loop, y: MB::Sound.seq(MB::Sound::C2).n2.legato(1).loop)
      set
    end

    def markers(path)
      read_seq(path).tracks[0].events.grep(::MIDI::Marker).map { |e| [e.time_from_start, e.data.pack('C*')] }
    end

    it 'plays a looping flow once through, to where it first goes back, with a marker per section' do
      path = tmp_path('flow.mid')
      r = MB::Sound.save_midi(path) do
        looping_set
        MB::Sound.flow(on: :now) { a 1; label :top; b 2; goto :top }
      end
      expect(r.length).to eq(3r)
      expect(markers(path)).to eq([[0, 'a'], [3840, 'b']])
      x = MB::Sound.midi_clip(path, track: 'x', bars: 3, loop: false)
      expect(x.events.map { |e| [e.start, e.value] }).to eq(
        [0r, 1/4r, 1/2r, 3/4r].map { |t| [t, 60] } + (0...8).map { |i| [1 + i * 1/4r, i.even? ? 64 : 67] }
      )
      y = MB::Sound.midi_clip(path, track: 'y', bars: 3, loop: false)
      expect(y.events.map { |e| [e.start, e.length] }).to eq([[1r, 1/2r], [3/2r, 1/2r], [2r, 1/2r], [5/2r, 1/2r]])

      # bars: plays on through the loop, laid out after it
      r = MB::Sound.save_midi(tmp_path('flow5.mid'), bars: 5) do
        looping_set
        MB::Sound.flow(on: :now) { a 1; label :top; b 2; goto :top }
      end
      expect(r.length).to eq(5r)
      expect(markers(tmp_path('flow5.mid'))).to eq([[0, 'a'], [3840, 'b'], [3 * 3840, 'b 2']])
      x = MB::Sound.midi_clip(tmp_path('flow5.mid'), track: 'x', bars: 5, loop: false)
      expect(x.events.length).to eq(4 + 16)
    end

    it 'saves one pass of a section, and the current set without a block' do
      path = tmp_path('b.mid')
      r = MB::Sound.save_midi(path, :b) do
        looping_set
        MB::Sound.flow(on: :now) { a 1; b 2; a 1 }
      end
      expect(r.length).to eq(2r)
      expect(markers(path)).to eq([[0, 'b']])
      expect(MB::Sound.midi_clip(path, track: 'x', bars: 2).events.first(2).map(&:value)).to eq([64, 67])

      s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), transport: MB::Sound::Sequence::Transport.new(bpm: 120),
                                 realtime: false, raise_errors: true)
      begin
        MB::Sound::Session.with_context(session: s) do
          set = looping_set
          # (a track reading a sound file: the set goes to the render as a
          # bundle holding a copy, since documents read only their own files)
          sample = MB::Sound::Sample[File.expand_path('spec/test_data/arp_a7.flac')]
          set.track(:smp) { |c| c.sampler(sample) }
          set.scene(:b, x: MB::Sound.seq(MB::Sound::E4, MB::Sound::G4).n4.loop, y: MB::Sound.seq(MB::Sound::C2).n2.loop, smp: MB::Sound.seq(MB::Sound::C4).n2.loop)
          MB::Sound.flow(play: false) { a 1; b 1 }
          r = MB::Sound.save_midi(tmp_path('set.mid'))
        end
        expect(r.tracks.map(&:first)).to eq(%w[x y smp])
        expect(r.length).to eq(2r)
        expect(s.players).to be_empty
      ensure
        s.close
      end
      expect { MB::Sound.save_midi(tmp_path('none.mid')) }.to raise_error(ArgumentError, /no flow to play/)
    end

    it 'writes a tempo ramp as a tempo per cell' do
      path = tmp_path('ramp.mid')
      MB::Sound.save_midi(path, bars: 3) do
        MB::Sound.bpm(100)
        number_track(MB::Sound::Session.current.arrangement, :x)
        MB::Sound.bg(:x, MB::Sound.seq(MB::Sound::C4).n4.loop)
        MB::Sound.tempo(140, over: 1.bars, at: MB::Sound.bar(2))
      end
      tempos = read_seq(path).tracks[0].events.grep(::MIDI::Tempo).map { |e| [e.time_from_start, 60_000_000.0 / e.tempo] }
      expect(tempos.first).to eq([0, 100.0])
      ramp = tempos.select { |t, _| t > 3840 && t < 7680 }
      expect(ramp.length).to be > 10
      expect(ramp.map(&:last)).to eq(ramp.map(&:last).sort)
      expect(tempos.last[1]).to be_within(0.01).of(140)
      # Notes stay on their beats through the ramp
      x = MB::Sound.midi_clip(path, track: 'x', bars: 3, loop: false)
      expect(x.events.map(&:start)).to eq((0...12).map { |i| i * 1/4r })
    end
  end

  describe 'takes' do
    let(:session) do
      MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), transport: MB::Sound::Sequence::Transport.new(bpm: 120),
                             realtime: false, raise_errors: true)
    end
    after { session.close }

    it "writes a take's MIDI log at its timeline positions, as played" do
      ev = MB::Sound::MIDI::Event
      played = [[60, 2.1r, 2.35r], [64, 2.6r, 2.9r], [67, 3.3r, 4.5r]]
      events = played.flat_map { |n, on, off| [ev.parse([0x90, n, 90], time: on), ev.parse([0x80, n, 64], time: off)] }
      events << ev.parse([0xb1, 74, 30], time: 3r)
      session.midi_in.input = MB::Sound::MIDI::Stream.new(MIDIListSource.new(*events))
      session.advance_idle = true
      t = MB::Sound::Take.new(session: session)
      300.times { session.process_buffer }
      path = tmp_path('take.mid')
      r = t.save_midi(path)
      expect(r.tracks).to eq([['MIDI in', 1, 3]])
      expect(r.length).to eq(3r) # (the bar line after the last event)
      back = MB::Sound.midi_clip(path, bars: 3, loop: false)
      # 120 BPM: half a whole note per second
      expect(back.events.map { |e| [e.start, e.length, e.value, (e.velocity * 127).round] }).to eq(
        played.map { |n, on, off| [on / 2, (off - on) / 2, n, 90] }
      )
      rows = rows_of(read_seq(path).tracks[1]).select { |_, k, _| k == 'Controller' }
      expect(rows).to eq([[3 * 960 * 2, 'Controller', [0xb1, 74, 30]]]) # (its own channel)

      r2 = t.replay.save_midi(tmp_path('replay.mid'))
      expect(File.binread(tmp_path('replay.mid'))).to eq(File.binread(path))
      expect(r2.tracks).to eq(r.tracks)
    end

    it 'lays later epochs after the earlier ones, from the bar line after their last event' do
      r = MB::Sound::Take::Replay.new(bpm: 120, bar_length: 1r, master_gain: 1, fade_in: nil, fade_out: nil, rng: nil)
      r.midi([[0, 0r, [0x90, 60, 100]], [0, 1/2r, [0x80, 60, 64]], [1, 1/4r, [0x90, 62, 100]], [1, 1/2r, [0x80, 62, 64]]])
      path = tmp_path('epochs.mid')
      expect(r.save_midi(path).length).to eq(2r)
      back = MB::Sound.midi_clip(path, bars: 2, loop: false)
      expect(back.events.map { |e| [e.start, e.value] }).to eq([[0r, 60], [5/4r, 62]])
      empty = MB::Sound::Take::Replay.new(bpm: 120, bar_length: 1r, master_gain: 1, fade_in: nil, fade_out: nil, rng: nil)
      expect { empty.save_midi(tmp_path('e.mid')) }.to raise_error(ArgumentError, /holds no MIDI/)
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
        clip.events_for(c).map { |e| [[t.(e.start + c * clip.length), 0r].max, t.(e.start + c * clip.length + e.sounds), e.value.to_i, MB::M.clamp((e.velocity * 127).round, 1, 127)] }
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
