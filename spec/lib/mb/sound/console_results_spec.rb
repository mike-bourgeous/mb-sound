# Journal entries from stop/panic/forget, launch points on stop/outro, and
# panic as the scheduler's reset (maintainer decisions 2026-10-13;
# research-api-surface P9).
RSpec.describe('console command results') do
  # 120 BPM at 48kHz: one bar is 96000 frames
  let(:transport) { MB::Sound::Sequence::Transport.new(bpm: 120) }
  let(:out) { MB::Sound::NullOutput.new(channels: 2, sleep: false) }
  let(:session) { MB::Sound::Session.new(master_gain: 1, output: out, transport: transport, buffer_size: 800, realtime: false) }

  after { session.close }

  def within(&block)
    MB::Sound::Session.with_context(session: session, &block)
  end

  def run(frames)
    SpecBuffers.join(Array.new(frames / 800) { session.process_buffer[0].dup })
  end

  describe '#stop and #outro' do
    it 'stop takes launch points and returns the queued entry' do
      within { MB::Sound.bg(:a, 1.constant) }
      run(800)
      e = within { MB::Sound.stop(:a, on: :bar, fade: 0) }
      expect(e.to_s).to eq('stop :a lands 2:1 (queued)')
      data = run(96000 * 2)
      expect(data[96000 - 800 - 1]).to eq(1)
      expect(data[96000 - 800]).to eq(0)
      expect(session.journal[e.seq].to_s).to eq('stop :a landed 2:1')
    end

    it 'stop takes in: and at:' do
      within do
        MB::Sound.bg(:a, 1.constant)
        MB::Sound.bg(:b, 1.constant, on: :now)
      end
      e = within { [MB::Sound.stop(:a, in: 1.beat, fade: 0), MB::Sound.stop(:b, at: MB::Sound.bar(2), fade: 0)] }
      expect(e.map(&:to_s)).to eq(['stop :a lands 1:2 (queued)', 'stop :b lands 2:1 (queued)'])
    end

    it 'outro takes launch points' do
      within do
        MB::Sound.bg(:a, 1.constant)
        MB::Sound.bg(:b, 1.constant, on: :now)
      end
      run(800)
      entries = within { MB::Sound.outro(on: 2, fade: 0) }
      expect(entries.map(&:to_s)).to eq(['stop :a lands 3:1 (queued)', 'stop :b lands 3:1 (queued)'])
    end

    it 'inside a scheduled block, counts launch points from the block' do
      within do
        MB::Sound.bg(:a, 1.constant)
        MB::Sound.at_bar(2) { MB::Sound.stop(:a, in: 1.beat, fade: 0) }
      end
      data = run(96000 * 2)
      expect(data[96000 + 24000 - 1]).to eq(1)
      expect(data[96000 + 24000]).to eq(0)
    end
  end

  describe 'mute, solo, and level of a name that is nothing' do
    it 'refuse with a did-you-mean instead of soloing or leveling a name nothing plays (the maintainer\'s solo :plubk)' do
      within do
        MB::Sound.bg(:pluck, 1.constant)
        MB::Sound.bg(:pad, 1.constant)
      end
      run(800)
      %i[solo mute unmute unsolo].each do |cmd|
        expect { within { MB::Sound.public_send(cmd, :plubk) } }.to raise_error(ArgumentError, /\A#{cmd} :plubk: no track, player, bus, or mute group :plubk \(did you mean pluck\?\)/)
      end
      expect { within { MB::Sound.level(:plubk, -6.db) } }.to raise_error(ArgumentError, /level :plubk: .*did you mean pluck/)
      expect(session.strip_info[:soloed]).to eq([])
      expect(session.knobs.key?(:"plubk/level")).to eq(false)

      # Real names, monitors of them, names already muted, and bare solo work
      e = within { MB::Sound.solo(:pluck) }
      expect(e.to_s).to start_with('solo :pluck')
      within { MB::Sound.unsolo }
      within { MB::Sound.mute(:"pluck/live") }
      within { MB::Sound.level(:pad, -6.db) }
      run(800)
      expect(session.strip_info[:muted]).to eq([:"pluck/live"])
      # A new name nothing is spelled like still works (lesson :design's level before its track)
      within { MB::Sound.level(:l_lead, -16.db) }
      expect(session.knobs.key?(:"l_lead/level")).to eq(true)

      # A bus has no fader: level refuses it, naming mute and feed (his
      # `level :hall, -80.db` changed nothing); mute works on buses
      within { MB::Sound.bus(:hall) { |sig| sig } }
      within { MB::Sound.feed(:pad, :hall, 0.5) }
      expect { within { MB::Sound.level(:hall, -80.db) } }.to raise_error(ArgumentError, /level :hall: a bus has no level of its own .* mute :hall silences it, feed :pad, :hall, 0 closes one send \(sending: :pad\)/)
      expect(session.knobs.key?(:"hall/level")).to eq(false)

      # A level without a name, and a master given a level (ux-friction-1
      # round 2: his `level -30.db` and `master -30.db`), name master_gain
      expect { within { MB::Sound.level(-30.db) } }.to raise_error(ArgumentError,
        'level takes a name first: level :drums, -30.db (a player\'s number: level 2, -30.db); the whole mix is master_gain -30.db')
      expect { within { MB::Sound.master(-30.db) } }.to raise_error(ArgumentError, /\(got -30.db\); the master level is master_gain -30.db\z/)
    end
  end

  describe '#track on a track that is not playing' do
    it "says live that the new sound plays from its next launch (ux-friction-1 round 2)" do
      allow(MB::Sound).to receive(:live?).and_return(true)
      expect { within { MB::Sound.track(:t) { |v| v.hz.ramp } } }.to output(/track :t: :t isn't playing, so its new sound plays from its next launch: bg :t starts it\e/).to_stdout
      within { MB::Sound.bg(:t, MB::Sound.seq(MB::Sound::A4).n1.loop) }
      run(1600)
      expect { within { MB::Sound.track(:t) { |v| v.hz.saw } } }.not_to output.to_stdout
      allow(MB::Sound).to receive(:live?).and_return(false)
      expect { within { MB::Sound.track(:u) { |v| v.hz.ramp } } }.not_to output.to_stdout
    end

    # (his hardware test, 2026-12-20: the hint offered `launch :wah`,
    # which launches a cue; `bg :wah` alone starts the track)
    it 'names bg :name and the scenes that play it, never launch' do
      allow(MB::Sound).to receive(:live?).and_return(true)
      within { MB::Sound.scene(:drop, v: MB::Sound.seq(MB::Sound::A4).n4.loop, w: :off) }
      expect { within { MB::Sound.track(:v) { |c| c.hz.ramp } } }.to output(/next launch: bg :v starts it \(or go :drop\)\e/).to_stdout
      expect { within { MB::Sound.track(:w) { |c| c.hz.ramp } } }.to output(/next launch: bg :w starts it\e/).to_stdout
      expect { within { MB::Sound.fx(:w, :juno1) } }.to output(/fx :w: :w isn't playing, so .* plays from its next launch: bg :w starts it\e/).to_stdout
      expect { within { MB::Sound.track(:x) { |c| c.hz.ramp } } }.not_to output(/launch\)/).to_stdout
    end
  end

  # followups-1 (the maintainer: "default pry output should not be to
  # inspect the full ruby object"): the console cuts any result at
  # Help.result_lines (help/result_print_spec.rb); the look commands' own
  # results stay within it on a small playing set, so nothing he asks for
  # is cut
  describe 'the look commands' do
    let(:looks) { %i[players tracks scenes knobs mutes changes markers stopped scheduled snaps captures buses racks clocks] }

    it 'return results that print within the console\'s cut' do
      require 'mb/sound/help'
      within do
        MB::Sound.knob(:cut, 900, range: 100..8000)
        MB::Sound.track(:t1) { |c| c.hz.ramp.filter(:lowpass, cutoff: MB::Sound.knob(:cut)) * c.amp_env }
        MB::Sound.track(:t2) { |c| c.hz.sine * c.amp_env }
        MB::Sound.scene(:a, t1: MB::Sound.seq(MB::Sound::A2, MB::Sound::C3).n8.loop, t2: MB::Sound.seq(MB::Sound::E4).n4.loop)
        MB::Sound.go(:a)
        MB::Sound.bg(:pad, 220.hz.triangle.at(-20.db))
      end
      run(96000)
      sizes = {}
      long = looks.filter_map { |cmd|
        next unless MB::Sound.respond_to?(cmd)
        v = within { MB::Sound.public_send(cmd) }
        n = v.pretty_inspect.lines.length
        sizes[cmd] = n
        "#{cmd}: #{n} lines" if n > MB::Sound::Help.result_lines
      }
      expect(sizes.keys).to include(:players, :tracks, :scenes, :knobs)
      expect(long).to eq([])
    end
  end

  describe '#forget' do
    it 'returns journal entries and can be undone' do
      within do
        MB::Sound.bg(:a, 1.constant)
        MB::Sound.bg(:b, 1.constant, on: :now)
        MB::Sound.stop(:a, :b, fade: 0)
      end
      expect(session.stopped.keys).to eq([:a, :b])

      e = within { MB::Sound.forget(:a) }
      expect(e.to_s).to eq('forget :a landed 1:1')
      expect(session.stopped.keys).to eq([:b])

      within { MB::Sound.undo(on: :now) }
      expect(session.stopped.keys).to contain_exactly(:a, :b)

      expect(within { MB::Sound.forget }.map(&:name)).to contain_exactly(:a, :b)
      expect(session.stopped).to be_empty
      expect(within { MB::Sound.forget }).to eq([])
    end
  end

  describe '#panic' do
    it 'cancels scheduled blocks and waiting changes, saying so' do
      ran = false
      within do
        MB::Sound.bg(:a, 1.constant)
        MB::Sound.at_bar(3) { ran = true }
        MB::Sound.mute(:a, at: MB::Sound.bar(2))
      end
      run(800)

      expect(MB::Sound).to receive(:warn).with('panic: stopped 1 player; cancelled 1 queued change; cancelled 1 scheduled block (at_bar 3)')
      entries = within { MB::Sound.panic }
      expect(entries.map { |e| [e.kind, e.name, e.status] }).to eq([[:stop, :a, :landed], [:mute, :a, :cancelled]])

      run(96000 * 3)
      expect(ran).to eq(false)
      expect(session.scheduled).to be_empty
      expect(session.queued).to be_empty
    end

    it 'prints one line even when nothing was scheduled' do
      within { MB::Sound.bg(:a, 1.constant) }
      run(800)
      expect(MB::Sound).to receive(:warn).with('panic: stopped 1 player').once
      within { MB::Sound.panic }
    end

    it 'stops a song form' do
      within do
        MB::Sound.scene(:verse, others: :keep) { }
        MB::Sound.flow { verse 1; verse 1; verse 1 }
      end
      run(800)
      expect(session.arrangement.playback.ended?).to eq(false)

      expect(MB::Sound).to receive(:warn).with(/\Apanic: stopped 0 players; stopped the song form/)
      within { MB::Sound.panic }
      expect(session.arrangement.playback.ended?).to eq(true)
      expect(session.scheduled.reject { |h| h.owner == :take }).to be_empty
    end
  end

  describe 'in a take' do
    it 'replays a panic without cancelling the lines after it' do
      lines = {
        0 => ['bg :a, 0.25.constant', 'at_bar(3) { bg :late, 0.5.constant }'],
        150 => ['panic'],
        200 => ['bg :b, 0.125.constant'],
      }
      b = MB::Sound::Take.console_binding
      t = MB::Sound::Take.new(session: session)
      live = []
      allow(MB::Sound).to receive(:warn)
      360.times do |i|
        lines.fetch(i, []).each { |code| MB::Sound::Session.with_context(session: session) { t.line(code, b) } }
        live << session.process_buffer[0].dup
      end
      live = SpecBuffers.join(live)
      expect(live[149 * 800]).to eq(0.25)
      expect(live[201 * 800]).to eq(0.125)
      expect(live[-1]).to eq(0.125) # the at_bar(3) block was cancelled

      path = tmp_path('take.rb')
      expect { t.save(path) }.to output(/Saved the take/).to_stdout
      load path
      out = []
      MB::Sound::Take::Replay.last.render(MB::Sound::NullOutput.new(channels: 2, sleep: false), buffer_sizes: [800], tail: 0) { |mix| out << mix[0].dup }
      out = SpecBuffers.join(out)
      # (The timeline pauses between the panic and the next bg, so the
      # replay plays b right after the panic: compare what played)
      expect(out[0]).to eq(0.25)
      expect(out[-1]).to eq(0.125)
      expect(out.to_a.uniq - [0.0]).to eq([0.25, 0.125]) # the at_bar(3) block stayed cancelled
    end
  end

  describe 'the scheduler reset on a realtime session' do
    let(:session) { MB::Sound::Session.new(master_gain: 1, output: MB::Sound::NullOutput.new(channels: 2, sleep: true), transport: transport, buffer_size: 800, realtime: true) }

    it 'replaces a scheduler thread stuck in a block' do
      stuck = Queue.new
      later = Queue.new
      within do
        MB::Sound.bg(:a, 1.constant)
        MB::Sound.at_bar(1, beat: 2) { stuck << :in; sleep }
      end
      expect(stuck.pop(timeout: 5)).to eq(:in)

      report = session.reset_scheduler(wait: 0.05)
      expect(report[:restarted]).to match(/the block for bar 1 beat 2 had run [\d.]+ s; stopped it and started a new scheduler thread/)

      # The new thread runs later blocks
      within { MB::Sound.at_bar(2) { later << :ran } }
      expect(later.pop(timeout: 10)).to eq(:ran)
    end
  end
end
