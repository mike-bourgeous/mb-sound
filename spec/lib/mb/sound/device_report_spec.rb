# What the live console says about the sound card (console-offers-1): the
# open line per backend, the pull size, the one-time warning when the sound
# server pulls more than the buffer, and the JACK period changing.  The
# backend facts are stubbed on a DeviceOutput on miniaudio's null device.
RSpec.describe(MB::Sound::DeviceReport, :aggregate_failures) do
  pipewire_libjack = '/usr/lib/x86_64-linux-gnu/pipewire-0.3/jack/libjack.so.0.3.1402'
  jackd_libjack = '/usr/lib/x86_64-linux-gnu/libjack.so.0.1.0'
  let(:pipewire_libjack) { pipewire_libjack }
  let(:jackd_libjack) { jackd_libjack }

  before do
    described_class.reset!
    @outputs = []
    %w[PIPEWIRE_QUANTUM PIPEWIRE_LATENCY PIPEWIRE_PROPS].each { |k| ENV.delete(k) } # (put back by spec/support/env_restore.rb)
    # (PipeWire's tools are never run here: pipewire_spec.rb runs fakes)
    allow(MB::Sound::PipeWire).to receive(:forces).and_return(nil)
    allow(MB::Sound::PipeWire).to receive(:force_service).and_return(nil)
  end

  after do
    @outputs.each(&:close)
    described_class.reset!
  end

  # A DeviceOutput on the null device whose backend facts are +backend+,
  # +name+, +period+, and +stats+ (merged into the real ones; a Proc gives
  # them at each call).
  def card(backend: :null, name: 'Card', period: 128, stats: {}, buffer_size: 512, **opts)
    o = MB::Sound::DeviceOutput.new(channels: 2, backends: [:null], buffer_size: buffer_size, adaptive: true, **opts)
    @outputs << o
    allow(o).to receive(:backend).and_return(backend)
    allow(o).to receive(:device_name).and_return(name)
    allow(o).to receive(:period).and_return(period)
    real = o.method(:stats)
    allow(o).to receive(:stats) { real.call.merge(stats.respond_to?(:call) ? stats.call : stats) }
    o
  end

  def jack(buffer_size, library: pipewire_libjack)
    allow(MB::Sound::Jack).to receive(:info).and_return({ client_name: 'sound', sample_rate: 48000, buffer_size: buffer_size, cycles: 10, skipped_cycles: 2, repeated_cycles: 0 })
    allow(MB::Sound::Jack).to receive(:pipewire?).and_return(library.to_s.include?('pipewire'))
  end

  # A stand-in for the default Session: what .poll reads.
  def session_of(out) = Struct.new(:output, :output_open?).new(out, !out.nil?)

  it 'prints nothing without an open output, for a NullOutput, or for a closed card; never opens one' do
    expect { described_class.poll(nil) }.not_to output.to_stdout
    expect { described_class.poll(session_of(nil)) }.not_to output.to_stdout
    null = MB::Sound::NullOutput.new(channels: 2, sample_rate: 48000, buffer_size: 800)
    expect { described_class.poll(session_of(null)) }.not_to output.to_stdout
    o = card
    o.close
    expect { described_class.poll(session_of(o)) }.not_to output.to_stdout
  end

  it 'prints a JACK output through PipeWire once, with the pull, and warns once with what to type' do
    jack(1024)
    o = card(backend: :jack, name: 'sound', period: 1024, ask_period: false) # (opted out)
    session = session_of(o)
    expect {
      expect { described_class.poll(session) }.to output(
        "Audio out: jack client \"sound\" (PipeWire's JACK) at 48000 Hz, buffer 512 frames (latency :default), pulls 1024 frames\n"
      ).to_stdout
    }.to output(
      "Audio out: PipeWire pulls 1024 frames at a time, twice mb-sound's 512-frame buffer, so the screens get new audio half as often and sound comes later; " \
      "this output doesn't ask PipeWire for its buffer (AUDIO_ASK_PERIOD=0 or ask_period: false), so PipeWire runs its own quantum\n"
    ).to_stderr
    expect { described_class.poll(session) }.not_to output.to_stdout

    # The period changes: one line, no second warning
    jack(2048)
    expect { described_class.poll(session) }.to output("Audio out: PipeWire now pulls 2048 frames at a time (was 1024)\n").to_stdout
    expect { described_class.poll(session) }.not_to output.to_stdout
  end

  it "words it for jackd when the JACK library isn't PipeWire's, and says nothing more when the pull fits" do
    jack(1024, library: jackd_libjack)
    o = card(backend: :jack, name: 'sound')
    expect(described_class.open_line(o)).to eq('Audio out: jack client "sound" at 48000 Hz, buffer 512 frames (latency :default), pulls 1024 frames')
    expect { described_class.check(o, 1024) }.to output(
      /\AAudio out: the JACK server pulls 1024 frames at a time, twice mb-sound's 512-frame buffer, .*; set the JACK server's period \(buffer size\) to 512 frames \(jackd -p 512, or your JACK control app\)\n\z/
    ).to_stderr
    expect { described_class.check(o, 2048) }.not_to output.to_stderr # (once per process)

    described_class.reset!
    jack(256, library: jackd_libjack)
    expect { described_class.check(o, 256) }.not_to output.to_stderr
    expect { described_class.check(o, 512) }.not_to output.to_stderr
  end

  it 'gives other backends their pull once a second has played, then warns in general words' do
    played = 0
    o = card(backend: :pulseaudio, name: 'Built-in Audio Analog Stereo', period: 480, stats: -> { { frames_played: played, max_callback: 1024 } })
    session = session_of(o)
    expect { described_class.poll(session) }.to output(
      "Audio out: pulseaudio \"Built-in Audio Analog Stereo\" at 48000 Hz, buffer 512 frames (latency :default), period 480, pull size known after a second of sound (`latency` shows it)\n"
    ).to_stdout
    played = 24_000
    expect { described_class.poll(session) }.not_to output.to_stdout
    played = 48_000
    expect {
      expect { described_class.poll(session) }.to output("Audio out: the sound card pulls 1024 frames at a time\n").to_stdout
    }.to output(/\AAudio out: the sound card pulls 1024 frames at a time, twice mb-sound's 512-frame buffer, .*; set the sound server's period \(buffer size\) to 512 frames\n\z/).to_stderr
    expect { described_class.poll(session) }.not_to output.to_stdout
  end

  it 'prints an ALSA output with its period, and resampling' do
    o = card(backend: :alsa, name: 'hw:0,0', period: 256)
    allow(o).to receive(:resampling?).and_return(true)
    allow(o).to receive(:device_rate).and_return(44100.0)
    expect(described_class.open_line(o, nil)).to eq(
      'Audio out: alsa "hw:0,0" at 48000 Hz resampled to 44100 Hz, buffer 512 frames (latency :default), period 256, pull size known after a second of sound (`latency` shows it)'
    )
    expect(described_class.buffer_frames(o)).to eq(470)
  end

  it 'gives `latency` the facts: the open line, the queue, the underruns and skipped JACK cycles, and the advice' do
    jack(1024)
    o = card(backend: :jack, name: 'sound', stats: { underruns: 3, concealed_gaps: 2, concealed: 960 })
    text = described_class.report(o)
    lines = text.lines.map(&:chomp)
    expect(lines[0]).to eq("Audio out: jack client \"sound\" (PipeWire's JACK) at 48000 Hz, buffer 512 frames (latency :default), pulls 1024 frames")
    expect(lines[1]).to match(/\AQueue: 50 ms \(adaptive, up to 85 ms\); latency now \d+ ms \(the queue plus the card's buffer\)\z/)
    expect(lines[2]).to eq('Underruns (xruns): 3 so far, 2 concealed (20 ms); JACK skipped 2 cycles')
    expect(lines[3]).to start_with('Pull: PipeWire pulls 1024 frames at a time')
    expect(lines.length).to eq(4)

    expect(described_class.report(nil)).to start_with('Audio out: not open yet (it opens when something plays: ')
    null = MB::Sound::NullOutput.new(channels: 2, sample_rate: 48000, buffer_size: 800)
    expect(described_class.report(null)).to start_with('Audio out: NullOutput at 48000 Hz, buffer 800 frames (no sound card')
  end

  # (reconnect-3: an output connected to nothing played into the void and
  # nothing said so)
  it 'says where a JACK output is connected, and when it is connected to nothing' do
    jack(512)
    o = card(backend: :jack, name: 'sound', period: 512, ask_period: false)
    links = [['sound:out_1', 'Card A:playback_FL'], ['sound:out_2', 'Card A:playback_FR']]
    state = :rule
    allow(o).to receive(:route_state) { state }
    allow(o).to receive(:jack_links) { links }
    allow(o).to receive(:unconnected?) { links.empty? }
    expect(described_class.report(o).lines.map(&:chomp)).to include('Ports: out_1 -> Card A:playback_FL, out_2 -> Card A:playback_FR')
    expect(described_class.unconnected_line(o)).to eq(nil)

    links = []
    state = :waiting
    expect(described_class.report(o).lines.map(&:chomp)).to include(
      'Ports: not connected to any port (it is connected when playback ports appear; `reconnect` tries now)'
    )
    expect { described_class.poll(session_of(o)) }.to output(
      /\AAudio out: jack client "sound".*\nAudio out: not connected to any port \(it is connected when playback ports appear; `reconnect` tries now\)\n/
    ).to_stdout
    state = :user
    expect(described_class.unconnected_line(o)).to eq('Audio out: not connected to any port (`reconnect` connects it to the playback ports)')
    state = :none
    expect(described_class.unconnected_line(o)).to eq('Audio out: not connected to any port (device none: connect it with qpwgraph or a patchbay)')

    # (other backends have no ports line)
    null = card
    expect(described_class.ports_line(null)).to eq(nil)
  end

  it 'says which profile an output that has not opened will take (fixes-23)' do
    profile = ENV.delete('AUDIO_PROFILE')
    ENV['OUTPUT_TYPE'] = 'device'
    expect(described_class.report(nil)).to eq('Audio out: not open yet (it opens when something plays: latency :default, or :low if live MIDI opens first)')
    ENV['AUDIO_PROFILE'] = 'safe'
    expect(described_class.report(nil)).to eq('Audio out: not open yet (it opens when something plays: latency :safe (AUDIO_PROFILE))')
    ENV.delete('AUDIO_PROFILE')
    ENV['OUTPUT_TYPE'] = 'null'
    expect(described_class.report(nil)).to eq('Audio out: not open yet (it opens when something plays: no sound card (OUTPUT_TYPE=null))')
  ensure
    profile ? ENV['AUDIO_PROFILE'] = profile : ENV.delete('AUDIO_PROFILE')
  end

  # pw-quantum-1 (2026-12-06): the maintainer's desktop pulled 1024 frames
  # after `latency :low`, and the advice said "start with
  # PIPEWIRE_QUANTUM=256/48000 bin/sound.rb" although he had: a global
  # clock.force-quantum and other programs' node.force-quantum (from a
  # PIPEWIRE_QUANTUM that Ubuntu Studio exports in /etc/profile.d) won.
  describe 'why PipeWire pulls more' do
    let(:settings) { { 'clock.quantum' => 400, 'clock.min-quantum' => 128, 'clock.max-quantum' => 400, 'clock.force-quantum' => 0 } }
    let(:keyboard) { MB::Sound::PipeWire::Node.new(name: 'jack-keyboard', force: 1024, pid: 4242, state: 'running') }

    def forces(global: 0, nodes: [], source: 'pw-dump')
      allow(MB::Sound::PipeWire).to receive(:forces).and_return(settings: settings.merge('clock.force-quantum' => global), nodes: nodes, source: source)
      allow(MB::Sound::PipeWire).to receive(:environ).and_return(nil)
    end

    # A :low output (256 frames) that asked PipeWire for +asked+ (nil:
    # nothing asked).
    def low(asked: 256)
      jack(1024)
      card(backend: :jack, name: 'sound', buffer_size: 256, profile: :low).tap { |o|
        allow(o).to receive(:asked_period).and_return(asked)
      }
    end

    it 'names a global clock.force-quantum and how to clear it' do
      forces(global: 1024)
      text = described_class.pull_advice(low, 1024)
      expect(text).to eq(
        "PipeWire pulls 1024 frames at a time, 4 times mb-sound's 256-frame buffer, so the screens get new audio less often and sound comes later; " \
        "PipeWire's settings force 1024 frames for every client (the global clock.force-quantum, which outranks each client's own force, " \
        "mb-sound's request too): `pw-metadata -n settings 0 clock.force-quantum 0` clears it"
      )

      # (Ubuntu Studio's unit sets it again at every PipeWire start)
      allow(MB::Sound::PipeWire).to receive(:force_service).and_return(['ubuntustudio-pwconfig-start.service', 'Ubuntu Studio'])
      expect(described_class.pull_advice(low, 1024)).to end_with(
        "`pw-metadata -n settings 0 clock.force-quantum 0` clears it until ubuntustudio-pwconfig-start.service sets it again " \
        "(Ubuntu Studio: at every PipeWire start, from its audio configuration's buffer size; set the size there, " \
        "or `systemctl --user mask ubuntustudio-pwconfig-start.service` to keep it off)"
      )
    end

    it "names other programs' node.force-quantum, with their pids, inherited variables, and states" do
      forces(nodes: [keyboard, MB::Sound::PipeWire::Node.new(name: 'another synth', force: 2048, pid: nil, state: 'idle'),
                     MB::Sound::PipeWire::Node.new(name: 'small', force: 128, pid: 7, state: 'running')])
      allow(MB::Sound::PipeWire).to receive(:environ).with(4242, 'PIPEWIRE_QUANTUM').and_return('1024/48000')
      text = described_class.pull_advice(low, 1024)
      expect(text).to end_with(
        "comes later; other programs force a quantum (node.force-quantum; the last one started wins while it runs): " \
        "jack-keyboard 1024 (pid 4242, its PIPEWIRE_QUANTUM=1024/48000), another synth 2048 (idle); " \
        "start them with `env -u PIPEWIRE_QUANTUM <program>`, or `pw-jack -p 256 <program>` (`help :files`)"
      )
      expect(text).not_to include('small')
    end

    it 'gives the reasons in order: this process, the global force, other programs' do
      ENV['PIPEWIRE_QUANTUM'] = '256/48000'
      forces(global: 1024, nodes: [keyboard])
      text = described_class.pull_advice(low(asked: nil), 1024)
      parts = text.split('; ')
      expect(parts[1]).to start_with('this process has PIPEWIRE_QUANTUM=256/48000 (often exported for every program from /etc/profile.d, e.g. by Ubuntu Studio')
      expect(text).to include('it asks for 256 frames, so mb-sound leaves it alone, and something else forces more')
      expect(text.index('this process')).to be < text.index('the global clock.force-quantum')
      expect(text.index('the global clock.force-quantum')).to be < text.index('jack-keyboard 1024')
      expect(text).not_to include('start with PIPEWIRE_QUANTUM=') # (it already is)
    end

    it 'never suggests starting with PIPEWIRE_QUANTUM when one is set, also without the tools' do
      ENV['PIPEWIRE_QUANTUM'] = '1024/48000'
      jack(1024)
      o = card(backend: :jack, name: 'sound', ask_period: false) # (opted out)
      text = described_class.pull_advice(o, 1024)
      expect(text).to include('this process has PIPEWIRE_QUANTUM=1024/48000 (often exported')
      expect(text).to include("it forces 1024 frames, and this output doesn't ask PipeWire over it (AUDIO_ASK_PERIOD=0 or ask_period: false); " \
                              'start without it: `env -u PIPEWIRE_QUANTUM bin/sound.rb`')
      expect(text).not_to include('start with PIPEWIRE_QUANTUM=')
      expect(text).not_to include('clock.force-quantum 512')

      ENV.delete('PIPEWIRE_QUANTUM')
      ENV['PIPEWIRE_LATENCY'] = '256/48000'
      expect(described_class.pull_advice(o, 1024)).to include('it only asks for 256 frames (node.latency), which PipeWire ignores while another JACK program locks the quantum')
      ENV['PIPEWIRE_LATENCY'] = 'soon'
      expect(described_class.pull_advice(o, 1024)).to include('this process has PIPEWIRE_LATENCY=soon (often').and include(', so mb-sound asks PipeWire nothing')
      ENV.delete('PIPEWIRE_LATENCY')
      ENV['PIPEWIRE_PROPS'] = '{ node.force-quantum = 1024 }'
      text = described_class.pull_advice(o, 1024)
      expect(text).to include("this process's PIPEWIRE_PROPS sets node.force-quantum = 1024, so mb-sound asks PipeWire nothing")
      expect(text).not_to include('start with PIPEWIRE_QUANTUM=')
    end

    # (his Linux test, 2026-12-06: exporting PIPEWIRE_QUANTUM is the trap
    # pw-quantum-1 documented, and a global force outranks every request)
    it 'never suggests exporting PIPEWIRE_QUANTUM or forcing the quantum globally' do
      jack(1024)
      [256, 512, 800].each do |size|
        text = described_class.pull_advice(card(backend: :jack, name: 'sound', buffer_size: size), 1024)
        expect(text).not_to include('PIPEWIRE_QUANTUM')
        expect(text).not_to include('pw-metadata')
      end
      o = card(backend: :jack, name: 'sound', buffer_size: 256, profile: :low)
      allow(o).to receive(:asked_period).and_return(nil) # (a request that didn't reach PipeWire)
      expect(described_class.pull_advice(o, 1024)).to end_with("mb-sound's request for 256 frames didn't reach PipeWire")
    end

    # (his AUDIO_ASK_PERIOD=1 session at :video while another mb-sound at
    # :low held the graph at 256: "pulls 256 frames" with no reason)
    it 'says what keeps the period smaller than asked, as fine, not a warning' do
      jack(256)
      o = card(backend: :jack, name: 'sound', buffer_size: 400, profile: :video)
      forces(nodes: [MB::Sound::PipeWire::Node.new(name: 'sound-179', force: 256, pid: 179, state: 'running'),
                     MB::Sound::PipeWire::Node.new(name: 'old', force: 128, pid: 5, state: 'suspended')])
      line = 'Audio out: PipeWire pulls 256 frames: another program (sound-179, node.force-quantum 256) keeps it smaller ' \
             "than latency :video's 400, which is fine"
      expect {
        expect { described_class.poll(session_of(o)) }.to output(/\A.*pulls 256 frames\n#{Regexp.escape(line)}\n\z/).to_stdout
      }.not_to output.to_stderr
      expect(described_class.report(o).lines.last.chomp).to eq("Pull: #{line.delete_prefix('Audio out: ')}")

      # A change while playing prints its plain line only; `latency` still
      # says why (fixes-24, the maintainer, 2026-12-06: "Open and latency
      # only")
      jack(128)
      expect {
        expect { described_class.poll(session_of(o)) }.to output("Audio out: PipeWire now pulls 128 frames at a time (was 256)\n").to_stdout
      }.not_to output.to_stderr
      expect(described_class.report(o).lines.last.chomp).to start_with('Pull: PipeWire pulls 128 frames: another program (sound-179, node.force-quantum 256) keeps it smaller')

      forces(global: 128)
      expect(described_class.smaller_line(o, 128)).to include('pulls 128 frames: PipeWire\'s settings (clock.force-quantum 128) keeps it smaller')
      allow(MB::Sound::PipeWire).to receive(:forces).and_return(nil)
      expect(described_class.smaller_line(o, 256)).to include("pulls 256 frames: another program's request or PipeWire's own quantum keeps it smaller")
      allow(o).to receive(:asked_period).and_return(256)
      expect(described_class.smaller_line(o, 128)).to end_with('smaller than the 256 mb-sound asked for, which is fine')
      expect(described_class.smaller_line(o, 256)).to be_nil
      jack(256, library: jackd_libjack)
      expect(described_class.smaller_line(o, 128)).to be_nil
    end

    it 'falls back to the general hints when nothing forces more, or the tools are missing' do
      forces
      text = described_class.pull_advice(low, 1024)
      expect(text).to end_with("PipeWire still pulls 1024 frames after mb-sound asked for 256: a forced quantum outranks the request " \
                               "(`pw-metadata -n settings` shows a global clock.force-quantum; `pw-top -bn2` shows each client's QUANT in its second block), " \
                               "or the device's own limits (clock.min-quantum, clock.quantum-floor)")
      allow(MB::Sound::PipeWire).to receive(:forces).and_return(nil)
    allow(MB::Sound::PipeWire).to receive(:force_service).and_return(nil)
      expect(described_class.pull_advice(low, 1024)).to end_with("or the device's own limits (clock.min-quantum, clock.quantum-floor)")

      settings['clock.min-quantum'] = 1024
      forces
      expect(described_class.pull_advice(low, 1024)).to end_with("comes later; PipeWire's clock.min-quantum is 1024")
    end

    it "reads PipeWire only when the period is wrong, never for jackd or other backends" do
      expect(MB::Sound::PipeWire).not_to receive(:forces)
      expect(MB::Sound::PipeWire).not_to receive(:force_service)
      jack(256)
      o = card(backend: :jack, name: 'sound', buffer_size: 256, profile: :low)
      expect { described_class.poll(session_of(o)) }.not_to output.to_stderr
      expect(described_class.report(o).lines.length).to eq(3)
      jack(1024, library: jackd_libjack)
      described_class.pull_advice(card(backend: :jack, name: 'sound'), 1024)
      described_class.pull_advice(card(backend: :pulseaudio, name: 'x'), 1024)
    end

    it "says when latency asked over an inherited variable naming more frames, and nothing when it names fewer" do
      ENV['PIPEWIRE_QUANTUM'] = '1024/48000'
      jack(256)
      o = card(backend: :jack, name: 'sound', buffer_size: 256, profile: :low)
      allow(o).to receive(:asked_period).and_return(256)
      line = 'Audio out: this process has PIPEWIRE_QUANTUM=1024/48000 (1024 frames; often exported for every program from /etc/profile.d, ' \
             "e.g. by Ubuntu Studio's audio configuration; `help :files`); latency :low overrode it, asking PipeWire for 256"
      expect { described_class.poll(session_of(o)) }.to output(/\A.*\(asked PipeWire for 256\)\n#{Regexp.escape(line)}\n\z/).to_stdout
      expect(described_class.report(o).lines[1].chomp).to eq(line)

      ENV['PIPEWIRE_QUANTUM'] = '256/48000'
      expect(described_class.override_line(o)).to be_nil
      ENV['PIPEWIRE_QUANTUM'] = '1024/48000'
      allow(o).to receive(:asked_period).and_return(nil)
      expect(described_class.override_line(o)).to be_nil
    end
  end

  it 'finds the JACK library the process loaded, from /proc/self/maps where there is one' do
    lib = described_class.jack_library
    if File.readable?('/proc/self/maps') && File.read('/proc/self/maps').include?('libjack.so')
      expect(File.basename(lib)).to start_with('libjack.so')
    else
      expect(lib).to be_nil
    end
  end
  describe 'the render thread refused realtime (render-rt-3)' do
    rp = MB::Sound::RenderPriority
    refusal = 'nice -10 (SCHED_FIFO 40: Operation not permitted)'
    dim_line = "\e[2mRender thread: nice -10 instead of realtime (not permitted: ulimit -r is 0); help :files, " \
               "\"A realtime render thread\", says how to allow it (the audio group and an rtprio limit)\e[0m\n"

    before do
      skip 'Linux only (macOS keeps its QoS class and never asks for realtime)' unless RUBY_PLATFORM.include?('linux')

      @saved_env = ENV.delete(rp::ENV_NAME)
      allow(MB::Sound).to receive(:live?).and_return(true)
      allow(Process).to receive(:getrlimit).and_call_original
      allow(Process).to receive(:getrlimit).with(Process::RLIMIT_RTPRIO).and_return([0, 0])
      # (refused as an unprivileged user would be; nothing is scheduled)
      allow(MB::Sound::FastAudio).to receive(:boost_thread_priority) { |rt, _nice| rt > 0 ? refusal : 'normal' }
    end

    after do
      @saved_env ? ENV[rp::ENV_NAME] = @saved_env : ENV.delete(rp::ENV_NAME)
    end

    # A card whose sound card thread is scheduled +audio+, with a render
    # thread's RenderPriority.apply already run on it.
    def scheduled_card(audio, **opts)
      o = card(**opts)
      allow(o).to receive(:audio_thread_scheduling).and_return(audio)
      MB::Sound::RenderPriority.apply(o)
      o
    end

    def open_line_of(o) = "#{described_class.open_line(o)}\n"

    it 'prints one dim line with the first open where it happens, and never again in the process' do
      o = scheduled_card([:fifo, 83])
      expect(o.render_refused).to eq('nice -10')
      expect {
        expect { described_class.poll(session_of(o)) }.to output(open_line_of(o) + dim_line).to_stdout
      }.not_to output.to_stderr # (a notice, not a Ruby warning)
      expect { described_class.poll(session_of(o)) }.not_to output.to_stdout

      again = scheduled_card([:fifo, 83])
      expect { described_class.poll(session_of(again)) }.to output(open_line_of(again)).to_stdout
    end

    it 'waits a moment for a render thread that has not said yet, and else says it after a later line' do
      o = card
      allow(o).to receive(:audio_thread_scheduling).and_return([:fifo, 83])
      session = Struct.new(:output, :output_open?, :running?).new(o, true, true)
      # (the render thread says while the console's thread waits)
      expect(described_class).to receive(:sleep).once { rp.apply(o) }
      expect { described_class.poll(session) }.to output(open_line_of(o) + dim_line).to_stdout

      described_class.reset!
      late = card
      allow(late).to receive(:audio_thread_scheduling).and_return([:fifo, 83])
      expect { described_class.poll(session_of(late)) }.to output(open_line_of(late)).to_stdout # (no render thread yet)
      rp.apply(late)
      expect { described_class.poll(session_of(late)) }.to output(dim_line).to_stdout
    end

    it 'says nothing when realtime is off on purpose or the audio thread is not realtime' do
      off = scheduled_card([:fifo, 83], render_priority: false)
      expect(off.render_refused).to eq(nil)
      expect { described_class.poll(session_of(off)) }.to output(open_line_of(off)).to_stdout

      ENV[rp::ENV_NAME] = '0'
      env_off = scheduled_card([:fifo, 83])
      expect { described_class.poll(session_of(env_off)) }.to output(open_line_of(env_off)).to_stdout
      ENV.delete(rp::ENV_NAME)

      plain = scheduled_card([:other, 0])
      expect(plain.render_scheduling).to start_with("normal priority: the audio thread isn't realtime")
      expect { described_class.poll(session_of(plain)) }.to output(open_line_of(plain)).to_stdout
    end

    it 'says nothing outside live mode (scripts, specs)' do
      allow(MB::Sound).to receive(:live?).and_return(false)
      o = scheduled_card([:fifo, 83])
      expect(o.render_refused).to eq('nice -10')
      expect { described_class.poll(session_of(o)) }.to output(open_line_of(o)).to_stdout
      expect(described_class.render_note(o)).to eq(nil)
    end
  end
end
