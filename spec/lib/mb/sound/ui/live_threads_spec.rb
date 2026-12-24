require_relative '../../../../support/ui_helpers'

# The live-threads guard (ui-perf-2): with a live Session playing and a
# screen up (the tiles, then the sound-design screen on a designed track),
# every Ruby thread the screen and the Session started is the render thread,
# a yielder (FastUI::GVLYield: it hands the GVL to the render thread the
# moment that wakes; UI::Yielding), or listed in ALLOWED with the reason it
# may hold the GVL without yielding.  A new thread on a live path (a worker,
# a poll, a probe) fails here until it joins the yielders or gets a reason.
# The table of threads is in design/notes/terminal_ui.md ("Threads of a
# live screen").
RSpec.describe('live threads with a screen up', :aggregate_failures) do
  # Thread names allowed not to yield, with why.
  ALLOWED_LIVE_THREADS = {
    'MB::Term pty' => 'blocks in read; feeds the console pty\'s bytes to the C VT in short calls (mb-term)',
    'MB::Term REPL' => 'the console\'s own Pry thread: yields while a line is typed (UI::ConsoleYield), not while the maintainer\'s lines run (his call)',
    'MB::Term command' => 'waits for a command child (ReplHost :command mode); never runs Ruby work',
    'mb-sound-warm-wait' => 'joins a warming worker (the worker itself yields); never runs Ruby work',
    'MB::Sound::UI keys' => 'one short take-over of the inspected keys at screen start, then ends',
    'MB::Sound::UI perf capture' => 'ui.perf :capture: sleeps between scripted keys (a diagnostic the maintainer starts)',
  }.freeze

  around do |ex|
    # (preview workers on their threads, as live; specs render inline)
    was = MB::Sound::UI::PatchRender.inline
    MB::Sound::UI::PatchRender.inline = false
    ex.run
  ensure
    MB::Sound::UI::PatchRender.inline = was
  end

  after do
    @tiles&.stop
    @term&.close
    @pump&.kill&.join
    @session&.close
    MB::Sound::UI::Inspect.target = nil
    MB::Sound.rewind
  end

  # Threads started since +base+, sampled every 20 ms for +seconds+: each
  # one neither the render thread nor a yielder nor allowed, with where it
  # was made.  A thread counts when two samples in a row see it so: a
  # worker joins the yielders in its first lines (ChartWorker#run), and a
  # loaded machine once let one sample land before that (the chart
  # worker, seed 47008 of the UI directory, 2026-11-18).
  def stragglers(base, seconds)
    gy = MB::Sound::FastUI::GVLYield
    found = {}
    seen = {}.compare_by_identity
    t0 = MB::U.clock_now
    while MB::U.clock_now - t0 < seconds
      yielders = gy.yielders
      # (yielders that follow another thread, or none, yield to nobody:
      # a new Session's render thread was followed only once a painter's
      # frame saw it; fixes-19)
      if !yielders.empty? && @session.render_thread&.alive? && !gy.priority.equal?(@session.render_thread)
        found['(GVLYield.priority is not the render thread)'] ||= gy.priority.inspect
      end
      now = {}.compare_by_identity
      (Thread.list - base - [@pump]).each do |t|
        next if t.equal?(@session.render_thread) || yielders.include?(t) || ALLOWED_LIVE_THREADS.key?(t.name.to_s)
        next if t.inspect.include?('/spec/') # (the spec's own: the fake terminal's reader)
        next unless t.alive?

        now[t] = true
        found[t.name.to_s] ||= t.inspect[%r{/\S+:\d+}] if seen.key?(t)
      end
      seen = now
      sleep 0.02
    end
    found
  end

  it 'starts no thread that holds the GVL without yielding to the render thread (tiles, then the sound screen)' do
    skip 'needs FastUI::GVLYield' unless MB::Sound::UI::Yielding.available?

    base = Thread.list
    out = MB::Sound::NullOutput.new(channels: 2, sleep: :virtual, buffer_size: 256)
    @session = MB::Sound::Session.new(output: out, realtime: true)
    MB::Sound::Session.with_context(session: @session) do
      MB::Sound.module_eval('track :bass, L.inst.acid; bg :bass, seq(E1, E1, G1, A1).n8.loop.legato(0.5)')
    end
    @session.schedule(0) {} # (the scheduler thread)
    # (the virtual clock: 20 ms of audio every 10 ms of wall time)
    @pump = Thread.new { loop { out.consume(0.02); sleep 0.01 } }
    expect(wait_until { @session.running? }).to eq(true)

    @tiles, @term = ui_tiles(:tiles, session: @session)
    expect(@term.wait_for('t> ')).to eq(true)
    # (the painter joins once it follows the render thread)
    expect(wait_until { MB::Sound::FastUI::GVLYield.yielders.include?(@tiles.thread) }).to eq(true)
    tiles = stragglers(base, 0.6)
    expect(Thread.list.map { |t| t.name.to_s }).to include('MB::Sound::Session scheduler', 'MB::Sound::UI input')
    @tiles.stop
    @term.close

    MB::Sound::UI::Inspect.target = { track: :bass }.freeze
    @tiles, @term = ui_tiles(:sound, rows: 40, cols: 120, session: @session)
    expect(@term.wait_for('diode')).to eq(true), @term.text # (the inspector shows the acid voice)
    expect(wait_until { Thread.list.any? { |t| t.name.to_s.match?(/\Amb-sound .* render\z/) } }).to eq(true), Thread.list.map(&:name).inspect # (a preview worker)
    sound = stragglers(base, 1.0)

    expect(tiles).to eq({}), "threads on the tiles that neither yield nor have a reason in ALLOWED_LIVE_THREADS: #{tiles.inspect}"
    expect(sound).to eq({}), "threads on the sound screen that neither yield nor have a reason in ALLOWED_LIVE_THREADS: #{sound.inspect}"
  end

  # (perf-mac-1: the console's `dropouts` probe and its system probe's
  # consumer ran whole timeslices against the render thread, 10.5 ms
  # waits on :low's 11 ms queue, so the probe caused dropouts it reported)
  it 'starts no thread that holds the GVL without yielding when the console probes dropouts' do
    skip 'needs FastUI::GVLYield' unless MB::Sound::UI::Yielding.available?

    out = MB::Sound::NullOutput.new(channels: 2, sleep: :virtual, buffer_size: 256)
    @session = MB::Sound::Session.new(output: out, realtime: true)
    @session.add(0.1.constant, name: :quiet)
    @pump = Thread.new { loop { out.consume(0.02); sleep 0.01 } }
    expect(wait_until { @session.running? }).to eq(true)

    base = Thread.list
    probe = MB::Sound::DropoutProbe.start(@session, system: true, quiet: true, announce: false)
    expect(Thread.list.map { |t| t.name.to_s }).to include('dropout-probe', 'latency-consumer')
    found = stragglers(base, 0.6)
    expect(found).to eq({}), "probe threads that neither yield nor have a reason in ALLOWED_LIVE_THREADS: #{found.inspect}"
  ensure
    probe&.stop
  end

  # (dropouts-real-1: the maintainer's evening; the take's autosave each
  # minute and a build knob turned on the surface held the render thread's
  # GVL for a timeslice at a time)
  it 'has the threads that only work now and then yield while they do (the autosave, the surface\'s actions)' do
    skip 'needs FastUI::GVLYield' unless MB::Sound::UI::Yielding.available?

    out = MB::Sound::NullOutput.new(channels: 2, sleep: :virtual, buffer_size: 256)
    allow(MB::Sound::Session).to receive(:existing).and_return(@session = MB::Sound::Session.new(output: out, realtime: true))
    @session.add(0.1.constant, name: :quiet)
    @pump = Thread.new { loop { out.consume(0.02); sleep 0.01 } }
    expect(wait_until { @session.running? }).to eq(true)

    seen = Queue.new
    look = ->(who) { seen << [who, MB::Sound::FastUI::GVLYield.yielders.include?(Thread.current), MB::Sound::FastUI::GVLYield.priority.equal?(@session.render_thread)] }
    take = MB::Sound::Take.new(session: @session)
    take.define_singleton_method(:to_ruby) { |**| look.(Thread.current.name); '' }
    take.autosave!(every: 0.01, dir: tmp_path('autosave'))
    expect(seen.pop(timeout: MB::Sound::Take::Versions::STATUS_TIMEOUT + 5)).to eq(['take autosave', true, true])
    # (stop_autosave waits a second for its thread, which a full machine can
    # keep off the CPU longer: a last look came after the clear once)
    saver = Thread.list.find { |t| t.name == 'take autosave' }
    take.stop_autosave(save: false)
    expect(wait_until { !saver&.alive? }).to eq(true)
    seen.clear

    profile = MB::Sound::BControl::Profile.new
    model = MB::Sound::Surface::Model.new(profile.controls, shift: profile.shift)
    mapper = MB::Sound::Surface::Mapper.new(model, MB::Sound::Surface::SessionSide.new(@session), out: ->(_) {})
    mapper.send(:enqueue) { look.(Thread.current.name) }
    expect(seen.pop(timeout: 5)).to eq(['surface actions', true, true])
  ensure
    take&.stop_autosave(save: false)
    mapper&.close
  end
end
