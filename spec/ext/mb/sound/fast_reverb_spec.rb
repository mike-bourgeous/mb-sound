RSpec.describe(MB::Sound::FastReverb::Network) do
  # A small random network config (lines, stages) with every feature
  # optionally switched on.
  def config(lines: 4, stages: 2, feedback: true, diff_mod: false, fdn_mod: false, damp: false, jot: false, seed: 3, extra: 0, diff_shape: 3, fdn_shape: 0, drive_mode: 0, dynamics: false, drain: 5.0, fade: 24, hold: 48, top: true, low: nil, low_always: false, hold_boost: 1.12, hold_limit: 1.0, hold_rate: 0.001, hold_wait: 480)
    rng = Random.new(seed)
    sn = lines * stages
    taps = Array.new(lines) { rng.rand(20..60) }
    normal = Array.new(lines) { rng.rand(0.2..1.0) * (rng.rand > 0.5 ? 1 : -1) }
    norm = Math.sqrt(normal.sum { |v| v * v })
    {
      lines: lines,
      stages: stages,
      sample_rate: 48000.0,
      feedback: feedback,
      seed: seed * 7919,
      diff_scale: 1.0 / Math.sqrt(lines),
      diff_mod: diff_mod,
      fdn_mod: fdn_mod,
      diff_shape: diff_shape,
      fdn_shape: fdn_shape,
      drive_mode: drive_mode,
      shimmer_window: 24,
      in_gain: Array.new(lines) { 1.0 / Math.sqrt(lines) },
      diff_delay: Array.new(sn) { rng.rand(0..12).to_f },
      diff_polarity: Array.new(sn) { rng.rand > 0.5 ? 1.0 : -1.0 },
      diff_order: Array.new(stages) { (0...lines).to_a.shuffle(random: rng) }.flatten,
      diff_capacity: Array.new(sn, 40),
      tap: taps.map(&:to_f),
      loop: taps.map { |t| (t + extra).to_f },
      gain: Array.new(lines) { rng.rand(0.5..0.9) },
      normal: normal.map { |v| v / norm },
      order: (0...lines).to_a.shuffle(random: rng),
      fdn_capacity: Array.new(lines, 200),
      damp_coeffs: damp ? Array.new(lines) { rng.rand(0.3..0.9) } : nil,
      damp_jot: jot,
      diff_rate_scale: Array.new(sn) { rng.rand(0.7..1.3) },
      diff_phase: Array.new(sn) { rng.rand },
      fdn_rate_scale: Array.new(lines) { rng.rand(0.7..1.3) },
      fdn_phase: Array.new(lines) { rng.rand },
      shimmer_phase: Array.new(lines) { |i| i.to_f / lines },
      dynamics: dynamics,
      shift_coeffs: MB::Sound::Filter::HilbertIIR.new(sample_rate: 48000).allpass_coefficients.to_a,
      shift_amounts: 1,
      diff_shift_amounts: 1,
      shift_from: Array.new(lines, 0),
      diff_shift_from: Array.new(sn, 0),
      shift_scale: Array.new(lines) { |i| (i.even? ? 1.0 : -1.0) * (1 + 0.1 * i) },
      diff_shift_scale: Array.new(sn) { |i| (i.even? ? -1.0 : 1.0) * (1 + 0.05 * i) },
      shift_drain: drain,
      shift_top: top ? MB::Sound::Filter::Cookbook.new(:lowpass, 48000, 22000, quality: Math.sqrt(0.5)).then { |f| [f.b0, f.b1, f.b2, f.a1, f.a2] } : [],
      low_hz: low.to_f, shift_low: low ? MB::Sound::Filter::Cookbook.new(:highpass, 48000, low, quality: Math.sqrt(0.5)).then { |f| [f.b0, f.b1, f.b2, f.a1, f.a2] } : [],
      low_always: low_always,
      shift_hold_boost: hold_boost,
      shift_hold_limit: hold_limit,
      shift_hold_rate: hold_rate,
      shift_hold_wait: hold_wait,
      shift_fade: fade,
      shift_guard: 0.02,
      shift_hold: hold,
    }
  end

  # Default parameters: no modulation, no processing.
  def params(**over)
    p = {
      diffusion_depth: 0, diffusion_rate: 0, depth: 0, rate: 0, lowpass: 0, highpass: 0,
      drive: 0, shimmer: 0, shimmer_ratio: 2.0, freeze: 0, stretch: 1.0, crush: 0, duck: 0, gate: 0, threshold: 0.1, shift: 0, diffusion_shift: 0, decay_power: 1.0,
    }.merge(over)
    # (then the shift amounts, one of each unless by_line says otherwise)
    MB::Sound::GraphNode::Reverb::Network::PARAMS.map { |name, _| p.fetch(name) } + [p[:shift], p[:diffusion_shift]]
  end

  def run(klass, cfg, blocks, par, lines)
    net = klass.new(cfg)
    blocks.flat_map { |count|
      inputs = Array.new(lines) { |j| j.even? ? Numo::SFloat.new(count).rand(-1, 1) : 0.25 }
      par_now = par.respond_to?(:call) ? par.call(count) : par
      outs = Array.new(lines) { Numo::SFloat.zeros(count) }
      net.process(inputs, outs, par_now, count)
      [outs.map(&:dup)]
    }.then { |list| list.transpose.map { |c| c[0].concatenate(*c[1..]) } }
  end

  def compare(cfg, par, blocks: [37, 64, 1, 200, 16], lines: cfg[:lines])
    Numo::NArray.srand(5)
    c = run(described_class, cfg, blocks, par, lines)
    Numo::NArray.srand(5)
    r = run(MB::Sound::GraphNode::Reverb::Network::RubyKernel, cfg, blocks, par, lines)
    expect(c.map(&:to_a)).to eq(r.map(&:to_a))
    expect(c.map { |v| v.abs.max }.max).to be > 0
    c
  end

  it 'matches the Ruby mirror without modulation or processing' do
    compare(config, params)
  end

  it 'matches the Ruby mirror with a loop longer than the taps' do
    compare(config(extra: 17), params)
  end

  it 'matches the Ruby mirror without feedback or diffusion' do
    compare(config(feedback: false), params)
    compare(config(stages: 0), params)
    compare(config(lines: 1, stages: 1), params)
  end

  [[0, 0], [1, 2], [3, 1], [2, 3]].each do |ds, fs|
    it "matches the Ruby mirror with modulation (shapes #{ds}, #{fs})" do
      compare(config(diff_mod: true, fdn_mod: true, diff_shape: ds, fdn_shape: fs, lines: 8), params(diffusion_depth: 3.5, diffusion_rate: 300, depth: 6.25, rate: 210.5))
    end
  end

  it 'matches the Ruby mirror with every insert' do
    [0, 1, 2].each do |mode|
      compare(config(fdn_mod: true, drive_mode: mode), params(depth: 2, rate: 50, lowpass: 3000, highpass: 120, drive: 3, shimmer: 0.6, shimmer_ratio: 2.0, crush: 6, stretch: 1.3))
    end
  end

  it "keeps a shimmer's loop from growing, as its mirror does, and leaves one that dies away alone" do
    loud = { gain: Array.new(4, 0.995) }
    # (grains that repeat in step with the loop, from the start and turned up
    # while a tail plays; modulated; frozen; with a highpass, no drain)
    ends = [
      compare(config.merge(loud), params(shimmer: 0.5, shimmer_ratio: 1.0), blocks: [1500] * 6),
      compare(config.merge(loud), ->(n) { params(shimmer: n == 1500 ? 0 : 0.3, shimmer_ratio: 1.0) }, blocks: [1500] + [1501] * 5),
      compare(config(fdn_mod: true).merge(loud), params(shimmer: 0.6, shimmer_ratio: 1.0, depth: 1, rate: 3), blocks: [1500] * 6),
      compare(config.merge(loud), ->(n) { params(shimmer: 0.5, shimmer_ratio: 1.0, freeze: n == 1500 ? 0 : 1) }, blocks: [1500] + [1501] * 5),
      compare(config.merge(loud), params(shimmer: 0.5, shimmer_ratio: 1.0, highpass: 200), blocks: [1500] * 6),
    ]
    # (without the guard they passed 1e6 here)
    expect(ends.map { |c| c.map { |v| v[-1500..].abs.max }.max }).to all(be < 100)
  end

  it 'leaves a crush of 0 from clean, down to one bit at 1, as its mirror does' do
    clean = compare(config, params)
    apart = [0.01, 0.4, 0.9, 1].map { |b| compare(config, params(crush: b)).zip(clean).map { |x, y| (x - y).abs.max }.max }
    expect(apart).to eq(apart.sort)
    expect(apart[0]).to be < 1e-5
    expect(apart[1]).to be < 0.01
    expect(apart[3]).to be > 0.1
    compare(config, ->(count) { params(crush: Numo::SFloat.new(count).seq(-0.5, 0.02)) })
  end

  it 'matches the Ruby mirror with per-line damping, freeze, and parameter buffers' do
    par = ->(count) {
      params(
        lowpass: Numo::SFloat.new(count).seq(500, 7),
        freeze: Numo::SFloat.new(count).seq(0, 0.01),
        stretch: Numo::SFloat.new(count).seq(0.8, 0.003),
        depth: Numo::SFloat.new(count).fill(4),
        rate: 100,
      )
    }
    compare(config(fdn_mod: true, damp: true), par)
    compare(config(fdn_mod: true), par)
  end

  # The decay's power by sample: from slow through as built to fast, always
  # moving; +from+ and +to+ are the logs of its ends.  +freeze_at+: frozen from
  # that sample on (frozen from the first, nothing comes in).
  def moving_decay(from: -3, to: 5, period: 211, **over)
    clock = 0
    freeze_at = over.delete(:freeze_at)
    ->(count) {
      over[:freeze] = Numo::SFloat.cast(Array.new(count) { |i| clock + i < freeze_at ? 0.0 : 1.0 }) if freeze_at
      power = Numo::SFloat.cast(Array.new(count) { |i| 2.0 ** (from + (to - from) * (0.5 - 0.5 * Math.cos((clock + i) * 2 * Math::PI / period))) })
      clock += count
      params(decay_power: power, **over)
    }
  end

  # #compare with parameters that keep a clock: a new one for each kernel.
  def compare_moving(cfg, blocks: [37, 64, 1, 200, 16, 333], &par)
    c, r = [described_class, MB::Sound::GraphNode::Reverb::Network::RubyKernel].map { |k|
      Numo::NArray.srand(5)
      run(k, cfg, blocks, par.call, cfg[:lines]).map(&:to_a)
    }
    expect(c).to eq(r)
    expect(c.flatten).to all(be_finite)
    expect(c.flatten.map(&:abs).max).to be > 0
    c
  end

  it 'matches the Ruby mirror with a decay time that moves every sample' do
    plain = compare(config, params, blocks: [37, 64, 1, 200, 16, 333]).map(&:to_a)
    expect(compare_moving(config) { moving_decay }).not_to eq(plain)
    compare_moving(config(lines: 8, fdn_mod: true, diff_mod: true)) { moving_decay(depth: 3, rate: 90, diffusion_depth: 2, diffusion_rate: 60) }
    compare_moving(config(lines: 1, stages: 1)) { moving_decay }
    compare_moving(config(feedback: false)) { moving_decay }
    compare_moving(config(damp: true)) { moving_decay }
    compare_moving(config(damp: true, jot: true)) { moving_decay }
    compare_moving(config(damp: true, jot: true)) { moving_decay(lowpass: 2500, highpass: 120, stretch: 1.3) }
  end

  it 'matches the Ruby mirror with a moving decay time under shimmer, freeze, shifts, and dynamics' do
    compare_moving(config) { moving_decay(shimmer: 0.6) }
    compare_moving(config(damp: true).merge(gain: Array.new(4, 0.995)), blocks: [1500] * 4) { moving_decay(shimmer: 0.5, shimmer_ratio: 1.0) }
    compare_moving(config) { moving_decay(freeze: 0.5) }
    compare_moving(config(damp: true, jot: true)) { moving_decay(freeze_at: 90) }
    compare_moving(config(low: 150, hold_rate: 0.05)) { moving_decay(shift: 300.5, diffusion_shift: -40) }
    compare_moving(config(low: 150, low_always: true, hold_rate: 0.05), blocks: [700, 333]) { moving_decay(shift: 700, freeze_at: 300) }
    compare_moving(config(fdn_mod: true, damp: true, dynamics: true)) {
      moving_decay(depth: 2, rate: 50, lowpass: 3000, highpass: 120, drive: 3, shimmer: 0.6, crush: 6, freeze: 0.3, shift: 500, duck: 12, threshold: 0.5)
    }
  end

  it 'matches the Ruby mirror at the ends of the decay time, and past them' do
    # (0.1 s of a reverb built for 60 s, 60 s of one built for 0.1 s; then no
    # decay at all, and what no knob gives)
    [600.0, 1 / 600.0, 0.0, -1.0, Float::INFINITY, Float::NAN].each do |power|
      [config, config(damp: true), config(damp: true, jot: true)].each do |cfg|
        out = compare(cfg, params(decay_power: power))
        expect(out.flat_map(&:to_a)).to all(be_finite)
      end
    end
    # (not a number, or below 0: as built, and no decay)
    built = compare(config(damp: true), params)
    expect(compare(config(damp: true), params(decay_power: Float::NAN)).map(&:to_a)).to eq(built.map(&:to_a))
    expect(compare(config, params(decay_power: -1.0)).map(&:to_a)).to eq(compare(config, params(decay_power: 0.0)).map(&:to_a))
  end

  it 'plays the gains as built again once the decay time is back' do
    cfg = config(damp: true, jot: true)
    net = described_class.new(cfg)
    fresh = described_class.new(cfg)
    zeros = [0] * 4
    outs = -> { Array.new(4) { Numo::SFloat.zeros(4000) } }
    net.process(zeros, outs.(), params(decay_power: 0.37), 4000)
    fresh.process(zeros, outs.(), params, 4000)
    a, b = outs.(), outs.()
    imp = Numo::SFloat.zeros(4000).tap { |x| x[0] = 1 }
    net.process([imp] * 4, a, params, 4000)
    fresh.process([imp] * 4, b, params, 4000)
    expect(a.map(&:to_a)).to eq(b.map(&:to_a))
    expect(a[0].abs.max).to be > 0
  end

  it 'matches the Ruby mirror with ducking and a gate' do
    compare(config(dynamics: true), params(duck: 12, threshold: 0.5))
    compare(config(dynamics: true, feedback: false), params(gate: 0.0005, threshold: 0.7))
    par = ->(count) { params(duck: Numo::SFloat.new(count).seq(0, 0.1), gate: 0.001, threshold: Numo::SFloat.new(count).fill(0.6)) }
    compare(config(dynamics: true), par)
  end

  it 'matches the Ruby mirror with frequency shifts (reverb-shift-1)' do
    compare(config(lines: 8), params(shift: 300.5))
    compare(config, params(diffusion_shift: 1200))
    compare(config(drain: 0, top: false), params(shift: -900, diffusion_shift: 40))
    compare(config(stages: 0), params(shift: 2000))
    compare(config(feedback: false), params(diffusion_shift: 700))
    compare(config(fdn_mod: true), params(shift: 500, depth: 2, rate: 50, lowpass: 3000, highpass: 120, drive: 3, shimmer: 0.6, crush: 6, freeze: 0.5))
  end

  # Line by line amounts (reverb-shift-4): +cfg+ with its lines reading
  # +count+ feedback and +dcount+ diffusion amounts in turn, unscaled.
  def by_line(cfg, count, dcount)
    sn = cfg[:lines] * cfg[:stages]
    cfg.merge(
      shift_amounts: count, diff_shift_amounts: dcount,
      shift_from: Array.new(cfg[:lines]) { |i| i % count }, diff_shift_from: Array.new(sn) { |i| i % dcount },
      shift_scale: Array.new(cfg[:lines], 1.0), diff_shift_scale: Array.new(sn, 1.0)
    )
  end

  # params with the two shift values replaced by lists of amounts.
  def amounts(shift, diffusion, **opts)
    params(**opts)[0...-2] + shift + diffusion
  end

  it 'matches the Ruby mirror with an amount per line (reverb-shift-4)' do
    compare(by_line(config(lines: 8), 8, 1), amounts([1, -2, 300, 0, -40, 7.5, 900, -900], [0]))
    compare(by_line(config, 2, 8), amounts([500, -500], [3, -3, 0, 40, -700, 1, 2, 9]))
    compare(by_line(config(stages: 0), 3, 1), amounts([500, 0, -2], [0]))
    # (one moving amount beside still ones and a 0)
    clock = 0
    par = ->(count) { v = Numo::SFloat.cast(Array.new(count) { |i| (clock + i) % 700 - 350 }); clock += count; amounts([v, 0, 20], [v * -1, 0]) }
    cfg = by_line(config(low: 150), 3, 2)
    out = [described_class, MB::Sound::GraphNode::Reverb::Network::RubyKernel].map { |k|
      clock = 0
      Numo::NArray.srand(5)
      run(k, cfg, [37, 64, 1, 200, 333], par, cfg[:lines]).map(&:to_a)
    }
    expect(out[0]).to eq(out[1])
  end

  it 'runs every line of a group while any of its amounts is not 0, and none while all are (reverb-shift-4)' do
    cfg = by_line(config(lines: 4), 4, 4)
    out = ->(shift, diffusion) {
      Numo::NArray.srand(5)
      run(described_class, cfg, [400, 77], amounts(shift, diffusion), 4).map(&:to_a)
    }
    off = out.([0, 0, 0, 0], [0, 0, 0, 0])
    expect(out.([0, -0.0, Float::NAN, 0], [0, 0, 0, 0])).to eq(off)
    expect(out.([0, 0, 0, 5], [0, 0, 0, 0])).not_to eq(off)
    expect(out.([0, 0, 0, 0], [0, 0, 5, 0])).not_to eq(off)
  end

  it 'matches the Ruby mirror with the always-on low cut, shifting or not (reverb-shift-3)' do
    compare(config(lines: 8, low: 90, low_always: true), params)
    compare(config(low: 200, low_always: true, fdn_mod: true), params(depth: 3, rate: 40, freeze: 0.4, highpass: 60))
    compare(config(low: 150, low_always: true), params(shift: 300.5, diffusion_shift: 40))
    compare(config(low: 150, low_always: true), params(shift: 300.5, freeze: 0.4))
    # (freeze and shift gated together, twice: the hold starts over)
    gate = ->(t) { t.between?(100, 899) || t >= 1200 ? 1.0 : 0.0 }
    out = [described_class, MB::Sound::GraphNode::Reverb::Network::RubyKernel].map { |k|
      clock = 0
      par = ->(count) { v = Numo::SFloat.cast(Array.new(count) { |i| gate.(clock + i) }); clock += count; params(shift: v * 700, freeze: v) }
      Numo::NArray.srand(5)
      run(k, config(low: 150, low_always: true, hold_rate: 0.05, hold_wait: 200), [37, 600, 463, 333, 667], par, 4).map(&:to_a)
    }
    expect(out[0]).to eq(out[1])
    # (a knob leaving 0 and coming back: the cut keeps running through it)
    pattern = ->(t) { t < 50 || t >= 140 ? 0.0 : 800.0 }
    par_for = -> {
      clock = 0
      ->(count) { v = Numo::SFloat.cast(Array.new(count) { |i| pattern.(clock + i) }); clock += count; params(shift: v) }
    }
    cfg = config(low: 150, low_always: true)
    blocks = [37, 64, 1, 200, 16, 100]
    Numo::NArray.srand(5)
    c = run(described_class, cfg, blocks, par_for.(), cfg[:lines])
    Numo::NArray.srand(5)
    r = run(MB::Sound::GraphNode::Reverb::Network::RubyKernel, cfg, blocks, par_for.(), cfg[:lines])
    expect(c.map(&:to_a)).to eq(r.map(&:to_a))
  end

  it 'matches the Ruby mirror with the bass cut and the frozen hold and limiter (reverb-shift-2)' do
    compare(config(lines: 8, low: 150), params(shift: 300.5))
    compare(config(low: 2000), params(shift: -900, diffusion_shift: 40, highpass: 120, freeze: 0.5))
    # Frozen after 300 samples (the hold's reference 480 samples later),
    # with a low ceiling so the limiter works too
    clock = 0
    par = ->(count) {
      f = Numo::SFloat.cast(Array.new(count) { |i| clock + i < 300 ? 0.0 : 1.0 })
      clock += count
      params(shift: 700, freeze: f)
    }
    blocks = [37, 64, 1, 200, 16, 600, 333, 900]
    [config(low: 150, hold_limit: 0.05, hold_rate: 0.05), config(hold_boost: 1.5, hold_rate: 0.2)].each do |cfg|
      clock = 0
      Numo::NArray.srand(5)
      c = run(described_class, cfg, blocks, par, cfg[:lines])
      clock = 0
      Numo::NArray.srand(5)
      r = run(MB::Sound::GraphNode::Reverb::Network::RubyKernel, cfg, blocks, par, cfg[:lines])
      expect(c.map(&:to_a)).to eq(r.map(&:to_a))
      expect(c.sum { |v| v[1000..].abs.max }).to be > 0
    end
  end

  it 'fades shifts in and out by value and matches the mirror (reverb-shift-1)' do
    # A knob at 0, moving away, briefly back, away, and back for longer than
    # the hold and fade
    pattern = ->(t) { t < 50 || t >= 140 && t < 200 || t >= 260 ? 0.0 : (t < 100 ? 800.0 : (t < 120 ? 0 : -500.0)) }
    par_for = -> {
      clock = 0
      ->(count) {
        v = Numo::SFloat.cast(Array.new(count) { |i| pattern.(clock + i) })
        clock += count
        params(shift: v, diffusion_shift: v * 0.5)
      }
    }
    blocks = [37, 64, 1, 200, 16, 100]
    cfg = config
    Numo::NArray.srand(5)
    c = run(described_class, cfg, blocks, par_for.(), cfg[:lines])
    Numo::NArray.srand(5)
    r = run(MB::Sound::GraphNode::Reverb::Network::RubyKernel, cfg, blocks, par_for.(), cfg[:lines])
    expect(c.map(&:to_a)).to eq(r.map(&:to_a))
    Numo::NArray.srand(5)
    plain = run(described_class, cfg, blocks, params, cfg[:lines])
    # Before the knob moves, the samples are those of no shift at all
    expect(c.map { |v| v[0...50].to_a }).to eq(plain.map { |v| v[0...50].to_a })
    expect(c.map { |v| v[60..].to_a }).not_to eq(plain.map { |v| v[60..].to_a })
  end

  it 'runs no shifter while a shift is 0, a number or a buffer of zeros (reverb-shift-1)' do
    cfg = config(fdn_mod: true, lines: 8)
    Numo::NArray.srand(5)
    a = run(described_class, cfg, [400, 77], params(depth: 2, rate: 50, lowpass: 3000, drive: 2), 8)
    Numo::NArray.srand(5)
    b = run(described_class, cfg, [400, 77], ->(count) { params(depth: 2, rate: 50, lowpass: 3000, drive: 2, shift: Numo::SFloat.zeros(count), diffusion_shift: -0.0) }, 8)
    expect(a.map(&:to_a)).to eq(b.map(&:to_a))

    # A shift elsewhere in the network's life leaves no trace once it has
    # faded out and the lines have emptied: the shifters restart cleared
    Numo::NArray.srand(5)
    c = run(described_class, cfg, [400, 77], ->(count) { params(depth: 2, rate: 50, lowpass: 3000, drive: 2, shift: count == 77 ? 0 : 0.0) }, 8)
    expect(c.map(&:to_a)).to eq(a.map(&:to_a))
  end

  it 'gives the same samples at every block size' do
    cfg = config(diff_mod: true, fdn_mod: true, lines: 8)
    par = params(diffusion_depth: 2, diffusion_rate: 400, depth: 5, rate: 333, lowpass: 4000, drive: 2, shimmer: 0.3)
    ref = run(described_class, cfg, [2000], par, 8)
    [[1] * 300 + [1700], [7] * 285 + [5], [16] * 125, [1999, 1], [333, 667, 1000]].each do |blocks|
      Numo::NArray.srand(0)
      # Same input values in every split: generate one input and slice it
      expect(run_split(cfg, par, blocks, 8)).to eq(run_split(cfg, par, [2000], 8))
    end
    expect(ref[0].abs.max).to be > 0
  end

  it 'gives the same samples at every block size with shifts fading in and out (reverb-shift-1)' do
    cfg = config(fdn_mod: true, lines: 8)
    shift = Numo::SFloat.cast(Array.new(2000) { |t| t < 300 || t >= 1000 ? 0.0 : 700.0 })
    [[1] * 300 + [1700], [7] * 285 + [5], [16] * 125, [1999, 1], [333, 667, 1000]].each do |blocks|
      done = 0
      par = ->(count) { p = params(depth: 3, rate: 200, shift: shift[done...(done + count)].dup, diffusion_shift: shift[done...(done + count)] * -2); done += count; p }
      split = run_split(cfg, par, blocks, 8)
      done = 0
      whole = run_split(cfg, par, [2000], 8)
      expect(split).to eq(whole)
    end

    # The bass cut and the frozen hold (frozen from 600, the reference 480
    # samples later) and limiter count samples too (reverb-shift-2)
    cfg = config(fdn_mod: true, lines: 8, low: 150, hold_limit: 0.05, hold_rate: 0.05)
    freeze = Numo::SFloat.cast(Array.new(2000) { |t| t < 600 ? 0.0 : 1.0 })
    shift = Numo::SFloat.cast(Array.new(2000) { |t| t < 300 ? 0.0 : 700.0 })
    [[1] * 300 + [1700], [7] * 285 + [5], [333, 667, 1000]].each do |blocks|
      done = 0
      par = ->(count) { p = params(shift: shift[done...(done + count)].dup, freeze: freeze[done...(done + count)].dup); done += count; p }
      split = run_split(cfg, par, blocks, 8)
      done = 0
      whole = run_split(cfg, par, [2000], 8)
      expect(split).to eq(whole)
    end
  end

  it 'gives the same samples at every block size while the decay time moves' do
    [{ fdn_mod: true }, { damp: true }, { damp: true, jot: true, low: 150 }].each do |opts|
      cfg = config(lines: 8, **opts)
      over = { shimmer: 0.3, depth: 2, rate: 50, shift: opts[:low] ? 300 : 0 }
      whole = run_split(cfg, moving_decay(**over), [2000], 8)
      [[1] * 300 + [1700], [7] * 285 + [5], [16] * 125, [333, 667, 1000]].each do |blocks|
        expect(run_split(cfg, moving_decay(**over), blocks, 8)).to eq(whole)
      end
    end
  end

  def run_split(cfg, par, blocks, lines)
    total = blocks.sum
    rng = Random.new(9)
    input = Array.new(lines) { Numo::SFloat.cast(Array.new(total) { rng.rand(-1.0..1.0) }) }
    net = described_class.new(cfg)
    done = 0
    blocks.flat_map { |count|
      outs = Array.new(lines) { Numo::SFloat.zeros(count) }
      net.process(input.map { |c| c[done...(done + count)].dup }, outs, par.respond_to?(:call) ? par.call(count) : par, count)
      done += count
      [outs.map(&:dup)]
    }.then { |list| list.transpose.map { |c| c[0].concatenate(*c[1..]) } }
  end

  it 'mixes with a normalized Hadamard matrix (one stage, no delay)' do
    cfg = config(lines: 4, stages: 1, feedback: false)
    cfg[:diff_delay] = [0.0] * 4
    cfg[:diff_polarity] = [1.0] * 4
    cfg[:diff_order] = [0, 1, 2, 3]
    cfg[:in_gain] = [1.0] * 4
    net = described_class.new(cfg)
    inputs = [1, 2, 3, 4].map { |v| Numo::SFloat[v] }
    outs = Array.new(4) { Numo::SFloat.zeros(1) }
    net.process(inputs, outs, params, 1)
    h = Matrix[*MB::M.hadamard(4)] * Vector[1, 2, 3, 4] * 0.5
    expect(outs.map { |o| o[0] }).to eq(h.to_a.map(&:to_f))
  end

  it 'keeps a lossless network ringing when frozen' do
    cfg = config(lines: 4, stages: 1)
    net = described_class.new(cfg)
    imp = Numo::SFloat.zeros(200)
    imp[0] = 1
    outs = Array.new(4) { Numo::SFloat.zeros(200) }
    net.process([imp, 0, 0, 0], outs, params, 200)

    # Frozen: the input is muted and the loop gains are 1, so the energy in
    # the loop stays put
    energy = Array.new(3) {
      outs = Array.new(4) { Numo::SFloat.zeros(4800) }
      net.process([1, 1, 1, 1], outs, params(freeze: 1), 4800)
      outs.sum { |o| (Numo::DFloat.cast(o) ** 2).sum }
    }
    expect(energy[0]).to be > 1e-6
    expect(energy[2]).to be_within(energy[0] * 0.01).of(energy[0])
  end

  it 'holds a frozen network steady with a frequency shift (the drains, power guard, and hold; reverb-shift-1/-2)' do
    [[30, nil], [300, nil], [2, 150], [30, 150]].each do |hz, low|
      cfg = config(lines: 4, stages: 1, low: low)
      net = described_class.new(cfg)
      Numo::NArray.srand(1)
      imp = Numo::SFloat.new(2000).rand(-1, 1)
      outs = Array.new(4) { Numo::SFloat.zeros(2000) }
      net.process([imp, 0, 0, 0], outs, params(shift: hz), 2000)

      # (without the top drain and the guard, the leftover sidebands added
      # up and this frozen network of 0.4-1.2 ms loops grew without bound:
      # millions of times the energy in 2 s at 300 Hz; without the hold,
      # reverb-shift-2, frozen shifted loops faded slowly)
      energy = Array.new(8) {
        outs = Array.new(4) { Numo::SFloat.zeros(4800) }
        net.process([1, 1, 1, 1], outs, params(freeze: 1, shift: hz), 4800)
        outs.sum { |o| (Numo::DFloat.cast(o) ** 2).sum }
      }
      # (re the second block: the hold takes its reference 10 ms after
      # the freeze, while these tiny loops are still settling; they are
      # 0.4-1.2 ms, so 30 Hz moves a sound 30 kHz a second, and the level
      # wanders within about 2 dB.  At 300 Hz the drains and guard take
      # about 0.1 dB a pass, more than a proportional hold paced for these
      # loops (an exponent of 0.001 a pass) gives back, so that one only
      # must not grow)
      db = energy.map { |e| 10 * Math.log10(e / energy[1]) }
      expect(energy[0]).to be > 1e-6
      expect(db[1..].max).to be < 3, "#{hz} Hz grew: #{db.map { |v| v.round(2) }}"
      next if hz == 300

      expect(db[1..].minmax.map(&:abs).max).to be < 3, "#{hz} Hz, bass cut #{low.inspect}: #{db.map { |v| v.round(2) }}"
    end
  end

  it 'limits a frozen shifted loop under its ceiling (reverb-shift-2)' do
    [true, false].each do |frozen|
      net = described_class.new(config(lines: 4, stages: 1, hold_limit: 0.25))
      imp = Numo::SFloat.zeros(2000)
      imp[0..99] = 40
      outs = Array.new(4) { Numo::SFloat.zeros(2000) }
      net.process([imp, 0, 0, 0], outs, params(shift: 3, freeze: frozen ? 1 : 0), 2000)
      outs = Array.new(4) { Numo::SFloat.zeros(4800) }
      net.process([0, 0, 0, 0], outs, params(shift: 3, freeze: frozen ? 1 : 0), 4800)
      peak = outs.map { |o| o.abs.max }.max
      if frozen
        # (the taps read the lines: the loop values stay under the ceiling)
        expect(peak).to be <= 0.25
      else
        expect(peak).to be > 0.25
      end
    end
  end

  it 'refuses bad configs' do
    expect { described_class.new(config.merge(shift_coeffs: [0.5] * 3)) }.to raise_error(ArgumentError, /shift_coeffs/)
    expect { described_class.new(config.merge(shift_scale: [1.0])) }.to raise_error(ArgumentError, /shift_scale/)
    expect { described_class.new(config.merge(shift_fade: 0)) }.to raise_error(ArgumentError, /fade/)
    [described_class, MB::Sound::GraphNode::Reverb::Network::RubyKernel].each do |k|
      expect { k.new(config.merge(shift_amounts: 0)) }.to raise_error(ArgumentError, /amounts/)
      expect { k.new(config.merge(shift_amounts: 5)) }.to raise_error(ArgumentError, /amounts/)
      expect { k.new(config.merge(diff_shift_amounts: 9)) }.to raise_error(ArgumentError, /amounts/)
      expect { k.new(config.merge(shift_from: [0, 0, 0, 1])) }.to raise_error(ArgumentError, /shift_from/)
      expect { k.new(config.merge(diff_shift_from: Array.new(8, -1))) }.to raise_error(ArgumentError, /diff_shift_from/)
      net = k.new(by_line(config, 2, 1))
      expect { net.process([0] * 4, Array.new(4) { Numo::SFloat.zeros(10) }, params, 10) }.to raise_error(ArgumentError, /19 parameters/)
    end
    expect { described_class.new(config.merge(lines: 3)) }.to raise_error(ArgumentError, /power of two/)
    expect { described_class.new(config.merge(diff_order: [9] * 8)) }.to raise_error(ArgumentError, /out of range/)
    expect { described_class.new(config.reject { |k, _| k == :gain }) }.to raise_error(ArgumentError, /gain/)
    expect { described_class.new(config).process([0] * 3, [], params, 1) }.to raise_error(ArgumentError)
    net = described_class.new(config)
    expect { net.process([0] * 4, Array.new(4) { Numo::SFloat.zeros(2) }, params, 3) }.to raise_error(ArgumentError, /at least 3/)
    expect { described_class.new(config.merge(diff_capacity: ['x'] * 8)) }.to raise_error(ArgumentError, /numbers/)
    expect { described_class.new(config.merge(fdn_capacity: [1e12] * 4)) }.to raise_error(ArgumentError, /line length/)
    half = described_class.allocate
    expect { half.send(:initialize, config.merge(fdn_capacity: [1e12] * 4)) }.to raise_error(ArgumentError)
    expect { half.process([0] * 4, Array.new(4) { Numo::SFloat.zeros(2) }, params, 2) }.to raise_error(RuntimeError, /not initialized/)
  end
end
