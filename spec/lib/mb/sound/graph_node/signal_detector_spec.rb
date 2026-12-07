RSpec.describe(MB::Sound::GraphNode::SignalDetector) do
  def input(data) = MB::Sound::ArrayInput.new(data: [Numo::SFloat.cast(data)])

  # A sine of +f+ Hz (a float, so periods need not be whole samples) at
  # amplitude +amp+, starting at +phase+ cycles.
  def sine(f, amp = 1.0, n = 9600, phase: 0.0)
    t = Numo::DFloat.new(n).seq
    Numo::SFloat.cast(Numo::NMath.sin((t * f / 48000 + phase) * 2 * Math::PI) * amp)
  end

  # Samples every output in +outs+ (a Hash of name => node) in turn, in
  # buffers of +sizes+ (cycled), for +total+ samples; returns name =>
  # SFloat (shorter if the outputs ended).
  def collect(outs, total, sizes = [800])
    got = outs.transform_values { [] }
    n = 0
    i = 0
    while n < total
      c = [sizes[i % sizes.length], total - n].min
      lengths = outs.map { |k, o|
        b = o.sample(c)
        got[k] << b.dup if b
        b&.length || 0
      }
      n += lengths.min
      i += 1
      break if lengths.min < c
    end
    got.transform_values { |bufs| bufs.empty? ? Numo::SFloat[] : Numo::SFloat.hstack(bufs) }
  end

  def nonzero(buf) = buf.ne(0).where.to_a

  # A detector on +data+ with the prototype's settings unless given: no
  # lookahead and no hysteresis.
  def ev_of(data, **options) = input(data).detect(**{ lookahead: 0, hysteresis: 0 }.merge(options))

  # The fractional output positions encoded by a sync output (value v on
  # sample k means k - (1 - v)).
  def sync_positions(buf)
    nonzero(buf).map { |k| k - (1 - buf[k]) }
  end

  describe 'zero crossings' do
    it 'finds upward and downward crossings on the first sample past zero, at their fractional times' do
      # 1.37 cycles per 100 samples: crossings fall between samples
      f = 480.0 * 1.37
      x = sine(f, 0.8, 2000, phase: 0.1)
      ev = ev_of(x)
      out = collect({ up: ev.up, down: ev.down, sync: ev.sync }, 2000)

      expected_up = (1..40).map { |k| (k - 0.1) * 48000 / f }.select { |t| t < 1999 }
      expect(nonzero(out[:up])).to eq(expected_up.map(&:ceil))
      expect(sync_positions(out[:sync]).zip(expected_up).map { |a, b| (a - b).abs }.max).to be < 2e-3

      expected_down = (0..40).map { |k| (k + 0.5 - 0.1) * 48000 / f }.select { |t| t < 1999 }
      expect(nonzero(out[:down])).to eq(expected_down.map(&:ceil))
    end

    it 'ignores chatter inside the hysteresis band but places the event where the signal crossed zero' do
      # A slow ramp through zero with a +-0.01 wiggle on top
      x = Numo::SFloat.new(1000).seq.map { |i| (i - 500) * 0.001 + 0.01 * Math.sin(i * 0.9) }
      x = Numo::SFloat.cast(x)
      plain = collect({ up: ev_of(x).up }, 1000)[:up]
      expect(nonzero(plain).length).to be > 1

      ev = ev_of(x, hysteresis: 0.05, lookahead: 2.ms)
      out = collect({ up: ev.up, sync: ev.sync, down: ev.down }, 1000)
      expect(nonzero(out[:up]).length).to eq(1)
      expect(nonzero(out[:down])).to eq([])

      # The last upward crossing of zero before the signal reached +0.05
      last = (1...1000).select { |i| x[i - 1] <= 0 && x[i] > 0 }.select { |i| i < 550 }.last
      t = (last - 1) + (0 - x[last - 1]) / (x[last] - x[last - 1])
      expect(nonzero(out[:up])).to eq([last + 96])
      expect(sync_positions(out[:sync])[0]).to be_within(1e-4).of(t + 96)
    end

    it 'accepts hysteresis in Decibels' do
      ev = ev_of(sine(100, 0.5), hysteresis: -40.db)
      expect(ev.hysteresis).to eq(-40.db)
      expect(nonzero(collect({ up: ev.up }, 9600)[:up]).length).to eq(20)
    end

    it 'keeps upward and downward events a holdoff apart, while the state follows the signal' do
      # 1950 Hz crossings (every 24.6 samples each way), holdoff 1 ms = 48
      # samples: every other one
      ev = ev_of(sine(1950, 1.0, 4800), holdoff: 1.ms)
      out = collect({ up: ev.up, down: ev.down }, 4800)
      [:up, :down].each do |k|
        gaps = nonzero(out[k]).each_cons(2).map { |a, b| b - a }
        expect(gaps.min).to be >= 48
        expect(gaps.max).to be <= 50
        expect(gaps.length).to be > 90
      end
    end

    it 'catches the next hit when a hit ends inside the holdoff' do
      # Short bursts every 2400 samples, each 200 samples of a 480 Hz sine
      # decaying fast: the low band falls below the level within the holdoff
      x = Numo::SFloat.zeros(9600)
      4.times do |k|
        200.times { |i| x[k * 2400 + i] = Math.sin(2 * Math::PI * i / 100.0) * Math.exp(-i / 40.0) }
      end
      ev = ev_of(x, hysteresis: 0.02, holdoff: 20.ms)
      hits = nonzero(collect({ hit: ev.level(0.3) }, 9600)[:hit])
      expect(hits.length).to eq(4)
      expect(hits.map { |h| h / 2400 }).to eq([0, 1, 2, 3])
    end
  end

  describe 'latency and alignment' do
    it 'delays the input by the latency, aligned with the events' do
      x = sine(100, 0.9, 4800)
      ev = ev_of(x, lookahead: 5.ms)
      expect(ev.latency).to eq(240)
      out = collect({ delayed: ev.delayed, up: ev.up }, 4800)
      expect(out[:delayed][240..].to_a).to eq(x[0...(4800 - 240)].to_a)
      expect(out[:delayed][0...240].to_a).to eq([0.0] * 240)
      expect(nonzero(out[:up])).to eq([1 + 240, 480 + 1 + 240, 960 + 1 + 240, 1440 + 1 + 240, 1920 + 1 + 240, 2400 + 1 + 240, 2880 + 1 + 240, 3360 + 1 + 240, 3840 + 1 + 240, 4320 + 1 + 240].select { |i| i < 4800 })
    end

    it 'places half-cycle peaks on their sample with enough lookahead, and late at the next crossing without it' do
      x = sine(100, 0.7, 4800)
      ev = ev_of(x, lookahead: 10.ms)
      out = collect({ peak: ev.peak, trough: ev.trough }, 4800)
      expect(nonzero(out[:peak])).to eq([120, 600, 1080, 1560, 2040, 2520, 3000, 3480, 3960].map { |i| i + 480 }.select { |i| i < 4800 })
      expect(nonzero(out[:trough]).first).to eq(360 + 480)
      expect(ev.late_events).to eq([0])

      late = ev_of(x)
      out = collect({ peak: late.peak, down: late.down }, 4800)
      expect(nonzero(out[:peak])).to eq(nonzero(out[:down]))
      expect(late.late_events[0]).to be > 0
    end

    it 'adds the windowed sinc half width for band-limited impulses and centers them on the fractional time' do
      f = 480.0 * 1.37
      x = sine(f, 0.8, 2000, phase: 0.1)
      ev = ev_of(x, impulse: :bandlimited)
      w = MB::Sound::GraphNode::SignalDetector::BANDLIMIT_HALF_WIDTH
      expect(ev.latency).to eq(w + 1)
      out = collect({ up: ev.up }, 2000)[:up]

      t = (1 - 0.1) * 48000 / f + ev.latency
      win = out[(t.floor - w)..(t.ceil + w)]
      idx = Numo::DFloat.new(win.length).seq + (t.floor - w)
      expect(win.sum).to be_within(1e-5).of(1.0)
      expect((win * idx).sum / win.sum).to be_within(0.01).of(t)
      expect(ev.late_events).to eq([0])
    end

    it 'gives the same events at 1, 128, and 800-sample buffers' do
      x = sine(97.3, 0.8, 6000) + sine(613, 0.2, 6000) + sine(2900, 0.05, 6000)
      make = ->(impulse) {
        ev = ev_of(x, hysteresis: 0.02, lookahead: 3.ms, impulse: impulse)
        {
          up: ev.up, down: ev.down, peak: ev.peak, trough: ev.trough, turns: ev.turns, mid: ev.mid,
          level: ev.level(0.5, :both), above: ev.above(0.5), gate: ev.gate, flip: ev.flip, count: ev.count(3),
          period: ev.period, hz: ev.hz, amplitude: ev.amplitude, phase: ev.phase, sync: ev.sync, delayed: ev.delayed,
        }
      }
      [:sample, :bandlimited].each do |impulse|
        ref = collect(make.(impulse), 6000, [800])
        [[1], [128], [367, 368]].each do |sizes|
          total = sizes == [1] ? 2000 : 6000
          got = collect(make.(impulse), total, sizes)
          got.each do |k, v|
            expect(v.to_a).to eq(ref[k][0...total].to_a), "#{impulse} #{k} at #{sizes}"
          end
        end
      end
    end

    it 'rings out the latency after the input ends, then ends' do
      ev = ev_of(sine(100, 0.5, 1000), lookahead: 100.samples)
      d = ev.delayed
      out = collect({ d: d }, 5000)[:d]
      expect(out.length).to eq(1100)
      expect(d.sample(800)).to be_nil
    end
  end

  describe 'attributes' do
    it 'gives peak heights from a parabola through the neighbors and the half-cycle amplitude' do
      f = 480.0 / 4.37 # 109.8 Hz: peaks between samples
      x = sine(f, 0.63, 4800)
      ev = ev_of(x, lookahead: 10.ms, impulse: :sample)
      out = collect({ peak: ev.peak, amp: ev.amplitude }, 4800)
      heights = nonzero(out[:peak]).map { |i| out[:peak][i] }
      expect(heights.length).to be >= 8
      heights.each { |h| expect(h).to be_within(2e-4).of(0.63) }
      expect(out[:amp][-1]).to be_within(2e-4).of(0.63)
    end

    it 'measures period and frequency between upward crossings' do
      ev = ev_of(sine(437.3, 0.5, 4800))
      out = collect({ hz: ev.hz, period: ev.period }, 4800)
      expect(out[:hz][-1]).to be_within(0.05).of(437.3)
      expect(out[:period][-1]).to be_within(1e-6).of(1 / 437.3)
      expect(out[:hz][0]).to eq(0)
    end

    it 'locks a phase ramp to the crossings' do
      f = 210.7
      ev = ev_of(sine(f, 0.5, 4800))
      ph = collect({ ph: ev.phase }, 4800)[:ph]
      t = Numo::DFloat.new(4800).seq
      expected = (t * f / 48000) % 1.0
      expect((ph[1000..] - expected[1000..]).abs.to_a.map { |d| [d, 1 - d].min }.max).to be < 2e-3
    end

    it 'divides, flips, and counts upward crossings' do
      ev = ev_of(sine(400, 0.5, 4800))
      out = collect({ flip: ev.flip, div3: ev.divide(3), count: ev.count, c4: ev.count(4), gate: ev.gate }, 4800)
      # (the first at the start: a crossing from 0)
      ups = (0..39).map { |k| k * 120 + 1 }
      expect(out[:flip][0...ups[0]].to_a.uniq).to eq([0.0])
      expect(out[:flip][ups[0]]).to eq(1)
      expect(out[:flip][ups[1]]).to eq(-1)
      expect(out[:flip][ups[2]]).to eq(1)
      expect(ups.first(6).map { |u| out[:div3][u] }).to eq([1, 1, -1, 1, 1, -1])
      expect(out[:count][-1]).to eq(40)
      expect(out[:c4][-1]).to eq(40 % 4)
      expect(out[:gate][ups[0]..(ups[0] + 58)].to_a.uniq).to eq([1.0])
      expect(out[:gate][ups[0] + 61]).to eq(0)
    end

    it 'finds turning points and midpoints of travel, with half the travel as height' do
      x = sine(100, 0.8, 4800)
      # (turns are known one sample late, midpoints at the next turn)
      ev = ev_of(x, lookahead: 6.ms)
      out = collect({ turns: ev.turns, mid: ev.mid, lp: ev.local_peak }, 4800)
      expect(nonzero(out[:lp]).first(3)).to eq([120, 600, 1080].map { |i| i + 288 })
      mids = nonzero(out[:mid]).first(4)
      # Fastest at the zero crossings (the slope sample after each crossing;
      # the segment before the first turn has none)
      expect(mids).to eq([240, 480, 720, 960].map { |i| i + 1 + 288 })
      expect(out[:mid][mids[1]]).to be_within(1e-3).of(0.8)
      # Wiggles smaller than the hysteresis are not turns
      wiggly = x + sine(3000, 0.01, 4800)
      many = collect({ t: ev_of(wiggly).turns }, 4800)[:t]
      few = collect({ t: ev_of(wiggly, hysteresis: 0.05).turns }, 4800)[:t]
      expect(nonzero(many).length).to be > 100
      expect(nonzero(few).length).to eq(nonzero(collect({ t: ev_of(x).turns }, 4800)[:t]).length)
    end

    it 'finds level crossings with gates' do
      ev = ev_of(sine(100, 1.0, 4800))
      out = collect({ up: ev.level(0.5), dn: ev.level(0.5, :down), above: ev.above(0.5) }, 4800)
      # sin = 0.5 at 1/12 and 5/12 of a cycle (40 and 200 samples)
      expect(nonzero(out[:up]).first(2)).to eq([41, 521])
      expect(nonzero(out[:dn]).first(2)).to eq([201, 681])
      expect(out[:above][41..200].to_a.uniq).to eq([1.0])
      expect(out[:above][201]).to eq(0)
      expect { ev.level(0.25) }.to raise_error(ArgumentError, /before the graph starts/)
    end

    it 'gives unit heights with heights: :unit' do
      ev = ev_of(sine(100, 0.3, 4800), lookahead: 10.ms, heights: :unit)
      out = collect({ peak: ev.peak }, 4800)[:peak]
      expect(nonzero(out).map { |i| out[i] }.uniq).to eq([1.0])
    end
  end

  describe 'channels and sidechains' do
    it 'detects each channel of a bundle separately' do
      st = MB::Sound.stereo(input(sine(100, 0.5, 4800)), input(sine(200, 0.5, 4800)))
      ev = st.detect(lookahead: 0, hysteresis: 0)
      expect(ev.up).to be_a(MB::Sound::GraphNode::Channels)
      l, r = ev.up.to_a
      d = ev.delayed
      out = collect({ l: l, r: r, dl: d[0], dr: d[1] }, 4800)
      expect(nonzero(out[:l]).length).to eq(10)
      expect(nonzero(out[:r]).length).to eq(20)
    end

    it 'links the channels through a mono detect: signal' do
      st = MB::Sound.stereo(input(sine(100, 0.5, 4800)), input(sine(200, 0.5, 4800)))
      ev = st.detect(detect: input(sine(50, 0.5, 4800)), lookahead: 0, hysteresis: 0)
      expect(ev.up).to be_a(MB::Sound::GraphNode::SignalDetector::Output)
      expect(ev.delayed.channel_count).to eq(2)
      out = collect({ up: ev.up, l: ev.delayed[0], r: ev.delayed[1] }, 4800)
      expect(nonzero(out[:up])).to eq([1, 961, 1921, 2881, 3841])
    end
  end

  describe 'the DSL' do
    it 'returns the same output node for the same name' do
      ev = 100.hz.sine.detect
      expect(ev.up).to equal(ev.up)
      expect(ev.count(3)).to equal(ev.count(3))
      expect(ev.count(3)).not_to equal(ev.count(4))
    end

    it 'has thin methods for single outputs' do
      x = sine(100, 0.5, 4800)
      o = { lookahead: 0, hysteresis: 0 }
      expect(nonzero(input(x).zero_crossings(:both, **o).sample(4800)).length).to eq(20)
      expect(nonzero(input(x).peaks(local: true, **o).sample(4800)).length).to eq(10)
      expect(nonzero(input(x).troughs(local: true, **o).sample(4800)).length).to eq(10)
      expect(nonzero(input(x).midpoints(**o).sample(4800)).length).to eq(19)
      expect(nonzero(input(x).level_crossings(0.25, **o).sample(4800)).length).to eq(10)
      # (the defaults: 50 ms late, so the first 2400 samples have none)
      ups = nonzero(input(x).zero_crossings(:up).sample(4800))
      expect(ups).to eq([1, 481, 961, 1441, 1921].map { |i| i + 2400 })
      expect { input(x).zero_crossings(:sideways) }.to raise_error(ArgumentError, /:up, :down, or :both/)
    end

    it 'prints and loads back as Ruby' do
      ev = 100.hz.sine.detect(hysteresis: -40.db, lookahead: 10.ms)
      g = ev.peak.ping(800, decay: 0.1) + ev.delayed
      code = g.to_ruby
      expect(code).to include('detect(hysteresis: -40.db, lookahead: 10.ms)')
      expect(code).to include('.peak.ping(800, decay: 0.1)')
      expect(code).to include('.delayed')
      g2 = MB::Sound::GraphIO.load(MB::Sound::GraphIO.dump(g, name: 'events'))
      expect(g2.sample(4800).to_a).to eq(g.sample(4800).to_a)
    end

    it 'checks its options' do
      expect { 100.hz.sine.detect(impulse: :sinc) }.to raise_error(ArgumentError, /:sample or :bandlimited/)
      expect { 100.hz.sine.detect(heights: :big) }.to raise_error(ArgumentError, /:values, :unit/)
      expect { 100.hz.sine.detect(hysteresis: -0.1) }.to raise_error(ArgumentError)
      expect { 100.hz.sine.detect.divide(1) }.to raise_error(ArgumentError, /2 or more/)
    end
  end
end
