require 'shellwords'

# Real MIDI messages through a private JACK server with the dummy driver
# (see spec/support/jack_dummy.rb); the container has no ALSA sequencer.
RSpec.describe('MB::Sound::FastMIDI', :aggregate_failures) do
  it 'loads when the GC runs at every allocation' do
    so = File.expand_path('../../../../lib/mb/sound/fast_midi.so', __dir__)
    code = 'require "bundler/setup"; GC.stress = true; require ARGV[0]; GC.stress = false; p MB::Sound::FastMIDI.respond_to?(:input_ports)'
    out = `ruby -e #{code.shellescape} #{so.shellescape} 2>&1`

    expect($?).to be_success, out
    expect(out.lines.last.to_s.strip).to eq('true'), out
  end

  it 'is RtMidi 6.0.0' do
    expect(MB::Sound::FastMIDI::RTMIDI_VERSION).to eq('6.0.0')
  end

  it 'lists its compiled APIs' do
    apis = MB::Sound::FastMIDI.compiled_apis
    if RUBY_PLATFORM =~ /darwin/
      expect(apis).to include(:core)
    else
      expect(apis).to include(:alsa)
    end
  end

  it 'raises for APIs that are not compiled in' do
    expect { MB::Sound::FastMIDI.input_ports(:winmm, 'x') }.to raise_error(ArgumentError, /not compiled in/)
  end

  context 'with a JACK server' do
    before(:context) { @jack_error = JackDummy.start }
    after(:context) { JackDummy.stop }
    before(:each) { skip @jack_error if @jack_error }

    let(:output) { @output = MB::Sound::FastMIDI::Output.new(:jack, 'mbspec_sender', nil, 'out') }
    after(:each) { @output&.close }

    def open_input(name = 'mbspec_receiver')
      index = MB::Sound::FastMIDI.input_ports(:jack, 'list').index('mbspec_sender:out')
      MB::Sound::FastMIDI::Input.new(:jack, name, index, 'midi_in', 100)
    end

    def wait_for(input, count)
      messages = []
      deadline = MB::U.clock_now + 2
      while messages.length < count && MB::U.clock_now < deadline
        messages.concat(input.read)
        sleep 0.005
      end
      messages
    end

    # Sends a probe until it arrives, so the JACK connection is live (under
    # load it can take longer than a fixed sleep; messages sent earlier are
    # lost), then drops anything still queued.
    def wait_for_connection(input)
      deadline = MB::U.clock_now + 5
      until MB::U.clock_now > deadline
        output.send_bytes([0x80, 0, 0].pack('C*'))
        sleep 0.02
        break unless input.read.empty?
      end
      sleep 0.05
      input.read
    end

    it 'wakes a waiting reader through its pipe instead of a poll, with the deltas RtMidi gives, and counts what its queue drops' do
      output
      input = open_input
      wait_for_connection(input)
      io = IO.for_fd(input.wake_fd, autoclose: false)
      expect(io.wait_readable(0.05)).to be_nil # (idle: nothing to wake for)
      t1 = MB::U.clock_now
      output.send_bytes([0x90, 60, 1].pack('C*'))
      expect(io.wait_readable(2)).not_to be_nil
      first = input.read
      expect(first.map(&:last)).to eq([[0x90, 60, 1].pack('C*')])
      expect(io.wait_readable(0.05)).to be_nil # (emptied by the read)
      t2 = MB::U.clock_now
      output.send_bytes([0x80, 60, 0].pack('C*'))
      expect(io.wait_readable(2)).not_to be_nil
      second = input.read
      # (RtMidi's delta: seconds since the previous message, as its queue gave it)
      expect(second.first[0]).to be_within(0.05).of(t2 - t1)

      # (a flood past the queue: 100 messages of 64 bytes and one longest)
      sent = 2000
      sent.times { |i| output.send_bytes([0xB0, 7, i & 127].pack('C*')) }
      got = 0
      deadline = MB::U.clock_now + 3
      while MB::U.clock_now < deadline
        n = input.read.length
        got += n
        break if got + input.dropped >= sent
        io.wait_readable(0.2)
      end
      expect(got + input.dropped).to eq(sent)
    ensure
      input&.close
    end

    it 'reads into a reused list, and an idle read allocates nothing' do
      output
      input = open_input
      wait_for_connection(input)
      expect(input.read).to be_frozen.and(eq([]))
      expect(input.read).to equal(input.read)
      list = []
      expect(input.read_into(list)).to eq(0)
      output.send_bytes([0x90, 60, 1].pack('C*'))
      output.send_bytes([0xb0, 7, 2].pack('C*'))
      seen = []
      deadline = MB::U.clock_now + 2
      while seen.length < 2 && MB::U.clock_now < deadline
        input.read_into(list).times { |i| seen << list[i].map(&:dup) } # (copies: the list is reused)
        sleep 0.005
      end
      expect(seen.map(&:last)).to eq([[0x90, 60, 1].pack('C*'), [0xb0, 7, 2].pack('C*')])
      expect(seen.map(&:first)).to all(be_a(Float))
      ids = list.map { |_, b| b.object_id }
      output.send_bytes([0x80, 60, 0].pack('C*'))
      m = 0
      deadline = MB::U.clock_now + 2
      m = input.read_into(list) while m.zero? && MB::U.clock_now < deadline && sleep(0.005)
      expect(list[0][1]).to eq([0x80, 60, 0].pack('C*'))
      expect(list[0][1].object_id).to eq(ids[0])
      a = GC.stat(:total_allocated_objects)
      10.times { input.read_into(list) }
      expect(GC.stat(:total_allocated_objects) - a).to be <= 1
    ensure
      input&.close
    end

    it 'receives exactly the messages sent' do
      output
      input = open_input
      expect(input.api).to eq(:jack)
      expect(input.ports).to include('mbspec_sender:out')
      wait_for_connection(input)

      sent = [[0x90, 60, 100], [0xb0, 1, 64], [0xe0, 0, 0x40], [0x80, 60, 0]]
      sent.each { |m| output.send_bytes(m.pack('C*')) }

      messages = wait_for(input, 4)
      expect(messages.map { |_, b| b.bytes }).to eq(sent)
      expect(messages.map(&:first)).to all(be >= 0)
      expect(input.read).to eq([])
    ensure
      input&.close
    end

    # midi-clock-flood-1: timing messages (MIDI time code, clock, tick,
    # active sensing) are dropped in the callback unless kept, their
    # deltas carried into the next message kept
    it 'drops timing messages by default, counting them, and keeps the time between the messages kept' do
      output
      drop = open_input
      keep = open_input('mbspec_receiver_rt')
      keep.timing = true
      expect([drop.timing?, keep.timing?]).to eq([false, true])
      [drop, keep].each { |i| wait_for_connection(i) }
      sleep 0.05
      [drop, keep].each(&:read) # (the second input's connection probes)
      mixed = [[0xF8], [0x90, 60, 100], [0xF8], [0xFE], [0xF1, 0x21], [0xF9], [0xFA], [0xF8], [0xB0, 1, 64], [0xFC], [0x80, 60, 0], [0xF8]]
      kept = mixed.reject { |m| MB::Sound::MIDI::Input.timing_message?(m) }
      mixed.each { |m| output.send_bytes(m.pack('C*')); sleep 0.004 }
      all = wait_for(keep, mixed.length)
      got = wait_for(drop, kept.length)
      expect(all.map { |_, b| b.bytes }).to eq(mixed)
      expect(got.map { |_, b| b.bytes }).to eq(kept)
      expect(drop.timing_dropped).to eq(mixed.length - kept.length)
      expect(keep.timing_dropped).to eq(0)

      # Each kept message is as far after the first as it was with the
      # timing messages between them (their deltas add up; the two
      # inputs are separate clients stamping their own arrivals, measured
      # up to 22 us apart, while a lost delta would be 4 ms)
      times = ->(list) { list.each_with_object([0.0]) { |(d, _), acc| acc << acc.last + d }.drop(1) }
      full = times.(all).zip(all).reject { |_, (_, b)| MB::Sound::MIDI::Input.timing_message?(b) }.map(&:first)
      mine = times.(got)
      expect(mine.zip(full).map { |a, b| ((a - mine[0]) - (b - full[0])).abs }.max).to be < 0.001
      expect(mine.last - mine.first).to be > 0.02
    ensure
      drop&.close
      keep&.close
    end

    it 'receives SysEx' do
      output
      input = open_input
      sleep 0.05
      sysex = [0xf0, 0x7d, 1, 2, 3, 0xf7]
      output.send_bytes(sysex.pack('C*'))
      expect(wait_for(input, 1).map { |_, b| b.bytes }).to eq([sysex])
    ensure
      input&.close
    end

    it 'drops and counts messages longer than its longest message, and reads the next ones' do
      output
      index = MB::Sound::FastMIDI.input_ports(:jack, 'list').index('mbspec_sender:out')
      input = MB::Sound::FastMIDI::Input.new(:jack, 'mbspec_receiver', index, 'midi_in', 100, 64)
      expect(input.max_message).to eq(64)
      wait_for_connection(input)

      long = ([0xf0, 0x7d] + Array.new(200) { |i| i % 128 } + [0xf7]).pack('C*')
      short = [0xf0, 0x7d, 1, 2, 3, 0xf7].pack('C*')
      output.send_bytes(long)
      output.send_bytes(short)
      output.send_bytes([0x90, 60, 100].pack('C*'))

      expect(wait_for(input, 2).map(&:last)).to eq([short, [0x90, 60, 100].pack('C*')])
      expect(input.dropped).to eq(1)
    ensure
      input&.close
    end

    it 'checks the longest message size' do
      expect { MB::Sound::FastMIDI::Input.new(:jack, 'mbspec_receiver', nil, 'midi_in', 100, 0) }.to raise_error(ArgumentError, /1 to/)
      expect { MB::Sound::FastMIDI::Input.new(:jack, 'mbspec_receiver', nil, 'midi_in', 100, 1 << 30) }.to raise_error(ArgumentError, /1 to/)
      input = MB::Sound::FastMIDI::Input.new(:jack, 'mbspec_receiver', nil, 'midi_in', 100)
      expect(input.max_message).to eq(65536)
      expect(input.dropped).to eq(0)
    ensure
      input&.close
    end

    it 'creates virtual input ports' do
      input = MB::Sound::FastMIDI::Input.new(:jack, 'mbspec_virtual', nil, 'virtual_in', 100)
      expect(input.closed?).to eq(false)
      input.close
      input.close
      expect(input.closed?).to eq(true)
      expect { input.read }.to raise_error(IOError, /closed/)
    end

    it 'refuses to read in a forked child' do
      input = open_input
      rd, wr = IO.pipe
      pid = fork do
        rd.close
        begin
          input.read
          wr.write('read')
        rescue IOError => e
          wr.write(e.message)
        end
        wr.close
        exit!(0)
      end
      wr.close
      Process.wait(pid)
      expect(rd.read).to match(/another process/)
    ensure
      input&.close
    end
  end
end
