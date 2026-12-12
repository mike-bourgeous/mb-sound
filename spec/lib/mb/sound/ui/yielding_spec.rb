require_relative '../../../../support/ui_helpers'
require_relative '../../../../support/run_delay'

RSpec.describe(MB::Sound::UI::Yielding) do
  let(:gy) { MB::Sound::FastUI::GVLYield }

  after { described_class.close }

  # The SCHED_FIFO priority a stand-in render thread asks for (a live one
  # gets RenderPriority's, below the audio thread), so the kicker follows
  # it as it follows a live one (fixes-26).
  def stand_in_rt = 10

  # The time-constraint period a stand-in render thread asks for on macOS
  # (a 256-frame write at 48 kHz, as `latency :low`'s).
  def stand_in_period = 256 / 48000.0

  # Makes the calling thread (a stand-in render thread) realtime where
  # that is permitted (Linux with an rtprio limit or CAP_SYS_NICE; macOS's
  # time-constraint policy), as a live render thread is; returns what it
  # got, or nil elsewhere.
  def realtime_stand_in
    return nil if SPEC_MEMCHECK
    return MB::Sound::FastAudio.boost_thread_priority(0, 0, stand_in_period) if RUBY_PLATFORM.include?('darwin')
    return nil unless RUBY_PLATFORM.include?('linux')

    MB::Sound::FastAudio.boost_thread_priority(stand_in_rt, 0)
  end

  # (fixes-26: the GVL kicker waited for a CPU under load like any normal
  # thread, 5-12 ms before it could hand the GVL over)
  it 'schedules the kicker thread one below a realtime render thread, and normal for a normal one or with AUDIO_RENDER_PRIORITY=0' do
    skip 'Linux only (the macOS kicker has its own example below)' unless RUBY_PLATFORM.include?('linux')
    stop = false
    start = lambda { |rt|
      got = Queue.new
      t = Thread.new {
        got << (rt ? MB::Sound::FastAudio.boost_thread_priority(rt, 0) : 'normal')
        sleep 0.001 until stop # (READY events: the hook reads its scheduling)
      }
      [t, got.pop]
    }
    busy = Thread.new { sleep 0.001 until stop }

    render, got = start.(stand_in_rt)
    skip "realtime isn't permitted here (#{got})" unless got.start_with?('SCHED_FIFO')
    expect(described_class.join(busy, render: render)).to eq(true)
    wait_until!('the kicker following the render thread', timeout: 5) { gy.scheduling[:kicker] == [:fifo, stand_in_rt - 1] }
    expect(gy.scheduling[:priority]).to eq([:fifo, stand_in_rt])

    # (a render thread at 1: the kicker at 1 too)
    low, = start.(1)
    described_class.follow(low)
    wait_until!('the kicker at 1', timeout: 5) { gy.scheduling[:kicker] == [:fifo, 1] }

    # (normal: SCHED_OTHER at the process's own nice value, 0 unless the
    # spec run was started under `nice`, as the test runner's are; leaving
    # realtime must work for a thread without CAP_SYS_NICE, which the kernel
    # doesn't let clear SCHED_RESET_ON_FORK: mb_sched_normal_self)
    plain = [:other, Process.getpriority(Process::PRIO_PROCESS, 0)]
    normal, = start.(nil)
    described_class.follow(normal)
    wait_until!('the kicker back to normal', timeout: 5) { gy.scheduling[:kicker] == plain }

    # (RenderPriority's switch, read when the render thread is followed)
    was = ENV['AUDIO_RENDER_PRIORITY']
    ENV['AUDIO_RENDER_PRIORITY'] = '0'
    w = gy.stats[:wakeups]
    described_class.follow(render)
    wait_until!('the render thread read', timeout: 5) { gy.scheduling[:priority] == [:fifo, stand_in_rt] }
    wait_until!('the kicker woken by the change', timeout: 5) { gy.stats[:wakeups] > w }
    expect(wait_until(timeout: 0.2) { gy.scheduling[:kicker] != plain }).to be_falsey
  ensure
    ENV['AUDIO_RENDER_PRIORITY'] = was
    stop = true
    [busy, render, low, normal].each { |t| t&.join }
  end

  # (mac-render-rt-1: the macOS counterpart of fixes-26)
  it 'gives the kicker thread the time constraint of a time-constraint render thread on macOS, and not otherwise' do
    skip 'macOS only (the Linux kicker has its own example above)' unless RUBY_PLATFORM.include?('darwin')
    stop = false
    start = lambda { |period|
      got = Queue.new
      t = Thread.new {
        got << MB::Sound::FastAudio.boost_thread_priority(0, 0, period)
        sleep 0.001 until stop # (READY events: the hook reads its scheduling)
      }
      [t, got.pop]
    }
    busy = Thread.new { sleep 0.001 until stop }

    render, got = start.(stand_in_period)
    skip "the time-constraint policy was refused (#{got})" unless got.start_with?('time-constraint')
    expect(described_class.join(busy, render: render)).to eq(true)
    wait_until!('the render thread read', timeout: 5) { gy.scheduling[:priority]&.first == :time_constraint }
    constraint = gy.scheduling[:priority][1]
    expect(constraint).to be_within(2).of((stand_in_period * 1e6).round)
    wait_until!('the kicker following the render thread', timeout: 5) { gy.scheduling[:kicker] == [:time_constraint, constraint] }

    # (a QoS render thread, as with AUDIO_RENDER_PRIORITY=0: a standard kicker)
    qos, = start.(nil)
    described_class.follow(qos)
    wait_until!('the kicker back to the standard policy', timeout: 5) { gy.scheduling[:kicker] && gy.scheduling[:kicker][0] != :time_constraint }

    # (RenderPriority's switch, read when the render thread is followed)
    was = ENV['AUDIO_RENDER_PRIORITY']
    ENV['AUDIO_RENDER_PRIORITY'] = '0'
    w = gy.stats[:wakeups]
    described_class.follow(render)
    wait_until!('the render thread read', timeout: 5) { gy.scheduling[:priority] == [:time_constraint, constraint] }
    wait_until!('the kicker woken by the change', timeout: 5) { gy.stats[:wakeups] > w }
    expect(wait_until(timeout: 0.2) { gy.scheduling[:kicker][0] == :time_constraint }).to be_falsey
  ensure
    ENV['AUDIO_RENDER_PRIORITY'] = was
    stop = true
    [busy, render, qos].each { |t| t&.join }
  end

  it 'registers a thread with one idempotent call, names the render thread, and drops threads that end' do
    render = Thread.new { sleep }
    worker = Thread.new { sleep }
    expect(described_class.join(worker, render: render)).to eq(true)
    expect(described_class.join(worker, render: render)).to eq(true)
    expect(gy.yielders).to eq([worker])
    expect(gy.priority).to equal(render)
    expect(described_class).to be_active
    worker.kill.join
    expect(wait_until { gy.yielders.empty? }).to eq(true) # (an ended thread leaves by itself)
    described_class.leave(worker)
    expect(gy.priority).to be_nil # (let go with no yielder left)
    expect(described_class).not_to be_active
    expect(described_class.follow(nil)).to be_nil
  ensure
    render&.kill&.join
    worker&.kill&.join
  end

  it 'lets a closed Session\'s render thread go, the hook and kicker stopping with no yielder left (merge train 2026-11-22)' do
    # (live_threads_spec's order: a screen stops while the scheduler still
    # yields, then the Session closes; the scheduler leaves through the
    # hook, which left the dead render thread followed and gy active)
    out = MB::Sound::NullOutput.new(channels: 2, sleep: :virtual, buffer_size: 256)
    session = MB::Sound::Session.new(output: out, realtime: true)
    MB::Sound::Session.with_context(session: session) { MB::Sound.module_eval('bg :hum, 110.hz.at(-30.db)') } # (the render thread)
    session.schedule(0) {} # (the scheduler thread joins the yielders)
    pump = Thread.new { loop { out.consume(0.02); sleep 0.01 } }
    expect(wait_until { session.running? }).to eq(true)
    expect(wait_until { gy.yielders.any? { |t| t.name == 'MB::Sound::Session scheduler' } }).to eq(true), gy.yielders.map(&:name).inspect
    painter = Thread.new { sleep }
    expect(described_class.join(painter, render: session.render_thread)).to eq(true)
    expect(described_class).to be_active
    described_class.leave(painter) # (the screen stops; the scheduler still yields)
    expect(gy.priority).to equal(session.render_thread)
    render = session.render_thread
    session.close
    expect(render).not_to be_alive
    expect(gy.priority).to be_nil
    expect(gy).not_to be_active
    expect(described_class.unfollow(nil)).to be_nil
  ensure
    pump&.kill&.join
    painter&.kill&.join
    session&.close
    MB::Sound.rewind
  end

  describe 'the painter (FrameRate#yield_to_render; ui-perf-2)' do
    let(:screen) {
      Class.new {
        include MB::Sound::UI::FrameRate
        attr_accessor :attached, :reader
        def initialize
          @attached = @reader = @yield_render = nil
        end
      }.new
    }

    it 'joins the painter (and with .input the input thread) when the followed render thread appears, allocates nothing while it stays, and leaves when it goes' do
      render = Thread.new { sleep }
      input = Thread.new { sleep }
      screen.instance_variable_set(:@reader, input)
      session = Struct.new(:render_thread).new(nil)
      screen.attached = session
      was_input = described_class.input
      described_class.input = true
      screen.send(:yield_to_render)
      expect(gy.yielders).to eq([])
      session.render_thread = render
      screen.send(:yield_to_render)
      expect(gy.yielders).to contain_exactly(Thread.current, input)
      expect(gy.priority).to equal(render)
      screen.send(:yield_to_render)
      a = GC.stat(:total_allocated_objects)
      i = 0
      while i < 1000
        screen.send(:yield_to_render)
        i += 1
      end
      expect(GC.stat(:total_allocated_objects) - a).to be <= 1 # (the measurement's own; 0 a call)
      render.kill.join
      screen.send(:yield_to_render) # (a dead render thread: stop yielding)
      expect(gy.yielders).to eq([])
      expect(gy.priority).to be_nil
    ensure
      described_class.input = was_input
      screen.send(:stop_yielding)
      render&.kill&.join
      input&.kill&.join
    end

    # (fixes-19: the screen attaches its Session in its first frame, so the
    # first frame, a cold one, ran without yielding)
    it 'follows the Session the first frame will attach, before it attached it' do
      render = Thread.new { sleep }
      session = Struct.new(:render_thread).new(render)
      painter = Class.new {
        include MB::Sound::UI::FrameRate
        include MB::Sound::UI::Follow
        def initialize(session)
          @session = session
          @source = @attached = @reader = @yield_render = nil
        end
      }.new(session)
      painter.send(:yield_to_render)
      expect(gy.yielders).to eq([Thread.current])
      expect(gy.priority).to equal(render)
    ensure
      painter&.send(:stop_yielding)
      render&.kill&.join
    end

    it 'does nothing with Yielding.painter false' do
      render = Thread.new { sleep }
      screen.attached = Struct.new(:render_thread).new(render)
      was = described_class.painter
      described_class.painter = false
      screen.send(:yield_to_render)
      expect(gy.yielders).to eq([])
    ensure
      described_class.painter = was
      render&.kill&.join
    end
  end

  it 'logs late handovers with the yielder\'s Ruby frames (GVLYield.late_log, a diagnostic)' do
    skip 'handover timing is native-only (Valgrind serializes threads)' if defined?(SPEC_MEMCHECK) && SPEC_MEMCHECK
    expect(gy.late_log(true)).to be_an(Array)
    stop = false
    render = Thread.new { sleep 0.002 until stop }
    busy = Thread.new { Numo::DFloat.new(2_000_000).rand.sort until stop } # (a long C call: no interrupt check)
    expect(described_class.join(busy, render: render)).to eq(true)
    expect(wait_until { gy.stats[:kicks] > 0 }).to eq(true)
    s0 = gy.stats[:late_1ms]
    wait_until!('three late handovers', timeout: 10) { gy.stats[:late_1ms] > s0 + 2 }
    log = gy.late_log
    expect(log).not_to be_empty, "#{gy.stats.inspect} #{s0}"
    at, late, thread, frames = log.first
    expect(at).to be_a(Float)
    expect(late).to be > 0.001
    expect(thread).to equal(busy)
    expect(frames.flatten.join(' ')).to include('yielding_spec.rb')
  ensure
    gy.late_log(false)
    stop = true
    busy&.join
    render&.join
  end

  it 'does nothing (saying so once) without the extension, or when off' do
    allow(described_class).to receive(:available?).and_return(false)
    described_class.instance_variable_set(:@said, false)
    expect { expect(described_class.join(Thread.current)).to eq(false) }.to output(/no GVLYield/).to_stderr
    expect { described_class.join(Thread.current) }.not_to output.to_stderr
    expect(described_class.stats).to eq({})
    expect(described_class.leave(Thread.current)).to be_nil
    allow(described_class).to receive(:available?).and_call_original
    was = described_class.on
    described_class.on = false
    expect(described_class.join(Thread.current)).to eq(false)
    expect(gy.yielders).to eq([])
  ensure
    described_class.on = was
  end

  # (fixes-19) A thread that joins itself (a painter's first frame,
  # Internal.yielding_to_render) was RESUMED before it was a yielder, so the
  # hook didn't know it held the GVL and its first hold ran a whole
  # timeslice: 10.1-10.2 ms in 5 of 5 runs at RUBY_THREAD_TIMESLICE=10 (this
  # process's default is 100 ms)
  it 'hands the GVL over from the first hold of a thread that joins itself, and to a render thread already waiting when the hook starts' do
    skip 'handover timing is native-only (Valgrind serializes threads)' if SPEC_MEMCHECK
    # (no collection while it is measured: the busy thread's Arrays started
    # minor GCs of 14-28 ms in 4 of 30 rounds, each one a late handover of
    # 14-23 ms that no yielding can shorten; demo-cold-start-1)
    GC.start
    GC.disable
    # (fixes-20: "expected late.length > 10, got 3" once in a spec:quick
    # under load 3.4-3.7: the busy thread ran a fixed 80 ms, so the render
    # thread's wakeups in it depended on the machine (with 16 CPU burners
    # on the Mac's 16 CPUs, 3-19 wakeups and 12-84 ms late; idle, 27-28
    # and under 1.5 ms).  The busy thread now runs until the render thread
    # has woken 30 times in its hold (at least 80 ms, at most 5 s), the
    # wakeups counted from its first hold rather than cleared from the
    # main thread, and the render thread is waking before the busy thread
    # starts (a condition instead of a 20 ms sleep).  Its Ruby loop no
    # longer allocates, so GC stays off for a longer run.  The 5 ms bound
    # is the property and stays load-sensitive: under those 16 burners the
    # render thread itself woke up to 17 ms late with no busy thread.)
    # fixes-25: lateness is counted without the time the render and busy
    # threads waited for a CPU (RunDelay: Linux's per-thread run delay),
    # the machine's share.  Mac container, 12 busy loops beside (load
    # 13-17), 10 runs of this example and the next: 18 of 20 failed
    # before, 13 of 20 with it.  What is left is the handover itself: the
    # extension's own late stats (kick to handover) reached 5-12 ms under
    # load, the kicker thread waiting for a CPU too, and one wake in about
    # ten runs waited out a whole timeslice (~100 ms).  It still fails
    # under heavy load by design: the bound is the property.  fixes-26:
    # the kicker now follows a realtime render thread's priority, and the
    # stand-in asks for SCHED_FIFO where permitted, as a live one does; on
    # the Mac container that changed nothing under 14 busy loops (11 of 20
    # failed before, 8 of 20 after): there even a C SCHED_FIFO thread
    # wakes 3 ms late at p95 (the VM; terminal_ui.md).
    period = 128 / 48000.0
    late = []
    stop = false
    from = nil
    rd = nil
    render = Thread.new do
      realtime_stand_in
      m = []
      until stop
        r = rd
        r&.mark(m)
        t = MB::U.clock_now
        sleep period
        late << MB::U.clock_now - t - period - (r ? r.since(m) : 0)
      end
    end
    wait_until!('the stand-in render thread waking', timeout: 5) { late.length >= 3 }
    go = Queue.new
    busy = Thread.new do
      go.pop
      described_class.join(Thread.current, render: render)
      from = late.length
      t = MB::U.clock_now
      a = (1..500).to_a
      a.each { |v| v * 2 } until (late.length - from >= 30 && MB::U.clock_now - t >= 0.08) || MB::U.clock_now - t > 5
    ensure
      described_class.leave
    end
    wait_until!('the busy thread starting', timeout: 5) { busy.native_thread_id }
    rd = RunDelay.new(render, busy)
    go << true
    busy.join
    stop = true
    render.join
    held = late[from..]
    expect(held.length).to be >= 30
    expect(held.max).to be < 0.005, held.map { |l| (l * 1000).round(2) }.max(5).inspect
  ensure
    GC.enable
    stop = true
    go&.<< true
    busy&.join
    render&.join
    rd&.close
  end

  # A stand-in render thread waking every 128 frames at 48 kHz (375 times a
  # second) while a registered thread runs Ruby without blocking: the
  # render thread gets the GVL within the bound, and the busy thread keeps
  # making progress
  it 'hands the GVL from a busy registered thread to a render thread waking on a timer, and the busy thread still runs' do
    # (lateness without the threads' waits for a CPU, the machine's share;
    # see RunDelay and the example above)
    period = 128 / 48000.0
    late = []
    stop = false
    go = Queue.new
    rd = nil
    render = Thread.new do
      realtime_stand_in
      go.pop
      m = []
      until stop
        rd.mark(m)
        t = MB::U.clock_now
        sleep period
        late << MB::U.clock_now - t - period - rd.since(m)
        x = 0
        2000.times { x += 1 } # (a buffer's work while holding the GVL)
      end
    end
    work = 0
    busy = Thread.new do
      go.pop
      a = (1..500).to_a
      until stop
        a.map { |v| v * 2 }
        work += 1
      end
    ensure
      described_class.leave
    end
    described_class.join(busy, render: render)
    wait_until!('both threads starting', timeout: 5) { render.native_thread_id && busy.native_thread_id }
    rd = RunDelay.new(render, busy)
    2.times { go << true }
    sleep 0.4
    stop = true
    [render, busy].each(&:join)
    rd.close
    late = late.sort
    p95 = late[(late.length * 0.95).floor]
    expect(described_class.stats[:yields]).to be > 0 unless SPEC_MEMCHECK # (Valgrind serializes threads)
    # (without yielding each wake waits out the busy thread's timeslice,
    # 10-100 ms; Valgrind serializes threads)
    expect(p95).to be < 0.003 unless SPEC_MEMCHECK
    expect(work).to be > 100 # (the busy thread was not starved)
  end
end
