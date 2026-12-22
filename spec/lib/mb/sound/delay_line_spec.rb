RSpec.describe(MB::Sound::DelayLine, :aggregate_failures) do
  let(:ramp) { Numo::SFloat.new(10).seq + 1 }

  describe '#write and #read' do
    it 'reads the block back at a delay' do
      line = described_class.new(32)
      line.write(ramp)
      expect(line.read(10, 0)).to eq(ramp)
      expect(line.read(10, 3)).to eq(Numo::SFloat[0, 0, 0, 1, 2, 3, 4, 5, 6, 7])

      line.write(ramp + 10)
      expect(line.read(10, 3)).to eq(Numo::SFloat[8, 9, 10, 11, 12, 13, 14, 15, 16, 17])
    end

    it 'interpolates fractional delays' do
      line = described_class.new(32)
      line.write(ramp)
      expect(line.read(10, 1.25).to_a).to eq([0, 0.75, 1.75, 2.75, 3.75, 4.75, 5.75, 6.75, 7.75, 8.75])
      expect(line.read(3, Numo::SFloat[0, 0.5, 2]).to_a).to eq([1, 1.5, 1])
    end

    it 'clamps delays to the buffer' do
      line = described_class.new(60)
      line.write(ramp)
      expect(line.read(10, -3)).to eq(ramp)
      expect(line.read(10, 100)).to eq(line.read(10, line.capacity - 2))
    end
  end

  describe 'reading into a given buffer' do
    let(:line) {
      MB::Sound::DelayLine.new(64).tap { |l|
        3.times { |i| l.write(Numo::SFloat.new(20).seq + i * 20) }
      }
    }

    it '#past copies into out (wrapping) with the same values' do
      expected = line.past(30, 50)
      out = Numo::SFloat.zeros(30)
      expect(line.past(30, 50, out: out)).to equal(out)
      expect(out).to eq(expected)
    end

    it '#past makes a new buffer when out does not fit' do
      out = Numo::SFloat.zeros(5)
      expect(line.past(30, 50, out: out)).not_to equal(out)
    end

    it '#read fills out with the same samples' do
      [7, 7.5, Numo::SFloat.linspace(3, 9, 20)].each do |delay|
        expected = line.read(20, delay, interpolation: :sinc, state: [])
        out = Numo::SFloat.new(20).fill(99)
        expect(line.read(20, delay, interpolation: :sinc, state: [], out: out)).to equal(out)
        expect(out.to_binary).to eq(expected.to_binary)
      end
    end

    it '#read makes a new buffer for a frozen or misfit out' do
      expect(line.read(20, 3, out: Numo::SFloat.zeros(20).freeze)).not_to be_frozen
      expect(line.read(20, 3, out: Numo::DFloat.zeros(20))).to be_a(Numo::SFloat)
    end
  end

  describe '#past' do
    it 'reads samples already written, from a delay before the next write' do
      line = described_class.new(32)
      line.write(ramp)
      expect(line.past(4, 6)).to eq(Numo::SFloat[5, 6, 7, 8])
      expect(line.past(3, 3)).to eq(Numo::SFloat[8, 9, 10])
      expect(line.past(2, 12)).to eq(Numo::SFloat[0, 0])
    end

    it 'reads across the end of the circular buffer' do
      line = described_class.new(1)
      cap = line.capacity
      written = (1..(cap + 25)).to_a
      written.each_slice(10) { |b| line.write(Numo::SFloat.cast(b)) }
      n = written.length
      [[5, 7], [6, cap], [10, 30], [1, 1]].each do |count, delay|
        expect(line.past(count, delay).to_a).to eq(written[(n - delay)...(n - delay + count)])
      end
    end

    it 'gives the same samples a block written next would read at that delay' do
      line = described_class.new(64)
      line.write(ramp)
      before = line.past(7, 9)
      line.write(Numo::SFloat.zeros(7) + 99)
      expect(line.read(7, 9)).to eq(before)
    end

    it 'refuses samples not written yet, or older than the buffer' do
      line = described_class.new(32)
      line.write(ramp)
      expect { line.past(5, 4) }.to raise_error(ArgumentError, /from 4 samples ago/)
      expect { line.past(5, line.capacity + 1) }.to raise_error(ArgumentError, /longer than the buffer/)
    end

    it 'returns a copy' do
      line = described_class.new(32)
      line.write(ramp)
      line.past(3, 3).inplace.fill(0)
      expect(line.past(3, 3)).to eq(Numo::SFloat[8, 9, 10])
    end
  end

  describe '#prepare' do
    it 'promotes the buffer to complex for complex input' do
      line = described_class.new(16)
      line.prepare(4, 2, Numo::SComplex)
      expect(line.buffer).to be_a(Numo::SComplex)
    end

    it 'grows the buffer, keeping the stored audio in place' do
      block = Numo::SFloat.new(100).seq + 1
      line = described_class.new(200)
      line.prepare(100, 4).write(block)        # 1..100
      line.prepare(100, 4).write(block + 100)  # 101..200
      expect(line.capacity).to eq(200)

      line.prepare(100, 250)
      expect(line.capacity).to be >= 100 + 250 + described_class::MARGIN
      line.write(block + 200)                  # 201..300
      expect(line.read(100, 150).to_a).to eq((51..150).to_a)
      expect(line.read(100, 250).to_a).to eq([0] * 50 + (1..50).to_a) # written before growing
    end
  end

  describe 'interpolation modes' do
    let(:sine) { Numo::SFloat.cast(Numo::NMath.sin(Numo::DFloat.new(400).seq * 0.3)) }

    it 'read whole-sample delays exactly (cubic) or nearly (sinc)' do
      line = described_class.new(500)
      line.write(sine)
      expected = line.read(400, 37)
      expect(line.read(400, 37, interpolation: :cubic)).to eq(expected)
      expect(line.read(400, 37, interpolation: :sinc)).to all_be_within(1e-5).of_array(expected)
    end

    it 'interpolate high frequencies more accurately than linear' do
      # 0.3 rad/sample is ~2.3 kHz at 48 kHz, 2.0 is ~15 kHz
      errors = [0.3, 2.0].to_h { |w|
        tone = Numo::SFloat.cast(Numo::NMath.sin(Numo::DFloat.new(400).seq * w))
        ideal = Numo::NMath.sin((Numo::DFloat.new(400).seq - 37.4) * w)
        line = described_class.new(500)
        line.write(tone)
        [w, described_class::INTERPOLATION.keys.to_h { |mode|
          [mode, (Numo::DFloat.cast(line.read(400, 37.4, interpolation: mode)) - ideal)[100..].abs.max]
        }]
      }

      expect(errors[0.3][:cubic]).to be < errors[0.3][:linear] / 20
      expect(errors[0.3][:sinc]).to be < errors[0.3][:linear] / 10
      expect(errors[2.0][:cubic]).to be < errors[2.0][:linear]
      expect(errors[2.0][:sinc]).to be < errors[2.0][:cubic] / 100
    end

    it 'reads NaN delays as zero in every mode' do
      line = described_class.new(500)
      line.write(sine)
      described_class::INTERPOLATION.each_key do |mode|
        out = line.read(400, Float::NAN, interpolation: mode)
        expect(out).to eq(line.read(400, 0, interpolation: mode)), mode.to_s
      end
    end

    it 'rejects unknown modes' do
      expect { described_class.new(100).read(10, 1, interpolation: :magic) }.to raise_error(ArgumentError, /interpolation/)
    end
  end

  describe 'C and Ruby versions' do
    # Two identical delay lines holding +capacity+ samples of random audio
    def lines(capacity, type)
      a = described_class.new(capacity, type: type)
      b = described_class.new(capacity, type: type)
      history = type.new(capacity).rand(-1, 1)
      history = type.cast(history + 1i * type.new(capacity).rand(-1, 1)) if type == Numo::SComplex
      [a, b].each { |l| l.write(history) }
      [a, b]
    end

    [Numo::SFloat, Numo::SComplex].each do |type|
      context "with #{type}" do
        let(:block) {
          d = type.new(160).rand(-1, 1)
          type == Numo::SComplex ? type.cast(d + 1i * Numo::SFloat.new(160).rand(-1, 1)) : d
        }

        {
          'zero' => 0,
          'an integer delay' => 37,
          'a fractional delay' => 37.37,
          'a negative delay (clamped)' => -2.5,
          'a delay past the buffer (clamped)' => 5000,
          'per-sample SFloat delays' => Numo::SFloat.new(160).rand(-5, 1100),
          'per-sample DFloat delays' => Numo::DFloat.new(160).rand(0, 300),
          'NaN delays (read as 0)' => Numo::DFloat.new(160).rand(0, 300).tap { |d| d[[3, 50, 51, 159]] = Float::NAN },
          'a NaN delay (read as 0)' => Float::NAN,
        }.each do |desc, delay|
          described_class::INTERPOLATION.each_key do |mode|
            it "read the same for #{desc} (#{mode})" do
              c, r = lines(1000, type)
              cs = [3.0]
              rs = [3.0]
              2.times do
                c.write(block)
                r.write(block)
                expect(c.read(160, delay, interpolation: mode, state: cs)).to eq(r.read_ruby(160, delay, interpolation: mode, state: rs))
                expect(cs).to eq(rs)
              end
            end

          end
        end

      end
    end
  end

  describe '.network (FastDelay.network)' do
    let(:input) { Numo::NArray.srand(5); Numo::SFloat.new(600).rand(-1, 1) }
    let(:moving) { Numo::DFloat.new(600).seq * 0.04 + 10.3 }

    [:linear, :cubic, :sinc].each do |interp|
      it "matches its Ruby mirror exactly with two lines, three taps, and per-sample gains (#{interp})" do
        gain = Numo::SFloat.new(600).seq(0, 0.0005)
        make = ->(ls) { [ls, [input, nil], [0, 1, 0], [17, moving, 33.5], [[nil, 0.6, gain], [0.5, nil, 0.1]], 600] }

        l1 = Array.new(2) { MB::Sound::DelayLine.new(300).tap { |l| l.prepare(600, 60) } }
        l2 = Array.new(2) { MB::Sound::DelayLine.new(300).tap { |l| l.prepare(600, 60) } }
        s1 = Array.new(3) { [] }
        s2 = Array.new(3) { [] }

        out = Array.new(3) { Numo::SFloat.zeros(600) }
        MB::Sound::DelayLine.network(*make.(l1), interpolation: interp, states: s1, outs: out)
        ruby = MB::Sound::DelayLine.network_ruby(*make.(l2), interpolation: interp, states: s2)

        expect(out).to eq(ruby)
        expect(s1).to eq(s2)
        expect(l1.map(&:unwrapped)).to eq(l2.map(&:unwrapped))
        expect(out.map { |o| o.abs.max }).to all(be > 0.1)
      end
    end

    [:linear, :sinc].each do |interp|
      it "matches its Ruby mirror exactly with tap loop filters (#{interp})" do
        lp = MB::Sound::Filter::Cookbook.new(:lowpass, 48000, 2500, quality: 0.7071)
        hp = MB::Sound::Filter::Cookbook.new(:highpass, 48000, 300, quality: 0.7071)
        entries = -> {
          [
            [Numo::DFloat.cast(hp.coefficients + lp.coefficients), Numo::DFloat.zeros(8)],
            nil,
            [Numo::DFloat.cast(lp.coefficients), Numo::DFloat.zeros(4)],
          ]
        }
        make = ->(ls) { [ls, [input, nil], [0, 1, 0], [17, moving, 33.5], [[nil, 0.6, 0.3], [0.5, nil, 0.1]], 600] }

        l1 = Array.new(2) { MB::Sound::DelayLine.new(300).tap { |l| l.prepare(600, 60) } }
        l2 = Array.new(2) { MB::Sound::DelayLine.new(300).tap { |l| l.prepare(600, 60) } }
        f1 = entries.()
        f2 = entries.()

        out = Array.new(3) { Numo::SFloat.zeros(600) }
        MB::Sound::DelayLine.network_c(*make.(l1), interpolation: interp, filters: f1, outs: out)
        ruby = MB::Sound::DelayLine.network_ruby(*make.(l2), interpolation: interp, filters: f2)

        expect(out).to eq(ruby)
        expect(f1).to eq(f2)
        expect(f1[0][1].abs.max).to be > 0
        expect(l1.map(&:unwrapped)).to eq(l2.map(&:unwrapped))

        # (a filtered tap differs from an unfiltered one)
        plain = Array.new(3) { Numo::SFloat.zeros(600) }
        l3 = Array.new(2) { MB::Sound::DelayLine.new(300).tap { |l| l.prepare(600, 60) } }
        MB::Sound::DelayLine.network_c(*make.(l3), interpolation: interp, outs: plain)
        expect((plain[0] - out[0]).abs.max).to be > 0.01
      end
    end

    it 'keeps what gains over 1 add within its bound, and NaN out of the lines, as its Ruby mirror does' do
      nan = Numo::SFloat.new(600).fill(3)
      nan[100] = Float::NAN
      make = ->(ls) { [ls, [input, nil], [0, 1], [17, 23], [[2.5, nan], [1.5, -3]], 600] }
      l1, l2 = Array.new(2) { Array.new(2) { MB::Sound::DelayLine.new(300).tap { |l| l.prepare(600, 60) } } }
      out = Array.new(2) { Numo::SFloat.zeros(600) }
      MB::Sound::DelayLine.network_c(*make.(l1), outs: out)
      expect(out).to eq(MB::Sound::DelayLine.network_ruby(*make.(l2)))
      expect(out.map { |o| o.abs.max }.max).to be_between(MB::Sound::DelayLine::NETWORK_BOUND, MB::Sound::DelayLine::NETWORK_BOUND + 1)
    end

    it 'raises for malformed tap filters' do
      l = MB::Sound::DelayLine.new(100)
      args = ->(f) { [[l.network_buffer], [0], [nil], [Numo::SFloat.zeros(10)], [0], [3], [[0.5]], 0, nil, nil, f, 8, 10] }
      expect { MB::Sound::FastDelay.network(*args.([nil, nil])) }.to raise_error(ArgumentError, /one filter entry/)
      expect { MB::Sound::FastDelay.network(*args.([[Numo::DFloat.zeros(4), Numo::DFloat.zeros(4)]])) }.to raise_error(ArgumentError, /5 coefficients/)
      expect { MB::Sound::FastDelay.network(*args.([[Numo::SFloat.zeros(5), Numo::DFloat.zeros(4)]])) }.to raise_error(ArgumentError, /DFloats/)
      expect { MB::Sound::FastDelay.network(*args.([[Numo::DFloat.zeros(5)]])) }.to raise_error(ArgumentError, /coefficients, state/)
    end

    it 'raises for complex lines and mismatched Arrays' do
      l = MB::Sound::DelayLine.new(100)
      l.prepare(10, 5, Numo::SComplex)
      expect { MB::Sound::DelayLine.network([l], [nil], [0], [3], [[0.5]], 10, outs: [Numo::SFloat.zeros(10)]) }.to raise_error(ArgumentError, /real/)

      l = MB::Sound::DelayLine.new(100)
      expect {
        MB::Sound::FastDelay.network([l.network_buffer], [0], [nil], [Numo::SFloat.zeros(10)], [0], [3, 4], [[0.5]], 0, nil, nil, nil, 8, 10)
      }.to raise_error(ArgumentError, /lengths/)
      expect {
        MB::Sound::FastDelay.network([l.network_buffer], [0], [nil], [Numo::SFloat.zeros(10)], [1], [3], [[0.5]], 0, nil, nil, nil, 8, 10)
      }.to raise_error(ArgumentError, /line 1/)
    end
  end
end
