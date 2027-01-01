require 'numo/pocketfft'

RSpec.describe(MB::Sound::Filter::Cookbook, :aggregate_failures) do
  context 'when wrapped in MB::Sound::Filter::SampleWrapper' do
    it 'uses changing values and stops when inputs stop' do
      f = 500.hz.lowpass

      wrapper = MB::Sound::Filter::SampleWrapper.new(
        f,
        500.hz.at(1),
        inputs: {
          cutoff: 1.hz.square.at(20000..500).until(1),
          quality: 4
        }
      )

      # Verify types within the wrapper
      expect(wrapper.sources[:cutoff].original_source.source.original_source).to be_a(MB::Sound::Tone)
      expect(wrapper.sources[:quality]).to be_a(MB::Sound::GraphNode::Constant)

      # Verify alternating cutoff frequencies
      expect(wrapper.sample(5000)).to be_a(Numo::SFloat)
      expect(wrapper.sample(500).abs.max.round(3)).to eq(4)

      expect(wrapper.sample(20000)).to be_a(Numo::SFloat)
      expect(wrapper.sample(500).abs.max.round(3)).to eq(1)

      # Verify end-of-stream behavior
      expect(wrapper.sample(22000)).to be_a(Numo::SFloat)
      expect(wrapper.sample(100)).to eq(nil)
    end

    it 'accepts numbers for #dynamic_process parameters' do
      f = MB::Sound::Filter::Cookbook.new(:lowpass, 48000, 1000, quality: 1)
      out = f.dynamic_process(Numo::SFloat.ones(100), cutoff: 500, quality: 2.0)
      expect(out.isfinite.all?).to eq(true)
      expect(f.center_frequency).to eq(500)
    end

    it 'can use an narray to control filter parameters' do
      f = 20000.hz.lowpass
      cutoff = 1.hz.lfo.square.at(20000..500).sample(48000) # an LFO keeps exact edges (a band-limited square starts at its midpoint)
      wrapper = MB::Sound::Filter::SampleWrapper.new(
        f,
        500.hz.at(1),
        inputs: {
          cutoff: cutoff,
          quality: 4,
        }
      )

      # Verify types within the wrapper
      expect(wrapper.sources[:cutoff]).to be_a(MB::Sound::ArrayInput)
      expect(wrapper.sources[:quality]).to be_a(MB::Sound::GraphNode::Constant)

      # Verify cutoff array generation
      expect(cutoff[0].round(3)).to eq(500)
      expect(cutoff[25000].round(3)).to eq(20000)

      # Verify alternating cutoff frequencies
      expect(wrapper.sample(5000)).to be_a(Numo::SFloat)
      expect(wrapper.sample(500).abs.max.round(3)).to eq(4)

      expect(wrapper.sample(20000)).to be_a(Numo::SFloat)
      result = wrapper.sample(500)
      expect(result.abs.max.round(3)).to eq(1)

      # Verify end-of-stream behavior
      expect(wrapper.sample(22000)).to be_a(Numo::SFloat)
      expect(wrapper.sample(100)).to eq(nil)
    end

    it 'truncates to the shortest input length' do
      a1 = MB::Sound::ArrayInput.new(data: Numo::SFloat[1,2,3,4])
      a2 = MB::Sound::ArrayInput.new(data: Numo::SFloat[1,2,3,4,5])
      a3 = MB::Sound::ArrayInput.new(data: Numo::SFloat[1,2,3,4,5,6,7])

      f = a1.dup.filter(:lowpass, cutoff: a2.dup, quality: a3.dup)
      expect(f.sample(7).length).to eq(4)

      f = a2.dup.filter(:lowpass, cutoff: a1.dup, quality: a3.dup)
      expect(f.sample(7).length).to eq(4)

      f = a3.dup.filter(:lowpass, cutoff: a2.dup, quality: a1.dup)
      expect(f.sample(7).length).to eq(4)
    end

    it 'sets units on created constants' do
      f = 1510.hz.lowpass
      wrap = MB::Sound::Filter::Cookbook::SampleWrapper.new(
        f,
        0.constant,
        inputs: {
          cutoff: 1510,
          quality: 0.70711,
        }
      )

      expect(wrap.sources[:quality].value_string).to eq('0.7071 Q')
      expect(wrap.sources[:cutoff].value_string).to eq('1.5100kHz')
      expect(wrap.sources[:cutoff].range).to eq(0..23520)
    end

    describe '#at_rate' do
      it 'can change sample rate on the fly' do
        a = 50.hz.square
        b = 0.2.hz.triangle.lfo.at(100..500)
        c = 0.33.hz.triangle.lfo.at(1..5)
        d = a.filter(:lowpass, cutoff: b, quality: c)

        d.at_rate(12345)
        expect(a.sample_rate).to eq(12345)
        expect(b.sample_rate).to eq(12345)
        expect(c.sample_rate).to eq(12345)
        expect(d.sample_rate).to eq(12345)
      end
    end
  end

  context 'lowpass' do
    it 'produces the right coefficients for 25Hz/48kHz/Q0.707' do
      coeff_25 = [
        0.0000026711181320911584,
        0.000005342236264182317,
        0.0000026711181320911584,
        -1.9953719609930045,
        0.9953826454655329
      ]

      result = MB::Sound::Filter::Cookbook.new(:lowpass, 48000, 25, quality: 0.7071)

      ratios = result.coefficients.zip(coeff_25).map { |a, b| (a / b).round(6) }

      expect(ratios).to eq([1] * 5)
    end

    it 'produces the right coefficients for 2kHz/48kHz/Q0.707' do
      coeff_2k = [
        0.014401418980573148,
        0.028802837961146296,
        0.014401418980573148,
        -1.6329907391512004,
        0.690596415073493
      ]

      result = MB::Sound::Filter::Cookbook.new(:lowpass, 48000, 2000, quality: 0.7071)

      ratios = result.coefficients.zip(coeff_2k).map { |a, b| (a / b).round(6) }

      expect(ratios).to eq([1] * 5)
    end

    it 'produces the right coefficients for 3620/27015/Q1' do
      coeff = [
        0.12162918590236202,
        0.24325837180472404,
        0.12162918590236202,
        -0.9701795381442064,
        0.4566962817536547
      ]

      result = MB::Sound::Filter::Cookbook.new(:lowpass, 27015, 3620, quality: 1)

      ratios = result.coefficients.zip(coeff).map { |a, b| (a / b).round(6) }

      expect(ratios).to eq([1] * 5)
    end

    it 'produces the right poles and zeros for 2400/48000/Q0.707' do
      poles = [
        0.781+0.179i,
        0.781-0.179i
      ]
      zeros = [
        -1,
        -1
      ]

      fpz = MB::Sound::Filter::Cookbook.new(:lowpass, 48000, 2400, quality: 0.5 ** 0.5).polezero

      expect(fpz[:poles].map { |v| MB::M.sigfigs(v, 3) }).to eq(poles)
      expect(fpz[:zeros].map { |v| MB::M.sigfigs(v, 3) }).to eq(zeros)
    end
  end

  context 'highpass' do
    it 'produces the expected transfer function for 5k/48k/Q.707' do
      biquad = MB::Sound::Filter::Biquad.new(
        0.6268434626266253,
        -1.2536869252532505,
        0.6268434626266253,
        -1.10922559150289,
        0.3981482590036111,
        sample_rate: 48000
      )

      cookbook = MB::Sound::Filter::Cookbook.new(:highpass, 48000, 5000, quality: 0.7071)

      freqs = Numo::DComplex.logspace(Math.log2(20), Math.log2(20000), 10, 2)

      cb_resp = freqs.map { |f|
        cookbook.response(f.abs)
      }

      bq_resp = freqs.map { |f|
        biquad.response(f.abs)
      }

      magratio = cb_resp.abs / bq_resp.abs
      phaseratio = cb_resp.arg / bq_resp.arg

      expect((magratio - 1.0).abs.max).to be <= 0.00001
      expect((phaseratio - 1.0).abs.max).to be <= 0.00001
    end

    it 'produces the right coefficients for 5k/48k/Q.707' do
      coeff = [
        0.6268434626266253,
        -1.2536869252532505,
        0.6268434626266253,
        -1.10922559150289,
        0.3981482590036111
      ]

      result = MB::Sound::Filter::Cookbook.new(:highpass, 48000, 5000, quality: 0.7071)

      ratios = result.coefficients.zip(coeff).map { |a, b| (a / b).round(6) }

      expect(ratios).to eq([1] * 5)
    end
  end

  context 'bandpass' do
    it 'produces the right coefficients for 5k/48k/Q50' do
      coeff = [
        0.006050779478467919,
        0,
        -0.006050779478467919,
        -1.577105868361254,
        0.9878984410430642
      ]

      result = MB::Sound::Filter::Cookbook.new(:bandpass, 48000, 5000, quality: 50)

      ratios = result.coefficients.zip(coeff).map { |a, b| a == b ? 1 : (a / b).round(6) }

      expect(ratios).to eq([1] * 5)
    end

    it 'can apply a gain factor to the zeros' do
      coeff = [
        5 * 0.006050779478467919,
        0,
        5 * -0.006050779478467919,
        -1.577105868361254,
        0.9878984410430642
      ]

      result = MB::Sound::Filter::Cookbook.new(:bandpass, 48000, 5000, quality: 50, db_gain: 5.to_db)
      expect(result.coefficients).to all_be_within(6).sigfigs.of_array(coeff)
    end
  end

  context 'bandpass_skirt' do
    it 'has the constant 0 dB peak bandpass zeros times the quality' do
      peak = MB::Sound::Filter::Cookbook.new(:bandpass, 48000, 5000, quality: 50)
      skirt = MB::Sound::Filter::Cookbook.new(:bandpass_skirt, 48000, 5000, quality: 50)
      expect(skirt.coefficients).to all_be_within(10).sigfigs.of_array(peak.coefficients.each_with_index.map { |c, i| i < 3 ? c * 50 : c })
      expect(skirt.response(2 * Math::PI * 5000 / 48000).abs).to be_within(1e-9).of(50)
    end

    it 'gives the same coefficients in C and Ruby, with gain' do
      f = MB::Sound::Filter::Cookbook.new(:bandpass_skirt, 48000, 1234, quality: 3, db_gain: -4)
      c = f.coefficients
      f.set_parameters_ruby(:bandpass_skirt, 48000, 1234, quality: 3, db_gain: -4)
      expect(f.coefficients).to all_be_within(14).sigfigs.of_array(c)
    end
  end

  context 'notch' do
    it 'produces the right coefficients for 5k/48k/Q2' do
      coeff = [
        0.867912141171591,
        -1.3771219925555995,
        0.867912141171591,
        -1.3771219925555995,
        0.735824282343182
      ]

      result = MB::Sound::Filter::Cookbook.new(:notch, 48000, 5000, quality: 2)

      ratios = result.coefficients.zip(coeff).map { |a, b| a == b ? 1 : (a / b).round(6) }

      expect(ratios).to eq([1] * 5)
    end
  end

  context 'peak' do
    # Note: using cookbook definition of Q, so other generators may need to
    # enter Q * sqrt(gain), or 7.06268772311 in this case.
    it 'produces the right coefficients for 5k/48k/Q5/G6' do
      coeff = [
        1.0411206516017641,
        -1.5211496795535877,
        0.8762465570560869,
        -1.5211496795535877,
        0.9173672086578509
      ]

      result = MB::Sound::Filter::Cookbook.new(:peak, 48000, 5000, db_gain: 6, quality: 5)

      ratios = result.coefficients.zip(coeff).map { |a, b| a == b ? 1 : (a / b).round(6) }

      expect(ratios).to eq([1] * 5)
    end

    it 'produces the expected transfer function for 5k/48k/Q5/G6' do
      biquad = MB::Sound::Filter::Biquad.new(
        1.0411206516017641,
        -1.5211496795535877,
        0.8762465570560869,
        -1.5211496795535877,
        0.9173672086578509,
        sample_rate: 48000
      )

      cookbook = MB::Sound::Filter::Cookbook.new(:peak, 48000, 5000, db_gain: 6, quality: 5)

      freqs = Numo::DComplex.logspace(Math.log2(20), Math.log2(20000), 10, 2)

      cb_resp = freqs.map { |f|
        cookbook.response(f.abs)
      }

      bq_resp = freqs.map { |f|
        biquad.response(f.abs)
      }

      magratio = cb_resp.abs / bq_resp.abs
      phaseratio = cb_resp.arg / bq_resp.arg

      expect((magratio - 1.0).abs.max).to be <= 0.00001
      expect((phaseratio - 1.0).abs.max).to be <= 0.00001
    end
  end

  context 'lowshelf' do
    # Note: the cookbook uses shelf midpoint rather than approx 3dB point, so I
    # used 6.02dB and 1038.50712Hz in an online calculator to match 1234Hz here
    # Approximate ratio is 1.18788735818 lower for this particular low shelf.
    #
    # Used bin/find_biquad.rb plus a bit of manual tweaking to find the value
    it 'produces the expected transfer function for 1234/43210/Q.7/G6' do
      biquad = MB::Sound::Filter::Biquad.new(
        1.0449630797853982,
        -1.7768488823989634,
        0.7730275257848368,
        -1.78713360277755,
        0.8077058851916483,
        sample_rate: 43210
      )

      cookbook = MB::Sound::Filter::Cookbook.new(:lowshelf, 43210, 1234, db_gain: 6.02, quality: 0.7071)

      freqs = Numo::DComplex.logspace(Math.log2(20), Math.log2(20000), 10, 2)

      cb_resp = freqs.map { |f|
        cookbook.response(f.abs)
      }

      bq_resp = freqs.map { |f|
        biquad.response(f.abs)
      }

      magratio = cb_resp.abs / bq_resp.abs
      phaseratio = cb_resp.arg / bq_resp.arg

      expect(MB::M.round(cookbook.coefficients, 5)).to eq(MB::M.round(biquad.coefficients, 5))

      expect((magratio - 1.0).abs.max).to be <= 0.000015
      expect((phaseratio - 1.0).abs.max).to be <= 0.000015
    end

    it 'produces the right coefficients for 1234/43210/G6' do
      coeff = [
        1.0449630797853982,
        -1.7768488823989634,
        0.7730275257848368,
        -1.78713360277755,
        0.8077058851916483
      ]

      result = MB::Sound::Filter::Cookbook.new(:lowshelf, 43210, 1234, db_gain: 6.02, quality: 0.7071)

      ratios = result.coefficients.zip(coeff).map { |a, b| a == b ? 1 : (a / b).round(5) } # using weaker rounding due to frequency offset

      expect(ratios).to eq([1] * 5)
    end

    [-6.02, 0, 6.02].each do |gain|
      context "with #{gain}dB gain" do
        it 'has the right frequency response when processing noise' do
          filter = MB::Sound::Filter::Cookbook.new(:lowshelf, 48000, 1234, db_gain: gain, quality: 0.7071)

          # Each fft bin should be 1hz
          noise = Numo::SFloat.new(48000).rand(-1, 1)
          before = Numo::Pocketfft.rfft(noise)
          below_before = before[10..200].abs.sum
          above_before = before[10000..20000].abs.sum

          filter.reset(noise[0])
          result = filter.process(noise)
          after = Numo::Pocketfft.rfft(result)
          below_after = after[10..200].abs.sum
          above_after = after[10000..20000].abs.sum

          below_db = (below_after / below_before).to_db
          above_db = (above_after / above_before).to_db

          # Within 0.1dB
          expect((below_db - gain).abs).to be <= 0.1
          expect((above_db).abs).to be <= 0.1
        end
      end
    end
  end

  context 'highshelf' do
    # Note: the cookbook uses shelf midpoint rather than approx 3dB point, so I
    # used 6.02dB and 1465.853Hz in an online calculator to match 1234Hz here.
    # Approximate ratio is 1.18788735818 higher for this particular high shelf.
    #
    # Used bin/find_biquad.rb plus a bit of manual tweaking to find the value
    it 'produces the expected transfer function for 1234/43210/Q.7/G6' do
      biquad = MB::Sound::Filter::Biquad.new(
        1.9138104220953347,
        -3.420231952756624,
        1.545793526548647,
        -1.7003917748937079,
        0.7397637707810658,
        sample_rate: 43210
      )

      cookbook = MB::Sound::Filter::Cookbook.new(:highshelf, 43210, 1234, db_gain: 6.02, quality: 0.7071)

      freqs = Numo::DComplex.logspace(Math.log2(20), Math.log2(20000), 10, 2)

      cb_resp = freqs.map { |f|
        cookbook.response(f.abs)
      }

      bq_resp = freqs.map { |f|
        biquad.response(f.abs)
      }

      magratio = cb_resp.abs / bq_resp.abs
      phaseratio = cb_resp.arg / bq_resp.arg

      expect((magratio - 1.0).abs.max).to be <= 0.00005
      expect((phaseratio - 1.0).abs.max).to be <= 0.0001 # relaxed constraint due to frequency offset
    end

    it 'produces the right coefficients for 1234/43210/Q.7/G6' do
      coeff = [
        1.9138104220953347,
        -3.420231952756624,
        1.545793526548647,
        -1.7003917748937079,
        0.7397637707810658
      ]

      result = MB::Sound::Filter::Cookbook.new(:highshelf, 43210, 1234, db_gain: 6.02, quality: 0.7071)

      ratios = result.coefficients.zip(coeff).map { |a, b| a == b ? 1 : (a / b).round(5) } # using weaker rounding due to frequency offset

      expect(ratios).to eq([1] * 5)
    end
  end

  context 'allpass' do
    it 'produces a gain of 1 for 1234/43210/Q.7' do
      cookbook = MB::Sound::Filter::Cookbook.new(:allpass, 43210, 1234, quality: 0.7071)
      freqs = Numo::DComplex.logspace(Math.log2(20), Math.log2(20000), 10, 2)
      cb_resp = freqs.map { |f| cookbook.response(f.abs) }
      expect((cb_resp.abs - 1.0).abs.max).to be <= 0.00001
    end

    it 'produces a phase discontinuity around center frequency' do
      cookbook = MB::Sound::Filter::Cookbook.new(:allpass, 43210, 1234, quality: 0.7071)
      below = cookbook.response(1233)
      above = cookbook.response(1235)
      expect(below.arg.positive?).not_to eq(above.arg.positive?)
    end
  end

  # (the maintainer, 2027-01-01, a plot of filters: turned down from 23.9 kHz, a
  # lowpass had a resonance that nobody gave it)
  describe 'a filter whose other settings change' do
    made = {
      lowpass: { quality: 0.5 ** 0.5 }, highpass: { quality: 3 }, bandpass: { bandwidth_oct: 1.5 }, notch: { bandwidth_oct: 0.5 },
      peak: { bandwidth_oct: 1, db_gain: 6 }, lowshelf: { shelf_slope: 0.8, db_gain: 6 }, highshelf: { quality: 0.9, db_gain: -6 }
    }

    def expect_as_made(f, type, hz, rate: 48_000, **settings)
      expected = MB::Sound::Filter::Cookbook.new(type, rate, hz, **settings)
      expect(Numo::DFloat.cast(f.coefficients)).to all_be_within(1e-12).of_array(Numo::DFloat.cast(expected.coefficients))
      %i[quality bandwidth_oct shelf_slope].each { |n| expect(f.public_send(n)).to(be_within(1e-9).of(settings[n]), n.to_s) if settings[n] }
    end

    made.each do |type, settings|
      it "stays as it was asked for: #{type}, #{settings.keys.first}" do
        f = MB::Sound::Filter::Cookbook.new(type, 48_000, 23_400, **settings)
        [4000, 400, 401, 9000].each { |hz|
          f.center_frequency = hz
          expect_as_made(f, type, hz, **settings)
        }
        f.sample_rate = 96_000
        f.center_frequency = 1000
        expect_as_made(f, type, 1000, rate: 96_000, **settings)

        if settings[:db_gain]
          # (a shelf made with a slope has that slope's quality at every gain)
          kept = settings[:shelf_slope] ? { quality: f.quality } : settings.except(:db_gain)
          [-9, 3].each { |db| f.gain = 10.0 ** (db / 20.0) }
          f.center_frequency = 5000
          expect_as_made(f, type, 5000, rate: 96_000, **kept, db_gain: 3)
        end
      end
    end

    it 'takes any gain on a steep shelf' do
      f = MB::Sound::Filter::Cookbook.new(:lowshelf, 48_000, 200, shelf_slope: 2, db_gain: 3)
      [24, -40].each { |db| f.gain = 10.0 ** (db / 20.0) }
      expect(f.coefficients.all?(&:finite?)).to eq(true)
    end

    it 'takes a quality, bandwidth, or slope that it has worked out already as given' do
      f = MB::Sound::Filter::Cookbook.new(:peak, 48_000, 1000, bandwidth_oct: 1, db_gain: 6)
      f.quality = q = f.quality.round(4)
      f.center_frequency = 10_000
      expect_as_made(f, :peak, 10_000, quality: q, db_gain: 6)
      f.bandwidth_oct = w = f.bandwidth_oct.round(4)
      f.center_frequency = 1000
      expect_as_made(f, :peak, 1000, bandwidth_oct: w, db_gain: 6)
    end

    it 'keeps what it was given through cutoffs and qualities per sample, in C and Ruby alike' do
      [{ bandwidth_oct: 1 }, { shelf_slope: 0.8 }, { quality: 2 }].each do |given|
        c, ruby = %i[dynamic_process_c dynamic_process_ruby].map { |m|
          f = MB::Sound::Filter::Cookbook.new(given[:shelf_slope] ? :lowshelf : :peak, 48_000, 1000, **given, db_gain: 6)
          f.public_send(m, Numo::SFloat.ones(8), cutoff: Numo::SFloat.new(8).fill(9000), quality: Numo::SFloat.new(8).fill(8))
          f.center_frequency = 500
          f.gain = 0.1
          f
        }
        expect(Numo::DFloat.cast(ruby.coefficients)).to all_be_within(1e-9).of_array(Numo::DFloat.cast(c.coefficients))
        expect(c.quality).to be_within(1e-6).of(given[:bandwidth_oct] ? MB::Sound::Filter::Cookbook.new(:peak, 48_000, 500, **given, db_gain: 6).quality : 8)
      end
    end

    it 'keeps its quality from type to type, and takes what it was given last' do
      f = 23_900.hz.lowpass(quality: 0.5 ** 0.5)
      f.center_frequency = 400
      f.filter_type = :highpass
      f.center_frequency = 800
      expect_as_made(f, :highpass, 800, quality: 0.5 ** 0.5)
      f.bandwidth_oct = 2
      f.center_frequency = 8000
      expect_as_made(f, :highpass, 8000, bandwidth_oct: 2)
      f.quality = 5
      f.center_frequency = 80
      expect_as_made(f, :highpass, 80, quality: 5)
    end
  end

  describe '#omega' do
    it 'returns the angular frequency of the filter' do
      f = MB::Sound::Filter::Cookbook.new(:lowpass, 48000, 1200, quality: 0.7)
      expect(f.omega&.round(6)).to eq((1200 * Math::PI / 24000.0).round(6))
    end
  end

  shared_examples_for '#dynamic_process' do |process_method|
    it 'can sweep cutoff and quality' do
      filter = 100.hz.lowpass(quality: 0.7)
      samples = 1000.hz.at(1).sample(48000)
      cutoff = Numo::SFloat.linspace(100, 3100, 48000)
      quality = Numo::SFloat.linspace(5, 1, 48000)

      result = filter.send(process_method, samples, cutoff: cutoff, quality: quality)

      # Ensure samples were not modified in place
      expect(result.__id__).not_to eq(samples.__id__)
      expect(result).not_to eq(samples)
      expect(samples.abs.max.round(1)).to eq(1)

      # Large loss due to cutoff near 100Hz
      early = result[0...500]
      expect(early.abs.max).to be < 0.1

      # Some positive gain due to Q factor and cutoff near oscillator frequency
      mid = result[23500...24500]
      expect(mid.abs.max).to be > 1

      # Roughly unity gain at the end due to cutoff above oscillator frequency
      late = result[47000...48000]
      expect(late.abs.max).to be_between(0.7, 1.1)
    end

    it 'can process samples in place' do
      filter = 100.hz.lowpass(quality: 0.7)
      samples = 1000.hz.at(1).sample(48000)
      cutoff = Numo::SFloat.linspace(100, 3100, 48000)
      quality = Numo::SFloat.linspace(5, 1, 48000)

      result = filter.send(process_method, samples.inplace!, cutoff: cutoff, quality: quality)

      # Ensure the samples were modified in place
      expect(result.__id__).to eq(samples.__id__)
      expect(samples).to eq(result)
      expect(samples.abs.max.round(1)).to be > 1

      # Large loss due to cutoff near 100Hz
      early = result[0...500]
      expect(early.abs.max).to be < 0.1

      # Some positive gain due to Q factor and cutoff near oscillator frequency
      mid = result[23500...24500]
      expect(mid.abs.max).to be > 1

      # Roughly unity gain at the end due to cutoff above oscillator frequency
      late = result[47000...48000]
      expect(late.abs.max).to be_between(0.7, 1.1)
    end

    it 'can work with NArray views' do
      filter = 100.hz.lowpass

      samp_whole = 1000.hz.at(1).sample(96000)
      samp_orig = samp_whole.dup
      samples = samp_whole[48000..-1]
      cutoff = Numo::SFloat.linspace(100, 3100, 96000)[48000..-1]
      quality = Numo::SFloat.linspace(5, 1, 96000)[48000..-1]

      result = filter.send(process_method, samples.inplace!, cutoff: cutoff, quality: quality)

      expect(result.__id__).to eq(samples.__id__)
      expect(samples.abs.max.round(1)).to be > 1

      expect(samp_orig[0...48000]).to eq(samp_whole[0...48000])
      expect(samp_orig[48000..-1]).not_to eq(samp_whole[48000..-1])
    end

    it 'clamps frequency to valid range' do
      filter = 120.hz.lowpass
      cutoff = Numo::SFloat.zeros(100)
      samples = Numo::SFloat.zeros(100)
      quality = Numo::SFloat.ones(100)
      filter.send(process_method, samples.inplace!, cutoff: cutoff, quality: quality)

      expect(filter.cutoff).to eq(MB::Sound::Filter::Cookbook::DYNAMIC_MIN_CUTOFF)

      cutoff = Numo::SFloat.zeros(100).fill(100000)
      filter.send(process_method, samples.inplace!, cutoff: cutoff, quality: quality)
      expect(filter.cutoff).to eq(0.49 * 48000)
    end

    it 'clamps quality to valid range' do
      filter = 120.hz.lowpass
      cutoff = Numo::SFloat.zeros(100)
      samples = Numo::SFloat.zeros(100)
      quality = -Numo::SFloat.ones(100)
      result = filter.send(process_method, samples.inplace!, cutoff: cutoff, quality: quality)

      expect(filter.quality).to eq(1e-10)
      expect(result.isfinite.all?).to eq(true)
    end
  end

  [:dynamic_process, :dynamic_process_ruby].each do |m|
    describe "##{m}" do
      it_behaves_like('#dynamic_process', m)
    end
  end

  it 'keeps one instance variable order for every filter type, before and after dynamic processing (no shape variations)' do
    a = MB::Sound::Filter::Cookbook.new(:lowpass, 48000, 1000, quality: 2)
    b = MB::Sound::Filter::Cookbook.new(:peak, 48000, 1000, db_gain: 3, bandwidth_oct: 1)
    c = MB::Sound::Filter::Cookbook.new(:highshelf, 48000, 1000, db_gain: 3, shelf_slope: 1)
    expect(b.instance_variables).to eq(a.instance_variables)
    expect(c.instance_variables).to eq(a.instance_variables)
    a.dynamic_process(Numo::SFloat.zeros(16), cutoff: Numo::SFloat.new(16).fill(500), quality: Numo::SFloat.new(16).fill(1))
    expect(a.instance_variables).to eq(b.instance_variables)
  end

  describe '#dynamic_process buffers' do
    let(:input) { Numo::SFloat.linspace(-1, 1, 300).map { |v| Math.sin(v * 40) } }
    let(:cutoff) { Numo::SFloat.linspace(200, 4000, 300) }
    let(:quality) { Numo::SFloat.new(300).fill(2) }

    def make
      MB::Sound::Filter::Cookbook.new(:lowpass, 48000, 1000, quality: 2)
    end

    it 'leaves a non-inplace input alone and matches filtering an inplace copy' do
      a = make
      b = make
      before = input.dup
      out1 = a.dynamic_process(input, cutoff: cutoff, quality: quality).dup
      out2 = a.dynamic_process(input, cutoff: cutoff, quality: quality)
      expect(input).to eq(before)

      ref1 = b.dynamic_process(input.dup.inplace!, cutoff: cutoff, quality: quality).dup
      ref2 = b.dynamic_process(input.dup.inplace!, cutoff: cutoff, quality: quality)
      expect(out1.to_binary).to eq(ref1.to_binary)
      expect(out2.to_binary).to eq(ref2.to_binary)
      expect(out2.inplace?).to eq(false)
    end

    it 'reuses one output buffer for non-inplace inputs' do
      f = make
      out1 = f.dynamic_process(input, cutoff: cutoff, quality: quality)
      expect(f.dynamic_process(input, cutoff: cutoff, quality: quality)).to equal(out1)
    end
  end

  pending '#set_parameters_c'
  pending '#set_parameters_ruby'
