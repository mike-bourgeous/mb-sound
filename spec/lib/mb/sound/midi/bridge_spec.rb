require 'stringio'
require_relative '../../../../support/fake_surface'

RSpec.describe(MB::Sound::MIDI::Bridge) do
  let(:b) { MB::Sound::MIDI::Bridge }

  describe 'messages' do
    it 'checks whole messages and says which ones the host answers' do
      expect(b.malformed([0x90, 60, 1])).to be_nil
      expect(b.malformed([0xF0, 1, 2, 0xF7])).to be_nil
      expect(b.malformed([0xF8])).to be_nil
      expect(b.malformed([0x90, 60])).to eq('2 bytes for a message of 3 (one message per send)')
      expect(b.malformed([0xF0, 1, 2])).to match(/unfinished SysEx/)
      expect(b.malformed([0xF0, 1, 0x90, 0xF7])).to match(/status byte inside/)
      expect(b.malformed([])).to eq('an empty message')
      expect(b.checked?("\x90<\x01".b)).to eq(false)
      expect(b.checked?("\xC0\x01".b)).to eq(true)
      expect(b.checked?("\xF0\x01\xF7".b)).to eq(true)
      expect(b.checked?("\xF8".b)).to eq(true)
    end
  end

  describe MB::Sound::MIDI::Bridge::LineIO do
    it 'reads whole lines without waiting and writes what the other side takes' do
      r, w = IO.pipe
      a = described_class.new(r, w)
      expect(a.read_lines).to eq([])
      w.write('{"x":1}' + "\n" + '{"y":')
      expect(a.read_lines.map(&:first)).to eq([{ 'x' => 1 }])
      w.write("2}\nnot json\n[1]\n")
      expect(a.read_lines.map(&:first)).to eq([{ 'y' => 2 }])
      a.write_line({ 'z' => 'ä' })
      expect(a.read_lines.map(&:last)).to eq([%({"z":"ä"}\n).b])
      w.close
      expect(a.read_lines).to eq([])
      expect(a.eof?).to eq(true)
      r.close
    end

    it 'keeps what a full pipe does not take, and says when the reader is gone' do
      r, w = IO.pipe
      a = described_class.new(r, w)
      big = { 'bytes' => 'F0 ' + ('00 ' * 40_000) + 'F7' }
      3.times { a.write_line(big) }
      expect(a.pending).to be > 0
      r.close
      expect(a.flush(0.1)).to eq(false)
      expect(a.broken?).to eq(true)
      w.close
    end
  end

  describe MB::Sound::MIDI::Bridge::Stamper do
    it "keeps the input's spacing, never past the read, and catches up with a drifting input" do
      s = described_class.new
      out = s.stamp([[0.0, 'a'], [0.01, 'b']], now: 10.0)
      expect(out.map(&:first)).to eq([10.0, 10.0]) # (the first at the read; the next can't be later)
      expect(s.stamp([[0.005, 'c']], now: 10.02).map(&:first)).to eq([10.005])
      # (a delta that puts the message before the previous read moves it to that read)
      expect(s.stamp([[0.001, 'd']], now: 10.05).map(&:first)).to eq([10.02])
      expect(s.stamp([], now: 10.06)).to eq([])
    end

    it 'stamps only the first count entries of a reused list' do
      s = described_class.new
      list = [[0.0, 'a'], [0.01, 'b'], [99.0, 'stale']]
      expect(s.stamp(list, now: 10.0, count: 2)).to equal(list)
      expect(list.map(&:first)).to eq([10.0, 10.0, 99.0])
      expect(s.stamp(list, now: 10.5, count: 0)).to equal(list)
      expect(list.map(&:first)).to eq([10.0, 10.0, 99.0])
    end

    it 'reads JACK frame times across the 32-bit wrap' do
      s = described_class.new
      s.stamp([[0xFFFF_FF00, 'a']], now: 5.0, frames: true, rate: 48_000)
      out = s.stamp([[0x100, 'b'], [0x100 + 480, 'c']], now: 6.0, frames: true, rate: 48_000)
      expect(out.map(&:first)).to eq([5.0 + 512 / 48_000.0, 5.0 + 512 / 48_000.0 + 480 / 48_000.0])
    end
  end

  describe MB::Sound::MIDI::Bridge::ClockMap do
    it "maps the host's stamps onto this clock by the smallest delay seen" do
      m = described_class.new(100.0)
      expect(m.map(1.0, 101.003)).to be_within(1e-9).of(101.003)
      expect(m.map(2.0, 102.001)).to be_within(1e-9).of(102.001)
      expect(m.map(3.0, 103.004)).to be_within(1e-9).of(103.001)
      expect(m.offset).to be_within(1e-9).of(0.001)
      expect(m.delays.map { |d| d.round(6) }).to eq([0.003, 0.001, 0.004])
      # (an old minimum ages out of the window)
      expect(m.map(40.0, 140.005)).to be_within(1e-9).of(140.005)
    end
  end

  it 'reads the lines that come in one piece with the header (a whole link at once)' do
    r, w = IO.pipe
    out_r, out_w = IO.pipe
    w.write(File.read(File.expand_path('../../../../test_data/bridge_link.jsonl', __dir__)))
    w.close
    path = tmp_path('link.jsonl')
    err = StringIO.new
    hub = MB::Sound::MIDI::Bridge::Hub.new(link_in: r, link_out: out_w, err: err, save: path)
    expect(hub.run).to eq('the host ended: the host stopped (a synthetic link)')
    expect(MB::Sound::MIDI::EventLogSource.new(path).read(0, 1).length).to eq(3)
    expect(err.string).to include('offering bridge:synthetic:surface out')
    [r, out_r, out_w].each(&:close)
  end

  it 'refuses a header of another protocol version, naming both' do
    h = MB::Sound::MIDI::EventLog.header(script: 'x').merge('bridge' => { 'version' => 99 })
    expect { b.check_header(h) }.to raise_error(MB::Sound::MIDI::Bridge::Error, /version 99; this side reads 1/)
    expect { b.check_header({ 'type' => 'header' }) }.to raise_error(MB::Sound::MIDI::Bridge::Error, /not a MIDI bridge/)
  end

  context 'with a JACK server' do
    # (64-frame periods: the 468-line upload waits for a reply per line,
    # two JACK cycles each)
    before(:context) { @jack_error = JackDummy.start(period: 64) }
    after(:context) { JackDummy.stop }
    around(:each) do |ex|
      saved = %w[MIDI_API JACK_CLIENT_NAME MIDI_DEVICE].to_h { |k| [k, ENV.delete(k)] }
      ENV['JACK_CLIENT_NAME'] = 'mbspec_bridge'
      ex.run
    ensure
      saved.each { |k, v| v ? ENV[k] = v : ENV.delete(k) }
    end
    before(:each) do
      skip @jack_error if @jack_error
      @surface = FakeSurface.new('mbspec_surface')
      @opened = []
    end
    after(:each) do
      @opened.each(&:close)
      stop_bridge
      @surface&.close
      MB::Sound::Jack.close
    end

    # Starts a host and a hub on two pipes (each on a thread of this
    # process), the device being the fake surface; waits for the hub.
    def start_bridge(allow: [], save: nil)
      to_hub_r, to_hub_w = IO.pipe
      to_host_r, to_host_w = IO.pipe
      @host_err = StringIO.new
      @hub_err = StringIO.new
      @host = MB::Sound::MIDI::Bridge::Host.new('mbspec_surface', link_in: to_host_r, link_out: to_hub_w, api: :jack, allow: allow,
                                                                  err: @host_err, status: false, own: true)
      @hub = MB::Sound::MIDI::Bridge::Hub.new(link_in: to_hub_r, link_out: to_host_w, err: @hub_err, save: save)
      @pipes = [to_hub_r, to_hub_w, to_host_r, to_host_w]
      @host_thread = Thread.new { @host.run }
      @hub_thread = Thread.new { @hub.run }
      wait_until!('the hub', poll: 0.002) { b.any? && @host.connected? }
    end

    def stop_bridge
      return unless @host

      @host.stop('the spec ended')
      @host_thread.join(2)
      @host.close
      @hub_thread.join(2)
      @pipes.each { |io| io.close unless io.closed? }
      @host = nil
    end

    def bridged_input
      MB::Sound::MIDI::Input.new(connect: 'mbspec_surface', api: :bridge).tap { |i| @opened << i }
    end

    def bridged_output
      MB::Sound::MIDI::Output.new(connect: 'mbspec_surface', api: :bridge, same_key: :raw).tap { |o| @opened << o }
    end

    # Reads +input+ until +n+ messages arrived: [[delta, bytes], ...].
    def read_n(input, n, timeout = 3)
      got = []
      deadline = MB::U.clock_now + timeout
      while got.length < n && MB::U.clock_now < deadline
        got.concat(input.read_raw)
        sleep 0.001
      end
      got
    end

    # A synthetic B-Control preset of +count+ lines (BCL text).
    def preset_text(count, store: nil)
      lines = ['$rev F1', '$preset', "  .name 'synthetic bridge preset '", '  .snapshot off', '  .request off', '  .egroups 4', '  .fkeys on', '  .lock off', '  .init']
      n = 0
      while lines.length < count - 1 - (store ? 1 : 0)
        n += 1
        lines << "$encoder #{(n - 1) % 32 + 1}" << "  .easypar CC 1 #{n % 128} 0 127 absolute"
      end
      lines.pop while lines.length > count - 1 - (store ? 1 : 0)
      lines << "$store #{store}" if store
      lines << '$end'
      lines.join("\n") + "\n"
    end

    it "lists the bridged device as ports of its own group, and passes messages both ways with the host's spacing" do
      start_bridge
      expect(MB::Sound::MIDI::Input.apis).to include(:bridge)
      rows = MB::Sound::MIDI::Ports.list.select { |p| p.api == :bridge }
      expect(rows.map { |p| [p.direction, p.name, p.device] }).to contain_exactly(
        [:in, 'bridge:mbspec_bridge:mbspec_surface_out', 'bridge'], [:out, 'bridge:mbspec_bridge:mbspec_surface_in', 'bridge']
      )
      # (by name, without an API: this process's own ports are left out, so
      # the bridged one is found)
      expect(MB::Sound::MIDI::Ports.find('mbspec_surface', :in).name).to eq('bridge:mbspec_bridge:mbspec_surface_out')
      input = bridged_input
      output = bridged_output
      expect(input.connected_to).to eq('bridge:mbspec_bridge:mbspec_surface_out')
      expect(input.frame_times?).to eq(false)

      @surface.send_cc(7, 1)
      sleep 0.05
      @surface.send_cc(7, 2)
      sleep 0.02
      @surface.send_cc(7, 3)
      got = read_n(input, 3)
      expect(got.map { |_, m| m.bytes }).to eq([[0xB0, 7, 1], [0xB0, 7, 2], [0xB0, 7, 3]])
      expect(got[0][0]).to eq(0.0)
      # (JACK frame spacing: the write times to within a period each)
      period = MB::Sound::Jack.info[:buffer_size].to_f / MB::Sound::Jack.info[:sample_rate]
      expect(got[1][0]).to be_within(period + 0.005).of(0.05)
      expect(got[2][0]).to be_within(period + 0.005).of(0.02)

      output.write([0x90, 60, 100])
      output.write(MB::Sound::BControl.request(:snapshot))
      rx = @surface.wait_for(2)
      expect(rx.map(&:last)).to eq([[0x90, 60, 100], MB::Sound::BControl.request(:snapshot)])
      # (the surface's answer to the snapshot request comes back)
      expect(read_n(input, 8).map { |_, m| m.bytes[1] }).to eq((81..88).to_a)
      expect(@host.counts.values_at(:in, :out, :refused)).to eq([11, 2, 0])
    end

    it 'serves two clients at once: both read every message, both send' do
      start_bridge
      i1 = bridged_input
      i2 = bridged_input
      o1 = bridged_output
      o2 = bridged_output
      wait_until!('4 clients', poll: 0.002) { @host.clients == 4 }
      @surface.send_cc(1, 10)
      @surface.send_cc(1, 11)
      expect(read_n(i1, 2).map { |_, m| m.bytes[2] }).to eq([10, 11])
      expect(read_n(i2, 2).map { |_, m| m.bytes[2] }).to eq([10, 11])
      o1.write([0xB0, 2, 1])
      o2.write([0xF0, 0x7E, 0x7F, 0x06, 0x01, 0xF7])
      o1.write([0xB0, 2, 2])
      expect(@surface.wait_for(3).map(&:last)).to contain_exactly([0xB0, 2, 1], [0xB0, 2, 2], [0xF0, 0x7E, 0x7F, 0x06, 0x01, 0xF7])
      # (the identity answer reached both readers)
      expect(read_n(i1, 1).first.last.bytes[0, 5]).to eq([0xF0, 0x7E, 0x00, 0x06, 0x02])
      expect(read_n(i2, 1).first.last.bytes[0, 5]).to eq([0xF0, 0x7E, 0x00, 0x06, 0x02])
      i2.close
      @opened.delete(i2)
      wait_until!('3 clients', poll: 0.002) { @host.clients == 3 }
    end

    it 'uploads a 468-line preset with the reply handshake when uploads are allowed, and refuses it loudly when not' do
      chain = MB::Sound::BControl::Chain.parse(preset_text(468))
      expect(chain.lines.length).to eq(468)
      start_bridge(allow: 'upload')
      out = []
      s = MB::Sound::MIDI::SysExSend.new(MB::Sound::MIDI::SysEx.messages(chain.to_sysex), output: bridged_output,
                                         to: 'bridge', handshake: MB::Sound::BControl::Handshake, input: bridged_input,
                                         out: ->(l) { out << l }, thread: false)
      t = MB::U.clock_now
      s.run
      expect(out).to match([/\Asysex: sent 468 messages \(\d+ bytes\) to bridge in .*, every one acknowledged\z/])
      expect(MB::U.clock_now - t).to be < 10
      expect(@surface.received.length).to eq(468)
      stop_bridge

      start_bridge
      out.clear
      s = MB::Sound::MIDI::SysExSend.new(MB::Sound::MIDI::SysEx.messages(chain.to_sysex), output: bridged_output, to: 'bridge',
                                         handshake: MB::Sound::BControl::Handshake, input: bridged_input, out: ->(l) { out << l }, thread: false)
      s.run
      expect(out).to eq(['sysex: failed after 0 of 468 messages to bridge: refused by the bridge: uploading into the working preset needs --allow upload on the host'])
      expect(@host_err.string).to include('midi bridge: refused (upload): uploading into the working preset needs --allow upload on the host')
      expect(@host.refusals[:upload][0]).to eq(1)
    end

    it 'refuses $store and $global unless their flags were given, and never firmware' do
      start_bridge(allow: 'upload')
      o = bridged_output
      lines = MB::Sound::BControl::Chain.parse(preset_text(12, store: 3)).to_sysex
      msgs = MB::Sound::MIDI::SysEx.messages(lines).map(&:to_a)
      msgs[0...-2].each { |m| o.write(m) }
      expect { o.write(msgs[-2]) }.to raise_error(MB::Sound::MIDI::Bridge::Refused, 'refused by the bridge: storing into memory needs --allow upload,store on the host')
      expect { o.write(msgs[-1]) }.to raise_error(MB::Sound::MIDI::Bridge::Refused, /the rest of a chain after a refused line/)
      expect { o.write(MB::Sound::BControl.line_bytes('$global', index: 0)) }.to raise_error(MB::Sound::MIDI::Bridge::Refused, /--allow upload,global/)
      expect { o.write([0xF0, 0x00, 0x20, 0x32, 0x7F, 0x14, 0x34, 0x01, 0xF7]) }.to raise_error(MB::Sound::MIDI::Bridge::Refused, /firmware messages are never sent/)
      expect { o.write([0xF0, 0x43, 0x10, 0x4C, 0xF7]) }.to raise_error(MB::Sound::MIDI::Bridge::Refused, /--allow hex:F043104C/)
      expect { o.write([0xC0, 3]) }.to raise_error(MB::Sound::MIDI::Bridge::Refused, /program changes .* --allow select/)
      @surface.wait_for(10)
      expect(@surface.received.map(&:last)).to eq(msgs[0...-2])
      stop_bridge

      start_bridge(allow: %w[upload store select hex:F04310 hex:F0002032])
      o = bridged_output
      msgs.each { |m| o.write(m) }
      o.write([0xF0, 0x43, 0x10, 0x4C, 0xF7])
      o.write([0xC0, 3])
      expect { o.write([0xF0, 0x00, 0x20, 0x32, 0x7F, 0x14, 0x34, 0x01, 0xF7]) }.to raise_error(MB::Sound::MIDI::Bridge::Refused, /firmware/)
      # (10 from the first bridge, 14 from this one)
      expect(@surface.wait_for(24).length).to eq(24)
      expect(@host.counts[:refused]).to eq(1)
    end

    it 'reads the global setup through the bridge (a read-only request with its answer)' do
      start_bridge
      i = bridged_input
      bridged_output.write(MB::Sound::BControl.request(:global))
      texts = read_n(i, 5).map { |_, m| MB::Sound::BControl.line(m.bytes)&.text }
      expect(texts).to eq(['$rev F1', '$global', '  .deadtime 100', '  .txinterval 1', '$end'])
    end

    it 'ends cleanly when the host stops mid-session: readers hear it once, writers get a clear error' do
      start_bridge
      i = bridged_input
      o = bridged_output
      @surface.send_cc(3, 3)
      expect(read_n(i, 1).length).to eq(1)
      @host.stop('the host stopped (Ctrl-C)')
      @host_thread.join(2)
      @host.close
      @hub_thread.join(2)
      expect(@hub.ended).to eq('the host ended: the host stopped (Ctrl-C)')
      expect(b.any?).to eq(false)
      expect { i.read_raw }.to output(/MIDI bridge bridge:mbspec_bridge:mbspec_surface_out: the host ended: the host stopped \(Ctrl-C\); no more messages from it/).to_stderr
      expect { i.read_raw }.not_to output.to_stderr
      # (the reader of why it ended, public: a private writer once had its name)
      expect(i.instance_variable_get(:@input).ended).to eq('the host ended: the host stopped (Ctrl-C)')
      expect { o.write([0xB0, 1, 1]) }.to raise_error(MB::Sound::MIDI::Bridge::Closed, /ended: the host ended: the host stopped \(Ctrl-C\)/)
      expect { MB::Sound::MIDI::Input.new(connect: 'mbspec_surface', api: :bridge) }.to output(/No MIDI source matches/).to_stderr
        .and raise_error(ArgumentError, /no virtual port/)
    end

    it "ends the host when the hub stops, and the hub's clients get a clear error" do
      start_bridge
      o = bridged_output
      @hub.stop('the hub was stopped (TERM)')
      @hub_thread.join(2)
      @host_thread.join(2)
      expect(@host.ended).to eq('the hub ended: the hub was stopped (TERM)')
      expect { o.write([0xF0, 0x7E, 0x7F, 0x06, 0x01, 0xF7]) }.to raise_error(MB::Sound::MIDI::Bridge::Closed, /the hub was stopped/)
      expect(o.instance_variable_get(:@output).ended).to eq('the hub was stopped (TERM)')
    end

    it 'forgets a client that ends, even one waiting for an answer' do
      start_bridge
      i = bridged_input
      wait_until!('1 clients', poll: 0.002) { @host.clients == 1 }
      i.close
      @opened.delete(i)
      wait_until!('0 clients', poll: 0.002) { @host.clients == 0 }
      o = bridged_output
      o.write([0xB0, 1, 2])
      expect(@surface.wait_for(1).map(&:last)).to eq([[0xB0, 1, 2]])
    end

    it 'keeps the link in an event log that replays what the device sent' do
      path = tmp_path('link.jsonl')
      start_bridge(save: path)
      o = bridged_output
      @surface.send_cc(7, 9)
      sleep 0.03
      @surface.send_bytes([0x90, 64, 80])
      o.write([0xB0, 5, 5])
      expect { o.write([0xC0, 1]) }.to raise_error(MB::Sound::MIDI::Bridge::Refused)
      wait_until!('2 messages', poll: 0.002) { @host.counts[:in] == 2 }
      stop_bridge
      src = MB::Sound::MIDI::EventLogSource.new(path)
      expect(src.header.dig('bridge', 'version')).to eq(1)
      events = src.read(0, 10)
      expect(events.map(&:bytes).map(&:bytes)).to eq([[0xB0, 7, 9], [0x90, 64, 80]])
      expect(events[1].time - events[0].time).to be_within(0.015).of(0.03)
      lines = File.readlines(path).map { |l| JSON.parse(l) }
      expect(lines.map { |h| h['sent'] }.compact).to eq(['B0 05 05', 'C0 01'])
      expect(lines.find { |h| h['bridge'] == 'refused' }['class']).to eq('program')
    end
  end
end
