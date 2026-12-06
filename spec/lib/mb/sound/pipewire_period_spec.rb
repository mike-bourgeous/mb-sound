require_relative '../../../support/pipewire_dummy'

# The period request against a real PipeWire daemon (live-low-1): a private
# daemon with its Dummy-Driver (no sound card, no session manager), and
# mb-sound in child processes on PipeWire's libjack, as pw-jack runs it.
# Skips where PipeWire or pipewire-jack isn't installed.  What it can't
# show: a real device's limits, WirePlumber's rules, other applications.
RSpec.describe('PipeWire period request', :aggregate_failures) do
  # (a daemon of its own per example: a shared one kept the latency
  # switch example's 800 frames after its child exited, and the next
  # child opened at 800 instead of 1024 (seed 49035, fixes-24); a start
  # takes about 0.1 s)
  before(:each) do
    @pw_error = PipeWireDummy.start
    skip @pw_error if @pw_error
    allow_queue_notices # (children playing in real time drop out on a loaded machine)
  end
  after(:each) { PipeWireDummy.stop }

  # Prints one JSON line per step: the server's period, the outputs', the
  # output's queue for its period (#base_queue: the queue limit itself
  # grows after a dropout, which a loaded machine causes), the request.
  CHILD = <<~'RUBY'
    require 'json'
    J = MB::Sound::Jack
    def step(name, o = nil)
      i = J.info
      puts JSON.generate(step: name, pipewire: J.pipewire?, server: i && i[:buffer_size], period: o&.period, queue: o&.base_queue, asked: J.asked_period)
      $stdout.flush
    end
    def play(o, s)
      b = [Numo::SFloat.zeros(o.buffer_size)] * 2
      t = MB::U.clock_now
      o.write(b) while MB::U.clock_now - t < s
    end
    J.open
    step(:open)
    first = MB::Sound::DeviceOutput.new(backends: [:jack], profile: :default)
    play(first, 0.2)
    step(:default_first, first)
    first.close
    low = MB::Sound::DeviceOutput.new(backends: [:jack], profile: :low)
    step(:low, low)
    play(low, 0.3)
    step(:low_played, low)
    default = MB::Sound::DeviceOutput.new(backends: [:jack], profile: :default)
    low.close
    back = Integer(ENV.fetch('MBSPEC_BACK', '512'))
    deadline = MB::U.clock_now + 2
    play(default, 0.05) until default.period == back || MB::U.clock_now > deadline
    play(default, 0.2)
    step(:default, default)
    default.close
    deadline = MB::U.clock_now + 1
    sleep 0.01 until J.info[:buffer_size] != default.period || MB::U.clock_now > deadline # (the release takes a cycle)
    step(:closed)
    J.close
  RUBY

  def steps(out) = out.lines.map { |l| JSON.parse(l, symbolize_names: true) }.to_h { |s| [s[:step].to_sym, s] }

  # (every profile asks since 2026-12-06: :default asks for 512, :low for
  # 256, and the last output closing takes the request back)
  it 'asks PipeWire for each output\'s write size and gets it, follows the outputs open, and gives it back' do
    out, err, status = PipeWireDummy.run_ruby(CHILD, { 'JACK_CLIENT_NAME' => 'mbspec_pw' })
    expect(status.success?).to eq(true), err
    s = steps(out)
    expect(s[:open]).to include(pipewire: true, server: 1024, asked: nil)
    expect(s[:default_first]).to include(server: 512, period: 512, asked: 512)
    expect(s[:low]).to include(server: 256, period: 256, queue: 512, asked: 256)
    expect(s[:low_played]).to include(server: 256, period: 256)
    expect(s[:default]).to include(server: 512, period: 512, queue: 2400, asked: 512)
    expect(s[:closed]).to include(server: 1024, asked: nil)
    # Only the client's own node: the global settings stay as they were
    expect(PipeWireDummy.metadata('settings')).to include('clock.force-quantum' => '0')
  end

  # (pw-quantum-1, the maintainer's pick of 2026-12-06: an inherited
  # PIPEWIRE_QUANTUM naming more frames is asked over, one naming the same
  # or fewer is left alone, and the release gives its force back)
  it 'leaves an inherited PIPEWIRE_QUANTUM of the write size alone, asks over it for less, and gives it back' do
    out, err, status = PipeWireDummy.run_ruby(CHILD, { 'JACK_CLIENT_NAME' => 'mbspec_pw', 'PIPEWIRE_QUANTUM' => '512/48000' })
    expect(status.success?).to eq(true), err
    s = steps(out)
    expect(s[:open]).to include(server: 512, asked: nil)
    expect(s[:default_first]).to include(server: 512, period: 512, asked: nil)
    expect(s[:low]).to include(server: 256, period: 256, asked: 256)
    expect(s[:default]).to include(server: 512, period: 512, asked: nil)
    expect(s[:closed]).to include(server: 512, asked: nil)
  end

  # (pipewire-docker-1, the maintainer: "The message that gets printed
  # after `latency :safe` seems to lag reality": the release that hands
  # the request from the closing :default to the new :safe output didn't
  # wait, so the open line showed 512 and a "now pulls 800" line came
  # after the next sound)
  it 'prints the new period right after a latency switch while silent, and no later line for it' do
    out, err, status = PipeWireDummy.run_ruby(<<~'RUBY', { 'JACK_CLIENT_NAME' => 'mbspec_pw' })
      R = MB::Sound::DeviceReport
      def play(o, s) = (b = [Numo::SFloat.zeros(o.buffer_size)] * 2; t = MB::U.clock_now; o.write(b) while MB::U.clock_now - t < s)
      session = Struct.new(:output, :output_open?)
      d = MB::Sound::DeviceOutput.new(backends: [:jack], profile: :default)
      play(d, 0.3)
      R.poll(session.new(d, true))
      puts '--'
      # (as `latency :safe` switches: the new output opens, the old closes,
      # nothing plays, then the console polls)
      s = MB::Sound::DeviceOutput.new(backends: [:jack], profile: :safe)
      d.close
      R.poll(session.new(s, true))
      puts "server #{MB::Sound::Jack.info[:buffer_size]}"
      puts '--'
      play(s, 0.3)
      R.poll(session.new(s, true))
      puts '--'
      s.close
    RUBY
    expect(status.success?).to eq(true), err
    parts = out.split("--\n", -1)
    expect(parts[0]).to match(/pulls 512 frames \(asked PipeWire for 512\)/)
    # (the private daemon has no sound card: the output says it plays into
    # nothing, reconnect-3)
    expect(parts[1]).to eq(
      "Audio out: jack client \"mbspec_pw\" (PipeWire's JACK) at 48000 Hz, buffer 800 frames (latency :safe), pulls 800 frames (asked PipeWire for 800)\n" \
      "Audio out: not connected to any port (it is connected when playback ports appear; `reconnect` tries now)\nserver 800\n"
    )
    expect(parts[2]).to eq('') # (no "now pulls 800" once sound starts)
  end
