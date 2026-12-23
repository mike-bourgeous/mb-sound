module MB
  module Sound
    class Session
      # A list of live cables ([knob, cable, muted], as
      # SoundEdits#cables_to_come gives them) as rows to print (WireText).
      #
      # A knob counts its cables of one word (`key`, `key[1]`), and a `wire`
      # line gives the first name that is free.  So where `key` was unwired
      # and `key[1]` is left, the text wires it as `key`, unless something
      # else in the text says `key[1]` (an assignment, a scene's value, its
      # amount's own `knob` line): then the row says what has to be wired
      # before it (WireText::Row#after).
      class CableRows
        # A block gives a cable's amount where that isn't what it is now.
        def initialize(list, &amount)
          @amount = amount || ->(_) {}
          @list = list.map { |k, cb, muted| [k, cb, cb.row(k, muted: muted, amount: @amount.call(cb))] }
        end

        # Every cable's row under the name it has now.
        def rows = @list.map(&:last)

        # The row of cable +cb+.
        def of(cb) = @list.find { |_, c, _| c.equal?(cb) }&.last

        # The rows to print with +wires+ (the WireText made of #rows)
        # beside the text +other+ (Strings), without those of +except+
        # (cables).
        def printed(wires, other, except: [])
          text = other.join("\n")
          @list.group_by(&:first).values.flat_map { |list|
            list = list.reject { |_, cb, _| except.any? { |x| x.equal?(cb) } }
            counts = Hash.new(0)
            fresh = list.map { |k, cb, row|
              next row unless wires.printable?(row)

              n = counts[cb.name_parts[0]] += 1
              cb.name_parts[1] == n - 1 ? row : cb.row(k, muted: row.muted, number: n - 1, amount: @amount.call(cb))
            }
            # (nor a new name the text says of a cable that is gone)
            kept = list.zip(fresh).any? { |(_, _, row), f| f.path != row.path && (said?(text, row.path) || said?(text, f.path)) }
            kept ? list.map(&:last) : fresh
          }
        end

        # True if +text+ names +path+ or its amount.
        def self.said?(text, path)
          text.match?(/#{Regexp.escape(path.to_s)}(?![\w\[])/)
        end

        private

        def said?(...) = self.class.said?(...)
      end
    end
  end
end
