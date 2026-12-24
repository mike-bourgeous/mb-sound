# A multitap retyped with another number of taps (Session::Carry's adoption,
# m7-handover-1): the line and the taps that stay go on, a new tap fades in,
# and one that went fades out.  Before, the echoes started again from nothing.
RSpec.describe(MB::Sound::GraphNode::MultitapDelay, :aggregate_failures) do
  # A multitap of a slow sine (from sample +from+ on) at +times+ (samples).
  def multitap(times, from: 0)
    n = from - 1
    source = 0.constant.proc { |x| x.map { Math.sin((n += 1) * 0.01) } }
    source.multitap(*times.map(&:samples))
  end

  # The taps after +blocks+ blocks of +old+ and a handover to +times+: their
  # sum, or their mean with +mean+.  Returns [before, after].
  def handover(old, times, mean: false, size: 100, played: 2000)
    a = multitap(old)
    b = multitap(times, from: played)
    out = [a, b].map { |t| mean ? t.mono : t.to_a.sum }
    before = Array.new(played / size) { out[0].sample(size).to_a }.flatten
    delays = [a, b].map { |t| MB::Sound::GraphNode.climb_tee_tree(t.to_a[0]) }
    expect(delays[1].carry_fits?(delays[0])).to eq(true)
    MB::Sound::Session::Carry::Matcher.new.places([[out[0], out[1]]])
    delays[1].carry_adopt(delays[0])
    [before, Array.new(12) { out[1].sample(size).to_a }.flatten]
  end

  def bend(x) = x.each_cons(3).map { |a, b, c| (a - 2 * b + c).abs }.max

  tap = ->(t, i) { Math.sin((i - t) * 0.01) }

  it 'goes on with the taps that stay, whatever their place, and crosses over in 5 ms' do
    [[[300, 500, 700], [300, 500, 700, 900]], [[300, 500, 700], [500, 700]], [[300, 500], [500, 300, 100]]].each do |old, new|
      [100, 367].each do |size|
        before, after = handover(old, new, size: size, played: size * 20)
        at = size * 20
        expect(before.last).to be_within(1e-4).of(old.sum { |t| tap.(t, at - 1) })
        expect(after[0]).to be_within(0.02).of(old.sum { |t| tap.(t, at) })
        after[240...1000].each_with_index { |x, i| expect(x).to be_within(1e-3).of(new.sum { |t| tap.(t, at + 240 + i) }) }
        expect(bend(before.last(200) + after.first(400))).to be < 0.01
      end
    end
  end

  it 'keeps the taps as loud where they are mixed to one channel' do
    before, after = handover([300, 500, 700], [300, 500, 700, 900], mean: true)
    expect(bend(before.last(200) + after.first(400))).to be < 0.01
    expect(after[400]).to be_within(1e-3).of([300, 500, 700, 900].sum { |t| tap.(t, 2400) } / 4)
  end

  it 'fades a longer tap in from where the line has something for it' do
    a = multitap([100])
    line = MB::Sound::GraphNode.climb_tee_tree(a.to_a[0])
    a.to_a[0].sample(100)
    held = line.instance_variable_get(:@line).capacity
    (held / 100 + 1).times { a.to_a[0].sample(100) }
    expect(line.instance_variable_get(:@line).capacity).to eq(held)
    b = multitap([100, held + 1000], from: (held / 100 + 2) * 100)
    MB::Sound::GraphNode.climb_tee_tree(b.to_a[0]).carry_adopt(line)
    long = Array.new(20) { b.to_a.map { |t| t.sample(100).to_a }[1] }.flatten
    expect(long[0...1000]).to all(eq(0))
    expect(bend(long)).to be < 0.01
    expect(long.last(200).map(&:abs).max).to be > 0.5
  end
end
