module MB
  module Sound
    class Wavetable
      # Kaiser-windowed sinc kernels for the stretched sinc read (kernel
      # code STRETCHED_SINC; Wavetable#sinc_spec): designed from the data's
      # own rate with a selectable number of taps, and widened by the read's
      # motion above 1 so faster reads stay band-limited.  The sampler's
      # no-build read (`mips: :raw`) reads a sample's raw frames this way.
      #
      # A kernel is [table, half, resolution, scale] (the C struct wt_sinc):
      # the weight table (DFloat, +resolution+ entries per data sample, from
      # the center out to +half+ = taps / 2 data samples), and +scale+, the
      # widening per stored sample of motion: a read moving m stored samples
      # per output sample widens the kernel by max(1, m * scale), which puts
      # the stop edge at the output's folding frequency.
      #
      # The design (.kernel) takes the passband edge and the stop edge in Hz
      # of the data and its rate, so the same kernel reads raw frames (data
      # at the sample's rate) or oversampled levels (data at a level's
      # rate); taps decide the stopband depth through Kaiser's formula,
      # A = 8 + 2.285 * 2 pi (stop - pass) / rate * (taps - 1) dB.
      module StretchedSinc
        # Weight table entries per data sample (linear interpolation between
        # them is within about -110 dB of the kernel).
        RESOLUTION = 512

        # The passband edge of raw reads (Hz of the recording): the
        # maintainer's live line, "aliased images should be below -55dB
        # live, ideally more, and it's OK to roll off starting at 18kHz to
        # achieve that" (2026-12-03).
        PASS = 18000.0

        # Allowed tap counts.
        TAPS = 8..64

        @kernels = {}
        @mutex = Mutex.new

        module_function

        # The kernel for +taps+ taps (an Integer in TAPS) passing up to
        # +pass+ Hz and stopping from +stop+ Hz of data at +rate+ Hz (cached
        # and frozen).
        def kernel(taps, pass, stop, rate)
          taps = check_taps(taps)
          raise ArgumentError, "The stop edge (#{stop}) must be above the pass edge (#{pass}) and at most half the rate (#{rate})" unless stop > pass && pass > 0 && stop <= rate / 2.0 + 1e-9

          key = [taps, pass.to_f, stop.to_f, rate.to_f]
          @mutex.synchronize { @kernels[key] } || begin
            half = taps / 2.0
            fc = (pass + stop) / 2.0 / rate
            beta = beta(attenuation(taps, pass, stop, rate))
            i0b = bessel_i0(beta)
            n = (half * RESOLUTION).floor
            table = Numo::DFloat.zeros(n + 2)
            (0..n).each do |j|
              x = j.to_f / RESOLUTION
              r = x / half
              win = r < 1 ? bessel_i0(beta * Math.sqrt(1 - r * r)) / i0b : 0.0
              y = 2 * fc * x
              table[j] = 2 * fc * (y == 0 ? 1.0 : Math.sin(Math::PI * y) / (Math::PI * y)) * win
            end
            k = [table.freeze, half, RESOLUTION.to_f, 2.0 * stop / rate].freeze
            @mutex.synchronize { @kernels[key] ||= k }
          end
        end

        # The kernel for a raw read (the frames as recorded) of data at
        # +sample_rate+ played at +output_rate+: stopping from half the
        # lower of the two rates (images of the data, or the output's
        # folding when the data is faster), passing up to PASS or, for data
        # whose half rate is below 22.05 kHz, the same share of it as PASS of
        # 22.05 kHz (32 kHz data: 13.06 kHz).
        def raw(taps, sample_rate, output_rate)
          stop = [sample_rate, output_rate].min / 2.0
          pass = [PASS, stop * PASS / 22050.0].min
          kernel(taps, pass, stop, sample_rate.to_f)
        end

        # The stopband depth (dB, positive) of a Kaiser design of +taps+ taps
        # with this transition (Kaiser's formula).
        def attenuation(taps, pass, stop, rate)
          8.0 + 2.285 * 2 * Math::PI * (stop - pass) / rate * (taps - 1)
        end

        # Kaiser's beta for a stopband of +a+ dB.
        def beta(a)
          if a > 50
            0.1102 * (a - 8.7)
          elsif a >= 21
            0.5842 * (a - 21)**0.4 + 0.07886 * (a - 21)
          else
            0.0
          end
        end

        # The modified Bessel function of the first kind, order 0 (series).
        def bessel_i0(x)
          sum = 1.0
          term = 1.0
          k = 1
          loop do
            term *= (x / (2.0 * k))**2
            sum += term
            break if term < sum * 1e-17
            k += 1
          end
          sum
        end

        # +taps+ as an Integer in TAPS, or an ArgumentError.
        def check_taps(taps)
          raise ArgumentError, "taps: is an Integer from #{TAPS.min} to #{TAPS.max} (got #{taps.inspect})" unless taps.is_a?(Integer) && TAPS.cover?(taps)
          taps
        end
      end
    end
  end
end
