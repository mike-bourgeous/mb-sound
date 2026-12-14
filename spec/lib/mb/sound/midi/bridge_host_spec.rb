require 'stringio'

# The bridge's host with an RtMidi-style device (deltas, as RtMidi's ALSA
# input gives them on the maintainer's machine; the other bridge specs use
# JACK ports), in the orders and conditions a real night's run differed
# from the specs in (surface-4): a device already sending, the hub's hello
# seconds late (podman exec starting the container's Ruby), a link that
# delivers bytes in odd pieces, the hub going away under a running host.
module BridgeHostSpec
  # A device behind RtMidi: #read_raw gives [[delta, bytes], ...] (seconds
  # since the previous message); written requests are answered as a
  # B-Control unit answers them (the global setup, BCL line replies).
  class Device
    attr_reader :written

    # False while it is "unplugged" (the host's watch asks).
    attr_accessor :present

    # True while its port refuses writes (an API's error), listed or not.
    attr_accessor :refusing

    def initialize
      @queue = Queue.new
      @written = []
      @last = nil
      @present = true
    end

    # Messages the device sends now.
    def send_bytes(*msgs) = msgs.each { |m| @queue << m.pack('C*') }

    def read_raw
      out = []
      until @queue.empty?
        now = MB::U.clock_now
        out << [@last ? now - @last : 0.0, @queue.pop]
        @last = now
      end
      out
    end

    def frame_times? = false
    def frame_rate = nil
    def api = :alsa
    def connected_to = 'synthetic:surface 20:0'
    def close = nil

    # (the output side; an unplugged device answers nothing)
    def write(bytes)
      raise IOError, 'the port refused the write (synthetic)' if @refusing

      b = bytes.is_a?(String) ? bytes.bytes : bytes.to_a
      @written << b
      return unless @present
      if b[0] == 0xF0 && b[6] == 0x41
        ['$rev F1', '$global', '  .deadtime 450', '  .txinterval 2', '$end'].each_with_index do |t, i|
          send_bytes(MB::Sound::BControl.line_bytes(t, index: i, device: 0, model: 0x14))
        end
      elsif (l = MB::Sound::BControl.line(b))
        send_bytes([0xF0, 0, 0x20, 0x32, 0, 0x14, 0x21, l.index >> 7, l.index & 127, 0, 0xF7])
      end
    end
  end

  # An IO that hands the hub what is written to it one byte at a time.
  class Trickle
    def self.pair
      r, w = IO.pipe
      fr, fw = IO.pipe
      t = Thread.new do
        while (c = r.read(1))
          fw.write(c)
          fw.flush
        end
      rescue IOError
        nil
      ensure
        fw.close unless fw.closed?
      end
      [fr, w, t, r]
    end
  end
end

