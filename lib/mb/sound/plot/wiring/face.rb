module MB
  module Sound
    module Plot
      module Wiring
        # What a module looks like: its wave in the window (a shaper's and a
        # filter's with what went in, dim, behind it), a slow one's whole
        # note, and under it what it does (a shaper's curve, bright where
        # the signal goes; a filter's response, with its cutoff's travel).
        # Drawn into a Canvas, so the map, the neighborhood, and the lens
        # share it.
        module Face
          # Rows a wave over full scale spills past its box.
          SPILL = 1

          # Copies' waves drawn behind the first.
          COPIES = 6

          # The lowest level a response shows (dB).
          FLOOR = -42.0

          module_function

          # Draws +part+'s face in +w+ x +h+ cells, its curve in +curve_h+
          # rows below.  Returns [the scale's words for the title, ink].
          def draw(g, part, snap, x, y, w, h, curve_h: 0)
            return nil if part.wave.nil? || part.wave.length == 0

            words = part.slow ? note(g, part.wave, x, y, w, h, now: (snap.at + snap.span * 0.5) / part.wave.length) : scope(g, part, snap, x, y, w, h)
            if curve_h > 0 && part.curve
              part.curve.kind == :transfer ? transfer(g, part.curve, x, y + h, w, curve_h, seen: snap.window(part.input)) : response(g, part.curve, x, y + h, w, curve_h)
            end
            words
          end

          # A wave in the window, between the powers of two that hold it.
          def scope(g, part, snap, x, y, w, h)
            d = snap.window(part.wave) or return nil
            peak = d.abs.max.to_f
            over = part.over
            scale = over ? part.full : fit(peak)
            part.copies.first(COPIES).each { |c| (cw = snap.window(c)) && wave(g, cw, x, y, w, h, scale, :input, spill: over ? SPILL : 0) }
            back = snap.window(part.input) if %i[shaper filter].include?(part.kind)
            wave(g, back, x, y, w, h, fit(back.abs.max.to_f), :input) if back # (at its own scale: shape against shape)
            wave(g, d, x, y, w, h, scale, :wave, spill: over ? SPILL : 0)
            g.mark(1.0 - part.read_back.to_f / snap.span, x, y, w, h) if part.read_back && part.read_back < snap.span
            g.rule(x, y + h / 2, w) if h.odd?
            edges(g, x, y, w, h, scale) unless back || over
            return ["±#{Wiring.number(scale)}", :dim] unless over

            here = peak / scale # (the level shown, or the note's peak when that is elsewhere)
            [here > 1.001 ? format('%+.1f dB', 20 * Math.log10(here)) : format('peak %+.1f dB', over), :hot]
          end

          # The power of two that holds +peak+.
          def fit(peak)
            peak <= 1e-6 ? 1.0 : 2.0**Math.log2(peak * 0.999).ceil
          end

          def wave(g, d, x, y, w, h, scale, ink, spill: 0)
            tall = h + 2 * spill
            top = scale * tall / h
            g.line(d, x, y - spill, w, tall, -top, top, ink) do |_c, r, old|
              out = r < spill || r >= spill + h
              next nil if out && old.match?(/[[:alnum:]+.]/) # (a title stays readable)

              out ? :hot : ink
            end
          end

          # Where ±1 is, when the box holds more.
          def edges(g, x, y, w, h, scale)
            return if scale < 1.001

            [1.0, -1.0].each { |v| g.rule(x, y + ((scale - v) / (2 * scale) * h).floor.clamp(0, h - 1), w, '·', :dim, step: 2) }
          end

          # A slow signal: the whole note between its own ends, and where
          # the scopes look.
          def note(g, d, x, y, w, h, now:)
            lo, hi = d.minmax.map(&:to_f)
            lo = 0.0 if lo > 0 && lo < 0.3 * hi
            hi = lo + 1 if hi - lo < 1e-9
            room = (hi - lo) * 0.03
            g.line(d, x, y, w, h, lo - room, hi + room, :slow)
            g.mark(now, x, y, w, h)
            ['note', :dim]
          end

          # A transfer curve, in across and out up; +seen+ (what went in)
          # lights the part in use.
          def transfer(g, curve, x, y, w, h, seen: nil)
            top = curve.x.abs.max.to_f
            high = [curve.y.abs.max.to_f * 1.15, 1e-6].max
            lit = Array.new(w, 0)
            seen&.to_a&.each { |v| lit[((v / top + 1) / 2 * (w - 1)).round.clamp(0, w - 1)] += 1 }
            share = seen ? seen.length.to_f / w : 0
            g.line(spread(curve, w), x, y, w, h, -high, high, :curve) do |c, *|
              next :curve if seen.nil? || lit[c] > share * 0.15

              lit[c] > 0 ? :curve_mid : :curve_dim
            end
            axes(g, x, y, w, h)
          end

          # +curve+'s y at even steps of x across +w+ cells.
          def spread(curve, w)
            n = [2 * w, 64].max
            xs = curve.x.to_a
            ys = curve.y.to_a
            top = curve.x.abs.max.to_f
            k = 0
            Numo::SFloat.cast(Array.new(n) { |i|
              v = -top + 2 * top * i / (n - 1)
              k += 1 while k < xs.length - 2 && xs[k + 1] < v
              next Float::NAN if v < xs[0] - 1e-9 || v > xs[-1] + 1e-9

              t = xs[k + 1] == xs[k] ? 0 : (v - xs[k]) / (xs[k + 1] - xs[k])
              ys[k] + t.clamp(0, 1) * (ys[k + 1] - ys[k])
            })
          end

          def axes(g, x, y, w, h)
            g.set(x + w / 2, y + h / 2, '┼', :zero) if g.char(x + w / 2, y + h / 2) == ' '
            g.rule(x, y + h / 2, w)
            h.times { |r| g.set(x + w / 2, y + r, '│', :zero) if g.char(x + w / 2, y + r) == ' ' }
          end

          # A filter's response, 20 Hz to 20 kHz: its cutoff marked, and a
          # moving cutoff's travel as a bar at the bottom.
          def response(g, curve, x, y, w, h)
            f = curve.x
            n = f.gt(20_000.0).where.to_a.first || f.length
            db = Numo::SFloat.cast(curve.y[0...n].clip(FLOOR, nil))
            across = ->(hz) { (Math.log([hz, 1.0].max / f[0]) / Math.log(f[n - 1] / f[0])).clamp(0.0, 1.0) }
            top = [db.max.to_f + 3, 12].max
            g.line(db, x, y, w, h, FLOOR, top, :curve)
            g.mark(across.(curve.now), x, y, w, h)
            if curve.sweep
              a, b = curve.sweep.map { |hz| (across.(hz) * (w - 1)).round }
              (a..b).each { |k| g.set(x + k, y + h - 1, '▁', :mark) if g.char(x + k, y + h - 1) == ' ' }
            end
            g.rule(x, y + (top / (top - FLOOR) * h).floor.clamp(0, h - 1), w)
          end
        end
      end
    end
  end
end
