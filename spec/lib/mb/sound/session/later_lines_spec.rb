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

    it 'lands one that has passed as the command does without it' do
      line { bg :a, 0.5.constant, fade: 0 }
      run(1.5)
      e = nil
      begin
        MB::Sound.live = true
        expect { e = line { bg :b, 0.1.constant, at: bar(1, beat: 2) } }.to output(/has already passed/).to_stderr
      ensure
        MB::Sound.live = false
      end
      expect(e.lands.to_s).to eq('3:1')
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

  it 'undoes the last change of its bar, so one that waits is heard first' do
    line { bg :a, 0.5.constant, fade: 0; master_gain 0.5, at: bar(2); undo at: bar(3) }
    expect(steps(run(4))).to eq([[0.5, 48000], [0.25, 48000], [0.5, 96000]])
  end

  it 'prints where it lands, is one undo step while it waits, and none once it ran' do
    line { bg :a, 0.5.constant, fade: 0 }
    h = line { outro fade: 0, at: bar(4) }
    expect(h.to_s).to eq('outro lands 4:1 (queued)')
    expect(s.queued.map(&:to_s)).to eq([h.to_s])
    expect(s.undo_steps.map(&:to_s)).to eq(['bg :a lands 1:1', 'outro lands 4:1'])

    line { undo }
    expect(s.journal[h.seq].status).to eq(:cancelled)
    expect([s.scheduled, s.queued]).to eq([[], []])
    expect(s.players.keys).to eq([:a])

    line { redo! }
    expect(s.queued.map(&:to_s)).to eq([h.to_s])
    expect(steps(run(4))).to eq([[0.5, 144000], [0.0, 48000]])
    expect(s.undo_steps.map(&:label)).to eq(['bg :a', 'outro'])
    line { undo on: :now }
    expect(run(1)[-1]).to be_within(1e-4).of(0.5)
  end

  it 'goes with cancel queued:, and stays through cancel and reset_scheduler, as what waits in the queue does' do
    line { bg :a, 0.5.constant, fade: 0; bg :b, 0.25.constant, fade: 0; stop :b, fade: 0; resume :b, fade: 0, at: bar(3); outro fade: 0, at: bar(4) }
    line { cancel }
    expect { line { reset_scheduler } }.not_to output(/outro/).to_stderr
    expect(line { cancel queued: :b, kind: :resume }.map(&:to_s)).to eq(['resume :b cancelled (was for 3:1)'])
    expect(steps(run(4))).to eq([[0.5, 144000], [0.0, 48000]])
  end

  it 'goes with panic' do
    line { bg :a, 0.5.constant, fade: 0; resume :a, fade: 0, at: bar(3) }
    expect { line { panic } }.to output(/panic/).to_stderr
    expect([s.queued, s.scheduled]).to eq([[], []])
  end

  it 'looks at once for a time within half a bar, and with on: alone' do
    line { bg :a, 0.5.constant, fade: 0 }
    line { mute :a; undo on: :bar }
    expect(s.undo_steps.map(&:label)).to eq(['bg :a'])
    e = line { outro fade: 0, in: 2.beats }
    expect(e.to_s).to match(/stop :a lands 1:3/)
    expect(line { outro fade: 0, at: bar(1, beat: 4) }.to_s).to eq('outro lands 1:4 (queued)')
    line { undo; undo on: :now }
    run(0.1)
    expect(line { outro fade: 0, on: 4 }.to_s).to match(/stop :a lands 5:1/)
  end

  # A line runs half a bar ahead of its bar: what is typed after that it
  # doesn't know.
  describe 'in the half bar before it lands' do
    it 'undo undoes the change before, and leaves what was typed since' do
      line { bg :a, 0.5.constant, fade: 0; bg :b, 0.25.constant, fade: 0; mute :b; undo at: bar(3) }
      run(1.75) # (bar 2, beat 4)
      line { level :a, 0.5 }
      got = steps(run(2))
      expect(got[-1][0]).to eq(0.5) # (:b is back, and :a stays at half)
      expect(s.undo_steps.map(&:label)).to eq(['bg :a', 'bg :b', 'level :a'])
    end

    it 'an undo typed then goes back one step further' do
      line { bg :a, 0.5.constant, fade: 0; bg :b, 0.25.constant, fade: 0; mute :b; undo at: bar(3) }
      run(1.75)
      line { undo }
      expect(steps(run(2))[-1][0]).to eq(0.5) # (:b itself goes)
    end

    it 'outro fades what played, and a part started since plays on' do
      line { bg :a, 0.5.constant, fade: 0; outro fade: 0, at: bar(3) }
      run(1.75)
      line { bg :b, 0.25.constant, fade: 0 }
      expect(steps(run(2))[-1][0]).to eq(0.25)
    end

    it 'swap a => b does nothing, and says nothing, where a was replaced since' do
      a, b, c = [MB::Sound::C4, MB::Sound::E4, MB::Sound::G4].map { |n| MB::Sound.seq(n).n1.loop }
      line { bg :x, a.tone.sine.at(1), fade: 0; swap :x, { a => b }, at: bar(3) }
      run(1.75)
      line { swap :x, { a => c }, on: :now }
      expect { run(2) }.not_to output.to_stderr
      expect(s.timeline_nodes_of(:x).grep(MB::Sound::MIDI::ClipSource).map(&:clip)).to eq([c])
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