end

RSpec.describe(MB::Sound::Filter::Cookbook, 'with negative and NaN cutoffs') do
  [:dynamic_process, :dynamic_process_ruby].each do |m|
    it "clamps them to DYNAMIC_MIN_CUTOFF in #{m}, staying finite and recovering" do
      f = MB::Sound::Filter::Cookbook.new(:lowpass, 48000, 1000, quality: 3)
      g = MB::Sound::Filter::Cookbook.new(:lowpass, 48000, 1000, quality: 3)
      x = Numo::SFloat.cast(Numo::NMath.sin(Numo::DFloat.new(4800).seq * 0.05))
      q = Numo::SFloat.new(4800).fill(3)
      bad = Numo::SFloat.new(4800).fill(-300)
      bad[100] = Float::NAN
      clamped = Numo::SFloat.new(4800).fill(1)
      a = f.public_send(m, x.dup, cutoff: bad, quality: q)
      b = g.public_send(m, x.dup, cutoff: clamped, quality: q)
      expect(a).to eq(b)
      expect(a.isnan.count_true).to eq(0)
      expect(f.cutoff).to eq(1.0)

      # Back to a normal cutoff, the output settles (no lasting DC)
      good = Numo::SFloat.new(4800).fill(1000)
      4.times { f.public_send(m, x.dup, cutoff: good, quality: q) }
      out = f.public_send(m, x.dup, cutoff: good, quality: q)
      expect(out.mean.abs).to be < 0.05
    end
  end
end
