require 'fileutils'

require_relative '../../../../support/graph_sweep'

RSpec.describe(MB::Sound::GraphNode::Convolver, :aggregate_failures) do
  # Direct convolution in double precision (the reference).
  def direct(x, h)
    x = Numo::DFloat.cast(x)
    h = Numo::DFloat.cast(h)
    y = Numo::DFloat.zeros(x.length + h.length - 1)
    h.length.times { |j| y[j...(j + x.length)] += x * h[j] if h[j] != 0 }
    y
  end

  def pad(a, n)
    z = Numo::DFloat.zeros(n)
    z[0...[a.length, n].min] = a[0...[a.length, n].min]
    z
  end

  def noise(n, seed)
    rng = Random.new(seed)
    Numo::SFloat[*Array.new(n) { rng.rand - 0.5 }]
  end

  def impulse(len, seed, decay: len / 4.0)
    rng = Random.new(seed)
    Numo::DFloat[*Array.new(len) { |i| (rng.rand - 0.5) * Math.exp(-i / decay) }]
  end

  def input(data)
    MB::Sound::ArrayInput.new(data: [data])
  end

  # Every output's samples until all end, at buffer size +bs+.
  def render(node, bs)
    outs = node.respond_to?(:outputs) ? node.outputs : [node]
    res = outs.map { [] }
    loop do
      bufs = outs.map { |o| o.sample(bs) }
      break if bufs.all?(&:nil?)
      bufs.each_with_index { |b, i| res[i] << b.dup if b }
    end
    res.map { |r| Numo::DFloat.cast(r[0].concatenate(*r[1..])) }
  end

  # Peak-relative error in dB.
  def error_db(y, ref)
    n = [y.length, ref.length].max
    20 * Math.log10((pad(y, n) - pad(ref, n)).abs.max / ref.abs.max + 1e-300)
  end

  let(:sizes) { [1, 128, 800, *slow_tier([367, 64])] }

  describe 'against a direct convolution' do
    it 'matches within -140 dB at every buffer size, bit for bit across sizes (mono, short and long impulses)' do
      x = noise(3000, 1)
      # (default plan edges: the 128-tap head, the 128 and 1024 levels, the
      # spread 8192 level from 16384 and its second partition)
      [[20, 64], [64, 64], [65, 64], [128, 64], [129, 64], [2000, 128], [128, nil], [129, nil], [1024, nil], [1025, nil], [16_384, nil], [16_385, nil], [24_577, nil]].each do |len, part|
        h = impulse(len, len)
        ref = direct(x, h)
        outs = sizes.map { |bs| render(input(x).convolve(h, wet: 1, normalize: false, partition: part), bs)[0] }
        outs.each_with_index do |y, i|
          expect(y.length).to eq(ref.length), "length #{len}, buffer #{sizes[i]}"
          expect(error_db(y, ref)).to be < -140, "length #{len}, partition #{part.inspect}, buffer #{sizes[i]}"
          expect(y).to eq(outs[0]), "length #{len}, buffer #{sizes[i]} vs #{sizes[0]}"
        end
      end
    end

    it 'runs mono to stereo, stereo, and true stereo impulses' do
      xl = noise(1500, 2)
      xr = noise(1200, 3)
      h = Array.new(4) { |c| impulse(900 + 50 * c, 10 + c) }
      n = 1500 + 1050 - 1
      cases = {
        'mono to stereo' => [[xl], h[0..1], [pad(direct(xl, h[0]), n), pad(direct(xl, h[1]), n)]],
        'stereo, one impulse' => [[xl, xr], h[0..0], [direct(xl, h[0]), direct(xr, h[0])]],
        'stereo, two impulses' => [[xl, xr], h[0..1], [direct(xl, h[0]), direct(xr, h[1])]],
        'true stereo' => [[xl, xr], h, [pad(direct(xl, h[0]), n) + pad(direct(xr, h[2]), n), pad(direct(xl, h[1]), n) + pad(direct(xr, h[3]), n)]],
        'mono into true stereo' => [[xl], h, [pad(direct(xl, h[0]), n) + pad(direct(xl, h[2]), n), pad(direct(xl, h[1]), n) + pad(direct(xl, h[3]), n)]],
      }
      cases.each do |name, (xs, irs, refs)|
        outs = [1, 128, 800].map { |bs|
          ins = xs.map { |x| input(x) }
          src = ins.length == 1 ? ins[0] : MB::Sound::GraphNode::Channels.new(ins)
          render(src.convolve(irs, wet: 1, normalize: false, partition: 128), bs)
        }
        outs.each do |ys|
          expect(ys.length).to eq(2), name
          ys.zip(refs).each { |y, r| expect(error_db(y, r)).to be < -140, name }
          expect(ys).to eq(outs[0]), name
        end
      end
    end
  end

  it 'has no latency: a one-sample impulse returns the input from sample 0' do
    x = noise(500, 4)
    [nil, 32].each do |part|
      [1, 128].each do |bs|
        y = render(input(x).convolve(Numo::DFloat[1.0], wet: 1, partition: part), bs)[0]
        expect(y).to eq(Numo::DFloat.cast(x))
      end
    end
    # a long impulse starting with a 1: the first sample is the input's first
    h = impulse(5000, 5)
    h[0] = 1
    y = render(input(x).convolve(h, wet: 1, normalize: false), 1)[0]
    expect(y[0]).to eq(x[0])
  end

  it 'rings for the impulse length after the input ends, and lines up inputs ending at different times' do
    h = impulse(700, 6)
    xl = noise(1000, 7)
    xr = noise(300, 8)
    ys = render(MB::Sound::GraphNode::Channels.new([input(xl), input(xr)]).convolve([h, h], wet: 1, normalize: false), 128)
    expect(ys.map(&:length)).to eq([1699, 1699])
    expect(error_db(ys[1], direct(xr, h))).to be < -140
  end

  describe 'options' do
    let(:x) { noise(2000, 9) }
    let(:h) { impulse(1000, 10) }

    it 'normalizes to unit energy per output by default and applies gain' do
      y = render(input(x).convolve(h, wet: 1), 128)[0]
      ref = direct(x, h / Math.sqrt((h**2).sum))
      expect(error_db(y, ref)).to be < -130
      y6 = render(input(x).convolve(h, wet: 1, gain: -6.db), 128)[0]
      expect((y6 - y * 10**(-0.3)).abs.max).to be < 1e-6
    end

    it 'defaults to the convolution alone at -10 dB (no dry), also as #ir' do
      wet = render(input(x).convolve(h, wet: 1), 128)[0]
      y = render(input(x).convolve(h), 128)[0]
      expect((y - wet * 10**-0.5).abs.max).to be < 1e-6
      expect(render(input(x).ir(h), 128)[0]).to eq(y)
      expect(input(x).ir(h).to_ruby).to include('.convolve(nil)') # (an alias prints as the method)
    end

    it 'mixes dry and wet with equal power (mix:), or by wet: and dry: levels' do
      wet = render(input(x).convolve(h, wet: 1), 128)[0]
      mixed = render(input(x).convolve(h, mix: 0.25), 128)[0]
      ref = pad(wet, wet.length) * Math.sqrt(0.25) + pad(Numo::DFloat.cast(x), wet.length) * Math.sqrt(0.75)
      expect((mixed - ref).abs.max).to be < 1e-6
      both = render(input(x).convolve(h, wet: -6.db, dry: 1), 128)[0]
      expect((both - (wet * 10**(-0.3) + pad(Numo::DFloat.cast(x), wet.length))).abs.max).to be < 1e-6
      expect(render(input(x).convolve(h, mix: 0), 128)[0][0...2000]).to eq(Numo::DFloat.cast(x))
    end

    it 'takes a node mix' do
      y = render(input(x).convolve(h, mix: 0.5.constant), 128)[0]
      z = render(input(x).convolve(h, mix: 0.5), 128)[0]
      expect((y - z).abs.max).to be < 1e-6
    end

    it 'delays the impulse by predelay and truncates it with a fade' do
      y = render(input(x).convolve(h, wet: 1, normalize: false, predelay: 100.samples), 128)[0]
      expect(error_db(y, direct(x, pad(Numo::DFloat.zeros(100).concatenate(h), 1100)))).to be < -140
      expect(y[0...100].abs.max).to be < 1e-12 # (FFT rounding)

      t = render(input(x).convolve(h, wet: 1, normalize: false, length: 400.samples, fade: 100.samples), 128)[0]
      hh = h[0...400].dup
      win = (Numo::NMath.cos((Numo::DFloat.new(100).seq(0.5) / 100) * Math::PI) + 1) * 0.5
      hh[300..] = hh[300..] * win
      expect(t.length).to eq(2000 + 399)
      expect(error_db(t, direct(x, hh))).to be < -140
      expect(render(input(x).convolve(h, wet: 1, trim: 400.samples, fade: 100.samples, normalize: false), 128)[0]).to eq(t)
      expect { input(x).convolve(h, length: 1, trim: 1) }.to raise_error(ArgumentError, /not both/)
    end

    it 'reverses, fades in, and decays the kept impulse before normalizing it' do
      r = render(input(x).convolve(h, wet: 1, normalize: false, length: 400.samples, fade: 0, reverse: true), 128)[0]
      expect(error_db(r, direct(x, h[0...400].reverse.dup))).to be < -140

      a = render(input(x).convolve(h, wet: 1, normalize: false, attack: 200.samples, attack_level: 0.25), 128)[0]
      ha = h.dup
      ha[0...200] = ha[0...200] * ((Numo::DFloat.new(200).seq(0.5) / 200) * 0.75 + 0.25)
      expect(error_db(a, direct(x, ha))).to be < -140

      d = render(input(x).convolve(h, wet: 1, normalize: false, decay: -40.db), 128)[0]
      hd = h * Numo::NMath.exp(Numo::DFloat.new(1000).seq * (Math.log(0.01) / 1000))
      expect(error_db(d, direct(x, hd))).to be < -140
      expect(render(input(x).convolve(h, wet: 1, normalize: false, decay: 0.01), 128)[0]).to eq(d)

      # normalization sees the shaped impulse: unit energy whatever the decay
      n = render(input(x).convolve(h, wet: 1, decay: -40.db), 128)[0]
      expect(error_db(n, direct(x, hd / Math.sqrt((hd**2).sum)))).to be < -140

      expect { input(x).convolve(h, decay: 2) }.to raise_error(ArgumentError)
      expect { input(x).convolve(h, attack: -1) }.to raise_error(ArgumentError, /negative/)
    end

    it 'fades the attack in evenly in dB with attack_curve: :db, or along any Curve (convolve-attack-1)' do
      lvl = -30.db
      t = Numo::DFloat.new(300).seq(0.5) / 300
      d = render(input(x).convolve(h, wet: 1, normalize: false, attack: 300.samples, attack_level: lvl, attack_curve: :db), 128)[0]
      hd = h.dup
      hd[0...300] = hd[0...300] * (Numo::DFloat.cast(lvl.to_f)**(1 - t)) # level ** (1 - t): straight in dB
      expect(error_db(d, direct(x, hd))).to be < -130

      # Mid-attack, the linear ramp from -30 dB is 9.25 dB above the dB-even one (a plug-in drawing it in dB)
      one = Numo::SFloat.zeros(1).tap { |z| z[0] = 1 }
      flat = Numo::DFloat.ones(300)
      env = ->(curve) { render(input(one).convolve(flat, wet: 1, normalize: false, attack: 300.samples, attack_level: lvl, attack_curve: curve), 128)[0] }
      even = env.(:db)
      lin = env.(:linear)
      expect(20 * Math.log10(even[150])).to be_within(0.01).of(-30 * (1 - 150.5 / 300))
      expect(20 * Math.log10(lin[150] / even[150])).to be_within(0.05).of(9.25)
      expect(env.(:linear)).to eq(render(input(one).convolve(flat, wet: 1, normalize: false, attack: 300.samples, attack_level: lvl), 128)[0])

      s = env.(:smooth)
      expect(s[150]).to be_within(1e-6).of(lvl.to_f + (1 - lvl.to_f) * MB::Sound::Curve[:smooth].(150.5 / 300))

      expect { input(x).convolve(h, attack: 100.samples, attack_curve: :db) }.to raise_error(ArgumentError, /above 0/)
      expect { input(x).convolve(h, attack: 100.samples, attack_curve: :nope) }.to raise_error(ArgumentError, /attack_curve/)
    end

    it 'scales the impulse side by impulse_width before the convolution (convolve-attack-1)' do
      hl = impulse(1000, 21)
      hr = impulse(1000, 22)
      xl = noise(2000, 23)
      xr = noise(2000, 24)
      stereo = MB::Sound::GraphNode::Channels.new([input(xl), input(xr)])
      # 0.5: each side 0.75 of its own channel and 0.25 of the other (the measured plug-in knob law)
      y = render(stereo.convolve([hl, hr], wet: 1, normalize: false, impulse_width: 0.5), 128)
      expect(error_db(y[0], direct(xl, hl * 0.75 + hr * 0.25))).to be < -130
      expect(error_db(y[1], direct(xr, hl * 0.25 + hr * 0.75))).to be < -130
      zero = render(MB::Sound::GraphNode::Channels.new([input(xl), input(xr)]).convolve([hl, hr], wet: 1, normalize: false, impulse_width: 0), 128)
      expect(error_db(zero[0], direct(xl, (hl + hr) * 0.5))).to be < -130

      # after normalization: the impulse normalizes as given, then the side scales
      n = render(input(x).convolve([hl, hr], wet: 1, impulse_width: 0.5), 128)
      e = Math.sqrt(((hl**2).sum + (hr**2).sum) / 2)
      expect(error_db(n[0], direct(x, (hl * 0.75 + hr * 0.25) / e))).to be < -130

      # with a mono input it equals #width after the convolution
      w = render(input(x).convolve([hl, hr], wet: 1, normalize: false).width(0.3), 128)
      iw = render(input(x).convolve([hl, hr], wet: 1, normalize: false, impulse_width: 0.3), 128)
      expect(error_db(iw[0], w[0])).to be < -120
      expect(error_db(iw[1], w[1])).to be < -120

      # true stereo: each input's pair of paths
      four = [hl, hr, hr * 0.5, hl * -0.5]
      t4 = render(MB::Sound::GraphNode::Channels.new([input(xl), input(xr)]).convolve(four, wet: 1, normalize: false, impulse_width: 0.5), 128)
      expect(error_db(t4[0], direct(xl, hl * 0.75 + hr * 0.25) + direct(xr, hr * 0.375 - hl * 0.125))).to be < -130

      # one channel and width 1: unchanged
      expect(render(input(x).convolve(h, wet: 1, impulse_width: 0), 128)).to eq(render(input(x).convolve(h, wet: 1), 128))
      expect(render(input(x).convolve([hl, hr], wet: 1, impulse_width: 1), 128)).to eq(render(input(x).convolve([hl, hr], wet: 1), 128))
      expect { input(x).convolve(h, impulse_width: -1) }.to raise_error(ArgumentError, /impulse_width/)
    end

    it 'gives the same output at any buffer size with the attack curve and impulse width' do
      outs = sizes.map do |bs|
        render(input(x).convolve([h, h.reverse.dup], attack: 200.samples, attack_level: -40.db, attack_curve: :db, impulse_width: 0.4), bs)
      end
      outs.each { |o| expect(o).to eq(outs[0]) }
    end

    it 'stretches the impulse by resampling it' do
      long = render(input(x).convolve(h, wet: 1, normalize: false, stretch: 2), 128)[0]
      expect(long.length).to be_within(4).of(2000 + 2 * 1000 - 1)
      ref = MB::Sound::Analysis::DSP.resample(h, 48000.0, 96000.0)
      expect(error_db(long, direct(x, ref))).to be < -140
      short = render(input(x).convolve(h, wet: 1, normalize: false, stretch: 0.5), 128)[0]
      expect(short.length).to be_within(4).of(2000 + 500 - 1)
      # length: counts after the stretch
      cut = render(input(x).convolve(h, wet: 1, normalize: false, stretch: 2, length: 600.samples, fade: 0), 128)[0]
      expect(error_db(cut, direct(x, ref[0...600].dup))).to be < -140
      expect { input(x).convolve(h, stretch: 100) }.to raise_error(ArgumentError, /stretch/)
    end

    it 'raises for impulses it cannot use' do
      expect { input(x).convolve([h, h, h]) }.to raise_error(ArgumentError, /1, 2, or 4 channels/)
      expect { input(x).convolve(Numo::DFloat[1, Float::NAN]) }.to raise_error(ArgumentError, /finite/)
      expect { input(x).convolve(42) }.to raise_error(ArgumentError, /Sample, a file path/)
      expect { MB::Sound::GraphNode::Channels.new([input(x)] * 3).convolve(h) }.to raise_error(ArgumentError, /mono or stereo/)
    end
  end

  describe 'impulses from files' do
    let(:h) { impulse(3000, 11) }
    let(:x) { noise(1000, 12) }

    it 'reads a file path as a Sample (stereo files, other rates resampled)' do
      path = tmp_path('ir.wav')
      MB::Sound.write(path, [h * 0.5, h * -0.25], sample_rate: 48000)
      ys = render(input(x).convolve(path, wet: 1, normalize: false), 128)
      expect(ys.length).to eq(2)
      expect(error_db(ys[0], direct(x, h * 0.5))).to be < -80 # (a 16/24-bit file)
      expect(error_db(ys[1], direct(x, h * -0.25))).to be < -80

      s = MB::Sound::Sample[path]
      expect(render(input(x).convolve(s, wet: 1, normalize: false), 128)).to eq(ys)

      p44 = tmp_path('ir44.wav')
      MB::Sound.write(p44, [MB::Sound::Analysis::DSP.resample(h, 48000, 44100)], sample_rate: 44100)
      y44 = render(input(x).convolve(p44, wet: 1, normalize: false), 128)[0]
      expect(y44.length).to be_within(2).of(x.length + h.length - 1)
    end

    it 'saves and loads a graph naming its impulse file beside the document' do
      dir = File.dirname(tmp_path('docs/x'))
      FileUtils.mkdir_p(dir)
      MB::Sound.write(File.join(dir, 'room.wav'), [h], sample_rate: 48000)
      code = "220.hz.saw.at(0.5).convolve('room.wav', mix: 0.3, length: 0.05)"
      g = MB::Sound::GraphIO.load(code, base_dir: dir)
      expect(g.to_ruby).to include('convolve("room.wav", mix: 0.3, length: 0.05)')
      doc = MB::Sound::GraphIO.dump(g, name: 'conv')
      path = File.join(dir, 'conv.mbg.rb')
      File.write(path, doc)
      loaded = MB::Sound::GraphIO.load(path)
      expect(loaded.to_ruby).to include('convolve("room.wav", mix: 0.3, length: 0.05)')
      a = Array.new(5) { loaded.sample(800).dup }
      b = Array.new(5) { g.sample(800).dup }
      expect(a).to eq(b)
      expect(a.map { |v| v.abs.max }.max).to be > 0.1
    end

    it 'saves and loads the attack curve and impulse width in documents (convolve-attack-1)' do
      dir = File.dirname(tmp_path('docs/x'))
      FileUtils.mkdir_p(dir)
      MB::Sound.write(File.join(dir, 'hall.wav'), [h, h.reverse.dup], sample_rate: 48000)
      code = "220.hz.saw.at(0.5).convolve('hall.wav', mix: 0.3, attack: 0.02, attack_level: -40.db, attack_curve: :db, impulse_width: 0.5)"
      g = MB::Sound::GraphIO.load(code, base_dir: dir)
      expect(g.to_ruby).to include('attack_curve: :db, impulse_width: 0.5)')
      path = File.join(dir, 'conv.mbg.rb')
      File.write(path, MB::Sound::GraphIO.dump(g, name: 'conv'))
      loaded = MB::Sound::GraphIO.load(path)
      expect(loaded.to_ruby).to eq(g.to_ruby)
      a = Array.new(5) { loaded.outputs.map { |o| o.sample(800).dup } }
      b = Array.new(5) { g.outputs.map { |o| o.sample(800).dup } }
      expect(a.flatten.map { |v| v.abs.max }.max).to be > 0.05
      expect(a).to eq(b)
    end

    it 'refuses impulse files outside the document' do
      expect { MB::Sound::GraphIO.load("220.hz.saw.convolve('/etc/hostname')") }.to raise_error(MB::Sound::GraphIO::LoadError, /only documents loaded from a file/)
      expect { MB::Sound::GraphIO.load("220.hz.saw.convolve('../x.wav')", base_dir: tmp_path('docs')) }.to raise_error(MB::Sound::GraphIO::LoadError, /relative to the document/)
    end
  end

  describe 'node behavior' do
    # (nan-guard-1: one bad sample was silence for the impulse's length)
    it 'lets a bad number through where it came in, and nowhere after' do
      ir = Numo::SFloat.zeros(24000)
      ir[0] = 1
      ir[23999] = 0.5
      [Float::NAN, Float::INFINITY].each do |value|
        run = ->(v) do
          input = 220.hz.saw.at(0.3) + GraphSweep::BadNumber.new(v, at: 1000)
          node = input.convolve(ir)
          Numo::SFloat.hstack(Array.new(40) { node.sample(800).dup })
        end
        out = run.(value)
        clean = run.(0.0)
        expect(out.isfinite.where2[1].to_a).to eq([1000])
        out[1000] = 0
        clean[1000] = 0
        # (the bad sample itself reads as 0: its echo is missing)
        out[24999] = clean[24999]
        expect((out - clean).abs.max).to be < 1e-6
      end
    end

    it 'may sleep once its input has been silent for the impulse length' do
      h = impulse(900, 13) # (longer than a brief? one)
      conv = input(noise(200, 14).concatenate(Numo::SFloat.zeros(3000))).convolve(h, wet: 1)
      expect(conv.sleep_ready?).to eq(false)
      conv.sample(400)
      expect(conv.sleep_ready?).to eq(false)
      conv.sample(1600)
      expect(conv.sleep_ready?).to eq(true)
    end

    # (the modeled drums' snares and hats, noise through a 512-sample impulse
    # under envelopes, never slept: 3% of realtime each between hits)
    it 'lets a voice sleep that plays noise through a short impulse, and not one through a long or late one' do
      brief = ->(h, **o) { 1.constant.convolve(h, wet: 1, **o).brief? }
      expect(brief.(impulse(512, 1))).to eq(true)
      expect(brief.(impulse(512, 1), predelay: 0.005)).to eq(false)
      expect(brief.(impulse(3000, 1))).to eq(false)
      # (one that starts too quietly to wake a voice by itself)
      expect(brief.(impulse(512, 1, decay: 1e9).tap { |h| h[0] = 0.005 })).to eq(false)
      # (at twice the rate, while it still fits)
      conv = 1.constant.convolve(impulse(512, 1, decay: 50.0), wet: 1)
      conv.sample_rate = 96_000
      expect(conv.brief?).to eq(true)
      # (and at four times, where it is longer than a silent cell but never
      # silent for one; one with a gap could echo after the sleep)
      conv.sample_rate = 192_000
      expect(conv.brief?).to eq(true)
      gapped = 1.constant.convolve(impulse(512, 1, decay: 1e9).tap { |h| h[100...400] = 0 }, wet: 1)
      expect(gapped.brief?).to eq(true)
      gapped.sample_rate = 192_000
      expect(gapped.brief?).to eq(false)

      h = impulse(512, 1)
      design = MB::Sound.kit { voice(:snare) { |v| v.noise(decay: 0.05, color: MB::Sound.noise.convolve(h, wet: 1)) } }
      beat = MB::Sound.grid(4, snare: 'X..X').loop
      asleep, awake = [true, false].map { |skip| design.kit(beat, seed: 1, skip_idle: skip) }
      quiet = 0
      asleep.voices[:snare].define_singleton_method(:zeros) { |n| super(n).tap { quiet += n } }
      x, y = [asleep, awake].map { |k| Numo::DFloat.hstack(Array.new(120) { Numo::DFloat.cast(k.sample(800)) }) }
      expect(quiet).to be > 24_000
      # (what the sleep left out is under -90 dB; the hit that wakes the
      # voice, at 72000, sounds as loud: its first 512 samples hold other
      # noise, from before the sleep)
      expect((x[0...72_000] - y[0...72_000]).abs.max).to be < 3e-4
      loud = ->(z, r) { 10 * Math.log10((z[r]**2).mean) }
      expect(loud.(x, 72_000...72_512)).to be_within(2).of(loud.(y, 72_000...72_512))
      expect((x[72_600..] - y[72_600..]).abs.max).to be < 3e-4
    end

    # (a drum kit with a convolver in it raised under .oversample: the
    # convolver had no sample_rate=)
    it 'sounds the same at another sample rate: its impulse is resampled' do
      # The gain (dB) of three tones through a colored impulse
      # (starting at full height, where a linear-phase resampler's ringing
      # ahead of it would be cut off: 1-4 dB)
      h, other = [21, 22].map { |seed| impulse(400, seed, decay: 60.0).tap { |i| i[0] = 0.5 } }
      gains = lambda do |rate, channels|
        [1000.0, 5000.0, 12_000.0].map do |hz|
          node = hz.hz.sine.at(1).convolve(channels, wet: 1, normalize: false)
          (node.respond_to?(:outputs) ? node.outputs : [node]).each { |o| o.sample_rate = rate }
          outs = node.respond_to?(:outputs) ? node.outputs : [node]
          expect(outs.map(&:sample_rate).uniq).to eq([rate])
          bufs = nil
          3.times { bufs = outs.map { |o| o.sample(rate / 10).dup } }
          bufs.map { |b| 20 * Math.log10(Math.sqrt((Numo::DFloat.cast(b)**2).mean)) }
        end.flatten
      end
      [h, [h, other]].each do |channels|
        at48 = gains.(48_000, channels)
        [44_100, 96_000].each { |rate| gains.(rate, channels).zip(at48) { |a, b| expect(a).to be_within(0.05).of(b), "#{rate}" } }
      end

      # (there and back is the impulse given)
      node = input(noise(2000, 3)).convolve(h, wet: 1)
      ref = render(input(noise(2000, 3)).convolve(h, wet: 1), 800)
      conv = MB::Sound::GraphNode::Convolver.new(inputs: [440.hz.sine], impulse: h, sample_rate: 48_000)
      given = conv.impulse
      conv.sample_rate = 96_000
      expect(conv.impulse_length).to be_between(given[0].length * 2, given[0].length * 2 + 330) # (and the resampler's ring)
      conv.sample_rate = 48_000
      expect(conv.impulse).to eq(given)
      expect(render(node, 800)[0]).to eq(ref[0])

      loud = [1, 2].map { |m| Numo::DFloat.cast(440.hz.saw.at(0.5).convolve(h, wet: 1).then { |n| m == 1 ? n : n.oversample(m) }.get_sampler.multi_sample(800, 20))[8000..] }
      expect(10 * Math.log10((loud[1]**2).mean / (loud[0]**2).mean)).to be_within(0.5).of(0)
    end

    it 'carries its state into a rebuilt convolver of the same shape' do
      h = impulse(500, 15)
      x = noise(2000, 16)
      ref = render(input(x).convolve(h, wet: 1), 100)[0]

      old = input(x).convolve(h, wet: 1)
      first = Array.new(5) { old.sample(100).dup }
      rest_src = MB::Sound::ArrayInput.new(data: [x[500..].dup])
      fresh = rest_src.convolve(h, wet: 1)
      expect(fresh.carry_fits?(old)).to eq(true)
      fresh.carry_adopt(old)
      rest = render(fresh, 100)[0]
      y = Numo::DFloat.cast(first.inject { |a, b| a.concatenate(b) }).concatenate(rest)
      expect(y).to eq(ref)
      expect(fresh.carry_fits?(input(x).convolve(impulse(5000, 1)))).to eq(false)
    end

    it 'matches the Ruby kernel in check mode' do
      MB::Sound::Kernels.with(:check) do
        render(MB::Sound::GraphNode::Channels.new([input(noise(600, 17)), input(noise(500, 18))]).convolve(Array.new(4) { |c| impulse(200, c) }, partition: 32), 100)
      end
      expect(MB::Sound::Kernels.checked[:convolve_engine]).to be > 0
    end

    it 'prints its impulse file in recipes and reads its options from the catalog' do
      path = tmp_path('r.wav')
      MB::Sound.write(path, [impulse(100, 19)], sample_rate: 48000)
      expect(110.hz.saw.convolve(path, wet: -6.db, dry: 1).to_ruby).to eq("110.hz.saw.convolve(#{path.inspect}, wet: -6.db, dry: 1)")
    end
  end

  it 'plays the same impulse at another rate inside .oversample' do
    ir = Numo::DFloat.new(480).seq.then { |t| Numo::NMath.exp(t * -0.01) * Numo::NMath.sin(t * 0.05) }
    render = ->(g) { MB::Sound.rewind; g.multi_sample(480, 20) }
    plain = render.(300.hz.sine.at(0.2).convolve(ir, mix: 1))
    over = render.(300.hz.sine.at(0.2).convolve(ir, mix: 1).oversample(2))
    rms = ->(x) { Math.sqrt((x[4800..]**2).mean) }
    expect(rms.(over)).to be_within(0.02 * rms.(plain)).of(rms.(plain))
  end
end
