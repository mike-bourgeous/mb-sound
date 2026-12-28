require_relative '../../../../support/allocation_budget'

RSpec.describe(MB::Sound::GraphNode::SpeakerCone, :aggregate_failures) do
  # Samples every output of +core+ together in buffers of +size+ (an Integer
  # or an Array cycled) for +total+ samples; returns a Hash of name => data.
  def collect_all(core, total, size = 800)
    sizes = Array(size).cycle
    out = Hash.new { |h, k| h[k] = [] }
    n = 0
    while n < total
      len = [sizes.next, total - n].min
      bufs = core.outputs.map { |o| [o.name, o.sample(len)] }
      break if bufs.any? { |_, b| b.nil? }
      bufs.each { |name, b| out[name] << b.dup }
      n += len
    end
    out.transform_values { |list| SpecBuffers.join(list) }
  end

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

  def rms(a) = Math.sqrt((a.cast_to(Numo::DFloat)**2).mean)

  def cone(sig, **opts)
    described_class.new(sig, fs: 45, q: 0.75, seed: 1, **opts)
  end

  # Indices of nonzero samples.
  def hits(data)
    data.to_a.each_index.select { |i| data[i] != 0 }
  end

  # Energy (dB re the total) in the bins within +width+ Hz of +freqs+.
  def band_db(data, freqs, width: 3)
    d = data.cast_to(Numo::DFloat)
    n = d.length
    win = Numo::DFloat.new(n).seq.map { |i| 0.5 - 0.5 * Math.cos(2 * Math::PI * i / n) }
    spec = Numo::Pocketfft.rfft(d * win).abs**2
    bin = 48000.0 / n
    e = freqs.sum { |f| c = (f / bin).round; spec[[c - (width / bin).ceil, 0].max..(c + (width / bin).ceil)].sum }
    10 * Math.log10(e / spec.sum)
  end

  it 'moves the cone far for bass and barely for highs (12 dB per octave above fs)' do
    low = collect_all(cone(20.hz.sine.at(0.5), stiffen: 0, latency: 0), 48000)
    high = collect_all(cone(720.hz.sine.at(0.5), stiffen: 0, latency: 0), 48000)
    # Below fs (45 Hz) the cone follows the input: x ~ drive * input
    expect(low[:excursion][24000..].abs.max).to be_within(0.01).of(0.5 * 1.01) # (|H| at 20/45 Hz with Q 0.75)
    # Four octaves above fs: (45 / 720)^2 = -48 dB
    ratio = high[:excursion][24000..].abs.max / low[:excursion][24000..].abs.max
    expect(20 * Math.log10(ratio)).to be_within(3).of(-48 - 1.6)
  end

  it 'radiates the input unchanged well above fs, and delays every output by its latency' do
    c = cone(2000.hz.sine.at(0.3), latency: 0.001)
    expect(c.latency).to eq(48)
    out = collect_all(c, 9600)
    dry = 2000.hz.sine.at(0.3).sample(9600)
    err = rms(out[:cone][4848...9600] - dry[4800...9552]) / rms(dry)
    expect(20 * Math.log10(err)).to be < -30
    expect(out[:cone][0...48].abs.max).to eq(0)
  end

  it 'places flap impulses at each turnaround plus the flap delay plus the latency' do
    c = cone(30.hz.sine.at(0.4), latency: 0.002, impulses: :sample,
      flaps: [{ threshold: 0.0, slack: 0.0, delay: 0.001, jitter: 0 }])
    out = collect_all(c, 48000)
    flaps = hits(out[:flap0])
    expect(flaps.length).to be_within(2).of(60) # (two turnarounds per cycle)

    # The excursion's turnarounds (from its own delayed output) plus 48
    x = out[:excursion].cast_to(Numo::DFloat)
    turns = (1...(x.length - 1)).select { |i| (x[i] - x[i - 1]) * (x[i + 1] - x[i]) < 0 }
    turns.last(20).zip(flaps.last(20)).each do |t, h|
      expect(h - t).to be_within(1).of(48) # (rounded to whole samples in :sample mode)
    end
    expect(c.stats[:late]).to eq(0)
  end

  it 'scales flaps by how hard the cone turns around, and needs their slack' do
    flap = [{ threshold: 0.0, slack: 0.0, jitter: 0 }]
    a = collect_all(cone(30.hz.sine.at(0.1), stiffen: 0, flaps: flap), 24000)[:flap0].abs.max
    b = collect_all(cone(30.hz.sine.at(0.4), stiffen: 0, flaps: flap), 24000)[:flap0].abs.max
    expect(b / a).to be_within(0.15).of(4**0.6)
    slack = cone(30.hz.sine.at(0.1), flaps: [{ threshold: 0.0, slack: 0.5, jitter: 0 }])
    expect(collect_all(slack, 24000)[:flap0].abs.max).to eq(0) # (a 0.13 xmax swing never uses up 0.5)
  end

  it 'pops the surround at every big excursion peak, from the cone, not the input' do
    # A 30 Hz sine swinging the cone to about 0.9 xmax: two turnarounds a
    # cycle, each past 0.3 of the way to the 1.8 stop
    c = cone(30.hz.sine.at(0.5), drive: 1.8, impulses: :sample)
    out = collect_all(c, 48000)
    expect(hits(out[:pops]).length).to be_within(2).of(60)
    # The same input at 3 kHz barely moves the cone: no pops
    quiet = collect_all(cone(3000.hz.sine.at(0.5), drive: 1.8, impulses: :sample), 48000)
    expect(quiet[:pops].abs.max).to eq(0)
    # A higher start needs bigger swings
    expect(hits(collect_all(cone(30.hz.sine.at(0.5), drive: 1.8, pop_start: 0.9), 24000)[:pops])).to be_empty
  end

  it 'stops the cone at its limit and marks each hit' do
    c = cone(25.hz.sine, drive: 3, stiffen: 0, limit: 1.2)
    out = collect_all(c, 24000)
    expect(out[:excursion].abs.max).to be <= 1.2 + 1e-6
    # (each contact: one hit, then a few rebounds of falling speed while
    # the drive holds the cone against the stop)
    expect(c.stats[:stops]).to be_between(25, 100)
    expect(out[:stop].abs.max).to be > 0.5
  end

  it 'slips once per winding crossed, so the rub rate follows the cone speed over the winding pitch' do
    # A coil rubbing everywhere: a 20 Hz sine of amplitude ~0.5 travels 2 xmax
    # a cycle, 50 windings of 0.04
    c = cone(20.hz.sine.at(0.5), stiffen: 0, rub_floor: 1.0, winding: 0.04, impulses: :sample, jitter: 0)
    out = collect_all(c, 48000)
    expect(c.stats[:rub]).to be_within(20).of(20 * 2.02 / 0.04)
    # Slips crowd together at mid-travel (fast) and spread out near the turns
    slips = hits(out[:rub])
    gaps = slips.each_cons(2).map { |a, b| b - a }
    # (fastest at mid-travel: 2 pi 20 Hz * 0.505 xmax/s over 0.04 per slip is
    # one slip each 30 samples)
    expect(gaps.min).to be_within(2).of(30)
    expect(gaps.max).to be > 4 * gaps.min
    # Half the winding pitch: twice the slips
    c2 = cone(20.hz.sine.at(0.5), stiffen: 0, rub_floor: 1.0, winding: 0.02, impulses: :sample)
    collect_all(c2, 48000)
    expect(c2.stats[:rub].to_f / c.stats[:rub]).to be_within(0.05).of(2)
  end

  it 'rubs only past the rub start when the coil is centered' do
    c = cone(20.hz.sine.at(0.5), stiffen: 0, rub_start: 0.4, rub_floor: 0, impulses: :sample)
    out = collect_all(c, 24000)
    x = out[:excursion]
    hits(out[:rub]).each { |i| expect(x[i].abs).to be >= 0.4 - 0.05 }
    expect(c.stats[:rub]).to be > 0
    none = cone(20.hz.sine.at(0.5), stiffen: 0, rub_start: 0.8, impulses: :sample)
    collect_all(none, 24000)
    expect(none.stats[:rub]).to eq(0)
  end

  it 'screeches at a rate that follows the acceleration, on low and high notes alike' do
    rates = [40, 160, 640].map { |f|
      c = cone(f.hz.sine.at(0.4), screech_rate: 1000, seed: 2)
      collect_all(c, 48000)
      c.stats[:screech]
    }
    # (above fs the acceleration is about the input: the same rate)
    expect(rates[1].to_f / rates[2]).to be_within(0.15).of(1)
    expect(rates[0]).to be > rates[1] * 0.4
    expect(rates.min).to be > 100
    off = cone(160.hz.sine.at(0.4))
    collect_all(off, 9600)
    expect(off.stats[:screech]).to eq(0)
  end

  it 'chuffs at the fastest point of fast swings (the velocity detector)' do
    c = cone(30.hz.sine.at(0.5), chuff_threshold: 0.2, impulses: :sample)
    out = collect_all(c, 48000)
    chuffs = hits(out[:chuffs])
    expect(chuffs.length).to be_within(2).of(60)
    v = out[:velocity].cast_to(Numo::DFloat)
    chuffs.last(10).each { |i| expect(v[i].abs).to be > 0.95 * v[24000..].abs.max }
  end

  it 'intermodulates: the bass moves the level and phase of the highs' do
    sig = -> { 40.hz.sine.at(0.4) + 3000.hz.sine.at(0.05) }
    clean = collect_all(cone(sig.(), stiffen: 0, bl: 0, doppler: 0), 48000)[:cone][24000..]
    am = collect_all(cone(sig.(), stiffen: 0, bl: 0.5, doppler: 0), 48000)[:cone][24000..]
    fm = collect_all(cone(sig.(), stiffen: 0, bl: 0, doppler: 4), 48000)[:cone][24000..]
    # Force factor: sidebands at 3000 +- 80 Hz (twice the bass: the dips
    # are on both swings)
    side_am = [2920, 3080]
    expect(band_db(clean, side_am)).to be < -90
    expect(band_db(am, side_am)).to be > -60
    # Doppler: sidebands at 3000 +- 40 Hz (once per cycle: the source moves
    # out and back)
    side_fm = [2960, 3040]
    expect(band_db(clean, side_fm)).to be < -90
    expect(band_db(fm, side_fm)).to be > -60
  end

  it 'takes a node for its drive, read per sample' do
    fixed = collect_all(cone(40.hz.sine.at(0.3), drive: 2.0), 9600)
    live = collect_all(cone(40.hz.sine.at(0.3), drive: 2.constant), 9600)
    fixed.each { |name, data| expect(live[name]).to eq(data), name.to_s }
    step = collect_all(cone(40.hz.sine.at(0.3), drive: 0.5.constant.until(0.5).and_then(3.constant)), 48000)[:excursion]
    expect(step[12000...24000].abs.max).to be_within(0.005).of(0.3 * 0.5 * 0.83) # (|H| at 40 Hz, fs 45, Q 0.75)
    expect(step[36000..].abs.max).to be > 0.6
  end

  it 'gives the same outputs at any buffer size' do
    build = -> {
      cone((55.hz.saw.lp4(400) * 0.7), drive: 2.2, bl: 0.4, doppler: 1.5, rub_start: 0.5, rub_floor: 0.2, screech_rate: 900,
        flaps: [{ threshold: 0.05 }, { threshold: 0.4, slack: 0.1 }], seed: 3)
    }
    ref = collect_all(build.(), 9600, 800)
    [[1], [128], *slow_tier([[37, 800, 5]])].each do |sizes|
      got = collect_all(build.(), 9600, sizes)
      ref.each { |name, data| expect(got[name]).to eq(data), "#{name} at #{sizes}" }
    end
  end

  it 'runs only the detectors it is asked for' do
    opts = { drive: 1.8, flaps: [{ threshold: 0 }], chuff_threshold: 0.2 }
    all = collect_all(cone(30.hz.sine.at(0.5), **opts), 9600)
    none = collect_all(cone(30.hz.sine.at(0.5), events: [], **opts), 9600)
    turns = collect_all(cone(30.hz.sine.at(0.5), events: :turns, **opts), 9600)
    %i[pops flap0 chuffs].each { |k| expect(none[k].abs.max).to eq(0) }
    expect(turns[:pops]).to eq(all[:pops])
    expect(turns[:chuffs].abs.max).to eq(0)
    %i[cone excursion velocity wind stop].each { |k| expect(none[k]).to eq(all[k]) }
    expect { cone(30.hz.sine, events: [:flaps]) }.to raise_error(ArgumentError, /:turns and :speed/)
  end

  it 'gives outputs read with different counts the same frames' do
    a, b = Array.new(2) { cone(50.hz.sine) }
    a.cone.sample(100)
    parts = [a.excursion.sample(50).dup, a.excursion.sample(50).dup]
    b.cone.sample(100)
    expect(parts[0].concatenate(parts[1])).to eq(b.excursion.sample(100))
  end

  it 'ends a tail after its input' do
    c = cone(50.hz.sine.until(0.1), tail: 0.05, latency: 0)
    expect(collect(c.cone, 48000).length).to eq(7200)
  end

  it 'checks its settings' do
    expect { cone(50.hz.sine, impulses: :sinc) }.to raise_error(ArgumentError, /:bandlimited or :sample/)
    expect { cone(50.hz.sine, pop_start: 1.5) }.to raise_error(ArgumentError, /pop_start/)
    expect { cone(50.hz.sine, flaps: [{ thresh: 1 }]) }.to raise_error(ArgumentError, /unknown settings/)
    expect { cone(50.hz.sine, bl: -1) }.to raise_error(ArgumentError, /bl/)
  end

  it 'allocates no objects per buffer beyond its input in steady state' do
    build = ->(cone) { src = (55.hz.saw.lp4(400) * 0.7); cone ? cone(src, rub_floor: 0.5, screech_rate: 900, flaps: [{}, {}]).cone : src }
    src = build.(false)
    300.times { src.sample(800) }
    base = AllocationBudget.measure(buffers: 100) { src.sample(800) }
    c = build.(true)
    300.times { c.sample(800) }
    m = AllocationBudget.measure(buffers: 100) { c.sample(800) }
    expect(m.objects_per_buffer - base.objects_per_buffer).to be <= 2, m.report
  end
end
