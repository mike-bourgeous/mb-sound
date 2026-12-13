# The console's `sysex` command (SysExMethods) with fake MIDI inputs and
# outputs and synthetic dumps.
RSpec.describe(MB::Sound::SysExMethods, :aggregate_failures) do
  # A MIDI input whose #read_raw hands out what the spec queued.
  class FakeConsoleSysExInput
    def initialize = @queue = Queue.new
    def feed(bytes) = @queue << [0.0, bytes]

    def read_raw
      out = []
      out << @queue.pop until @queue.empty?
      out
    end

    def close = nil
    def wait_connected(*) = true
    def connected_to = 'USB MIDI:Port 2 24:1'
  end

  let(:sq80) { MB::Sound::SQ80 }
  let(:single) { sq80::SysEx.dump([sq80::Program.init('REESE ')]).pack('C*') }
  let(:inbox) { File.dirname(tmp_path('x')) }
  let(:input) { FakeConsoleSysExInput.new }

  before(:each) do
    stub_const('ENV', ENV.to_h.merge('MB_SOUND_CHECKOUT_TMP' => inbox))
    allow(MB::Sound::MIDI::SysExCapture).to receive(:sources).and_return([MB::Sound::MIDI::Ports::Port.new(api: :alsa, name: 'USB MIDI:Port 2 24:1', client: 'USB MIDI', port: 'Port 2 24:1', direction: :in, connections: [], physical: false, own: false, index: 1)])
    allow(MB::Sound::MIDI::Input).to receive(:new).and_return(input)
  end

  after(:each) { described_class.reset }

  def wait_for(timeout)
    deadline = MB::U.clock_now + timeout
    sleep 0.005 until yield || MB::U.clock_now > deadline
    yield
  end

  it 'says how to start before any capture' do
    expect(MB::Sound.sysex.inspect).to eq(MB::Sound::SysExMethods::Console::NOTHING_YET)
    expect(MB::Sound.sysex.inspect.lines.first(3).join).to eq("sysex: nothing captured yet.  Start with:\n  sysex.ports              the MIDI sources (any part of a name works below)\n  sysex.dump 'BCF2000'     waits for one dump from the device (start it there), returns it\n")
  end

  it 'captures in the background into the handoff inbox, then stops' do
    s = nil
    expect { s = MB::Sound.sysex.capture('USB', timeout: 30) }.to output("sysex: listening on USB MIDI:Port 2 24:1\n").to_stdout
    expect(s).to equal(MB::Sound.sysex)
    expect(MB::Sound::MIDI::Input).to have_received(:new).with(connect: 1, api: :alsa, queue_size: 8192, max_message: 1 << 20, from_env: false)
    expect(s.inspect).to start_with('sysex: listening on USB MIDI:Port 2 24:1 for 0:00 of 0:30, 0 messages')

    expect { MB::Sound.sysex.capture }.to output(/\Asysex: already listening on USB MIDI/).to_stdout

    expect {
      input.feed(single)
      expect(wait_for(5) { !s.messages.empty? }).to eq(true)
    }.to output(/sysex: Ensoniq ESQ-1\/SQ-80 program "REESE" \(channel 1\), 210 bytes from USB MIDI:Port 2 24:1\n  saved /).to_stdout

    expect(s.last.decode.first.name).to eq('REESE ')
    expect(s.paths.length).to eq(1)
    expect(File.dirname(s.paths.first)).to eq(File.join(inbox, 'sysex'))
    expect(File.binread(s.paths.first)).to eq(single)

    expect { s.stop }.to output("sysex: stopped after 0:00, 1 message\n").to_stdout
    expect(s.inspect).to eq("sysex: stopped after 0:00, 1 message; saved #{s.paths.first}")
  end

  it 'sends a dump request once listening' do
    out = instance_double(MB::Sound::MIDI::Output, closed?: false, connected_to: 'USB MIDI:Port 2 24:1', close: nil, drain: true, wait_connected: true)
    written = []
    allow(out).to receive(:write) { |b| written << b }
    allow(MB::Sound::MIDI::Output).to receive(:new).and_return(out)

    expect {
      MB::Sound.sysex.capture('USB', request: sq80::SysEx.request(:program), to: 'USB')
    }.to output(/listening on USB.*\nsysex: sent 1 message \(6 bytes\) to USB MIDI:Port 2 24:1\n/).to_stdout
    expect(MB::Sound::MIDI::Output).to have_received(:new).with(connect: 'USB', api: nil, same_key: :raw)
    expect(written).to eq([[0xF0, 0x0F, 0x02, 0x00, 0x09, 0xF7].pack('C*')])
    expect { MB::Sound.sysex.capture('USB', request: [0xF0, 0xF7]) }.to output(/already listening/).to_stdout
    expect { MB::Sound.sysex.stop }.to output("sysex: stopped after 0:00, nothing received\n").to_stdout
  end

  it 'needs to: for a request' do
    expect { MB::Sound.sysex.capture(request: [0xF0, 0x7D, 0xF7]) }.to raise_error(ArgumentError, /needs to:/)
  end

  it 'loads a file and transmits it whole, keeping the output open, and refuses incomplete messages' do
    path = tmp_path('reese.syx')
    File.binwrite(path, single)
    dump = MB::Sound.sysex.load(path)
    expect(dump.programs.map(&:name)).to eq(['REESE '])

    out = instance_double(MB::Sound::MIDI::Output, closed?: false, connected_to: 'SQ', close: nil, drain: true, wait_connected: true)
    written = []
    allow(out).to receive(:write) { |b| written << b }
    allow(MB::Sound::MIDI::Output).to receive(:new).and_return(out)

    s = nil
    expect { s = MB::Sound.sysex.transmit(path, to: 'SQ') }.to output("sysex: sent 1 message (210 bytes) to SQ\n").to_stdout
    expect(s).to be_a(MB::Sound::MIDI::SysExSend)
    expect(s.sent?).to eq(true)
    expect(s.inspect).to eq('sysex: sent 1 message (210 bytes) to SQ')
    expect { MB::Sound.sysex.transmit(dump, to: 'SQ') }.to output(/sent 1 message/).to_stdout
    expect(written).to eq([single, single])
    expect(MB::Sound::MIDI::Output).to have_received(:new).once

    expect { MB::Sound.sysex.transmit([0xF0, 0x7D, 1], to: 'SQ') }.to raise_error(ArgumentError, /no F7/)
    expect { MB::Sound.sysex.transmit([0x90, 60, 1], to: 'SQ') }.to raise_error(ArgumentError, /no SysEx/)
    expect { MB::Sound.sysex.transmit(path, to: 'SQ', store: 3) }.to raise_error(ArgumentError, /store: needs something that can store itself/)
  end

  it 'sends a bank in the background, paced, with a status line' do
    out = instance_double(MB::Sound::MIDI::Output, closed?: false, connected_to: 'SQ', close: nil, drain: true, wait_connected: true)
    written = []
    allow(out).to receive(:write) { |b| written << b }
    allow(MB::Sound::MIDI::Output).to receive(:new).and_return(out)

    bank = ([single] * 3).join
    s = MB::Sound.sysex.transmit(bank, to: 'SQ', gap: 0.15)
    expect(s.sending?).to eq(true)
    expect(MB::Sound.sysex.inspect.lines.last).to match(/\Asysex: sending [01] of 3 messages \(630 bytes\) to SQ, 0:00, 150 ms gaps \(sysex.stop to stop\)\z/)
    expect { MB::Sound.sysex.transmit(single, to: 'SQ') }.to output(/\Asysex: already sending/).to_stdout
    expect { s.wait(5) }.to output("sysex: sent 3 messages (630 bytes) to SQ\n").to_stdout_from_any_process
    expect(written.length).to eq(3)
  end

  # (midi-port-list-1: grouped by device; the returned names keep the
  # order capture(from: Integer) counts in)
  it 'lists the MIDI sources or the destinations grouped by device, returning names in capture(from:) order' do
    row = ->(name, dir) { MB::Sound::MIDI::Ports.send(:rows, [name], :alsa, dir).first }
    ins = ['Midi Through:Midi Through Port-0 14:0', 'USB MIDI:USB MIDI Port 1 24:0', 'USB MIDI:USB MIDI Port 2 24:1'].map { |n| row.(n, :in) }
    allow(MB::Sound::MIDI::SysExCapture).to receive(:sources).with(nil, api: nil).and_return(ins)
    expect { expect(MB::Sound.sysex.ports).to eq(ins.map(&:name)) }
      .to output("  Midi Through  Port-0\n  USB MIDI      Port 1 · Port 2\n").to_stdout
    allow(MB::Sound::MIDI::Ports).to receive(:list).with(:out, api: nil).and_return([row.('Synth Box:Synth Box MIDI 1 28:0', :out)])
    expect { MB::Sound.sysex.ports(:out) }.to output("  Synth Box  MIDI 1\n").to_stdout
    allow(MB::Sound::MIDI::Ports).to receive(:list).with(:out, api: nil).and_return([])
    expect { MB::Sound.sysex.ports(:out) }.to output("  (no MIDI destinations)\n").to_stdout
    expect { MB::Sound.sysex.ports(:sideways) }.to raise_error(ArgumentError, /:in.*:out/)
  end

  it 'waits at the prompt for one dump and returns it, or nil after the timeout' do
    input.feed(single)
    d = nil
    expect { d = MB::Sound.sysex.dump('USB', timeout: 5) }
      .to output(/\Asysex: waiting for a dump from USB MIDI:Port 2 24:1 \(start it on the device; Ctrl-C stops\)\nsysex: Ensoniq/).to_stdout
    expect(d).to be_a(MB::Sound::MIDI::SysEx::Dump)
    expect(d.programs.first.name).to eq('REESE ')
    expect(File.binread(d.path)).to eq(single)

    expect { expect(MB::Sound.sysex.dump('USB', timeout: 0.05)).to be_nil }.to output(/nothing received/).to_stdout
  end

  it 'stops the capture when Ctrl-C ends the wait' do
    allow_any_instance_of(MB::Sound::MIDI::SysExCapture).to receive(:wait).and_raise(Interrupt)
    expect {
      expect { MB::Sound.sysex.dump('USB') }.to raise_error(Interrupt)
    }.to output(/waiting for a dump.*\nsysex: stopped after 0:00, nothing received\n\z/).to_stdout
    expect(MB::Sound.sysex.inspect).to start_with('sysex: stopped after 0:00')
  end

  # A simulated BCF2000 on fake ports: answers each BCL line with an OK reply
  # (or an error for the line indexes in errors), and a preset request with
  # the synthetic preset (spec/test_data/make_bcf_preset.rb)
  describe 'a B-Control unit' do
    class FakeBCFOutput
      attr_reader :written

      attr_accessor :api, :connected_to

      # +silent+: a route that reaches nothing (the unit never answers)
      def initialize(input, errors: {}, silent: false, api: :alsa, connected_to: 'BCF2000:BCF2000 MIDI 1 20:0')
        @input = input
        @errors = errors
        @silent = silent
        @api = api
        @connected_to = connected_to
        @written = []
      end

      def write(bytes)
        @written << bytes
        return if @silent

        b = bytes.bytes
        if (l = MB::Sound::BControl.line(b))
          @input.feed([0xF0, 0, 0x20, 0x32, 0, 0x14, 0x21, l.index >> 7, l.index & 0x7F, @errors.fetch(l.index, 0), 0xF7].pack('C*'))
        elsif b[6] == 0x40
          MB::Sound::MIDI::SysEx.messages(File.binread('spec/test_data/bcf_preset.syx')).each { |m| @input.feed(m.bytes) }
        elsif b[6] == 0x01
          @input.feed([0xF0, 0, 0x20, 0x32, 0, 0x14, 0x02, *'BCF2000 1.10'.bytes, 0xF7].pack('C*'))
        end
      end

      def closed? = false
      def port = 'mb:midi_out'
      def close = nil
      def wait_connected(*) = true
    end

    let(:port) { MB::Sound::MIDI::Ports::Port.new(api: :alsa, name: 'BCF2000:BCF2000 MIDI 1 20:0', client: 'BCF2000', port: 'BCF2000 MIDI 1 20:0', direction: :in, connections: [], physical: false, own: false, index: 2) }
    let(:unit) { FakeBCFOutput.new(input) }

    before(:each) do
      allow(MB::Sound::MIDI::SysExCapture).to receive(:sources).and_return([port])
      allow(MB::Sound::MIDI::Output).to receive(:new).and_return(unit)
    end

    it 'keeps the device name in a handle and knows its reader from the port name' do
      bcf = MB::Sound.sysex.device('BCF')
      expect(bcf.kind).to eq('B-Control')
      expect(bcf.inspect).to eq('sysex device "BCF", B-Control: .dump, .request(:preset ...), .transmit(x), .ports')
      expect(MB::Sound.sysex.dev('Some Synth').kind).to be_nil
      expect(MB::Sound.sysex.device('USB 1', kind: :b_control).kind).to eq('B-Control')
      expect { MB::Sound.sysex.device('USB', kind: :nope) }.to raise_error(ArgumentError, /No SysEx reader named :nope \(readers: .*B-Control/)
      row = ->(name, dir) { MB::Sound::MIDI::Ports.send(:rows, [name], :alsa, dir).first }
      allow(MB::Sound::MIDI::Ports).to receive(:list).with(:in, api: nil).and_return(['Midi Through:Midi Through Port-0 14:0', 'BCF2000:BCF2000 Port 1 20:0'].map { |n| row.(n, :in) })
      allow(MB::Sound::MIDI::Ports).to receive(:list).with(:out, api: nil).and_return([])
      expect { bcf.ports }.to output("  in:\n    BCF2000  Port 1\n  out: (none)\n").to_stdout
    end

    it 'asks for the preset being edited and returns it as one dump, saved as one file' do
      bcf = MB::Sound.sysex.device('BCF')
      d = nil
      expect { d = bcf.request(:preset, timeout: 5) }
        .to output(/\Asysex: asked BCF for :preset; listening on BCF2000:BCF2000 MIDI 1 20:0\nsysex: sent 1 message \(9 bytes\) to BCF2000:BCF2000 MIDI 1 20:0\nsysex: Behringer B-Control BCF2000 preset "synthetic spec preset" \(7 elements\), 46 lines, 46 messages, 1196 bytes from BCF2000:BCF2000 MIDI 1 20:0\n  saved /).to_stdout
      expect(unit.written.first.bytes).to eq(MB::Sound::BControl.request(:preset))
      expect(d.size).to eq(46)
      expect(d.preset.fader(2).cc).to eq(2)
      expect(File.binread(d.path)).to eq(File.binread('spec/test_data/bcf_preset.syx'))
      expect(MB::Sound.sysex.dumps.length).to eq(1)
    end

    it 'sends an edited preset line by line, waiting for each reply, and stores it' do
      p = MB::Sound.sysex.load('spec/test_data/bcf_preset.syx').preset
      p.fader(2).nrpn = [1, 23]
      p.fader(2).bits = 14
      expect { MB::Sound.sysex.device('BCF').transmit(p, store: 3).wait(5) }
        .to output("sysex: sent 47 messages (1223 bytes) to BCF2000:BCF2000 MIDI 1 20:0, every one acknowledged\n").to_stdout_from_any_process
      expect(MB::Sound::MIDI::Input).to have_received(:new).with(connect: 2, api: :alsa, queue_size: 8192, max_message: 1 << 20, from_env: false)
      texts = unit.written.map { |b| MB::Sound::BControl.line(b.bytes).text }
      expect(texts.last(2)).to eq(['$store 3', '$end'])
      expect(texts).to include('  .easypar NRPN 1 151 0 16383 absolute/14')
    end

    it 'stops at the unit\'s error reply, naming the line' do
      allow(MB::Sound::MIDI::Output).to receive(:new).and_return(FakeBCFOutput.new(input, errors: { 10 => 14 }))
      expect { MB::Sound.sysex.transmit('spec/test_data/bcf_preset.syx', to: 'BCF').wait(5) }.to output("sysex: failed after 11 of 46 messages to BCF2000:BCF2000 MIDI 1 20:0: message 11 (line 10: .easypar CC 1 1 0 127 absolute): the unit answered error 14 (wrongnumberofargs: invalid number of arguments)\n").to_stdout_from_any_process
    end

    it 'sends with gaps when no source answers' do
      allow(MB::Sound::MIDI::SysExCapture).to receive(:sources).and_raise(MB::Sound::MIDI::Ports::NotFound.new('none', []))
      expect { MB::Sound.sysex.transmit('spec/test_data/bcf_preset.syx', to: 'BCF', gap: 0.001).wait(5) }
        .to output("sysex: no MIDI source matches \"BCF\", so the B-Control replies can't be checked; sending with gaps instead (from: names the source)\n" \
                   "sysex: sent 46 messages (1196 bytes) to BCF2000:BCF2000 MIDI 1 20:0\n").to_stdout_from_any_process
    end

    # The first hardware send (2026-12-12): through PipeWire's Midi-Bridge
    # on JACK nothing reached the unit, through ALSA it worked
    it 'names the ALSA route and a probe when not even the first message is answered on JACK' do
      bridge = 'Midi-Bridge:BCF2000 1 (playback_0) BCF2000 MIDI 1'
      silent = FakeBCFOutput.new(input, silent: true, api: :jack, connected_to: bridge)
      allow(MB::Sound::MIDI::Output).to receive(:new).and_return(silent)
      allow_any_instance_of(MB::Sound::SysExMethods::Console).to receive(:alsa_available?).and_return(true)
      expect { MB::Sound.sysex.transmit('spec/test_data/bcf_preset.syx', to: 'BCF', reply_timeout: 0.05).wait(5) }
        .to output("sysex: failed after 1 of 46 messages to #{bridge}: no reply to message 1 (line 0: $rev F1) within 0.05 s " \
                   "(nothing came back, so the message may not have reached the device.  Try the ALSA route: --api alsa, or api: :alsa in the console " \
                   "(Midi-Bridge is PipeWire's bridge to hardware); sysex.rb probe --to \"BCF\" (asks the device who it is); sysex.rb ports (the names); " \
                   "--no-replies (replies: false) to send without waiting)\n").to_stdout_from_any_process
      expect(silent.written.length).to eq(1)
    end

    it 'says only "is the MIDI out connected" when the device stops answering later, and leaves ALSA out on ALSA' do
      quits = FakeBCFOutput.new(input, api: :alsa)
      allow(MB::Sound::MIDI::Output).to receive(:new).and_return(quits)
      allow(quits).to receive(:write).and_wrap_original { |m, b| quits.written.length < 3 ? m.call(b) : quits.written << b }
      expect { MB::Sound.sysex.transmit('spec/test_data/bcf_preset.syx', to: 'BCF', reply_timeout: 0.05).wait(5) }
        .to output(/failed after 4 of 46 messages .*within 0\.05 s \(is the device's MIDI out connected\?\)\n\z/).to_stdout_from_any_process
    end

    it 'refuses to send when the output never connects' do
      never = FakeBCFOutput.new(input)
      allow(never).to receive(:wait_connected).and_return(false)
      allow(MB::Sound::MIDI::Output).to receive(:new).and_return(never)
      expect { MB::Sound.sysex.transmit('spec/test_data/bcf_preset.syx', to: 'BCF') }
        .to raise_error(ArgumentError, /the MIDI output to BCF2000:BCF2000 MIDI 1 20:0 did not connect within 2\.0 s/)
      expect(never.written).to eq([])
    end

    it 'probes the device: its identity requests, and what came back' do
      got = nil
      expect { got = MB::Sound.sysex.probe(to: 'BCF2000', timeout: 0.1) }
        .to output(/\Asysex: probe: asking "BCF2000" who it is \(\w+\); listening on BCF2000:BCF2000 MIDI 1 20:0 for 0\.1 s\n.*sysex: probe: 1 answer through \w+: the route works both ways\n\z/m).to_stdout_from_any_process
      expect(got.map(&:description)).to eq(['Behringer B-Control identity "BCF2000 1.10"'])
      expect(unit.written.map(&:bytes)).to eq([[0xF0, 0, 0x20, 0x32, 0x7F, 0x7F, 0x01, 0xF7, 0xF0, 0x7E, 0x7F, 0x06, 0x01, 0xF7]].map { |a| a }.flat_map { |a| [a[0, 8], a[8..]] })
    end

    it 'says what to try when a probe gets no answer' do
      allow(MB::Sound::MIDI::Output).to receive(:new).and_return(FakeBCFOutput.new(input, silent: true, api: :jack, connected_to: 'Midi-Bridge:x'))
      allow_any_instance_of(MB::Sound::SysExMethods::Console).to receive(:alsa_available?).and_return(true)
      expect { expect(MB::Sound.sysex.probe(to: 'BCF2000', timeout: 0.05)).to eq([]) }
        .to output(/sysex: probe: no answer within 0\.05 s\.  The request may not have reached the device, or it doesn't answer identity requests\.  Try the ALSA route: --api alsa/).to_stdout_from_any_process
    end
  end
end
