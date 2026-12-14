RSpec.describe(MB::Sound::GraphNode::FrequencyShifter, :aggregate_failures) do
  let(:klass) { MB::Sound::GraphNode::FrequencyShifter }

  def collect(node, total, size = 800)
    sizes = Array(size).cycle
    out = []
    n = 0
    while n < total
      len = [sizes.next, total - n].min
      buf = node.sample(len)
      break if buf.nil?
      out << buf.dup
      n += buf.length
    end
    SpecBuffers.join(out)
  end

  def collect_stereo(bundle, total, size = 800)
    sizes = Array(size).cycle
    l = []
    r = []
    n = 0
    while n < total
      len = [sizes.next, total - n].min
      a = bundle.outputs[0].sample(len)
      b = bundle.outputs[1].sample(len)
      break if a.nil? || b.nil?
      l << a.dup
      r << b.dup
      n += a.length
    end
    [SpecBuffers.join(l), SpecBuffers.join(r)]
  end

  # The amplitude of the +hz+ component of +x+ (Hann-windowed DFT at one
  # frequency, scaled so a full-scale sine reads 1).
  def amplitude(x, hz, rate = 48000)
    x = Numo::DFloat.cast(x)
    n = x.length
    t = Numo::DFloat.new(n).seq
    w = 0.5 - 0.5 * Numo::NMath.cos(2 * Math::PI * t / n)
    ph = 2 * Math::PI * hz / rate * t
    re = (x * w * Numo::NMath.cos(ph)).sum
    im = (x * w * Numo::NMath.sin(ph)).sum
    2 * Math.sqrt(re**2 + im**2) / w.sum
  end

  def db(v)
    20 * Math.log10(v)
  end

  describe 'shifting' do
    it 'moves a sine up by hz, leaving the lower sideband more than 54 dB down from 50 Hz to 15 kHz' do
      [[50, 40], [100, 100], [440, 100], [1000, 250], [5000, -1000], [12000, 2000], [15000, -300]].each do |f, sh|
        y = collect(f.hz.sine.freq_shift(sh), 48000)[24000..]
        want = amplitude(y, f + sh)
        other = amplitude(y, f - sh)
        expect(want).to be_within(0.01).of(1), "#{f} Hz by #{sh}: level #{want}"
        expect(db(other / want)).to be < -54, "#{f} Hz by #{sh}: other sideband #{db(other / want).round(1)} dB"
        expect(amplitude(y, f)).to be < 1e-3, "#{f} Hz by #{sh}: the input frequency #{amplitude(y, f)}"
      end
    end

    it 'shifts down with a negative hz or output: :down, and both ways with per-channel values' do
      neg = collect(1000.hz.sine.freq_shift(-200), 48000)[24000..]
      down = collect(1000.hz.sine.freq_shift(200, output: :down), 48000)[24000..]
      expect(amplitude(neg, 800)).to be_within(0.01).of(1)
      expect(down).to eq(neg)

      # A mono input becomes stereo, up left and down right, either way
      up, dn = collect_stereo(1000.hz.sine.freq_shift(200, output: MB::Sound.channels(:up, :down)), 48000)
      expect(amplitude(up[24000..], 1200)).to be_within(0.01).of(1)
      expect(amplitude(dn[24000..], 800)).to be_within(0.01).of(1)
      expect(up).to eq(collect(1000.hz.sine.freq_shift(200), 48000))
      expect(dn).to eq(collect(1000.hz.sine.freq_shift(-200), 48000))
      expect(collect_stereo(1000.hz.sine.freq_shift(MB::Sound.channels(200, -200)), 48000)).to eq([up, dn])
    end

    it 'reads one sweeping hz node in both shifters of output: channels(:up, :down), and prints it back' do
      lfo = 0.5.hz.lfo.at(-40..40)
      both = 1000.hz.sine.freq_shift(lfo, output: MB::Sound.channels(:up, :down))
      up, dn = collect_stereo(both, 24000)
      expect(up).to eq(collect(1000.hz.sine.freq_shift(0.5.hz.lfo.at(-40..40)), 24000))
      expect(dn).to eq(collect(1000.hz.sine.freq_shift(0.5.hz.lfo.at(-40..40), output: :down), 24000))

      code = 1000.hz.sine.freq_shift(4, output: MB::Sound.channels(:up, :down)).to_ruby
      expect(code).to eq('1000.hz.sine.freq_shift(4, output: per_channel(:up, :down))')
      expect(MB::Sound.instance_eval(code).to_ruby).to eq(code)
    end

    it 'takes a Pitch as its frequency (not as a sine)' do
      y = collect(1000.hz.sine.freq_shift(300.hz), 48000)[24000..]
      expect(amplitude(y, 1300)).to be_within(0.01).of(1)
    end

    it 'passes through zero smoothly with a moving frequency node' do
      # (a 2 Hz LFO between -100 and 100 Hz: the shift turns around twice a cycle)
      y = collect(1000.hz.sine.freq_shift(2.hz.lfo.at(-100..100)), 48000)
      step = (y[1..] - y[0...-1]).abs.max
      # (a sine at 1100 Hz moves at most 2 pi 1100 / 48000 = 0.144 per sample)
      expect(step).to be < 0.15
      # (past the network's start, the analytic signal's envelope is 1)
      expect(y[4800..].abs.max).to be < 1.01
    end

    it 'mixes linearly with the input' do
      dry = collect(1000.hz.sine, 4800)
      expect(collect(1000.hz.sine.freq_shift(100, mix: 0), 4800)).to eq(dry)

      half = collect(1000.hz.sine.freq_shift(100, mix: 0.5), 48000)[24000..]
      expect(amplitude(half, 1000)).to be_within(0.01).of(0.5)
      expect(amplitude(half, 1100)).to be_within(0.01).of(0.5)

      node_mix = collect(1000.hz.sine.freq_shift(100, mix: 0.5.constant), 48000)[24000..]
      expect(node_mix).to eq(half)
    end

    it 'gives a barber-pole phasing with a small shift at mix 0.5' do
      # (dry plus a copy 2 Hz higher: every frequency beats at 2 Hz, so a
      # held tone's level swings between 0 and 1 twice a second)
      y = collect(1000.hz.sine.freq_shift(2, mix: 0.5), 96000)[48000..]
      env = (0...48).map { |k| y[(k * 1000)...((k + 1) * 1000)].abs.max }
      expect(env.max).to be > 0.95
      expect(env.min).to be < 0.1
    end

    it 'raises for bad settings' do
      expect { 100.hz.sine.freq_shift(10, output: :sideways) }.to raise_error(ArgumentError, /output: is :up, :down \(got :sideways\)/)
      expect { 100.hz.sine.freq_shift(10, output: :both) }.to raise_error(ArgumentError, /output: channels\(:up, :down\).*channels\(4, -4\)/)
      expect { 100.hz.sine.freq_shift(10, mix: 2) }.to raise_error(ArgumentError, /mix is 0..1/)
      expect { 100.hz.sine.freq_shift(Float::NAN) }.to raise_error(ArgumentError, /hz must be a finite number or a node/)
      expect { klass.new(100.hz.sine, 10, direction: :left) }.to raise_error(ArgumentError, /direction is :up or :down/)
    end

    it 'ends with its input or a node setting' do
      short = MB::Sound::ArrayInput.new(data: [Numo::SFloat.ones(1000)])
      expect(collect(short.freq_shift(50), 4800).length).to eq(1000)
      expect(collect(100.hz.sine.freq_shift(20.constant.until(500.samples)), 4800).length).to eq(500)
    end
  end

  describe 'kernel' do
    let(:rng) { Random.new(23) }

    def noise(n, scale = 1.0, offset = 0.0)
      Numo::SFloat.cast(Array.new(n) { (rng.rand - 0.5) * scale + offset })
    end

    it 'matches its Ruby mirror within 1e-6 for numeric and moving settings, states included' do
      coeffs = MB::Sound::Filter::HilbertIIR.new(sample_rate: 48000).allpass_coefficients
      [
        [noise(500), 137.0, 1.0, 1.0],
        [noise(500), noise(500, 800), -1.0, noise(500, 1, 0.5)],
        [noise(300), noise(300, 40000, 0), 1.0, 0.25],
      ].each do |x, hz, sign, mix|
        st_c = Numo::DFloat.zeros(2 * coeffs.length + 2)
        st_r = st_c.dup
        2.times do
          out_c = MB::Sound::FastFilter.freq_shift(Numo::SFloat.zeros(x.length), x, hz, sign, mix, coeffs, st_c, 48000)
          out_r = klass.process_ruby(Numo::SFloat.zeros(x.length), x, hz, sign, mix, coeffs, st_r, 48000)
          expect((out_c - out_r).abs.max).to be <= 1e-6
          expect((st_c - st_r).abs.max).to be <= 1e-9
        end
      end
    end

    it 'raises for a wrong state or coefficients' do
      coeffs = MB::Sound::Filter::HilbertIIR.new.allpass_coefficients
      x = Numo::SFloat.zeros(10)
      expect { MB::Sound::FastFilter.freq_shift(x.dup, x, 1, 1, 1, coeffs, Numo::DFloat.zeros(3), 48000) }.to raise_error(ArgumentError, /state/)
      expect { MB::Sound::FastFilter.freq_shift(x.dup, x, 1, 1, 1, coeffs[0...5], Numo::DFloat.zeros(12), 48000) }.to raise_error(ArgumentError, /coefficients/)
    end

    it 'flushes tiny states to zero after its input goes silent' do
      sig = MB::Sound::ArrayInput.new(data: [Numo::SFloat.ones(100)]).and_then(MB::Sound.silence(10))
      node = sig.freq_shift(30)
      collect(node, 48000 * 3)
      st = node.instance_variable_get(:@state)
      expect(st[0...(st.length - 2)].abs.max).to eq(0)
    end
  end

  describe 'buffer sizes and rebuilds' do
    it 'gives the same samples at any buffer size with a moving frequency and mix' do
      mk = -> { 330.hz.saw.freq_shift(0.7.hz.lfo.at(-300..300), mix: 3.hz.lfo.at(0.2..1)) }
      a = collect(mk.(), 24000)
      expect(collect(mk.(), 24000, [1, 7, 128, 33, 367])).to eq(a)
    end

    it 'carries its states and phase into a rebuilt shifter' do
      old = 330.hz.saw.freq_shift(123)
      collect(old, 1000)
      st = old.instance_variable_get(:@state).dup
      fresh = 330.hz.saw.freq_shift(123)
      fresh.carry_adopt(old)
      expect(fresh.instance_variable_get(:@state)).to eq(st)
      expect(old.instance_variable_get(:@state).abs.max).to eq(0)
      expect(MB::Sound::NodeTraits.of(fresh).carry).to eq(:adopt)
    end

    it 'rebuilds its network at a new sample rate' do
      node = 1000.hz.sine.freq_shift(250)
      node.sample_rate = 96000
      y = collect(node, 96000)[48000..]
      expect(amplitude(y, 1250, 96000)).to be_within(0.01).of(1)
      expect(db(amplitude(y, 750, 96000))).to be < -50
    end
  end

  describe 'params and printing' do
    it 'lists its settings with ranges and prints itself as Ruby' do
      node = 110.hz.saw.freq_shift(0.05.hz.lfo.at(-40..40), mix: 0.5)
      expect(node.params[:mix]).to eq(0.5)
      expect(node.param_info[:hz].range).to eq(-2000.0..2000.0)
      expect(node.to_ruby).to eq('110.hz.saw.freq_shift(0.05.hz.lfo.at(-40..40), mix: 0.5)')
      # (one canonical form: the short name)
      expect(110.hz.saw.frequency_shift(-150).to_ruby).to eq('110.hz.saw.freq_shift(-150)')
      expect(node.to_s).to eq('FrequencyShifter up node Hz, mix 0.5')
    end
  end

  describe '#shifted' do
    it 'shifts back down: an empty effect gives the input frequency back' do
      y = collect(1000.hz.sine.shifted(300) { |s| s }, 48000)[24000..]
      expect(amplitude(y, 1000)).to be_within(0.01).of(1)
      expect(db(amplitude(y, 1600))).to be < -50
      expect(db(amplitude(y, 1300))).to be < -50
    end

    it "moves the effect's response down by hz on the input" do
      # (a narrow notch at 2000 Hz in the shifted signal lands on 1500 Hz)
      fx = ->(s) { s.filter(:notch, cutoff: 2000, quality: 4) }
      notched = collect(1500.hz.sine.shifted(500) { |s| fx.(s) }, 48000)[24000..]
      passed = collect(3000.hz.sine.shifted(500) { |s| fx.(s) }, 48000)[24000..]
      bare = collect(2000.hz.sine.then { |s| fx.(s) }, 48000)[24000..]
      expect(db(amplitude(notched, 1500))).to be < -30
      expect(amplitude(passed, 3000)).to be > 0.95
      expect(db(amplitude(bare, 2000))).to be < -30
    end

    it 'hands a bundle to the block whole and shifts each channel back' do
      got = nil
      out = 1000.hz.sine.stereo.shifted(200) { |s| got = s; s.swap }
      expect(got).to be_a(MB::Sound::GraphNode::Channels)
      expect(out.channel_count).to eq(2)
      l, r = collect_stereo(out, 48000)
      expect(amplitude(l[24000..], 1000)).to be_within(0.01).of(1)
      expect(amplitude(r[24000..], 1000)).to be_within(0.01).of(1)
    end

    it 'takes a node frequency for both shifters, and prints as a build block' do
      sweep = 0.5.hz.lfo.at(100..400)
      out = 1000.hz.sine.shifted(sweep) { |s| s }
      y = collect(out, 48000)[24000..]
      expect(amplitude(y, 1000)).to be_within(0.02).of(1)
      expect(out.to_ruby).to eq("1000.hz.sine.freq_shift(0.5.hz.lfo.at(100..400)) { |s|\n  s\n}")
    end

    it 'is freq_shift with a block, sample for sample' do
      a = collect(1000.hz.sine.shifted(300) { |s| s.lp1(2000) }, 9600)
      b = collect(1000.hz.sine.freq_shift(300) { |s| s.lp1(2000) }, 9600)
      expect(a).to eq(b)
    end

    it 'shifts back by back: when given, leaving the difference' do
      y = collect(1000.hz.sine.freq_shift(300, back: 250) { |s| s }, 48000)[24000..]
      expect(amplitude(y, 1050)).to be_within(0.01).of(1)
      expect(amplitude(y, 1000)).to be < 0.01
      expect { 100.hz.sine.freq_shift(10, back: 5) }.to raise_error(ArgumentError, /back: is the shift back after a block/)
    end

    it 'takes per-channel hz and back: values, each channel shifted back by its own' do
      out = 1000.hz.sine.freq_shift(MB::Sound.channels(300, 310), back: MB::Sound.channels(250, 330)) { |s| s }
      l, r = collect_stereo(out, 48000)
      expect(amplitude(l[24000..], 1050)).to be_within(0.01).of(1)
      expect(amplitude(r[24000..], 980)).to be_within(0.01).of(1)

      got = nil
      sp = 1000.hz.sine.stereo.freq_shift(MB::Sound.spread(200..400)) { |s| got = s; s }
      expect(got).to be_a(MB::Sound::GraphNode::Channels)
      l, r = collect_stereo(sp, 48000)
      expect(amplitude(l[24000..], 1000)).to be_within(0.01).of(1)
      expect(amplitude(r[24000..], 1000)).to be_within(0.01).of(1)
    end

    it 'prints the block form back as Ruby that rebuilds it' do
      build = -> { 1000.hz.sine.stereo.freq_shift(MB::Sound.channels(300, 310), back: 250) { |s| s.swap } }
      code = build.().to_ruby
      expect(code).to eq("1000.hz.sine.stereo.freq_shift(per_channel(300, 310), back: 250) { |s|\n  s.swap\n}")
      again = MB::Sound.instance_eval(code)
      expect(again.to_ruby).to eq(code)
      expect(collect_stereo(again, 4800)).to eq(collect_stereo(build.(), 4800))
    end

    it 'crossfades the input with the whole round trip by mix:, linearly' do
      fx = ->(s) { s.lp1(2000) }
      dry = collect(1000.hz.sine, 9600)
      wet = collect(1000.hz.sine.freq_shift(300) { |s| fx.(s) }, 9600)
      y = collect(1000.hz.sine.freq_shift(300, mix: 0.25) { |s| fx.(s) }, 9600)
      expect((y - (dry * 0.75 + wet * 0.25)).abs.max).to be < 1e-5
      expect(collect(1000.hz.sine.freq_shift(300, mix: 0) { |s| fx.(s) }, 9600)).to eq(dry)
    end

    it 'takes a node mix and per-channel mixes, on mono and stereo inputs' do
      dry = collect(1000.hz.sine, 9600)
      wet = collect(1000.hz.sine.freq_shift(300, back: 250) { |s| s }, 9600)
      node = collect(1000.hz.sine.freq_shift(300, back: 250, mix: 0.2.hz.ramp.at(0..1)) { |s| s }, 9600)
      m = collect(0.2.hz.ramp.at(0..1), 9600)
      expect((node - (dry * (1 - m) + wet * m)).abs.max).to be < 1e-5

      l, r = collect_stereo(1000.hz.sine.freq_shift(300, back: 250, mix: MB::Sound.channels(0, 1)) { |s| s }, 9600)
      expect(l).to eq(dry)
      expect((r - wet).abs.max).to be < 1e-6

      sl, sr = collect_stereo(1000.hz.sine.stereo.freq_shift(300, back: 250, mix: MB::Sound.spread(0..1)) { |s| s }, 9600)
      expect(sl).to eq(dry)
      expect((sr - wet).abs.max).to be < 1e-6
    end

    it 'delays the input by the latency the effect reports, as blend does' do
      out = 1000.hz.sine.freq_shift(300, mix: 0.5) { |s| s.limit(ceiling: -6.db, lookahead: 0.005) }
      src = 1000.hz.sine
      wet = src.freq_shift(300) { |s| s.limit(ceiling: -6.db, lookahead: 0.005) }
      expect(MB::Sound::GraphNode::BlendMethods.latency_of(wet, src)).to be >= 240 # (so the alignment is exercised)
      ref = 1000.hz.sine.blend(0.5) { |s| s.freq_shift(300) { |x| x.limit(ceiling: -6.db, lookahead: 0.005) } }
      expect(collect(out, 9600)).to eq(collect(ref, 9600))
    end

    it 'prints a block form with mix: back as Ruby that rebuilds it' do
      build = -> { 1000.hz.sine.freq_shift(300, mix: MB::Sound.channels(0.25, 0.75)) { |s| s.lp1(2000) } }
      code = build.().to_ruby
      expect(code).to eq("1000.hz.sine.freq_shift(300, mix: per_channel(0.25, 0.75)) { |s|\n  s.lp1(2000)\n}")
      expect(collect_stereo(MB::Sound.instance_eval(code), 4800)).to eq(collect_stereo(build.(), 4800))
    end

    it 'raises with a block that returns no effect, or settings the block form lacks' do
      expect { 100.hz.sine.shifted(10) { 5 } }.to raise_error(ArgumentError, /must return the effect/)
      expect { 100.hz.sine.freq_shift(10, mix: 2) { |s| s } }.to raise_error(ArgumentError, /freq_shift mix is 0..1/)
      expect { 100.hz.sine.freq_shift(10, output: MB::Sound.channels(:up, :down)) { |s| s } }.to raise_error(ArgumentError, /shifts by hz first/)
    end
  end

  # freq-shift-2: the shifter is a loop op (Plan::Loop::Op::FreqShift,
  # OP_FREQ_SHIFT in fast_loop), so each repeat of a feedback delay is
  # shifted once more (a spiral)
  describe 'inside feedback loops' do
    let(:period) { 2000 }
    let(:burst) { -> { 1000.hz.sine.at(0.5).until(0.02).and_then(0.constant) } }

    it 'equals the written-out echoes, each shifted once more' do
      loop = burst.().feedback(compensate: false) { |fb, x| x + fb.delay(period.samples, smoothing: false).freq_shift(30) * 0.7 }
      terms = [burst.()]
      (1..6).each do |k|
        s = burst.()
        k.times { s = s.delay(period.samples, smoothing: false).freq_shift(30) }
        terms << s * 0.7**k
      end
      written = terms.reduce(:+)

      n = 7 * period
      a = collect(loop, n)
      b = collect(written, n)
      expect(a.length).to eq(n)
      expect(db((a - b).abs.max / b.abs.max)).to be < -100

      # (the fourth echo 120 Hz up)
      seg = a[(4 * period)...(4 * period + 960)]
      expect(amplitude(seg, 1120)).to be > 10 * amplitude(seg, 1000)
    end

    it 'runs in the delay insert form' do
      ins = collect(burst.().delay(period.samples, feedback: 0.7, dry: 1) { |d| d.freq_shift(-40) }, 4 * period)
      seg = ins[(3 * period)...(3 * period + 960)]
      expect(amplitude(seg, 880)).to be > 10 * amplitude(seg, 1000)
    end

    it 'gives the same samples at any buffer size, in C and in the Ruby mirror' do
      build = -> {
        burst.().feedback { |fb, x| (x + fb.delay(0.01).freq_shift(3.hz.lfo.at(-60..90), mix: 0.5.hz.lfo.at(0.5..1)) * 0.8).filter(:lowpass, cutoff: 3000, quality: 0.7) }
      }
      ref = collect(build.(), 6000)
      expect(collect(build.(), 6000, [367, 1, 128])).to eq(ref)
      expect(MB::Sound::Kernels.with(:ruby) { collect(build.(), 6000, 300) }).to eq(ref)
      expect(MB::Sound::Kernels.with(:check) { collect(build.(), 6000, 500) }).to eq(ref)
    end

    it 'boosts no sustain with a shifter on the loop (flat cuts only)' do
      l = 110.hz.saw.until(0.01).and_then(0.constant).feedback { |fb, x|
        x + fb.delay(110.hz.period).filter(:lowpass, cutoff: 220, quality: 0.7).freq_shift(5) * 0.9
      }
      collect(l, 4800)
      expect(l.sustain_ratio).to be <= 1.0
    end

    # freq-shift-dc-1: the DC blocker runs as an SVF loop op before the
    # shifter's, so a spiral with an offset stays free of its tones
    it 'blocks DC inside a loop, as the written-out echoes through hp1 do' do
      src = -> { burst.() + 0.1 }
      loop = src.().feedback(compensate: false) { |fb, x| x + fb.delay(period.samples, smoothing: false).freq_shift(30, dc_block: true) * 0.7 }
      terms = [src.()]
      (1..6).each do |k|
        s = src.()
        k.times { s = s.delay(period.samples, smoothing: false).hp1(5).freq_shift(30) }
        terms << s * 0.7**k
      end
      written = terms.reduce(:+)
      n = 7 * period
      a = collect(loop, n)
      b = collect(written, n)
      expect(db((a - b).abs.max / b.abs.max)).to be < -100
    end

    it 'leaves no spiral of tones from a DC offset with dc_block: on' do
      build = ->(dc) { 0.1.constant.feedback { |fb, x| x + fb.delay(0.25).freq_shift(30, dc_block: dc) * 0.7 } }
      off = collect(build.(false), 3 * 48000)[48000..]
      on = collect(build.(true), 3 * 48000)[48000..]
      [30, 60, 90].each do |f|
        expect(amplitude(off, f)).to be > 0.03
        expect(amplitude(on, f)).to be < 0.0003
      end
    end

    it 'gives the same samples with dc_block: at any buffer size, in C and in the Ruby mirror' do
      build = -> {
        (burst.() + 0.05).feedback { |fb, x| x + fb.delay(0.01).freq_shift(3.hz.lfo.at(-60..90), dc_block: 20) * 0.8 }
      }
      ref = collect(build.(), 6000)
      expect(collect(build.(), 6000, [367, 1, 128])).to eq(ref)
      expect(MB::Sound::Kernels.with(:ruby) { collect(build.(), 6000, 300) }).to eq(ref)
      expect(MB::Sound::Kernels.with(:check) { collect(build.(), 6000, 500) }).to eq(ref)
    end

    it 'raises for complex loop signals' do
      c = 1000.hz.sine.until(0.01).hilbert_iir.feedback { |fb, x| x + fb.delay(0.01).freq_shift(10) * 0.5 }
      expect { c.sample(800) }.to raise_error(ArgumentError, /complex signals only through .*FrequencyShifter/)
    end
  end

  # freq-shift-dc-1: DC comes out of the shifter as a tone at the shift
  # unless dc_block: highpasses the input first
  describe 'dc_block:' do
    it 'turns 0.1 of DC into a 100 Hz tone without it, and blocks it with it' do
      off = collect(0.1.constant.freq_shift(100), 96000)[48000..]
      on = collect(0.1.constant.freq_shift(100, dc_block: true), 96000)[48000..]
      expect(db(amplitude(off, 100))).to be_within(0.5).of(-17)
      expect(db(amplitude(on, 100))).to be < -100
    end

    it 'keeps the shifted tone of 20, 50, and 100 Hz inputs within 0.3 dB' do
      [20, 50, 100].each do |f|
        on = collect(f.hz.sine.at(0.5).freq_shift(100, dc_block: true), 96000)[48000..]
        expect(db(amplitude(on, f + 100) / 0.5)).to be_within(0.3).of(0)
      end
    end

    it 'is bit for bit the same as an hp1 before the shifter, and off by default' do
      a = collect(110.hz.saw.at(0.3).freq_shift(70, dc_block: 12), 4000)
      b = collect(110.hz.saw.at(0.3).hp1(12).freq_shift(70), 4000)
      expect(a).to eq(b)
      expect(klass.new(110.hz.saw, 70).dc_block).to be_nil
      expect(klass.new(110.hz.saw, 70, dc_block: true).dc_block).to eq(5.0)
    end

    it 'gives the same samples at any buffer size and in the Ruby mirror' do
      build = -> { (110.hz.saw.at(0.3) + 0.2).freq_shift(-40, dc_block: true, mix: 0.7) }
      ref = collect(build.(), 4000)
      expect(collect(build.(), 4000, [367, 1, 128])).to eq(ref)
      expect(MB::Sound::Kernels.with(:ruby) { collect(build.(), 4000, 300) }).to eq(ref)
    end

    it 'blocks DC in both shifters of the block form' do
      out = collect(110.hz.sine.at(0.3).freq_shift(200, dc_block: true) { |s| s + 0.1 }, 96000)[48000..]
      expect(amplitude(out, 200)).to be < 1e-4
      plain = collect(110.hz.sine.at(0.3).freq_shift(200) { |s| s + 0.1 }, 96000)[48000..]
      expect(amplitude(plain, 200)).to be > 0.05
    end

    it 'prints and rebuilds as Ruby with the option' do
      node = 110.hz.saw.freq_shift(100, dc_block: true)
      expect(node.to_ruby).to include('dc_block: true')
      expect(node.to_s).to include('DC block 5')
    end

    it 'raises for other values' do
      expect { 110.hz.saw.freq_shift(10, dc_block: :yes) }.to raise_error(ArgumentError, /dc_block: is true/)
      expect { 110.hz.saw.freq_shift(10, dc_block: -5) }.to raise_error(ArgumentError, /positive cutoff/)
    end
  end
end
