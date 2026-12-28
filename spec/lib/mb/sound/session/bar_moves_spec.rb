# Every move given in bars arrives on its bar when the tempo changes (the
# maintainer, 2026-12-26; moves-clock-1): `turn over:`, `recall`, `xfade`,
# `level over:`, and fades count the bars their clock ran (Sequence::BarMove,
# Sequence::Bends).  Seconds stay seconds.
RSpec.describe MB::Sound::Sequence::BarMove do
  before { @sessions = [] }

  after do
    @sessions.each(&:close)
    MB::Sound.disarm(:keys) if @armed
    MB::Sound.rewind
  end

  def session(size = 800)
    MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 1, sleep: false), transport: MB::Sound::Sequence::Transport.new(bpm: 120), channels: 1,
                           realtime: false, buffer_size: size, raise_errors: true, master_gain: 1).tap { |s| @sessions << s }
  end

  def run(s, code) = MB::Sound::Session.with_context(session: s) { MB::Sound.module_eval(code, __FILE__, __LINE__) }

  # What +s+ plays over +frames+ with +lines+ ([frame, code]) typed on their
  # frames.
  def play(s, lines, frames)
    lines = lines.dup
    out = []
    stop = s.frame + frames
    while (f = s.frame) < stop
      run(s, lines.shift[1]) while lines[0] && lines[0][0] <= f
      at = s.transport.bar_at(s.transport.position)
      out << s.process_buffer([s.buffer_size, stop - f, *(lines[0] && lines[0][0] - f)].min)[0].dup
      expect(at).to eq(s.transport.position(f, unit: :bars)) # (what #bar_of reads is what was played)
    end
    SpecBuffers.join(out)
  end

  def bar_of(s, frame) = s.transport.position(frame, unit: :bars).to_f

  # The first frame from which +out+ holds +to+.
  def arrival(out, to)
    other = out.ne(Numo::SFloat[to][0]).where
    other.length == 0 ? 0 : other[-1] + 1
  end

  def step(x) = (x[1..] - x[0..-2]).abs.max

  # name => [what is typed first, the value it arrives at, lines typed later]
  KNOB = 'knob :k, 0.0, range: 0..1; bg :x, knob(:k) * 1, on: :now, fade: 0; '
  TONE = 'bg :x, 1.constant * 1, on: :now, fade: 0; '
  SNAPS = "#{KNOB}turn :k, 1, smooth: 0; snap :hi; turn :k, 0, smooth: 0; snap :lo; "
  MOVES = {
    'turn over:' => ["#{KNOB}turn :k, 1, over: 4, at: bar(2)", 1],
    'turn over: 4.bars, curved' => ["#{KNOB}turn :k, 1, over: 4.bars, curve: :smooth, at: bar(2)", 1],
    'turn over: of a cutoff' => ['knob :k, 200.hz, range: 200..8000, curve: :exp; bg :x, knob(:k) / 8000, on: :now, fade: 0; turn :k, 8000.hz, over: 4, at: bar(2)', 1],
    'turn over: to a signal' => ["#{KNOB}turn :k, 0.75.constant, over: 4, at: bar(2)", 0.75],
    'turn over: of a switch' => ['knob :k, param: MB::Sound::Param.new(name: :k, range: %i[a b c], default: :a); bg :x, knob(:k) * 0.5, on: :now, fade: 0; turn :k, :c, over: 4, at: bar(2)', 1],
    'recall over:' => ["#{SNAPS}recall :hi, over: 4, at: bar(2)", 1],
    'xfade over:' => ["#{SNAPS}xfade :lo, :hi, 1, over: 4, at: bar(2)", 1],
    'xfade over: by a signal' => ["#{SNAPS}xfade :lo, :hi, 0.75.constant, over: 4, at: bar(2)", 0.75],
    'level over:' => ["#{TONE}level :x, 0.5, over: 4, at: bar(2)", 0.5],
    'bg fade:' => ['bg :x, 1.constant * 1, fade: 4, at: bar(2)', 1],
    'stop fade:' => ["#{TONE}stop :x, fade: 4, at: bar(2)", 0],
    'fadeout' => ["#{TONE}fadeout :x, over: 4.bars, at: bar(2)", 0],
    'fadein' => [TONE, 1, [[12_000, 'stop :x, fade: 0'], [36_000, 'fadein :x, fade: 4, at: bar(2)']]],
    'mute fade:' => ["#{TONE}mute :x, fade: 4, at: bar(2)", 0],
  }.freeze

  # What happens on the way: [lines typed first, lines typed on frames].
  WAYS = {
    'a tempo before it' => ['at_bar(1, beat: 3) { tempo 90 }', []],
    'a tempo in it' => ['at_bar(3) { tempo 90 }', []],
    'several tempos, one at its end' => ['at_bar(2, beat: 5/2r) { tempo 170 }; at_bar(4) { tempo 71 }; at_bar(6) { tempo 60 }', []],
    'an accel it begins in' => ['at_bar(1) { accel 200, over: 3 }', []],
    'a rit it ends in' => ['at_bar(5) { rit 70, over: 3 }', []],
    'a meter' => ['at_bar(4) { meter 3, 4 }', []],
    'a pause and a line typed in it' => ['', [[150_013, 'pause'], [180_000, 'tempo 140'], [200_007, 'unpause']]],
  }.freeze

  # (each way with one move in the everyday run, all with all with SLOW=1)
  MOVES.each_with_index do |(name, (code, to, later)), i|
    WAYS.each_with_index do |(way, (first, lines)), j|
      next unless ENV['SLOW'] || i % WAYS.length == j

      it "#{name} is there on its bar, without a jump, at any buffer size, with #{way}", :aggregate_failures do
        outs = [800, 367].map { |size|
          s = session(size)
          run(s, "#{first}; #{code}")
          out = play(s, [*later, *lines].sort_by(&:first), 700_000)
          at = arrival(out, to)
          expect(bar_of(s, at)).to be_within(name.include?('curved') ? 1e-3 : 3e-5).of(6) # (a curve is flat at its end)
          if name.include?('switch')
            expect(out[0...at].abs.max).to eq(0) # (never through the choice between)
          else
            expect(step(out[86_000...at])).to be < 3e-5 unless way.include?('pause') || later
          end
          out
        }
        expect(outs[0]).to eq(outs[1])
      end
    end
  end

  { "#{KNOB}turn :k, 1, over: 5.seconds, at: bar(2)" => 1, "#{TONE}stop :x, fade: 5.seconds, at: bar(2)" => 0, 'bg :x, 1.constant * 1, fade: 5.seconds, at: bar(2)' => 1,
      "#{TONE}mute :x, fade: 5.seconds, at: bar(2)" => 0, "#{TONE}level :x, 0.5, over: 5.seconds, at: bar(2)" => 0.5 }.each do |code, to|
    it "takes its seconds whatever the tempo does (#{code[/\w+ :\w, .*/]})" do
      s = session
      run(s, "at_bar(1, beat: 3) { tempo 90 }; at_bar(3) { tempo 200 }; #{code}")
      out = play(s, [], 480_000)
      from = 48_000 + (2 * 60 / 90r * 48_000).round
      expect(arrival(out, to)).to be_within(1).of(from + 5 * 48_000)
    end
  end

  it 'jumps to its target for a length below zero' do
    ['1.beat - 2.bars', '-2.seconds'].each do |over|
      s = session
      run(s, "#{KNOB}turn :k, 0.5, over: #{over}, at: bar(2)")
      out = play(s, [], 120_000)
      expect([out[95_000], out[97_000], out[-1], out.abs.max]).to eq([0, 0.5, 0.5, 0.5]), over
    end
  end

  # (a smoothstep in bars went to Ruby: 46 objects a knob and block)
  it 'renders shaped turns without garbage' do
    counts = ['', ', curve: :smooth'].map { |curve|
      s = session(128)
      run(s, (0...20).map { |i| "knob :k#{i}, 0.0, range: 0..1; bg :x#{i}, knob(:k#{i}) * 0.01, on: :now, fade: 0; turn :k#{i}, 1, over: 64#{curve}, on: :now" }.join('; '))
      100.times { s.process_buffer }
      a = GC.stat(:total_allocated_objects)
      100.times { s.process_buffer }
      (GC.stat(:total_allocated_objects) - a) / 100.0
    }
    expect(counts[1]).to be < counts[0] + 5
  end

  it 'counts beats as beats, and bars as bars of any meter', :aggregate_failures do
    { '8.beats' => 4 + 1/3r, '3' => 5, '3.bars' => 5 }.each do |over, bar|
      s = session
      run(s, "at_bar(3) { meter 3, 4 }; #{KNOB}turn :k, 1, over: #{over}, at: bar(2)")
      out = play(s, [], 480_000)
      expect(bar_of(s, arrival(out, 1))).to be_within(3e-5).of(bar), over
    end
  end

  it 'goes on from where it is over a seek, at any buffer size' do
    outs = [800, 367].map { |size|
      s = session(size)
      run(s, "#{KNOB}turn :k, 1, over: 4, at: bar(2)")
      play(s, [[200_000, 'seek 1'], [300_000, 'seek 40'], [350_000, 'tempo 60']], 650_000)
    }
    expect(arrival(outs[0], 1)).to be_within(2).of(350_000 + 2 * (96_000 * 5 - 350_000))
    expect(step(outs[0][96_000..])).to be < 2e-5
    expect(outs[0]).to eq(outs[1])
  end

  describe 'where the song stands' do
    it 'waits through a pause, also when typed in it, and seconds run on', :aggregate_failures do
      s = session
      run(s, "#{KNOB}knob :s, 0.0, range: 0..1; knob :late, 0.0, range: 0..1; turn :k, 1, over: 2, on: :now; turn :s, 1, over: 4.seconds, on: :now")
      play(s, [[48_000, 'pause'], [49_600, 'turn :late, 1, over: 1, on: :now']], 144_000)
      k = s.knob_named(:k)
      late = s.knob_named(:late)
      expect(k.value).to be_within(1e-4).of(0.25)
      expect(late.value).to eq(0)
      expect(s.knob_named(:s).value).to be_within(1e-4).of(0.75)
      run(s, 'unpause')
      play(s, [], 48_000)
      expect(k.value).to be_within(1e-4).of(0.5)
      expect(late.value).to be_within(1e-4).of(0.5)
    end

    it 'is silent through a pause while it fades out, and goes on from there', :aggregate_failures do
      s = session
      run(s, TONE)
      play(s, [], 800)
      run(s, 'stop :x, fade: 4, on: :now')
      out = play(s, [[192_800, 'pause'], [288_800, 'unpause']], 600_000)
      expect(out[191_999]).to be_within(1e-4).of(0.5)
      expect(out[193_600...288_000].abs.max).to eq(0)
      expect(out[290_000]).to be_within(0.01).of(0.5)
      expect(arrival(out, 0)).to be_within(2).of(480_000)
    end

    # What sounds by itself in a pause: a tween stands with the song and its
    # player plays on, a voice without an envelope and a long echo ring.
    RINGING = {
      'a tween' => ['bg :x, 1.constant * tween([1.0, 1.0001], 4.bars), on: :now, fade: 0', 0.03],
      'a voice without an envelope' => ['track(:x, seq(A3).n1.loop) { |c| c.synth { |v| v.hz.saw } * 0.5 }; bg :x, on: :now, fade: 0', nil],
      'a long echo' => ['track(:x, seq(A3, C4).n8.loop) { |c| c.synth { |v| v.hz.saw * v.amp_env(0.01, 0.1, 0.8, 0.02) }.delay(0.2, feedback: 0.98, dry: 1) * 0.2 }; bg :x, on: :now, fade: 0', nil],
      'a loop of a sample' => ['bg :x, bounce(1.bar, bpm: 120) { 220.hz.saw.at(0.5) }.follow, on: :now, fade: 0', nil],
    }.freeze

    RINGING.each do |what, (code, near)|
      it "is silent with #{what} in it too while it fades out, and goes on at the resume" do
        [[[96_800, 'stop :x, fade: 4, on: :now'], [192_800, 'pause'], [288_800, 'unpause']], [[96_800, 'stop :x, fade: 4, on: :now; pause'], [288_800, 'unpause']]].each do |lines|
          s = session
          run(s, code)
          out = play(s, lines, 700_000)
          expect(out[48_000...96_000].abs.max).to be > 0.05
          expect(out[193_600...288_000].abs.max).to eq(0)
          expect(out[289_600...330_000].abs.max).to be > 0.02
          expect(out[290_000]).to be_within(near).of(lines.length == 3 ? 0.75 : 1) if near
          expect(arrival(out, 0)).to be <= 288_800 + (lines.length == 3 ? 288_000 : 384_000) + 2
          expect(s.players).to be_empty
        end
      end

      it "simply stops when stopped in the pause, with #{what} in it" do
        ['stop :x', 'stop :all', 'outro', 'fadeout :x', 'stop :x, fade: 4', 'stop :x, ring: true'].each do |stop|
          next if stop.include?('ring') && what != 'a tween' # (what rings out rings)
          s = session
          s.fade_out = 4
          run(s, code)
          out = play(s, [[96_800, 'pause'], [192_800, stop], [288_800, 'unpause']], 400_000)
          expect(out[193_600..].abs.max).to eq(0), stop
          expect(s.players).to be_empty
        end
      end
    end

    it 'plays one player when typed again after a stop in the pause' do
      s = session
      s.fade_out = 4
      run(s, TONE)
      out = play(s, [[96_800, 'pause'], [192_800, 'stop :x'], [193_600, 'bg :x, 1.constant * 0.5, on: :now, fade: 0'], [288_800, 'unpause']], 400_000)
      expect(out[193_600...288_800].abs.max).to eq(0)
      expect(out[300_000..].minmax).to eq([0.5, 0.5])
    end

    it 'ends what `play` plays in a pause with its Ctrl-C' do
      s = session
      run(s, '0.constant.then { |z| bg :song, z, on: :now, fade: 0 }')
      play(s, [[4800, 'pause']], 9600)
      run(s, 'bg :play, 1.constant * 0.5, on: :now, fade: 0')
      expect(play(s, [], 9600)[-1]).to eq(0.5)
      run(s, 'stop :play, fade: PlaybackMethods::STOP_FADE')
      out = play(s, [[s.frame + 9600, 'unpause']], 48_000)
      expect(out[800..].abs.max).to eq(0)
      expect(s.players.keys).to eq([:song])
    end

    it 'says that a move in bars waits, once, and that a pause is left' do
      s = session
      run(s, SNAPS)
      play(s, [], 800)
      expect(run(s, 'turn :k, 1, over: 1, on: :now').to_s).not_to include('paused')
      run(s, 'pause')
      waits = /paused: it moves when you play on \(start\)/
      ['turn :k, 1, over: 1', 'level :x, 0.5, over: 2.bars', 'mute :x, fade: 1', 'recall :hi, over: 1', 'xfade :lo, :hi, 1, over: 1'].each { |l| expect(run(s, l).to_s).to match(waits), l }
      ['turn :k, 1', 'turn :k, 1, over: 2.seconds', 'mute :x'].each { |l| expect(run(s, l).to_s).not_to match(waits), l }
      expect { run(s, 'clear_set') }.to output(/still paused \(start plays on\)/).to_stdout
      expect { run(s, 'panic') }.to output(/still paused \(start plays on\)/).to_stderr
      run(s, 'unpause')
      expect { run(s, 'clear_set') }.not_to output(/paused/).to_stdout
    end

    it 'fades out in seconds through a pause, as before' do
      s = session
      run(s, TONE)
      play(s, [], 800)
      run(s, 'stop :x, fade: 4.seconds, on: :now')
      out = play(s, [[96_800, 'pause']], 240_000)
      expect(out[144_000]).to be_within(1e-3).of(0.25)
      expect(arrival(out, 0)).to be_within(2).of(192_000)
    end

    # (his keyboard with no song running: a knob that doesn't move there would
    # look broken)
    it 'moves at once at the present tempo when nothing plays, by bars from there when a song starts', :aggregate_failures do
      outs = [800, 367].map { |size|
        s = session(size)
        run(s, 'knob :k, 0.0, range: 0..1')
        k = s.knob_named(:k)
        run(s, 'tempo 60')
        play(s, [], 4800)
        run(s, 'turn :k, 1, over: 4, on: :now')
        play(s, [], 192_000)
        expect(s.transport.position).to eq(0)
        expect(k.value).to be_within(1e-4).of(0.25)
        run(s, "tempo 120; bg :x, knob(:k) * 1, on: :now, fade: 0")
        from = s.frame
        out = play(s, [], 400_000)
        expect(out[0]).to be_within(1e-4).of(0.25)
        expect(step(out[0...arrival(out, 1)])).to be < 1e-5
        expect(bar_of(s, from + arrival(out, 1))).to be_within(1e-4).of(4)
        out
      }
      expect(outs[0]).to eq(outs[1])
    end

    it 'moves when everything has stopped' do
      s = session
      run(s, "#{KNOB}stop :x, fade: 0, at: bar(2)")
      play(s, [], 120_000)
      run(s, 'turn :k, 1, over: 1, on: :now')
      play(s, [], 48_000)
      expect(s.knob_named(:k).value).to be_within(1e-4).of(0.5)
      play(s, [], 48_000)
      expect(s.knob_named(:k).value).to eq(1)
    end

    it 'moves under a keyboard synth alone' do
      MB::Sound::Session.with_context(session: s = session) do
        s.midi_in.input = MB::Sound::MIDI::Stream.new(MIDIListSource.new)
        MB::Sound.module_eval('track(:keys) { |v| v.hz.saw * v.env(0.01, 0.1, 1, 0.1) }; knob :k, 0.0, range: 0..1; arm :keys', __FILE__, __LINE__)
        @armed = true
        s.process_buffer(800)
        MB::Sound.module_eval('turn :k, 1, over: 1, on: :now', __FILE__, __LINE__)
        60.times { s.process_buffer(800) }
        expect(s.knob_named(:k).value).to be_within(1e-3).of(0.5)
        MB::Sound.disarm(:keys)
        @armed = false
      end
    end
  end

  it 'gives way in the middle to a second turn, a hold, undo, and stop, as before', :aggregate_failures do
    s = session
    run(s, "at_bar(1, beat: 3) { tempo 90 }; #{KNOB}turn :k, 1, over: 4, on: :now")
    play(s, [], 96_000)
    k = s.knob_named(:k)
    here = k.value
    expect(here).to be_between(0.2, 0.3)
    run(s, 'turn :k, 0, over: 1, on: :now')
    expect(play(s, [], 800)[-1]).to be_within(0.01).of(here)
    play(s, [], 140_000)
    expect(k.value).to eq(0)
    run(s, 'turn :k, 1, over: 4, on: :now')
    play(s, [], 48_000)
    run(s, 'undo')
    play(s, [], 4800)
    expect(k.value).to eq(0)
  end

  it 'says a knob\'s value ahead, through the tempo changes that are known' do
    s = session
    run(s, "#{KNOB}turn :k, 1, over: 4, at: bar(2)")
    play(s, [], 150_000)
    run(s, 'tempo 60')
    play(s, [], 800)
    k = s.knob_named(:k)
    f = s.frame + 20_000
    ahead = k.value_at(nil, frame: f)
    expect(play(s, [], 20_001)[-1]).to be_within(1e-6).of(ahead)
  end

  it 'plays the same samples live, from a take, and rendered', :aggregate_failures do
    code = "#{KNOB.sub('* 1', '* 0.5')}bg :y, 0.5.constant * 0.5, on: :now, fade: 2; turn :k, 1, over: 3, at: bar(2); stop :y, fade: 2, at: bar(4)"
    lines = [[96_000, 'tempo 150'], [144_000, 'accel 200, over: 2'], [200_000, 'pause'], [240_000, 'unpause'], [280_000, 'level :x, 0.25, over: 1, on: :now']]
    s = session
    take = MB::Sound::Take.new(session: s)
    b = MB::Sound::Take.console_binding
    out = []
    typed = [[0, code], *lines]
    500.times do
      MB::Sound::Session.with_context(session: s) { take.line(typed.shift[1], b) } while typed[0] && typed[0][0] <= s.frame
      out << s.process_buffer[0].dup
    end
    live = SpecBuffers.join(out)
    path = tmp_path('moves.rb')
    expect { take.save(path) }.to output(/Saved the take/).to_stdout
    load path
    again = []
    MB::Sound::Take::Replay.last.render(MB::Sound::NullOutput.new(channels: 1, sleep: false), buffer_sizes: [367, 368], tail: 0, max_seconds: 9) { |mix| again << mix[0].dup }
    again = SpecBuffers.join(again)
    n = [again.length, live.length].min
    expect(n).to be > 300_000
    expect(again[0...n]).to eq(live[0...n])

    waits = 'at_bar(1.4) { tempo 70 }; at_bar(2) { accel 180, over: 1 }'
    s = session
    run(s, "#{waits}; #{code}")
    live = play(s, [], 300_000)
    file = tmp_path('moves.flac')
    MB::Sound.render(file, seconds: 6, gain: 1, overwrite: true) { MB::Sound.module_eval("#{waits}; #{code}", __FILE__, __LINE__) }
    expect((MB::Sound.read(file)[0][0...280_000] - live[0...280_000]).abs.max).to be < 1e-3 # (a 16-bit file)
  end

  it 'says how long a fade is, in the unit it was given' do
    s = session
    run(s, TONE)
    play(s, [], 800)
    expect(run(s, 'stop :x, fade: 6.seconds, at: bar(3)').to_s).to include('fading over 6.0 s')
  end
end
