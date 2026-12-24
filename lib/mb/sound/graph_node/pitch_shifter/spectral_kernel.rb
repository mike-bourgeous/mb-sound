require 'numo/pocketfft'

module MB
  module Sound
    module GraphNode
      class PitchShifter
        # The Ruby mirror of FastDelay.spectral_shift (ext/mb/sound/include/
        # mb_spectral_shift.h, where the steps are explained).  It transforms with
        # Pocketfft, so the two agree within a tolerance, not to the bit.
        class SpectralKernel < RubyKernel
          MOST = 1.3816
          RAISE = 4.0

          # See ruby_spectral_shift in ext/mb/sound/fast_delay/fast_delay.c.
          def self.process(outs, ins, amount, mix, ring, sums, state, settings, spectral_state, spectral_settings, turn, tables, _work, kernel)
            new(outs.length, ring, sums, state, settings, spectral_state, spectral_settings, turn, tables, kernel).run(outs, ins, amount, mix)
          end

          def initialize(channels, ring, sums, state, settings, spectral_state, spectral_settings, turn, tables, kernel)
            super(channels, ring, Numo::SFloat.zeros(2 * (channels + 1)), state, settings, Numo::DFloat.zeros(1), kernel)
            @sums = sums
            @sums_size = sums.length / channels
            @sums_mask = @sums_size - 1
            @own = spectral_state
            SPECTRAL_STATE.each { |name, i| instance_variable_set(:"@o_#{name}", SPECTRAL_LISTS.include?(name) ? spectral_state[i...(i + SPECTRAL_HITS)].to_a : spectral_state[i]) }
            SPECTRAL_SETTINGS.each { |name, i| instance_variable_set(:"@set_#{name}", spectral_settings[i]) }
            @frame = @set_size.to_i
            @reach = @set_reach.to_i
            @spread = @set_spread.to_i
            @behind = @reach + @spread
            @hop = @set_hop.to_i
            @bins = @frame / 2 + 1
            @turn = turn
            @weight = tables[0...@frame]
            @play = tables[@frame...(@frame + @reach)]
          end

          private

          def write_back(outs, results)
            super
            SPECTRAL_STATE.each { |name, i| Array(instance_variable_get(:"@o_#{name}")).each_with_index { |v, k| @own[i + k] = v } }
          end

          def step(data, i, r, mix, results)
            n = hear(data, i, copy: false)
            @s_waiting = 0.0
            if @s_attacks > @o_heard
              @o_heard = @s_attacks
              if @s_light[0] == 0
                push(@o_hits, [@s_attack[0] - 0.5 * @pre, 0.0].max)
                push(@o_places, 0.0)
                push(@o_left, 1.0)
                push(@o_pres, 0.0)
                push(@o_even, 0.0)
              end
            end

            m = mix >= 0 ? (mix <= 1 ? mix : 1.0) : 0.0
            now = n - @behind
            still = @o_still >= @reach / @hop
            dry = @x.map { |x| x[now & @mask] }
            out = Array.new(@channels) { |c| still ? dry[c] : @sums[c * @sums_size + (n & @sums_mask)] }
            @channels.times { |c| @sums[c * @sums_size + (n & @sums_mask)] = 0.0 }
            cover(out, n, now, r, still) if @set_pre > 0
            @channels.times { |c| results[c] << (m < 1 ? (1.0 - m) * dry[c] + m * out[c] : out[c]) }

            # (C does the work in four parts between these two)
            begin_frame(n, r) if (n + 1) % @hop == 0
            frame(n) if (n + 1) % @hop == @spread && @o_kind > 0
            @s_end < 0 || now < @s_end
          end

          # The input itself around an attack.
          def cover(out, n, now, r, still)
            (@o_hits.length - 1).downto(0) do |h|
              tap, rest, delay, speed = cover_at(h, now, r)
              next if tap == 0 || (still && delay == @behind)
              @channels.times { |c| out[c] = rest * out[c] + tap * read(@x[c], n, delay, speed) }
            end
          end

          # [its share, the share of what it covers, where it reads, how fast]
          # (mb_ss_cover)
          def cover_at(h, now, r)
            hit = @o_hits[h]
            u = now - hit
            before = @o_hits[h + 1]
            begun = @o_pres[h] > 0
            pre = @o_pres[h] if begun
            pre ||= before && before >= 0 ? [@set_pre, 0.5 * (hit - before) / [r, 1.0].max].min : @set_pre
            speed = r
            return [0, 1, 0, r] if hit < 0 || u <= -pre || @o_left[h] <= 0
            if begun
              speed = (hit - @o_places[h]) / (1.0 - u) if u <= 0
              @o_places[h] += speed
            else
              @o_places[h] = hit + r * u
              @o_pres[h] = pre
              @o_even[h] = @o_still > 0 ? 1.0 : 0.0
            end
            n = now + @behind
            delay = [n - @o_places[h], guard(1)].max
            if u < 0
              t = [1.25 * (u + pre) / pre, 1.0].min
              t = t * t * (3.0 - 2.0 * t)
              return [t, 1.0 - t, delay, speed] if @o_even[h] == 1
              return [Math.sin(0.5 * Math::PI * t), Math.cos(0.5 * Math::PI * t), delay, speed]
            end
            left = r > 1 ? (n - @o_places[h] - guard(r) - @watch) / (r - 1.0) : 1e9
            left = [(@o_hits[h - 1] - @o_places[h]) / r - @pre, left].min if h > 0
            fade = 0.6 * @set_post
            if u >= 0.4 * @set_post || left < fade
              by = [left > 1 ? @o_left[h] / left : 1.0 / @min_fade, 1.0 / fade].max
              @o_left[h] = [@o_left[h] - [by, 1.0 / @min_fade].min, 0.0].max
            end
            t = @o_left[h]
            t = t * t * (3.0 - 2.0 * t)
            [t, 1.0 - t, delay, speed]
          end

          def add(index, n, wave)
            at = ((Numo::Int64.new(@reach).seq + n + @spread + 1) & @sums_mask) + index * @sums_size
            @sums[at] = @sums[at] + wave * @play
          end

          def begin_frame(n, r)
            @o_before = @o_last
            hit = @o_hits.find { |h| h >= 0 && h <= n - @reach / 2 - @hop / 2 } || -1.0
            @o_hit = hit > @o_begun ? hit : -1.0
            @o_last = r
            @o_ratio = r
            @o_frame = n.to_f
            @o_begun = @o_hit if @o_hit >= 0
            @o_kind = r == 1 && @o_before == 1 && (@o_still > 0 || @o_hit >= 0 || @o_far < 0.02) ? 1.0 : 2.0
          end

          def frame(n)
            n = @o_frame.to_i # (its newest sample)
            r = @o_ratio
            before = @o_before
            hit = @o_hit
            recent = @x.map { |x| Numo::DFloat[*Array.new(@frame) { |i| x[(n - @frame + 1 + i) & @mask] }] * @weight }

            if @o_kind == 1
              @turn[0...@bins] = 0.0 if @o_still == 0
              @o_still += 1.0
              @o_far = 0.0
              @o_known = 0.0
              recent.each_with_index { |x, c| add(c, n, x[-@reach..]) }
              return
            end
            @o_still = 0.0

            spectra = recent.map { |x| Numo::Pocketfft.rfft(x) }
            power = spectra.sum { |x| x.real**2 + x.imag**2 }
            loudest = power.max
            unless loudest > 1e-24
              @o_known = 0.0
              return
            end
            env = @set_keep > 0 && r != 1 ? envelope(power, @set_keep.to_i, 1e-14 * loudest) : nil
            out = Array.new(@channels) { Numo::DComplex.zeros(@bins) }
            old = Array.new(@channels) { |c| @turn[((1 + 2 * c) * @bins)...((2 + 2 * c) * @bins)] + 1i * @turn[((2 + 2 * c) * @bins)...((3 + 2 * c) * @bins)] }

            bin = 2.0 * Math::PI / @frame
            center = @frame - @reach / 2
            since = n - @frame + 1 + center - hit
            turned = Numo::DFloat.zeros(@bins)
            p = power.to_a
            peaks = (2..(@bins - 3)).select { |k| p[k] > p[k - 1] && p[k] >= p[k + 1] && p[k] > p[k - 2] && p[k] >= p[k + 2] }
            start = 0
            far = 0.0
            kept = 0.0
            peaks.each_with_index do |k, i|
              ending = i + 1 < peaks.length ? (k + 1...peaks[i + 1]).min_by { |q| [p[q], q] } : @bins
              f = frequency(k, p, loudest, spectra, old, bin)
              by = ((r - 1.0) * f).round
              if hit >= 0
                phase = bin * (r - 1.0) * f * since
              else
                phase = @turn[k] + bin * (0.5 * (r + before) - 1.0) * f * @hop
                phase *= 0.88 if r == 1 && before == 1
              end
              phase -= 2.0 * Math::PI * (phase / (2.0 * Math::PI)).round
              far = [far, phase.abs].max
              turned[start...ending] = phase
              a = [start, 1 - by].max
              b = [ending, @bins - 1 - by].min
              if a < b
                kept += power[a...b].sum
                spin = Math::E**(1i * (phase - bin * by * center))
                spin = Numo::NMath.exp((env[(a + by)...(b + by)] - env[a...b]).clip(-MOST, MOST)) * spin if env && by != 0
                spectra.each_with_index { |x, c| out[c][(a + by)...(b + by)] += x[a...b] * spin }
              end
              start = ending
            end
            @turn[0...@bins] = turned
            spectra.each_with_index { |x, c|
              @turn[((1 + 2 * c) * @bins)...((2 + 2 * c) * @bins)] = x.real
              @turn[((2 + 2 * c) * @bins)...((3 + 2 * c) * @bins)] = x.imag
            }
            @o_known = 1.0
            @o_far = far
            is = out.sum { |y| (y.real**2 + y.imag**2).sum }
            level = env && is > 0 ? [Math.sqrt(kept / is), RAISE].min : 1.0
            out.each_with_index { |y, c| add(c, n, Numo::Pocketfft.irfft(y)[-@reach..] * level) }
          end

          # The peak's frequency in bins.
          def frequency(k, p, loudest, spectra, old, bin)
            la, lb, lc = [k - 1, k, k + 1].map { |q| 0.5 * Math.log(p[q] + 1e-24 * loudest) }
            den = la - 2.0 * lb + lc
            f = k + (den < -1e-9 ? 0.5 * (la - lc) / den : 0.0)
            return f if @o_known == 0
            went = spectra.zip(old).sum { |x, o| x[k] * o[k].conj }.arg - bin * ((k * @hop) % @frame)
            went -= 2.0 * Math::PI * (went / (2.0 * Math::PI)).round
            g = k + went / (bin * @hop)
            (g - f).abs < 1.0 ? g : f
          end

          def envelope(power, reach, floor)
            p = power.to_a
            top = Numo::DFloat[*Array.new(@bins) { |k| 0.5 * Math.log(p[[k - reach, 0].max..[k + reach, @bins - 1].min].max + floor) }]
            Numo::DFloat[*Array.new(@bins) { |k| top[[k - reach, 0].max..[k + reach, @bins - 1].min].mean }]
          end
        end

        Kernels.register :spectral_shift, c: FastDelay.method(:spectral_shift), ruby: SpectralKernel.method(:process), tolerance: 1e-6
      end
    end
  end
end
