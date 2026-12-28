require 'open3'
require_relative '../../../support/pipewire_dummy'

# A console-like set playing through JACK while its server restarts
# (reconnect-1; the maintainer's Linux desktop, 2026-12-06: restarting
# PipeWire stopped bin/sound.rb's Session with "The audio device stopped").
# A child process plays a Session (a track playing a clip, a knob, a ramp
# for checking where sound resumes) on a JACK output, with a MIDI input fed
# by an outside client (as jack-keyboard would) and a MIDI output into
# another (as a synth would).  The spec ends the server, starts it again,
# then starts the outside clients again, and the child prints what it sees.
# Once with a jackd dummy server and once with a private PipeWire daemon
# (PipeWire's JACK).
RSpec.describe(MB::Sound::Reconnector, 'across a JACK server restart', :aggregate_failures) do
  RECONNECT_SET = <<~'RUBY'.freeze
    require 'bundler/setup'
    require 'mb-sound'
    FA = MB::Sound::FastAudio
    R = MB::Sound::Reconnector
    say = ->(text) { puts text; STDOUT.flush }
    wait = ->(what, timeout = 20, &cond) {
      deadline = MB::U.clock_now + timeout
      done = false
      sleep 0.01 until (done = cond.call) || MB::U.clock_now > deadline
      say.("timeout: #{what}") unless done
    }
    conns = ->(port) { FA.jack_connections(port).sort }

    out = MB::Sound::DeviceOutput.new(channels: 2, backends: [:jack], profile: :low, adaptive: false)
    session = MB::Sound::Session.new(output: out, realtime: true, transport: MB::Sound::Sequence::Transport.new(bpm: 120))
    frames = Queue.new
    session.add_tap { |_mix| frames << session.frame }
    MB::Sound::Session.with_context(session: session) do
      MB::Sound.knob(:cut, 800.0, range: 100.0..4000.0)
      MB::Sound.track(:keys) { |clip| clip.tone.sine.at(-40.db) }
      MB::Sound.bg(:keys, MB::Sound.seq(MB::Sound::C3, MB::Sound::E3).n8.loop)
    end
    # (a ramp, one step a sample, to see where sound resumes)
    ramp = Queue.new
    session.add((1.constant.integral(per: :sample) * 1e-7).spy { |buf| ramp << [buf[0], buf[-1], buf.length] }, name: :ramp)
    min = MB::Sound::MIDI::Input.new(api: :jack)
    mout = MB::Sound::MIDI::Output.new(api: :jack)
    inp = MB::Sound::DeviceInput.new(channels: 1, backends: [:jack]) # (an armed audio input)
    FA.jack_connect('mbspec_kbd:out', min.port)
    FA.jack_connect(mout.port, 'mbspec_synth:in')
    wait.('playing') { out.stats[:frames_written] > 8 * session.buffer_size }
    wait.('remembered') { FA.jack_remembered.any? { |p, _, _| p == 'midi_out' } }
    say.("ready #{conns.(out.jack_ports[0]).inspect} #{conns.(min.port).inspect} #{conns.(mout.port).inspect} period #{FA.jack_info[:buffer_size]}")
    gets

    wait.('waiting') { session.reconnecting? }
    lost_frame = session.frame
    silence = inp.read(64)
    say.("waiting #{session.reconnecting?} #{R.state} input #{silence[0].abs.max} #{silence[0].length}")
    gets

    wait.('back', 30) { R.state == :connected && !session.reconnecting? && session.frame > lost_frame }
    say.("back #{out.stopped?} pending #{R.pending.length} #{conns.(out.jack_ports[0]).inspect} #{conns.(inp.jack_ports[0]).inspect} " \
         "input #{inp.read(64)[0].length} period #{FA.jack_info[:buffer_size]}")
    gets

    # (the outside clients are back, as jack-keyboard and a synth would be)
    wait.('connections') { R.pending.empty? }
    say.("restored #{conns.(min.port).inspect} #{conns.(mout.port).inspect}")
    gets

    got = nil
    wait.('midi in', 5) { (got = min.read_raw).any? }
    say.("midi in #{got.map(&:last).first(1).inspect}")
    # (a note to the synth every 50 ms until it heard one: under PipeWire a
    # message in the first moments of a new link can be lost)
    sender = Thread.new { loop { mout.write([0x90, 62, 100]); mout.write([0x80, 62, 0]); sleep 0.05 } }
    gets
    sender.kill.join

    list = []
    list << frames.pop until frames.empty?
    steps = []
    steps << ramp.pop until ramp.empty?
    step = (steps[0][1] - steps[0][0]) / (steps[0][2] - 1)
    say.("frames #{list.each_cons(2).map { |a, b| b - a }.uniq.inspect} " \
         "steps #{steps.each_cons(2).map { |a, b| ((b[0] - a[1]) / step).round(1) }.uniq.inspect} " \
         "set #{session.players.keys.sort.inspect} #{session.knobs.keys.inspect} error #{session.render_error.inspect}")

    session.close
    min.close
    mout.close
    inp.close
    R.close
    MB::Sound::Jack.close
    say.("threads #{(Thread.list - [Thread.current]).map(&:name).inspect}")
  RUBY

  # The outside clients (as jack-keyboard and a synth would be): RtMidi
  # JACK ports in a process of their own.  "send" plays notes into our
  # MIDI input; "read" prints the first message that reached the synth.
  OUTSIDE = <<~'RUBY'.freeze
    require 'bundler/setup'
    require 'mb-sound'
    kbd = MB::Sound::FastMIDI::Output.new(:jack, 'mbspec_kbd', nil, 'out')
    synth = MB::Sound::FastMIDI::Input.new(:jack, 'mbspec_synth', nil, 'in', 64, nil)
    puts 'up'
    STDOUT.flush
    sender = nil
    while (line = STDIN.gets)
      case line.strip
      when 'send'
        # (every 50 ms until "read": see the synth's notes)
        sender = Thread.new { loop { kbd.send_bytes("\x90\x3c\x64".b); kbd.send_bytes("\x80\x3c\x00".b); sleep 0.05 } }
      when 'read'
        sender&.kill&.join
        got = []
        deadline = MB::U.clock_now + 10
        sleep 0.01 while (got = synth.read).empty? && MB::U.clock_now < deadline
        puts got.map(&:last).first(1).inspect
        STDOUT.flush
      end
    end
  RUBY

  # Starts OUTSIDE with +env+, returning [stdin, stdout, wait thread] once
  # its ports are up.
  def start_outside(env)
    lib = File.expand_path('../../../../lib', __dir__)
    stdin, stdout, thread = Open3.popen2(env, RbConfig.ruby, '-I', lib, '-e', OUTSIDE)
    expect(IO.select([stdout], nil, nil, 60) && stdout.gets).to eq("up\n")
    [stdin, stdout, thread]
  end

  # Ends an OUTSIDE process (as a JACK client does when its server goes).
  def stop_outside(outside)
    return unless outside
    stdin, stdout, thread = outside
    stdin.close unless stdin.closed?
    Process.kill('TERM', thread.pid) unless thread.join(5)
    thread.join(10)
    stdout.close
  end

  # Runs RECONNECT_SET with +env+, calling +kill+ and +restart+ between
  # its steps, with the outside clients started before it and again once
  # it is back.  Returns [stdout lines, stderr, status, what the synth heard].
  def run_set(env, kill:, restart:)
    lib = File.expand_path('../../../../lib', __dir__)
    lines = []
    heard = nil
    outside = start_outside(env)
    Open3.popen3(env, RbConfig.ruby, '-I', lib, '-e', RECONNECT_SET) do |stdin, stdout, stderr, thread|
      err = Thread.new { stderr.read }
      read = -> {
        ready = IO.select([stdout], nil, nil, 60)
        line = ready && stdout.gets
        lines << line.to_s.chomp
        line
      }
      steps = -> {
        return unless read.call&.start_with?('ready')
        kill.call
        stop_outside(outside)
        outside = nil
        stdin.puts 'go'
        read.call # waiting
        expect(restart.call).to eq(nil)
        stdin.puts 'go'
        read.call # back
        outside = start_outside(env)
        stdin.puts 'go'
        read.call # restored
        outside[0].puts 'send'
        stdin.puts 'go'
        read.call # midi in
        outside[0].puts 'read'
        heard = IO.select([outside[1]], nil, nil, 30) && outside[1].gets&.chomp
        stdin.puts 'go'
        stdin.close
        lines.concat(stdout.read.to_s.lines(chomp: true)) # (the rest)
      }
      begin
        steps.call
      ensure
        stop_outside(outside)
        stdin.close unless stdin.closed?
        unless thread.join(60)
          Process.kill('KILL', thread.pid) rescue nil
        end
      end
      [lines, err.value, thread.value, heard]
    end
  end

  # The checks both servers share.
  def expect_reconnected(lines, err, status, heard, period:)
    expect(status.success?).to eq(true), "#{status.inspect}\n#{lines.join("\n")}\n#{err.lines.first(40).join}"
    expect(lines.grep(/timeout/)).to eq([]), "#{lines.join("\n")}\n#{err.lines.first(40).join}"
    expect(lines[1]).to eq('waiting true retrying input 0.0 64') # (silence from the input while it is gone)
    expect(lines[2]).to start_with('back false pending 2') # (the outside clients are not back yet)
    expect(lines[2]).to end_with("period #{period}") if period
    expect(lines[3]).to eq('restored ["mbspec_kbd:out"] ["mbspec_synth:in"]')
    expect(lines[4]).to eq('midi in ' + ["\x90<d".b].inspect)
    expect(heard).to eq(["\x90>d".b].inspect)
    # (no buffer lost or repeated, and the ramp went on from its last sample)
    expect(lines[5]).to eq('frames [256] steps [1.0] set [:keys, :ramp] [:cut, :"keys/sine/amplitude", :"keys/sine/phase", :"keys/sine/retrigger", :"keys/sine/legato"] error nil')
    expect(lines[6]).to eq('threads []')

    # (one line when audio goes, one when it is back: the child's warnings)
    expect_script_warnings(/Audio: (PipeWire|the JACK server) went away/, /Audio is back after/)
    notices = err.lines.grep(/Audio|Background session|stopped with an error/)
    expect(notices.length).to eq(2), err
    expect(notices[0]).to match(/\AAudio: (PipeWire|the JACK server) went away; reconnecting in the background/)
    expect(notices[1]).to match(/\AAudio is back after [\d.]+ s \(JACK client \S+, 5 ports, \d connections? restored, 2 waiting for their ports\)/)
  end

  # (each server starts before its example, so the wait for another spec
  # process's JACK dummy server, which holds JackDummy's lock, isn't
  # counted in the example's time budget)
  context 'with jackd' do
    before(:context) { @jack_error = JackDummy.start }
    after(:context) { JackDummy.stop }

    it 'reconnects to a restarted jackd and plays on with the set and its connections' do
      skip @jack_error if @jack_error

      lines, err, status, heard = run_set({ 'OUTPUT_TYPE' => nil, 'AUDIO_BACKEND' => nil }, kill: -> { JackDummy.kill_server }, restart: -> { JackDummy.restart_server })
      expect_reconnected(lines, err, status, heard, period: nil)
      expect(lines[0]).to start_with('ready ["system:playback_1"] ["mbspec_kbd:out"] ["mbspec_synth:in"]')
      expect(lines[2]).to include('input 64')
      expect(lines[2]).to include('["system:playback_1"] ["system:capture_1"]') # (restored at once: the server's own ports)
      expect(err).not_to match(/Cannot read socket|CheckRes error|JackSocketClientChannel/) # (libjack's lines when its server goes)
    end
  end

  context 'with PipeWire' do
    before(:context) { @pw_error = PipeWireDummy.start }
    after(:context) { PipeWireDummy.stop }

    it 'reconnects to a restarted PipeWire and asks for its period again' do
      skip @pw_error if @pw_error

      env = PipeWireDummy.jack_env.merge('OUTPUT_TYPE' => nil, 'AUDIO_BACKEND' => nil, 'PIPEWIRE_QUANTUM' => nil, 'PIPEWIRE_LATENCY' => nil)
      lines, err, status, heard = run_set(env, kill: -> { PipeWireDummy.kill }, restart: -> { PipeWireDummy.restart })
      expect(lines[0]).to start_with('ready [] ["mbspec_kbd:out"] ["mbspec_synth:in"] period 256')
      expect_reconnected(lines, err, status, heard, period: 256)
    end
  end
end
