module MB
  module Sound
    module Stage
      # The Ruby mirrors of FastUI::Light (ext/mb/sound/fast_ui/light.c), the
      # same light and the same cells, registered beside it as the kernels
      # light_cells, light_stamp, light_trace, light_fuzz, light_crumble, and
      # light_over (MB::Sound::Kernels).  What each does is said there; far
      # too slow to play from, and made to be read.
      module LightRuby
        # Below this a cell stays empty.
        DARK = 0.03

        # Braille dot bits by dot, row by row.
        BITS = [0x01, 0x08, 0x02, 0x10, 0x04, 0x20, 0x40, 0x80].freeze

        MASK = 0xffffffff

        module_function

        # Writes picture +light+ into +grid+ at cell (+x+, +y+).
        def cells(grid, light, x, y, ground, step)
          h, w = size(light)
          raise ArgumentError, "A picture is a whole number of cells, 2 dots by 4 (got #{w}x#{h} dots)" unless w % 2 == 0 && h % 4 == 0
          raise ArgumentError, "The color step is 1..64 (got #{step})" unless step.between?(1, 64)

          under = [(ground >> 16) & 255, (ground >> 8) & 255, ground & 255]
          p = light.to_a
          (h / 4).times do |cy|
            next unless (y + cy).between?(0, grid.height - 1)
            (w / 2).times do |cx|
              next unless (x + cx).between?(0, grid.width - 1)
              dots = Array.new(8) { |k| p[cy * 4 + k / 2][cx * 2 + k % 2].map { |c| unit(c) } }
              char, fg, bg = cell(dots)
              fg &&= pack(fg, under, step)
              bg &&= pack(bg, under, step)
              char, bg = '█', nil if char == '▀' && fg == bg
              grid.put_run(x + cx, y + cy, char, fg, bg, 0)
            end
          end
          nil
        end

        # The character, color, and ground (light, or nil) that show 8 dots.
        def cell(dots)
          b = dots.map { |d| bright(d) }
          top = b.reduce(0.0) { |m, v| max2(m, v) }
          return [' ', nil, nil] if top < DARK

          halves = [dots[0, 4], dots[4, 4]].map { |d| Array.new(3) { |c| (d[0][c] + d[1][c] + d[2][c] + d[3][c]) / 4.0 } }
          half_loss = 0.0
          2.times { |t| 3.times { |c| 4.times { |k| half_loss += (dots[t * 4 + k][c] - halves[t][c])**2 } } }

          lit = b.map { |v| v > top * 0.5 }
          on, off = [true, false].map { |is|
            n = lit.count(is)
            Array.new(3) { |c|
              sum = 0.0
              8.times { |k| sum += dots[k][c] if lit[k] == is }
              n > 0 ? sum / n.to_f : 0.0
            }
          }
          dot_loss = 0.0
          8.times { |k| 3.times { |c| dot_loss += (dots[k][c] - (lit[k] ? on : off)[c])**2 } }
          if dot_loss < half_loss * 0.6
            code = 8.times.sum { |k| lit[k] ? BITS[k] : 0 }
            return [(0x2800 + code).chr('UTF-8'), on, bright(off) < DARK ? nil : off]
          end

          up, down = halves.map { |t| bright(t) >= DARK }
          return ['▀', halves[0], halves[1]] if up && down
          return ['▀', halves[0], nil] if up
          return ['▄', halves[1], nil] if down
          [' ', nil, nil]
        end

        # Puts +cover+ in +rgb+ into the picture, its corner at dot (+x+, +y+).
        def stamp(light, cover, x, y, rgb)
          h, w = size(light, write: true)
          raise ArgumentError, 'The cover must be a contiguous 2D Numo::SFloat' unless cover.instance_of?(Numo::SFloat) && cover.ndim == 2 && cover.contiguous?

          x = x.to_f
          y = y.to_f
          ch, cw = cover.shape
          return nil if !x.finite? || !y.finite? || x.abs > 1e6 || y.abs > 1e6 || cw == 0 || ch == 0 || w * h == 0

          a = cover.to_a
          at = ->(r, c) { r.between?(0, ch - 1) && c.between?(0, cw - 1) ? a[r][c] : 0.0 }
          x0 = x.floor
          y0 = y.floor
          fx = x - x0
          fy = y - y0
          (0..ch).each do |r|
            next unless (y0 + r).between?(0, h - 1)
            (0..cw).each do |c|
              next unless (x0 + c).between?(0, w - 1)
              v = (at[r, c] * (1.0 - fx) + at[r, c - 1] * fx) * (1.0 - fy) + (at[r - 1, c] * (1.0 - fx) + at[r - 1, c - 1] * fx) * fy
              brighten(light, y0 + r, x0 + c, rgb, v) if v > 0.0
            end
          end
          nil
        end

        # Draws +data+ as a line +pen+ dots thick.
        def trace(light, data, x, y, w, h, lo, hi, pen, rgb)
          lh, lw = size(light, write: true)
          raise ArgumentError, 'The data must be a contiguous 1D Numo::SFloat' unless data.instance_of?(Numo::SFloat) && data.ndim == 1 && data.contiguous?
          raise ArgumentError, 'The pen is a positive number of dots' unless pen > 0

          pen = [pen.to_f, h.to_f].min
          n = data.size
          return nil if n == 0 || w <= 0 || h <= 0 || !(hi > lo) || lw * lh == 0

          d = data.to_a
          half = pen / 2.0
          w.times do |c|
            next unless (x + c).between?(0, lw - 1)
            i0 = ((c + 0.5 - half) * n.to_f / w.to_f).floor.clamp(0, nil)
            i1 = (((c + 0.5 + half) * n.to_f / w.to_f).floor + 1).clamp(nil, n - 1)
            under = i0 <= i1 ? d[i0..i1].reject(&:nan?) : []
            next if under.empty?

            span = h.to_f - pen
            top = unit((hi - under.max) / (hi - lo).to_f) * span
            bot = unit((hi - under.min) / (hi - lo).to_f) * span + pen
            r = top.floor
            while r < h && r < bot
              v = [r + 1.0, bot].min - max2(r.to_f, top)
              brighten(light, y + r, x + c, rgb, v) if v > 0.0 && (y + r).between?(0, lh - 1)
              r += 1
            end
          end
          nil
        end

        # +light+ with loose dots and a glow around it, into +out+.
        def fuzz(out, light, amount, reach, seed, step, rgb)
          h, w = pair(out, light)
          raise ArgumentError, 'The reach is a positive number of dots' unless reach > 0

          return nil if light.empty?

          out[true, true, true] = light
          d = distances(light, w, h)
          h.times do |y|
            w.times do |x|
              i = y * w + x
              next if d[i] <= 0 || d[i] > reach * 7.0

              part = Math.exp(-d[i] / reach) * amount
              v = part * part * 0.28
              if d[i] > 2
                turn = (step + draw(seed, i, MASK) % 10).div(10)
                v = max2(v, 0.35 + 0.65 * unit(part * 1.4)) if draw01(seed, i, turn) < part * 0.9
              end
              brighten(out, y, x, rgb, v)
            end
          end
          nil
        end

        # How far each dot is from the nearest lit one.
        def distances(light, w, h)
          d = light.to_a.flatten(1).map { |p| bright(p) > 0.4 ? 0.0 : 10000.0 }
          pass = ->(ys, xs, by) {
            ys.each { |y| xs.each { |x|
              m = d[y * w + x]
              by.each { |dy, dx, far|
                next unless (y + dy).between?(0, h - 1) && (x + dx).between?(0, w - 1)
                v = d[(y + dy) * w + x + dx] + far
                m = v if v < m
              }
              d[y * w + x] = m
            } }
          }
          pass.((0...h), (0...w), [[0, -1, 1.0], [-1, 0, 1.0], [-1, -1, 1.5], [-1, 1, 1.5]])
          pass.((0...h).to_a.reverse, (0...w).to_a.reverse, [[0, 1, 1.0], [1, 0, 1.0], [1, 1, 1.5], [1, -1, 1.5]])
          d
        end

        # +light+ falling to dust as +gone+ goes from 0 to 1, into +out+.
        def crumble(out, light, gone, seed)
          h, w = pair(out, light)
          return nil if light.empty?

          gone = unit(gone.to_f)
          out.fill(0)
          keep = 1.0 - 0.72 * gone
          light.to_a.flatten(1).each_with_index do |p, i|
            next if bright(p) < DARK || draw01(seed, i, 0) > keep

            go = gone * gone * (6.0 + 44.0 * draw01(seed, i, 1))
            way = draw01(seed, i, 2) * 2.0 * Math::PI
            x = i % w + (Math.cos(way) * go + 0.5).floor
            y = i / w + (Math.sin(way) * go * 0.6 + 0.5).floor
            brighten(out, y, x, p) if x.between?(0, w - 1) && y.between?(0, h - 1)
          end
          nil
        end

        # The brighter of +a+ and +b+, +b+ through +matrix+, into +out+.
        def over(out, a, b, matrix)
          size(out, write: true)
          raise ArgumentError, 'Pictures of different sizes' unless out.shape == a.shape && a.shape == b.shape
          raise ArgumentError, 'A color matrix is 9 numbers' unless matrix.length == 9

          return nil if a.empty?

          rows = matrix.each_slice(3).to_a
          list = b.to_a.flatten(1).zip(a.to_a.flatten(1)).map { |q, p|
            Array.new(3) { |c| max2(p[c], rows[c][0] * q[0] + rows[c][1] * q[1] + rows[c][2] * q[2]) }
          }
          out[true, true, true] = Numo::SFloat[*list].reshape(*out.shape)
          nil
        end

        def size(light, write: false)
          unless light.instance_of?(Numo::SFloat) && light.ndim == 3 && light.shape[2] == 3 && light.contiguous?
            raise ArgumentError, "A picture's light must be a contiguous Numo::SFloat of [rows * 4, columns * 2, 3]"
          end
          raise FrozenError, "can't modify frozen #{light.class}" if write && light.frozen?
          light.shape[0, 2]
        end

        def pair(out, light)
          size(out, write: true)
          raise ArgumentError, 'Pictures of different sizes' unless size(light) == out.shape[0, 2]
          raise ArgumentError, 'The result needs a picture of its own' if out.equal?(light)
          light.shape[0, 2]
        end

        def max2(a, b) = a > b ? a : b
        def bright(p) = max2(max2(p[0], p[1]), p[2])
        def unit(v) = v > 0.0 ? (v < 1.0 ? v : 1.0) : 0.0

        # Raises dot (+x+, +y+) of +light+ to +rgb+ times +v+.
        def brighten(light, y, x, rgb, v = 1.0)
          3.times { |c|
            n = v * rgb[c]
            light[y, x, c] = n if n > light[y, x, c]
          }
        end

        def pack(rgb, under, step)
          r, g, b = Array.new(3) { |c| [((under[c] + (255.0 - under[c]) * unit(rgb[c])) / step + 0.5).floor * step, 255].min }
          (r << 16) | (g << 8) | b
        end

        def mix32(h)
          h ^= h >> 16
          h = (h * 0x85ebca6b) & MASK
          h ^= h >> 13
          h = (h * 0xc2b2ae35) & MASK
          h ^ (h >> 16)
        end

        # A number from the seed, the dot, and a count, whatever was drawn
        # before.
        def draw(seed, dot, count)
          a = mix32(((seed & MASK) + 0x9e3779b1) & MASK)
          mix32(mix32(a ^ dot) ^ (((count & MASK) * 0x9e3779b1) & MASK))
        end

        def draw01(seed, dot, count) = draw(seed, dot, count) / 4294967296.0
      end

      {
        cells: 'writes into a grid; fast_ui_light_spec.rb compares C and Ruby cell for cell',
        stamp: nil, trace: nil, fuzz: nil, crumble: nil, over: nil,
      }.each { |name, why|
        Kernels.register :"light_#{name}", c: FastUI::Light.method(name), ruby: LightRuby.method(name), group: :fast_ui,
                         check: why || 'writes into its picture; fast_ui_light_spec.rb compares C and Ruby dot for dot'
      }
    end
  end
end
