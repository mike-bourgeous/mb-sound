module MB
  module Sound
    module UI
      # Reline's widths of the line being typed, without an object per
      # character where every character is plain (dropouts-real-1).
      #
      # Reline draws the whole line again at each key, and finds its width
      # and where it wraps by scanning it a character at a time, five
      # objects each: a 100-character line typed at 10 keys a second made
      # 32 000 objects a second, more than the screen and the sound
      # together, so collections came twice as often while a long line was
      # typed.  Both 40 ms dropouts of the maintainer's evening of
      # 2026-12-22 were major collections that ran out of room while he
      # typed a note.
      #
      # Printable ASCII, colored by Pry or not, is as wide as it is long,
      # so those strings are measured whole; anything else (wide or
      # combining characters, control characters, a line that wraps) goes to
      # Reline as before.  Prepended to Reline::Unicode's class methods by
      # bin/sound.rb.
      module LineWidths
        PLAIN = /\A[\x20-\x7e]*\z/
        # (as Reline::Unicode::CSI_REGEXP)
        COLOR = /\e\[[\x30-\x3f]*[\x20-\x2f]*[a-zA-Z]/
        # (what a prompt marks as taking no room: its colors)
        MARKED_OR_COLOR = /\x01[\e\x20-\x7e]*\x02|#{COLOR}/

        def self.install!
          return unless defined?(::Reline::Unicode)
          ::Reline::Unicode.singleton_class.prepend(self) unless ::Reline::Unicode.singleton_class.ancestors.include?(self)
        end

        # The width of +str+ if it is all printable ASCII (and with
        # +colors+, color sequences; with +marked+, a prompt's marked parts
        # too), else nil.
        def self.plain_width(str, colors, marked = false)
          return nil unless str.encoding == Encoding::UTF_8 && str.ascii_only?
          return str.bytesize if str.match?(PLAIN)
          return nil unless colors

          # (in one pass: what is left on both sides of a part never joins
          # into a new sequence)
          bare = str.gsub(marked ? MARKED_OR_COLOR : COLOR, '')
          bare.match?(PLAIN) ? bare.bytesize : nil
        end

        def calculate_width(str, allow_escape_code = false)
          LineWidths.plain_width(str, allow_escape_code, true) || super
        end

        def split_line_by_width(str, max_width, encoding = str.encoding, offset: 0)
          width = encoding == Encoding::UTF_8 ? LineWidths.plain_width(str, true) : nil
          width && offset + width < max_width ? [+str.dup] : super
        end

        def escape_for_print(str)
          str.encoding == Encoding::UTF_8 && str.match?(PLAIN) ? str.dup : super
        end
      end
    end
  end
end
