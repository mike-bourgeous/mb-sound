require 'open3'
require_relative '../../support/fake_surface'

# bin/midi/midi_bridge.rb as real processes: the host and the hub, with a
# pretend surface (spec/support/fake_surface.rb) on the JACK dummy as the
# device and this process as a client of the hub.
RSpec.describe('bin/midi/midi_bridge.rb') do
  let(:script) { File.expand_path('../../../bin/midi/midi_bridge.rb', __dir__) }
  let(:sysex) { File.expand_path('../../../bin/midi/sysex.rb', __dir__) }
  let(:root) { File.expand_path('../../..', __dir__) }

  it 'prints its help with the rules and the container line' do
    text, status = fork_script(script, '--help')
    expect(status).to be_success
    expect(text).to include('-- podman exec -i -w /mb-sound CONTAINER bin/midi/midi_bridge.rb --hub', 'firmware messages', '--allow')
  end

  it 'refuses what it cannot do, before anything opens' do
    text, status = fork_script(script, '--allow', 'everything', 'x')
    expect([text, status.exitstatus]).to match([/no flag that allows everything/, 1])
    text, status = fork_script(script, '--allow', 'stor', 'x')
    expect(text).to match(/--allow stor: no such flag .*did you mean store\?/)
    expect(status.exitstatus).to eq(1)
    expect(fork_script(script).first).to include("give part of the device's MIDI port name")
    expect(fork_script(script, '--hub', 'x').first).to include('--hub takes no PORT')
    expect(fork_script(script, '--container', 'c', 'x', '--', 'cat').first).to include('--container or a COMMAND after --, not both')
  end

  context 'with a JACK server' do
    before(:context) { @jack_error = JackDummy.start(period: 64) }
    after(:context) { JackDummy.stop }
    around(:each) do |ex|
      saved = %w[MIDI_API JACK_CLIENT_NAME MIDI_DEVICE].to_h { |k| [k, ENV.delete(k)] }
      ENV['JACK_CLIENT_NAME'] = 'mbspec_bridgebin'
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
      stop_host
      @surface&.close
      MB::Sound::Jack.close
    end

    # Starts the host (a process) with +args+, its COMMAND the hub (a
    # process); waits for the hub's socket.
    def start_host(*args)
      @host_out = +''
      @host_io = IO.popen([script, '--api', 'jack', *args, 'mbspec_surface', '--', script, '--hub'], err: [:child, :out], chdir: root)
      deadline = MB::U.clock_now + 30
      until MB::Sound::MIDI::Bridge.any? || MB::U.clock_now > deadline
        read_host
        sleep 0.02
      end
      expect(MB::Sound::MIDI::Bridge.any?).to eq(true), @host_out
    end

    def read_host
      chunk = @host_io.read_nonblock(65_536, exception: false)
      @host_out << chunk if chunk.is_a?(String)
    end

    # Ctrl-C on the host; returns its output and status.
    def stop_host
      return unless @host_io

      Process.kill('INT', @host_io.pid)
      @host_out << @host_io.read.to_s
      @host_io.close
      status = $?
      @host_io = nil
      [@host_out, status]
    end

    it 'bridges the device between processes, refuses what the rules refuse, and ends both halves on Ctrl-C' do
      start_host('--allow', 'upload')
      input = MB::Sound::MIDI::Input.new(connect: 'mbspec_surface', api: :bridge).tap { |i| @opened << i }
      output = MB::Sound::MIDI::Output.new(connect: 'mbspec_surface', api: :bridge, same_key: :raw).tap { |o| @opened << o }
      @surface.send_cc(81, 5)
      got = []
      deadline = MB::U.clock_now + 5
      got.concat(input.read_raw) while got.empty? && MB::U.clock_now < deadline && sleep(0.002)
      expect(got.map { |_, m| m.bytes }).to eq([[0xB0, 81, 5]])
      output.write([0xB0, 82, 6])
      output.write(MB::Sound::BControl.line_bytes('$rev F1', index: 0))
      expect { output.write(MB::Sound::BControl.line_bytes('$store 1', index: 1)) }
        .to raise_error(MB::Sound::MIDI::Bridge::Refused, 'refused by the bridge: storing into memory needs --allow upload,store on the host')
      expect(@surface.wait_for(2).map(&:last)).to eq([[0xB0, 82, 6], MB::Sound::BControl.line_bytes('$rev F1', index: 0)])

      text, status = stop_host
      expect(status.exitstatus).to eq(0), text
      expect(text).not_to match(/Interrupt|\.rb:\d+:in /)
      expect(text).to include('(Ctrl-C stops)', 'midi bridge: refused (store): storing into memory needs --allow upload,store on the host',
                              'midi bridge hub: ended (the host ended: the host stopped (Ctrl-C))', 'midi bridge: ended: the host stopped (Ctrl-C)',
                              'to it: 2 sent, 1 refused', 'store: 1 (')
      expect(MB::Sound::MIDI::Bridge.any?).to eq(false)
      expect(Dir.children(MB::Sound::MIDI::Bridge.dir)).to eq([])
      expect { output.write([0xB0, 1, 1]) }.to raise_error(MB::Sound::MIDI::Bridge::Closed)
      expect { input.read_raw }.to output(/the host ended/).to_stderr
    end

    it "fails sysex.rb's send loudly when the host refuses a line, with the host's reason" do
      start_host('--allow', 'upload')
      bcl = tmp_path('preset.bcl')
      File.write(bcl, ['$rev F1', '$preset', "  .name 'synthetic bridge preset '", '$fader 1', '  .easypar CC 1 81 0 127 absolute', '$end'].join("\n") + "\n")
      text, status = Open3.capture2e({ 'MIDI_API' => nil, 'JACK_CLIENT_NAME' => nil }, sysex, 'send', '--api', 'bridge', '--to', 'mbspec_surface', '--store', '3', bcl, chdir: root)
      expect(status.exitstatus).to eq(1), text
      expect(text).to match(%r{sysex: failed after 5 of 7 messages to bridge:mbspec_bridgebin:mbspec_surface_in: refused by the bridge: storing into memory needs --allow upload,store on the host})
      expect(@surface.received.length).to eq(5)
    end
  end
end
