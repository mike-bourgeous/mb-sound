RSpec.describe(MB::Sound::MIDI::Output, :aggregate_failures) do
  around(:each) do |ex|
    saved = %w[MIDI_API MIDI_DEVICE JACK_CLIENT_NAME].to_h { |k| [k, ENV.delete(k)] }
    ex.run
  ensure
    saved.each { |k, v| v ? ENV[k] = v : ENV.delete(k) }
  end

  context 'with a JACK server' do
    before(:context) { @jack_error = JackDummy.start }
    after(:context) { JackDummy.stop }
    before(:each) do
      skip @jack_error if @jack_error
      ENV['MIDI_API'] = 'jack'
      @ports = []
    end
    after(:each) do
      @ports.each(&:close)
      MB::Sound::Jack.close
    end

    def track(port)
      @ports << port
      port
    end

    # Reads until +count+ messages arrive
    def wait_for(input, count)
      events = []
      deadline = MB::U.clock_now + 2
      while events.length < count && MB::U.clock_now < deadline
        events.concat(input.read_raw)
        sleep 0.005
      end
      events.map { |_, b| b.bytes }
    end

    it 'reports long messages JACK dropped because they no longer fit a cycle, once per batch' do
      ENV['JACK_CLIENT_NAME'] = 'mbspec_drops'
      input = track(MB::Sound::MIDI::Input.new)
      out = track(MB::Sound::MIDI::Output.new(connect: 'mbspec_drops:midi_in'))
      out.write([0xb0, 1, 1])
      expect(wait_for(input, 1).length).to eq(1)
      out.instance_variable_get(:@output).cap_message(1000) # (as if the period shrank)
      out.write([0xf0, *Array.new(1998, 1), 0xf7])
      out.write([0x90, 60, 100])
      expect(wait_for(input, 1)).to eq([[0x90, 60, 100]])
      expect { expect(out.stats[:too_large]).to eq(1) }.to output(/MIDI out .*: dropped 1 long message larger than the JACK port takes in one cycle now/).to_stderr
      expect { out.stats }.not_to output.to_stderr
      expect(out.report_drops).to eq(0)
    end

    it 'connects to a destination by part of its name and sends Arrays, Strings, and Events' do
      ENV['JACK_CLIENT_NAME'] = 'mbspec_synth'
      input = track(MB::Sound::MIDI::Input.new) # mbspec_synth:midi_in on the shared client

      expect(MB::Sound::MIDI::Output.ports).to include('mbspec_synth:midi_in')
      out = track(MB::Sound::MIDI::Output.new(connect: 'SYNTH:midi_in'))
      expect(out.connected_to).to eq('mbspec_synth:midi_in')
      expect(out.port).to eq('mbspec_synth:midi_out')
      expect(out.connections).to eq(['mbspec_synth:midi_in'])
      expect(out.api).to eq(:jack)

      out.write([0x90, 62, 80])
      out << "\x80\x3e\x00".b
      out << MB::Sound::D4.to_midi(velocity: 90, channel: 2)
      expect(wait_for(input, 3)).to eq([[0x90, 62, 80], [0x80, 62, 0], [0x91, 62, 90]])
      expect { out << MB::Sound::MIDI::Event.new(type: :choke, note: 60) }.to raise_error(ArgumentError, /bytes/)
    end

    it 'sends what is still queued before closing when drained (midi-events-1: a forwarded file lost its last events)' do
      ENV['JACK_CLIENT_NAME'] = 'mbspec_drain'
      input = track(MB::Sound::MIDI::Input.new)
      out = MB::Sound::MIDI::Output.new(connect: 'mbspec_drain:midi_in', same_key: :raw)
      40.times { |i| out.write([0xB0, 7, i]) }
      expect(out.drain).to eq(true)
      expect(out.stats).to include(queued: 0, messages: 40)
      expect(wait_for(input, 40).map(&:last)).to eq((0...40).to_a)
      out.close
      expect(out.drain).to eq(true) # (closed: nothing to wait for)
    end

    it "states JACK's clock, and waits for timed messages written before a plain one (surface-jack-timed)" do
      ENV['JACK_CLIENT_NAME'] = 'mbspec_timedwait'
      input = track(MB::Sound::MIDI::Input.new)
      out = track(MB::Sound::MIDI::Output.new(connect: 'mbspec_timedwait:midi_in', same_key: :raw))
      expect(out.frame_rate).to eq(48_000)
      expect(out.period).to eq(JackDummy.period)
      expect(out.frame_time).to be_a(Integer)
      expect(out.wait_timed).to eq(true) # (none queued)

      # (a value two periods ahead, then a plain message: without the wait
      # the plain one leaves first, at the start of the next cycle)
      out.write_at((out.frame_time + 2 * out.period) & 0xffff_ffff, 0xB0, 7, 1)
      expect(out.wait_timed(timeout: 2)).to eq(true)
      out.write([0xB0, 7, 2])
      expect(wait_for(input, 2)).to eq([[0xB0, 7, 1], [0xB0, 7, 2]])

      # (a value queued far ahead: the wait gives up at its timeout)
      out.write_at((out.frame_time + 48_000) & 0xffff_ffff, 0xB0, 7, 3)
      expect(out.wait_timed(timeout: 0.05)).to eq(false)
    end

    it 'sends from a midi_out port on the script-named JACK client' do
      ENV['JACK_CLIENT_NAME'] = 'mbspec_seq'
      out = track(MB::Sound::MIDI::Output.new)
      expect(out.connections).to eq(['mbspec_seq:midi_out'])

      input = track(MB::Sound::MIDI::Input.new(connect: 'mbspec_seq:midi_out'))
      expect(input.connections).to eq(['mbspec_seq:midi_out'])
      expect(out.connections).to eq(['mbspec_seq:midi_in'])
      out.write([0xb0, 74, 33])
      expect(wait_for(input, 1)).to eq([[0xb0, 74, 33]])
    end

    it 'lists the destinations when none match' do
      expect { MB::Sound::MIDI::Output.new(connect: 'Prophet') }.to raise_error(ArgumentError, /No MIDI destination matches "Prophet"/)
    end

    it 'can be closed twice, and raises IOError when written after closing' do
      out = MB::Sound::MIDI::Output.new
      out.close
      out.close
      expect(out.closed?).to eq(true)
      expect(out.to_s).to include('closed')
      expect { out.write([0x90, 60, 1]) }.to raise_error(IOError, /closed/)
    end
  end
end
