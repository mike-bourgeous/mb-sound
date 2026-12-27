require 'prism'
require 'stringio'

# Commands that only look must not open the output (fixes-23).  Live MIDI
# gives a session whose output hasn't opened the sound card's :low profile
# (Session#give_output; arm-low-1), so anything that opens the output
# first decides the latency: `MB_SOUND_DROPOUT_PROBE=1 bin/sound.rb`, or
# `dropouts` or `latency` typed before anything played, opened it at
# :default, and `arm` then stayed there.  The maintainer runs the probe
# exactly when he plays live at :low.
#
# Two parts, as in output_switch_spec.rb:
# - The console's files are read with Prism, and every method that asks a
#   session for its output, sample rate, or buffer size (each opens the
#   output when it hasn't opened), or calls MB::Sound.output, must be in
#   OPENERS saying why it may (it plays, it renders, it is the switch) or
#   how it looks first (Session#output_open?), so a new caller is looked at.
# - The commands that only look run on a fresh default Session, which must
#   still have no output afterwards; then the probe attaches once something
#   opens it, and live MIDI after a probe gets :low on a sound card.
module OutputOpenSites
  ROOT = File.expand_path('../../../..', __dir__)

  # The console's commands and what they read: the Methods modules, the
  # dropout and latency probes, help, the reports, and the UI.
  FILES = %w[
    lib/mb/sound/*_methods.rb
    lib/mb/sound/{dropout_probe,latency_probe,help,ui}{.rb,/**/*.rb}
    lib/mb/sound/{device_report,mix_report}.rb
  ].freeze

  # Methods that open an output when asked on a session that has none.
  OPENING = %i[output sample_rate buffer_size].freeze

  # "file#method" => why it may open the output, or how it checks first.
  OPENERS = {
    'lib/mb/sound/debug_methods.rb#debug_dump' => "reads the output for audio.txt only when Session#output_open?",
    'lib/mb/sound/device_report.rb#poll' => 'reads the output only when Session#output_open?',
    'lib/mb/sound/dropout_probe.rb#attach_output' => 'returns while the session has no output (output_open?), each poll looks again',
    'lib/mb/sound/dropout_probe.rb#meta' => 'reads the buffer size only once an output is attached',
    'lib/mb/sound/help/level.rb#prepare' => 'plays a level-matching tone: opens the sound card on purpose before printing',
    'lib/mb/sound/io_methods.rb#output' => 'MB::Sound.output itself',
    'lib/mb/sound/io_methods.rb#loopback' => 'opens an output on purpose (a loopback test)',
    'lib/mb/sound/latency_probe/ticker.rb#buffer' => 'runs for each rendered buffer: the output is open',
    'lib/mb/sound/midi_methods.rb#attach_live_midi' => 'after live_midi_latency chose the profile (or gave the session :low)',
    'lib/mb/sound/midi_methods.rb#retarget_live_midi' => 'after live_midi_latency chose the profile (or gave the session :low)',
    'lib/mb/sound/mix_report.rb#initialize' => 'made for a render or a stems run: the session plays',
    'lib/mb/sound/playback_methods.rb#bg' => 'plays: opens the output on purpose',
    'lib/mb/sound/playback_methods.rb#play' => 'plays: opens the output on purpose',
    'lib/mb/sound/playback_methods.rb#give_low_output' => 'opens the :low output live MIDI gives a session with none',
    'lib/mb/sound/playback_methods.rb#latency' => 'with a profile, the explicit switch; without one it reads only when output_open?',
    'lib/mb/sound/playback_methods.rb#live_midi_latency' => 'reads only when output_open?; opens :low for its switch',
    'lib/mb/sound/playback_methods.rb#render_end' => 'renders: the session plays',
    'lib/mb/sound/playback_methods.rb#visualize_images' => 'plays the background mix through a plot output',
    'lib/mb/sound/playback_methods.rb#wait' => 'returns before reading unless the session runs (its output is open)',
    'lib/mb/sound/sampler_methods.rb#capture_audio' => 'records the mix: the session plays',
    'lib/mb/sound/record_methods.rb#record_audio_file' => "records the mix (the session plays); a length reads the rate only once the output is open (output_open? first)",
    'lib/mb/sound/ui/wave_view/moving.rb#watch_moving' => 'WaveView.watch_for calls it only when output_open?',
    'lib/mb/sound/ui/perf.rb#conditions' => 'reads the rate and buffer only when output_open? (a silent capture opens nothing)',
    'lib/mb/sound/ui/snapshot.rb#build' => "runs on the render thread's feed: the output is open",
    'lib/mb/sound/ui/snapshot.rb#bus_meter' => "runs on the render thread's feed: the output is open",
    'lib/mb/sound/ui/snapshot.rb#publish' => "runs on the render thread's feed: the output is open",
  }.freeze

  # ["file#method", line] for each call that may open an output in +path+:
  # an OPENING method on a receiver naming a session, or MB::Sound.output
  # (a bare output(...) with arguments inside a Methods module).
  def self.calls(path)
    rel = path.delete_prefix("#{ROOT}/")
    found = []
    stack = [[Prism.parse_file(path).value, nil]]
    while (n, defn = stack.pop)
      defn = n.name if n.is_a?(Prism::DefNode)
      if n.is_a?(Prism::CallNode) && OPENING.include?(n.name)
        r = n.receiver&.slice
        hit = if r.nil? then n.name == :output && n.arguments && rel.end_with?('_methods.rb')
              elsif r == 'MB::Sound' then n.name == :output
              else r.match?(/session/i)
              end
        found << ["#{rel}##{defn}", n.location.start_line] if hit
      end
      n.compact_child_nodes.each { |c| stack << [c, defn] }
    end
    found
  end

  def self.files
    FILES.flat_map { |g| Dir[File.join(ROOT, g)] }.uniq.sort
  end
