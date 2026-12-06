module MB
  module Sound
    module UI
      # Text with ANSI SGR colors (help pages, Pry's highlighted output,
      # anything given to `ui.page`) as plain lines plus style runs a
      # Canvas draws in the current theme (help-page-color-1, the
      # maintainer, 2026-12-06: "I'd like help in the UI panel to retain its
      # colors").  Parsed once, when the text is shown; drawing reads the
      # runs without new objects.
      #
      # Colors map to theme roles where one fits, so pages follow the look
      # (light or dark) as every other pane does: the help formatter's
      # sequences by meaning (SEQUENCE_ROLES: titles and headings :title,
      # commands :key, names :name, notes :dim), the terminal's 16 basic
      # colors by hue (HUE_ROLES), no color :text.  256-color and truecolor
      # sequences keep their colors (palette indexes stay indexes, so the
      # terminal's palette shows them).  Other escape sequences (cursor
      # moves, OSC titles and links) are dropped.
      #
      #     lines = StyledText.parse("\e[1;36mHeading\e[0m\n  \e[1;32mplay\e[0m  starts")
      #     lines.text(0)   # => "Heading"
      #     canvas.styled(0, 0, lines, 0, canvas.w)
      class StyledText
        Cells = MB::Term::Cells

        # CSI sequences (as MB::U.remove_ansi removes them), OSC strings.
        ESCAPE = /\e\[[^A-Za-z~]*[A-Za-z~]|\e\][^\a\e]*(?:\a|\e\\)?/

        # The help formatter's sequences (Help::Text::COLORS) by meaning:
        # [palette index or nil, attribute bits] => role.  A spec checks
        # every one of Help::Text::COLORS lands on a role.
        SEQUENCE_ROLES = {
          [3, Cells::BOLD] => :title, # (page titles)
          [6, Cells::BOLD] => :title, # (headings)
          [2, Cells::BOLD] => :key,   # (commands)
          [5, Cells::BOLD] => :name,
          [1, Cells::BOLD] => :bad,
          [nil, Cells::DIM] => :dim,  # (notes, hints)
          [0, Cells::BOLD] => :dim,   # (code comments: bold black is gray)
        }.freeze

        # The 16 basic colors by hue (the bright ones as their base).
        HUE_ROLES = [:dim, :bad, :ok, :warn, :queued, :name, :key, :text].freeze

        # A run's style: +color+ is a role Symbol (resolved in the current
        # theme when drawn) or a packed color (MB::Term::Cells.pack);
        # +attr+ the attribute bits beyond the role's own.
        Style = Data.define(:color, :attr)

        # The style of text with no color.
        PLAIN = Style.new(color: :text, attr: 0)

        # Parses +text+ (a String; nil is empty) into lines.
        def self.parse(text) = new(text)

        def initialize(text)
          @lines = []
          @runs = []
          @styles = {}
          fg = nil
          attr = 0
          text.to_s.each_line(chomp: true) do |raw|
            unless raw.include?("\e")
              # (a line inside a style that continues from the line before
              # takes that style, as in a terminal)
              line = raw.dup.freeze
              style = style_for(fg, attr)
              @lines << line
              @runs << (style.equal?(PLAIN) || line.empty? ? nil : [[0, line, style].freeze].freeze)
              next
            end

            plain = +''
            runs = []
            pos = 0
            raw.scan(ESCAPE) do
              m = Regexp.last_match
              add_run(runs, plain, raw[pos...m.begin(0)], style_for(fg, attr))
              pos = m.end(0)
              seq = m[0]
              fg, attr = sgr(seq, fg, attr) if seq.end_with?('m') && seq.start_with?("\e[")
            end
            add_run(runs, plain, raw[pos..], style_for(fg, attr))
            @lines << plain.freeze
            @runs << (runs.all? { |r| r[2].equal?(PLAIN) } ? nil : runs.freeze)
          end
          @lines.freeze
          @runs.freeze
          @styles = nil
        end

        # The plain lines (no escape sequences), frozen.
        attr_reader :lines

        # The number of lines.
        def length = @lines.length

        # Line +i+'s plain text.
        def text(i) = @lines[i]

        # Line +i+'s style runs: [[column, text, Style], ...] covering the
        # line, or nil for a line in the plain text style.
        def runs(i) = @runs[i]

        # The style at column +col+ of line +i+ (PLAIN past its end).
        def style_at(i, col)
          runs = @runs[i] or return PLAIN
          k = runs.length - 1
          while k >= 0
            r = runs[k]
            return r[2] if r[0] <= col
            k -= 1
          end
          PLAIN
        end

        # The packed color that draws +style+ in the current theme.
        def self.fg(style)
          c = style.color
          c.is_a?(Symbol) ? Cells.pack(Theme.rgb(c)) : c
        end

        # The attribute bits that draw +style+ (with its role's bold).
        def self.attr(style)
          c = style.color
          c.is_a?(Symbol) && MB::Term::Themes.bold?(c) ? style.attr | Cells::BOLD : style.attr
        end

        private

        def add_run(runs, plain, str, style)
          return if str.nil? || str.empty?
          last = runs.last
          if last && last[2].equal?(style)
            runs[-1] = [last[0], (last[1] + str).freeze, style].freeze
          else
            runs << [plain.length, str.freeze, style].freeze
          end
          plain << str
        end

        # Applies SGR sequence +seq+ to the state [fg, attr] (fg a packed
        # color or nil), as a terminal does.
        def sgr(seq, fg, attr)
          codes = seq[2...-1].split(/[;:]/).map(&:to_i)
          codes = [0] if codes.empty?
          k = 0
          while k < codes.length
            c = codes[k]
            case c
            when 0 then fg = nil; attr = 0
            when 1, 2, 3, 4, 7 then attr |= MB::Term::VT::SGR_BASIC[c]
            when 21, 22, 23, 24, 27 then attr &= ~MB::Term::VT::SGR_OFF[c]
            when 30..37 then fg = Cells::INDEXED | (c - 30)
            when 39 then fg = nil
            when 90..97 then fg = Cells::INDEXED | (c - 90 + 8)
            when 38
              case codes[k + 1]
              when 5
                fg = Cells::INDEXED | (codes[k + 2].to_i & 255)
                k += 2
              when 2
                fg = (codes[k + 2].to_i.clamp(0, 255) << 16) | (codes[k + 3].to_i.clamp(0, 255) << 8) | codes[k + 4].to_i.clamp(0, 255)
                k += 4
              end
            when 48
              k += codes[k + 1] == 5 ? 2 : (codes[k + 1] == 2 ? 4 : 0) # (backgrounds aren't kept)
            end
            k += 1
          end
          [fg, attr]
        end

        # The Style for state [fg, attr], one object per distinct state.
        def style_for(fg, attr)
          @styles[[fg, attr]] ||= begin
            index = fg && fg & Cells::INDEXED != 0 ? fg & 255 : nil
            if fg.nil? && attr.zero?
              PLAIN
            elsif (fg.nil? || index) && (role = SEQUENCE_ROLES[[index, attr & (Cells::BOLD | Cells::DIM)]])
              # (the dim role is the dimming: no DIM bit on top of it)
              Style.new(color: role, attr: role == :dim ? attr & ~(Cells::BOLD | Cells::DIM) : attr)
            elsif index && index < 16
              Style.new(color: HUE_ROLES[index % 8], attr: attr)
            elsif fg.nil?
              Style.new(color: :text, attr: attr)
            else
              Style.new(color: fg, attr: attr)
            end
          end
        end
      end
    end
  end
end
