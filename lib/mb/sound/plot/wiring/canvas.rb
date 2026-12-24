module MB
  module Sound
    module Plot
      module Wiring
        # The cells faces and lenses draw into: a character and an ink (a
        # role in INKS) per cell, made into a Drawing once done.
        class Canvas
          # Ink => [color in the default UI theme, UI role in the others].
          INKS = {
            wave: [[130, 230, 140], :ok], input: [[95, 110, 125], :dim], slow: [[120, 175, 235], :title],
            zero: [[62, 72, 84], :dim], hot: [[255, 85, 75], :bad], mark: [[185, 130, 255], :band_mod],
            curve: [[255, 200, 110], :warn], curve_mid: [[190, 150, 88], :warn], curve_dim: [[120, 98, 66], :dim],
            text: [[208, 208, 208], :text], dim: [[120, 128, 136], :dim], title: [[215, 215, 175], :name],
            value: [[95, 215, 255], :key], picked: [[95, 215, 255], :key],
          }.freeze

          # Plot::Graph's picture styles in these inks.
          GRAPH_INKS = {
            frame: :dim, title: :title, slot: :text, slot_off: :dim, value: :value, note: :dim, port: :value,
            audio: :text, control: :title, notes: :mark, feedback: :hot, skip_audio: :dim, skip_control: :dim, skip_notes: :dim,
          }.freeze

          BRAILLE = (0x2801..0x28ff)

          attr_reader :width, :height, :chars, :inks

          def initialize(width, height)
            @width = width
            @height = height
            @chars = Array.new(width * height, ' ')
            @inks = Array.new(width * height)
          end

          def set(x, y, char, ink)
            return if x < 0 || y < 0 || x >= @width || y >= @height

            i = y * @width + x
            @chars[i] = char
            @inks[i] = char == ' ' ? nil : ink
          end

          def char(x, y)
            x < 0 || y < 0 || x >= @width || y >= @height ? nil : @chars[y * @width + x]
          end

          # Writes +str+, cut to +max+ columns with an ellipsis.
          def text(x, y, str, ink, max = nil)
            str = Graph.clip(str, max) if max
            str.to_s.each_char.with_index { |c, k| set(x + k, y, c, ink) } unless max && max <= 0
          end

          # Draws +wave+ (samples) as a Braille line in +w+ x +h+ cells from
          # (+x+, +y+), +lo+ to +hi+ bottom to top, over what is there: dots
          # join a line already in a cell.  A block may give the ink of a
          # cell from its [column, row, character there] (nil: leave it).
          def line(wave, x, y, w, h, lo, hi, ink)
            return if w <= 0 || h <= 0

            t = Kernels.cell_grid.new(w, h)
            Wave.draw(t, wave, x: 0, y: 0, w: w, h: h, lo: lo, hi: hi, fg: -1)
            h.times do |r|
              w.times do |c|
                ch = t.char(c, r)
                next if ch == ' ' || ch.nil?

                old = char(x + c, y + r) or next
                use = block_given? ? yield(c, r, old) : ink
                next unless use

                ch = (0x2800 | (old.ord & 0xff) | (ch.ord & 0xff)).chr('UTF-8') if BRAILLE.cover?(old.ord) && BRAILLE.cover?(ch.ord)
                set(x + c, y + r, ch, use)
              end
            end
          end

          # A dotted upright at +part+ (0..1) of +w+ columns, where nothing
          # else is drawn.
          def mark(part, x, y, w, h)
            c, dot = (part.clamp(0.0, 1.0) * (2 * w - 1)).round.divmod(2)
            h.times { |r| set(x + c, y + r, dot == 0 ? '⠅' : '⠨', :mark) if [' ', '─'].include?(char(x + c, y + r)) }
          end

          # A rule across row +y+, where nothing else is drawn.
          def rule(x, y, w, char = '─', ink = :zero, step: 1)
            (0...w).step(step) { |c| set(x + c, y, char, ink) if char(x + c, y) == ' ' }
          end

          # Copies a drawing's rows (Plot::Graph's) in at (+x+, +y+).
          def lay(rows, runs, x, y)
            runs.each_with_index do |list, r|
              list.each { |at, len, style| len.times { |k| set(x + at + k, y + r, rows[r][at + k], GRAPH_INKS.fetch(style)) } }
            end
          end

          # The frozen Drawing of these cells.
          def drawing(title: nil, places: [])
            Drawing.new(self, title: title, places: places)
          end
        end

        # A finished picture, frozen: prints, saves, and draws a window of
        # itself into a screen's grid, as Plot::Graph does (CellDrawing).
        # +places+ are the boxes' rectangles ([x, y, w, h] by part index, nil
        # for a part it leaves out).
        class Drawing
          include CellDrawing

          attr_reader :width, :height, :title, :places

          def initialize(canvas, title: nil, places: [])
            @width = canvas.width
            @height = canvas.height
            @title = title && Internal.plain_copy(title.to_s)
            @places = places.map { |r| r&.dup&.freeze }.freeze
            @rows = canvas.chars.each_slice(@width).map { |r| r.join.freeze }.freeze
            @ascii_rows = @rows.map { |r| r.tr(Graph::ASCII_FROM, Graph::ASCII_TO).tr('⠁-⣿', '*').tr('▁-█', '#').tr('±×·┈♪█', '+x.-n#').freeze }.freeze
            @runs = CellDrawing.runs(canvas.inks, @width)
            Ractor.make_shareable(self)
          end

          def inspect = "#<MB::Sound::Plot::Wiring::Drawing #{@width}x#{@height}#{" #{@title.inspect}" if @title}>"

          def style_color(ink, color)
            return nil unless color

            rgb, role = Canvas::INKS.fetch(ink)
            rgb = color.call(role) if color.respond_to?(:call)
            rgb = Graph.role_rgb(role) if color == true && MB::Term::Themes.current.name != :default
            MB::Term::Cells.pack(rgb)
          end
        end
      end
    end
  end
end
