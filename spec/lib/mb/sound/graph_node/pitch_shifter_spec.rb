RSpec.describe(MB::Sound::GraphNode::PitchShifter, :aggregate_failures) do
  LATE = 576 # samples an attack is late at 48 kHz (PitchShifter::LATE)

  # Plays an array, then ends.
  let(:player) {
    Class.new do
      include MB::Sound::GraphNode
      include MB::Sound::GraphNode::SampleRateHelper
      node_traits memory: :short, fresh: 'a spec\'s input'

      def initialize(data, rate = 48000)
        @data = Numo::SFloat.cast(data)
        @sample_rate = rate.to_f
        @at = 0
      end

      def sources = {}

      def sample(count)
        return nil if @at >= @data.length
        part = @data[@at...[@at + count, @data.length].min]
        @at += count
        part
      end
    end
  }

  def play(data, rate = 48000) = player.new(data, rate)

  # Everything +node+ gives, up to +total+ samples, in buffers of +size+ (a
  # number, or numbers in turn).
  def collect(node, total = 1 << 30, size = 800)
    sizes = Array(size).cycle
    out = []
    n = 0
    while n < total
      buf = node.sample([sizes.next, total - n].min)
      break if buf.nil?
      out << buf.dup
      n += buf.length
    end
    out.empty? ? Numo::SFloat[] : SpecBuffers.join(out)
  end

  def seconds(n, rate = 48000) = Numo::DFloat.new(n).seq / rate
  def sine(hz, n = 96000, rate = 48000) = Numo::DFloat::Math.sin(2 * Math::PI * hz * seconds(n, rate))

  # The share of +x+'s power that isn't within 4 Hz of +partials+, in dB.
  def junk(x, partials, rate = 48000)
    x = Numo::DFloat.cast(x)
    n = x.length
    w = 0.5 - 0.5 * Numo::NMath.cos(2 * Math::PI * Numo::DFloat.new(n).seq / n)
    power = Numo::Pocketfft.rfft(x * w * w).abs**2
    hz = rate.to_f / n
    wanted = partials.sum { |f| power[((f - 4) / hz).floor..((f + 4) / hz).ceil].sum }
    10 * Math.log10([(power.sum - wanted) / wanted, 1e-20].max)
  end

  def ratio(st) = 2.0**(st / 12.0)

  # [sample, likeness] of every jump +node+ makes in +total+ samples.
  def jumps(node, total)
    seen = 0
    (0...total).step(16).filter_map { |at|
      node.sample(16)
      next if node.link[:jumps] == seen
      seen = node.link[:jumps]
      [at, node.link[:rho]]
    }
  end

  # Noise bursts of 5 ms over silence, starting at +starts+.
  def bursts(starts, n, seed: 3)
    rng = Random.new(seed)
    x = Numo::DFloat.zeros(n)
    starts.each { |s| 700.times { |i| x[s + i] += (rng.rand * 2 - 1) * Math.exp(-i / 120.0) } }
    x
  end

  describe 'the interval' do
    it 'moves a sine by the interval given, with everything else 65 dB down, at any pitch and either way' do
      [[-24, 440], [-12, 61.7], [-5, 100], [-5, 8000], [0.1, 440], [4, 150], [7, 71.5], [7, 440], [7, 5000], [12, 1000], [24, 300]].each do |st, f|
        y = collect(play(sine(f) * 0.5).pitch_shift(st), 96000)[48000..]
        expect(junk(y, [f * ratio(st)])).to be < -65, "#{f} Hz by #{st}: #{junk(y, [f * ratio(st)]).round(1)} dB"
        expect(Math.sqrt((Numo::DFloat.cast(y)**2).mean)).to be_within(0.01).of(0.5 / Math.sqrt(2)), "#{f} Hz by #{st}: level"
      end
    end

    it 'keeps a low fifth and a bass saw in tune (the 50 ms window)' do
      x = (sine(55.7) + sine(83.46) + sine(111.4) * 0.5) * 0.3
      [-5, 7].each do |st|
        y = collect(play(x).pitch_shift(st), 96000)[48000..]
        expect(junk(y, [55.7, 83.46, 111.4].map { |f| f * ratio(st) })).to be < -22
      end
    end

    # A sung note falls a fifth in 20 ms and dips: nothing matches while it moves.
    it 'comes to a change of note with room to ride through it, splicing where the sound repeats' do
      n = 36_000
      [5, -5].each do |st|
        poor = (0...8).flat_map { |k|
          at = 24_000 + 171 * k
          glide = ((Numo::DFloat.new(n).seq - at) / 960.0).clip(0, 1)
          hz = 330 * (220.0 / 330)**glide
          phase = (hz * 2 * Math::PI / 48000).cumsum
          voice = (1..12).sum { |h| Numo::DFloat::Math.sin(phase * h + h * h) * (1 / (1 + ((hz * h - 440) / 120)**2) + 0.5 / (1 + ((hz * h - 1200) / 150)**2)) }
          x = voice * (1 - 0.6 * Numo::DFloat::Math.sin(glide * Math::PI)) * 0.3
          jumps(play(x).pitch_shift(st), n).select { |j, rho| j > at - 2400 && j < at + 4800 && rho < 0.9 }
        }
        expect(poor).to be_empty, "by #{st}: poor splices at #{poor}"
      end
    end

    it 'splices a sine its search can\'t hear where it matches, at any window' do
      [0.03, 0.041, 0.0437, 0.05].each do |window|
        y = collect(play(sine(8000, 48_000)).pitch_shift(-5, window: window), 48_000)[12_000..]
        expect(junk(y, [8000 * ratio(-5)])).to be < -60, "#{window} s: #{junk(y, [8000 * ratio(-5)]).round(1)} dB"
      end
    end

    it 'reads intervals, and shifts each channel by its own amount' do
      x = sine(440) * 0.5
      expect(collect(play(x).pitch_shift(7.st), 9600)).to eq(collect(play(x).pitch_shift(7), 9600))
      expect(collect(play(x).pitch_shift(-1.oct), 9600)).to eq(collect(play(x).pitch_shift(-12), 9600))
      down, up = play(x).pitch_shift(MB::Sound.channels(-5, 7)).outputs.map { |o| o }
      l = []
      r = []
      12.times { l << down.sample(800).dup; r << up.sample(800).dup }
      expect(SpecBuffers.join(l)).to eq(collect(play(x).pitch_shift(-5), 9600))
      expect(SpecBuffers.join(r)).to eq(collect(play(x).pitch_shift(7), 9600))
    end

    it 'works oversampled 8 times, and says where it can\'t run' do
      y = collect(440.hz.sine.at(0.5).pitch_shift(7).oversample(8), 24_000)
      expect(junk(y[4800..], [440 * ratio(7)])).to be < -35
      expect { play([0.0], 500_000).pitch_shift(7) }.to raise_error(ArgumentError, /1000 to 400000 samples a second/)
      # (.oversample gives its nodes their rate when it is first read)
      expect { 440.hz.sine.pitch_shift(7).oversample(9).sample(8) }.to raise_error(ArgumentError, /up to 8 times/)
    end

    it 'takes a knob or a param as its window, read once' do
      knob = 0.02.constant.named('window')
      expect(440.hz.saw.pitch_shift(7, window: knob).window).to eq(0.02)
      expect { 440.hz.saw.pitch_shift(7, window: 2.0.constant) }.to raise_error(ArgumentError, /0.01 to 0.1 seconds/)
    end

    it 'works at other sample rates' do
      [8000, 44100, 96000].each do |rate|
        y = collect(play(sine(300, 2 * rate, rate) * 0.5, rate).pitch_shift(7), 2 * rate)[rate..]
        expect(junk(y, [300 * ratio(7)], rate)).to be < -55, "at #{rate}: #{junk(y, [300 * ratio(7)], rate).round(1)} dB"
      end
    end
  end

  describe 'at 0' do
    it 'is the input 12 ms later, sample for sample, at any mix, and ends that much later' do
      x = Numo::SFloat.new(9000).rand(-0.5, 0.5)
      [1.0, 0.0, 1].each do |mix|
        y = collect(play(x).pitch_shift(0, mix: mix))
        expect(y.length).to eq(9000 + LATE)
        expect(y[LATE..]).to eq(x)
        expect(y[0...LATE].abs.max).to eq(0)
      end
      y = collect(play(x).pitch_shift(0, mix: 0.3))
      expect((y[LATE..] - x).abs.max).to be < 1e-7
      expect(play(x).pitch_shift(0).latency).to eq(LATE)
    end

    it 'comes to rest there within a quarter second of a shift going to 0, without a jump in level' do
      x = (sine(110) + sine(164.8) + sine(261.6)) * 0.2
      [7.0, -5.0].each do |st|
        amount = Numo::SFloat.new(96000).fill(st)
        amount[30_000..] = 0
        [1.0, 0.5].each do |mix|
          y = collect(play(x).pitch_shift(play(amount), mix: mix), 96000)
          from = 30_000 + 12_000 + 1440 # (REST_MAX and the crossfade home)
          expect((y[from..] - x[(from - LATE)...(96000 - LATE)]).abs.max).to be < 1e-6, "from #{st}, mix #{mix}"
          expect(y.abs.max).to be < 1.42 * x.abs.max
        end
      end
    end

    it 'stays there: an input coming and going at 0 makes no jumps' do
      x = bursts([5000, 14_600, 24_200], 48000) + sine(60, 48000) * 0.1
      node = play(x).pitch_shift(0)
      collect(node)
      expect(node.link[:jumps]).to eq(0)
      expect(node.link[:attacks]).to be >= 3
    end
  end

  describe 'moving' do
    it 'passes through 0 with an LFO, and jumps between extremes, without clicks' do
      x = sine(200) * 0.5
      steepest = 2 * Math::PI * 200 / 48000 * 0.5
      {
        'a vibrato' => [->(i) { 0.3 * Math.sin(i * 2 * Math::PI * 5 / 48000) }, 1.05],
        'a glide 7 to -7' => [->(i) { 7 - 14.0 * i / 96000 }, 1.6],
        'steps of 0, 7, -5' => [->(i) { [0.0, 7.0, -5.0][i / 7001 % 3] }, 1.65],
        'steps of -24 and 24' => [->(i) { (i / 1777).odd? ? 24.0 : -24.0 }, 4.3],
        'NaN and infinities' => [->(i) { [Float::NAN, Float::INFINITY, -Float::INFINITY, 3.0][i / 3000 % 4] }, 4.3],
      }.each do |name, (amount, most)|
        y = collect(play(x).pitch_shift(play(Array.new(96000) { |i| amount.(i) })), 90000)
        expect(y.isfinite.all?).to eq(true)
        expect(y.abs.max).to be < 0.72, "#{name}: peak #{y.abs.max}"
        # (from past the start of the sound; the steepest slope is the
        # sine's times the fastest speed)
        expect(y[700..].diff.abs.max).to be < steepest * most, "#{name}: slope #{y[700..].diff.abs.max / steepest}"
      end
    end

    it 'makes no jumps for a vibrato, which never runs out of input' do
      node = play(sine(220, 96_000) * 0.5).pitch_shift(5.hz.lfo.at(-0.3..0.3))
      collect(node, 96_000)
      expect(node.link[:jumps]).to be <= 1
    end

    # (the review's: the tap was moved to make room for the wider sinc)
    it 'has no click where a small shift leaps to a big one, wherever it leaps' do
      x = sine(200, 24_000) * 0.5
      [0.5, 1].each do |st|
        (3_000..16_000).step(157) do |at|
          y = collect(play(x).pitch_shift(play(Array.new(24_000) { |i| i < at ? st : 24.0 })), 20_000)
          expect(y[700..].diff.abs.max).to be < 2 * Math::PI * 200 / 48000 * 0.5 * 4.2, "#{st} to 24 at #{at}: #{y[700..].diff.abs.max}"
        end
      end
    end

    it 'keeps its last amount when the node giving it ends' do
      x = sine(440) * 0.5
      y = collect(play(x).pitch_shift(play(Array.new(1000, 7.0))), 96000)
      expect(junk(y[48000..], [440 * ratio(7)])).to be < -65
    end

    it 'gives the same samples at any buffer size, stereo and mix included' do
      make = -> {
        MB::Sound.stereo(110.hz.saw.at(0.4), 165.hz.saw.at(0.3)).pitch_shift(3.hz.lfo.at(-9..12), mix: 2.hz.lfo.at(0..1)).mixdown
      }
      ref = collect(make.(), 40_000, 800)
      [[1], [37, 511], [128], [4096]].each { |s| expect(collect(make.(), 40_000, s)).to eq(ref), "at #{s}" }
    end
  end

  describe 'attacks' do
    # Where each burst begins to sound in +y+, in samples after it came in.
    def lateness(y, starts)
      starts.map { |s| (0...4000).find { |i| y[s + i].abs > 0.05 } || Float::INFINITY }
    end

    it 'plays every hit once, 12 ms late, at any shift' do
      starts = (1..12).map { |k| (k * 0.2507 * 48000).to_i }
      x = bursts(starts, 160_000)
      [-24, -12, -5, -0.5, 0, 0.5, 4, 7, 12, 24].each do |st|
        node = play(x).pitch_shift(st)
        y = Numo::DFloat.cast(collect(node, 160_000))
        expect(node.link[:attacks]).to eq(12)
        late = lateness(y, starts)
        expect(late.minmax[0]).to be >= LATE - 60, "#{st}: #{late}"
        expect(late.minmax[1]).to be <= LATE + 30, "#{st}: #{late}"
        # (once a hit is over, as long as the shift makes it, nothing but a
        # quiet scrap of its tail: going up there isn't always enough input
        # to fill the time, most of all two octaves up)
        most = st > 12 ? 0.45 : 0.16
        starts.each do |s|
          over = s + LATE + (900 / ratio(st)).ceil + 48
          expect(y[over...(s + 11_000)].abs.max).to be < most, "#{st}: a hit again after #{s}"
        end
      end
    end

    # Onsets of the sharp hits of #strokes in +y+: where the peak of a
    # millisecond is over a third of the loudest and three times what it was in
    # the 5 ms before; in ms.
    def onsets(y)
      peaks = Numo::DFloat.cast(y[0...(y.length / 48 * 48)]).abs.reshape(y.length / 48, 48).max(1).to_a
      top = peaks.max
      found = (5...peaks.length).select { |i| peaks[i] > top / 3 && peaks[i] > 3 * peaks[(i - 5)..(i - 2)].max }
      found.reject { |i| found.include?(i - 1) || found.include?(i - 2) }
    end

    # Noise strokes of 6 ms, no two alike, one starting every ms of +at+
    # (at the levels +levels+, or 1).
    def strokes(at, n, levels: nil)
      rng = Random.new(7)
      x = Numo::DFloat.zeros(n)
      at.each_with_index { |ms, k| 300.times { |i| x[ms * 48 + i] += (rng.rand * 2 - 1) * Math.exp(-i / 60.0) * (levels ? levels[k] : 1) } }
      x
    end

    # (the review's: hits under about 45 ms apart were lost going down,
    # doubled going up, and late)
    it 'plays every hit of a fast roll once and on time' do
      [27, 36, 43, 54].each do |gap|
        at = Array.new(14) { |k| 60 + k * gap }
        x = strokes(at, 48 * (at[-1] + 100))
        [-24, -12, -5, 0, 4, 7, 12].each do |st|
          node = play(x).pitch_shift(st)
          heard = onsets(collect(node, x.length))
          expect(heard.length).to eq(14), "#{gap} ms by #{st}: #{heard}"
          expect(heard.zip(at).map { |h, a| (h - a - 12).abs }.max).to be <= 1, "#{gap} ms by #{st}: #{heard}"
        end
      end
    end

    # (the second reading's: copies of one sample 27 to 42 ms apart, any
    # sampler's roll or the 909's, were taken for a low tone)
    # (copies closer than 42 ms are taken for a low tone, whose pitch moves:
    # a bass that kept its old pitch would be worse)
    it 'plays a roll of one sample as hits, at even and at changing levels' do
      [45, 54, 63].each do |gap|
        at = Array.new(14) { |k| 60 + k * gap }
        one = strokes([0], 480)
        [[1.0], [1.0, 0.5, 0.8, 0.6]].each do |levels|
          x = Numo::DFloat.zeros(48 * (at[-1] + 100))
          at.each_with_index { |ms, k| x[(ms * 48)...(ms * 48 + 480)] += one * levels[k % levels.length] }
          [-12, -5, 7].each do |st|
            node = play(x).pitch_shift(st)
            heard = onsets(collect(node, x.length))
            expect(node.link[:attacks]).to eq(14), "#{gap} ms, levels #{levels}: #{node.link[:attacks]}"
            next if levels.length > 1
            expect(heard.length).to eq(14), "#{gap} ms by #{st}: #{heard}"
            expect(heard.zip(at).map { |h, a| (h - a - 12).abs }.max).to be <= 1, "#{gap} ms by #{st}: #{heard}"
          end
        end
      end
    end

    # (the second reading's: a bass note's edges, 9 ms apart at 110 Hz, left
    # no time to hear a hat between them)
    it 'hears every hat over a saw bass, close to its time' do
      n = 96_000
      at = (1..15).map { |k| k * 125 }
      hats = strokes(at, n)
      hats[1..] = hats[1..] - hats[0...-1]
      [55, 82.4, 110].each do |f|
        bass = f.hz.saw.at(0.5).lp4(600).multi_sample(800, 120)
        node = play(Numo::DFloat.cast(bass) + hats * 0.2).pitch_shift(-5)
        y = Numo::DFloat.cast(collect(node, n))
        expect(node.link[:attacks]).to be_between(15, 17), "over #{f} Hz: #{node.link[:attacks]}"
        sharp = y.diff.diff
        at.each do |ms|
          late = (3...25).find { |i| sharp[((ms + i) * 48)...((ms + i + 1) * 48)].abs.max > 0.05 }
          expect(late).to be_between(8, 15), "over #{f} Hz, hat at #{ms}: #{late}"
        end
      end
    end

    # (the second reading's: near the end of the input in hand, a tap could
    # run into a hit before it was known, or in the crossfade to it)
    it 'plays nothing of a hit before its time, wherever in a splice it comes' do
      bed = sine(137, 26_400) * 0.05
      [5, 7, 12, 24].each do |st|
        (0...60).each do |k|
          at = 24_000 - 48 * k - 7 * k
          x = bed.dup
          x[0...26_400] += strokes([0], 26_400).then { |h| Numo::DFloat.zeros(26_400).tap { |y| y[at...(at + 480)] = h[0...480] } }
          sharp = Numo::DFloat.cast(collect(play(x).pitch_shift(st), at + 1000)).diff.diff.abs
          early = sharp[(at - 48)...(at + 480)].max
          expect(early).to be < 0.1 * sharp[(at + 500)...(at + 900)].max, "by #{st}, hit at #{at}: #{early}"
        end
      end
    end

    it 'plays both strokes of a flam, 12 ms late' do
      [15, 20, 29].each do |gap|
        x = strokes([100, 100 + gap], 14_400, levels: [0.6, 1])
        [-24, -12, -5, 4, 7, 12].each do |st|
          heard = onsets(collect(play(x).pitch_shift(st), 14_400))
          expect(heard.length).to eq(2), "#{gap} ms by #{st}: #{heard}"
          expect((heard[0] - 112).abs).to be <= 1, "#{gap} ms by #{st}: #{heard}"
          expect((heard[1] - 112 - gap).abs).to be <= 1, "#{gap} ms by #{st}: #{heard}"
        end
      end
    end

    it 'hears a soft stroke and a loud one as two, 8 ms apart and up' do
      [8, 10, 12].each do |gap|
        x = strokes([100, 100 + gap], 14_400, levels: [0.12, 0.8])
        [-5, 7, 12].each do |st|
          node = play(x).pitch_shift(st)
          y = Numo::DFloat.cast(collect(node, 14_400))
          loud = (0...y.length).find { |i| y[i].abs > 0.25 } / 48.0
          expect(node.link[:attacks]).to eq(2)
          expect((loud - 112 - gap).abs).to be < 1, "#{gap} ms by #{st}: at #{loud}"
        end
      end
    end

    # A note swelling in: each pulse is louder than the last, 8 to 10 ms apart.
    it 'takes a note swelling in for one attack, and splices it only where it matches' do
      t = seconds(9600)
      [0.02, 0.03, 0.05].product([100, 113.6, 125]).each do |length, hz|
        x = (1..16).sum { |h| Numo::DFloat::Math.cos(2 * Math::PI * hz * h * (t - 0.0015)) } * (t / length).clip(0, 1) / 32
        node = play(x).pitch_shift(7)
        poor = jumps(node, 9600).select { |at, rho| at > 300 && rho < 0.8 }
        expect([node.link[:attacks], poor]).to eq([1, []]), "#{hz} Hz over #{length} s: #{node.link[:attacks]} attacks, poor splices at #{poor}"
      end
    end

    it 'keeps a hit on time when the shift changes before it plays' do
      x = strokes([200], 14_400)
      [[12, -12], [12, 0], [0, 12], [-24, 24], [24, -24]].each do |from, to|
        [1, 4].each do |after|
          amount = Array.new(14_400) { |i| i < (200 + after) * 48 ? from : to }
          heard = onsets(collect(play(x).pitch_shift(play(amount)), 14_400))
          expect(heard.length).to eq(1)
          expect((heard[0] - 212).abs).to be <= 1, "#{from} to #{to} after #{after} ms: #{heard}"
        end
      end
    end

    it 'hears a hat over a bass note, within 3 ms of its time, and keeps the note whole' do
      n = 96_000
      at = (1..6).map { |k| k * 251 }
      bed = sine(137, n) * 0.5
      hats = strokes(at, n)
      hats[1..] = hats[1..] - hats[0...-1]
      [-5, 7].each do |st|
        node = play(bed + hats * 0.25).pitch_shift(st)
        y = Numo::DFloat.cast(collect(node, n))
        expect(node.link[:attacks]).to eq(7) # (and the bed's own start)

        # The hats: the slope of the slope, where the note is 60 dB down
        sharp = y.diff.diff
        at.each do |ms|
          late = (5...20).find { |i| sharp[((ms + i) * 48)...((ms + i + 1) * 48)].abs.max > 0.06 }
          expect(late).to be_between(8, 15), "by #{st}, hat at #{ms}: #{late}"
        end

        # The note's level, by its own phase, over every 21 ms (3 periods)
        turn = Numo::DComplex::Math.exp(Numo::DComplex.cast(seconds(n)) * Complex(0, -2 * Math::PI * 137 * ratio(st)))
        note = y * turn
        levels = (20...90).map { |k| 2 * note[(k * 1024)...((k + 1) * 1024)].mean.abs }
        expect(levels.min).to be > 0.42, "by #{st}: #{levels.min}"
        expect(levels.max).to be < 0.55
      end
    end

    it "takes a low tone's pulses for one sound" do
      pulses = ->(f) { ((seconds(96_000) * f) % 1.0).lt(0.1).then { |b| Numo::DFloat.cast(b) } * 0.5 }
      [27.5, 41.2, 55, 73.4].each do |f|
        { saw: f.hz.saw.at(0.5), pulses: play(pulses.(f)) }.each do |name, sound|
          node = sound.pitch_shift(-5)
          collect(node, 96_000)
          # (the second pulse could still be a flam)
          expect(node.link[:attacks]).to be <= 3, "#{name} #{f} Hz: #{node.link[:attacks]}"
        end
      end
      [73.4.hz.saw.lp4(800, resonance: 0.5), 65.4.hz.square.lp4(1500)].each do |bass|
        node = bass.at(0.4).pitch_shift(-5)
        collect(node, 96_000)
        expect(node.link[:attacks]).to be <= 2
      end
      # (the third reading's: resonant and highpassed basses, and bursts of a
      # higher sine, had every pulse taken for a hit and kept their old pitch)
      # (55 Hz: the fourth's, whose resonance swings twice in a pulse)
      [27.5, 32.7, 38.9, 43.7, 49, 55].each do |f|
        t = seconds(96_000) * 2 * Math::PI * f
        burst = Numo::DFloat::Math.sin(t * 5) * (0.5 + 0.5 * Numo::DFloat::Math.sin(t))**4 * 0.6
        {
          resonant: f.hz.saw.lp4(1500, resonance: 0.6), bright: f.hz.saw.lp4(2500, resonance: 0.7), acid: f.hz.saw.diode(800, resonance: 0.8),
          thin: f.hz.saw.hp1(200), bursts: play(burst)
        }.each do |name, bass|
          node = bass.at(0.4).pitch_shift(-5)
          y = Numo::DFloat.cast(collect(node, 96_000))[48_000..]
          expect(node.link[:attacks]).to be <= 4, "#{name} #{f} Hz: #{node.link[:attacks]}"
          partials = (1..200).map { |k| k * f * ratio(-5) }.select { |h| h < 20_000 }
          # (at its old pitch it would be about 0; a thin A0's splices are -19)
          expect(junk(y, partials)).to be < -15, "#{name} #{f} Hz: #{junk(y, partials)} dB off its partials"
        end
      end
      node = (110.hz.saw + 130.8.hz.saw + 164.8.hz.saw).at(0.2).pitch_shift(-5)
      collect(node, 96_000)
      expect(node.link[:attacks]).to be <= 3
    end
  end

  describe 'channels' do
    it 'jumps every channel together: a sound in the middle stays there, one at the side keeps its level ratio' do
      x = bursts([4000, 20_000], 48000) + (sine(110, 48000) + sine(277, 48000)) * 0.2
      b = MB::Sound.channels(play(x), play(x * 0.25)).pitch_shift(7)
      expect(b.channel_count).to eq(2)
      l = []
      r = []
      60.times { l << b.left.sample(800).dup; r << b.right.sample(800).dup }
      l, r = SpecBuffers.join(l), SpecBuffers.join(r)
      expect(l.abs.max).to be > 0.3
      expect((l * 0.25 - r).abs.max).to be < 1e-6
    end

    it 'plays on until the longest channel has ended' do
      x = sine(300, 9600) * 0.5
      b = MB::Sound.channels(play(x[0...3000]), play(x)).pitch_shift(0)
      l = []
      r = []
      while (a = b.left.sample(700))
        l << a.dup
        r << b.right.sample(700).dup
      end
      expect(b.right.sample(700)).to be_nil
      l, r = SpecBuffers.join(l), SpecBuffers.join(r)
      expect(l.length).to eq(9600 + LATE)
      expect(r[LATE..]).to eq(Numo::SFloat.cast(x))
      expect(l[LATE...(LATE + 3000)]).to eq(Numo::SFloat.cast(x[0...3000]))
      expect(l[(LATE + 3000)..].abs.max).to eq(0)
    end

    it 'lets one side be read alone' do
      y = collect(110.hz.saw.stereo.pitch_shift(7).left, 9600)
      expect(y).to eq(collect(110.hz.saw.pitch_shift(7), 9600))
    end
  end

  describe 'the end, and sleep' do
    it 'plays out what it holds when its input ends, then ends, at any shift' do
      x = sine(300, 24_000) * 0.5
      [-24, -5, 7, 24].each do |st|
        y = collect(play(x).pitch_shift(st), 100_000)
        expect(y.length).to be_between(24_000 + 100, 24_000 + 11_000), "#{st}: #{y.length}"
        expect(y[-10..].abs.max).to be < 0.05, "#{st}: cut off at #{y[-10..].abs.max}"
      end
    end

    # (the review's: shifted two octaves down, the last 25 ms went back to
    # the original pitch)
    it 'keeps the interval to the end of a sound that stops at full level' do
      [-24, -12, -5].each do |st|
        (22_000..24_000).step(400) do |n|
          y = collect(play(sine(400, n) * 0.5).pitch_shift(st), 100_000)
          # (the time from one upward crossing, through a full swing down, to
          # the next, after the end)
          ups = []
          low = false
          y[n..].to_a.each_with_index { |v, i|
            low = true if v < -0.25
            next unless low && v > 0
            ups << i
            low = false
          }
          periods = ups.each_cons(2).map { |a, b| b - a }
          expect(periods.min || 1000).to be > 120 / ratio(st) * 0.6, "#{st}, #{n}: #{periods}"
        end
      end
    end

    it 'may sleep once the taps can reach only silence' do
      x = Numo::SFloat.zeros(48000)
      x[0...4800] = sine(300, 4800) * 0.5
      node = play(x).pitch_shift(-12)
      collect(node, 4800)
      expect(node.sleep_ready?).to eq(false)
      collect(node, 9600)
      expect(node.sleep_ready?).to eq(true)
      expect(MB::Sound::NodeTraits.blocks_sleep?(node)).to eq(false)
      expect(collect(node, 4800).abs.max).to be < 1e-4
    end

    it 'is silent through a NaN or an infinite input sample, and goes on' do
      x = Numo::SFloat.cast(sine(300, 48_000) * 0.5)
      x[10_000] = Float::NAN
      x[10_001] = Float::INFINITY
      y = collect(play(x).pitch_shift(7), 48_000)
      expect(y.isfinite.all?).to eq(true)
      expect(y.abs.max).to be < 0.72
      expect(y[40_000..].abs.max).to be > 0.45
    end
  end

  describe 'the kernel' do
    def kernel_case(st, mix, channels: 1, blocks: 30)
      x = bursts([900, 5000, 6100, 6600, 9100], 30 * 400) + sine(83, 30 * 400) * 0.3
      nodes = Array.new(channels) { |c| play(x * (1 - 0.4 * c)) }
      input = channels == 1 ? nodes[0] : MB::Sound.channels(*nodes)
      b = input.pitch_shift(st.respond_to?(:call) ? st.call : st, mix: mix.respond_to?(:call) ? mix.call : mix)
      out = []
      blocks.times { b.outputs.each { |o| (y = o.sample(400)) && out << y.dup } }
      [SpecBuffers.join(out), b.outputs[0].link.instance_variable_get(:@state).dup]
    end

    it 'gives the same samples and state as its Ruby mirror' do
      [
        [7, 1.0], [-5, 0.4], [12, 1.0], [-12, 1.0], [24, 1.0], [-24, 1.0], [0, 0.5],
        [-> { 9.hz.lfo.at(-14..14) }, -> { 5.hz.lfo.at(0..1) }],
      ].each do |st, mix|
        [1, 2].each do |channels|
          c = kernel_case(st, mix, channels: channels)
          ruby = MB::Sound::Kernels.with(:ruby) { kernel_case(st, mix, channels: channels) }
          expect(ruby).to eq(c), "#{st} #{mix} on #{channels}"
          expect(c[1][described_class::STATE[:jumps]]).to be > 0 unless st == 0
        end
      end
    end

    it 'refuses rings, states, and settings that don\'t fit' do
      link = 110.hz.saw.pitch_shift(7).link
      ring, copy, state, settings, fir = %i[@ring @copy @state @settings @fir].map { |v| link.instance_variable_get(v) }
      run = ->(outs: [Numo::SFloat.zeros(64)], ins: [Numo::SFloat.zeros(64)], ring: self.then { link.instance_variable_get(:@ring) }, copy: link.instance_variable_get(:@copy), state: link.instance_variable_get(:@state).dup, settings: link.instance_variable_get(:@settings).dup) {
        MB::Sound::FastDelay.pitch_shift(outs, ins, 7, 1.0, ring, copy, state, settings, fir, MB::Sound::DelayLine::SINC_KERNEL)
      }
      expect(run.()).to eq(64)
      expect { run.(ring: ring[0...1000].dup) }.to raise_error(ArgumentError, /power of two/)
      expect { run.(ring: ring[0...1024].dup) }.to raise_error(ArgumentError, /don't fit/)
      expect { run.(copy: copy[0...64].dup) }.to raise_error(ArgumentError, /don't fit/)
      expect { run.(state: state[0...4].dup) }.to raise_error(ArgumentError, /state/)
      expect { run.(ins: []) }.to raise_error(ArgumentError, /channels/)
      expect { run.(ins: [Numo::SFloat.zeros(10)]) }.to raise_error(ArgumentError, /as long as/)
      bad = state.dup
      bad[described_class::STATE[:delay]] = 1e9
      expect { run.(state: bad) }.to raise_error(ArgumentError, /out of range/)
      bad = settings.dup
      bad[described_class::SETTINGS[:max_delay]] = 1e5
      expect { run.(settings: bad) }.to raise_error(ArgumentError, /don't fit/)
      { min_lag: -1e6, near: 1e12, alike: 1e6, wobble: 1e6, late: Float::NAN, rest_time: 0, template: 5000, look: 0, early: 1e5, long: 1e5 }.each do |name, v|
        bad = settings.dup
        bad[described_class::SETTINGS[name]] = v
        expect { run.(settings: bad) }.to raise_error(ArgumentError, /don't fit|out of range/), name.to_s
      end
      bad = state.dup
      bad[described_class::STATE[:waiting]] = 40
      expect { run.(state: bad) }.to raise_error(ArgumentError, /out of range/)
    end
  end

  describe 'the word' do
    it 'raises for what it can\'t do, saying what it takes' do
      s = 110.hz.saw
      expect { s.pitch_shift(30) }.to raise_error(ArgumentError, /-24 to 24 .*shift twice/)
      expect { s.pitch_shift(MB::Sound::C4) }.to raise_error(ArgumentError, /not a note/)
      expect { s.pitch_shift('up') }.to raise_error(ArgumentError, /semitones/)
      expect { s.pitch_shift(7, mix: 2) }.to raise_error(ArgumentError, /mix:/)
      expect { s.pitch_shift(7, window: 2) }.to raise_error(ArgumentError, /0.01 to 0.1 seconds/)
      expect { s.pitch_shift(7, mode: :smooth) }.to raise_error(ArgumentError, /mode: is :splice/)
    end

    it 'prints itself as Ruby that rebuilds it' do
      [
        110.hz.saw.pitch_shift(7), 110.hz.saw.pitch_shift(-1.oct, mix: 0.5, window: 25.ms),
        110.hz.saw.pitch_shift(5.hz.lfo.at(-0.3..0.3)), 110.hz.saw.stereo.pitch_shift(MB::Sound.channels(-0.1, 0.1)),
        110.hz.saw.stereo.pitch_shift(3),
      ].each do |node|
        text = node.to_ruby
        expect(text).to include('.pitch_shift(')
        again = MB::Sound.instance_eval(text)
        expect(again.to_ruby).to eq(text)
        expect(collect(again.outputs[0], 4800)).to eq(collect(node.outputs[0], 4800))
      end
    end

    it 'lists its settings with ranges, and blend lines its dry side up' do
      node = 110.hz.saw.pitch_shift(7)
      expect(node.params).to eq(semitones: 7.0, mix: 1.0)
      expect(node.param_range(:semitones)).to eq(-24.0..24.0)
      expect(node[:semitones].value).to eq(7.0)
      expect(node.to_s).to include('+7')
      expect { node.semitones(3) }.to raise_error(ArgumentError, /give it where the node is made/)

      x = Numo::SFloat.new(4800).rand(-0.5, 0.5)
      y = collect(play(x).blend(0.5, curve: :linear) { |s| s.pitch_shift(0) }, 4800)
      expect((y[LATE..] - x[0...-LATE]).abs.max).to be < 1e-6
    end
  end

  describe 'in a session' do
    after { MB::Sound.rewind }

    def session(size: 800)
      MB::Sound.rewind
      MB::Sound.seed(1)
      out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: size)
      [MB::Sound::Session.new(output: out, realtime: false, buffer_size: size), out]
    end

    it 'is a knob by its path on a mono and a stereo track, one for both sides, turned without a rebuild' do
      clip = MB::Sound.seq(MB::Sound::A3.n1).loop
      [
        ->(c) { c.tone.sine.at(0.5).pitch_shift(0) },
        ->(c) { c.tone.sine.at(0.5).stereo.pitch_shift(0) },
        ->(c) { c.tone.sine.stereo.pitch_shift(0).at(0.5) },
      ].each do |patch|
        s, out = session
        MB::Sound::Session.with_context(session: s) do
          MB::Sound.track(:lead, clip, &patch)
          MB::Sound.bg(:lead)
        end
        10.times { s.process_buffer }
        expect(s.knobs.keys.grep(/semitones/)).to eq([:'lead/pitch_shift/semitones'])
        expect(s.knobs.keys.grep(/mix/)).to eq([:'lead/pitch_shift/mix'])
        MB::Sound::Session.with_context(session: s) { MB::Sound.turn(:'lead/pitch_shift/semitones', 7) }
        100.times { s.process_buffer }
        out.captured.each do |y|
          y = y[-48000..]
          expect(junk(y, [220 * ratio(7)])).to be < -60
        end
        saved = MB::Sound::GraphIO.dump(s.arrangement, name: 'x')
        expect(saved).to include("pitch_shift(0)", 'knob :"lead/pitch_shift/semitones", (-24.0..24.0).at(7.0)')
        s.close
      end
    end
  end
end
