module MB
  module Sound
    module Plot
      # What a drawing made of styled cells can do: print itself, save
      # itself, and write a window of itself into a screen's grid (a
      # Plot::Graph, a Wiring::Drawing).  The drawing keeps @width,
      # @height, @rows (a String per row), @ascii_rows, and @runs (per row,
      # [column, length, style] of the cells that aren't blank), and gives
      # #style_color(style, color).
      module CellDrawing
        # [width, height] in cells (the title and note lines included).
        def size
          [@width, @height]
        end

        # The drawing as lines of text with SGR codes for +color+ (a color
        # mode: :truecolor, :ansi256, :ansi16, :none; default the
        # terminal's), +glyphs+ :unicode or :ascii.
        def lines(color: nil, glyphs: :unicode)
          mode = (color || Terminal.color_mode).to_sym
          mode = :ansi256 if mode == :'256'
          grid = MB::Term::Cells.new([@width, 1].max, [@height, 1].max)
          draw(grid, x: 0, y: 0, color: mode != :none, glyphs: glyphs)
          grid.lines(mode).map(&:rstrip)
        end

        # The drawing as one String (see #lines).
        def to_s(**opts)
          lines(**opts).join("\n")
        end

        # Prints the drawing.  Returns nil.
        def show(io: $stdout, **opts)
          io.puts lines(**opts)
          nil
        end

        # Writes the drawing to +path+ by its extension: .txt (plain), .ans
        # (ANSI colors), .html (colored text in a page).  Returns +path+.
        def save(path, **opts)
          data =
            case File.extname(path).downcase
            when '.txt' then to_s(color: :none, **opts) + "\n"
            when '.ans' then to_s(color: :truecolor, **opts) + "\n"
            when '.html' then AnsiHtml.page(to_s(color: :truecolor, **opts), title: title || 'graph')
            else raise ArgumentError, "Unknown graph drawing extension in #{path.inspect} (.txt, .ans, .html)"
            end
          File.binwrite(path, data)
          path
        end

        # Shows the drawing when the console (Pry, IRB) prints it.
        def pretty_print(q)
          q.text("\n" + to_s)
        end

        # Draws the drawing's window from (+scroll+ column, row) into
        # +grid+ (MB::Term::Cells or a native grid) at cell (+x+, +y+),
        # at most +w+ x +h+ cells (default: the whole drawing), clipped to
        # the grid.  +color+ true resolves roles through the UI theme
        # (MB::Term::Themes, else ROLES), a Proc maps a role to [r, g, b],
        # false draws without colors.  Writes runs of cells (no terminal
        # bytes; the screen sends them).  Returns +grid+.
        def draw(grid, x:, y:, w: @width, h: @height, scroll: [0, 0], color: true, glyphs: :unicode)
          sx, sy = scroll
          sx = sx.to_i.clamp(0, [@width - 1, 0].max)
          sy = sy.to_i.clamp(0, [@height - 1, 0].max)
          rows = glyphs == :ascii ? @ascii_rows : @rows
          colors = {}
          [h, @height - sy].min.times do |r|
            row = rows[sy + r]
            gy = y + r
            @runs[sy + r].each do |rx, len, style|
              a = [rx, sx].max
              b = [rx + len, sx + w].min
              next if b <= a

              fg = colors.fetch(style) { colors[style] = style_color(style, color) }
              grid.put_run(x + a - sx, gy, row[a, b - a], fg, nil, 0)
            end
          end
          grid
        end

        # The runs of a grid's rows: +styles+ holds a style (or nil) per
        # cell, +w+ cells a row.
        def self.runs(styles, w)
          styles.each_slice(w).map { |row|
            x = 0
            row.chunk_while { |a, b| a == b }.filter_map { |cells|
              x += cells.length
              [x - cells.length, cells.length, cells[0]].freeze if cells[0]
            }.freeze
          }.freeze
        end
      end
    end
  end
end
