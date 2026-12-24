module MB
  module Sound
    module GraphNode
      class Reverb
        class Network
          # The exact Ruby mirror of MB::Sound::FastReverb::Network (see
          # ext/mb/sound/fast_reverb/fast_reverb.c for the algorithm): the
          # same double operations in the same order, rounding to float32
          # where the kernel stores floats (ring buffers and outputs), so
          # specs compare the two for exact equality.  About 1000x slower
          # than C; the :reverb_network kernel's mirror (MB::Sound::Kernels).
          class RubyKernel
            LFO_STEP = 16
            PARAM_COUNT = 16 # (then the shift amounts, as rev_process takes them)
            MASK64 = 0xFFFF_FFFF_FFFF_FFFF
            FLUSH = 1e-30
            CRUSH_OFF_BITS = 23.0 # (fast_reverb.c's)
            SHIM_DRAIN_HZ = 5.0
            SHIM_LOW_HZ = 10.0
            SHIM_GUARD_TIME = 0.1
            SHIM_OVER = 2.0
            SHIM_OVER_MODULATED = 16.0
            SHIM_QUIET = 1e-12

            # A ring buffer of float32 values (Ruby Floats) with a
            # power-of-two capacity, indexed by the stream position.
            Line = Struct.new(:buf, :mask)

            # When a group of frequency shifters runs (see struct rev_fade).
            Fade = Struct.new(:running, :k, :idle)

            # One LFO's state (see struct rev_lfo).
            Lfo = Struct.new(:phase, :value, :slope, :prev, :next_value, :scale, :rng)

            attr_reader :position

            def initialize(config)
              c = config
              @n = Integer(c.fetch(:lines))
              @stages = Integer(c.fetch(:stages))
              raise ArgumentError, 'Reverb lines must be a power of two from 1 to 1024' unless @n.between?(1, 1024) && (@n & (@n - 1)) == 0
              raise ArgumentError, 'Reverb stages must be 0 to 64' unless @stages.between?(0, 64)

              @rate = Float(c.fetch(:sample_rate))
              @feedback = !!c.fetch(:feedback)
              @rng = Integer(c.fetch(:seed)) & MASK64
              @diff_scale = Float(c.fetch(:diff_scale))
              @diff_mod = !!c.fetch(:diff_mod)
              @fdn_mod = !!c.fetch(:fdn_mod)
              @diff_shape = Integer(c.fetch(:diff_shape))
              @fdn_shape = Integer(c.fetch(:fdn_shape))
              @drive_mode = Integer(c.fetch(:drive_mode))
              @shimmer_window = Float(c.fetch(:shimmer_window))

              sn = @stages * @n
              @in_gain = floats(c, :in_gain, @n)
              @diff_delay = floats(c, :diff_delay, sn)
              @diff_pol = floats(c, :diff_polarity, sn)
              @diff_order = c.fetch(:diff_order).map { |v| Integer(v) }
              @diff = floats(c, :diff_capacity, sn).map { |need| line(need) }

              @tap = floats(c, :tap, @n)
              @loop = floats(c, :loop, @n)
              @gain = floats(c, :gain, @n)
              @gain0 = @gain.dup
              @decay = 1.0
              @normal = floats(c, :normal, @n)
              @order = c.fetch(:order).map { |v| Integer(v) }
              @fdn = floats(c, :fdn_capacity, @n).map { |need| line(@feedback ? need : 0) }
              @damp_a = c[:damp_coeffs] && floats(c, :damp_coeffs, @n)
              @damp_a0 = @damp_a&.dup
              @damp_jot = !!c.fetch(:damp_jot)

              @dlfo = floats(c, :diff_rate_scale, sn).zip(floats(c, :diff_phase, sn)).map { |s, p| Lfo.new(p, 0.0, 0.0, 0.0, 0.0, s) }
              @flfo = floats(c, :fdn_rate_scale, @n).zip(floats(c, :fdn_phase, @n)).map { |s, p| Lfo.new(p, 0.0, 0.0, 0.0, 0.0, s) }
              @shim_phase = floats(c, :shimmer_phase, @n)

              @dlfo.each do |l|
                l.rng = [rand64(self)]
                l.prev = rand_signed(l.rng)
                l.next_value = rand_signed(l.rng)
                l.value = shape(@diff_shape, l)
              end
              @flfo.each do |l|
                l.rng = [rand64(self)]
                l.prev = rand_signed(l.rng)
                l.next_value = rand_signed(l.rng)
                l.value = shape(@fdn_shape, l)
              end

              @lp = Array.new(@n, 0.0)
              @hp = Array.new(@n, 0.0)
              @damp_hz = @hp_hz = @crush_bits = Float::NAN
              @damp_c = @hp_c = @crush_q = 0.0
              @position = 0
              @dynamics = !!c.fetch(:dynamics)
              @env = 0.0
              @dyn_gain = 1.0
              @hold = 0.0
              @duck_db = Float::NAN
              @duck_g = 1.0

              coeffs = c.fetch(:shift_coeffs).map { |v| Float(v) }
              raise ArgumentError, 'Reverb config :shift_coeffs needs 2 to 32 values (two chains of equal length)' unless coeffs.length.between?(2, 32) && coeffs.length.even?
              @sh_coeffs = coeffs
              @sh_sections = coeffs.length / 2
              @sh_amounts = Integer(c.fetch(:shift_amounts))
              @dsh_amounts = Integer(c.fetch(:diff_shift_amounts))
              unless @sh_amounts.between?(1, @n) && @dsh_amounts.between?(1, [sn, 1].max)
                raise ArgumentError, 'Reverb shift amounts must be 1 to the number of lines they shift'
              end
              @sh_from = indices(c, :shift_from, @n, @sh_amounts)
              @dsh_from = indices(c, :diff_shift_from, sn, @dsh_amounts)
              @sh_scale = floats(c, :shift_scale, @n)
              @dsh_scale = floats(c, :diff_shift_scale, sn)
              @sh_state = Array.new(@n) { shifter_state }
              @dsh_state = Array.new(sn) { shifter_state }
              @drain = Array.new(@n, 0.0)
              @shim_drain = Array.new(@n, 0.0)
              @shim_drain_c = 1.0 - Math.exp(-2.0 * Math::PI * SHIM_DRAIN_HZ / @rate)
              @shim_drain_a = 0.0
              @shim_at = nil
              @shim_on = false
              @shim_read = @shim_back = @shim_left = 0.0
              @shim_guard_c = 1.0 - Math.exp(-1.0 / (SHIM_GUARD_TIME * @rate))
              @loop_mean = 0.0
              @n.times { |j| @loop_mean += @loop[j] / @n }
              measure_gains
              @loop_mean = 1.0 if @loop_mean < 1.0
              @low_hz = Float(c.fetch(:low_hz))
              drain_hz = Float(c.fetch(:shift_drain))
              @drain_c = drain_hz > 0 ? 1.0 - Math.exp(-2.0 * Math::PI * drain_hz / @rate) : 0.0
              top = c.fetch(:shift_top)
              raise ArgumentError, 'Reverb config :shift_top needs 5 biquad coefficients (b0, b1, b2, a1, a2) or none' unless [0, 5].include?(top.length)
              @top_c = top.empty? ? nil : top.map { |v| Float(v) }
              @top_st = Array.new(@n) { [0.0, 0.0, 0.0, 0.0] }
              low = c.fetch(:shift_low)
              raise ArgumentError, 'Reverb config :shift_low needs 5 biquad coefficients (b0, b1, b2, a1, a2) or none' unless [0, 5].include?(low.length)
              @low_c = low.empty? ? nil : low.map { |v| Float(v) }
              @low_st = Array.new(@n) { [0.0, 0.0, 0.0, 0.0] }
              @low_always = !!c.fetch(:low_always)
              @hold_boost = Float(c.fetch(:shift_hold_boost))
              @hold_limit = Float(c.fetch(:shift_hold_limit))
              @hold_rate = Float(c.fetch(:shift_hold_rate))
              @hold_wait = Integer(c.fetch(:shift_hold_wait))
              unless @hold_boost >= 1 && @hold_limit >= 0 && @hold_rate >= 0 && @hold_wait >= 1
                raise ArgumentError, 'Reverb shift hold boost must be at least 1, its limit and rate at least 0, and its wait at least 1 sample'
              end
              @hold_count = 0
              @hold_level = 0.0
              @hold_ref = 0.0
              @guard = Array.new(@n) { [0.0, 0.0] }
              guard_s = Float(c.fetch(:shift_guard))
              raise ArgumentError, 'Reverb shift guard time must be positive' unless guard_s > 0
              @guard_c = 1.0 - Math.exp(-1.0 / (guard_s * @rate))
              @sh_fade = Integer(c.fetch(:shift_fade))
              @sh_hold = Integer(c.fetch(:shift_hold))
              raise ArgumentError, 'Reverb shift fade must be at least 1 sample and the hold at least 0' if @sh_fade < 1 || @sh_hold < 0
              @fade = Fade.new(false, 0, 0)
              @dfade = Fade.new(false, 0, 0)
            end

            # See FastReverb::Network#process.
            def process(inputs, outputs, params, count)
              raise ArgumentError, "Need #{@n} inputs and outputs" unless inputs.length == @n && outputs.length == @n
              pcount = PARAM_COUNT + @sh_amounts + @dsh_amounts
              raise ArgumentError, "Need #{pcount} parameters" unless params.length == pcount

              ins = inputs.map { |v| signal(v) }
              par = params.map { |v| signal(v) }
              shift_par = par[PARAM_COUNT, @sh_amounts]
              dshift_par = par[PARAM_COUNT + @sh_amounts, @dsh_amounts]
              outs = outputs.map { |o| Array.new(count, 0.0) }
              x = Array.new(@n, 0.0)
              u = Array.new(@n, 0.0)
              finite_state

              count.times do |i|
                pos = @position
                diff_depth = at(par[0], i)
                fdn_depth = at(par[2], i)
                freeze = at(par[9], i)
                freeze = !(freeze > 0) ? 0.0 : (freeze > 1 ? 1.0 : freeze)

                if pos % LFO_STEP == 0
                  if @diff_mod
                    inc = at(par[1], i) / @rate
                    @dlfo.each { |l| lfo_step(l, @diff_shape, inc) }
                  end
                  if @fdn_mod && @feedback
                    inc = at(par[3], i) / @rate
                    @flfo.each { |l| lfo_step(l, @fdn_shape, inc) }
                  end
                end

                dmode = @stages > 0 ? fade_step(@dfade, fade_amount(dshift_par, i)) : 0
                dpos = @dfade.k.to_f / @sh_fade.to_f

                in_scale = 1.0 - freeze
                @n.times do |j|
                  x[j] = at(ins[j], i) * @in_gain[j] * in_scale
                end

                @stages.times do |s|
                  base = s * @n
                  @n.times do |j|
                    l = @diff[base + j]
                    l.buf[pos & l.mask] = f32(x[j])
                    d = @diff_delay[base + j]
                    d += diff_depth * (1.0 + @dlfo[base + j].value) if @diff_mod
                    d = clamp_delay(d, 0, l)
                    u[j] = read(l, pos, d) * @diff_pol[base + j]
                    next if dmode == 0

                    st = @dsh_state[base + j]
                    clear_shifter(st) if dmode == 2
                    v = u[j]
                    sv = FrequencyShifter.step_ruby(st, @sh_coeffs, @sh_sections, v, at(dshift_par[@dsh_from[base + j]], i) * @dsh_scale[base + j], 1.0, 1.0 / @rate)
                    u[j] = fade_mix(v, sv, dpos)
                  end

                  h = 1
                  while h < @n
                    a = 0
                    while a < @n
                      (a...(a + h)).each do |b|
                        p = u[b]
                        q = u[b + h]
                        u[b] = p + q
                        u[b + h] = p - q
                      end
                      a += h << 1
                    end
                    h <<= 1
                  end

                  @n.times do |k|
                    x[k] = u[@diff_order[base + k]] * @diff_scale
                  end
                end

                if !@feedback
                  @n.times { |j| outs[j][i] = f32(x[j]) }
                else
                  decay = at(par[15], i)
                  set_decay(decay) unless decay == @decay

                  size = at(par[10], i)
                  damp_hz = at(par[4], i)
                  hp_hz = at(par[5], i)
                  drive = at(par[6], i)
                  shimmer = at(par[7], i)
                  bits = at(par[11], i)

                  shift = fade_step(@fade, fade_amount(shift_par, i))
                  shift_a = @fade.k.to_f / @sh_fade.to_f
                  if shift == 2
                    @n.times do |j|
                      clear_shifter(@sh_state[j])
                      @drain[j] = 0.0
                      @top_st[j] = [0.0, 0.0, 0.0, 0.0]
                      @low_st[j] = [0.0, 0.0, 0.0, 0.0] unless @low_always
                      @guard[j] = [0.0, 0.0]
                    end
                  end

                  # (see the frozen hold in fast_reverb.c)
                  holding = (shift != 0 || shimmer > 0) && freeze >= 1.0
                  measure = shift != 0 || freeze > 0
                  hold_m = 1.0
                  level = 0.0
                  if holding
                    if @hold_count < @hold_wait
                      @hold_count += 1
                      @hold_ref = @hold_level if @hold_count == @hold_wait
                    elsif @hold_ref > 0 && @hold_level > 0
                      hold_m = (@hold_ref / @hold_level) ** @hold_rate
                      if hold_m > @hold_boost
                        hold_m = @hold_boost
                      elsif hold_m * @hold_boost < 1.0
                        hold_m = 1.0 / @hold_boost
                      end
                    end
                  else
                    @hold_count = 0
                  end

                  size = 0.0 unless size > 0
                  unless damp_hz == @damp_hz
                    @damp_hz = damp_hz
                    @damp_c = damp_hz > 0 ? 1.0 - Math.exp(-2.0 * Math::PI * damp_hz / @rate) : 1.0
                  end
                  unless hp_hz == @hp_hz
                    @hp_hz = hp_hz
                    @hp_c = hp_hz > 0 ? 1.0 - Math.exp(-2.0 * Math::PI * hp_hz / @rate) : 0.0
                  end
                  unless bits == @crush_bits
                    @crush_bits = bits
                    @crush_q = bits > 0 ? 2.0 ** (bits < 1 ? 1 + CRUSH_OFF_BITS * (1 - bits) : bits) : 0.0
                  end
                  shim_inc = 0.0
                  shim_dry = 1.0
                  shim_wet = 0.0
                  if shimmer > 0
                    shimmer = 1.0 if shimmer > 1
                    shim_inc = (at(par[8], i) - 1.0) / @shimmer_window
                    shim_dry = Math.sqrt(1.0 - shimmer)
                    shim_wet = Math.sqrt(shimmer)
                    unless @shim_at == [shimmer, freeze, hp_hz]
                      @shim_at = [shimmer, freeze, hp_hz]
                      @shim_drain_a = shimmer_drain(shimmer, freeze, hp_hz)
                      @shim_drain.map! { 0.0 } if @shim_drain_a == 0
                    end
                  else
                    shimmer = 0.0
                  end

                  # (see SHIM_GUARD_TIME in fast_reverb.c)
                  shim_m = 1.0
                  pow_read = pow_back = 0.0
                  if shimmer > 0 && !@shim_on
                    @shim_on = true
                    @shim_left = @shim_read = lines_power(pos)
                  end
                  if @shim_on
                    in_pow = 0.0
                    @n.times { |j| in_pow += x[j] * x[j] }
                    g2 = @gain_sq + (1.0 - @gain_sq) * freeze
                    @shim_left += (in_pow - (1.0 - g2) * @shim_left) / @loop_mean
                    over = @fdn_mod && fdn_depth > 0 ? SHIM_OVER_MODULATED : SHIM_OVER
                    if shimmer > 0 && @shim_back > @shim_read && @shim_read > over * (@shim_left + SHIM_QUIET)
                      t = @shim_read / (over * (@shim_left + SHIM_QUIET)) - 1.0
                      shim_m = 1.0 - (1.0 - @shim_read / @shim_back) * (t > 1.0 ? 1.0 : t)
                    end
                  end

                  @n.times do |j|
                    l = @fdn[j]
                    mod = @fdn_mod ? fdn_depth * @flfo[j].value : 0.0
                    d = clamp_delay(@loop[j] * size + mod, 1, l)
                    raw = v = read(l, pos, d)

                    if shimmer > 0
                      ph = @shim_phase[j] - shim_inc
                      ph -= ph.floor
                      @shim_phase[j] = ph
                      ph2 = ph + 0.5
                      ph2 -= 1.0 if ph2 >= 1.0
                      w = @shimmer_window
                      s1 = read(l, pos, clamp_delay(d + w * ph, 1, l))
                      s2 = read(l, pos, clamp_delay(d + w * ph2, 1, l))
                      shifted = s1 * half_sine(ph) + s2 * half_sine(ph2)
                      v = v * shim_dry + shifted * shim_wet
                      if @shim_drain_a > 0 && !(shift != 0 && @drain_c > 0)
                        dc = onepole(@shim_drain[j], @shim_drain_c, v)
                        @shim_drain[j] = dc
                        v -= dc * @shim_drain_a
                      end
                    end
                    if @shim_on
                      back = v * (@gain[j] + (1.0 - @gain[j]) * freeze)
                      pow_read += raw * raw
                      pow_back += back * back
                      v *= shim_m
                    end

                    pw = @guard[j]
                    # (see the bass cut in fast_reverb.c)
                    cut = @low_c && (shift != 0 || @low_always)
                    hi = v
                    lo = 0.0
                    if cut
                      hi = biquad(@low_c, @low_st[j], v)
                      lo = v - hi
                    end
                    if shift != 0
                      hi += lo * freeze if @low_always
                      sv = FrequencyShifter.step_ruby(@sh_state[j], @sh_coeffs, @sh_sections, hi, at(shift_par[@sh_from[j]], i) * @sh_scale[j], 1.0, 1.0 / @rate)
                      w = fade_mix(hi, sv, shift_a)
                      w = lo * (1.0 - shift_a) + w if @low_c && !@low_always
                      pw[0] = onepole(pw[0], @guard_c, v * v)
                      pw[1] = po = onepole(pw[1], @guard_c, w * w)
                      v = po > pw[0] ? w * Math.sqrt(pw[0] / po) : w
                    elsif cut
                      v = hi + lo * freeze
                    end

                    c = @damp_a ? @damp_a[j] : @damp_c
                    if c < 1.0
                      lp = @lp[j] + c * (v - @lp[j])
                      lp = 0.0 if lp.abs < FLUSH
                      @lp[j] = lp
                      v = lp + (v - lp) * freeze
                    end

                    if @hp_c > 0
                      hp = @hp[j] + @hp_c * (v - @hp[j])
                      hp = 0.0 if hp.abs < FLUSH
                      @hp[j] = hp
                      v = v - hp * (1.0 - freeze)
                    end

                    if shift != 0 && @drain_c > 0
                      dc = @drain[j] + @drain_c * (v - @drain[j])
                      dc = 0.0 if dc.abs < FLUSH
                      @drain[j] = dc
                      v = v - dc * shift_a
                    end
                    if shift != 0 && @top_c
                      y = biquad(@top_c, @top_st[j], v)
                      v = fade_mix(v, y, shift_a)
                    end
                    v = hold_limit(v * hold_m, @hold_limit) if holding
                    level += v * v if measure

                    v = drive_shape(v * drive) / drive if drive > 0
                    if @crush_q > 0
                      t = v * @crush_q
                      t = t < 0 ? -((-t).floor.to_f) : t.floor.to_f
                      v = t / @crush_q
                    end

                    g = @gain[j]
                    g += (1.0 - g) * freeze
                    u[j] = x[j] + v * g
                  end

                  if @shim_on
                    @shim_read = onepole(@shim_read, @shim_guard_c, pow_read)
                    @shim_back = onepole(@shim_back, @shim_guard_c, pow_back)
                  end
                  @hold_level = measure ? onepole(@hold_level, @guard_c, level) : 0.0

                  dot = 0.0
                  @n.times { |j| dot += @normal[j] * u[j] }
                  twice = 2.0 * dot
                  @n.times { |j| x[j] = u[j] - @normal[j] * twice }
                  @n.times do |j|
                    l = @fdn[j]
                    w = x[@order[j]]
                    l.buf[pos & l.mask] = w.abs < FLUSH ? 0.0 : Finite.value(f32(w))
                  end

                  @n.times do |j|
                    l = @fdn[j]
                    mod = @fdn_mod ? fdn_depth * @flfo[j].value : 0.0
                    d = clamp_delay(@tap[j] * size + mod, 0, l)
                    outs[j][i] = f32(read(l, pos, d))
                  end
                end

                @dlfo.each { |l| l.value += l.slope } if @diff_mod
                @flfo.each { |l| l.value += l.slope } if @fdn_mod && @feedback

                @position = pos + 1
              end

              dynamics(ins, par, outs, count) if @dynamics

              outputs.each_with_index do |o, j|
                o[0...count] = outs[j]
              end
              outputs
            end

            # The LFOs' current values, as FastReverb::Network#lfo_values.
            def lfo_values
              [@dlfo.map(&:value), @flfo.map(&:value)]
            end

            private

            # rev_finite in fast_reverb.c.
            def finite_state
              [@lp, @hp, @drain, @shim_drain, @shim_phase, *@guard, *@top_st, *@low_st, *@sh_state, *@dsh_state].each { |st| Finite.state!(st) }
              @env = Finite.value(@env)
              @hold = Finite.value(@hold)
              @dyn_gain = 1.0 unless @dyn_gain.finite?
              @shim_read = Finite.value(@shim_read)
              @shim_back = Finite.value(@shim_back)
              @shim_left = Finite.value(@shim_left)
              @hold_level = Finite.value(@hold_level)
              @hold_ref = Finite.value(@hold_ref)
              [*@dlfo, *@flfo].each do |l|
                l.value = Finite.value(l.value)
                l.slope = Finite.value(l.slope)
              end
            end

            # lines_power in fast_reverb.c.
            def lines_power(pos)
              sum = 0.0 # (not Array#sum, which compensates its rounding)
              @n.times do |j|
                l = @fdn[j]
                len = @loop[j].to_i
                p = 0.0
                1.upto(len) do |k|
                  v = l.buf[(pos - k) & l.mask]
                  p += v * v
                end
                sum += p / len if len > 0
              end
              sum
            end

            # measure_gains in fast_reverb.c.
            def measure_gains
              @gain_max = @gain.map(&:abs).max
              @gain_sq = 0.0
              @gain.each { |g| @gain_sq += g * g / @n }
              @shim_at = nil
            end

            # set_decay in fast_reverb.c.
            def set_decay(power)
              @decay = power
              p = power.nan? ? 1.0 : (power > 0 ? power : 0.0)
              @n.times do |j|
                g = @gain0[j]
                @gain[j] = p == 1.0 ? g : (g.abs ** p) * (g < 0 ? -1.0 : 1.0)
                next unless @damp_a
                c = @damp_a0[j]
                if p != 1.0 && @damp_jot
                  c = 1.0 - [(1.0 - c) * p, 0.999].min
                elsif p != 1.0
                  q = (c / (2.0 - c)) ** p
                  c = [2.0 * q / (1.0 + q), 0.001].max
                end
                @damp_a[j] = c
              end
              measure_gains
            end

            # shimmer_drain in fast_reverb.c.
            def shimmer_drain(shimmer, freeze, hp_hz)
              d = Math.sqrt(1.0 - shimmer)
              w = Math.sqrt(shimmer)
              mix = Math.sqrt(d * d + d * w * 8.0 / Math::PI + w * w * (1.0 + 2.0 / Math::PI))
              h = hp_hz > 0 ? SHIM_LOW_HZ / Math.sqrt(SHIM_LOW_HZ * SHIM_LOW_HZ + hp_hz * hp_hz) : 1.0
              if @low_c && @low_always
                t = @low_hz / SHIM_LOW_HZ
                h /= Math.sqrt(1.0 + t * t * t * t)
              end
              h += (1.0 - h) * freeze
              loop_gain = (@gain_max + (1.0 - @gain_max) * freeze) * mix * h
              (4.0 * (loop_gain - 1.0)).clamp(0.0, 1.0)
            end

            # A shifter state for FrequencyShifter.step_ruby (allpasses,
            # phase, flush count).
            def shifter_state
              Array.new(4 * @sh_sections, 0.0) + [0.0, 0]
            end

            # Clears a shifter's allpasses (the phase and flush count stay).
            def clear_shifter(st)
              (4 * @sh_sections).times { |k| st[k] = 0.0 }
            end

            # See fade_amount in fast_reverb.c.
            def fade_amount(sigs, i)
              sigs.each do |sig|
                hz = at(sig, i)
                return hz if hz != 0 && !hz.nan?
              end
              0.0
            end

            # See fade_step in fast_reverb.c.
            def fade_step(f, hz)
              if hz != 0 && !hz.nan?
                entered = !f.running
                f.running = true
                f.idle = 0
                f.k += 1 if f.k < @sh_fade
                return entered ? 2 : 1
              end
              return 0 unless f.running

              if f.idle < @sh_hold
                f.idle += 1
                return 1
              end
              f.k -= 1 if f.k > 0
              if f.k == 0
                f.running = false
                return 0
              end
              1
            end

            # See onepole_lp in fast_reverb.c (returns the new state).
            def onepole(state, c, v)
              lp = state + c * (v - state)
              lp.abs < FLUSH ? 0.0 : lp
            end

            # See double_is_tiny in include/mb_biquad.h.
            def tiny?(v)
              v < 1e-18 && v > -1e-18
            end

            # One sample of mb_biquad.h's biquad_filter with coefficients +k+
            # (b0, b1, b2, a1, a2) and state +t+ (x1, x2, y1, y2).
            def biquad(k, t, v)
              y = k[0] * v + k[1] * t[0] + k[2] * t[1] - k[3] * t[2] - k[4] * t[3]
              y = 0.0 if tiny?(y) && tiny?(t[2]) && tiny?(t[3])
              t[1] = t[0]
              t[0] = v
              t[3] = t[2]
              t[2] = y
              y
            end

            # See hold_limit in fast_reverb.c.
            def hold_limit(v, ceiling)
              knee = 0.5 * ceiling
              a = v.abs
              return v if !(ceiling > 0) || a <= knee

              u = (a - knee) / knee
              s = u >= 3.0 ? 1.0 : u * (27.0 + u * u) / (27.0 + 9.0 * u * u)
              y = knee + knee * s
              v < 0 ? -y : y
            end

            # See fade_mix in fast_reverb.c.
            def fade_mix(v, shifted, a)
              a >= 1.0 ? shifted : v + a * (shifted - v)
            end

            # See rev_dynamics in fast_reverb.c.
            def dynamics(ins, par, outs, count)
              env_c = Math.exp(-1.0 / (0.05 * @rate))
              duck_fall = Math.exp(-1.0 / (0.01 * @rate))
              duck_rise = Math.exp(-1.0 / (0.3 * @rate))
              gate_fall = Math.exp(-1.0 / (0.02 * @rate))
              gate_rise = Math.exp(-1.0 / (0.001 * @rate))

              count.times do |i|
                m = 0.0
                ins.each do |sig|
                  a = at(sig, i).abs
                  m = a if a > m
                end
                @env = m > @env ? m : @env * env_c
                @env = 0.0 if @env < FLUSH

                thr = at(par[14], i)
                duck = at(par[12], i)
                gate = at(par[13], i)
                above = @env > thr
                target = 1.0

                unless duck == @duck_db
                  @duck_db = duck
                  @duck_g = duck > 0 ? 10.0 ** (-duck / 20.0) : 1.0
                end
                target = @duck_g if above && duck > 0

                if gate > 0
                  if above
                    @hold = gate * @rate
                  elsif @hold > 0
                    @hold -= 1.0
                  end
                  target = 0.0 unless @hold > 0
                  c = target < @dyn_gain ? gate_fall : gate_rise
                else
                  c = target < @dyn_gain ? duck_fall : duck_rise
                end

                @dyn_gain = target + (@dyn_gain - target) * c
                @dyn_gain = target if (@dyn_gain - target).abs < FLUSH
                outs.each do |o|
                  o[i] = f32(o[i] * @dyn_gain)
                end
              end
            end

            def floats(c, key, len)
              v = c.fetch(key)
              raise ArgumentError, "Reverb config :#{key} needs #{len} values, got #{v.length}" unless v.length == len
              v.map { |f| Float(f) }
            end

            def indices(c, key, len, limit)
              v = c.fetch(key)
              raise ArgumentError, "Reverb config :#{key} needs #{len} values, got #{v.length}" unless v.length == len
              v = v.map { |i| Integer(i) }
              bad = v.find { |i| !i.between?(0, limit - 1) }
              raise ArgumentError, "Reverb config :#{key} index #{bad} out of range" if bad
              v
            end

            def line(need)
              cap = 16
              cap <<= 1 while cap < need + 4
              Line.new(Array.new(cap, 0.0), cap - 1)
            end

            def f32(x)
              [x].pack('f').unpack1('f')
            end

            # The C kernel reads Numerics as doubles and NArrays as float32.
            def signal(v)
              case v
              when nil
                0.0
              when Numeric
                v.to_f
              when Numo::NArray
                v = Numo::SFloat.cast(v.real) unless v.is_a?(Numo::SFloat)
                v.to_a
              else
                raise ArgumentError, "Invalid signal #{v.class}"
              end
            end

            def at(sig, i)
              sig.is_a?(Array) ? sig[i] : sig
            end

            # splitmix64 on the kernel's own state (+owner+ self) or an LFO's
            # one-element Array.
            def rand64(owner)
              if owner.equal?(self)
                z = @rng = (@rng + 0x9e3779b97f4a7c15) & MASK64
              else
                z = owner[0] = (owner[0] + 0x9e3779b97f4a7c15) & MASK64
              end
              z = ((z ^ (z >> 30)) * 0xbf58476d1ce4e5b9) & MASK64
              z = ((z ^ (z >> 27)) * 0x94d049bb133111eb) & MASK64
              z ^ (z >> 31)
            end

            def rand_signed(state)
              (rand64(state) >> 11) * (1.0 / 9007199254740992.0) * 2.0 - 1.0
            end

            def half_sine(p)
              t = 1.0 - (2.0 * p - 1.0).abs
              t2 = t * t
              t * (1.5707963267948966 - t2 * (0.6459640975062462 - t2 * (0.07969262624616703 - t2 * 0.004681754135318687)))
            end

            def shape(shape, l)
              p = l.phase
              case shape
              when 0, 1
                t = if p < 0.25
                  4.0 * p
                elsif p < 0.75
                  2.0 - 4.0 * p
                else
                  4.0 * p - 4.0
                end
                return t if shape == 1

                t2 = t * t
                t * (1.5707963267948966 - t2 * (0.6459640975062462 - t2 * (0.07969262624616703 - t2 * 0.004681754135318687)))
              when 2
                l.prev + (l.next_value - l.prev) * p
              else
                s = p * p * (3.0 - 2.0 * p)
                l.prev + (l.next_value - l.prev) * s
              end
            end

            def lfo_step(l, shape, inc)
              l.phase = Finite.value(l.phase + inc * l.scale * LFO_STEP)
              if !(l.phase < 1.0) || l.phase < 0
                if shape >= 2
                  while l.phase >= 1.0
                    l.phase -= 1.0
                    l.prev = l.next_value
                    l.next_value = rand_signed(l.rng)
                  end
                  l.phase = 0.0 if l.phase < 0
                else
                  l.phase = l.phase - 1.0 * l.phase.floor
                end
              end
              target = shape(shape, l)
              l.slope = (target - l.value) * (1.0 / LFO_STEP)
            end

            def read(l, pos, d)
              fl = d.floor.to_f
              di = fl.to_i
              t = d - fl
              b = l.buf
              m = l.mask
              return b[(pos - di) & m] if t == 0

              ym1 = b[(pos - di + 1) & m]
              y0 = b[(pos - di) & m]
              y1 = b[(pos - di - 1) & m]
              y2 = b[(pos - di - 2) & m]
              c1 = 0.5 * (y1 - ym1)
              c2 = ym1 - 2.5 * y0 + 2.0 * y1 - 0.5 * y2
              c3 = 0.5 * (y2 - ym1) + 1.5 * (y0 - y1)
              ((c3 * t + c2) * t + c1) * t + y0
            end

            def clamp_delay(d, lo, l)
              hi = l.mask.to_f - 3.0
              d = lo.to_f unless d >= lo
              d = hi if d > hi
              d = lo + 1.0 if d < lo + 1.0 && d != d.floor
              d
            end

            def drive_shape(u)
              case @drive_mode
              when 1
                u > 1.0 ? 1.0 : (u < -1.0 ? -1.0 : u)
              when 2
                t = (u + 1.0) * 0.25
                t -= Finite.floor(t)
                1.0 - 4.0 * (t - 0.5).abs
              else
                return 1.0 if u >= 3.0
                return -1.0 if u <= -3.0

                u * (27.0 + u * u) / (27.0 + 9.0 * u * u)
              end
            end
          end
        end
      end

      Kernels.register :reverb_network, c: MB::Sound::FastReverb::Network, ruby: Reverb::Network::RubyKernel
    end
  end
end
