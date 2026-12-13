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

    def initialize
      @queue = Queue.new
      @written = []
      @last = nil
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

    # (the output side)
    def write(bytes)
      b = bytes.is_a?(String) ? bytes.bytes : bytes.to_a
      @written << b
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
  def bridge(device, late: 0, trickle: false, buffered: false)
    hub_in_r, hub_in_w = IO.pipe
    host_in_r, host_in_w = IO.pipe
    pipes = [hub_in_r, hub_in_w, host_in_r, host_in_w]
    trickle_thread = nil
    if trickle
      hub_in_r, hub_in_w, trickle_thread, raw = BridgeHostSpec::Trickle.pair
      pipes = [hub_in_w, raw, hub_in_r, host_in_r, host_in_w, *pipes]
    end
    hub_in_w.sync = host_in_w.sync = false if buffered # (a pipe as stdout: Ruby buffers it)
    host = described_class.new('x', link_in: host_in_r, link_out: hub_in_w, err: StringIO.new, status: false, device: [device, device])
    pr = { host: host, host_thread: Thread.new { host.run }, pipes: pipes, trickle: trickle_thread }
    @pairs << pr
    sleep late
    pr[:hub] = b::Hub.new(link_in: hub_in_r, link_out: host_in_w, err: StringIO.new)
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
