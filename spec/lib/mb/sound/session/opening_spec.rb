# A song file's opening lines are bar 1: played live, the clock waits until
# they are built, and all of them start on one sample, as in a render (the
# maintainer, 2026-12-26: "the first lines of a file are bar 1").
RSpec.describe(MB::Sound::Session::Opening, :aggregate_failures) do
  after { MB::Sound.rewind }

  let(:song) {
    ->(_p) {
      MB::Sound.bpm 240
      MB::Sound.bg :a, 0.25.constant, fade: 0
      sleep slow
      MB::Sound.bg :b, 0.5.constant, fade: 0
      MB::Sound.at_bar(1) { MB::Sound.bg :c, 0.0625.constant, fade: 0 }
      MB::Sound.at_bar(1, beat: 2) { MB::Sound.stop :c, fade: 0 }
      MB::Sound.bg :d, 0.125.constant, fade: 0, at: MB::Sound.bar(2, beat: 3)
      MB::Sound.stop :all, fade: 0, at: MB::Sound.bar(3)
    }
  }
  let(:slow) { 0 }

  def runner(*argv) = MB::Sound::ScriptRunner.new(:song, {}, argv: ['-q', *argv], script: 'bin/example_song.rb')

  # What the first channel of the song's mix plays live, from the first frame
  # rendered, on a render thread of its own.
  def live(*argv, output: MB::Sound::NullOutput.new(channels: 2, sleep: :virtual), &block)
    heard = []
    s = MB::Sound::Session.new(output: output, transport: MB::Sound::Sequence::Transport.new(bpm: 120), master_gain: 1, realtime: true)
    s.add_tap { |mix| heard << mix[0].dup }
    MB::Sound::Session.with_context(session: s) { runner(*argv).run_song(&(block || song)) }
    heard.empty? ? Numo::SFloat[] : SpecBuffers.join(heard)
  ensure
    s&.close
  end

  def rendered(*argv, &block)
    out = tmp_path('song.wav')
    runner(*argv, '-o', out).run_song(&(block || song))
    MB::Sound.read(out)[0] / 10**(-10 / 20.0)
  end

  # [value, frames] of each constant stretch.
  def steps(data) = data.to_a.map { |v| v.round(4) }.chunk_while { |a, b| a == b }.map { |l| [l[0], l.length] }.reject { |v, _| v == 0 }

  let(:expected) { [[0.8125, 12000], [0.75, 60000], [0.875, 24000]] }

  it 'renders the parts at their bars' do
    expect(steps(rendered)).to eq(expected)
  end

  # (a tween counts from where it began on its clock; the wait isn't on any)
  it 'begins tweens in bars, in seconds, and on a clock at bar 1, however long the lines take' do
    moving = ->(_p) {
      MB::Sound.bpm 240
      MB::Sound.bg :a, MB::Sound.tween([0.0, 0.25], 2.bars, curve: :linear), fade: 0
      sleep 0.2
      MB::Sound.bg :b, MB::Sound.tween([0.0, 0.25], 2.seconds, curve: :linear), fade: 0
      MB::Sound.bg :c, MB::Sound.tween([0.0, 0.25], 2.bars, curve: :linear).clocked(2.seconds), fade: 0
      MB::Sound.stop :all, fade: 0, at: MB::Sound.bar(3)
    }
    played = live(&moving)
    first = played.ne(0).where[0]
    data = played[first...(first + 90_000)]
    expect(data[47_999]).to be_within(1e-3).of(0.375)
    expect((data - rendered(&moving)[0...90_000]).abs.max).to be < 1e-4
  end

  context 'with a line that is slow to build' do
    let(:slow) { 0.4 } # (0.8 of its bars at 240 BPM: the next ones came in late)

    it 'starts every opening line, blocks for bar 1 too, on the first frame' do
      expect(steps(live)).to eq(expected)
    end

    it 'keeps the output fed with silence meanwhile' do
      out = MB::Sound::NullOutput.new(channels: 2, sleep: true)
      before = nil
      live(output: out) { |_p|
        MB::Sound.bg :a, 0.25.constant.until(1.n16), fade: 0
        sleep 0.2
        before = [out.frames_written, MB::Sound::Session.current.frame, MB::Sound::Session.current.opening?]
      }
      expect(before[0]).to be > 1600
      expect(before[1..]).to eq([0, true])
    end
  end

  it 'starts at --from with every part on one sample, leaving out what is over, as --seek renders it' do
    song = ->(_p) {
      MB::Sound.bpm 240
      MB::Sound.bg :over, 0.0625.constant.until(1.bar), fade: 0
      MB::Sound.bg :a, 0.25.constant.until(4.bars), fade: 0
      MB::Sound.bg :b, 0.5.constant.until(4.bars), fade: 0, at: MB::Sound.bar(2)
      MB::Sound.at_bar(4) { MB::Sound.bg :c, 0.125.constant.until(4.bars), fade: 0 }
    }
    heard = steps(live('--from', '3', '--bars', '2', &song))
    expect(heard[0..1]).to eq([[0.75, 48000], [0.875, 48000]])
    expect(steps(rendered('--from', '3', '--seek', '--bars', '2', &song))[0..1]).to eq(heard[0..1])
  end

  it 'ends at --bars, lines that wait for a later bar included' do
    heard = live('--bars', '1') { |_p|
      MB::Sound.bpm 240
      MB::Sound.bg :a, 0.25.constant, fade: 0
      MB::Sound.bg :b, 0.5.constant, fade: 0, at: MB::Sound.bar(1, beat: 3.5)
      MB::Sound.bg :c, 0.125.constant, fade: 0, at: MB::Sound.bar(3)
      MB::Sound.outro at: MB::Sound.bar(5)
    }
    expect(steps(heard)).to eq([[0.25, 30000], [0.75, 18000]])
  end

  it 'starts a flow on its first sample, with the lines around it' do
    song = ->(_p) {
      MB::Sound.bpm 240
      set = MB::Sound::Session.current.arrangement
      MB::Sound.bg :under, 0.5.constant, fade: 0
      set.track(:x, 0.25.constant)
      set.scene(:one, x: :on)
      set.scene(:two, x: :cut)
      MB::Sound.flow { one 1; two 1 }
      sleep 0.2
      MB::Sound.stop :under, fade: 0, at: MB::Sound.bar(3)
    }
    heard = steps(live('--bars', '2', &song))
    expect(heard[0][0]).to eq(0.75)
    expect(heard[0][1]).to be_within(1).of(48000) # (:two cuts :x over a declick)
  end

  it 'starts the clock when the song waits inside its block' do
    seen = nil
    heard = live { |_p|
      MB::Sound.bg :a, 0.25.constant.until(1.n4), fade: 0
      MB::Sound.wait
      seen = MB::Sound::Session.current.opening?
      MB::Sound.bg :b, 0.5.constant.until(1.n4), fade: 0
    }
    expect(seen).to eq(false)
    expect(steps(heard)).to eq([[0.25, 24000], [0.5, 24000]])
  end

  describe 'a block that waits for the sound before it returns' do
    around do |example|
      Timeout.timeout(30) { example.run }
    ensure
      MB::Sound::Session::Opening.limit = MB::Sound::Session::Opening.asleep = nil
    end

    let(:a) { -> { MB::Sound.bg :a, 0.25.constant.until(1.n4), fade: 0 } }

    # The song's own thread, killed at the end: for blocks that never return.
    def endless(&block)
      heard = []
      s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: true), master_gain: 1, realtime: true, transport: MB::Sound::Sequence::Transport.new(bpm: 120))
      s.add_tap { |mix| heard << mix[0].dup }
      t = Thread.new { MB::Sound::Session.with_context(session: s) { runner.run_song(&block) } }
      deadline = MB::U.clock_now + 10
      sleep 0.01 until heard.length > 40 || MB::U.clock_now > deadline
      t.kill
      t.join(5)
      steps(SpecBuffers.join(heard))[0]
    ensure
      s&.close
    end

    it 'starts the clock at a foreground play' do
      heard = live { |_p| a.call; MB::Sound.play 0.5.constant.until(1.n4), quiet: true }
      expect(steps(heard)[0][0]).to eq(0.75)
    end

    it "starts the clock at a capture's wait" do
      got = nil
      out = MB::Sound::NullOutput.new(channels: 2, sleep: true)
      live(output: out) { |_p| a.call; got = MB::Sound.capture_audio(1.n16).wait(10).done? }
      expect(got).to eq(true)
    end

    it 'waits for lines that build for longer than they may sleep' do
      MB::Sound::Session::Opening.asleep = 0.1
      stub_const('MB::Sound::Session::Opening::LIBRARY', __dir__)
      heard = live(output: MB::Sound::NullOutput.new(channels: 2, sleep: true)) { |_p|
        a.call
        Thread.new { sleep 0.3 }.join # (as the library waits for a warm-up's thread)
        ends = MB::U.clock_now + 0.2
        nil until MB::U.clock_now > ends
        MB::Sound.bg :b, 0.5.constant.until(1.n4), fade: 0
      }
      expect(steps(heard)).to eq([[0.75, 24000]])
    end

    it 'does not start it at start, which waits for nothing' do
      opening = nil
      live { |_p| a.call; MB::Sound.start; opening = MB::Sound::Session.current.opening? }
      expect(opening).to eq(true)
    end

    it 'starts it for one that sleeps and never returns, and says so' do
      MB::Sound::Session::Opening.asleep = 0.2
      expect { expect(endless { |_p| a.call; loop { sleep 0.05 } }).to eq([0.25, 24000]) }.to output(/first lines wait for 0.2 s without building anything, so the clock starts/).to_stderr
    end

    it 'starts it after the limit for one that never returns and never sleeps' do
      MB::Sound::Session::Opening.limit = 0.3
      expect { expect(endless { |_p| a.call; loop { Thread.pass } }).to eq([0.25, 24000]) }.to output(/still run after 0.3 s, so the clock starts/).to_stderr
    end

    # (the render thread may not look while a line builds: all of that time
    # counted as asleep if the next look found it in a sleep)
    it 'counts what it sees as asleep, not what went by between two looks' do
      MB::Sound::Session::Opening.asleep = 0.2
      s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 1, sleep: false), channels: 1, buffer_size: 800, realtime: true)
      s.define_singleton_method(:start_thread) { nil }
      sleeper = Thread.new { s.begin_opening; sleep }
      sleep 0.01 until sleeper.status == 'sleep' && s.opening?
      sleep 0.3
      expect(3.times.map { s.send(:opening_silence?) }).to eq([true] * 3)
      sleep 0.3
      expect(s.send(:opening_silence?)).to eq(true)
      expect(s.instance_variable_get(:@opening_watch).asleep).to be_between(0.0001, 0.12)
    ensure
      sleeper&.kill
      s&.close
    end

    {
      'a Queue' => -> { q = Queue.new; MB::Sound.at_bar(1, beat: 1.5) { q << 1 }; q.pop(timeout: 20) },
      'a condition' => -> {
        m = Monitor.new
        c = m.new_cond
        came = false
        MB::Sound.at_bar(1, beat: 1.5) { m.synchronize { came = true; c.signal } }
        m.synchronize { c.wait(20) until came }
        came
      },
      'a thread' => -> { came = false; MB::Sound.at_bar(1, beat: 1.5) { came = true }; Thread.new { sleep 0.01 until came; 1 }.value },
    }.each do |name, wait|
      it "starts it for one that waits for its own block with #{name}" do
        MB::Sound::Session::Opening.asleep = 0.2
        got = nil
        started = MB::U.clock_now
        expect {
          live(output: MB::Sound::NullOutput.new(channels: 2, sleep: true)) { |_p| a.call; got = wait.call }
        }.to output(/the clock starts/).to_stderr
        expect(got).to be_truthy
        expect(MB::U.clock_now - started).to be < 15
      end
    end

    it 'starts it for one that waits for its own block at a bar' do
      MB::Sound::Session::Opening.asleep = 0.2
      came = false
      expect {
        live(output: MB::Sound::NullOutput.new(channels: 2, sleep: true)) { |_p|
          a.call
          MB::Sound.at_bar(1, beat: 1.5) { came = true }
          sleep 0.01 until came
        }
      }.to output(/the clock starts/).to_stderr
      expect(came).to eq(true)
    end
  end

  it 'ends the program with the error of a song whose lines raise, and with Ctrl-C while they build' do
    song = tmp_path('song.rb')
    ready = tmp_path('ready')
    write = ->(last) {
      File.write(song, <<~RUBY)
        #!/usr/bin/env -S bundle exec ruby
        require 'mb-sound'
        MB::Sound.use_output(MB::Sound::NullOutput.new(channels: 2, sleep: true))
        MB::Sound.song_script { MB::Sound.bg :a, 220.hz.sine; #{last} }
      RUBY
      File.chmod(0o755, song)
    }
    write.('raise "a broken line"')
    text, status = run_script(song, '-q', real: true)
    expect(status.exitstatus).to eq(1)
    expect(text).to include('a broken line')

    write.("File.write(#{ready.inspect}, ''); sleep 60")
    r, w = IO.pipe
    pid = Process.spawn({ 'BUNDLE_GEMFILE' => File.expand_path('../../../../../Gemfile', __dir__) }, 'bundle', 'exec', 'ruby', song, '-q', out: w, err: w, pgroup: true)
    w.close
    begin
      Timeout.timeout(60) { sleep 0.05 until File.exist?(ready) }
      Process.kill(:INT, -pid)
      _, st = Timeout.timeout(20) { Process.wait2(pid) }
      expect(st.success?).not_to eq(true)
    ensure
      Process.kill(:KILL, -pid) rescue nil # rubocop:disable Style/RescueModifier
      r.close
    end
  end

  it 'plays nothing of a song whose lines raise' do
    heard = nil
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: true), realtime: true, transport: MB::Sound::Sequence::Transport.new(bpm: 120))
    heard = []
    s.add_tap { |mix| heard << mix[0].dup }
    MB::Sound::Session.with_context(session: s) {
      expect {
        runner.run_song { |_p| MB::Sound.bg(:a, 1.constant, fade: 0); MB::Sound.at_bar(1) { MB::Sound.bg(:b, 1.constant) }; raise Interrupt }
      }.to raise_error(Interrupt)
    }
    sleep 0.1
    expect(s.opening?).to eq(false)
    expect(s.idle?).to eq(true)
    expect(heard.map { |b| b.abs.max }.max.to_f).to eq(0)
  ensure
    s&.close
  end

  it 'leaves what waited before a song whose lines raise' do
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: true), realtime: true)
    MB::Sound::Session.with_context(session: s) {
      mine = [MB::Sound.at_bar(9) { nil }, MB::Sound.every(1) { nil }]
      MB::Sound.outro at: MB::Sound.bar(9)
      expect {
        runner.run_song { |_p| MB::Sound.bg(:a, 1.constant); MB::Sound.at_bar(5) { nil }; MB::Sound.untrack(:a, at: MB::Sound.bar(5)); raise 'broken' }
      }.to raise_error('broken')
      expect(s.scheduled.map(&:id)).to match_array(mine.map(&:id))
      expect(s.queued.map(&:to_s)).to eq(['outro lands 9:1 (queued)'])
    }
  ensure
    s&.close
  end

  it 'leaves a session that plays, renders, or opens already alone' do
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 1, sleep: false), channels: 1, realtime: false)
    expect(s.begin_opening).to eq(false)
    s.close
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 1, sleep: true), channels: 1, realtime: true)
    expect(s.begin_opening).to eq(true)
    expect(s.begin_opening).to eq(false)
    s.end_opening
    s.add(1.constant, name: :a)
    expect(s.begin_opening).to eq(false)
    expect(MB::Sound::Session.with_context(session: s) { MB::Sound::Session.opening { :value } }).to eq(:value)
  ensure
    s&.close
  end
end
