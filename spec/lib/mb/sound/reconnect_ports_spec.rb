require 'json'
require_relative '../../../support/pipewire_dummy'

# Sound card ports that come back late, under other names, or never
# (reconnect-3; the maintainer's Linux desktop, 2026-12-06: after
# restarting PipeWire and WirePlumber the sound did not come back).  A
# child process plays a Session through PipeWire's JACK into a sink that
# stands for a sound card (PipeWireDummy.create_sink: ALSA's null PCM, so
# PipeWire lists its ports as physical playback ports, as a card's are);
# the spec restarts the daemon and makes the sink again late, under another
# name, or not at all, as a session manager would.  Sound flows when the
# output's ports are linked (the daemon's own link list), the server pulls
# the output, and the Session renders again.
RSpec.describe(MB::Sound::Reconnector, 'with sound card ports that come back late, renamed, or never', :aggregate_failures) do
  CARD_CHILD = <<~'RUBY'.freeze
    require 'bundler/setup'
    require 'mb-sound'
    require 'json'
    FA = MB::Sound::FastAudio
    R = MB::Sound::Reconnector
    # (shorter waits for the spec)
    [
      ['MB::Sound::DeviceOutput::JackRoutes', :ROUTE_GRACE, ENV['SPEC_ROUTE_GRACE']],
      ['MB::Sound::Reconnector', :GIVE_UP, ENV['SPEC_GIVE_UP']],
      ['MB::Sound::Reconnector', :GONE_HOLD, ENV['SPEC_GONE_HOLD']],
      ['MB::Sound::Reconnector', :SETTLE, ENV['SPEC_SETTLE']],
      ['MB::Sound::Reconnector', :FIRST_WAIT, ENV['SPEC_FIRST_WAIT']],
    ].each do |path, name, value|
      next unless value && Object.const_defined?(path)
      mod = Object.const_get(path)
      mod.send(:remove_const, name) if mod.const_defined?(name, false)
      mod.const_set(name, Float(value))
    end

    R.prompt = true # (the console's lines, as bin/sound.rb: a prompt to type `reconnect` at)
    out = MB::Sound::DeviceOutput.new(channels: 2, backends: [:jack], profile: :default, adaptive: false)
    session = MB::Sound::Session.new(output: out, realtime: true, transport: MB::Sound::Sequence::Transport.new(bpm: 120))
    session.add(220.hz.sine.at(-20.db), name: :tone)
    while (line = STDIN.gets)
      cmd, *args = line.split("\t").map(&:strip)
      case cmd
      when 'state'
        puts JSON.generate(
          conns: (out.jack_ports || []).map { |p| FA.jack_connections(p) rescue [] }, state: R.state, waiting: session.reconnecting?,
          frame: session.frame, played: out.frames_played, remembered: FA.jack_remembered.length, routes: (out.route_state if out.respond_to?(:route_state))
        )
      when 'reconnect' then puts "reconnect #{R.reconnect.inspect}"
      when 'connect' then FA.jack_connect(*args)
      when 'disconnect' then FA.jack_disconnect(*args)
      when 'quit' then break
      end
      STDOUT.flush
    end
    session.close
    out.close
    R.close
    MB::Sound::Jack.close
  RUBY

  # A CARD_CHILD process: #state asks for its state; #said is what it
  # printed (stderr lines and stdout lines that aren't states).
  class CardChild
    def initialize(extra = {}, code = CARD_CHILD)
      env = PipeWireDummy.child_env({ 'OUTPUT_TYPE' => nil, 'AUDIO_BACKEND' => nil, 'PIPEWIRE_QUANTUM' => nil, 'PIPEWIRE_LATENCY' => nil,
                                      'JACK_CLIENT_NAME' => 'sound', 'AUDIO_ADAPTIVE' => '0', 'OUTPUT_DEVICE' => nil }.merge(extra))
      in_r, @in = IO.pipe
      @out, out_w = IO.pipe
      err_r, err_w = IO.pipe
      @pid = spawn(env, RbConfig.ruby, '-I', File.expand_path('../../../../lib', __dir__), '-e', code, in: in_r, out: out_w, err: err_w)
      [in_r, out_w, err_w].each(&:close)
      @said = []
      @status = nil # (the child's Process::Status once reaped)
      @killed = false
      @lock = Mutex.new
      @err = Thread.new { err_r.each_line { |l| @lock.synchronize { @said << l.chomp } } }
    end

    def said
      @lock.synchronize { @said.dup }
    end

    # The lines about audio (Reconnector's and the output's), in order.
    def audio_lines
      said.grep(/\AAudio/)
    end

    def send_command(*words)
      @in.puts(words.join("\t"))
      @in.flush
    end

    # The child's state (a Hash), reading what it printed before it.
    def state
      send_command('state')
      loop do
        ready = IO.select([@out], nil, nil, 30) or raise "the child did not answer; it said:\n#{said.join("\n")}"
        line = @out.gets or raise exited
        return JSON.parse(line) if line.start_with?('{')
        @lock.synchronize { @said << line.chomp }
        _ = ready
      end
    end

    # The failure text for a child that exited unasked: how it ended and
    # everything it wrote to stderr, whole (segv-hunt-2: a crash's Ruby
    # [BUG] header and backtrace come before its memory map, and the last
    # five lines kept before showed only the map).
    def exited
      @err.join(10) # (its stderr ends with the child)
      deadline = MB::U.clock_now + 10
      sleep 0.02 until (@status = Process.wait2(@pid, Process::WNOHANG)&.last) || MB::U.clock_now > deadline
      "the child exited (#{ending}); its whole stderr:\n#{said.join("\n")}"
    end

    # How the child ended, as words.
    def ending
      if @status.nil? then 'still running'
      elsif @status.signaled? then "killed by SIG#{Signal.signame(@status.termsig)}"
      else "exit status #{@status.exitstatus}"
      end
    end

    # Waits up to +timeout+ seconds until the block is true for the state;
    # returns the state.
    def wait(what, timeout = 20)
      deadline = MB::U.clock_now + timeout
      loop do
        s = state
        return s if yield(s)
        raise "timeout: #{what} (#{s.inspect})\n#{said.join("\n")}" if MB::U.clock_now > deadline
        sleep 0.05
      end
    end

    # Waits until the child said a line matching +pattern+.
    def wait_said(pattern, timeout = 20)
      wait("a line matching #{pattern.inspect}", timeout) { |_| said.any? { |l| l.match?(pattern) } }
    end

    # The audio lines once one matching +pattern+ has been said.  The child
    # publishes a state a moment before it prints the line that tells of
    # it, and a line printed after a state's answer is only read with the
    # next one, so reading the lines right after a state wait can miss the
    # newest (a suite run got only the "went away" line where "is back;
    # waiting for the sound card's ports" was expected).
    def audio_lines_after(pattern)
      wait_said(pattern)
      audio_lines
    end

    # Waits until sound flows: the output linked, pulled, and the Session
    # rendering (two states apart).
    def wait_flowing(what)
      a = wait(what) { |s| s['state'] == 'connected' && !s['waiting'] && s['conns'].all? { |c| !c.empty? } }
      wait("#{what}: rendering") { |s| s['frame'] > a['frame'] && s['played'] > a['played'] && s['conns'] == a['conns'] }
    end

    # Ends the child.  Raises, with its whole stderr, if a signal it wasn't
    # sent ended it (a crash, at any moment of the example).
    def finish
      send_command('quit') rescue nil
      @in.close unless @in.closed?
      unless @status
        deadline = MB::U.clock_now + 10
        sleep 0.02 until (@status = Process.wait2(@pid, Process::WNOHANG)&.last) || MB::U.clock_now > deadline
        unless @status
          Process.kill('KILL', @pid) rescue nil
          Process.wait(@pid) rescue nil
          @killed = true
        end
      end
      @err.join(5)
      @out.close unless @out.closed?
      raise "the child crashed (#{ending}); its whole stderr:\n#{said.join("\n")}" if @status&.signaled? && !@killed
    rescue Errno::ECHILD
      nil
    end
  end

  CARD_A = ['Card A:playback_FL', 'Card A:playback_FR'].freeze

  # (the daemon starts before the examples, so its start isn't counted in
  # an example's time budget)
  before(:context) { @pw_error = PipeWireDummy.start }
  after(:context) { PipeWireDummy.stop }

  before(:each) do
    skip @pw_error if @pw_error
    # (each example starts on a daemon without sinks)
    PipeWireDummy.kill if PipeWireDummy.running?
    expect(PipeWireDummy.restart).to eq(nil)
    expect_script_warnings(/\AAudio/)
  end

  after(:each) do
    @child&.finish
  ensure
    @scripts&.each(&:finish) # (also after a child's crash raised above)
  end

  # Starts a child playing into Card A, then restarts the daemon, waiting
  # until the child waits for the card's ports.
  def play_then_restart(extra = {})
    PipeWireDummy.create_sink('card_a', description: 'Card A')
    @child = CardChild.new(extra)
    @child.wait('playing into Card A') { |st| st['conns'] == CARD_A.map { |p| [p] } }
    PipeWireDummy.kill
    @child.wait('the session waiting') { |st| st['waiting'] }
    expect(PipeWireDummy.restart).to eq(nil)
    s = @child.wait('the server back') { |st| st['state'] == 'waiting_ports' }
    expect(s['waiting']).to eq(true) # (the Session plays on only once its ports are linked)
    expect(s['conns']).to eq([[], []])
    expect(@child.audio_lines_after(/\AAudio: PipeWire is back after/)).to match([
      /\AAudio: PipeWire went away; reconnecting in the background/,
      /\AAudio: PipeWire is back after [\d.]+ s; waiting for the sound card's ports \(Card A:playback_FL, Card A:playback_FR\)\z/,
    ])
  end

  it 'waits for a card whose ports come back late, then plays on' do
    play_then_restart
    PipeWireDummy.create_sink('card_a', description: 'Card A', delay: 1.0).join
    s = @child.wait_flowing('audio back')
    expect(s['conns']).to eq(CARD_A.map { |p| [p] })
    expect(PipeWireDummy.links).to include(['sound:out_1', 'card_a:playback_FL'], ['sound:out_2', 'card_a:playback_FR'])
    expect(@child.audio_lines_after(/\AAudio is back after/).last).to match(/\AAudio is back after [\d.]+ s \(JACK client sound, 2 ports, 2 connections restored\)\z/)
    expect(@child.audio_lines.length).to eq(3)

    @child.send_command('reconnect')
    @child.wait('reconnect answered') { |_| @child.said.include?('reconnect true') }
    @child.wait_said(/\AAudio is connected; nothing to reconnect\z/)
    expect(@child.said).to include('Audio is connected; nothing to reconnect')
  end

  # (the maintainer's case: `systemctl --user restart pipewire wireplumber`
  # stops the session manager first, so the card's node and its links go
  # while the client still runs, and the server announces them removed: the
  # client's memory is empty when the server stops; before reconnect-3,
  # "Audio is back after 1.2 s (JACK client sound, 2 ports, 0 connections
  # restored)" with the output connected to nothing, and `reconnect` found
  # nothing to do)
  # (and only "PipeWire went away" is said, never "the ports it played into
  # went away" first: reconnect-notice-order-1; with the library's own hold,
  # since the gap here, a state poll, is a few ms, as in the maintainer's
  # restarts: 5-24 ms)
  it 'counts links removed just before the server stops as part of the outage' do
    PipeWireDummy.create_sink('card_a', description: 'Card A')
    @child = CardChild.new
    @child.wait('playing into Card A') { |st| st['conns'] == CARD_A.map { |p| [p] } && st['remembered'] == 2 }
    PipeWireDummy.remove_sink('card_a')
    @child.wait('the removal announced') { |st| st['remembered'] == 0 }
    PipeWireDummy.kill
    @child.wait('the session waiting') { |st| st['waiting'] }
    expect(PipeWireDummy.restart).to eq(nil)
    s = @child.wait('the server back') { |st| st['state'] == 'waiting_ports' }
    expect(s).to include('waiting' => true, 'conns' => [[], []])
    expect(@child.audio_lines_after(/\AAudio: PipeWire is back after/)).to match([
      /\AAudio: PipeWire went away; reconnecting in the background/,
      /\AAudio: PipeWire is back after [\d.]+ s; waiting for the sound card's ports \(Card A:playback_FL, Card A:playback_FR\)\z/,
    ])

    PipeWireDummy.create_sink('card_a', description: 'Card A')
    s = @child.wait_flowing('audio back')
    expect(s['conns']).to eq(CARD_A.map { |p| [p] })
    expect(@child.audio_lines_after(/\AAudio is back after/).last).to match(/\AAudio is back after [\d.]+ s \(JACK client sound, 2 ports, 2 connections restored\)\z/)
  end

  # reconnect-notice-order-1: the same with the watch's look between the
  # card going and the server going (it has seen the ports gone, and the
  # output waits for ports): before, "Audio out: the ports it played into
  # went away" came first, as if the card had been unplugged.  (A hold of
  # 5 s here: the gap is the look plus a state poll, which a loaded machine
  # could stretch past the library's 0.2 s; the hold's edges are in
  # reconnector_spec.)
  it 'says only that PipeWire went away when the watch saw the card go just before the server' do
    PipeWireDummy.create_sink('card_a', description: 'Card A')
    @child = CardChild.new('SPEC_GONE_HOLD' => '5')
    @child.wait('playing into Card A') { |st| st['conns'] == CARD_A.map { |p| [p] } && st['remembered'] == 2 }
    PipeWireDummy.remove_sink('card_a')
    @child.wait('the watch saw the ports go') { |st| st['routes'] == 'waiting' }
    PipeWireDummy.kill
    @child.wait('the session waiting') { |st| st['waiting'] }
    expect(PipeWireDummy.restart).to eq(nil)
    @child.wait('the server back') { |st| st['state'] == 'waiting_ports' }
    expect(@child.audio_lines_after(/\AAudio: PipeWire is back after/)).to match([
      /\AAudio: PipeWire went away; reconnecting in the background/,
      /\AAudio: PipeWire is back after [\d.]+ s; waiting for the sound card's ports \(Card A:playback_FL, Card A:playback_FR\)\z/,
    ])

    PipeWireDummy.create_sink('card_a', description: 'Card A')
    s = @child.wait_flowing('audio back')
    expect(s['conns']).to eq(CARD_A.map { |p| [p] })
    expect(@child.audio_lines_after(/\AAudio is back after/)).to match([
      /\AAudio: PipeWire went away/, /\AAudio: PipeWire is back after/,
      /\AAudio is back after [\d.]+ s \(JACK client sound, 2 ports, 2 connections restored\)\z/,
    ])
  end

  it 'connects by its rule to a card that comes back under other names, saying so' do
    play_then_restart('SPEC_ROUTE_GRACE' => '0.3')
    PipeWireDummy.create_sink('card_b', description: 'Card B')
    s = @child.wait_flowing('audio back on Card B')
    expect(s['conns']).to eq([['Card B:playback_FL'], ['Card B:playback_FR']])
    expect(PipeWireDummy.links).to include(['sound:out_1', 'card_b:playback_FL'], ['sound:out_2', 'card_b:playback_FR'])
    expect(@child.audio_lines_after(/\AAudio is back after/).last).to match(
      /\AAudio is back after [\d.]+ s \(JACK client sound, 2 ports, 0 connections restored\); the ports it was connected to did not come back; connected to Card B:playback_FL, Card B:playback_FR\z/
    )

    # (and when Card A comes back later, it stays where it is: no double
    # connections from the old ones)
    PipeWireDummy.create_sink('card_a', description: 'Card A')
    s = @child.state
    expect(s['conns']).to eq([['Card B:playback_FL'], ['Card B:playback_FR']])
  end

  it 'leaves a route made by hand waiting quietly, until `reconnect` connects by the rule' do
    PipeWireDummy.create_sink('rec', description: 'Recorder', physical: false)
    PipeWireDummy.create_sink('card_a', description: 'Card A')
    @child = CardChild.new('SPEC_ROUTE_GRACE' => '0.3')
    @child.wait('playing into Card A') { |st| st['conns'] == CARD_A.map { |p| [p] } }
    # (routed by hand into another program, as qpwgraph would)
    @child.send_command('disconnect', 'sound:out_1', 'Card A:playback_FL')
    @child.send_command('disconnect', 'sound:out_2', 'Card A:playback_FR')
    @child.send_command('connect', 'sound:out_1', 'Recorder:playback_FL')
    @child.send_command('connect', 'sound:out_2', 'Recorder:playback_FR')
    s = @child.wait('rewired') { |st| st['conns'] == [['Recorder:playback_FL'], ['Recorder:playback_FR']] && st['routes'] != 'rule' }
    expect(s['routes']).to eq('user')

    PipeWireDummy.kill
    @child.wait('the session waiting') { |st| st['waiting'] }
    expect(PipeWireDummy.restart).to eq(nil)
    @child.wait('the server back') { |st| st['state'] == 'waiting_ports' }
    PipeWireDummy.create_sink('card_a', description: 'Card A') # (the speakers, but not the recorder)
    # (past the grace and a few looks of the watch: still waiting, connected to nothing)
    t = MB::U.clock_now
    s = @child.wait('the grace over') { |_| MB::U.clock_now - t > 1.0 }
    expect(s).to include('state' => 'waiting_ports', 'waiting' => true, 'conns' => [[], []], 'routes' => 'user')
    expect(@child.audio_lines_after(/waiting for the sound card's ports \(Recorder:/).last).to match(/waiting for the sound card's ports \(Recorder:playback_FL, Recorder:playback_FR\)\z/)

    @child.send_command('reconnect')
    s = @child.wait_flowing('audio back by the rule')
    expect(s['conns']).to eq(CARD_A.map { |p| [p] })
    expect(@child.audio_lines_after(/\AAudio is back after/).last).to match(
      /\AAudio is back after [\d.]+ s \(JACK client sound, 2 ports, 0 connections restored\); the ports it was connected to did not come back; connected to Card A:playback_FL, Card A:playback_FR\z/
    )
  end

  # segv-hunt-2 (a merged quick run's song screen, traced on the private
  # daemon): the order of a typed `reconnect` and the card's ports coming
  # back, one example per order.  Each order worked (the output waited,
  # the timeline with it, and connected), but two said wrong things: a
  # `reconnect` after the ports were back and before the watch looked said
  # "0 connections restored); the ports it was connected to did not come
  # back; connected to Card A:..." (the same ports), and a `reconnect`
  # before the server's own attempt, the ports coming later, said "0
  # connections restored, 2 waiting for their ports" while they played.
  # (The watch first, then `reconnect`: 'waits for a card whose ports come
  # back late' above.)
  it 'says the connections were restored when `reconnect` connects the same ports before the watch looked' do
    play_then_restart('SPEC_SETTLE' => '5') # (the watch looks 5 s after the ports appear)
    PipeWireDummy.create_sink('card_a', description: 'Card A')
    @child.send_command('reconnect')
    @child.wait('reconnect answered') { |_| @child.said.include?('reconnect true') }
    s = @child.wait_flowing('audio back')
    expect(s['conns']).to eq(CARD_A.map { |p| [p] })
    expect(@child.audio_lines_after(/\AAudio is back after/)).to match([
      /\AAudio: PipeWire went away/, /\AAudio: PipeWire is back after [\d.]+ s; waiting for the sound card's ports/,
      /\AAudio is back after [\d.]+ s \(JACK client sound, 2 ports, 2 connections restored\)\z/,
    ])
  end

  it 'says `reconnect` found no ports when typed before they are back, then connects them when they appear' do
    PipeWireDummy.create_sink('card_a', description: 'Card A')
    @child = CardChild.new('SPEC_FIRST_WAIT' => '5') # (its own first attempt 5 s after the loss: the typed one is first)
    @child.wait('playing into Card A') { |st| st['conns'] == CARD_A.map { |p| [p] } }
    PipeWireDummy.kill
    @child.wait('the session waiting') { |st| st['waiting'] }
    expect(PipeWireDummy.restart).to eq(nil)
    @child.send_command('reconnect')
    @child.wait('reconnect answered') { |_| @child.said.include?('reconnect false') }
    s = @child.state
    expect(s).to include('state' => 'waiting_ports', 'waiting' => true, 'conns' => [[], []])
    f = s['frame']
    PipeWireDummy.create_sink('card_a', description: 'Card A')
    s = @child.wait_flowing('audio back')
    expect(s['conns']).to eq(CARD_A.map { |p| [p] })
    expect(s['frame']).to be > f # (the timeline waited, then plays on)
    expect(@child.said.join("\n")).not_to match(/Audio is back after [5-9]\.\d s/) # (the watch connected at once: before, it slept out its own 5 s pause first)
    expect(@child.audio_lines_after(/\AAudio is back after/)).to match([
      /\AAudio: PipeWire went away/,
      'Audio: PipeWire is back, but there are no playback ports to connect to yet (waiting for Card A:playback_FL, Card A:playback_FR); they are connected when they appear',
      /\AAudio is back after [\d.]+ s \(JACK client sound, 2 ports, 2 connections restored\)\z/,
    ])
  end

  it 'says truthfully that no card came back, `reconnect` finds nothing, and a card appearing later is picked up' do
    play_then_restart('SPEC_ROUTE_GRACE' => '0.3', 'SPEC_GIVE_UP' => '1.5')
    @child.wait_said(/still no sound card ports/)
    expect(@child.audio_lines.last).to eq(
      "Audio: still no sound card ports after 2 s (waiting for Card A:playback_FL, Card A:playback_FR); the output is connected when playback ports appear (`reconnect` tries now)"
    )
    @child.send_command('reconnect')
    @child.wait('reconnect answered') { |_| @child.said.include?('reconnect false') }
    @child.wait_said(/\AAudio: PipeWire is back, but there are no playback ports to connect to yet/)
    expect(@child.said).to include(
      'Audio: PipeWire is back, but there are no playback ports to connect to yet (waiting for Card A:playback_FL, Card A:playback_FR); they are connected when they appear'
    )
    expect(@child.state).to include('state' => 'waiting_ports', 'waiting' => true)

    PipeWireDummy.create_sink('card_b', description: 'Card B')
    s = @child.wait_flowing('audio back on Card B')
    expect(s['conns']).to eq([['Card B:playback_FL'], ['Card B:playback_FR']])
    expect(@child.audio_lines_after(/\AAudio is back after/).last).to match(/\AAudio is back after [\d.]+ s .*; connected to Card B:playback_FL, Card B:playback_FR\z/)
  end

  it 'follows a card unplugged and plugged back in while playing' do
    PipeWireDummy.create_sink('card_a', description: 'Card A')
    @child = CardChild.new('SPEC_ROUTE_GRACE' => '0.3')
    @child.wait('playing into Card A') { |st| st['conns'] == CARD_A.map { |p| [p] } }

    PipeWireDummy.remove_sink('card_a')
    @child.wait_said(/went away/)
    expect(@child.audio_lines).to eq([
      'Audio out: the ports it played into went away (Card A:playback_FL, Card A:playback_FR); it plays into nothing until playback ports appear (`reconnect` tries now)',
    ])
    @child.send_command('reconnect')
    @child.wait('reconnect answered') { |_| @child.said.include?('reconnect true') }
    @child.wait_said(/\AAudio out: there are no playback ports to connect to;/)
    expect(@child.said).to include('Audio out: there are no playback ports to connect to; the output is connected when they appear')

    PipeWireDummy.create_sink('card_a', description: 'Card A')
    s = @child.wait_flowing('audio back on Card A')
    expect(s['conns']).to eq(CARD_A.map { |p| [p] })
    expect(@child.audio_lines_after(/\AAudio out: connected to Card A:playback_FL, Card A:playback_FR again\z/).last).to eq('Audio out: connected to Card A:playback_FL, Card A:playback_FR again')
  end

  it 'waits for a named card, and `reconnect` falls back to the physical ports and later moves back' do
    play_then_restart('SPEC_ROUTE_GRACE' => '0.3', 'OUTPUT_DEVICE' => 'Card A')
    PipeWireDummy.create_sink('card_b', description: 'Card B')
    t = MB::U.clock_now
    s = @child.wait('the grace over') { |_| MB::U.clock_now - t > 1.0 }
    expect(s).to include('state' => 'waiting_ports', 'conns' => [[], []]) # (its rule is its name)

    @child.send_command('reconnect')
    s = @child.wait_flowing('audio back on Card B')
    expect(s['conns']).to eq([['Card B:playback_FL'], ['Card B:playback_FR']])
    expect(@child.audio_lines_after(/using the physical playback ports\z/).last).to match(
      /; connected to Card B:playback_FL, Card B:playback_FR; the named device "Card A" is still gone; using the physical playback ports\z/
    )

    PipeWireDummy.create_sink('card_a', description: 'Card A')
    expect(@child.state['conns']).to eq([['Card B:playback_FL'], ['Card B:playback_FR']]) # (nothing moves by itself)
    @child.send_command('reconnect')
    @child.wait('moved back') { |st| st['conns'] == CARD_A.map { |p| [p] } }
    @child.wait_said(/\AAudio out: switched back to the named device "Card A"/)
    expect(@child.said).to include('Audio out: switched back to the named device "Card A" (connected to Card A:playback_FL, Card A:playback_FR)')
  end

  # segv-hunt-2: a child that crashed once printed Ruby's crash report, but
  # the failure kept only its last five lines (the memory map), so the
  # [BUG] header and the backtrace were lost.
  it 'shows the whole stderr and the signal of a child that crashes, when asked or at the end' do
    crash = <<~'RUBY'
      STDERR.puts 'first line of the crash'
      STDERR.puts(*Array.new(40) { |i| "filler #{i}" })
      STDERR.flush
      STDIN.gets
      Process.kill(:SEGV, Process.pid) # (Ruby prints its crash report and dies of the signal)
      sleep 10
    RUBY
    child = CardChild.new({}, crash)
    expect { child.state }.to raise_error(RuntimeError) { |e|
      expect(e.message).to match(/\Athe child exited \(killed by SIGSEGV\); its whole stderr:\nfirst line of the crash\n/)
      expect(e.message).to include('filler 39', '[BUG] Segmentation fault')
    }
    expect { child.finish }.to raise_error(RuntimeError, /\Athe child crashed \(killed by SIGSEGV\); its whole stderr:\nfirst line of the crash\n.*\[BUG\]/m)

    @child = CardChild.new({}, crash.sub('STDIN.gets', 'STDIN.read')) # (crashes as #finish closes its stdin)
    expect { @child.finish }.to raise_error(RuntimeError, /\Athe child crashed \(killed by SIGSEGV\); its whole stderr:\nfirst line of the crash\n.*filler 39.*\[BUG\]/m)
    @child = nil

    # (and a song script run, the same)
    path = tmp_path('crash_song.rb')
    File.write(path, crash.sub('STDIN.gets', ''))
    run = SongScriptRun.new(path)
    expect { run.finish }.to raise_error(RuntimeError, /\Athe script crashed \(killed by SIGSEGV\); everything it printed:\nfirst line of the crash\n.*filler 39.*\[BUG\]/m)
  end

  # reconnect-scripts-1 (the maintainer's desktop, 2026-12-12: a song
  # script printed "Audio: PipeWire went away; reconnecting in the
  # background ..." and exited): its main thread waited in MB::Sound.wait,
  # which took the render thread stopping for the reconnect as the song's
  # end.  A real script process here, a 2 s tone played as a song script.
  class SongScriptRun
    attr_reader :pid

    def initialize(path)
      env = PipeWireDummy.child_env('JACK_CLIENT_NAME' => 'sound', 'AUDIO_BACKEND' => 'jack', 'OUTPUT_TYPE' => 'device',
                                    'AUDIO_ADAPTIVE' => '0', 'OUTPUT_DEVICE' => nil, 'PIPEWIRE_QUANTUM' => nil, 'PIPEWIRE_LATENCY' => nil)
      r, w = IO.pipe
      @pid = spawn(env, RbConfig.ruby, '-I', File.expand_path('../../../../lib', __dir__), path, out: w, err: w)
      w.close
      @lines = []
      @status = nil
      @crash_raised = false
      @lock = Mutex.new
      @reader = Thread.new { r.each_line { |l| @lock.synchronize { @lines << l.chomp } } }
    end

    def lines
      @lock.synchronize { @lines.dup }
    end

    def audio_lines
      lines.grep(/\AAudio/)
    end

    def wait_line(pattern, timeout = 20)
      deadline = MB::U.clock_now + timeout
      until lines.any? { |l| l.match?(pattern) }
        raise "timeout: a line matching #{pattern.inspect}\n#{lines.join("\n")}" if MB::U.clock_now > deadline || exited?
        sleep 0.02
      end
    end

    def exited?
      return true if @status
      _, @status = Process.wait2(@pid, Process::WNOHANG)
      !@status.nil?
    end

    # Waits for the script to exit (killing it after +timeout+ seconds);
    # returns its Process::Status.  Raises, with everything it printed, if
    # a signal it wasn't sent ended it (a crash; segv-hunt-2: the whole
    # output, so Ruby's [BUG] report and backtraces are kept).
    def finish(timeout = 20)
      deadline = MB::U.clock_now + timeout
      sleep 0.02 until exited? || MB::U.clock_now > deadline
      killed = false
      unless @status
        Process.kill(:KILL, @pid) rescue nil
        _, @status = Process.wait2(@pid)
        killed = true
      end
      @reader.join(5)
      if @status.signaled? && !killed && !@crash_raised
        @crash_raised = true # (once: the after hook finishes it again)
        raise "the script crashed (killed by SIG#{Signal.signame(@status.termsig)}); everything it printed:\n#{lines.join("\n")}"
      end
      @status
    end
  end

  # +first_wait+: Reconnector::FIRST_WAIT in the script (a long one keeps
  # its own attempts away, so `r` is the one that reconnects).
  def song_script(seconds, first_wait: nil)
    path = tmp_path('tone_song.rb')
    File.write(path, <<~RUBY)
      require 'mb-sound'
      #{"MB::Sound::Reconnector.send(:remove_const, :FIRST_WAIT); MB::Sound::Reconnector.const_set(:FIRST_WAIT, #{first_wait})" if first_wait}
      MB::Sound.song_script { MB::Sound.bg(:tone, 220.hz.sine.at(-20.db).until(#{seconds}), fade: 0) }
      $stderr.puts "frames \#{MB::Sound::Session.current.frame}" # (after the song: the frames rendered)
    RUBY
    path
  end

  it 'keeps a song script playing through a PipeWire restart: it plays on and ends at the song\'s end' do
    PipeWireDummy.create_sink('card_a', description: 'Card A')
    run = SongScriptRun.new(song_script(2))
    @scripts = [run]
    run.wait_line(/\APlaying/)
    PipeWireDummy.kill
    run.wait_line(/\AAudio: PipeWire went away/)
    expect(PipeWireDummy.restart).to eq(nil)
    run.wait_line(/\AAudio: PipeWire is back after/)
    expect(run.exited?).to eq(false) # (before: it had exited)
    PipeWireDummy.create_sink('card_a', description: 'Card A')
    run.wait_line(/\AAudio is back after/)
    status = run.finish
    expect(status.success?).to eq(true)
    expect(run.audio_lines).to match([
      'Audio: PipeWire went away; reconnecting in the background until it is back (Ctrl-C stops)',
      /\AAudio: PipeWire is back after [\d.]+ s; waiting for the sound card's ports \(Card A:playback_FL, Card A:playback_FR\)\z/,
      /\AAudio is back after [\d.]+ s \(JACK client sound, 2 ports, 2 connections restored\)\z/,
    ])
    frames = run.lines.grep(/\Aframes /).last&.split&.last.to_i
    expect(frames).to be >= 2 * 48_000 # (the whole song played, on from where it stopped)
  end

  it 'lets Ctrl-C end a song script that waits for audio to come back' do
    PipeWireDummy.create_sink('card_a', description: 'Card A')
    run = SongScriptRun.new(song_script(30))
    @scripts = [run]
    run.wait_line(/\APlaying/)
    PipeWireDummy.kill
    run.wait_line(/\AAudio: PipeWire went away/)
    expect(PipeWireDummy.restart).to eq(nil)
    run.wait_line(/\AAudio: PipeWire is back after/) # (still waiting: for the card's ports)
    Process.kill('INT', run.pid)
    status = run.finish(10)
    expect(status.signaled?).to eq(false) # (exited by itself, not killed)
    expect(status.success?).to eq(true)
    expect(run.lines.grep(/Error|\.rb:\d+:in /)).to eq([])
    expect(run.audio_lines).to match([
      'Audio: PipeWire went away; reconnecting in the background until it is back (Ctrl-C stops)',
      /\AAudio: PipeWire is back after [\d.]+ s; waiting for the sound card's ports \(Card A:playback_FL, Card A:playback_FR\)\z/,
    ]), run.lines.join("\n")
  end

  # (the status row only: messages wrap and scroll in the small pane, and a
  # merged quick run once lost the head of "Audio is back ..." there; `r`
  # first, the card's ports after, made explicit by the script's own
  # attempts held off)
  it "shows a song script's screen waiting for audio, `r` tries at once, and the song plays on to its end" do
    require 'pty'
    PipeWireDummy.create_sink('card_a', description: 'Card A')
    vt = MB::Term::VT.new(40, 140, scrollback: 0)
    lock = Mutex.new
    env = PipeWireDummy.child_env('JACK_CLIENT_NAME' => 'sound', 'AUDIO_BACKEND' => 'jack', 'OUTPUT_TYPE' => 'device', 'AUDIO_ADAPTIVE' => '0',
                                  'OUTPUT_DEVICE' => nil, 'PIPEWIRE_QUANTUM' => nil, 'PIPEWIRE_LATENCY' => nil, 'COLUMNS' => '140', 'LINES' => '40')
    r, w, pid = PTY.spawn(env, RbConfig.ruby, '-I', File.expand_path('../../../../lib', __dir__), song_script(3, first_wait: 5), '--ui')
    w.winsize = [40, 140]
    reader = Thread.new do
      loop do
        d = r.readpartial(65_536)
        lock.synchronize {
          vt.feed(d)
          x = vt.take_replies
          w.write(x) unless x.empty?
        }
      end
    rescue IOError, SystemCallError
      nil
    end
    text = -> { lock.synchronize { vt.text } }
    see = ->(what) { wait_until(timeout: 30) { text.call.include?(what) } }

    expect(see.(' PLAY ')).to be_truthy, text.call
    PipeWireDummy.kill
    expect(see.('waiting for audio to come back: r tries now, q quits')).to be_truthy, text.call
    expect(PipeWireDummy.restart).to eq(nil)
    w.write('r') # (its own attempts wait 5 s: `r` reconnects, and finds no card yet)
    expect(see.("waiting for the sound card's ports: r tries now, q quits")).to be_truthy, text.call
    PipeWireDummy.create_sink('card_a', description: 'Card A')
    expect(see.('ended: q quits')).to be_truthy, text.call # (the watch connected it, and it played on to its end)
    expect(text.call).not_to include('waiting for audio to come back:', "waiting for the sound card's ports:") # (the status row's notes)
    w.write('q')
    status = wait_for_exit(pid, 'the song script')
    pid = nil
    expect(status).to be_success
  ensure
    reader&.join(1)
    if pid
      Process.kill(:KILL, pid) rescue nil
      Process.wait(pid) rescue nil
    end
  end
end
