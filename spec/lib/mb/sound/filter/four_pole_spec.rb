RSpec.describe(MB::Sound::Filter::FourPole) do
  FP = MB::Sound::Filter::FourPole unless defined?(FP)

  # Magnitude response in dB from a long impulse response (65536 samples at
  # 48 kHz, so 0.73 Hz bins); returns a lambda from Hz to dB.
  def measured_db(filter, n: 65536)
    imp = Numo::SFloat.zeros(n)
    imp[0] = 1
    filter.reset(0)
    mag = Numo::Pocketfft.rfft(Numo::DFloat.cast(filter.process(imp))).abs
    ->(hz) { 20 * Math.log10(mag[(hz * n / 48000.0).round]) }
  end

  def analytic_db(filter, hz)
    20 * Math.log10(filter.response(2 * Math::PI * hz / filter.sample_rate).abs)
  end

  describe 'C and Ruby versions' do
    let(:noise) {
      MB::Sound.with_seed(3) { Numo::SFloat.cast(MB::Sound.noise.sample(4801)) }
    }
    let(:cutoffs) { Numo::DFloat.new(4801).seq.map { |i| 25000 * Math.sin(i * 0.003)**2 - 300 } }
    let(:resonances) { Numo::SFloat.new(4801).seq.map { |i| 1.3 * Math.sin(i * 0.0021)**2 - 0.1 } }

    FP::MODES.each do |mode, mix|
      [[0.0, 0], [1.5, 0], [0.0, 1], [1.5, 1]].each do |drive, tuned|
        # (the musical tuning's table for this tap; the diode's mix gets lp4's)
        tuning = tuned == 0 ? 0 : FP::Tuning.number(mode == :diode ? :lp4 : mode, :musical)
        it "give identical samples for #{mode} with modulated parameters#{drive > 0 ? ' and drive' : ''}, tuning #{tuning}" do
          s1 = [0.0] * 4
          s2 = [0.0] * 4
          [0...800, 800...801, 801...2400, 2400...4801].each do |r|
            c = MB::Sound::FastFilter.four_pole(noise[r].dup, cutoffs[r], resonances[r], s1, 48000, 4.3, 0.375, drive, mix, 0, 0, 0, tuning)
            ruby = FP.process_ruby(noise[r].dup, cutoffs[r], resonances[r], s2, 48000, 4.3, 0.375, drive, mix, 0, 0, 0, tuning)
            expect(c).to eq(ruby)
            expect(s1).to eq(s2)
          end
          expect(s1.all?(&:finite?)).to eq(true)
        end
      end
    end

    [[1, 0, 0], [0, 1, 0], [1, 1, 0], [1, 2, 0], [1, 2, 1], [0, 2, 1], [2, 0, 0], [3, 0, 0], [3, 1, 0], [3, 2, 1], [2, 2, 0],
     [1, 3, 0], [3, 3, 0], [2, 3, 0], [1, 4, 0], [3, 4, 0]].each do |curve, drive_mode, clip|
      it "give identical samples with curve #{curve}, drive mode #{drive_mode}, clip #{clip}" do
        s1 = [0.0] * 4
        s2 = [0.0] * 4
        loud = noise * 4
        [0...800, 800...801, 801...2400, 2400...4801].each do |r|
          c = MB::Sound::FastFilter.four_pole(loud[r].dup, cutoffs[r], resonances[r], s1, 48000, 4.3, 0.375, 2.5, FP::MODES[:lp4], curve, drive_mode, clip)
          ruby = FP.process_ruby(loud[r].dup, cutoffs[r], resonances[r], s2, 48000, 4.3, 0.375, 2.5, FP::MODES[:lp4], curve, drive_mode, clip)
          expect(c).to eq(ruby)
          expect(s1).to eq(s2)
        end
        expect(s1.all?(&:finite?)).to eq(true)
      end
    end

    # (delays-2: a live drive, an NArray read per sample; negative values
    # read as 0, and a constant drive buffer gives the number's samples)
    [0, 1, 2, 3, 4].each do |drive_mode|
      it "give identical samples with a live drive, drive mode #{drive_mode}, four-pole and diode ladder" do
        drive = Numo::SFloat.linspace(-0.5, 4, 4801)
        loud = noise * 4
        s1 = [0.0] * 4
        s2 = [0.0] * 4
        s3 = [0.0] * 4
        s4 = [0.0] * 4
        [0...800, 800...801, 801...2400, 2400...4801].each do |r|
          c = MB::Sound::FastFilter.four_pole(loud[r].dup, cutoffs[r], resonances[r], s1, 48000, 4.3, 0.375, drive[r], FP::MODES[:lp4], 1, drive_mode, 0, 1)
          ruby = FP.process_ruby(loud[r].dup, cutoffs[r], resonances[r], s2, 48000, 4.3, 0.375, drive[r], FP::MODES[:lp4], 1, drive_mode, 0, 1)
          expect(c).to eq(ruby)
          expect(s1).to eq(s2)
          next if drive_mode == 1

          c = MB::Sound::FastFilter.diode_ladder(loud[r].dup, cutoffs[r], resonances[r], s3, 48000, 3.9, 0.375, drive[r], 1, drive_mode, 0, 1, 7)
          ruby = FP.diode_process_ruby(loud[r].dup, cutoffs[r], resonances[r], s4, 48000, 3.9, 0.375, drive[r], 1, drive_mode, 0, 1, 7)
          expect(c).to eq(ruby)
          expect(s3).to eq(s4)
        end

        a = MB::Sound::FastFilter.four_pole(loud.dup, cutoffs, resonances, [0.0] * 4, 48000, 4.3, 0.375, Numo::SFloat.new(4801).fill(2.5), FP::MODES[:lp4], 1, drive_mode, 0, 1)
        b = MB::Sound::FastFilter.four_pole(loud.dup, cutoffs, resonances, [0.0] * 4, 48000, 4.3, 0.375, 2.5, FP::MODES[:lp4], 1, drive_mode, 0, 1)
        expect(a).to eq(b)
      end
    end

    [[1, 0, 0], [1, 1, 0], [1, 2, 1], [3, 0, 0], [3, 2, 0], [1, 3, 0], [3, 3, 0], [1, 4, 0]].each do |curve, drive_mode, clip|
      it "give identical samples with a constant cutoff and a moving resonance, musical tuning, curve #{curve}, drive mode #{drive_mode}" do
        # (a resonance change alone recomputes the stages' frequency)
        s1 = [0.0] * 4
        s2 = [0.0] * 4
        loud = noise * 3
        k_max = curve >= 2 ? 5.0 : 3.9
        [0...800, 800...801, 801...4801].each do |r|
          c = MB::Sound::FastFilter.four_pole(loud[r].dup, 700, resonances[r], s1, 48000, k_max, 0.375, 1.5, FP::MODES[:lp4], curve, drive_mode, clip, 1)
          ruby = FP.process_ruby(loud[r].dup, 700, resonances[r], s2, 48000, k_max, 0.375, 1.5, FP::MODES[:lp4], curve, drive_mode, clip, 1)
          expect(c).to eq(ruby)
          expect(s1).to eq(s2)
        end
      end
    end

    it 'use the same tuning scales' do
      xs = Numo::DFloat.linspace(-0.1, 1.1, 1201).to_a + [0.5 / 64, 1 - 1e-12, 1e-300]
      (0..7).each do |t|
        xs.each { |x| expect(MB::Sound::FastFilter.tuning_scale(t, x)).to eq(FP::Tuning.scale(t, x)) }
      end
      expect(FP::Tuning.scale(0, 0.3)).to eq(1)
      expect(FP::Tuning.scale(1, 0)).to be_within(1e-12).of(1 / Math.sqrt(2**0.5 - 1)) # -6 dB at the cutoff
      expect(FP::Tuning.scale(1, 1)).to eq(1)
      expect(FP::Tuning.scale(1, 1.2)).to eq(1)
    end

    it 'use the same secant gains' do
      [-10, -3.5, -1.1, -0.5, 0, 0.3, 0.8, 0.9, 1.2, 2.9, 3, 10].each do |x|
        [0, 1].each do |clip|
          expect(MB::Sound::FastFilter.secant(x, clip)).to eq(FP.secant(x, clip))
        end
        expect(FP.secant(x, 0) * x).to be_within(1e-15).of(FP.tanh(x))
        expect((FP.secant(x, 1) * x).abs).to be <= 1
      end
    end

    it 'raise for bad curve, drive mode, and clip numbers' do
      args = [noise, 1000, 0.5, [0.0] * 4, 48000, 3.9, 0.375, 1.0, FP::MODES[:lp4]]
      expect { MB::Sound::FastFilter.four_pole(*args, 4) }.to raise_error(ArgumentError, /curve/)
      expect { MB::Sound::FastFilter.four_pole(*args, -1) }.to raise_error(ArgumentError, /curve/)
      expect { MB::Sound::FastFilter.four_pole(*args, 0, 5) }.to raise_error(ArgumentError, /Drive mode/)
      expect { MB::Sound::FastFilter.four_pole(*args, 0, 0, 2) }.to raise_error(ArgumentError, /Clip/)
      expect { MB::Sound::FastFilter.four_pole(*args, 0, 0, 0, 0, 0, 0) }.to raise_error(ArgumentError, /arguments/)
      expect { MB::Sound::FastFilter.four_pole(*args, 0, 0, 0, 0, 2) }.to raise_error(ArgumentError, /Drive falls/)
      expect { FP.process_ruby(*args, 0, 0, 0, 0, 2) }.to raise_error(ArgumentError, /Drive falls/)
      expect { MB::Sound::FastFilter.diode_ladder(noise, 1000, 0.5, [0.0] * 4, 48000, 3.9, 0.375, 1.0, 0, 0, 0, 1, 7, -1) }.to raise_error(ArgumentError, /Drive falls/)
      expect { FP.diode_process_ruby(noise, 1000, 0.5, [0.0] * 4, 48000, 3.9, 0.375, 1.0, 0, 0, 0, 1, 7, 2) }.to raise_error(ArgumentError, /Drive falls/)
      expect { MB::Sound::FastFilter.four_pole(*args, 0, 0, 0, 7) }.to raise_error(ArgumentError, /tuning/)
      expect { MB::Sound::FastFilter.four_pole(*args, 0, 0, 0, -1) }.to raise_error(ArgumentError, /tuning/)
      expect { FP.process_ruby(*args, 0, 0, 0, 7) }.to raise_error(ArgumentError, /tuning/)
      expect { MB::Sound::FastFilter.four_pole(*args, 0, 0, 0, 8) }.to raise_error(ArgumentError, /tuning/)
      expect { MB::Sound::FastFilter.four_pole(*args, 0, 0, 0, 6) }.not_to raise_error
      expect { FP.process_ruby(*args, 0, 0, 0, 8) }.to raise_error(ArgumentError, /tuning/)
      expect { MB::Sound::FastFilter.diode_ladder(noise, 1000, 0.5, [0.0] * 4, 48000, 3.9, 0.375, 1.0, 0, 0, 0, 1, 1) }.to raise_error(ArgumentError, /tuning/)
      expect { MB::Sound::FastFilter.diode_ladder(noise, 1000, 0.5, [0.0] * 4, 48000, 3.9, 0.375, 1.0, 0, 0, 0, 1, 8) }.to raise_error(ArgumentError, /tuning/)
      expect { MB::Sound::FastFilter.diode_ladder(noise, 1000, 0.5, [0.0] * 4, 48000, 3.9, 0.375, 1.0, 0, 0, 0, 1, 7) }.not_to raise_error
      expect { FP.diode_process_ruby(noise, 1000, 0.5, [0.0] * 4, 48000, 3.9, 0.375, 1.0, 0, 0, 0, 1, 8) }.to raise_error(ArgumentError, /tuning/)
      expect { FP.process_ruby(*args, 4) }.to raise_error(ArgumentError, /curve/)
      expect { FP.process_ruby(*args, 0, 5) }.to raise_error(ArgumentError, /Drive mode/)
    end

    it 'give identical samples for constant parameters, complex inputs, and odd values' do
      [
        [1000, 0.5], [1, 1], [23999, 1], [Float::NAN, Float::NAN], [-5, -5], [nil, nil],
        [Numo::DComplex.cast(cutoffs) * (1 + 1i), Numo::SComplex.cast(resonances)],
      ].each do |fc, res|
        s1 = [0.25, -0.1, Float::NAN, 0.0]
        s2 = s1.dup
        c = MB::Sound::FastFilter.four_pole(noise.dup, fc, res, s1, 44100, 3.9, 0.375, 0.0, FP::MODES[:lp4])
        ruby = FP.process_ruby(noise.dup, fc, res, s2, 44100, 3.9, 0.375, 0.0, FP::MODES[:lp4])
        expect(c).to eq(ruby)
        expect(s1).to eq(s2)
      end
    end

    it 'filter an inplace SFloat in place' do
      buf = noise.dup.inplace!
      out = MB::Sound::FastFilter.four_pole(buf, 1000, 0.5, [0.0] * 4, 48000, 3.9, 0.375, 0.0, FP::MODES[:lp4])
      expect(out).to equal(buf)
    end

    it 'flushes tiny states to zero on the 800-sample flush grid' do
      # The fifth entry counts samples since the last grid point (fixes-7)
      s = [1e-35, -1e-31, 0.5, 1e-29, 799.0]
      MB::Sound::FastFilter.four_pole(Numo::SFloat[0], 1, 0, s, 48000, 3.9, 0.375, 0.0, FP::MODES[:lp4])
      expect(s[0]).to eq(0)
      expect(s[1]).to eq(0)
      expect(s[4]).to eq(0.0)
      s2 = [1e-35, -1e-31, 0.5, 1e-29, 799.0]
      FP.process_ruby(Numo::SFloat[0], 1, 0, s2, 48000, 3.9, 0.375, 0.0, FP::MODES[:lp4])
      expect(s2).to eq(s)

      # Off the grid point: no flush, the count moves on
      t = [1e-35, -1e-31, 0.5, 1e-29]
      MB::Sound::FastFilter.four_pole(Numo::SFloat[0], 1, 0, t, 48000, 3.9, 0.375, 0.0, FP::MODES[:lp4])
      expect(t[1]).not_to eq(0)
      expect(t[4]).to eq(1.0)
      t2 = [1e-35, -1e-31, 0.5, 1e-29]
      FP.process_ruby(Numo::SFloat[0], 1, 0, t2, 48000, 3.9, 0.375, 0.0, FP::MODES[:lp4])
      expect(t2).to eq(t)
    end

    it 'raise for bad arguments' do
      expect { MB::Sound::FastFilter.four_pole(noise, Numo::SFloat.zeros(3), 0, [0.0] * 4, 48000, 3.9, 0.375, 0.0, FP::MODES[:lp4]) }.to raise_error(ArgumentError, /length/)
      expect { FP.process_ruby(noise, Numo::SFloat.zeros(3), 0, [0.0] * 4, 48000, 3.9, 0.375, 0.0, FP::MODES[:lp4]) }.to raise_error(ArgumentError, /length/)
      expect { MB::Sound::FastFilter.four_pole(noise, 1, 0, [0.0] * 3, 48000, 3.9, 0.375, 0.0, FP::MODES[:lp4]) }.to raise_error(ArgumentError, /state/)
      expect { MB::Sound::FastFilter.four_pole(noise, 1, 0, [0.0] * 4, 0, 3.9, 0.375, 0.0, FP::MODES[:lp4]) }.to raise_error(ArgumentError, /rate/)
      expect { MB::Sound::FastFilter.four_pole(noise, 1, 0, [0.0] * 4, 48000, 3.9, 0.375, -1.0, FP::MODES[:lp4]) }.to raise_error(ArgumentError, /drive/)
      expect { MB::Sound::FastFilter.four_pole(noise, 1, 0, [0.0] * 4, 48000, 3.9, 0.375, 0.0, [1]) }.to raise_error(ArgumentError, /mix/)
    end

    it 'use the same tan and tanh approximations' do
      [0, 1e-6, 0.1, 0.5, 1, 1.5, 0.49 * Math::PI].each do |w|
        expect(MB::Sound::FastFilter.tan(w)).to eq(FP.tan(w))
        expect(FP.tan(w)).to be_within(4e-7 * Math.tan(w)).of(Math.tan(w))
      end
      [-4, -3, -1, -0.1, 0, 0.3, 1, 2.9, 3, 10].each do |x|
        expect(MB::Sound::FastFilter.tanh(x)).to eq(FP.tanh(x))
        expect(FP.tanh(x)).to be_within(0.025).of(Math.tanh(x))
      end
    end
  end

  describe '#z_polynomials' do
    it 'gives the response as polynomials in z^-1 in every mode, allocating nothing' do
      w = Numo::DFloat.logspace(Math.log10(20.0), Math.log10(23976.0), 128) * (2 * Math::PI / 48000)
      z = Numo::NMath.exp(Numo::DComplex.cast(w) * -1i)
      b = Array.new(5, 0.0)
      a = Array.new(5, 0.0)
      rng = Random.new(5)
      %i[lp4 lp2 bp2 bp4 hp2 hp4 diode].each do |mode|
        [false, true].each do |selfosc|
          [:musical, :hardware].each do |tuning|
            f = MB::Sound::Filter::FourPole.new(cutoff: 20 * 2**(rng.rand * 10), resonance: rng.rand, mode: mode, self_oscillate: selfosc, tuning: tuning, sample_rate: 48000)
            expect(f.z_polynomials(b, a)).to equal(b)
            h = b.reverse.inject(Numo::DComplex.zeros(128)) { |acc, c| acc * z + c } / a.reverse.inject(Numo::DComplex.zeros(128)) { |acc, c| acc * z + c }
            db = 20 * Numo::NMath.log10(h.abs.clip(1e-3, nil))
            ref = 20 * Numo::NMath.log10(f.response(w).abs.clip(1e-3, nil))
            expect((db - ref).abs.max).to be < 1e-3, "#{mode} self-oscillating #{selfosc} #{tuning}: #{(db - ref).abs.max}"
          end
        end
      end
      f = MB::Sound::Filter::FourPole.new(cutoff: 800, resonance: 0.4, mode: :diode, sample_rate: 48000)
      f.z_polynomials(b, a)
      before = GC.stat(:total_allocated_objects)
      100.times { |i| f.cutoff = 300.0 + i; f.z_polynomials(b, a) }
      expect(GC.stat(:total_allocated_objects) - before).to be <= 2
    end
  end

  describe 'response' do
    it 'is -6 dB at the cutoff with no resonance, 0 dB at DC, and 24 dB/octave above' do
      f = FP.new(cutoff: 1000, resonance: 0)
      db = measured_db(f)
      expect(db.(1)).to be_within(0.01).of(0)
      expect(db.(1000)).to be_within(0.05).of(-6.02)
      expect(db.(676)).to be_within(0.05).of(-3.01)

      db100 = measured_db(FP.new(cutoff: 100))
      expect(db100.(1600) - db100.(3200)).to be_within(0.5).of(24)
    end

    it 'is -12 dB at the cutoff with no resonance with tuning: :hardware' do
      db = measured_db(FP.new(cutoff: 1000, resonance: 0, tuning: :hardware))
      expect(db.(1)).to be_within(0.01).of(0)
      expect(db.(1000)).to be_within(0.05).of(-12.04)
      expect(db.(435)).to be_within(0.05).of(-3.01)
    end

    it 'matches the analytic linear response' do
      [[1000, 0], [300, 0.7], [5000, 1], [20000, 0.5]].each do |fc, r|
        f = FP.new(cutoff: fc, resonance: r)
        db = measured_db(f)
        [50, 200, fc * 0.8, fc, [fc * 1.3, 23000].min, 12000].each do |hz|
          hz = (hz * 65536 / 48000.0).round * 48000.0 / 65536 # the FFT bin's frequency
          expected = analytic_db(f, hz)
          expect(db.(hz)).to be_within(expected > -90 ? 0.01 : 1).of(expected) # float32 output noise
        end
      end
    end

    it 'keeps the cutoff frequency at high cutoffs (prewarped)' do
      f = FP.new(cutoff: 15000, resonance: 0)
      expect(measured_db(f).(15000)).to be_within(0.05).of(-6.02)
      f = FP.new(cutoff: 15000, resonance: 0, tuning: :hardware)
      expect(measured_db(f).(15000)).to be_within(0.05).of(-12.04)
    end

    it 'peaks near the cutoff with resonance, losing about 6 dB of bass at full resonance' do
      peaks = [0.5, 0.75, 0.9, 1.0].map { |r|
        f = FP.new(cutoff: 1000, resonance: r, resonance_curve: :linear)
        db = measured_db(f)
        [db.(1), (900..1010).map { |hz| db.(hz) }.max]
      }
      dc = peaks.map(&:first)
      peak = peaks.map(&:last)

      expect(dc.last).to be_within(0.1).of(-6.0)
      expect(peak).to eq(peak.sort)
      expect(peak.last - dc.last).to be_between(35, 40)
      expect(peak.first - dc.first).to be_between(5, 10)
    end

    it 'loses about 14 dB of bass at full resonance with compensation: 0' do
      expect(measured_db(FP.new(cutoff: 1000, resonance: 1, compensation: 0)).(1)).to be_within(0.1).of(20 * Math.log10(1 / 4.9))
    end

    it 'gives unity passbands for the other modes without resonance, 6 dB down (or the bandpasses peaking) at the cutoff' do
      expect(measured_db(FP.new(cutoff: 1000, mode: :lp2)).(1000)).to be_within(0.05).of(-6.02)
      expect(measured_db(FP.new(cutoff: 1000, mode: :bp2)).(1000)).to be_within(0.05).of(0)
      expect(measured_db(FP.new(cutoff: 1000, mode: :bp4)).(1000)).to be_within(0.05).of(0)
      expect(measured_db(FP.new(cutoff: 1000, mode: :hp2)).(20000)).to be_within(0.1).of(0)
      expect(measured_db(FP.new(cutoff: 1000, mode: :hp2)).(1000)).to be_within(0.05).of(-6.02)
      expect(measured_db(FP.new(cutoff: 1000, mode: :hp4)).(1000)).to be_within(0.05).of(-6.02)
      expect(measured_db(FP.new(cutoff: 1000, mode: :hp4, resonance: 0.9)).(20000)).to be_within(0.3).of(0)

      # The hardware tuning: the stages' frequency at the cutoff
      expect(measured_db(FP.new(cutoff: 1000, mode: :lp2, tuning: :hardware)).(1000)).to be_within(0.05).of(-6.02)
      expect(measured_db(FP.new(cutoff: 1000, mode: :bp2, tuning: :hardware)).(1000)).to be_within(0.05).of(0)
      expect(measured_db(FP.new(cutoff: 1000, mode: :hp4, tuning: :hardware)).(1000)).to be_within(0.05).of(-12.04)
    end
  end

  describe 'resonance curve' do
    # Peak gain over the passband (DC) from the analytic response.
    def peak_db(filter)
      w = Numo::DFloat.logspace(Math.log10(2 * Math::PI * 20 / 48000), Math.log10(2 * Math::PI * 8000 / 48000), 4000)
      20 * Math.log10(filter.response(w).abs.max / filter.response(0).abs)
    end

    it 'defaults to :db and keeps 0 and 1 at k 0 and k_max' do
      expect(FP.new.resonance_curve).to eq(:db)
      expect(FP.new(resonance: 0).loop_gain).to eq(0)
      expect(FP.new(resonance: 1).loop_gain).to eq(3.9)
      expect(FP.new(resonance: 1, self_oscillate: true).loop_gain).to eq(5.0)
      expect(FP.new(resonance: 0, self_oscillate: true).loop_gain).to eq(0)
      expect(FP.resonance_curve(-1)).to eq(0)
      expect(FP.resonance_curve(Float::NAN)).to eq(0)
      expect(FP.resonance_curve(2)).to eq(1)
    end

    it 'rises monotonically and matches the C curve' do
      r = (0..1000).map { |i| i / 1000.0 }
      ks = r.map { |v| FP.resonance_curve(v) }
      expect(ks).to eq(ks.sort)
      expect(ks.uniq.length).to eq(ks.length)
      r.each_slice(37) { |(v)| expect(MB::Sound::FastFilter.resonance_curve(v)).to eq(FP.resonance_curve(v)) }
      expect(FP.resonance_curve(0.999)).to be_within(1e-3).of(1)
    end

    it 'makes the gain at the cutoff linear in dB from -12 to +33.8 dB with the hardware tuning' do
      [0.1, 0.3, 0.5, 0.7, 0.9].each do |r|
        f = FP.new(cutoff: 1000, resonance: r, tuning: :hardware)
        at_cutoff = 20 * Math.log10(f.response(2 * Math::PI * 1000 / 48000).abs / f.response(0).abs)
        expect(at_cutoff).to be_within(0.01).of(-12.04 + r * (33.80 + 12.04))
      end
    end

    it 'makes the resonant peak rise roughly linearly in dB above resonance 0.2' do
      peaks = (2..10).map { |i| peak_db(FP.new(cutoff: 1000, resonance: i / 10.0)) }
      steps = peaks.each_cons(2).map { |a, b| b - a }
      expect(steps).to all(be_between(3.5, 5.2))
      expect(peaks.last).to be_within(0.5).of(36.9)
      expect(peak_db(FP.new(cutoff: 1000, resonance: 0.5))).to be_within(0.5).of(14.5)
      expect(peak_db(FP.new(cutoff: 1000, resonance: 0.5, resonance_curve: :linear))).to be_within(0.5).of(7.5)
    end

    it 'converts linear-curve resonances to dB-curve ones with the same loop gain' do
      [0, 0.1, 0.3, 0.5, 0.75, 0.9, 0.95, 0.999, 1].each do |lin|
        db = FP.db_resonance(lin)
        expect(FP.new(resonance: db).loop_gain).to be_within(1e-9).of(FP.new(resonance: lin, resonance_curve: :linear).loop_gain)
        expect(FP.linear_resonance(db)).to be_within(1e-9).of(lin)
      end
      expect(FP.db_resonance(0.5)).to be_within(0.005).of(0.332)
      expect(FP.db_resonance(0.75)).to be_within(0.005).of(0.508)
      expect(FP.db_resonance(-1)).to eq(0)
      expect(FP.db_resonance(2)).to eq(1)
    end

    it 'rejects unknown curves' do
      expect { FP.new(resonance_curve: :log) }.to raise_error(ArgumentError, /curve/)
    end
  end

  describe 'drive modes' do
    let(:sine) { Numo::SFloat.new(48000).seq.map { |i| Math.sin(2 * Math::PI * 110 * i / 48000) } }

    # Ratio of the energy above the fundamental's bin to the fundamental's
    # (in dB) for a 110 Hz sine through +filter+ (the last 0.5 s).
    def thd_db(filter, amp)
      out = Numo::DFloat.cast(filter.process(sine * amp))[24000..]
      hann = 0.5 - 0.5 * Numo::NMath.cos(Numo::DFloat.new(24000).seq * (2 * Math::PI / 24000))
      mag = Numo::Pocketfft.rfft(out * hann).abs
      f0 = 55 # 110 Hz in 2 Hz bins
      fund = mag[(f0 - 2)..(f0 + 2)].sum
      harm = (2..20).sum { |h| mag[(h * f0 - 2)..(h * f0 + 2)].sum }
      20 * Math.log10(harm / fund)
    end

    it 'defaults to :output, with drive 1 for :stages and :feedback' do
      expect(FP.new.drive_mode).to eq(:output)
      expect(FP.new(mode: :diode).drive_mode).to eq(:output)
      expect(FP.new.drive).to eq(0)
      expect(FP.new(drive_mode: :stages).drive).to eq(1)
      expect(FP.new(drive_mode: :feedback, clip: :hard).drive).to eq(1)
      expect(FP.new(drive_mode: :feedback, drive: 3).drive).to eq(3)
      # (:output and :bias need no saturation: linear until given a drive)
      expect(FP.new(drive_mode: :output).drive).to eq(0)
      expect(FP.new(drive_mode: :bias).drive).to eq(0)
      expect(FP.new(drive_mode: :output, self_oscillate: true).drive).to eq(1)
    end

    it 'rejects unknown modes and clips, and clip: without :feedback' do
      expect { FP.new(drive_mode: :tape) }.to raise_error(ArgumentError, /drive mode/)
      expect { FP.new(drive_mode: :feedback, clip: :diode) }.to raise_error(ArgumentError, /clip/)
      expect { FP.new(drive_mode: :stages, clip: :hard) }.to raise_error(ArgumentError, /clip/)
    end

    [:input, :stages, :feedback, :output, :bias].each do |mode|
      it "is linear for small signals with drive_mode: #{mode}" do
        lin = FP.new(cutoff: 800, resonance: 0.5).process(sine * 1e-3)
        out = FP.new(cutoff: 800, resonance: 0.5, drive_mode: mode).process(sine * 1e-3)
        # (:bias's 5 Hz DC blocker shifts a 110 Hz sine's phase by 0.045 rad)
        expect((out - lin).abs.max).to be < (mode == :bias ? 1e-3 * 0.05 : 1e-8)
      end

      it "adds harmonics to loud signals with drive_mode: #{mode}" do
        expect(thd_db(FP.new(cutoff: 150, resonance: 0.8, drive_mode: mode, drive: 3), 1)).to be > -40
        # (:bias's operating point sits on the curve, so even small signals
        # get a little second harmonic)
        expect(thd_db(FP.new(cutoff: 150, resonance: 0.8, drive_mode: mode, drive: 3), 1e-3)).to be < (mode == :bias ? -60 : -70)
      end
    end

    it 'keeps the passband clean with drive_mode: :feedback while the resonance clips' do
      # Below the cutoff the feedback signal y4 - c x is small, so a loud
      # bass passes nearly undistorted
      fb = thd_db(FP.new(cutoff: 4000, resonance: 0.3, drive_mode: :feedback, drive: 3), 1)
      input = thd_db(FP.new(cutoff: 4000, resonance: 0.3, drive_mode: :input, drive: 3), 1)
      expect(fb).to be < input - 20
    end

    [[:stages, :soft], [:feedback, :soft], [:feedback, :hard], [:output, :soft], [:bias, :soft]].each do |mode, clip|
      it "self-oscillates at a bounded level with drive_mode: #{mode}, clip: #{clip}" do
        f = FP.new(cutoff: 440, resonance: 1, self_oscillate: true, drive_mode: mode, clip: clip)
        out = f.process(Numo::SFloat.zeros(96000))
        tail = Numo::DFloat.cast(out[-48000..])
        expect(tail.abs.max).to be_between(0.05, 2.0)
        crossings = (1...tail.length).count { |i| tail[i - 1] < 0 && tail[i] >= 0 }
        expect(crossings).to be_within(20).of(440)
      end

      it "stays bounded with loud noise and extreme cutoffs with drive_mode: #{mode}, clip: #{clip}" do
        loud = MB::Sound.with_seed(5) { Numo::SFloat.cast(MB::Sound.noise.sample(24000)) * 10 }
        [1, 5000, 12000, 23500].each do |fc|
          [1, 3, 8].each do |drive|
            out = FP.new(cutoff: fc, resonance: 1, self_oscillate: true, drive_mode: mode, clip: clip, drive: drive).process(loud)
            expect(out.isfinite.all?).to eq(true)
            expect(out.abs.max).to be < 50
          end
        end
      end
    end

    # Listening round 2 heard "sudden" level and timbre changes in cutoff
    # sweeps; they were the resonant peak crossing single harmonics of a
    # 55 Hz saw (in the undriven reference too), not the filter.  This
    # checks that a smooth sweep gives no sample-level discontinuities.
    # (not :output: saturating after the ladder puts corners in the output
    # on purpose, the harmonics above the cutoff)
    [{}, { drive_mode: :input, drive: 3 }, { drive_mode: :stages, drive: 3 }, { drive_mode: :feedback, drive: 3 }, { drive_mode: :feedback, clip: :hard, drive: 3, mode: :lp2 },
     { drive_mode: :bias, drive: 3 }].each do |opts|
      it "has no discontinuities during a smooth cutoff sweep with #{opts}" do
        n = 96000
        x = Numo::SFloat.cast(Numo::NMath.sin(Numo::DFloat.new(n).seq * (2 * Math::PI * 110 / 48000)) * 0.5)
        fc = Numo::SFloat.cast(80.0 * 100.0**(Numo::DFloat.new(n).seq / n))
        y = Numo::DFloat.cast(FP.new(resonance: 0.9, **opts).dynamic_process(x, cutoff: fc, resonance: 0.9))
        d2 = (y[2..] - y[1...-1] * 2 + y[0...-2]).abs.max
        expect(d2 / y.abs.max).to be < 2 * (2 * Math::PI * 110 / 48000)**2
      end
    end

    it 'gives identical C and Ruby samples through the Ruby mirror in every mode' do
      input = Numo::SFloat.new(2000).rand(-3, 3)
      fc = Numo::SFloat.new(2000).seq(100, 10)
      [[:stages, :soft], [:feedback, :soft], [:feedback, :hard], [:output, :soft], [:bias, :soft]].each do |mode, clip|
        a = FP.new(cutoff: 500, resonance: 0.9, drive: 2, drive_mode: mode, clip: clip, self_oscillate: true)
        b = FP.new(cutoff: 500, resonance: 0.9, drive: 2, drive_mode: mode, clip: clip, self_oscillate: true)
        expect(a.dynamic_process(input, cutoff: fc, resonance: 0.9)).to eq(MB::Sound::Kernels.with(:ruby) { b.dynamic_process(input, cutoff: fc, resonance: 0.9) })
        expect(a.state).to eq(b.state)
      end
    end

    # The maintainer's second hardware test (2026-12-20): input drive
    # "squares off the audio and loses the harmonics" and "seemed to
    # decrease the cutoff" (the resonant peak collapses).  :output keeps
    # the resonance; :bias keeps a saw's even harmonics.
    describe ':output and :bias' do
      let(:saw) {
        Numo::SFloat.cast((Numo::DFloat.new(48000).seq * (110.0 / 48000) % 1.0) * 2 - 1) * 0.5
      }

      # Harmonic +h+ of 110 Hz in dB against the drive-0 fundamental +ref+
      # (the last 0.5 s, Hann windowed, 2 Hz bins).
      def harmonics(out)
        tail = Numo::DFloat.cast(out[24000..])
        hann = 0.5 - 0.5 * Numo::NMath.cos(Numo::DFloat.new(24000).seq * (2 * Math::PI / 24000))
        mag = Numo::Pocketfft.rfft(tail * hann).abs
        (1..12).map { |h| mag[h * 55] }
      end

      def rel_db(h, ref) = 20 * Math.log10(h / ref)

      [:lp4, :diode].each do |mode|
        it "keeps the resonant harmonic with drive_mode: :output where :input loses it (#{mode})" do
          ref = harmonics(FP.new(cutoff: 1200, resonance: 0.9, mode: mode).process(saw))
          out = harmonics(FP.new(cutoff: 1200, resonance: 0.9, mode: mode, drive: 8, drive_mode: :output).process(saw))
          input = harmonics(FP.new(cutoff: 1200, resonance: 0.9, mode: mode, drive: 8, drive_mode: :input).process(saw))
          expect(rel_db(out[10], ref[0])).to be > rel_db(ref[10], ref[0]) - 3
          expect(rel_db(input[10], ref[0])).to be < rel_db(ref[10], ref[0]) - 20
        end

        it "keeps a saw's second harmonic with drive_mode: :bias where :input squares it (#{mode})" do
          bias = harmonics(FP.new(cutoff: 1200, mode: mode, drive: 16, drive_mode: :bias).process(saw))
          input = harmonics(FP.new(cutoff: 1200, mode: mode, drive: 16, drive_mode: :input).process(saw))
          expect(rel_db(bias[1], bias[0])).to be > -12
          expect(rel_db(input[1], input[0])).to be < -20
        end

        it "blocks the DC that drive_mode: :bias rectifies (#{mode})" do
          [0.0, 0.9].each do |r|
            [2, 16].each do |d|
              out = Numo::DFloat.cast(FP.new(cutoff: 1200, resonance: r, mode: mode, drive: d, drive_mode: :bias).process(saw))[24000..]
              # (the mean over whole periods of 110 Hz: 24000 samples = 55 periods)
              rms = Math.sqrt((out**2).mean)
              expect(out.mean.abs / rms).to be < 10**(-50 / 20.0), "r #{r} drive #{d}: #{out.mean}"
            end
          end
        end
      end

      it 'settles the DC blocker on a reset value (no step from #reset)' do
        f = FP.new(cutoff: 1200, resonance: 0.5, drive_mode: :bias)
        f.reset(0.3)
        expect(f.state.length).to eq(6)
        out = f.process(Numo::SFloat.new(480).fill(0.3))
        expect(out.abs.max).to be < 1e-6
      end

      it 'starts :output from a reset value without a step' do
        f = FP.new(cutoff: 1200, resonance: 0.5, drive: 8, drive_mode: :output)
        f.reset(0.3)
        out = f.process(Numo::SFloat.new(480).fill(0.3))
        expect((out - out[-1]).abs.max).to be < 1e-6
      end

      # (he turns the drive up from 0: nothing may click there)
      [:lp4, :diode].each do |mode|
        it "is the linear filter bit for bit at drive 0 with :output, and leaves it without a step (#{mode})" do
          plain = FP.new(cutoff: 3000, resonance: 0.6, mode: mode, drive_mode: :input).process(saw)
          expect(FP.new(cutoff: 3000, resonance: 0.6, mode: mode).process(saw)).to eq(plain)
          expect((FP.new(cutoff: 3000, resonance: 0.6, mode: mode, drive: 1e-3).process(saw) - plain).abs.max).to be < 1e-3
        end

        it "oscillates as loud with :output as with :input (#{mode})" do
          [0.93, 1].each do |r|
            out, input = [:output, :input].map { |dm|
              f = FP.new(cutoff: 1000, resonance: r, mode: mode, self_oscillate: true, drive_mode: dm)
              f.process(Numo::SFloat.zeros(96000))
              f.process(Numo::SFloat.zeros(9600)).abs.max
            }
            expect(20 * Math.log10(out / input)).to be_within(0.2).of(0)
          end
        end

        # The maintainer, 2026-12-22, high keys at high drive on :input:
        # "aliasing noise ... is that avoidable?"
        it "keeps the aliases of a high note at high drive below the note with :output (#{mode})" do
          n = 65536
          bin = 5715 # (odd: every alias lands on its own bin; about C8)
          x = Numo::SFloat.cast(Numo::NMath.sin(Numo::DFloat.new(2 * n).seq * (2 * Math::PI * bin / n)) * 0.7)
          below = ->(dm) {
            y = Numo::DFloat.cast(FP.new(cutoff: 4800, resonance: 0.5, mode: mode, drive: 16, drive_mode: dm).process(x))[n..].dup
            power = Numo::Pocketfft.rfft(y).abs**2
            10 * Math.log10(power[1...bin].sum / power[bin])
          }
          expect(below.(:output)).to be < -45
          expect(below.(:input)).to be > -45
        end
      end

      it 'leaves the other drive modes\' state Arrays at five elements' do
        [:input, :stages, :feedback].each do |dm|
          f = FP.new(cutoff: 1200, drive: 2, drive_mode: dm)
          f.process(saw[0...100])
          expect(f.state.length).to eq(5)
        end
      end

      it 'rejects :stages on the diode ladder but takes :output and :bias' do
        expect { FP.new(mode: :diode, drive_mode: :stages) }.to raise_error(ArgumentError, /diode ladder/)
        expect(FP.new(mode: :diode, drive_mode: :output).drive_mode).to eq(:output)
        expect(FP.new(mode: :diode, drive_mode: :bias).drive_mode).to eq(:bias)
      end
    end

    # The maintainer's hardware test (2026-12-20): turning lp4's drive up
    # "gets quieter" (a 110 Hz saw at -6 dBFS through lp4(1200) fell from
    # -11.3 dB RMS at drive 0 to -24.9 at 16, the saturator's output capped
    # at 1 / drive).  The output makeup keeps it within about 1 dB.
    describe 'level (drive_makeup)' do
      let(:saw) {
        n = 48000
        Numo::SFloat.cast((Numo::DFloat.new(n).seq * (110.0 / 48000) % 1.0) * 2 - 1) * 0.5
      }

      def rms_db(out)
        tail = Numo::DFloat.cast(out[12000..])
        10 * Math.log10((tail**2).mean)
      end

      [[:lp4, :input], [:lp4, :stages], [:diode, :input], [:lp4, :output], [:lp4, :bias], [:diode, :output], [:diode, :bias]].each do |mode, drive_mode|
        # (:bias shares :input's makeup and dips about 1.2 dB at drive 3-4)
        tolerance = drive_mode == :bias ? 1.25 : 1.0
        it "keeps a -6 dBFS saw within #{tolerance} dB from drive 0 to 16 (#{mode}, :#{drive_mode})" do
          ref = rms_db(FP.new(cutoff: 1200, mode: mode).process(saw))
          [0.5, 1, 1.5, 2, 3, 4, 6, 8, 12, 16].each do |d|
            level = rms_db(FP.new(cutoff: 1200, mode: mode, drive: d, drive_mode: drive_mode).process(saw))
            expect(level).to be_within(tolerance).of(ref), "drive #{d}: #{level.round(2)} dB against #{ref.round(2)}"
          end
        end
      end

      it 'lets the level fall as 1 / drive with drive_makeup: false (the SQ-80 voice)' do
        ref = rms_db(FP.new(cutoff: 1200).process(saw))
        expect(rms_db(FP.new(cutoff: 1200, drive: 16, drive_makeup: false).process(saw))).to be < ref - 12
        expect(FP.new(drive: 16, drive_makeup: false)).not_to be_drive_makeup
        expect(FP.new.to_s).not_to include('falling')
        expect(FP.new(drive: 2, drive_makeup: false).to_s).to include('falling')
      end

      it 'changes no sample up to drive 1, nor with :feedback drive' do
        [[0.5, :input], [1, :input], [1, :stages], [4, :feedback], [16, :feedback]].each do |d, dm|
          a = FP.new(cutoff: 900, resonance: 0.7, drive: d, drive_mode: dm).process(saw)
          b = FP.new(cutoff: 900, resonance: 0.7, drive: d, drive_mode: dm, drive_makeup: false).process(saw)
          expect(a).to eq(b), "drive #{d} #{dm}"
        end
      end

      it 'has a makeup continuous at drive 1 (no step where it starts) and rising with drive' do
        expect(FP.drive_makeup(1.0)).to eq(1.0)
        expect(FP.drive_makeup(1.0 + 1e-9)).to be_within(1e-9).of(1.0)
        gains = [1, 1.5, 2, 4, 8, 16].map { |d| FP.drive_makeup(d) }
        expect(gains).to eq(gains.sort)
        expect(20 * Math.log10(FP.drive_makeup(16))).to be_within(0.05).of(13.67)
      end

      it 'gives identical C and Ruby samples with and without the makeup, live and fixed drives' do
        input = Numo::SFloat.new(4801).rand(-1.5, 1.5)
        fc = Numo::SFloat.new(4801).seq(100, 3)
        res = Numo::SFloat.new(4801).seq(0, 1.0 / 4800)
        live = Numo::SFloat.linspace(-0.5, 12, 4801)
        [0, 1].each do |falls|
          [3.0, live].each do |drive|
            [0, 1, 3, 4].each do |dm|
              s1 = [0.0] * 4
              s2 = [0.0] * 4
              c = MB::Sound::FastFilter.four_pole(input.dup, fc, res, s1, 48000, 3.9, 0.375, drive, FP::MODES[:lp4], 1, dm, 0, 1, falls)
              ruby = FP.process_ruby(input.dup, fc, res, s2, 48000, 3.9, 0.375, drive, FP::MODES[:lp4], 1, dm, 0, 1, falls)
              expect(c).to eq(ruby)
              expect(s1).to eq(s2)
            end
            [0, 3, 4].each do |dm|
              s3 = [0.0] * 4
              s4 = [0.0] * 4
              c = MB::Sound::FastFilter.diode_ladder(input.dup, fc, res, s3, 48000, 3.9, 0.375, drive, 1, dm, 0, 1, 7, falls)
              ruby = FP.diode_process_ruby(input.dup, fc, res, s4, 48000, 3.9, 0.375, drive, 1, dm, 0, 1, 7, falls)
              expect(c).to eq(ruby)
              expect(s3).to eq(s4)
            end
          end
        end
      end
    end
  end

  describe 'resonance' do
    def ring(filter, seconds)
      buf = Numo::SFloat.zeros((seconds * 48000).round)
      buf[0] = 1
      filter.process(buf)
    end

    it 'does not self-oscillate by default' do
      out = ring(FP.new(cutoff: 1000, resonance: 1), 2)
      expect(out[-4800..].abs.max).to be < 1e-6
    end

    it 'does not self-oscillate with drive' do
      out = ring(FP.new(cutoff: 1000, resonance: 1, drive: 4), 2)
      expect(out[-4800..].abs.max).to be < 1e-6
    end

    it 'oscillates near the cutoff with self_oscillate: true, at a bounded level' do
      f = FP.new(cutoff: 440, resonance: 1, self_oscillate: true)
      expect(f.drive).to eq(1.0)
      expect(f).to be_self_oscillate
      out = ring(f, 2)
      tail = Numo::DFloat.cast(out[-48000..])
      expect(tail.abs.max).to be_between(0.05, 1.0)

      crossings = (1...tail.length).count { |i| tail[i - 1] < 0 && tail[i] >= 0 }
      expect(crossings).to be_within(10).of(440)
    end

    it 'starts oscillating from silence with self_oscillate: true' do
      f = FP.new(cutoff: 1000, resonance: 1, self_oscillate: true)
      out = f.process(Numo::SFloat.zeros(24000))
      expect(out[-4800..].abs.max).to be > 0.1
      expect(f.process(Numo::SFloat.zeros(24000)).abs.max).to be < 0.3
    end

    it 'does not oscillate with self_oscillate: true below the threshold' do
      out = ring(FP.new(cutoff: 440, resonance: 0.6, self_oscillate: true), 2)
      expect(out[-4800..].abs.max).to be < 1e-4
      out = ring(FP.new(cutoff: 440, resonance: 0.8, self_oscillate: true, resonance_curve: :linear), 2)
      expect(out[-4800..].abs.max).to be < 1e-4
    end

    it 'starts oscillating above resonance 0.9 with either curve' do
      [:db, :linear].each do |curve|
        f = FP.new(resonance: 0.9, self_oscillate: true, resonance_curve: curve)
        expect(f.loop_gain).to eq(4)
        expect(f.loop_gain(0.89)).to be < 4
        expect(f.loop_gain(0.91)).to be > 4
        expect(f.loop_gain(0.95)).to be_within(1e-12).of(4.25)
      end
    end

    it 'gives the self-oscillation curve continuous, rising loop gains, matching C' do
      r = Numo::DFloat.linspace(0, 1, 1001).to_a
      [true, false].each do |db|
        ks = r.map { |v| FP.self_oscillate_gain(v, db) }
        expect(ks.each_cons(2).all? { |a, b| b > a }).to eq(true)
        expect(ks.each_cons(2).map { |a, b| b - a }.max).to be < 0.03
        r.each_slice(13) { |(v)| expect(MB::Sound::FastFilter.self_osc_gain(v, db, 5.0)).to eq(FP.self_oscillate_gain(v, db)) }
        # The dB side is the normal dB curve compressed into 0..0.9, at k 4
        expect(FP.self_oscillate_gain(0.45, db)).to eq(db ? FP.resonance_curve(0.5) * 4 : 2.0)
      end
    end

    it 'grows the oscillation level steadily above the onset' do
      levels = [0.89, 0.925, 0.95, 0.975, 1.0].map { |r|
        f = FP.new(cutoff: 1000, resonance: r, self_oscillate: true)
        f.process(Numo::SFloat.zeros(96000))
        f.process(Numo::SFloat.zeros(9600)).abs.max
      }
      expect(levels[0]).to be < 0.01
      expect(levels.each_cons(2).all? { |a, b| b > a }).to eq(true)
      expect(levels[1]).to be_between(0.02, 0.08)
      expect(levels[-1]).to be_between(0.18, 0.26)
    end
  end

  describe 'stability' do
    let(:loud) { MB::Sound.with_seed(5) { Numo::SFloat.cast(MB::Sound.noise.sample(48000)) * 10 } }

    [
      { cutoff: 1, resonance: 1 },
      { cutoff: 0.001, resonance: 1 },
      { cutoff: 23990, resonance: 1 },
      { cutoff: 1e9, resonance: 1 },
      { cutoff: 1000, resonance: 1, drive: 8 },
      { cutoff: 23000, resonance: 1, self_oscillate: true },
      { cutoff: 1, resonance: 1, self_oscillate: true },
    ].each do |opts|
      it "stays bounded with #{opts}" do
        out = FP.new(**opts).process(loud)
        expect(out.isfinite.all?).to eq(true)
        expect(out.abs.max).to be < 200
      end
    end

    it 'stays bounded with the cutoff jumping between extremes every sample' do
      # Pumping the cutoff at Nyquist amplifies (about 50x for noise at full
      # resonance), but the output doesn't grow over time.
      f = FP.new(resonance: 1)
      fc = Numo::SFloat.new(loud.length).seq.map { |i| i.to_i.even? ? 1 : 24000 }
      peaks = Array.new(5) {
        out = f.dynamic_process(loud, cutoff: fc, resonance: 1)
        expect(out.isfinite.all?).to eq(true)
        out.abs.max
      }
      expect(peaks.last).to be <= peaks.first * 1.01
    end
  end

  describe '#reset' do
    it 'sets the steady state for a constant input' do
      f = FP.new(cutoff: 300, resonance: 0.8)
      f.reset(0.5)
      out = f.process(Numo::SFloat.ones(100) * 0.5)
      k = FP.resonance_curve(0.8) * 3.9
      expected = 0.5 * (1 + 0.375 * k) / (1 + k)
      expect(out.to_a).to all(be_within(1e-6).of(expected))
    end
  end

  describe '#sample_rate=' do
    it 'keeps the cutoff in Hz' do
      f = FP.new(cutoff: 1000, sample_rate: 48000)
      f.sample_rate = 96000
      imp = Numo::SFloat.zeros(65536)
      imp[0] = 1
      mag = Numo::Pocketfft.rfft(Numo::DFloat.cast(f.process(imp))).abs
      expect(20 * Math.log10(mag[(1000 * 65536 / 96000.0).round])).to be_within(0.1).of(-6.02)
    end
  end

  it 'rejects unknown modes and bad drives' do
    expect { FP.new(mode: :notch) }.to raise_error(ArgumentError, /mode/)
    expect { FP.new(drive: -1) }.to raise_error(ArgumentError, /Drive/)
  end

  describe '#dynamic_process with Ruby kernels' do
    it 'matches #dynamic_process' do
      a = FP.new(cutoff: 500, resonance: 0.7, drive: 2)
      b = FP.new(cutoff: 500, resonance: 0.7, drive: 2)
      input = Numo::SFloat.new(1000).rand(-1, 1)
      fc = Numo::SFloat.new(1000).seq(100, 10)
      expect(a.dynamic_process(input, cutoff: fc, resonance: 0.7)).to eq(MB::Sound::Kernels.with(:ruby) { b.dynamic_process(input, cutoff: fc, resonance: 0.7) })
      expect(a.state).to eq(b.state)
      expect(a.cutoff).to eq(fc[-1])
    end
  end
end
