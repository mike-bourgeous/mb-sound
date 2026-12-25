require 'mb/sound/help'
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

  # track-strip-2 (the maintainer, 2026-12-06: "Options on track make
  # sense for saved formats; also want the standalone commands for my own
  # use"): `track ..., level:, pan:` set the strip at the definition, set
  # documents save them there (format 21), and `level`/`pan` still work
  describe 'level: and pan: on track' do
    let(:defined) {
      ->(_s) {
        MB::Sound.track(:pad, 0.5.constant, level: -11.6.db, pan: -0.3)
        MB::Sound.track(:keys, 0.25.constant, level: 0.5)
        MB::Sound.scene(:a, pad: :on, keys: :on)
        MB::Sound.go(:a, on: :now)
      }
    }

    it 'sets the level and pan from the first sample, as the level and pan commands do' do
      s, l, r = run(defined, buffers: 4)
      cmd, cl, cr = run(->(ss) {
        MB::Sound.track(:pad, 0.5.constant)
        MB::Sound.track(:keys, 0.25.constant)
        ss.level(:pad, -11.6.db)
        ss.pan(:pad, -0.3)
        ss.level(:keys, 0.5)
        MB::Sound.scene(:a, pad: :on, keys: :on)
        MB::Sound.go(:a, on: :now)
      }, buffers: 4)
      expect(s.level(:pad)).to eq(-11.6.db)
      expect(s.pan(:pad)).to eq(-0.3)
      g = MB::Sound::GraphNode::ChannelMixer::PanLaws.balance(-0.3)
      expect(l[0]).to be_within(1e-6).of(0.5 * -11.6.db * g[0] + 0.125)
      expect(r[0]).to be_within(1e-6).of(0.5 * -11.6.db * g[1] + 0.125)
      expect(l).to eq(cl)
      expect(r).to eq(cr)
      expect(s.arrangement.track_info[:pad]).to include('level -11.6.db, pan -0.3')
      expect(cmd.level(:pad)).to eq(-11.6.db)
    end

    it 'saves them on the track line (format 21), without level and pan knob lines, and loads them back to play the same' do
      s, l, r = run(defined, buffers: 4)
      text = MB::Sound::GraphIO.dump(s.arrangement, name: 'strip')
      expect(MB::Sound::GraphIO::FORMATS.key(:track_strip_options)).to eq(21)
      expect(text).to include(%{graph #{MB::Sound::GraphIO::FORMAT}, name: "strip", kind: :set}) # (the current format: 21 or later)
      expect(text).to include("track :pad, 0.5.constant, level: -11.6.db, pan: -0.3\n")
      expect(text).to include("track :keys, 0.25.constant, level: 0.5\n") # (0.5 is no round number of dB: the gain itself)
      expect(text).not_to include('knob :"pad/level"')
      expect(text).not_to include('knob :"pad/pan"')
      expect(text).not_to include('knob :"keys/level"')
      loaded, ll, lr = run(->(ss) { MB::Sound::GraphIO.load(text, session: ss); MB::Sound.go(:a, on: :now) }, buffers: 4)
      expect(ll).to eq(l)
      expect(lr).to eq(r)
      expect(MB::Sound::GraphIO.dump(loaded.arrangement, name: 'strip').sub(/saved: "[^"]*"/, '')).to eq(text.sub(/saved: "[^"]*"/, ''))
    end

    it 'loads documents before format 21, whose levels and pans are knob lines, as before' do
      text = <<~RUBY
        graph 20, name: "old", kind: :set
        knob :"pad/level", (0.0..4.0).at(0.5)
        knob :"pad/pan", (-1.0..1.0).at(0.25)

        bpm 120
        track :pad, 0.5.constant
        scene :a, pad: :on
      RUBY
      s, l, r = run(->(ss) { MB::Sound::GraphIO.load(text, session: ss); MB::Sound.go(:a, on: :now) }, buffers: 4)
      g = MB::Sound::GraphNode::ChannelMixer::PanLaws.balance(0.25)
      expect(l[100]).to be_within(1e-6).of(0.25 * g[0])
      expect(r[100]).to be_within(1e-6).of(0.25 * g[1])
      expect(MB::Sound::GraphIO.dump(s.arrangement, name: 'old')).to include("track :pad, 0.5.constant, level: 0.5, pan: 0.25\n")
    end

    it 'keeps a knob line for a level that follows a knob, or that a controller moves' do
      s, = run(->(ss) {
        MB::Sound.knob(:ride, 0.5, range: 0.0..1.0)
        MB::Sound.track(:pad, 0.5.constant)
        MB::Sound.track(:keys, 0.5.constant, level: -6.db)
        ss.level(:pad, :ride)
        ss.fader(:keys).cc = 7
      }, buffers: 2)
      text = MB::Sound::GraphIO.dump(s.arrangement, name: 'k')
      # (format 34: the follow as its turn line, the knob line at the
      # level's default; knobs fixes 2)
      expect(text).to include(%(\nturn :"pad/level", :ride\n))
      expect(text).to include(%(knob :"pad/level", (0.0..4.0).at(1.0)))
      loaded, = run(->(ss) { MB::Sound::GraphIO.load(text, session: ss) }, buffers: 1)
      expect(loaded.knobs[:"pad/level"].follow_source[0]).to equal(loaded.knobs[:ride])
      expect(text).to include("track :pad, 0.5.constant\n")
      expect(text).to match(/^knob :"keys\/level", \(0\.0\.\.4\.0\)\.at\(0\.501\d*\), cc: 7$/)
      expect(text).to include("track :keys, 0.5.constant\n")
    end

    it 'refuses a level or pan the commands would refuse, defining nothing' do
      s, = run(->(_s) {}, buffers: 1)
      within(s) {
        expect { MB::Sound.track(:pad, 0.5.constant, level: -1) }.to raise_error(ArgumentError, /linear gain, and gains can't be negative/)
        expect { MB::Sound.track(:pad, 0.5.constant, pan: 2) }.to raise_error(ArgumentError, /-1 \(left\)/)
      }
      expect(s.arrangement.tracks).not_to have_key(:pad)
    end

    it 'reads them back at once, before anything rendered, and leaves them out of the set\'s knob listings' do
      s, = run(->(_s) { MB::Sound.knob(:cut, 800, range: 100..8000); MB::Sound.track(:pad, 0.5.constant, level: -11.6.db, pan: -0.3) }, buffers: 0)
      expect(s.level(:pad)).to eq(-11.6.db)
      expect(s.pan(:pad)).to eq(-0.3)
      expect(s.levels).to eq({ pad: -11.6.db })
      expect(s.arrangement.track_info[:pad]).to include('level -11.6.db, pan -0.3')
      expect(s.set_knob_names).to eq([:cut])
      expect(s.set_summary).to eq('1 track and 1 knob')
      now = MB::Sound::Help::Now.new(s).to_s
      expect(now).to include(':cut')
      expect(MB::U.remove_ansi(now)[/^knobs\n(?:  .*\n)*/]).not_to include('pad/') # (the journal's landed turns still name them)
    end

    it 'points mixer words at level: and pan:, on track and in a track hash' do
      s, = run(->(_s) { MB::Sound.track(:pad, 0.5.constant) }, buffers: 1)
      within(s) {
        expect { MB::Sound.track(:pad, 0.5.constant, gain: -6.db) }.to raise_error(ArgumentError, /track :pad: unknown keyword gain: \(did you mean level:\?\).*level: -6.db, pan: 0.3/)
        expect { MB::Sound.track(:pad, 0.5.constant, balance: 0.3, nudj: 5.ms) }.to raise_error(ArgumentError, /balance: \(did you mean pan:\?\), nudj: \(did you mean nudge:\?\)/)
        MB::Sound.scene(:loud, pad: { volume: 0.5 })
        expect { MB::Sound.go(:loud) }.to raise_error(ArgumentError, /:pad has no knob volume \(did you mean level:\?\)/)
        MB::Sound.scene(:lvl, pad: { levle: 0.5 })
        expect { MB::Sound.go(:lvl) }.to raise_error(ArgumentError, /has no knob levle \(did you mean level:\?\)/)
      }
    end
  end

  # track-strip-2 (the maintainer, 2026-12-06: "Keep whatever isn't
  # instrument-specific"): a new instrument keeps the track's launch
  # quantization, fade, nudge, and clock unless given; an attack lead is
  # derived again from the new instrument, a fixed lead kept (and said)
  describe "the track's own settings through a new instrument" do
    def own(s, name)
      tr = s.arrangement.tracks[name]
      { q: tr.q, fade: tr.fade, nudge: tr.nudge, clock: tr.clock, lead: tr.lead }
    end

    it 'keeps q:, fade:, nudge:, and clock: unless given again (nil gives the default back)' do
      s, = run(->(_s) { MB::Sound.track(:keys, :funk_keys, q: 1/4r, fade: 1/8r, nudge: 5.ms, clock: 3/2r) }, buffers: 1)
      kept = own(s, :keys)
      expect(kept[:clock]).not_to be_nil
      within(s) { MB::Sound.track(:keys, :tine_piano) }
      expect(own(s, :keys)).to eq(kept)
      within(s) { MB::Sound.track(:keys) { |c| c.synth { |v| v.hz.triangle * v.amp_env } * 0.3 } }
      expect(own(s, :keys)).to eq(kept)
      within(s) { MB::Sound.track(:keys, :tine_piano, q: nil, nudge: -3.ms) }
      expect(own(s, :keys)).to eq(kept.merge(q: nil, nudge: -3.ms))
      expect(s.arrangement.track_info[:keys]).to start_with('q:1 ') # (the set's quantization again)
    end

    it 'derives an attack lead again from the new instrument while it plays' do
      slow = ->(c) { c.synth { |v| v.hz.saw * v.amp_env(0.5, 0.1, 0.8, 0.2) } * 0.1 }
      quick = ->(c) { c.synth { |v| v.hz.saw * v.amp_env(0.125, 0.1, 0.8, 0.2) } * 0.1 }
      s, = run(->(_s) { MB::Sound.track(:pad, lead: :attack, &slow); MB::Sound.bg(:pad, STRIP_RIFF) }, buffers: 30, acts: {
        10 => ->(ss) { @before = ss.arrangement.ahead(:pad); MB::Sound.track(:pad, &quick) },
      })
      expect(s.arrangement.tracks[:pad].lead).to eq(1.attack)
      expect(@before).to eq(s.transport.whole_notes_of(0.5))
      expect(s.arrangement.ahead(:pad)).to eq(s.transport.whole_notes_of(0.125))
    end

    it 'keeps a fixed lead, saying so at the console' do
      s, = run(->(_s) { MB::Sound.track(:keys, :funk_keys, lead: 1/64r) }, buffers: 1)
      allow(MB::Sound).to receive(:live?).and_return(true)
      expect { within(s) { MB::Sound.track(:keys, :tine_piano) } }.to output(/track :keys keeps lead: 1\/64r .*lead: :attack.*lead: nil/).to_stdout
      expect(own(s, :keys)[:lead]).to eq(1/64r)
      expect { within(s) { MB::Sound.track(:keys, :tine_piano) } }.not_to output(/keeps lead/).to_stdout # (the same instrument)
    end
  end
end
