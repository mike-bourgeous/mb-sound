module MB
  module Sound
    module UI
      # The recorder screen's panes (bin/record.rb; MB::Sound::InputRecorder):
      # what records (:take), every input with its waveform and level
      # (:inputs), and the files written (:files).  The scope, spectrum, and
      # meters beside them are the usual panes on the recorder's Snapshot of
      # the armed inputs.
      module RecorderPanes
        # The panes for +recorder+ by name (merged into UI.panes for its
        # screen).
        def self.for(recorder)
          [Take, Inputs, Files].map { |k| k.new(recorder) }.to_h { |p| [p.name, p] }
            .merge(meters: UI.panes.fetch(:meters).configured(:meters, title: 'armed'))
        end

        # A level (0..1) in dBFS.
        def self.dbfs(v) = v > 0 ? 20 * Math.log10(v) : -Float::INFINITY

        # One row: ready, recording, or paused, the time, and the file.
        class Take < Pane
          def initialize(recorder)
            super(:take, rate: 10, height: 1, width: 80, description: 'the recorder: ready, recording, or paused, and the file')
            @r = recorder
          end

          # The typed name (InputRecorder#act :name_next opens the prompt).
          def key_name_file(_state, text) = @r.name_file(text)

          def draw_body(c, _s, _state)
            t = @r.take
            late = @r.behind
            # (beside the state, not in its place)
            away = (a = @r.away) ? ["#{a}  ", :bad] : ''
            if t.nil?
              if @r.listening?
                return c.line(0, ['LISTEN ', :warn], away, [numbers(@r.armed), :key], [" over #{@r.threshold.round} dB to ", :text], [@r.next_name, :name],
                              late > 1 ? ["  the disk is #{late.round} s behind", :bad] : ['  Space stops, < > level, n names', :dim])
              end
              return c.line(0, ['FAILED ', :bad], away, [@r.failure, :bad], ['  Space starts another file', :dim]) if @r.failure
              busy = @r.finishing
              return c.line(0, ['WRITING ', :warn], away, ['finishing ', :text], [busy.join(', '), :name], ['  (q again leaves without it)', :dim]) if busy.any?
              return c.line(0, ['READY  ', :dim], away, ['no input armed: ', :warn], ['Enter arms one, p a pair', :text]) if @r.armed.empty?
              return c.line(0, ['READY  ', :ok], away, [@r.split ? 'Space listens to ' : 'Space records ', :text], [numbers(@r.armed), :key], [' to ', :text],
                            [@r.next_name, :name], @r.split ? ["  a file per sound over #{@r.threshold.round} dB", :dim] : '')
            end
            paused = @r.state == :paused
            sec = @r.seconds
            time = format('%d:%04.1f  ', sec.to_i / 60, sec % 60)
            c.line(0, paused ? ['PAUSED ', :warn] : ['REC    ', :rec], [time, :key], away, [numbers(t.inputs), :text], ['  ', :dim],
                   [File.basename(t.path), :name], late > 1 ? ["  the disk is #{late.round} s behind", :bad] : [paused ? '  Space resumes, s finishes' : @r.split ? '  until silence' : '  Space pauses, s finishes', :dim])
          end

          private

          def numbers(inputs) = inputs.map { |i| i + 1 }.join(' ')
        end

        # Every input: its number and name, a scrolling waveform, and a
        # meter with its held peak.  Pairs stay together, left over right,
        # and spill into more columns when that makes the waveforms taller.
        class Inputs < Pane
          # The dots of a Braille cell: [column][row from the top].
          DOTS = [[0x01, 0x02, 0x04, 0x40], [0x08, 0x10, 0x20, 0x80]].freeze

          # The narrowest column, and the tallest waveform in rows.
          MIN_WIDTH = 54
          MAX_ROWS = 4

          # Columns, inputs in each, and rows per input for +n+ inputs in a
          # +w+ x +h+ pane: the fewest columns that give the tallest rows.
          def self.arrange(n, w, h)
            (1..[w / MIN_WIDTH, 1].max).map { |cols|
              per = (n.to_f / cols / 2).ceil * 2
              [cols, per, (h / per).clamp(1, MAX_ROWS)]
            }.max_by { |cols, per, rows| [rows, per <= h ? 1 : 0, -cols] }
          end

          # Short names for the ports +all+: without what they all start
          # with (up to a separator), nor JACK's "capture_" (they all are).
          def self.short(all)
            same = all.reduce { |a, b| a[0, a.each_char.zip(b.each_char).take_while { |x, y| x == y }.length] }.to_s
            same = all.length > 1 ? same[/.*[ :_-]/].to_s : ''
            names = all.map { |n| n.delete_prefix(same).sub(/(\A|:)capture_/, '\1') }
            names.each_with_index.all? { |n, i| n == (i + 1).to_s } ? names.map { '' } : names # (else the number says it)
          end

          def initialize(recorder)
            super(:inputs, rate: 20, height: 10, width: 70, title: 'inputs', min_height: 4,
                           description: 'every input: waveform, level, and held peak')
            @r = recorder
            @names = self.class.short(recorder.names)
          end

          def draw_body(c, _s, state)
            n = @names.length
            c.text_fit(0, 0, @r.names[@r.cursor], [c.w - 14, 1].max, :dim)
            c.text(c.w - 12, 0, "waves +#{@r.zoom_db} dB", :dim) if @r.zoom_db > 0 && c.w > 40
            h = c.h - 1
            return if h < 1
            cols, per, rows = self.class.arrange(n, c.w, h)
            @r.per_column = per
            shown = [per, h / rows].min
            top = state[:top].to_i
            row = @r.cursor % per
            top = row if row < top
            top = row - shown + 1 if row >= top + shown
            state[:top] = top = top.clamp(0, per - shown)
            cw = c.w / cols
            cols.times do |k|
              shown.times do |r|
                i = k * per + top + r
                input(c, i, k * cw, 1 + r * rows, cw - (cols > 1 ? 2 : 0), rows) if i < n
              end
            end
          end

          private

          def input(c, i, x, y, w, rows)
            armed = @r.armed.include?(i)
            here = @r.cursor == i
            role = armed ? { recording: :rec, paused: :warn }.fetch(@r.state, :armed) : :dim
            mid = y + (rows - 1) / 2
            c.text(x, mid, here ? '>' : ' ', :key, bold: true)
            c.text(x + 1, mid, armed ? c.glyph(:play) : ' ', role)
            c.text(x + 2, mid, (i + 1).to_s.rjust(3), here ? :key : armed ? role : :text, bold: armed || here)
            name_w = [@names.map(&:length).max, w / 6].min
            c.text_fit(x + 6, mid, @names[i], name_w, armed ? :name : :dim)
            meter_w = (w / 6).clamp(6, 20)
            wave_x = x + 7 + name_w
            mx = x + w - meter_w - 6
            wave(c, i, wave_x, y, mx - wave_x - 1, rows, role) if mx - wave_x > 5
            level, hold = @r.level(i)
            level = RecorderPanes.dbfs(level)
            hold = RecorderPanes.dbfs(hold)
            c.meter(Panes.db_frac(level), width: meter_w, x: mx, y: mid, zones: Panes::DB_ZONES, hold: Panes.db_frac(hold))
            if armed && @r.split # (the level that starts a sound)
              c.text(mx + (Panes.db_frac(@r.threshold) * meter_w).floor.clamp(0, meter_w - 1), mid, c.glyph_set == :ascii ? '|' : '┃', :key)
            end
            @r.off?(i) ? c.text(x + w - 5, mid, ' away', :bad) : c.text(x + w - 5, mid, Panes.db5(hold), hold > -1.0 ? :bad : :text)
          end

          def wave(c, i, x, y, w, rows, role)
            gain = 10.0**(@r.zoom_db / 20.0)
            zero = rows * 2 # (the dot row of silence)
            last = rows * 4 - 1
            cells = Array.new(rows) { Array.new(w, 0) }
            @r.columns(i, w * 2).each_with_index do |v, k|
              next if v.nil?
              a = (zero - (v[1] * gain).clamp(-1.0, 1.0) * zero).round
              b = (zero - (v[0] * gain).clamp(-1.0, 1.0) * zero).round.clamp(0, last)
              dots = DOTS[k % 2]
              a.upto(b) { |d| cells[d / 4][k / 2] |= dots[d % 4] }
            end
            if c.glyph_set == :ascii
              cells.each_with_index { |row, r| c.text(x, y + r, row.map { |b| b == 0 ? ' ' : b.digits(2).sum > 3 ? '#' : '-' }.join, role) }
            else
              cells.each_with_index { |row, r| c.text(x, y + r, row.map { |b| 0x2800 + b }.pack('U*'), role) }
            end
          end
        end

        # The files written, newest first.
        class Files < Pane
          def initialize(recorder)
            super(:files, rate: 4, height: 6, width: 40, title: 'files', min_height: 2, description: 'the files recorded: length, peak, name')
            @r = recorder
          end

          def draw_body(c, _s, _state)
            # (the folder, its end when it's long)
            to = @r.folder_text
            to = "#{Canvas::ELLIPSIS}#{to[-(c.w - 4)..]}" if to.length > c.w - 3 && c.w > 5
            c.puts ['in ', :dim], [to, :text]
            files = @r.files
            return c.puts(['none yet; k keeps the last ', :dim], ["#{InputRecorder::KEEP} s", :key]) if files.empty?
            files.last([c.h - 1, 1].max).reverse_each do |f|
              c.puts [format('%.1fs ', f.seconds), :text], [Panes.db(RecorderPanes.dbfs(f.peak)), f.clipped? ? :bad : :text], ['dB ', :dim],
                     [File.basename(f.path), :name]
            end
          end
        end
      end
    end
  end
end
