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
        # channel wins) or one channel (+channel+, 1..16).  A pane too small
        # for its grid says what size it needs instead of drawing part of
        # it.  The cell texts are built once per width (no Strings per
        # frame).
        module MidiChartGrid
          # Seconds a controller or note stays marked after it changes.
          MARK_SECONDS = 1.0

          # The narrowest and widest cells.
          CELL_MIN = 4
          CELL_MAX = 6

          # The channel shown (1..16), or nil for all of them.
          attr_reader :channel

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

          # The channel words for footers and titles.
          def channel_text
            @channel ? "ch#{@channel}" : 'all channels'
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
            return if no_chart?(c, chart)
            return if too_small?(c, LABEL + COLS * CELL_MIN, 1 + ROWS)

            cw = cell_width(c.w, LABEL, COLS)
            t = cells_for(cw, state)
            heads = (state[:heads] ||= {})[cw] ||= Array.new(COLS) { |i| i.to_s.rjust(cw).freeze }.freeze
            c.text(0, 0, 'cc', :dim)
            COLS.times { |i| c.text(LABEL + i * cw, 0, heads[i], :dim) }
            ch = @channel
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
            footer(c, chart, 1 + ROWS) if c.h > 1 + ROWS
          end

          # Row labels ("  0 " .. "120 ").
          LABELS = Array.new(ROWS) { |r| "#{(r * COLS).to_s.rjust(LABEL - 1)} ".freeze }.freeze

          private

          def footer(c, chart, y)
            n = chart.last_cc
            if n.nil?
              c.text_fit(0, y, "no controllers yet (#{channel_text})", c.w, :dim)
              return
            end
            lch = chart.last_cc_channel
            x = c.line(y, ['last ', :dim], ["cc #{n} = #{chart.cc(n, channel: lch)}", :key], [" ch#{lch}", :dim])
            c.text_fit(x + 2, y, "showing #{channel_text}", [c.w - x - 2, 0].max, :dim) if @channel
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
            return if no_chart?(c, chart)
            return if too_small?(c, LABEL + COLS * CELL_MIN, 1 + ROWS)

            cw = cell_width(c.w, LABEL, COLS)
            t = cells_for(cw, state)
            heads = (state[:heads] ||= {})[cw] ||= NAMES.map { |n| n.rjust(cw).freeze }.freeze
            COLS.times { |i| c.text(LABEL + i * cw, 0, heads[i], :dim) }
            ch = @channel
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
            footer(c, chart, held, 1 + ROWS) if c.h > 1 + ROWS
          end

          # Row labels ("-1 ", " 0 ", .. " 9 ").
          LABELS = Array.new(ROWS) { |r| "#{(r - 1).to_s.rjust(LABEL - 1)} ".freeze }.freeze

          private

          def footer(c, chart, held, y)
            n = chart.last_note
            if n.nil?
              c.text_fit(0, y, "no notes yet (#{channel_text}; C4 = 60)", c.w, :dim)
              return
            end
            lch = chart.last_note_channel
            v = chart.velocity(n, channel: lch)
            on = chart.held?(n, channel: lch)
            x = c.line(y, ['last ', :dim], ["#{Poll.note_text(n)} #{on ? 'v' : 'off v'}#{v}", on ? :key : :text], [" ch#{lch}", :dim])
            c.text_fit(x + 2, y, "#{held} held#{@channel ? ", showing #{channel_text}" : ''}", [c.w - x - 2, 0].max, :dim)
          end
        end
      end
    end
  end
end
