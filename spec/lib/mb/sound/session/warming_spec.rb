require 'open3'
require 'rbconfig'

RSpec.describe(MB::Sound::Session::Warming) do
  # A stereo session at 256 frames (the maintainer's live buffer size);
  # +warm+ sets #warm_changes.
  def new_session(warm)
    out = MB::Sound::NullOutput.new(channels: 2, sleep: false)
    s = MB::Sound::Session.new(master_gain: 1, output: out, transport: MB::Sound::Sequence::Transport.new(bpm: 120), channels: 2, buffer_size: 256, realtime: false, raise_errors: true)
    s.warm_changes = warm
    s
  end

  def run(s, buffers)
    buffers.times.map { s.process_buffer.map(&:dup) }.transpose.map { |c| SpecBuffers.join(c) }
  end

  # Plays a song that draws seeds as it goes (synth lanes, random phases,
  # noise) and lands a new bus with a send, a master chain, and a new
  # graph while it plays; returns the mix and the session's warm-ups.
  def song(warm, &extra)
    MB::Sound.seed(3)
    s = new_session(warm)
    MB::Sound::Session.with_context(session: s) do
      MB::Sound.track(:keys) { |clip| clip.synth(voices: 2) { |v| v.hz.saw.rnd * v.amp_env(0.01, 0.1, 0.5, 0.05) * 0.2 } }
      MB::Sound.bg(:keys, MB::Sound.seq(MB::Sound::C3, MB::Sound::E3).n4.loop)
      mix = run(s, 20)
      MB::Sound.bus(:verb) { |sig| sig.reverb(:room, mix: 1) }
      MB::Sound.feed(:keys, :verb, -6.db)
      MB::Sound.master { |m| m.softclip(0, 0.5) + MB::Sound.noise.at(0.001) }
      MB::Sound.bg(:air, 330.hz.triangle.rnd.at(0.05))
      extra&.call(s)
      rest = run(s, 400)
      [mix.zip(rest).map { |a, b| a.concatenate(b) }, s.warmed]
    ensure
      s.close
    end
  end

  before { described_class.forget! }

  it 'warms new bus and master chains and graphs without changing the samples' do
    cold, none = song(false)
    warm, list = song(true)
    expect(none).to eq([])
    expect(list.map { |w| [w.kind, w.name, w.result] }).to include([:bus, :verb, :played], [:master, :master, :played], [:graph, :air, :played], [:graph, :keys, :played])
    expect(warm.map(&:to_a)).to eq(cold.map(&:to_a))
  end

  it 'only builds a copy that shares a node with the live graphs' do
    lfo = nil
    play = ->(warm) {
      song(warm) { |s|
        lfo = 0.5.hz.lfo
        s.add(lfo * 0.01, name: :wob)
        s.bus(:wob_bus) { |sig| sig * (lfo * 0.5 + 0.5) }
      }
    }
    cold, = play.(false)
    warm, list = play.(true)
    expect(list.find { |w| w.name == :wob_bus }.result).to eq(:built)
    expect(warm.map(&:to_a)).to eq(cold.map(&:to_a))
  end

  # (racks-r3-2, the maintainer's "fix now": the copy's document says
  # rack(:dub), which the sandbox didn't know, so every graph using a named
  # rack failed its warm-up with a LoadError)
  it 'warms graphs that use named effect and instrument racks without changing the samples' do
    racks = ->(s) {
      MB::Sound.arack(:wdub) { |sig| sig.lp4(900) * MB::Sound.knob(:space, 0.5) }
      MB::Sound.irack(:wkeys) { |n| n.synth(voices: 2) { |v| v.hz.saw * v.amp_env(0.01, 0.1, 0.5, 0.05) * 0.1 } }
      MB::Sound.bg(:dubbed, 220.hz.saw.at(0.1).then(&MB::Sound.rack(:wdub)))
      MB::Sound.bg(:played, MB::Sound.seq(MB::Sound::G3, MB::Sound::C4).n8.loop.then(&MB::Sound.rack(:wkeys)))
    }
    cold, = song(false, &racks)
    warm, list = song(true, &racks)
    # (:known when a warm-up of the same node classes ran before: the
    # keys track's synth)
    expect(list.select { |w| %i[dubbed played].include?(w.name) }.map { |w| [w.name, w.result == :known ? :played : w.result, w.reason] }).to contain_exactly([:dubbed, :played, nil], [:played, :played, nil])
    expect(warm.map(&:to_a)).to eq(cold.map(&:to_a))
  end

  # (racks-r3-2, found by SessionFuzz's warm-up check, seeds 36 and 78: the
  # copy printed `knob(:busy)` in its body without the header line that
  # declares it, which the loader refuses)
  it 'warms a graph that reads a session knob' do
    knobbed = ->(s) {
      MB::Sound.knob(:wbusy, 0.5)
      MB::Sound.bg(:knobbed, 330.hz.triangle * MB::Sound.knob(:wbusy) * 0.1)
    }
    cold, = song(false, &knobbed)
    warm, list = song(true, &knobbed)
    w = list.find { |x| x.name == :knobbed }
    expect([w.result, w.reason]).to eq([:played, nil]).or eq([:known, nil])
    expect(warm.map(&:to_a)).to eq(cold.map(&:to_a))
  end

  it 'plays the copy of a track whose generator its track knobs steer, without changing the samples' do
    # (bg-latency-2: the copy read the live :"gdrums/energy" and swing
    # knobs, so it was only built, and YJIT compiled the patch where it
    # landed: Library::Generators.copy_reading)
    beat = ->(s) {
      MB::Sound.track(:gdrums) { |clip| clip.trigger * 0.3 }
      MB::Sound.bg(:gdrums, MB::Sound::L.gen.beat.techno)
    }
    cold, = song(false, &beat)
    warm, list = song(true, &beat)
    w = list.find { |x| x.name == :gdrums }
    expect([w.result, w.reason]).to eq([:played, nil])
    expect(warm.map(&:to_a)).to eq(cold.map(&:to_a))
    expect(cold[0].abs.max).to be > 0.1
  end

  it 'warms a kind and set of node classes once per process' do
    _, list = song(true) { |s| s.bus(:verb2) { |sig| sig.reverb(:room, mix: 1) } }
    expect(list.find { |w| w.name == :verb2 }.result).to eq(:known)
  end

  # (tunnel_vision's riser landed 115 ms after its bar on a busy machine: the
  # block waited for a warm-up that took longer than the last one had)
  it 'goes on without a warm-up that would cost a scheduled block its bar, and lets it end' do
    s = MB::Sound::Session.new(master_gain: 1, output: MB::Sound::NullOutput.new(channels: 2, sleep: true, buffer_size: 256), channels: 2, buffer_size: 256,
                               transport: MB::Sound::Sequence::Transport.new(bpm: 120), realtime: true)
    MB::Sound::Session.with_context(session: s) do
      MB::Sound.bg(:first, 220.hz.at(0.01))
      s.warm_changes = true
      s.send(:note_warm, described_class::Warm.new(kind: :graph, name: :before, ms: 10.0, result: :played, reason: nil)) # (so there seems to be time)
      rounds = 0
      allow(s).to receive(:warm_sandbox).and_wrap_original { |m| rounds += 1; sleep 1.2 if rounds == 1; m.call }
      MB::Sound.at_bar(2) {
        MB::Sound.bg(:late, 330.hz.triangle.at(0.01).lp4(900))
        MB::Sound.bg(:beside, 330.hz.square.at(0.01).hp1(90))
      }

      late = -> { s.journal.entries.reverse_each.find { |e| e.subject == :late } }
      wait_until!('the change to land', timeout: 10) { late.()&.status == :landed }
      expect(late.().lands.pos).to eq(1)
      warms = -> { s.warmed.select { |w| w.name == :late } }
      expect(warms.()[0]).to have_attributes(result: :skipped, reason: /still running 0\.\d\d s before the block's time, which went on without it/)
      # (its first round ends on its own thread, and the second is left out)
      wait_until!('the warm-up to end', timeout: 10) { warms.().length == 2 }
      expect(warms.()[1]).to have_attributes(result: :late, reason: /its last round left out/)
      expect(rounds).to eq(1)

      # (the block's next graph isn't warmed: each wait was half of what the
      # last had left, and the fifth track of a scene missed its bar)
      expect(s.journal.entries.reverse_each.find { |e| e.subject == :beside }.lands.pos).to eq(1)
      expect(s.warmed.select { |w| w.name == :beside }.map { |w| [w.result, w.reason] }).to eq([[:skipped, 'its block had gone on without an earlier one']])

      # (a later block's is: the time the late one took doesn't count)
      MB::Sound.at_bar(s.transport.bar_at(s.transport.position).floor + 2) { MB::Sound.bg(:next, 330.hz.saw.at(0.01).softclip(0.1, 0.2)) }
      wait_until!('the next to be warmed', timeout: 10) { s.warmed.any? { |w| w.name == :next } }
      expect(s.warmed.find { |w| w.name == :next }.result).to eq(:played)
      wait_until!('its threads to end') { Thread.list.none? { |t| t.name.to_s.start_with?('mb-sound-warm') } }
    end
  ensure
    s&.close
  end

  # (kn.rb of warm-wait-1's review: only a warm-up that was waited for went on
  # to the end)
  it 'warms the end of a one-shot whose warm-up its block went on without' do
    s = MB::Sound::Session.new(master_gain: 1, output: MB::Sound::NullOutput.new(channels: 2, sleep: true, buffer_size: 256), channels: 2, buffer_size: 256,
                               transport: MB::Sound::Sequence::Transport.new(bpm: 120), realtime: true)
    MB::Sound::Session.with_context(session: s) do
      MB::Sound.bg(:first, 220.hz.at(0.01))
      s.warm_changes = true
      s.send(:note_warm, described_class::Warm.new(kind: :graph, name: :before, ms: 10.0, result: :played, reason: nil))
      allow(s).to receive(:warm_sandbox).and_wrap_original { |m| sleep 1.2; m.call }
      ends = []
      allow(s).to receive(:play_to_end).and_wrap_original { |m, box, name| ends << name; m.call(box, name) }
      MB::Sound.track(:hit) { |c| c.synth(voices: 1) { |v| v.hz.saw.lp4(900) * v.amp_env(0.01, 0.1, 0.5, 0.05) * 0.05 } }
      MB::Sound.at_bar(2) { MB::Sound.bg(:hit, MB::Sound.seq(MB::Sound::C3, MB::Sound::E3).n8) }
      wait_until!('the end to be warmed', timeout: 10) { !ends.empty? }
      expect(ends).to eq([:hit])
      expect(s.warmed.select { |w| w.name == :hit }.map(&:result)).to eq([:skipped, :late])
      wait_until!('its threads to end', timeout: 10) { Thread.list.none? { |t| t.name.to_s.start_with?('mb-sound-warm') } }
    end
  ensure
    s&.close
  end

  it 'counts a block as one that went on without a warm-up until the next starts' do
    s = new_session(true)
    s.instance_variable_set(:@warm_given_up, 0r) # (as after a seek back to the block's time)
    seen = nil
    MB::Sound::Session.with_context(session: s, time: 0r) { expect(s.send(:warm_given_up?)).to be(true) }
    s.schedule(0r) { seen = s.send(:warm_given_up?) }
    run(s, 2)
    expect(seen).to be(false)
  ensure
    s&.close
  end

  it 'starts a warm-up that leaves its block as long again as the last one took, a given-up one not counted' do
    s = new_session(true)
    s.send(:note_warm, described_class::Warm.new(kind: :graph, name: :before, ms: 800.0, result: :played, reason: nil))
    s.send(:note_warm, described_class::Warm.new(kind: :graph, name: :before, ms: 5000.0, result: :late, reason: nil))
    # (1.5 s and 1.7 s left: 2 whole notes are 4 s)
    { 3/4r => :skipped, 17/20r => :played }.each do |time, result|
      MB::Sound::Session.with_context(session: s, time: s.transport.position + time) { s.add(330.hz.triangle.at(0.01).lp4(900), name: :a) }
      expect(s.warmed.last).to have_attributes(name: :a, result: result)
    end
  ensure
    s&.close
  end

  it 'waits to the end for a warm-up with Warming.always' do
    s = MB::Sound::Session.new(master_gain: 1, output: MB::Sound::NullOutput.new(channels: 2, sleep: false), channels: 2, buffer_size: 256, realtime: true)
    { false => false, true => true }.each do |always, done|
      described_class.always = always
      lefts = [1.0]
      allow(s).to receive(:scheduled_time_left) { lefts.shift || 0.1 }
      worker = Thread.new { sleep 0.1 }
      expect(s.send(:join_in_time, worker)).to be(done)
      worker.join
    end
  ensure
    described_class.always = false
    s&.close
  end

  it 'reports a warm-up its block went on without that took the render lock' do
    s = new_session(true)
    error = described_class::LockOrderError.new('spec')
    worker = Thread.new { Thread.current.report_on_exception = false; raise error }
    expect(MB::Sound).to receive(:live_error).with(error)
    noted = nil
    s.send(:finish_later, worker, []) { |e| noted = e }.join
    expect(noted).to be(error)
  ensure
    s&.close
  end

  it 'skips a warm-up in a scheduled block without the time for it' do
    s = new_session(true)
    s.add(110.hz.saw.at(0.1), name: :a)
    run(s, 4)
    # (as the scheduler thread runs a block 0.1 s before its time)
    MB::Sound::Session.with_context(session: s, time: s.transport.position + 1/20r) do
      s.bus(:late) { |sig| sig.reverb(:room, mix: 1) }
    end
    expect(s.warmed.last).to have_attributes(name: :late, result: :skipped, reason: /0.10 s before the block's time/)
  ensure
    s&.close
  end

  # (typed-lines-1's review: a carry's warm-up plays two copies, and its first
  # was judged by the short guess of a kind never warmed, so a scheduled `fx`
  # ran one it had no time for and landed late)
  it 'expects a carry to take twice the last graph warm-up, and the exercise, before one was played' do
    s = new_session(true)
    exercised = described_class.carry_exercised?
    s.send(:note_warm, described_class::Warm.new(kind: :graph, name: :a, ms: 800.0, result: :played, reason: nil))
    described_class.instance_variable_set(:@carry_exercised, false)
    expect(s.send(:warm_estimate, :carry)).to be_within(1e-9).of(1.6 + described_class::CARRY_EXERCISE_SECONDS)
    described_class.instance_variable_set(:@carry_exercised, true)
    expect(s.send(:warm_estimate, :carry)).to be_within(1e-9).of(1.6)
    s.send(:note_warm, described_class::Warm.new(kind: :carry, name: :a, ms: 700.0, result: :played, reason: nil))
    expect(s.send(:warm_estimate, :carry)).to be_within(1e-9).of(0.7)
    expect(s.send(:warm_estimate, :bus)).to eq(described_class::WARM_GUESS)
  ensure
    described_class.instance_variable_set(:@carry_exercised, exercised)
    s&.close
  end

  it 'warms a carry with one copy when the second fails to build' do
    s = new_session(true)
    described_class.forget!
    MB::Sound::Session.with_context(session: s) do
      s.add(110.hz.saw.at(0.1), name: :a)
      run(s, 4)
      builds = 0
      s.add(110.hz.saw.lp1(900).at(0.1), name: :a, carry: true, warm: -> { (builds += 1).odd? ? 110.hz.saw.lp1(900).at(0.1) : raise('once') })
      expect(builds).to be >= 2
    end
    expect(s.warmed.last).to have_attributes(kind: :carry, name: :a, result: :played)
  ensure
    s&.close
  end

  it "warms in an offline render's scheduled block, which runs half a bar ahead" do
    s = new_session(true)
    MB::Sound::Session.with_context(session: s) do
      s.add(110.hz.saw.at(0.1), name: :a)
      MB::Sound.at_bar(2) { MB::Sound.bus(:late) { |sig| sig.reverb(:room, mix: 1) } }
      run(s, 380) # (bar 2 at 120 BPM: 375 buffers)
    end
    expect(s.warmed.find { |w| w.name == :late }).to have_attributes(result: :played)
  ensure
    s&.close
  end

  # (fix-warm-deadlock-1107: an offline render's scheduled block holds the
  # render lock while it waits for its warm-up; the warm-up thread took
  # the lock to destroy a branch its copy made on a live Tee, and the two
  # waited for each other: batch 18's soak hung for 80 minutes on a `cue`
  # whose recipe copy branched a node of the live graph)
  it "warms a copy that branches a live node in an offline render's scheduled block without a deadlock" do
    s = new_session(true)
    described_class.always = true # (as SessionFuzz's :warm relation: no time margin)
    src = 220.hz.sine
    graph = src * 0.5 + src * 0.25 # (src teed, in the live graph)
    MB::Sound::Session.with_context(session: s) do
      s.add(110.hz.saw.at(0.1), name: :a)
      MB::Sound.at_bar(2) { s.add(graph, name: :b, warm: -> { src * 0.1 }) }
    end
    renderer = Thread.new { run(s, 380) } # (bar 2 at 120 BPM: 375 buffers)
    expect(renderer.join(30)).not_to be_nil, 'the offline render deadlocked in a warm-up'
    expect(s.warmed.find { |w| w.name == :b }).to have_attributes(result: :built)
    # (the copy's branch destroyed again, by the thread that waited)
    expect(src.instance_variable_get(:@internal_tee).branches.length).to eq(2)
  ensure
    described_class.always = false
    s&.close unless renderer&.alive? # (a deadlocked render can't close)
  end

  it "raises LockOrderError when a warm-up thread takes its session's render lock" do
    s = new_session(true)
    expect {
      s.add(330.hz.sine * 0.1, name: :c, warm: -> { s.with_render_lock { 330.hz.sine * 0.1 } })
    }.to raise_error(described_class::LockOrderError, /warm-up thread took its session's render lock/)
  ensure
    s&.close
  end

  # (session-2, the maintainer's "In background": the console returns at
  # once; the change lands once warm)
  describe 'in the background' do
    # A session warming console commands' new graphs in the background,
    # each warm-up round waiting for a token from the returned Queue.
    def background_session
      s = new_session(true)
      s.warm_background = true
      gate = Queue.new
      allow(s).to receive(:warm_round).and_wrap_original { |m, *a, **k, &b| gate.pop; m.call(*a, **k, &b) }
      [s, gate]
    end

    def landed?(s, name) = s.journal.changes.any? { |e| e.subject == name && e.kind == :bg && e.status == :landed }

    # Waits (up to 10 s) until no queued change of +s+ waits for a warm-up
    # and +name+'s warm-up is listed.
    def wait_released(s, name)
      deadline = MB::U.clock_now + 10
      until s.warmed.any? { |w| w.name == name } && s.instance_variable_get(:@changes).none? { |c| s.send(:held?, c) }
        raise 'the warm-up never finished' if MB::U.clock_now > deadline
        sleep 0.01
      end
    end

    it 'returns at once, holding the change until the warm-up is done, then lands it (one hold per command)' do
      s, gate = background_session
      MB::Sound::Session.with_context(session: s) do
        entry = MB::Sound.bg(:pad, 220.hz.triangle.at(0.1))
        expect(entry.to_s).to match(/bg :pad lands .* \(queued\)/)
        mix = run(s, 10)
        expect(mix[0].abs.max).to eq(0)
        expect(s.queued(:pad).length).to eq(1)

        2.times { gate << true } # (two rounds)
        wait_released(s, :pad)
        mix = run(s, 2)
        expect(mix[0].abs.max).to be > 0.05
        expect(s.warmed.find { |w| w.name == :pad }).to have_attributes(kind: :graph, result: :played)
      end
    ensure
      s&.close
    end

    # (dropouts-real-1's review: played before the change could land, a
    # one-shot's end moved a line typed close to the bar to the next one)
    it "lets a one-shot's change land before the end of its notes is warmed" do
      s, gate = background_session
      ended = Queue.new
      allow(s).to receive(:play_to_end).and_wrap_original { |m, *a| m.call(*a).tap { ended << true } }
      MB::Sound::Session.with_context(session: s) do
        MB::Sound.bg(:once, MB::Sound.seq(MB::Sound::C4).n4.synth(voices: 1) { |v| v.hz.saw * v.amp_env(0.01, 0.1, 0.5, 0.05) * 0.1 })
        2.times { gate << true } # (its two rounds, not the end's)
        wait_released(s, :once)
        expect(run(s, 4)[0].abs.max).to be > 0.01
        expect(ended).to be_empty
        gate << true
        expect(ended.pop(timeout: 10)).to eq(true)
      end
    ensure
      s&.close
    end

    # (form-start-1: a held start doesn't move an idle timeline, so a
    # scene's tracks land where it stood, first notes included)
    it 'keeps an idle timeline where it is while the start waits, landing it there' do
      s, gate = background_session
      MB::Sound::Session.with_context(session: s) do
        MB::Sound.track(:a) { |c| c.gate * 0.5 }
        MB::Sound.scene(:x, a: MB::Sound.seq(MB::Sound::C4).n4.loop)
        MB::Sound.go(:x)
        run(s, 20)
        expect(s.transport.position).to eq(0)
        expect(s.idle?).to eq(false) # (wait and PlaybackEnd still see a start coming)
        2.times { gate << true }
        wait_released(s, :a)
        mix = run(s, 1)
        expect(s.journal.changes.find { |e| e.subject == :a }.lands.to_s).to eq('1:1')
        expect(mix[0][0]).to eq(0.5) # (the first note, from its first sample)
      end
    ensure
      s&.close
    end

    it 'lands a change whose time passed meanwhile on its launch point\'s next alignment' do
      s, gate = background_session
      MB::Sound::Session.with_context(session: s) do
        s.warm_changes = false
        s.add(0.0.constant, name: :clock, on: :now) # (keeps the timeline moving)
        s.warm_changes = true
        bar = 96000 / 256 # (buffers a bar at 120 BPM)
        MB::Sound.bg(:pad, 220.hz.triangle.at(0.1), on: :bar)
        (bar + 20).times { s.process_buffer } # (past the bar it was for)
        expect(landed?(s, :pad)).to eq(false)
        2.times { gate << true }
        wait_released(s, :pad)
        entry = s.queued(:pad).first
        expect(entry.lands.to_s).to eq('3:1')
        s.process_buffer until s.frame >= 2 * 96000 + 256
        expect(landed?(s, :pad)).to eq(true)
        expect(s.journal.changes.find { |e| e.subject == :pad }.lands.to_s).to eq('3:1')
      end
    ensure
      s&.close
    end

    it 'warms in the foreground in scheduled blocks, offline (by default), and in replays' do
      s = new_session(true)
      expect(s.warm_background).to eq(:auto)
      expect(s.send(:warm_hold_for_add)).to be_nil # (offline)
      s.warm_background = true
      MB::Sound::Session.with_context(session: s, time: 1r) { expect(s.send(:warm_hold_for_add)).to be_nil }
      expect(s.send(:warm_hold_for_add)).to be_a(MB::Sound::Session::Warming::WarmHold)
      expect { s.warm_background = :yes }.to raise_error(ArgumentError, /:auto, true, or false/)
    ensure
      s&.close
    end
  end

  it 'is on for realtime sessions with YJIT, off offline, and never in sandboxes' do
    s = new_session(:auto)
    expect(s.warming?).to eq(false)
    box = s.warm_sandbox
    described_class.always = true
    expect(s.warming?).to eq(true)
    expect(box.warming?).to eq(false)
  ensure
    described_class.always = false
    box&.close
    s&.close
  end

  it 'raises for other settings' do
    s = new_session(false)
    expect { s.warm_changes = :yes }.to raise_error(ArgumentError, /:auto, true, or false/)
  ensure
    s&.close
  end

  # Skipped only at the counts, after the runs they come from: those still
  # check that the songs play, and count for the coverage.
  no_counts = 'YJIT compiles 12 times fewer blocks under coverage (its line and branch events), so the counts mean nothing'

  # The point of it (dropouts-2): with YJIT, a new bus's landing buffer
  # compiled ~60 ms of code on the render thread (offline, 256 frames).
  # Measured in a subprocess with YJIT (specs run without it) as YJIT's
  # compiled block count, which doesn't depend on machine load the way
  # compile milliseconds do (fixes-1030: 13-16 ms under suite load vs 7
  # alone).
  it 'leaves almost nothing for YJIT to compile where a warmed bus lands' do
    skip 'needs YJIT' unless defined?(RubyVM::YJIT) && RubyVM::YJIT.respond_to?(:enable)

    script = <<~'RUBY'
      require 'mb/sound'
      s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 256, channels: 2)
      s.warm_changes = ENV['WARM'] == '1'
      compiled = -> { RubyVM::YJIT.runtime_stats[:compiled_block_count] }
      MB::Sound::Session.with_context(session: s) do
        MB::Sound.bg(:pad, 220.hz.saw.lp4(800, resonance: 0.3).at(0.1))
        200.times { s.process_buffer }
        MB::Sound.bus(:verb) { |sig| sig.reverb(:hall, mix: 1) }
        MB::Sound.feed(:pad, :verb, -6.db, on: :bar)
        worst = 200.times.map { c = compiled.call; s.process_buffer; compiled.call - c }.max
        puts "worst #{worst}"
      end
      s.close
    RUBY
    worst = %w[0 1].map { |w|
      out, status = Open3.capture2e({ 'MB_SOUND_YJIT' => '1', 'WARM' => w }, RbConfig.ruby, '-I', File.expand_path('../../../../../lib', __dir__), '-e', script)
      expect(status).to be_success, out
      Integer(out[/worst (\d+)/, 1])
    }
    # (Mac container, 2026-10-30, the same at any load: cold 1735 blocks
    # (~70 ms), warm 184 (~7 ms), the rest the feed's undo snapshot and
    # knob glide)
    expect(worst[1]).to be < [400, worst[0] / 4].min
  end

  # typed-lines-1: an effect added to a playing track dropped audio in every
  # run (the maintainer adds effects while playing).  The rebuild carries the
  # playing graph's state (Session::Carry), and no warm-up had ever carried
  # anything, so YJIT compiled all of it, and every node class's snapshot
  # code, in the landing block: 1,600 blocks, ~100 ms on the render thread.
  # Counted like the bus above, so machine load doesn't matter.
  it 'leaves almost nothing for YJIT to compile where a rebuild carrying the running state lands' do
    skip 'needs YJIT' unless defined?(RubyVM::YJIT) && RubyVM::YJIT.respond_to?(:enable)

    script = <<~'RUBY'
      require 'mb/sound'
      s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 256, channels: 2)
      s.warm_changes = ENV['WARM'] == '1'
      compiled = -> { RubyVM::YJIT.runtime_stats[:compiled_block_count] }
      MB::Sound::Session.with_context(session: s) do
        MB::Sound.track(:lead, MB::Sound.seq([MB::Sound::C3, MB::Sound::G3]).n1.loop) { |c|
          MB::Sound.synth(c, voices: 4) { |v| v.hz.saw.lp4(900) * v.amp_env(0.005, 0.2, 0.7, 0.1) } * 0.2
        }
        MB::Sound.bg(:lead)
        400.times { s.process_buffer }
        added = nil
        [:hall, ->(sig) { sig.lp1(3000) }, :off].each { |fx|
          MB::Sound.fx(:lead, fx)
          worst = 400.times.map { c = compiled.call; s.process_buffer; compiled.call - c }.max
          added ||= worst
          puts "worst #{worst}"
        }
        raise 'nothing carried' unless s.instance_variable_get(:@last_carry)&.matched.to_i > 0
      end
      s.close
    RUBY
    cold, warm = %w[0 1].map { |w|
      out, status = Open3.capture2e({ 'MB_SOUND_YJIT' => '1', 'WARM' => w }, RbConfig.ruby, '-I', File.expand_path('../../../../../lib', __dir__), '-e', script)
      expect(status).to be_success, out
      out.scan(/worst (\d+)/).map { |(n)| Integer(n) }
    }
    puts "cold #{cold} warm #{warm}" if ENV['SHOW_COUNTS']
    skip no_counts if Coverage.running?
    expect(cold.first).to be > 800 # (the case is the one that dropped)
    expect(warm.max).to be < 200
  end

  # dropouts-real-1: the longest dropout of the maintainer's evening (90 ms)
  # came where the phrase of the surface's AUDITION ended: the voices of a
  # Synth whose notes run out play unfused and are taken down, which no
  # warm-up had played.
  it 'leaves almost nothing for YJIT to compile where the notes of a warmed one-shot graph end' do
    skip 'needs YJIT' unless defined?(RubyVM::YJIT) && RubyVM::YJIT.respond_to?(:enable)

    script = <<~'RUBY'
      require 'mb/sound'
      s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 256, channels: 2)
      s.warm_changes = true
      MB::Sound::Session::Warming.prepend(Module.new { def warm_end(*) = nil }) if ENV['WARM'] == '0'
      compiled = -> { RubyVM::YJIT.runtime_stats[:compiled_block_count] }
      MB::Sound::Session.with_context(session: s) do
        MB::Sound.bg(:pad, 220.hz.saw.lp4(800, resonance: 0.3).at(0.1))
        200.times { s.process_buffer }
        if ENV['LOOP'] # (the same instrument looping first: its end isn't warmed by that)
          MB::Sound.bg(:loop, MB::Sound::L.inst.init.(MB::Sound.seq(MB::Sound::C4, MB::Sound::E4).n8.loop))
          200.times { s.process_buffer }
          MB::Sound.stop(:loop)
          200.times { s.process_buffer }
        end
        MB::Sound.bg(:once, MB::Sound::Library::Audition.playable(MB::Sound::L.inst.init))
        s.process_buffer
        raise 'not playing' unless s.players.key?(:once)
        worst = 0
        n = 0
        while s.players.key?(:once) && n < 700
          c = compiled.call
          s.process_buffer
          worst = [worst, compiled.call - c].max if n > 100 # (past the landing)
          n += 1
        end
        raise 'not warmed' unless %i[played known].include?(s.warmed.last.result)
        puts "worst #{worst}"
      end
      s.close
    RUBY
    # (warmed after a loop of the same instrument, whose own warm-up has no
    # end: the harder case)
    cold, warm = [['0', nil], ['1', '1']].map { |w, looping|
      out, status = Open3.capture2e({ 'MB_SOUND_YJIT' => '1', 'WARM' => w, 'LOOP' => looping }, RbConfig.ruby, '-I', File.expand_path('../../../../../lib', __dir__), '-e', script)
      expect(status).to be_success, out
      Integer(out[/worst (\d+)/, 1])
    }
    puts "cold #{cold} warm #{warm}" if ENV['SHOW_COUNTS']
    skip no_counts if Coverage.running?
    expect(cold).to be > 800 # (the case is the one that dropped)
    expect(warm).to be < 300
  end
end
