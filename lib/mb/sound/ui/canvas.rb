module MB
  module Sound
    module UI
      # Colors by role (what a thing is, not which color it is), resolved
      # when cells are written.  Roles: :text, :dim, :title, :name, :key
      # (values worth noticing), :ok, :warn, :bad, :rec, :armed, :queued,
      # :low/:mid/:high (meter zones), and the sound-design inspector's
      # section heading colors, :band_source, :band_filter, :band_amp,
      # :band_mod, :band_fx, :band_knobs: foreground colors for the titles
      # and their rules (inspector-headers-1, the maintainer's 2026-11-02
      # "foreground colors and lines rather than background colors for
      # headers"; ux-notes-2's background bands kept their names), each
      # kept apart from the ordinary roles (a heading in the title's or
      # the ok color doesn't read as one) and readable on the theme's
      # background; :match and :match_current, search matches and the
      # current one (drawn reversed: the color is the highlight, the text
      # takes the terminal's background; ui-friction-7, the maintainer's
      # "New theme roles"), in each theme its key and warn colors, the
      # current one bold.
      module Theme
        ROLES = {
          text: [208, 208, 208],
          dim: [128, 128, 128],
          title: [135, 175, 215],
          name: [215, 215, 175],
          key: [95, 215, 255],
          ok: [95, 215, 95],
          warn: [255, 215, 95],
          bad: [255, 95, 95],
          rec: [255, 75, 75],
          armed: [255, 175, 0],
          queued: [135, 135, 255],
          low: [95, 175, 95],
          mid: [215, 215, 95],
          high: [255, 95, 95],
          band_source: [215, 135, 0],
          band_filter: [0, 175, 175],
          band_amp: [255, 135, 175],
          band_mod: [175, 135, 215],
          band_fx: [195, 175, 135],
          band_knobs: [160, 160, 160],
          match: [95, 215, 255],
          match_current: [255, 215, 95],
        }.freeze

        module_function

        # The color for +role+ in the current theme (MB::Term::Themes): [r, g, b]
        # or a palette index (a Symbol role, or an [r, g, b] Array or index
        # as is; nil for the terminal's default color).
        def rgb(role)
          MB::Term::Themes.rgb(role)
        end
      end

      # State glyphs.  Several Unicode ones (▶ ● ◉ ○) are East Asian
      # "ambiguous" width, drawn wide by terminals set to treat ambiguous
      # characters as wide; UI.glyphs = :ascii avoids them.
      GLYPHS = {
        unicode: { play: '▶', will: '▷', stop: '■', on: '●', off: '○', armed: '◉', rec: '●', queued: '◷', sep: '│', arrow: '→' }.freeze,
        ascii: { play: '>', will: ')', stop: '#', on: '*', off: 'o', armed: '@', rec: 'R', queued: '~', sep: '|', arrow: '->' }.freeze,
      }.freeze

      # A pane's rectangle of a cell grid (Plot::Text::NativeCells, or the
      # Ruby mirror MB::Term::Cells): panes write text, meters, and
      # sparklines in their own coordinates, clipped to the rectangle.
      #
      #     pane :hello, height: 2 do |c, s|
      #       c.puts ['bar ', :dim], [s.stamp, :key]
      #       c.meter s.load.to_f, width: 10
      #     end
      class Canvas
        Cells = MB::Term::Cells

        # Eighth blocks for meters (0 to 8 eighths).
        EIGHTHS = [' ', '▏', '▎', '▍', '▌', '▋', '▊', '▉', '█'].freeze

        # Levels for sparklines (lowest to highest).
        SPARKS = ['▁', '▂', '▃', '▄', '▅', '▆', '▇', '█'].freeze

        attr_reader :x, :y, :w, :h, :grid, :glyph_set

        # The row #puts writes next.
        attr_accessor :row

        def initialize(grid, x, y, w, h, glyphs: :unicode)
          @grid = grid
          @x = x
          @y = y
          @w = w
          @h = h
          @row = 0
          @glyph_set = glyphs
          @glyphs = MB::Term::Themes.glyphs(glyphs)
          @blank = nil
          @spark = nil
        end

        # A glyph by name (see GLYPHS).
        def glyph(name) = @glyphs.fetch(name)

        # The glyph set: :unicode or :ascii (drawings in the pane use the
        # same; Plot::Graph#draw's +glyphs+).
        def glyph_set = @glyph_set

        # Blanks the rectangle and moves #row to the top.
        def clear
          blank = (@blank ||= (' ' * @w).freeze)
          @h.times { |r| @grid.text(@x, @y + r, blank) }
          @row = 0
          self
        end

        # Writes +str+ at (+x+, +y+) in +role+'s color, clipped to the pane:
        # text cut at the right edge ends in an ellipsis (never a silent
        # chop; ux-1 r3 item 38), unless only blanks were cut.  Returns the
        # column after it.
        def text(x, y, str, role = nil, bold: false)
          str = str.to_s
          return x + str.length if y < 0 || y >= @h || x >= @w

          if x < 0
            str = str[-x..] || ''
            x = 0
          end
          room = @w - x
          if str.length > room && str.match?(NONBLANK, room)
            # (Canvas.clip without a new String: the first room - 1
            # characters, then the ellipsis; ui-perf-2 round 3)
            fg = Theme.rgb(role)
            b = bold || MB::Term::Themes.bold?(role)
            @grid.text(@x + x, @y + y, str, fg: fg, bold: b, max: room - 1)
            @grid.text(@x + x + room - 1, @y + y, ELLIPSIS, fg: fg, bold: b)
          else
            # (fits, or only blanks cut: max: chops them)
            @grid.text(@x + x, @y + y, str, fg: Theme.rgb(role), bold: bold || MB::Term::Themes.bold?(role), max: room)
          end
          x + str.length
        end

        # Anything but the blanks String#strip removes (Canvas.clip keeps
        # a cut that loses only those without an ellipsis).
        NONBLANK = /[^\s\0]/

        # The cut mark.
        ELLIPSIS = '…'

        # Blanks for #text_pad and #run_pad.
        BLANKS = (' ' * 400).freeze

        # #text of #fit(+str+, +n+), without new Strings where the result
        # fits the pane (ui-perf-2 round 3: #fit and #pad made about a
        # quarter of the sound screen's garbage).  Returns the column after
        # it.
        def text_fit(x, y, str, n, role = nil, bold: false)
          str = str.to_s
          len = str.length
          return text(x, y, str, role, bold: bold) if len <= n
          return text(x, y, fit(str, n), role, bold: bold) if x < 0 || n > @w - x || n < 2 || !@grid.respond_to?(:put_text)
          return x + n if y < 0 || y >= @h

          fg = Theme.rgb(role)
          b = bold || MB::Term::Themes.bold?(role)
          @grid.text(@x + x, @y + y, str, fg: fg, bold: b, max: n - 1)
          @grid.text(@x + x + n - 1, @y + y, ELLIPSIS, fg: fg, bold: b)
          x + n
        end

        # #text of #pad(+str+, +n+), without new Strings where it fits the
        # pane.  Returns the column after it.
        def text_pad(x, y, str, n, role = nil, bold: false)
          str = str.to_s
          m = str.length < n ? str.length : n
          return text(x, y, pad(str, n), role, bold: bold) if x < 0 || n > @w - x || n - m > BLANKS.length || !@grid.respond_to?(:put_text)
          return x + n if y < 0 || y >= @h

          text_fit(x, y, str, n, role, bold: bold)
          @grid.text(@x + x + m, @y + y, BLANKS, fg: Theme.rgb(role), bold: bold || MB::Term::Themes.bold?(role), max: n - m) if m < n
          x + n
        end

        # #run of #pad(+str+, +n+) (no background), without new Strings
        # where it fits the pane: a native grid's put_text writes what
        # put_run would with no background.  Returns the column after it.
        def run_pad(x, y, str, n, role = nil, reverse: false, bold: false)
          str = str.to_s
          m = str.length < n ? str.length : n
          return run(x, y, pad(str, n), role, reverse: reverse, bold: bold) if x < 0 || n > @w - x || n - m > BLANKS.length || !@grid.respond_to?(:put_text) || n < 2
          return x + n if y < 0 || y >= @h

          attr = (reverse ? MB::Term::Cells::REVERSE : 0) | (bold || MB::Term::Themes.bold?(role) ? MB::Term::Cells::BOLD : 0)
          fg = MB::Term::Cells.pack(Theme.rgb(role))
          gx = @x + x
          gy = @y + y
          if str.length > n
            @grid.put_text(gx, gy, str, fg, attr, n - 1)
            @grid.put_text(gx + n - 1, gy, ELLIPSIS, fg, attr, nil)
          else
            @grid.put_text(gx, gy, str, fg, attr, nil)
            @grid.put_text(gx + m, gy, BLANKS, fg, attr, n - m) if m < n
          end
          x + n
        end

        # Writes line +i+ of +styled+ (a StyledText: colored text parsed
        # when it was shown) at (+x+, +y+) in its styles, resolved in the
        # current theme, fitted to +n+ columns as #text_fit fits (an
        # ellipsis when anything but blanks is cut).  +marks+ draw over
        # it: [[column, text, role, attr], ...] (attribute bits such as
        # MB::Term::Cells::REVERSE; search matches in the page pane), each
        # in +mark_role+ instead of its own when given; +marks_only+ draws
        # only the marks (over a row drawn otherwise).  Allocates nothing
        # on a native grid.  Returns the column after it.
        def styled(x, y, styled, i, n, marks: nil, mark_role: nil, marks_only: false)
          str = styled.text(i) || ''
          runs = styled.runs(i)
          return text_fit(x, y, str, n, :text) if runs.nil? && marks.nil?

          n = @w - x if n > @w - x
          return x + n if y < 0 || y >= @h || x < 0 || n <= 0

          cut = str.length > n && str.match?(NONBLANK, n)
          limit = cut ? n - 1 : n
          gx = @x + x
          gy = @y + y
          if marks_only
            # (the row is drawn already)
          elsif runs
            k = 0
            while k < runs.length
              col, seg, style = runs[k]
              break if col >= limit
              put_limited(gx + col, gy, seg, StyledText.fg(style), StyledText.attr(style), limit - col)
              k += 1
            end
          else
            put_limited(gx, gy, str, StyledText.fg(StyledText::PLAIN), StyledText.attr(StyledText::PLAIN), limit)
          end
          if cut && !marks_only
            style = styled.style_at(i, limit)
            put_limited(gx + limit, gy, ELLIPSIS, StyledText.fg(style), StyledText.attr(style), 1)
          end
          if marks
            k = 0
            while k < marks.length
              col, seg, role, attr = marks[k]
              k += 1
              next if col >= limit
              role = mark_role if mark_role
              put_limited(gx + col, gy, seg, Cells.pack(Theme.rgb(role)), attr | (MB::Term::Themes.bold?(role) ? Cells::BOLD : 0), limit - col)
            end
          end
          x + n
        end

        # +str+ from grid cell (+gx+, +gy+), at most +max+ characters
        # (put_text on a native grid; a cut copy on others).
        private def put_limited(gx, gy, str, fg, attr, max)
          if @grid.respond_to?(:put_text)
            @grid.put_text(gx, gy, str, fg, attr, max)
          else
            @grid.put_run(gx, gy, str.length > max ? str[0, max] : str, fg, nil, attr)
          end
        end

        # +str+ cut to +room+ columns: with a final ellipsis when anything
        # but blanks was cut.
        def self.clip(str, room)
          return str if str.length <= room || room <= 0
          return str[0, room] if str[room..].strip.empty?
          "#{str[0, room - 1]}…"
        end

        # Continuation mark for a word broken across lines by .wrap.
        BREAK = '\\'

        # +text+ as lines of at most +width+ columns: words wrapped at
        # spaces (newlines kept), words longer than a line broken with a
        # BREAK at the end of each piece; lines after the first get +indent+
        # spaces (a hanging indent), counted in +width+.  The same rule as
        # the help pages' wrapping (MB::U.wrap), plus long words.
        def self.wrap(text, width, indent: 0)
          width = [width, indent + 2].max
          out = []
          lead = -> { out.empty? ? 0 : indent }
          text.to_s.split("\n", -1).each do |para|
            line = nil
            para.split(/ +/).each do |word|
              limit = width - lead.()
              cand = line ? "#{line} #{word}" : word
              if cand.length <= limit
                line = cand
                next
              end
              if line
                out << (' ' * lead.()) + line
                line = nil
                limit = width - indent
              end
              while word.length > limit
                out << (' ' * lead.()) + word[0, limit - 1] + BREAK
                word = word[(limit - 1)..]
                limit = width - indent
              end
              line = word
            end
            out << (' ' * lead.()) + (line || '')
          end
          out
        end

        # Writes +text+ wrapped (see .wrap) from row +y+ (default: #row),
        # at most +rows+ lines (the last ending in an ellipsis when more
        # were cut).  Returns the rows written, and moves #row past them.
        def wrap(text, y: @row, x: 0, indent: 0, role: nil, rows: @h - y)
          lines = Canvas.wrap(text, @w - x, indent: indent)
          if lines.length > rows && rows > 0
            lines = lines.first(rows)
            last = lines[-1].chomp(BREAK)
            lines[-1] = last.length >= @w - x ? "#{last[0, @w - x - 1]}…" : "#{last}…"
          end
          lines.each_with_index { |l, i| text(x, y + i, l, role) }
          @row = y + lines.length
          lines.length
        end

        # Writes +str+ at (+x+, +y+) in +role+'s color with attributes
        # (+reverse+: the color as the background, +bold+), clipped to the
        # pane.  Returns the column after it.
        def run(x, y, str, role = nil, reverse: false, bold: false, bg: nil)
          str = str.to_s
          return x + str.length if y < 0 || y >= @h || x >= @w || x + str.length <= 0

          if x < 0
            str = str[-x..]
            x = 0
          end
          attr = (reverse ? MB::Term::Cells::REVERSE : 0) | (bold || MB::Term::Themes.bold?(role) ? MB::Term::Cells::BOLD : 0)
          @grid.put_run(@x + x, @y + y, Canvas.clip(str, @w - x), MB::Term::Cells.pack(Theme.rgb(role)), bg && MB::Term::Cells.pack(Theme.rgb(bg)), attr)
          x + str.length
        end

        # Writes segments on row +y+ from column +x+: Strings, or [String,
        # role] pairs.  Returns the column after them.
        def line(y, *segments, x: 0)
          segments.each do |seg|
            x = seg.is_a?(Array) ? text(x, y, seg[0], seg[1]) : text(x, y, seg, nil)
          end
          x
        end

        # Writes segments (see #line) on the next row.  Returns self.
        def puts(*segments)
          line(@row, *segments)
          @row += 1
          self
        end

        # A horizontal meter of +width+ cells filled to +fraction+ (0..1)
        # in eighths, at (+x+, +y+) (default: the next #puts row, from the
        # left).  +zones+ colors the fill by position: [[upto, role], ...]
        # (fractions of the width, rising); +role+ colors it all.  Returns
        # the column after it.
        def meter(fraction, width: @w, x: 0, y: @row, role: :ok, zones: nil, hold: nil)
          f = fraction.to_f
          f = 0.0 unless f.finite?
          eighths = (f.clamp(0.0, 1.0) * width * 8).round
          hold_at = hold && hold > 0 ? (hold.to_f.clamp(0.0, 1.0) * width).floor : nil
          # Runs of one color become one write
          cx = x
          # (one buffer per thread, cleared per run: the grid copies what
          # #text writes; ui-perf-1)
          run = (Thread.current[:mb_sound_meter_run] ||= +'')
          run.clear
          run_role = nil
          width.times do |i|
            e = (eighths - i * 8).clamp(0, 8)
            ch = EIGHTHS[e]
            r = zones ? zone_role(zones, (i + 0.5) / width) : role
            if e == 0 && hold_at == i
              ch = '▏'
              r = zones ? zone_role(zones, hold.to_f) : role
            end
            if r != run_role && !run.empty?
              cx = text(cx, y, run, run_role)
              run.clear
            end
            run_role = r
            run << ch
          end
          text(cx, y, run, run_role) unless run.empty?
          x + width
        end

        # A meter (see #meter) +width+ cells wide with +str+ right-aligned
        # over its end: the bar in +role+ up to the text; the text in
        # +text_role+ where the bar is empty and reversed in +over+'s color
        # where it is filled (a cell at least half full), so the bar reads
        # on through the digits in every theme (the terminal's own
        # background becomes the digits' color).  A text wider than the
        # meter starts where the meter does.  Allocates nothing on a native
        # grid.  Returns the column after the meter (or the text).
        def meter_text(fraction, str, width: @w, x: 0, y: @row, role: :key, text_role: :text, over: role)
          f = fraction.to_f
          f = 0.0 unless f.finite?
          eighths = (f.clamp(0.0, 1.0) * width * 8).round
          n = str.length
          ts = width > n ? width - n : 0
          if ts > 0
            run = (Thread.current[:mb_sound_meter_run] ||= +'')
            run.clear
            i = 0
            while i < ts
              e = eighths - i * 8
              run << EIGHTHS[e < 0 ? 0 : e > 8 ? 8 : e]
              i += 1
            end
            text(x, y, run, role)
          end
          tx = x + ts
          text(tx, y, str, text_role)
          k = (eighths + 4) / 8 - ts # (text cells over the filled part: at least half full)
          k = n if k > n
          room = @w - tx
          limit = n > room ? room - 1 : room # (an ellipsis keeps its cell)
          k = limit if k > limit
          if k > 0 && y >= 0 && y < @h && tx >= 0
            attr = Cells::REVERSE | (MB::Term::Themes.bold?(over) ? Cells::BOLD : 0)
            put_limited(@x + tx, @y + y, str, Cells.pack(Theme.rgb(over)), attr, k)
          end
          x + (width > n ? width : n)
        end

        # A sparkline of +values+ from +lo+ to +hi+ (the last values that
        # fit +width+).  Returns the column after it.
        def sparkline(values, lo: 0.0, hi: 1.0, width: @w, x: 0, y: @row, role: :key)
          span = (hi - lo).to_f
          # (one String per canvas, refilled: no Arrays per draw; ui-perf-1)
          str = (@spark ||= +'')
          str.clear
          i = values.length > width ? values.length - width : 0
          while i < values.length
            f = span > 0 ? ((values[i].to_f - lo) / span).clamp(0.0, 1.0) : 0.0
            str << SPARKS[(f * (SPARKS.length - 1)).round]
            i += 1
          end
          text(x, y, str, role)
        end

        # A sub-rectangle (in this pane's coordinates) as its own Canvas.
        def sub(x, y, w, h)
          w = [[w, @w - x].min, 0].max
          h = [[h, @h - y].min, 0].max
          Canvas.new(@grid, @x + x, @y + y, w, h, glyphs: @glyph_set)
        end

        # Text cut to +n+ characters (with an ellipsis when cut).
        def fit(str, n)
          str = str.to_s
          return str if str.length <= n
          return str[0, n] if n < 2
          "#{str[0, n - 1]}…"
        end

        # Text padded or cut to exactly +n+ characters.
        def pad(str, n)
          fit(str, n).ljust(n)
        end

        private

        def zone_role(zones, at)
          # (a while loop: a return out of a block allocates an imemo, once
          # per meter cell; 77 of the tiles' 104 objects a frame)
          i = 0
          n = zones.length
          while i < n
            z = zones[i]
            return z[1] if at <= z[0]
            i += 1
          end
          zones.last[1]
        end
      end
    end
  end
