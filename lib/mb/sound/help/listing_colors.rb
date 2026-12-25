require 'prism'

module MB
  module Sound
    module Help
      # Colors for the text of a console result (Help.print_result).  Pry
      # colors everything a value prints as Ruby, but many of ours print
      # listings with prose in them (`find :bass`, `L.inst`, `changes`),
      # where an apostrophe opened a string and turned the rest of the
      # listing red (the maintainer, 2026-12-24: "The syntax highlighting
      # used by `find :bass` turns everything red after an apostrophe").
      # Text that is Ruby keeps Pry's colors; other text is colored a line
      # at a time, an apostrophe in a word is no quote, and a line that
      # still opens a string it doesn't close has no colors.
      module ListingColors
        # Stands for a word's apostrophe while the line is colored: a
        # letter to the highlighter.
        APOSTROPHE = "\u02bc"

        # A quoted string (kept), or an apostrophe in or after a word.
        QUOTES = /(?<![[:alnum:]_])'[^'\n]*'(?![[:alpha:]])|(?<=[[:alnum:]_])'/

        module_function

        # +text+ with ANSI colors.
        def color(text)
          return Pry::SyntaxHighlighter.highlight(text) unless text.match?(/['"`\/%]/)
          return text unless text.valid_encoding?
          return Pry::SyntaxHighlighter.highlight(text) if Prism.parse_success?(text)
          text.each_line.map { |l| line(l) }.join
        end

        # One +line+ of a listing with ANSI colors, or as it is.
        def line(line)
          return line if line.include?(APOSTROPHE)
          masked = line.gsub(QUOTES) { |m| m == "'" ? APOSTROPHE : m }
          tokens = Pry::SyntaxHighlighter.tokenize(masked)
          closed?(tokens) ? tokens.term.gsub(APOSTROPHE, "'") : line
        end

        # True unless +tokens+ (CodeRay's: text and kind by turns) open a
        # string, regexp, or shell literal that nothing closes.
        def closed?(tokens)
          open = []
          tokens.each_slice(2) do |what, kind|
            case what
            when :begin_group then open << [kind, 0]
            when :end_group
              kind, quotes = open.pop
              return false if quotes < 2 && %i[string regexp shell].include?(kind)
            else open.last[1] += 1 if kind == :delimiter && open.last
            end
          end
          open.empty?
        end

        # Pry's printer with these colors (made on first use: the console
        # loads Pry, `require 'mb/sound'` doesn't).
        def printer
          @printer ||= Class.new(Pry::ColorPrinter) do
            def text(str, width = str.length)
              return super if str.include?("\e[") || str.start_with?('#<') || str.length < 2
              super("\e[0m#{ListingColors.color(str)}", width)
            end
          end
        end

        # Prints +value+ to +output+ as Pry::ColorPrinter.pp does.
        def pp(value, output, width)
          q = printer.new(output, width, "\n")
          q.guard_inspect_key { q.pp(value) }
          q.flush
          output << "\n"
        end
      end
    end
  end
end
