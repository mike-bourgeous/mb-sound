module MB
  module Sound
    module Plot
      module Wiring
        # Every module a strip across the whole width, one above the other
        # on one time axis (what goes in and what comes out line up
        # exactly), the cables in a gutter at the left, as `git log --graph`
        # draws branches.  Fits a narrow terminal; as tall as it takes.
        module Strips
          # Rows of a strip's wave and of its curve.
          ROWS = 5
          CURVE = 5

          # One output's cables of one look: its lane in the gutter, the
          # part it leaves, and those it reaches.
          Net = Struct.new(:lane, :from, :to, :type, :feedback)

          # [upright, level, top corner, bottom corner, tee, ink].
          LOOKS = { audio: ['│', '─', '┌', '└', '├', :text], control: ['┆', '┄', '┌', '└', '├', :slow], feedback: ['║', '═', '╔', '╚', '╠', :hot] }.freeze

          module_function

          def draw(snap, w)
            nets = lanes(snap)
            gutter = 2 * (nets.map(&:lane).max || -1) + 4
            tops = []
            y = 0
            sizes = snap.parts.map { |p| [p.wave ? ROWS : 0, p.curve ? CURVE : 0] }
            sizes.each { |s| tops << y; y += s.sum + 1 }
            g = Canvas.new([w, gutter + 20].max, y)
            nets.each { |n| cable(g, n, n.feedback ? LOOKS[:feedback] : LOOKS.fetch(n.type, LOOKS[:audio]), tops[n.from] + sizes[n.from].sum, n.to.map { |i| tops[i] }, gutter) }
            snap.parts.each_with_index { |p, i| strip(g, snap, i, p, gutter, tops[i], *sizes[i]) }
            g.drawing(title: snap.title, places: tops.each_with_index.map { |t, i| [gutter, t, g.width - gutter, sizes[i].sum + 1] })
          end

          # Each net in the first lane that is free from its first strip to
          # its last.
          def lanes(snap)
            taken = []
            snap.cables.group_by { |c| [c.from, c.feedback, c.type] }.map { |(from, fb, type), list| Net.new(nil, from, list.map(&:to).uniq, type, fb) }
                .sort_by { |n| [[n.from, *n.to].min, n.from] }.each do |n|
              a, b = [n.from, *n.to].minmax
              n.lane = (0..).find { |k| (taken[k] ||= []).none? { |x, y| a < y && x < b } }
              taken[n.lane] << [a, b]
            end
          end

          def cable(g, net, look, out, ins, gutter)
            up, level, top, bottom, tee, ink = look
            x = net.lane * 2
            first, last = [out, *ins].minmax
            (first..last).each { |r| g.set(x, r, up, ink) if g.char(x, r) == ' ' }
            [out, *ins].uniq.each do |r|
              g.set(x, r, r == first ? top : r == last ? bottom : tee, ink)
              g.rule(x + 1, r, gutter - x - 2, level, ink)
              g.set(gutter - 1, r, r == out ? level : '▸', ink)
            end
          end

          def strip(g, snap, i, part, x, y, h, curve_h)
            w = g.width - x
            words, ink = Face.draw(g, part, snap, x, y + 1, w, h, curve_h: curve_h)
            gains = snap.into(i).filter_map { |c| "in #{c.label}" if c.label }
            g.text(x, y, part.title, :title, w - words.to_s.length - 1)
            g.text(x + part.title.length + 2, y, [*part.rows.map { |r| r.join(' ') }, *gains].join('  '), :value, w - part.title.length - 3 - words.to_s.length)
            g.text(g.width - words.length, y, words, ink) if words
          end
        end
      end
    end
  end
end
