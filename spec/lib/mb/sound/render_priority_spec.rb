# The render thread's OS scheduling (render-rt-1): realtime below the sound
# card thread on Linux, where permitted.  Realtime threads here only start
# and end (or render a JACK dummy's silence for a moment), so they never
# take time from the suite's other processes.
RSpec.describe(MB::Sound::RenderPriority, :aggregate_failures) do
  rp = MB::Sound::RenderPriority
  linux = RUBY_PLATFORM.include?('linux')

  # True if this process may give a thread SCHED_FIFO 1 (CAP_SYS_NICE or
  # RLIMIT_RTPRIO); the thread asking ends right away.
  def self.realtime_permitted?
    return @realtime_permitted unless @realtime_permitted.nil?

    @realtime_permitted = RUBY_PLATFORM.include?('linux') &&
      Thread.new { MB::Sound::FastAudio.boost_thread_priority(1).start_with?('SCHED_FIFO') }.value
  end

  # An output that reports a sound card thread's scheduling, as
  # DeviceOutput does.
  let(:fake_output_class) do
    Struct.new(:audio_thread_scheduling, :render_priority, :render_scheduling, :render_refused) do
      def render_priority? = render_priority != false
      # (natively on macOS, apply reads one write's length for the
      # time constraint's period)
      def buffer_size = 256
      def sample_rate = 48000
    end
  end

  around(:each) do |ex|
    saved = ENV.delete(rp::ENV_NAME)
    ex.run
  ensure
    saved ? ENV[rp::ENV_NAME] = saved : ENV.delete(rp::ENV_NAME)
  end

  describe '.choose' do
    it 'stays below a realtime audio thread by up to MARGIN, at most CAP' do
      expect(rp.choose([:fifo, 88], limit: 95)).to eq([40, nil])
      expect(rp.choose([:fifo, 65], limit: 95)).to eq([40, nil])
      expect(rp.choose([:fifo, 45], limit: 95)).to eq([35, nil])
      expect(rp.choose([:rr, 20], limit: 95)).to eq([10, nil])
      expect(rp.choose([:fifo, 9], limit: 95)).to eq([5, nil])
      expect(rp.choose([:fifo, 2], limit: 95)).to eq([1, nil])
    end

    it 'is never at or above the audio thread for any priority and limit' do
      [nil, 0, 1, 5, 20, 39, 40, 95, 99].each do |limit|
        (1..99).each do |audio|
          prio, why = rp.choose([:fifo, audio], limit: limit)
          if prio
            expect(prio).to be_between(1, audio - 1)
            expect(prio).to be <= rp::CAP
            expect(prio).to be <= limit if limit && limit >= 1
          else
            expect(audio).to eq(1)
            expect(why).to match(/no realtime priority below/)
          end
        end
      end
    end

    it 'keeps to RLIMIT_RTPRIO when it is lower, and still asks when it is 0 (CAP_SYS_NICE may allow it)' do
      expect(rp.choose([:fifo, 88], limit: 20)).to eq([20, nil])
      expect(rp.choose([:fifo, 88], limit: 0)).to eq([40, nil])
    end

    it 'gives no realtime priority when the audio thread is not realtime or not known yet' do
      expect(rp.choose([:other, 0])).to eq([nil, "the audio thread isn't realtime (SCHED_OTHER, nice 0)"])
      expect(rp.choose([:batch, 5])).to eq([nil, "the audio thread isn't realtime (SCHED_BATCH, nice 5)"])
      expect(rp.choose(nil)).to eq([nil, "the audio thread's scheduling isn't known yet"])
    end
  end

  describe '.apply' do
    it 'asks for realtime below the audio thread, with nice as the fallback' do
      skip 'Linux only (macOS keeps its QoS class)' unless linux

      out = fake_output_class.new([:fifo, 88], nil, nil)
      allow(Process).to receive(:getrlimit).and_call_original
      allow(Process).to receive(:getrlimit).with(Process::RLIMIT_RTPRIO).and_return([95, 95])
      expect(MB::Sound::FastAudio).to receive(:boost_thread_priority).with(40, rp::NICE, nil).and_return('SCHED_FIFO 40')
      expect(rp.apply(out)).to eq("SCHED_FIFO 40, below the audio thread's SCHED_FIFO 88")
      expect(out.render_scheduling).to eq("SCHED_FIFO 40, below the audio thread's SCHED_FIFO 88")
      expect(out.render_refused).to eq(nil)
    end

    it 'says so quietly where realtime is not permitted' do
      skip 'Linux only (macOS keeps its QoS class)' unless linux

      out = fake_output_class.new([:fifo, 83], nil, nil)
      allow(MB::Sound::FastAudio).to receive(:boost_thread_priority).and_return('nice -10 (SCHED_FIFO 40: Operation not permitted)')
      expect { rp.apply(out) }.not_to output.to_stderr
      expect(out.render_scheduling).to eq(
        'nice -10: realtime not permitted (SCHED_FIFO 40: Operation not permitted; the audio thread is SCHED_FIFO 83)'
      )
      expect(out.render_refused).to eq('nice -10') # (DeviceReport's one dim line in the console)

      allow(MB::Sound::FastAudio).to receive(:boost_thread_priority)
        .and_return('normal (SCHED_FIFO 40: Operation not permitted; nice -10: Permission denied)')
      expect { rp.apply(out) }.not_to output.to_stderr
      expect(out.render_scheduling).to eq(
        'normal priority: realtime not permitted (SCHED_FIFO 40: Operation not permitted; nice -10: Permission denied; ' \
        'the audio thread is SCHED_FIFO 83)'
      )
      expect(out.render_refused).to eq('normal priority')
    end

    it 'leaves the thread at normal priority when turned off, by the output or AUDIO_RENDER_PRIORITY=0' do
      skip 'Linux only (macOS keeps its QoS class)' unless linux

      off = fake_output_class.new([:fifo, 88], false, nil)
      expect(MB::Sound::FastAudio).to receive(:boost_thread_priority).with(0, 0, nil).twice.and_call_original
      expect(Thread.new { rp.apply(off) }.value).to eq('normal priority: turned off (AUDIO_RENDER_PRIORITY=0 or render_priority: false)')

      ENV[rp::ENV_NAME] = '0'
      on = fake_output_class.new([:fifo, 88], nil, nil)
      expect(Thread.new { [rp.apply(on), MB::Sound::FastAudio.thread_scheduling[0]] }.value).to eq(
        ['normal priority: turned off (AUDIO_RENDER_PRIORITY=0 or render_priority: false)', :other]
      )
    end

    it 'leaves outputs without a sound card thread (NullOutput, files) at normal priority' do
      skip 'Linux only (macOS keeps its QoS class)' unless linux

      null = MB::Sound::NullOutput.new(channels: 2, sleep: :virtual)
      expect(MB::Sound::FastAudio).to receive(:boost_thread_priority).with(0, 0, nil).and_call_original
      expect(Thread.new { rp.apply(null) }.value).to eq('normal priority: no sound card output')
    end

    it 'never raises out of the render thread' do
      out = fake_output_class.new([:fifo, 88], nil, nil)
      allow(MB::Sound::FastAudio).to receive(:boost_thread_priority).and_raise(ArgumentError, 'nope')
      expect(rp.apply(out)).to eq('normal priority: ArgumentError: nope')
    end

    it 'really gives the calling thread SCHED_FIFO, and threads it starts begin at normal priority' do
      skip 'realtime scheduling is not permitted here (no CAP_SYS_NICE or RLIMIT_RTPRIO)' unless self.class.realtime_permitted?

      out = fake_output_class.new([:fifo, 20], nil, nil)
      got, child = Thread.new {
        rp.apply(out)
        [MB::Sound::FastAudio.thread_scheduling, Thread.new { MB::Sound::FastAudio.thread_scheduling }.value]
      }.value
      limit = Process.getrlimit(Process::RLIMIT_RTPRIO)[0]
      expect(got).to eq([:fifo, limit >= 1 ? [10, limit].min : 10])
      expect(child[0]).to eq(:other) # (SCHED_RESET_ON_FORK)
      expect(MB::Sound::FastAudio.thread_scheduling[0]).to eq(:other) # (this thread untouched)
    end
  end

  # (mac-render-rt-1) The macOS choices, with the platform stubbed: the C
  # side is checked natively by fast_audio_spec's macOS example.
  describe 'on macOS' do
    # A sound card output as DeviceOutput reports itself.
    let(:mac_output_class) do
      Struct.new(:audio_thread_scheduling, :render_priority, :render_scheduling, :render_refused,
                 :buffer_size, :sample_rate, :period, :device_rate) do
        def render_priority? = render_priority != false
      end
    end

    let(:low) { mac_output_class.new([:time_constraint, 2667], nil, nil, nil, 256, 48000, 128, 48000.0) }

    before(:each) do
      allow(rp).to receive(:linux?).and_return(false)
      allow(rp).to receive(:macos?).and_return(true)
    end

    it 'asks for the time-constraint policy for one write, and says what the audio thread has' do
      got = 'time-constraint (period 5.33 ms, computation 2.67 ms, constraint 5.33 ms)'
      expect(MB::Sound::FastAudio).to receive(:boost_thread_priority).with(0, 0, 256 / 48000.0).and_return(got)
      expect(rp.apply(low)).to eq("#{got}; the audio thread is time-constraint (constraint 2.67 ms)")
      expect(low.render_scheduling).to eq("#{got}; the audio thread is time-constraint (constraint 2.67 ms)")
      expect(low.render_refused).to eq(nil)
    end

    it "uses the Session's write size when given, and the sound card's period when that is longer" do
      expect(rp.time_constraint_period(low)).to eq(256 / 48000.0)
      expect(rp.time_constraint_period(low, frames: 1024)).to eq(1024 / 48000.0)
      expect(rp.time_constraint_period(low, frames: 64)).to eq(128 / 48000.0) # (bursts, one a period)
      card44 = mac_output_class.new(nil, nil, nil, nil, 256, 48000, 512, 44100.0)
      expect(rp.time_constraint_period(card44)).to eq(512 / 44100.0)
      expect(MB::Sound::FastAudio).to receive(:boost_thread_priority).with(0, 0, 1024 / 48000.0).and_return('time-constraint (...)')
      rp.apply(low, frames: 1024)
    end

    it 'gives every profile and buffer size a period boost_thread_priority accepts, never shorter than the sound card period' do
      MB::Sound::DeviceOutput::PROFILES.each_value do |settings|
        [1, 64, 256, settings[:buffer_size], 4096, 1 << 20].each do |frames|
          [nil, 64, 128, 1024].each do |card|
            [44100, 48000, 96000].each do |r|
              out = mac_output_class.new(nil, nil, nil, nil, settings[:buffer_size], r, card, r.to_f)
              t = rp.time_constraint_period(out, frames: frames)
              expect(t).to be > 0
              expect(t).to be <= 1.0
              expect(t).to be >= [card.to_f / r, 1.0].min if card
            end
          end
        end
      end
    end

    it 'keeps the QoS class where the kernel refuses, and the console says so once' do
      allow(MB::Sound::FastAudio).to receive(:boost_thread_priority)
        .and_return('QoS user-interactive (time-constraint refused: kern_return_t 4)')
      expect { rp.apply(low) }.not_to output.to_stderr
      expect(low.render_scheduling).to eq(
        'QoS user-interactive: realtime refused (time-constraint refused: kern_return_t 4; ' \
        'the audio thread is time-constraint (constraint 2.67 ms))'
      )
      expect(low.render_refused).to eq('QoS user-interactive')
      expect(MB::Sound::DeviceReport.refused_line(low.render_refused)).to eq(
        'Render thread: QoS user-interactive instead of realtime (the time-constraint policy was refused); `latency` says why'
      )
    end

    it 'keeps the QoS class when turned off, and for outputs without a sound card thread' do
      off = mac_output_class.new([:time_constraint, 2667], false, nil, nil, 256, 48000, 128, 48000.0)
      expect(MB::Sound::FastAudio).to receive(:boost_thread_priority).with(0, 0, nil).twice.and_return('QoS user-interactive')
      expect(rp.apply(off)).to eq('QoS user-interactive: turned off (AUDIO_RENDER_PRIORITY=0 or render_priority: false)')
      expect(off.render_refused).to eq(nil)

      null = MB::Sound::NullOutput.new(channels: 2, sleep: :virtual)
      expect(rp.apply(null)).to eq('QoS user-interactive: no sound card output')
    end

    it "describes macOS schedulings in plain words" do
      expect(rp.describe([:time_constraint, 2667])).to eq('time-constraint (constraint 2.67 ms)')
      expect(rp.describe([:qos, :user_interactive])).to eq('QoS user-interactive')
      expect(rp.describe([:qos, 7])).to eq('QoS 7')
    end
  end

  it 'is the one place lib/ schedules threads for audio (one mechanism)' do
    lib = File.expand_path('../../../../lib', __dir__)
    callers = Dir.glob('**/*.rb', base: lib).select { |f| File.read(File.join(lib, f)).match?(/boost_thread_priority\(|\.boost_thread_priority\b/) }
    expect(callers).to eq(['mb/sound/render_priority.rb'])
  end

  describe 'Session render threads' do
    after(:each) do
      @session&.close
      MB::Sound.rewind
    end

    it 'schedules each new render thread, again after a reconnect restarts it' do
      out = MB::Sound::NullOutput.new(channels: 1, sleep: :virtual)
      @session = MB::Sound::Session.new(output: out, channels: 1, realtime: true)
      threads = Queue.new
      allow(rp).to receive(:apply).and_wrap_original { |m, o, **kw| threads << [Thread.current, o, kw]; m.call(o, **kw) }

      @session.add(0.constant, name: :x)
      @session.ensure_running
      first, given, kw = threads.pop(timeout: 10)
      expect(first).to equal(@session.instance_variable_get(:@thread))
      expect(given).to equal(out)
      expect(kw).to eq(frames: @session.buffer_size) # (the write size: macOS's time-constraint period)

      # (as Reconnect does: the old thread ended with its output, and
      # Reconnector restarts the Session on the reopened output)
      first.kill
      first.join(10)
      @session.restart_after_reconnect
      second, = threads.pop(timeout: 10)
      expect(second).not_to equal(first)
      expect(second).to equal(@session.instance_variable_get(:@thread))
    end

    it 'never schedules a non-realtime Session (process_buffer only)' do
      expect(rp).not_to receive(:apply)
      @session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 1), channels: 1, realtime: false)
      @session.add(0.constant, name: :x)
      3.times { @session.process_buffer }
    end
  end

  context 'with a realtime JACK server' do
    around(:each) do |ex|
      names = %w[AUDIO_BACKEND JACK_CLIENT_NAME AUDIO_PROFILE OUTPUT_DEVICE DEVICE]
      saved = names.to_h { |k| [k, ENV.delete(k)] }
      ex.run
    ensure
      saved.each { |k, v| v ? ENV[k] = v : ENV.delete(k) }
    end

    before(:context) { @jack_error = self.class.realtime_permitted? ? JackDummy.start(realtime: 30) : 'realtime scheduling is not permitted here' }
    after(:context) { JackDummy.stop }

    before(:each) do
      skip @jack_error if @jack_error
      ENV['AUDIO_BACKEND'] = 'jack'
      ENV['JACK_CLIENT_NAME'] = "mbspec_rt#{rand(1 << 20)}"
    end

    after(:each) do
      @session&.close
      @out&.close
      MB::Sound::Jack.close
      MB::Sound.rewind
    end

    # The render thread's scheduling, read on the render thread itself.
    def render_thread_scheduling(session)
      q = Queue.new
      session.add_tap { q << MB::Sound::FastAudio.thread_scheduling if q.empty? }
      q.pop(timeout: 10)
    end

    it 'runs the render thread realtime below the JACK client thread, read from inside its callback' do
      @out = MB::Sound::DeviceOutput.new(channels: 2, profile: :low)
      @session = MB::Sound::Session.new(output: @out)
      @session.add(0.constant, name: :x)
      @session.ensure_running

      got = render_thread_scheduling(@session) # (after RenderPriority.apply)
      audio = @out.audio_thread_scheduling
      skip "the JACK dummy server's client thread is not realtime (#{audio.inspect})" unless audio && audio[0] == :fifo

      expect(got[0]).to eq(:fifo)
      expect(got[1]).to be_between(1, audio[1] - 1)
      expect(@out.render_scheduling).to eq("SCHED_FIFO #{got[1]}, below the audio thread's SCHED_FIFO #{audio[1]}")
      expect(MB::Sound::DeviceReport.report(@out)).to include("Render thread: SCHED_FIFO #{got[1]}, below the audio thread's")
    end

    it 'leaves the render thread at normal priority with render_priority: false' do
      @out = MB::Sound::DeviceOutput.new(channels: 2, profile: :low, render_priority: false)
      @session = MB::Sound::Session.new(output: @out)
      @session.add(0.constant, name: :x)
      @session.ensure_running

      expect(render_thread_scheduling(@session)[0]).to eq(:other)
      expect(@out.render_scheduling).to start_with('normal priority: turned off')
    end
  end
end
