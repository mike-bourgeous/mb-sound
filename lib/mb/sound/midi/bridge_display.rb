require 'io/console'

module MB
  module Sound
    module MIDI
      module Bridge
        # The bridge host's terminal display (the maintainer, 2026-12-13:
        # "separate counts into a table by type and show the count in bold
        # with a representative unicode icon when that message type was
        # recently sent"): a small table under the lines the host prints,
        # one row per kind of message, counts to the device, from it, and
        # refused, with a header line (the device, the hub, clients, how
        # long it has run, the --allow flags, a gone device).  A count shows
        # bold with its row's icon while a message of that kind passed that
        # way in the last RECENT seconds.
        #
        # The host counts on its own thread without allocating (#count:
        # Integers and Floats into fixed Arrays); a painter thread repaints
        # only when something changed (a count, a count's recent mark
        # ending, the header), at most RATE times a second, in one write a
        # frame.  Lines printed meanwhile (#say: refusals, the device gone
        # or back, the hub) go above the table, which is drawn again under
        # them in the same write.  Colors only where ColorPolicy allows
        # (--no-color, NO_COLOR, not a terminal: no SGR; the icons stay).
        # Not a terminal: no table while it runs; #summary at the end.
        class HostDisplay
          # Seconds a count stays bold after a message of its kind.
          RECENT = 1.0

          # Repaints a second at most.
          RATE = 5

          # The rows: [key, label, icon].  The icons are single-width
          # characters Konsole and other terminals draw without a color
          # font (the event monitor's ↳ for parameters).
          ROWS = [
            [:note, 'notes', '♪'],
            [:controller, 'controllers', '↕'],
            [:parameter, 'parameters (NRPN, RPN)', '↳'],
            [:program, 'program changes', '⇥'],
            [:bend, 'bend, pressure', '∿'],
            [:system, 'system (clock, start, ...)', '◷'],
            [:sysex_read, 'SysEx: read requests', '?'],
            [:sysex_write, 'SysEx: uploads, stores, settings', '⇡'],
            [:sysex_from, 'SysEx: replies and dumps', '⇣'],
            [:sysex_other, 'SysEx: other', '…'],
          ].freeze

          # Row indexes by key.
          ROW = ROWS.each_with_index.to_h { |(k, _, _), i| [k, i] }.freeze

          # Columns.
          DIRECTIONS = %i[to from refused].freeze
          COLUMN = { to: 0, from: 1, refused: 2 }.freeze

          # Policy classes (Bridge::Policy#classify) by SysEx row.
          SYSEX_ROWS = {
            identity: :sysex_read, read: :sysex_read,
            upload: :sysex_write, store: :sysex_write, recall: :sysex_write, global: :sysex_write, select: :sysex_write,
          }.freeze

          # Controllers that carry parameters (NRPN and RPN selects, data
          # entry, increment and decrement).
          PARAMETER_CCS = [6, 38, 96, 97, 98, 99, 100, 101].freeze

          # The row (an index into ROWS) of a message's +bytes+ (a binary
          # String) going +dir+ (:to, :from), +klass+ the Policy's class of
          # a message to the device.  Allocates nothing.
          def self.row_of(bytes, dir, klass = nil)
            st = bytes.getbyte(0).to_i
            return ROW[:system] if st >= 0xF1
            if st == 0xF0 || st == 0xF7
              return ROW[:sysex_from] if dir == :from

              k = SYSEX_ROWS[klass]
              return ROW[k || :sysex_other]
            end

            case st & 0xF0
            when 0x80, 0x90 then ROW[:note]
            when 0xB0 then PARAMETER_CCS.include?(bytes.getbyte(1).to_i) ? ROW[:parameter] : ROW[:controller]
            when 0xC0 then ROW[:program]
            else ROW[:bend] # (0xA0 poly pressure, 0xD0 channel pressure, 0xE0 bend)
            end
          end

          attr_reader :counts

          # +io+: the terminal (the host's err); +color+: SGR allowed;
          # +header+: a block giving the header's parts (Strings, the first
          # the device), +gone+: a block giving the gone device's reason or
          # nil; +clock+ gives seconds.
          def initialize(io, color: ColorPolicy.color?(io), clock: nil, &header)
            @io = io
            @color = color
            @clock = clock || -> { MB::U.clock_now }
            @header = header || -> { [] }
            @counts = Array.new(ROWS.length * 3, 0)
            @last = Array.new(ROWS.length * 3, -Float::INFINITY)
            @changes = 0
            @painted = nil # [changes, recent bits, header] of the frame on screen
            @lines = 0     # lines of the table on screen
            @out = Mutex.new
            @thread = nil
            @stop = false
          end

          # Counts one message in +row+ (ROWS index) and +dir+ (:to, :from,
          # :refused) at +now+.  Allocates nothing (the host's thread).
          def count(row, dir, now = @clock.call)
            i = row * 3 + COLUMN[dir]
            @counts[i] += 1
            @last[i] = now
            @changes += 1
            nil
          end

          # The count in +row+ (a key or index) and +dir+.
          def [](row, dir)
            row = ROW.fetch(row) if row.is_a?(Symbol)
            @counts[row * 3 + COLUMN[dir]]
          end

          # Starts the painter thread.  Returns self.
          def start
            @thread ||= Thread.new do
              Thread.current.name = 'bridge display'
              Thread.current.report_on_exception = false
              until @stop
                paint
                sleep 1.0 / RATE
              end
            end
            self
          end

          # Stops painting and takes the table off the screen (the closing
          # summary goes there).
          def stop
            @stop = true
            @thread&.join(1)
            @thread = nil
            @out.synchronize do
              @io.write(erase) if @lines > 0
              @lines = 0
              @painted = nil
            end
            nil
          end

          # Prints +text+ (a line) above the table, drawing the table again
          # under it, in one write.
          def say(text)
            @out.synchronize do
              frame = @thread ? lines(@clock.call) : []
              @io.write("#{erase}#{text}\n#{frame.map { |l| "#{l}\e[K\n" }.join}")
              @lines = frame.length
              @painted = nil
            end
          end

          # Repaints if anything shown changed (the painter's pass).
          # Returns true when it wrote.
          def paint(now = @clock.call)
            key = [@changes, recent_bits(now), @header.call]
            return false if key == @painted

            @out.synchronize do
              frame = lines(now)
              @io.write("#{erase}#{frame.map { |l| "#{l}\e[K\n" }.join}")
              @lines = frame.length
              @painted = key
            end
            true
          end

          # The table's lines at +now+ (with SGR when colored).
          def lines(now = @clock.call)
            head = @header.call
            text = head.empty? ? 'midi bridge' : "midi bridge: #{head.join(' | ')}"
            # (one row: a wrapped line would leave the cursor short of the
            # table's top when it is drawn again)
            w = width
            text = "#{text[0, w - 2]}…" if text.length > w - 1
            out = [text]
            out << "#{' ' * 34}#{'to device'.rjust(11)}#{'from it'.rjust(11)}#{'refused'.rjust(11)}"
            ROWS.each_with_index do |(_, label, icon), r|
              cells = (0..2).map do |c|
                i = r * 3 + c
                n = @counts[i].to_s
                recent = now - @last[i] <= RECENT
                text = recent ? "#{icon} #{n}" : n
                cell = text.rjust(11)
                next cell unless @color

                if recent
                  ColorPolicy.sgr(cell, c == 2 ? :warn : :key, bold: true)
                else
                  @counts[i].zero? ? ColorPolicy.sgr(cell, :dim) : cell
                end
              end
              out << "  #{label.ljust(32)}#{cells.join}"
            end
            out
          end

          # The counts as a plain table (the host's closing summary).
          def summary
            out = ["#{' ' * 34}#{'to device'.rjust(11)}#{'from it'.rjust(11)}#{'refused'.rjust(11)}"]
            ROWS.each_with_index do |(_, label, _), r|
              next if (0..2).all? { |c| @counts[r * 3 + c].zero? }

              out << "  #{label.ljust(32)}#{(0..2).map { |c| @counts[r * 3 + c].to_s.rjust(11) }.join}"
            end
            out.length == 1 ? ['  (no messages)'] : out
          end

          private

          # The terminal's columns (80 when it can't tell).
          def width
            cols = @io.respond_to?(:winsize) ? @io.winsize[1] : 0
            cols.to_i > 20 ? cols : 80
          rescue StandardError
            80
          end

          # The cursor back to the table's first line and the rest of the
          # screen cleared ("" when no table is on the screen).
          def erase = @lines > 0 ? "\r\e[#{@lines}A\e[J" : ''

          # Which counts are bold now, as an Integer's bits.
          def recent_bits(now)
            bits = 0
            @last.each_with_index { |t, i| bits |= (1 << i) if now - t <= RECENT }
            bits
          end
        end
      end
    end
  end
end
