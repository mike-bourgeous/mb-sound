module MB
  module Sound
    module Stage
      # Large letters as light: the plotter's 8x16 font (Plot::Image::Font,
      # from DejaVu Sans Mono under the Bitstream Vera license, free to embed
      # and change) drawn at any size, a little heavier than it is so that it
      # reads from the back of a room.
      module Letters
        FONT = Plot::Image::Font

        # The font's rows that hold a letter, its accents and descender too.
        TOP = 2.0
        BOTTOM = 15.0

        # A letter's height over its width, both in dots.
        SHAPE = 13 / 8.0

        # How much heavier than the font (0: as it is), and how sharp its
        # edge is.
        WEIGHT = 0.27
        EDGE = 3.2

        # The most dots kept in covers, 4 bytes each: every letter of a few
        # sizes, or a size that moves for a while.
        KEPT = 6_000_000

        @covers = {}
        @kept = 0

        class << self
          # The light of +char+ in +w+ x +h+ dots: an SFloat [h, w] of 0..1,
          # kept.  A character that the font lacks is a question mark.
          def cover(char, w, h)
            key = [char, w, h].freeze
            @covers[key] ||= begin
              @covers, @kept = {}, 0 if @kept + w * h > KEPT
              @kept += w * h
              draw(char, w, h).freeze
            end
          end

          # The size [w, h] in dots of a letter of +text+ that fills +part+
          # of +width+ dots and at most +tall+ of +height+.
          def fit(text, width, height, part: 0.86, tall: 0.5)
            lines = text.split("\n", -1)
            most = [lines.map(&:length).max || 1, 1].max
            w = [width * part / most, height * tall / [lines.length, 1].max / SHAPE].min
            [w, w * SHAPE]
          end

          # A line of Ruby broken into the rows that let its letters be the
          # largest in +width+ x +height+ dots: [rows, [w, h]], a row being
          # [where it starts in the line, its text, how far in it goes].
          # Breaks come before a method's dot and after a space.
          def lay(line, width, height, part: 0.94, tall: 0.9, most: 6)
            pieces = line.split(/(?<=\s)|(?=(?<!\.)\.[a-z])/).reject(&:empty?)
            best = nil
            limits = (1..line.length + 2).to_a
            (1..[most, pieces.length].min).each do |n|
              limit = limits.bsearch { |l| (r = rows_of(pieces, l)) && r.length <= n } or next
              rows = rows_of(pieces, limit)
              wide = rows.map { |_, t, i| t.rstrip.length + i }.max
              w = [width * part / [wide, 1].max, height * tall / rows.length / SHAPE].min
              best = [rows, [w, w * SHAPE]] if best.nil? || w > best[1][0] * 1.05
            end
            best || [[[0, line, 0]], fit(line, width, height, part: part, tall: tall)]
          end

          # The most rows of a block shown.
          ROWS = 8

          # Writes +code+ (Ruby, one line or a block) into +pic+ as large as
          # it goes in the +w+ x +h+ dots at (+x+, +y+), up to +typed+
          # characters of it, colored.
          def write_ruby(pic, code, x: 0, y: 0, w: pic.width, h: pic.height, typed: code.length, light: 1.0)
            text = code.gsub("\t", '  ')
            if text.include?("\n")
              lines = text.lines.map(&:chomp)
              lw, lh = fit(lines.first(ROWS).join("\n"), w, h, part: 0.94, tall: 0.9)
              at = 0
              rows = lines.map { |l| [at, l, 0].tap { at += l.length + 1 } }.first(ROWS)
            else
              rows, (lw, lh) = lay(text, w, h)
            end
            top = y + (h - lh * rows.length) / 2
            roles = text.lines.flat_map { |l| ruby_roles(l) }
            rows.each_with_index do |(start, part, indent), i|
              shown = part[0, [typed - start, 0].max]
              pic.write(shown, x + w * 0.03 + indent * lw, top + i * lh, lw, lh, roles: roles[start, part.length], light: light)
            end
            pic
          end

          # The colors of a line of Ruby, a role a character: notes and
          # numbers, methods, punctuation, strings, comments.
          def ruby_roles(line)
            roles = Array.new(line.length, :text)
            paint = ->(re, role, group = 0) {
              line.scan(re) { m = $~; roles.fill(role, m.begin(group)...m.end(group)) }
            }
            paint.(/[.(){}\[\]|,:;=>&*+\-\/]/, :dim)
            paint.(/\.([a-z_]\w*[?!]?)/, :name, 1)
            paint.(/\b[A-G][sb]?-?\d\b|(?:(?<![\w.])|(?<=\.\.))\d[\d_]*(?:\.\d+)?/, :key)
            paint.(/:"[^"]*"|(?<![:\w]):[a-z_]\w*[?!]?/, :title)
            paint.(/'[^']*'|(?<!:)"[^"]*"/, :ok)
            paint.(/(?:^|\s)(#[^{].*)/, :dim, 1)
            roles
          end

          private

          # +pieces+ in rows of at most +limit+ letters, those after the
          # first two letters in, or nil where one piece is longer.
          def rows_of(pieces, limit)
            rows = [[0, +'', 0]]
            at = 0
            pieces.each do |p|
              at_start = rows.last[1].empty?
              if !at_start && rows.last[1].length + rows.last[2] + p.rstrip.length > limit
                rows << [at, +'', 2]
              end
              return nil if rows.last[2] + p.rstrip.length > limit

              rows.last[1] << p
              at += p.length
            end
            rows
          end

          def draw(char, w, h)
            a = alpha(char)
            # (where each dot's center falls in the font, between its pixels)
            x = (Numo::SFloat.new(w).seq + 0.5) / w * FONT::WIDTH + 0.5
            y = (Numo::SFloat.new(h).seq + 0.5) / h * (BOTTOM - TOP) + TOP + 0.5
            x0 = Numo::Int32.cast(x.floor)
            y0 = Numo::Int32.cast(y.floor)
            fx = (x - x0).reshape(1, w)
            fy = (y - y0).reshape(h, 1)
            up = a[y0, true]
            down = a[y0 + 1, true]
            v = (up[true, x0] * (1 - fx) + up[true, x0 + 1] * fx) * (1 - fy) + (down[true, x0] * (1 - fx) + down[true, x0 + 1] * fx) * fy
            # (the edge is a dot or so wide at any size)
            sharp = [EDGE * w / 28.0, 2.2].max
            out = ((v - 0.5 + WEIGHT) * sharp + 0.5).clip(0.0, 1.0)
            out[out < 0.1] = 0
            Numo::SFloat.cast(out).dup
          end

          # The font's pixels with a dark border, [18, 10].
          def alpha(char)
            @alpha ||= {}
            @alpha[char] ||= begin
              hex = FONT::GLYPHS[char] || FONT::GLYPHS['?']
              a = Numo::SFloat.zeros(FONT::HEIGHT + 3, FONT::WIDTH + 3)
              a[1..FONT::HEIGHT, 1..FONT::WIDTH] = Numo::SFloat[*hex.each_char.map { |d| d.to_i(16) / 15.0 }].reshape(FONT::HEIGHT, FONT::WIDTH)
              a
            end
          end
        end
      end

      # The light of a color: a theme's role (:key, :ok, ...) or [r, g, b] of
      # 0..255, as [r, g, b] of 0..1.
      def self.rgb(color)
        c = color.is_a?(Array) ? color : MB::Term::Themes.rgb(color)
        c = MB::Term::ANSI.xterm(c) if c.is_a?(Integer)
        (c || [208, 208, 208]).map { |v| v / 255.0 }
      end

      # A frozen copy of +str+ that can be drawn and saved: UTF-8, with ? for
      # bytes that aren't.
      def self.text(str)
        s = str.encoding == Encoding::BINARY ? str.dup.force_encoding(Encoding::UTF_8) : str.encode(Encoding::UTF_8, invalid: :replace, undef: :replace, replace: '?')
        s.scrub('?').freeze
      end

      # +c+ if .rgb takes it, else an ArgumentError.
      def self.check_color(c)
        return c if c.is_a?(Array) && c.length == 3 && c.all? { |v| v.is_a?(Numeric) && v.between?(0, 255) }
        return c if c.is_a?(Symbol) && UI::Theme::ROLES.key?(c)

        raise ArgumentError, "color: is a theme's color (:key, :ok, :warn, ...) or [red, green, blue], each 0..255 (got #{c.inspect})"
      end
    end
  end
end
