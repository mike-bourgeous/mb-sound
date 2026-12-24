module MB
  module Sound
    module UI
      module Panes
        # The control surface (control_surface.md): with a mapping, the
        # same picture `surface.map` prints (Surface::PanelMap: columns 1-8
        # with each param's name and its value in its unit, the key rows
        # with lit keys marked, the page and user keys as 2x2 groups at the
        # side), live; without one, each control row with its values and
        # lights.  Then the latest events as he moves things.
        #
        # Reads the surface model's frozen snapshot (its own lock, never the
        # render lock) and the mapper's published state (its value texts are
        # worked out on the mapper's side, never here), at the pane's rate.
        class Surface < Pane
          # Characters for one control.
          CELL = 9

          def initialize = super(:surface, rate: 10, height: 16, width: 100, title: 'surface', min_height: 2,
                                           description: 'the control surface: each control row with values, lights, held keys, and the latest events (surface "BCF2000" connects one)')

          def draw_body(c, _s, _state)
            con = SurfaceMethods.console
            link = con.link
            unless link
              s = Session.current
              lines = s.respond_to?(:controls) ? s.controls.column_lines : []
              return lines.first(c.h).each_with_index { |l, y| c.text_fit(0, y, l, c.w, :name) } unless lines.empty?

              c.puts ['no surface (surface "BCF2000" connects one; help :surface)', :dim]
              return
            end

            snap = link.model.snapshot
            head = "#{link.profile.name}#{' (gone)' if link.ended?}  motors #{snap[:motors] ? 'on' : 'off'}  in #{link.received} out #{link.feedback.sent}"
            y = 0
            c.text_fit(0, y, head, c.w, :name)
            y += 1
            if (m = con.mapper)
              MB::Sound::Surface::PanelMap.rows(m, width: c.w, snapshot: snap).each do |segs|
                break if y >= c.h

                x = 0
                segs.each do |text, role|
                  break if x >= c.w

                  x = c.text(x, y, text[0, c.w - x], role)
                end
                y += 1
              end
              return draw_recent(c, y, snap)
            end
            rows(link).each do |role, controls|
              break if y >= c.h

              x = c.text(0, y, role.to_s.ljust(8), :dim)
              controls.each do |ctl|
                break if x + CELL > c.w

                cell(c, x, y, ctl, snap)
                x += CELL
              end
              y += 1
            end
            draw_recent(c, y, snap)
          end

          private

          # The latest events, newest first, in the rows left.
          def draw_recent(c, y, snap)
            return if y >= c.h

            recent = snap[:recent].last(c.h - y)
            recent.reverse_each do |e|
              break if y >= c.h

              c.text_fit(0, y, e.to_s, c.w, e.type == :stray ? :warn : :dim)
              y += 1
            end
          end

          # The controls by role, in the profile's order.
          def rows(link)
            link.profile.controls.group_by(&:role)
          end

          def cell(c, x, y, ctl, snap)
            if ctl.button?
              held = snap[:pressed].include?(ctl.id)
              led = snap[:leds][ctl.id] || :off
              mark = held ? '■' : { off: '·', on: '●', slow: '◐', fast: '◑' }[led]
              role = held ? :key : (led == :off ? :dim : :warn)
              c.text(x, y, "#{mark}#{ctl.index}".ljust(CELL - 1), role)
            else
              v = snap[:values][ctl.id]
              quiet = snap[:quiet].include?(ctl.id)
              text = v.nil? ? "#{ctl.index}:----" : "#{ctl.index}:#{format('%.3f', v)}"
              c.text(x, y, text.ljust(CELL - 1), quiet ? :key : :name)
            end
          end
        end
      end
    end
  end
end
