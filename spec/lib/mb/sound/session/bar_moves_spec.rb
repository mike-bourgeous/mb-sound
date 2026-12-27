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
    'turn over: of a switch' => ['knob :k, param: MB::Sound::Param.new(name: :k, range: %i[a b], default: :a); bg :x, knob(:k) * 1, on: :now, fade: 0; turn :k, :b, over: 4, at: bar(2)', 1],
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
          expect(step(out[86_000...at])).to be < 3e-5 unless name.include?('switch') || way.include?('pause') || later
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

    # (a tween stands with the song, so its player plays on through a pause;
    # fading in bars, it would have stayed at the level it had)
    it 'is silent with a tween in it too, and when stopped in the pause', :aggregate_failures do
      [[[96_800, 'stop :x, fade: 4, on: :now'], [192_800, 'pause'], [288_800, 'unpause']], [[96_800, 'pause'], [192_800, 'stop :x, fade: 4, on: :now'], [288_800, 'unpause']]].each do |lines|
        s = session
        run(s, 'bg :x, 1.constant * tween([1.0, 1.0001], 4.bars), on: :now, fade: 0')
        out = play(s, lines, 1_000_000)
        expect(out[96_000]).to be_within(1e-3).of(1)
        expect(out[193_600...288_000].abs.max).to eq(0)
        expect(out[290_000]).to be_within(0.03).of(lines[0][1] == 'pause' ? 1 : 0.75)
        expect(arrival(out, 0)).to be_within(2).of(288_800 + (lines[0][1] == 'pause' ? 384_000 : 288_000))
      end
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
