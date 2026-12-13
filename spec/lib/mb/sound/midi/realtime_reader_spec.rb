RSpec.describe(MB::Sound::MIDI::RealtimeReader) do
  it 'plays a MIDI file in real time, then returns nil' do
    reader = MB::Sound::MIDI::RealtimeReader.new('spec/test_data/poly_pressure.mid')
    expect(reader.file?).to eq(true)

    events = []
    start = MB::U.clock_now
    while (batch = reader.read)
      expect(batch).not_to be_empty
      events.concat(batch)
    end

    expected = MB::Sound::MIDI::FileSource.new('spec/test_data/poly_pressure.mid').events
    expect(events).to eq(expected)
    expect(MB::U.clock_now - start).to be >= expected.last.time.to_f
    expect(reader.read).to eq(nil)
  end

  it 'returns an empty Array with wait: false before events are due' do
    reader = MB::Sound::MIDI::RealtimeReader.new('spec/test_data/c2_sustain.mid')
    first = reader.source.events.first.time
    skip 'the first event is at 0' if first == 0
    expect(reader.read(wait: false)).to eq([])
  end

  context 'with a JACK server' do
    before(:context) { @jack_error = JackDummy.start }
    after(:context) { JackDummy.stop }
    before(:each) { skip @jack_error if @jack_error }

    around(:each) do |example|
      old = ENV['MIDI_API']
      ENV['MIDI_API'] = 'jack'
      example.run
    ensure
      ENV['MIDI_API'] = old
    end

    it 'reads live MIDI from a source by name, leaving out realtime messages' do
      keyboard = MB::Sound::FastMIDI::Output.new(:jack, 'mbspec_rtkeys', nil, 'out')
      reader = nil
      # (the line promises Ctrl-C quits only where it does: inside
      # MB::Sound::CtrlC.quits, as the bin/midi scripts read; midi-ctrl-c-1)
      expect { MB::Sound::CtrlC.quits { reader = MB::Sound::MIDI::RealtimeReader.new('mbspec_rtkeys') } }.to output(/\AReading live MIDI from mbspec_rtkeys:out \(JACK; Ctrl-C quits\)\n\z/).to_stdout
      expect(MB::Sound::MIDI::Input.reading_text('mbspec_rtkeys:out', api: :jack)).to eq('Reading live MIDI from mbspec_rtkeys:out (JACK)')
      expect(MB::Sound::MIDI::Input.reading_text(nil)).to eq('Reading live MIDI')
      expect(reader.file?).to eq(false)
      expect(reader.read(wait: false)).to eq([])

      sleep 0.05
      [[0xf8], [0x90, 60, 100], [0xb0, 1, 64]].each { |m| keyboard.send_bytes(m.pack('C*')) }

      events = []
      deadline = MB::U.clock_now + 2
      while events.length < 2 && MB::U.clock_now < deadline
        events.concat(reader.read(wait: false))
        sleep 0.005
      end

      expect(events.map(&:type)).to eq([:note_on, :cc])
      expect(events.map(&:raw)).to eq([100, 64])
    ensure
      reader&.close
      keyboard&.close
      MB::Sound::Jack.close
    end

    # (midi-params-1: the viewer tools stamped a read's messages together
    # with :asap timing; :exact keeps each message's own JACK frame)
    it "keeps each live message's own time: messages sent 37 frames apart read 37 frames apart" do
      old_timing = ENV.delete('MIDI_TIMING')
      out = MB::Sound::MIDI::Output.new(port_name: 'mbspec_spacing', api: :jack)
      reader = nil
      expect { reader = MB::Sound::MIDI::RealtimeReader.new('mbspec_spacing') }.to output(/Reading live MIDI from .*mbspec_spacing/).to_stdout
      expect(reader.source.timing).to eq(:exact)
      rate = MB::Sound::Jack.info[:sample_rate]
      period = MB::Sound::Jack.info[:buffer_size]

      # (three messages in two periods: two together, one 37 frames later,
      # straddling a period boundary)
      wait_until!('the output connected to the reader', timeout: 2) { out.connections.any? { |c| c != out.port } }
      start = MB::Sound::FastAudio.jack_frame_time + 4 * period - 20
      out.write_at(start, 0xb0, 99, 1)
      out.write_at(start, 0xb0, 98, 23)
      out.write_at(start + 37, 0xb0, 6, 64)

      events = []
      deadline = MB::U.clock_now + 2
      while events.length < 3 && MB::U.clock_now < deadline
        events.concat(reader.read(wait: false))
        sleep 0.002
      end
      cc = events.select { |e| e.type == :cc }
      expect(cc.map(&:note)).to eq([99, 98, 6])
      expect(cc[1].time - cc[0].time).to eq(0)
      expect(cc[2].time - cc[0].time).to eq(Rational(37, rate))
    ensure
      reader&.close
      out&.close
      MB::Sound::Jack.close
      old_timing ? ENV['MIDI_TIMING'] = old_timing : ENV.delete('MIDI_TIMING')
    end
  end
end
