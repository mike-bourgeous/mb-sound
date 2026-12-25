module MB
  module Sound
    module Plot
      module Wiring
        # One module, large, the way a textbook draws it: a shaper's curve
        # with the wave that goes in below it and the one that comes out
        # beside it; FM as pitch, wave, and partials; a filter's response
        # over the partials that go in and come out; anything else as a
        # large scope.
        module Lens
          # The smallest lens.
          LEAST = [30, 12].freeze

          # The lowest partial shown (dB under the highest).
          FLOOR = -60.0

          # Columns kept for the scale at the end of the heading.
          SCALE = 14

          # Samples a spectrum reads.
          SPECTRUM = 16_384

          module_function

          # The Drawing of part +i+ of +snap+ in +w+ x +h+ cells.
          def draw(snap, i, w, h)
            part = snap.parts[i]
            g = Canvas.new([w, LEAST[0]].max, [h, LEAST[1]].max)
            if part.kind == :shaper && part.curve && snap.window(part.input) then shaper(g, snap, part)
            elsif part.kind == :osc && part.pitch && snap.window(part.wave) then fm(g, snap, part)
            elsif part.kind == :filter && part.curve && snap.window(part.input) then filter(g, snap, part)
            else large(g, snap, part)
            end
            g.drawing(title: part.title)
          end

          # The curve top left; out to its right, on the curve's own scale;
          # in below it, turned, so each instant goes up to the curve and
          # across to the output.
          def shaper(g, snap, part)
            input = snap.window(part.input)
            top = part.curve.x.abs.max.to_f
            cw = (g.width - 3) / 2
            rows = g.height - 3
            ch = (rows * 0.6).round | 1
            down = rows - ch
            heading(g, 0, 0, part.title, "in ±#{Wiring.number(top)}", cw)
            high = [part.curve.y.abs.max.to_f * 1.15, 1e-6].max
            g.text(cw + 3, 0, "out ±#{Wiring.number(snap.window(part.wave).abs.max.to_f)}", :title, g.width - cw - 3)
            Face.transfer(g, part.curve, 0, 1, cw, ch, seen: input)
            g.line(snap.window(part.wave), cw + 3, 1, g.width - cw - 3, ch, -high, high, :wave)
            g.rule(cw + 3, 1 + ch / 2, g.width - cw - 3)
            turned(g, input, 0, ch + 2, cw, down, top)
            down.times { |r| g.set(cw / 2, ch + 2 + r, '│', :zero) if g.char(cw / 2, ch + 2 + r) == ' ' }
            hot = input.abs.gt(1.0).count * 100.0 / input.length
            notes = [['in (time runs down)', :dim], ["over ±1 #{hot.round}% of the time", :text], ['bright on the curve:', :dim], ['where the signal is', :dim]]
            notes.first([down - 1, 0].max).each_with_index { |(s, ink), k| g.text(cw + 3, ch + 3 + k, s, ink, g.width - cw - 3) }
          end

          # +wave+ with time running down: +top+ at the right edge.
          def turned(g, wave, x, y, w, h, top)
            dots = Hash.new(0)
            last = nil
            (h * 4).times do |r|
              v = wave[(r * (wave.length - 1) / [h * 4 - 1, 1].max.to_f).round]
              px = ((v / top + 1) / 2 * (w * 2 - 1)).round.clamp(0, w * 2 - 1)
              a, b = [last || px, px].minmax
              (a..b).each { |c| dots[[c / 2, r / 4]] |= Wave::BITS[r % 4][c % 2] }
              last = px
            end
            dots.each { |(c, r), bits| g.set(x + c, y + r, (0x2800 | bits).chr('UTF-8'), :wave) }
          end

          # An oscillator whose pitch moves: the pitch, the wave it makes,
          # and the partials that adds up to.
          def fm(g, snap, part)
            pitch = snap.window(part.pitch)
            lo, hi = pitch.minmax.map(&:to_f)
            rows = g.height - 3
            a = [(rows * 0.3).round, 2].max
            b = [(rows * 0.4).round, 3].max
            c = rows - a - b
            heading(g, 0, 0, part.title, "pitch #{Wiring.number(lo)} to #{Wiring.number(hi)} Hz", g.width)
            room = [(hi - lo) * 0.02, 1e-3].max
            g.line(pitch, 0, 1, g.width, a, lo - room, hi + room, :slow)
            if lo < 0 && hi > 0
              g.rule(0, 1 + (hi / (hi - lo) * a).floor.clamp(0, a - 1), g.width, '┈', :dim)
              words = '┈ 0 Hz: below it the wave runs backward'
              g.text(g.width - words.length, 0, words, :dim) if g.width > words.length + 34
            end
            d = snap.window(part.wave)
            g.text(0, 1 + a, "wave ±#{Wiring.number(Face.fit(d.abs.max.to_f))}", :title)
            Face.wave(g, d, 0, 2 + a, g.width, b, Face.fit(d.abs.max.to_f), :wave)
            g.rule(0, 2 + a + b / 2, g.width)
            f, db = spectrum(part.wave, snap)
            base = snap.period ? snap.rate / snap.period : 100.0
            up = highest(f, db).clamp(base * 8, snap.rate / 2)
            g.text(0, 2 + a + b, "partials to #{hertz(up)} (#{FLOOR.round} dB at the bottom)", :title, g.width)
            bars(g, f, db, 0, 3 + a + b, g.width, c, up)
          end

          # The response, then the partials that went in (dim) and came out
          # under it on the same frequencies, then the waves.
          def filter(g, snap, part)
            rows = g.height - 3
            a = (rows * 0.4).round
            c = [(rows * 0.3).round, 3].max
            b = rows - a - c
            now = "#{hertz(part.curve.now)}#{" (#{part.curve.sweep.map { |v| hertz(v) }.join(' to ')})" if part.curve.sweep}"
            heading(g, 0, 0, part.title, "20 Hz to 20 kHz, cutoff #{now}", g.width)
            Face.response(g, part.curve, 0, 1, g.width, a)
            g.text(0, 1 + a, 'partials: in dim, out bright', :title, g.width)
            f, into = spectrum(part.input, snap, relative: false)
            _, out = spectrum(part.wave, snap, relative: false)
            top = [into.max, out.max].max.to_f + 3
            [[into, :input], [out, :wave]].each { |db, ink| g.line(across(f, db, 2 * g.width), 0, 2 + a, g.width, b, top + FLOOR, top, ink) }
            g.text(0, 2 + a + b, 'waves: in dim, out bright', :title, g.width)
            [[part.input, :input], [part.wave, :wave]].each do |wave, ink|
              d = snap.window(wave)
              Face.wave(g, d, 0, 3 + a + b, g.width, c, Face.fit(d.abs.max.to_f), ink)
            end
            g.rule(0, 3 + a + b + c / 2, g.width)
          end

          # Any module: its wave in the window, its settings, and the whole
          # note below.
          def large(g, snap, part)
            heading(g, 0, 0, part.title, part.slow ? 'the whole note' : "#{Wiring.number(snap.span * 1000.0 / snap.rate)} ms", g.width - SCALE)
            rows = part.rows.first([g.height / 4, 1].max)
            h = g.height - 1 - rows.length
            rows.each_with_index { |(name, text), k| g.text(0, g.height - rows.length + k, name, :text, g.width); g.text(name.length + 2, g.height - rows.length + k, text, :value, g.width - name.length - 2) }
            return g.text(0, 2, 'nothing could listen to it', :dim, g.width) unless part.wave

            if part.slow
              Face.draw(g, part, snap, 0, 1, g.width, h)
            else
              low = h / 3
              words, ink = Face.draw(g, part, snap, 0, 1, g.width, h - low - 1)
              g.text(g.width - words.length, 0, words, ink) if words
              g.text(0, h - low, 'the whole note', :title, g.width)
              peak = [part.wave.abs.max.to_f, 1e-6].max
              g.line(part.wave, 0, h - low + 1, g.width, low, -peak, peak, :slow)
              g.mark((snap.at + snap.span / 2.0) / part.wave.length, 0, h - low + 1, g.width, low)
            end
          end

          def heading(g, x, y, title, words, w)
            g.text(x, y, title, :title, w)
            g.text(x + title.length + 2, y, words, :dim, w - title.length - 2) if w - title.length > 4
          end

          def hertz(v) = v.abs >= 1000 ? "#{Wiring.number(v / 1000.0)} kHz" : "#{Wiring.number(v)} Hz"

          # [frequencies, dB] of +wave+ from the window on (dB under its
          # highest, or a full-scale sine's with +relative+ false).
          def spectrum(wave, snap, relative: true)
            n = [SPECTRUM, wave.length - snap.at].min
            f, db = Presets.spectrum_db(Numo::DFloat.cast(wave[snap.at...snap.at + n]), snap.rate, -140.0)
            [f, relative ? db - db.max : db]
          end

          # Where the highest partial above FLOOR + 12 is.
          def highest(f, db) = f[db.ge(FLOOR + 12).where.to_a.last || 0].to_f * 1.15

          # +db+ at +n+ even steps of log frequency, 20 Hz to 20 kHz: the
          # highest bin in each step, or between bins.
          def across(f, db, n)
            hz = Array.new(n + 1) { |k| 20.0 * 1000.0**(k / n.to_f) }
            res = f[1] - f[0]
            Numo::SFloat.cast(Array.new(n) { |k|
              a = ((hz[k] - f[0]) / res).clamp(0, f.length - 1.001)
              b = ((hz[k + 1] - f[0]) / res).clamp(0, f.length - 1)
              if b - a > 1 then db[a.ceil..b.floor].max
              else
                i = a.floor
                db[i] + (a - i) * (db[i + 1] - db[i])
              end
            })
          end

          # Partials as bars from 0 to +up+ Hz.
          def bars(g, f, db, x, y, w, h, up)
            res = f[1] - f[0]
            w.times do |k|
              a = (k * up / w / res).floor
              b = [((k + 1) * up / w / res).floor, a + 1].max
              next if a >= db.length

              cells = ((db[a...[b, db.length].min].max - FLOOR) / -FLOOR * h).clamp(0, h)
              h.times { |r| v = ((cells - r) * 8).round.clamp(0, 8); g.set(x + k, y + h - 1 - r, ' ▁▂▃▄▅▆▇█'[v], :wave) if v > 0 }
            end
          end
        end
      end
    end
  end
end