end

# What the device report says against a real PipeWire daemon (pipewire-
# docker-1): a global force, another program's node force (larger and
# smaller than asked), and the line for a request over an inherited
# PIPEWIRE_QUANTUM.  Each example runs mb-sound in children on
# PipeWire's libjack.
RSpec.describe('PipeWire forces and the device report', :aggregate_failures) do
  # (a daemon of its own per example: a shared one kept the latency
  # switch example's 800 frames after its child exited, and the next
  # child opened at 800 instead of 1024 (seed 49035, fixes-24); a start
  # takes about 0.1 s)
  before(:each) do
    @pw_error = PipeWireDummy.start
    skip @pw_error if @pw_error
    allow_queue_notices # (children playing in real time drop out on a loaded machine)
  end
  after(:each) { PipeWireDummy.stop }

  # One output of MBSPEC_PROFILE plays 0.4 s, then prints what the report
  # sees as JSON.  With MBSPEC_HOLD it then prints "ready" and plays on
  # until its stdin ends (another program holding the graph).
  PROBE = <<~'RUBY'
    require 'json'
    J = MB::Sound::Jack
    R = MB::Sound::DeviceReport
    o = MB::Sound::DeviceOutput.new(backends: [:jack], profile: ENV.fetch('MBSPEC_PROFILE', 'default').to_sym)
    b = [Numo::SFloat.zeros(o.buffer_size)] * 2
    t = MB::U.clock_now
    o.write(b) while MB::U.clock_now - t < 0.4
    pull = R.pull(o)
    facts = { server: J.info[:buffer_size], asked: J.asked_period, override: R.override_line(o), smaller: R.smaller_line(o, pull) }
    facts[:advice] = R.pull_advice(o, pull) if pull > R.buffer_frames(o)
    puts JSON.generate(facts)
    $stdout.flush
    if ENV['MBSPEC_HOLD']
      done = false
      Thread.new { $stdin.read; done = true }
      o.write(b) until done
    end
    o.close
  RUBY

  def probe(extra = {})
    out, err, status = PipeWireDummy.run_ruby(PROBE, { 'JACK_CLIENT_NAME' => 'mbspec_probe' }.merge(extra))
    expect(status.success?).to eq(true), err
    JSON.parse(out.lines.first, symbolize_names: true)
  end

  # Runs the block while another program plays, forcing +quantum+ through
  # an inherited PIPEWIRE_QUANTUM (and asking nothing itself).
  def with_other(quantum)
    pid, stdin, stdout = PipeWireDummy.start_ruby(PROBE, { 'JACK_CLIENT_NAME' => 'mbspec_other', 'MBSPEC_HOLD' => '1',
                                                           'PIPEWIRE_QUANTUM' => "#{quantum}/48000", 'AUDIO_ASK_PERIOD' => '0' })
    expect(stdout.gets).to start_with('{') # (playing)
    yield pid
  ensure
    PipeWireDummy.finish(pid, stdin, stdout) if pid
  end

  it 'names a global clock.force-quantum that outranks the request' do
    expect(PipeWireDummy.setting('clock.force-quantum', 1024)).to eq(true)
    f = probe('MBSPEC_PROFILE' => 'low')
    expect(f).to include(server: 1024, asked: 256)
    expect(f[:advice]).to include("PipeWire's settings force 1024 frames for every client (the global clock.force-quantum")
    expect(MB::Sound::PipeWire.forces(env: PipeWireDummy.env)[:settings]).to include('clock.force-quantum' => 1024)
  ensure
    PipeWireDummy.setting('clock.force-quantum', 0)
  end

  it "names another program's node force, which a later request outranks" do
    with_other(1024) do |pid|
      nodes = MB::Sound::PipeWire.forces(env: PipeWireDummy.env)[:nodes]
      expect(nodes.map(&:to_h)).to include(name: 'mbspec_other', force: 1024, pid: pid, state: 'running')

      f = probe('AUDIO_ASK_PERIOD' => '0')
      expect(f[:server]).to eq(1024)
      expect(f[:advice]).to include("other programs force a quantum (node.force-quantum; the last one started wins while it runs): " \
                                    "mbspec_other 1024 (pid #{pid}, its PIPEWIRE_QUANTUM=1024/48000)")
      expect(probe('MBSPEC_PROFILE' => 'low')).to include(server: 256, asked: 256) # (the last forcing node wins)
    end
  end

  it 'says which program keeps the period smaller than an output asks, as fine' do
    with_other(256) do
      f = probe('MBSPEC_PROFILE' => 'video')
      expect(f).to include(server: 256, asked: nil, smaller: 'Audio out: PipeWire pulls 256 frames: another program (mbspec_other, ' \
                                                             "node.force-quantum 256) keeps it smaller than latency :video's 400, which is fine")
      expect(f).not_to have_key(:advice)
    end
  end

  it 'says when an output asked over an inherited PIPEWIRE_QUANTUM' do
    f = probe('MBSPEC_PROFILE' => 'low', 'PIPEWIRE_QUANTUM' => '1024/48000')
    expect(f).to include(server: 256, asked: 256)
    expect(f[:override]).to start_with('Audio out: this process has PIPEWIRE_QUANTUM=1024/48000 (1024 frames;')
    expect(f[:override]).to end_with('latency :low overrode it, asking PipeWire for 256')
  end

  # (pipewire-docker-1, measured on PipeWire 1.4.2, not the maintainer's
  # 1.0.5: with clock.power-of-two-quantum at its default, true, forced
  # quantums are not rounded, while requests (node.latency) are rounded
  # down to a power of two)
  it 'keeps a forced 400, its own or global, and rounds a requested 400 down to 256' do
    expect(probe('MBSPEC_PROFILE' => 'video')).to include(server: 400, asked: 400)
    expect(probe('AUDIO_ASK_PERIOD' => '0', 'PIPEWIRE_LATENCY' => '400/48000')[:server]).to eq(256)
    expect(PipeWireDummy.setting('clock.force-quantum', 400)).to eq(true)
    expect(probe('AUDIO_ASK_PERIOD' => '0')[:server]).to eq(400)
  ensure
    PipeWireDummy.setting('clock.force-quantum', 0)
  end
