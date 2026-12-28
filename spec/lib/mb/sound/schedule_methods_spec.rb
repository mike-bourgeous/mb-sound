RSpec.describe(MB::Sound::ScheduleMethods) do
  # 120 BPM at 48kHz: one bar is 96000 frames
  let(:transport) { MB::Sound::Sequence::Transport.new(bpm: 120) }
  let(:output) { MB::Sound::NullOutput.new(channels: 2, sleep: false) }
  let(:session) { MB::Sound::Session.new(master_gain: 1, output: output, transport: transport, buffer_size: 800, realtime: false) }

  # Runs the block with +session+ as the current session.
  def within(&block)
    MB::Sound::Session.with_context(session: session, &block)
  end

  # Renders +frames+ frames and returns channel 0.
  def run(frames)
    SpecBuffers.join(Array.new(frames / 800) { session.process_buffer[0].dup })
  end

  # Returns [sample index, value] for each change in +data+.
  def changes(data)
    data.to_a.each_with_index.select { |v, i| i == 0 || v != data[i - 1] }.map { |v, i| [i, v] }
  end

  describe '#at_bar' do
    it 'runs the block ahead of time and applies its commands exactly on the bar' do
      ran_at = nil
      within do
        MB::Sound.bg(:a, 1.constant)
        MB::Sound.at_bar(2) do
          ran_at = transport.position
          MB::Sound.bg(:b, 2.constant)
          MB::Sound.stop(:a, fade: 0)
        end
      end

      data = run(96000 * 2)
      expect(ran_at).to be < 1
      expect(changes(data)).to eq([[0, 1], [96000, 2]])
      expect(session.stopped.keys).to eq([:a])
    end

    it 'accepts a beat within the bar' do
      within do
        MB::Sound.bg(:a, 0.constant)
        MB::Sound.at_bar(1, beat: 3) { MB::Sound.bg(:b, 1.constant) }
      end
      expect(changes(run(96000))).to eq([[0, 0], [48000, 1]])
    end

    it 'waits for something to be playing' do
      ran = false
      within { MB::Sound.at_bar(2) { ran = true } }
      run(96000 * 2)
      expect(ran).to eq(false)
      expect(transport.position).to eq(0)
    end

    it 'runs a block whose time has come even when nothing is playing' do
      within { MB::Sound.at_bar(1) { MB::Sound.bg(:a, 1.constant) } }
      expect(run(800)[0]).to eq(1)
    end

    it 'warns and returns nil for a bar that has passed' do
      within { MB::Sound.bg(0.constant) }
      run(96000 * 2)
      expect(MB::Sound).to receive(:warn).with(/already at bar 3/)
      expect(within { MB::Sound.at_bar(2) { } }).to be_nil
    end

    it 'is also called on_bar' do
      expect(MB::Sound.method(:on_bar)).to eq(MB::Sound.method(:at_bar))
    end

    # At 112 BPM a bar is 102857 1/7 samples, so bar lines fall between
    # samples.  Notes put an edge on the sample whose window holds it
    # (floor), so a graph launched on a bar must start on that sample too,
    # or a clip's first note lands before its first sample and is lost.
    # The MIDI transforms research (proposal §8, 2026-10-05) found the first
    # note of a looping clip launched this way missing; fixed by a967d3f8.
    it 'plays the first note of a looping clip launched on bar 3 (bar line on a sample)' do
      clip = MB::Sound.seq(MB::Sound::A2).n1.legato(1/8r).loop
      within do
        MB::Sound.bg(:a, 0.constant)
        MB::Sound.at_bar(3) { MB::Sound.bg(:b, clip.synth(voices: 1) { |v| v.gate }) }
      end
      expect(changes(run(96000 * 3)).first(2)).to eq([[0, 0], [192000, 1]])
    end

    context 'when the bar line falls between samples' do
      let(:transport) { MB::Sound::Sequence::Transport.new(bpm: 112) }
      let(:bar2) { (transport.bar_length / transport.whole_notes_per_second * 48000).floor }

      before { expect(bar2).to eq(102857) }

      # Launches +node+ on bar 2 and returns the changes in its output.
      def launch(node = nil, &block)
        within do
          MB::Sound.bg(:a, 0.constant)
          MB::Sound.at_bar(2) { MB::Sound.bg(:b, node || block.call) }
        end
        changes(run(800 * 300))
      end

      it 'plays the first note of a looping clip' do
        clip = MB::Sound.seq(MB::Sound::A2).n1.legato(1/8r).loop
        expect(launch(clip.gate).first(2)).to eq([[0, 0], [bar2, 1]])
      end

      it 'plays the first note of a looping clip made inside the block' do
        result = launch { MB::Sound.seq(MB::Sound::A2, MB::Sound::C3).n4.loop.number }
        expect(result.first(3)).to eq([[0, 0], [bar2, MB::Sound::A2.number], [bar2 + 25714, MB::Sound::C3.number]])
      end

      it 'plays the first note of a looping clip.synth' do
        clip = MB::Sound.seq(MB::Sound::A2).n1.legato(1/8r).loop
        synth = clip.synth(voices: 2) { |v| v.gate }
        expect(launch(synth).first(2)).to eq([[0, 0], [bar2, 1]])
      end

      it 'plays the first hit of a looping grid kit row' do
        kit = MB::Sound.grid(16, kick: 'x...x...x...x...')
        expect(launch(kit[:kick].loop.trigger)[1]).to eq([bar2, 0.75])
      end

      it 'starts a non-looping clip on the bar line sample' do
        expect(launch(MB::Sound.seq(MB::Sound::A2).n4.legato(1).gate)).to eq([[0, 0], [bar2, 1], [bar2 + 25714, 0]])
      end

      it 'starts a constant on the bar line sample' do
        expect(launch(1.constant)).to eq([[0, 0], [bar2, 1]])
      end

      it 'hands over from a replaced player on the bar line sample' do
        within do
          MB::Sound.bg(:a, 1.constant)
          MB::Sound.at_bar(2) { MB::Sound.bg(:a, 2.constant, fade: 0) }
        end
        expect(changes(run(800 * 300))).to eq([[0, 1], [bar2, 2]])
      end

      it 'lands a launch on the same sample as a swap' do
        c1 = MB::Sound.seq(MB::Sound::A2).n1.legato(1/8r).loop
        c2 = MB::Sound.seq(MB::Sound::C4).n1.legato(1/8r).loop
        within do
          MB::Sound.bg(:a, c1.number)
          MB::Sound.at_bar(2) { MB::Sound.swap(:a, c2) }
        end
        expect(changes(run(800 * 300))).to eq([[0, MB::Sound::A2.number], [bar2, MB::Sound::C4.number]])
      end
    end
  end

  describe '#after' do
    it 'counts bars from the next bar line' do
      times = []
      within do
        MB::Sound.bg(0.constant)
        MB::Sound.after(1) { times << MB::Sound::Session.context.time }
        MB::Sound.after(2) { times << MB::Sound::Session.context.time }
      end
      run(4000)
      within { MB::Sound.after(1) { times << MB::Sound::Session.context.time } }
      run(96000 * 2)
      expect(times).to eq([0, 1, 1])
    end

    it 'accepts Durations' do
      times = []
      within do
        MB::Sound.bg(0.constant)
        MB::Sound.after(2.bars) { times << MB::Sound::Session.context.time }
      end
      run(96000 * 2)
      expect(times).to eq([1])
    end

    it 'points a length shorter than a bar at in: (tempo-2: session fuzz guessed `after 2.beats`)' do
      expect { within { MB::Sound.after(2.beats) {} } }.to raise_error(ArgumentError, /at least 1 .*after in: 2\.beats\z/)
      expect { within { MB::Sound.after(1/2r) {} } }.to raise_error(ArgumentError, /at least 1 \(got \(1\/2\)\)\z/)
    end
  end

  describe '#every' do
    it 'repeats on bar offset + 1 of each group' do
      times = []
      within do
        MB::Sound.bg(0.constant)
        MB::Sound.every(4, offset: 3) { times << MB::Sound::Session.context.time }
      end
      run(96000 * 9)
      expect(times).to eq([3, 7])
      expect(session.scheduled.map(&:description)).to eq(['every 4 bars from bar 4'])
      expect(session.scheduled.map(&:to_s)).to eq(['every 4, offset: 3 runs next 12:1'])
    end

    it 'accepts Durations' do
      times = []
      within do
        MB::Sound.bg(0.constant)
        MB::Sound.every(2.beats, offset: 1.beat) { times << MB::Sound::Session.context.time }
      end
      run(96000)
      expect(times.first(3)).to eq([1/4r, 3/4r, 5/4r]) # blocks run up to half a bar ahead
    end

    it 'moves to the next matching bar when the timeline is seeked' do
      times = []
      within do
        MB::Sound.bg(0.constant)
        MB::Sound.every(2) { times << MB::Sound::Session.context.time }
      end
      run(96000 * 3)
      transport.seek(10.5)
      run(96000 * 2)
      expect(times).to eq([0, 2, 12])
    end
  end

  describe '#scheduled and #cancel' do
    # (ui-phase1-1: the queue pane's x needs a line that cancels what it shows)
    it 'cancels queued changes by name and kind with queued:, as one undo step, leaving a song form\'s own' do
      within do
        MB::Sound.bg(:a, 1.constant)
        run(800)
        MB::Sound.stop(:a, on: :bar)
        expect(session.queued.map(&:kind)).to eq([:stop])
        done = MB::Sound.cancel(queued: :a, kind: :stop)
        expect(done.map { |e| [e.kind, e.status] }).to eq([[:stop, :cancelled]])
        expect(session.queued).to be_empty
        expect(session.undo_steps.last.label).to eq('cancel queued: :a, kind: :stop')
      end
      run(96000 * 2)
      expect(session.players.keys).to eq([:a]) # (the stop never landed)
      within do
        MB::Sound.stop(:a, on: :bar)
        MB::Sound.cancel(queued: :a)
        session.undo(on: :now) # (before its bar: queues the stop again for it)
      end
      expect(session.queued.map(&:kind)).to eq([:stop])
      run(96000 * 2)
      expect(session.players).to be_empty

      within do
        expect { MB::Sound.cancel(queued: :a) }.to raise_error(ArgumentError, /nothing queued for :a/)
        expect { MB::Sound.cancel(kind: :stop) }.to raise_error(ArgumentError, /goes with queued:/)
        expect { MB::Sound.cancel(1, queued: :a) }.to raise_error(ArgumentError, /not both/)
        # (a change the set made itself stays)
        session.arrangement # (the set exists)
        MB::Sound::Session.with_context(session: session, source: :set) { MB::Sound.bg(:b, 2.constant, at: MB::Sound.bar(9)) }
        expect { MB::Sound.cancel(queued: :b) }.to raise_error(ArgumentError, /song form's own/)
        expect(session.queued.map(&:subject)).to eq([:b])
      end
    end

    it 'lists and cancels scheduled blocks' do
      within do
        a = MB::Sound.at_bar(5) { }
        b = MB::Sound.every(2) { }
        expect(MB::Sound.scheduled).to eq([b, a])
        expect(MB::Sound.scheduled.map(&:to_s)).to eq(['every 2 runs next 1:1', 'at_bar 5 runs 5:1'])
        expect(a.inspect).to eq("#<Schedule #{a.id}: at_bar 5 runs 5:1 (cancel #{a.id} takes it back)>")
        expect(MB::Sound.cancel(a)).to eq([a])
        expect(a.to_s).to eq('at_bar 5 cancelled')
        expect(MB::Sound.cancel(b.id)).to eq([b])
        expect(MB::Sound.scheduled).to be_empty
      end
    end

    it 'cancels every block with no arguments, or one with its handle' do
      ran = []
      h = nil
      within do
        MB::Sound.bg(:a, 0.constant)
        h = MB::Sound.at_bar(2) { ran << 2 }
        MB::Sound.at_bar(3) { ran << 3 }
        MB::Sound.at_bar(4) { ran << 4 }
      end
      expect(h.cancel).to equal(h)
      expect(h).to be_cancelled
      expect(session.scheduled.length).to eq(2)
      within { expect(MB::Sound.cancel.length).to eq(2) }
      run(96000 * 4)
      expect(ran).to eq([])
    end

    it 'cancels at_marker handles, alone or with everything (gen-ux-1)' do
      ran = []
      a = b = nil
      within do
        MB::Sound.bg(:a, 0.constant)
        a = MB::Sound.at_marker(:x) { ran << :a }
        b = MB::Sound.at_marker(:x) { ran << :b }
        MB::Sound.at_marker(:x) { ran << :c }
        MB::Sound.at_bar(2) { ran << 2 }
      end
      within { expect(MB::Sound.cancel(a)).to eq([a]) }
      expect(a).to be_cancelled
      within { expect(MB::Sound.cancel.length).to eq(3) } # at_bar 2 and the two waits
      expect(b).to be_cancelled
      within { MB::Sound.marker(:x, at: MB::Sound.bar(2)) }
      run(96000 * 3)
      expect(ran).to eq([])
    end

    it 'cancels a block handed to the runner ahead of its time' do
      ran = false
      h = nil
      within do
        MB::Sound.bg(:a, 0.constant)
        h = MB::Sound.at_bar(2) { ran = true }
      end
      # Blocks run up to half a bar ahead; render to just before that
      run(96000 / 2 - 800)
      expect(h.status).to eq(:pending)
      expect(h.to_s).to eq('at_bar 2 runs 2:1')
      run(800 * 2)
      expect(h).to be_ran
      expect(h.to_s).to eq('at_bar 2 ran 2:1')
      expect(ran).to eq(true)
    end
  end

  describe 'launch points' do
    it 'runs at_bar at in:, at:, and on: launch points' do
      times = {}
      within do
        MB::Sound.bg(:a, 0.constant)
        expect(MB::Sound.at_bar(in: 3.beats) { times[:in] = MB::Sound::Session.context.time }.to_s).to eq('at_bar in: 3 beats runs 1:4')
        MB::Sound.at_bar(at: MB::Sound.bar(2, beat: 2)) { times[:at] = MB::Sound::Session.context.time }
        MB::Sound.at_bar(2, on: 1.n2) { times[:on] = MB::Sound::Session.context.time }
      end
      run(800)
      within { MB::Sound.at_bar(on: :beat) { times[:beat] = MB::Sound::Session.context.time } }
      run(96000 * 2)
      expect(times).to eq(in: 3/4r, at: 5/4r, on: 1r, beat: 1/4r)
    end

    it 'runs after at a launch point' do
      times = []
      within do
        MB::Sound.bg(:a, 0.constant)
        MB::Sound.after(in: 1.n8) { times << MB::Sound::Session.context.time }
        MB::Sound.after(2, on: :beat) { times << MB::Sound::Session.context.time }
      end
      run(96000 * 2)
      expect(times).to eq([1/8r, 1r])
    end

    it 'starts every at a launch point' do
      times = []
      within do
        MB::Sound.bg(:a, 0.constant)
        h = MB::Sound.every(1, at: MB::Sound.bar(2, beat: 3)) { times << MB::Sound::Session.context.time }
        expect(h.to_s).to eq('every 1, at: bar(2, beat: 3) runs next 2:3')
      end
      run(96000 * 3)
      expect(times.first(2)).to eq([3/2r, 5/2r])
    end

    it 'refuses mixed forms' do
      within do
        expect { MB::Sound.at_bar(2, in: 1) { } }.to raise_error(ArgumentError, /not both/)
        expect { MB::Sound.at_bar { } }.to raise_error(ArgumentError, /launch point/)
        expect { MB::Sound.every(2, offset: 1, on: :bar) { } }.to raise_error(ArgumentError, /not both/)
        expect { MB::Sound.after(2, at: MB::Sound.bar(3)) { } }.to raise_error(ArgumentError, /not both/)
      end
    end
  end

  describe '#reset_scheduler' do
    it 'cancels every scheduled block and says so' do
      ran = false
      within do
        MB::Sound.bg(:a, 0.constant)
        MB::Sound.at_bar(2) { ran = true }
        MB::Sound.every(1) { ran = true }
        expect(MB::Sound).to receive(:warn).with('reset_scheduler: cancelled 2 scheduled blocks (at_bar 2, every 1)')
        expect(MB::Sound.reset_scheduler.length).to eq(2)
      end
      run(96000 * 2)
      expect(ran).to eq(false)
      expect(session.scheduled).to be_empty
    end

    it 'keeps quiet when nothing was scheduled' do
      expect(MB::Sound).not_to receive(:warn)
      within { expect(MB::Sound.reset_scheduler).to eq([]) }
    end
  end

  it 'changes the tempo at the scheduled time' do
    within do
      MB::Sound.bg(0.constant)
      MB::Sound.at_bar(2) { MB::Sound.tempo(240) }
    end
    run(96000 - 800)
    expect(transport.bpm).to eq(120)
    run(1600)
    expect(transport.bpm).to eq(240)
  end

  it 'changes the tuning at the scheduled time' do
    within do
      MB::Sound.bg(MB::Sound::A4.freq)
      MB::Sound.at_bar(2) { MB::Sound.tuning a4: 432 }
    end
    data = run(96000 + 1600)
    expect(changes(data)).to eq([[0, 440], [96000, 432]])
    expect(session.tuning.frequency_of(69)).to eq(432)
  end

  describe 'blocks that finish after their time' do
    after { MB::Sound.live = false }

    # A block at bar 2 (run half a bar early) that takes longer than a bar,
    # collecting one command and then (if +direct+) making a change itself
    def late_block(direct: false)
      within do
        MB::Sound.bg(:a, 1.constant)
        MB::Sound.at_bar(2) do
          MB::Sound.bg(:b, 2.constant)
          transport.advance(1) # simulate the block taking longer than a bar
          session.add(3.constant, name: :c, start_time: MB::Sound::Session.context.time) if direct
        end
      end
    end

    it 'raise LateBlock in scripts and specs, skipping the commands collected for their time' do
      late_block
      expect_any_instance_of(MB::Sound::Session::Scheduler).to receive(:warn).with(
        /bar 2 raised MB::Sound::Session::Scheduler::LateBlock: Scheduled block for bar 2 ran \d+ ms and finished 9\d\d ms after its time \(lookahead 0.50 bars\); its commands were skipped/
      )
      run(96000)
      expect(session.players.keys).to eq([:a])
      expect(session.late_blocks.map { |b| b[:description] }).to eq(['bar 2'])
      expect(session.late_blocks[0][:late]).to be_between(0.9, 1.0) # the block ran half a bar early, then took a bar
    end

    # (a jump to another section while a slow launch ran said "finished 2117 ms
    # after its time": that was the jump)
    it 'say the timeline jumped, not that they are late, where it moved while they ran, and nothing of a form\'s own' do
      MB::Sound.live = true
      jump = ->(name) {
        MB::Sound.bg(name, 2.constant)
        transport.advance(1)
        allow(session).to receive(:epoch).and_return(session.epoch + 1) # (as a seek leaves it)
      }
      said = []
      ran = []
      allow(MB::Sound).to receive(:warn) { |m| said << m }
      within { MB::Sound.bg(:a, 1.constant); MB::Sound.at_bar(2) { jump.(:b) } }
      run(96000)
      expect(said.length).to eq(1)
      expect(said[0]).to match(/LateBlock: Scheduled block for bar 2: the timeline jumped while it ran, so its commands were skipped/)
      expect(session.players.keys).to eq([:a])
      expect(session.late_blocks).to eq([])

      said.clear
      session.schedule(transport.position + 1, description: 'form: one ends', owner: :form) { ran << :c; jump.(:c) }
      run(96000 * 2)
      expect(said).to eq([])
      expect(ran).to eq([:c])
      expect(session.players.keys).to eq([:a])
    end

    it 'warn in live mode, still skipping the collected commands' do
      MB::Sound.live = true
      late_block
      expect(MB::Sound).to receive(:warn).with(/LateBlock: Scheduled block for bar 2 .* its commands were skipped/)
      run(96000)
      expect(session.players.keys).to eq([:a])
    end

    context 'with changes made directly after their time' do
      it 'raise LateChange in scripts and specs before the change lands' do
        strict = MB::Sound::Session.new(master_gain: 1, output: output, transport: transport, buffer_size: 800, realtime: false, raise_errors: true)
        MB::Sound::Session.with_context(session: strict) do
          MB::Sound.bg(:a, 1.constant)
          MB::Sound.at_bar(2) do
            transport.advance(1)
            strict.add(3.constant, name: :c, start_time: MB::Sound::Session.context.time)
          end
        end
        expect { Array.new(120) { strict.process_buffer } }.to raise_error(MB::Sound::Session::LateChange, /bg :c for 2:1 would land 9\d\d ms late: the scheduled block for bar 2 was still running/)
        expect(strict.players.keys).to eq([:a])
        expect(strict.journal.changes.map(&:subject)).to eq([:a])
      ensure
        strict&.close
      end

      it 'land late with a warning in live mode' do
        MB::Sound.live = true
        late_block(direct: true)
        warnings = []
        allow(MB::Sound).to receive(:warn) { |m| warnings << m }
        data = run(96000 * 2)
        expect(warnings.grep(/LateChange: bg :c for 2:1 would land 9\d\d ms late/).length).to eq(1)
        expect(warnings.grep(/LateBlock/).length).to eq(1)
        expect(session.players.keys).to contain_exactly(:a, :c)
        expect(data.to_a.uniq).to include(4) # 1 + 3 once :c landed
      end

      it 'land now as usual for a block whose time had already come' do
        within do
          MB::Sound.at_bar(1) { session.add(3.constant, name: :c, start_time: 0) }
        end
        expect(run(800).to_a.uniq).to eq([3])
      end
    end
  end

  describe 'lookahead' do
    let(:scheduler) { MB::Sound::Session::Scheduler.new(session, realtime: true, raise_errors: true) }

    it 'is half a bar when rendering, whatever blocks take' do
      expect(session.lookahead).to eq(:auto)
      expect(session.lookahead_bars).to eq(1/2r)
      session.instance_variable_get(:@scheduler).send(:note_duration, 3.0)
      expect(session.lookahead_bars).to eq(1/2r)
      session.lookahead = 2
      expect(session.lookahead_bars).to eq(1/2r)
    end

    it 'grows with slow blocks in a realtime session, up to 2 bars' do
      bar = transport.bar_length # 2 seconds at 120 BPM
      expect(scheduler.lookahead_whole_notes).to eq(bar / 2)
      scheduler.send(:note_duration, 0.2) # 2 * 0.2 + 0.1 < 1 s
      expect(scheduler.lookahead_whole_notes).to eq(bar / 2)
      scheduler.send(:note_duration, 0.7) # 2 * 0.7 + 0.1 = 1.5 s
      expect(scheduler.lookahead_whole_notes).to be_within(1r / MB::Sound::Session::Scheduler::LOOKAHEAD_GRID).of(bar * 3 / 4)
      expect(scheduler.lookahead_whole_notes).to be >= bar * 3 / 4 - 1e-12 # (rounded up)
      # (a small denominator: comparisons with entries' times make no Bignums; jit-gc-1)
      expect(scheduler.lookahead_whole_notes.denominator).to be <= MB::Sound::Session::Scheduler::LOOKAHEAD_GRID
      scheduler.send(:note_duration, 5)
      expect(scheduler.lookahead_whole_notes).to eq(bar * 2)
      17.times { scheduler.send(:note_duration, 0.01) } # the slow ones age out
      expect(scheduler.lookahead_whole_notes).to eq(bar / 2)
    end

    it 'can be a fixed number of bars or a Duration' do
      scheduler.send(:note_duration, 5)
      scheduler.lookahead = 1
      expect(scheduler.lookahead_whole_notes).to eq(transport.bar_length)
      scheduler.lookahead = 1.beat
      expect(scheduler.lookahead_whole_notes).to eq(1/4r)
      expect { scheduler.lookahead = 0 }.to raise_error(ArgumentError, /Lookahead/)
      expect { scheduler.lookahead = :soon }.to raise_error(ArgumentError, /Lookahead/)
    end
  end

  it 'prints errors from scheduled blocks and keeps playing' do
    within do
      MB::Sound.bg(:a, 1.constant)
      MB::Sound.at_bar(1, beat: 2) { raise 'oops' }
    end
    expect_any_instance_of(MB::Sound::Session::Scheduler).to receive(:warn).with(/beat 2 raised RuntimeError: oops/)
    expect(run(96000).to_a.uniq).to eq([1])
  end

  it 'shows when scheduled stops will happen' do
    within do
      MB::Sound.bg(:a, 1.constant)
      MB::Sound.at_bar(3) { MB::Sound.stop(:a, fade: 0) }
    end
    run(168000) # past the block's early run, before bar 3
    expect(session.players[:a]).to end_with('(stops at bar 3)')
    run(96000)
    expect(session.players).to be_empty
  end

  # (fixes-26) A realtime Session on a virtual clock renders as fast as
  # its waiter consumes, while blocks run on the scheduler thread a
  # lookahead ahead: a scheduler thread that started a block late (a
  # loaded machine) saw the timeline carried past the block's time, which
  # wall time would not have done (fixes-25's form start race).
  # Internal.wait_audio now waits for blocks handed to the scheduler thread
  # before it lets more audio through.  SchedulerDelay
  # (spec/support/scheduler_delay.rb) makes the thread start each block
  # late by the wall clock.
  describe 'on a virtual clock (Internal.wait_audio)' do
    let(:out) {
      Class.new(MB::Sound::NullOutput) {
        def written = @written ||= []
        def write(data)
          written << data[0].dup
          super
        end
      }.new(channels: 1, sleep: :virtual, buffer_size: 256)
    }
    let(:rt) { MB::Sound::Session.new(master_gain: 1, output: out, transport: transport, channels: 1, realtime: true, safety_limiter: false, monitor: false) }

    after do
      rt.close
      MB::Sound.rewind
    end

    it 'waits for a block the scheduler thread starts late, so its commands land on their bar' do
      MB::Sound::Session.with_context(session: rt) do
        MB::Sound.bg(:a, 1.constant)
        MB::Sound.at_bar(2) { MB::Sound.bg(:b, 2.constant) }
      end
      SchedulerDelay.with(0.2) do
        # (RSpec's output matcher: this file's +output+ is a let)
        expect { MB::Sound::Internal.wait_audio(rt, 2.2) }.not_to RSpec::Matchers.instance_method(:output).bind_call(self).to_stderr
      end
      data = SpecBuffers.join(out.written)
      expect(changes(data[0...(96000 * 1.1).round])).to eq([[0, 1], [96000, 3]])
      expect(rt.instance_variable_get(:@scheduler).handed?).to eq(false)
    end

    it 'lets the same frames through in steps as in one consume, and waits for nothing on a session with no blocks' do
      MB::Sound::Session.with_context(session: rt) { MB::Sound.bg(:a, 1.constant) }
      MB::Sound::Internal.wait_audio(rt, 0.0123)
      expect(out.frames_consumed).to eq((0.0123 * 48000).round)
      MB::Sound::Internal.wait_audio(rt, 0)
      expect(out.frames_consumed).to eq((0.0123 * 48000).round)
      expect(out.frames_written).to be >= out.frames_consumed + out.ahead
    end
  end

  describe 'with the default realtime session' do
    before do
      @output_type_was = ENV['OUTPUT_TYPE']
      ENV['OUTPUT_TYPE'] = 'null'
    end
    after do
      MB::Sound::Session.default.close
      MB::Sound.bpm(120)
      MB::Sound.rewind
      # (put back as it was: deleting it sent later specs in the process,
      # e.g. perf_spec's capture runs, to a real device that a container
      # doesn't have)
      @output_type_was.nil? ? ENV.delete('OUTPUT_TYPE') : ENV['OUTPUT_TYPE'] = @output_type_was
    end

    it 'runs scheduled blocks on the scheduler thread' do
      MB::Sound.bpm(960) # one bar is 0.25 seconds
      MB::Sound.bg(:a, 1.constant)
      thread = nil
      MB::Sound.at_bar(2) { thread = Thread.current; MB::Sound.bg(:b, 2.constant) }

      deadline = MB::U.clock_now + 5
      sleep 0.02 until MB::Sound.players.include?(:b) || MB::U.clock_now > deadline
      expect(MB::Sound.players.keys).to include(:b)
      expect(thread.name).to eq('MB::Sound::Session scheduler')
      expect(thread.priority).to eq(MB::Sound::Session::Scheduler::THREAD_PRIORITY)
    end
  end
end
