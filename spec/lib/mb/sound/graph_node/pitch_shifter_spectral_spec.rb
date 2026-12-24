# The spectral modes of pitch_shift (:spectral and :voice); :splice and what
# all share are in pitch_shifter_spec.rb.
RSpec.describe(MB::Sound::GraphNode::PitchShifter::SpectralLink, :aggregate_failures) do
  late = 2432 # samples it is late at 48 kHz with the usual window

  let(:player) {
    Class.new do
      include MB::Sound::GraphNode
      include MB::Sound::GraphNode::SampleRateHelper
      node_traits memory: :short, fresh: 'a spec\'s input'

      def initialize(data)
        @data = Numo::SFloat.cast(data)
        @sample_rate = 48000.0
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

  def play(data) = player.new(data)

  # Everything +node+ gives, in buffers of +size+ (a number, or numbers in turn).
  def collect(node, size = 800)
    sizes = Array(size).cycle
    out = []
    while (buf = node.sample(sizes.next)); out << buf.dup; end
    SpecBuffers.join(out)
  end

  def sine(hz, n = 96_000) = Numo::DFloat::Math.sin(2 * Math::PI * hz / 48000 * Numo::DFloat.new(n).seq)
  def saw(hz, n = 96_000) = (1..(20_000 / hz).to_i).sum { |k| sine(hz * k, n) / k } * 0.3
  def ratio(st) = 2.0**(st / 12.0)

  # How many hits after the start :spectral played as such.
  def heard(node)
    at = MB::Sound::GraphNode::PitchShifter::SPECTRAL_STATE[:hits]
    node.link.instance_variable_get(:@spectral_state)[at...(at + 8)].to_a.count { |h| h > 4800 }
  end

  # The share of +x+'s power that isn't within 4 Hz of +partials+, in dB.
  def junk(x, partials)
    n = x.length
    w = 0.5 - 0.5 * Numo::NMath.cos(2 * Math::PI * Numo::DFloat.new(n).seq / n)
    power = Numo::Pocketfft.rfft(Numo::DFloat.cast(x) * w * w).abs**2
    hz = 48000.0 / n
    wanted = Numo::Bit.zeros(power.length)
    partials.each { |f| wanted[((f - 4) / hz).floor..((f + 4) / hz).ceil] = 1 }
    in_tune = power[wanted.where].sum
    10 * Math.log10((power.sum - in_tune) / in_tune)
  end

  # +count+ bursts of noise, 10 ms each and dying away, +apart+ samples apart.
  def bursts(count, apart, n)
    noise = Random.new(5)
    Numo::DFloat.zeros(n).tap { |x| count.times { |k| 2000.times { |i| x[9000 + k * apart + i] += (noise.rand * 2 - 1) * 0.6 * Math.exp(-i / 300.0) } } }
  end

  describe 'the interval' do
    it 'moves a sine, a saw, and a chord by the interval given, everything else well under them' do
      chord = [220, 261.63, 329.63]
      { 12 => [-38, -40, -14], 7 => [-40, -42, -17], 1 => [-40, -42, -15], -5 => [-40, -36, -17], -12 => [-40, -36, -16] }.each do |st, (one, buzz, three)|
        r = ratio(st)
        tuned = ->(x, hz, most) {
          y = collect(play(x).pitch_shift(st, mode: :spectral))[24_000...88_000]
          partials = hz.flat_map { |f| (1..(23_900 / (f * r)).to_i).map { |k| f * k * r } }
          expect(junk(y, partials)).to be < most, "#{hz} by #{st}: #{junk(y, partials).round(1)} dB"
        }
        tuned.(sine(440) * 0.5, [440], one)
        tuned.(saw(220), [220], buzz)
        tuned.(chord.sum { |f| saw(f) } / 3, chord, three)
      end
    end

    it 'holds a low fifth with a longer window' do
      x = (sine(55.7) + sine(83.5)) * 0.3
      y = collect(play(x).pitch_shift(7, mode: :spectral, window: 0.17))[30_000...88_000]
      expect(junk(y, [55.7, 83.5].map { |f| f * ratio(7) })).to be < -11
    end

    it 'moves with a node, through 0, without a click' do
      x = sine(200) * 0.5
      steepest = Math::PI * 200 / 48000
      { 'a vibrato' => [->(i) { 0.3 * Math.sin(i * 2 * Math::PI * 5 / 48000) }, 1.1], 'a glide 7 to -7' => [->(i) { 7 - 14.0 * i / 96_000 }, 1.65],
        'steps of 0, 7, -5' => [->(i) { [0.0, 7.0, -5.0][i / 7001 % 3] }, 1.7] }.each do |name, (amount, most)|
        y = collect(play(x).pitch_shift(play(Array.new(96_000) { |i| amount.(i) }), mode: :spectral))[4800...90_000]
        expect(y.abs.max).to be < 0.6, "#{name}: peak #{y.abs.max}"
        expect(y.diff.abs.max).to be < steepest * most, "#{name}: slope #{y.diff.abs.max / steepest}"
      end
    end
  end

  describe 'at 0' do
    it 'is the input, sample for sample, as late as it says, at any mix' do
      x = Numo::SFloat.cast(saw(110, 24_000) + sine(1234, 24_000) * 0.1)
      node = play(x).pitch_shift(0, mode: :spectral)
      expect(node.latency).to eq(late)
      expect(collect(node)[late..]).to eq(x)
      expect((collect(play(x).pitch_shift(0, mode: :voice, mix: 0.3))[late..] - x).abs.max).to be < 1e-7
      expect(play(x).pitch_shift(0, mode: :spectral, window: 0.043).latency).to eq(late / 2)
    end

    it 'is the input again within a second of a shift going to 0' do
      x = Numo::SFloat.cast((sine(110) + sine(164.8) + sine(261.6)) * 0.2)
      amount = Numo::SFloat.new(96_000).fill(5)
      amount[30_000..] = 0
      y = collect(play(x).pitch_shift(play(amount), mode: :spectral))
      expect(y[78_000...96_000]).to eq(x[(78_000 - late)...(96_000 - late)])
      expect(y.abs.max).to be < 1.2 * x.abs.max
    end
  end

  describe 'attacks' do
    it 'plays each hit once and sharp, on its latency, with nothing before it' do
      x = bursts(6, 11_111, 80_000)
      [-12, -5, 4, 7, 12].each do |st|
        node = play(x).pitch_shift(st, mode: :spectral)
        y = Numo::DFloat.cast(collect(node))
        expect(node.link[:attacks]).to eq(6)
        6.times do |k|
          at = 9000 + 11_111 * k + late
          hit = Math.sqrt((y[at...(at + 480)]**2).mean)
          before = Math.sqrt((y[(at - 240)...(at - 24)]**2).mean)
          sooner = Math.sqrt((y[(at - 1440)...(at - 480)]**2).mean)
          expect(y[at...(at + 96)].abs.max).to be > 0.25, "#{st}, hit #{k}"
          expect(before).to be < 0.02 * hit, "#{st}, hit #{k}: #{before / hit} in the 5 ms before"
          expect(sooner).to be < 0.05 * hit, "#{st}, hit #{k}: #{sooner / hit} 10 to 30 ms before"
        end
      end
    end

    it 'plays a hit on the first sample as sharp as any' do
      [0, 23, 30].each do |start|
        x = bursts(1, 0, 24_000)[(9000 - start)..]
        [7, -5].each do |st|
          y = Numo::DFloat.cast(collect(play(x).pitch_shift(st, mode: :spectral)))
          at = start + late
          before = Math.sqrt((y[(at - 480)...(at - 24)]**2).mean / (y[at...(at + 480)]**2).mean)
          expect(before).to be < 0.05, "hit at #{start} by #{st}: #{before}"
        end
      end
    end

    # (the input's own reader, going faster, came to the second stroke early)
    it 'plays each of two close strokes once, going up too' do
      [[7, 20], [12, 20], [12, 25], [12, 30], [24, 30]].each do |st, gap|
        y = Numo::DFloat.cast(collect(play(bursts(2, gap * 48, 24_000)).pitch_shift(st, mode: :spectral)))
        level = ->(at) { Math.sqrt((y[at...(at + 96)]**2).mean) }
        first = level.(9000 + late)
        between = ((gap * 24)..(gap * 48 - 144)).step(48).map { |i| level.(9000 + late + i) }.max
        expect(between).to be < 0.8 * first, "#{gap} ms by #{st}: #{between / first} of the first stroke before the second"
        expect(level.(9000 + late + gap * 48)).to be > 0.6 * first, "#{gap} ms by #{st}"
      end
    end

    # (a step of the shift moved the reader by as much as it had gone since the hit)
    it 'has no click where the shift steps just after a hit, or before it' do
      x = sine(230, 40_000) * 0.5
      x[9000...9100] += bursts(1, 0, 11_000)[9000...9100] # (over before the shift steps)
      steepest = Math::PI * 230 / 48000
      [[7, 7.3], [7, 8], [7, -5], [0, 7], [24, -24], [1, 24]].each do |from, to|
        [-8, 5, 12.5, 14.6, 20].each do |ms|
          at = 9000 + late + (ms * 48).to_i
          amount = Array.new(40_000) { |i| i < at ? from : to }
          y = Numo::DFloat.cast(collect(play(x).pitch_shift(play(amount), mode: :spectral)))
          jump = y[(at - 2)..(at + 2)].diff.abs.max
          expect(jump).to be < 0.12 + steepest * ratio([from, to].max), "#{from} to #{to}, #{ms} ms after the hit: #{jump}"
        end
      end
    end

    it 'plays a hit on time when the shift steps just before it' do
      x = bursts(1, 0, 24_000)
      [[12, 0], [7, -5], [0, 12], [24, 0], [-24, 24]].each do |from, to|
        [14, 10, 5, 2].each do |ms|
          at = 9000 + late - ms * 48
          y = Numo::DFloat.cast(collect(play(x).pitch_shift(play(Array.new(24_000) { |i| i < at ? from : to }), mode: :spectral)))
          heard = (0...y.length).find { |i| y[i].abs > 0.15 }
          expect(heard).to be_within(48).of(9000 + late), "#{from} to #{to}, #{ms} ms before: #{heard.inspect}"
        end
      end
    end

    # (it went from the input at rest to more than all of it at once, and fell
    # out where a faster shift shortened a fade under way)
    it 'has no click where the shift steps before a hit, at any phase, alone or the second of two' do
      steepest = Math::PI * 230 / 48000
      [[0, 0.5, 1], [0, 7, 1], [1, 12, 2], [1, 24, 2]].each do |from, to, hits|
        [5, 8, 12].product((0...4).to_a).each do |ms, phase|
          x = Numo::DFloat::Math.sin(Numo::DFloat.new(16_000).seq * (2 * Math::PI * 230 / 48000) + phase * Math::PI / 4) * 0.5
          hits.times { |k| x[(9000 - 1440 * k)...(9100 - 1440 * k)] += bursts(1, 0, 11_000)[9000...9100] * 3 }
          at = 9000 + late - ms * 48
          jump, usual = [to, from].map { |then_by|
            node = play(x).pitch_shift(play(Array.new(16_000) { |i| i < at ? from : then_by }), mode: :spectral)
            y = collect(node)
            expect(heard(node)).to eq(hits)
            Numo::DFloat.cast(y)[(at - 2)..(at + 2)].diff.abs.max
          }
          expect(jump).to be < usual + steepest * ratio([from, to].max), "#{from} to #{to}, #{ms} ms before, phase #{phase}: #{jump}, without the step #{usual}"
        end
      end
    end

    it 'keeps a held note level after a hit with a long window' do
      x = sine(330, 40_000) * 0.4
      x[16_000...16_100] += bursts(1, 0, 11_000)[9000...9100] * 3
      node = play(x).pitch_shift(-5, mode: :spectral, window: 0.2)
      at = 16_000 + node.latency
      y = Numo::DFloat.cast(collect(node))
      expect(heard(node)).to eq(1)
      turn = Numo::NMath.exp(Numo::DComplex.new(480).seq * Complex(0, -2 * Math::PI * 330 * ratio(-5) / 48000))
      levels = (6..40).map { |ms| (y[(at + ms * 48)...(at + ms * 48 + 480)] * turn).mean.abs * 2 / 0.4 }
      expect(levels.min).to be > 0.8
    end

    it 'keeps the strokes of a roll apart' do
      x = bursts(8, 1440, 40_000) # (30 ms)
      y = Numo::DFloat.cast(collect(play(x).pitch_shift(-5, mode: :spectral)))
      8.times do |k|
        at = 9000 + 1440 * k + late
        expect((y[at...(at + 240)]**2).mean).to be > 5 * (y[(at - 192)...(at - 24)]**2).mean, "stroke #{k}"
      end
    end
  end

  describe ':voice' do
    # A sung vowel: harmonics of +hz+ under formants that stay where they are.
    def vowel(hz)
      (1..(12_000 / hz).to_i).sum { |k|
        f = hz * k
        sine(f) * [[700, 130, 1.0], [1220, 150, 0.6], [2600, 220, 0.25]].sum { |c, w, a| a / (1 + ((f - c) / w.to_f)**2) }
      } * 0.2
    end

    # Its level in half octaves from 300 Hz up, in dB.
    def shape(x)
      power = Numo::Pocketfft.rfft(Numo::DFloat.cast(x[24_000...72_000])).abs**2
      levels = (0..6).map { |b| 10 * Math.log10(power[(300 * 2**(b / 2.0)).to_i...(300 * 2**((b + 1) / 2.0)).to_i].sum) }
      levels.map { |v| v - levels.max }
    end

    it 'keeps the vowel where :spectral moves it, at the note asked for' do
      [7, -5].each do |st|
        sung = vowel(150)
        wanted = shape(vowel(150 * ratio(st)))
        off = %i[voice spectral].to_h { |mode|
          y = collect(play(sung).pitch_shift(st, mode: mode))
          expect(junk(y[24_000...88_000], (1..(12_000 / 150 / ratio(st)).to_i).map { |k| 150 * k * ratio(st) })).to be < -28, "#{mode} #{st}"
          [mode, Math.sqrt(shape(y).zip(wanted).sum { |a, b| (a - b)**2 } / 7)]
        }
        expect(off[:voice]).to be < 5, "by #{st}: #{off}"
        expect(off[:voice]).to be < 0.6 * off[:spectral], "by #{st}: #{off}"
      end
    end

    it 'doesn\'t raise a quiet sound under highs that leave the range or move' do
      x = sine(13_000) * 0.3 + sine(200) * 0.001
      [7, 12].each do |st|
        y = Numo::DFloat.cast(collect(play(x).pitch_shift(st, mode: :voice))[24_000...72_000])
        turn = Numo::DFloat.new(48_000).seq * (2 * Math::PI * 200 * ratio(st) / 48000)
        hum = 2 * Math.hypot((y * Numo::NMath.cos(turn)).mean, (y * Numo::NMath.sin(turn)).mean)
        expect(hum).to be_between(0.0003, 0.002), "by #{st}: #{hum}"
      end
    end

    it 'keeps the level of a lone partial, however far it moves' do
      [600, 3000].each do |hz|
        y = collect(play(sine(hz) * 0.4).pitch_shift(7, mode: :voice))[24_000...72_000]
        expect(Math.sqrt((y**2).mean * 2)).to be_within(0.04).of(0.4), "#{hz} Hz"
      end
    end
  end

  describe 'channels, and buffers' do
    it 'moves every channel together: one at the side keeps its level ratio' do
      x = bursts(3, 9000, 48_000) + saw(110, 48_000)
      b = MB::Sound.channels(play(x), play(x * 0.25)).pitch_shift(7, mode: :spectral)
      l, r = [[], []]
      60.times { l << b.left.sample(800).dup; r << b.right.sample(800).dup }
      l, r = SpecBuffers.join(l), SpecBuffers.join(r)
      expect(l.abs.max).to be > 0.3
      expect((l * 0.25 - r).abs.max).to be < 1e-6
    end

    it 'gives the same samples at any buffer size' do
      x = bursts(3, 7000, 40_000) + saw(110, 40_000)
      %i[spectral voice].each do |mode|
        make = -> { play(x).pitch_shift(3.hz.lfo.at(-9..12), mix: 2.hz.lfo.at(0..1), mode: mode) }
        ref = collect(make.())
        [[37, 511], [128], [4096]].each { |s| expect(collect(make.(), s)).to eq(ref), "#{mode} at #{s}" }
      end
    end

    it 'gives the same samples as its Ruby mirror, to 1e-6' do
      x = bursts(2, 5000, 17_000) + (sine(220, 17_000) + sine(331, 17_000)) * 0.1
      amounts = { spectral: [7, -5, 0, 24, -> { 9.hz.lfo.at(-7..7) }], voice: [12] }
      amounts.each do |mode, list|
        list.product([1, 2]).each do |st, channels|
          run = -> {
            nodes = Array.new(channels) { |c| play(x * (1 - 0.4 * c)) }
            input = channels == 1 ? nodes[0] : MB::Sound.channels(*nodes)
            outs = input.pitch_shift(st.respond_to?(:call) ? st.call : st, mode: mode, mix: 0.8).outputs
            Array.new(45) { outs.map { |o| o.sample(400).dup } }.transpose.map { |v| SpecBuffers.join(v) }
          }
          c = run.()
          ruby = MB::Sound::Kernels.with(:ruby) { run.() }
          expect(c.zip(ruby).map { |a, b| (a - b).abs.max }.max).to be < 1e-6, "#{mode} #{st} on #{channels}"
        end
      end
    end

    it 'plays out what it holds when its input ends, then ends' do
      x = sine(300, 24_000) * 0.5
      [-24, 0, 7].each do |st|
        y = collect(play(x).pitch_shift(st, mode: :spectral))
        expect(y.length).to eq(24_000 + late)
        expect(y[(24_000 + late - 1200)..].abs.max).to be > 0.2, "by #{st}"
      end
    end

    it 'may sleep once nothing it holds can sound' do
      node = play(Numo::DFloat.zeros(40_000).tap { |x| x[0...4800] = sine(220, 4800) * 0.5 }).pitch_shift(7, mode: :spectral)
      12.times { node.sample(800) }
      expect(node.sleep_ready?).to eq(false)
      20.times { node.sample(800) }
      expect(node.sleep_ready?).to eq(true)
      expect(node.sample(800).abs.max).to be < 1e-4
    end

    it 'refuses buffers and settings that don\'t fit' do
      link = 110.hz.saw.pitch_shift(7, mode: :spectral).link
      names = %i[@ring @sums @state @settings @spectral_state @spectral_settings @turn @tables]
      run = ->(**given) {
        rest = names.map { |v| given[v] || link.instance_variable_get(v).dup }
        MB::Sound::FastDelay.spectral_shift([Numo::SFloat.zeros(600)], [Numo::SFloat.zeros(600)], 7, 1.0, *rest, given.fetch(:work) { link.instance_variable_get(:@work) }, MB::Sound::DelayLine::SINC_KERNEL)
      }
      expect(run.()).to eq(600)
      expect { run.(work: described_class::Room.new(Numo::DFloat.zeros(100))) }.to raise_error(ArgumentError, /pitch shifter/)
      names.each { |v| expect { run.(v => link.instance_variable_get(v)[0...3].dup) }.to raise_error(ArgumentError, /pitch shifter/), v.to_s }
      { size: 1000, reach: 8192, hop: 0, spread: 0, keep: -1, pre: Float::NAN }.each do |name, v|
        bad = link.instance_variable_get(:@spectral_settings).dup
        bad[MB::Sound::GraphNode::PitchShifter::SPECTRAL_SETTINGS[name]] = v
        expect { run.('@spectral_settings': bad) }.to raise_error(ArgumentError, /don't fit|out of range/), name.to_s
      end
    end
  end

  describe 'the word' do
    it 'says what it takes, and prints itself as Ruby that rebuilds it' do
      s = 110.hz.saw
      expect { s.pitch_shift(7, mode: :spectral, window: 0.01) }.to raise_error(ArgumentError, /0.04 to 0.2 seconds in mode :spectral/)
      expect { s.pitch_shift(7, mode: :vocoder) }.to raise_error(ArgumentError, /mode: is :splice, :spectral, :voice/)
      [s.pitch_shift(7, mode: :spectral), s.stereo.pitch_shift(-5, mode: :voice, window: 170.ms, mix: 0.5)].each do |node|
        text = node.to_ruby
        expect(text).to match(/mode: :(spectral|voice)/)
        again = MB::Sound.instance_eval(text)
        expect(again.to_ruby).to eq(text)
        expect(again.outputs[0].sample(4800)).to eq(node.outputs[0].sample(4800))
      end
      expect(s.pitch_shift(7, mode: :voice).to_s).to include('voice')
    end
  end
end
