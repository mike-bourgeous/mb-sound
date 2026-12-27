# Lines with a bar to come: a position given with `at:` is exact, and a line
# that looks at what plays looks where it lands (the maintainer, 2026-12-26).
RSpec.describe(MB::Sound::Session::LaterLines, :aggregate_failures) do
  let(:s) { new_session }

  after do
    s.close
    MB::Sound.rewind
  end

  # A bar is a second here.
  def new_session
    MB::Sound::Session.new(
      master_gain: 1, output: MB::Sound::NullOutput.new(channels: 1, sleep: false), channels: 1, buffer_size: 800, realtime: false, raise_errors: true,
      transport: MB::Sound::Sequence::Transport.new(bpm: 240)
    )
  end

  def line(ses = s, &block) = MB::Sound::Session.with_context(session: ses) { MB::Sound.instance_exec(&block) }
  def run(bars, size: 800, ses: s) = SpecBuffers.join((bars * 48000 / size).to_i.times.map { ses.process_buffer(size)[0].dup })
  def steps(data) = data.to_a.map { |v| v.round(4) }.chunk_while { |a, b| a == b }.map { |l| [l[0], l.length] }

  # The levels heard, without the fades between them: [level, bars] (to 1/16).
  def levels(data)
    steps(data).select { |_, n| n > 1000 }.chunk_while { |a, b| a[0] == b[0] }.map { |l| [l[0][0], (l.sum(&:last) / 3000.0).round / 16.0] }
  end

  # The mix of +bars+ bars of the lines, typed before the first.
  def played(bars, size: 800, &block)
    ses = new_session
    line(ses, &block)
    run(bars, size: size, ses: ses)
  ensure
    ses&.close
  end

  describe 'at: is exact' do
    it 'starts a part on the beat given, while others play' do
      got = played(3) { bg :a, 0.5.constant, fade: 0; bg :b, 0.25.constant, fade: 0, at: bar(2, beat: 4) }
      expect(steps(got)).to eq([[0.5, 84000], [0.75, 60000]])
    end

    it 'launches at the bar given, whatever the track asks for' do
      line { track :x, 0.25.constant, q: 4; bg :a, 0.5.constant, fade: 0; bg :x, at: bar(3) }
      expect(s.queued(:x).map { |e| e.lands.to_s }).to eq(['3:1'])
      line { bg :x, in: 1.bar } # (without a position it keeps its q:)
    end

    it 'still aligns in:, and at: with on:' do
      line { bg :a, 0.5.constant, fade: 0 }
      e = line { [bg(:b, 0.1.constant, in: 5.beats), bg(:c, 0.1.constant, at: bar(2, beat: 2), on: :bar), bg(:d, 0.1.constant, in: 5.beats, on: :now)] }
      expect(e.map { |x| x.lands.to_s }).to eq(%w[3:1 3:1 2:2])
    end

    it 'leaves a line out whose bar has passed, as an at_bar block, and says so once' do
      line { bg :a, 0.5.constant, fade: 0 }
      run(1.5)
      expect { line { bg :b, 0.1.constant, at: bar(1, beat: 2) } }.to raise_error(ArgumentError, /has already passed/)
      begin
        MB::Sound.live = true
        [-> { bg :b, 0.1.constant, at: bar(1, beat: 2) }, -> { outro fade: 0, at: bar(2) }, -> { untrack :a, at: bar(2) }].each do |l|
          said = StringIO.new
          old, $stderr = $stderr, said
          expect(line(&l)).to be_nil
          $stderr = old
          expect(said.string.scan('has already passed').length).to eq(1), said.string
          expect(said.string).to include('left out')
        ensure
          $stderr = old
        end
      ensure
        MB::Sound.live = false
      end
      expect([s.queued, s.players.keys]).to eq([[], [:a]])
      expect(steps(run(2))).to eq([[0.5, 96000]])
    end
  end

  # Each line with a time against the same line in a block at that time.
  {
    'resume' => [
      -> { bg :a, 0.5.constant, fade: 0; bg :b, 0.25.constant, fade: 0; stop :b, fade: 0, at: bar(2); resume :b, fade: 0, at: bar(4) },
      -> { bg :a, 0.5.constant, fade: 0; bg :b, 0.25.constant, fade: 0; at_bar(2) { stop :b, fade: 0 }; at_bar(4) { resume :b, fade: 0 } },
      [[0.75, 48000], [0.5, 96000], [0.75, 96000]]
    ],
    'fadein' => [
      -> { bg :a, 0.5.constant, fade: 0; bg :b, 0.25.constant, fade: 0; stop :b, fade: 0, at: bar(2); fadein :b, fade: 0, at: bar(4) },
      -> { bg :a, 0.5.constant, fade: 0; bg :b, 0.25.constant, fade: 0; at_bar(2) { stop :b, fade: 0 }; at_bar(4) { fadein :b, fade: 0 } },
      [[0.75, 48000], [0.5, 96000], [0.75, 96000]]
    ],
    'outro' => [
      -> { bg :a, 0.5.constant, fade: 0; outro fade: 0, at: bar(4); bg :b, 0.25.constant, fade: 0, at: bar(2) },
      -> { bg :a, 0.5.constant, fade: 0; at_bar(4) { outro fade: 0 }; at_bar(2) { bg :b, 0.25.constant, fade: 0 } },
      [[0.5, 48000], [0.75, 96000], [0.0, 96000]]
    ],
    'untrack' => [
      -> { bg :a, 0.5.constant, fade: 0; track :b, 0.25.constant; bg :b, fade: 0; untrack :b, at: bar(3) },
      -> { bg :a, 0.5.constant, fade: 0; track :b, 0.25.constant; bg :b, fade: 0; at_bar(3) { untrack :b } },
      nil
    ],
  }.each do |name, (timed, block, expected)|
    it "looks at what plays where it lands: #{name}" do
      got = played(5, &timed)
      expect(steps(got)).to eq(expected) if expected
      expect(got).to eq(played(5, &block))
      expect(got).to eq(played(5, size: 375, &timed))
    end
  end

  it 'swaps old => new pairs whose old comes in with an earlier line' do
    timed = -> {
      a, b, c = [MB::Sound::C4, MB::Sound::E4, MB::Sound::G4].map { |n| seq(n).n1.loop }
      bg :x, a.tone.sine.at(1), fade: 0
      swap :x, a => b, at: bar(2)
      swap :x, b => c, at: bar(4)
    }
    block = -> {
      a, b, c = [MB::Sound::C4, MB::Sound::E4, MB::Sound::G4].map { |n| seq(n).n1.loop }
      bg :x, a.tone.sine.at(1), fade: 0
      at_bar(2) { swap :x, a => b }
      at_bar(4) { swap :x, b => c }
    }
    got = played(5, &timed)
    expect(got).to eq(played(5, &block))
    expect(got[3 * 48000...4 * 48000]).not_to eq(got[2 * 48000...3 * 48000])
    expect { line { bg :x, seq(MB::Sound::C4).n1.loop.tone.at(1); swap :x, { 3 => 4 }, at: bar(9) } }.to raise_error(ArgumentError, /Clips to swap must be Clips/)
  end

  it 'prints where it lands, is no undo step while it waits, and one once it landed' do
    line { bg :a, 0.5.constant, fade: 0 }
    h = line { outro fade: 0, at: bar(4) }
    expect(h.to_s).to eq('outro lands 4:1 (queued)')
    expect(s.queued.map(&:to_s)).to eq([h.to_s])
    expect(s.undo_steps.map(&:to_s)).to eq(['bg :a lands 1:1'])
    expect(line { changes }).to eq(['1. bg :a lands 1:1', '2. outro lands 4:1'])

    line { undo }
    expect(s.journal[h.seq].status).to eq(:cancelled)
    expect([s.scheduled, s.queued]).to eq([[], []])
    expect(s.players.keys).to eq([:a])

    expect(line { redo! }.to_s).to eq('outro')
    expect(s.queued.map(&:to_s)).to eq([h.to_s])
    expect(s.undo_steps.map(&:label)).to eq(['bg :a'])
    expect(steps(run(4))).to eq([[0.5, 144000], [0.0, 48000]])
    expect(s.undo_steps.map(&:label)).to eq(['bg :a', 'outro'])
    line { undo on: :now }
    expect(run(1)[-1]).to be_within(1e-4).of(0.5)
  end

  it 'goes with cancel queued:, and stays through reset_scheduler, as what waits in the queue does' do
    line { bg :a, 0.5.constant, fade: 0; bg :b, 0.25.constant, fade: 0; stop :b, fade: 0; resume :b, fade: 0, at: bar(3); outro fade: 0, at: bar(4) }
    expect { line { reset_scheduler } }.not_to output(/outro/).to_stderr
    expect(line { cancel queued: :b, kind: :resume }.map(&:to_s)).to eq(['resume :b cancelled (was for 3:1)'])
    expect(steps(run(4))).to eq([[0.5, 144000], [0.0, 48000]])
  end

  it 'goes with panic' do
    line { bg :a, 0.5.constant, fade: 0; resume :a, fade: 0, at: bar(3) }
    expect { line { panic } }.to output(/panic/).to_stderr
    expect([s.queued, s.scheduled]).to eq([[], []])
  end

  it 'waits for a near bar too, and not with on: alone' do
    line { bg :a, 0.5.constant, fade: 0 }
    expect(line { outro fade: 0, in: 2.beats }.to_s).to eq('outro lands 1:3 (queued)')
    line { undo }
    run(0.1)
    expect(line { outro fade: 0, on: 4 }.to_s).to match(/stop :a lands 5:1/)
  end

  # The lines of the review of 2026-12-26: a list of its own, decided at the bar.
  describe 'decides at its bar' do
    # [the lines, what is heard: [level, bars]]; a is 0.5, b 0.25, c 0.125
    {
      'a part out for a beat' => [
        -> { stop :b, fade: 0, at: bar(2, beat: 4); resume :b, fade: 0, at: bar(3) }, [[0.75, 1.75], [0.5, 0.25], [0.75, 2]]
      ],
      'a part out for an eighth' => [
        -> { stop :b, fade: 0, at: bar(2, beat: 4.5); resume :b, fade: 0, at: bar(3) }, [[0.75, 1.875], [0.5, 0.125], [0.75, 2]]
      ],
      'a stop and a resume at one bar, as typed' => [
        -> { stop :b, fade: 0, at: bar(3); resume :b, fade: 0, at: bar(3); unplay :a, at: bar(3) }, [[0.75, 2], [0.25, 2]]
      ],
      'a track that comes for a beat' => [
        -> { track :x, 0.125.constant, at: bar(2, beat: 4); untrack :x, at: bar(3) }, [[0.75, 1.75], [0.875, 0.25], [0.75, 2]]
      ],
      'a block typed before it, for the same bar' => [
        -> { at_bar(3) { bg :c, 0.125.constant, fade: 0 }; outro fade: 0, at: bar(3) }, [[0.75, 2], [0, 2]]
      ],
      'a block typed after it, for the same bar' => [
        -> { outro fade: 0, at: bar(3); at_bar(3) { bg :c, 0.125.constant, fade: 0 } }, [[0.75, 2], [0.125, 2]]
      ],
      'what is typed for its bar after it' => [
        -> { outro fade: 0, at: bar(3); bg :c, 0.125.constant, fade: 0, at: bar(3) }, [[0.75, 2], [0.125, 2]]
      ],
    }.each do |name, (lines, heard)|
      it "#{name}, at any buffer size" do
        all = -> { bg :a, 0.5.constant, fade: 0; bg :b, 0.25.constant, fade: 0; instance_exec(&lines) }
        got = [128, 256, 367, 800].to_h { |size| [size, played(5, size: size, &all)[0...192_000]] }
        expect(levels(got[800])).to eq(heard) if heard
        got.each { |size, data| expect(data).to eq(got[800]), "#{size} frames" }
      end
    end

    it 'takes back the line typed last with undo, and lands without clearing the redo list' do
      line { bg :a, 0.5.constant, fade: 0; resume :a, at: bar(2); outro fade: 0, at: bar(3) }
      expect(line { undo }.to_s).to eq('undo outro (cancelled)')
      line { mute :a, on: :now }
      line { undo on: :now } # (the mute: typed after the line)
      expect(s.queued.map(&:to_s)).to eq(['resume :a lands 2:1 (queued)'])
      expect(s.redo_steps.map(&:label)).to eq(['undo mute :a']) # (typing it cleared the outro's)
      expect { run(1.5) }.to output(/No background player to resume/).to_stderr
      expect(s.redo_steps.map(&:label)).to eq(['undo mute :a'])
    end

    it 'comes back with an undo of cancel, and goes with its redo' do
      line { bg :a, 0.5.constant, fade: 0; outro fade: 0, at: bar(3); cancel queued: :all, kind: :outro }
      expect(s.queued).to eq([])
      line { undo on: :now }
      expect(s.queued.map(&:to_s)).to eq(['outro lands 3:1 (queued)'])
      line { redo! on: :now }
      expect(s.queued).to eq([])
      expect(steps(run(4))).to eq([[0.5, 192_000]])
    end

    it 'is canceled up to its bar, and the queue says so' do
      line { bg :a, 0.5.constant, fade: 0; outro fade: 0, at: bar(3) }
      run(1.99)
      line { cancel queued: :all, kind: :outro }
      expect(steps(run(2))).to eq([[0.5, 96000]])
      line { outro fade: 0, at: bar(6) }
      run(0.98)
      line { undo }
      expect([s.queued, s.journal.changes.last.status]).to eq([[], :cancelled])
      expect(steps(run(1))).to eq([[0.5, 48000]])
    end

    it 'knows what was typed until its bar' do
      a, b, c = [MB::Sound::C4, MB::Sound::E4, MB::Sound::G4].map { |n| MB::Sound.seq(n).n1.loop }
      line { bg :x, a.tone.sine.at(1), fade: 0; swap :x, { a => b }, at: bar(3); outro fade: 0, at: bar(4) }
      run(1.99)
      line { swap :x, { a => c }, on: :now; bg :b, 0.25.constant, fade: 0, on: :now }
      expect { run(1) }.to output(/swap :x, at 3:1: Player :x doesn't play any/).to_stderr
      expect(s.timeline_nodes_of(:x).grep(MB::Sound::MIDI::ClipSource).map(&:clip)).to eq([c])
      expect(run(2)[-1]).to eq(0)
    end
  end

  it 'moves an idle timeline to what may start, and not to what only ends' do
    line { bg :a, 0.5.constant, fade: 0; stop :a, fade: 0, at: bar(2) }
    run(1.5)
    line { outro at: bar(4) }
    run(1)
    expect([s.idle?, s.clock.to_s]).to eq([true, '2:1'])
    line { undo; resume :a, fade: 0, at: bar(4) }
    expect(s.idle?).to eq(false)
    expect(steps(run(3))).to eq([[0.0, 96000], [0.5, 48000]])
  end

  it 'says once what goes wrong at its bar, and the sound goes on' do
    line { bg :a, 0.5.constant, fade: 0 }
    expect { line { untrack :nope, at: bar(3) } }.to output(/nothing is named :nope yet/).to_stderr
    said = StringIO.new
    begin
      old, $stderr = $stderr, said
      expect(steps(run(4))).to eq([[0.5, 192_000]])
    ensure
      $stderr = old
    end
    expect(said.string.lines.length).to eq(1)
    expect(said.string).to match(/untrack :nope, at 3:1: .*nothing is named :nope/)
    expect([s.queued, s.journal.changes.last.status]).to eq([[], :failed])
  end

  it 'says a typo where it is typed' do
    line { bg :kick, 0.5.constant, fade: 0; track :clap, 0.1.constant }
    expect { line { untrack :clpa, at: bar(3) } }.to raise_error(ArgumentError, /did you mean :clap/)
    expect { line { resume :kik, at: bar(3) } }.to raise_error(ArgumentError, /did you mean :kick/)
    line { scene :one, clap: :on }
    expect { line { untrack :clap, at: bar(3) } }.to output(/scene :one gives it a value/).to_stderr
    expect(s.queued.map(&:to_s)).to eq(['untrack :clap lands 3:1 (queued)'])
  end

  # (jumping about by hand while lines wait is asking for trouble; it only
  # mustn't crash or hang)
  it 'goes on through jumps by hand' do
    line { bg :a, 0.5.constant, fade: 0; bg :b, 0.25.constant, fade: 0; stop :b, fade: 0, at: bar(2); resume :b, fade: 0, at: bar(4); fadein :a, at: bar(6); outro fade: 0, at: bar(8) }
    expect {
      [5, 1, 9, 2, 3].each { |bar| line { seek bar }; run(0.7) }
      line { rewind; pause; start }
      run(9)
    }.to output(/No background player to resume/).to_stderr
    expect(s.later_lines).to eq([])
    expect(s.render_error).to be_nil
  end

  it 'takes no undo or redo! with a bar, and says what does' do
    line { bg :a, 0.5.constant, fade: 0; mute :a, on: :now }
    [-> { undo at: bar(3) }, -> { undo in: 1.bar }, -> { undo 2, on: :bar }, -> { redo! at: bar(3) }].each do |l|
      expect { line(&l) }.to raise_error(ArgumentError, /takes no bar, only on: :now \(at_bar\(9\) \{ (undo|redo!) \} does it at bar 9\)/)
    end
    expect(s.undo_steps.length).to eq(2)
    line { undo at: :now }
    line { redo! on: :now }
    line { at_bar(3) { undo } }
    expect(levels(run(4))).to eq([[0, 2], [0.5, 2]])
  end

  it 'ends a render with the lines that failed, and their bars' do
    out = tmp_path('failed.wav')
    song = -> { MB::Sound.bpm 240; MB::Sound.bg :a, 0.5.constant, fade: 0; MB::Sound.untrack :zork, at: MB::Sound.bar(2) }
    expect {
      expect { MB::Sound.render(out, bars: 3, &song) }.to raise_error(described_class::Failed, /1 line of the song failed: untrack :zork, at 2:1: .*nothing is named :zork/)
    }.to output(/untrack :zork, at 2:1/).to_stderr
    expect(MB::Sound.read(out)[0].length).to eq(144_000)
  end

  # Live: the scheduler thread builds what a line needs, and the render thread
  # waits for no lock.
  describe 'live' do
    let(:live) {
      MB::Sound::Session.new(
        master_gain: 1, output: MB::Sound::NullOutput.new(channels: 1, sleep: false), channels: 1, buffer_size: 256, realtime: true, raise_errors: true,
        transport: MB::Sound::Sequence::Transport.new(bpm: 240)
      )
    }
    after { live.close }

    # Steps the session by hand, as its render thread would (.start_thread is off).
    def by_hand(ses)
      ses.define_singleton_method(:start_thread) { nil }
      ses.singleton_class.send(:private, :start_thread)
    end

    def builders(name, on)
      threads = []
      original = live.method(name)
      live.define_singleton_method(name) { |*a, **k, &b| threads << Thread.current; original.unbind.bind_call(self, *a, **k, &b) }
      on.call
      threads
    end

    # (Form::Playback::Lock.check raises for a wait in the wrong order: spec_helper)
    it 'runs every word over a playing flow without waiting for a lock' do
      expect(MB::Sound::Form::Playback::Lock.check).to be_truthy
      by_hand(live)
      line(live) {
        track(:x, seq(MB::Sound::C3, MB::Sound::E3).n8.loop) { |c| c.tone.at(0.1) }
        track(:y, seq(MB::Sound::G3).n8.loop) { |c| c.tone.at(0.1) }
        scene :one, x: :on, y: :off
        scene :two, x: :on, y: :on
        flow(warm_up: false) { one 2; two 2; one 2 }
        bg :z, 0.1.constant, fade: 0
        stop :z, fade: 0, at: bar(2, beat: 3)
        resume :z, fade: 0, at: bar(2, beat: 4)
        stop :z, fade: 0, at: bar(3)
        fadein :z, at: bar(3, beat: 2)
        unplay :z, at: bar(4)
        outro fade: 0, at: bar(5)
      }
      expect { 1000.times { live.process_buffer(256); sleep 0.0005 } }.not_to output.to_stderr
      expect(live.journal.changes.select { |e| e.kind == :line }.map(&:status).uniq).to eq([:landed])
      expect(live.arrangement.playback.ended?).to eq(true)
      expect([live.idle?, live.arrangement.playback.history]).to eq([true, %i[one two]])
    end

    # (a track that plays anew: nothing of it is kept)
    def fresh_pad(ses)
      by_hand(ses)
      line(ses) {
        bg :a, 0.5.constant, fade: 0
        track(:pad, seq(MB::Sound::C4).n1.loop) { |c| c.gate * 0.25 }
        fadein :pad, fade: 0, at: bar(2)
      }
    end

    it 'builds the track that fadein plays anew ahead of its bar, off the render thread' do
      fresh_pad(live)
      threads = builders(:prepare_graph, -> { 188.times { live.process_buffer(256); sleep 0.001 } })
      expect(threads.length).to eq(1)
      expect(threads).not_to include(Thread.current)
      expect(live.journal.changes.map(&:kind)).not_to include(:late_line)
      expect(live.process_buffer(256)[0][-1]).to be_within(1e-3).of(0.75)
    end

    # (the graph is built half a bar before; Sequence::Tween keeps when it began)
    it 'begins a tween of the track it built ahead where the track lands, not where it was built' do
      pad = -> {
        bg :a, 0.5.constant, fade: 0
        track(:pad, seq(MB::Sound::C4).n1.loop) { |c| c.gate * (tween([0.0, 0.25], 2.bars, curve: :linear) + tween([0.0, 0.25], 2.seconds, curve: :linear)) }
        fadein :pad, fade: 0, at: bar(2, beat: 2.3)
      }
      by_hand(live)
      line(live, &pad)
      line(&pad)
      built = builders(:prepare_graph, -> { @heard = SpecBuffers.join(Array.new(400) { live.process_buffer(256)[0].dup.tap { sleep 0.001 } }) })
      expect(built).not_to be_empty
      expect(built).not_to include(Thread.current)
      expect(@heard.length).to eq(102_400)
      launch = 48000 + 15_600
      expect(@heard[96_100]).to be_within(1e-3).of(0.5 + 0.5 * (96_100 - launch) / 96_000.0)
      expect((@heard - run(102_400 / 48_000r, size: 256)[0...102_400]).abs.max).to be < 1e-6
    end

    it 'waits for a build that comes late, and says by how much' do
      fresh_pad(live)
      gate = Queue.new
      original = live.method(:prepare_graph).unbind
      live.define_singleton_method(:prepare_graph) { |*a, **k, &b| gate.pop(timeout: 10); original.bind_call(self, *a, **k, &b) }
      200.times { live.process_buffer(256) }
      expect(live.process_buffer(256)[0][-1]).to be_within(1e-3).of(0.5)
      gate << 1
      deadline = MB::U.clock_now + 10
      expect { (live.process_buffer(256); sleep 0.002) until live.later_lines.empty? || MB::U.clock_now > deadline }.to output(/fadein :pad landed \d+ ms late/).to_stderr
      190.times { live.process_buffer(256) } # (to its clip's next note)
      expect(live.process_buffer(256)[0][-1]).to be_within(1e-3).of(0.75)
      late = live.journal.changes.find { |e| e.kind == :late_line }
      expect(late.data[:frames]).to be > 3000
    end

    it 'tries again a span later while the form is busy' do
      by_hand(live)
      line(live) { bg :a, 0.5.constant, fade: 0; outro fade: 0, at: bar(1, beat: 2) }
      free = false
      pb = Object.new
      pb.define_singleton_method(:try_hold) { free }
      pb.define_singleton_method(:release_hold) { nil }
      pb.define_singleton_method(:ended?) { true }
      pb.define_singleton_method(:keeps_time?) { |*| false }
      live.arrangement.define_singleton_method(:playback) { pb }
      50.times { live.process_buffer(256) }
      expect(live.process_buffer(256)[0][-1]).to eq(0.5)
      free = true
      expect { live.process_buffer(256) }.to output(/outro landed 22 ms late/).to_stderr
      expect(live.process_buffer(256)[0][-1]).to eq(0)
      expect(live.journal.changes.find { |e| e.kind == :late_line }.data[:frames]).to eq(51 * 256 - 12000)
    end
  end

  describe 'takes' do
    def replay(lines, bars, **options)
      r = MB::Sound::Take::Replay.new(bpm: 240, bar_length: 1r, master_gain: 1, fade_in: 0, fade_out: 0, rng: nil, hands: true, named: true, one_synth: true, **options) { |t|
        lines.each { |l| t.line(*l) }
      }
      heard = []
      r.render(MB::Sound::NullOutput.new(channels: 1, sleep: false), channels: 1, finish: bars, tail: nil) { |mix| heard << mix[0].dup }
      SpecBuffers.join(heard)
    end

    it 'keeps the old reading for a take from before, and says so in a new one' do
      lines = [
        [0r, [0r], 'bg :a, 0.5.constant, fade: 0'],
        [0r, [4r], 'outro at: bar(5), fade: 0'],
        [0r, [2r], 'bg :b, 0.25.constant, fade: 0, at: bar(2, beat: 4)'], # (it landed at bar 3)
      ]
      # (:b, added after the outro was typed, plays on)
      expect(steps(replay(lines, 6r))).to eq([[0.5, 96000], [0.75, 96000], [0.25, 96000]])

      new = [[0r, [0r], lines[0][2]], [0r, [4r], lines[1][2]], [0r, [7/4r], lines[2][2]]]
      expect(steps(replay(new, 6r, exact_points: true))[0..1]).to eq([[0.5, 84000], [0.75, 108000]])
      expect(MB::Sound::Take.new.send(:start_state)).to include(exact_points: true)
    end

    it 'keeps the lines with a bar to come, which decide again on their frames, at any buffer size' do
      code = [
        [0r, 'bg :a, 0.5.constant, fade: 0; bg :b, 0.25.constant, fade: 0'],
        [1/8r, 'stop :b, fade: 0, at: bar(2); resume :b, fade: 0, at: bar(2, beat: 3)'],
        [1/4r, 'at_bar(4, beat: 3) { bg :e, 0.03125.constant, fade: 0 }; every(1) { }; cancel; undo'],
        [3/8r, 'bg :c, 0.125.constant, fade: 0, at: bar(3)'],
        [5/4r, 'unplay :c, at: bar(4)'],
        [7/4r, 'outro fade: 0, at: bar(5, beat: 2)'],
      ]
      s.add_tap { |mix| (@live ||= []) << mix[0].dup }
      take = MB::Sound::Take.new(session: s)
      code.each { |at, text|
        s.process_buffer(100) while s.transport.position < at
        MB::Sound::Session.with_context(session: s) { take.line(text, MB::Sound::Take.console_binding) }
      }
      s.process_buffer(100) while s.transport.position < 17/4r
      live = SpecBuffers.join(@live)[0...203_900]
      expect(levels(live).map(&:first).uniq.length).to be > 3
      r = take.replay
      [[128], [256], [367], [800], [367, 368, 1]].each do |sizes|
        heard = []
        r.render(MB::Sound::NullOutput.new(channels: 1, sleep: false), channels: 1, finish: 17/4r, tail: nil, buffer_sizes: sizes) { |mix| heard << mix[0].dup }
        expect(SpecBuffers.join(heard)[0...203_900]).to eq(live), "#{sizes} frames"
      end
    end

    # (it made a change the take didn't have, and what followed took its landing)
    it 'sets a plain master_gain as it was set live, and lands one with a time' do
      lines = [[0r, [0r, 1r], 'master_gain 0.5; bg :a, 0.5.constant, fade: 0; master_gain 1, at: bar(2)'], [0r, [2r], 'bg :b, 0.25.constant, fade: 0, at: bar(3)']]
      expect { expect(steps(replay(lines, 3r, exact_points: true))[0..2]).to eq([[0.25, 48000], [0.5, 48000], [0.75, 48000]]) }.not_to output.to_stderr
    end
  end

  describe 'commands that take a time' do
    it 'starts a new track there, and undoes it in one step' do
      e = line { bg :a, 0.5.constant, fade: 0; track :x, 0.25.constant, at: bar(3) }
      expect(e.to_s).to match(/:x lands 3:1/)
      expect(s.undo_steps.map(&:label)).to eq(['bg :a', 'track :x'])
      expect(steps(run(4))).to eq([[0.5, 96000], [0.75, 96000]])
    end

    it 'takes it back with one undo before it starts' do
      line { bg :a, 0.5.constant, fade: 0; track :x, 0.25.constant, at: bar(3); undo }
      expect(steps(run(4))).to eq([[0.5, 192000]])
    end

    it "changes a playing track's graph, patch, and instrument there" do
      line { track :x, 0.25.constant; bg :x, fade: 0; track :x, 0.5.constant, at: bar(3) }
      got = run(4)
      expect([got[95000], got[100000]].map { |v| v.round(3) }).to eq([0.25, 0.5])

      riff = MB::Sound.seq(MB::Sound::C4).n1.loop
      line { track(:y, riff) { |c| c.gate * 1.0 }; bg :y, fade: 0, on: :now }
      line { track(:y, at: bar(8)) { |c| c.gate * 2.0 } }
      expect(s.queued(:y).map { |e| [e.kind, e.lands.to_s] }).to include([:bg, '8:1'])
    end

    it 'says when there is nothing to start' do
      expect { line { track(:z, at: bar(3)) { |c| c.tone } } }.to output(/no clip yet/).to_stderr
      expect { line { track :z, at: bar(3) } }.to raise_error(ArgumentError, /bg :z, at: bar\(3\)/)
    end

    it 'takes out a player, a track with its knobs, and a bus on the exact sample' do
      line {
        bus(:half) { |x| x * 0.5 }
        track :x, 0.25.constant, to: :half
        bg :x, fade: 0
        bg :a, 0.5.constant, fade: 0
        unplay :a, at: bar(2, beat: 3)
        unbus :half, at: bar(3)
        untrack :x, at: bar(4, beat: 2.5)
      }
      expect(s.queued.map(&:to_s)).to eq(['unplay :a lands 2:3 (queued)', 'unbus :half lands 3:1 (queued)', 'untrack :x lands 4:2.5 (queued)'])
      got = run(5)
      expect(got[72000 - 1]).to be_within(1e-4).of(0.625)
      expect(got[72000 + 300]).to be_within(1e-4).of(0.125)
      expect(got[96000 - 1]).to be_within(1e-4).of(0.125)
      expect(got[96000 + 600]).to be_within(1e-4).of(0.25)
      expect(got[144000 + 18000 - 1]).to be_within(1e-4).of(0.25)
      expect(got[144000 + 18000 + 300]).to eq(0)
      expect([s.bus?(:half), s.arrangement.tracks.key?(:x)]).to eq([false, false])
    end

    it 'keeps what is mapped to the fader until the bar' do
      line { track :x, 0.5.constant; bg :x, fade: 0; level :x, 0.5; untrack :x, at: bar(3) }
      expect(steps(run(2.5))[-1][0]).to eq(0.25).or eq(0.0)
      expect(s.arrangement.tracks.key?(:x)).to eq(false)
    end

    it 'moves the master gain on its sample, before and after the chain, at any buffer size' do
      [false, true].each do |post|
        [800, 367].each do |size|
          ses = new_session
          e = line(ses) { master_gain 1, post: post; bg :a, 0.5.constant, fade: 0; master_gain(-6.0205999.db, at: bar(1, beat: 2.5)) }
          expect(e.kind).to eq(:master_gain)
          data = SpecBuffers.join(Array.new(48000 / size) { ses.process_buffer(size)[0].dup })
          expect(steps(data)[0]).to eq([0.5, 18000]), "post #{post}, #{size} frames"
          expect(steps(data)[1][0]).to eq(0.25)
          line(ses) { undo on: :now }
          expect(ses.process_buffer(size)[0][-1]).to be_within(1e-4).of(0.5)
          ses.close
        end
      end
    end

    it 'lands a master_gain in a block at its time' do
      line { bg :a, 0.5.constant, fade: 0; at_bar(2) { master_gain 0.5 } }
      expect(steps(run(3))).to eq([[0.5, 48000], [0.25, 96000]])
    end
  end
end
