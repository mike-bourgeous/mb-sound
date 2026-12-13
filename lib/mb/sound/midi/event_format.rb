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
      #      time    since ch   kind       number value name                bytes
      #     12.345          ch1  cc             74    90 Brightness          B0 4A 5A
      #     12.345   +0.000 ch1  note on        60  v100 C4 ↓                90 3C 64
      #     12.346   +0.001 ch1  ↳ nrpn       1:23  8192
      #
      # The columns: the event's time in seconds to the millisecond, the
      # time since the previous row (+0.000 for a burst read together;
      # blank for the first), the channel counted from 1 (blank for system
      # messages), the kind, the number (a controller's, a note's with C4
      # = 60, a program's counted from 1, a decoded parameter's "1:23" or
      # "1+33"; right-aligned so numbers line up; blank for bend, pressure,
      # and system messages), the value (velocity, controller value, bend
      # from -8192 to +8191), the name (a controller's or parameter's
      # standard name from ControlNames or ParamNames, blank when it has
      # none; a note's "C4" with ↓ pressed or ↑ released; a SysEx
      # message's length), and the bytes in hex (for a decoded parameter: what it was made of, "(msb
      # only)", a bend range's "(12.00)").  The maintainer (2026-12-12):
      # "I'd like CC number as a separate column in midi_events.rb rather
      # than part of the subject column."  A Row is a list of [text, role] segments (roles of the UI
      # theme: :text, :dim, :key, :name, ...), which Canvas#line draws as
      # is and #ansi turns into SGR colors.
      #
      #     fmt = MB::Sound::MIDI::EventFormat.new             # the full format (pipes, logs)
      #     fmt = MB::Sound::MIDI::EventFormat.new(width: 80)  # fitted to 80 columns
      #     row = fmt.row([0xb0, 74, 90], time: 12.345)        # (the time since the last row: automatic)
      #     row.plain                                          # => "   12.345          ch1  cc             74    90 Brightness ..."
      #     fmt.ansi(row)                                      # the same in colors
      #     canvas.line(y, *row.segments)                      # in a pane
      #
      # Widths: without +width+ every column is there at its full size (so
      # captures diff cleanly); with one, columns give way in this order:
      # the bytes are cut with an ellipsis, then left out (below 76
      # columns); names are cut (below 67); the name column goes (below
      # 54); the time since the previous row goes (below 47).  The number
      # column always stays: numbers are what people read when mapping a
      # control surface.  Below 38 columns rows are longer than the width
      # (a pane cuts them).
      #
      # #row also takes a MIDI::Event: its bytes, or for a decoded
      # parameter (a :param Event from MIDI::ParamDecoder: an RPN, NRPN, or
      # 14-bit controller pair made of several controller messages) a
      # derived row: "↳ nrpn" in the kind column, the parameter's number,
      # value, and name in theirs, from .param_fields, the same pieces
      # .param_text joins into one string ("nrpn 1:23 = 8192 (msb only)")
      # for the :midi pane, the history, and MidiViewer's plain lines.
      # Other events this formatter doesn't know: give +text:+ (the
      # event's own text, e.g. MIDI::Event#to_s) and optionally +kind:+ and
      # +channel:+; the text then fills the number, value, and name
      # columns.  Bytes that don't decode and come without text show their
      # hex there.
      class EventFormat
        # Column widths (the full format).
        TIME = 9
        DELTA = 8
        CHANNEL = 4
        KIND = 9
        NUMBER = 7 # ("127:127", an NRPN's number)
        NAME = 19 # ("Portamento Time LSB")
        VALUE = 5

        # Hex bytes shown at most (longer SysEx messages end in "… N
        # bytes"; fitted rows cut the hex with an ellipsis).
        HEX_BYTES = 16

        # Columns of a full row before the bytes.
        BASE = TIME + 1 + DELTA + 1 + CHANNEL + 1 + KIND + 1 + NUMBER + 1 + NAME + 1 + VALUE

        # The narrowest name column (a note: "C#-1").
        MIN_NAME = 6

        # Widths from which the bytes show (at least "B0 4A 5A"), below
        # which the name column is left out, and below which the time since
        # the previous row is too (see the class description).
        HEX_FROM = BASE + 1 + 8
        NAME_FROM = BASE - NAME + MIN_NAME
        DELTA_FROM = BASE - NAME - 1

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

        # "C4" for each note number (C4 = 60), frozen.
        NOTES = Array.new(128) { |n| "#{NOTE_NAMES[n % 12]}#{n / 12 - 1}".freeze }.freeze

        # "C4 ↓" (pressed) and "C4 ↑" (released) for each note number, frozen.
        NOTES_ON = NOTES.map { |n| "#{n} ↓".freeze }.freeze
        NOTES_OFF = NOTES.map { |n| "#{n} ↑".freeze }.freeze

        # "0".."128", frozen (128: a program's number counted from 1).
        NUMBERS = Array.new(129) { |n| n.to_s.freeze }.freeze

        # "ch1".."ch16" padded to the channel column, frozen.
        CHANNELS = Array.new(16) { |c| "ch#{c + 1}".ljust(CHANNEL).freeze }.freeze

        # "00".."FF", frozen.
        HEX = Array.new(256) { |b| format('%02X', b).freeze }.freeze

        # The column headings for the full format, as a Row (#header).
        HEADINGS = %w[time since ch kind number value name bytes].freeze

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
          # (the name column: full, cut, or left out; the class description)
          @name = width.nil? || width >= BASE ? NAME : (width >= NAME_FROM ? width - (BASE - NAME) : 0)
          @prefix = TIME + 1 + (@delta ? DELTA + 1 : 0) + CHANNEL + 1 + KIND + 1
          @blank_delta = (' ' * DELTA).freeze
          @blank_channel = (' ' * CHANNEL).freeze
        end

        # True when rows show the time since the previous row.
        def delta? = @delta

        # True when rows show the bytes in hex.
        def hex? = @hex > 0

        # True when rows show the name column.
        def name? = @name > 0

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
        # channel: "nrpn 151 (1:23) = 8192", "rpn 0 (0:0) Bend Range = 1536
        # (12.00)", "cc 1+33 Mod Wheel = 8197", with " (msb only)" or "
        # (lsb only)" for a value that wasn't a whole pair, a step (Data
        # Increment or Decrement) as "nrpn 151 (1:23) +1 = 8193", a step of
        # a parameter with no known value as "nrpn 2 (0:2) +1", and a
        # parameter that has only sent MSBs as its 7-bit value, "nrpn 1
        # (0:1) = 94 7-bit" (midi-params-2).  The
        # name part is ParamNames.label.  The one place this text is made:
        # parameter rows here, UI::Poll.param_text (the :midi pane,
        # MidiViewer's plain lines) and so every MIDI monitor.
        #
        # +steps+: a burst of that many steps shown as one (StepBursts):
        # "nrpn 2 (0:2) +20 (20 steps)", "+2 = 8194 (4 steps)" for a burst
        # whose steps went both ways (its sum, then its count).  A value
        # from a lone half or a 7-bit one names the controller it came from
        # ("= 0 7-bit cc 6", "(lsb only) cc 38"; midi-params-2, the
        # maintainer's "2+3 as recommended").  An Event's +param+ may also
        # be given a StepBurst.
        def self.param_text(event, steps: nil)
          event, steps = event.event, event.count if event.is_a?(StepBurst)
          word, number, halves, name, value, extra, step = param_fields(event, steps: steps)
          label = "#{word} #{number}#{" #{halves}" if halves}#{" #{name}" if name}"
          tail = extra.empty? ? '' : " #{extra}"
          return "#{label} #{step}#{tail}" if step && value.nil?
          step ? "#{label} #{step} = #{value}#{tail}" : "#{label} = #{value}#{tail}"
        end

        # The pieces of a decoded parameter, which .param_text joins into
        # one string and a monitor row puts in its columns (one source for
        # both): [the kind as people read it ("rpn", "nrpn", "cc"), the
        # number (an NRPN's or RPN's 14-bit number, "151"; a pair's "1+33"),
        # its MSB:LSB halves ("(1:23)", nil for a pair), the name
        # (ParamNames.short, or nil), the value (0..16383, as text; 0..127
        # for a 7-bit one; nil for a step with no known value), what it was
        # made of ("(12.00)" for a bend range's halves, "(msb only)", "(lsb
        # only)", "7-bit" for a parameter that has only sent MSBs, or ""),
        # and a step's signed size ("+1", "-3"; nil for other values)].  ParamNames.number_text and
        # .halves make the number's text.
        def self.param_fields(event, steps: nil)
          event, steps = event.event, event.count if event.is_a?(StepBurst)
          p = event.param
          word, rest = ParamNames.number_text(p.kind, event.note).split(' ', 2)
          halves = ParamNames.halves(p.kind, event.note)
          number = halves ? rest.delete_suffix(" #{halves}") : rest
          seven = p.respond_to?(:seven_bit?) && p.seven_bit? && !p.value.nil?
          how = p.step || p.value.nil? ? nil : (seven ? '7-bit' : (p.lsb_received ? (p.msb_received ? nil : '(lsb only)') : '(msb only)'))
          bend = p.kind == :rpn && event.note == 0 && !p.value.nil? && !seven ? "(#{p.value_msb}.#{p.value_lsb.to_s.rjust(2, '0')})" : nil
          step = p.step ? format('%+d', p.step.to_i) : nil
          value = p.value.nil? ? nil : (seven ? p.value_msb.to_s : event.raw.to_s)
          # (where a lone half or a 7-bit value came from: Data Entry's 6 or
          # 38, a pair's n or n + 32)
          src = nil
          if how
            hi, lo = p.kind == :cc14 ? [event.note, event.note + 32] : [6, 38]
            src = "cc #{p.msb_received ? hi : lo}"
          end
          many = steps && steps > 1 ? "(#{steps} steps)" : nil
          [word, number, halves, ParamNames.short(p.kind, event.note), value, [bend, how, src, many].compact.join(' '), step]
        end

        # A burst of steps shown as one row: the last step's Event with
        # +step+ the burst's sum (its value the last one's) and +count+ the
        # steps in it (see StepBursts).
        StepBurst = Data.define(:event, :count)

        # Gathers a parameter's steps that arrive together into one row
        # (midi-params-2; the maintainer: "summed row"): a burst is
        # consecutive steps (Data Increment/Decrement, :param Events with a
        # +step+) of one channel and parameter at one time, as a control
        # surface sends an encoder's turn in one scan; steps at another
        # time start another row.  The controllers carrying them (96 to 101
        # on that channel at that time) pass through without ending the
        # burst; anything else ends it first.  For display only: decoders
        # still give one Event per step, knobs move by each, event logs
        # write each.
        #
        #     b = MIDI::EventFormat::StepBursts.new
        #     events.each do |e|
        #       if e.type == :param then b.param(e) { |item| show(item) }   # an Event or a StepBurst
        #       else b.raw(e.channel, e.note, e.time) { |item| show(item) }; show(e)
        #       end
        #     end
        #     b.flush { |item| show(item) }
        class StepBursts
          # The controllers a burst's steps are made of.
          CARRIERS = [96, 97, 98, 99, 100, 101].freeze

          def initialize
            @event = nil
            @sum = 0
            @count = 0
          end

          # True while a burst waits to be shown.
          def pending? = !@event.nil?

          # Before showing a raw event on +channel+ (0-based; nil for
          # system messages) of controller number +number+ (nil for other
          # messages) at +time+: yields the waiting burst if this event ends
          # it.
          def raw(channel, number, time)
            return unless @event
            return if channel == @event.channel && CARRIERS.include?(number) && time == @event.time
            flush { |b| yield b }
          end

          # A decoded parameter Event +e+: yields what to show now, in
          # order: a burst it ends, and +e+ itself unless it is a step
          # (which waits to be summed with the steps after it).
          def param(e)
            pv = e.param
            if pv&.step
              if @event && e.channel == @event.channel && e.note == @event.note && pv.kind == @event.param.kind && e.time == @event.time
                @sum += pv.step
                @count += 1
                @event = e
                return
              end
              flush { |b| yield b }
              @event = e
              @sum = pv.step
              @count = 1
              return
            end
            flush { |b| yield b }
            yield e
          end

          # Yields the waiting burst (a StepBurst), if any.
          def flush
            return unless @event
            e = @event
            item = StepBurst.new(event: e.with(param: e.param.with(step: @sum)), count: @count)
            @event = nil
            yield item
          end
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
          parts.push(HEADINGS[2].ljust(CHANNEL), HEADINGS[3].ljust(KIND), HEADINGS[4].rjust(NUMBER), HEADINGS[5].rjust(VALUE))
          parts << HEADINGS[6].ljust(@name)[0, @name] if name?
          parts << HEADINGS[7] if hex?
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
          param = nil
          steps = nil
          bytes, steps = bytes.event, bytes.count if bytes.is_a?(StepBurst)
          if bytes.is_a?(Event)
            e = bytes
            if e.type == :param && e.param
              # (a decoded parameter: derived from the controllers above it)
              kind ||= PARAM_KINDS.fetch(e.param.kind, "↳ #{e.param.kind}")
              param = EventFormat.param_fields(e, steps: steps) unless text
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
          halves = nil
          if param
            _word, number, halves, name, value, extra, step = param
            name ||= ''
            if step
              # (a step reads as its signed size, the value it made beside
              # when one is known)
              extra = value.nil? ? extra : (extra.empty? ? "= #{value}" : "= #{value} #{extra}")
              value = step
            end
            dkind = kind
          else
            dkind, dch, number, name, value = decode(bytes)
          end
          known = !dkind.nil? && text.nil?
          kind = (kind || dkind || 'event').to_s
          ch = channel.nil? ? dch : Chart.channel!(channel) # (counted from 1: 0 raises with the hint)
          role = kind.start_with?('↳') ? :dim : ROLES.fetch(kind, SYSTEM.value?(kind) ? :title : :text)

          segs = [[time_text(t), :text], ' ']
          segs.push([delta_text(delta), :dim], ' ') if @delta
          segs.push([ch ? CHANNELS[ch - 1] : @blank_channel, :name], ' ', [kind.ljust(KIND), role], ' ')
          if known
            # (number, value, name: the order of the maintainer's own MIDI
            # list, so the numbers read straight down beside their values)
            segs.push([number.rjust(NUMBER), :key], ' ', [value.rjust(VALUE), :key])
            if name? && halves
              # (an NRPN's or RPN's MSB:LSB halves, dim, before its name)
              h = fit(halves, @name)
              rest = @name - h.length
              segs.push(' ', [h, :dim])
              segs << [fit(name.empty? ? '' : " #{name}", rest).ljust(rest), :text] if rest > 0
            elsif name?
              segs.push(' ', [fit(name, @name).ljust(@name), :text])
            end
            if param && !extra.empty?
              # (what the parameter was made of, in the bytes' place: cut
              # to the width like them)
              room = @width && @width - (@prefix + NUMBER + 1 + (name? ? @name + 1 : 0) + VALUE) - 1
              segs.push(" ", [room ? fit(extra, room) : extra, :dim]) if room.nil? || room >= 6
            end
          else
            txt = (text || (bytes ? hex_text(bytes, nil) : '')).to_s
            room = NUMBER + 1 + (name? ? @name + 1 : 0) + VALUE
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

        # [kind, channel (1..16 or nil), number, name, value] for +bytes+
        # (Integers), or [nil] for bytes it doesn't know.
        def decode(bytes)
          st = bytes&.first
          return [nil] if st.nil? || st < 0x80

          d1 = bytes[1].to_i
          d2 = bytes[2].to_i
          if st < 0xF0
            ch = (st & 15) + 1
            n = d1 & 127
            case st & 0xF0
            when 0x80 then ['note off', ch, NUMBERS[n], NOTES_OFF[n], "v#{d2}"]
            when 0x90 then d2 > 0 ? ['note on', ch, NUMBERS[n], NOTES_ON[n], "v#{d2}"] : ['note off', ch, NUMBERS[n], NOTES_OFF[n], "v#{d2}"]
            when 0xA0 then ['poly pres', ch, NUMBERS[n], NOTES[n], d2.to_s]
            when 0xB0 then [CC, ch, NUMBERS[n], ControlNames.short(n) || '', d2.to_s]
            when 0xC0 then ['program', ch, NUMBERS[n + 1], '', '']
            when 0xD0 then ['pressure', ch, '', '', d1.to_s]
            else
              b = (d2 << 7 | d1) - 8192
              ['bend', ch, '', '', b > 0 ? "+#{b}" : b.to_s]
            end
          else
            kind = SYSTEM[st] || 'undefined'
            case st
            when 0xF0 then [kind, nil, '', "#{bytes.length} bytes", '']
            when 0xF1 then [kind, nil, '', MTC_PIECES[d1 >> 4], (d1 & 15).to_s]
            when 0xF2 then [kind, nil, '', 'sixteenths', (d2 << 7 | d1).to_s]
            when 0xF3 then [kind, nil, '', 'song', d1.to_s]
            else [kind, nil, '', '', '']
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
