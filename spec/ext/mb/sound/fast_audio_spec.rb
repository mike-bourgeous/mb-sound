require 'shellwords'
require_relative '../../../support/device_capture'

# These use miniaudio's null backend: a timer-driven device thread that runs
# the real callback path at the real rate without hardware.
RSpec.describe('MB::Sound::FastAudio', :aggregate_failures) do
  include DeviceCapture

  let(:rate) { 48000 }

  describe '.boost_thread_priority' do
    it 'raises a thread to user-interactive QoS on macOS, and does nothing elsewhere without arguments' do
      result = Thread.new { MB::Sound::FastAudio.boost_thread_priority }.value
      expect(result).to eq(RUBY_PLATFORM.include?('darwin') ? 'QoS user-interactive' : 'normal (nothing tried)')
    end

    it 'checks its arguments' do
      expect { MB::Sound::FastAudio.boost_thread_priority(100) }.to raise_error(ArgumentError, /rt_priority/)
      expect { MB::Sound::FastAudio.boost_thread_priority(0, -21) }.to raise_error(ArgumentError, /nice/)
      expect { MB::Sound::FastAudio.boost_thread_priority(0, 0, -0.001) }.to raise_error(ArgumentError, /period/)
      expect { MB::Sound::FastAudio.boost_thread_priority(0, 0, 1.5) }.to raise_error(ArgumentError, /period/)
      expect { MB::Sound::FastAudio.boost_thread_priority(0, 0, Float::NAN) }.to raise_error(ArgumentError, /period/)
    end

    it 'ignores the time-constraint period on Linux' do
      skip 'Linux only' unless RUBY_PLATFORM.include?('linux')

      expect(Thread.new { MB::Sound::FastAudio.boost_thread_priority(0, 0, 0.005) }.value).to eq('normal (nothing tried)')
    end

    it "puts a macOS thread in the time-constraint policy for a period, and threads it starts don't inherit it" do
      skip 'macOS only' unless RUBY_PLATFORM.include?('darwin')

      got, sched, child = Thread.new {
        g = MB::Sound::FastAudio.boost_thread_priority(0, 0, 256 / 48000.0)
        [g, MB::Sound::FastAudio.thread_scheduling, Thread.new { MB::Sound::FastAudio.thread_scheduling }.value]
      }.value
      expect(got).to eq('time-constraint (period 5.33 ms, computation 2.67 ms, constraint 5.33 ms)')
      expect(sched[0]).to eq(:time_constraint)
      expect(sched[1]).to be_within(2).of(5333)
      expect(child[0]).to eq(:qos)
    end

    it 'gives a Linux thread SCHED_FIFO with SCHED_RESET_ON_FORK where permitted, else says why' do
      skip 'Linux only' unless RUBY_PLATFORM.include?('linux')

      got, sched, child = Thread.new {
        g = MB::Sound::FastAudio.boost_thread_priority(1, 0)
        [g, MB::Sound::FastAudio.thread_scheduling, Thread.new { MB::Sound::FastAudio.thread_scheduling }.value]
      }.value
      if got == 'SCHED_FIFO 1'
        expect(sched).to eq([:fifo, 1])
        expect(child[0]).to eq(:other) # (threads it starts don't inherit realtime)
      else
        expect(got).to match(/\Anormal \(SCHED_FIFO 1: .+\)\z/)
        expect(sched[0]).to eq(:other)
      end
    end
  end

  describe '.thread_scheduling' do
    it "reads the calling thread's policy and nice value on Linux, its QoS class on macOS" do
      if RUBY_PLATFORM.include?('darwin')
        expect(MB::Sound::FastAudio.thread_scheduling[0]).to eq(:qos)
      else
        expect(MB::Sound::FastAudio.thread_scheduling).to eq([:other, Process.getpriority(Process::PRIO_PROCESS, 0)])
      end
    end
  end

  # Opens a null-backend playback device, closed after the example.
  # +quality+ is a libsamplerate converter (2 = fastest sinc; -1 = run at the
  # device's rate instead of resampling).
  def playback(in_channels: 2, out_channels: 2, queue: 4096, capture: 0, sample_rate: rate, device_rate: 0, quality: 2, max_queue: 0)
    MB::Sound::FastAudio::Playback.new(
      [:null], -1, 'mb-sound-spec', in_channels, out_channels, sample_rate, device_rate, 0, queue, capture, quality, false, max_queue
    ).tap { |p|
      @playbacks << p
      remember_capture(p, capture)
    }
  end

  # The captured frames as an Array of per-channel SFloats, starting at the
  # first nonzero sample (the null device plays silence before the first
  # write; wait for the frames an example reads with #wait_for_played, see
  # spec/support/device_capture.rb).
  def captured(pb)
    x, start = capture_and_start(pb)
    raise 'Nothing was played' if start.nil?
    frames = x.reshape(true, pb.device_channels)
    pb.device_channels.times.map { |c| frames[start..., c].dup }
  end

  before { @playbacks = [] }
  after { @playbacks.each(&:close) }

  it 'loads when the GC runs at every allocation' do
    so = File.expand_path('../../../../lib/mb/sound/fast_audio.so', __dir__)
    code = 'require "bundler/setup"; require "numo/narray"; GC.stress = true; require ARGV[0]; GC.stress = false; p MB::Sound::FastAudio.respond_to?(:devices)'
    out = `ruby -e #{code.shellescape} #{so.shellescape} 2>&1`

    expect($?).to be_success, out
    expect(out.lines.last.to_s.strip).to eq('true'), out
  end

  it 'is miniaudio 0.11.25' do
    expect(MB::Sound::FastAudio::MINIAUDIO_VERSION).to eq('0.11.25')
  end

  describe '.enabled_backends' do
    it 'includes the null backend' do
      expect(MB::Sound::FastAudio.enabled_backends).to include(:null)
    end
  end

  describe '.devices' do
    it 'lists the null devices' do
      list = MB::Sound::FastAudio.devices([:null], 'mb-sound-spec')
      expect(list[:backend]).to eq(:null)
      expect(list[:playback]).to eq([{ index: 0, name: 'NULL Playback Device', default: true }])
      expect(list[:capture].length).to eq(1)
    end

    it 'raises for unknown backends' do
      expect { MB::Sound::FastAudio.devices([:nope], 'x') }.to raise_error(ArgumentError, /nope/)
    end
  end

  describe MB::Sound::FastAudio::Playback do
    it 'describes the device' do
      pb = playback
      expect(pb.backend).to eq(:null)
      expect(pb.device_name).to eq('NULL Playback Device')
      expect(pb.sample_rate).to eq(rate)
      expect(pb.device_channels).to eq(2)
      expect(pb.queue_limit).to eq(4096)
      expect(pb.period).to be > 0
      expect(pb.periods).to be > 0
      expect(pb.closed?).to eq(false)
    end

    describe '#audio_thread_scheduling' do
      it "reads the device thread's scheduling from its callback (miniaudio's null device: not realtime)" do
        pb = playback
        sched = wait_until! { pb.audio_thread_scheduling }
        if RUBY_PLATFORM.include?('darwin')
          expect(sched[0]).to eq(:qos)
        else
          expect(sched[0]).to eq(:other)
          expect(sched[1]).to be_between(-20, 19)
        end
      end
    end

    describe '#queue_limit=' do
      it 'changes the queue limit between two periods and the maximum' do
        pb = playback(queue: 1024, max_queue: 4096)
        expect(pb.queue_limit).to eq(1024)
        expect(pb.max_queue).to eq(4096)

        expect(pb.queue_limit = 3000).to eq(3000)
        expect(pb.queue_limit).to eq(3000)

        pb.queue_limit = 100_000
        expect(pb.queue_limit).to eq(4096)

        pb.queue_limit = 1
        expect(pb.queue_limit).to eq(2 * pb.period)
      end

      it 'lets writes queue up to the new limit' do
        pb = playback(queue: 1024, max_queue: 8192)
        pb.queue_limit = 6000
        pb.write([Numo::SFloat.zeros(5000)] * 2)
        expect(pb.stats[:queued]).to be > 4000
      end

      it 'cannot exceed the queue size without a maximum' do
        pb = playback(queue: 1024)
        pb.queue_limit = 4096
        expect(pb.queue_limit).to eq(1024)
      end
    end

    it 'queues at least two device periods, so the device does not starve' do
      pb = playback(queue: 16)
      expect(pb.queue_limit).to eq(2 * pb.period)
    end

    context 'when the device runs at another rate' do
      # A 1 kHz sine at 48 kHz played on a 44.1 kHz device
      let(:sine) { Numo::SFloat.new(rate).seq.map { |i| Math.sin(2 * Math::PI * 1000 * i / rate) * 0.5 } }

      def write_all(pb, data, chunk)
        0.step(data.length - 1, chunk) { |i| pb.write([data[i...[i + chunk, data.length].min]] * 2) }
      end

      it 'resamples written audio to the device rate' do
        data = sine # (made before the device starts: under Valgrind the map takes seconds)
        pb = playback(sample_rate: 48000, device_rate: 44100, capture: DeviceCapture.size(44100))
        expect(pb.sample_rate).to eq(48000)
        expect(pb.device_rate).to eq(44100)
        expect(pb.resampling?).to eq(true)

        write_all(pb, data, 777) # odd sizes cross libsamplerate's chunks
        wait_until!(poll: 0.005) { pb.stats[:queued] == 0 }
        wait_for_played(pb, 42000)

        # One second at 48k is one second at 44.1k (less the converter's delay)
        expect(pb.stats[:frames_written]).to be_within(200).of(44100)

        l, r = captured(pb)
        steady = l[2000...42000]
        expect(steady.abs.max).to be_within(0.01).of(0.5)

        # Gaps from a slow writer (e.g. under Valgrind) break the frequency
        # check; one underrun is the end of the audio
        skip 'the writer fell behind (e.g. under rake memcheck)' if pb.stats[:underruns] > 1

        crossings = (1...steady.length).count { |i| (steady[i - 1] < 0) != (steady[i] < 0) }
        expect(crossings).to be_within(4).of(2 * 1000 * steady.length / 44100.0) # still 1 kHz
        expect(r[2000...42000]).to eq(steady)
      end

      it 'scales the queue limit to device frames' do
        expect(playback(sample_rate: 48000, device_rate: 44100, queue: 4800).queue_limit).to eq(4410)
      end

      it 'runs at the device rate without resampling when told not to' do
        pb = playback(sample_rate: 48000, device_rate: 44100, quality: -1)
        expect(pb.sample_rate).to eq(44100)
        expect(pb.device_rate).to eq(44100)
        expect(pb.resampling?).to eq(false)
      end

      it 'raises for unknown converters' do
        expect { playback(quality: 7) }.to raise_error(ArgumentError, /Resample quality/)
      end
    end

    it 'does not resample when the device runs at the requested rate' do
      pb = playback
      expect([pb.sample_rate, pb.device_rate, pb.resampling?]).to eq([rate, rate, false])
    end

    it 'opens at other requested rates the device supports' do
      expect(playback(sample_rate: 44100).sample_rate).to eq(44100)
    end

    it 'plays exactly what was written, in any buffer sizes' do
      l = Numo::SFloat.new(9000).rand(-1, 1)
      r = Numo::SFloat.new(9000).rand(-1, 1)
      pb = playback(capture: DeviceCapture.size(9000))

      # (the one-frame write raced the null device's start: see #lead_in)
      lead = lead_in(pb, 2)
      [0...1, 1...800, 800...5001, 5001...9000].each do |range|
        expect(pb.write([l[range], r[range]])).to eq(range.size)
      end

      wait_until!(poll: 0.005) { pb.stats[:queued] == 0 }
      wait_for_played(pb, 9000)
      cl, cr = captured(pb)
      expect(cl[0...9000]).to eq(l)
      expect(cr[0...9000]).to eq(r)
      expect(pb.stats[:frames_written]).to eq(lead + 9000)
      expect_one_underrun(pb)
    end

    it 'converts other NArray types and views to float' do
      pb = playback(in_channels: 1, out_channels: 1, capture: DeviceCapture.size(100))
      data = Numo::DFloat.linspace(-0.5, 0.5, 200)
      pb.write([data[(0..) % 2]])
      wait_for_played(pb, 100)
      expect(captured(pb)[0][0...100].to_a).to eq(Numo::SFloat.cast(data[(0..) % 2]).to_a)
    end

    it 'fans a mono input out to every device channel' do
      pb = playback(in_channels: 1, out_channels: 2, capture: DeviceCapture.size(4))
      pb.write([Numo::SFloat[0.1, 0.2, 0.3, 0.4]])
      wait_for_played(pb, 4)

      l, r = captured(pb)
      expect(l[0...4].to_a).to eq(Numo::SFloat[0.1, 0.2, 0.3, 0.4].to_a)
      expect(r[0...4]).to eq(l[0...4])
    end

    it 'never queues more than the limit, and paces writes to the device clock' do
      pb = playback(queue: 2048)
      buf = Numo::SFloat.zeros(500) + 0.25
      max_queued = 0

      # Gaps longer than LATE between the writer's calls (a writer that
      # load or another thread holding the GVL kept from running) may run
      # the queue dry: real underruns, not pacing errors (fixes-9: 1 in 7
      # under load; a busy Ruby thread makes every write wait ~110 ms).
      # Paced writes return every 500 frames (10.4 ms).
      late = 0
      stats = nil
      last = start = MB::U.clock_now
      40.times do
        pb.write([buf, buf])
        stats = pb.stats
        now = MB::U.clock_now
        late += 1 if now - last > 0.03
        last = now
        max_queued = [max_queued, stats[:queued]].max
      end
      elapsed = last - start

      # 20000 frames, all but the last <= 2048 waiting for the device
      expect(max_queued).to be <= 2048
      expect(stats[:max_callback]).to eq(pb.period)
      expect(elapsed).to be >= (20000 - 2048).to_f / rate - 0.06
      if late == 0
        expect(elapsed).to be_within(0.06).of((20000 - 2048).to_f / rate)
        expect(stats[:underruns]).to eq(0)
      else
        expect(stats[:underruns]).to be <= late
      end
    end

    it 'counts each time the audio runs out, not every silent callback' do
      # (a queue shorter than the sleeps: the first short write waits up to
      # the queue's length for the start, see device_output_spec "the start")
      pb = playback(queue: 1024)
      expect(pb.stats[:underruns]).to eq(0)
      sleep 0.03 # silence before the first write isn't an underrun
      expect(pb.stats[:underruns]).to eq(0)

      2.times do
        pb.write([Numo::SFloat.zeros(100), Numo::SFloat.zeros(100)])
        sleep 0.05
      end

      expect(pb.stats[:underruns]).to eq(2)
      expect(pb.stats[:frames_played]).to be > 0.08 * rate
    end

    it 'raises for mismatched channels and lengths' do
      pb = playback
      expect { pb.write([Numo::SFloat[1]]) }.to raise_error(ArgumentError, /Expected 2 channels, got 1/)
      expect { pb.write([Numo::SFloat[1], Numo::SFloat[1, 2]]) }.to raise_error(ArgumentError, /Channel 1 has 2/)
      expect { pb.write([Numo::SFloat[[1]], Numo::SFloat[[1]]]) }.to raise_error(ArgumentError, /1D/)
    end

    it 'raises for bad options' do
      expect { playback(in_channels: 3, out_channels: 2) }.to raise_error(ArgumentError, /Input channels/)
      expect { playback(out_channels: 0) }.to raise_error(ArgumentError, /Output channels/)
      expect { playback(queue: 1) }.to raise_error(ArgumentError, /Queue size/)
      expect {
        MB::Sound::FastAudio::Playback.new([:null], 5, 'x', 2, 2, rate, 0, 0, 4096, 0, 2, false, 0)
      }.to raise_error(MB::Sound::FastAudio::Error, /device 5 does not exist/)
    end

    it 'can be closed more than once, and raises IOError when written after closing' do
      pb = playback
      pb.close
      pb.close
      expect(pb.closed?).to eq(true)
      expect { pb.write([Numo::SFloat[1], Numo::SFloat[1]]) }.to raise_error(IOError, /closed/)
      expect { pb.sample_rate }.to raise_error(IOError, /closed/)
    end

    it 'wakes a blocked writer with IOError when closed from another thread' do
      pb = playback(queue: 1024)
      big = Numo::SFloat.zeros(rate * 5)
      t = Thread.new {
        Thread.current.report_on_exception = false
        pb.write([big, big])
      }
      wait_until!(poll: 0.005) { pb.stats[:queued] > 0 }
      sleep 0.02

      pb.close
      expect { t.join(1) }.to raise_error(IOError, /closed/)
    end

    it 'can interrupt a blocked writer' do
      pb = playback(queue: 1024)
      big = Numo::SFloat.zeros(rate * 5)
      t = Thread.new do
        Thread.current.report_on_exception = false
        pb.write([big, big])
      rescue Interrupt => e
        e
      end
      wait_until!(poll: 0.005) { pb.stats[:queued] > 0 }
      sleep 0.02

      t.raise(Interrupt)
      expect(t.join(1)&.value).to be_a(Interrupt)
    end

    it 'refuses to write from a forked child' do
      pb = playback
      rd, wr = IO.pipe
      pid = fork do
        rd.close
        begin
          pb.write([Numo::SFloat[1], Numo::SFloat[1]])
          wr.write('wrote')
        rescue IOError => e
          wr.write(e.message)
        end
        wr.close
        exit!(0)
      end
      wr.close
      Process.wait(pid)

      expect(rd.read).to match(/another process/)
      expect(pb.closed?).to eq(false)
    end
  end
end
