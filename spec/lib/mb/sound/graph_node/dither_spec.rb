# Dither (GraphNode::Dither) in the three quantizers: #crush, #quantize (the
# antialiased one), and #aquantize.
require_relative '../../../../support/setting_states'

RSpec.describe(MB::Sound::GraphNode::Dither, :aggregate_failures) do
  let(:m) { MB::Sound }

  # Samples +node+ in buffers of +size+ (an Integer or an Array cycled)
  # until +total+ samples.
  def collect(node, total, size = 800)
    sizes = Array(size).cycle
    out = []
    n = 0
    while n < total
      buf = node.sample([sizes.next, total - n].min)
      break if buf.nil?
      out << buf.dup
      n += buf.length
    end
    SpecBuffers.join(out)
  end

  def saw
    110.3.hz.saw.at(0.3)
  end

  def array(data)
    MB::Sound::ArrayInput.new(data: Numo::SFloat.cast(data))
  end

  # Each quantizer as a block taking dither: and seed:.
  QUANTIZERS = {
    'crush' => ->(x, **o) { x.crush(bits: 5, **o) },
    'crush with a linear, jittered hold' => ->(x, **o) { x.crush(bits: 5, interpolation: :linear, jitter: 0.2, **o) },
    'crush without a hold' => ->(x, **o) { x.crush(bits: 5, rate: nil, mix: 0.7, **o) },
    'crush with moving settings' => ->(x, **o) { x.crush(bits: 1.3.hz.lfo.at(3..9), rate: 0.7.hz.lfo.at(900..9000), mix: 0.3.hz.lfo.at(0..1), **o) },
    'quantize' => ->(x, **o) { x.quantize(0.05, **o) },
    'aquantize' => ->(x, **o) { x.aquantize(0.05, **o) },
    'aquantize with a moving step' => ->(x, **o) { x.aquantize(2.hz.lfo.at(-0.1..0.1), **o) },
  }.freeze

  QUANTIZERS.each do |name, make|
    describe name do
      let(:make) { make }

      it 'is the undithered one bit for bit at 0, as a number and as a node' do
        ref = collect(make.(saw, seed: 3), 9600).to_binary
        [0, 0.0, nil, false, 0.constant, m::GraphNode::Knob.new(:d, 0, range: 0..1), array(Numo::SFloat.zeros(9600))].each do |zero|
          expect(collect(make.(saw, dither: zero, seed: 3), 9600).to_binary).to eq(ref), "dither: #{zero.inspect}"
        end
      end

      it 'gives the same samples for a seed, at any buffer size, in C and the Ruby mirror' do
        run = ->(size = 800, seed: 9, amount: 0.7) { collect(make.(saw, dither: amount, seed: seed), 6400, size) }
        ref = run.()
        expect(ref).not_to eq(collect(make.(saw, seed: 9), 6400))
        expect(run.()).to eq(ref)
        expect(run.(seed: 10)).not_to eq(ref)
        [1, [7, 128, 33], 6400].each { |size| expect(run.(size)).to eq(ref), "buffers of #{size}" }
        expect(m::Kernels.with(:ruby) { run.(357) }).to eq(ref)
        expect(run.(amount: 0.7.constant)).to eq(ref)

        moving = ->(size) { collect(make.(saw, dither: 3.hz.lfo.at(0..1), seed: 9), 6400, size) }
        expect(moving.([13, 500])).to eq(moving.(800))
        expect(m::Kernels.with(:ruby) { moving.(640) }).to eq(moving.(800))
      end

      it 'plays the same in a planned graph' do
        graph = -> { (make.(saw * 0.9, dither: 0.6, seed: 2) * 0.5 + 0.1).softclip(0.2, 0.5) }
        node = graph.()
        plan = m::Plan.install(node)
        expect(plan.regions).not_to be_empty
        expect(node).to be_planned if node.respond_to?(:planned?)
        expect(collect(node, 4800, [800, 33])).to eq(collect(graph.(), 4800))
      ensure
        plan&.uninstall
      end
    end
  end

  # (live knobs: the settings read as numbers here are knobs' readers on a
  # track; the dither is one input more beside them)
  {
    'crush' => [->(x) { x.crush(bits: 5, rate: 7000, mix: 0.8, dither: 0.6, seed: 4) }, { bits: 3.4, mix: 0.45, dither: 0.1, rate: 3000 }],
    'crush without a hold' => [->(x) { x.crush(bits: 5, rate: nil, mix: 0.8, dither: 0.6, seed: 4) }, { bits: 3.4, mix: 0.45, dither: 1 }],
    'quantize' => [->(x) { x.quantize(0.1, dither: 0.6, seed: 4) }, { increment: 0.27, dither: 0.1 }],
    'aquantize' => [->(x) { x.aquantize(0.1, dither: 0.6, seed: 4) }, { increment: 0.27, dither: 0.1 }],
  }.each do |name, (make, turns)|
    it "#{name} turns by a knob on every setting, planned or not, in C and the Ruby mirror" do
      word = name.split.first
      code = ->(c) { m.synth(c, voices: 1) { |v| (make.(v.hz.saw * 0.4) * 0.5 + 0.01) * v.amp_env(0.01, 0.05, 0.6, 0.05) } }
      steps = turns.map { |k, to| [6, ->(s) { s.turn(:"x/#{word}/#{k}", to) }] }
      riff = -> { m.seq(m::A3).n1.loop }
      play = ->(list, **o) { SettingStates.play(code, [[6, nil], *list], riff: riff.(), **o)[0] }
      got = play.(steps)
      still = play.(steps.map { |n, _| [n, nil] })
      expect(got[0]).to eq(still[0])
      turns.keys.each_with_index { |k, i| expect((got[i + 1] - still[i + 1]).abs.max).to be > 1e-3, "#{k} turned nothing" }
      expect(play.(steps, planned: false)).to eq(got)
      expect(m::Kernels.with(:ruby) { play.(steps, planned: false) }).to eq(got)
      expect(play.([[turns.length * 6, nil]], cells: false).then { |x| SpecBuffers.join(x) }).to eq(SpecBuffers.join(still))
    ensure
      MB::Sound.rewind
    end
  end

  # (an undithered quantizer draws no seed, so nothing after it in a patch
  # changes, and stays planned)
  it 'has no knob where the code gives no amount, and draws no seed for it' do
    code = ->(c) { m.synth(c, voices: 1) { |v| (v.hz.saw.crush(bits: 5) + v.hz.saw.aquantize(0.1) + v.hz.saw.quantize(0.1)) * v.amp_env } }
    _, c = SettingStates.play(code, [[2, nil]])
    expect(c.entries.keys.grep(/dither/)).to eq([])
    m.seed(1)
    saw.crush(bits: 5)
    saw.quantize(0.1)
    drawn = m.next_seed
    m.seed(1)
    expect(m.next_seed).to eq(drawn)
    expect(saw.crush(bits: 5).plan_unsupported_reason).to be_nil
  ensure
    m.rewind
  end

  # The part of a quantizer's error that repeats with a 100 Hz sine 1.7 steps
  # high, and the rest (powers in steps ** 2): the first follows the sound
  # (aliased tones), the second is hiss.
  def error_parts(name, amount)
    step = 8.bits
    sine = -> { 100.hz.sine.at(1.7 * step) }
    n = 480 * 300
    got = Numo::DFloat.cast(collect(name == :crush ? sine.().crush(rate: nil, dither: amount, seed: 3) : sine.().public_send(name, step, dither: amount, seed: 3), n))
    delay = name == :quantize ? 0.5 : 0.0
    clean = Numo::NMath.sin((Numo::DFloat.new(n).seq - delay) * 2 * Math::PI / 480) * 1.7 * step
    e = ((got - clean) / step)[4800...n]
    e = e.reshape(e.length / 480, 480)
    total = (e**2).mean
    mean = (e.mean(0)**2).mean
    tone = (mean - (total - mean) / (e.shape[0] - 1)).clamp(1e-12, nil)
    [tone, total - tone].map { |p| 10 * Math.log10(p.clamp(1e-12, nil)) }
  end

  %i[crush aquantize quantize].each do |name|
    it "leaves no tone at 1 and some of it at 0.5 (#{name})" do
      tone0, = error_parts(name, 0)
      tone5, hiss5 = error_parts(name, 0.5)
      tone1, hiss1 = error_parts(name, 1)
      expect(tone0).to be_within(0.5).of(-10)
      expect(tone5 - tone0).to be_between(-13, -8) # (some aliasing left, on purpose)
      expect(tone1 - tone0).to be < -30
      expect(hiss5).to be_between(-9.5, -7.5)
      expect(hiss1).to be_within(0.7).of(-6) # (1/4 of a step squared: 5 dB over 1/12)
    end
  end

  it 'peaks at a full step either way at 1, triangular' do
    # (a step of 1 under a held 0.25: what the rounding saw is one of three values)
    x = collect(array(Numo::SFloat.new(200_000).fill(0.25)).aquantize(1, dither: 1, seed: 1), 200_000)
    share = ->(v) { x.eq(v).count_true / 200_000.0 }
    # P(noise >= 0.25) = 0.75 ** 2 / 2, P(noise < -0.75) = 0.25 ** 2 / 2
    expect(share.(1)).to be_within(0.005).of(0.28125)
    expect(share.(-1)).to be_within(0.003).of(0.03125)
    expect(share.(0) + share.(1) + share.(-1)).to be_within(1e-9).of(1)
  end

  it 'turns without a jump: a moving amount stays within the rounding error of its noise' do
    step = 0.02
    bits = 1 - Math.log2(step)
    amount = -> { 2.hz.lfo.at(0..1) }
    x = -> { 90.hz.sine.at(0.3) }
    { x.().aquantize(step, dither: amount.(), seed: 1) => x.(),
      x.().quantize(step, dither: amount.(), seed: 1) => x.().quantize(1e-7),
      x.().crush(bits: bits, rate: nil, dither: amount.(), seed: 1) => x.(),
      x.().crush(bits: bits, dither: amount.(), seed: 1) => x.().crush(bits: nil) }.each do |node, clean|
      diff = collect(node, 48000) - collect(clean, 48000)
      expect(diff.abs.max).to be_between(step, step * 1.501), node.to_s
    end
  end

  it 'leaves 0 as smoothly: an amount near 0 is well under the rounding error' do
    QUANTIZERS.slice('crush', 'quantize', 'aquantize').each do |name, make|
      diff = collect(make.(saw, dither: 0.0001, seed: 1), 48000) - collect(make.(saw), 48000)
      expect(Math.sqrt((diff**2).mean)).to be < 0.05 / Math.sqrt(12) / 10, name
    end
  end

  it 'crushes its hiss: one random number for each held sample' do
    out = collect(array(Numo::SFloat.new(48000).fill(0.3)).crush(bits: 5, rate: 6000, dither: 1, seed: 2), 48000)
    expect(out.reshape(6000, 8).to_a.all? { |held| held.uniq.length == 1 }).to eq(true)
    expect(out.to_a.uniq.length).to be > 2
  end

  it 'stops with the sound: 20 ms after it, fading over 50 ms, and comes back with it' do
    data = Numo::SFloat.zeros(24000)
    data[0...4800] = 0.2
    data[14400...19200] = 0.2
    { crush: ->(x) { x.crush(bits: 6, rate: nil, dither: 1, seed: 1) }, aquantize: ->(x) { x.aquantize(6.bits, dither: 1, seed: 1) },
      quantize: ->(x) { x.quantize(6.bits, dither: 1, seed: 1) } }.each do |name, q|
      out = collect(q.(array(data)), 24000)
      expect(out[4900...5760].ne(0).count_true).to be > 100, name.to_s
      expect(out[8161...14400].abs.max).to be < 1e-6, name.to_s
      expect(out[14410...19200].to_a.uniq.length).to be > 2, name.to_s
      expect(out[22561..].abs.max).to be < 1e-6, name.to_s
    end
    expect(collect(array(Numo::SFloat.zeros(4800)).crush(dither: 1), 4800).abs.max).to eq(0)
  end

  it 'draws a seed only when it is on, and leaves the jitter and later draws alone' do
    after = ->(&b) { m.seed(5); b.(); m.next_seed }
    none = after.() {}
    expect(after.() { saw.crush; saw.quantize(0.1, dither: 0); saw.aquantize(0.1); saw.crush(bits: nil, dither: 1) }).to eq(none)
    expect(after.() { m.stereo(saw, saw).crush(bits: nil, dither: 1); m.stereo(saw, saw).quantize(0, dither: 1) }).to eq(none)
    expect(after.() { saw.crush(dither: 0.5) }).not_to eq(none)
    expect(after.() { saw.crush(dither: 0.5, jitter: 0.1) }).to eq(after.() { saw.crush(jitter: 0.1) })
    m.seed(8)
    a = collect(saw.crush(jitter: 0.5, bits: 16, dither: 1), 4800)
    m.seed(8)
    b = collect(saw.crush(jitter: 0.5, bits: 16), 4800)
    expect((a - b).abs.max).to be < 1e-4 # (the same hold instants)
  end

  it 'gives channels their own noise from one seed, and leaves their hold clocks alone' do
    calls = [->(x, **o) { x.crush(bits: 5, **o) }, ->(x, **o) { x.quantize(0.05, **o) }, ->(x, **o) { x.aquantize(0.05, **o) }]
    calls.each do |call|
      [{}, { seed: 5 }].each do |seed|
        out = call.(MB::Sound.stereo(saw, saw), dither: 1, **seed).outputs.map { |o| collect(o, 2400) }
        expect(out[0]).not_to eq(out[1])
        expect(out[0]).to eq(collect(call.(saw, dither: 1, **seed), 2400)) unless seed.empty?
      end
    end
    out = MB::Sound.stereo(saw, saw).crush(bits: 16, dither: 1, jitter: 0.5, seed: 5).outputs.map { |o| collect(o, 2400) }
    expect((out[0] - out[1]).abs.max).to be_between(1e-6, 1e-4)
    m.seed(5)
    alone = MB::Sound.stereo(saw, saw).crush(jitter: 0.5).outputs.map(&:seed)
    m.seed(5)
    expect(MB::Sound.stereo(saw, saw).crush(jitter: 0.5, dither: 1).outputs.map(&:seed)).to eq(alone)
    m.seed(5)
    drawn = m.next_seed
    m.seed(5)
    MB::Sound.stereo(saw, saw).crush(dither: MB::Sound.channels(0, 0))
    expect(m.next_seed).to eq(drawn)
  end

  it 'saves in a graph document with the same noise, mono or stereo' do
    graphs = [
      -> { saw.crush(dither: 0.5) }, -> { MB::Sound.stereo(saw, saw).crush(dither: 0.5) }, -> { MB::Sound.stereo(saw, saw).quantize(0.1, dither: 0.5) },
      -> { (saw + m.noise * 0.1).pan(0.2).aquantize(0.1, dither: MB::Sound.channels(0.3, 1)) }, -> { MB::Sound.stereo(saw, saw).bitcrush(dither: 1, seed: 4) },
    ]
    graphs.each do |make|
      m.seed(4)
      node = make.()
      text = m::GraphIO.dump(node)
      expect(text).not_to include('WARNING')
      m.seed(99)
      copy = m::GraphIO.load(text)
      copy = copy.graph if !copy.respond_to?(:outputs) && copy.respond_to?(:graph)
      render = ->(n) { 3.times.map { n.outputs.map { |o| o.sample(800).dup } } }
      expect(render.(copy)).to eq(render.(node)), text
    end
  end

  it 'prints back as Ruby with the same noise' do
    expect(saw.crush(bits: 8, dither: 0.5).to_ruby).to include('.crush(bits: 8, dither: 0.5)')
    expect(saw.quantize(0.1, dither: 1, seed: 4).to_ruby).to include('.quantize(0.1, dither: 1, seed: 4)')
    [saw.crush(dither: 0.5), saw.quantize(0.1, dither: 0.5), saw.aquantize(0.1, dither: 0.2.hz.lfo.at(0..1))].each do |node|
      copy = eval(node.to_ruby(seeds: true)) # rubocop:disable Security/Eval
      expect(collect(copy, 4800)).to eq(collect(node, 4800))
    end
  end

  it 'describes itself and declares its range' do
    expect(saw.crush(dither: 0.5).to_s).to eq('Crusher 8 bits, 8000 Hz, dither 0.5')
    expect(saw.crush(dither: 1.hz.lfo).to_s).to include('node dither')
    [saw.crush(dither: 0.5), saw.aquantize(0.1, dither: 0.5)].each do |n|
      expect(n.param_info[:dither].to_h.slice(:value, :range)).to eq(value: 0.5, range: 0.0..1.0)
    end
    [saw.quantize(0.1, dither: 1.hz.lfo), saw.aquantize(0.1, dither: 1.hz.lfo), saw.crush(dither: 1.hz.lfo)].each do |n|
      expect(n.sources.keys).to include(:dither)
      expect(n.param_range(:dither)).to eq(0.0..1.0)
    end
  end

  it 'takes true for 1, limits nodes to 0..1, and rejects other amounts' do
    run = ->(d) { collect(saw.aquantize(0.1, dither: d, seed: 1), 1000) }
    expect(run.(true)).to eq(run.(1))
    expect(run.(3.constant)).to eq(run.(1))
    expect(run.(-1.constant)).to eq(collect(saw.aquantize(0.1), 1000))
    [1.5, -0.1, :loud, [0.5], 1i, Float::NAN].each do |bad|
      [-> { saw.crush(dither: bad) }, -> { saw.quantize(0.1, dither: bad) }, -> { saw.aquantize(0.1, dither: bad) },
       -> { saw.crush(bits: nil, dither: bad) }, -> { saw.quantize(0, dither: bad) }].each do |make|
        expect(&make).to raise_error(ArgumentError, /dither must be a number from 0 to 1/)
      end
    end
    expect { m::GraphNode::Shaper.new(saw, mode: :clip, p1: -1, p2: 1, dither: 1) }.to raise_error(ArgumentError, /Dither is for the antialiased quantizer/)
    complex = -> { m::ArrayInput.new(data: Numo::SComplex[0.5, 0.2i]) }
    expect { complex.().quantize(0.1, dither: 1).sample(2) }.to raise_error(ArgumentError, /complex/)
    expect { complex.().aquantize(0.1, dither: 1).sample(2) }.to raise_error(ArgumentError, /complex/)
  end

  it 'ends with its input or its amount' do
    [->(x, d) { x.crush(dither: d) }, ->(x, d) { x.quantize(0.1, dither: d) }, ->(x, d) { x.aquantize(0.1, dither: d) }].each do |q|
      expect(collect(q.(array([0.3] * 1000), 1), 5000).length).to eq(1000)
      expect(collect(q.(saw, array([0.5] * 1100)), 5000).length).to eq(1100)
    end
  end

  it 'carries its noise and gate through a rebuild, with dither added or removed' do
    makes = [->(d, x) { x.crush(bits: 5, rate: 7000, dither: d, seed: 1) }, ->(d, x) { x.quantize(0.05, dither: d, seed: 1) }, ->(d, x) { x.aquantize(0.05, dither: d, seed: 1) }]
    makes.each do |make|
      # (one long source, split between the old node and the new one)
      source = collect(saw, 1500)
      [[1, 1], [0, 1], [1, 0]].each do |from, to|
        old = make.(from, array(source[0...1000]))
        collect(old, 1000)
        fresh = make.(to, array(source[1000...1500]))
        fresh.plan_restore(old.plan_snapshot)
        got = collect(fresh, 500)
        if from == to || to == 0
          # (exactly the graph that was never replaced; at 0, the undithered one, but for the held sample)
          expect(got[8..]).to eq(collect(make.(to, array(source)), 1500)[1008..])
        else
          # (dither starts fresh, the hold and the half-sample filter go on: within its noise)
          expect((got - collect(make.(0, array(source)), 1500)[1000..]).abs.max).to be < 0.11
        end
      end
    end
  end

  it 'carries what a sleeping crusher last read, and catches up on complex settings by their real parts' do
    make = ->(x) { x.crush(bits: 5, rate: 7000, dither: 1, seed: 1) }
    source = collect(saw, 2000)
    old = make.(array(source[0...1000]))
    collect(old, 1000)
    fresh = make.(array(source[1000...2000]))
    fresh.plan_restore(old.plan_snapshot)
    fresh.catch_up_draws(500)
    same = make.(array(source))
    collect(same, 1000)
    same.catch_up_draws(500)
    expect(collect(fresh, 1000)).to eq(collect(same, 1000))

    complex = ->(v) { m::ArrayInput.new(data: Numo::SComplex.new(1000).fill(v)) }
    node = saw.crush(rate: complex.(7000), dither: complex.(0.5), seed: 1)
    node.sample(800)
    expect { node.catch_up_draws(500) }.not_to raise_error
  end

  describe 'the kernels' do
    let(:rng) { Random.new(3) }

    def noise(n, scale)
      Numo::SFloat.cast(Array.new(n) { (rng.rand - 0.5) * scale })
    end

    def expect_same(a, b)
      expect(a.map { |x| x.is_a?(Numo::NArray) ? x.to_a : x }.inspect).to eq(b.map { |x| x.is_a?(Numo::NArray) ? x.to_a : x }.inspect)
    end

    it 'match their mirrors with edge-case steps, amounts, rates, and levels' do
      n = 600
      odd = Numo::SFloat.cast([0, -0.1, Float::NAN, Float::INFINITY, 1e-9, 0.25] * 100)
      quiet = noise(n, 1) * 1e-4
      quiet[0...10] = 0.5
      [nil, 4000.0, noise(n, 9000) + 5000].product([0.1, odd], [0.0, 1, odd], [noise(n, 1), quiet, 0.3]).each do |rate, step, amount, x|
        args = -> {
          [Numo::SFloat.zeros(n), x, rate, step, amount, rate && Numo::DFloat[1, 0, 1, 0], rate && Numo::UInt64[4], Numo::DFloat[0, Float::INFINITY],
           Numo::UInt64[2**64 - 5], 8000, 0.3, 1]
        }
        a, b = args.(), args.()
        m::FastLofi.crush(*a)
        described_class.crush_ruby(*b)
        expect_same(a, b)
      end
      [0.0, 1, odd].product([noise(n, 1), quiet]).each do |amount, x|
        args = -> { [x.dup, 0.1, amount, [0.0, 0.0, 0.0, 0], Numo::DFloat[0, Float::INFINITY], Numo::UInt64[7], 8000] }
        a, b = args.(), args.()
        expect(m::FastClip.shape_dither(*a)).to eq(m::Shaper.shape_dither_ruby(*b))
        expect_same(a.drop(3), b.drop(3))
      end
    end

    it 'reject bad arguments' do
      good = [Numo::SFloat.zeros(4), 0.1, nil, 0.1, 1, nil, nil, Numo::DFloat[0, 0], Numo::UInt64[1], 48000, 0.0, 0]
      expect { m::FastLofi.crush(*good) }.not_to raise_error
      { 0 => Numo::DFloat.zeros(4), 1 => Numo::SFloat.zeros(3), 2 => 8000.0, 3 => Numo::SFloat.zeros(5), 4 => Numo::SFloat.zeros(5),
        7 => Numo::DFloat[0], 8 => Numo::UInt64[1, 2], 9 => 0, 10 => 2.0, 11 => 3 }.each do |i, bad|
        expect { m::FastLofi.crush(*good.dup.tap { |g| g[i] = bad }) }.to raise_error(ArgumentError), "argument #{i}"
      end
      good = [Numo::SFloat.zeros(4), 0.1, 1, [0.0, 0.0, 0.0, 0], Numo::DFloat[0, 0], Numo::UInt64[1], 48000]
      expect { m::FastClip.shape_dither(*good) }.not_to raise_error
      { 1 => 0, 2 => Numo::SFloat.zeros(5), 3 => [0.0], 4 => Numo::DFloat[0], 5 => Numo::UInt64[1, 2], 6 => 0 }.each do |i, bad|
        expect { m::FastClip.shape_dither(*good.dup.tap { |g| g[i] = bad }) }.to raise_error(ArgumentError), "argument #{i}"
      end
    end
  end
end