end

RSpec.describe('commands that only look never open the output', :aggregate_failures) do
  describe 'callers in the console files' do
    let(:found) { OutputOpenSites.files.flat_map { |f| OutputOpenSites.calls(f) } }

    it 'lists every method that may open an output in OPENERS, with why' do
      expect(found.length).to be > 20
      unknown = found.reject { |site, _| OutputOpenSites::OPENERS.key?(site) }.map { |site, line| "#{site} (line #{line})" }.uniq
      expect(unknown).to eq([]), "these may open the session's output (asking an unopened session for #output, #sample_rate, or " \
                                 '#buffer_size opens it at the default profile, so live MIDI can no longer give it :low): check ' \
                                 'Session#output_open? first, or list them in OutputOpenSites::OPENERS with why they may open it'
      gone = OutputOpenSites::OPENERS.keys - found.map(&:first)
      expect(gone).to eq([]), "OPENERS lists methods that no longer open an output: #{gone.join(', ')}"
    end
  end

  describe 'on a fresh console session' do
    after(:each) do
      MB::Sound::DropoutMethods.probe&.stop
      MB::Sound::DropoutMethods.probe = nil
      MB::Sound::Session.existing&.close
    end

    # Runs the block with $stdout captured; returns what it printed.
    def quietly
      old = $stdout
      $stdout = StringIO.new
      yield
      $stdout.string
    ensure
      $stdout = old
    end

    # Commands that only look (the help topic :now's and their kin), as typed.
    looks = {
      'dropouts' => -> { MB::Sound.dropouts(system: false) },
      'dropouts (status)' => -> { MB::Sound.dropouts(system: false) && MB::Sound.dropouts },
      'dropouts :report' => -> { MB::Sound.dropouts(system: false) && MB::Sound.dropouts(:report) },
      'dropouts :stop' => -> { MB::Sound.dropouts(system: false) && MB::Sound.dropouts(:stop) },
      'latency' => -> { MB::Sound.latency },
      'now' => -> { MB::Sound.now },
      'players' => -> { MB::Sound.players },
      'tracks' => -> { MB::Sound.tracks },
      'knobs' => -> { MB::Sound.knobs },
      'scenes' => -> { MB::Sound.scenes },
      'mutes' => -> { MB::Sound.mutes },
      'changes' => -> { MB::Sound.changes },
      'markers' => -> { MB::Sound.markers },
      'buses' => -> { MB::Sound.buses },
      'wires' => -> { MB::Sound.wires },
      'cues' => -> { MB::Sound.cues },
      'armed' => -> { MB::Sound.armed },
      'master_gain' => -> { MB::Sound.master_gain },
      'debug_dump' => -> { MB::Sound.debug_dump },
    }.freeze

    looks.each do |name, command|
      it "#{name} leaves the output unopened" do
        ENV['MB_SOUND_CHECKOUT_TMP'] = File.dirname(tmp_path('x'))
        session = MB::Sound::Session.default
        quietly { instance_exec(&command) }
        expect(MB::Sound::Session.default).to equal(session)
        expect(session.output_open?).to eq(false)
      end
    end

    it 'latency says the output has not opened, and which profile it will take' do
      expect(quietly { expect(MB::Sound.latency).to be_nil }).to start_with('Audio out: not open yet (it opens when something plays: ')
    end

    it 'the probe attaches once the output opens, and says so' do
      ENV['MB_SOUND_CHECKOUT_TMP'] = File.dirname(tmp_path('x'))
      ENV['OUTPUT_TYPE'] = 'null' # (natively the default opens the speakers; env_restore puts it back)
      session = MB::Sound::Session.default
      line = MB::Sound.dropouts(system: false).line
      expect(line).to include('the output once it opens (none yet; the probe opens nothing)')
      probe = MB::Sound::DropoutMethods.probe
      expect(probe.meta[:outputs]).to eq(0)
      out = nil
      expect {
        out = session.output
        expect(wait_until { probe.meta[:outputs] == 1 }).to eq(true)
      }.to output(/dropouts: the output opened; probing MB::Sound::NullOutput has no dropout trace/).to_stdout
      expect(probe.meta[:output]).to eq(out.inspect)
      text = quietly { MB::Sound.dropouts(:stop) }
      expect(text).not_to include('none opened while probing')
    end

    it 'the probe started with the console (MB_SOUND_DROPOUT_PROBE) leaves the output unopened, and its report says none opened' do
      ENV['MB_SOUND_CHECKOUT_TMP'] = File.dirname(tmp_path('x'))
      session = MB::Sound::Session.default
      probe = nil
      expect { probe = MB::Sound::DropoutMethods.start_from_env(env: { 'MB_SOUND_DROPOUT_PROBE' => '1' }) }
        .to output(/dropouts: probing the output once it opens/).to_stdout
      expect(session.output_open?).to eq(false)
      probe.stop
      expect(session.output_open?).to eq(false)
      expect(probe.report).to include('Output: none opened while probing (nothing played)')
    end
  end

  # (a sound card: miniaudio's null backend, so live MIDI's :low applies.
  # It pulls on the wall clock, so on a loaded machine the render thread's
  # first buffers come late and :low's 11 ms queue drops out at startup
  # (fixes-24: "Audio dropout on :low: the output queue stays at 11 ms ..."
  # failed a merge gate as a stray warning, reproduced with 16 busy loops;
  # no JACK or PipeWire is involved, traced).  The queue's rule isn't what
  # these examples test, so AUDIO_ADAPTIVE=0 keeps it, and its notices, out.)
  describe 'live MIDI after a command that only looks' do
    around(:each) do |ex|
      names = %w[AUDIO_BACKEND OUTPUT_TYPE OUTPUT_DEVICE DEVICE MIDI_API MIDI_DEVICE MIDI_TIMING JACK_CLIENT_NAME AUDIO_PROFILE AUDIO_LATENCY AUDIO_BUFFER AUDIO_ADAPTIVE]
      saved = names.to_h { |k| [k, ENV.delete(k)] }
      ENV['OUTPUT_TYPE'] = 'device'
      ENV['AUDIO_BACKEND'] = 'null'
      ENV['AUDIO_ADAPTIVE'] = '0'
      ENV['MIDI_TIMING'] = 'asap'
      ex.run
    ensure
      saved.each { |k, v| v ? ENV[k] = v : ENV.delete(k) }
    end

    let(:keyboard) {
      Class.new do
        def frame_times? = false
        def frame_rate = nil
        def close = nil
        def port = 'fake keyboard'
        def connections = ['fake keyboard']
        def read_raw = []
      end.new
    }

    before(:each) do
      allow(MB::Sound::MIDI::Input).to receive(:new).and_return(keyboard)
    end

    after(:each) do
      MB::Sound::DropoutMethods.probe&.stop
      MB::Sound::DropoutMethods.probe = nil
      MB::Sound.close_midi
      MB::Sound::Session.default.close
      MB::Sound.rewind
    end

    it 'arm gets :low with the dropout probe running and latency asked first, and the probe follows the :low output' do
      ENV['MB_SOUND_CHECKOUT_TMP'] = File.dirname(tmp_path('x'))
      MB::Sound.track(:piano) { |c| MB::Sound.synth(c) { |v| v.hz.triangle * v.amp_env(0.001, 0.1, 0.8, 0.1) * 0.5 } }
      session = MB::Sound::Session.default
      expect { MB::Sound.dropouts(system: false) }.not_to output.to_stderr
      expect { MB::Sound.latency }.to output(/latency :default, or :low if live MIDI opens first/).to_stdout
      expect(session.output_open?).to eq(false)
      expect { MB::Sound.arm(:piano) }.to output(/using the :low latency profile, keeping the set/).to_stderr
      expect(MB::Sound::Session.current).to equal(session)
      expect(session.output.profile).to eq(:low)
      probe = MB::Sound::DropoutMethods.probe
      expect(wait_until { probe.meta[:outputs] == 1 }).to eq(true)
      expect(probe.meta[:profile]).to eq('low')
    end
  end
end
