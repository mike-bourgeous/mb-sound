module MB
  module Sound
    module MIDI
      module SysEx
        # A hex dump of SysEx messages for reading and reverse engineering
        # (`sysex.last.hex`, `dump.hex`): for each message a line with its
        # description and size, a line naming its header fields (what a
        # registered reader says, else F0, the manufacturer, and F7), then
        # 16 bytes a row with the offset in hex and the printable ASCII
        # beside them.
        #
        #     Behringer B-Control BCF2000 BCL line 3: "$fader 2", 18 bytes
        #     F0 | 00 20 32 Behringer | 00 device 1 | 14 BCF2000 | 20 BCL line | 00 03 index 3 | 8 text bytes | F7
        #     0000  F0 00 20 32 00 14 20 00  03 24 66 61 64 65 72 20  |.. 2.. ..$fader |
        #     0010  32 F7                                             |2.|
        class Hex
          # Bytes per row.
          ROW = 16

          attr_reader :messages

          # +messages+: SysEx::Messages (or anything SysEx.messages takes).
          def initialize(messages)
            @messages = messages.is_a?(Array) && messages.all?(Message) ? messages : SysEx.messages(messages)
          end

          # The lines of the dump.
          def lines
            @messages.each_with_index.flat_map do |m, i|
              head = "#{"#{i + 1}. " if @messages.length > 1}#{m.description}, #{m.size} bytes#{' (INCOMPLETE: no F7)' unless m.complete?}"
              [head, Hex.fields(m.to_a), *Hex.rows(m.to_a)].tap { |l| l << '' if @messages.length > 1 && i < @messages.length - 1 }
            end
          end

          def to_s = lines.join("\n")
          def inspect = to_s
          def pretty_print(q) = q.text(to_s)

          # The header fields of +bytes+ (an Array) in one line: a
          # registered reader's ([[offset, length, label, show], ...]; the
          # bytes of fields up to 4 long are shown unless +show+ is false),
          # else F0, the manufacturer ID with its name, the data byte count,
          # and F7.
          def self.fields(bytes)
            list = SysEx.readers(SysEx.manufacturer_id(bytes)).lazy.map { |r|
              begin
                r.header&.call(bytes)
              rescue StandardError
                nil
              end
            }.find(&:itself)
            list ||= begin
              id = SysEx.manufacturer_id(bytes) || []
              rest = bytes.length - 1 - id.length - (bytes.last == 0xF7 ? 1 : 0)
              f = [[0, 1, nil]]
              f << [1, id.length, SysEx.manufacturer(bytes)] unless id.empty?
              f << [1 + id.length, rest, "#{rest} data byte#{'s' unless rest == 1}", false] if rest > 0
              f << [bytes.length - 1, 1, nil] if bytes.last == 0xF7
              f
            end
            list.map { |offset, length, label, show = true|
              shown = show && length <= 4 ? bytes[offset, length].map { |b| format('%02X', b) }.join(' ') : ''
              [shown, label].reject { |s| s.nil? || s.empty? }.join(' ')
            }.join(' | ')
          end

          # The rows of +bytes+ (an Array): offset, 16 bytes in two groups
          # of 8, and the printable ASCII between bars.
          def self.rows(bytes)
            bytes.each_slice(ROW).with_index.map do |row, r|
              format('%04X  %-48s  |%s|', r * ROW, hex_cells(row.map { |b| format('%02X', b) }), ascii(row))
            end
          end

          # Cells (two characters each) spaced as a row: a gap after eight.
          def self.hex_cells(cells)
            cells.each_with_index.map { |c, i| i == 8 ? " #{c}" : c }.join(' ')
          end

          # Printable ASCII for +row+ (bytes), dots for the rest.
          def self.ascii(row) = row.map { |b| b >= 0x20 && b < 0x7F ? b.chr : '.' }.join
        end

        # The differences between two SysEx messages or dumps (`a.diff(b)`),
        # byte by byte: the count and offsets of differing bytes, and rows
        # where they differ printed for both sides, with carets under the
        # differing bytes (bytes past the shorter side's end count as
        # differing).  Dumps compare message by message; rows with no
        # difference fold into one line.
        #
        #     2 bytes differ (0x0011, 0x0012); a 23 bytes, b 23 bytes
        #     a 0010  32 0A 00 ...
        #     b 0010  32 0B 00 ...
        #                ^^
        class Diff
          attr_reader :a, :b

          # +a+ and +b+: anything SysEx.messages takes (Messages, Dumps,
          # bytes, file names).
          def initialize(a, b)
            @a = SysEx.messages(a)
            @b = SysEx.messages(b)
            @changes = nil
            @longest = 0
          end

          # Per message pair: [index, [differing offsets]].
          def changes
            @changes ||= (0...[@a.length, @b.length].max).map { |i|
              x = @a[i]&.to_a || []
              y = @b[i]&.to_a || []
              [i, (0...[x.length, y.length].max).reject { |j| x[j] == y[j] }]
            }
          end

          # The number of differing bytes (all messages).
          def count = changes.sum { |_, offs| offs.length }

          # True if every byte matches.
          def same? = count == 0
          alias_method :empty?, :same?

          # The differing offsets of a one-message comparison (or of the
          # first message pair).
          def offsets = changes.first ? changes.first[1] : []

          def lines
            out = []
            many = @a.length > 1 || @b.length > 1
            if many && same?
              return ["identical: #{@a.length} messages, #{@a.sum(&:size)} bytes"]
            elsif many
              differing = changes.count { |_, offs| !offs.empty? }
              out << "#{count} byte#{count == 1 ? ' differs' : 's differ'} in #{differing} of #{[@a.length, @b.length].max} messages; a #{@a.length} messages, b #{@b.length} messages"
            end
            changes.each do |i, offs|
              x = @a[i]&.to_a || []
              y = @b[i]&.to_a || []
              next if many && offs.empty?

              at = offs.first(6).map { |o| format('0x%04X', o) }.join(', ')
              at += ", ..." if offs.length > 6
              head = offs.empty? ? 'identical' : "#{offs.length} byte#{offs.length == 1 ? ' differs' : 's differ'} (#{at})"
              out << '' if many
              out << "#{"message #{i + 1}: " if many}#{head}; a #{x.length} bytes, b #{y.length} bytes"
              out << "  a: #{@a[i]&.description || '(none)'}"
              out << "  b: #{@b[i]&.description || '(none)'}" if @b[i]&.description != @a[i]&.description
              out.concat(rows(x, y, offs))
            end
            out
          end

          def to_s = lines.join("\n")
          def inspect = to_s
          def pretty_print(q) = q.text(to_s)

          private

          # Rows of +x+ and +y+ with differences, folding identical rows.
          def rows(x, y, offs)
            return [] if offs.empty?

            marked = offs.to_h { |o| [o, true] }
            @longest = [x.length, y.length].max
            n = (@longest + Hex::ROW - 1) / Hex::ROW
            out = []
            same = 0
            n.times do |r|
              range = (r * Hex::ROW)...((r + 1) * Hex::ROW)
              if range.none? { |o| marked[o] }
                same += 1
                next
              end
              out << "  (#{same} identical row#{'s' unless same == 1})" if same > 0
              same = 0
              out << row('a', r, x)
              out << row('b', r, y)
              carets = range.map { |o| marked[o] ? '^^' : '  ' }
              out << "        #{Hex.hex_cells(carets)}".rstrip
            end
            out << "  (#{same} identical row#{'s' unless same == 1})" if same > 0
            out
          end

          def row(side, r, bytes)
            cells = (0...Hex::ROW).map { |k|
              o = r * Hex::ROW + k
              (b = bytes[o]) ? format('%02X', b) : (o < @longest ? '--' : '  ')
            }
            part = bytes[r * Hex::ROW, Hex::ROW] || []
            format('%s %04X  %-48s  |%s|', side, r * Hex::ROW, Hex.hex_cells(cells), Hex.ascii(part))
          end
        end
      end
    end
  end
end