RSpec.describe(MB::Sound::MIDI::Bridge::Host, 'with an RtMidi-style device') do
  let(:b) { MB::Sound::MIDI::Bridge }

  before do
    @clients = []
    @pairs = []
  end

  after do
    @clients.each(&:close)
    @pairs.each { |pr| stop_pair(pr) }
  end

  # Stops a host and hub as the script does: the host says bye, the hub
  # hears it and ends; then the pipes close.
  def stop_pair(pr)
    pr[:host].stop('the spec ended')
    pr[:host_thread].join(2)
    pr[:host].close
    pr[:hub].stop('the spec ended') unless pr[:hub_thread].join(2)
    pr[:hub_thread].join(2)
    pr[:pipes].each { |io| io.close unless io.closed? }
    pr[:trickle]&.join(2)
  end

  # A host on +device+ and a hub on pipes; the hub starts +late+ seconds
  # after the host (podman exec), its link through +trickle+ (one byte at a
  # time) when asked, the writers block buffered when +buffered+.
  def bridge(device, late: 0, trickle: false, buffered: false, watch: nil)
    hub_in_r, hub_in_w = IO.pipe
    host_in_r, host_in_w = IO.pipe
    pipes = [hub_in_r, hub_in_w, host_in_r, host_in_w]
    trickle_thread = nil
    if trickle
      hub_in_r, hub_in_w, trickle_thread, raw = BridgeHostSpec::Trickle.pair
      pipes = [hub_in_w, raw, hub_in_r, host_in_r, host_in_w, *pipes]
    end
    hub_in_w.sync = host_in_w.sync = false if buffered # (a pipe as stdout: Ruby buffers it)
    host_err = StringIO.new
    host = described_class.new('x', link_in: host_in_r, link_out: hub_in_w, err: host_err, status: false, device: [device, device], watch: watch)
    pr = { host: host, host_thread: Thread.new { host.run }, pipes: pipes, trickle: trickle_thread, host_err: host_err, hub_err: StringIO.new }
    @pairs << pr
    sleep late
    pr[:hub] = b::Hub.new(link_in: hub_in_r, link_out: host_in_w, err: pr[:hub_err])
    pr[:hub_thread] = Thread.new { pr[:hub].run }
    wait_until!('the hub', timeout: 5, poll: 0.005) { b.any? && host.connected? }
    pr
  end

  def client
    i = MB::Sound::MIDI::Input.new(connect: 'surface', api: :bridge)
    o = MB::Sound::MIDI::Output.new(connect: 'surface', api: :bridge, same_key: :raw)
    @clients.push(i, o)
    [i, o]
  end

  def read_lines(input, n, timeout = 3)
    got = []
    deadline = MB::U.clock_now + timeout
    while got.length < n && MB::U.clock_now < deadline
      input.read_raw.each { |_, m| l = MB::Sound::BControl.line(m.bytes) and got << l.text }
      sleep 0.002
    end
    got
  end

  it 'answers a read-only request through RtMidi deltas, the hub starting seconds late and the device already sending' do
    dev = BridgeHostSpec::Device.new
    dev.send_bytes([0xBF, 99, 1], [0xBF, 98, 1], [0xBF, 6, 64], [0xBF, 38, 0]) # (before anything listens)
    host = bridge(dev, late: 1.5)[:host]
    expect(host.counts[:in]).to eq(4) # (read and sent, even before the hub was up)
    i, o = client
    o.write(MB::Sound::BControl.request(:global))
    expect(read_lines(i, 5)).to eq(['$rev F1', '$global', '  .deadtime 450', '  .txinterval 2', '$end'])
    expect(dev.written.last).to eq(MB::Sound::BControl.request(:global))
  end

  it 'passes what an idle device starts sending later, through a link that delivers one byte at a time, its writer block buffered' do
    dev = BridgeHostSpec::Device.new
    host = bridge(dev, trickle: true, buffered: true)[:host]
    i, o = client
    expect(i.read_raw).to eq([])
    dev.send_bytes([0x9F, 57, 127], [0x9F, 57, 0])
    got = []
    wait_until!('the presses', timeout: 3, poll: 0.002) { got.concat(i.read_raw.map { |_, m| m.bytes }).length >= 2 }
    expect(got).to eq([[0x9F, 57, 127], [0x9F, 57, 0]])
    o.write(MB::Sound::BControl.request(:global))
    expect(read_lines(i, 5).length).to eq(5)
    expect(host.counts[:in]).to eq(7)
  end

  it "counts by kind of message both ways, and ends with the counts as a plain table" do
    dev = BridgeHostSpec::Device.new
    pr = bridge(dev)
    i, o = client
    dev.send_bytes([0x90, 60, 100], [0x80, 60, 0], [0xBF, 99, 1])
    wait_until!('the messages', timeout: 3, poll: 0.005) { pr[:host].counts[:in] >= 3 }
    o.write(MB::Sound::BControl.request(:global))
    read_lines(i, 5)
    o.write([0xB0, 7, 100])
    wait_until!('the send', timeout: 3, poll: 0.005) { dev.written.length >= 2 }
    d = pr[:host].instance_variable_get(:@display)
    expect([d[:note, :from], d[:parameter, :from], d[:sysex_read, :to], d[:sysex_from, :from], d[:controller, :to]]).to eq([2, 1, 1, 5, 1])
    pr[:host].stop('the spec ended')
    pr[:host_thread].join(2)
    sum = pr[:host].summary
    expect(sum[2..].map { |l| l.split(/\s{2,}/).reject(&:empty?) }).to include(%w[notes 0 2 0], ['SysEx: read requests', '1', '0', '0'])
  end

  it 'ends the host, saying why, when its hub goes away, and a new pair works' do
    dev = BridgeHostSpec::Device.new
    pr = bridge(dev)
    pr[:hub].stop('the hub was stopped')
    pr[:hub_thread].join(2)
    pr[:host_thread].join(2)
    expect(pr[:host_thread]).not_to be_alive
    expect(pr[:host].ended).to eq('the hub ended: the hub was stopped')
    expect(b.any?).to eq(false)

    host2 = bridge(BridgeHostSpec::Device.new)[:host]
    i, o = client
    o.write(MB::Sound::BControl.request(:global))
    expect(read_lines(i, 5).length).to eq(5)
    expect(host2.counts[:refused]).to eq(0)
  end

  it 'ends the host when its hub dies without a bye (a container restarted under it)' do
    pr = bridge(BridgeHostSpec::Device.new)
    # (its end of the host's input closes with it: no bye gets through)
    pr[:hub_thread].report_on_exception = false
    pr[:pipes][3].close
    pr[:hub_thread].kill
    pr[:hub_thread].join(2)
    pr[:host_thread].join(2)
    expect(pr[:host_thread]).not_to be_alive
    expect(pr[:host].ended).to eq('the link closed (the hub or its command ended)')
  end
