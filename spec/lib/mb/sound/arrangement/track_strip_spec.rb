require_relative '../../../../support/sf2_writer'

# A track is a channel strip (track-strip-1; the maintainer, 2026-12-06:
# "Pipeline should be instrument -> fx -> gain+pan (with pre/post-fader
# sends branching appropriately) in a normal DAW"): its instrument, its
# effect insert, its fader (level) and pan, then its main out and sends.
# What is downstream of the instrument stays when the instrument changes,
# and a hand-set fader stays through scenes that don't name it.
RSpec.describe('a track as a channel strip', :aggregate_failures) do
  STRIP_RIFF = MB::Sound.seq(MB::Sound::A3, MB::Sound::C4, MB::Sound::E4, MB::Sound::G4).n8.loop

  before { @sessions = [] }
  after {
    @sessions.each(&:close)
    MB::Sound.rewind
  }

  # A stereo Session that runs +setup+, then plays +buffers+ buffers (+acts+
  # { buffer => Proc } on the way); returns [session, left, right].
  def run(setup, buffers: 60, acts: {})
    MB::Sound.rewind
    MB::Sound.seed(1)
    out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: 800)
    s = MB::Sound::Session.new(output: out, realtime: false, master_gain: 1)
    @sessions << s
    MB::Sound::Session.with_context(session: s) { setup.call(s) }
    buffers.times do |i|
      (a = acts[i]) && MB::Sound::Session.with_context(session: s) { a.call(s) }
      s.process_buffer
    end
    [s, Numo::DFloat.cast(out.captured[0]), Numo::DFloat.cast(out.captured[1])]
  end

  def within(s, &b) = MB::Sound::Session.with_context(session: s, &b)

  def pad_path
    path = tmp_path('pad.sf2')
    return path if File.exist?(path)
    SF2Writer.write(path,
      samples: [{ name: 'tone', data: Array.new(8000) { |i| Math.sin(2 * Math::PI * 220 * i / 44100.0) * 0.5 }, rate: 44100, pitch: 57, loop: [1000, 7000] }],
      instruments: [{ name: 'Pad', zones: [{ key_range: [0, 127], sample_id: 0 }] }],
      presets: [{ name: 'Spec Pad', program: 0, zones: [{ instrument: 0 }] }])
  end

  # The strip of track +name+ that a swap must keep.
  def strip(s, name)
    tr = s.arrangement.tracks[name]
    { fx: tr.fx, level: s.level(name), pan: s.pan(name), routes: s.routes[name], muted: s.muted?(name) }
  end

  # Sets up :keys on an instrument with every strip stage set, playing.
  let(:setup) {
    ->(s) {
      MB::Sound.bus(:verb) { |sig| sig * 0.5 }
      MB::Sound.track(:keys, :funk_keys, fx: MB::Sound::L.fx.hall, send: { verb: -6.db })
      MB::Sound.bg(:keys, STRIP_RIFF)
      s.level(:keys, -11.6.db)
      s.pan(:keys, -0.4)
    }
  }

  let(:expected) {
    { fx: [MB::Sound::L.fx.hall], level: -11.6.db, pan: -0.4, routes: { to: :master, send: { verb: -6.db } }, muted: false }
  }

  it 'keeps the effect insert, fader, pan, and sends when the track gets another library instrument' do
    s, l, r = run(setup, acts: { 20 => ->(_s) { MB::Sound.track(:keys, :tine_piano) } })
    expect(strip(s, :keys)).to eq(expected)
    expect(MB::Sound::Arrangement::InstrumentPatch.entry_of(s.arrangement.tracks[:keys].patch).name).to eq(:tine_piano)
    expect(s.arrangement.track_info[:keys]).to include('(playing, level -11.6.db, pan -0.4)')
    # (still panned left after the rebuild: the right side is quieter)
    tail = (40 * 800)..-1
    expect(r[tail].abs.max).to be < 0.9 * l[tail].abs.max
    expect(l[tail].abs.max).to be > 0.001
  end

  it 'keeps them when the track gets a SoundFont preset' do
    s, = run(setup, acts: { 20 => ->(_s) { MB::Sound.track(:keys, MB::Sound.sf2(pad_path)) } })
    expect(strip(s, :keys)).to eq(expected)
    expect(s.arrangement.tracks[:keys]).to be_patch
  end

  it 'keeps them when the track gets a patch block (what is inside the block is the instrument)' do
    s, = run(setup, acts: { 20 => ->(_s) { MB::Sound.track(:keys) { |c| c.synth { |v| v.hz.triangle * v.amp_env } * 0.3 } } })
    expect(strip(s, :keys)).to eq(expected)
  end

  it 'keeps the fader, pan, and sends for a graph, which takes no insert (as before)' do
    s, = run(setup, acts: { 20 => ->(_s) { MB::Sound.track(:keys, 220.hz.triangle * 0.1) } })
    expect(strip(s, :keys)).to eq(expected.merge(fx: nil))
  end

  it 'keeps a mute through a new instrument' do
    s, = run(setup, acts: { 10 => ->(_s) { MB::Sound.mute(:keys) }, 20 => ->(_s) { MB::Sound.track(:keys, :tine_piano) } })
    expect(strip(s, :keys)).to eq(expected.merge(muted: true))
  end

  describe 'scenes and a fader set by hand' do
    let(:scenes) {
      ->(s) {
        MB::Sound.track(:pad, 0.5.constant)
        MB::Sound.track(:other, 0.0.constant)
        MB::Sound.scene(:a, pad: :on, other: :on)
        MB::Sound.scene(:b, pad: :on, other: :on)
        MB::Sound.scene(:named, pad: { clip: :on, level: 1 }, other: :on)
        MB::Sound.go(:a, on: :now)
      }
    }

    it 'keeps a hand-set level and pan through scenes that do not name them' do
      s, l, r = run(scenes, buffers: 3 * 120 + 30, acts: {
        30 => ->(ss) { ss.level(:pad, -16.db); ss.pan(:pad, 0.5) },
        100 => ->(_s) { MB::Sound.go(:b) },
        220 => ->(_s) { MB::Sound.go(:a) },
      })
      expect(s.level(:pad)).to eq(-16.db)
      expect(s.pan(:pad)).to eq(0.5)
      g = MB::Sound::GraphNode::ChannelMixer::PanLaws.balance(0.5)
      [130 * 800, 260 * 800, (3 * 120 + 29) * 800].each do |i|
        expect(l[i]).to be_within(1e-6).of(0.5 * -16.db * g[0])
        expect(r[i]).to be_within(1e-6).of(0.5 * -16.db * g[1])
      end
    end

    # A scene's level is an automation level referenced to the level set
    # by hand (track-strip-2; the maintainer, 2026-12-06: "a main gain from
    # which other gains are referenced, so the scene can set an
    # 'automation' level while `level` in the REPL sets the track's base
    # level"): `level: 1` in a scene is "at the base"
    it 'multiplies the level set by hand by the level a scene names' do
      s, l, = run(scenes, buffers: 3 * 120 + 30, acts: {
        30 => ->(ss) { ss.level(:pad, -16.db) },
        100 => ->(_s) { MB::Sound.go(:named) },
        220 => ->(_s) { MB::Sound.scene(:half, pad: { level: 0.5 }, others: :keep); MB::Sound.go(:half) },
      })
      expect(s.level(:pad)).to eq(-16.db)
      expect(l[230 * 800]).to be_within(1e-6).of(0.5 * -16.db) # (after :named, before :half)
      expect(s.auto_level(:pad)).to eq(MB::Sound::Decibels.new(-6.02))
      expect(l[(3 * 120 + 29) * 800]).to be_within(1e-6).of(0.5 * -16.db * 0.5)
      expect(s.arrangement.track_info[:pad]).to include('level -16.0.db, auto -6.02.db')
    end

    it 'turns the automation level from a section too, and a hand-set level after it keeps it' do
      s, l, = run(->(_s) {
        MB::Sound.track(:pad, 0.5.constant)
        MB::Sound.scene(:a, pad: :on)
        MB::Sound.section(:quiet, 1, scene: :a, pad: { level: 0.5 })
        MB::Sound.play_form(MB::Sound.flow(play: false) { a 1; quiet; quiet }, on: :now)
      }, buffers: 3 * 120, acts: { 180 => ->(ss) { ss.level(:pad, 2.0) } })
      expect(l[60 * 800]).to be_within(1e-6).of(0.5)
      expect(l[170 * 800]).to be_within(1e-6).of(0.25)
      expect(l[300 * 800]).to be_within(1e-6).of(0.5) # (0.5 * 2.0 * 0.5, the section again)
      expect(s.auto_level(:pad)).to eq(MB::Sound::Decibels.new(-6.02))
    end
  end
end