end

module MB
  module Sound
    module UI
      # The built-in themes: :default (ui-3's colors), :paper (for light
      # terminal backgrounds), :phosphor (green screen), and :mono (the
      # terminal's own 16 colors, so its palette decides).
      MB::Term::Themes.define(:default, based_on: :default) do
        Theme::ROLES.each { |name, rgb| role name, rgb.dup }
        role :title, Theme::ROLES[:title].dup, bold: true
        role :match_current, Theme::ROLES[:match_current].dup, bold: true
        GLYPHS[:unicode].each { |k, v| glyphs(:unicode) { public_send(k, v) } if MB::Term::Themes::GLYPH_NAMES.include?(k) }
        GLYPHS[:ascii].each { |k, v| glyphs(:ascii) { public_send(k, v) } if MB::Term::Themes::GLYPH_NAMES.include?(k) }
        glyphs(:unicode) { rule '│'; hrule '─' }
        glyphs(:ascii) { rule '|'; hrule '-' }
      end

      MB::Term::Themes.define(:paper) do
        role :text, [40, 40, 40]
        role :dim, [120, 120, 120]
        role :title, [0, 75, 135], bold: true
        role :name, [110, 80, 0]
        role :key, [0, 95, 175]
        role :ok, [0, 120, 40]
        role :warn, [160, 100, 0]
        role :bad, [190, 0, 0]
        role :low, [0, 135, 60]
        role :mid, [175, 135, 0]
        role :high, [200, 30, 30]
        # (the bands' pastel hues darkened to read on white; blue and
        # green, the key's and ok's, became teal and rose as in :default)
        role :band_source, [190, 80, 0]
        role :band_filter, [0, 125, 125]
        role :band_amp, [200, 40, 120]
        role :band_mod, [115, 50, 175]
        role :band_fx, [125, 100, 75]
        role :band_knobs, [80, 90, 110]
        role :match, [0, 95, 175]
        role :match_current, [160, 100, 0], bold: true
      end

      MB::Term::Themes.define(:phosphor) do
        %i[text name key ok queued low].each { |r| role r, [157, 255, 180] }
        %i[dim].each { |r| role r, [79, 191, 108] }
        role :title, [200, 255, 210], bold: true
        %i[warn armed mid].each { |r| role r, [230, 255, 120] }
        %i[bad rec high].each { |r| role r, [255, 120, 90] }
        # (every band green was an ordinary role's green: the headings
        # take other phosphors' hues, amber, cyan, ice, teal, olive)
        role :band_source, [255, 185, 80]
        role :band_filter, [80, 215, 235]
        role :band_amp, [170, 190, 255]
        role :band_mod, [0, 180, 165]
        role :band_fx, [180, 180, 60]
        role :band_knobs, [120, 150, 120]
        role :match, [157, 255, 180]
        role :match_current, [230, 255, 120], bold: true
      end

      MB::Term::Themes.define(:mono) do
        role :text, 7
        role :dim, 8
        role :title, 12, bold: true
        role :name, 3
        role :key, 6
        role :ok, 2
        role :warn, 3
        role :bad, 1
        role :rec, 9
        role :armed, 11
        role :queued, 5
        role :low, 2
        role :mid, 3
        role :high, 1
        # (each band color was an ordinary role's: the bright versions;
        # SOURCE's 11 is :armed's, a track state the inspector never shows)
        role :band_source, 11
        role :band_filter, 14
        role :band_amp, 10
        role :band_mod, 13
        role :band_fx, 15
        role :band_knobs, 15
        role :match, 6
        role :match_current, 3, bold: true
      end
    end
  end
end
