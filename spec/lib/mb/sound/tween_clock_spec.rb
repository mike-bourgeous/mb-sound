# A tween keeps time with the song, or with any clock (tween-clock-1; the
# maintainer, 2026-12-26: "Can tween get a clock to allow it to follow tempo
# changes?").  Its value is a function of where its clock is (Sequence::Tween,
# tween_pure_spec.rb); a step used to keep the seconds it began with.
RSpec.describe 'Tweens that keep time' do
  let(:io) { MB::Sound::GraphIO }

  after { @sessions&.each(&:close) }

  def session(size = 800)
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 1, sleep: false), transport: MB::Sound::Sequence::Transport.new(bpm: 120), channels: 1,
                               realtime: false, buffer_size: size, raise_errors: true, master_gain: 1)
    (@sessions ||= []) << s
    s
  end

  def run(s, code) = MB::Sound::Session.with_context(session: s) { MB::Sound.module_eval(code, __FILE__, __LINE__) }

  # Runs +script+ ([frames, code]) on a session of buffer size +size+: its
  # samples, and the largest distance of a buffer's first sample from line
  # +points+ at where the song is (+place+).  A code of nil goes on; the first
  # buffer after a line isn't compared (a seek lands in it).
  def follow(size, script, points, place)
    s = session(size)
    run(s, 'bg :song, 0.constant, on: :now, fade: 0')
    out = []
    worst = 0
    script.each do |frames, code|
      run(s, code) if code
      n = 0
      while n < frames
        at = place.(s.transport, s)
        out << (b = s.process_buffer[0].dup)
        worst = [worst, (b[0] - line(points, at)).abs].max if n > 0
        n += b.length
      end
    end
    [SpecBuffers.join(out), worst]
  end

  def line(points, x)
    i = points.index { |at, _| at > x } or return points.last[1]
    return points[0][1] if i == 0
    (a, v), (b, w) = points[i - 1], points[i]
    v + (w - v) * (x - a) / (b - a)
  end

  BARS = ->(t, _s) { t.position.to_f }
  SONG_BARS = ->(t, _s) { t.bar_at(t.position).to_f }
  SECONDS = ->(_t, s) { s.run_frame / 48000.0 }
  # Four buffer sizes, 127 and 1023 landing where no cell of a ramp does.
  TWEEN_CLOCK_SIZES = [800, 256, 128, 1023].freeze


  describe 'on the song' do
    # (measured before: bar 4.5 at 0.6 for 0.35 with a tempo typed at bar 2, and
    # bar 7 at 0.303 for 0.6 in an accel)
    rise = 'tween([0.0, 0.8], 8.bars, curve: :linear)'
    up = [[0, 0.0], [8, 0.8]]

    {
      'a tempo typed in the middle' => 'at_bar(1.7) { tempo 60 }',
      'an accel' => 'at_bar(1.7) { accel 190, over: 2 }',
      'a rit, and a tempo after it' => 'at_bar(1.5) { rit 70, over: 1 }; at_bar(3) { tempo 170 }',
      'a tempo that follows a knob that an LFO turns' => 'knob :pace, 90, range: 60..200; tempo :pace; turn :pace, 1.bar.lfo.at(70..190)',
    }.each do |name, code|
      it "is where the song is through #{name}, the same at any buffer size" do
        outs = TWEEN_CLOCK_SIZES.map { |size|
          out, worst = follow(size, [[260_000, "#{code}; bg :x, #{rise}, on: :now, fade: 0"]], up, BARS)
          expect(worst).to be < 1e-5
          out[0...260_000]
        }
        outs.drop(1).each { |o| expect(o).to eq(outs[0]) }
      end
    end

    {
      'tween([0.0, 0.8, 0.2, 0.5], [1.bar, 3.beats, 2.bars], curve: :linear)' => [[0, 0.0], [1, 0.8], [1.75, 0.2], [3.75, 0.5]],
      'tween([0.0, 0.8], 1.5.bars, curve: [:linear], loop: 3.bars)' => (0..8).map { |i| [i * 1.5, i.even? ? 0.0 : 0.8] },
      'seq(0.0, 0.8, 0.2, 0.6).n2.loop.tween(curve: :linear)' => (0..24).map { |i| [i * 0.5, [0.0, 0.8, 0.2, 0.6][i % 4]] },
      'tween([0.0, 0.8, 0.2], 2.bars, time: 1.bar, curve: :linear)' => [[0, 0.0], [1, 0.8], [2, 0.8], [3, 0.2]],
      'tween(0 => 0.1, 1 => 0.7, 14.beats => 0.3, curve: :linear)' => [[0, 0.1], [1, 0.7], [3.5, 0.3]],
      'tween(1 => 0.1, 2.bars => 0.7, 4 => 0.3, curve: :linear)' => [[1, 0.1], [2, 0.7], [4, 0.3]],
    }.each do |form, points|
      it "does so in #{form}" do
        accel = 'at_bar(1.3) { accel 200, over: 3 }; '
        outs = [800, 367].map { |size|
          out, worst = follow(size, [[260_000, "#{accel}bg :x, #{form}, on: :now, fade: 0"]], points, BARS)
          expect(worst).to be < 1e-4, "#{form}: #{worst}"
          out[0...260_000]
        }
        expect(outs[1]).to eq(outs[0])
      end
    end

    it 'does so in octaves' do
      out, = follow(800, [[96_000 * 2, "at_bar(1.5) { tempo 60 }; bg :x, tween([200.hz, 3200.hz], 2.bars, curve: :linear), on: :now, fade: 0"]], [[0, 0]], BARS)
      expect(out[48_000 + 96_000]).to be_within(0.1).of(800) # (bar 2)
    end

    it 'stands with a pause, and lands with a seek, a ramp under way or not' do
      script = [[60_000, "bg :x, #{rise}, on: :now, fade: 0"], [40_000, 'accel 200, over: 3'], [20_000, 'pause'], [40_000, 'unpause'], [20_000, 'pause; tempo 77'], [20_000, 'unpause'],
                [30_000, 'seek 5'], [30_000, 'seek 2.1'], [10_000, 'pause; seek 7'], [20_000, 'unpause'], [20_000, 'seek 11']]
      TWEEN_CLOCK_SIZES.each { |size| expect(follow(size, script, up, BARS)[1]).to be < 1e-5, size.to_s }
      # (from before its start it has its first value: it was launched at bar 2)
      s = session
      run(s, 'bg :song, 0.constant, on: :now')
      120.times { s.process_buffer }
      run(s, "bg :x, #{rise}, on: :now, fade: 0")
      60.times { s.process_buffer }
      run(s, 'seek 1')
      s.process_buffer
      expect(s.process_buffer[0].to_a.uniq).to eq([0.0])
    end

    # (a player is silent before its launch, so only a chain shows it)
    it 'has its first value where a seek lands before its start' do
      s = session
      run(s, 'bg :song, 0.constant, on: :now')
      120.times { s.process_buffer }
      run(s, 'master(on: :now, fade: 0) { |m| m * 0 + tween([0.3, 0.8], 1.bar, curve: :linear) }')
      60.times { s.process_buffer }
      expect(s.process_buffer[0][0]).to be_within(0.05).of(0.55)
      run(s, 'seek 1')
      s.process_buffer
      expect(s.process_buffer[0].to_a.uniq).to match([a_value_within(1e-6).of(0.3)])
    end

    # (the review: an awake bus doesn't start its chain again on a seek, and a
    # knob's follow isn't told)
    it "lands with a seek in an awake bus's chain, and where a knob follows it" do
      check = lambda { |s, from = 0.0, scale = 0.1|
        4.times { s.process_buffer }
        at = s.transport.position.to_f
        expect(s.process_buffer[0][0]).to be_within(2e-4).of(MB::M.clamp((at - from) * scale, 0, 0.8))
      }
      [rise, 'tween([0.0, 0.8], 8.bars, curve: :linear, loop: 16.bars)'].each do |form|
        s = session
        run(s, "bg :song, 0.constant, on: :now; bus(:fx) { |b| b * 0 + #{form} }; bg :x, 0.001.constant, on: :now, fade: 0, to: :fx")
        60.times { s.process_buffer }
        check.(s)
        ['seek 6', 'seek 2.5', 'seek 7.5'].each { |line| run(s, line) and check.(s) }

        s = session
        run(s, 'bg :song, 0.constant, on: :now; knob :k, 0.0, range: 0..1, smooth: 0; bg :x, knob(:k) * 1, on: :now, fade: 0')
        60.times { s.process_buffer } # (half a bar)
        run(s, "turn :k, #{form}")
        check.(s, 0.5)
        ['seek 6', 'seek 2.5', *('seek 1.2' unless form.include?('loop'))].each { |line| run(s, line) and check.(s, 0.5) }
      end
    end

    # (it stayed at 0.20 where 0.40 belongs: the seconds since the step began were
    # counted at one tempo and read at the other)
    it 'lands with a seek past a tempo that was scheduled on the way' do
      TWEEN_CLOCK_SIZES.each do |size|
        script = [[2400, "at_bar(1.7) { tempo 60 }; bg :x, #{rise}, on: :now, fade: 0"], [20_000, 'seek 5'], [20_000, 'seek 2'], [20_000, 'seek 7.3']]
        expect(follow(size, script, up, BARS)[1]).to be < 1e-5, size.to_s
      end
    end

    # (it read from the buffer's start: 229 frames early; session fuzz 991055)
    woken = ->(form) { "bus(:fx) { |b| b * (#{form}) }; [[2.1025, 2.3], [4.5525, 5.2]].each { |a, b| at_bar(a) { bg :x, 1.constant, on: :now, fade: 0, to: :fx }; at_bar(b) { stop :x, on: :now, fade: 0 } }" }
    looping = 'tween([0.0, 0.8], 8.bars, curve: :linear, loop: 16.bars)'
    {
      'a bus chain that wakes' => woken.(rise),
      'a bus chain that wakes, looping' => woken.(looping),
      'a bus chain that wakes, in seconds' => woken.('tween([0.0, 0.8], 16.seconds, curve: :linear)'),
      'a bus chain that wakes, on a clock' => woken.("#{rise}.clocked(120.bpm)"),
      'a master that begins' => "at_bar(2.05) { master(fade: 0) { |m| m * 0 + #{looping} } }",
    }.each do |name, code|
      it "is where the song is in #{name} inside a buffer" do
        [800, 1023].each do |size|
          s = session(size)
          run(s, "bg :song, 0.constant, on: :now, fade: 0; #{code}")
          out = SpecBuffers.join(Array.new(345_000 / size) { s.process_buffer[0].dup })
          at = [106_000, 120_000, 342_000, 343_500].select { |i| out[i] != 0 }
          expect(at.length).to eq(4)
          at.each { |i| expect(out[i]).to be_within(2e-6).of(0.8 * (i + 1) / 768_000), "at #{i}, #{size}: #{out[i]}" }
        end
      end
    end

    it 'is where the song is as a followed knob, on a master, and in a planned graph' do
      s = session
      run(s, "bg :song, 0.constant, on: :now; knob :k, 0.0, range: 0..1, smooth: 0; bg :x, knob(:k) * 1, on: :now, fade: 0; turn :k, #{rise}")
      60.times { s.process_buffer }
      run(s, 'tempo 60')
      at = s.transport.position.to_f
      expect(120.times.map { s.process_buffer[0] }.last[-1]).to be_within(1e-4).of(0.1 * (at + 0.5))

      s = session
      run(s, "bg :song, 0.constant, on: :now; master { |m| m * 0 + #{rise} }")
      60.times { s.process_buffer }
      run(s, 'tempo 60')
      120.times { s.process_buffer }
      at = s.transport.position.to_f
      expect(s.process_buffer[0][0]).to be_within(1e-5).of(0.1 * at)
      # (nothing plays: the song stands, and so does it)
      run(s, 'stop :song, on: :now, fade: 0')
      4.times { s.process_buffer }
      at = s.transport.position.to_f
      expect(20.times.map { s.process_buffer[0] }.last.to_a.uniq).to match([a_value_within(1e-4).of(0.1 * at)])

      old = MB::Sound::Plan.enabled
      outs = [true, false].map { |plans|
        MB::Sound::Plan.enabled = plans
        s = session
        run(s, "at_bar(1.3) { accel 200, over: 3 }; bg :x, 110.hz.saw.lp4(tween([300.hz, 3000.hz, 500.hz], 1.bar)) * tween([0.1, 0.5], 3.bars), on: :now, fade: 0")
        SpecBuffers.join(Array.new(250) { s.process_buffer[0].dup })
      }
      expect((outs[0] - outs[1]).abs.max).to be < 1e-6
    ensure
      MB::Sound::Plan.enabled = old
    end

    it 'goes on where it is when its line is typed again in a ramp, with another end too' do
      s = session
      track = ->(form) { "track(:x, seq(A3).n1.loop) { |c| c.trigger * 0 + #{form} }" }
      run(s, "bg :song, 0.constant, on: :now; #{track.(rise)}; bg :x, on: :now, fade: 0; accel 200, over: 3")
      60.times { s.process_buffer }
      run(s, track.(rise))
      check = lambda { |scale = 0.1|
        s.process_buffer
        at = s.transport.position.to_f
        expect(s.process_buffer[0][0]).to be_within(1e-5).of(scale * at)
      }
      40.times { check.() }
      run(s, track.(rise.sub('0.8', '0.4')))
      60.times { s.process_buffer } # (from the next bar)
      10.times { check.(0.05) }
    end
  end

  describe 'between bar numbers' do
    it "goes by the song's bars, and a meter typed after its line moves its keys without a jump" do
      form = 'tween(bar(1) => 0.0, bar(3) => 0.4, bar(6) => 0.1, curve: :linear)'
      points = [[1, 0.0], [3, 0.4], [6, 0.1]]
      code = 'at_bar(2) { meter 3, 4 }; at_bar(2.5) { accel 170, over: 2 }; at_bar(4) { meter 7, 8 }'
      outs = TWEEN_CLOCK_SIZES.map { |size|
        out, worst = follow(size, [[380_000, "#{code}; bg :x, #{form}, on: :now, fade: 0"]], points, SONG_BARS)
        expect(worst).to be < 1e-5
        out[0...380_000]
      }
      outs.drop(1).each { |o| expect(o).to eq(outs[0]) }
      expect((outs[0][1..] - outs[0][0...-1]).abs.max).to be < 1e-5 # (no jump)
    end

    it 'finds a beat of a bar again in another meter' do
      s = session
      run(s, 'bg :song, 0.constant, on: :now; bg :x, tween({ bar(1) => 0.0, bar(3, beat: 3) => 0.5, bar(4) => 0.1 }, curve: :linear), on: :now, fade: 0; at_bar(2) { meter 3, 4 }')
      top = [0.0, 0r]
      420.times {
        at = s.transport.position
        top = [[s.process_buffer[0].to_a.max, at], top].max_by(&:first)
      }
      expect(top[1].to_f).to be_within(0.01).of(1 + 3 / 4r + 2 / 4r) # (beat 3 of bar 3)
    end

    it 'finds the song where a knob follows it, and stays with the song on a track with a clock' do
      form = 'tween(bar(1) => 0.0, bar(9) => 0.8, curve: :linear)'
      s = session
      run(s, "bg :song, 0.constant, on: :now; knob :k, 0.0, range: 0..1, smooth: 0; bg :x, knob(:k) * 1, on: :now, fade: 0")
      150.times { s.process_buffer }
      check = lambda {
        5.times { s.process_buffer }
        at = s.transport.position.to_f
        expect(s.process_buffer[0][0]).to be_within(1e-4).of(0.1 * at)
      }
      run(s, "turn :k, #{form}")
      check.()
      run(s, 'seek 5')
      check.()
      run(s, "bg :x, #{form}, clock: 2/1r, on: :now, fade: 0")
      check.()
    end
  end

  describe 'in seconds' do
    # The maintainer's rule, 2026-12-27: in bars a tween follows the song, also
    # when it seeks; in seconds it runs by the time played since it began.
    it 'runs by the time played, whatever the tempo does' do
      {
        'tween([0.0, 0.8, 0.3], 2.seconds, curve: :linear)' => [[0, 0.0], [2, 0.8], [4, 0.3]],
        'tween(0 => 0.0, 1500.ms => 0.8, 4.seconds => 0.3, curve: :linear)' => [[0, 0.0], [1.5, 0.8], [4, 0.3]],
        'tween([0.0, 0.8], over: 4.seconds, curve: :linear)' => [[0, 0.0], [4, 0.8]],
        'tween([0.0, 0.8], 1.25.seconds, curve: :linear, loop: 2.5.seconds)' => (0..8).map { |i| [i * 1.25, i.even? ? 0.0 : 0.8] },
      }.each do |form, points|
        code = 'at_bar(1.3) { tempo 77 }; at_bar(1.6) { accel 200, over: 1 }'
        outs = [800, 367].map { |size|
          out, worst = follow(size, [[230_000, "#{code}; bg :x, #{form}, on: :now, fade: 0"]], points, SECONDS)
          expect(worst).to be < 5e-5, "#{form}: #{worst}"
          out[0...230_000]
        }
        expect(outs[1]).to eq(outs[0]), form
      end
    end

    # (what is typed while each plays, at a buffer's edge)
    moves = [[60_000, nil], [30_000, 'tempo 60'], [20_000, 'seek 7'], [20_000, 'seek 1.3'], [20_000, 'pause'], [20_000, 'seek 2; unpause'], [30_000, 'bpm 170'], [30_000, 'seek 2; accel 190, over: 1'], [30_000, 'rewind']]
    loop2 = 'tween([0.0, 0.8], 1.5.seconds, curve: :linear, loop: 3.seconds)'
    {
      'as it is' => ['bg :x, tween([0.0, 0.8, 0.3], 3.seconds, curve: :linear), on: :now, fade: 0', [[0, 0.0], [3, 0.8], [6, 0.3]]],
      'looping' => ["bg :x, #{loop2}, on: :now, fade: 0", (0..5).map { |i| [i * 1.5, i.even? ? 0.0 : 0.8] }],
      'in a bus chain' => ["bus(:fx) { |b| b * 0 + #{loop2} }; bg :x, 0.001.constant, on: :now, fade: 0, to: :fx", (0..5).map { |i| [i * 1.5, i.even? ? 0.0 : 0.8] }],
      'as a knob follows it' => ["knob :k, 0.0, range: 0..1, smooth: 0; bg :x, knob(:k) * 1 + tween([0.0], 1.bar), on: :now, fade: 0; turn :k, #{loop2}", (0..5).map { |i| [i * 1.5, i.even? ? 0.0 : 0.8] }],
    }.each do |name, (code, points)|
      it "runs by the time played #{name}, through tempos, pauses, and seeks both ways" do
        [800, 1023].each { |size| expect(follow(size, [[0, nil], [800, code], *moves], points, SECONDS)[1]).to be < 2e-5, size.to_s } # (0.8 in 1.5 s is 1.1e-5 a sample)
      end
    end

    it 'counts in bars, as one ruler, where bars and seconds are mixed' do
      out, worst = follow(800, [[300_000, 'at_bar(1.3) { tempo 77 }; bg :x, tween(0 => 0.0, 1 => 0.8, 4.seconds => 0.3, curve: :linear), on: :now, fade: 0']], [[0, 0.0], [1, 0.8], [2, 0.3]], BARS)
      expect(worst).to be < 1e-4
      expect(out[-1]).to be_within(1e-6).of(0.3)
    end
  end

  describe 'on a clock (.clocked)' do
    it 'takes a tempo, a ratio, a length, a named clock with its speed, and a knob for it' do
      form = 'tween([0.0, 0.8], 4.bars, curve: :linear)'
      loop4 = (0..4).map { |i| [i * 2, i.even? ? 0.0 : 0.8] }
      {
        "#{form}.clocked(240.bpm)" => [[[0, 0.0], [4, 0.8]], SECONDS],
        "#{form}.clocked(2/1r)" => [[[0, 0.0], [2, 0.8]], BARS],
        "#{form}.clocked(5.seconds)" => [[[0, 0.0], [5, 0.8]], SECONDS],
        "#{form}.clocked(:tide)" => [[[0, 0.0], [5, 0.8]], SECONDS],
        "#{form.sub(')', ', loop: 8.bars)')}.clocked(4.seconds)" => [loop4, SECONDS],
        'seq(0.0, 0.8).n1.loop.clocked(4.seconds).tween(curve: :linear)' => [loop4, SECONDS],
        'seq(0.0, 0.8).n1.loop.tween(curve: :linear).clocked(4.seconds)' => [loop4, SECONDS],
        "#{form}, clock: 2/1r" => [[[0, 0.0], [2, 0.8]], BARS],
      }.each do |code, (points, place)|
        outs = [800, 367].map { |size|
          out, worst = follow(size, [[150_000, "clock :tide, 2.5.seconds, speed: 0.5; at_bar(1.3) { accel 180, over: 2 }; bg :x, #{code}, on: :now, fade: 0"]], points, place)
          expect(worst).to be < 1e-5, "#{code}: #{worst}"
          out[0...150_000]
        }
        expect(outs[1]).to eq(outs[0]), code
      end

      s = session
      run(s, "knob :s, 1.0, range: 0..2, smooth: 0; clock :tide, 4.seconds, speed: :s; bg :x, #{form}.clocked(:tide), on: :now, fade: 0")
      60.times { s.process_buffer }
      run(s, 'turn :s, 0, smooth: 0')
      4.times { s.process_buffer }
      stands = s.process_buffer[0].to_a.uniq
      expect(stands).to match([a_value_within(0.01).of(0.2)])
      run(s, 'turn :s, 2, smooth: 0')
      expect(Array.new(62) { s.process_buffer[0] }.last[-1]).to be_within(0.02).of(stands[0] + 0.4)
    end

    it 'keeps its own time through a seek, and starts in the middle where a clock is' do
      s = session
      run(s, 'bg :song, 0.constant, on: :now; bg :x, tween([0.0, 0.8], 1.bar, curve: :linear).clocked(8.seconds), on: :now, fade: 0')
      60.times { s.process_buffer }
      run(s, 'seek 7')
      59.times { s.process_buffer }
      expect(s.process_buffer[0][-1]).to be_within(1e-4).of(0.2)
      run(s, 'bg :y, tween([0.0, 0.8], 1.bar, curve: :linear, loop: 2.bars).clocked(4.seconds) - tween([0.0, 0.8], 1.bar, curve: :linear, loop: 2.bars).clocked(4.seconds), on: :now, fade: 0; stop :x, on: :now, fade: 0')
      expect(Array.new(200) { s.process_buffer[0].abs.max }.max).to eq(0)
    end

    it 'prints, saves, and loads as typed, and says what it is for' do
      s = session
      run(s, 'clock :tide, 20.seconds')
      dump = ->(node) { MB::Sound::Session.with_context(session: s) { io.dump(node, name: 'tw') } }
      ['tween([0, 1], 8.bars).clocked(:tide)', 'tween([300.hz, 3000.hz], 8.bars, loop: 16.bars).clocked(5/4r)', 'tween([0, 1], 8.bars).clocked(19.7.seconds)', 'tween([0, 1], 8.bars).clocked(140.bpm)'].each do |code|
        t = MB::Sound.module_eval(code)
        expect(t.to_ruby).to eq(code)
        doc = dump.(110.hz.saw * t)
        expect(doc).to include(code)
        expect(dump.(MB::Sound::Session.with_context(session: s) { io.load(doc) })).to eq(doc)
      end
      expect { MB::Sound.module_eval('tween(bar(1) => 0, bar(5) => 1).clocked(2/1r)') }.to raise_error(ArgumentError, /song's own bars/)
      expect { MB::Sound.module_eval('110.hz.saw.clocked(2/1r)') }.to raise_error(ArgumentError, /this is a Tone.*clock:/)
      expect { MB::Sound.module_eval('tween([0, 1], 1.bar).clocked(3)') }.to raise_error(ArgumentError, /5\/4r/)
      ['(100.hz.saw / tween([1.0, 0.8], 1.bar)).clocked(2/1r)', '(100.hz.saw * tween([1.0, 0.8], 1.bar)).clocked(2/1r)', '(tween([1.0, 0.8], 1.bar) ** 2).clocked(2/1r)', '(2 ** tween([1.0, 0.8], 1.bar)).clocked(2/1r)'].each do |code|
        expect { MB::Sound.module_eval(code) }.to raise_error(ArgumentError, /puts a clip or a tween on a clock/), code
      end
    end

    # (the review: `t.clocked(x)` moved a `t` that played)
    it 'gives a new tween, and leaves the one it is asked of' do
      s = session
      run(s, '$t = tween([0.0, 0.8], 8.bars, curve: :linear); $p = tween([200.hz, 3200.hz], 8.bars, curve: :linear); bg :x, $t, on: :now, fade: 0')
      40.times { s.process_buffer }
      run(s, 'bg :y, $t.clocked(2.seconds) * 0, on: :now, fade: 0; bg :z, $p.clocked(2.seconds).clocked(nil) * 0, on: :now, fade: 0')
      40.times { s.process_buffer }
      at = s.transport.position.to_f
      expect(s.process_buffer[0][0]).to be_within(1e-5).of(0.1 * at)
      expect($t.to_ruby).to eq('tween([0.0, 0.8], 8.bars, curve: :linear)')
      expect($t.clocked(2.seconds).to_ruby).to eq('tween([0.0, 0.8], 8.bars, curve: :linear).clocked(2.seconds)')
    ensure
      $t = $p = nil
    end
  end

  # Random keyframes, units, and clocks through random tempos, ramps, pauses,
  # and seeks: at the line's value wherever a buffer starts, at two sizes.
  (ENV['SLOW'] ? 1..80 : 1..8).each do |seed|
    it "holds for random tweens and songs (seed #{seed})" do
      r = Random.new(seed)
      n = r.rand(2..5)
      xs = [0, *Array.new(n - 1) { Rational(r.rand(2..14), 8) }].each_with_object([]) { |d, a| a << (a.last || 0) + d }
      points = xs.map { |x| [x.to_f, r.rand.round(3)] }
      list = ->(key) { "tween({ #{points.each_with_index.map { |(_, v), i| "#{key.(xs[i])} => #{v}" }.join(', ')} }, curve: :linear)" }
      ratio = [2/1r, 3/2r, 3/4r].sample(random: r)
      form, place = [
        [list.(->(x) { x.to_f.to_s }), BARS],
        [list.(->(x) { "bar(#{(x + 1).to_f})" }), BARS],
        [list.(->(x) { "#{(x * 2).to_f}.seconds" }), ->(_t, s) { s.run_frame / 96_000.0 }],
        ["#{list.(->(x) { x.to_f.to_s })}.clocked(#{ratio}r)", ->(_t, s) { (s.odometer * ratio).to_f }],
      ].sample(random: r)
      moves = Array.new(5) {
        [r.rand(8..30) * 800, [
          -> { "tempo #{r.rand(70..190)}" }, -> { "tempo #{r.rand(70..190)}, over: #{[0.5, 1, 2].sample(random: r)}" }, -> { 'pause' }, -> { 'unpause' },
          -> { form.include?('clocked') ? "tempo #{r.rand(70..190)}" : "seek #{r.rand(1.0..4.0).round(2)}" },
        ].sample(random: r).call]
      }
      script = [[r.rand(5..40) * 800, "bg :x, #{form}, on: :now, fade: 0"], *moves, [20_000, 'unpause']]
      [800, 256].each { |size|
        worst = follow(size, script, points, place)[1]
        expect(worst).to be < 2e-4, "#{script.map(&:last).join('; ')} at #{size}: #{worst}"
      }
    end
  end

  # A tween keeps when it began, not that place on a clock (the review of
  # tween-clock-2: a number kept from one clock was wrong in the next).
  describe 'from when it began' do
    line = 'curve: :linear'

    # The value at each of +at+ (seconds) of the song with +script+ ({ seconds => line }).
    def values(script, at, size: 800)
      s = session(size)
      run(s, 'bg :song, 0.constant, on: :now, fade: 0')
      times = script.keys.map { |t| (t * 48_000).round }
      codes = script.values
      out = []
      while s.frame < (at.max * 48_000) + 1
        while times[0] && times[0] <= s.frame
          times.shift
          run(s, codes.shift)
        end
        out << s.process_buffer([size, *(times[0] - s.frame if times[0])].min)[0].dup
      end
      out = SpecBuffers.join(out)
      at.map { |t| out[(t * 48_000).round].to_f }
    end

    typed = ->(form) { "track(:x, seq(A3).n1.loop) { |c| c.trigger * 0 + #{form} }" }
    {
      'as another length on its clock' => ['clock :t, 32.seconds; ', "tween([0.1, 0.9], 8.bars, #{line}).clocked(:t)", 'tempo 100', "tween([0.1, 0.9], 16.bars, #{line}).clocked(:t)"],
      'with a clock' => ['', "tween([0.1, 0.9], 16.bars, #{line})", 'tempo 240', "tween([0.1, 0.9], 8.bars, #{line}).clocked(32.seconds)"],
      'with another clock' => ['', "tween([0.1, 0.9], 8.bars, #{line}).clocked(30.seconds)", 'seek 40', "tween([0.1, 0.9], 8.bars, #{line}).clocked(32.seconds)"],
    }.each do |name, (setup, first, move, second)|
      it "goes on from there typed again #{name}" do
        got = values({ 0 => "#{setup}#{typed.(first)}; bg :x, on: :now, fade: 0", 4 => move, 7.5 => typed.(second) }, [14])
        expect(got[0]).to be_within(1e-3).of(0.45) # (14 of 32 s)
      end
    end

    it 'goes by its clock from there when that is defined again' do
      got = values({ 0 => 'clock :t, 4.seconds', 4 => "bg :x, tween([0.0, 0.8], 2.bars, #{line}).clocked(:t) * 1, on: :now, fade: 0", 6 => 'clock :t, 8.seconds' }, [5.9, 6.1, 8, 12.5])
      expect(got).to match([0.38, 0.21, 0.4, 0.8].map { |v| a_value_within(1e-3).of(v) })
    end

    it 'starts again where the same one is launched again, on its bar too' do
      $t = nil
      make = "$t = tween([0.0, 0.8], 2.bars, #{line}).clocked(120.bpm)"
      got = values({ 0 => make, 2 => 'bg :x, $t * 1, on: :now, fade: 0', 5 => 'stop :x, on: :now, fade: 0', 5.5 => 'seek 2; bg :x, $t * 1, on: :now, fade: 0' }, [3, 5.6, 6.5])
      expect(got).to match([0.2, 0.02, 0.2].map { |v| a_value_within(1e-3).of(v) })
    ensure
      $t = nil
    end

    it 'began when the other voices did in one that joins' do
      ['seek 40', 'tempo 240', 'seek 1'].each do |move|
        $ts = []
        s = session
        run(s, 'bg :song, 0.constant, on: :now, fade: 0')
        run(s, "track(:x, (seq(60).n1 & seq(64).n1 & seq(67).n1).loop) { |k| k.synth(voices: 2) { |v| $ts << (t = tween([0.1, 0.9], 16.bars, #{line}).clocked(32.seconds)); v.gate * t } }; bg :x, on: :now, fade: 0")
        240.times { s.process_buffer }
        run(s, move)
        240.times { s.process_buffer }
        old = $ts.length
        run(s, 'turn :"x/synth/voices", 4')
        120.times { s.process_buffer }
        expect($ts.length).to be > old
        expect($ts.select(&:began).map { |t| t.value_at(frame: s.frame - 1) }).to all(be_within(1e-3).of(0.35))
      end
    ensure
      $ts = nil
    end

    it 'refuses a step that takes no time' do
      ['tween([0.5, 1], 0, loop: true)', 'tween([0, 1], -1)', 'tween([0, 1], [1, 0])'].each do |code|
        expect { MB::Sound.module_eval(code) }.to raise_error(ArgumentError, /longer than 0/)
      end
    end

    # What the log of the clock forgets (4,096 rows: 68 s of a tempo that never
    # rests), nothing guesses (the second read of tween-clock-2: a tween in
    # seconds jumped by 16 s, one on a clock went from 0.170 to 0.093).
    describe 'in a song whose tempo never rests' do
      restless = 'knob :pace, 170, range: 60..200, smooth: 0; tempo :pace; turn :pace, 1.bar.lfo.at(150..190)'
      typed = ->(form) { "track(:x, seq(A3).n1.loop) { |c| c.trigger * 0 + #{form} }" }

      # The value after each buffer of +seconds+ of session +s+.
      def ends(s, seconds) = Array.new((seconds * 60).round) { s.process_buffer[0][-1] }

      it 'runs evenly for 100 seconds in seconds', render_budget: { seconds: 110, reason: 'longer than the log' } do
        s = session
        run(s, "#{restless}; bg :song, 0.constant, on: :now")
        ends(s, 5)
        run(s, 'bg :x, tween([0.0, 1.0], 100.seconds, curve: :linear) * 1, on: :now, fade: 0')
        got = ends(s, 100)
        expect(s.transport.bends).to be_forgot
        got.each_with_index { |v, i| expect(v).to be_within(1e-6).of((i + 1) / 6000.0) }
      end

      {
        'in seconds' => ['', 'tween([0.0, 1.0], 200.seconds, curve: :linear)', nil],
        'in bars' => ['', 'tween([0.0, 1.0], 200.bars, curve: :linear)', nil],
        'on a clock that has a length' => ['', 'tween([0.0, 1.0], 8.bars, curve: :linear).clocked(200.seconds)', nil],
        'on a clock that has a ratio' => ['', 'tween([0.0, 1.0], 200.bars, curve: :linear).clocked(5/4r)', nil],
        'on another ratio' => ['', 'tween([0.0, 1.0], 200.bars, curve: :linear).clocked(5/4r)', '4/3r'],
        'on a clock with a knob for its speed' => ['knob :flow, 1.0, range: 0..2, smooth: 0; clock :tide, 200.seconds, speed: :flow; at_bar(9) { turn :flow, 0.2 }; ',
                                                   'tween([0.0, 1.0], 8.bars, curve: :linear).clocked(:tide)', nil],
      }.each do |name, (setup, form, forgets)|
        it "#{forgets ? 'begins again, and says so,' : 'goes on'} when its line is typed again after 90 s #{name}", render_budget: { seconds: 100, reason: 'longer than the log' } do
          s = session
          run(s, "#{restless}; #{setup}bg :song, 0.constant, on: :now; #{typed.(form)}; bg :x, on: :now, fade: 0")
          before = ends(s, 90)
          step = before[-1] - before[-2]
          said = nil
          again = -> { run(s, typed.("#{forgets ? form.sub('5/4r', forgets) : form} * 1.0")) && said = ends(s, 3) }
          if forgets then expect(&again).to output(/\AA tween on #{Regexp.escape(forgets)} begins again: [^\n]*\n\z/).to_stderr
          else expect(&again).not_to output(/begins again/).to_stderr
          end
          # (a line typed lands at the next bar)
          at = said.each_index.min_by { |i| (i == 0 ? 0 : said[i] - said[i - 1]) }
          if forgets
            expect(said[at - 1]).to be > before[-1]
            expect(said[at]).to be_between(0, 1.5 * step)
          else
            expect(said[0] - before[-1]).to be_within(step * 0.3).of(step)
            said.each_cons(2) { |a, b| expect(b - a).to be_within(step * 0.3).of(step) }
          end
        end
      end

      it 'begins again when the line of a clock with a knob for its speed is typed again' do
        s = session
        run(s, 'knob :flow, 1.0, range: 0..2, smooth: 0; clock :tide, 40.seconds, speed: :flow; bg :song, 0.constant, on: :now; bg :x, tween([0.0, 1.0], 1.bar, curve: :linear).clocked(:tide), on: :now, fade: 0')
        ends(s, 5)
        run(s, 'turn :flow, 0.25')
        expect(ends(s, 4)[-1]).to be_within(1e-3).of(0.15)
        got = nil
        expect { run(s, 'clock :tide, 40.seconds, speed: :flow') and got = ends(s, 4) }.to output(/\AA tween on :tide begins again: [^\n]*\n\z/).to_stderr
        expect(got[0]).to be < 1e-3
        expect(got[-1]).to be_within(1e-3).of(0.025)
      end
    end

    it 'reads a list of rows that another thread drops from' do
      stub_const('MB::Sound::Sequence::Bends::LIMIT', 8)
      bends = MB::Sound::Sequence::Bends.new
      meters = MB::Sound::Sequence.transport.meters
      row = ->(i) { bends.note(i * 100, 100, i * 100, 0r, Rational(i), Rational(i + 1, 100), true, 48_000r, meters) }
      8.times(&row)
      seen = []
      bends.each(350, 800) { |_, _, r| (8..30).each(&row) if seen.empty?; seen << r.pos }
      expect(seen).to eq([3, 4, 5, 6, 7])
    end

    # Launched in the middle of random songs: the seconds played since, or the
    # clock's.
    (ENV['SLOW'] ? 1..60 : 1..6).each do |seed|
      it "holds in random songs, launched on the way (seed #{seed})" do
        r = Random.new(seed)
        clocked = r.rand < 0.4
        s = session([800, 256, 1023].sample(random: r))
        run(s, 'bg :song, 0.constant, on: :now, fade: 0')
        length = r.rand(4..12)
        code = "bg :x, tween([0.1, 0.9], #{clocked ? '3.bars' : "#{length}.seconds"}, #{line})#{".clocked(#{length}.seconds)" if clocked} * 1, on: :now, fade: 0"
        moves = Array.new(r.rand(1..4)) { nil } + [code] + Array.new(r.rand(2..7)) { nil }
        said = []
        launched = false
        began = nil # (where it did; launched in a pause, where the song goes on)
        since = 0.0 # (seconds from there)
        moves.each do |move|
          move ||= ["tempo #{r.rand(60..190)}", "tempo #{r.rand(60..190)}, over: #{[0.5, 1, 2].sample(random: r)}", "bpm #{r.rand(60..190)}", "seek #{r.rand(1.0..6.0).round(2)}", 'rewind', 'pause', 'unpause'].sample(random: r)
          run(s, move)
          said << move
          launched ||= move == code
          r.rand(3..40).times do
            was = s.run_frame
            here = s.transport.position.to_f
            b = s.process_buffer[0]
            ran = (s.run_frame - was) / 48_000.0
            began, since = here, 0.0 if launched && began.nil? && ran > 0
            next if began.nil?
            since += ran
            # (a graph waits, silent, before its start, and begins again there)
            waits = s.transport.position.to_f <= began + 1e-9
            began = launched = nil if waits
            next if waits
            want = 0.1 + 0.8 * (since / length).clamp(0, 1)
            expect(b[-1]).to be_within(1e-5).of(want), "#{said.join('; ')}: #{b[-1]} for #{want} at #{s.transport.position.to_f}"
          end
        end
      end
    end
  end

  # Only tweens go by the song: a glide between a clip's notes keeps the
  # seconds it began with.
  it 'leaves glides between notes as they were' do
    outs = ['', '; at_bar(2.5) { tempo 60 }'].map { |code|
      s = session
      run(s, "bg :x, seq(C4, G4).n1.loop.hz.glide(1.bar, shape: :linear, retrigger: 0).freq * 0.001, on: :now, fade: 0#{code}")
      SpecBuffers.join(Array.new(240) { s.process_buffer[0].dup })
    }
    expect(outs[0][96_000]).not_to eq(outs[0][190_000])
    expect(outs[1][0...192_000]).to eq(outs[0][0...192_000]) # (the glide of bar 2 takes its 2 s)
    expect(MB::Sound.module_eval('tween([0, 1], 1.bar)').graph.grep(MB::Sound::Notes::Glide)).to be_empty
  end
end
