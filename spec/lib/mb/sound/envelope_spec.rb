RSpec.describe(MB::Sound::Envelope) do
  # A graph node that plays the values of an NArray (then repeats the last
  # value, or ends if +:ends+ is true).  Buffers are frozen, like the shared
  # buffers of a Tee.
  let(:array_node_class) {
    Class.new do
      include MB::Sound::GraphNode
      include MB::Sound::GraphNode::SampleRateHelper

      def initialize(data, ends: false, sample_rate: 48000)
        @data = Numo::SFloat.cast(data)
        @ends = ends
        @pos = 0
        @sample_rate = sample_rate
      end

      def sources
        {}
      end

      def sample(count)
        if @pos >= @data.length
          return nil if @ends
          return Numo::SFloat.new(count).fill(@data[-1]).freeze
        end

        buf = @data[@pos...[@pos + count, @data.length].min]
        if buf.length < count && !@ends
          buf = buf.concatenate(Numo::SFloat.new(count - buf.length).fill(@data[-1]))
        end
        @pos += count
        buf.dup.freeze
      end
    end
  }

  # An array of +length+ values that are 0 except for +ones+ (sample
  # indices or ranges).
  def pulses(length, *ones)
    a = Numo::SFloat.zeros(length)
    ones.each { |i| a[i] = 1 }
    a
  end

  # Samples +count+ values in +buffer+-sized chunks with +kernels+ (:c or
  # :ruby, see MB::Sound::Kernels), stopping at nil.
  def collect(env, count, buffer: 800, kernels: :c)
    out = []
    MB::Sound::Kernels.with(kernels) do
      (count.to_f / buffer).ceil.times do
        buf = env.sample(buffer)
        break if buf.nil?
        out << buf.dup
      end
    end
    out.empty? ? Numo::SFloat[] : Numo::SFloat.zeros(0).concatenate(*out)[0...[count, out.sum(&:length)].min]
  end

  # The curve formula from the class description.
  def curve_p(d, x)
    c = d * MB::Sound::Envelope::CURVE_SCALE
    c == 0 ? x : (1 - Math.exp(c * x)) / (1 - Math.exp(c))
  end

  describe 'kernels' do
    it 'C and Ruby use the same state layout' do
      expect(MB::Sound::FastEnvelope::STATE_SIZE).to eq(MB::Sound::Envelope::STATE_SIZE)
    end

    # Random piecewise-constant signal of +n+ values in +range+ that changes
    # with probability +p+ per sample.
    def piecewise(rng, n, range, p, type: Numo::SFloat)
      v = rng.rand(range)
      type.cast(Array.new(n) { v = rng.rand(range) if rng.rand < p; v })
    end

    # Random 0/1 runs.
    def gates(rng, n, p)
      on = rng.rand < 0.5
      Numo::SFloat.cast(Array.new(n) { on = !on if rng.rand < p; on ? 1 : 0 })
    end

    # Random sparse pulses.
    def sparse(rng, n, p)
      Numo::SFloat.cast(Array.new(n) { rng.rand < p ? 1 : 0 })
    end

    it 'give exactly the same samples and state for random cases' do
      rng = Random.new(12345)

      300.times do |trial|
        nodes = rng.rand < 0.5
        flags = 0
        flags |= MB::Sound::Envelope::FLAG_GATE if rng.rand < 0.6
        flags |= MB::Sound::Envelope::FLAG_TRIGGER if rng.rand < 0.5
        flags |= MB::Sound::Envelope::FLAG_ONE_SHOT if flags & 3 == 0
        flags |= MB::Sound::Envelope::FLAG_LEGATO if rng.rand < 0.3
        flags |= MB::Sound::Envelope::FLAG_OCTAVES if rng.rand < 0.2
        flags |= MB::Sound::Envelope::FLAG_LIFT if rng.rand < 0.4
        flags |= MB::Sound::Envelope::FLAG_ADD if trial.odd? # without drawing from rng, keeping the older cases
        db = rng.rand < 0.4
        config = [
          flags, 2,
          db ? rng.rand(0.05..0.5) : rng.rand(0.0..0.5), rng.rand(0.5..1.5),
          db ? 1 : 0,
          rng.rand(0.0..300.0),
          MB::Sound::Envelope::CURVE_SCALE,
          96.0,
          0.01,
        ]
        # Shapes chosen without drawing from rng (keeping the older cases):
        # exp, S, and mixes.
        shapes = case trial % 3
                 when 0 then [0, 0, 0]
                 when 1 then [1, 1, 1]
                 else [(trial / 3) & 1, (trial / 6) & 1, (trial / 12) & 1]
                 end

        state_c = Numo::DFloat.zeros(MB::Sound::Envelope::STATE_SIZE)
        state_c[MB::Sound::Envelope::STATE_STAGE] = flags & MB::Sound::Envelope::FLAG_ONE_SHOT != 0 ? 5 : 0
        state_c[MB::Sound::Envelope::STATE_PEAK] = 1
        state_r = state_c.dup

        consts = {
          times: Array.new(3) { rng.rand < 0.1 ? 0.0 : rng.rand(0.0..400.0) },
          curves: Array.new(3) { rng.rand(-90.0..90.0) },
          levels: [1.0, rng.rand(0.0..1.2), 0.0],
          hold: rng.rand(0.0..300.0),
        }

        5.times do
          n = rng.rand(1..700)
          type = rng.rand < 0.5 ? Numo::SFloat : Numo::DFloat
          if nodes
            times = consts[:times].map { |t| rng.rand < 0.5 ? piecewise(rng, n, 0.0..400.0, 0.01, type: type) : t }
            curves = consts[:curves].map { |c| rng.rand < 0.5 ? piecewise(rng, n, -90.0..90.0, 0.01, type: type) : c }
            levels = [1.0, rng.rand < 0.5 ? piecewise(rng, n, 0.0..1.2, 0.01, type: type) : consts[:levels][1], 0.0]
            hold = rng.rand < 0.5 ? piecewise(rng, n, 0.0..300.0, 0.01) : consts[:hold]
          else
            times, curves, levels, hold = consts.values_at(:times, :curves, :levels, :hold)
          end

          inputs = [
            flags & 1 != 0 ? gates(rng, n, 0.01) : nil,
            flags & 2 != 0 ? (rng.rand < 0.5 ? sparse(rng, n, 0.005) : gates(rng, n, 0.01) * 2 - 0.5) : nil,
            rng.rand < 0.5 ? piecewise(rng, n, -0.1..1.1, 0.05) : (rng.rand < 0.5 ? rng.rand : nil),
            rng.rand < 0.5 ? sparse(rng, n, 0.002) : nil,
            rng.rand < 0.5 ? piecewise(rng, n, -0.1..1.1, 0.05) : (rng.rand < 0.5 ? rng.rand : nil),
            rng.rand < 0.5 ? piecewise(rng, n, -3.0..3.0, 0.01) : rng.rand(-3.0..3.0),
          ]

          out_c = MB::Sound::FastEnvelope.process(Numo::SFloat.zeros(n), state_c, times, curves, levels, hold, inputs, config, shapes)
          out_r = MB::Sound::Envelope.process_ruby(Numo::SFloat.zeros(n), state_r, times, curves, levels, hold, inputs, config, shapes)

          expect(out_c.to_a).to eq(out_r.to_a), "trial #{trial}: outputs differ"
          expect(state_c.to_a).to eq(state_r.to_a), "trial #{trial}: states differ"
        end
      end
    end

    it 'give the same samples with constant parameters (the run path) as with the same values as signals (the general path)' do
      rng = Random.new(777)
      200.times do |trial|
        flags = 0
        flags |= MB::Sound::Envelope::FLAG_GATE if rng.rand < 0.6
        flags |= MB::Sound::Envelope::FLAG_TRIGGER if rng.rand < 0.5
        flags |= MB::Sound::Envelope::FLAG_ONE_SHOT if flags & 3 == 0
        flags |= MB::Sound::Envelope::FLAG_OCTAVES if rng.rand < 0.2
        flags |= MB::Sound::Envelope::FLAG_ADD if trial.odd?
        config = [flags, 2, 0.1, 1.0, 0, rng.rand(0.0..300.0), MB::Sound::Envelope::CURVE_SCALE, 96.0, 0.01]
        shapes = trial % 4 == 3 ? [1, 0, 0] : [0, 0, 0]
        # (float values, so the signals hold the same numbers)
        f = ->(v) { Numo::SFloat[v][0] }
        times = Array.new(3) { rng.rand < 0.1 ? 0.0 : f.(rng.rand(0.0..400.0)) }
        times[2] = Float::INFINITY if trial % 7 == 0
        curves = Array.new(3) { rng.rand < 0.1 ? 0.0 : f.(rng.rand(-90.0..90.0)) }
        levels = [1.0, f.(rng.rand(0.0..1.2)), 0.0]
        hold = f.(rng.rand(0.0..300.0))

        states = Array.new(2) {
          st = Numo::DFloat.zeros(MB::Sound::Envelope::STATE_SIZE)
          st[MB::Sound::Envelope::STATE_STAGE] = flags & MB::Sound::Envelope::FLAG_ONE_SHOT != 0 ? 5 : 0
          st[MB::Sound::Envelope::STATE_PEAK] = 1
          st
        }
        4.times do
          n = rng.rand(1..900)
          inputs = [
            flags & 1 != 0 ? gates(rng, n, 0.003) : nil,
            flags & 2 != 0 ? sparse(rng, n, 0.002) : nil,
            rng.rand,
            rng.rand < 0.5 ? sparse(rng, n, 0.0005) : nil,
            nil,
            rng.rand(-3.0..3.0),
          ]
          sig = ->(v) { Numo::SFloat.new(n).fill(v) }
          a = MB::Sound::FastEnvelope.process(Numo::SFloat.zeros(n), states[0], times, curves, levels, hold, inputs, config, shapes)
          b = MB::Sound::FastEnvelope.process(Numo::SFloat.zeros(n), states[1], times.map { |t| t.finite? ? sig.(t) : t }, curves.map(&sig), levels.map(&sig), sig.(hold), inputs, config, shapes)
          expect(a.to_binary).to eq(b.to_binary), "trial #{trial}: outputs differ"
          expect(states[0].to_a).to eq(states[1].to_a), "trial #{trial}: states differ"
        end
      end
    end

    it 'give exactly the same samples and state with FLAG_HOLD_LAST (random cases, run and general paths)' do
      rng = Random.new(4242)
      hold_flag = MB::Sound::Envelope::FLAG_HOLD_LAST

      150.times do |trial|
        flags = hold_flag
        flags |= MB::Sound::Envelope::FLAG_GATE if rng.rand < 0.6
        flags |= MB::Sound::Envelope::FLAG_TRIGGER if rng.rand < 0.5
        flags |= MB::Sound::Envelope::FLAG_ONE_SHOT if flags & 3 == 0
        flags |= MB::Sound::Envelope::FLAG_OCTAVES if rng.rand < 0.2
        flags |= MB::Sound::Envelope::FLAG_ADD if trial % 4 == 1
        flags |= MB::Sound::Envelope::FLAG_ZERO if trial % 4 == 2
        config = [flags, 2, 0.2, 1.0, 0, rng.rand(0.0..300.0), MB::Sound::Envelope::CURVE_SCALE, 96.0, 0.01]
        shapes = [trial & 1, (trial >> 1) & 1, (trial >> 2) & 1]
        f = ->(v) { Numo::SFloat[v][0] }
        times = Array.new(3) { rng.rand < 0.1 ? 0.0 : f.(rng.rand(0.0..400.0)) }
        curves = Array.new(3) { rng.rand < 0.1 ? 0.0 : f.(rng.rand(-90.0..90.0)) }
        # The last level (held) anywhere, not just 0
        levels = [1.0, f.(rng.rand(0.0..1.2)), f.(rng.rand(-1.5..1.5))]
        hold = f.(rng.rand(0.0..300.0))

        states = Array.new(3) {
          st = Numo::DFloat.zeros(MB::Sound::Envelope::STATE_SIZE)
          st[MB::Sound::Envelope::STATE_STAGE] = flags & MB::Sound::Envelope::FLAG_ONE_SHOT != 0 ? 5 : 0
          st[MB::Sound::Envelope::STATE_PEAK] = 1
          st
        }
        5.times do
          n = rng.rand(1..900)
          inputs = [
            flags & 1 != 0 ? gates(rng, n, 0.003) : nil,
            flags & 2 != 0 ? sparse(rng, n, 0.002) : nil,
            rng.rand < 0.5 ? piecewise(rng, n, -0.1..1.1, 0.05) : rng.rand,
            rng.rand < 0.5 ? sparse(rng, n, 0.0005) : nil,
            nil,
            rng.rand(-3.0..3.0),
          ]
          sig = ->(v) { Numo::SFloat.new(n).fill(v) }
          # Constants (the C run path), the same values as signals (the
          # general path), and the Ruby mirror
          a = MB::Sound::FastEnvelope.process(Numo::SFloat.zeros(n), states[0], times, curves, levels, hold, inputs, config, shapes)
          b = MB::Sound::FastEnvelope.process(Numo::SFloat.zeros(n), states[1], times.map(&sig), curves.map(&sig), levels.map(&sig), sig.(hold), inputs, config, shapes)
          r = MB::Sound::Envelope.process_ruby(Numo::SFloat.zeros(n), states[2], times, curves, levels, hold, inputs, config, shapes)
          expect(a.to_binary).to eq(b.to_binary), "trial #{trial}: run and general paths differ"
          expect(a.to_a).to eq(r.to_a), "trial #{trial}: C and Ruby differ"
          expect(states[0].to_a).to eq(states[1].to_a), "trial #{trial}: run and general states differ"
          expect(states[0].to_a).to eq(states[2].to_a), "trial #{trial}: C and Ruby states differ"
        end
      end
    end

    it 'agree for whole envelopes with node parameters and inputs' do
      make = ->(m) {
        n = array_node_class
        described_class.new(
          attack: n.new([0.004] * 300 + [0.002] * 10000),
          decay: 1.n32,
          sustain: n.new([0.6] * 2000 + [0.3] * 10000),
          release: 96.samples,
          curve: { attack: n.new([12] * 100 + [-20] * 10000), decay: 60 },
          gate: n.new(pulses(6000, 50..2500, 3000..5000)),
          trigger: n.new(pulses(6000, 1000, 4000)),
          velocity: n.new(Numo::SFloat.linspace(0, 1, 6000)),
          choke: n.new(pulses(6000, 4500)),
          sensitivity: 0.25..1,
        )
      }

      a = collect(make.(nil), 6000, buffer: 333)
      b = collect(make.(nil), 6000, buffer: 333, kernels: :ruby)
      expect(a.to_a).to eq(b.to_a)
      expect(a.max).to be > 0.5
    end

    it 'rejects mismatched buffer lengths and bad configs' do
      state = Numo::DFloat.zeros(MB::Sound::Envelope::STATE_SIZE)
      config = [1, 2, 1.0, 1.0, 0, 144, MB::Sound::Envelope::CURVE_SCALE, 96.0, 0.01]
      out = Numo::SFloat.zeros(10)
      expect {
        MB::Sound::FastEnvelope.process(out, state, [1, 2, 3], [0, 0, 0], [1, 0.5, 0], 0, [Numo::SFloat.zeros(9), nil, nil, nil, nil, nil], config, [0, 0, 0])
      }.to raise_error(ArgumentError, /length/)
      expect {
        MB::Sound::FastEnvelope.process(out, state, [1, 2, 3], [0, 0, 0], [1, 0.5, 0], 0, [nil, nil, nil, nil, nil, nil], config.dup.tap { |c| c[1] = 3 }, [0, 0, 0])
      }.to raise_error(ArgumentError, /Release node/)
      expect {
        MB::Sound::FastEnvelope.process(out, Numo::DFloat.zeros(3), [1, 2, 3], [0, 0, 0], [1, 0.5, 0], 0, [nil, nil, nil, nil, nil, nil], config, [0, 0, 0])
      }.to raise_error(ArgumentError, /State/)
      expect {
        MB::Sound::FastEnvelope.process(out, state, [1, 2, 3], [0, 0, 0], [1, 0.5, 0], 0, [nil, nil, nil, nil], config, [0, 0, 0])
      }.to raise_error(ArgumentError, /lift/)
    end
  end

  describe 'velocity sensitivity helpers' do
    it 'reads, sets, and clears the range in a chain (#sensitivity, #no_velocity)' do
      env = described_class.new(attack: 0, decay: 0, sustain: 1, release: 0, trigger: 1, velocity: 0.5, sensitivity: 0.5..1)
      expect(env.sensitivity).to eq(0.5..1.0)
      expect(env.sensitivity(0.8..1)).to equal(env)
      expect(env.sensitivity).to eq(0.8..1.0)
      expect(env.sample(4)[2]).to be_within(1e-6).of(0.9)

      env = described_class.new(attack: 0, decay: 0, sustain: 1, release: 0, trigger: 1, velocity: 0.5, sensitivity: 0.5..1)
      expect(env.no_velocity).to equal(env)
      expect(env.sensitivity).to eq(nil)
      expect(env.sample(4)[2]).to eq(1)

      [nil, false, 0].each do |off|
        expect(described_class.new.sensitivity(off).sensitivity).to eq(nil), off.inspect
      end

      env = described_class.new.sensitivity(-12.db..0.db, scale: :db)
      expect(env.velocity_scale).to eq(:db)
      expect(env.velocity_range(0..1, scale: :linear).velocity_scale).to eq(:linear)
      expect { described_class.new.sensitivity(scale: :db) }.to raise_error(ArgumentError, /range/)
      expect { described_class.new.sensitivity(0..1, 0..1) }.to raise_error(ArgumentError, /one/)
    end

    it 'works on Notes envelopes before they play' do
      make = -> { MB::Sound.seq(MB::Sound::A2.n8, MB::Sound::R.n2).notes.env([[0, 0], [0, 0.01], [-1, 0.25]], release_at: 2, hold_last: true) }
      run = ->(e) { Numo::SFloat.zeros(0).concatenate(*Array.new(100) { e.sample(480).dup }) }
      expect(run.(make.()).min).to be > -0.99 # scaled by the note's velocity
      expect(run.(make.().no_velocity).min).to eq(-1)
    end
  end

  describe 'hold_last' do
    # A pitch dive: down to -1 over 100 samples after the gate falls.
    def dive(gate, **opts)
      described_class.new(
        segments: [[0, 0], [0, 10.samples], [-1, 100.samples]], release_at: 2, curve: 0,
        gate: array_node_class.new(gate), **opts
      )
    end

    it 'is off by default: the envelope returns to 0 once the release lands' do
      env = dive(pulses(1000, 0...200))
      out = collect(env, 1000)
      expect(env.hold_last?).to eq(false)
      expect(out[299]).to be_within(1e-6).of(-0.99)
      expect(out[300..].to_a.uniq).to eq([0])
    end

    it 'holds the level where the last segment landed, from the landing sample on, in C and Ruby' do
      [:c, :ruby].each do |kernels|
        [1, 7, 128, 800].each do |buffer|
          env = dive(pulses(1000, 0...200), hold_last: true)
          out = collect(env, 1000, buffer: buffer, kernels: kernels)
          expect(out[0...200].to_a.uniq).to eq([0])
          expect(out[250]).to be_within(1e-6).of(-0.5)
          expect(out[300..].to_a.uniq).to eq([-1]), "#{kernels} at #{buffer}"
          expect(env.stage).to eq(:idle)
          expect(env.idle?).to eq(true)
          expect(env.level).to eq(-1)
        end
      end
    end

    it 'starts the next note from the held level' do
      # A zero-length first segment jumps back to 0 on the note start
      env = dive(pulses(1000, 0...200, 500...600), hold_last: true)
      out = collect(env, 1000)
      expect(out[499]).to eq(-1)
      expect(out[500...600].to_a.uniq).to eq([0])
      expect(out[700..].to_a.uniq).to eq([-1])

      # A 10-sample attack to 0 starts at -1
      env = described_class.new(
        segments: [[0, 10.samples], [0, 10.samples], [-1, 100.samples]], release_at: 2, curve: 0,
        gate: array_node_class.new(pulses(1000, 0...200, 500...600)), hold_last: true
      )
      out = collect(env, 1000)
      expect(out[499]).to eq(-1)
      expect(out[500]).to eq(-1)
      expect(out[505]).to be_within(1e-6).of(-0.5)
      expect(out[510...600].to_a.uniq).to eq([0])
      expect(out[700..].to_a.uniq).to eq([-1])
    end

    it 'holds 0 after a choke' do
      env = described_class.new(
        attack: 0, decay: 0, sustain: 1, release: 1, gate: 1, hold_last: true,
        choke: array_node_class.new(pulses(1000, 200))
      )
      out = collect(env, 1000)
      expect(out[199]).to eq(1)
      expect(out[400..].to_a.uniq).to eq([0])
    end

    it 'holds the release level of a moving level node frozen where it landed' do
      level = array_node_class.new(Numo::SFloat.linspace(-1, -2, 1000))
      env = described_class.new(segments: [[0, 0], [0, 10.samples], [level, 100.samples]], release_at: 2, curve: 0,
        gate: array_node_class.new(pulses(1000, 0...200)), hold_last: true)
      out = collect(env, 1000, buffer: 128)
      expect(out[300..].to_a.uniq.length).to eq(1)
      expect(out[300]).to eq(Numo::SFloat.linspace(-1, -2, 1000)[300])
    end

    it 'keeps a one-shot playing at its last level (ended, but #sample never returns nil)' do
      env = described_class.new(segments: [[1, 10.samples], [0.25, 10.samples]], hold: 20.samples, curve: 0, hold_last: true)
      out = collect(env, 1000, buffer: 100)
      expect(out.length).to eq(1000)
      expect(out[30..].to_a.uniq).to eq([0.25])
      expect(env.ended?).to eq(true)
      expect(env.sample(100).to_a.uniq).to eq([0.25])

      plain = described_class.new(segments: [[1, 10.samples], [0.25, 10.samples]], hold: 20.samples, curve: 0)
      expect(collect(plain, 1000, buffer: 100).length).to eq(100)
    end

    it 'skips the kernel when idle at 0 only (the held level is written while idle)' do
      env = dive(pulses(3000, 0...200), hold_last: true)
      bufs = Array.new(10) { env.sample(300).dup }
      expect(bufs[9].to_a.uniq).to eq([-1])
      env.reset
      expect(env.sample(300).to_a.uniq).to eq([0])
    end

    it 'can be set with #hold_last, and goes into the kernel flags' do
      env = described_class.new
      expect(env.kernel_config[0] & described_class::FLAG_HOLD_LAST).to eq(0)
      expect(env.hold_last).to equal(env)
      expect(env.hold_last?).to eq(true)
      expect(env.kernel_config[0] & described_class::FLAG_HOLD_LAST).not_to eq(0)
      expect(env.to_s).to include('hold_last')
      env.hold_last(false)
      expect(env.hold_last?).to eq(false)
    end

    it 'is accepted by every constructor and the Notes versions' do
      [:adsr, :env, :amp_env, :fm_env, :filter_env].each do |name|
        expect(MB::Sound.public_send(name, 0.01, 0.1, 0.5, 0.1, hold_last: true).hold_last?).to eq(true), name.to_s
        expect(MB::Sound.public_send(name, [[1, 0.01], [-0.5, 0.1]], hold_last: true).hold_last?).to eq(true), name.to_s
      end
      v = MB::Sound::Notes.new('spec/test_data/dense_modulated.mid')
      [:env, :amp_env, :fm_env, :filter_env].each do |name|
        expect(v.public_send(name, 0.01, 0.1, 0.5, 0.1, hold_last: true).hold_last?).to eq(true), name.to_s
      end
      expect(MB::Sound.sq80_env(hold_last: true).hold_last?).to eq(true)
    end
  end

  describe 'one-shot' do
    it 'lands exactly on each target at its time, then ends' do
      env = described_class.new(attack: 0.01, decay: 0.02, sustain: 0.5, release: 0.005, hold: 0.1)
      expect(env.one_shot?).to eq(true)

      data = collect(env, 20000, buffer: 512)
      # attack 480, decay 960, release 4800 samples after the start, taking 240
      expect(data[0]).to eq(0)
      expect(data[479]).to be < 1
      expect(data[480]).to eq(1)
      expect(data[481]).to be < 1
      expect(data[1439]).to be > 0.5
      expect(data[1440..4800].to_a.uniq).to eq([0.5])
      expect(data[4801]).to be < 0.5
      expect(data[5039]).to be > 0
      expect(data[5040..].to_a.uniq).to eq([0])
      expect(data.length).to eq(5120) # 10 buffers, ending in the 10th
      expect(env.ended?).to eq(true)
      expect(env.stage).to eq(:ended)
      expect(env.sample(512)).to eq(nil)
    end

    it 'releases after twice the attack plus decay time by default, at least MIN_HOLD' do
      expect(described_class.new(attack: 0.1, decay: 0.2).hold).to eq(0.6000000000000001)
      expect(described_class.new(attack: 0.01, decay: 0.02).hold).to eq(0.1)
    end

    it 'releases from the current level when the hold ends during the attack or decay' do
      env = described_class.new(attack: 100.samples, decay: 100.samples, sustain: 0.5, release: 100.samples, hold: 50.samples, curve: 0)
      data = env.sample(300)
      expect(data[49]).to be_within(1e-6).of(0.49)
      expect(data[50]).to be_within(1e-6).of(0.49)
      expect(data[100]).to be_within(1e-6).of(0.245)
      expect(data[150]).to eq(0)
      expect(env.ended?).to eq(true)

      env = described_class.new(attack: 100.samples, decay: 100.samples, sustain: 0.5, release: 100.samples, hold: 150.samples, curve: 0)
      data = env.sample(300)
      expect(data[150]).to be_within(1e-6).of(0.755) # repeats sample 149
      expect(data[151]).to be < 0.755
      expect(data[250]).to eq(0)
    end

    it 'never ends with hold: false' do
      env = described_class.new(attack: 0.001, decay: 0.001, sustain: 0.25, release: 0.001, hold: false)
      100.times { expect(env.sample(4800)).not_to eq(nil) }
      expect(env.stage).to eq(:sustain)
      expect(env.level).to eq(0.25)
    end

    it 'returns nil for later calls after ending mid-buffer' do
      env = described_class.new(attack: 0, decay: 0, sustain: 1, release: 0, hold: 10.samples)
      buf = env.sample(100)
      expect(buf[0...10].to_a.uniq).to eq([1])
      expect(buf[10..].to_a.uniq).to eq([0])
      expect(env.sample(100)).to eq(nil)
    end

    it 'can be reset' do
      env = described_class.new(attack: 0, decay: 0, sustain: 1, release: 0, hold: 5.samples)
      expect(env.sample(10)[0]).to eq(1)
      expect(env.sample(10)).to eq(nil)
      env.reset
      expect(env.stage).to eq(:pending)
      expect(env.sample(10)[0]).to eq(1)
    end
  end

  describe 'curves' do
    [:linear, :analog, :snappy, :gentle, :swell, :dx].each do |preset|
      it "#{preset} matches the curve formula at half of each segment" do
        a, d, r = MB::Sound::Envelope::Curves.values(preset)
        env = described_class.new(attack: 1000.samples, decay: 2000.samples, sustain: 0.25, release: 500.samples, hold: 4000.samples, curve: preset)
        data = collect(env, 5000)

        expect(data[500]).to be_within(1e-6).of(curve_p(a, 0.5))
        expect(data[1000]).to eq(1)
        expect(data[2000]).to be_within(1e-6).of(1 - 0.75 * curve_p(d, 0.5))
        expect(data[3000]).to eq(0.25)
        expect(data[4250]).to be_within(1e-6).of(0.25 - 0.25 * curve_p(r, 0.5))
        expect(data[4500]).to eq(0)
      end
    end

    it 'follows the formula on every sample' do
      env = described_class.new(attack: 100.samples, decay: 0, sustain: 1, release: 0, curve: 60)
      data = env.sample(101)
      expected = Numo::DFloat.linspace(0, 1, 101).map { |x| curve_p(60, x) }
      expect((data - expected).abs.max).to be < 1e-6
    end

    it 'moves fast first for positive curves and slowly first for negative ones' do
      fast = described_class.new(attack: 1000.samples, curve: 30).sample(1000)
      slow = described_class.new(attack: 1000.samples, curve: -30).sample(1000)
      expect(fast[250]).to be > 0.5
      expect(slow[750]).to be < 0.5
    end

    it 'accepts a number, Hash, Array, preset, or chained #curve' do
      env = described_class.new(curve: 30)
      expect(env.curve).to eq({ attack: 30, decay: 30, release: 30 })
      env = described_class.new(curve: { attack: 1, release: 2 })
      expect(env.curve).to eq({ attack: 1, decay: 60, release: 2 })
      env = described_class.new(curve: [1, 2, 3])
      expect(env.curve).to eq({ attack: 1, decay: 2, release: 3 })
      env = described_class.new(curve: :dx)
      expect(env.curve).to eq({ attack: -30, decay: 30, release: 30 })
      expect(env.curve(:gentle)).to equal(env)
      expect(env.curve).to eq({ attack: 6, decay: 21, release: 21 })
      expect(env.curve(release: 5).curve).to eq({ attack: 6, decay: 21, release: 5 })
      expect(env.curve(7, 8, 9).curve).to eq({ attack: 7, decay: 8, release: 9 })
      expect { env.curve(:bogus) }.to raise_error(ArgumentError, /bogus/)
      expect { env.curve(sustain: 3) }.to raise_error(ArgumentError, /sustain/)
      expect { env.curve([1, 2]) }.to raise_error(ArgumentError, /3 values/)
    end
  end

  describe 're-planning' do
    it 'keeps the level continuous when an attack time node jumps, then lands at the new time' do
      env = described_class.new(attack: array_node_class.new([0.01] * 200 + [0.02] * 5000), decay: 0, sustain: 1, release: 0, curve: 0)
      data = collect(env, 2000)
      diffs = data.diff
      expect(diffs.abs.max).to be < 1.0 / 400
      expect(data[200]).to be_within(1e-6).of(data[199] + (1 - data[199]) / 761)
      expect(data[959]).to be < 1
      expect(data[960]).to eq(1)
    end

    it 'keeps the level continuous when a curve node jumps' do
      env = described_class.new(attack: 1000.samples, decay: 0, sustain: 1, release: 0, curve: array_node_class.new([60] * 300 + [-60] * 2000))
      data = collect(env, 1500)
      expect(data.diff.abs.max).to be < 0.01
      expect(data[1000]).to eq(1)
      # The rest of the segment follows a slow-first curve from sample 299
      expect(data[650]).to be < (data[299] + 1) / 2
    end

    it 'lands on a new sustain level when the sustain node changes during the decay' do
      env = described_class.new(attack: 0, decay: 1000.samples, sustain: array_node_class.new([0.5] * 500 + [0.2] * 5000), release: 0, curve: 60)
      data = collect(env, 1500)
      expect(data.diff.abs.max).to be < 0.05
      expect(data[1000]).to eq(Numo::SFloat[0.2][0])
      expect(data[1200]).to eq(Numo::SFloat[0.2][0])
    end

    it 'jumps to the target when a time shrinks below the elapsed time' do
      env = described_class.new(attack: array_node_class.new([0.01] * 300 + [0.001] * 5000), decay: 0, sustain: 1, release: 0)
      data = env.sample(400)
      expect(data[299]).to be < 1
      expect(data[300]).to eq(1)
    end
  end

  describe 'inputs' do
    it 'skips the kernel while idle with quiet frozen inputs, with the same samples and state as the Ruby kernel' do
      quiet = Numo::SFloat.zeros(100).freeze
      on = Numo::SFloat.zeros(100).tap { |b| b[30..] = 1 }.freeze
      off = Numo::SFloat.ones(100).tap { |b| b[50..] = 0 }.freeze
      trig = Numo::SFloat.zeros(100).tap { |b| b[10] = 0.7 }.freeze
      gates = [quiet, quiet, on, off, quiet, quiet, quiet, quiet, quiet, quiet]
      trigs = [quiet, quiet, quiet, quiet, quiet, trig, quiet, quiet, quiet, quiet]

      envs = [:c, :ruby].map { |kernels|
        g = gates.dup
        tr = trigs.dup
        env = described_class.new(
          attack: 0.0005, decay: 0.0005, sustain: 0.5, release: 0.0005, hold: 0.001,
          gate: MB::Sound::GraphNode::ProcNode.new(0.constant) { g.shift },
          trigger: MB::Sound::GraphNode::ProcNode.new(0.constant) { tr.shift }
        )
        data = MB::Sound::Kernels.with(kernels) { SpecBuffers.join(gates.length.times.map { env.sample(100).dup }) }
        [data, env.instance_variable_get(:@state).to_a]
      }

      expect(envs[0][0].to_a).to eq(envs[1][0].to_a)
      expect(envs[0][1]).to eq(envs[1][1])
      expect(envs[0][0].max).to be > 0.5
    end

    it 'gives the same samples for frozen input buffers seen again as for fresh copies' do
      on = Numo::SFloat.ones(100).freeze
      off = Numo::SFloat.zeros(100).freeze
      vel = Numo::SFloat.new(100).fill(0.6).freeze
      gates = [off, on, on, on, off, off, on, off, off]
      outputs = [true, false].map { |reuse|
        g = gates.dup
        v = [vel] * gates.length + [nil] * 3
        gate = MB::Sound::GraphNode::ProcNode.new(0.constant) { b = g.shift || off; reuse ? b : b.dup }
        velocity = MB::Sound::GraphNode::ProcNode.new(0.constant) { b = v.shift; reuse || b.nil? ? b : b.dup }
        env = described_class.new(attack: 0.002, decay: 0.002, sustain: 0.5, release: 0.002, gate: gate, velocity: velocity, sensitivity: 0..1)
        SpecBuffers.join(12.times.map { env.sample(100).dup })
      }
      expect(outputs[0].to_a).to eq(outputs[1].to_a)
      expect(outputs[0].max).to be > 0.5
    end

    it 'starts the attack on a rising gate mid-buffer and releases on a falling gate' do
      gate = array_node_class.new(pulses(2000, 123..999))
      env = described_class.new(attack: 100.samples, decay: 100.samples, sustain: 0.5, release: 200.samples, gate: gate)
      expect(env.idle?).to eq(true)
      data = env.sample(2000)
      expect(data[0..123].to_a.uniq).to eq([0])
      expect(data[124]).to be > 0
      expect(data[223]).to eq(1)
      expect(data[323..999].to_a.uniq).to eq([0.5])
      expect(data[1000]).to eq(0.5)
      expect(data[1001]).to be < 0.5
      expect(data[1199]).to be > 0
      expect(data[1200..].to_a.uniq).to eq([0])
      expect(env.idle?).to eq(true)
      expect(env.sample(100)).not_to eq(nil)
    end

    it 'releases from the current level when the gate falls during the attack' do
      env = described_class.new(attack: 100.samples, decay: 100.samples, sustain: 0.5, release: 100.samples, gate: array_node_class.new(pulses(400, 0...50)), curve: 0)
      data = env.sample(400)
      expect(data[49]).to be_within(1e-6).of(0.49)
      expect(data[50]).to be_within(1e-6).of(0.49)
      expect(data[100]).to be_within(1e-6).of(0.245)
      expect(data[150]).to eq(0)
    end

    it 'restarts the attack from the current level on each trigger' do
      env = described_class.new(attack: 100.samples, decay: 100.samples, sustain: 0.5, release: 100.samples, hold: 300.samples, trigger: array_node_class.new(pulses(1000, 10, 150)), curve: 0)
      data = env.sample(1000)
      expect(data[0..10].to_a.uniq).to eq([0])
      expect(data[110]).to eq(1)
      expect(data[150]).to eq(data[149])
      expect(data[151]).to be > data[150]
      expect(data[250]).to eq(1)
      expect(data[350..450].to_a.uniq).to eq([0.5])
      expect(data[550..].to_a.uniq).to eq([0])
      expect(env.idle?).to eq(true)
    end

    it 'triggers only on rising edges, across buffers, ignoring negative values' do
      trigger = Numo::SFloat.zeros(3000)
      trigger[10...700] = 1     # held: one note
      trigger[700...800] = -1   # negative: ignored
      trigger[799] = 0
      trigger[800...1000] = 0.5 # rising from -1/0 to 0.5: one note at 800
      trigger[1200] = -1
      trigger[1500...2500] = 1  # one note, crossing a buffer boundary
      env = described_class.new(attack: 0, decay: 50.samples, sustain: 0, release: 0, hold: false, trigger: array_node_class.new(trigger), curve: 0)
      data = collect(env, 3000, buffer: 1600)
      expect(data[10]).to eq(1)
      expect(data[60..799].to_a.uniq).to eq([0])
      expect(data[800]).to eq(1)
      expect(data[850..1499].to_a.uniq).to eq([0])
      expect(data[1500]).to eq(1)
      expect(data[1550..].to_a.uniq).to eq([0])
    end

    it 'scales the release time by lift read on the release sample' do
      gate = pulses(3000, 0...100, 1000...1100, 2000...2100)
      lift = Numo::SFloat.zeros(3000).fill(0.5)
      lift[1100] = 0
      lift[2100] = 1
      lift[2101..] = 0
      env = described_class.new(attack: 0, decay: 0, sustain: 1, release: 100.samples, gate: array_node_class.new(gate), lift: array_node_class.new(lift), curve: 0)
      data = env.sample(3000)
      expect(data[199]).to be > 0
      expect(data[200]).to eq(0)
      expect(data[1299]).to be > 0
      expect(data[1300]).to eq(0)
      expect(data[2149]).to be > 0
      expect(data[2150]).to eq(0)

      plain = described_class.new(attack: 0, decay: 0, sustain: 1, release: 100.samples, gate: array_node_class.new(gate), curve: 0)
      plain_data = plain.sample(3000)
      expect(plain_data[1199]).to be > 0
      expect(plain_data[1200]).to eq(0)
      expect(described_class.lift_scale(0.5)).to eq(1)
      expect(described_class.lift_scale(0)).to eq(2)
      expect(described_class.lift_scale(1)).to eq(0.5)
    end

    it 'scales the peak by velocity read on the note start sample' do
      vel = Numo::SFloat.zeros(1000)
      vel[0...100] = 0.9
      vel[100] = 0.5
      vel[101..] = 0.1
      env = described_class.new(attack: 50.samples, decay: 50.samples, sustain: 0.5, release: 0, sensitivity: 0.5..1,
                                gate: array_node_class.new(pulses(1000, 100..900)), velocity: array_node_class.new(vel))
      data = env.sample(1000)
      expect(data[150]).to eq(0.75)
      expect(data[300]).to eq(0.375)
    end

    it 'scales velocity in dB' do
      env = described_class.new(attack: 0, decay: 0, sustain: 1, release: 0, sensitivity: -20.db..0.db, velocity_scale: :db,
                                trigger: array_node_class.new(pulses(10, 0)), velocity: 0.5, hold: false)
      expect(env.sample(10)[5]).to be_within(1e-6).of(-10.db)
    end

    it 'ignores velocity with sensitivity 0 or nil' do
      [0, nil].each do |s|
        env = described_class.new(attack: 0, decay: 0, sustain: 1, release: 0, sensitivity: s, trigger: 1, velocity: 0.1)
        expect(env.sample(10)[5]).to eq(1)
        expect(env.sensitivity).to eq(nil)
      end
    end

    it 'chokes to zero in CHOKE_TIME' do
      env = described_class.new(attack: 0, decay: 0, sustain: 1, release: 1, gate: 1, choke: array_node_class.new(pulses(1000, 200)))
      data = env.sample(1000)
      expect(data[0..200].to_a.uniq).to eq([1])
      expect(data[201]).to be < 1
      expect(data[343]).to be > 0
      expect(data[344..].to_a.uniq).to eq([0])
      expect(env.stage).to eq(:idle)
    end

    it 'ends a choked one-shot' do
      env = described_class.new(attack: 0, decay: 0, sustain: 1, release: 1, choke: array_node_class.new(pulses(1000, 10)))
      expect(env.sample(1000)[154..].to_a.uniq).to eq([0])
      expect(env.sample(1000)).to eq(nil)
    end

    it 'restarts on triggers while the gate is held unless legato' do
      gate = pulses(1000, 10..900)
      trigger = pulses(1000, 500)
      normal = described_class.new(attack: 100.samples, decay: 100.samples, sustain: 0.5, release: 100.samples, gate: array_node_class.new(gate), trigger: array_node_class.new(trigger))
      legato = described_class.new(attack: 100.samples, decay: 100.samples, sustain: 0.5, release: 100.samples, gate: array_node_class.new(gate), trigger: array_node_class.new(trigger)).legato
      expect(legato.legato?).to eq(true)

      a = normal.sample(1000)
      b = legato.sample(1000)
      expect(a[600]).to eq(1)
      expect(b[400..900].to_a.uniq).to eq([0.5])
      expect(a[0...500].to_a).to eq(b[0...500].to_a)
    end

    it 'releases a triggered note that reaches sustain while the gate is low' do
      env = described_class.new(attack: 10.samples, decay: 10.samples, sustain: 0.5, release: 10.samples, gate: 0, trigger: array_node_class.new(pulses(100, 5)), curve: 0)
      data = env.sample(100)
      expect(data[15]).to eq(1)
      expect(data[25]).to eq(0.5)
      expect(data[35]).to eq(0)
    end

    it 'treats ended input nodes as low gates' do
      env = described_class.new(attack: 0, decay: 0, sustain: 1, release: 10.samples, gate: array_node_class.new([1] * 100, ends: true))
      expect(env.sample(80).to_a.uniq).to eq([1])
      data = env.sample(80)
      expect(data[19]).to eq(1)
      expect(data[30..].to_a.uniq).to eq([0])
    end

    it 'never modifies frozen input buffers', :check_shared do
      tee_source = array_node_class.new(pulses(2000, 100..1500))
      gate = tee_source.tee(2)
      env = described_class.new(gate: gate[0], velocity: 0.5)
      other = gate[1]
      2.times do
        expect { env.sample(1000) }.not_to raise_error
        expect(other.sample(1000)).to be_frozen
      end
    end

    it 'rejects a Range given as velocity' do
      expect { described_class.new(velocity: 0.5..1) }.to raise_error(ArgumentError, /sensitivity/)
    end
  end

  describe 'retrigger modes' do
    # A ringing envelope (attack 0, decay 1000 samples to 0, linear) struck
    # at sample 0 with velocity 1 and at sample 500 with +second+.
    def strikes(second, mode, kernels: :c)
      vel = Numo::SFloat.zeros(1000)
      vel[0...500] = 1
      vel[500..] = second
      env = described_class.new(
        attack: 0, decay: 1000.samples, sustain: 0, release: 0, curve: 0, hold: false,
        trigger: array_node_class.new(pulses(1000, 0, 500)), velocity: array_node_class.new(vel),
        retrigger: mode
      )
      MB::Sound::Kernels.with(kernels) { env.sample(1000) }
    end

    it 'defaults to where it is, attacking to the new peak even when lower' do
      expect(described_class.new.retrigger_mode).to eq(nil)
      data = strikes(0.2, nil)
      expect(data[499]).to be_within(1e-6).of(0.501)
      expect(data[500]).to be_within(1e-6).of(0.2)
    end

    it 'with :add, attacks to the energy sum of the current level and the new peak' do
      data = strikes(0.8, :add)
      level = data[499]
      expect(data[500]).to be_within(1e-6).of(Math.sqrt(level ** 2 + 0.8 ** 2))
      expect(data[501]).to be < data[500] # the decay continues from the new peak
    end

    it 'with :add, rises at most sqrt(2) times the new peak, and never drops' do
      data = strikes(0.4, :add) # sum 0.64 > 0.4 * sqrt(2)
      expect(data[500]).to be_within(1e-6).of(0.4 * Math.sqrt(2))

      data = strikes(0.2, :add) # 0.2 * sqrt(2) is below the current level
      expect(data[500]).to be_within(1e-6).of(data[499])
    end

    it 'with :add, stays bounded through a roll of 200 strikes 10 ms apart, then decays normally' do
      decay = 4800 # samples
      [1.0, 0.5].each do |vel|
        n = 200 * 480 + 2 * decay
        trigger = Numo::SFloat.zeros(n)
        200.times do |i| trigger[i * 480] = 1 end
        env = described_class.new(
          attack: 0, decay: decay.samples, sustain: 0, release: 0, curve: 30, hold: false,
          trigger: array_node_class.new(trigger), velocity: vel, retrigger: :add
        )
        data = collect(env, n, buffer: 480)
        bound = [vel * Math.sqrt(2), 1.0].min
        expect(data.max).to be <= bound + 1e-6
        expect(data[480...200 * 480].min).to be > 0.5 * vel # the roll keeps it up

        # After the last strike, the usual decay from the bounded peak
        last = 199 * 480
        top = data[last]
        expect(top).to be_between(vel, bound + 1e-6)
        expect(data[last + decay]).to eq(0)
        single = described_class.new(attack: 0, decay: decay.samples, sustain: 0, release: 0, curve: 30, hold: false,
                                     trigger: array_node_class.new(pulses(decay + 10, 0)), velocity: 1)
        ref = single.sample(decay + 10)
        expect((data[last...(last + decay)] - ref[0...decay] * top).abs.max).to be < 1e-5
      end
    end

    it 'with :add, never goes past the loudest velocity peak' do
      data = strikes(1, :add)
      expect(data[500]).to eq(1)
      expect(data.max).to eq(1)
    end

    it 'with :add, starts from silence like the default' do
      env = ->(mode) {
        described_class.new(attack: 10.samples, decay: 10.samples, sustain: 0.5, release: 10.samples,
                            gate: array_node_class.new(pulses(200, 5..50, 100..150)), velocity: 0.4, retrigger: mode)
      }
      expect(env.(:add).sample(200).to_a).to eq(env.(nil).sample(200).to_a)
    end

    it 'gives the same samples in C and Ruby' do
      [0.1, 0.5, 1].each do |v|
        expect(strikes(v, :add).to_a).to eq(strikes(v, :add, kernels: :ruby).to_a)
      end
    end

    it 'can be changed with #retrigger and #retrigger=' do
      env = described_class.new
      expect(env.retrigger(:add)).to equal(env)
      expect(env.retrigger_mode).to eq(:add)
      expect(env.kernel_config[0] & described_class::FLAG_ADD).not_to eq(0)
      expect(env.to_s).to include('retrigger add')
      env.retrigger = 0
      expect(env.kernel_config[0] & described_class::FLAG_ADD).to eq(0)
      expect { env.retrigger = :louder }.to raise_error(ArgumentError, /from zero.*:louder/)
      expect { env.retrigger = :zero }.to raise_error(ArgumentError, /that is 1 now/)
      expect(env.retrigger.retrigger_mode).to eq(1)
      expect { described_class.new(retrigger: :bogus) }.to raise_error(ArgumentError, /retrigger/)
    end

    it 'predicts the peak of a note with #velocity_peak and #retrigger_peak' do
      env = described_class.new(sensitivity: -18.db..0.db, velocity_scale: :db, retrigger: :add)
      expect(env.velocity_peak(1)).to be_within(1e-12).of(1)
      expect(env.velocity_peak(0)).to be_within(1e-12).of(-18.db)
      expect(env.retrigger_peak(0.5)).to eq(env.velocity_peak(0.5)) # level 0 before any note
    end
  end

  describe 'lengths' do
    it 'accepts seconds, milliseconds, samples, and Durations' do
      env = described_class.new(attack: 10.ms, decay: 96.samples, sustain: 0.5, release: 1.n16, hold: 577.samples)
      expect(env.attack_time).to be_within(1e-12).of(0.01)
      expect(env.decay_time).to be_within(1e-12).of(0.002)
      expect(env.release_time).to be_within(1e-12).of(MB::Sound::Sequence.transport.seconds(1/16r))
      data = collect(env, 48000)
      release = (MB::Sound::Sequence.transport.seconds(1/16r) * 48000).round
      expect(data[480]).to eq(1)
      expect(data[576]).to eq(0.5)
      expect(data[577]).to eq(0.5)
      expect(data[577 + release - 1]).to be > 0
      expect(data[577 + release]).to eq(0)
    end

    it 'follows tempo changes with Durations' do
      transport = MB::Sound::Sequence.transport
      old_bpm = transport.bpm
      begin
        env = described_class.new(attack: 1.n16, decay: 0, sustain: 1, release: 0, gate: array_node_class.new(pulses(100000, 0...10000, 20000...35000)))
        transport.bpm = 120
        data = env.sample(20000)
        expect(data[6000]).to eq(1) # 1/16 at 120 BPM = 0.125 s
        expect(data[5999]).to be < 1
        transport.bpm = 60
        data = env.sample(20000)
        expect(data[11999]).to be < 1
        expect(data[12000]).to eq(1)
      ensure
        transport.bpm = old_bpm
      end
    end
  end

  describe '#sample_rate=' do
    it 'keeps times in seconds' do
      env = described_class.new(attack: 0.01, decay: 0, sustain: 1, release: 0).at_rate(96000)
      expect(env.sample_rate).to eq(96000)
      data = env.sample(1000)
      expect(data[959]).to be < 1
      expect(data[960]).to eq(1)
    end

    it 'rescales a running segment' do
      env = described_class.new(attack: 0.01, decay: 0, sustain: 1, release: 0, curve: 0)
      a = env.sample(240)
      env.sample_rate = 96000
      b = env.sample(1000)
      expect(b[0]).to be_within(0.01).of(a[-1])
      expect(b[479]).to be < 1
      expect(b[480]).to eq(1)
    end

    it 'keeps Samples lengths in samples' do
      env = described_class.new(attack: 100.samples, decay: 0, sustain: 1, release: 0).at_rate(96000)
      expect(env.sample(200)[100]).to eq(1)
    end
  end

  describe 'octaves' do
    it 'outputs 2 ** (level * octaves)' do
      env = described_class.new(attack: 100.samples, decay: 100.samples, sustain: 0.5, release: 0, octaves: 3, hold: false)
      data = env.sample(300)
      expect(data[0]).to eq(1)
      expect(data[100]).to eq(8)
      expect(data[250]).to be_within(1e-5).of(2 ** 1.5)
    end

    it 'reads a graph node every sample' do
      depth = Numo::SFloat.zeros(300).fill(1)
      depth[150..] = 3
      env = described_class.new(attack: 0, decay: 0, sustain: 1, release: 0, hold: false, octaves: array_node_class.new(depth))
      data = env.sample(300)
      expect(data[149]).to eq(2)
      expect(data[150]).to eq(8)
      expect(env.sources).to include(:octaves)
    end

    it 'accepts anything with #to_octaves' do
      interval = Struct.new(:o) { def to_octaves = o }.new(1.5)
      expect(described_class.new(octaves: interval).octaves).to eq(1.5)
    end
  end

  describe '#sources' do
    it 'lists node parameters and inputs' do
      g = 1.constant
      env = described_class.new(attack: 2.constant, release: 1.n8, sustain: 0.5.constant, curve: { decay: 3.constant }, gate: g)
      expect(env.sources.keys).to contain_exactly(:attack, :release, :sustain, :decay_curve, :gate)
      expect(env.graph).to include(g)
    end
  end

  describe 'S shape' do
    # Double-precision levels, one sample at a time.
    def levels(env, n)
      Numo::DFloat.cast(Array.new(n) { env.sample(1); env.level })
    end

    def smoothstep(x)
      x * x * (3 - 2 * x)
    end

    # The largest change of slope from one sample to the next.
    def slope_step(y)
      (y[2..] - 2 * y[1...-1] + y[0...-2]).abs.max
    end

    it 'follows smoothstep of the dB curve on every sample and lands on each target at its time' do
      [0, -12, 12, 40].each do |d|
        env = described_class.new(attack: 1000.samples, decay: 500.samples, sustain: 0.25, release: 400.samples,
                                  hold: 2000.samples, curve: d, shape: :s)
        data = collect(env, 3000)

        attack = Numo::DFloat.linspace(0, 1, 1001).map { |x| smoothstep(curve_p(d, x)) }
        decay = Numo::DFloat.linspace(0, 1, 501).map { |x| 1 - 0.75 * smoothstep(curve_p(d, x)) }
        release = Numo::DFloat.linspace(0, 1, 401).map { |x| 0.25 - 0.25 * smoothstep(curve_p(d, x)) }
        expect((data[0..1000] - attack).abs.max).to be < 1e-6
        expect((data[1000..1500] - decay).abs.max).to be < 1e-6
        expect((data[2000..2400] - release).abs.max).to be < 1e-6
        expect(data[1000]).to eq(1)
        expect(data[1500]).to eq(0.25)
        expect(data[2400]).to eq(0)
        expect(data[2999]).to eq(0)
      end
    end

    it 'skews the S with the curve: negative swells, positive moves fast first' do
      mid = ->(d) { collect(described_class.new(attack: 1000.samples, curve: d, shape: :s), 1000)[500] }
      expect(mid.(0)).to be_within(1e-6).of(0.5)
      expect(mid.(-12)).to be < 0.3
      expect(mid.(12)).to be > 0.7
    end

    it 'starts and ends every segment with zero slope, so joints have no corner' do
      s = described_class.new(attack: 1000.samples, decay: 500.samples, sustain: 0.5, release: 500.samples,
                              gate: array_node_class.new(pulses(3000, 0...2000)), curve: :smooth)
      y = levels(s, 3000)
      expect(y[1] - y[0]).to be < 1e-5         # mean slope 1e-3
      expect(1 - y[999]).to be < 1e-5
      expect(y[1499] - 0.5).to be < 1e-5
      expect(slope_step(y)).to be < 6.0 / 500**2 * 1.01 # the S's own curvature (6 / L^2)

      exp = described_class.new(attack: 1000.samples, decay: 500.samples, sustain: 0.5, release: 500.samples,
                                gate: array_node_class.new(pulses(3000, 0...2000)), curve: :analog)
      expect(slope_step(levels(exp, 3000))).to be > 100 * slope_step(y) # exp has a corner at the peak
    end

    it 'keeps the phase when the attack time changes, so the slope stays smooth and the attack lands at the new time' do
      [4000, 1200].each do |new_length|
        env = described_class.new(attack: array_node_class.new([2000 / 48000.0] * 1000 + [new_length / 48000.0] * 10000),
                                  decay: 0, sustain: 1, release: 0, curve: :smooth)
        y = levels(env, new_length + 100)
        expect(y[new_length - 1]).to be < 1
        expect(y[new_length]).to eq(1)
        expect(y.max).to be <= 1
        expect(y[0..new_length].diff.min).to be >= 0
        # The phase keeps its place, so the path's slope changes from
        # S'(0.5) / 2000 to S'(0.5) * 0.5 / (samples left); the correction
        # carries the old slope and blends to the new one over a few
        # samples (at most 2 ms) instead of stepping at once.  (Restarting
        # the S from rest would drop the slope to 0.)
        old_slope = 1.5 / 2000
        new_slope = 1.5 * 0.5 / (new_length - 999)
        expect(((y[1000] - y[999]) - (y[999] - y[998])).abs).to be < 0.4 * (new_slope - old_slope).abs
        expect(((y[1001] - y[1000]) - (y[1000] - y[999])).abs).to be < 0.4 * (new_slope - old_slope).abs
        expect(y[1100] - y[1099]).to be_within(0.1 * new_slope).of(new_slope) if new_length > 2000
      end
    end

    it 'follows an LFO-driven attack time without stalls, landing with its peak' do
      # Times that shrink no faster than real time (the slope of the time
      # is at most 0.47 samples per sample; faster shrinking lands early with
      # a slope left over)
      lfo = Numo::SFloat.cast(Array.new(6000) { |i| (2000 + 600 * Math.sin(2 * Math::PI * i / 8000.0)) / 48000.0 })
      env = described_class.new(attack: array_node_class.new(lfo), decay: 0, sustain: 1, release: 0, curve: :smooth)
      y = levels(env, 3000)
      d = y.diff
      expect(d[10...1800].min).to be > 0 # no stall (restarting from rest would stall)
      expect(y.max).to be <= 1 + 1e-6
      expect(y[-1]).to eq(1)
      expect(slope_step(y)).to be < 1e-5
    end

    it 'restarts the rest of the curve from the current level when the target changes' do
      sustain = array_node_class.new([0.5] * 1500 + [0.2] * 5000)
      env = described_class.new(attack: 1000.samples, decay: 1000.samples, sustain: sustain, release: 0, curve: :smooth)
      y = levels(env, 2200)
      expect(y[1999]).to be > 0.2
      expect(y[2000]).to eq(Numo::SFloat[0.2][0])
      expect(y[2100]).to eq(Numo::SFloat[0.2][0])
      expect(y[1000..2000].diff.max).to be <= 1e-12 # falls all the way
      expect(y[1490..1510].diff.abs.max).to be < 2e-3
    end

    it 'turns a release mid-attack around smoothly, rising at most 1% of the step' do
      env = described_class.new(attack: 2000.samples, decay: 500.samples, sustain: 0.6, release: 2000.samples,
                                gate: array_node_class.new(pulses(5000, 0...1000)), curve: :smooth)
      y = levels(env, 4000)
      top = y[999]
      expect(top).to be_within(0.01).of(0.5)
      expect(y[1000..].max - top).to be_between(0, 0.01 * top)
      expect(y[1000..1100].max - top).to be > 0 # carried the slope for a moment
      # The slope continues across the release and then turns around within
      # 2 ms, instead of stopping dead.
      slope = y[999] - y[998]
      expect(y[1000] - y[999]).to be_within(0.1 * slope).of(slope)
      expect(y[1100] - y[1099]).to be < 0
      expect(y[3000]).to eq(0)
      expect(y[2999]).to be > 0
    end

    it 'bounds the bump of a release early in a fast attack to 1% of the step' do
      env = described_class.new(attack: 0.005, decay: 0.2, sustain: 0.7, release: 0.3,
                                gate: array_node_class.new(pulses(20000, 0...120)), curve: :smooth)
      y = levels(env, 2000)
      top = y[119]
      expect(y[120..].max - top).to be_between(0, 0.01 * top)
    end

    it 'carries a retrigger smoothly with retrigger: :add, then attacks to the energy sum' do
      make = ->(m) {
        described_class.new(attack: 400.samples, decay: 2000.samples, sustain: 0, release: 0, hold: false,
                            trigger: array_node_class.new(pulses(3000, 0, 1000)), velocity: 0.8, curve: :smooth, retrigger: :add)
      }
      y = levels(make.(nil), 3000)
      level = y[999]
      peak = described_class.add_peak(level, 0.8, 0.0, 1.0)
      expect(y[1400]).to be_within(1e-9).of(peak)
      expect(y[1000] - y[999]).to be < 0 # still falling for a moment
      expect(y[999] - y[1000..1100].min).to be <= 0.01 * (peak - level)
      expect(y[1400..].max).to be_within(1e-9).of(peak)

      expect(collect(make.(nil), 3000, buffer: 77).to_a).to eq(collect(make.(nil), 3000, buffer: 77, kernels: :ruby).to_a)
    end

    it 'chokes linearly as before' do
      env = described_class.new(attack: 1000.samples, decay: 500.samples, sustain: 0.5, release: 500.samples, curve: :smooth,
                                gate: array_node_class.new(pulses(3000, 0...2000)), choke: array_node_class.new(pulses(3000, 500)))
      data = collect(env, 1000)
      choke = (described_class::CHOKE_TIME * 48000).round
      expect(data[500 + choke]).to eq(0)
      expect(data[(500 + 1)..(500 + choke)].diff.to_a.uniq.length).to be < 10
    end

    it 'gives the same samples in C and Ruby with node times, curves, levels, and inputs' do
      make = ->(m) {
        n = array_node_class
        lfo = Array.new(10000) { |i| 0.01 + 0.004 * Math.sin(i / 300.0) }
        described_class.new(
          attack: n.new(lfo),
          decay: 1.n32,
          sustain: n.new([0.6] * 2000 + [0.3] * 10000),
          release: 96.samples,
          curve: { attack: n.new([12] * 100 + [-20] * 10000), decay: 6 },
          shape: { attack: :s, release: :s },
          gate: n.new(pulses(6000, 50..2500, 3000..5000)),
          trigger: n.new(pulses(6000, 1000, 4000)),
          velocity: n.new(Numo::SFloat.linspace(0, 1, 6000)),
          choke: n.new(pulses(6000, 4500)),
          sensitivity: 0.25..1,
          retrigger: :add,
        )
      }

      a = collect(make.(nil), 6000, buffer: 333)
      b = collect(make.(nil), 6000, buffer: 333, kernels: :ruby)
      expect(a.to_a).to eq(b.to_a)
      expect(a.max).to be > 0.5
    end

    it 'keeps its phase when the sample rate changes' do
      env = described_class.new(attack: 0.02, decay: 0, sustain: 1, release: 0, curve: :smooth)
      first = env.sample(480)
      env.sample_rate = 96000
      rest = env.sample(2000)
      expect(rest[0]).to be_within(0.002).of(first[-1])
      expect(rest[0...1920].diff.min).to be >= 0
      expect(rest[1919]).to eq(1)
    end

    describe 'options' do
      it 'accepts a shape for every segment, a Hash, an Array, aliases, and chained #shape' do
        expect(described_class.new.shape).to eq({ attack: :exp, decay: :exp, release: :exp })
        expect(described_class.new(shape: :s).shape).to eq({ attack: :s, decay: :s, release: :s })
        expect(described_class.new(shape: { attack: :scurve }).shape).to eq({ attack: :s, decay: :exp, release: :exp })
        expect(described_class.new(shape: [:s, :exponential, :s]).shape).to eq({ attack: :s, decay: :exp, release: :s })

        env = described_class.new
        expect(env.shape(:s)).to equal(env)
        expect(env.shape(release: :exp).shape).to eq({ attack: :s, decay: :s, release: :exp })
        expect(env.shape(:exp, :s, :s).shape).to eq({ attack: :exp, decay: :s, release: :s })
        env.shape = :s
        expect(env.shapes).to eq({ attack: :s, decay: :s, release: :s })

        expect { env.shape(:round) }.to raise_error(ArgumentError, /round/)
        expect { env.shape(sustain: :s) }.to raise_error(ArgumentError, /sustain/)
        expect { env.shape([:s]) }.to raise_error(ArgumentError, /3 values/)
      end

      it 'sets shapes from curve presets, and shape: after curve:' do
        expect(described_class.new(curve: :smooth).shape).to eq({ attack: :s, decay: :s, release: :s })
        expect(described_class.new(curve: :pad).curve).to eq(described_class::SEGMENTS.zip(MB::Sound::Envelope::Curves.values(:pad)).to_h)
        expect(described_class.new(curve: :pad).shape.values.uniq).to eq([:s])
        expect(described_class.new(curve: :smooth).curve(:analog).shape.values.uniq).to eq([:exp])
        expect(described_class.new(curve: :smooth).curve(release: 30).shape.values.uniq).to eq([:s])
        expect(described_class.new(curve: :analog, shape: :s).shape.values.uniq).to eq([:s])
        expect(described_class.new(curve: :smooth, shape: { decay: :exp }).shape).to eq({ attack: :s, decay: :exp, release: :s })
      end

      it 'passes shapes through the envelope constructors and Notes' do
        expect(MB::Sound.adsr(1, 0.5, 0.6, 1, shape: :s).shape.values.uniq).to eq([:s])
        expect(MB::Sound.amp_env(shape: { attack: :s }).shape[:attack]).to eq(:s)
        expect(MB::Sound.env(curve: :pad).shape[:release]).to eq(:s)
      end

      it 'describes shapes in #to_s' do
        expect(described_class.new(curve: :smooth).to_s).to include('curve smooth')
        expect(described_class.new(curve: :linear).to_s).to include('curve linear')
        expect(described_class.new(curve: :analog, shape: { attack: :s }).to_s).to include('curve analog shape s/exp/exp')
      end

      # (fixes-20, a song writer's `adsr(curve: :quad_in)`: two curve
      # vocabularies, and the error named only the presets)
      it 'points a tweening Curve name at the preset bending the same way, dB curves, and ease' do
        expect { MB::Sound.adsr(0.01, 0.1, 0.5, 0.2, curve: :quad_in) }.to raise_error(
          ArgumentError, /Unknown curve preset :quad_in \(.*\): :quad_in is a tweening curve \(tween, ease\); envelope segments bend by dB, so try :swell .*curve: \[-24, 21, 21\].*adsr\(\.\.\.\)\.ease\(:quad_in\)/
        )
        expect { MB::Sound.env(0.01, 0.1, 0.5, 0.2, curve: :sine_out) }.to raise_error(ArgumentError, /:sine_out is a tweening curve.*try :snappy/)
        expect { MB::Sound.adsr(0.01, 0.1, 0.5, 0.2, curve: :smoothstep) }.to raise_error(ArgumentError, /try :smooth \(S-curves\).*\nDid you mean\?  :smooth/)
        expect { MB::Sound.adsr(0.01, 0.1, 0.5, 0.2, curve: :snapy) }.to raise_error(ArgumentError) { |e| expect(e.message).not_to include('tweening') }
        # (what the hints name works)
        expect(MB::Sound.adsr(0.001, 0.01, 0.5, 0.2, hold: 1).ease(:quad_in).sample(9600)[4800]).to be_within(1e-6).of(0.25)
        expect(MB::Sound.adsr(0.01, 0.1, 0.5, 0.2, curve: [-24, 21, 21])).to be_a(described_class)
      end
    end
  end

  describe '#to_s' do
    it 'describes the envelope' do
      expect(described_class.new(attack: 0.01, curve: :snappy).to_s).to include('adsr(0.01, 0.2, 0.7, 0.3) curve snappy')
    end
  end
end