end

# The same with clock.power-of-two-quantum = false: requests are no longer
# rounded (PipeWire 1.4.2).
RSpec.describe('PipeWire without power-of-two quanta', :aggregate_failures) do
  # (a daemon of its own per example: a shared one kept the latency
  # switch example's 800 frames after its child exited, and the next
  # child opened at 800 instead of 1024 (seed 49035, fixes-24); a start
  # takes about 0.1 s)
  before(:each) do
    @pw_error = PipeWireDummy.start(context: { 'clock.power-of-two-quantum' => false })
    skip @pw_error if @pw_error
    allow_queue_notices # (children playing in real time drop out on a loaded machine)
  end
  after(:each) { PipeWireDummy.stop }

  it 'gives a requested 400' do
    out, err, status = PipeWireDummy.run_ruby(<<~'RUBY', { 'JACK_CLIENT_NAME' => 'mbspec_probe', 'AUDIO_ASK_PERIOD' => '0', 'PIPEWIRE_LATENCY' => '400/48000' })
      o = MB::Sound::DeviceOutput.new(backends: [:jack], profile: :default)
      b = [Numo::SFloat.zeros(o.buffer_size)] * 2
      t = MB::U.clock_now
      o.write(b) while MB::U.clock_now - t < 0.4
      puts MB::Sound::Jack.info[:buffer_size]
      o.close
    RUBY
    expect(status.success?).to eq(true), err
    expect(out.to_i).to eq(400)
  end
end
