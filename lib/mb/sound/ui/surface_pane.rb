module MB
  module Sound
    module UI
      module Panes
        # The control surface (control_surface.md): one row per control
        # row of the connected surface (`surface 'BCF2000'`), each control
        # with its name and value (faders and encoders 0..1 as a short bar
        # and a number; buttons lit, blinking, or held), the motors, and
        # the latest events as he moves things.  Slice 1 maps nothing yet:
        # the names are the controls' own.
        #
        # Reads the surface model's frozen snapshot (its own lock, never the
        # render lock), at the pane's rate.
        class Surface < Pane
          # Characters for one control.
          CELL = 9

          def initialize = super(:surface, rate: 10, height: 14, width: 76, title: 'surface', min_height: 2,
                                           description: 'the control surface: each control row with values, lights, held keys, and the latest events (surface "BCF2000" connects one)')

          def draw_body(c, _s, _state)
            con = SurfaceMethods.console
            link = con.link
            unless link
              c.puts ['no surface (surface "BCF2000" connects one; help :surface)', :dim]
              return
            end

            snap = link.model.snapshot
            head = "#{link.profile.name}#{' (gone)' if link.ended?}  motors #{snap[:motors] ? 'on' : 'off'}  in #{link.received} out #{link.feedback.sent}"
            y = 0
            c.text_fit(0, y, head, c.w, :name)
            y += 1
            if (m = con.mapper)
              c.text_fit(0, y, "#{m.title}#{"  #{m.message}" if m.message}", c.w, :key)
              y += 1
              y = mapped(c, y, m, snap)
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
            return if y >= c.h

            recent = snap[:recent].last(c.h - y)
            recent.reverse_each do |e|
              break if y >= c.h

              c.text_fit(0, y, e.to_s, c.w, e.type == :stray ? :warn : :dim)
              y += 1
            end
          end

          private

          # Two rows for a mapped focus: each column's param (fader; the
          # encoder's below when it differs: wide view) and value.
          def mapped(c, y, m, snap)
            cols = m.columns
            [[:fader, 1], [:encoder, 2]].each do |kind, i|
              break if y >= c.h

              x = c.text(0, y, (kind == :fader ? 'params' : 'encoders').ljust(8), :dim)
              cols.each do |n, fl, el|
                break if x + CELL > c.w

                label = kind == :fader ? (n == 8 ? fl || 'MASTER' : fl) : (el == fl ? nil : el)
                v = snap[:values][:"#{kind}#{n}"]
                text = label ? "#{label[0, CELL - 5]}#{v ? format(' %.2f', v)[1..] : ''}" : (kind == :fader ? '·' : '')
                c.text(x, y, text[0, CELL - 1].ljust(CELL - 1), label ? :name : :dim)
                x += CELL
              end
              y += 1
            end
            y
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
