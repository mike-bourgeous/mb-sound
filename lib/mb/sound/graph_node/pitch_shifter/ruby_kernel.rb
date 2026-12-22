module MB
  module Sound
    module GraphNode
      class PitchShifter
        # The Ruby mirror of FastDelay.pitch_shift (ext/mb/sound/include/
        # mb_pitch_shift.h, where the steps are explained): the same double
        # operations in the same order, so both give the same samples.
        class RubyKernel
          SEARCH_MAX = 2048
          FINE_MAX = 64
          TAPS_MAX = 104

          # See ruby_pitch_shift in ext/mb/sound/fast_delay/fast_delay.c.
          def self.process(outs, ins, amount, mix, ring, copy, state, settings, fir, kernel)
            new(outs.length, ring, copy, state, settings, fir, kernel).run(outs, ins, amount, mix)
          end

          def initialize(channels, ring, copy, state, settings, fir, kernel)
            raise ArgumentError, 'A pitch shifter needs 1..64 channels, each with an input and an output' unless (1..64).cover?(channels)

            @channels = channels
            @ring = ring
            @copy = copy
            @state = state
            @size = ring.length / channels
            @copy_size = copy.length / channels
            [@size, @copy_size].each do |size|
              raise ArgumentError, 'The pitch shifter\'s rings need a power of two samples per channel' unless size >= 2 && size & (size - 1) == 0
            end
            @mask = @size - 1
            @copy_mask = @copy_size - 1
            @x = Array.new(channels) { |c| ring[(c * @size)...((c + 1) * @size)].to_a }
            @d = Array.new(channels) { |c| copy[(c * @copy_size)...((c + 1) * @copy_size)].to_a }
            SETTINGS.each { |name, i| instance_variable_set(:"@#{name}", settings[i]) }
            STATE.each { |name, i| instance_variable_set(:"@s_#{name}", state[i]) }
            # (the attack detector's levels: now, highest, last highest, held)
            @wide = [@s_wide, @s_wide_top, @s_wide_last, @s_wide_held]
            @high = [@s_high, @s_high_top, @s_high_last, @s_high_held]
            @decimate = @decimate.to_i
            @template = @template.to_i
            @fine = @fine.to_i
            @fir = fir.to_a
            @table = kernel[0].to_a
            @half, @resolution, @max_rate = kernel[1].to_f, kernel[2].to_f, kernel[3].to_f
            @single = Numo::SFloat.zeros(1)
          end

          def run(outs, ins, amount, mix)
            count = outs[0].length
            data = ins.map { |v| v && Numo::SFloat.cast(v).to_a }
            amounts = amount.is_a?(Numo::NArray) ? Numo::SFloat.cast(amount).to_a : nil
            amount = single(amount) unless amounts
            mixes = mix.is_a?(Numo::NArray) ? mix.to_a : nil
            results = Array.new(@channels) { [] }
            last_amount = 0.0
            ratio = 1.0
            valid = count
            i = 0
            while i < count
              a = amounts ? amounts[i] : amount
              if a != last_amount
                last_amount = a
                a = a.nan? ? 0.0 : a.clamp(-24.0, 24.0)
                ratio = a == 0 ? 1.0 : 2.0**(a / 12.0)
              end
              more = step(data, i, ratio, mixes ? mixes[i] : mix.to_f, results)
              unless more
                valid = i
                break
              end
              i += 1
            end
            write_back(outs, results)
            valid
          end

          private

          def write_back(outs, results)
            outs.each_with_index { |o, c| o[0...results[c].length] = results[c] unless results[c].empty? }
            @channels.times do |c|
              @ring[(c * @size)...((c + 1) * @size)] = @x[c]
              @copy[(c * @copy_size)...((c + 1) * @copy_size)] = @d[c]
            end
            @s_wide, @s_wide_top, @s_wide_last, @s_wide_held = @wide
            @s_high, @s_high_top, @s_high_last, @s_high_held = @high
            STATE.each { |name, i| @state[i] = instance_variable_get(:"@s_#{name}") }
          end

          # +v+ rounded to a float32.
          def single(v)
            @single[0] = v
            @single[0]
          end

          def step(data, i, r, mix, results)
            n = @s_n.to_i
            ended = @s_end >= 0
            e = 0.0
            eh = 0.0
            loud = false
            @channels.times do |c|
              v = ended || data[c].nil? ? 0.0 : data[c][i]
              v = 0.0 unless v.finite?
              h = v - @x[c][(n - 1) & @mask]
              @x[c][n & @mask] = v
              e += v * v
              eh += h * h
              loud ||= v.abs >= @quiet
            end
            if n % @decimate == 0
              @channels.times do |c|
                x = @x[c]
                sum = 0.0
                j = 0
                while j < @fir.length
                  sum += @fir[j] * x[(n - j) & @mask]
                  j += 1
                end
                @d[c][(n / @decimate) & @copy_mask] = single(sum)
              end
            end
            @s_loud = n.to_f if loud
            @s_n = (n + 1).to_f
            @s_rest = r == 1 ? @s_rest + 1.0 : 0.0

            wide = rise(@wide, e)
            high = rise(@high, eh)
            if n % @grid.to_i == 0
              hold(@wide)
              hold(@high)
            end
            @s_since += 1.0
            if (wide || high) && @s_since >= @holdoff
              @s_since = 0.0
              @s_pending = 1.0
              @s_attack = n.to_f
              @s_attacks += 1.0
            end

            guard = guard(r)
            speed = r - 1.0
            @s_delay -= speed
            if @s_fade < 1
              @s_old -= speed
            elsif !ended
              decide(r)
            end
            @s_delay = guard if r > 1 && @s_delay < guard
            @s_delay = @max_delay if @s_delay > @max_delay

            a = 0.0
            b = 1.0
            fading = @s_fade < 1
            if fading
              @s_old = guard if r > 1 && @s_old < guard
              @s_old = @max_delay if @s_old > @max_delay
              left = 1.0 - @s_fade
              fastest = 1.0 / @min_fade
              inc = @s_fade_inc
              if r > 1
                room = @s_old - guard
                inc = room > 0 ? left * speed / room : fastest if inc * room < left * speed
              end
              before = @s_attack - @pre - (n - @s_old)
              if before > -@pre && @s_attack >= 0 && inc * before < left * r
                inc = before > 0 ? left * r / before : fastest
              end
              inc = fastest if inc > fastest || @s_pending != 0
              t = @s_fade + inc
              @s_fade = t < 1 ? t : 1.0
              t = @s_fade
              b = t * t * (3.0 - 2.0 * t)
              a = 1.0 - b
              g = 1.0 / Math.sqrt(a * a + b * b + 2.0 * @s_rho * a * b)
              a *= g
              b *= g
            end

            m = mix >= 0 ? (mix <= 1 ? mix : 1.0) : 0.0
            @channels.times do |c|
              x = @x[c]
              v = read(x, n, @s_delay, r)
              v = b * v + a * read(x, n, @s_old, r) if fading
              v = (1.0 - m) * x[(n - @late.to_i) & @mask] + m * v if m < 1
              results[c] << v
            end

            return true unless ended
            far = @s_delay > @late ? @s_delay : @late
            far = @s_old if fading && @s_old > far
            n - far < @s_end + (r == 1 ? 0.0 : guard)
          end

          def rise(l, e)
            l[0] += (e - l[0]) * @level_coeff
            l[0] = 0.0 if l[0] < 1e-30
            l[1] = l[0] if l[0] > l[1]
            l[0] > 4.0 * l[3] + 1e-7
          end

          def hold(l)
            held = l[3] * @fall
            l[3] = l[2] > held ? l[2] : held
            l[3] = 0.0 if l[3] < 1e-30
            l[2] = l[1]
            l[1] = 0.0
          end

          def guard(rate)
            (@half * (rate > 1 ? rate : 1.0)).ceil + 1.0
          end

          def fade_length(rate)
            over = 2.0 * (rate - 1.0)
            over > 1.0 ? @xfade / over : @xfade
          end

          def read(x, base, d, rate)
            dmin = d.floor
            return x[(base - dmin) & @mask] if d == dmin && rate <= 1

            fc = rate > 1 ? 1.0 / (rate < @max_rate ? rate : @max_rate) : 1.0
            support = @half / fc
            kmin = (d - support).ceil
            taps = (d + support).floor - kmin + 1
            taps = TAPS_MAX if taps > TAPS_MAX
            scale = fc * @resolution
            first = kmin.to_f - d
            newest = base - kmin
            last = @table.length - 2
            sum = [0.0, 0.0, 0.0, 0.0]
            wsum = [0.0, 0.0, 0.0, 0.0]
            i = 0
            while i < taps
              u = (i.to_f + first).abs * scale
              j = u.to_i
              u -= j
              j = last if j > last
              w = @table[j] + (@table[j + 1] - @table[j]) * u
              at = newest - i
              sum[i & 3] += w * x[(at < base ? at : base) & @mask]
              wsum[i & 3] += w
              i += 1
            end
            total = wsum[0] + wsum[1] + wsum[2] + wsum[3]
            total != 0 ? (sum[0] + sum[1] + sum[2] + sum[3]) / total : 0.0
          end

          def jump(delay, rho, length)
            @s_old = @s_delay
            @s_delay = delay
            @s_rho = rho < 0 ? 0.0 : (rho > 1 ? 1.0 : rho)
            @s_fade = 0.0
            @s_fade_inc = 1.0 / (length > @min_fade ? length : @min_fade)
            @s_jumps += 1.0
          end

          def decide(r)
            now = @s_n - 1.0
            dly = @s_delay

            if @s_pending != 0
              @s_pending = 0.0
              gone = now - @s_attack
              if gone < @late
                to = gone + r * (@late - gone)
                guard = guard(r)
                to = guard if to < guard
                if @wide[0] <= 2.0 * @wide[3] && r != 1
                  to, rho = near(dly, to, guard, @near * r)
                else
                  rho = likeness(now.to_i - dly.to_i, now.to_i - to.to_i)
                end
                jump(to, rho, @xfade) if (to - dly).abs >= 1.0 || (r == 1 && to != dly)
                return
              end
            end

            if @s_rest > 0
              if dly != @late && @s_rest >= @rest_time
                must = @s_rest >= @rest_max
                if must || @s_rest % @rest_time == 0
                  rho = likeness(now.to_i - dly.to_i, now.to_i - @late.to_i)
                  jump(@late, rho, @home_fade) if must || rho > 0.5
                end
              end
              return
            end

            pos = now - dly
            if r > 1
              length = fade_length(r)
              if dly <= guard(r) + (r - 1.0) * length
                hi = @window
                hi = pos - @s_attack - @pre if @s_attack >= 0 && pos > @s_attack && pos - @s_attack - @pre < hi
                hi = @min_lag if hi < @min_lag
                lag, rho = search(dly, @min_lag, hi, -1)
                most = 0.7 * lag / (r - 1.0)
                jump(dly + lag, rho, length < most ? length : most)
              end
            elsif r < 1 && dly >= @window + guard(r)
              hi = dly - guard(r)
              hi = @window if hi > @window
              hi = @s_attack - pos - @pre if @s_attack > pos && @s_attack - pos - @pre < hi
              if hi >= @min_lag
                lag, rho = search(dly, @min_lag, hi, 1)
                jump(dly - lag, rho, @xfade)
              end
            end
          end

          def likeness(p, q)
            cross = 0.0
            ep = 0.0
            eq = 0.0
            @channels.times do |c|
              x = @x[c]
              a = [0.0, 0.0, 0.0, 0.0]
              b = [0.0, 0.0, 0.0, 0.0]
              g = [0.0, 0.0, 0.0, 0.0]
              i = 0
              while i < @fine
                j = i & 3
                u = x[(p - i) & @mask]
                v = x[(q - i) & @mask]
                a[j] += u * v
                b[j] += u * u
                g[j] += v * v
                i += 1
              end
              cross += a[0] + a[1] + a[2] + a[3]
              ep += b[0] + b[1] + b[2] + b[3]
              eq += g[0] + g[1] + g[2] + g[3]
            end
            e = ep * eq
            e > 0 ? cross / Math.sqrt(e) : 0.0
          end

          # [delay, likeness]
          def near(delay, to, least, reach)
            now = @s_n.to_i - 1
            p = now - delay.to_i
            part = delay - delay.floor
            from = (to - reach > least ? to - reach : least).ceil
            last = (to + reach).floor
            best = to.to_i
            top = -2.0
            try = ->(q) {
              z = likeness(p, now - q)
              top, best = z, q if z > top
            }
            from.step(last, @decimate, &try)
            middle = best
            ((middle - @decimate + 1)...(middle + @decimate)).each { |q| try.(q) if q >= from && q <= last }
            [best + part, top]
          end

          # [lag, likeness]
          def search(delay, lo, hi, dir)
            now = @s_n.to_i - 1
            dec = @decimate
            pos = now - delay.to_i
            c = pos.quo(dec).truncate
            m = @template
            l0 = (lo / dec.to_f).ceil
            l1 = (hi / dec.to_f).floor
            l1 = l0 if l1 < l0
            l1 = SEARCH_MAX - m if m + l1 > SEARCH_MAX
            span = m + l1
            newest = dir < 0 ? c : c + l1

            recent = Array.new(@channels) { |ch|
              d = @d[ch]
              Array.new(span) { |i| d[(newest - i) & @copy_mask] }
            }
            top = recent.map { |v| v.map(&:abs).max }.max
            return [(l1 * dec).to_f, 1.0] unless top > single(1e-6)

            scale = 1023.0 / top
            e0 = 0
            cross = Array.new(l1 + 1, 0)
            energy = Array.new(l1 + 1, 0)
            recent.each do |list|
              v = list.map { |s| (s * scale + 0.5).floor }
              at = dir < 0 ? 0 : l1
              t = v[at, m]
              e0 += t.sum { |s| s * s }
              l = l0
              while l <= l1
                w = dir < 0 ? l : l1 - l
                cc = 0
                ee = 0
                i = 0
                while i < m
                  s = v[w + i]
                  cc += t[i] * s
                  ee += s * s
                  i += 1
                end
                cross[l] += cc
                energy[l] += ee
                l += 1
              end
            end

            best = -1e9
            lag = l0
            (l0..l1).each do |l|
              both = (e0 + energy[l]).to_f + 1.0
              apart = (e0 - energy[l]).to_f.abs
              z = (2.0 * cross[l].to_f - 0.5 * apart) / both + 0.02 * l.to_f / l1.to_f
              if z > best
                best = z
                lag = l
              end
            end

            from = [lag * dec - dec, 1].max
            count = [lag * dec + dec - from + 1, FINE_MAX].min
            z = Array.new(count) { |i|
              q = pos + dir * (from + i)
              q <= now ? likeness(pos, q) : -1.0
            }
            bi = 0
            z.each_index { |i| bi = i if z[i] > z[bi] }
            at = (from + bi).to_f
            if bi > 0 && bi < count - 1
              den = z[bi - 1] - 2.0 * z[bi] + z[bi + 1]
              if den < -1e-12
                part = 0.5 * (z[bi - 1] - z[bi + 1]) / den
                at += part if part.abs < 1.0
              end
            end
            [at, z[bi]]
          end
        end

        Kernels.register :pitch_shift, c: FastDelay.method(:pitch_shift), ruby: RubyKernel.method(:process)
      end
    end
  end
end
