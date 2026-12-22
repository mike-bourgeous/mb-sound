RSpec.describe(MB::Sound::DropoutProbe) do
  describe MB::Sound::DropoutProbe::Analysis do
    ms = 1_000_000
    period = 512 / 48.0 # ms per write

    # A steady writer from 0 to +stall_at+ ms (render 1 ms, then waiting
    # for room), a stall of +stall+ ms before the next write, then steady
    # again.  +cpu+ is the render thread's CPU during the stall.
    let(:build) {
      ->(stall_at: 200.0, stall: 100.0, cpu: 1.0, limit: 2400, wait_through: false) {
        writes = []
        cpu_total = 0.0
        t = 0.0
        while t < stall_at + stall + 50
          stalled = t >= stall_at && writes.none? { |w| w[:stalled] }
          render = stalled ? stall : 1.0
          cpu_total += stalled ? cpu : 1.0
          enter = (t + render) * ms
          wait = stalled ? 0.0 : period - 1.0
          wait = wait_through if wait_through && stalled
          room = enter + wait * ms
          writes << {
            enter: enter.round, exit: (room + 0.02 * ms).round, wait: (wait * ms + 0.01 * ms).round, room: wait > 0 ? room.round : 0,
            back: wait > 0 ? (room + 0.01 * ms).round : 0, pull: wait > 0 ? (room - 0.05 * ms).round : 0,
            cpu_enter: (cpu_total * ms).round, cpu_exit: ((cpu_total + 0.02) * ms).round,
            queued: limit - 512, limit: limit, frames: 512, stalled: stalled,
          }
          t = (room + 0.02 * ms) / ms
        end
        writes
      }
    }

    let(:stall_start) { ->(writes) { writes.find { |w| w[:stalled] }.then { |w| writes[writes.index(w) - 1][:exit] } } }

    def ctx(writes, t, **extra)
      gap = { start: t, end: t + 20 * 1_000_000, since: 2_666_666, frames: 128, available: 0, short: 960, pulls: 8, limit: 2400, write_pos: 0, underrun: 1, late: 2_666_666, late_at: t - 2_666_666 }
      {
        gap: gap, writes: writes.map { |w| w.except(:stalled) }, threads: [], gc: [], samples: [], episodes: [],
        rate: 48000.0, buffer: 512, first_write: t - 10_000 * 1_000_000, limit_before: 2400, ended: false,
      }.merge(extra)
    end

    it 'blames the render thread when it was busy rendering through the window' do
      w = build.(cpu: 100.0)
      s = stall_start.(w)
      r = described_class.classify(ctx(w, s + 45 * ms))
      expect(r[:cause]).to eq(:render)
      expect(r[:components][:cpu_ms]).to be > 40
      expect(r[:detail]).to include('render thread cpu')
    end

    it 'blames the GVL when the render thread waited for it, naming the holder' do
      w = build.(cpu: 1.0)
      s = stall_start.(w)
      threads = [{ thread: 'render', holder: 'ui', a: s + 0.5 * ms, b: s + 1 * ms, c: s + 99 * ms }]
      r = described_class.classify(ctx(w, s + 45 * ms, threads: threads))
      expect(r[:cause]).to eq(:gvl)
      expect(r[:detail]).to include('held by ui')
      expect(r[:components][:gvl_by]).to include('ui' => be > 40)
    end

    it 'gives the whole GVL wait when it ran past the window before the gap' do
      # (his 2026-11-21 session: each wait was 77-132 ms, the reports said
      # 41-45 ms, the part inside the 60.7 ms window)
      w = build.(cpu: 1.0)
      s = stall_start.(w)
      threads = [{ thread: 'render', holder: 'main', a: s + 0.5 * ms, b: s + 1 * ms, c: s + 99 * ms }]
      r = described_class.classify(ctx(w, s + 45 * ms, threads: threads))
      expect(r[:cause]).to eq(:gvl)
      expect(r[:components][:gvl_wait_ms]).to eq(98.0)
      expect(r[:components][:gvl_wait_by]).to eq('main')
      expect(r[:components][:gvl_ms]).to be < 50
      expect(r[:detail]).to match(/waited 98\.0 ms for the GVL in one wait \(4\d\.\d of it .*\), held by main/)
    end

    it 'blames GC on another thread over the GVL wait it caused, and GC on the render thread over its CPU' do
      w = build.(cpu: 1.0)
      s = stall_start.(w)
      threads = [{ thread: 'render', holder: nil, a: s + 0.5 * ms, b: s + 1 * ms, c: s + 99 * ms }]
      gc = [{ thread: nil, a: s + 1 * ms, b: s + 98 * ms, major: true }]
      r = described_class.classify(ctx(w, s + 45 * ms, threads: threads, gc: gc))
      expect(r[:cause]).to eq(:gc)
      expect(r[:detail]).to start_with('major:').and include('another thread')

      w = build.(cpu: 100.0)
      s = stall_start.(w)
      gc = [{ thread: 'render', a: s + 2 * ms, b: s + 95 * ms, major: false }]
      r = described_class.classify(ctx(w, s + 45 * ms, gc: gc))
      expect(r[:cause]).to eq(:gc)
      expect(r[:detail]).to start_with('minor:').and include('on the render thread')
    end

    it 'blames a lock when the render thread was blocked off the GVL outside #write' do
      w = build.(cpu: 1.0)
      s = stall_start.(w)
      threads = [{ thread: 'render', holder: nil, a: s + 0.5 * ms, b: s + 99 * ms, c: s + 99.1 * ms }]
      r = described_class.classify(ctx(w, s + 45 * ms, threads: threads))
      expect(r[:cause]).to eq(:lock)
    end

    it 'blames the system when the render thread was not running, or the probe saw the machine stall' do
      w = build.(cpu: 1.0)
      s = stall_start.(w)
      r = described_class.classify(ctx(w, s + 45 * ms))
      expect(r[:cause]).to eq(:system)
      expect(r[:detail]).to include('the probe saw nothing')

      # The VM's minute stall: the CPU itself ran slow, so the render
      # thread looks busy, but the probe outside the GVL stalled too
      w = build.(cpu: 100.0)
      s = stall_start.(w)
      r = described_class.classify(ctx(w, s + 45 * ms, episodes: [{ start: s, duration: 90 * ms, stall: 60 * ms }]))
      expect(r[:cause]).to eq(:system)
      expect(r[:detail]).to include('probe episode stalled 60.0 ms')
    end

    it 'blames the system when the device thread itself stalled and caught up, even with the writer waiting' do
      w = build.(cpu: 1.0, stall: 1.0, wait_through: 100.0)
      s = stall_start.(w)
      c = ctx(w, s + 45 * ms)
      c[:gap][:late] = 150 * ms
      r = described_class.classify(c)
      expect(r[:cause]).to eq(:system)
      expect(r[:detail]).to include('device thread itself was stalled 150.0 ms')
    end

    it 'blames the device when the writer was waiting for room' do
      w = build.(cpu: 1.0, stall: 1.0, wait_through: 100.0)
      s = stall_start.(w)
      r = described_class.classify(ctx(w, s + 45 * ms))
      expect(r[:cause]).to eq(:device)
    end

    # (start-underrun-1: the realtime stacks: example's dropout was blamed
    # on the device in 5 of 50 quiet runs.)  A 1440-frame queue of
    # 512-frame writes: the writer found room just as another thread took
    # the GVL for 100 ms, so it was away only the 19.3 ms the queue held
    # after its write, under half the 40.7 ms window
    it 'blames the GVL, not the device, when the writer was held right after it found room on a short queue' do
      room = 1_000 * ms
      enter = room - 10 * ms
      writes = (0...10).map { |k|
        e = enter - (10 - k) * period * ms
        { enter: e.round, exit: (e + period * ms - 0.5 * ms).round, wait: ((period - 0.6) * ms).round, room: (e + period * ms - 0.6 * ms).round,
          back: (e + period * ms - 0.55 * ms).round, pull: (e + period * ms - 0.65 * ms).round,
          cpu_enter: (k * 0.1 * ms).round, cpu_exit: (k * 0.1 * ms + 0.02 * ms).round, queued: 928, limit: 1440, frames: 512 }
      }
      back = room + 100 * ms
      writes << { enter: enter.round, exit: (back + 0.02 * ms).round, wait: (back - enter).round, room: room.round, back: back.round, pull: (room - 0.05 * ms).round,
                  cpu_enter: (1.0 * ms).round, cpu_exit: (1.02 * ms).round, queued: 928, limit: 1440, frames: 512 }
      writes << writes.last.merge(enter: (back + 0.1 * ms).round, exit: (back + 0.2 * ms).round, wait: 0, room: 0, back: 0, pull: 0,
                                  cpu_enter: (1.1 * ms).round, cpu_exit: (1.12 * ms).round, queued: 0)
      t = (room + 19.0 * ms).round
      threads = [{ thread: 'render', holder: 'main', a: (enter + 0.01 * ms).round, b: (room + 0.01 * ms).round, c: back.round }]
      c = ctx(writes, t, threads: threads, limit_before: 1440)
      c[:gap] = c[:gap].merge(limit: 1440, frames: 128, available: 32)
      r = described_class.classify(c)
      expect(r[:components][:away_ms]).to be < 0.5 * r[:window_ms] # (what the old test blamed on the device)
      expect(r[:cause]).to eq(:gvl)
      expect(r[:detail]).to include('held by main')

      # Still waiting for room when it ran dry: the device's
      writes[-2] = writes[-2].merge(room: t + (5 * ms).round, back: t + (5.05 * ms).round, wait: t + (5.05 * ms).round - enter.round, exit: t + (5.1 * ms).round)
      c = ctx(writes, t, threads: [], limit_before: 1440)
      c[:gap] = c[:gap].merge(limit: 1440)
      expect(described_class.classify(c)[:cause]).to eq(:device)
    end

    # (fixes-19: after `latency :low` the probe watched the old Session's
    # render thread, so the new one's 10 ms waits for the GVL after room
    # had no thread log and read as "not running (system)")
    it 'blames the GVL from the write trace when the thread log has no wait (the render thread not watched)' do
      step = 256 / 48.0 # (:low: 256-frame writes, a 512-frame queue)
      writes = []
      e = 900 * ms
      12.times do |k|
        room = e + (step - 0.15) * ms
        back = room + (k == 11 ? 10 : 0.05) * ms # (the last one waits 10 ms for the GVL after room)
        writes << { enter: e.round, exit: (back + 0.02 * ms).round, wait: (back - e).round, room: room.round, back: back.round, pull: (room - 0.02 * ms).round,
                    cpu_enter: (k * 0.1 * ms).round, cpu_exit: (k * 0.1 * ms + 0.02 * ms).round, queued: 512, limit: 512, frames: 256 }
        e = back + 0.1 * ms
      end
      room = writes.last[:room]
      writes << writes.last.merge(enter: e.round, exit: (e + 0.1 * ms).round, wait: 0, room: 0, back: 0, pull: 0,
                                  cpu_enter: (1.3 * ms).round, cpu_exit: (1.32 * ms).round, queued: 256)
      t = (room + step * ms).round
      c = ctx(writes, t, threads: [], limit_before: 512, buffer: 256)
      c[:gap] = c[:gap].merge(limit: 512, frames: 128, available: 0)
      r = described_class.classify(c)
      expect(r[:cause]).to eq(:gvl)
      expect(r[:detail]).to include('unwatched')
      expect(r[:components][:system_ms]).to be < 1
    end

    it 'blames a queue shrink when the queue before it would have covered the lateness' do
      w = build.(cpu: 60.0, stall: 60.0)
      s = stall_start.(w)
      r = described_class.classify(ctx(w, s + 45 * ms, limit_before: 4080))
      expect(r[:cause]).to eq(:queue_shrink)
      expect(r[:after_shrink]).to eq(true)
      expect(r[:detail]).to include('85 -> 50 ms')

      r = described_class.classify(ctx(w, s + 45 * ms))
      expect(r[:cause]).to eq(:render)
      expect(r[:after_shrink]).to eq(false)
    end

    it 'counts YJIT compile time from cumulative samples' do
      w = build.(cpu: 100.0)
      s = stall_start.(w)
      samples = [{ mono: s - 100 * ms, yjit_ns: 0 }, { mono: s + 100 * ms, yjit_ns: 180 * ms }]
      r = described_class.classify(ctx(w, s + 45 * ms, samples: samples))
      expect(r[:cause]).to eq(:yjit)
    end

    it 'calls early dropouts startup and gaps after the last write idle' do
      w = build.(cpu: 100.0)
      s = stall_start.(w)
      expect(described_class.classify(ctx(w, s + 45 * ms, first_write: s - 1_000 * ms))[:cause]).to eq(:startup)
      expect(described_class.classify(ctx(w.select { |x| x[:enter] < s }, s + 45 * ms, ended: true))[:cause]).to eq(:idle)
    end

    it 'calls a window with no part standing out unexplained' do
      w = build.(cpu: 33.0)
      s = stall_start.(w)
      threads = [{ thread: 'render', holder: 'main', a: s + 15 * ms, b: s + 30 * ms, c: s + 45 * ms }]
      r = described_class.classify(ctx(w, s + 45 * ms, threads: threads, episodes: []))
      expect(r[:cause]).to eq(:unexplained)
    end
  end

  # (hardware test 2 of live knobs M4: the first `dropouts` failed on its
  # folder)
  it 'stops the output trace when the system probe cannot start' do
    calls = []
    out = MB::Sound::NullOutput.new(channels: 1, sleep: :virtual)
    out.define_singleton_method(:trace_start) { |*| calls << :start }
    out.define_singleton_method(:trace_stop) { calls << :stop }
    out.define_singleton_method(:underruns) { 0 }
    json = tmp_path('blocked.json')
    FileUtils.mkdir_p(File.dirname(json))
    File.write(json.to_s.sub(/\.json\z/, '') + '-latency', 'a file in the way')
    probe = described_class.new(MB::Sound::Session.new(output: out, realtime: false), json: json, quiet: true)
    before = Thread.list
    expect { probe.start }.to raise_error(SystemCallError)
    expect(calls).to eq(%i[start stop])
    expect((Thread.list - before).map(&:name)).to eq([])
    expect(probe.running?).to eq(false)
  end

  # A realtime Session on miniaudio's null device (the trace needs a
  # DeviceOutput), with a stall injected on the render thread
  # (fixes-19: after `latency :low` a new output's start dropout read as
  # "the queue went 50 -> 11 ms" (the old output's queue), and the new
  # render thread was watched up to a second late)
  it 'starts over with the limits of a new output and watches a new render thread at the next poll' do
    a = MB::Sound::NullOutput.new(channels: 2, sleep: :virtual, buffer_size: 256)
    session = MB::Sound::Session.new(output: a, realtime: false)
    probe = described_class.new(session, system: false, quiet: true)
    probe.send(:attach_output)
    probe.instance_variable_get(:@limit_history) << [1, 2400]
    session.instance_variable_set(:@output, MB::Sound::NullOutput.new(channels: 2, sleep: :virtual, buffer_size: 256))
    probe.send(:attach_output)
    expect(probe.instance_variable_get(:@limit_history)).to eq([])
    expect(probe.send(:render_moved?)).to eq(false) # (no render thread)
    render = Thread.new { sleep }
    allow(session).to receive(:render_thread).and_return(render)
    expect(probe.send(:render_moved?)).to eq(true)
    probe.instance_variable_set(:@slots, [['render', render]])
    expect(probe.send(:render_moved?)).to eq(false)
  ensure
    render&.kill&.join
    session&.close
  end

  describe MB::Sound::DropoutProbe::GCLog do
    it 'records each collection with its steps by thread, whether it was a major and why, and allocation per second' do
      t0 = MB::Sound::DropoutProbe.mono_ns
      log = described_class.new(t0, GC.count)
      GC.start(full_mark: true, immediate_sweep: true)
      full = GC.count
      log.step(full, 'main', t0 + 1_000_000, t0 + 3_000_000)
      log.step(full, nil, t0 + 4_000_000, t0 + 4_500_000)
      log.poll(t0 + 100_000_000, 1_000_000)
      GC.start(full_mark: false, immediate_sweep: true)
      minor = GC.count
      log.poll(t0 + 1_200_000_000, 3_000_000)
      log.poll(t0 + 2_300_000_000, 4_000_000)

      a = log.to_a.to_h { |c| [c[:count], c] }
      # (major_by names the first reason Ruby found: force, or a limit
      # already passed, as oldmalloc)
      expect(a[full]).to include(major: true, major_by: a_kind_of(String), gc_by: 'method', ms: 2.5, longest_ms: 2.0, steps: 2, t_s: 0.001)
      expect(a[full][:by]).to eq('main' => 2.0, 'another thread' => 0.5)
      expect(a[minor]).to include(major: false, major_by: nil, gc_by: 'method', steps: 0, t_s: 1.2)

      s = log.summary
      expect(s[:major][:count]).to be >= 1
      expect(s[:major_by].values.sum).to eq(s[:major][:count])
      expect(s[:minor][:count]).to be >= 1
      expect(log.seconds.map { |r| r[:second] }).to eq([0, 1])
      expect(log.seconds.map { |r| r[:yjit_ms] }).to eq([2.0, 1.0])
      expect(log.seconds[0][:collections]).to be >= 1
      expect(log.seconds[0][:allocated]).to be > 0
      expect(log.text_lines.join("\n")).to include('majors ', 'majors by: ', 'objects allocated per second')
    end
  end

  it 'traces a live Session, finds an injected render stall, and writes its log' do
    output = MB::Sound::DeviceOutput.new(channels: 1, backends: [:null], latency: 0.03, buffer_size: 512, adaptive: false)
    session = MB::Sound::Session.new(output: output)
    json = tmp_path('dropouts.json')
    begin
      session.add(0.1.constant, name: :quiet)
      Thread.pass until session.running?
      stall = false
      tap = session.add_tap { |_| (stall = false; MB::Sound::FastLatency.spin(0.12)) if stall }
      probe = described_class.start(session, json: json, system: false, quiet: true, settle: 0.3, startup: 0)
      sleep 0.4
      stall = true
      t = MB::U.clock_now
      Thread.pass while probe.dropouts.empty? && MB::U.clock_now - t < 5
      session.remove_tap(tap)
      probe.stop
    ensure
      session.close
      MB::Sound.rewind
    end

    expect(probe.dropouts.map { |d| d[:result][:cause] }).to include(:render)
    expect(probe.totals[:writes]).to be > 20
    data = JSON.parse(File.read(json))
    expect(data['summary']['causes']).to include('render')
    d = data['dropouts'].find { |x| x['cause'] == 'render' }
    expect(d['context']['writes']).not_to be_empty
    expect(d['short_ms']).to be > 0
    expect(File.read(json.sub(/\.json\z/, '.csv')).lines.length).to be >= 2
    expect(File.read(json.sub(/\.json\z/, '.txt'))).to include('Likely causes:', 'render overrun')
    expect(data).to include('gc_collections', 'gc_seconds')
    expect(data['summary']['gc']['kinds']).to include('minor', 'major', 'major_by', 'alloc_per_s')
  end

  # (his 2026-11-21 session: the console's thread held the GVL in C code,
  # beyond Ruby's timeslice; stacks: says where)
  it 'with stacks:, records where the thread holding the GVL was while the render thread waited',
     memcheck_skip: 'Valgrind serializes threads; GVLProbe stacks run in fast_ui_spec' do
    output = MB::Sound::DeviceOutput.new(channels: 1, backends: [:null], latency: 0.03, buffer_size: 512, adaptive: false)
    session = MB::Sound::Session.new(output: output)
    json = tmp_path('dropouts.json')
    begin
      session.add(0.1.constant, name: :quiet)
      Thread.pass until session.running?
      probe = described_class.start(session, json: json, system: false, quiet: true, settle: 0.3, startup: 0, stacks: 0.01)
      expect(probe.inspect).to match(/\A#<MB::Sound::DropoutProbe probe running [\d.]+ s, 0 dropouts -> .*dropouts\.json>\z/)
      sleep 0.3
      # (this thread is Thread.main: the probe watches it as 'main').  The
      # render thread's wait for the GVL starts when the null device makes
      # room, up to about 20 ms into the spin (its pulls come every 10 ms),
      # so 150 ms keeps the whole wait over 100 ms (it was 0.12 s: waits of
      # 101.7-119.6 ms measured)
      MB::Sound::FastLatency.spin(0.15)
      t = MB::U.clock_now
      sleep 0.01 while probe.dropouts.empty? && MB::U.clock_now - t < 5
      probe.stop
    ensure
      session.close
      MB::Sound.rewind
    end

    st = probe.stacks
    expect(st).not_to be_empty
    expect(st.map { |s| s[:holder] }).to include('main')
    expect(st.flat_map { |s| s[:ruby] }.join("\n")).to include('spin')
    d = probe.dropouts.find { |x| x[:result][:cause] == :gvl }
    expect(d).not_to be_nil
    expect(d[:result][:components][:gvl_wait_ms]).to be > 100
    text = File.read(json.sub(/\.json\z/, '.txt'))
    expect(text).to include('Where GVL holders were while the render thread waited', 'in one wait')
    expect(JSON.parse(File.read(json))['stacks']).not_to be_empty
  end
end
