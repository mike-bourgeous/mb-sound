# Curves drawn by their points, Curve[x => value] (his pick, 2026-12-19).
RSpec.describe('MB::Sound::Curve[x => value]', :aggregate_failures) do
  let(:curve) { MB::Sound::Curve }

  # Every kind: straight, one shape, one per stretch, jumps, units, x of
  # their own, one point.
  let(:kinds) {
    [
      curve[0 => 0, 0.2 => 1, 0.6 => 0.3, 1 => 0],
      curve[0 => 0, 0.2 => 1, 1 => 0, curve: :smooth],
      curve[0 => [0, :fast], 0.2 => [1, curve[:elastic, overshoot: 0.4]], 0.5 => [-2, :fast], 1 => 0],
      curve[0 => 1, 0.25 => [1, -1], 1 => -1],
      curve[0 => 1, 1/3r => -1, 1 => 0.5, curve: :hold],
      curve[0 => 1.hz, 1 => 15.hz, 2 => 300.hz, 3 => 1.hz],
      curve[-1 => -20.db, 0 => [-3.db, -6.db], 2 => -60.db, curve: -30],
      curve[0 => 0.oct, 1 => 2.oct, curve: [0.25, 0.1, 0.25, 1]],
      curve[36 => 0, 60 => 1],
      curve[3 => 4],
    ]
  }

  it 'goes through its points in straight lines, as typed, and holds its ends' do
    c = curve[0 => 0, 1 => 10, 3 => 4]
    expect([-1, 0, 0.5, 1, 2, 3, 9].map { |x| c.(x) }).to eq([0, 0, 5, 10, 7, 4, 4])
    expect([c.domain, c.unit, c.ends, c.extent]).to eq([0.0..3.0, nil, [0, 4], [0, 10]])
    expect(curve[3 => 4, 0 => 0, 1 => 10]).to eq(c) # (in any order)
  end

  it 'gives every point its own value, and the same from #call and #map' do
    kinds.each do |c|
      lo = c.domain.begin
      hi = c.domain.end
      x = Numo::DFloat.linspace(lo - 0.5, hi + 0.5, 3001)
      expect(c.map(x)).to eq(Numo::DFloat.cast(x.to_a.map { |v| c.call(v) })), c.to_ruby
      c.rows.each { |at, _, value| expect(c.(at)).to eq(value), "#{c.to_ruby} at #{at}" }
    end
  end

  it 'jumps where a point has two values: arriving at the first, leaving from the second' do
    c = curve[0 => 0, 1 => [1, 5], 2 => 6]
    expect(c.(1 - 1e-9)).to be_within(1e-6).of(1)
    expect([c.(1), c.value(1.0, side: :left), c.(1.5)]).to eq([5, 1, 5.5])
  end

  # (Length#before, tween-loop-1: his idea, 2026-12-27)
  it 'takes a jump in lengths as two points, just before a place and there' do
    ruby = ->(code) { MB::Sound.module_eval(code, __FILE__, __LINE__) }
    two = ruby.('Curve[0 => 0, 4.bars => [0.3, :fast], 4.bars.before => 1, 8.bars => 0]')
    one = ruby.('Curve[0 => 0, 4.bars => [1, 0.3, :fast], 8.bars => 0]')
    expect(two.rows).to eq(one.rows)
    expect(two.points).to eq(one.points)
    x = Numo::DFloat.linspace(-1, 9, 1001)
    expect(two.map(x)).to eq(one.map(x))
    # (typed in any order, printed left to right, through .fit too)
    expect(two.to_ruby).to eq('Curve[0 => 0, 4.bars.before => 1, 4.bars => [0.3, :fast], 8.bars => 0]')
    expect(two.fit.to_ruby).to eq("#{two.to_ruby}.fit")
    expect(ruby.(two.to_ruby)).to eq(two)
    expect(two.fit.closed.map(x)).to eq(one.fit.closed.map(x))
    expect([two.at(4.bars.before), two.at(4.bars), two.at(12.bars.before, round: true)]).to eq([1, 0.3, 1])
    # (16 beats are the same place; alone it is a point)
    expect(ruby.('Curve[0 => 0, 16.beats.before => 1, 4.bars => 0.3]').rows[1]).to eq([4.0, 1.0, 0.3])
    expect(ruby.('Curve[0 => 0, 4.seconds.before => [1, :hold], 6.seconds => 0]').rows).to eq(ruby.('Curve[0 => 0, 4.seconds => [1, :hold], 6.seconds => 0]').rows)
    {
      'Curve[0 => 0, 4.bars.before => [1, 2], 4.bars => 0]' => /one value, .* 4\.bars => 2/,
      'Curve[0 => 0, 4.bars.before => [1, :fast], 4.bars => 0]' => /give it to the point there: 4\.bars => \[0, :fast\]/,
      'Curve[0 => 0, 4.bars.before => 1, 4.bars => [0.5, 0]]' => /Two values arrive at 4\.bars/,
      'Curve[0 => 0, 1.second.before => 1, 1000.ms.before => 2.0, 1000.0.ms.before => 3]' => /Two values just before the same place/,
      'Curve[0 => 0, 4.bars.before => 1, 2.seconds => 0]' => /one kind/,
      '0.bars.before' => /over 0/,
      '-1.bars.before' => /over 0/,
      '0.5.hz.lfo.seconds.before' => /fixed length/,
    }.each { |code, message| expect { ruby.(code) }.to raise_error(ArgumentError, message), code }
  end

  it 'takes one shape for every stretch, or in a point one for the way from it' do
    all = curve[0 => 0, 2 => 1, 4 => 0, curve: :slow]
    expect([all.(1), all.(3)]).to eq([0.25, 0.75])
    turns = curve[0 => 0, 2 => [1, :hold], 4 => 0, 6 => 1, curve: :slow]
    expect([turns.(1), turns.(3), turns.(4), turns.(5)]).to eq([0.25, 1, 0, 0.25])
    jump = curve[0 => 0, 2 => [1, -1, :hold], 4 => [0, :linear], 6 => 1, curve: :slow]
    expect([jump.(1), jump.(2), jump.(3), jump.(4), jump.(5)]).to eq([0.25, -1, -1, 0, 0.5])
    # (a number beside a value is a jump, a bend in dB beside a jump)
    expect(curve[0 => [0, -30], 1 => 0].(0)).to eq(-30)
    expect(curve[0 => [0, 1, -30], 1 => 0]).not_to eq(curve[0 => [0, 1], 1 => 0])
  end

  it 'moves in pitch between frequencies, in dB between levels, in octaves between octaves' do
    expect(curve[0 => 100.hz, 1 => 1600.hz].(0.5)).to be_within(1e-9).of(400)
    expect(MB::Sound.module_eval('Curve[0 => C4, 1 => C5].(0.5) / Fs4.frequency')).to be_within(1e-12).of(1)
    expect(curve[0 => -20.db, 1 => 0.db].(0.5)).to be_within(1e-12).of(10**-0.5)
    expect(curve[0 => 0.oct, 1 => 3.oct].(0.5)).to eq(1.5)
  end

  it 'is a Curve over 0 to 1 wherever one goes from one value to another' do
    c = curve[0 => 0, 1 => 0.2, 4 => 1]
    x = Numo::DFloat.linspace(0, 1, 1001)
    expect(curve.from(c).map(x)).to eq(curve[0 => 0, 0.25 => 0.2, 1 => 1].map(x))
    expect(curve.from(c)).to equal(curve.from(c))
    expect(c.reverse.(0.75)).to be_within(1e-12).of(0.8)
    expect((c >> :quad).(0.25)).to be_within(1e-12).of(0.04)
    kinds.each do |k|
      next if k.domain.begin == k.domain.end
      u = k.progress
      near = u.map(x)
      jumps = u.rows.select { |_, a, b| a != b }.map(&:first)
      off = (u.lookup(x.dup) - near).abs
      off[(x - jumps[0]).abs.lt(1e-9)] = 0 if jumps.any? # (a table gives a jump's first value, as at any curve's)
      expect(off.max).to be < 2e-3 * (k.extent[1] - k.extent[0]).abs, k.to_ruby
    end
    g = MB::Sound.tween([100.0, 200.0], 1.n64, curve: c)
    n = (1.n64.to_seconds * 48000).round
    y = g.sample(n + 10)
    expect(y[n / 4]).to be_within(1.5).of(120)
    expect(y[n + 5]).to eq(200)
    expect { curve.from(curve[0 => 1.hz, 1 => 2.hz]) }.to raise_error(ArgumentError, /values in Hz.*node\.ease\(Curve\[0 => 1\.hz, 1 => 2\.hz\]\)/)
  end

  it 'prints as typed, which makes the same curve' do
    kinds.each do |c|
      expect(MB::Sound.module_eval(c.to_ruby)).to eq(c)
      expect(c.inspect).to eq(c.to_ruby)
      loaded = MB::Sound::GraphIO.load("graph #{MB::Sound::GraphIO::FORMAT}\n1.constant.aease(#{c.to_ruby})\n")
      expect(loaded.curve).to eq(c)
      expect(loaded.to_ruby).to include("aease(#{c.to_ruby})")
    end
    text = 'Curve[0 => [0, :fast], 1/3r => [1, 0.5, -20], 0.5 => [1, Curve[:elastic, overshoot: 0.4, cycles: 3.0]], 1 => 0]'
    expect(MB::Sound.module_eval(text).to_ruby).to eq(text)
    expect(curve[0 => 0, 2 => 1].reverse.to_ruby).to eq('Curve[0.0 => 0, 1.0 => 1].reverse')
    expect(curve[0 => 0, 1 => 1, curve: ->(x) { x }].to_ruby).to be_nil
  end

  it 'keeps a graph document\'s param in a point by its name' do
    text = "graph #{MB::Sound::GraphIO::FORMAT}\nparam :top, 0.75\n1.constant.aease(Curve[0 => 0, 1 => top])\n"
    g = MB::Sound::GraphIO.load(text)
    expect(g.sample(2).to_a).to eq([0.75, 0.75])
    expect(MB::Sound::GraphIO.dump(g)).to include('param :top, 0.75', 'aease(Curve[0 => 0, 1 => top])')
  end

  it 'gives one curve, with its tables, to every voice that writes the same' do
    a = curve[0 => 0, 0.3 => 200, 1 => 1]
    expect(curve[0 => 0, 0.3 => 200, 1 => 1]).to equal(a)
    expect(curve[0 => 0, 0.3 => 200, 1 => 2]).not_to eq(a)
    expect(curve[0 => 0, 0.3 => 200, 1 => 1, curve: :smooth]).not_to eq(a)
    expect(curve[0 => 1.hz, 1 => 2.hz]).to equal(curve[0 => 1.hz, 1 => 2.hz])
  end

  it 'keeps the notes it was drawn with in another tuning, over 0 to 1 too' do
    c = MB::Sound.module_eval('Curve[0 => C4, 2 => C5]')
    was = c.(0)
    MB::Sound.tuning(a4: 432)
    expect(c.progress.(0)).to eq(was)
    expect(MB::Sound.module_eval('Curve[0 => C4, 2 => C5]').(0)).to be_within(1e-6).of(was * 432 / 440)
  ensure
    MB::Sound.tuning(a4: 440)
  end

  it 'says what is wrong with a curve it cannot draw' do
    {
      -> { curve[] } => /a name .* or points/,
      -> { curve[0 => 0, 1 => 3.hz] } => /plain numbers and Hz/,
      -> { curve[0 => 0, 1 => Float::NAN] } => /not NaN/,
      -> { curve[0 => 0.hz, 1 => 3.hz] } => /frequencies above 0/,
      -> { curve[0 => 0, 1 => 7.st] } => /octaves/,
      -> { curve[0 => (-Float::INFINITY).db, 1 => 0.db] } => /levels/,
      -> { curve[0 => 0, 1 => 1, 1.0 => 2] } => /x 1 twice .*\[arriving, leaving\]/,
      -> { curve[0 => 0, 1 => [1, 2, 3, 4]] } => /two values/,
      -> { curve[0 => 0, 1 => [1]] } => /shape of the way from it/,
      -> { curve[0 => 0, 1 => 1, curve: %i[fast hold]] } => /goes in the point it starts from: Curve\[0 => \[0, :fast\]/,
      -> { curve['a' => 0] } => /x is a number/,
      -> { curve[0 => 0, 1 => 1, overshoot: 0.4] } => /takes curve:.*Curve\[:elastic, overshoot: 0\.4\]/,
      -> { curve[:smooth, 0 => 1] } => /not both/,
      -> { curve.from({ 0 => 0, 1 => 1 }) } => /is Curve\[0 => 0, 1 => 1\]/,
    }.each { |make, message| expect { make.() }.to raise_error(ArgumentError, message) }
    expect(curve[{ 0 => 0, 1 => 1 }]).to eq(curve[0 => 0, 1 => 1])
  end

  describe 'in ease and aease' do
    def input(*values) = MB::Sound::ArrayInput.new(data: [Numo::SFloat.cast(values)])

    it 'reads the signal as the curve\'s x and gives its values, exactly in aease' do
      x = [-1, 0, 0.5, 1, 1.5, 2, 3, 4]
      expect(input(*x).aease(curve[0 => 1.hz, 1 => 15.hz, 2 => 300.hz, 3 => 1.hz]).sample(8).to_a.values_at(0, 1, 3, 5, 6, 7)).to eq([1, 1, 15, 300, 1, 1])
      # a jump on its number, whatever the x (12 over 49 rounds)
      (1..60).each do |n|
        c = curve[0 => 0, n => [0, 1], 61 => 1]
        expect(input(n - 1, n).aease(c).sample(2).to_a).to eq([0, 1]), "at #{n}"
      end
      # (0.7 and 0.9 are a hair less in a signal)
      (1..99).each do |n|
        x = n / 100.0
        c = curve[0 => 0, x => [0, 1], 1 => 1]
        expect(input(x - 0.001, x).aease(c).sample(2).to_a).to eq([0, 1]), "at #{x}"
        expect(input(x).aease(curve[0 => 0, x => 0.5, 1 => 1, curve: :hold]).sample(1)[0]).to eq(0.5), "held at #{x}"
      end
      expect(input(-1, 0, 1).aease(curve[0 => 0, 0.5 => 1, 1 => 0], in: -1..1, out: 100..300).sample(3).to_a).to eq([100, 300, 100])
      expect(input(-2, -1, 1, 2).aease(curve[0 => 0, 1 => 1, 2 => 0.5], symmetric: true).sample(4).to_a).to eq([-0.5, -1, 1, 0.5])
    end

    it 'has edges at the curve\'s own ends' do
      c = curve[1 => 0, 3 => 1]
      { wrap: [0.75, 0.25], mirror: [0.25, 0.75], extend: [-0.25, 1.25], clamp: [0, 1] }.each do |edges, want|
        expect(input(0.5, 3.5).aease(c, edges: edges).sample(2).to_a).to eq(want), edges.to_s
      end
    end

    it 'antialiases as the other curves do: half a sample late, within its values, the C kernel as its mirror' do
      shaper = MB::Sound::GraphNode::CurveShaper
      ramp = Numo::SFloat.linspace(-0.2, 1.2, 4800)
      wide = Numo::SFloat.cast(Numo::NMath.sin(Numo::DFloat.new(2400).seq * 0.07) * 4)
      kinds.each do |c|
        lo = c.domain.begin
        width = [c.domain.end - lo, 1].max
        node = MB::Sound::ArrayInput.new(data: [ramp * width + lo]).ease(c)
        y = node.sample(4800)
        mid = (ramp[1..] + ramp[0...-1]) * 0.5 * width + lo
        near = (y[1..] - Numo::SFloat.cast(c.map(mid))).abs.sort
        expect(near[-10]).to be < 3e-3 * [c.extent[1] - c.extent[0], 1e-3].max, c.to_ruby # (all but the samples at jumps)

        node = MB::Sound::ArrayInput.new(data: [wide]).ease(c)
        y = node.sample(2400).dup
        expect(y).to eq(shaper.shape_ruby(wide, node.instance_variable_get(:@params), false, [0.0, 0.0, 0.0, 0])), c.to_ruby
        expect(y.minmax.map { |v| v.round(4) }).to all(be_between(c.extent[0].round(4) - 1e-4 * c.extent[1].abs, c.extent[1].round(4) + 1e-4 * c.extent[1].abs)), c.to_ruby
      end
    end

    it 'aliases less than aease' do
      n = 65_536
      k = 1367
      x = Numo::SFloat.cast(Numo::NMath.sin(Numo::DFloat.new(n).seq * 2 * Math::PI * k / n))
      stray = ->(y) {
        power = Numo::Pocketfft.rfft(Numo::DFloat.cast(y)).abs**2
        own = Numo::Bit.zeros(power.length)
        (k...power.length).step(k) { |i| own[i] = 1 }
        10 * Math.log10(power[~own][1..].sum / power[own].sum)
      }
      c = curve[-1 => -1, -0.3 => 0.6, 0.1 => [-0.4, 0.8], 1 => -1]
      made = ->(name) { MB::Sound::ArrayInput.new(data: [x]).public_send(name, c).sample(n) }
      expect(stray.(made.(:ease))).to be < stray.(made.(:aease)) - 8
    end

    it 'says what is wrong' do
      hz = curve[0 => 1.hz, 1 => 2.hz]
      expect { 1.constant.ease(hz, out: 0..10) }.to raise_error(ArgumentError, /gives Hz already/)
      expect { 1.constant.ease(0 => 0, 1 => 2.hz) }.to raise_error(ArgumentError, /ease\(Curve\[0 => 0, 1 => 2\.hz\]\)/)
      expect { 1.constant.ease(curve[-1 => 0, 2 => 1], symmetric: true) }.to raise_error(ArgumentError, /from 0 up/)
      # (one that starts above 0 plays, since its first point's place is a knob from
      # 0 up and what is saved must load; it spans 0 to its last x, as in: does)
      expect(input(-0.75, -0.1, 0.75).aease(curve[0.5 => 0.2, 1 => 1.0], symmetric: true).sample(3).to_a.map { |v| v.round(6) }).to eq([-0.8, -0.28, 0.8])
      s = 0.5.constant.aease(curve[0.5 => 0, 1 => 1], symmetric: true, in: 0..1)
      s.turn_range(0, 0.5) # (its own x now, which start above 0)
      expect(s.sample(1)[0]).to eq(0.5)
      expect(input(-0.5, 0.5).aease(curve[-1 => 0, 1 => 1], symmetric: true, in: -1..1).sample(2).to_a).to eq([-0.5, 0.5])
      expect { 1.constant.lp4(1.constant.ease(curve[0 => 0.oct, 1 => 2.oct])) }.to raise_error(ArgumentError, /octaves/)
    end
  end

  it 'is what `plot` shows of a tween, once around, in bars or seconds' do
    MB::Sound.bpm(120)
    drawn = []
    allow(MB::Sound).to receive(:plot_chart) { |chart, **| drawn << chart }
    MB::Sound.module_eval('meter 3, 4; plot tween([200.hz, 4000.hz], 1.bar, loop: 1.5.bars); plot tween(0 => 0, 2.seconds => 1)')
    expect(drawn.map(&:title)).to eq(['tween smoothstep (bars, over again at 1.5)', 'tween smoothstep (seconds)'])
    expect(drawn[0].marks[0].x.max).to be_within(1e-6).of(1.5)
    expect(drawn[1].marks[0].x.max).to be_within(1e-6).of(2)
  ensure
    MB::Sound.module_eval('meter 4, 4')
  end

  it 'plots over its own x' do
    x, y = MB::Sound.send(:overlay_arrays, curve[1 => 0, 2 => [1, 4], 3 => 5], 9)
    expect(x.to_a).to eq([1, 1.25, 1.5, 1.75, 2, 2, 2.25, 2.5, 2.75, 3])
    expect(y.to_a).to eq([0, 0.25, 0.5, 0.75, 1, 4, 4.25, 4.5, 4.75, 5])
    expect(MB::Sound.send(:overlay_arrays, curve[3 => 4], 2).map(&:to_a)).to eq([[3, 4], [4, 4]])
    expect(MB::Sound.overlay_chart(curve[0 => 0, 3 => 5], curve[:smooth]).title).to eq('Curve[0 => 0, 3 => 5] vs Curve[:smoothstep]')
  end
end
