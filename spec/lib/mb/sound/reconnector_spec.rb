require 'open3'

# Audio coming back after its device or server went away (reconnect-1; the
# maintainer's pick of 2026-12-06, "Auto, keep playing").  These examples
# stop miniaudio's null device under a realtime Session, as an unplugged
# interface would (FastAudio::Playback#stop_device); the JACK and PipeWire
# server restarts are in reconnect_jack_spec.rb.
RSpec.describe(MB::Sound::Reconnector, :aggregate_failures) do
  R = MB::Sound::Reconnector unless defined?(R)

  # (the console's wording and give-up, as bin/sound.rb in live mode has a
  # prompt to type `reconnect` at; scripts, which have none, are in
  # 'in a script' below)
  before(:each) { allow(R).to receive(:prompt?).and_return(true) }

  after(:each) do
    @session&.close
    @out&.close
    R.reset!
  end

  # A realtime Session on the null device playing a ramp (one step a
  # sample), with a tap keeping each buffer's frame and its first and last
  # value.
  def ramp_session
    @out = MB::Sound::DeviceOutput.new(channels: 2, backends: [:null], adaptive: false, conceal: false, capture: 48000)
    @session = MB::Sound::Session.new(output: @out, realtime: true, transport: MB::Sound::Sequence::Transport.new(bpm: 120))
    @taps = Queue.new
    @session.add_tap { |mix| @taps << [@session.frame, mix[0][0], mix[0][-1]] }
    @session.add(1.constant.integral(per: :sample) * 1e-6, name: :ramp)
    wait_until!('the render thread writing') { @out.stats[:frames_written] > 4 * @session.buffer_size }
    @session
  end

  def render_thread_alive?
    @session.instance_variable_get(:@thread)&.alive?
  end

  def taps
    list = []
    list << @taps.pop until @taps.empty?
    list
  end

  describe 'DeviceOutput#reopen' do
    it 'opens the same device again in the same object after it stopped' do
      @out = MB::Sound::DeviceOutput.new(channels: 2, backends: [:null], adaptive: false)
      old = @out.instance_variable_get(:@playback)
      expect(@out.reconnect_needed?).to eq(false)

      old.stop_device
      expect(@out.stopped?).to eq(true)
      expect(@out.reconnect_needed?).to eq(true)
      expect { @out.write([Numo::SFloat.zeros(64)] * 2) }.to raise_error(MB::Sound::FastAudio::Error, /stopped/)

      expect(@out.reopen).to equal(@out)
      expect(old.closed?).to eq(true)
      expect(@out.stopped?).to eq(false)
      expect(@out.reconnect_needed?).to eq(false)
      expect(@out.write([Numo::SFloat.zeros(64)] * 2)).to eq(64)
    end
  end

  it 'stops the render thread quietly, keeps the set, and plays on from where sound stopped, faded in' do
    ramp_session
    MB::Sound::Session.with_context(session: @session) { MB::Sound.knob(:cut, 800.0, range: 100.0..4000.0) }
    before = taps

    expect {
      @out.instance_variable_get(:@playback).stop_device
      wait_until!('the session waiting') { @session.reconnecting? }
      wait_until!('audio back') { R.state == :connected && render_thread_alive? && !@session.reconnecting? }
      wait_until!('buffers after the reconnect') { @taps.length > 4 }
    }.to output(/\AAudio: the output "NULL Playback Device" stopped; reconnecting in the background for up to a minute \(`reconnect` tries now\)\nAudio is back after [\d.]+ s\n\z/).to_stderr

    after = taps
    all = before + after
    expect(all.each_cons(2).map { |a, b| b[0] - a[0] }.uniq).to eq([@session.buffer_size]) # (no buffer lost or repeated)
    # (each buffer starts one step after the last one ended: one sample's
    # step of the ramp, at the master gain)
    step = (all[0][2] - all[0][1]) / (@session.buffer_size - 1)
    expect(all.each_cons(2).map { |a, b| ((b[1] - a[2]) / step).round(3) }.uniq).to eq([1.0])
    # (what the new playback played: silence, then the first buffer faded
    # in over PauseFade::FADE_SECONDS)
    fade = (MB::Sound::Session::PauseFade::FADE_SECONDS * 48000).round
    played = first = nil
    wait_until!('the first buffer played') {
      played = @out.captured[0]
      first = (0...played.length).find { |i| played[i] != 0 }
      first && played.length > first + fade
    }
    expect(played[first].abs).to be < 0.02 * played[first + fade].abs
    expect(@session.render_error).to eq(nil)
    expect(@session.players.keys).to eq([:ramp])
    expect(@session.knobs.keys).to eq([:cut])
    expect(@out.stopped?).to eq(false)
  end

  it 'stays paused when the session was paused' do
    ramp_session
    @session.paused = true
    wait_until!('paused') { @session.pause_state == :paused }

    expect {
      @out.instance_variable_get(:@playback).stop_device
      wait_until!('the session waiting') { @session.reconnecting? }
      wait_until!('audio back') { R.state == :connected && render_thread_alive? }
    }.to output(/Audio is back/).to_stderr
    frame = @session.frame
    wait_until!('silence written') { @out.stats[:frames_written] > 4 * @session.buffer_size }
    expect(@session.pause_state).to eq(:paused)
    expect(@session.frame).to eq(frame) # (nothing renders while paused)

    @session.paused = false
    wait_until!('playing') { @session.pause_state == :playing }
  end

  it 'gives up after a minute, says how to try again, and `reconnect` brings it back' do
    ramp_session
    now = 1000.0
    allow(R).to receive(:clock) { now }
    allow(@out).to receive(:reopen).and_raise(MB::Sound::FastAudio::Error, 'no device yet')

    expect {
      @out.instance_variable_get(:@playback).stop_device
      wait_until!('a failed attempt') { R.last_error }
      now += 60
      wait_until!('giving up') { R.state == :gave_up }
    }.to output(/stopped; reconnecting.*\nAudio: still gone after 60 s \(no device yet\); `reconnect` tries again\n\z/).to_stderr
    expect(R.instance_variable_get(:@thread)).to eq(nil)

    # (nothing starts the render thread while the output is gone)
    @session.add(220.hz.sine.at(0.01), name: :more)
    expect(render_thread_alive?).to be_falsey
    expect(@session.reconnecting?).to eq(true)

    expect { expect(R.reconnect).to eq(false) }.to output("Audio: still gone (no device yet); `reconnect` tries again\n").to_stdout

    allow(@out).to receive(:reopen).and_call_original
    now += 5
    expect { expect(R.reconnect).to eq(true) }.to output("Audio is back after 65.0 s\n").to_stderr
    wait_until!('rendering') { render_thread_alive? && @taps.length > 2 }
    expect(R.state).to eq(:connected)
    expect(@session.players.keys).to contain_exactly(:ramp, :more)
  end

  it 'says there is nothing to reconnect while audio is connected' do
    expect { expect(R.reconnect).to eq(true) }.to output("Audio is connected; nothing to reconnect\n").to_stdout
  end

  it 'is the console command `reconnect`, with a help page' do
    expect { expect(MB::Sound.reconnect).to eq(true) }.to output("Audio is connected; nothing to reconnect\n").to_stdout
    require 'mb/sound/help' # (help loads at the first `help`: HelpAutoload)
    expect(MB::Sound::Help::TOPICS.fetch(:files).commands).to include(:reconnect)
  end

  it 'forgets a Session that closes while it waits' do
    ramp_session
    allow(@out).to receive(:reopen).and_raise(MB::Sound::FastAudio::Error, 'no device yet')
    expect {
      @out.instance_variable_get(:@playback).stop_device
      wait_until!('waiting') { @session.reconnecting? }
    }.to output(/stopped; reconnecting/).to_stderr
    @session.close
    expect(@session.reconnecting?).to eq(false)
  end

  describe 'DeviceOutput#write' do
    it 'goes on with the new device when a reopen closes the one it waits on' do
      @out = MB::Sound::DeviceOutput.new(channels: 2, backends: [:null], adaptive: false, conceal: false)
      old = @out.instance_variable_get(:@playback)
      old.stall_timeout = 0
      old.hold_device = true
      buf = [Numo::SFloat.zeros(512)] * 2
      writer = Thread.new { n = 0; loop { n += @out.write(buf); break n if n > 48000 } }
      wait_until!('the writer waiting') { writer.status == 'sleep' && @out.stats[:queued] > 0 }
      @out.reopen
      expect(writer.value).to be > 48000
      expect(old.closed?).to eq(true)
    end
  end

  describe 'a named output device' do
    # (miniaudio's null device, asked for by name; "unplugged" while gone
    # is true: its name then matches no device)
    before do
      @gone = false
      allow(MB::Sound::DeviceOutput).to receive(:device_index).and_wrap_original { |m, dev, **kw|
        raise MB::Sound::DeviceOutput::NoSuchDevice, "No output device matches #{dev.inspect}" if @gone && dev == 'NULL'
        m.call(dev, **kw)
      }
    end

    def named_session
      @out = MB::Sound::DeviceOutput.new(channels: 2, backends: [:null], device: 'NULL', adaptive: false, conceal: false)
      @session = MB::Sound::Session.new(output: @out, realtime: true, transport: MB::Sound::Sequence::Transport.new(bpm: 120))
      @taps = Queue.new
      @session.add_tap { |mix| @taps << [@session.frame, mix[0][0], mix[0][-1]] }
      @session.add(220.hz.sine.at(0.01), name: :tone)
      wait_until!('the render thread writing') { @out.stats[:frames_written] > 4 * @session.buffer_size }
    end

    it 'waits for the same device, and `reconnect` falls back to the default device' do
      named_session
      expect(@out.named_device).to eq('NULL')
      @gone = true
      expect {
        @out.stop_device
        wait_until!('a failed attempt') { R.last_error }
      }.to output(/stopped; reconnecting/).to_stderr
      expect(R.last_error).to be_a(MB::Sound::DeviceOutput::NoSuchDevice)
      expect(@session.reconnecting?).to eq(true)

      expect { expect(R.reconnect).to eq(true) }.to output(/\AAudio is back after [\d.]+ s; the named device "NULL" is still gone; using the default device\n\z/).to_stderr
      wait_until!('rendering') { render_thread_alive? && !@session.reconnecting? }
      expect(@out.fallback?).to eq(true)
      expect(@out.stopped?).to eq(false)

      # (a reconnect typed while it is still gone says so)
      expect { expect(R.reconnect).to eq(true) }.to output("Audio is connected (the named device \"NULL\" is still gone; using the default device)\n").to_stdout
      expect(@out.fallback?).to eq(true)

      # (back: only a typed reconnect moves it, through the usual reopen)
      @gone = false
      expect {
        expect(R.reconnect).to eq(true)
        wait_until!('back on the named device') { R.state == :connected && !@out.fallback? && render_thread_alive? }
      }.to output(/\AAudio: switching back to the named device "NULL"\nAudio is back after [\d.]+ s\n\z/).to_stderr
      expect(@session.players.keys).to eq([:tone])
      expect(@session.render_error).to eq(nil)
    end

    it 'tries the named device first when the default device it fell back to stops' do
      named_session
      @gone = true
      expect {
        @out.stop_device
        wait_until!('a failed attempt') { R.last_error }
        R.reconnect
        wait_until!('on the fallback') { @out.fallback? && R.state == :connected }
      }.to output(/using the default device/).to_stderr

      @gone = false
      expect {
        @out.stop_device
        wait_until!('back on the named device') { R.state == :connected && !@out.fallback? && render_thread_alive? }
      }.to output(/stopped; reconnecting.*\nAudio is back after [\d.]+ s\n\z/).to_stderr
    end
  end

  describe 'a device that stops pulling (a silent stall)' do
    it 'counts as stopped after its stall timeout while the writer waits, and reconnects' do
      ramp_session
      pb = @out.instance_variable_get(:@playback)
      expect(pb.stall_timeout).to eq(5.0)
      pb.stall_timeout = 0.3
      expect {
        pb.hold_device = true
        wait_until!('the session waiting') { @session.reconnecting? }
        wait_until!('audio back') { R.state == :connected && render_thread_alive? }
      }.to output(/\AAudio: the output "NULL Playback Device" stopped responding; reconnecting.*\nAudio is back after [\d.]+ s\n\z/).to_stderr
      expect(pb.stalled?).to eq(true)
      expect(pb.closed?).to eq(true)
      expect(@out.stalled?).to eq(false) # (the new device)
      wait_until!('buffers after the reconnect') { @taps.length > 4 }
      all = taps
      step = (all[0][2] - all[0][1]) / (@session.buffer_size - 1)
      expect(all.each_cons(2).map { |a, b| ((b[1] - a[2]) / step).round(3) }.uniq).to eq([1.0])
    end

    it 'does not count a device that takes nothing while nothing waits to be written' do
      @out = MB::Sound::DeviceOutput.new(channels: 2, backends: [:null], adaptive: false, conceal: false)
      pb = @out.instance_variable_get(:@playback)
      pb.stall_timeout = 0.2
      pb.hold_device = true
      t = MB::U.clock_now
      wait_until!('a while') { MB::U.clock_now - t > 0.5 } # (no write waits, so no stall)
      expect(@out.stopped?).to eq(false)

      # (a writer waiting for room on the held device: a stall)
      expect {
        loop { @out.write([Numo::SFloat.zeros(512)] * 2) }
      }.to raise_error(MB::Sound::FastAudio::Error, 'The audio device stopped responding')
      expect(@out.stalled?).to eq(true)
      expect(R.state).to eq(:connected) # (no Session: nothing reported it)
    end

    it 'does not count a paused session on a working device' do
      ramp_session
      @out.instance_variable_get(:@playback).stall_timeout = 0.2
      @session.paused = true
      wait_until!('paused') { @session.pause_state == :paused }
      w = @out.stats[:frames_written]
      wait_until!('silence written for a while') { @out.stats[:frames_written] > w + 48000 * 0.6 }
      expect(@out.stopped?).to eq(false)
      expect(R.state).to eq(:connected)
    end

    # The whole process stopped (as in a VM pause or sleep) for longer than
    # the stall timeout: the writer wakes once before the device thread has
    # run again, so it doesn't count.
    it 'does not count the whole process stopping for longer than the timeout' do
      lib = File.expand_path('../../../../lib', __dir__)
      child = <<~'RUBY'
        require 'bundler/setup'
        require 'mb-sound'
        out = MB::Sound::DeviceOutput.new(channels: 2, backends: [:null], adaptive: false, conceal: false)
        out.instance_variable_get(:@playback).stall_timeout = 0.3
        buf = [Numo::SFloat.zeros(512)] * 2
        writer = Thread.new { loop { out.write(buf) } rescue $! }
        sleep 0.2
        puts 'go'
        STDOUT.flush
        STDIN.gets
        t = MB::U.clock_now
        sleep 0.01 while MB::U.clock_now - t < 0.5 && writer.alive?
        puts "after #{writer.alive? ? 'writing' : writer.value.message} stalled #{out.stalled?}"
        writer.kill.join
        out.close
      RUBY
      Open3.popen2(RbConfig.ruby, '-I', lib, '-e', child) do |stdin, stdout, thread|
        expect(IO.select([stdout], nil, nil, 60) && stdout.gets).to eq("go\n")
        Process.kill('STOP', thread.pid)
        t = MB::U.clock_now
        wait_until!('a second') { MB::U.clock_now - t > 1.0 }
        Process.kill('CONT', thread.pid)
        stdin.puts 'go'
        expect(IO.select([stdout], nil, nil, 60) && stdout.gets).to eq("after writing stalled false\n")
        stdin.close
        expect(thread.value.success?).to eq(true)
      end
    end
  end

  # reconnect-notice-order-1: when the sound card's ports go a moment before
  # their server (a graceful restart stops the session manager first), the
  # watch said "the ports it played into went away" before "PipeWire went
  # away".  The line now waits GONE_HOLD seconds and is dropped if the server
  # goes meanwhile.  (The watch's looks are driven by hand here, on a fake
  # output whose looks return the given notes; reconnect_ports_spec.rb has
  # the same on a PipeWire daemon.)
  describe 'the line about the ports an output played into going away' do
    let(:gone) { { gone: ['Card A:playback_FL', 'Card A:playback_FR'] } }
    let(:gone_line) {
      'Audio out: the ports it played into went away (Card A:playback_FL, Card A:playback_FR); it plays into nothing until playback ports appear (`reconnect` tries now)'
    }

    before(:each) do
      @now = 100.0
      @said = []
      @lost = false
      @generation = 1
      @fake = Struct.new(:notes) {
        def check_routes(_now) = notes.shift
        def closed? = false
        def route_state = :waiting
        def unconnected? = true
        def connect_by_rule(**) = []
        def route_grace_left = nil
        def jack_ports = ['sound:out_1', 'sound:out_2']
      }.new([])
      allow(R).to receive(:clock) { @now }
      allow(R).to receive(:start_worker) # (the looks are driven by hand)
      allow(R).to receive(:say) { |t| @said << t }
      allow(R).to receive(:puts) { |t| @said << t }
      allow(R).to receive(:jack_outputs) { [@fake] }
      allow(MB::Sound::Jack).to receive(:lost?) { @lost }
      allow(MB::Sound::Jack).to receive(:pipewire?).and_return(true)
      allow(MB::Sound::Jack).to receive(:generation) { @generation }
      allow(MB::Sound::FastAudio).to receive(:jack_forget)
    end

    def look(note = nil)
      @fake.notes << note if note
      R.send(:watch_step)
    end

    it 'says it once GONE_HOLD has passed with the server still there (a card unplugged)' do
      look(gone)
      expect(@said).to eq([])
      expect(R.send(:watch_wait)).to be_within(1e-9).of(R::GONE_HOLD) # (the watch wakes for it)
      @now += R::GONE_HOLD - 0.01
      look
      expect(@said).to eq([])
      @now += 0.01
      look
      expect(@said).to eq([gone_line])
      @now += 10
      look
      expect(@said).to eq([gone_line])
    end

    it 'drops it when the server goes away meanwhile, saying only that' do
      look(gone)
      @now += 0.1
      @lost = true # (the shutdown callback ran; the render thread's write finds it)
      R.stopped(@fake)
      @now += R::GONE_HOLD
      look
      expect(@said).to eq(['Audio: PipeWire went away; reconnecting in the background for up to a minute (`reconnect` tries now)'])
    end

    # (the edges of the hold: a server that goes just under GONE_HOLD after
    # the look that saw its card's ports go is the only line; one that goes
    # just over it comes after the card's line, as an unplug would)
    it 'says only the server line just under GONE_HOLD, and both lines in order just over it' do
      [[R::GONE_HOLD - 0.01, ['Audio: PipeWire went away']], [R::GONE_HOLD + 0.01, [gone_line, 'Audio: PipeWire went away']]].each do |gap, lines|
        R.reset!
        @said.clear
        @lost = false
        look(gone)
        @now += gap
        look # (the watch wakes when the line is due)
        @lost = true
        R.stopped(@fake)
        @now += 1
        look
        expect(@said.map { |l| l.sub(/; reconnecting.*/, '') }).to eq(lines), "gap #{gap}"
      end
    end

    it 'drops it when the server went away or came back as another client before anyone said so' do
      look(gone)
      @now += R::GONE_HOLD
      @lost = true
      R.send(:say_held, due: @now)
      look(gone)
      @lost = false
      @generation = 2
      @now += R::GONE_HOLD
      R.send(:say_held, due: @now)
      expect(@said).to eq([])
    end

    it 'says it first when something comes of it within GONE_HOLD' do
      look(gone)
      @now += 0.1
      look(connected: ['Card A:playback_FL', 'Card A:playback_FR'], moved: false) # (plugged back in)
      expect(@said).to eq([gone_line, 'Audio out: connected to Card A:playback_FL, Card A:playback_FR again'])

      @said.clear
      look(gone)
      R.reconnect # (typed)
      expect(@said).to eq([gone_line, 'Audio out: there are no playback ports to connect to; the output is connected when they appear'])
    end
  end

  # reconnect-scripts-1 (the maintainer's desktop, 2026-12-12: "A song
  # script did not reconnect and resume"): a script's main thread waited in
  # MB::Sound.wait, which took the render thread stopping for the reconnect
  # as the song's end, and the script exited while the reconnect still
  # tried.  Scripts have no prompt to type `reconnect` at, so past GIVE_UP
  # they keep trying (his pick: "keep waiting and retrying").
  describe 'in a script (no prompt to type `reconnect` at)' do
    before(:each) { allow(R).to receive(:prompt?).and_return(false) }

    # The next line said (from a Queue), failing instead of hanging.
    def next_line(q)
      wait_until!('a line') { !q.empty? }
      q.pop
    end

    it 'keeps trying past a minute, saying so once a minute, and plays on when audio is back' do
      ramp_session
      now = 1000.0
      said = Queue.new
      allow(R).to receive(:clock) { now }
      allow(R).to receive(:say) { |t| said << t }
      # (the retry pauses are real waits, FIRST_WAIT doubling to MAX_WAIT:
      # 11 s of this example; the clock above is what the lines count, so
      # the pauses are cut short without changing what is said)
      allow(R).to receive(:pause).and_wrap_original { |m, seconds| m.call([seconds, 0.005].min) }
      allow(@out).to receive(:reopen).and_raise(MB::Sound::FastAudio::Error, 'no device yet')

      @out.instance_variable_get(:@playback).stop_device
      expect(next_line(said)).to eq('Audio: the output "NULL Playback Device" stopped; reconnecting in the background until it is back (Ctrl-C stops)')
      wait_until!('a failed attempt') { R.last_error }
      now += 60
      expect(next_line(said)).to eq('Audio: still gone after 60 s (no device yet); still trying every 2 s (Ctrl-C stops)')
      expect(R.state).to eq(:retrying)
      calls = 0
      allow(@out).to receive(:reopen) { calls += 1; raise MB::Sound::FastAudio::Error, 'no device yet' }
      wait_until!('attempts go on after the minute') { calls >= 2 }
      now += 30
      wait_until!('another attempt') { calls >= 4 }
      expect(said).to be_empty # (one line a minute)
      now += 30
      expect(next_line(said)).to eq('Audio: still gone after 2 min (no device yet); still trying every 2 s (Ctrl-C stops)')
      expect(@session.reconnecting?).to eq(true)
      expect(@session.playing_on?).to eq(true)

      allow(@out).to receive(:reopen).and_call_original
      expect(next_line(said)).to match(/\AAudio is back after 120\.\d s\z/)
      wait_until!('rendering') { render_thread_alive? && @taps.length > 2 }
      expect(R.state).to eq(:connected)
    end

    it 'keeps MB::Sound.wait waiting through the outage; the song plays on and the wait ends at its end' do
      @out = MB::Sound::DeviceOutput.new(channels: 2, backends: [:null], adaptive: false, conceal: false)
      @session = MB::Sound::Session.new(output: @out, realtime: true, transport: MB::Sound::Sequence::Transport.new(bpm: 120))
      allow(R).to receive(:say)
      gone = true
      allow(@out).to receive(:reopen).and_wrap_original { |m, *a, **kw| raise MB::Sound::FastAudio::Error, 'no device yet' if gone; m.call(*a, **kw) }
      @session.add(220.hz.sine.at(0.01).until(0.4), name: :song)
      waiter = Thread.new { MB::Sound::Session.with_context(session: @session) { MB::Sound.wait(timeout: 30) } }
      wait_until!('playing') { @session.frame > 0 }
      at = @session.frame
      @out.instance_variable_get(:@playback).stop_device
      wait_until!('waiting for audio') { @session.reconnecting? && R.last_error }
      expect(@session.running?).to eq(false)
      expect(waiter.alive?).to eq(true) # (before: the wait had returned, and a script exited here)
      expect(@session.frame - at).to be < 48_000 * 0.4 # (the song isn't over)

      gone = false
      expect(waiter.value).to eq(true) # (true: the song ended; false would be the timeout)
      expect(@session.frame).to be >= 48_000 * 0.4 # (it played on to its end)
    end
  end

  it 'has a transition for every event in every state it can be in' do
    states = R::TRANSITIONS.keys.map(&:first).uniq
    expect(states).to contain_exactly(:connected, :retrying, :waiting_ports, :gave_up)
    states.each do |s|
      expect(R::TRANSITIONS).to include([s, :lost]), "#{s} + :lost"
      expect(R::TRANSITIONS).to include([s, :back]), "#{s} + :back"
    end
    # (the server comes back to whatever was gone; an attempt never runs
    # while connected)
    (states - [:connected]).each { |s| expect(R::TRANSITIONS).to include([s, :server_back]), "#{s} + :server_back" }
    expect(R::TRANSITIONS.values.uniq).to contain_exactly(:connected, :retrying, :waiting_ports, :gave_up)
    # (waiting for ports has no limit: giving up only says so)
    expect(R::TRANSITIONS[[:waiting_ports, :give_up]]).to eq(:waiting_ports)
  end
end
