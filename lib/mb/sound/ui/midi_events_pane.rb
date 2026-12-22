module MB
  module Sound
    module UI
      # The Session's MIDI log as a Snapshot field (midi-events-1): what the
      # :midi_events pane reads on the painter thread.  Session#midi_log
      # and its frames take only the MIDI log's own lock, never the render
      # lock; this view gives a pane those reads and nothing else of the
      # Session.  One per Session (Feed#midi_log_view).
      class MidiLogView
        def initialize(session)
          @session = session
        end

        # True if this view reads +session+'s log.
        def of?(session) = @session.equal?(session)

        # Rows logged so far.
        def length = @session.midi_log_length

        # Rows from +from+ on: [input name, epoch, pos, bytes (Integers)].
        def rows(from) = @session.midi_log(from)

        # The Session frame each row from +from+ on landed on.
        def frames(from) = @session.midi_log_frames(from)

        # Timing messages each input dropped so far ({ input name => count };
        # Session#midi_timing_dropped).
        def timing_dropped = @session.respond_to?(:midi_timing_dropped) ? @session.midi_timing_dropped : {}
      end

      # What the :midi_events pane keeps for one placement (midi-events-1):
      # the last HISTORY rows read from a MidiLogView (MIDI messages and
      # RealtimeSummary notices) in a ring, timing messages summarized
      # unless #realtime, and the pause, scroll, and clear state the
      # pane's keys change.  Rows are numbered from 0 as they are kept
      # (#total counts them); a row's number never changes, so the view
      # stays on the same rows while more arrive.  Read and written on the
      # painter thread only.
      class MidiEventLog
        # Rows kept (older ones drop out).
        HISTORY = 5000

        # The rows' RealtimeSummary.
        attr_reader :summary

        # Rows kept so far (the next row's number).
        attr_reader :total

        # The number of the first row after a pause (rows from it on are
        # kept but not shown), or nil while live.
        attr_reader :paused_at

        # True to keep clock, sensing, and MTC messages as rows.
        attr_accessor :realtime

        def initialize(history: HISTORY)
          @history = history
          @items = Array.new(history)
          @times = Array.new(history)
          @sources = Array.new(history) # (each row's input name: #source)
          @source = nil # (the input of the row being read: #pull)
          @named = false
          @total = 0
          @start = 0
          @seen = nil
          @summary = MIDI::RealtimeSummary.new
          @realtime = false
          @paused_at = nil
          # (RPNs, NRPNs, and 14-bit pairs from the log's controllers, as
          # UI::Poll::LogParams decodes them for the :midi pane: a decoded
          # parameter Event is kept after the controllers that made it)
          @decoder = MIDI::ParamDecoder.new
          # (an encoder's burst of steps kept as one row,
          # MIDI::EventFormat::StepBursts: the maintainer, "summed row")
          @bursts = MIDI::EventFormat::StepBursts.new
        end

        # The oldest row still kept (after a clear, the first since).
        def first = @start > @total - @history ? @start : @total - @history

        # Row +n+'s content (bytes, an Array of Integers; a decoded
        # parameter, a MIDI::Event, or a burst of its steps, a
        # MIDI::EventFormat::StepBurst; or a notice String) and its time in
        # seconds.
        def item(n) = @items[n % @history]
        def time(n) = @times[n % @history]

        # The name of the MIDI input row +n+ came from (nil: the default
        # input, or a notice; a decoded parameter or a burst: its last
        # controller's input).
        def source(n) = @sources[n % @history]

        # True once a row came from a named input (the pane shows a device
        # column from then on).
        def named? = @named

        # Reads the rows +view+ logged since the last call (the last
        # HISTORY on the first), at +rate+ frames a second.
        def pull(view, rate)
          n = view.length
          @seen = n > @history ? n - @history : 0 if @seen.nil? || @seen > n
          return self if n <= @seen

          rows = view.rows(@seen)
          frames = view.frames(@seen)
          i = 0
          k = rows.length
          while i < k
            @source = rows[i][0]
            bytes = rows[i][3]
            f = frames[i]
            t = f ? f / rate : 0.0
            timing = !bytes.empty? && @summary.feed(bytes[0], t) { |text| add(text, t) }
            st = bytes[0].to_i
            @bursts.raw(st < 0xF0 ? st & 15 : nil, st & 0xF0 == 0xB0 ? bytes[1] : nil, f ? Rational(f.to_i, rate.to_i) : 0r) { |b| add_burst(b) }
            add(bytes, t) if @realtime || !timing
            decode(bytes, f, rate) if !timing && bytes[0].to_i & 0xF0 == 0xB0
            i += 1
          end
          @seen += k
          @bursts.flush { |b| add_burst(b) } # (a burst is logged in one span)
          self
        end

        # Adds notices for timing messages that stopped by +now+ (seconds),
        # and parameters whose LSB did not come in their window.
        def tick(now)
          @summary.tick(now) { |text| add(text, now) }
          if @decoder.pending?
            @decoder.expire(now.to_r)
            add_params
          end
          @bursts.flush { |b| add_burst(b) }
          self
        end

        # Feeds controller +bytes+ (landed on Session frame +frame+) to the
        # parameter decoder, keeping the parameters it decodes.
        def decode(bytes, frame, rate)
          t = frame && rate > 0 ? Rational(frame.to_i, rate.to_i) : 0r
          @decoder.expire(t)
          add_params
          MIDI::Event.parse_all(bytes, time: t).each do |e|
            next unless @decoder.reads?(e)
            @decoder.feed(e)
            add_params
          end
        end

        # Keeps the decoder's newest parameters (MIDI::Event, type :param).
        def add_params
          em = @decoder.emitted
          k = 0
          while k < em.length
            @bursts.param(em[k]) { |item| item.is_a?(MIDI::EventFormat::StepBurst) ? add_burst(item) : add(item, item.time.to_f) }
            k += 1
          end
        end

        # Keeps a burst of steps (MIDI::EventFormat::StepBurst) at its time.
        def add_burst(b)
          add(b, b.event.time.to_f)
        end

        # Keeps +item+ at time +t+.
        def add(item, t)
          j = @total % @history
          @items[j] = item
          @times[j] = t
          src = item.is_a?(String) ? nil : @source
          @sources[j] = src
          @named ||= !src.nil?
          @total += 1
        end

        # Stops showing new rows (they are still kept).
        def pause! = (@paused_at ||= @total)

        def resume! = (@paused_at = nil)

        # Rows kept since the pause (0 while live).
        def arrived = @paused_at ? @total - @paused_at : 0

        # The newest row shown (one before #total, or before the pause).
        def newest = (@paused_at || @total) - 1

        # Forgets the rows kept so far.
        def clear!
          @start = @total
          @paused_at = @total if @paused_at
          self
        end
      end

      module Panes
        # A MIDI monitor (midi-events-1, 2026-12-12; the maintainer: "an
        # improved midi_events.rb based on the new UI"): one row per event
        # on the Session's MIDI inputs, newest at the bottom, formatted by
        # MIDI::EventFormat as bin/midi/midi_events.rb prints its lines (the
        # time to the millisecond, the time since the row above, channel,
        # kind, note or controller with its name, value, bytes in hex when
        # the pane is wide enough).  Clock, active sensing, and MTC messages
        # are summarized on the top row (MIDI::RealtimeSummary: the clock's
        # tempo, sensing, the last start or stop) and as notices when they
        # start or stop, unless r lists them.  RPNs, NRPNs, and 14-bit
        # controller pairs show as the controllers that came in, then a
        # derived "↳ nrpn  151  8192 (1:23)" row (a MIDI::ParamDecoder of its
        # own, as the :midi pane's UI::Poll::LogParams).  Keeps the last
        # MidiEventLog::HISTORY rows.  `ui.show :midi_events` in the console
        # (`ui.show :midi_events, channel: 2` for one channel).
        #
        # Its keys (Enter on the focused pane): Space pauses (rows keep
        # arriving and are kept: the top row counts them) and resumes;
        # Up/Down, PgUp/PgDn, Home scroll back, End follows the newest
        # again; c clears; r lists the timing messages too, and what each
        # input drops of them ("KRONOS clock dropped, about 52/s"); n shows
        # the next channel.  Once a row came from a named input, a short
        # device column says which input each row came from.
        class MidiEvents < Pane
          include MidiChannelOption

          # The smallest pane that shows rows (the time, channel, and kind;
          # rows narrower than EventFormat's 37 columns are cut at the
          # pane's edge: `ui.show` into a console screen's narrow slot
          # still shows them).
          MIN_W = 24
          MIN_H = 3

          # The device column's width (a short tag of the input a row came
          # from: .device_tag), shown once a row came from a named input, in
          # panes at least DEVICE_FROM wide (his hardware test of live knobs
          # M4, note 2: the KRONOS and the BCF2000 looked alike).
          DEVICE = 7
          DEVICE_FROM = 40

          # Words that name no device in an input's name ("USB MIDI 1").
          GENERIC_WORD = /\A(?:midi|port|in|out|input|output|\d+|\(.*\))\z/i

          # Input name +name+ as a short tag, cut to DEVICE: a JACK
          # "client:port" name's port ("Midi-Bridge:BCF2000 ..." ->
          # "BCF2000"); else, from an ALSA "Client:Port 28:0" name's port
          # (its client:port numbers left out) or the whole name, its last
          # word that names something, so the ports of one interface differ
          # ("mioXL Korg KRONOS" -> "KRONOS", not the interface's "mioXL":
          # hardware test 2 of live knobs M4, note 6), with a port number
          # after it, kept whole when the word is cut ("USB MIDI 2" ->
          # "USB 2", "Korg KRONOS MIDI 1" -> "KRONO 1"; a parenthesized
          # "(port 2)" counts); "midi" for the default input (nil) or a
          # blank name.  (Knobs fixes 3, the round's second adversarial
          # review, findings 17 and 18: a blank name raised at draw time,
          # and "...MIDI 1 28:0" gave "28:0", "(port 2)" gave "2)", and the
          # cut dropped the port number.)
          def self.device_tag(name)
            text = name.to_s.strip
            return 'midi' if text.empty?

            words = text.split(/\s+/)
            first = words.first
            return (first.split(':').reject(&:empty?).last || first)[0, DEVICE] if first.include?(':')

            text = text.sub(/\s+\d+:\d+\z/, '')
            if (k = text.index(':')) && !text[(k + 1)..].strip.empty?
              text = text[(k + 1)..]
            end
            words = text.tr('()', '  ').split(/\s+/).reject(&:empty?)
            return 'midi' if words.empty?

            i = words.rindex { |w| w !~ GENERIC_WORD } || 0
            num = words[(i + 1)..].reverse.find { |w| w.match?(/\A\d+\z/) }
            return words[i][0, DEVICE] unless num

            "#{words[i][0, [DEVICE - num.length - 1, 1].max]} #{num}"[0, DEVICE]
          end

          # Seconds of dropped-timing counts the rate is measured over
          # (#dropped_text).
          DROP_WINDOW = 2.0

          mode_keys do
            group 'MIDI events'
            on ' ', :pause, help: 'pause and resume (rows keep arriving and are kept)', label: 'Space'
            on [:up, 'k'], :scroll, 1, help: 'scroll back a row, a page; Home the oldest', label: 'Up Down PgUp PgDn Home'
            on [:down, 'j'], :scroll, -1, help: 'scroll back a row, a page; Home the oldest', label: ''
            on :page_up, :scroll, :page_up, help: 'scroll back a row, a page; Home the oldest', label: ''
            on :page_down, :scroll, :page_down, help: 'scroll back a row, a page; Home the oldest', label: ''
            on [:home, 'g'], :scroll, :oldest, help: 'scroll back a row, a page; Home the oldest', label: ''
            on [:end, 'G'], :scroll, :newest, help: 'follow the newest rows again', label: 'End'
            on 'c', :clear, help: 'clear the rows'
            on 'r', :realtime, help: 'list clock, active sensing, and MTC messages as rows, and show how many the inputs drop (or summarize them)'
            on 'n', :next_channel, help: 'show the next channel (all, 1 to 16)'
          end

          def initialize(channel: nil)
            @channel = MIDI::Chart.channel!(channel)
            super(:midi_events, rate: 10, height: 12, width: 72, title: channel ? "midi events ch#{channel}" : 'midi events', min_height: MIN_H,
                                description: 'MIDI monitor: every event on the MIDI inputs with its time, the time since the one before, channel, note or controller name, value, and bytes; clock and sensing summarized; Space pauses, arrows scroll back')
          end

          # The placement's MidiEventLog.
          def log(state) = (state[:log] ||= MidiEventLog.new)

          def draw_body(c, s, state)
            return if channel_problem?(c, state)
            if c.w < MIN_W || c.h < MIN_H - 1
              c.text_fit(0, 0, "too small: needs #{MIN_W}x#{MIN_H + (@title ? 1 : 0)}", c.w, :warn)
              return
            end
            view = s&.midi_log
            unless view
              c.text_fit(0, 0, 'waiting for MIDI (midi, or F2 the keyboard)', c.w, :dim)
              return
            end

            l = log(state)
            rate = s.sample_rate.to_f
            l.pull(view, rate)
            l.tick(s.frame / rate)
            ch = channel_of(state)
            dev = l.named? && c.w >= DEVICE_FROM
            fmt = formatter(state, dev ? c.w - DEVICE - 1 : c.w, ch, dev)
            state[:anchor] = l.first if state[:anchor] && state[:anchor] < l.first # (scrolled back past what is kept)

            y = 0
            x = c.line(0, [l.summary.status, :dim])
            if l.realtime && (dropped = dropped_text(view, state))
              x = c.text(x, 0, "  #{dropped}", :warn)
            end
            x = c.text(x, 0, "  #{MidiChannelOption.text(ch)}", :dim) if ch
            x = c.text(x, 0, "  PAUSED: #{l.arrived} new (Space)", :warn) if l.paused_at
            c.text(x, 0, '  scrolled back (End: newest)', :key) if state[:anchor]
            y += 1
            if c.h >= 4
              c.line(y, *state[:header].segments)
              y += 1
            end
            rows = c.h - y
            state[:page] = rows

            shown = visible(l, ch, state[:anchor] || l.newest, rows + 1)
            if shown.empty?
              text = l.total > 0 ? "no events shown#{ch ? " on ch#{ch}" : ''} (since c, or older ones scrolled out)" : "no MIDI in yet#{ch ? " (showing ch#{ch})" : ''}"
              c.text_fit(0, y, text, c.w, :dim)
              return
            end
            # (the extra, older row gives the top row its time since)
            top = shown.length > rows ? rows : shown.length
            cache = state[:rows]
            (top - 1).downto(0) do |k|
              n = shown[k]
              row = cache[n] ||= format_row(fmt, l, n, shown[k + 1], dev)
              c.line(y + top - 1 - k, *row.segments)
              # (a row longer than a narrow pane: cut with the ellipsis,
              # where Canvas#line leaves out segments past the edge)
              c.text(c.w - 1, y + top - 1 - k, Canvas::ELLIPSIS, :dim) if row.plain.length > c.w
            end
          end

          # Space: pause, or resume.
          def key_pause(state)
            l = log(state)
            if l.paused_at
              n = l.arrived
              l.resume!
              "resumed (#{n} arrived while paused)"
            else
              l.pause!
              'paused: rows keep arriving (Space resumes)'
            end
          end

          # The arrows, pages, Home, End: moves the bottom row shown (an
          # anchor on a row's number, so new rows don't move the view).
          def key_scroll(state, by)
            l = log(state)
            ch = channel_of(state)
            page = [state[:page].to_i, 1].max
            if by == :newest
              state[:anchor] = nil
              return 'following the newest rows'
            end

            bottom = state[:anchor] || l.newest
            step =
              case by
              when :page_up then page
              when :page_down then -page
              when :oldest then l.total
              else by
              end
            if step > 0
              older = visible(l, ch, bottom, step + page)
              # (never past the oldest page)
              i = [step, older.length - page].min
              state[:anchor] = older[i] if i > 0
            else
              newer = newer_rows(l, ch, bottom, -step)
              target = newer.last
              state[:anchor] = target.nil? || target >= l.newest ? nil : target
            end
            state[:anchor] ? 'scrolled back (End: newest)' : 'following the newest rows'
          end

          # c: forget the rows so far.
          def key_clear(state)
            log(state).clear!
            state[:anchor] = nil
            state[:rows]&.clear
            'cleared'
          end

          # r: list or summarize the timing messages; while listed, the top
          # row says how many each input drops as they arrive (MIDI::Input
          # drops them unless opened with realtime: true; midi-clock-flood-1).
          def key_realtime(state)
            l = log(state)
            l.realtime = !l.realtime
            state[:drops] = nil
            if l.realtime
              'listing clock, sensing, and MTC messages that reach the log; the top row shows what each input drops (r: summarize them)'
            else
              'summarizing clock, sensing, and MTC messages (r: list them, and what the inputs drop)'
            end
          end

          # What each input dropped of the timing messages, for the top row
          # ("KRONOS clock dropped, about 52/s": his words; the count is
          # every timing message, so active sensing's 3 a second and MTC
          # count too), or nil when none did.  The rate is over the
          # last DROP_WINDOW seconds of the painter's clock (counts read each
          # draw while r lists them; the timeline may stand still).
          def dropped_text(view, state)
            counts = view.respond_to?(:timing_dropped) ? view.timing_dropped : nil
            return nil if counts.nil? || counts.empty?

            now = MB::U.clock_now
            hist = (state[:drops] ||= [])
            hist << [now, counts]
            hist.shift while hist.length > 2 && now - hist[1][0] >= DROP_WINDOW
            t0, c0 = hist.first
            span = now - t0
            counts.map { |name, n|
              tag = MidiEvents.device_tag(name)
              if span >= 0.5
                per = ((n - c0.fetch(name, n)) / span).round
                per > 0 ? "#{tag} clock dropped, about #{per}/s" : "#{tag} clock dropped: #{n}, none lately"
              else
                "#{tag} clock dropped: #{n}"
              end
            }.join(' · ')
          end

          # n: the next channel (all, 1..16, all).
          def key_next_channel(state)
            ch = channel_of(state)
            state[:ch] = ch.nil? ? 1 : (ch == 16 ? nil : ch + 1)
            state[:anchor] = nil
            "showing #{MidiChannelOption.text(state[:ch])}"
          end

          private

          # The channel shown: n's choice, else the placement's option or
          # the pane's own (MidiChannelOption).
          def channel_of(state) = state.key?(:ch) ? state[:ch] : shown_channel(state)

          # The placement's EventFormat for width +w+ and channel +ch+ (a
          # new one, and an empty row cache, when either changes).
          def formatter(state, w, ch, dev = false)
            key = state[:fmt_key]
            unless key && key[0] == w && key[1] == ch && key[2] == dev && state[:fmt]
              state[:fmt] = MIDI::EventFormat.new(width: w)
              head = state[:fmt].header
              state[:header] = dev ? MIDI::EventFormat::Row.new([['device'[0, DEVICE].ljust(DEVICE), :dim], ' ', *head.segments]) : head
              state[:fmt_key] = [w, ch, dev].freeze
              state[:rows] = {}
            end
            rows = state[:rows]
            rows.clear if rows.length > 1024
            state[:fmt]
          end

          # Row +n+ formatted, its time since row +before+ (an older row's
          # number shown above it, or nil), after its input's tag when +dev+.
          def format_row(fmt, l, n, before, dev = false)
            item = l.item(n)
            t = l.time(n)
            row =
              if item.is_a?(String)
                fmt.notice(item, time: t)
              else
                # (the time since the event above, skipping notices)
                before = nil if before && l.item(before).is_a?(String)
                fmt.row(item, time: t, delta: before ? MIDI::EventFormat.delta(l.time(before), t) : nil)
              end
            return row unless dev

            tag = item.is_a?(String) ? '' : MidiEvents.device_tag(l.source(n))
            MIDI::EventFormat::Row.new([[tag.ljust(DEVICE), :name], ' ', *row.segments])
          end

          # True if row +n+ shows on channel +ch+ (nil: all): notices and
          # system messages show on every channel.
          def shows?(l, n, ch)
            return true if ch.nil?
            item = l.item(n)
            return true if item.is_a?(String)
            item = item.event if item.is_a?(MIDI::EventFormat::StepBurst)
            return item.channel.nil? || item.channel + 1 == ch if item.is_a?(MIDI::Event)
            st = item[0]
            st.nil? || st >= 0xF0 || (st & 15) + 1 == ch
          end

          # Up to +count+ row numbers shown on +ch+ from +bottom+ back,
          # newest first.
          def visible(l, ch, bottom, count)
            out = []
            n = bottom
            first = l.first
            while n >= first && out.length < count
              out << n if shows?(l, n, ch)
              n -= 1
            end
            out
          end

          # Up to +count+ row numbers shown on +ch+ after +bottom+, oldest
          # first.
          def newer_rows(l, ch, bottom, count)
            out = []
            n = bottom + 1
            last = l.newest
            while n <= last && out.length < count
              out << n if shows?(l, n, ch)
              n += 1
            end
            out
          end
        end
      end
    end
  end
end
