# Paced SysEx sends (MIDI::SysExSend): gaps and byte rates on a virtual
# clock, replies from a simulated device, the background thread, and the
# dummy JACK server's frames.
RSpec.describe(MB::Sound::MIDI::SysExSend, :aggregate_failures) do
  # A virtual clock: sleeping moves it on at once.
  class SysExSendClock
    attr_reader :now, :sleeps

    def initialize
      @now = 0.0
      @sleeps = []
    end

    def call = @now

    def sleep(s)
      @sleeps << s
      @now += s
    end
  end

  # An output recording each message with the clock's time.
  class SysExSendOutput
    attr_reader :written

    def initialize(clock, device: nil)
      @clock = clock
      @device = device
      @written = []
    end

    def write(bytes)
      @written << [@clock.call, bytes.dup]
      @device&.receive(bytes)
    end
  end

  # A simulated B-Control unit: answers each BCL line with a reply on its
  # input (an error code for the line index in +errors+), or stays silent.
  class FakeBControlUnit
    attr_reader :input

    def initialize(errors: {}, silent: false)
      @errors = errors
      @silent = silent
      @input = Input.new
    end

    def receive(bytes)
      l = MB::Sound::BControl.line(bytes.bytes) or return
      return if @silent

      # (a note and another device's SysEx first: ignored by the send)
      @input.queue << [0, "\x90\x3c\x40".b] << [0, "\xF0\x7D\x01\xF7".b]
      code = @errors.fetch(l.index, 0)
      @input.queue << [0, [0xF0, 0, 0x20, 0x32, 0, 0x14, 0x21, l.index >> 7, l.index & 0x7F, code, 0xF7].pack('C*')]
    end

    # The unit's MIDI out as an input
    class Input
      attr_reader :queue, :closed

      def initialize
        @queue = []
        @closed = false
      end

      def read_raw
        out = @queue
        @queue = []
        out
      end

      def close = @closed = true
    end
  end

  let(:clock) { SysExSendClock.new }
  let(:lines) { [] }
  let(:say) { ->(l) { lines << l } }
  let(:bank) { Array.new(4) { |i| [0xF0, 0x7D, *Array.new(97, i), 0xF7] }.flatten.pack('C*') }

  def sender(messages, output:, **opts)
    described_class.new(messages, output: output, to: 'Synth', out: say, thread: false, clock: clock, sleeper: clock.method(:sleep), **opts)
  end

  def times(out) = out.written.map(&:first)
  def gaps(out) = times(out).each_cons(2).map { |a, b| (b - a).round(6) }

  it 'waits the gap after each message but the last, and none inside one' do
    out = SysExSendOutput.new(clock)
    s = sender(bank, output: out, gap: 0.03).run
    expect(out.written.map { |_, b| b.bytesize }).to eq([100] * 4)
    expect(gaps(out)).to eq([0.03] * 3)
    expect(s.sent?).to eq(true)
    expect(lines).to eq(['sysex: sent 4 messages (400 bytes) to Synth'])
  end

  it 'uses the default gap, or the time a message takes at the byte rate when longer' do
    out = SysExSendOutput.new(clock)
    sender(bank, output: out).run
    expect(gaps(out)).to eq([described_class::DEFAULT_GAP] * 3)

    out = SysExSendOutput.new(clock)
    sender(bank, output: out, gap: 0, rate: 3125).run # a MIDI cable: 100 bytes take 32 ms
    expect(gaps(out)).to eq([0.032] * 3)
    expect(described_class.pacing_time(MB::Sound::MIDI::SysEx.messages(bank), gap: 0.01, rate: 3125)).to be_within(1e-9).of(0.096)
  end

  it 'waits for each line\'s reply from a device that answers, ignoring other input' do
    unit = FakeBControlUnit.new
    out = SysExSendOutput.new(clock, device: unit)
    preset = File.binread('spec/test_data/bcf_preset.syx')
    s = sender(preset, output: out, handshake: MB::Sound::BControl::Handshake, input: unit.input).run
    expect(out.written.length).to eq(46)
    expect(gaps(out).uniq).to eq([0.0]) # (replies pace it; no gap)
    expect(s.replies).to eq(46)
    expect(lines).to eq(['sysex: sent 46 messages (1196 bytes) to Synth, every one acknowledged'])
    expect(unit.input.closed).to eq(true)
  end

  it 'stops at an error reply, naming the line and the error' do
    unit = FakeBControlUnit.new(errors: { 2 => 11 })
    out = SysExSendOutput.new(clock, device: unit)
    s = sender(File.binread('spec/test_data/bcf_preset.syx'), output: out, handshake: MB::Sound::BControl::Handshake, input: unit.input).run
    expect(out.written.length).to eq(3)
    expect(s.state).to eq(:failed)
    expect(lines).to eq(["sysex: failed after 3 of 46 messages to Synth: message 3 (line 2: .name 'synthetic spec preset   '): the unit answered error 11 (valoutofrange: argument value out of range)"])
  end

  it 'gives up on a silent device after the reply timeout' do
    unit = FakeBControlUnit.new(silent: true)
    out = SysExSendOutput.new(clock, device: unit)
    s = sender(File.binread('spec/test_data/bcf_preset.syx'), output: out, handshake: MB::Sound::BControl::Handshake,
               input: unit.input, reply_timeout: 0.5).run
    expect(out.written.length).to eq(1)
    expect(clock.now).to be_within(0.002).of(0.5)
    expect(s.error).to eq("no reply to message 1 (line 0: $rev F1) within 0.5 s (is the device's MIDI out connected?)")
    expect(lines.length).to eq(1)
  end

  it 'sends in the background with a status line, and stops' do
    out = SysExSendOutput.new(-> { MB::U.clock_now })
    s = described_class.new(bank, output: out, to: 'Synth', out: say, gap: 0.2)
    wait_until!('the first message') { out.written.length == 1 }
    expect(s.status).to match(/\Asysex: sending 1 of 4 messages \(400 bytes\) to Synth, 0:00, 200 ms gaps \(sysex.stop to stop\)\z/)
    s.stop
    expect(s.state).to eq(:stopped)
    expect(out.written.length).to eq(1)
    expect(lines).to eq(['sysex: stopped after 1 of 4 messages to Synth'])
    expect(s.inspect).to eq('sysex: stopped after 1 of 4 messages to Synth')
  end

  it 'checks its options' do
    out = SysExSendOutput.new(clock)
    expect { sender([0x90, 1, 2], output: out) }.to raise_error(ArgumentError, /no SysEx/)
    expect { sender(bank, output: out, gap: -1) }.to raise_error(ArgumentError, /gap:/)
    expect { sender(bank, output: out, rate: 0) }.to raise_error(ArgumentError, /rate:/)
  end

  context 'with a JACK server' do
    before(:context) { @jack_error = JackDummy.start }
    after(:context) { JackDummy.stop }
    around(:each) do |ex|
      saved = %w[MIDI_API JACK_CLIENT_NAME].to_h { |k| [k, ENV.delete(k)] }
      ex.run
    ensure
      saved.each { |k, v| v ? ENV[k] = v : ENV.delete(k) }
    end
    before(:each) { skip @jack_error if @jack_error }
    after(:each) do
      @input&.close
      @output&.close
      MB::Sound::Jack.close
    end

    # Sends 4 messages with +gap+ and returns the JACK frames between them
    def frame_gaps(gap)
      @input.read_raw
      described_class.new(bank, output: @output, gap: gap, out: ->(_) {}, thread: false).run
      got = []
      deadline = MB::U.clock_now + 3
      while got.length < 4 && MB::U.clock_now < deadline
        got.concat(@input.read_raw)
        sleep 0.002
      end
      expect(got.map { |_, b| b.bytesize }).to eq([100] * 4)
      got.map(&:first).each_cons(2).map { |a, b| (b - a) & 0xFFFFFFFF }
    end

    it 'spreads messages over cycles by the gap (messages written at once share a frame)' do
      ENV['MIDI_API'] = 'jack'
      ENV['JACK_CLIENT_NAME'] = 'mbspec_sysexsend'
      @input = MB::Sound::MIDI::Input.new(queue_size: 8192, max_message: 1 << 20, from_env: false)
      @output = MB::Sound::MIDI::Output.new(connect: 'mbspec_sysexsend:midi_in', same_key: :raw)
      expect(frame_gaps(0)).to eq([0, 0, 0])
      info = MB::Sound::Jack.info
      rate = info[:sample_rate]
      period = info[:buffer_size]
      expect(frame_gaps(0.02)).to all(be >= (0.02 * rate - period).floor)
    end

    # (sysex-send-1: the first message written right after opening and
    # connecting, many times over, each new port waiting for its link first)
    it 'waits until a new port is linked, then the first message arrives every time' do
      ENV['MIDI_API'] = 'jack'
      ENV['JACK_CLIENT_NAME'] = 'mbspec_sysexlink'
      @input = MB::Sound::MIDI::Input.new(queue_size: 8192, max_message: 1 << 20, from_env: false)
      expect(@input.wait_connected).to eq(true) # (nothing asked: true at once)
      got = []
      20.times do |i|
        out = MB::Sound::MIDI::Output.new(connect: 'mbspec_sysexlink:midi_in', same_key: :raw)
        t = MB::U.clock_now
        expect(out.wait_connected(1)).to eq(true)
        expect(MB::U.clock_now - t).to be < 0.5
        expect(MB::Sound::Jack.connections(out.port)).to eq(['mbspec_sysexlink:midi_in'])
        out.write([0xF0, 0x7D, i, 0xF7])
        out.drain
        out.close
        deadline = MB::U.clock_now + 0.5
        until got.include?(i) || MB::U.clock_now > deadline
          got.concat(@input.read_raw.map { |_, b| b.bytes[2] })
          sleep 0.002
        end
      end
      expect(got).to eq((0...20).to_a)
    end
  end
end
