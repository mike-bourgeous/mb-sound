RSpec.describe('Tweens (MB::Sound.tween, Clip#tween, smooth(curve:))') do
  # +seconds+ of +node+ as a DFloat, in buffers of 480.
  def take(node, seconds)
    SpecBuffers.join((seconds * 100).round.times.map { node.sample(480).dup }).cast_to(Numo::DFloat)
  end

  # Launches a tween in a Session (on: :now) after at least +pre+ frames
  # (whole buffers), returning the output from frame 0.
  def launched_tween(tween, pre:, buffer_size:, bars: 4)
    session = MB::Sound::Session.new(master_gain: 1, output: MB::Sound::NullOutput.new(channels: 1, sleep: false), transport: MB::Sound::Sequence::Transport.new(bpm: 120), channels: 1, buffer_size: buffer_size, realtime: false, raise_errors: true)
    out = []
    MB::Sound::Session.with_context(session: session) {
      MB::Sound.bg(:z, 0.constant)
      out << session.process_buffer[0].dup while out.sum(&:length) < pre
      MB::Sound.bg(:t, tween, on: :now)
      out << session.process_buffer[0].dup while out.sum(&:length) < pre + bars * 96000
    }
    session.close
    SpecBuffers.join(out).cast_to(Numo::DFloat)
  end

  before { MB::Sound.bpm(120) }

  describe 'MB::Sound.tween' do
    # (carols-answers-1; four of six musicians asked for a value that moves
    # over a whole song: a tween took the gaps between its values only)
    describe 'with times, as turn takes them' do
      let(:tween) { ->(code) { MB::Sound.module_eval(code, __FILE__, __LINE__) } }

      it 'counts bars and lengths from where it starts, and holds its first and last values' do
        gaps = take(tween.('tween([300, 3000, 800], [1.bar, 2.beats], curve: :linear)'), 6)
        ['tween(0 => 300, 1 => 3000, 6.beats => 800, curve: :linear)', 'tween({ 6.beats => 800, 0 => 300, 2.seconds => 3000 }, curve: :linear)'].each do |code|
          expect(take(tween.(code), 6)).to eq(gaps), code
        end
        late = take(tween.('tween(1 => 300, 2 => 3000, curve: [:linear])'), 6)
        expect(late[0...96000].to_a.uniq).to eq([300.0])
        expect(late[143999]).to be_within(0.5).of(1650)
        expect(late[192000..].to_a.uniq).to eq([3000.0])
        # (each step its own curve, the wait before the first none of them)
        expect(take(tween.('tween(1 => 0, 2 => 1, 3 => 0, curve: [:hold, :linear])'), 6)[96000..])
          .to eq(take(tween.('tween(0 => 0, 1 => 1, 2 => 0, curve: [:hold, :linear])'), 4))
        # (pitches in octaves, as ever)
        expect(take(tween.('tween(0 => 200.hz, 1 => 3200.hz, curve: :linear)'), 1)[-1]).to be_within(0.1).of(800)
      end

      it 'takes over: as the length of the whole' do
        expect(take(tween.('tween([300, 3000, 800], over: 2.bars)'), 5)).to eq(take(tween.('tween([300, 3000, 800], 1.bar)'), 5))
        expect(take(tween.('tween([300, 3000], over: 2)'), 5)).to eq(take(tween.('tween([300, 3000], 2.bars)'), 5))
        expect(take(tween.('tween([300, 3000], over: 1.second, loop: 2.seconds)'), 5)).to eq(take(tween.('tween([300, 3000], 2.beats, loop: 4.beats)'), 5))
      end

      it 'loops from its last time, on the value it began with' do
        expect(take(tween.('tween(0 => 0, 1 => 1, 2 => 0, loop: true)'), 9)).to eq(take(tween.('tween([0, 1], 1.bar, loop: 2.bars)'), 9))
        expect(take(tween.('tween(0 => 0, 1 => 1, 6.beats => 0, loop: true)'), 9)).to eq(take(tween.('tween([0, 1], [1.bar, 2.beats], loop: 6.beats)'), 9))
      end

      it 'has bar numbers where the timeline has them, wherever it is launched, at any buffer size' do
        code = 'tween(bar(2) => 300, bar(3) => 3000, bar(4) => 800, curve: :linear)'
        whole = take(tween.(code), 8)
        [[0, 300], [96000, 300], [143999, 1650], [191999, 3000], [239999, 1900], [287999, 800], [383999, 800]].each { |at, v| expect(whole[at]).to be_within(0.1).of(v), at.to_s }
        # (launched before, on, between, and after its times)
        [[0, 800], [48000, 367], [96000, 800], [130000, 64], [200000, 800], [300000, 800]].each do |pre, size|
          out = launched_tween(tween.(code), pre: pre, buffer_size: size, bars: 1)
          start = (pre.to_f / size).ceil * size
          stop = [out.length, whole.length].min
          diff = (out[start...stop] - whole[start...stop]).abs.max
          expect(diff).to be < 0.01, "launched at #{pre}: #{diff}"
        end
      end

      # (the review of carols-answers-1: a list of seconds starts at 0.seconds)
      it 'takes 0 in any unit' do
        want = take(tween.('tween(0 => 300.0, 1.bar => 900.0)'), 3)
        %w[0.0 0.seconds 0.ms 0.samples 0.bars 0.beats].each { |zero| expect(take(tween.("tween(#{zero} => 300.0, 2.seconds => 900.0)"), 3)).to eq(want), zero }
        expect { tween.('tween([1, 2], over: 0.seconds)') }.to raise_error(ArgumentError, /over 0/)
      end

      it 'follows seeks and meters, and a line typed again' do
        s = MB::Sound::Session.new(master_gain: 1, output: MB::Sound::NullOutput.new(channels: 1, sleep: false), transport: MB::Sound::Sequence::Transport.new(bpm: 120), channels: 1, buffer_size: 800, realtime: false, raise_errors: true)
        run = ->(line) { MB::Sound::Session.with_context(session: s) { MB::Sound.module_eval(line) } }
        heard = ->(bars) { SpecBuffers.join(Array.new((bars * 120).round) { s.process_buffer[0].dup }) }
        run.('bpm 120; bg :x, tween(bar(1) => 0, bar(9) => 0.8, curve: :linear), on: :now')
        heard.(1)
        run.('seek 5')
        heard.(0.25)
        expect(heard.(0.25)[-1]).to be_within(0.001).of(0.45)
        run.('bg :x, tween(bar(5) => 0.1, bar(7) => 0.5, curve: :linear), on: :now')
        heard.(0.25)
        expect(heard.(0.25)[-1]).to be_within(0.001).of(0.3)
        run.('seek 6')
        expect(heard.(0.5)[-1]).to be_within(0.001).of(0.4)
        run.('seek 9')
        expect(heard.(0.5)[-1]).to be_within(0.001).of(0.5)
        # (the meter map's bars: bar 13 is a half bar sooner)
        run.('seek 11; meter 1, 2')
        run.('bg :x, tween(bar(12) => 0, bar(14) => 0.8, curve: :linear), on: :now; seek 13')
        expect(heard.(0.125)[-1]).to be_within(0.005).of(0.5)
        expect(s.looping_players).to eq([]) # (it plays once)
      ensure
        s&.close
      end

      it 'prints and loads as typed' do
        {
          'tween(0 => 300.hz, 8.bars => 3000.hz, 10 => 800.hz)' => 'tween(0 => 300.hz, 8.bars => 3000.hz, 10 => 800.hz)',
          'tween({ bar(1) => 0.2, bar(9, beat: 3) => 1 }, curve: :linear)' => 'tween({ bar(1) => 0.2, bar(9, beat: 3) => 1 }, curve: :linear)',
          'tween([0, 1], over: 8.bars)' => 'tween([0, 1], over: 8.bars)',
        }.each do |code, text|
          t = tween.(code)
          expect(t.to_ruby).to eq(text)
          doc = MB::Sound::GraphIO.dump(110.hz.saw * t, name: 'tw')
          again = MB::Sound::GraphIO.load(doc)
          expect(MB::Sound::GraphIO.dump(again, name: 'tw')).to include(text)
          expect(take(again, 1)).to eq(take(110.hz.saw * tween.(code), 1))
        end
      end

      it 'says what it takes' do
        {
          'tween(0 => 1, bar(3) => 2)' => /all bar numbers .* or all lengths/,
          'tween(0 => 1, 1.bar => 2, 1 => 3)' => /times are the same/,
          'tween(bar(1) => 1, bar(2) => 1, loop: true)' => /plays once/,
          'tween([1, 2], 1.bar, over: 2.bars)' => /not both/,
          'tween([1, 2], 0 => 3)' => /not both/,
          'tween([1], over: 2.bars)' => /two or more/,
          'tween([1, 2], over: 0)' => /over 0/,
          'tween(-1 => 1, 2 => 3)' => /0 or more/,
          'tween(:a => 1)' => /unknown keyword: :a/,
          "tween('a' => 1)" => /times are bars/,
          'tween(0 => 1, 1 => 200.hz)' => /mix Pitches/,
          'tween' => /at least one value/,
        }.each { |code, message| expect { tween.(code) }.to raise_error(ArgumentError, message), code }
      end
    end

    # The maintainer, 2026-12-27: "Ideally both forms would be able to write both
    # smooth and jumping values."  What is written is what plays; loop: says when
    # it starts over (tween-loop-1).
    describe 'where it starts over (loop:)' do
      let(:tween) { ->(code) { MB::Sound.module_eval(code, __FILE__, __LINE__) } }
      # Its values at each quarter bar over +bars+.
      let(:at) { ->(code, bars = 6) { (0..(bars * 4)).map { |i| tween.(code).value_at(i / 4r) } } }

      it 'is at the last value with loop: true, a jump, in a list, times, and a drawn curve alike' do
        want = [0, 2.5, 5, 7.5, 10, 8, 6, 4] * 3 + [0]
        ['tween([0, 10, 2], 1.bar, curve: :linear, loop: true)', 'tween([0, 10, 2], over: 2.bars, curve: :linear, loop: true)', 'tween(0 => 0, 1 => 10, 2.bars => 2, curve: :linear, loop: true)',
         'tween(Curve[0 => 0, 1 => 10, 2 => 2], loop: true)', 'tween(Curve[0 => 0, 0.5 => 10, 1 => 2].fit, over: 2.bars, loop: true)'].each do |code|
          at.(code).zip(want) { |v, w| expect(v).to be_within(1e-6).of(w), code }
        end
        # (heard: no slope at the jump)
        out = take(tween.('tween([0, 1], 1.bar, curve: :linear, loop: true)'), 4)
        expect(out[95_998]).to be > 0.9999
        expect(out[95_999]).to eq(0)
      end

      it 'is after a length, the time left the way back to the first value, in the same way in all of them' do
        want = [0, 2.5, 5, 7.5, 10, 8, 6, 4, 2, 1.5, 1, 0.5] * 2 + [0]
        ['tween([0, 10, 2], 1.bar, curve: :linear, loop: 3.bars)', 'tween([0, 10, 2], 1.bar, curve: :linear, loop: 3)', 'tween([0, 10, 2], over: 2, curve: :linear, loop: 12.beats)',
         'tween(0 => 0, 1 => 10, 2.bars => 2, curve: :linear, loop: 3.bars)', 'tween(Curve[0 => 0, 1 => 10, 2 => 2], loop: 3.bars)', 'tween(Curve[0 => 0, 1.bar => 10, 2.bars => 2], loop: 3)',
         'tween(Curve[0 => 0, 0.5 => 10, 1 => 2].fit, over: 2.bars, loop: 3)'].each do |code|
          at.(code).zip(want) { |v, w| expect(v).to be_within(1e-6).of(w), code }
        end
      end

      it "goes back in the last point's shape, else the tween's curve:" do
        back = ->(code) { tween.(code).value_at(5/4r) }
        expect(back.('tween([0, 1], 1.bar, loop: 2)')).to be_within(1e-6).of(1 - MB::Sound::Curve[:smoothstep].(0.25))
        expect(back.('tween([0, 1], 1.bar, curve: [:linear, :fast], loop: 2)')).to be_within(1e-6).of(1 - MB::Sound::Curve[:fast].(0.25))
        expect(back.('tween(0 => 0, 1 => [1, :hold], loop: 2)')).to eq(1)
        expect(back.('tween(Curve[0 => 0, 1 => [1, :slow]], loop: 2)')).to be_within(1e-6).of(1 - MB::Sound::Curve[:slow].(0.25))
        expect(back.('tween(Curve[0 => 0, 1 => 1, curve: :sharp], loop: 2)')).to be_within(1e-6).of(1 - MB::Sound::Curve[:sharp].(0.25))
        # (smooth through the seam: the joint sees the first point after the last)
        t = tween.('tween(Curve[0 => 0.5, 0.5 => 1, 1.5 => 0, curve: :through], loop: 2)')
        slope = ->(a, b) { (t.value_at(b) - t.value_at(a)).to_f / (b - a) }
        expect(slope.(2 - 1/1000r, 2r)).to be_within(0.01).of(slope.(2r, 2 + 1/1000r))
      end

      it 'waits on the first value before its time, each time around' do
        ['tween(1 => 3, 2 => 10, curve: :linear, loop: 3)', 'tween(Curve[1 => 3, 2 => 10], loop: 3)'].each do |code|
          at.(code).zip([3, 3, 3, 3, 3, 4.75, 6.5, 8.25, 10, 8.25, 6.5, 4.75] * 2 + [3]) { |v, w| expect(v).to be_within(1e-6).of(w), code }
        end
      end

      it 'counts in seconds where all of it does, else in bars; on a clock, on that' do
        MB::Sound.bpm(97)
        out = ->(code) { take(tween.(code), 5) }
        want = out.('tween([0.0, 1.0, 0.0], [1.second, 2.seconds], curve: :linear, loop: true)')
        ['tween([0.0, 1.0], 1.second, curve: :linear, loop: 3.seconds)', 'tween(0 => 0.0, 1.second => 1.0, curve: :linear, loop: 3.seconds)', 'tween(Curve[0 => 0.0, 1.second => 1.0], loop: 3.seconds)'].each { |code| expect(out.(code)).to eq(want), code }
        MB::Sound.bpm(120)
        ['tween([0.0, 1.0], 1.second, curve: :linear, loop: 1.bar)', 'tween(Curve[0 => 0.0, 1.second => 1.0], loop: 1.bar)', 'tween(0 => 0.0, 1.second => 1.0, curve: :linear, loop: 1)'].each do |code|
          t = tween.(code)
          expect(t.unit).to eq(:whole_notes)
          expect((0..4).map { |i| t.value_at(i / 4r).round(6) }).to eq([0, 0.5, 1, 0.5, 0]), code
        end
        expect(out.('tween([0.0, 1.0], 1.bar, curve: :linear, loop: 4.bars).clocked(2.seconds)')).to eq(out.('tween([0.0, 1.0], 0.5.seconds, curve: :linear, loop: 2.seconds)'))
      ensure
        MB::Sound.bpm(120)
      end

      it 'says what to write where the loop is too short, or nothing' do
        {
          'tween([0, 1], 2.bars, loop: 1.bar)' => /loop: 1\.bar is shorter than what it plays, 2\.bars; write loop: true .* or 2\.bars and more/,
          'tween(0 => 0, 8 => 1, loop: 4)' => /loop: 4 is shorter than what it plays, 8\.bars/,
          'tween(Curve[0 => 0, 8.seconds => 1], loop: 4.seconds)' => /loop: 4\.seconds is shorter than what it plays, 8\.seconds/,
          'tween(Curve[0 => 0, 1 => 1].fit, over: 4.bars, loop: 2)' => /loop: 2 is shorter than what it plays, 4\.bars/,
          'tween([1, 2], loop: 0)' => /loop: is true .* over 0/,
          'tween([1, 2], loop: -2.bars)' => /loop: is true/,
          'tween([1, 2], loop: :yes)' => /loop: is true/,
          'tween([1, 2], loop: 200.hz)' => /loop: is true/,
          'tween([[1, :hold], 2], 1.bar)' => /curve: .* tween\(0 => \[1, :hold\], 1\.bar => /,
        }.each { |code, message| expect { tween.(code) }.to raise_error(ArgumentError, message), code }
        # (a loop as long as what it plays, though a curve's x are Floats)
        expect(tween.('tween(Curve[0 => 0, (2/3r).bars => 1], loop: (2/3r).bars)').curve.points.length).to eq(2)
      end

      it 'plays one value as it is' do
        expect(tween.('tween([0.4], 1.beat, loop: true)').sample(800).to_a.uniq).to eq([0.4000000059604645])
        expect { tween.('tween([1, 2], 2.3.bars, loop: 1.bar)') }.to raise_error(ArgumentError, /2\.3\.bars/)
        expect { tween.('tween(Curve[0 => 0, 0.3 => 2], loop: 0.1)') }.to raise_error(ArgumentError, /0\.3\.bars/)
      end

      # (the review: a set with such a line couldn't be saved after a `tempo`)
      it 'starts over as written, and says so, where only the tempo or the meter makes the loop too short' do
        { 'tween([0.0, 1.0], 1.second, curve: :linear, loop: 2.beats)' => 'bpm 180', 'tween(0 => 0.0, 1.second => 1.0, curve: :linear, loop: 2.beats)' => 'bpm 180',
          'tween(Curve[0 => 0.0, 1.second => 1.0], loop: 2.beats)' => 'bpm 180', 'tween([0.0, 1.0], 4.beats, curve: :linear, loop: 1)' => 'meter 3, 4' }.each do |code, line|
          expect { tween.(code) }.not_to output.to_stderr
          tween.(line)
          t = nil
          expect { t = tween.(code) }.to output(/shorter than what it plays at this tempo and meter/).to_stderr
          loop = line.start_with?('bpm') ? 1/2r : 3/4r
          top = line.start_with?('bpm') ? 2/3r : 3/4r
          expect(t.value_at(loop / 2)).to be_within(1e-6).of(top / 2), code
          expect(t.value_at(loop - 1/1000r)).to be_within(0.002).of(top), code
          expect(t.value_at(loop)).to be_within(1e-6).of(0), code
          tween.('bpm 120; meter 4, 4')
        end
      ensure
        tween.('bpm 120; meter 4, 4')
      end

      it 'leaves the curve it was given as it was' do
        c = MB::Sound::Curve[0 => 0, 1 => 1]
        MB::Sound.tween(c, loop: 4)
        expect(c.domain).to eq(0.0..1.0)
        expect(c.to_ruby).to eq('Curve[0 => 0, 1 => 1]')
      end
    end

    describe 'a jump on the way (4.bars.before), and shapes beside values with times' do
      let(:tween) { ->(code) { MB::Sound.module_eval(code, __FILE__, __LINE__) } }

      it 'arrives at one value and goes on from the other, with no slope, in times and in a curve' do
        ['tween(0 => 200.hz, 1.bar.before => 5000.hz, 1.bar => 200.hz, 2.bars => 900.hz, curve: :linear)', 'tween(0 => 200.hz, 1 => [5000.hz, 200.hz], 2.bars => 900.hz, curve: :linear)',
         'tween(1.bar => 200.hz, 2.bars => 900.hz, 1.bar.before => 5000.hz, 0 => 200.hz, curve: :linear)', 'tween(Curve[0 => 200.hz, 1.bar.before => 5000.hz, 1.bar => 200.hz, 2.bars => 900.hz])',
         'tween(0 => 200.hz, 2.seconds.before => 5000.hz, 2.seconds => 200.hz, 4.seconds => 900.hz, curve: :linear)', 'tween(0 => 200.hz, 96000.samples.before => 5000.hz, 2.seconds => 200.hz, 4.seconds => 900.hz, curve: :linear)'].each do |code|
          out = take(tween.(code), 5)
          expect(out[95_998]).to be_within(0.2).of(5000), code
          expect(out[95_999]).to be_within(1e-3).of(200), code
          expect(out[143_999]).to be_within(0.1).of(Math.sqrt(200 * 900)), code
        end
      end

      # (the review: the value before it was never heard)
      it 'holds the value it arrives at until a jump at its first point, and comes back to it' do
        at = ->(code, *x) { x.map { |v| tween.(code).value_at(v).round(6) } }
        ['tween(1.bar.before => 0.8, 1.bar => 0.2)', 'tween(1 => [0.8, 0.2])', 'tween(Curve[1.bar.before => 0.8, 1.bar => 0.2])', 'tween(Curve[1 => [0.8, 0.2]])'].each do |code|
          expect(at.(code, 0, 1/2r, 999/1000r, 1, 5)).to eq([0.8, 0.8, 0.8, 0.2, 0.2]), code
          expect(at.(code.sub(/\)\z/, ', loop: 2)'), 0, 1/2r, 999/1000r, 1, 3/2r, 2, 5/2r)).to eq([0.8, 0.8, 0.8, 0.2, 0.5, 0.8, 0.8]), code
        end
        expect(at.('tween(bar(3) => [0.8, 0.2], bar(5) => 0.6, curve: :linear)', 0, 1, 2, 3)).to eq([0.8, 0.8, 0.2, 0.4])
      end

      it 'is a point by itself where nothing is there, and an end to jump back from' do
        expect(tween.('tween(0 => 0, 1.bar.before => 1, 2 => 0, curve: :linear)').curve).to eq(tween.('tween(0 => 0, 1.bar => 1, 2 => 0, curve: :linear)').curve)
        expect(tween.('tween(0 => 0, 1.bar.before => 1, loop: true)').curve).to eq(tween.('tween(0 => 0, 1.bar => 1, loop: true)').curve)
      end

      it 'takes the shape of the way from a value, as a drawn curve does' do
        t = tween.('tween(0 => [5000.hz, :hold], 1 => 200.hz, 2 => [900.hz, 100.hz, :linear], 3 => 400.hz)')
        expect([0, 1/2r, 1, 2, 5/2r].map { |x| t.value_at(x).round(3) }).to eq([5000, 5000, 200, 100, 200])
        expect(t.value_at(5/4r)).to be_within(1e-3).of(200 * 4.5**MB::Sound::Curve[:smoothstep].(0.25)) # (no shape of its own: curve:'s)
        a = tween.('tween(0 => [0, :through], 1 => [1, :through], 2 => [0.5, :through], loop: 3)')
        b = tween.('tween(Curve[0 => 0, 1 => 1, 2 => 0.5, curve: :through], loop: 3)')
        (0..24).each { |i| expect(a.value_at(i / 8r)).to be_within(1e-9).of(b.value_at(i / 8r)) }
      end

      it 'prints, saves, and loads as typed' do
        ['tween(0 => 200.hz, 4.bars.before => 5000.hz, 4.bars => [200.hz, :hold], 8.bars => 900.hz, loop: 10.bars)', 'tween(0 => 0.2, 250.ms.before => 1, 250.ms => 0.4, 1.seconds => 0)',
         'tween(Curve[0 => 0.2, 1.beat.before => 1, 1.beat => 0.4, 1.bar => 0], loop: 2.bars)', 'tween([0.2, 1], 1.beat, loop: 3.beats)', 'tween([0.2, 1], 1.beat, loop: true)'].each do |code|
          t = tween.(code)
          expect(t.to_ruby).to eq(code)
          doc = MB::Sound::GraphIO.dump(110.hz.saw * t, name: 'tw')
          expect(doc).to include(code)
          again = MB::Sound::GraphIO.load(doc)
          expect(MB::Sound::GraphIO.dump(again, name: 'tw').sub(/saved: "[^"]*"/, '')).to eq(doc.sub(/saved: "[^"]*"/, ''))
          expect(take(again, 3)).to eq(take(110.hz.saw * tween.(code), 3))
        end
      end
    end

    describe 'one-shot by default (fixes-21)' do
      it 'plays once and holds its last value' do
        out = take(MB::Sound.tween([300.0, 3000.0], 1.bar, curve: :linear), 6) # a bar is 2 s
        expect(out[47999]).to be_within(0.5).of(1650)
        expect(out[96000..].to_a.uniq).to eq([3000.0])
        expect(take(MB::Sound.tween([300.0, 3000.0], 1.bar, curve: :linear, loop: false), 6)).to eq(out)
        looped = take(MB::Sound.tween([300.0, 3000.0], 1.bar, curve: :linear, loop: 2.bars), 6)
        expect(looped[144000]).to be_within(0.5).of(1650) # on its way back down
      end

      it 'starts at its first keyframe when launched mid-timeline, without align:' do
        out = launched_tween(MB::Sound.tween([200.0, 1000.0], 1.bar, curve: :linear), pre: 100000, buffer_size: 800, bars: 2)
        start = out.to_a.index { |v| v != 0 }
        expect(out[start]).to be_within(0.1).of(200)
        expect(out[start + 47999]).to be_within(0.1).of(600)
        expect(out[start + 95999]).to be_within(0.1).of(1000)
        expect(out[(start + 96000)..].to_a.uniq).to eq([1000.0])
      end

      it 'prints loop: true for looping tweens and nothing for one-shots' do
        expect(MB::Sound.tween([0, 1], 1.bar).to_ruby).to eq('tween([0, 1], 1.bar)')
        expect(MB::Sound.tween([0, 1], 1.bar, loop: 2.bars).to_ruby).to eq('tween([0, 1], 1.bar, loop: 2.bars)')
      end

      it 'loads documents older than format 17 with loop: true where they gave no loop:, saving it back' do
        graph = MB::Sound.module_eval('110.hz.saw.filter(:lowpass, cutoff: tween([300.hz, 3000.hz], 1.beat), quality: 2)', __FILE__, __LINE__)
        doc = MB::Sound::GraphIO.dump(graph, name: 'tw')
        expect(doc).to match(/^graph #{MB::Sound::GraphIO::FORMAT}\b/)
        expect(doc).to include('tween([300.hz, 3000.hz], 1.beat)')

        old = doc.sub(/^graph \d+\b/, 'graph 16')
        loaded = MB::Sound::GraphIO.load(old)
        looped = MB::Sound.module_eval('110.hz.saw.filter(:lowpass, cutoff: tween([300.hz, 3000.hz], 1.beat, loop: true), quality: 2)', __FILE__, __LINE__)
        expect(RecipeHelpers.max_diff(RecipeHelpers.render(loaded, buffers: 300), RecipeHelpers.render(looped, buffers: 300))).to eq(0)
        expect(MB::Sound::GraphIO.dump(loaded, name: 'tw')).to include('tween([300.hz, 3000.hz], 1.beat, loop: true)')
        # an explicit loop: false stays, and new documents' tweens play once
        expect(MB::Sound::GraphIO.dump(MB::Sound::GraphIO.load(old.sub('1.beat)', '1.beat, loop: false)')), name: 'tw')).to include('loop: false')
        once = MB::Sound::GraphIO.load(doc)
        expect(RecipeHelpers.max_diff(RecipeHelpers.render(once, buffers: 300), RecipeHelpers.render(graph, buffers: 300))).to eq(0)
        expect(RecipeHelpers.max_diff(RecipeHelpers.render(once, buffers: 300), RecipeHelpers.render(looped, buffers: 300))).to be > 0.1
      end

      it 'upgrades library format 1 text: tweens without loop: gain loop: true' do
        fl = MB::Sound::Library::FileLoader
        text = "library 1\ninstrument :x do |midi|\n  midi.synth { |v| v.hz.saw.lp4(tween([200.hz, 900.hz], 1.beat)) * tween([0, 1], 1.bar, loop: false) * tween([1, 0]) }\nend\n"
        expect(fl.version_of(text)).to eq(1)
        expect(fl.version_of("# a comment\n\nlibrary 2\n")).to eq(2)
        expect(fl.version_of("clip :a, seq(C4)\n")).to eq(MB::Sound::Library::FORMAT)
        up = fl.upgrade(text, 1)
        expect(up).to start_with("library #{MB::Sound::Library::FORMAT}\n")
        expect(up).to include('tween([200.hz, 900.hz], 1.beat, loop: true)', 'tween([0, 1], 1.bar, loop: false)', 'tween([1, 0], loop: true)')
        expect(fl.upgrade(up, MB::Sound::Library::FORMAT)).to equal(up)
      end
    end

    it 'tweens from its first keyframe when its graph launches in a Session (not from the end)' do
      # A Session launch is a content jump onto the first keyframe's note;
      # the glide used to take it as a chased note and jump to its target
      # (2026-10-11: night_bus_flow's riser was a constant hiss)
      session = MB::Sound::Session.new(master_gain: 1, output: MB::Sound::NullOutput.new(channels: 1, sleep: false), transport: MB::Sound::Sequence::Transport.new(bpm: 120), channels: 1, buffer_size: 800, realtime: false, raise_errors: true)
      out = []
      MB::Sound::Session.with_context(session: session) {
        MB::Sound.bg(:z, 0.constant)
        30.times { out << session.process_buffer[0].dup } # launch later than the timeline's start
        MB::Sound.bg(:t, MB::Sound.tween([0.0, 1.0], 1.bar, loop: false), on: :now)
        150.times { out << session.process_buffer[0].dup }
      }
      session.close
      data = SpecBuffers.join(out)[24000..]
      expect(data[0]).to be < 0.001
      expect(data[24000]).to be_within(0.01).of(0.156) # smoothstep at 1/4 of the bar
      expect(data[48000]).to be_within(0.01).of(0.5)
      expect(data[96000]).to be_within(1e-6).of(1)
    end

    [800, 367, 128].each do |bs|
      it "follows the timeline when a looping tween launches partway through it (#{bs}-frame buffers)" do
        # Mid-timeline launches used to hold the first keyframe for the
        # launch bar (arrange-3, 2026-10-11): the chase at the second
        # step glided from the first keyframe into it
        out = launched_tween(MB::Sound.tween([200.0, 1000.0], 1.bar, curve: :linear, loop: 2.bars), pre: 0, buffer_size: bs, bars: 1)
        expect(out[48000]).to be_within(0.1).of(600)

        # Launched on bar 2 (the loop's second step): 1000 -> 200
        out = launched_tween(MB::Sound.tween([200.0, 1000.0], 1.bar, curve: :linear, loop: 2.bars), pre: 96001, buffer_size: bs, bars: 3)
        start = out.to_a.index { |v| v != 0 }
        expect(start).to be > 96000
        expect(start).to be <= 96000 + bs
        # Partway into bar 2 at its own position on the timeline
        frac = (start - 96000 + 1) / 96000.0
        expect(out[start]).to be_within(0.1).of(1000 - 800 * frac)
        expect(out[144000]).to be_within(0.1).of(600) # mid bar 2: halfway down
        expect(out[192000]).to be_within(0.1).of(200) # bar 3: the first keyframe
        expect(out[240000]).to be_within(0.1).of(600) # and up again
      end
    end

    [800, 367].each do |bs|
      it "resumes a tween that doesn't loop where a seek lands in its first step, or back on its start (#{bs}-frame buffers)" do
        # fix-bus-tween-1: the chase into the first step of a one-shot
        # tween had no previous keyframe, so it jumped to the step's
        # target (1.0 here) and held it; a bus waking mid-tween did the same
        tw = -> { MB::Sound.tween([0.0, 1.0, 0.5], [3.n1, 1.n1], loop: false, curve: [:linear, :fast]) }
        ref = take(tw.call, 9)
        [9/4r, 0r, 7/2r].each do |target|
          session = MB::Sound::Session.new(master_gain: 1, output: MB::Sound::NullOutput.new(channels: 1, sleep: false), transport: MB::Sound::Sequence::Transport.new(bpm: 120), channels: 1, buffer_size: bs, realtime: false, raise_errors: true)
          out = []
          MB::Sound::Session.with_context(session: session) {
            MB::Sound.bg(:t, tw.call)
            out << session.process_buffer[0].dup while out.sum(&:length) < 120000
            session.seek(MB::Sound::Sequence::Duration.new(target))
            out << session.process_buffer[0].dup while out.sum(&:length) < 120000 + 96000 * 2
          }
          session.close
          data = SpecBuffers.join(out).cast_to(Numo::DFloat)
          seeked = (120000 / bs.to_f).ceil * bs # (the seek lands on the next buffer's start)
          at = (target * 96000).to_i
          expect((data[seeked...(seeked + 96000)] - ref[at...(at + 96000)]).abs.max).to be < 1e-5, "seek to #{target}"
        end
      end
    end

    it 'starts at its first keyframe wherever it launches with align: :launch' do
      out = launched_tween(MB::Sound.tween([200.0, 1000.0], 1.bar, curve: :linear, align: :launch, loop: 2.bars), pre: 100000, buffer_size: 800, bars: 2)
      start = out.to_a.index { |v| v != 0 }
      expect(out[start]).to be_within(0.1).of(200)
      expect(out[start + 47999]).to be_within(0.1).of(600)
      expect(out[start + 95999]).to be_within(0.1).of(1000)
    end

    it 'resumes a step partway when launched mid-step (Elastic curve, uneven steps)' do
      tw = -> { MB::Sound.tween([0.0, 1.0, 0.5], [1.bar, 2.beats, 2.beats], curve: :elastic, loop: 2.bars) }
      ref = take(tw.call, 8) # 2 cycles from the timeline start
      [800, 128].each do |bs|
        out = launched_tween(tw.call, pre: 120000, buffer_size: bs, bars: 2)
        start = out.to_a.index { |v| v != 0 }
        expect(start).to be_within(bs).of(120000)
        expect((out[start...(start + 96000)] - ref[start...(start + 96000)]).abs.max).to be < 1e-4
      end
    end

    it 'treats values as keyframes: each value at its step start, tweening to the next' do
      out = take(MB::Sound.tween([0, 1, 0.3], 1.bar, curve: :elastic, loop: false), 8) # a bar is 2 s
      c = MB::Sound::Curve[:elastic]
      t = (Numo::DFloat.new(96000).seq + 1) / 96000.0
      expect(out[0]).to be_within(1e-6).of(c.lookup(Numo::DFloat[1 / 96000.0])[0])
      expect((out[0...96000] - c.lookup(t.dup)).abs.max).to be < 1e-6 # 0 -> 1 during bar 1
      expect(out[0...96000].max).to be > 1.2
      expect(out[96000]).to be_within(1e-6).of(1 + (0.3 - 1) * c.lookup(Numo::DFloat[1 / 96000.0])[0]) # 1 -> 0.3 during bar 2
      expect(out[192000..].to_a.uniq).to eq([0.30000001192092896]) # holds the last value
    end

    it 'loops back to the first value over the last step' do
      out = take(MB::Sound.tween([300, 3000, 800], 1.bar, curve: :linear, loop: 3.bars), 8)
      expect([0, 1, 2, 3, 4, 5, 6, 7].map { |i| out[i * 48000].round(1) }).to eq([300, 1650, 3000, 1900, 800, 550, 300, 1650])
    end

    it 'takes its length per step, as its docs say: [100.hz, 5000.hz, 100.hz] over 2.bars is back down after 4 bars, loops after 6' do
      out = take(MB::Sound.tween([100.hz, 5000.hz, 100.hz], 2.bars, curve: :linear, loop: 6.bars), 14) # 2 bars = 4 s
      at = ->(bars) { out[(bars * 2 * 48000).round] }
      expect(at.(0)).to be_within(0.5).of(100)
      expect(at.(2)).to be_within(1).of(5000)
      expect(at.(4)).to be_within(0.5).of(100)
      expect(at.(5)).to be_within(0.5).of(100) # the loop's last step: 100 back to 100
      expect(at.(6.5)).to be_within(1).of(100 * 50**0.25) # up again, in octaves
    end

    it 'holds a repeated value for its step' do
      out = take(MB::Sound.tween([0, 1, 1, 0], 1.bar, curve: :linear, loop: false), 8)
      expect(out[96000...192000].to_a.uniq).to eq([1.0])
    end

    it 'steps with per-step lengths and :steps' do
      out = take(MB::Sound.tween([0, 12, 12], [2.beats, 1.bar], curve: :steps, cycles: 4, loop: false), 2)
      first = out[0...48000].to_a.each_slice(12000).map(&:uniq)
      expect(first).to eq([[3.0], [6.0], [9.0], [12.0]])
    end

    it 'takes a fixed time, then holds' do
      out = take(MB::Sound.tween([0, 10], 1.bar, time: 1.beat, curve: :back, loop: false), 2)
      expect(out[24000 - 1]).to be_within(1e-4).of(10)
      expect(out[12000...24000].max).to be > 10.5
      expect(out[24000..].to_a.uniq).to eq([10.0])
    end

    it 'follows tempo changes in Duration times' do
      node = MB::Sound.tween([0, 1], 1.bar, curve: :linear)
      MB::Sound.bpm(240)
      out = take(node, 1.5)
      expect(out[24000 - 1]).to be_within(1e-4).of(0.5)
    ensure
      MB::Sound.bpm(120)
    end

    it 'tweens Pitches in octaves (in Hz), keeping overshoots positive' do
      out = take(MB::Sound.tween([3400.hz, 700.hz], 1.bar, curve: :elastic, overshoot: 0.35, loop: false), 4)
      e = MB::Sound::Curve[:elastic, overshoot: 0.35]
      expect(out[47999]).to be_within(1).of(3400 * (700 / 3400.0)**e.(0.5))
      expect(out.min).to be > 0
      expect(out.min).to be_within(10).of(700 * (700 / 3400.0)**0.35)
      expect(out[-1]).to be_within(0.01).of(700)

      lin = take(MB::Sound.tween([300.hz, 900.hz], 1.bar, curve: :linear, log: false, loop: false), 1)
      expect(lin[47999]).to be_within(0.1).of(600)
      expect(take(MB::Sound.tween([300, 1200], 1.bar, curve: :linear, log: true, loop: false), 1)[47999]).to be_within(0.1).of(600)
    end

    it 'rejects mixed Pitches and numbers, other values, and non-positive log values' do
      expect { MB::Sound.tween([MB::Sound::C4, 1]) }.to raise_error(ArgumentError, /mix/)
      expect { MB::Sound.tween([:a, 1]) }.to raise_error(ArgumentError, /numbers or Pitches/)
      expect { MB::Sound.tween([0, 1], log: true) }.to raise_error(ArgumentError, /positive/)
    end
  end

  describe 'Clip#tween' do
    it 'tweens over uneven steps by default' do
      ev = MB::Sound::Sequence::Event
      clip = MB::Sound::Sequence::Clip.new([
        ev.new(start: 0r, length: 1/4r, value: 0, velocity: 1), ev.new(start: 1/4r, length: 1/2r, value: 8, velocity: 1),
        ev.new(start: 3/4r, length: 1/4r, value: 4, velocity: 1),
      ], loop: true) # 0.5 s, 1 s, 0.5 s
      out = take(clip.tween(curve: :linear), 2.5)
      expect(out[11999]).to be_within(1e-3).of(4) # halfway from 0 to 8 in 0.5 s
      expect(out[24000 + 23999]).to be_within(1e-3).of(6) # halfway from 8 to 4 in 1 s
      expect(out[72000 + 11999]).to be_within(1e-3).of(2) # halfway from 4 back to 0
      expect(out[96000]).to be_within(1e-2).of(0)
    end

    it 'tweens the note numbers of a seq of Notes (in semitones)' do
      out = take(MB::Sound.seq(MB::Sound::A3, MB::Sound::A4).n2.tween(curve: :linear), 1)
      expect(out[23999]).to be_within(0.01).of(63)
    end
  end

  describe 'a curve per step (curve: [...], tween-curves-1)' do
    # +seconds+ of +node+ in buffers of +size+.
    def take_in(node, seconds, size)
      n = (seconds * 48000).round
      SpecBuffers.join(((n + size - 1) / size).times.map { node.sample(size).dup }).cast_to(Numo::DFloat)[0...n]
    end

    # What a looping tween of +values+ over +steps+ (samples) with +curves+
    # (one per step, cycling like the steps) plays for +n+ samples: step i
    # at its k-th sample is a + (b - a) * curve((k + 1) / L), as
    # Notes::Glide fills it (Curve#lookup; float32 output).
    def expected(values, steps, curves, n)
      out = []
      i = 0
      while out.length < n
        st = i % values.length
        len = steps[st % steps.length]
        a = values[st]
        b = values[(st + 1) % values.length]
        t = (Numo::DFloat.new(len).seq + 1) / len
        shaped = MB::Sound::Curve[curves[st % curves.length]].lookup(t)
        out.concat(Numo::SFloat.cast(shaped * (b - a) + a).to_a)
        i += 1
      end
      Numo::DFloat.cast(out[0...n])
    end

    let(:values) { [0.0, 1.0, 0.5, 0.8, 0.2] }
    # (shorter than the five steps: they cycle, :fast again for step 4, ...)
    let(:curves) { [:fast, :hold, :sharp] }
    let(:tw) { -> { MB::Sound.tween(values, [1.beat, 2.beats], curve: curves, loop: 7.beats) } }

    it 'tweens each step along its own curve, cycling the list like the step lengths' do
      out = take(tw.call, 7) # 7 beats a loop (1 2 1 2 1), 2 loops
      ref = expected(values, [24000, 48000], curves, out.length)
      expect((out - ref).abs.max).to be < 1e-7

      # :hold keeps its step's first value, then lands on the next on the
      # step's last sample, like every curve
      expect(out[24000...71999].to_a.uniq).to eq([1.0])
      expect(out[71999]).to eq(0.5)
      # The second loop starts again at the first curve and length
      expect((out[168000...192000] - ref[0...24000]).abs.max).to be < 1e-7
    end

    it 'plays the same at any buffer size' do
      ref = take_in(tw.call, 4, 800)
      [367, 64, 1].each do |bs|
        seconds = bs == 1 ? 0.6 : 4
        expect(take_in(tw.call, seconds, bs)).to eq(ref[0...(seconds * 48000).round])
      end
    end

    it 'plays a list of one curve, or the same curve repeated, bit for bit like the curve alone' do
      one = take(MB::Sound.tween([0.0, 1.0, 0.3], [1.beat, 2.beats], curve: :elastic, overshoot: 0.3, loop: 4.beats), 2)
      expect(take(MB::Sound.tween([0.0, 1.0, 0.3], [1.beat, 2.beats], curve: [:elastic], overshoot: 0.3, loop: 4.beats), 2)).to eq(one)
      twice = [:elastic, MB::Sound::Curve[:elastic, overshoot: 0.3]]
      expect(take(MB::Sound.tween([0.0, 1.0, 0.3], [1.beat, 2.beats], curve: twice, overshoot: 0.3, loop: 4.beats), 2)).to eq(one)
    end

    [800, *SlowTier.slow_tier([367, 128])].each do |bs|
      it "resumes the launched step's own curve when launched partway through it (#{bs}-frame buffers)" do
        ref = take(tw.call, 14)
        # mid-step 2 (:hold), mid-step 3 (:sharp), and on step 4's start
        [50000, 85000, 120000].each do |pre|
          out = launched_tween(tw.call, pre: pre, buffer_size: bs, bars: 2)
          start = out.to_a.index { |v| v != 0 }
          expect(start).to be_within(bs).of(pre)
          expect((out[start...(start + 96000)] - ref[start...(start + 96000)]).abs.max).to be < 1e-6
        end
      end
    end

    it 'starts at its first keyframe and curve with align: :launch' do
      out = launched_tween(MB::Sound.tween(values, [1.beat, 2.beats], curve: curves, align: :launch, loop: 7.beats), pre: 100000, buffer_size: 800, bars: 2)
      start = out.to_a.index { |v| v != 0 }
      ref = expected(values, [24000, 48000], curves, 96000)
      expect((out[start...(start + 96000)] - ref).abs.max).to be < 1e-7
    end

    it 'lands on the right value and curve after a seek into a step' do
      session = MB::Sound::Session.new(master_gain: 1, output: MB::Sound::NullOutput.new(channels: 1, sleep: false), transport: MB::Sound::Sequence::Transport.new(bpm: 120), channels: 1, buffer_size: 800, realtime: false, raise_errors: true)
      out = []
      MB::Sound::Session.with_context(session: session) {
        MB::Sound.bg(:t, tw.call)
        60.times { out << session.process_buffer[0].dup } # 48000 frames
        session.seek(MB::Sound::Sequence::Duration.new(11/8r)) # 5.5 beats: mid-step 4 (:fast, 0.8 -> 0.2)
        120.times { out << session.process_buffer[0].dup }
      }
      session.close
      data = SpecBuffers.join(out).cast_to(Numo::DFloat)
      ref = take(tw.call, 5)
      expect((data[48000...144000] - ref[132000...228000]).abs.max).to be < 1e-6
    end

    it 'matches the .acd study oracle on a mixed-curve breakpoint list (ACID envelope segments)' do
      # Ported from research-acd-format-linux's
      # research/acd-format/acd/audio_render_oracle.rb envelope_values: a
      # segment from point a to point b plays a + (b - a) * curve(x),
      # x = (s - a.time) / (b.time - a.time), with the curve of a's code
      # (acd/midi.rb CURVES; 0 holds a's value); before the first point the
      # first value, after the last the last.  (The oracle evaluates that
      # every 64 samples and interpolates; here it is per sample.)
      acid = {
        0 => ->(_x) { 0.0 }, 1 => ->(x) { x }, 2 => ->(x) { 1 - (1 - x)**2 }, -2 => ->(x) { x * x },
        4 => ->(x) { x * x * (3 - 2 * x) }, -4 => ->(x) { 0.5 + 4 * (x - 0.5)**3 },
      }
      names = { 0 => :hold, 1 => :linear, 2 => :fast, -2 => :slow, 4 => :smooth, -4 => :sharp }
      beats = [0, 1, 3, 7/2r, 5, 6, 8]
      vals = [0.2, 1.0, 0.5, 0.9, 0.1, 0.6, 0.3]
      codes = [2, 0, -4, -2, 4, 1, 1]
      pts = beats.zip(vals, codes).map { |b, v, c| [(b * 24000).to_i, v, c] }
      oracle = ->(s) {
        i = pts.rindex { |p| p[0] <= s }
        next pts.first[1] if i.nil?
        next pts[i][1] if i == pts.length - 1

        a, b = pts[i], pts[i + 1]
        a[1] + (b[1] - a[1]) * acid.fetch(a[2]).((s - a[0]).to_f / (b[0] - a[0]))
      }

      steps = beats.each_cons(2).map { |a, b| MB::Sound::Sequence::Duration.new((b - a) / 4r) }
      out = take(MB::Sound.tween(vals, steps, curve: codes[0...-1].map(&names), loop: false), 4.5)
      now = Numo::DFloat.cast((0...out.length).map { |s| oracle.(s) })
      ahead = Numo::DFloat.cast((0...out.length).map { |s| oracle.(s + 1) })

      # A glide's k-th sample is at x = (k + 1) / L (it lands on b on the
      # step's last sample), so the tween is the oracle one sample ahead,
      # within float32 rounding (3e-8 measured)
      expect((out - ahead).abs.max).to be < 1e-7
      # Without the one-sample lead: within a sample's slope (1e-4
      # measured), except on a :hold step's last sample, where the tween
      # has already jumped to the next value
      hold_end = pts[2][0] - 1
      expect(out[hold_end]).to be_within(1e-7).of(0.5)
      expect(now[hold_end]).to eq(1.0)
      diff = (out - now).abs
      diff[hold_end] = 0
      expect(diff.max).to be < 2e-4
    end

    it 'takes overshoot: and cycles: for every name in the list, Curves and beziers as they are' do
      list = [:elastic, MB::Sound::Curve[:back, overshoot: 0.2], [0.25, 0.1, 0.25, 1.0], MB::Sound::Curve.db(-20)]
      out = take(MB::Sound.tween([0.0, 1.0, 0.0, 1.0], 1.beat, curve: list, overshoot: 0.4, cycles: 2, loop: 4.beats), 2)
      ref = expected([0.0, 1.0, 0.0, 1.0], [24000], [MB::Sound::Curve[:elastic, overshoot: 0.4, cycles: 2], *list[1..]], out.length)
      expect((out - ref).abs.max).to be < 1e-7

      expect { MB::Sound.tween([0, 1], curve: [:elastic, :linear], overshoot: 0.4) }.to raise_error(ArgumentError, /linear curve takes no options/)
      expect { MB::Sound.tween([0, 1], curve: [MB::Sound::Curve[:elastic], MB::Sound::Curve[:linear]], cycles: 2) }.to raise_error(ArgumentError, /need curve names/)
      expect { MB::Sound.tween([0, 1], curve: [:fast, [:slow, :hold]]) }.to raise_error(ArgumentError, /can't hold another list/)
      expect { MB::Sound.tween([0, 1], curve: [:fast, :wobble]) }.to raise_error(ArgumentError, /Unknown curve :wobble/)
      # An Array of numbers alone is still one bezier
      bez = take(MB::Sound.tween([0.0, 1.0], 1.beat, curve: [0.25, 0.1, 0.25, 1.0], loop: 2.beats), 1)
      expect(bez).to eq(take(MB::Sound.tween([0.0, 1.0], 1.beat, curve: :ease, loop: 2.beats), 1))
      expect { MB::Sound::Curve.from([:fast, :slow]) }.to raise_error(ArgumentError, /one curve per step/)
    end

    it 'tweens Clip values with a curve per event (Clip#tween), Pitches in octaves' do
      out = take(MB::Sound.seq(0, 12, 12, 7).n4.loop.tween(curve: [:slow, :hold, :fast]), 2)
      ref = expected([0.0, 12.0, 12.0, 7.0], [24000], [:slow, :hold, :fast], out.length)
      expect((out - ref).abs.max).to be < 1e-5

      hz = take(MB::Sound.tween([200.hz, 800.hz], 1.beat, curve: [:linear, :hold], loop: 2.beats), 1)
      expect(hz[11999]).to be_within(0.01).of(400) # halfway up in octaves
      expect(hz[24000...47999].to_a.uniq.length).to eq(1) # then holds 800 Hz
      expect(hz[30000]).to be_within(0.01).of(800)
    end

    it 'saves and loads in graph documents and prints as Ruby' do
      code = 'tween([300.hz, 3000.hz, 800.hz], [1.beat, 2.beats], curve: [:fast, Curve[:elastic, overshoot: 0.4], [0.25, 0.1, 0.25, 1.0], Curve.db(-20), :hold])'
      graph = MB::Sound.module_eval("110.hz.saw.filter(:lowpass, cutoff: #{code}, quality: 2)", __FILE__, __LINE__)
      doc = MB::Sound::GraphIO.dump(graph, name: 'tw')
      expect(doc).to include('curve: [:fast, Curve[:elastic, overshoot: 0.4, cycles: 3.0], [0.25, 0.1, 0.25, 1.0], Curve[-20.0], :hold]')
      loaded = MB::Sound::GraphIO.load(doc)
      expect(RecipeHelpers.max_diff(RecipeHelpers.render(graph, buffers: 300), RecipeHelpers.render(loaded, buffers: 300))).to eq(0)
      expect(MB::Sound::GraphIO.dump(loaded, name: 'tw').sub(/saved: "[^"]*"/, '')).to eq(doc.sub(/saved: "[^"]*"/, ''))

      expect(MB::Sound.tween([0, 1], 1.bar, curve: [:fast, :slow]).to_ruby).to eq('tween([0, 1], 1.bar, curve: [:fast, :slow])')
    end
  end

  describe 'GraphNode#smooth with a curve' do
    it 'draws each change along the curve' do
      out = take(MB::Sound.seq(0, 1).n2.loop.number.smooth(0.1, curve: :bounce), 1.2)
      c = MB::Sound::Curve[:bounce]
      t = (Numo::DFloat.new(4800).seq + 1) / 4800.0
      expect((out[48000...52800] - c.map(t)).abs.max).to be < 1e-6
      expect(out[52800..].to_a.uniq).to eq([1.0])
    end
  end

  describe 'TimelineInterpolator' do
    it 'blends keyframes with any curve' do
      ti = MB::Sound::TimelineInterpolator.new([{ time: 0, data: [0], blend: :elastic }, { time: 1, data: [2] }])
      expect(ti.value(0.3)[0]).to be_within(1e-12).of(2 * MB::Sound::Curve[:elastic].(0.3))
      expect { MB::Sound::TimelineInterpolator.new([{ time: 0, data: [0], blend: :wobble }]) }.to raise_error(/blend/)
    end
  end

  # Curve::Reading's row for `tween(curve)`: bars where x is plain, or the
  # lengths or seconds it was drawn in; it holds its ends, or goes round.
  describe 'along a drawn curve' do
    def ruby(code) = MB::Sound.module_eval(code, 'typed.rb', 1)

    # Its samples over +seconds+, and curve.at of where a 120 bpm song in 4/4 is
    # at each one's end (+unit+: what 1 of x is, in seconds), away from jumps.
    def compare(curve, seconds, unit, round: false, **options)
      c = ruby(curve)
      out = MB::Sound.tween(c, loop: round, **options).then { |t| Numo::DFloat.cast(Numo::SFloat.zeros((seconds * 480).to_i * 100).tap { |o| (o.length / 480).times { |i| o[(i * 480)...((i + 1) * 480)] = t.sample(480) } }) }
      x = (Numo::DFloat.new(out.length).seq + 1) / 48000 / unit
      want = c.at(x, round: round)
      near = (c.at(x + 1e-4, round: round) - c.at(x - 1e-4, round: round)).abs.gt(0.05 * c.extent[1].abs) # (a jump)
      expect(near.count_1).to be < out.length / 100
      ((out - want).abs / c.extent.map(&:abs).max)[~near].max
    end

    it 'is curve.at(where the song is), in what its x were drawn in' do
      expect(compare('Curve[0 => 0.2, 1 => [0.9, :fast], 2 => 0.4]', 5, 2)).to be < 2e-6
      expect(compare('Curve[0 => 200.hz, 0.5 => 4000.hz, 1.5 => 300.hz, curve: :through]', 4, 2)).to be < 2e-6
      expect(compare('Curve[0 => 200.hz, 2.beats => 4000.hz, 1.bar => 300.hz]', 3, 2)).to be < 2e-6 # (1.bar is a whole note)
      expect(compare('Curve[0 => 0.1, 0.7.seconds => [0.8, 0.3, :smooth], 2.seconds => 1]', 3, 1)).to be < 2e-6
      expect(compare('Curve[0.5 => -20.db, 1 => 0.db]', 3, 2)).to be < 2e-6 # (its first value until its first point)
    end

    it 'counts lengths in whole notes, and follows a tempo with them; seconds stay' do
      c = ruby('Curve[0 => 0, 1.bar => 1]')
      s = ruby('Curve[0 => 0, 2.seconds => 1]')
      [[60, 0.25, 0.5], [120, 0.5, 0.5], [240, 1.0, 0.5]].each do |bpm, bars, seconds|
        MB::Sound.bpm(bpm)
        expect(MB::Sound.tween(c).sample(48_000)[-1]).to be_within(1e-6).of(bars)
        expect(MB::Sound.tween(s).sample(48_000)[-1]).to be_within(1e-6).of(seconds)
      end
    ensure
      MB::Sound.bpm(120)
    end

    it 'goes round with loop:, with a jump where its ends differ, the last stretch beside the first' do
      expect(compare('Curve[0 => 0.2, 0.25 => 0.9, 0.5 => 0.4]', 5, 2, round: true)).to be < 2e-6
      expect(compare('Curve[0.1 => 0.2, 0.25 => 0.9, 0.5 => 0.4]', 5, 2, round: true)).to be < 2e-6
      expect(compare('Curve[0 => 0.2, 0.1 => 0.9, 0.3 => 0.4, 0.5 => 0.2, curve: :through]', 5, 2, round: true)).to be < 2e-6
      expect { ruby('tween(Curve[-1 => 0, 1 => 1], loop: true)') }.to raise_error(ArgumentError, /goes from 0 to a last x/)
    end

    it 'stretches one that says .fit over the length beside it' do
      a = ruby('tween(Curve[C2 => 200.hz, C3 => 900.hz, C6 => 400.hz].fit, over: 1.bar)').sample(120_000).dup
      b = ruby('tween(Curve[0 => 200.hz, 0.25 => 900.hz, 1 => 400.hz])').sample(120_000)
      expect((a - b).abs.max).to be < 1e-3
      a = ruby('tween(Curve[0 => 0, 8 => 1].fit, over: 0.5.seconds)').sample(24_000)
      expect(a[-1]).to be_within(1e-6).of(1)
      expect(a[11_999]).to be_within(1e-6).of(0.5)
      # (its own times are what it plays without a length)
      expect(ruby('tween(Curve[0 => 0, 0.25 => 1].fit)').sample(12_000)[-1]).to be_within(1e-6).of(0.5)
    end

    it 'refuses what it can\'t read, with the call that works' do
      refused = lambda do |code|
        ruby(code) && nil
      rescue MB::Sound::Curve::Misread => e
        e.hint(code)[/: (.*)/m, 1]
      end
      {
        'tween(Curve[C2 => 0, C4 => 1])' => 'tween(Curve[C2 => 0, C4 => 1].fit, over: 8.bars)',
        'tween(Curve[-60.db => 0, 0.db => 1], loop: true)' => 'tween(Curve[-60.db => 0, 0.db => 1].fit, loop: true, over: 8.bars)',
        'tween(Curve[0 => 0, 1 => 1], over: 4.bars)' => 'tween(Curve[0 => 0, 1 => 1].fit, over: 4.bars)',
      }.each do |code, hint|
        expect(refused.(code)).to eq(hint)
        expect(ruby(hint)).to be_a(MB::Sound::Sequence::Tween)
      end
      begin
        ruby('tween(Curve[C2 => 0, C4 => 1])')
      rescue MB::Sound::Curve::Misread => e
        expect(e.message).to include('notes').and include('a tween reads bars or seconds')
        expect(e.hint).to end_with(': tween(Curve[C2 => 0, C4 => 1].fit, over: 8.bars)')
      end
      expect { ruby('tween(Curve[C2 => 0, C4 => 1].fit)') }.to raise_error(ArgumentError, /over: 8\.bars/)
      expect { ruby('tween(Curve[0 => 0, 1 => 1], 1.bar)') }.to raise_error(ArgumentError, /curve\.fit, over: 1\.bar/)
      expect { ruby('tween(Curve[0 => 0, bar(3) => 1])') }.to raise_error(ArgumentError, /for the song's own bar numbers: tween/)
    end

    it 'makes the tables of its shapes before it plays' do
      t = ruby('tween(Curve[0 => 0.2, 0.31 => 0.9, 0.62 => 0.35, curve: :through])')
      allow_any_instance_of(MB::Sound::Curve).to receive(:map).and_raise('a table was made while it played')
      expect(t.sample(48_000).max).to be_within(1e-3).of(0.9)
    end
  end
end
