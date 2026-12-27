require_relative "../../../support/sf2_writer"

RSpec.describe(MB::Sound::PlaybackMethods) do
  before(:each) do
    ENV['OUTPUT_TYPE'] = 'null'
  end

  after(:each) do
    ENV.delete('OUTPUT_TYPE')
  end

  describe '#play' do
    # A NullOutput on a virtual clock (play's waiting consumes what the
    # render thread writes) that keeps what it writes, except silent buffers
    let(:out) {
      Class.new(MB::Sound::NullOutput) {
        def written = @written ||= []
        def write(data)
          written << data.map(&:dup) if data.any? { |c| c.abs.max > 0 }
          super
        end
        def channel(c) = Numo::SFloat.zeros(0).concatenate(*written.map { |d| d[c] })
      }.new(channels: 2, sleep: :virtual)
    }

    before(:each) { MB::Sound.use_output(out) }

    after(:each) do
      MB::Sound::Session.default.close
      MB::Sound.use_output(nil)
      MB::Sound.rewind
    end

    # (the maintainer, 2026-12-24: it said "Playing" and waited)
    it 'plays a file while the transport is paused, and says so where a sound waits for it' do
      MB::Sound.bg(:drone, 100.hz.sine.at(0.01), fade: 0)
      MB::Sound::Internal.wait_audio(MB::Sound::Session.current, 0.1)
      MB::Sound.pause
      expect { MB::Sound.play('spec/test_data/arp_a7.flac', plot: false) }.to output(satisfy { |s| s.include?('Playing') && !s.include?('paused') }).to_stderr
      expect(out.written.flat_map { |d| d.map { |c| c.abs.max } }.max).to be > 0.1
      expect(MB::Sound::Session.current.transport_paused?).to eq(true)

      player = Thread.new { MB::Sound.play(MB::Sound.seq(MB::Sound::C4).n16, plot: false) }
      expect {
        wait_until! { MB::Sound.players.key?(:play) }
        MB::Sound.start
        player.join(20)
      }.to output(/The transport is paused: it starts when you play on \(start\); Ctrl-C gives it up/).to_stderr
      expect(player.alive?).to eq(false)
    end

    # Plays +sound+ quietly without plotting; returns the seconds it took.
    def play_quietly(sound, **options)
      t = MB::U.clock_now
      expect(MB::Sound.play(sound, plot: false, quiet: true, **options)).to eq(nil)
      expect(MB::Sound.players).not_to have_key(:play)
      MB::U.clock_now - t
    end

    let(:arp) { MB::Sound::Sample['spec/test_data/arp_a7.flac'] }

    {
      'a graph that ends' => -> { 440.hz.sine.until(0.05) },
      'a channel bundle' => -> { MB::Sound.stereo(220.hz.sine, 330.hz.sine).until(0.05) },
      'a Numo::NArray' => -> { Numo::SFloat.zeros(2400) },
      'an Array of numbers' => -> { [0.25] * 2400 },
      'an Array of channels' => -> { [Numo::SFloat.ones(100) * 0.5, Numo::SFloat.zeros(100)] },
      'a sound file' => -> { 'spec/test_data/arp_a7.flac' },
      'a MIDI file' => -> { 'spec/test_data/c_major.mid' },
      'a Sample' => -> { arp },
      'Slices' => -> { arp.slices(4) },
      'an Instrument' => -> { arp.to_instrument },
      'a keymap of slices' => -> { arp.slices(4).keymap },
      'a Clip' => -> { MB::Sound.seq(MB::Sound::C4, MB::Sound::E4).n16 },
      'a chop clip' => -> { arp.slices(4).chop(0, 1, 2, 3) },
      'a grid' => -> { MB::Sound.grid(16, kick: 'x...', hat: '..x.') },
      'a kit design' => -> { MB::Sound.kit { voice(:zap) { |h| h.fm(800, index: 3, decay: 0.05) } } },
      'a Wavetable' => -> { MB::Sound::Wavetable[Numo::SFloat.linspace(-1, 1, 64)] },
      'an Envelope' => -> { MB::Sound.adsr(0.001, 0.01, 0.5, 0.01, hold: 0.02) },
    }.each do |what, sound|
      it "plays #{what} until it ends" do
        play_quietly(instance_exec(&sound))
        expect(out.channel(0).abs.max).to be > 0.001 unless what.include?('NArray')
      end
    end

    it 'keeps a stereo Sample in stereo' do
      play_quietly(arp)
      l, r = out.channel(0), out.channel(1)
      expect((l - r).abs.max).to be > 0.01
    end

    it 'plays a sample once, then returns' do
      expect(play_quietly(arp)).to be < 10
      expect(out.channel(0).length).to be >= arp.length
    end

    it 'keeps full scale under the ceiling of the live output' do
      MB::Sound.preview_gain(10.db)
      play_quietly([1.0] * 480)
      expect(out.channel(0).max).to be_within(1e-6).of(MB::Sound::Session::SafetyLimiter::SAFETY_CEILING.to_f)

      out.written.clear
      MB::Sound.master(on: :now) { |mix| mix * 1 } # (a chain takes MAIN's limiter off, not this one)
      play_quietly([1.0] * 480)
      expect(out.channel(0).max).to be_within(1e-6).of(MB::Sound::Session::SafetyLimiter::SAFETY_CEILING.to_f)
    ensure
      MB::Sound::Session.preview_gain = 1
    end

    it 'scales by gain:' do
      MB::Sound.preview_gain(10.db) # (a constant of 1 at full scale)
      play_quietly(1.constant.until(0.01), gain: 0.5)
      expect(out.channel(0).max).to be_within(1e-6).of(0.5)
    ensure
      MB::Sound::Session.preview_gain = 1
    end

    # (gain: -14 multiplied by -14: 23 dB louder, upside down; 2026-12-25)
    it "reads a bare negative gain: as dB at the prompt, with a warning, and refuses it in a script (Decibels.gain_of's rule)" do
      expect { play_quietly(1.constant.until(0.01), gain: -14) }.to raise_error(ArgumentError, /gain: -14 .*write -14\.db/)
      MB::Sound.preview_gain(10.db) # (a constant of 1 at full scale)
      MB::Sound.live = true
      expect { play_quietly(1.constant.until(0.01), gain: -14) }.to output(/gain: -14 is read as -14 dB in live mode; write -14\.db/).to_stderr
      expect(out.channel(0).max).to be_within(1e-6).of(-14.db)
      expect(out.channel(0).min).to be >= 0
    ensure
      MB::Sound.live = false
      MB::Sound::Session.preview_gain = 1
    end

    # (the maintainer, 2026-12-26: "play with no background name should go
    # directly to output")
    describe 'beside the mix' do
      let(:tone) { -> { 0.5.constant.until(0.05) } }

      after(:each) {
        MB::Sound::Session.play_output = :beside
        MB::Sound::Session.preview_gain = 1
      }

      let(:start) { MB::Sound::Session::DEFAULT_MASTER_GAIN }

      it 'plays past the master gain and chain, by the preview gain and the monitor trim' do
        MB::Sound.master(on: :now) { |mix| mix * 0.25 }
        [-10.db, -30.db, 0.0, 1.0].each do |g|
          MB::Sound.master_gain(g)
          expect(play_peak(tone.())).to be_within(1e-6).of(0.5 * start), "at #{g}"
          expect(play_peak(file)).to be_within(1e-4).of(file_peak), "a file at #{g}"
        end

        MB::Sound.preview_gain(-6.db)
        MB::Sound.monitor_gain(0.5)
        play_peak(tone.())
        expect(out.channel(0).to_a.last).to be_within(1e-6).of(0.5 * start * (-6.db).to_f * 0.5)
        MB::Sound.preview_gain(0)
        expect(play_peak(tone.())).to eq(0)
      ensure
        MB::Sound::Session.monitor_gain = 1
      end

      it 'goes back into the mix with Session.play_output = :main, whatever the preview gain' do
        MB::Sound::Session.play_output = :main
        MB::Sound.preview_gain(-6.db)
        MB::Sound.master(on: :now) { |mix| mix * 0.25 }
        expect(play_peak(tone.())).to be_within(1e-6).of(0.5 * start * 0.25)
        expect { MB::Sound::Session.play_output = :phones }.to raise_error(ArgumentError, /:beside, :main/)
      end

      it 'has a preview gain from silence to +10 dB, typed as monitor_gain is, that replays skip and `now` shows' do
        require 'mb/sound/help'
        expect(MB::Sound.preview_gain).to eq(1)
        expect(MB::Sound.preview_gain(-6.db).to_db).to be_within(1e-9).of(-6)
        expect(MB::Sound::Help::Now.new.to_s).to match(/preview_gain.*-6\.0 dB/)
        expect { MB::Sound.preview_gain(20.db) }.to output(/\+10 dB is the most/).to_stderr
        expect(MB::Sound.preview_gain.to_db).to be_within(1e-9).of(10)
        MB::Sound.preview_gain(0.db)
        expect(MB::Sound::Help::Now.new.to_s).not_to include('preview_gain')
        expect(MB::Sound::Take::FOREGROUND).to include('preview_gain')
      end

      let(:file) { 'spec/test_data/arp_a7.flac' }
      let(:file_peak) { MB::Sound.read(file).map { |c| c.abs.max }.max }

      # The peak of the live output while +sound+ plays.
      def play_peak(sound)
        out.written.clear
        MB::Sound.seed(1)
        play_quietly(sound)
        out.written.flatten.map { |c| c.abs.max }.max || 0.0
      end

      it 'takes what was read from a file for a recording, and nothing else' do
        s = MB::Sound::Sample[file]
        files = [file, s, MB::Sound::Sample[file, root: 50], s.trim(0...2400), s.reverse, s.slices(4), s.bits(12)]
        made = [
          s.node, s.node.lp4(800), MB::Sound::Sample[s.to_a], s.to_a, MB::Sound.bounce(440.hz.sine, 0.1.seconds),
          MB::Sound.breakbeat, MB::Sound.breakbeat.trim(0...2400), MB::Sound.breakbeat.slices(4), 'spec/test_data/c_major.mid',
        ]
        expect(files.map { |x| described_class.recording?(x) }).to all(eq(true))
        expect(made.map { |x| described_class.recording?(x) }).to all(eq(false))
      end

      it 'plays a graph and its bounce as loud as each other' do
        pad = -> { 440.hz.sine.at(0.5).until(0.1.seconds) }
        expect(play_peak(MB::Sound.bounce(pad.(), 0.1.seconds, gain: 1))).to be_within(1e-3).of(play_peak(pad.()))
      end

      # Ordinary lines: none louder than in the mix (how all of them played
      # before 2026-12-26), except files.
      {
        '440.hz.sine' => -> { 440.hz.sine.until(0.1.seconds) },
        'two sines' => -> { (154.hz.sine + 123.hz.sine).until(0.1.seconds) },
        'a filtered saw' => -> { MB::Sound::A1.saw.lp4(600).until(0.1.seconds) },
        'noise' => -> { MB::Sound.noise.at(-8.db).until(0.1.seconds) },
        'a stereo pair' => -> { MB::Sound.stereo(220.hz.sine, 330.hz.sine).until(0.1.seconds) },
        'a clip' => -> { MB::Sound.seq(MB::Sound::C4, MB::Sound::E4).n16 },
        'a grid' => -> { MB::Sound.grid(4, kick: 'x..x', hat: '.x.x') },
        'an envelope' => -> { MB::Sound.adsr(0.01, 0.05, 0.5, 0.05) },
        'an array' => -> { Numo::NMath.sin(Numo::SFloat.new(4800).seq * 0.05) },
        'a bounce' => -> { MB::Sound.bounce(440.hz.sine, 0.1.seconds) },
        'a break' => -> { MB::Sound.breakbeat.trim(0...9600) },
        "a break's slices" => -> { MB::Sound.breakbeat.trim(0...9600).slices(2) },
        "a file's node" => -> { MB::Sound::Sample['spec/test_data/arp_a7.flac'].node },
        'a library instrument' => -> { MB::Sound::L.inst.acid.(MB::Sound.seq(MB::Sound::A1).n16) },
        'a file' => -> { 'spec/test_data/arp_a7.flac' },
        'a Sample of a file' => -> { MB::Sound::Sample['spec/test_data/arp_a7.flac'] },
      }.each do |what, sound|
        it "plays #{what} #{what.end_with?('a file') ? '10 dB louder than' : 'as loud as'} in the mix" do
          before = begin
            MB::Sound::Session.play_output = :main
            play_peak(instance_exec(&sound))
          ensure
            MB::Sound::Session.play_output = :beside
          end
          now = play_peak(instance_exec(&sound))
          expect(before).to be > 0.001
          expect(20 * Math.log10(now / before)).to be_within(0.05).of(what.end_with?('a file') ? 10 : 0)
          # (pulled down or off, the mix leaves it as it was)
          [-30.db, 0.0].each do |g|
            MB::Sound.master_gain(g)
            expect(play_peak(instance_exec(&sound))).to be_within(1e-6).of(now)
          end
        end
      end

      it 'says so when a master chain or a recording makes a difference' do
        expect { MB::Sound.play(tone.(), plot: false) }.to output(satisfy { |t| t.include?('as loud as on a track') && !t.include?('bg plays it') }).to_stderr
        expect { MB::Sound.play(file, plot: false) }.to output(/as loud as it was recorded\e/).to_stderr
        MB::Sound.master_gain(-30.db)
        expect { MB::Sound.play(tone.(), plot: false) }.to output(/as loud as on a track at master_gain -10 dB\e/).to_stderr
        MB::Sound.preview_gain(-6.db)
        expect { MB::Sound.play(file, plot: false) }.to output(/as loud as it was recorded, preview_gain -6.0 dB/).to_stderr
        MB::Sound.master(on: :now) { |mix| mix * 0.25 }
        expect { MB::Sound.play(tone.(), plot: false) }.to output(/past the master effects \(bg plays it in the mix\)/).to_stderr
      end

      it 'is in no recording, and says so; a render block\'s play is in its file' do
        dir = Dir.mktmpdir
        MB::Sound.bg(:set, 0.1.constant, fade: 0)
        expect { MB::Sound.rec_audio(File.join(dir, 'rec.wav')) }.to output(/Recording/).to_stdout
        expect { MB::Sound.play(tone.(), plot: false) }.to output(/not in the recording \(bg plays it in the mix\)/).to_stderr
        MB::Sound.stop_rec_audio
        wait_until! { MB::Sound::Internal.wait_audio(MB::Sound::Session.current, 0.05); MB::Sound::Session.current.recording_audio.empty? }
        MB::Sound::Session.current.recordings.last.wait
        rec = MB::Sound.read(File.join(dir, 'rec.wav'))[0]
        expect(rec.length).to be > 2400
        expect(rec.max).to be_within(1e-3).of(0.1 * MB::Sound.master_gain)

        file = File.join(dir, 'render.wav')
        MB::Sound.render(file, seconds: 0.05, gain: 0.5) { MB::Sound.play(0.5.constant) }
        expect(MB::Sound.read(file)[0].max).to be_within(1e-3).of(0.25)
      ensure
        FileUtils.remove_entry(dir) if dir
      end

      it 'comes back beside the mix with resume, and bg :play puts it in the mix' do
        thread = Thread.new { MB::Sound.play(0.5.constant, plot: false, quiet: true) }
        wait_until! { MB::Sound.players.key?(:play) }
        thread.raise(Interrupt)
        thread.join(5)
        s = MB::Sound::Session.current
        MB::Sound::Internal.wait_audio(s, 0.1)
        MB::Sound.resume(:play, on: :now, fade: 0)
        MB::Sound::Internal.wait_audio(s, 0.1)
        expect(s.aside?(:play)).to eq(true)
        MB::Sound.bg(:play, 0.5.constant, on: :now, fade: 0)
        MB::Sound::Internal.wait_audio(s, 0.2)
        expect(s.aside?(:play)).to eq(false)
      end
    end

    it 'tells how to stop graphs that may play forever, and how a clip was played' do
      expect { MB::Sound.play(1.constant.until(0.01), plot: false) }.to output(/Playing.*Ctrl-C/m).to_stderr
      expect { MB::Sound.play(Numo::SFloat.zeros(10), plot: false) }.not_to output(/Ctrl-C/).to_stderr
      expect { MB::Sound.play(MB::Sound.seq(MB::Sound::C4).n32, plot: false) }.to output(/soft saw/).to_stderr
    end

    it 'stops on Ctrl-C' do
      thread = Thread.new { MB::Sound.play(440.hz.sine, plot: false, quiet: true) }
      deadline = MB::U.clock_now + 5
      sleep 0.01 until MB::Sound.players.key?(:play) || MB::U.clock_now > deadline
      expect(MB::Sound.players).to have_key(:play)
      thread.raise(Interrupt)
      expect(thread.value).to eq(nil)
      deadline = MB::U.clock_now + 5
      MB::Sound::Internal.wait_audio(MB::Sound::Session.current, 0.01) while MB::Sound.players.key?(:play) && MB::U.clock_now < deadline # (the stop's fade)
      expect(MB::Sound.players).not_to have_key(:play)
      expect(MB::Sound.stopped).to have_key(:play) # resume :play brings it back
    end

    it 'plots the mix while it plays, then stops plotting' do
      allow(MB::Sound).to receive(:visualize).and_wrap_original { |m, stop:, **kw|
        expect(kw[:header]).to match(/Playing/)
        MB::Sound::Internal.wait_audio(MB::Sound::Session.current, 0.01) until stop.call # (the real one plots by wall clock)
        { frames: 0, fps: 0 }
      }
      expect { MB::Sound.play(440.hz.sine.until(0.05), quiet: false, plot: true) }.to output(/Playing/).to_stderr
      expect(MB::Sound).to have_received(:visualize)
    end

    # ux-fix-1 item 7: a Braille scope per frame flooded pty logs
    it 'plots by default only to an animating terminal (not a pipe, TERM=dumb, or NO_COLOR)' do
      tty = StringIO.new
      def tty.tty? = true
      expect(MB::Sound::ColorPolicy.animate?(tty, env: { 'TERM' => 'xterm' })).to eq(true)
      expect(MB::Sound::ColorPolicy.animate?(tty, env: { 'TERM' => 'dumb' })).to eq(false)
      expect(MB::Sound::ColorPolicy.animate?(tty, env: { 'NO_COLOR' => '1' })).to eq(false)
      expect(MB::Sound::ColorPolicy.animate?(StringIO.new, env: {})).to eq(false)

      allow(MB::Sound).to receive(:visualize)
      expect { MB::Sound.play(440.hz.sine.until(0.05)) }.to output(/Playing/).to_stderr # $stdout is a pipe here
      expect(MB::Sound).not_to have_received(:visualize)
    end

    it 'plots into the terminal UI\'s scope pane while one is up, writing nothing over its screen (ux-1 bug 3)' do
      restored = 0
      screen = double('screen')
      allow(screen).to receive(:plot_pane) { |kind| expect(kind).to eq(:spectrum); -> { restored += 1 } }
      allow(MB::Sound::UI).to receive(:screen).and_return(screen)
      expect {
        expect { MB::Sound.play(440.hz.sine.until(0.05), quiet: false, plot: true, spectrum: true) }.to output(/Playing/).to_stderr
      }.not_to output.to_stdout
      expect(screen).to have_received(:plot_pane).once
      expect(restored).to eq(1) # the slot it put in comes out again
    end

    it 'gives a friendly error for things it cannot play' do
      expect { MB::Sound.play(Object.new) }.to raise_error(MB::Sound::Playable::Unplayable, /Can't play Object.*help :play/)
      expect { MB::Sound.play(nil) }.to raise_error(ArgumentError, /Nothing to play/)
      expect { MB::Sound.play('no/such/file.flac') }.to raise_error(ArgumentError, /No file/)
      expect { MB::Sound.play(:no_such_preset_here) }.to raise_error(ArgumentError, /No preset or genre/)
      expect { MB::Sound.play(MB::Sound.genre(:dnb).form) }.to raise_error(ArgumentError, /play_form/)
    end

    it 'names the ways an unplayable thing offers' do
      thing = Class.new { def synth = nil }.new
      expect { MB::Sound.play(thing) }.to raise_error(ArgumentError, /x\.synth \{/)
    end

    it 'warns instead of raising in live mode' do
      MB::Sound.live = true
      expect { expect(MB::Sound.play(Object.new)).to eq(nil) }.to output(/Can't play Object.*live mode: ignored/).to_stderr
    ensure
      MB::Sound.live = false
    end

    it 'plays anything with #to_playable' do
      thing = Class.new { def to_playable = MB::Sound.seq(MB::Sound::A4).n32 }.new
      play_quietly(thing)
      expect(out.channel(0).abs.max).to be > 0.001
    end

    it 'starts like bg (without waiting) inside a render block' do
      seconds = MB::Sound.render(MB::Sound::NullOutput.new(channels: 2, sleep: false)) {
        expect(MB::Sound.play(440.hz.sine.until(0.25), plot: false, quiet: true)).to be_a(MB::Sound::Session::Journal::Entry)
      }
      expect(seconds).to be_within(0.02).of(0.25)
    end

    it 'plays a synth preset by name with a demo phrase' do
      skip 'no dnb_pluck preset' unless MB::Sound::GraphIO.find_preset(:dnb_pluck)
      expect { MB::Sound.play(:dnb_pluck, plot: false) }.to output(/demo phrase/).to_stderr
      expect(out.channel(0).abs.max).to be > 0.001
    end

    it 'plays a genre template briefly, then returns' do
      bpm, bar_length = MB::Sound.transport.bpm, MB::Sound.transport.bar_length
      template = MB::Sound.genre(:dnb)
      allow(MB::Sound).to receive(:play_form) { MB::Sound.bg(:try_genre, 220.hz.sine.until(0.05)) } # (setup runs as usual)
      expect(template.seconds.to_f).to be > 90 # so play shortens it
      expect { MB::Sound.play(template, plot: false) }.to output(/genre :dnb.*s of \d+/).to_stderr
      expect(MB::Sound.players).to be_empty
    ensure
      # Template#setup sets the shared transport's tempo and meter
      MB::Sound.transport.bpm = bpm
      MB::Sound.transport.bar_length = bar_length
    end
  end

  describe 'background playback' do
    after(:each) do
      MB::Sound::Session.default.close
      MB::Sound.rewind
    end

    # Waits (up to 5 s) until the named players have started on the
    # default Session's render thread.  A player still waiting to start
    # ("starts at" in #players) stops at once instead of fading, so the
    # examples below that stop or fade a player wait for this instead of a
    # fixed sleep (the panic example lost :a after `sleep 0.05` at a load
    # average of 21: the render thread hadn't started it yet).
    def wait_started(*names)
      deadline = MB::U.clock_now + 5
      started = -> { p = MB::Sound.players; names.all? { |n| p[n] && !p[n].include?('starts at') } }
      sleep 0.01 until started.() || MB::U.clock_now > deadline
      expect(names.map { |n| MB::Sound.players[n] }).to all(be_a(String).and(satisfy { |v| !v.include?('starts at') }))
    end

    describe '#latency' do
      around(:each) do |ex|
        saved = %w[AUDIO_BACKEND AUDIO_PROFILE AUDIO_ADAPTIVE].to_h { |k| [k, ENV.delete(k)] }
        ENV['AUDIO_BACKEND'] = 'null' # miniaudio's null sound card
        ENV['AUDIO_ADAPTIVE'] = '0' # (its wall-clock pulls drop out under load: no queue notices)
        ex.run
      ensure
        saved.each { |k, v| v ? ENV[k] = v : ENV.delete(k) }
      end

      # After the file's before hook, which sets OUTPUT_TYPE=null
      before(:each) { ENV['OUTPUT_TYPE'] = 'device' }

      it 'plays background sounds through a sound card with a latency profile' do
        expect(MB::Sound.latency(:low)).to eq(:low)
        out = MB::Sound::Session.default.output
        expect(out).to be_a(MB::Sound::DeviceOutput)
        expect(out.profile).to eq(:low)
        expect(out.buffer_size).to eq(256)
        # (no argument: what the sound card gets, then the profile;
        # console-offers-1)
        expect { expect(MB::Sound.latency).to eq(:low) }.to output(
          /\AAudio out: null "NULL Playback Device" at 48000 Hz, buffer 256 frames \(latency :low\), period 128, .*\nQueue: .*\nUnderruns \(xruns\): \d+ so far\n\z/
        ).to_stdout
      end

      it 'is also called lag' do
        expect(MB::Sound.lag(:safe)).to eq(:safe)
        expect { expect(MB::Sound.lag).to eq(:safe) }.to output(/buffer 800 frames \(latency :safe\)/).to_stdout
      end

      # (ux-friction-10: the output changes in place; the refusal and its
      # fallback are in session/output_swap_spec.rb)
      it 'switches in place while players run, keeping the session and its players' do
        MB::Sound.latency(:default)
        session = MB::Sound::Session.default
        MB::Sound.bg(:hum, 220.hz.sine.at(0.01))
        wait_started(:hum)
        expect(MB::Sound.latency(:low)).to eq(:low)
        expect(MB::Sound::Session.default).to equal(session)
        expect(session.output.profile).to eq(:low)
        expect(MB::Sound.players.keys).to eq([:hum])
      end
    end

    describe '#use_output' do
      it 'plays background sounds through an output object' do
        out = MB::Sound::NullOutput.new(channels: 2)
        expect(MB::Sound.use_output(out)).to equal(out)
        expect(MB::Sound::Session.default.output).to equal(out)

        MB::Sound.bg(220.hz.sine)
        deadline = MB::U.clock_now + 2
        sleep 0.01 until out.frames_written > 0 || MB::U.clock_now > deadline
        expect(out.frames_written).to be > 0
      end

      it 'opens an output type given as a Symbol' do
        out = MB::Sound.use_output(:null)
        expect(out).to be_a(MB::Sound::NullOutput)
        expect(out.channels).to eq(2)
        expect(MB::Sound::Session.default.output).to equal(out)
      end

      it 'changes the output in place while players run' do
        MB::Sound.bg(:hum, 220.hz.sine.at(0.01))
        session = MB::Sound::Session.default
        wait_started(:hum)
        out = MB::Sound.use_output(:null)
        expect(MB::Sound::Session.default).to equal(session)
        expect(session.output).to equal(out)
        expect(MB::Sound.players.keys).to eq([:hum])
      end

      it 'goes back to the automatic output with nil, closing the old one' do
        out = MB::Sound::NullOutput.new(channels: 2)
        MB::Sound.use_output(out)
        expect(MB::Sound.use_output(nil)).to eq(nil)
        expect(out).to be_closed
        expect(MB::Sound::Session.default.output).not_to equal(out)
      end
    end

    describe '#bg' do
      it 'returns reused player numbers and lists players' do
        a = MB::Sound.bg(220.hz.sine)
        b = MB::Sound.bg(330.hz.sine)
        expect([a, b].map(&:name)).to eq([1, 2])
        expect(MB::Sound.players.keys).to eq([1, 2])

        MB::Sound.stop(a, fade: 0) # an entry stands for its player
        expect(MB::Sound.bg(440.hz.sine).name).to eq(1)
      end

      it 'accepts a name and replaces the player with the same name' do
        expect(MB::Sound.bg(:bass, 220.hz.sine).name).to eq(:bass)
        expect(MB::Sound.bg(:bass, 110.hz.sine).name).to eq(:bass)
        expect(MB::Sound.players.keys).to eq([:bass])
      end

      it 'returns the journal entry, which says where the change lands' do
        MB::Sound.bg(:a, 220.hz.sine)
        MB::Sound::Session.default.transport.seek(1/8r) # mid-bar, so the next graph waits for bar 2
        entry = MB::Sound.bg(:b, 330.hz.sine)
        expect(entry).to be_a(MB::Sound::Session::Journal::Entry)
        expect(entry).to have_attributes(kind: :bg, subject: :b, status: :queued)
        expect(entry.to_s).to eq('bg :b lands 2:1 (queued)')
        expect(MB::Sound.players[:b]).to match(/starts at bar 2/)
      end

      it 'says once in the console how to end a ringing sum with an input that never ends' do
        allow(MB::Sound).to receive(:live?).and_return(true)
        MB::Sound::GraphNode::RingHint.enabled = true
        hit = 330.hz.triangle * MB::Sound.adsr(0.001, 0.05, 0, 0.01)
        expect {
          MB::Sound.bg(:a, 110.hz.sine + hit)
        }.to output(/rings until all of its inputs end, and one never ends.*Ctrl-C.*\.ring\(:first\)/).to_stderr
        expect { MB::Sound.bg(:b, 110.hz.sine + hit) }.not_to output.to_stderr # once
        expect(MB::Sound::GraphNode::RingHint.enabled).to eq(false)
      end

      it 'gives no ringing-sum hint for sums that end, never end anyway, or end with their first input, nor in scripts' do
        allow(MB::Sound).to receive(:live?).and_return(true)
        MB::Sound::GraphNode::RingHint.enabled = true
        hit = -> { 330.hz.triangle * MB::Sound.adsr(0.001, 0.05, 0, 0.01) }
        expect {
          MB::Sound.bg(:a, (110.hz.sine + hit.()).ring(:first))
          MB::Sound.bg(:b, 110.hz.sine + 220.hz.sine)
          MB::Sound.bg(:c, (110.hz.sine + hit.()) * MB::Sound.adsr(0.01, 0.1, 0, 0.1))
          MB::Sound.bg(:d, hit.() + 0.1)
        }.not_to output.to_stderr
        allow(MB::Sound).to receive(:live?).and_return(false)
        expect { MB::Sound.bg(:e, 110.hz.sine + hit.()) }.not_to output.to_stderr
        expect(MB::Sound::GraphNode::RingHint.enabled).to eq(true)
      end

      it 'returns right away' do
        t = MB::U.clock_now
        MB::Sound.bg(440.hz.sine)
        expect(MB::U.clock_now - t).to be < 0.5
      end

      it 'mixes all players into one output' do
        outputs = []
        allow(MB::Sound).to receive(:output).and_wrap_original { |m, **kw| m.call(**kw).tap { |o| outputs << o } }

        MB::Sound.bg(220.hz.sine)
        MB::Sound.bg(330.hz.sine)
        expect(outputs.length).to eq(1)
      end

      it 'rejects :all as a name' do
        expect { MB::Sound.bg(:all, 220.hz.sine) }.to raise_error(ArgumentError, /reserved/)
      end
    end

    describe '#stop' do
      it 'stops the most recently started player with no arguments' do
        MB::Sound.bg(:a, 220.hz.sine)
        MB::Sound.bg(:b, 330.hz.sine)
        expect(MB::Sound.stop(fade: 0)).to have_attributes(kind: :stop, name: :b)
        expect(MB::Sound.stop(fade: 0).name).to eq(:a)
        expect(MB::Sound.stop).to eq([])
      end

      it 'lists what plays and suggests a close name for a player that is not playing (ux-fix-1)' do
        MB::Sound.bg(:bass, 220.hz.sine)
        expect { expect(MB::Sound.stop(:bas, fade: 0)).to eq([]) }.to output(/No background player :bas is playing \(playing: :bass\)\nDid you mean\?  :bass/).to_stderr
        MB::Sound.stop(:all, fade: 0)
      end

      it 'says that a launch point goes in on: where one is given as a name (the maintainer: `stop :lead, :now`)' do
        MB::Sound.bg(:lead, 220.hz.sine)
        r = nil
        expect { r = MB::Sound.stop(:lead, :now, fade: 0) }
          .to output("stop :lead, :now: :now is no player; say when with on: (stop :lead, on: :now), and fade: 0 stops without the fade\n").to_stderr
        expect(r.name).to eq(:lead)
        expect { MB::Sound.stop(:now) }.to output(/No background player :now is playing/).to_stderr
        MB::Sound.track(:beat, MB::Sound.seq(MB::Sound::C3).n4.loop) { |c| c.number }
        expect { MB::Sound.stop(:lead, :beat) }.to output(/\ANo background player :lead .*\nNo background player :beat is playing/).to_stderr
      end

      it 'returns a track whose keys play on, too, where another name is unknown' do
        MB::Sound.track(:lead, MB::Sound.seq(MB::Sound::C3).n4.loop) { |c| c.synth(voices: 1) { |v| v.gate } }
        MB::Sound.bg(:lead, on: :now)
        allow(MB::Sound).to receive(:attach_session_midi)
        MB::Sound.arm(:lead)
        r = nil
        expect { r = MB::Sound.stop(:lead, :now) }.to output(/its clip stops.*\nstop :lead, :now: :now is no player/).to_stderr
        expect(r).to eq([:lead])
        MB::Sound.disarm
      end

      it 'stops named players' do
        MB::Sound.bg(:a, 220.hz.sine)
        MB::Sound.bg(:b, 330.hz.sine)
        expect(MB::Sound.stop(:a, fade: 0).to_s).to match(/\Astop :a landed \d+:/)
        expect(MB::Sound.players.keys).to eq([:b])
      end

      it 'stops everything with :all or #outro' do
        MB::Sound.bg(220.hz.sine)
        MB::Sound.bg(330.hz.sine)
        expect(MB::Sound.stop(:all, fade: 0).map(&:name)).to eq([1, 2])

        MB::Sound.bg(220.hz.sine)
        expect(MB::Sound.outro(fade: 0).name).to eq(1)
        expect(MB::Sound.players).to be_empty
      end

      it 'fades everything out over four bars with #outro' do
        MB::Sound.bg(:a, 220.hz.sine)
        MB::Sound.bg(:b, 330.hz.sine, at: :now)
        wait_started(:a, :b)
        expect(MB::Sound.outro.map(&:name)).to contain_exactly(:a, :b)
        expect(MB::Sound.players.values).to all(end_with('(fading out)'))
      end

      it 'ends everything with #fadeout and no names, as #outro' do
        MB::Sound.bg(:a, 220.hz.sine)
        wait_started(:a)
        expect(MB::Sound.fadeout(fade: 0).name).to eq(:a)
        expect(MB::Sound.players).to be_empty
      end

      it 'fades out only the named players with #fadeout, over four bars by default (gen-ux-1)' do
        MB::Sound.bg(:a, 220.hz.sine, at: :now)
        MB::Sound.bg(:b, 330.hz.sine, at: :now)
        MB::Sound.bg(:c, 440.hz.sine, at: :now)
        deadline = MB::U.clock_now + 5
        # (players waiting to start stop at once; wait for them to start)
        sleep 0.01 until (MB::Sound.players.keys.sort == %i[a b c] && MB::Sound.players.values.none? { |v| v.include?('starts at') }) || MB::U.clock_now > deadline
        expect(MB::Sound.fadeout(:a, :b).map(&:name)).to contain_exactly(:a, :b)
        expect(MB::Sound.players[:a]).to end_with('(fading out)')
        expect(MB::Sound.players[:b]).to end_with('(fading out)')
        expect(MB::Sound.players[:c]).not_to end_with('(fading out)')
        expect(MB::Sound.fadeout(:c, fade: 0).name).to eq(:c)
        expect(MB::Sound.players.keys).to contain_exactly(:a, :b)
        expect { expect(MB::Sound.fadeout(:aa, fade: 0)).to eq([]) }.to output(/No background player :aa is playing .*\nDid you mean\?  :a/).to_stderr
        MB::Sound.stop(:all, fade: 0)
      end

      # (the maintainer's take, 2026-11-21: `fadeout over: 8.bars` was an
      # unknown keyword, `fadeout in: 8.bars` started a 4-bar fade 8 bars
      # later, and "fadeout help does not describe arguments and does not
      # show fade length")
      it 'takes the fade as over: (a length, as level and turn name a span) and says how long it is and where it ends' do
        s = MB::Sound::Session.new(realtime: false, fade_out: MB::Sound::Session::DEFAULT_FADE_OUT) # (the console's default four bars)
        MB::Sound::Session.with_context(session: s) do
          %i[fa fb fc fd].each { |n| MB::Sound.bg(n, 220.hz.sine) }
          4.times { s.process_buffer }
          expect(MB::Sound.fadeout(:fa, over: 8.bars).to_s).to match(/\Astop :fa landed 1:([\d.]+), fading over 8 bars to 9:\1\z/)
          expect(MB::Sound.fadeout(:fb, over: 2.seconds).to_s).to match(/fading over 1 bar to 2:/) # (120 bpm)
          expect(MB::Sound.fadeout(:fc, in: 2.bars).to_s).to match(/\Astop :fc lands 3:[\d.]+ \(queued\), fading over 4 bars to 7:/)
          expect(MB::Sound.stop(:fd, fade: 0).to_s).to match(/\Astop :fd landed 1:[\d.]+\z/)
          expect { MB::Sound.fadeout(:fc, fade: 2, over: 2.bars) }.to raise_error(ArgumentError, /fadeout: give the fade once, fade: \(bars\) or over:/)
          expect { MB::Sound.outro(fade: 2, over: 2.bars) }.to raise_error(ArgumentError, /outro: give the fade once/)
        end
        page = MB::U.remove_ansi(MB::Sound.help(:fadeout).to_s)
        expect(page).to include('fadeout(*names, fade:, over:, at:, on:, in:)').and include('over: 8.bars').and include('fading over 8')
        expect(page).to match(/in:\s.*is not the\s+fade's length/m)
      ensure
        s&.close
        MB::Sound.rewind
      end

      # (ux-friction-9, the maintainer's take of 2026-12-08: `fadeout :bass`,
      # then `fadein :bass` (no such command), `start :bass`, `bg :bass`;
      # later `fadeout :bass, over: 4.bars, curve: :cubic` and the same on
      # stop, unknown keywords)
      it 'brings faded players back with #fadein, the opposite of #fadeout, and says where a fade curve goes' do
        s = MB::Sound::Session.new(realtime: false, fade_out: MB::Sound::Session::DEFAULT_FADE_OUT)
        MB::Sound::Session.with_context(session: s) do
          %i[fa fb].each { |n| MB::Sound.bg(n, 220.hz.sine) }
          MB::Sound.track(:ft, MB::Sound.seq(MB::Sound::C3).n4.loop) { |c| c.number * c.gate * 0.01 }
          MB::Sound.track(:fq, MB::Sound.seq(MB::Sound::E3).n4.loop) { |c| c.number * c.gate * 0.01 }
          MB::Sound.bg(:fq, on: :now)
          4.times { s.process_buffer }
          MB::Sound.fadeout(:fa, fade: 0)
          MB::Sound.fadeout(:fb)
          MB::Sound.fadeout(:fq)
          4.times { s.process_buffer }
          expect(s.players[:fb]).to end_with('(fading out)')

          entry = MB::Sound.fadein(:fa)
          expect(entry).to have_attributes(kind: :resume, subject: :fa)
          expect(entry.to_s).to match(/\Aresume :fa lands 2:1 \(queued\)/)
          back = MB::Sound.fadein(:fb, over: 2.bars, on: :now) # (from where its fade is)
          expect(back).to have_attributes(kind: :resume, subject: :fb)
          # (a track still fading turns around too, rather than starting its clip again)
          expect(MB::Sound.fadein(:fq)).to have_attributes(kind: :resume, subject: :fq)
          expect(MB::Sound.fadein(:ft).to_s).to start_with('bg :ft lands') # (a track never played: its clip, as bg :ft)
          expect { expect(MB::Sound.fadein(:nope)).to be_nil }.to output(/No background player to resume :nope/).to_stderr
          150.times { s.process_buffer } # (past bar 2, where they land)
          expect(s.players.keys).to include(:fa, :fb, :ft, :fq)
          expect(s.players.values).to all(satisfy { |v| !v.end_with?('(fading out)') && !v.include?('starts at') })

          # (a fade's curve goes on the fader; the spelling it gives works)
          %i[fadeout stop fadein outro].each do |cmd|
            e = (MB::Sound.public_send(cmd, *(cmd == :outro ? [] : [:fa]), over: 4.bars, curve: :cubic) rescue $!)
            expect(MB::Sound::ErrorFormat.summary(e)).to eq(
              "ArgumentError: unknown keyword: :curve (did you mean level :bass, 0, over: 4.bars, curve: :cubic (a shaped fade moves the track's fader; " \
              'fadeout and stop fade in straight gain ramps), then stop :bass, in: 4.bars (and level :bass, 0.db before it plays again)?)'
            ), cmd.inspect
          end
          expect(MB::Sound.level(:fa, 0, over: 4.bars, curve: :cubic)).to be_a(MB::Sound::Session::Journal::Entry)
          expect(MB::Sound.stop(:fa, in: 4.bars)).to have_attributes(kind: :stop)
          expect(MB::Sound.level(:fa, 0.db)).to be_a(MB::Sound::Session::Journal::Entry)
        end
        page = MB::U.remove_ansi(MB::Sound.help(:fadein).to_s)
        expect(page).to include('fadein(*names, fade:, over:, at:, on:, in:)').and include('fadein :bass')
        # (help 'fade in' found bg and Sample#stretch, not this)
        expect(MB::U.remove_ansi(MB::Sound.help('fade in').to_s)).to include('fadein')
      ensure
        s&.close
        MB::Sound.rewind
      end

      it 'no longer has #hush' do
        expect(MB::Sound).not_to respond_to(:hush)
      end

      it 'fades out over four bars by default' do
        MB::Sound.bg(:a, 220.hz.sine)
        wait_started(:a)
        MB::Sound.stop(:a)
        expect(MB::Sound.players[:a]).to end_with('(fading out)')
        expect(MB::Sound::Session.default.fade_out).to eq(4)
      end

      it 'can fade out over a given number of bars' do
        MB::Sound.bg(:a, 220.hz.sine)
        wait_started(:a)
        expect(MB::Sound.stop(:a, fade: 1/10r).name).to eq(:a)
        expect(MB::Sound.players[:a]).to end_with('(fading out)')
        deadline = MB::U.clock_now + 5
        sleep 0.05 until MB::Sound.players.empty? || MB::U.clock_now > deadline
        expect(MB::Sound.players).to be_empty
      end

      it 'stops everything right away with #panic, including fading and waiting players' do
        MB::Sound.bg(:a, 220.hz.sine)
        MB::Sound.bg(:b, 330.hz.sine)
        # (both start at bar 1 of the idle Session; a player still waiting
        # stops at once, and panic counts a waiting one as a cancelled
        # queued change: console_results_spec)
        wait_started(:a, :b)
        MB::Sound.stop(:a)                       # fading out over four bars
        expect(MB::Sound.players.keys).to contain_exactly(:a, :b)
        expect(MB::Sound.players[:a]).to end_with('(fading out)')

        entries = nil
        expect { entries = MB::Sound.panic }.to output("panic: stopped 2 players\n").to_stderr
        expect(entries.map { |e| [e.kind, e.name] }).to contain_exactly([:stop, :a], [:stop, :b])
        expect(MB::Sound.players).to be_empty
        expect(MB::Sound::Session.default).to be_idle
      end

      it 'keeps master effects but clears their tails with #panic' do
        MB::Sound.bg(:a, 220.hz.sine)
        MB::Sound.master(at: :now) { |mix| mix.delay(0.5) }
        sleep 0.05 until MB::Sound.master.start_with?('master:')

        expect { MB::Sound.panic }.to output(/\Apanic: stopped 1 player/).to_stderr
        expect(MB::Sound.master).to start_with('master:')
        expect(MB::Sound::Session.default.instance_variable_get(:@master_chains).length).to be <= 2
      end

      it 'warns about unknown players' do
        expect(MB::Sound).to receive(:warn).with(/No background player 12345/)
        expect(MB::Sound.stop(12345)).to eq([])
      end
    end
  end

  describe '#master' do
    after(:each) do
      MB::Sound::Session.default.close
      MB::Sound.rewind
    end

    it 'sets, shows, and removes master effects' do
      # (the default Session is realtime: its live output has the safety limiter)
      expect(MB::Sound.master).to eq('bypass (live output: a safety limiter at -1 dBFS until a master chain is set; master { it } plays the mix unprocessed)')
      expect(MB::Sound.master { |mix| mix.softclip }.data[:description]).to start_with('master:')
      expect(MB::Sound.master).to start_with('master:')
      expect(MB::Sound::Session.default.master_active?).to eq(true)
      MB::Sound.master(nil)
      deadline = MB::U.clock_now + 2
      sleep 0.01 until MB::Sound.master.start_with?('bypass') || MB::U.clock_now > deadline
      expect(MB::Sound.master).to start_with('bypass (live output: a safety limiter')
    end

    it 'is also available as master_fx' do
      expect(MB::Sound.master_fx(false).data[:description]).to eq('bypass')
    end

    it 'rejects a block and a value together, or other values' do
      expect { MB::Sound.master(nil) { |m| m } }.to raise_error(ArgumentError, /not both/)
      expect { MB::Sound.master(5) }.to raise_error(ArgumentError, /got 5/)
    end
  end

  describe '#wait' do
    let(:session) { MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: :virtual), buffer_size: 800, realtime: true) }

    after do
      session.close
      MB::Sound.rewind
    end

    def within(&block)
      MB::Sound::Session.with_context(session: session, &block)
    end

    it 'returns right away if nothing is playing' do
      within { expect(MB::Sound.wait).to eq(true) }
    end

    it 'waits for sounds to end and the mix to be quiet for a second' do
      frames = 0
      session.add_tap { |mix| frames += mix[0].length }
      within do
        MB::Sound.bg(1.constant.until(0.1))
        expect(MB::Sound.wait).to eq(true)
      end
      expect(session).to be_idle
      expect(frames).to be >= (48000 * (0.1 + MB::Sound::QuietRun::QUIET_SECONDS)).round # (exact on the virtual clock)
    end

    it 'stops waiting for a tail that never ends after the tail limit' do
      stub_const('MB::Sound::Session::Master::MAX_TAIL_SECONDS', 1) # instead of 10 s of rendering
      within do
        MB::Sound.bg(1.constant.until(0.05))
        MB::Sound.master(at: :now) { |mix| mix.delay(0.1, feedback: 1, dry: 1, wet: 1) }
        expect(MB::Sound.wait(timeout: 30)).to eq(true)
      end
    end

    it 'gives up after a timeout' do
      paced = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2), buffer_size: 800, realtime: true)
      MB::Sound::Session.with_context(session: paced) do
        MB::Sound.bg(1.constant)
        t = MB::U.clock_now
        expect(MB::Sound.wait(timeout: 0.2)).to eq(false)
        expect(MB::U.clock_now - t).to be_between(0.2, 1)
      end
    ensure
      paced&.close
    end

    it 'refuses to wait inside a scheduled block' do
      MB::Sound::Session.with_context(session: session, batch: []) do
        expect { MB::Sound.wait }.to raise_error(/scheduled block/)
      end
    end
  end

  describe '#swap' do
    after(:each) do
      MB::Sound::Session.default.close
      MB::Sound.rewind
    end

    let(:bass) { MB::Sound.seq(MB::Sound::C2).n4.loop }

    it 'swaps a clip in a background player' do
      MB::Sound.bg(:bass, bass.tone)
      expect(MB::Sound.swap(:bass, MB::Sound.seq(MB::Sound::D2).n4.loop).name).to eq(:bass)
      expect(MB::Sound.swap(:bass, bass => MB::Sound.seq(MB::Sound::E2).n4.loop, at: :now).name).to eq(:bass)
    end

    it 'rejects missing or doubled arguments' do
      expect { MB::Sound.swap(:bass) }.to raise_error(ArgumentError, /Pass a new clip/)
      expect { MB::Sound.swap(:bass, bass, bass => bass) }.to raise_error(ArgumentError, /not both/)
      expect { MB::Sound.swap(:nope, bass) }.to raise_error(ArgumentError, /No background player/)
    end
  end

  # ux-notes-1: the maintainer's take of 2026-10-31 tried to put
  # `riff.loop.echo(...)` on a track's instrument with swap, cue, bg, play,
  # swap({bowl: ...}), wire, and connect; cue and bg played the stream on
  # the default patch, replacing the instrument at launch
  describe 'a clip transform\'s stream on a track, and the guesses around it' do
    before do
      @session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false)
      MB::Sound::Session.with_context(session: @session) do
        MB::Sound.track(:bowl, :init)
        MB::Sound.bg(:bowl, MB::Sound.seq(MB::Sound::C3).n4.loop)
      end
      20.times { @session.process_buffer }
    end

    after do
      @session.close
      MB::Sound.rewind
    end

    let(:riff) { MB::Sound.seq(MB::Sound::C2, MB::Sound::A2).n8.loop }
    let(:stream) { riff.stream.arp(:up) }

    def in_session(&block) = MB::Sound::Session.with_context(session: @session, &block)

    it 'plays a clip\'s echo on the track\'s instrument with swap, cue, and bg (Clip#echo is a Clip)' do
      echoed = riff.echo(3.n16, 2, pitch: 5.st, velocity: 0.5)
      expect(echoed).to be_a(MB::Sound::Sequence::Clip)
      expect(echoed.events).to eq(riff.bake(MB::Sound.echo(3.n16, 2, pitch: 5.st, velocity: 0.5)).events)
      in_session { MB::Sound.swap(:bowl, echoed, at: :now) }
      20.times { @session.process_buffer }
      expect(@session.arrangement.tracks[:bowl].patch?).to eq(true)
      expect(@session.players[:bowl]).not_to include('MIDI')
      in_session { MB::Sound.cue(:bowl, riff.echo(1.n8, 1)) }
      in_session { MB::Sound.bg(:bowl, riff.echo(1.n16, 1)) }
      40.times { @session.process_buffer }
      expect(@session.players.values).to all(satisfy { |d| !d.include?('MIDI') })
    end

    it 'refuses a clip\'s live stream (arp) on bg, cue, and swap, naming the clip form, and leaves the instrument playing' do
      %i[bg cue swap].each do |cmd|
        expect { in_session { MB::Sound.public_send(cmd, :bowl, stream) } }.to raise_error(ArgumentError,
          /#{cmd} :bowl: arp\(.*live MIDI stream of a clip \(clip\.stream\.arp\(\.\.\.\) makes one\).*`riff\.arp\(\.\.\.\)` gives a clip/)
      end
      # (clip-baked-1: the key-following transforms stay streams; the bake fixes the key)
      expect { in_session { MB::Sound.bg(:bowl, riff.snap(:minor)) } }.to raise_error(ArgumentError,
        /snap\(.*\(clip\.snap\(\.\.\.\) returns one: it follows the session key as it plays\).*`riff\.bake\(snap\(\.\.\.\)\)` \(the key is then fixed as it is now\)/)
      expect { in_session { MB::Sound.bg(:bowl, riff.stream) } }.to raise_error(ArgumentError, /pass the clip itself: `riff` instead of `riff\.stream`/)
      expect { in_session { MB::Sound.bg(:bowl, MB::Sound::Notes.new(MB::Sound::MIDI::Stream.new(MB::Sound::MIDI::LiveSource.new(MB::Sound::MIDI::VirtualInput.new)))) } }.to raise_error(ArgumentError, /live MIDI, not a clip.*arm :bowl \(or wire :bowl, stream\).*capture :bowl \(or rec 4\)/) if defined?(MB::Sound::MIDI::VirtualInput)
      40.times { @session.process_buffer }
      expect(@session.players.keys).to eq([:bowl])
      expect(@session.players[:bowl]).not_to include('MIDI')
      expect(@session.arrangement.tracks[:bowl].patch?).to eq(true)
    end

    # clip-baked-1: the maintainer's `bg :keys, L.gen.chord_pad.call.doubletime.strum`
    # (2026-12-06) refused the Stream; "I'd like the generator to be able to
    # run and vary itself forever still with strum"
    it 'plays a generator clip\'s strum on the track\'s instrument with bg, a new strummed chord every cycle' do
      old_bpm = @session.transport.bpm
      @session.transport.bpm = 300 # (18 one-bar cycles in 15 s; the strum's 30 ms is read at this tempo)
      expect(MB::Sound::Sequence.current_transport.bpm).to eq(300) if MB::Sound::Sequence.current_transport.equal?(@session.transport)
      clip = in_session { MB::Sound::L.gen.chord_pad.call.doubletime.strum }
      expect(clip).to be_a(MB::Sound::Sequence::Clip)
      in_session { MB::Sound.bg(:bowl, clip) }
      src = nil
      until src
        @session.process_buffer
        src = @session.timeline_nodes_of(:bowl).grep(MB::Sound::MIDI::ClipSource).find { |n| n.clip.equal?(clip) }
        raise 'the clip never started' if @session.frame > 48_000 * 10
      end
      expect(@session.players[:bowl]).not_to include('MIDI')
      expect(@session.arrangement.tracks[:bowl].patch?).to eq(true)

      log = []
      allow(src).to receive(:read_events).and_wrap_original { |m, from, to|
        m.call(from, to).tap { |events| log.concat(events.select(&:note_on?).map { |e| [e.note, e.time] }) }
      }
      bar_seconds = @session.transport.seconds_of(@session.transport.bar_length).to_f
      first_bar = @session.transport.bar
      @session.process_buffer until @session.transport.bar >= first_bar + 17
      chords = log.group_by { |_, t| (t.to_f / bar_seconds + 1e-6).floor }.values.select { |c| c.length >= 3 }
      expect(chords.length).to be >= 16
      chords.each do |c|
        times = c.sort_by(&:first).map(&:last)
        expect(times).to eq(times.sort)
        expect((times.last - times.first).to_f).to be_within(1e-6).of(0.03)
      end
      expect(chords.map { |c| c.map(&:first).sort }.uniq.length).to be > 4
      expect(@session.players[:bowl]).not_to include('MIDI')
    ensure
      @session.transport.bpm = old_bpm if old_bpm
    end

    it 'says swap takes the name first for swap({bowl: clip}) and play takes one sound' do
      expect { in_session { MB::Sound.swap({ bowl: stream }) } }.to raise_error(ArgumentError, /swap :bowl, clip/)
      expect { in_session { MB::Sound.play(:bowl, stream) } }.to raise_error(ArgumentError, /play takes one sound \(got 2\); for a clip on :bowl's instrument: bg :bowl, clip/)
    end

    it 'starts a track whose one-shot clip ended or that was stopped, as bg, and says a comma for `swap :bowl. seq(...)` (gen-ux-1)' do
      in_session { MB::Sound.swap(:bowl, MB::Sound.seq(MB::Sound::C3).n16, at: :now) }
      @session.process_buffer while @session.playing_after_queue?(:bowl) && @session.frame < 48_000 * 30
      expect(@session.playing_after_queue?(:bowl)).to eq(false)
      # (the maintainer, 2026-11-17: "swap on a track that's not playing
      # should act like bg instead of displaying an error")
      entry = in_session { MB::Sound.swap(:bowl, riff, at: :now) }
      expect(entry.kind).to eq(:bg)
      expect(@session.playing_after_queue?(:bowl)).to eq(true)
      @session.process_buffer
      expect(@session.arrangement.tracks[:bowl].clip).to eq(riff)
      expect(@session.players[:bowl]).not_to include('MIDI')
      # Stopped: starts again with the new clip, at swap's launch point
      in_session { MB::Sound.stop(:bowl, fade: 0) }
      @session.process_buffer
      expect(@session.playing_after_queue?(:bowl)).to eq(false)
      other = MB::Sound.seq(MB::Sound::E3, MB::Sound::G3).n8.loop
      bar = @session.transport.bar
      entry = in_session { MB::Sound.swap(:bowl, other, on: :bar) }
      expect(entry.kind).to eq(:bg)
      expect(entry.to_s).to match(/lands #{bar + 1}:1/)
      @session.process_buffer until @session.transport.bar > bar
      @session.process_buffer
      expect(@session.players.keys).to include(:bowl)
      expect(@session.arrangement.tracks[:bowl].clip).to eq(other)
      # old => new pairs need clips playing
      in_session { MB::Sound.stop(:bowl, fade: 0) }
      @session.process_buffer
      @session.forget(:bowl) if @session.resumable?(:bowl)
      expect { in_session { MB::Sound.swap(:bowl, other => riff) } }.to raise_error(ArgumentError, /isn't playing, so there are no clips to pair.*bg :bowl, clip/)
      e = (MB::Sound.module_eval('swap :bowl. seq(C2)') rescue $!)
      expect(MB::Sound::ErrorFormat.summary(e)).to end_with('(did you mean :bowl, seq(...) (a comma after :bowl, not a period)?)')
    end

    it 'suggests the Symbol for a bare track name, swap for attach, and swap for a clip given to wire and connect' do
      in_session do
        e = (MB::Sound.module_eval('bowl.clip') rescue $!)
        expect(MB::Sound::ErrorFormat.summary(e)).to eq("NameError: undefined local variable or method 'bowl' (did you mean :bowl, the track's name?)")
        e = (MB::Sound.module_eval('attach :bowl, 1') rescue $!)
        expect(MB::Sound::ErrorFormat.summary(e)).to eq(
          "NoMethodError: undefined method 'attach' (did you mean swap :bowl, clip (a clip on :bowl's instrument, at its next launch point; bg :bowl, clip starts a stopped track) " \
          "or wire :bowl, stream (a MIDI stream into :bowl's instrument)?)"
        )
        # (wire and connect are commands since wire-1: a clip gets the swap hint)
        %w[wire connect].each do |w|
          expect { MB::Sound.module_eval("#{w} :bowl, seq(C3).n4.loop") }.to raise_error(ArgumentError, /a clip plays on :bowl's instrument with swap :bowl, clip/)
        end
        e = (MB::Sound.module_eval('nosuchname_here') rescue $!)
        expect(MB::Sound::ErrorFormat.summary(e)).not_to include('the track')
      end
    end
  end

  # (ux-friction-3, the maintainer's note "this is really effing annoying":
  # `swap :drums, euclid(8, 8)` replaced the loop with a one-bar clip that
  # played once; `swap :drums, euclid(8, 8).loop` then said the clip had
  # ended; `swap kit, euclid` named the kit as a player)
  describe 'swap on a track whose one-shot clip has ended' do
    before do
      @session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 1, sleep: false), transport: MB::Sound::Sequence::Transport.new(bpm: 120),
                                        channels: 1, buffer_size: 800, realtime: false, master_gain: 1)
      in_session do
        # (a four-second release: the voice rings long after its clip ends)
        MB::Sound.track(:drums) { |v| v.hz.sine * v.env(0, 0, 1, 4.0).no_velocity }
        MB::Sound.bg(:drums, MB::Sound.seq(MB::Sound::C3).n16, on: :now)
      end
      # (the sixteenth note is over after a quarter second; the tail rings)
      30.times { @session.process_buffer }
    end

    after do
      @session.close
      MB::Sound.rewind
    end

    def in_session(&block) = MB::Sound::Session.with_context(session: @session, &block)

    it 'starts the track again with the new clip, as bg, while only the tail rings, saying so' do
      expect(@session.players.keys).to include(:drums)
      expect(@session.swap_unheard?(:drums)).to eq(true)
      loop_clip = MB::Sound.seq(MB::Sound::E3).n8.loop
      allow(MB::Sound).to receive(:live?).and_return(true)
      entry = nil
      expect { entry = in_session { MB::Sound.swap(:drums, loop_clip, on: :bar) } }.to output(
        /swap :drums: :drums's clip had ended \(only its tail rang\); starting it again with the new clip \(as bg :drums, clip\)/
      ).to_stdout
      expect(entry.kind).to eq(:bg)
      bar = @session.transport.bar
      @session.process_buffer until @session.transport.bar > bar
      4.times { @session.process_buffer }
      expect(@session.arrangement.tracks[:drums].clip).to eq(loop_clip)
      expect(@session.swap_unheard?(:drums)).to eq(false)
      # Undone as a bg is: the player that rang out comes back (or none)
      in_session { MB::Sound.undo }
      4.times { @session.process_buffer }
      expect(@session.arrangement.tracks[:drums].clip).not_to eq(loop_clip)
    end

    it 'says a one-shot clip swapped in plays once' do
      loop_clip = MB::Sound.seq(MB::Sound::E3).n8.loop
      in_session { MB::Sound.swap(:drums, loop_clip, on: :now) }
      4.times { @session.process_buffer }
      allow(MB::Sound).to receive(:live?).and_return(true)
      expect { in_session { MB::Sound.swap(:drums, MB::Sound.euclid(8, 8)) } }.to output(
        /swap :drums: .* plays once \(a one-shot clip; \.loop repeats it\)/
      ).to_stdout
      expect { in_session { MB::Sound.swap(:drums, MB::Sound.euclid(3, 8).loop) } }.not_to output(/plays once/).to_stdout
    end

    it 'says a sound in the name\'s place is not a name, naming the track that plays it' do
      path = SF2Writer.write(tmp_path('kit.sf2'), samples: [{ name: 's', data: SF2Writer.sine(200, 400) }],
                                                  instruments: [{ name: 'I', zones: [{ sample_id: 0 }] }],
                                                  presets: [{ name: 'Standard', bank: 128, program: 0, zones: [{ instrument: 0 }] }])
      kit = MB::Sound.sf2(path)
      in_session { MB::Sound.track(:kick, kit) }
      expect { in_session { MB::Sound.swap(kit, MB::Sound.euclid(3, 8)) } }.to raise_error(
        ArgumentError, /\Aswap takes a track's or player's name first \(a Symbol\), not a sound \(got a Sampler::SF2::Font\); track :kick plays it: swap :kick, clip\z/
      )
      other = MB::Sound.sf2(path)[128, 0]
      expect { in_session { MB::Sound.swap(other, MB::Sound.euclid(3, 8)) } }.to raise_error(ArgumentError, /not a sound \(got a Sampler::Instrument\) \(swap :drums, clip\)\z/)
      # (and the sampler's missing source: ux-friction-3's first error)
      e = (kit.sampler(voices: 8) rescue $!)
      expect(MB::Sound::ErrorFormat.summary(e)).to include('did you mean kit.sampler(clip, voices: 8)', 'track :drums, kit already plays the kit\'s clips on 8 voices')
    end
  end

  # (gen-ux-1 round 2, the maintainer, 2026-11-21: "don't make me type bg
  # first and then swap")
  describe 'swap and track over a bg graph' do
    before do
      @session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 1, sleep: false), transport: MB::Sound::Sequence::Transport.new(bpm: 120),
                                        channels: 1, buffer_size: 800, realtime: false, master_gain: 1)
      in_session { MB::Sound.bg(:hum, 220.hz.sine.at(0.1), on: :now) }
      10.times { @session.process_buffer }
    end

    after do
      @session.close
      MB::Sound.rewind
    end

    def in_session(&block) = MB::Sound::Session.with_context(session: @session, &block)

    # Renders until the timeline passes the next bar line.
    def next_bar
      bar = @session.transport.bar
      @session.process_buffer until @session.transport.bar > bar
      @session.process_buffer
    end

    it 'replaces a bg graph with swap, or starts one, as bg at the launch point' do
      entry = in_session { MB::Sound.swap(:hum, 330.hz.sine.at(0.1)) }
      expect(entry.kind).to eq(:bg)
      expect(entry.to_s).to match(/lands 2:1/)
      expect(@session.players[:hum]).to include('freq=220')
      next_bar
      expect(@session.players[:hum]).to include('freq=330')
      expect(@session.players.keys).to eq([:hum])

      entry = in_session { MB::Sound.swap(:buzz, 55.hz.square.at(0.05), at: :now) }
      expect(entry.kind).to eq(:bg)
      @session.process_buffer
      expect(@session.players.keys).to contain_exactly(:hum, :buzz)

      # A clip for a graph that plays none still says so
      expect { in_session { MB::Sound.swap(:hum, MB::Sound.seq(MB::Sound::C4).loop) } }.to raise_error(ArgumentError, /doesn't play any clips/)
    end

    it 'gives a track defined over a playing bg graph the name and the sound, at its launch point' do
      expect(in_session { MB::Sound.track(:hum, 330.hz.sine.at(0.1)) }).to eq(:hum)
      expect(@session.players[:hum]).to include('freq=220')
      next_bar
      expect(@session.players[:hum]).to include('freq=330')
      expect(@session.players.keys).to eq([:hum])
      expect(@session.arrangement.tracks[:hum]).not_to be_nil
      in_session { MB::Sound.stop(:hum, fade: 0) }
      @session.process_buffer
      in_session { MB::Sound.bg(:hum) }
      next_bar
      expect(@session.players[:hum]).to include('freq=330')

      # A patch with a clip plays it in place of the graph
      in_session { MB::Sound.bg(:drone, 110.hz.sine.at(0.1), on: :now) }
      @session.process_buffer
      in_session { MB::Sound.track(:drone, MB::Sound.seq(MB::Sound::C4).n4.loop) { |c| c.tone.saw.at(0.1) * c.env } }
      next_bar
      expect(@session.players[:drone]).not_to include('freq=110')

      # A patch with nothing to play leaves the graph playing
      in_session { MB::Sound.bg(:pad, 165.hz.sine.at(0.1), on: :now) }
      @session.process_buffer
      in_session { MB::Sound.track(:pad) { |c| c.tone.saw.at(0.1) * c.env } }
      next_bar
      expect(@session.players[:pad]).to include('freq=165')
    end
  end

  describe '#resume, #stopped, and #forget' do
    after(:each) do
      MB::Sound::Session.default.close
      MB::Sound.rewind
    end

    it 'resumes a stopped named player' do
      MB::Sound.bg(:pad, 220.hz.sine)
      MB::Sound.stop(:pad, fade: 0)
      expect(MB::Sound.stopped.keys).to eq([:pad])
      expect(MB::Sound.resume(:pad).name).to eq(:pad)
      expect(MB::Sound.players.keys).to eq([:pad])
      expect(MB::Sound.forget).to eq([])
    end

    it 'warns when there is nothing to resume' do
      expect(MB::Sound).to receive(:warn).with(/nothing has been stopped/)
      expect(MB::Sound.resume).to be_nil
      expect(MB::Sound).to receive(:warn).with(/:nope/)
      expect(MB::Sound.resume(:nope)).to be_nil
    end
  end

  describe '#visualize' do
    after(:each) do
      MB::Sound::Session.default.close
      MB::Sound.rewind
    end

    # A $stdout standing in for a 30x100 terminal, keeping what's written.
    def fake_terminal
      Class.new(StringIO) {
        def tty? = true
        def winsize = [30, 100]
      }.new
    end

    # (play-ui-1: a band of the terminal UI replaced the old text meters)
    it 'shows the mix on a band of meters and a scope until its stop callable says so, then takes the band down' do
      MB::Sound.bg(220.hz.sine)
      io = fake_terminal
      $stdout = io
      t = MB::U.clock_now
      result = MB::Sound.visualize(stop: -> { MB::U.clock_now - t > 0.5 })
      $stdout = STDOUT
      expect(result[:frames]).to be > 0
      expect(io.string).to include('MASTER', 'SCOPE')
      expect(MB::Sound::Session.default.ui_feed).to be_nil
    ensure
      $stdout = STDOUT
    end

    it 'shows a spectrum with spectrum: true, and returns on Ctrl-C' do
      MB::Sound.bg(220.hz.sine)
      io = fake_terminal
      $stdout = io
      t = MB::U.clock_now
      result = MB::Sound.visualize(spectrum: true, stop: -> { raise Interrupt if MB::U.clock_now - t > 0.3 })
      $stdout = STDOUT
      expect(result).to include(:frames, :fps)
      expect(io.string).to include('SPECTRUM')
    ensure
      $stdout = STDOUT
    end

    it "plots inline images with graphical: true, each buffer after the output's latency, when it is heard" do
      out = MB::Sound::NullOutput.new(channels: 2)
      out.define_singleton_method(:latency) { 0.2 }
      MB::Sound.use_output(out)
      MB::Sound.bg(220.hz.sine)

      start = MB::U.clock_now
      first = nil
      plotted = []
      allow_any_instance_of(MB::Sound::PlotOutput).to receive(:plot) { |_, data|
        first ||= MB::U.clock_now
        plotted << data
        raise Interrupt if plotted.length == 3
      }
      allow($stdout).to receive(:write)

      result = MB::Sound.visualize(graphical: true)
      expect(first - start).to be >= 0.18
      expect(result[:frames]).to eq(2)
      expect(plotted.uniq(&:object_id).length).to eq(3) # never the same buffer twice
      expect(MB::Sound::Session.default.instance_variable_get(:@taps)).to be_empty
    end

    it 'is also called vis' do
      expect(MB::Sound.method(:vis)).to eq(MB::Sound.method(:visualize))
    end

    it 'warns and returns if nothing has been played in the background' do
      expect(MB::Sound).to receive(:warn).with(/Nothing is playing/)
      expect(MB::Sound.visualize).to be_nil
    end
  end

  describe '#render' do
    let(:filename) { tmp_path('render_spec.flac') }

    # These check render's timing and mixing at unity gain; the master bus
    # gain (reset before each example by spec_helper) is checked below.
    before { MB::Sound.master_gain(1) }

    it 'renders to an output object instead of a file, closing it at the end' do
      out = MB::Sound::NullOutput.new(channels: 2, sleep: false)
      expect(MB::Sound.render(out, 1.constant, seconds: 0.1)).to eq(0.1)
      expect(out.frames_written).to eq(4800)
      expect(out).to be_closed
    end

    # fuzz-fixes-1 (the Session fuzzer's find): the frames left to the end
    # bar were an exact Rational times the output's Float rate, so 204
    # frames came out 204.00000000000003 and ceil rendered one more (in
    # 3/4 at 120 BPM with 367-frame buffers)
    [800, 367, 128].each do |size|
      it "ends a bars: render exactly on the end bar (#{size}-frame buffers, 3/4)" do
        out = MB::Sound::NullOutput.new(channels: 2, sleep: false)
        MB::Sound.render(out, bars: 3, buffer_size: size) { MB::Sound.bpm 120; MB::Sound.meter 3, 4; MB::Sound.bg(:a, 0.1.constant) }
        expect(out.frames_written).to eq(3 * 3 * 24000)
      end
    end

    describe 'time limits' do
      # Instead of 10 minutes of rendering
      before { stub_const('MB::Sound::PlaybackMethods::MAX_RENDER_SECONDS', 0.5) }

      let(:out) { MB::Sound::NullOutput.new(channels: 2, sleep: false) }

      it 'stops endless sounds without bars: or seconds: at MAX_RENDER_SECONDS with a warning' do
        expect {
          expect(MB::Sound.render(out, 0.1.constant)).to eq(0.5)
        }.to output(/after 0.5 seconds; pass bars: or seconds:/).to_stderr
        expect(out.frames_written).to eq(24000)
      end

      it 'names .ring(:first) when a ringing sum with an input that never ends reaches MAX_RENDER_SECONDS' do
        hit = 330.hz.triangle * MB::Sound.adsr(0.001, 0.05, 0, 0.01)
        expect {
          expect(MB::Sound.render(out, 110.hz.sine.at(0.1) + hit)).to eq(0.5)
        }.to output(/after 0.5 seconds; pass bars: or seconds:.*\n.*never ends.*\.ring\(:first\)/).to_stderr
        expect {
          MB::Sound.render(MB::Sound::NullOutput.new(channels: 2, sleep: false), (110.hz.sine.at(0.1) + hit).ring(:first))
        }.not_to output.to_stderr
      end

      it 'always reaches the end bar and its tail with bars:, past MAX_RENDER_SECONDS' do
        stub_const('MB::Sound::Session::Master::MAX_TAIL_SECONDS', 0.25)
        song = proc do
          MB::Sound.bg(:pad, 0.1.constant)
          MB::Sound.master { |mix| mix.delay(0.1, feedback: 1, dry: 1, wet: 1) }
          # Two passes over bar 1 before bar 2: 3 bars of time for bars: 2
          MB::Sound.at_bar(2) { MB::Sound.seek 1 }
        end

        expect {
          expect(MB::Sound.render(out, bars: 2, bpm: 240, &song)).to eq(3)
        }.not_to output.to_stderr
        expect(out.frames_written).to eq(3 * 48000)

        out2 = MB::Sound::NullOutput.new(channels: 2, sleep: false)
        expect {
          expect(MB::Sound.render(out2, bars: 2, bpm: 240, tail: true, &song)).to eq(3.25)
        }.not_to output.to_stderr
        expect(out2.frames_written).to eq(3.25 * 48000)
      end

      it 'stops a bars: render that never reaches its end bar at max_seconds:, tail included, without a warning' do
        song = proc do
          MB::Sound.bg(:pad, 0.1.constant)
          MB::Sound.master { |mix| mix.delay(0.1, feedback: 1, dry: 1, wet: 1) }
          # A seek back to bar 1 every half bar: bar 3 never comes
          MB::Sound.every(1/2r) { MB::Sound.seek 1 }
        end

        expect {
          expect(MB::Sound.render(out, bars: 2, bpm: 120, max_seconds: 0.75, tail: true, &song)).to eq(0.75)
        }.not_to output.to_stderr
        expect(out.frames_written).to eq(36000)
      end

      it 'caps seconds: and endless renders at max_seconds:' do
        expect(MB::Sound.render(out, 0.1.constant, seconds: 1, max_seconds: 0.25)).to eq(0.25)
        out2 = MB::Sound::NullOutput.new(channels: 2, sleep: false)
        expect {
          expect(MB::Sound.render(out2, 0.1.constant, max_seconds: 0.75)).to eq(0.75)
        }.not_to output.to_stderr
        expect { MB::Sound.render(out2, 0.1.constant, max_seconds: 0) }.to raise_error(ArgumentError, /max_seconds/)
      end
    end

    describe 'with loudness:' do
      it 'normalizes the file to a number of LUFS or a named target' do
        expect(MB::Sound.render(filename, 1000.hz.sine.at(-30.db), seconds: 2, loudness: -16)).to eq(2)
        expect(MB::Sound.loudness(filename).integrated).to be_within(0.05).of(-16)

        MB::Sound.render(filename, 1000.hz.sine.at(-30.db), seconds: 2, loudness: :ebu_r128, overwrite: true)
        expect(MB::Sound.loudness(filename).integrated).to be_within(0.05).of(-23)
      end

      it 'warns when the true peak would pass the ceiling, or reduces the gain with peak: :reduce' do
        expect {
          MB::Sound.render(filename, 1000.hz.sine.at(-30.db), seconds: 1, loudness: -0.5)
        }.to output(/-1.0 dBTP; no limiter/).to_stderr

        expect {
          MB::Sound.render(filename, 1000.hz.sine.at(-30.db), seconds: 1, loudness: -0.5, peak: :reduce, overwrite: true)
        }.to output(/gain reduced/).to_stderr
        expect(MB::Sound.loudness(filename).true_peak).to be_within(0.05).of(-1)
      end

      it 'needs a filename' do
        out = MB::Sound::NullOutput.new(channels: 2, sleep: false)
        expect { MB::Sound.render(out, 1.constant, seconds: 0.1, loudness: -14) }.to raise_error(ArgumentError, /filename/)
        expect { MB::Sound.render(filename, 1.constant, seconds: 0.1, loudness: :nope) }.to raise_error(ArgumentError, /Unknown loudness target/)
      end
    end

    it 'warns when the mix went over full scale (clipped in the file, even with loudness:), with the gain: for headroom' do
      expect {
        MB::Sound.render(filename, 1000.hz.sine.at(2), seconds: 0.1, loudness: -18)
      }.to output(/went 6\.0 dB over full scale .* after the master gain of 0\.0 dB; render with gain: -7\.db for headroom/).to_stderr
      expect(MB::Sound.loudness(filename).true_peak).to be < -10 # (normalized after clipping)

      expect { MB::Sound.render(filename, 1000.hz.sine, seconds: 0.1, overwrite: true) }.not_to output.to_stderr
      expect {
        MB::Sound.render(filename, 1000.hz.sine.at(2), seconds: 0.1, gain: -7.db, overwrite: true)
      }.not_to output.to_stderr

      out = MB::Sound::NullOutput.new(channels: 2, sleep: false) # (output objects aren't files)
      expect { MB::Sound.render(out, 1000.hz.sine.at(2), seconds: 0.1) }.not_to output.to_stderr
    end

    it 'refuses a bare negative gain: (for dB write .db)' do
      expect { MB::Sound.render(filename, 1.constant, seconds: 0.1, gain: -6, overwrite: true) }.to raise_error(ArgumentError, /gain: -6 .*write -6\.db/)
    end

    it 'applies the master bus gain: -10 dB by default, or gain:' do
      MB::Sound.master_gain(MB::Sound::Session::DEFAULT_MASTER_GAIN)
      MB::Sound.render(filename, 1.constant, seconds: 0.1)
      expect(MB::Sound.read(filename)[0].max).to be_within(1e-6).of(-10.db)

      MB::Sound.render(filename, 1.constant, seconds: 0.1, gain: -6.db, overwrite: true)
      expect(MB::Sound.read(filename)[0].max).to be_within(1e-6).of(-6.db)

      MB::Sound.master_gain(-3.db)
      MB::Sound.render(filename, 1.constant, seconds: 0.1, overwrite: true)
      expect(MB::Sound.read(filename)[0].max).to be_within(1e-6).of(-3.db)
    end

    # bin/songs/antialias_song.rb -b 2 raised in Envelope: at 112 BPM the
    # render ends 5/7 of a sample after bar 3, and graphs launched on bar 3
    # were given zero frames (Tones would even have ended on the nil that
    # sample(0) returns)
    it 'gives graphs launched in the last sample of a bar-limited render that sample' do
      out = MB::Sound::NullOutput.new(channels: 2, sleep: false)
      kicks = MB::Sound.seq(MB::Sound::C2).n4.loop
      counts = []
      spy = MB::Sound::GraphNode::ProcNode.new(1.constant) { |buf| counts << buf.length; buf }
      seconds = MB::Sound.render(out, bars: 2, bpm: 112) do
        MB::Sound.bg(:pad, 0.constant)
        MB::Sound.at_bar(3) do
          MB::Sound.bg(:kick, 60.hz.sine * kicks.env(0.0005, 0.12, 0, 0.05), fade: 0)
          MB::Sound.bg(:spy, spy, fade: 0)
        end
      end
      expect(out.frames_written).to eq(205715)
      expect(seconds).to eq(205715 / 48000.0)
      expect(counts).to eq([1])
    end

    it 'renders a sequence for a number of bars at the current tempo' do
      bass = MB::Sound.seq(MB::Sound::C2, MB::Sound::G1).n8.loop
      seconds = MB::Sound.render(filename, bass.tone.saw.at(1) * bass.env * 0.5, bars: 2)
      expect(seconds).to eq(4)

      data = MB::Sound.read(filename)
      expect(data.length).to eq(2)
      expect(data[0].length).to eq(4 * 48000)
      expect(data[0].abs.max).to be_between(0.1, 1)
    end

    it 'arranges a song on the file timeline with a block' do
      seconds = MB::Sound.render(filename, bars: 2, bpm: 120) do
        MB::Sound.bg(:a, 0.25.constant)
        MB::Sound.at_bar(2) { MB::Sound.bg(:b, 0.5.constant); MB::Sound.stop(:a, fade: 0) }
      end
      expect(seconds).to eq(4)

      data = MB::Sound.read(filename)[0]
      expect(data[96000 - 10]).to be_within(0.01).of(0.25)
      expect(data[96000 + 10]).to be_within(0.01).of(0.5)
      expect(MB::Sound::Session.default.scheduled).to be_empty # the live session is untouched
    end

    it 'counts bars on the timeline, following tempo changes during the render' do
      seconds = MB::Sound.render(filename, bars: 4, bpm: 120) do
        MB::Sound.bg(1.constant)
        MB::Sound.at_bar(3) { MB::Sound.tempo(60) }
      end
      expect(seconds).to eq(2 * 2 + 2 * 4) # two bars at 120 BPM, two at 60
    end

    it 'adds the master tail after the bars limit with tail: true' do
      song = proc do
        MB::Sound.bg(0.5.constant)
        MB::Sound.master { |mix| mix.delay(0.2) }
      end
      expect(MB::Sound.render(filename, bars: 1, bpm: 120, &song)).to eq(2)

      seconds = MB::Sound.render(filename, bars: 1, bpm: 120, tail: true, overwrite: true, &song)
      expect(seconds).to be_within(0.02).of(2 + 0.2 + 1) # the delay rings 0.2 s past the end, then a second of quiet
      data = MB::Sound.read(filename)[0]
      expect(data[(2.1 * 48000).round]).to be_within(0.01).of(0.5)
      expect(data[(2.3 * 48000).round].abs).to be < 0.001
    end

    it 'accepts a Duration for bars' do
      expect(MB::Sound.render(filename, 1.constant, bars: 2.beats, bpm: 120)).to eq(1)
    end

    it 'stops when every sound ends' do
      seconds = MB::Sound.render(filename, 440.hz.sine.until(0.5), bpm: 90)
      expect(seconds).to be_within(0.02).of(0.5)
    end

    # A live session's timeline pauses while nothing plays; a render keeps
    # time while blocks are still to come (found by fixes-14: this rendered
    # 0 s)
    describe 'with nothing playing until a scheduled block' do
      let(:out) { MB::Sound::NullOutput.new(channels: 2, sleep: false) }

      # Records every buffer written (dup: outputs may reuse buffers)
      def record(out)
        data = []
        allow(out).to receive(:write).and_wrap_original { |m, d| data << d[0].dup; m.call(d) }
        -> { SpecBuffers.join(data) }
      end

      # Bar 2's frame at 112 BPM in a bars: render with something playing
      # from bar 1, as renders already did
      let(:bar2_frame) {
        ref = MB::Sound::NullOutput.new(channels: 2, sleep: false)
        data = record(ref)
        MB::Sound.render(ref, bars: 3, bpm: 112) do
          MB::Sound.bg(:pad, 0.constant, fade: 0)
          MB::Sound.at_bar(2) { MB::Sound.bg(:a, 0.25.constant, fade: 0) }
        end
        data.call.to_a.index { |v| v != 0 }
      }

      it 'renders silence until the block starts something on its exact frame, then to the end bar' do
        expect(bar2_frame).to eq((4 * 60 / 112r * 48000).floor)

        data = record(out)
        seconds = MB::Sound.render(out, bars: 3, bpm: 112, buffer_size: 128) do
          MB::Sound.at_bar(2) { MB::Sound.bg(:a, 0.25.constant, fade: 0) }
        end
        expect(seconds).to eq((3 * 4 * 60 / 112r * 48000).ceil / 48000.0)

        d = data.call
        expect(d.length).to eq(out.frames_written)
        expect(d.to_a.index { |v| v != 0 }).to eq(bar2_frame)
        expect(d[bar2_frame..].to_a.uniq).to eq([0.25])
      end

      it 'adds the master tail after the end bar with tail: true' do
        stub_const('MB::Sound::Session::Master::MAX_TAIL_SECONDS', 0.25)
        seconds = MB::Sound.render(out, bars: 3, bpm: 120, tail: true) do
          MB::Sound.master { |mix| mix.delay(0.1, feedback: 1, dry: 1, wet: 1) }
          MB::Sound.at_bar(2) { MB::Sound.bg(:a, 0.25.constant, fade: 0) }
        end
        expect(seconds).to eq(6.25)
      end

      it 'keeps time with seconds:' do
        data = record(out)
        expect(MB::Sound.render(out, seconds: 3, bpm: 120) { MB::Sound.at_bar(2) { MB::Sound.bg(:a, 0.25.constant, fade: 0) } }).to eq(3)
        d = data.call
        expect(d.to_a.index { |v| v != 0 }).to eq(96000)
        expect(d.length).to eq(144000)
      end

      it 'renders until the block starts something and that ends, without bars: or seconds:' do
        data = record(out)
        seconds = MB::Sound.render(out, bpm: 120) do
          MB::Sound.at_bar(2) { MB::Sound.bg(:a, 0.25.constant.until(0.5), fade: 0) }
        end
        expect(seconds).to be_within(0.02).of(2.5) # ended players leave on the next buffer
        expect(data.call.to_a.index { |v| v != 0 }).to eq(96000)
      end

      it 'renders silence up to blocks that start nothing, and between sounds' do
        seconds = MB::Sound.render(out, bpm: 120) do
          MB::Sound.bg(:a, 0.25.constant.until(0.5), fade: 0)
          MB::Sound.at_bar(2) { }
          MB::Sound.at_bar(3) { MB::Sound.bg(:b, 0.25.constant.until(0.5), fade: 0) }
        end
        expect(seconds).to be_within(0.02).of(4.5)
      end

      it 'stops at MAX_RENDER_SECONDS with a warning for blocks later than that, without bars: or seconds:' do
        stub_const('MB::Sound::PlaybackMethods::MAX_RENDER_SECONDS', 0.5)
        expect {
          expect(MB::Sound.render(out, bpm: 120) { MB::Sound.at_bar(2) { MB::Sound.bg(:a, 0.25.constant) } }).to eq(0.5)
        }.to output(/after 0.5 seconds; pass bars: or seconds:/).to_stderr
      end

      it 'does not wait for repeating blocks without bars: or seconds:' do
        ran = 0
        seconds = MB::Sound.render(out, 0.25.constant.until(0.5), bpm: 120) do
          MB::Sound.every(1) { ran += 1 }
        end
        expect(seconds).to be_within(0.02).of(0.5)
        expect(ran).to eq(1)

        # Not even one that ran ahead (half a bar) while the sound played
        stub_const('MB::Sound::PlaybackMethods::MAX_RENDER_SECONDS', 5)
        out2 = MB::Sound::NullOutput.new(channels: 2, sleep: false)
        seconds = MB::Sound.render(out2, 0.25.constant.until(1.6), bpm: 120) do
          MB::Sound.every(1) { ran += 1 }
        end
        expect(seconds).to be_within(0.02).of(1.6)
        expect(ran).to eq(3)
      end

      it 'waits for repeating blocks before the end bar with bars:' do
        ran = 0
        seconds = MB::Sound.render(out, 0.25.constant.until(0.5), bars: 3, bpm: 120) do
          MB::Sound.every(1) { ran += 1 }
        end
        expect(seconds).to eq(4) # bar 3's block; bar 4's is the end
        expect(ran).to eq(3)
      end

      it 'plays what the last repeating block started to silence, without padding to the end bar' do
        data = record(out)
        ran = 0
        seconds = MB::Sound.render(out, 0.25.constant.until(0.5), bars: 3, bpm: 120) do
          MB::Sound.every(1) { ran += 1; MB::Sound.bg(:b, 0.5.constant.until(1), fade: 0) if ran == 3 }
        end
        expect(ran).to be >= 3 # bar 4's block may run ahead while :b plays
        expect(seconds).to be_within(0.02).of(5) # bar 3 (4 s) plus 1 s, not cut at 4 s, not padded to 6 s
        d = data.call
        expect(d.to_a.index(0.5)).to eq(192000)
        expect(d[192000...240000].to_a.uniq).to eq([0.5])
      end

      it 'does not wait for blocks after the end bar' do
        seconds = MB::Sound.render(out, 0.25.constant.until(0.5), bars: 3, bpm: 120) do
          MB::Sound.at_bar(4) { MB::Sound.bg(:a, 0.25.constant) }
        end
        expect(seconds).to be_within(0.02).of(0.5)
      end
    end

    it 'renders the tail of master effects after the last sound ends' do
      seconds = MB::Sound.render(filename, bpm: 120) do
        MB::Sound.bg(0.5.constant.until(0.1))
        MB::Sound.master { |mix| mix.delay(0.2) }
      end

      # The delay ends at 0.3 seconds, followed by a second of silence
      expect(seconds).to be_within(0.02).of(1.3)
      data = MB::Sound.read(filename)[0]
      expect(data[(0.25 * 48000).round]).to be_within(0.01).of(0.5)
    end

    it 'limits master tails to ten seconds and the length given' do
      expect(MB::Sound::Session::MAX_TAIL_SECONDS).to eq(10)
      stub_const('MB::Sound::Session::Master::MAX_TAIL_SECONDS', 1) # instead of 10 s of rendering

      infinite = proc do
        MB::Sound.bg(0.5.constant.until(0.1))
        MB::Sound.master { |mix| mix.delay(0.1, feedback: 1, dry: 1, wet: 1) }
      end
      expect(MB::Sound.render(filename, &infinite)).to be_within(0.02).of(1.1)
      expect(MB::Sound.render(filename, seconds: 0.5, overwrite: true, &infinite)).to eq(0.5)
    end

    it 'swaps clips at scheduled times, keeping the graph' do
      bass = MB::Sound.seq(MB::Sound::C3).n4.loop
      bass2 = MB::Sound.seq(MB::Sound::G3).n4.loop
      MB::Sound.render(filename, bars: 2, bpm: 120) do
        MB::Sound.bg(:bass, bass.number / 100.0, fade: 0)
        MB::Sound.at_bar(2) { MB::Sound.swap :bass, bass => bass2 }
      end

      data = MB::Sound.read(filename)[0]
      expect(data[96000 - 1]).to be_within(0.001).of(0.48) # C3
      expect(data[96000]).to be_within(0.001).of(0.55) # G3
    end

    it 'does not overwrite files unless asked' do
      MB::Sound.render(filename, 440.hz.sine.until(0.1))
      expect { MB::Sound.render(filename, 440.hz.sine.until(0.1)) }.to raise_error(/exists/i)
      expect { MB::Sound.render(filename, 440.hz.sine.until(0.1), overwrite: true) }.not_to raise_error
    end

    it 'does not move the live timeline' do
      expect { MB::Sound.render(filename, 440.hz.sine.until(0.1)) }.not_to change { MB::Sound.transport.position }
    end
  end

  describe '#seek and #rewind' do
    after(:each) { MB::Sound.rewind }

    it 'moves the timeline to the start of a bar' do
      MB::Sound.seek(3)
      expect(MB::Sound.transport.position).to eq(2)
      expect(MB::Sound.transport.bar).to eq(3)
      MB::Sound.rewind
      expect(MB::Sound.transport.position).to eq(0)
    end

    it 'rejects bars before the first (seek 0 is the start: form_spec)' do
      expect { MB::Sound.seek(0.5) }.to raise_error(ArgumentError)
      expect { MB::Sound.seek(-1) }.to raise_error(ArgumentError)
    end
  end
end
