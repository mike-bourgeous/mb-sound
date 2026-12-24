module MB
  module Sound
    module Plot
      module Wiring
        # The map's layout: Plot::Graph's (columns, crossings, cable tracks,
        # feedback lanes) with room for a face in each box, the settings
        # below it, and the main inputs beside it.
        class Layout < Graph
          # A box with a +fw+ x +fh+ face and +ch+ rows of curve below;
          # +mains+ input slots come in beside the face.
          FaceBox = Data.define(:title, :ins, :outs, :kind, :fw, :fh, :ch, :mains)

          # The smallest and largest faces, and the most rows of curve.
          LEAST = [12, 3].freeze
          MOST = [44, 11].freeze
          MOST_CURVE = 7

          # The layout of +snap+ with the largest faces that fit +w+ x +h+
          # cells (+h+ nil: any height, with faces as the width gives them),
          # or nil when the smallest don't.  Width depends on the faces'
          # width and height on their height, all but the cables' tracks, so
          # two small layouts foretell the size and a few more settle it.
          def self.fit(snap, w, h)
            least = probe(snap, *LEAST)
            return nil if least.width > w || (h && least.height > h)

            wider = probe(snap, LEAST[0] + 1, LEAST[1])
            fw = LEAST[0] + (w - least.width) / [wider.width - least.width, 1].max
            fw = fw.clamp(LEAST[0], MOST[0])
            top = [MOST[1], fw / 2].min
            fh = top
            if h
              taller = probe(snap, fw, LEAST[1] + 2)
              rise = (taller.height - probe(snap, fw, LEAST[1]).height) / 2.0
              fh = (LEAST[1] + (h - least.height) / [rise, 1].max).floor.clamp(LEAST[1], top)
            end
            loop do
              m = probe(snap, fw, fh)
              wide = m.width > w
              tall = h && m.height > h
              unless wide || tall
                return new(snap, fw, fh) unless h && fh < top && probe(snap, fw, fh + 1).then { |t| t.height <= h && t.width <= w }

                fh += 1
                next
              end
              return new(snap, *LEAST) if fw == LEAST[0] && fh == LEAST[1]

              fw -= 1 if wide && fw > LEAST[0]
              fh -= 1 if (tall || (wide && fw == LEAST[0])) && fh > LEAST[1]
              top = fh # (never back up)
            end
          end

          # The size +snap+ takes with the smallest faces.
          def self.least(snap) = probe(snap, *LEAST).size

          # A layout that is only measured (no picture).
          def self.probe(snap, fw, fh) = new(snap, fw, fh, measure: true)

          def initialize(snap, fw, fh, measure: false)
            @measure = measure
            boxes = snap.parts.each_with_index.map do |p, i|
              mains = snap.into(i).select { |c| c.row.nil? }
              ins = mains.map { |c| Slot.new(name: :in, type: c.type, feedback: c.feedback) } + p.rows.map { |name, text| Slot.new(name: name, type: :control, value: text) }
              FaceBox.new(title: p.title, ins: ins, outs: [Out.new], kind: :node, fw: fw, fh: p.wave ? fh : [mains.length, 1].max, ch: p.curve ? [fh, MOST_CURVE].min : 0, mains: mains.length)
            end
            seen = Hash.new(0)
            wires = snap.cables.map do |c|
              slot = c.row ? boxes[c.to].mains + c.row : (seen[c.to] += 1) - 1
              Wire.new(from: c.from, to: c.to, in: slot, type: c.type, feedback: c.feedback)
            end
            super(boxes: boxes, wires: wires)
          end

          # The row of box +i+'s slot +k+ below its top.
          def slot_row(i, k)
            b = @boxes[i]
            k < b.mains ? 1 + ((k + 0.5) * b.fh / b.mains).floor : 1 + b.fh + b.ch + k - b.mains
          end

          attr_reader :rows, :runs

          private

          def picture
            super unless @measure
          end

          def box_sizes
            @titles = @boxes.map { |b| Graph.clip(b.title, b.fw - 2) }
            @bw = @boxes.map { |b| b.fw + 2 }
            @bh = @boxes.map { |b| b.fh + b.ch + b.ins.length - b.mains + 2 }
          end

          def slot_offset(i, row, side)
            return 0 if i >= @boxes.length

            side == :in ? slot_row(i, row) : 1 + @boxes[i].fh / 2
          end

          def draw_boxes
            wired = {}
            @wires.each_with_index { |w, k| wired[[w.to, w.in]] ||= k }
            leaves = @wires.to_h { |w| [w.from, true] }
            @boxes.each_with_index do |b, i|
              x = @nx[i]
              y = @ny[i]
              w = @bw[i]
              h = @bh[i]
              put_text(x, y, "┌ #{@titles[i]} #{'─' * (w - @titles[i].length - 4)}┐", :frame)
              put_text(x + 2, y, @titles[i], :title)
              (1...h - 1).each { |r| put_text(x, y + r, "│#{' ' * (w - 2)}│", :frame) }
              put_text(x, y + h - 1, "└#{'─' * (w - 2)}┘", :frame)
              b.ins.each_with_index do |s, k|
                row = y + slot_row(i, k)
                put(x, row, FRAME[:in], wire_style(wired[[i, k]])) if wired[[i, k]]
                next if k < b.mains

                value = Graph.clip(s.value.to_s, b.fw)
                put_text(x + 1, row, Graph.clip(s.name.to_s, [b.fw - value.length - 1, 0].max), :slot) if value.length < b.fw - 1
                put_text(x + w - 1 - value.length, row, value, :value)
              end
              put(x + w - 1, y + slot_offset(i, 0, :out), FRAME[:out], :frame) if leaves[i]
            end
          end
        end

        # The map (every module, or a neighborhood: any Snapshot).
        module Map
          module_function

          # The Drawing of +snap+ in at most +w+ x +h+ cells (+h+ nil: as
          # tall as it takes), or nil when it doesn't fit.  +picked+ is the
          # index of a box whose frame is lit.  With +less+ a diagram too
          # big for the cells is drawn without its modulators (a setting
          # still says how far it moves), then without its sums and
          # products too, saying so above it.
          def draw(snap, w, h, picked: nil, less: false)
            whole = parts_drawn(snap, parts_at(snap, snap.parts.each_index), w, h, picked)
            return whole if whole || !less

            heard = snap.heard
            shapers = heard.reject { |i| snap.parts[i].then { |p| p.kind == :mix || p.slow || p.one_sided? } } # (a trigger or a gesture's arithmetic is a modulator too)
            [[heard, 'modulators'], [shapers, 'modulators and mixing']].each do |keep, words|
              next if keep.empty? || keep.length == snap.parts.length

              title = "#{"#{snap.title}: " if snap.title}#{keep.length} of #{snap.parts.length} boxes, without #{words}"
              shown, at = snap.only(keep).with(title: title).folding # (what differed only in what moves it is alike now)
              d = parts_drawn(shown, parts_at(snap, keep, at), w, h, picked)
              return d if d
            end
            nil
          end

          # Where each part of +snap+ is among those shown: +keep+'s k-th is
          # the +at+[k]-th (nil: the k-th), the others are nowhere.
          def parts_at(snap, keep, at = nil)
            keep.each_with_index.with_object(Array.new(snap.parts.length)) { |(i, k), list| list[i] = at ? at[k] : k }
          end

          # +shown+ as a Drawing whose places are those of the parts +where+
          # says (#parts_at).
          def parts_drawn(shown, where, w, h, picked)
            top = shown.title ? 1 : 0
            layout = Layout.fit(shown, w, h && h - top) or return nil
            g = Canvas.new([layout.width, shown.title.to_s.length].max.clamp(1, w), layout.height + top)
            g.text(0, 0, shown.title, :title, w) if shown.title
            g.lay(layout.rows, layout.runs, 0, top)
            shown.parts.each_with_index { |p, i| face(g, shown, layout, i, p, top) }
            places = where.map { |i| i && layout.placements[i].then { |p| [p.x, p.y + top, p.w, p.h] } }
            light(g, *places[picked]) if picked && places[picked]
            g.drawing(title: shown.title, places: places)
          end

          def face(g, snap, layout, i, part, top)
            b = layout.boxes[i]
            at = layout.placements[i]
            words, ink = Face.draw(g, part, snap, at.x + 1, at.y + top + 1, b.fw, b.fh, curve_h: b.ch)
            if words
              x = at.x + at.w - 1 - words.length
              g.text(x, at.y + top, words, ink) if x > at.x + 2 + [part.title.length, b.fw - 2].min
            end
            # A gain folded into a cable is written where it arrives
            snap.into(i).select { |c| c.row.nil? }.each_with_index do |c, k|
              g.text(at.x + 1, at.y + top + layout.slot_row(i, k) + (b.fh > 1 ? 1 : 0), c.label, :value, b.fw) if c.label
            end
          end

          def light(g, x, y, w, h)
            h.times do |r|
              (r == 0 || r == h - 1 ? w.times : [0, w - 1]).each do |c|
                ch = g.char(x + c, y + r)
                g.set(x + c, y + r, ch, :picked) if ch&.match?(/[┌┐└┘─│]/)
              end
            end
          end
        end
      end
    end
  end
end
