# Timing messages dropped in the C MIDI inputs (midi-clock-flood-1; see
# mb_midi_timing_message in ext/mb/sound/include/mb_midi_read.h and
# MB::Sound::MIDI::Input): FastAudio::JackMIDIInput#timing = false and
# FastMIDI::Input (dropping by default) never queue MIDI time code, clock,
# tick, or active sensing, count what they dropped, and keep everything
# else, its times unchanged; MIDI::Input drops them unless realtime: true.
# (RtMidi's input: spec/ext/mb/sound/fast_midi_spec.rb.)
RSpec.describe('timing messages at the C MIDI inputs', :aggregate_failures) do
  let(:fa) { MB::Sound::FastAudio }
  let(:client) { "mbspec_timing#{rand(1 << 20)}" }

  it 'agrees with its Ruby mirror on every status byte' do
    (0x80..0xFF).each do |s|
      msg = [s, 1, 2].pack('C*')
      expect(MB::Sound::FastMIDI.timing_message?(msg)).to eq(MB::Sound::MIDI::Input.timing_message?(msg)), format('status 0x%02X', s)
      expect(MB::Sound::MIDI::Input.timing_message?([s])).to eq(MB::Sound::MIDI::Input.timing_message?(msg))
    end
    expect(MB::Sound::FastMIDI.timing_message?('')).to eq(false)
    expect((0x80..0xFF).select { |s| MB::Sound::MIDI::Input.timing_message?([s]) }).to eq(MB::Sound::MIDI::Input::TIMING_STATUSES)
  end

  context 'on JACK' do
    before(:context) { @jack_error = JackDummy.start }
    after(:context) { JackDummy.stop }
    before(:each) { skip @jack_error if @jack_error }

    before(:each) { @opened = [] }
    after(:each) do
      @opened.each(&:close)
      fa.jack_close
    end

    def read_until(input, count, seconds = 3)
      events = []
      deadline = MB::U.clock_now + seconds
      while events.length < count && MB::U.clock_now < deadline
        got = input.respond_to?(:read_raw) ? input.read_raw : input.read(false)
        events.concat(got.map { |t, b| [t, b.dup] })
        sleep 0.005
      end
      events
    end

    # Messages between the ones kept: the timing messages (but tick, 0xF9,
    # which JACK's timed output doesn't carry), and the transport ones
    # that pass
    MIXED = [[0xF8], [0x90, 60, 100], [0xF8], [0xFE], [0xF1, 0x21], [0xFA], [0xF8], [0xB0, 1, 64], [0xFC], [0x80, 60, 0], [0xF8]].freeze
    KEPT = MIXED.reject { |m| MB::Sound::MIDI::Input.timing_message?(m) }

    it 'drops them on JACK\'s thread when told to, keeping the rest on their frames' do
      out = fa::JackMIDIOutput.new(client, 'midi_out', 65536).tap { |m| @opened << m }
      keep = fa::JackMIDIInput.new(client, 'midi_in', 65536).tap { |m| @opened << m }
      drop = fa::JackMIDIInput.new(client, 'midi_in_2', 65536).tap { |m| @opened << m }
      expect(keep.timing?).to eq(true) # (the C class keeps everything unless told)
      drop.timing = false
      expect(drop.timing?).to eq(false)
      expect(fa.jack_connect("#{client}:midi_out", "#{client}:midi_in")).to eq(true)
      expect(fa.jack_connect("#{client}:midi_out", "#{client}:midi_in_2")).to eq(true)

      base = (fa.jack_frame_time + 4096) & 0xffff_ffff
      MIXED.each_with_index { |m, i| out.write_at((base + 37 * i) & 0xffff_ffff, *m, *Array.new(3 - m.length, 0)) }
      all = read_until(keep, MIXED.length)
      kept = read_until(drop, KEPT.length)
      sleep 0.05
      kept.concat(drop.read(false))
      expect(all.map { |_, b| b.bytes }).to eq(MIXED)
      expect(kept.map { |_, b| b.bytes }).to eq(KEPT)
      expect(kept.map(&:first)).to eq(all.reject { |_, b| MB::Sound::MIDI::Input.timing_message?(b) }.map(&:first))
      expect(drop.stats).to include(messages: KEPT.length, timing: MIXED.length - KEPT.length, dropped: 0)
    end

    it 'keeps a reader asleep through a flood of nothing but clock' do
      out = fa::JackMIDIOutput.new(client, 'midi_out', 65536).tap { |m| @opened << m }
      drop = fa::JackMIDIInput.new(client, 'midi_in', 65536).tap { |m| @opened << m }
      drop.timing = false
      expect(fa.jack_connect("#{client}:midi_out", "#{client}:midi_in")).to eq(true)
      io = IO.for_fd(drop.wake_fd, autoclose: false)
      sleep 0.05
      base = (fa.jack_frame_time + 2048) & 0xffff_ffff
      200.times { |i| out.write_at((base + i) & 0xffff_ffff, 0xF8, 0, 0) }
      deadline = MB::U.clock_now + 1
      sleep 0.01 until drop.stats[:timing] >= 200 || MB::U.clock_now > deadline
      expect(drop.stats[:timing]).to eq(200)
      expect(IO.select([io], nil, nil, 0)).to be_nil
      expect(drop.read(false)).to eq([])
    end

    it 'drops them in MIDI::Input unless realtime: true keeps them' do
      sender = fa::JackMIDIOutput.new(client, 'midi_out', 65536).tap { |m| @opened << m }
      inputs = [false, true].map { |rt|
        MB::Sound::MIDI::Input.new(api: :jack, port_name: rt ? 'rt_in' : 'plain_in', from_env: false, realtime: rt).tap { |i| @opened << i }
      }
      expect(inputs.map(&:realtime?)).to eq([false, true])
      inputs.each { |i| expect(fa.jack_connect("#{client}:midi_out", i.port)).to eq(true) }
      base = (fa.jack_frame_time + 4096) & 0xffff_ffff
      MIXED.each_with_index { |m, i| sender.write_at((base + 11 * i) & 0xffff_ffff, *m, *Array.new(3 - m.length, 0)) }
      plain = read_until(inputs[0], KEPT.length)
      rt = read_until(inputs[1], MIXED.length)
      expect(plain.map { |_, b| b.bytes }).to eq(KEPT)
      expect(rt.map { |_, b| b.bytes }).to eq(MIXED)
      expect(inputs[0].timing_dropped).to eq(MIXED.length - KEPT.length)
      expect(inputs[1].timing_dropped).to eq(0)
    end
  end
end
