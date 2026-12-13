require_relative '../../../support/device_capture'

# The shared JACK client (ext/mb/sound/fast_audio/mb_jack.c): every output,
# input, and MIDI port of a process on one JACK client, added at any time.
RSpec.describe('MB::Sound::FastAudio JACK client', :aggregate_failures) do
  include DeviceCapture

  before(:context) { @jack_error = JackDummy.start }
  after(:context) { JackDummy.stop }
  before(:each) { skip @jack_error if @jack_error }

  let(:fa) { MB::Sound::FastAudio }
  let(:client) { "mbspec_client#{rand(1 << 20)}" }

  before(:each) { @opened = [] }
  after(:each) do
    @opened.each(&:close)
    fa.jack_close
  end

  # A JACK Playback with one port per name.  The dummy server runs at 48 kHz
  # with 256-frame periods (JackDummy.period; MB_SPEC_JACK_PERIOD changes it).
  def jack_playback(names, sample_rate: 48000, queue: 2048, capture: 0, in_channels: names.length)
    fa::Playback.new(
      nil, -1, client, in_channels, names.length, sample_rate, 0, 0, queue, capture, 2, false, 0, names
    ).tap { |p| @opened << p; remember_capture(p, capture) }
  end

  it 'reports a JACK server' do
    expect(fa.jack_server?).to eq(true)
  end

  # live-low-1: the buffer size callback counts, jack_set_buffer_size asks
  # (on jackd it changes every client's period), and a playback follows
  it 'counts period changes, sets the buffer size, and lets a playback follow the period' do
    p = fa::Playback.new(nil, -1, client, 2, 2, 48000, 0, 0, 512, 0, 2, false, 4096, ['out_1', 'out_2']).tap { |pb| @opened << pb }
    start = JackDummy.period
    expect(p.period).to eq(start)
    expect(p.underruns).to eq(p.stats[:underruns])
    changes = fa.jack_period_changes
    expect(fa.jack_info[:period_changes]).to eq(changes)

    big = start == 1024 ? 2048 : 1024
    expect(fa.jack_set_buffer_size(big)).to eq(0)
    wait_until! { fa.jack_period_changes > changes && fa.jack_info[:buffer_size] == big }
    p.period = big
    expect(p.period).to eq(big)
    expect(p.queue_limit).to eq(2 * big) # (two periods)
    p.queue_limit = 100
    expect(p.queue_limit).to eq(2 * big) # (the floor follows)

    fa.jack_set_buffer_size(256)
    wait_until! { fa.jack_info[:buffer_size] == 256 }
    p.period = 256
    expect(p.queue_limit).to eq(2 * big) # (the queue only rises)
    p.queue_limit = 100
    expect(p.queue_limit).to eq(512)
    expect { p.period = 8192 }.to raise_error(ArgumentError, /does not fit/)
  ensure
    fa.jack_set_buffer_size(start) if start && fa.jack_info
  end

  it 'refuses a period for a miniaudio playback' do
    p = fa::Playback.new([:null], -1, 'x', 2, 2, 48000, 0, 0, 4096, 0, 2, false, 0).tap { |pb| @opened << pb }
    expect { p.period = 256 }.to raise_error(ArgumentError, /Only a JACK playback/)
    expect(p.underruns).to eq(0)
  end

  it 'opens one client and reports the server settings' do
    expect(fa.jack_info).to be_nil
    fa.jack_open(client)
    info = fa.jack_info
    expect(info[:client_name]).to eq(client)
    expect(info[:sample_rate]).to eq(48000)
    expect(info[:buffer_size]).to eq(JackDummy.period)

    wait_until! { fa.jack_info[:cycles] > 2 }
    expect(fa.jack_info[:cycles]).to be > 2
  end

  it 'plays written audio through output ports on the shared client' do
    p = jack_playback(['out_1', 'out_2'], capture: 4096)
    expect(p.jack_ports).to eq(["#{client}:out_1", "#{client}:out_2"])
    expect(p.backend).to eq(:jack)
    expect(p.device_name).to eq(client)
    expect(p.sample_rate).to eq(48000)
    expect(p.device_rate).to eq(48000)
    expect(p.period).to eq(JackDummy.period)
    expect(p.resampling?).to eq(false)

    left = Numo::SFloat.linspace(0, 1, 2048)
    right = -left
    p.write([left, right])
    wait_until! { p.stats[:frames_played] >= 4096 }
    wait_for_capture(p) # (frames are counted played before they are captured)

    played = Numo::SFloat.from_binary(p.captured).reshape(nil, 2)
    start = (0...played.shape[0]).find { |i| played[i, 0] != 0 } || 0
    expect(played[start...(start + 2047), 0]).to eq(left[1..])
    expect(played[start...(start + 2047), 1]).to eq(right[1..])
  end

  it 'conceals an underrun on JACK and plays the late audio after it' do
    settings = MB::Sound::Concealment.settings(:repeat)
    p = fa::Playback.new(nil, -1, client, 1, 1, 48000, 0, 0, 2048, 24000, 2, false, 0, ['out_1'], settings).tap { |x| @opened << x }
    t = Numo::DFloat.new(9600).seq(1)
    a = Numo::SFloat.cast(Numo::NMath.sin(t * 0.031) * 0.5 + Numo::NMath.sin(t * 0.117) * 0.2)
    b = Numo::SFloat.cast(Numo::NMath.sin(t * 0.05) * 0.4)[0...4800]
    p.write([a[0...4800]])
    wait_until! { p.stats[:concealed] >= 2400 }
    p.write([b])
    wait_until! { p.stats[:queued] == 0 && p.stats[:concealed_gaps] >= 2 }
    p.end_stream
    wait_until! { p.captured.bytesize >= 24000 * 4 }

    x = Numo::SFloat.from_binary(p.captured)
    start = (0...x.length).find { |i| x[i] != 0 }
    x = x[start..]
    expect(x[0...4800]).to eq(a[0...4800])
    expect(x[4800...7200].abs.max).to be > 0.3
    found = (4800...(x.length - 4800)).find { |i| x[i + 300] == b[300] && x[(i + 300)...(i + 4800)] == b[300..] }
    expect(found).not_to be_nil
    expect(p.stats[:underruns]).to eq(2)
  end

  it 'reports where each cycle starts, mapping queued frames to JACK frame times' do
    p = jack_playback(['out_1'], capture: 8192)
    wait_until! { p.jack_clock }
    first = p.jack_clock
    expect(first.keys).to eq([:frame_time, :read_pos, :frames_played, :write_pos])
    expect(first[:read_pos]).to eq(0)
    expect(first[:write_pos]).to eq(0)

    # The device clock and JACK's frame counter advance together
    wait_until! { p.jack_clock[:frame_time] != first[:frame_time] }
    later = p.jack_clock
    expect((later[:frame_time] - first[:frame_time]) % JackDummy.period).to eq(0)
    expect(later[:frames_played] - first[:frames_played]).to eq((later[:frame_time] - first[:frame_time]) & 0xffff_ffff)

    # Ring frame x plays at frame_time + x - read_pos, which is captured
    # index x - read_pos + frames_played
    ramp = Numo::SFloat.linspace(0, 1, 4096)
    p.write([ramp])
    clock = nil
    wait_until! { (c = p.jack_clock) && c[:read_pos] > 0 && (clock = c) }
    expect(clock[:write_pos]).to eq(4096)
    expect(clock[:read_pos]).to be < 4096

    wait_until! { p.stats[:frames_played] >= clock[:frames_played] + 4096 }
    wait_for_capture(p)
    played = Numo::SFloat.from_binary(p.captured)
    start = (0...played.length).find { |i| played[i] != 0 }
    expect(start).to eq(1 - clock[:read_pos] + clock[:frames_played])
  end

  it 'has no JACK clock for miniaudio devices' do
    p = fa::Playback.new([:null], -1, client, 1, 2, 48000, 0, 0, 2048, 0, 2, false, 0)
    @opened << p
    expect(p.jack_clock).to be_nil
  end

  it 'puts later outputs on the same client, and removes ports on close' do
    a = jack_playback(['out_1', 'out_2'])
    b = jack_playback(['out_3'])
    expect(fa.jack_ports("^#{client}:", false, fa::JACK_PORT_IS_OUTPUT)).to eq(["#{client}:out_1", "#{client}:out_2", "#{client}:out_3"])

    a.close
    expect(a.closed?).to eq(true)
    # a's ports stay as disconnected spares while b uses the client (see
    # mb_jack.c)
    expect(fa.jack_ports("^#{client}:", nil, 0).reject { |n| n.include?(':spare_audio_out_') }).to eq(["#{client}:out_3"])
    expect { a.write([Numo::SFloat.zeros(10)] * 2) }.to raise_error(IOError)

    b.write([Numo::SFloat.ones(256)])
    expect(b.stats[:frames_written]).to eq(256)
  end

  it 'resamples when the writer runs at another rate' do
    p = jack_playback(['out_1'], sample_rate: 44100)
    expect(p.sample_rate).to eq(44100)
    expect(p.device_rate).to eq(48000)
    expect(p.resampling?).to eq(true)
    p.write([Numo::SFloat.zeros(4410)])
    expect(p.stats[:frames_written]).to be_within(64).of(4800)
  end

  it 'connects and disconnects ports by name' do
    jack_playback(['out_1'])
    other = jack_playback(['out_2'])
    sinks = fa.jack_ports(nil, false, fa::JACK_PORT_IS_INPUT | fa::JACK_PORT_IS_PHYSICAL)
    skip 'the dummy server has no playback ports' if sinks.empty?

    expect(fa.jack_connect("#{client}:out_1", sinks[0])).to eq(true)
    expect(fa.jack_connections("#{client}:out_1")).to eq([sinks[0]])
    expect(fa.jack_disconnect("#{client}:out_1", sinks[0])).to eq(true)
    expect(fa.jack_connections("#{client}:out_1")).to eq([])
    other.close
  end

  # (reconnect-3: the watch for sound card ports sleeps until the server
  # announces a change)
  it 'counts graph changes and wakes a thread waiting for one' do
    jack_playback(['out_1'])
    sinks = fa.jack_ports(nil, false, fa::JACK_PORT_IS_INPUT | fa::JACK_PORT_IS_PHYSICAL)
    skip 'the dummy server has no playback ports' if sinks.empty?

    settled = -> { wait_until!('the announcements done') { (n = fa.jack_graph_changes) == fa.jack_wait_graph(n, 0.2) && n } }
    seen = settled.call
    expect(fa.jack_wait_graph(seen, 0.05)).to eq(seen) # (nothing changed: the timeout)

    waiter = Thread.new { fa.jack_wait_graph(seen, 10) }
    wait_until!('the waiter waiting') { waiter.status == 'sleep' }
    t = MB::U.clock_now
    expect(fa.jack_connect("#{client}:out_1", sinks[0])).to eq(true) # (our port's connection)
    expect(waiter.value).to be > seen
    expect(MB::U.clock_now - t).to be < 5

    # (a port registered by anyone: another playback's)
    seen = settled.call
    waiter = Thread.new { fa.jack_wait_graph(seen, 10) }
    wait_until!('the waiter waiting') { waiter.status == 'sleep' }
    jack_playback(['out_2'])
    expect(waiter.value).to be > seen

    # (and a wake, as Reconnector.close does)
    seen = settled.call
    waiter = Thread.new { fa.jack_wait_graph(seen, 10) }
    wait_until!('the waiter waiting') { waiter.status == 'sleep' }
    t = MB::U.clock_now
    fa.jack_wake_graph
    expect(waiter.value).to eq(seen)
    expect(MB::U.clock_now - t).to be < 5
  end

  def jack_capture(names, sample_rate: 48000, queue: 48000)
    fa::Capture.new(nil, -1, client, names.length, sample_rate, 0, 0, queue, 2, false, names).tap { |c| @opened << c }
  end

  it 'records input ports on the same client, sample for sample (loopback)' do
    out = jack_playback(['out_1', 'out_2'], queue: 4096)
    inp = jack_capture(['in_1', 'in_2'])
    expect(inp.jack_ports).to eq(["#{client}:in_1", "#{client}:in_2"])
    expect(inp.backend).to eq(:jack)
    expect(inp.period).to eq(JackDummy.period)
    expect(fa.jack_ports("^#{client}:", false, 0).sort).to eq(["#{client}:in_1", "#{client}:in_2", "#{client}:out_1", "#{client}:out_2"])

    expect(fa.jack_connect("#{client}:out_1", "#{client}:in_1")).to eq(true)
    expect(fa.jack_connect("#{client}:out_2", "#{client}:in_2")).to eq(true)

    ramp = Numo::SFloat.new(4096).seq(1) / 4096
    out.write([ramp, -ramp])

    # Silence until the written audio arrives, then the ramp exactly
    got = [[], []]
    deadline = MB::U.clock_now + 3
    while got[0].length < 12000 && MB::U.clock_now < deadline
      l, r = inp.read(512)
      got[0].concat(l.to_a)
      got[1].concat(r.to_a)
    end

    start = got[0].index { |v| v != 0 }
    expect(start).not_to be_nil
    expect(got[0][start, 4096]).to eq(ramp.to_a)
    expect(got[1][start, 4096]).to eq((-ramp).to_a)
  end

  it 'records a test pattern from JACK input ports' do
    inp = fa::Capture.new(nil, -1, client, 1, 48000, 0, 0, 48000, 2, true, ['in_1']).tap { |c| @opened << c }
    data = inp.read(1000)[0]
    expect(data.length).to eq(1000)
    expect(data[1] - data[0]).to be_within(1e-6).of(1.0 / 2048)
  end

  describe 'MIDI ports' do
    def midi_in(name = 'midi_in')
      fa::JackMIDIInput.new(client, name, 4096).tap { |m| @opened << m }
    end

    def midi_out(name = 'midi_out')
      fa::JackMIDIOutput.new(client, name, 4096).tap { |m| @opened << m }
    end

    def read_until(input, count)
      events = []
      deadline = MB::U.clock_now + 2
      events.concat(input.read(false)) while events.length < count && MB::U.clock_now < deadline && sleep(0.005)
      events
    end

    it 'sends MIDI out and back in on the same client, with JACK frame times' do
      out = midi_out
      inp = midi_in
      expect(out.port_name).to eq("#{client}:midi_out")
      expect(inp.port_name).to eq("#{client}:midi_in")
      expect(fa.jack_ports("^#{client}:", true, 0).sort).to eq(["#{client}:midi_in", "#{client}:midi_out"])
      expect(fa.jack_connect("#{client}:midi_out", "#{client}:midi_in")).to eq(true)

      out.write([0x90, 60, 100].pack('C*'))
      out.write([0x80, 60, 0].pack('C*'))
      sysex = ([0xf0] + Array.new(300) { |i| i % 128 } + [0xf7]).pack('C*')
      out.write(sysex)

      events = read_until(inp, 3)
      expect(events.map { |_, b| b }).to eq([[0x90, 60, 100].pack('C*'), [0x80, 60, 0].pack('C*'), sysex])
      expect(events.map { |_, b| b.encoding }.uniq).to eq([Encoding::BINARY])
      times = events.map(&:first)
      expect(times).to all(be_a(Integer))
      expect(times).to eq(times.sort)
      expect(inp.stats[:messages]).to eq(3)
      expect(out.stats).to include(messages: 3, dropped: 0, queued: 0)
    end

    it 'receives from another JACK client (e.g. jack-keyboard)' do
      inp = midi_in
      keyboard = MB::Sound::FastMIDI::Output.new(:jack, 'mbspec_keys', nil, 'out')
      expect(fa.jack_connect('mbspec_keys:out', "#{client}:midi_in")).to eq(true)

      keyboard.send_bytes([0xb0, 1, 64].pack('C*'))
      expect(read_until(inp, 1).map(&:last)).to eq([[0xb0, 1, 64].pack('C*')])
    ensure
      keyboard&.close
    end

    it 'reads into a reused list: nothing allocated when idle or per message once it has grown' do
      out = midi_out
      inp = midi_in
      fa.jack_connect("#{client}:midi_out", "#{client}:midi_in")
      expect(inp.read(false)).to be_frozen.and(eq([])) # (idle: one shared empty result)
      expect(inp.read(false)).to equal(inp.read(false))
      list = []
      expect(inp.read_into(list)).to eq(0)

      sysex = ([0xf0] + Array.new(300) { |i| i % 128 } + [0xf7]).pack('C*')
      [[0x90, 60, 100].pack('C*'), sysex, [0xb0, 1, 2].pack('C*')].each { |m| out.write(m) }
      n = 0
      deadline = MB::U.clock_now + 2
      n = inp.read_into(list) while n == 0 && MB::U.clock_now < deadline && sleep(0.005)
      # (all three: queued before the cycle that carried them over)
      expect(n).to eq(3)
      expect(list.first(3).map(&:last)).to eq([[0x90, 60, 100].pack('C*'), sysex, [0xb0, 1, 2].pack('C*')])
      expect(list.map { |_, b| b.encoding }.uniq).to eq([Encoding::BINARY])
      expect(list.map(&:first)).to all(be_a(Integer))
      pairs = list.map(&:object_id)
      strings = list.map { |_, b| b.object_id }
      kept = list[1][1].dup

      # (the same pairs and Strings again: a shorter message into the long one's String)
      [[0x80, 60, 0].pack('C*'), [0xc0, 7].pack('C*')].each { |m| out.write(m) }
      deadline = MB::U.clock_now + 2
      n = 0
      n = inp.read_into(list) while n == 0 && MB::U.clock_now < deadline && sleep(0.005)
      expect(n).to eq(2)
      expect(list.first(2).map(&:last)).to eq([[0x80, 60, 0].pack('C*'), [0xc0, 7].pack('C*')])
      expect(list.map(&:object_id)).to eq(pairs)
      expect(list.map { |_, b| b.object_id }).to eq(strings)
      expect(kept).to eq(sysex) # (a copy the caller made stays as it was)
      a = GC.stat(:total_allocated_objects)
      10.times { inp.read_into(list) }
      expect(GC.stat(:total_allocated_objects) - a).to be <= 1 # (idle reads; the spec's own Integer at most)

      list[0][1].freeze # (a frozen String or pair is replaced, never written)
      out.write([0x90, 1, 1].pack('C*'))
      deadline = MB::U.clock_now + 2
      n = 0
      n = inp.read_into(list) while n == 0 && MB::U.clock_now < deadline && sleep(0.005)
      expect(list[0][1]).to eq([0x90, 1, 1].pack('C*'))
      expect(list[0].object_id).not_to eq(pairs[0])
      expect { inp.read_into([].freeze) }.to raise_error(FrozenError)
      expect { inp.read_into(nil) }.to raise_error(TypeError)
    end

    it 'wakes a waiting reader through its pipe (a helper thread turns the cycle into a byte)' do
      out = midi_out
      inp = midi_in
      fa.jack_connect("#{client}:midi_out", "#{client}:midi_in")
      io = IO.for_fd(inp.wake_fd, autoclose: false)
      expect(inp.wake_fd).to eq(io.fileno) # (the same pipe each time)
      expect(io.wait_readable(0.05)).to be_nil
      out.write([0x90, 1, 2].pack('C*'))
      expect(io.wait_readable(2)).not_to be_nil
      expect(inp.read(false).map(&:last)).to eq([[0x90, 1, 2].pack('C*')])
      expect(io.wait_readable(0.1)).to be_nil # (emptied by the read; nothing new)
      out.write([0x80, 1, 0].pack('C*'))
      expect(io.wait_readable(2)).not_to be_nil
      list = []
      expect(inp.read_into(list)).to eq(1)
      inp.close # (stops the helper and closes the pipe)
      expect(inp).to be_closed
    end

    it 'waits for a message with read(true)' do
      out = midi_out
      inp = midi_in
      fa.jack_connect("#{client}:midi_out", "#{client}:midi_in")
      Thread.new { sleep 0.05; out.write([0xc0, 5].pack('C*')) }
      expect(inp.read(true).map(&:last)).to eq([[0xc0, 5].pack('C*')])
    end

    it 'puts MIDI and audio ports on one client, removing them on close' do
      jack_playback(['out_1', 'out_2'])
      inp = midi_in
      expect(fa.jack_ports("^#{client}:", nil, 0).sort).to eq(["#{client}:midi_in", "#{client}:out_1", "#{client}:out_2"])
      inp.close
      expect(inp.closed?).to eq(true)
      expect(inp.port_name).to be_nil
      expect(fa.jack_ports("^#{client}:", true, 0)).to all(match(/:spare_midi_in_\d+\z/))
      expect(fa.jack_ports("^#{client}:", true, 0).flat_map { |n| fa.jack_connections(n) }).to eq([])
      expect { inp.read(false) }.to raise_error(IOError)
    end

    it 'raises when the output queue is full, and for the wrong direction' do
      out = fa::JackMIDIOutput.new(client, 'midi_out', 1024).tap { |m| @opened << m }
      inp = midi_in
      expect { out.read(false) }.to raise_error(NoMethodError)
      expect { 400.times { out.write([0x90, 1, 1].pack('C*')) } }.to raise_error(MB::Sound::FastAudio::Error, /full/)
      expect { inp.write('x') }.to raise_error(NoMethodError)
    end
  end

  it 'stops writers when the client closes' do
    p = jack_playback(['out_1'], queue: 512)
    fa.jack_close
    expect { 10.times { p.write([Numo::SFloat.zeros(512)]) } }.to raise_error(MB::Sound::FastAudio::Error, /stopped/)
  end
end
