# What `cancel` and an `outro` typed at the console take out before its time is
# one undo step: undo puts back what is still to come, redo! takes it out again
# (the maintainer, 2026-12-26).
RSpec.describe(MB::Sound::Session::Cancels, :aggregate_failures) do
  let(:s) { new_session }
  let(:take) { MB::Sound::Take.new(session: s) }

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

  # A line typed at the console (its text, evaluated as the console does).
  def type(text, ses = s)
    MB::Sound::Session.with_context(session: ses) { ses.equal?(s) ? take.line(text, MB::Sound::Take.console_binding) : MB::Sound::Take.console_binding.eval(text) }
  end

  def run(bars, ses = s) = SpecBuffers.join((bars * 60).to_i.times.map { ses.process_buffer(800)[0].dup })
  def levels(data) = data.to_a.map { |v| v.round(4) }.chunk_while { |a, b| a == b }.select { |l| l.length > 1000 }.map { |l| [l[0], (l.length / 3000.0).round / 16.0] }
  def waits(ses = s) = ses.scheduled.map(&:to_s) + ses.markers.waits.map(&:to_s) + ses.queued.map(&:to_s)

  before { type('bg :a, 0.5.constant, fade: 0') }

  # [what waits, how it is canceled, what is heard once undo put it back]
  {
    'at_bar' => ['at_bar(3) { bg :b, 0.25.constant, fade: 0 }', 'cancel', [[0.5, 2], [0.75, 2]]],
    'at_bar, by its handle' => ['$h = at_bar(3) { bg :b, 0.25.constant, fade: 0 }', '$h.cancel', [[0.5, 2], [0.75, 2]]],
    'at_bar, given to cancel' => ['$h = at_bar(3) { bg :b, 0.25.constant, fade: 0 }', 'cancel $h', [[0.5, 2], [0.75, 2]]],
    'every' => ['n = 0; every(1) { n += 1; bg :b, (0.125 * n).constant, fade: 0 if n < 3 }', 'cancel', nil],
    'at_marker' => ['at_marker(:drop) { bg :b, 0.25.constant, fade: 0 }', 'cancel', [[0.5, 2], [0.75, 2]]],
    'at_marker, reached ahead' => ['marker :drop, at: bar(3); at_marker(:drop) { bg :b, 0.25.constant, fade: 0 }', 'cancel', [[0.5, 2], [0.75, 2]]],
    'a line with a bar' => ['outro fade: 0, at: bar(3)', 'cancel queued: :all', [[0.5, 2], [0, 2]]],
    'a queued change' => ['stop :a, fade: 0, at: bar(3)', 'cancel queued: :a', [[0.5, 2], [0, 2]]],
  }.each do |name, (line, cancel, heard)|
    it "is one step for #{name}: undo puts it back, redo! cancels it again, and a replay does the same" do
      type(line)
      type('bpm 240')
      was = waits
      expect(was.length).to eq(1)
      2.times do |i|
        type(i == 0 ? cancel : 'redo!')
        expect(waits).to eq([])
        type('undo')
        expect(waits).to eq(was)
      end
      expect(s.undo_steps.last.label).not_to start_with('cancel')
      type('marker :drop, at: bar(3)') if name == 'at_marker'
      got = run(4)
      expect(levels(got)).to eq(heard) if heard

      r = take.replay
      [800, 367].each do |size|
        again = []
        r.render(MB::Sound::NullOutput.new(channels: 1, sleep: false), channels: 1, finish: 7/2r, tail: nil, buffer_sizes: [size]) { |mix| again << mix[0].dup }
        again = SpecBuffers.join(again)
        n = [again.length, got.length].min
        expect(n).to be >= 96_000
        expect(again[0...n]).to eq(got[0...n]), "#{size} frames"
      end
    end
  end

  it 'leaves a repeating block to its next turn, and what has passed where it is, saying so' do
    type('$n = []; every(1) { $n << bar_now = MB::Sound::Session.context.time.to_i + 1 }; at_bar(3) { $n << :three }; at_bar(6) { $n << :six }')
    type('stop :a, at: bar(3); outro fade: 0, at: bar(3, beat: 2)')
    run(1.25)
    type('cancel; cancel queued: :a; cancel queued: :all')
    run(2.5)
    expect { type('undo') }.to output(/undo: outro: its time has passed, so it stays canceled/).to_stderr
    expect { type('undo') }.to output(/undo: stop :a: its time has passed/).to_stderr
    expect { type('undo') }.to output(/undo: at_bar 3: its time has passed, so it stays canceled/).to_stderr
    n = $n.length
    run(3)
    expect($n.drop(n)).to eq([5, 6, :six, 7, 8])
    expect(s.players.keys).to eq([:a])
  end

  it 'counts a repeating block from now after a rewind' do
    type('$n = []; every(1) { $n << 1 }')
    run(10.2)
    type('cancel; rewind')
    run(1.2)
    type('undo')
    expect(waits).to eq(['every 1 runs next 3:1'])
    n = $n.length
    run(3)
    expect($n.length - n).to be_between(3, 4)
  end

  it 'is no step in a scheduled block, whose cancel nobody typed' do
    type('$c = 0; $h = every(1) { $c += 1; $h.cancel if $c == 3 }; at_bar(9) { nil }')
    type('mute :a, on: :now')
    type('undo on: :now')
    type('after(1) { cancel queued: :c }; bg :c, 0.1.constant, at: bar(9); bg :b, 0.25.constant, fade: 0, at: bar(2)')
    steps = s.undo_steps.map(&:label)
    run(5)
    expect($c).to eq(3)
    expect(s.undo_steps.map(&:label)).to eq(steps)
    type('undo on: :now')
    run(1)
    expect([s.players.keys, waits]).to eq([[:a], ['at_bar 9 runs 9:1']])
  end

  it 'keeps the newest step, however many parts an outro canceled' do
    (1..10).each { |i| type("bg :p#{i}, 0.01.constant, fade: 0, at: bar(5)") }
    type('at_bar(4) { nil }')
    type('outro fade: 0')
    run(0.5)
    expect(s.undo_steps.map(&:label)).to end_with('stop :all')
    type('undo on: :now')
    expect(s.queued.length).to eq(10)
    expect(s.scheduled.length).to eq(1)
    type('redo! on: :now')
    expect(waits).to eq([])
  end

  it 'says what works for a name' do
    expect { type('cancel :kick') }.to raise_error(ArgumentError, /not :kick; cancel queued: :kick takes back what waits for it/)
  end

  # A block builds up to half a bar early, on the scheduler's thread.
  describe 'a block that is building, live' do
    let(:live) {
      MB::Sound::Session.new(
        master_gain: 1, output: MB::Sound::NullOutput.new(channels: 1, sleep: true), channels: 1, buffer_size: 800, realtime: true, raise_errors: true,
        transport: MB::Sound::Sequence::Transport.new(bpm: 240)
      )
    }

    after { live.close }

    def wait_for(what)
      ends = MB::U.clock_now + 20
      sleep 0.002 until yield || MB::U.clock_now > ends
      expect(yield).to be_truthy, what
    end

    # Cancels a block with +lines+ while it builds; [how often it ran, whether
    # :b came in].
    def canceled(lines)
      $building, $go, $ran = Queue.new, Queue.new, 0
      type('bg :a, 0.1.constant, fade: 0; at_bar(2) { $ran += 1; $building << 1; $go.pop(timeout: 20) if $ran == 1; bg :b, 0.2.constant, fade: 0 }', live)
      expect($building.pop(timeout: 20)).to eq(1)
      lines.each { |l| type(l, live) }
      $go << 1
      wait_for('bar 3') { live.transport.position > 1.3 || live.idle? }
      [$ran, live.players.key?(:b), live.undo_steps.map(&:label).count('bar 2')]
    end

    it 'comes in no more after cancel' do
      expect(canceled(['cancel'])).to eq([1, false, 0])
    end

    it 'comes in no more after an outro' do
      expect { expect(canceled(['outro fade: 0'])).to eq([1, false, 0]) }.to output(/canceled 1 waiting line or block/).to_stdout
    end

    it 'comes in once where undo comes right after' do
      expect(canceled(%w[cancel undo])).to eq([1, true, 1])
    end

    it 'comes in once where the undo comes before it is canceled again and put back' do
      expect(canceled(%w[cancel undo redo! undo])).to eq([1, true, 1])
    end
  end

  it 'leaves a block that cancels itself its commands, and runs it once' do
    type('at_bar(2) { cancel; bg :b, 0.25.constant, fade: 0 }')
    run(0.75)
    type('undo; redo!')
    run(2)
    expect([s.players.keys, s.undo_steps.map(&:label).count('bar 2')]).to eq([%i[a b], 1])
  end

  it 'was no step in a take from before' do
    s.old_points = true
    type('at_bar(3) { }; mute :a, on: :now; cancel')
    expect(s.undo_steps.last.label).to eq('mute :a')
  end

  describe 'an outro typed at the console' do
    let(:waiting) {
      'at_bar(3) { bg :b, 0.25.constant, fade: 0 }; every(1) { bg :e, 0.0625.constant, fade: 0 }; at_marker(:drop) { bg :m, 0.1.constant }; ' \
        'resume :a, fade: 0, at: bar(4); bg :c, 0.125.constant, fade: 0, at: bar(4)'
    }

    it 'cancels all that waits, and says how many' do
      type(waiting)
      run(0.25)
      expect { type('outro fade: 0') }.to output(/outro: canceled 5 waiting lines or blocks/).to_stdout
      expect(waits).to eq([])
      expect(run(5).to_a.drop(300).uniq).to eq([0])
    end

    it 'does so where it lands, with at: or on:, so what comes before still happens' do
      ['at: bar(3, beat: 3)', 'on: 4'].each_with_index do |point, i|
        ses = i == 0 ? s : new_session.tap { |x| type('bg :a, 0.5.constant, fade: 0', x) }
        type('at_bar(2) { bg :b, 0.25.constant, fade: 0 }; at_bar(6) { bg :c, 0.125.constant, fade: 0 }; resume :a, fade: 0, at: bar(7)', ses)
        run(0.1, ses)
        type("outro fade: 0, #{point}", ses)
        expect { expect(levels(run(8, ses))).to eq([[0.5, 0.875], [0.75, i == 0 ? 1.5 : 3], [0, i == 0 ? 5.625 : 4.125]]) }.to output(/canceled 2 waiting lines/).to_stdout
        expect(waits(ses)).to eq([])
      ensure
        ses&.close
      end
    end

    it 'is one group: undo brings back the sound and all that is still to come, redo! ends it again' do
      type(waiting)
      was = waits
      type('outro fade: 0')
      run(0.5)
      type('undo on: :now')
      expect(waits).to match_array(was)
      type('redo! on: :now')
      expect(waits).to eq([])
      expect(run(1)[-1]).to eq(0)
    end

    it 'cancels nothing from a song file, a song called from the console, or a block' do
      song = tmp_path('waiting_song.rb')
      File.write(song, "module WaitingSong\n  def self.play\n    MB::Sound.outro fade: 0, at: MB::Sound.bar(3)\n    MB::Sound.outro fade: 0\n  end\nend\n")
      load(song)
      ['WaitingSong.play', 'at_bar(1) { outro fade: 0 }'].each do |line|
        ses = new_session
        type('bg :a, 0.5.constant, fade: 0; at_bar(6) { nil }; every(2) { nil }', ses)
        type(line, ses)
        expect { run(4, ses) }.not_to output(/canceled/).to_stdout
        expect(ses.scheduled.length).to eq(2), line
      ensure
        ses&.close
      end

      # (a file of its own, on nobody's console)
      File.write(song, "MB::Sound.at_bar(6) { nil }\nMB::Sound.bg :a, 0.5.constant, fade: 0\nMB::Sound.outro fade: 0\n")
      ses = new_session
      MB::Sound::Session.with_context(session: ses) { load(song) }
      expect(ses.scheduled.length).to eq(1)
    ensure
      ses&.close
      Object.send(:remove_const, :WaitingSong) if defined?(WaitingSong)
    end
  end
end