end

RSpec.describe(MB::Sound::MIDI::Ports, 'a device whose ports share one name (ALSA)') do
  it 'finds each direction its own port and index, so the host reads the input' do
    names = { input: ['Midi Through:Midi Through Port-0 14:0', 'Surface:Surface MIDI 1 20:0'],
              output: ['Midi Through:Midi Through Port-0 14:0', 'Other:Other 24:0', 'Surface:Surface MIDI 1 20:0'] }
    allow(MB::Sound::MIDI::Input).to receive(:port_names) { |_api, kind| names.fetch(kind) }
    i = described_class.find('Surface', :in, api: :alsa)
    o = described_class.find('Surface', :out, api: :alsa)
    expect([i.direction, i.index]).to eq([:in, 1])
    expect([o.direction, o.index]).to eq([:out, 2])
    expect(i.name).to eq(o.name)
  end
end

RSpec.describe(MB::Sound::MIDI::Bridge::Host, 'when its device goes away') do
  let(:b) { MB::Sound::MIDI::Bridge }
  let(:gone) { MB::Sound::MIDI::Bridge::DEVICE_GONE }

  before do
    stub_const('MB::Sound::MIDI::PortWatch::EVERY', 0.02)
    @clients = []
    @pairs = []
  end

  after do
    @clients.each(&:close)
    @pairs.each do |pr|
      pr[:host].stop('the spec ended')
      pr[:host_thread].join(2)
      pr[:host].close
      pr[:hub].stop('the spec ended') unless pr[:hub_thread].join(2)
      pr[:hub_thread].join(2)
      pr[:pipes].each { |io| io.close unless io.closed? }
    end
  end

  def bridge(device)
    hub_in_r, hub_in_w = IO.pipe
    host_in_r, host_in_w = IO.pipe
    host_err = StringIO.new
    hub_err = StringIO.new
    host = described_class.new('x', link_in: host_in_r, link_out: hub_in_w, err: host_err, status: false, device: [device, device],
                                    watch: -> { device.present }, allow: 'upload')
    hub = b::Hub.new(link_in: hub_in_r, link_out: host_in_w, err: hub_err)
    pr = { host: host, hub: hub, host_err: host_err, hub_err: hub_err, pipes: [hub_in_r, hub_in_w, host_in_r, host_in_w],
           host_thread: Thread.new { host.run }, hub_thread: Thread.new { hub.run } }
    @pairs << pr
    wait_until!('the hub', timeout: 5, poll: 0.005) { b.any? && host.connected? }
    pr
  end

  def open_output
    MB::Sound::MIDI::Output.new(connect: 'surface', api: :bridge, same_key: :raw).tap { |o| @clients << o }
  end

  def open_input
    MB::Sound::MIDI::Input.new(connect: 'surface', api: :bridge).tap { |i| @clients << i }
  end

  # (the host's watch looks at its next pass, not its next second:
  # PortWatch#look!, so no wait races a 1 s poll on the wall clock)
  def unplug(dev, pr)
    dev.present = false
    pr[:host].look_now!
    wait_until!('the hub to hear it', timeout: 3, poll: 0.005) { b.gone?('synthetic:surface 20:0') }
    expect(pr[:host].device_gone).to eq(gone)
  end

  def plug(dev, pr = @pairs.last)
    dev.present = true
    pr[:host].look_now!
    wait_until!('the hub to hear it', timeout: 3, poll: 0.005) { !b.gone?('synthetic:surface 20:0') && !b.port_names(:input).empty? }
  end

  it 'says so on both sides, refuses sends at once with the reason, leaves the port lists, and works again when it is back' do
    dev = BridgeHostSpec::Device.new
    pr = bridge(dev)
    o = open_output
    o.write([0xF0, 0x7E, 0x7F, 0x06, 0x01, 0xF7])
    expect(b.port_names(:input)).to eq(['bridge:synthetic:surface 20:0'])

    unplug(dev, pr)
    expect(pr[:host_err].string).to include("midi bridge: #{gone}: synthetic:surface 20:0; sends are refused until it is back")
    expect(pr[:hub_err].string).to include("midi bridge hub: the host says #{gone}; bridge:synthetic:surface 20:0 is out of the port lists until it is back")
    expect(b.port_names(:input)).to eq([]) # (a client's first look tells the truth)
    expect { MB::Sound::MIDI::Output.new(connect: 'surface', api: :bridge) }.to raise_error(StandardError)
    t = MB::U.clock_now
    expect { o.write([0xF0, 0x7E, 0x7F, 0x06, 0x01, 0xF7]) }.to raise_error(b::DeviceGone, "refused by the bridge: #{gone}")
    expect { o.write([0x90, 60, 100]) }.to raise_error(b::DeviceGone) # (unchecked messages too)
    expect(MB::U.clock_now - t).to be < 0.5 # (at once: no wait for a verdict)
    n = dev.written.length

    plug(dev)
    expect(pr[:host_err].string).to include('midi bridge: the device is back: synthetic:surface 20:0')
    expect(pr[:hub_err].string).to include('the host says the device is back')
    o.write([0xF0, 0x7E, 0x7F, 0x06, 0x01, 0xF7]) # (the same open output: nothing restarted)
    expect(dev.written.length).to eq(n + 1)
  end

  # (it failed under load waiting 3 s for "the input to hear it": the
  # input was the upload's reply input, which SysExSend closes when it
  # ends; when the output learned of it first (its refusal ends the upload
  # at once) the input closed before reading the hub's line and never
  # said so.  A listener of its own hears it now, and the spec waits on
  # states in order: the host has it gone, the upload has ended, the
  # listener says so; the host's watch looks at once)
  it 'fails an upload in flight at once with the reason, not after a reply timeout' do
    dev = BridgeHostSpec::Device.new
    pr = bridge(dev)
    i = open_input
    listener = open_input
    o = open_output
    text = "$rev F1\n$preset\n" + (1..466).map { |k| "  .name 'line #{k}'" }.join("\n") + "\n$end\n"
    chain = MB::Sound::BControl::Chain.parse(text)
    expect(chain.texts.length).to eq(469)
    out = []
    send = MB::Sound::MIDI::SysExSend.new(MB::Sound::MIDI::SysEx.messages(chain.to_sysex), output: o, to: 'x', handshake: MB::Sound::BControl::Handshake,
                                          input: i, out: ->(l) { out << l }, thread: false)
    unplugged = nil
    t = Thread.new { send.run }
    wait_until!('some lines', timeout: 5, poll: 0.002) { dev.written.length >= 20 }
    unplugged = MB::U.clock_now
    expect do
      dev.present = false
      pr[:host].look_now!
      wait_until!('the host to see it', timeout: 3, poll: 0.002) { pr[:host].device_gone }
      wait_until!('the upload to end', timeout: 10, poll: 0.005) { !t.alive? }
      wait_until!('a listening input to hear it', timeout: 3, poll: 0.005) { listener.read_raw; listener.device_gone }
    end.to output(/the bridge's host says #{Regexp.escape(gone)}/).to_stderr
    expect(MB::U.clock_now - unplugged).to be < MB::Sound::MIDI::Bridge::VERDICT_TIMEOUT
    expect(send.status).to match(/failed after \d+ of 469 messages .*(refused by the bridge: |no reply: the bridge's host says )#{Regexp.escape(gone)}/)
  end

  it 'marks the device gone at the first write its port refuses, without waiting for the watch' do
    dev = BridgeHostSpec::Device.new
    pr = bridge(dev)
    o = open_output
    o.write([0x90, 60, 100])
    dev.refusing = true # (still listed: only the failed write can tell)
    o.write([0x90, 61, 100]) # (refused on the host's side)
    wait_until!('the host to mark it', timeout: 3, poll: 0.002) { pr[:host].device_gone }
    expect(dev.present).to eq(true) # (the watch saw it listed: only the failed write told)
    expect(pr[:host].device_gone).to include('its port refused a write: the port refused the write (synthetic)')
    expect(pr[:host_err].string).to include('its port refused a write')
    wait_until!('the hub to hear it', timeout: 3, poll: 0.005) { b.gone?('synthetic:surface 20:0') }
    expect { o.write([0x90, 62, 100]) }.to raise_error(b::DeviceGone, /its port refused a write/)
  end

  it 'tells a client that only listens, and two clients alike' do
    dev = BridgeHostSpec::Device.new
    pr = bridge(dev)
    i = open_input
    o1 = open_output
    o2 = open_output
    dev.send_bytes([0x90, 1, 1])
    wait_until!('a message', timeout: 3, poll: 0.005) { !i.read_raw.empty? }
    expect do
      unplug(dev, pr)
      wait_until!('the listener to hear it', timeout: 3, poll: 0.005) { i.read_raw.empty? && i.instance_variable_get(:@input).device_gone }
    end.to output(/MIDI bridge bridge:synthetic:surface 20:0: the bridge's host says #{Regexp.escape(gone)}; messages come again when it is back/).to_stderr
    [o1, o2].each { |o| expect { o.write([0xB0, 7, 1]) }.to raise_error(b::DeviceGone) }
    expect do
      plug(dev)
      wait_until!('the listener to hear it', timeout: 3, poll: 0.005) { i.read_raw.empty? && i.instance_variable_get(:@input).device_gone.nil? }
    end.to output(/the device is back/).to_stderr
    dev.send_bytes([0x90, 2, 2])
    got = []
    wait_until!('messages again', timeout: 3, poll: 0.005) { got.concat(i.read_raw).any? }
    expect(got.map { |_, m| m.bytes }).to eq([[0x90, 2, 2]])
    [o1, o2].each { |o| o.write([0xB0, 7, 2]) }
  end
end
