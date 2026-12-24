module MB
  module Sound
    module Stage
      # Light on a grid of square dots, 2 across and 4 down in each character
      # cell: #light is a Numo::SFloat [rows * 4, columns * 2, 3], red, green,
      # and blue, 0 the ground and 1 full.
      #
      #     pic = Stage::Picture.new(80, 20)
      #     pic.trace(samples, x: 0, y: 0, w: 160, h: 80, pen: 6, rgb: [0.4, 1, 0.4])
      #     pic.draw(grid, x: 0, y: 0)
      #
      # Placing one in a screen is Plot::Graph's #draw (and the wiring
      # diagram's): `draw(grid, x:, y:)`, the picture made for its size first.
      # Not for more than one thread at a time.
      class Picture
        # What no light is mixed from, 0xRRGGBB (a dark cell itself stays the
        # terminal's own).
        GROUND = 0x0e1016

        # Colors are rounded to steps of this (of 255), so that light which
        # hardly moves sends no cells.
        STEP = 6

        attr_reader :columns, :rows, :light

        # +columns+ x +rows+ cells of dark, or around +light+.
        def initialize(columns, rows, light = nil)
          raise ArgumentError, "A picture is at least one cell (got #{columns}x#{rows})" unless columns > 0 && rows > 0

          @columns = columns
          @rows = rows
          @light = light || Numo::SFloat.zeros(rows * 4, columns * 2, 3)
        end

        # Its size in dots.
        def width = @columns * 2
        def height = @rows * 4

        # A dark one of the same size.
        def blank = Picture.new(@columns, @rows)

        def clear
          @light.fill(0)
          self
        end

        # True if +other+ is a picture of this size.
        def fits?(other) = other.is_a?(Picture) && other.columns == @columns && other.rows == @rows

        # Puts +cover+ (a 2D SFloat, 0..1 a dot) in, its corner at dot (+x+,
        # +y+), fractions allowed.  The brighter light wins.
        def stamp(cover, x, y, rgb)
          Kernels.light_stamp(@light, cover, x, y, rgb)
          self
        end

        # Draws +data+ (a 1D SFloat, -1..1) as a line +pen+ dots thick in +w+
        # x +h+ dots at (+x+, +y+).
        def trace(data, x: 0, y: 0, w: width, h: height, lo: -1.0, hi: 1.0, pen: 4, rgb: [1.0, 1.0, 1.0])
          Kernels.light_trace(@light, data, x, y, w, h, lo, hi, pen, rgb)
          self
        end

        # Adds +other+ (a picture of this size): the brighter light wins.
        def add(other)
          Kernels.light_over(@light, @light, other.light, SAME)
          self
        end
        SAME = [1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0].freeze

        # Writes +text+ in letters +w+ x +h+ dots, its corner at dot (+x+,
        # +y+), in +color+ (see Stage.rgb), or in a color for each character
        # (+roles+).  A block may move a letter: it gets the letter's place in
        # the line and returns [across, down] in dots.
        def write(text, x, y, w, h, color: :text, roles: nil, light: 1.0)
          cw = [w.round, 1].max
          ch = [h.round, 1].max
          return self if cw > width * 2 || ch > height * 4 # (one letter larger than the picture shows nothing)

          rgbs = Hash.new { |all, c| all[c] = Stage.rgb(c).map { |v| v * light } }
          text.each_char.with_index do |char, i|
            next if char == ' '

            dx, dy = yield(i) if block_given?
            stamp(Letters.cover(char, cw, ch), x + i * w + (dx || 0), y + (dy || 0), rgbs[roles ? roles[i] : color])
          end
          self
        end

        # Writes its cells into +grid+ (MB::Term::Cells or a native grid) from
        # cell (+x+, +y+), clipped.  Returns +grid+.
        def draw(grid, x: 0, y: 0, ground: GROUND, step: STEP)
          if grid.is_a?(MB::Term::Cells)
            LightRuby.cells(grid, @light, x, y, ground, step)
          else
            Kernels.light_cells(grid, @light, x, y, ground, step)
          end
          grid
        end

        # Its lines of text, with SGR codes for +mode+ (:none, :truecolor,
        # :ansi256).
        def lines(mode = :truecolor) = draw(Kernels.cell_grid.new(@columns, @rows)).lines(mode)

        def inspect = "#<Stage::Picture #{@columns}x#{@rows} cells>"
      end
    end
  end
end
