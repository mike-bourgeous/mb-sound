module MB
  module Sound
    module MIDI
      # One MIDI event as a row of styled text, the way a MIDI monitor shows
      # it (midi-events-1, 2026-12-12; the maintainer: "the formatting
      # should be shared if possible"): bin/midi/midi_events.rb prints these
      # rows as lines (colored in the terminal UI's theme on a terminal,
      # plain when piped) and the terminal UI's :midi_events pane draws the
      # same rows, so a capture from either reads the same.
      #
      #      time    since ch   kind      subject                 value bytes
      #     12.345  +0.021 ch1  cc        74 Brightness              90 B0 4A 5A
      #     12.345  +0.000 ch1  note on   C4 60                    v100 90 3C 64
      #
      # The columns: the event's time in seconds to the millisecond, the
      # time since the previous row (+0.000 for a burst read together;
      # blank for the first), the channel counted from 1 (blank for system
      # messages), the kind, the subject (a note's name and number with C4
      # = 60, a controller's number and standard name from ControlNames, a
      # SysEx message's length), the value (velocity, controller value,
      # bend from -8192 to +8191, program counted from 1), and the bytes in
      # hex.  A Row is a list of [text, role] segments (roles of the UI
      # theme: :text, :dim, :key, :name, ...), which Canvas#line draws as
      # is and #ansi turns into SGR colors.
      #
      #     fmt = MB::Sound::MIDI::EventFormat.new             # the full format (pipes, logs)
      #     fmt = MB::Sound::MIDI::EventFormat.new(width: 80)  # fitted to 80 columns
      #     row = fmt.row([0xb0, 74, 90], time: 12.345)        # (the time since the last row: automatic)
      #     row.plain                                          # => "   12.345          ch1  cc        74 Brightness ..."
      #     fmt.ansi(row)                                      # the same in colors
      #     canvas.line(y, *row.segments)                      # in a pane
      #
      # Widths: without +width+ every column is there at its full size (so
      # captures diff cleanly); with one, the bytes go first (cut with an
      # ellipsis, then left out below 72 columns), then the subject
      # narrows (controller names cut), then the time since the previous
      # row goes (below 48 columns).  Below 37 columns rows are longer than
      # the width (a pane clips them).
      #
      # #row also takes a MIDI::Event: its bytes, or for a decoded
      # parameter (a :param Event from MIDI::ParamDecoder: an RPN, NRPN, or
      # 14-bit controller pair made of several controller messages) a
      # derived row, "↳ nrpn" in the kind column and .param_text ("nrpn
      # 1:23 = 8192 (msb only)", the one place that text is made) in the
      # subject's place.  Other events this formatter doesn't know: give
      # +text:+ (the event's own text, e.g. MIDI::Event#to_s) and
      # optionally +kind:+ and +channel:+; the text then fills the subject
      # and value columns.  Bytes that don't decode and come without text
      # show their hex as the subject.
      class EventFormat
        # Column widths (the full format).
        TIME = 9
        DELTA = 8
        CHANNEL = 4
        KIND = 9
        SUBJECT = 23
        VALUE = 5

        # Hex bytes shown at most (longer SysEx messages end in "… N
        # bytes"; fitted rows cut the hex with an ellipsis).
        HEX_BYTES = 16

        # Columns of a full row before the bytes.
        BASE = TIME + 1 + DELTA + 1 + CHANNEL + 1 + KIND + 1 + SUBJECT + 1 + VALUE

        # The narrowest subject (a note: "C#-1 13").
        MIN_SUBJECT = 8

        # Widths from which the bytes show (at least "B0 4A 5A"), and below
        # which the time since the previous row is left out.
        HEX_FROM = BASE + 1 + 8
        DELTA_FROM = BASE - SUBJECT + MIN_SUBJECT

        # Theme roles by kind.
        ROLES = {
          'note on' => :name, 'note off' => :dim, 'poly pres' => :queued, 'cc' => :key, 'program' => :warn,
          'pressure' => :queued, 'bend' => :queued,
        }.freeze

        # System messages (0xF0..0xFF) by status: their kinds.
        SYSTEM = {
          0xF0 => 'sysex', 0xF1 => 'mtc qf', 0xF2 => 'song pos', 0xF3 => 'song sel', 0xF6 => 'tune req', 0xF7 => 'sysex end',
          0xF8 => 'clock', 0xFA => 'start', 0xFB => 'continue', 0xFC => 'stop', 0xFE => 'sensing', 0xFF => 'reset',
        }.freeze

        # Note names by pitch class.
        NOTE_NAMES = %w[C C# D D# E F F# G G# A A# B].freeze

        # "C4 60" for each note number (C4 = 60), frozen.
        NOTES = Array.new(128) { |n| "#{NOTE_NAMES[n % 12]}#{n / 12 - 1} #{n}".freeze }.freeze

        # "ch1".."ch16" padded to the channel column, frozen.
        CHANNELS = Array.new(16) { |c| "ch#{c + 1}".ljust(CHANNEL).freeze }.freeze

        # "00".."FF", frozen.
        HEX = Array.new(256) { |b| format('%02X', b).freeze }.freeze

        # The column headings for the full format, as a Row (#header).
        HEADINGS = %w[time since ch kind subject value bytes].freeze

        # A formatted row: [text, role] segments (role nil for the plain
        # spaces between columns).  #plain is its text without trailing
        # spaces.
        class Row
          attr_reader :segments

          def initialize(segments)
            @segments = segments.freeze
            @plain = nil
          end

          # The row's text (no colors, no trailing spaces), frozen.
          def plain
            @plain ||= @segments.map { |s| s.is_a?(Array) ? s[0] : s }.join.rstrip.freeze
          end

          alias to_s plain

          def inspect = "#<#{self.class.name} #{plain.inspect}>"
        end

        # The width rows are fitted to (nil: the full format).
        attr_reader :width

        # +width+: the columns to fit (a terminal's width), or nil for the
        # full format.
        def initialize(width: nil)
          raise ArgumentError, "width: is a number of columns or nil (got #{width.inspect})" unless width.nil? || width.is_a?(Integer)
          @width = width
          @last = nil
          @delta = width.nil? || width >= DELTA_FROM
          @hex = width.nil? ? HEX_BYTES * 3 - 1 : (width >= HEX_FROM ? width - BASE - 1 : 0)
          fixed = BASE - SUBJECT - (@delta ? 0 : DELTA + 1)
          @subject = width.nil? ? SUBJECT : (width - fixed - (@hex > 0 ? @hex + 1 : 0)).clamp(MIN_SUBJECT, SUBJECT)
          @prefix = TIME + 1 + (@delta ? DELTA + 1 : 0) + CHANNEL + 1 + KIND + 1
          @blank_delta = (' ' * DELTA).freeze
          @blank_channel = (' ' * CHANNEL).freeze
        end

        # True when rows show the time since the previous row.
        def delta? = @delta

        # True when rows show the bytes in hex.
        def hex? = @hex > 0

        # Seconds from time +from+ to time +to+ as the rows show them:
        # between the shown milliseconds, so the column adds up with the
        # times beside it (nil without +from+).
        def self.delta(from, to)
          from && (ms(to) - ms(from)) / 1000.0
        end

        # Time +t+ (seconds) in whole milliseconds as the time column shows
        # it: rounded as format('%.3f') rounds (0.3125 shows as 0.312, where
        # (0.3125 * 1000).round is 313).
        def self.ms(t) = format('%.3f', t.to_f).delete('.').to_i

        # A decoded parameter (a :param Event from MIDI::ParamDecoder: an
        # RPN, an NRPN, or a 14-bit controller pair) as text, without its
        # channel: "nrpn 1:23 = 8192", "rpn 0:0 Bend Range = 1536 (12.00)",
        # "cc 1+33 Mod Wheel = 8197", with " (msb only)", " (lsb only)", or
        # " step" for a value that wasn't a whole pair.  The one place this
        # text is made: parameter rows here, UI::Poll.param_text (the :midi
        # pane, MidiViewer's plain lines) and so every MIDI monitor.
        def self.param_text(event)
          p = event.param
          how = p.step ? ' step' : (p.lsb_received ? (p.msb_received ? '' : ' (lsb only)') : ' (msb only)')
          halves = p.kind == :rpn && event.note == 0 ? " (#{p.value_msb}.#{p.value_lsb.to_s.rjust(2, '0')})" : ''
          "#{ParamNames.label(p.kind, event.note)} = #{event.raw}#{halves}#{how}"
        end

        # The kind column of a decoded parameter's row: "↳ rpn", "↳ nrpn",
        # "↳ cc14" (the arrow: made from the controllers listed above it).
        PARAM_KINDS = { rpn: '↳ rpn', nrpn: '↳ nrpn', cc14: '↳ cc14' }.freeze

        # Forgets the previous row's time (the next row's time since it is
        # blank).
        def reset!
          @last = nil
          self
        end

        # The headings over the columns, as a Row in the dim role.
        def header
          parts = [HEADINGS[0].rjust(TIME)]
          parts << HEADINGS[1].rjust(DELTA) if @delta
          parts.push(HEADINGS[2].ljust(CHANNEL), HEADINGS[3].ljust(KIND), HEADINGS[4].ljust(@subject), HEADINGS[5].rjust(VALUE))
          parts << HEADINGS[6] if hex?
          Row.new([[parts.join(' ').freeze, :dim]])
        end

        # Event +bytes+ (an Array of Integers or a binary String; nil for an
        # event without bytes; or a MIDI::Event: its bytes, a decoded
        # :param Event's .param_text in a derived row "↳ nrpn", or the
        # Event's own text) at +time+ (seconds) as a Row.  +delta+:
        # seconds since the previous row, nil for none (blank), or :auto
        # (the default: from the previous call's time).  +kind+, +text+,
        # and +channel+ (1..16) describe an event this formatter doesn't
        # decode (see the class description).
        def row(bytes, time:, delta: :auto, kind: nil, text: nil, channel: nil)
          if bytes.is_a?(Event)
            e = bytes
            if e.type == :param && e.param
              # (a decoded parameter: derived from the controllers above it)
              kind ||= PARAM_KINDS.fetch(e.param.kind, "↳ #{e.param.kind}")
              text ||= EventFormat.param_text(e)
              channel ||= e.channel && e.channel + 1
              bytes = nil
            else
              text ||= e.to_s if e.bytes.nil?
              bytes = e.bytes
            end
          end
          bytes = bytes.bytes if bytes.is_a?(String)
          t = time.to_f
          if delta == :auto
            delta = EventFormat.delta(@last, t)
            @last = t
          end
          dkind, dch, subject, value = decode(bytes)
          known = !dkind.nil? && text.nil?
          kind = (kind || dkind || 'event').to_s
          ch = channel.nil? ? dch : Chart.channel!(channel) # (counted from 1: 0 raises with the hint)
          role = kind.start_with?('↳') ? :dim : ROLES.fetch(kind, SYSTEM.value?(kind) ? :title : :text)

          segs = [[time_text(t), :text], ' ']
          segs.push([delta_text(delta), :dim], ' ') if @delta
          segs.push([ch ? CHANNELS[ch - 1] : @blank_channel, :name], ' ', [kind.ljust(KIND), role], ' ')
          if known
            segs.push([fit(subject, @subject).ljust(@subject), :text], ' ', [value.rjust(VALUE), :key])
          else
            txt = (text || (bytes ? hex_text(bytes, nil) : '')).to_s
            room = @subject + 1 + VALUE
            hex = hex? && text && bytes && !bytes.empty?
            # (the text takes the bytes' room too when there are none)
            fit_to = hex || @width.nil? ? room : [@width - @prefix, room].max
            segs << [(@width.nil? ? txt : fit(txt, fit_to)).ljust(room), :text]
            segs.push(' ', [hex_text(bytes, @width && @hex), :dim]) if hex
            return Row.new(segs)
          end
          segs.push(' ', [hex_text(bytes, @width && @hex), :dim]) if hex? && bytes && !bytes.empty?
          Row.new(segs)
        end

        # A note between rows (realtime message states: see
        # RealtimeSummary) at +time+: the time, then "-- " and +text+ in
        # +role+.
        def notice(text, time:, role: :warn)
          segs = [[time_text(time.to_f), :text], ' ']
          segs.push(@blank_delta, ' ') if @delta
          segs << ["-- #{text}", role]
          Row.new(segs)
        end

        # +row+ as a terminal line: in the theme's colors (ColorPolicy.sgr)
        # when +color+, else its plain text.
        def ansi(row, color: true)
          return row.plain unless color

          out = +''
          row.segments.each do |s|
            if s.is_a?(Array)
              out << (s[1] ? ColorPolicy.sgr(s[0], s[1]) : s[0])
            else
              out << s
            end
          end
          out.rstrip!
          out
        end

        # [kind, channel (1..16 or nil), subject, value] for +bytes+
        # (Integers), or [nil] for bytes it doesn't know.
        def decode(bytes)
          st = bytes&.first
          return [nil] if st.nil? || st < 0x80

          d1 = bytes[1].to_i
          d2 = bytes[2].to_i
          if st < 0xF0
            ch = (st & 15) + 1
            case st & 0xF0
            when 0x80 then ['note off', ch, NOTES[d1 & 127], "v#{d2}"]
            when 0x90 then [d2 > 0 ? 'note on' : 'note off', ch, NOTES[d1 & 127], "v#{d2}"]
            when 0xA0 then ['poly pres', ch, NOTES[d1 & 127], d2.to_s]
            when 0xB0
              name = ControlNames.short(d1)
              [CC, ch, name ? "#{d1} #{name}" : d1.to_s, d2.to_s]
            when 0xC0 then ['program', ch, '', (d1 + 1).to_s]
            when 0xD0 then ['pressure', ch, '', d1.to_s]
            else
              b = (d2 << 7 | d1) - 8192
              ['bend', ch, '', b > 0 ? "+#{b}" : b.to_s]
            end
          else
            kind = SYSTEM[st] || 'undefined'
            case st
            when 0xF0 then [kind, nil, "#{bytes.length} bytes", '']
            when 0xF1 then [kind, nil, MTC_PIECES[d1 >> 4], (d1 & 15).to_s]
            when 0xF2 then [kind, nil, 'sixteenths', (d2 << 7 | d1).to_s]
            when 0xF3 then [kind, nil, 'song', d1.to_s]
            else [kind, nil, '', '']
            end
          end
        end

        CC = 'cc'.freeze

        # MIDI time code quarter-frame pieces (0xF1's high nibble).
        MTC_PIECES = ['frames lo', 'frames hi', 'seconds lo', 'seconds hi', 'minutes lo', 'minutes hi', 'hours lo', 'hours hi'].map(&:freeze).freeze

        private

        def time_text(t) = format('%.3f', t).rjust(TIME)

        def delta_text(d)
          return @blank_delta if d.nil?
          (d < 1000 ? format('+%.3f', d) : format('+%.0f', d)).rjust(DELTA)
        end

        # Up to +room+ columns of +bytes+ in hex (nil: HEX_BYTES of them),
        # cut with an ellipsis.
        def hex_text(bytes, room)
          n = bytes.length
          s = bytes.first(HEX_BYTES).map { |b| HEX[b & 255] }.join(' ')
          s << " … #{n} bytes" if n > HEX_BYTES
          room && s.length > room ? fit(s, room) : s
        end

        def fit(str, n)
          str.length <= n ? str : "#{str[0, n - 1]}…"
        end
      end
    end
  end
end
