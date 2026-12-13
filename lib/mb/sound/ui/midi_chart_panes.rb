module MB
  module Sound
    module UI
      module Panes
        # What the MIDI chart panes share (midi-charts-1, 2026-12-12; the
        # maintainer: "update the visualization scripts in bin/midi/ (CC
        # chart, note chart) to do what they do using the new UI system"):
        # both draw the Session's MIDI::Chart (Snapshot#midi_chart: every
        # MIDI input's controllers and notes, written on the render thread,
        # read here without a lock), as a grid of numbers with labeled rows
        # and columns, for all channels merged (the last event on any
        # channel wins) or one channel (+channel+, 1..16, or the placement's
        # `channel:` option: MidiChannelOption).  A pane too small
        # for its grid says what size it needs instead of drawing part of
        # it.  The cell texts are built once per width (no Strings per
        # frame).
        module MidiChartGrid
          include MidiChannelOption

          # Seconds a controller or note stays marked after it changes.
          MARK_SECONDS = 1.0

          # The narrowest and widest cells.
          CELL_MIN = 4
          CELL_MAX = 6

          # The cell width for a pane +w+ columns wide (+label+ columns for
          # the row labels, +cols+ cells), or nil if the grid doesn't fit.
          def cell_width(w, label, cols)
            cw = (w - label) / cols
            return nil if cw < CELL_MIN
            cw > CELL_MAX ? CELL_MAX : cw
          end

          # Right-aligned, frozen cell texts for width +cw+: { value => text }
          # for 0..127, -0..-127 (as :neg), the empty mark, and the column
          # headers given.
          def cells_for(cw, state)
            cache = (state[:cells] ||= {})
            cache[cw] ||= {
              pos: Array.new(128) { |v| v.to_s.rjust(cw).freeze }.freeze,
              neg: Array.new(128) { |v| "-#{v}".rjust(cw).freeze }.freeze,
              none: '·'.rjust(cw).freeze,
              blank: (' ' * cw).freeze,
            }.freeze
          end

          # Says the pane needs +need_w+ x +need_h+ (without its title row).
          # Returns true if it was too small.
          def too_small?(c, need_w, need_h)
            return false if c.w >= need_w && c.h >= need_h
            c.text_fit(0, 0, "too small: needs #{need_w}x#{need_h + (@title ? 1 : 0)}", c.w, :warn)
            c.text_fit(0, 1, "(this pane: #{c.w}x#{c.h + (@title ? 1 : 0)})", c.w, :dim) if c.h > 1
            true
          end

          # Says what to do when the snapshot has no chart (before the
          # Session's first snapshot, or a screen without a Session).
          # Returns true if it did.
          def no_chart?(c, chart)
            return false if chart
            c.text_fit(0, 0, 'waiting for MIDI (midi, or F2 the keyboard)', c.w, :dim)
            true
          end

          # True if a change on Session frame +frame+ is still marked at
          # snapshot +s+.
          def marked?(frame, s)
            return false if frame.nil?
            age = s.frame - frame
            age >= 0 && age < MARK_SECONDS * s.sample_rate
          end

        end

        # The last value of each of the 128 MIDI controllers, ten to a row
        # as bin/midi/midi_cc_chart.rb always showed them (the row label
        # plus the column is the number: row 70, column 4 is CC 74), "·"
        # for those that haven't moved; a controller that moved in the
        # last second is drawn reversed, and the bottom row names the last
        # one.  `ui.show :midi_ccs` in the console (the Session's MIDI
        # input: `midi`, a wired device, the keyboard).
        class MidiCCs < Pane
          include MidiChartGrid

          # Columns of controllers.
          COLS = 10

          # Rows of controllers (0..127 in tens).
          ROWS = 13

          # The label column ("120 ").
          LABEL = 4

          def initialize(channel: nil)
            @channel = MIDI::Chart.channel!(channel)
            super(:midi_ccs, rate: 20, height: 2 + ROWS + 1, width: 60, title: channel ? "midi ccs ch#{channel}" : 'midi ccs', min_height: 2 + ROWS,
                             description: 'MIDI controllers: the last value of each of the 128, ten to a row (row + column = the number), the ones that just moved reversed')
          end

          def draw_body(c, s, state)
            chart = s&.midi_chart
            return if no_chart?(c, chart) || channel_problem?(c, state)
            return if too_small?(c, LABEL + COLS * CELL_MIN, 1 + ROWS)

            cw = cell_width(c.w, LABEL, COLS)
            t = cells_for(cw, state)
            heads = (state[:heads] ||= {})[cw] ||= Array.new(COLS) { |i| i.to_s.rjust(cw).freeze }.freeze
            c.text(0, 0, 'cc', :dim)
            COLS.times { |i| c.text(LABEL + i * cw, 0, heads[i], :dim) }
            ch = shown_channel(state)
            ROWS.times do |r|
              y = 1 + r
              c.text(0, y, LABELS[r], :title)
              COLS.times do |col|
                n = r * COLS + col
                x = LABEL + col * cw
                break if n >= MIDI::Chart::NUMBERS
                v = chart.cc(n, channel: ch)
                if v.nil?
                  c.text(x, y, t[:none], :dim)
                elsif marked?(chart.cc_frame(n, channel: ch), s)
                  c.run(x, y, t[:pos][v], :key, reverse: true)
                else
                  c.text(x, y, t[:pos][v], :text)
                end
              end
            end
            footer(c, chart, ch, 1 + ROWS) if c.h > 1 + ROWS
          end

          # Row labels ("  0 " .. "120 ").
          LABELS = Array.new(ROWS) { |r| "#{(r * COLS).to_s.rjust(LABEL - 1)} ".freeze }.freeze

          private

          # The last controller that moved (on the channel shown), named:
          # "last cc 74 Brightness = 90 ch1".
          def footer(c, chart, ch, y)
            found = chart.recent_ccs(1, channel: ch) do |n, lch, v, _frame|
              x = c.line(y, ['last ', :dim], [MIDI::ControlNames.label(n), :key], [" = #{v}", :key], [" ch#{lch}", :dim])
              c.text_fit(x + 2, y, "showing #{MidiChannelOption.text(ch)}", [c.w - x - 2, 0].max, :dim) if ch
            end
            c.text_fit(0, y, "no controllers yet (#{MidiChannelOption.text(ch)})", c.w, :dim) if found == 0
          end
        end

        # The velocity of each of the 128 MIDI notes, an octave to a row
        # (-1 to 9) and a pitch class to a column (C to B), as
        # bin/midi/midi_note_chart.rb always showed them: a held note's
        # attack velocity bright, a released note's release velocity dim
        # and negative ("-64"), "·" for notes that haven't played.  The
        # bottom row names the last note and counts the held ones.
        # `ui.show :midi_notes` in the console.
        class MidiNotes < Pane
          include MidiChartGrid

          # Pitch classes.
          COLS = 12

          # Octaves -1..9.
          ROWS = 11

          # The label column ("-1 ").
          LABEL = 3

          # Column headers.
          NAMES = %w[C C# D D# E F F# G G# A A# B].freeze

          def initialize(channel: nil)
            @channel = MIDI::Chart.channel!(channel)
            super(:midi_notes, rate: 20, height: 2 + ROWS + 1, width: 66, title: channel ? "midi notes ch#{channel}" : 'midi notes', min_height: 2 + ROWS,
                               description: 'MIDI notes: velocity by octave (rows) and pitch class (columns), held bright, released dim and negative (the release velocity)')
          end

          def draw_body(c, s, state)
            chart = s&.midi_chart
            return if no_chart?(c, chart) || channel_problem?(c, state)
            return if too_small?(c, LABEL + COLS * CELL_MIN, 1 + ROWS)

            cw = cell_width(c.w, LABEL, COLS)
            t = cells_for(cw, state)
            heads = (state[:heads] ||= {})[cw] ||= NAMES.map { |n| n.rjust(cw).freeze }.freeze
            COLS.times { |i| c.text(LABEL + i * cw, 0, heads[i], :dim) }
            ch = shown_channel(state)
            held = 0
            ROWS.times do |r|
              y = 1 + r
              c.text(0, y, LABELS[r], :title)
              COLS.times do |col|
                n = r * COLS + col
                break if n >= MIDI::Chart::NUMBERS
                x = LABEL + col * cw
                v = chart.velocity(n, channel: ch)
                if v.nil?
                  c.text(x, y, t[:none], :dim)
                elsif chart.held?(n, channel: ch)
                  held += 1
                  c.text(x, y, t[:pos][v], :key, bold: true)
                else
                  c.text(x, y, t[:neg][v], :dim)
                end
              end
            end
            footer(c, chart, held, ch, 1 + ROWS) if c.h > 1 + ROWS
          end

          # Row labels ("-1 ", " 0 ", .. " 9 ").
          LABELS = Array.new(ROWS) { |r| "#{(r - 1).to_s.rjust(LABEL - 1)} ".freeze }.freeze

          private

          def footer(c, chart, held, ch, y)
            n = chart.last_note
            if n.nil?
              c.text_fit(0, y, "no notes yet (#{MidiChannelOption.text(ch)}; C4 = 60)", c.w, :dim)
              return
            end
            lch = chart.last_note_channel
            v = chart.velocity(n, channel: lch)
            on = chart.held?(n, channel: lch)
            x = c.line(y, ['last ', :dim], ["#{Poll.note_text(n)} #{on ? 'v' : 'off v'}#{v}", on ? :key : :text], [" ch#{lch}", :dim])
            c.text_fit(x + 2, y, "#{held} held#{ch ? ", showing #{MidiChannelOption.text(ch)}" : ''}", [c.w - x - 2, 0].max, :dim)
          end
        end

        # The controllers that moved, most recent first, for MIDI learning
        # (midi-charts-2; the maintainer: "A controller history to help with
        # MIDI learning might be useful, where the last N controllers that
        # changed are listed with names in a separate area"): a row per
        # controller and channel with its number, its standard name
        # (MIDI::ControlNames; the full one when the pane is wide), its
        # value (and a meter when there is room), and its channel.  A
        # controller moving all the time is one row, updated and moved to
        # the top (MIDI::Chart#recent_ccs), reversed while it moved in the
        # last second; as many rows as the pane has.  `learn :cut` binds the
        # next controller moved, which then comes to the top here.
        # `ui.show :midi_cc_history` in the console (beside the knobs while
        # learning); bin/midi/midi_cc_chart.rb shows it beside the chart.
        class MidiCCHistory < Pane
          include MidiChartGrid

          # Columns for "cc 127 ", the value, and " ch16".
          NUM_W = 7
          VALUE_W = 4
          CH_W = 5

          # Pane widths from which the meter and the full names show.
          METER_FROM = 44
          FULL_FROM = 64

          # The meter's width.
          METER_W = 10

          def initialize(channel: nil)
            @channel = MIDI::Chart.channel!(channel)
            super(:midi_cc_history, rate: 20, height: 10, width: 40, title: channel ? "cc history ch#{channel}" : 'cc history', min_height: 2,
                                    description: 'MIDI controllers in the order they last moved, newest first, with names, values, and channels (for MIDI learn: learn :knob takes the next one moved)')
          end

          def draw_body(c, s, state)
            chart = s&.midi_chart
            return if no_chart?(c, chart) || channel_problem?(c, state)

            ch = shown_channel(state)
            meter = c.w >= METER_FROM
            full = c.w >= FULL_FROM
            name_w = c.w - NUM_W - VALUE_W - CH_W - (meter ? METER_W + 1 : 0)
            values = cells_for(VALUE_W - 1, state)[:pos]
            knobs = s.knobs
            y = 0
            # (a learn waiting: the first row says so; midi-params-1, the
            # maintainer's "2+3 as recommended" on the midi-charts-2 report)
            learning = learning_knob(knobs)
            if learning
              c.run_pad(0, 0, learn_text(state, learning.name), c.w, :key, reverse: true)
              y = 1
            end
            chart.recent(c.h - y, channel: ch) do |kind, n, nch, v, frame, step, bits|
              mark = marked?(frame, s)
              bound = bound_knob(knobs, kind, n)
              if kind == :cc
                x = mark ? c.run_pad(0, y, NUM_TEXT[n], NUM_W, :key, reverse: true) : c.text_pad(0, y, NUM_TEXT[n], NUM_W, :key)
                name = bound ? bound_text(state, bound.name, n, MIDI::ControlNames.short(n)) : cc_name(state, n, nch, chart, full)
                x = c.text_pad(x, y, name || '', name_w, bound ? :key : :name) if name_w > 0
                x = c.meter(v / 127.0, width: METER_W, x: x + 1, y: y, role: :queued) if meter
                x = c.text(x, y, ' ', nil)
                x = c.text(x, y, values[v], :text)
              else
                # (a decoded RPN, NRPN, or 14-bit pair: one row with its
                # 14-bit value, midi-params-1; a 7-bit one's 0..127 marked
                # "7-bit", and a parameter that only steps its last step,
                # "+1", midi-params-2)
                lw = NUM_W + [name_w, 0].max - (VALUE14_W - VALUE_W)
                seven = bits == 7 && !v.nil?
                label = param_label(state, kind, n, full, seven)
                label = bound_text(state, bound.name, (MIDI::Chart::KINDS.index(kind) + 1) << 16 | n | (seven ? 1 << 15 : 0), label) if bound
                x = mark ? c.run_pad(0, y, label, lw, :key, reverse: true) : c.text_pad(0, y, label, lw, :key)
                if meter
                  x = v.nil? ? c.text(x, y, BLANK_METER, nil) : c.meter(seven ? (v >> 7) / 127.0 : v / 16383.0, width: METER_W, x: x + 1, y: y, role: :queued)
                end
                x = c.text(x, y, ' ', nil)
                text = if v.nil? then step_text(state, step)
                       elsif step then step_text(state, step)
                       else value14(state, seven ? v >> 7 : v)
                       end
                x = c.text(x, y, text, :text)
              end
              c.text(x, y, CH_TEXT[nch], :dim)
              y += 1
            end
            c.text_fit(0, 0, "no controllers moved yet (#{MidiChannelOption.text(ch)})", c.w, :dim) if y == 0
          end

          # The 14-bit value's column (" 16383" right-aligned in 5).
          VALUE14_W = 6

          # A meter's room left blank (a parameter that only steps).
          BLANK_METER = (' ' * (METER_W + 1)).freeze

          private

          # The knob (UI::KnobValue) waiting for a controller to learn, or
          # nil.
          def learning_knob(knobs)
            i = 0
            while i < knobs.length
              k = knobs[i]
              return k if k.learning
              i += 1
            end
            nil
          end

          # The knob bound to controller +n+ (+kind+ :cc) or to parameter
          # +n+ of +kind+ (:rpn, :nrpn, :cc14; MIDI::ParamNumber), or nil.
          def bound_knob(knobs, kind, n)
            i = 0
            while i < knobs.length
              k = knobs[i]
              cc = k.cc
              if kind == :cc
                return k if cc.equal?(n) || (cc.is_a?(Integer) && cc == n)
              elsif kind == :cc14 && cc.is_a?(Integer) && cc == n && k.bits != 7
                # (a plain controller 0..31 follows its pair; Knob::Spec)
                return k
              elsif cc.is_a?(MIDI::ParamNumber) && cc.kind == kind && cc.number == n
                return k
              end
              i += 1
            end
            nil
          end

          # "learning :cut: move a controller (or an NRPN)", frozen and
          # cached per knob.
          def learn_text(state, name)
            (state[:learn] ||= {})[name] ||= "learning #{name.inspect}: move a controller (or an NRPN)".freeze
          end

          # A bound row's name: "→ :cut Brightness" (the knob it moves, then
          # +name+), frozen and cached per knob and row key.
          def bound_text(state, knob, key, name)
            ((state[:bound] ||= {})[knob] ||= {})[key] ||= "→ #{knob.inspect}#{" #{name}" if name}".freeze
          end

          # Controller +n+'s name, marked when the pair decoder holds it for
          # half of a 14-bit pair it isn't merging (ParamDecoder
          # .pair_detection :hint), frozen and cached.
          def cc_name(state, n, nch, chart, full)
            name = full ? MIDI::ControlNames.full(n) : MIDI::ControlNames.short(n)
            return name unless n < 64 && chart.pair_state(n, channel: nch) == :pair
            ((state[:hinted] ||= {})[n * 2 + (full ? 1 : 0)] ||= "#{name || "cc #{n}"} (14-bit pair?)".freeze)
          end

          # "nrpn 151 (1:23)", "rpn 0 (0:0) Bend Range", "cc 1+33 Mod Wheel" (the
          # full name when +full+), frozen and cached.
          def param_label(state, kind, n, full, seven = false)
            (state[:params] ||= {})[(MIDI::Chart::KINDS.index(kind) << 17) | (n << 2) | (full ? 1 : 0) | (seven ? 2 : 0)] ||= begin
              name = full ? MIDI::ParamNames.full(kind, n) : MIDI::ParamNames.short(kind, n)
              name = name ? "#{name} 7-bit" : '7-bit' if seven
              "#{MIDI::ParamNames.number_text(kind, n)}#{" #{name}" if name}".freeze
            end
          end

          # A step's signed size ("+1", "-20") right-aligned like a value,
          # frozen and cached.
          def step_text(state, step)
            (state[:steps] ||= {})[step] ||= format('%+d', step.to_i).rjust(VALUE14_W - 1).freeze
          end

          # A 14-bit value right-aligned in VALUE14_W - 1 columns, frozen
          # and cached (at most a few thousand kept).
          def value14(state, v)
            cache = (state[:v14] ||= {})
            cache.clear if cache.length > 4096
            cache[v] ||= v.to_s.rjust(VALUE14_W - 1).freeze
          end

          public

          # "cc 74" for every number (left-aligned in NUM_W), frozen.
          NUM_TEXT = MIDI::ControlNames::CC_TEXT

          # " ch1" .. " ch16", frozen.
          CH_TEXT = Array.new(MIDI::Chart::CHANNELS + 1) { |i| " ch#{i}".freeze }.freeze
        end
      end
    end
  end
end
