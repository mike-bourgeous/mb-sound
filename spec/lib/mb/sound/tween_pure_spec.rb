# "Tweens should be pure functions of their clock, with the default clock being
# the session" (the maintainer, 2026-12-26; tween-clock-2).  The clock answers
# where it is at any frame (Sequence::Bends, Transport#position, Clock#position);
# a tween keeps only where it began.
RSpec.describe 'A tween is a pure function of its clock' do
  after do
    @sessions&.each(&:close)
    $pure = nil
  end

  def session(size = 800)
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 1, sleep: false), transport: MB::Sound::Sequence::Transport.new(bpm: 120), channels: 1,
                               realtime: false, buffer_size: size, raise_errors: true, master_gain: 1)
    (@sessions ||= []) << s
    s
  end

  def run(s, code) = MB::Sound::Session.with_context(session: s) { MB::Sound.module_eval(code, __FILE__, __LINE__) }

  # Lines on random frames: tempos, ramps, a tempo that follows a knob, pauses,
  # seeks both ways, meters, and lines that wait for their bar.
  def history(r, frames, seeks: true)
    at = 0
    out = Array.new(3) { [0, "at_bar(#{r.rand(1.1..12.0).round(2)}) { #{["tempo #{r.rand(60..200)}", "accel #{r.rand(180..240)}, over: 2"].sample(random: r)} }"] }
    while (at += r.rand(3000..24_000)) < frames
      out << [at, [
        -> { "tempo #{r.rand(60..200)}" }, -> { "accel #{r.rand(180..240)}, over: #{r.rand(1..3)}" }, -> { "rit #{r.rand(40..70)}, over: #{r.rand(1..3)}" },
        -> { 'pause' }, -> { 'unpause' }, -> { seeks ? "seek #{r.rand(1.0..12.0).round(2)}" : 'unpause' }, -> { seeks ? "seek #{r.rand(1.0..4.0).round(2)}" : "tempo #{r.rand(60..200)}" },
        -> { "meter #{r.rand(3..7)}, #{[4, 8].sample(random: r)}" }, -> { "turn :pace, #{r.rand(70..190)}; tempo :pace" }, -> { "turn :flow, #{r.rand(0.0..4.0).round(2)}" },
      ].sample(random: r).call]
    end
    out
  end

  # What session +s+ plays over +frames+ with +lines+ typed on their frames, in
  # buffers of +size+ (cut at the lines); yields before each buffer.
  def play(s, lines, frames, size)
    lines = lines.dup
    out = []
    while (f = s.frame) < frames
      run(s, lines.shift[1]) while lines[0] && lines[0][0] <= f
      yield f if block_given?
      out << s.process_buffer([size, frames - f, *(lines[0] && lines[0][0] - f)].min)[0].dup
    end
    SpecBuffers.join(out)
  end

  KNOBS = 'bg :song, 0.constant, on: :now, fade: 0; knob :pace, 120, range: 60..200, smooth: 0.2; knob :flow, 1.0, range: 0..4, smooth: 0.1; clock :tide, 3.seconds, speed: :flow; '.freeze
  FRAMES = 200_000
  SEEDS = ENV['SLOW'] ? 1..40 : 1..3

  describe 'the clock' do
    # (measured before: the session knew only where it was, and its bars run
    # for 4 s of a ramp back)
    SEEDS.each do |seed|
      it "says where it was at any frame, in any order, at any buffer size, as it said then (seed #{seed})" do
        r = Random.new(seed)
        lines = history(r, FRAMES)
        typed = lines.to_h
        said = {}
        s = session
        run(s, KNOBS)
        play(s, lines, FRAMES, 211) { |f| said[f] = [s.transport.position, s.clock_named(:tide).position, s.odometer] }
        others = [800, 128].map { |size| session(size).tap { |o| run(o, KNOBS) and play(o, lines, FRAMES, size) } }
        said.keys.shuffle(random: r).each do |f|
          next if typed.key?(f) # (before or after its line)
          expect(s.transport.position(f)).to eq(said[f][0]), "seed #{seed}, frame #{f}"
          expect(s.clock_named(:tide).position(f)).to eq(said[f][1]), "seed #{seed}, frame #{f}, clock"
          others.each { |o| expect(o.transport.position(f)).to eq(said[f][0]), "seed #{seed}, frame #{f}, #{o.buffer_size}" }
        end
      end
    end

    it 'foretells what comes from its map, through ramps, if nothing is typed' do
      s = session
      run(s, "#{KNOBS}at_bar(1.3) { accel 200, over: 2 }; at_bar(4) { rit 60, over: 1 }")
      play(s, [], 40_000, 800)
      told = (s.frame..190_000).step(997).to_h { |f| [f, s.transport.position(f)] }
      in_bars = s.transport.pieces(s.frame...190_000, unit: :bars)
      play(s, [], 190_800, 367)
      told.each { |f, pos| expect(s.transport.position(f)).to eq(pos), f.to_s }
      expect(in_bars.map { |a, _, pos, _| pos }).to eq(in_bars.map { |a, *| s.transport.position(a, unit: :bars) })
    end

    it 'has bars through the meter map' do
      s = session
      run(s, "#{KNOBS}at_bar(2) { meter 3, 4 }; at_bar(2) { tempo 60 }")
      play(s, [], 250_000, 800)
      expect(s.transport.position(96_000, unit: :bars)).to eq(2)
      expect(s.transport.position(96_000 + 144_000, unit: :bars)).to eq(3)
      expect(s.transport.pieces(90_000...240_100, unit: :bars).map(&:first)).to eq([90_000, 96_000])
      expect { s.transport.pieces(0...10, unit: :beats) }.to raise_error(ArgumentError, /whole_notes, bars, run/)
    end

    it 'refuses a frame from before what it remembers, and live says so once' do
      stub_const('MB::Sound::Sequence::Bends::LIMIT', 8)
      s = session
      run(s, "#{KNOBS}accel 200, over: 8")
      play(s, [], 40_000, 800)
      expect(s.transport.bends.rows.length).to eq(8)
      expect(s.transport.position(39_000)).to be > 0
      expect { s.transport.position(1000) }.to raise_error(ArgumentError, /last 8 tempo changes, pauses, and seeks: from frame \d+ .*frame 1000/)
      allow(MB::Sound).to receive(:live?).and_return(true)
      first = s.transport.bends.rows[0].pos
      expect { expect(s.transport.position(1000)).to be < first }.to output(/can't say where it was at frame 1000/).to_stderr
      expect { s.transport.position(900) }.not_to output.to_stderr
    end
  end

  # A line that a seek jumps over counts from its own bar (the maintainer's to
  # confirm; Transport#tempo_from): the song's tempo at each bar is the one a
  # song played through has.  It counted from where the seek landed.
  describe 'a tempo line that a seek jumps over' do
    lines = 'at_bar(3) { tempo 60 }; at_bar(5) { tempo 90 }'

    it 'counts from its own bar, also after a seek back, on the frame of the seek' do
      through = session
      run(through, KNOBS + lines)
      play(through, [], 600_000, 800)
      bpm = ->(s) { (s.transport.pieces((s.frame - 1)...s.frame)[0][3] * 48_000 * 240).to_i }
      [800, 367].each do |size|
        s = session(size)
        run(s, KNOBS + lines)
        play(s, [[8000, 'seek 9']], 40_000, size)
        expect(s.transport.position(8000)).to eq(8)
        expect(s.transport.position(8001) - 8).to eq(90 / 240r / 48_000)
        expect(s.transport.tempo_map).to eq(through.transport.tempo_map)
        run(s, 'seek 4')
        s.process_buffer
        expect(bpm.(s)).to eq(60)
        run(s, 'seek 2')
        s.process_buffer
        expect(bpm.(s)).to eq(120)
      end
    end
  end

  # Each place a tween can play in, by what it is written into, and which of its
  # samples the mix has as they are.
  points = '[0.1, 0.8, 0.2, 0.6], 0.75.bars'
  {
    'in a planned graph' => ['bg :x, 1.constant * $pure, on: :now, fade: 0', points],
    'that starts inside a block' => ['at_bar(1.137) { bg :x, $pure * 1, on: :now, fade: 0 }', points],
    'that loops' => ['bg :x, $pure * 1, on: :now, fade: 0', "#{points}, loop: 3.bars"],
    'that loops from its launch' => ['at_bar(1.6) { bg :x, $pure * 1, on: :now, fade: 0 }', "#{points}, loop: 3.bars, align: :launch"],
    'that loops with a jump in the middle' => ['bg :x, $pure * 1, on: :now, fade: 0', '0 => 0.1, 0.75.bars.before => 0.8, 0.75.bars => [0.3, :fast], 1.5.bars => [0.6, :hold], loop: 2.bars'],
    'that starts over at its last value' => ['bg :x, $pure * 1, on: :now, fade: 0', "#{points}, loop: true"],
    'between bar numbers' => ['bg :x, $pure * 1, on: :now, fade: 0', 'bar(1) => 0.1, bar(2, beat: 3) => 0.8, bar(4) => 0.3'],
    'in seconds' => ['bg :x, $pure * 1, on: :now, fade: 0', '[0.1, 0.8, 0.2], 1.5.seconds'],
    'read from a drawn curve' => ['bg :x, $pure * 1, on: :now, fade: 0', 'Curve[0 => 0.1, 1 => 0.7, 2.5 => 0.3, curve: :elastic]'],
    'on a clock whose speed is a knob' => ['bg :x, $pure * 1, on: :now, fade: 0', "#{points}, loop: 3.bars).clocked(:tide"],
    'on a ratio of the tempo' => ['bg :x, $pure * 1, on: :now, fade: 0', "#{points}).clocked(3/2r"],
    'in a bus' => ['bus(:fx) { |b| b * 0 + $pure }; bg :x, 0.001.constant, on: :now, fade: 0, to: :fx', points],
    'that a knob follows' => ['knob :k, 0.0, range: 0.0..1.0, smooth: 0; turn :k, $pure; bg :x, knob(:k) * 1 + tween([0.0], 1.bar), on: :now, fade: 0', points],
    'in a synth voice' => ['bg :x, seq(60).n1.loop.synth(voices: 1) { |v| v.gate * 0 + $pure }, on: :now, fade: 0', points],
  }.each do |place, (code, form)|
    SEEDS.each do |seed|
      it "#{place}: a frame has its value in any order, twice, after any history, at any buffer size (seed #{seed})" do
        r = Random.new(seed)
        lines = history(r, FRAMES)
        outs = [800, 367].map { |size|
          s = session(size)
          run(s, "#{KNOBS}$pure = tween(#{form}); #{code}")
          out = play(s, lines, FRAMES, size)
          # (silence is where nothing plays: before a start, in a pause, an idle voice)
          asked = Array.new(400) { r.rand(FRAMES) }.select { |f| out[f] != 0 }
          expect(asked).not_to be_empty
          first = asked.to_h { |f| [f, $pure.value_at(frame: f)] }
          asked.shuffle(random: r).each { |f| expect($pure.value_at(frame: f)).to eq(first[f]) }
          off = asked.reject { |f| (first[f] - out[f]).abs <= 1e-7 }
          expect(off).to be_empty, "seed #{seed} at #{size}: frames #{off.first(3)}: #{off.first(3).map { |f| [first[f], out[f]] }}; #{lines.map { |t, c| "#{t} #{c}" }.join('; ')}"
          out
        }
        # (a player that starts in a pause sounds for a buffer, whatever it plays)
        both = (outs[0].ne(0) & outs[1].ne(0)).where
        expect((outs[1][both] - outs[0][both]).abs.max).to be <= (form.include?(":tide") ? 1.2e-7 : 0), "seed #{seed}" # (a knob read inside its block is a float32)
      end
    end
  end

  # (a joint under straight jumps at the end of its stretch: Curve.join)
  it 'reads every joint of a drawn curve as the curve has it, in any order, at any buffer size, through a ramp and a seek' do
    [0.2, 0.45, 0.8].each do |j|
      [false, true].each do |round|
        curve = MB::Sound::Curve[0.5 => 0.1, 1 => 1.0, 1.5 => 0.3, 2 => 0.8, curve: MB::Sound::Curve.join(j)]
        lines = [[0, 'bpm 200'], [20_000, 'accel 240, over: 1'], [90_001, 'seek 2.3'], [110_000, 'pause'], [115_000, 'unpause']]
        heard = [800, 211].map { |size|
          s = session(size)
          run(s, "$pure = tween(#{curve.to_ruby}, loop: #{round}); bg :a, $pure, on: :now, fade: 0")
          [play(s, lines, 150_000, size), s]
        }
        expect(heard[0][0]).to eq(heard[1][0]), "joint #{j}, loop #{round}"
        frames = (0...150_000).step(1009).to_a.shuffle(random: Random.new(1))
        MB::Sound::Session.with_context(session: heard[1][1]) do
          frames.each { |f| expect($pure.value_at(frame: f)).to be_within(1e-6).of(heard[0][0][f]), "joint #{j}, loop #{round}, frame #{f}" }
        end
        # (the curve itself, where the song stood still)
        at = heard[1][1].transport.position(112_000) # whole notes; a bar is one
        expect(heard[0][0][112_000]).to be_within(1e-5).of(curve.at(at.to_f, round: round))
      end
    end
  end

  # (its points aren't knobs yet: Curve::Handles)
  it 'plays the curve as typed while the points of the same curve turn in a wave beside it' do
    code = 'wob = Curve[0 => 0.1, 0.25 => 0.9, 0.5 => -0.6, 1 => 0.1, curve: Curve.join(0.7)]; '
    plain = session
    run(plain, "#{code}bg :a, tween(wob.fit, over: 1.bar, loop: true), on: :now, fade: 0")
    s = session
    MB::Sound.live = true
    run(s, "#{code}bg :a, tween(wob.fit, over: 1.bar, loop: true), on: :now, fade: 0; bg :w, 110.hz.wavetable(wob).at(0.0), on: :now, fade: 0")
    knobs = s.knobs.keys.map(&:to_s)
    expect(knobs.grep(%r{\Aw/.*wave/2\z})).not_to be_empty
    expect(knobs.grep(%r{\Aa/.*curve/})).to be_empty
    name = knobs.grep(%r{\Aw/.*wave/2\z})[0]
    expect(play(s, [[20_000, "turn :\"#{name}\", -0.8"], [40_000, "turn :\"#{name}/joint\", 0.1"]], 96_000, 800)).to eq(play(plain, [], 96_000, 800))
  ensure
    MB::Sound.live = false
  end

  it 'has the same samples in and out of a plan, in a take, and in a render' do
    code = "#{KNOBS}$pure = tween([200.hz, 4000.hz, 300.hz], 0.75.bars, loop: 2.25.bars); bg :x, 55.hz.saw.lp4($pure, resonance: 0.4) * tween([0.1, 0.5], 2.bars), on: :now, fade: 0"
    old = MB::Sound::Plan.enabled
    lines = history(Random.new(3), FRAMES)
    fused, plain = [true, false].map { |plans|
      MB::Sound::Plan.enabled = plans
      s = session
      run(s, code)
      play(s, lines, FRAMES, 800)
    }
    expect((fused - plain).abs.max).to be < 1e-6
    MB::Sound::Plan.enabled = old

    s = session
    b = MB::Sound::Take.console_binding
    take = MB::Sound::Take.new(session: s)
    typed = lines.map { |f, c| [f / 800, c] }
    out = []
    MB::Sound::Session.with_context(session: s) { take.line(code, b) }
    250.times do |i|
      MB::Sound::Session.with_context(session: s) { take.line(typed.shift[1], b) } while typed[0] && typed[0][0] <= i
      out << s.process_buffer[0].dup
    end
    live = SpecBuffers.join(out)
    path = tmp_path('pure.rb')
    expect { take.save(path) }.to output(/Saved the take/).to_stdout
    load path
    again = []
    MB::Sound::Take::Replay.last.render(MB::Sound::NullOutput.new(channels: 1, sleep: false), buffer_sizes: [367, 368], tail: 0, max_seconds: 5) { |mix| again << mix[0].dup }
    again = SpecBuffers.join(again)
    n = [again.length, live.length].min
    expect(n).to be > 150_000
    expect((again[0...n] - live[0...n]).abs.max).to be < 1e-6

    waits = 'at_bar(1.4) { tempo 70 }; at_bar(2) { accel 180, over: 1 }'
    s = session
    run(s, "#{waits}; #{code}")
    live = play(s, [], 150_000, 800)
    file = tmp_path('pure.flac')
    MB::Sound.render(file, seconds: 3, gain: 1, overwrite: true) { MB::Sound.module_eval("#{waits}; #{code}", __FILE__, __LINE__) }
    expect((MB::Sound.read(file)[0][0...140_000] - live[0...140_000]).abs.max).to be < 1e-3 # (a 16-bit file)
  ensure
    MB::Sound::Plan.enabled = old
  end

  # (a log of 4 s in place of 68: a line typed again after its clock forgot)
  it 'is the same live, in a take, and in a render, in seconds and where it begins again' do
    stub_const('MB::Sound::Sequence::Bends::LIMIT', 240)
    stub_const('MB::Sound::Clock::MAX_CELLS', 240)
    form = ->(by, ratio = '5/4r') { "track(:x, seq(60).n1.loop) { |c| c.trigger * 0 + #{by} * tween([0.1, 0.5], 12.seconds) + #{by} * tween([0.1, 0.4], 40.bars).clocked(#{ratio}) + #{by} * tween([0.1, 0.3], 8.bars).clocked(:tide) }" }
    lines = [
      [0, "#{KNOBS}#{form.(1.0)}; bg :x, on: :now, fade: 0; tempo :pace; turn :pace, 1.bar.lfo.at(110..180); turn :flow, 0.5"],
      [60, 'seek 5'], [100, 'pause'], [130, 'unpause'], [150, 'seek 2.5'], [420, form.(0.9, '4/3r')],
    ]
    s = session
    take = MB::Sound::Take.new(session: s)
    live = nil
    expect {
      live = SpecBuffers.join(Array.new(560) { |i|
        lines.each { |at, code| MB::Sound::Session.with_context(session: s) { take.line(code, MB::Sound::Take.console_binding) } if at == i }
        s.process_buffer[0].dup
      })
    }.to output(/\AA tween on 4\/3r begins again: [^\n]*\n\z/).to_stderr
    path = tmp_path('seconds.rb')
    expect { take.save(path) }.to output(/Saved the take/).to_stdout
    load path
    again = []
    expect {
      MB::Sound::Take::Replay.last.render(MB::Sound::NullOutput.new(channels: 1, sleep: false), buffer_sizes: [367, 368], tail: 0, max_seconds: 10) { |mix| again << mix[0].dup }
    }.to output(/4\/3r begins again/).to_stderr
    again = SpecBuffers.join(again)
    n = [again.length, live.length].min
    expect(n).to be > 400_000
    expect((again[0...n] - live[0...n]).abs.max).to be < 1e-6

    code = "#{KNOBS}bg :x, tween([0.1, 0.5], 5.seconds) * 1, on: :now, fade: 0; at_bar(1.5) { tempo 70 }; at_bar(2) { seek 6 }; at_bar(6.5) { accel 170, over: 1 }; at_bar(7.2) { seek 3 }"
    s = session
    run(s, code)
    live = play(s, [], 250_000, 800)
    file = tmp_path('seconds.flac')
    MB::Sound.render(file, seconds: 5, gain: 1, overwrite: true) { MB::Sound.module_eval(code, __FILE__, __LINE__) }
    expect((MB::Sound.read(file)[0][0...240_000] - live[0...240_000]).abs.max).to be < 1e-3 # (a 16-bit file)
    x = (Numo::DFloat.new(240_000).seq + 1) / 240_000
    expect((live[0...240_000] - (0.1 + 0.4 * (x * x * (3 - 2 * x)))).abs.max).to be < 1e-6
  end

  # What reads ahead plays the song as it was foretold: `.with_buffer(n)` up to
  # n frames before, `.oversample` some 3 ms.  A line typed then is heard that
  # much later, and every other frame is the same.
  { '.with_buffer(1024)' => 1024, '.oversample(4)' => 200 }.each do |read, late|
    SEEDS.each do |seed|
      it "is up to #{late} frames late with a surprise inside #{read}, and exact elsewhere (seed #{seed})" do
        r = Random.new(seed)
        lines = history(r, FRAMES)
        s = session
        run(s, "#{KNOBS}$pure = tween(#{points}, loop: 3.bars); bg :x, ($pure * 1)#{read}, on: :now, fade: 0")
        reads = []
        $pure.define_singleton_method(:values) { |from, count| super(from, count).tap { |v| reads << [from, count, v.is_a?(Numeric) ? v : v.dup, sample_rate] } }
        play(s, lines, FRAMES, 800)
        gone = s.transport.bends.rows.map(&:frame)
        $pure.singleton_class.remove_method(:values)
        checked = 0
        reads.each do |from, count, v, rate|
          per = 48_000r / rate.to_r
          4.times do
            i = r.rand(count)
            f = from + i * per
            next if f >= FRAMES
            # (frames that a bend changed after they were read)
            next if gone.any? { |g| f >= g && f < g + late }
            checked += 1
            expect($pure.value_at(frame: f)).to be_within(1e-6).of(v.is_a?(Numeric) ? v : v[i]), "seed #{seed}, frame #{f.to_f}"
          end
        end
        expect(checked).to be > 100
      end
    end
  end
end
