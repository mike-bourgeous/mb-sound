module MB
  module Sound
    module GraphNode
      class PitchShifter
        # The Ruby mirror of FastDelay.pitch_shift (ext/mb/sound/include/
        # mb_pitch_shift.h, where the steps are explained): the same double
        # operations in the same order, so both give the same samples.
        class RubyKernel
          SEARCH_MAX = 2048
          FINE_MAX = 72
          TAPS_MAX = 104
          SAME = 0.75
          SWELL = 0.65
          EDGE = 0.3
          TAKE = 0.98
          TAKE_LAST = 0.93
          LOOKS = 16.0
          LONG_ALIKE = 0.8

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
            @copy_size = copy.length / (channels + 1)
            [@size, @copy_size].each do |size|
              raise ArgumentError, 'The pitch shifter\'s rings need a power of two samples per channel' unless size >= 2 && size & (size - 1) == 0
            end
            @mask = @size - 1
            @copy_mask = @copy_size - 1
            @x = Array.new(channels) { |c| ring[(c * @size)...((c + 1) * @size)].to_a }
            @d = Array.new(channels + 1) { |c| copy[(c * @copy_size)...((c + 1) * @copy_size)].to_a }
            SETTINGS.each { |name, i| instance_variable_set(:"@#{name}", settings[i]) }
            STATE.each { |name, i|
              size = STATE_SIZES[name]
              instance_variable_set(:"@s_#{name}", size == 1 ? state[i] : state[i...(i + size)].to_a)
            }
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
            end
            @d.each_with_index { |d, c| @copy[(c * @copy_size)...((c + 1) * @copy_size)] = d }
            STATE.each { |name, i| Array(instance_variable_get(:"@s_#{name}")).each_with_index { |v, k| @state[i + k] = v } }
          end

          # +v+ rounded to a float32.
          def single(v)
            @single[0] = v
            @single[0]
          end

          # Takes sample +i+ of every channel in, and listens for an attack.
          # Returns its sample number.
          def hear(data, i, copy: true)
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
            if !copy
              # (nothing to search)
            elsif n % @decimate == 0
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
              @d[@channels][(n / @decimate) & @copy_mask] = single(@s_edge + eh)
              @s_edge = 0.0
            else
              @s_edge += eh
            end
            @s_loud = n.to_f if loud
            @s_n = (n + 1).to_f

            wide = rising(@s_wide, e)
            high = rising(@s_high, eh)
            steep = if wide == 2 then 2
                    elsif high == 2 && @s_high[0] > 4.0 * @s_high_held then 1
                    else 0
                    end
            since = @s_rises[0] < 0 ? 1e9 : n - @s_rises[0]
            hit = @s_attack[0] < 0 ? 1e9 : n - @s_attack[0]
            if (wide > 0 || high > 0) && !ended && @s_seen < 0 && (since >= @apart || (steep > 0 && @s_leapt == 0 && hit >= @apart))
              @s_seen = n.to_f
              @s_before = @s_wide[3..6].max
              @s_steep = 0.0
            end
            if @s_seen >= 0 && steep > @s_steep
              if @s_steep == 0
                push(@s_rises, @s_seen) if @s_seen < n
                @s_seen = n.to_f
              end
              @s_steep = steep.to_f
            end
            @s_leapt = steep > 0 ? 1.0 : 0.0
            if @s_seen >= 0 && n >= @s_seen + @watch
              attack = @s_steep != 0 && @s_waiting < 3 && !swell?(n) && !pulse?(n)
              push(@s_rises, @s_seen)
              if attack
                push(@s_attack, @s_seen)
                push(@s_light, @s_wide[1] <= 2.0 * @s_before && @s_wide[2] <= 2.0 * @s_before ? 1.0 : 0.0)
                @s_waiting += 1.0
                @s_attacks += 1.0
              end
              @s_seen = -1.0
            end
            if n % @grid.to_i == 0
              turn(@s_wide)
              turn(@s_high)
              held = @s_high_held * @fall
              @s_high_held = @s_high[3] > held ? @s_high[3] : held
              @s_high_held = 0.0 if @s_high_held < 1e-30
            end
            n
          end

          def step(data, i, r, mix, results)
            ended = @s_end >= 0
            n = hear(data, i)
            @s_rest = r == 1 ? @s_rest + 1.0 : 0.0
            waiting = @s_waiting.to_i
            if waiting > 0 && n >= @s_attack[waiting - 1] + @late
              waiting -= 1
              @s_waiting = waiting.to_f
              @s_placed = 0.0
            end

            guard = guard(1)
            speed = r - 1.0
            @s_delay -= speed
            if @s_fade < 1
              @s_old -= speed
            else
              decide(r)
            end
            @s_delay = guard if @s_delay < guard
            @s_delay = @max_delay if @s_delay > @max_delay

            a = 0.0
            b = 1.0
            fading = @s_fade < 1
            if fading
              @s_old = guard if @s_old < guard
              @s_old = @max_delay if @s_old > @max_delay
              left = 1.0 - @s_fade
              fastest = 1.0 / @min_fade
              inc = @s_fade_inc
              if r > 1
                room = @s_old - guard(r)
                inc = room > 0 ? left * speed / room : fastest if inc * room < left * speed
              end
              inc = fastest if @s_seen >= 0 && n - @s_old > @s_seen - @pre - r * @min_fade
              if waiting > 0
                coming = @s_attack[waiting - 1]
                before = coming - @pre - (n - @s_old)
                inc = before > 0 ? left * r / before : fastest if before > -@pre && inc * before < left * r
                free = coming + @late - n - lead(coming, @s_attack[waiting], r, @s_light[waiting - 1] != 0)
                inc = fastest if @s_placed == 0 && (free <= 0 || coming - @pre - (n - @s_delay) < r * (free + @hit_fade) - 1.0)
              end
              inc = fastest if inc > fastest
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
            n - far < @s_end + (r == 1 ? 0.0 : guard(r))
          end

          def rising(l, e)
            l[0] += (e - l[0]) * @level_coeff
            l[0] = 0.0 if l[0] < 1e-30
            l[1] = l[0] if l[0] > l[1]
            return 0 unless l[0] > 4.0 * l[3..4].max + 1e-7
            l[0] > 4.0 * l[3..6].max + 1e-7 ? 2 : 1
          end

          def turn(l)
            l.insert(1, 0.0).pop
          end

          def push(list, v)
            list.unshift(v).pop
          end

          def slope(x, i)
            sum = 0.0
            4.times { |j| sum += x[(i - j) & @mask] - x[(i - 4 - j) & @mask] }
            sum
          end

          def swell?(n)
            last = @s_attack[0]
            last >= 0 && @s_seen - last < @one && @s_light[0] == 0 && same?(n, (last + @watch).to_i, swell: true)
          end

          def pulse?(n)
            same = 0
            last = n
            length = @alike.to_i
            wobble = @wobble.to_i
            now = edge(n, length)
            back = @s_high[0] > @bright * @s_wide[0] ? @pulses : @dull
            @s_rises.each do |rise|
              break if rise < 0 || n - @watch.to_i - rise > back
              found = [rise.to_i + @watch.to_i, n - (@s_rises[0] - rise).to_i].find { |at|
                next false if at < 0 || n - at > back || last - at < @apart
                now <= 3.0 * edge(at + wobble, length + 2 * wobble) && same?(n, at)
              }
              next unless found
              same += 1
              last = found
              return true if same == 2
            end
            false
          end

          def edge(n, length)
            sum = 0.0
            @channels.times do |c|
              x = @x[c]
              length.times do |i|
                h = x[(n - i) & @mask] - x[(n - i - 1) & @mask]
                sum += h * h
              end
            end
            sum
          end

          def same?(n, at, swell: false)
            own = 0.0
            half = @alike.to_i / 2
            lags = 2 * @wobble.to_i + 1
            from = at + @wobble.to_i
            cross = Array.new(lags, 0.0)
            energy = Array.new(lags, 0.0)
            @channels.times do |c|
              x = @x[c]
              now = Array.new(half) { |i| slope(x, n - 2 * i) }
              now.each { |v| own += v * v }
              past = Array.new(2 * half + lags - 1) { |i| from - i <= n ? slope(x, from - i) : 0.0 }
              lags.times do |l|
                a = [0.0, 0.0, 0.0, 0.0]
                b = [0.0, 0.0, 0.0, 0.0]
                i = 0
                while i < half
                  u = now[i]
                  v = past[l + 2 * i]
                  a[i & 3] += u * v
                  b[i & 3] += v * v
                  i += 1
                end
                cross[l] += a[0] + a[1] + a[2] + a[3]
                energy[l] += b[0] + b[1] + b[2] + b[3]
              end
            end
            lags.times.any? { |l| swell ? cross[l] > SWELL * Math.sqrt(own * energy[l]) : 2.0 * cross[l] > SAME * (own + energy[l]) }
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

            room = (d - 1.0) / @half
            rate = room if rate > room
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

          def place(at, due, r, light, length)
            now = @s_n - 1.0
            dly = @s_delay
            to = (now - at) + r * due
            least = guard(1)
            to = least if to < least
            if light && r != 1
              return if (to - dly).abs <= @near * r
              to, rho = near(dly, to, least, @near * r)
            else
              rho = likeness(now.to_i - dly.to_i, now.to_i - to.to_i)
            end
            jump(to, rho, length) if (to - dly).abs >= 1.0 || (r == 1 && to != dly)
          end

          def lead(at, before, r, light)
            lead = @hit_fade + @pre / (r < 1 ? r : 1.0) + (light ? @near : 0.0)
            if before >= 0
              most = 0.6 * (at - before) / r
              most = 1.5 * @min_fade if most < 1.5 * @min_fade
              lead = most unless lead < most
            end
            lead < @late ? lead : @late
          end

          # How alike a jump's places must be to be taken now, +left+ before the
          # tap must jump, or nil when it isn't time to look.
          def look(left, r)
            early = [@soon * (r - 1.0).abs, @early].min
            return nil unless left < early
            every = (early / ((r - 1.0).abs * LOOKS)).floor.to_f
            every = @look unless every > @look
            return nil unless (@s_n - 1.0) % every == 0
            TAKE_LAST + (TAKE - TAKE_LAST) * left / early
          end

          def long?(p, q)
            a = (p.to_i.quo(@decimate)).truncate
            b = (q.to_i.quo(@decimate)).truncate
            cross = [0.0, 0.0, 0.0, 0.0]
            energy = [0.0, 0.0, 0.0, 0.0]
            @channels.times do |c|
              d = @d[c]
              (@long.to_i / 4 * 4).times do |i|
                u = d[(a - i) & @copy_mask]
                v = d[(b - i) & @copy_mask]
                cross[i & 3] += u * v
                energy[i & 3] += u * u + v * v
              end
            end
            2.0 * (cross[0] + cross[1] + cross[2] + cross[3]) >= LONG_ALIKE * (energy[0] + energy[1] + energy[2] + energy[3])
          end

          def decide(r)
            now = @s_n - 1.0
            dly = @s_delay
            pos = now - dly
            ended = @s_end >= 0
            waiting = @s_waiting.to_i
            coming = waiting > 0 ? @s_attack[waiting - 1] : -1.0
            played = @s_attack[waiting]
            free = 1e9
            if waiting > 0
              return if @s_placed != 0
              light = @s_light[waiting - 1] != 0
              due = coming + @late - now
              free = due - lead(coming, played, r, light)
              if free <= 0
                @s_placed = 1.0
                place(coming, due, r, light, @hit_fade < 0.7 * due ? @hit_fade : 0.7 * due)
                return
              end
              room = coming - @pre - pos
              clear = free + @hit_fade
              if room < r * clear && dly != @late
                to = (now - coming) + r * due
                back = pos - played - @pre
                if played < 0 || now - to >= played + @pre
                  place(coming, due, r, light, @xfade < free ? @xfade : free)
                  return
                end
                least = r * clear - room
                least = back if least > back
                least = @min_lag if least < @min_lag
                if free > @min_fade && back >= least
                  lag, rho = search(dly, least, back, -1, 0)
                  length = fade_length(r)
                  jump(dly + lag, rho, length < 0.5 * free ? length : 0.5 * free)
                end
                return
              end
            end

            if @s_rest > 0
              if dly != @late && @s_rest >= @rest_time && !ended
                must = @s_rest >= @rest_max
                if must || @s_rest % @rest_time == 0
                  rho = likeness(now.to_i - dly.to_i, now.to_i - @late.to_i)
                  jump(@late, rho, @home_fade) if must || rho > 0.5
                end
              end
              return
            end

            return if free < @min_fade
            if r > 1 && !ended
              length = fade_length(r)
              watch = r * (@watch + @min_fade)
              left = dly - [guard(r) + (r - 1.0) * length, watch].max
              if left <= 0 || (take = look(left, r))
                hi = left > 0 ? @window - left : @window
                hi = pos - played - @pre if played >= 0 && pos > played && pos - played - @pre < hi
                hi = @min_lag if hi < @min_lag
                ahead = [0.5 * r * length, dly - 1.0].min
                lag, rho = search(dly, @min_lag, hi, -1, ahead)
                return if left > 0 && (rho < take || !long?(pos, pos - lag))
                most = 0.7 * lag / (r - 1.0)
                length = most unless length < most
                jump(dly + lag, rho, length < free ? length : free)
              end
            elsif r < 1
              left = @window + guard(r) - dly
              return if left > 0 && !(take = look(left, r))
              hi = dly - [r * @late, guard(1)].max
              hi = @window if hi > @window
              hi = coming - pos - @pre if waiting > 0 && coming - pos - @pre < hi
              hi = @s_end - @late - pos if ended && @s_end - @late - pos < hi
              if hi >= @min_lag
                ahead = [[0.5 * r * @xfade, dly - hi - 1.0].min, 0].max
                lag, rho = search(dly, @min_lag, hi, 1, ahead)
                return if left > 0 && (rho < take || !long?(pos, pos + lag))
                jump(dly - lag, rho, @xfade < free ? @xfade : free)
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
            step = [@decimate * (reach / (@near + 1.0)).ceil, 1].max
            try = ->(q) {
              z = likeness(p, now - q)
              top, best = z, q if z > top
            }
            from.step(last, step, &try)
            middle = best
            ((middle - step + 1)...(middle + step)).each { |q| try.(q) if q >= from && q <= last }
            [best + part, top]
          end

          # [lag, likeness]
          def search(delay, lo, hi, dir, ahead)
            now = @s_n.to_i - 1
            dec = @decimate
            pos = now - delay.to_i + ahead.to_i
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
            scale = top > single(1e-6) ? 1023.0 / top : 0.0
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

            edge = [0.0]
            bright = @d[@channels]
            span.times { |i| edge << edge[i] + bright[(newest - i) & @copy_mask] }
            here = dir < 0 ? 0 : l1
            h0 = edge[here + m] - edge[here]

            best = -1e9
            lag = l0
            (l0..l1).each do |l|
              both = (e0 + energy[l]).to_f + 1.0
              apart = (e0 - energy[l]).to_f.abs
              z = (2.0 * cross[l].to_f - 0.5 * apart) / both + 0.02 * l.to_f / l1.to_f
              there = dir < 0 ? l : l1 - l
              hl = edge[there + m] - edge[there]
              sum = h0 + hl
              z -= EDGE * (h0 - hl).abs / sum if sum > 0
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
