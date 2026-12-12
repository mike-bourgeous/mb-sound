module MB
  module Sound
    module UI
      # The clip editor (clip-editor-1, 2026-12-12; the maintainer: "How far
      # are we away from a piano roll MIDI editor?", then "Or a
      # tracker-style editor", and his pick "Both, with zoom and grids on
      # the piano roll to allow finer grained editing"): one pane, two
      # views over one model and one set of keys.  The tracker view has
      # time going down in rows of the grid, a column per voice (a kit: per
      # row); the piano roll has time across and pitch down, with zoom,
      # half-cell glyphs for positions inside a cell, and sideways and
      # vertical scrolling.  Every edit is a console line (`tweak :bass,
      # move: 1/16r, notes: 3`; Sequence::NoteEdit): journaled, undoable,
      # in takes, the edited clip written as a literal, seq(...) where it
      # fits, else events(...) (Sequence::SeqLiteral).
      module ClipEdit
        # Grid steps (whole notes), coarse to fine; triplets are 2/3 of
        # these (TRIPLET).
        GRIDS = [1/4r, 1/8r, 1/16r, 1/32r, 1/64r].freeze
        TRIPLET = 2/3r

        # A fine step (nudges, the no-snap mode's moves) is this part of
        # a grid step: drum-grid-1's early/late marks are 1/8 step each.
        FINE = 8

        # Seconds an edit's predicted clip stands in for the snapshot's
        # (the poll lags the line by up to a quarter second; an edit
        # typed meanwhile must pick notes from the clip it will edit).
        PREDICT = 2.0

        # The longest audition of a note (seconds).
        AUDITION = 1.0

        # Note names as trackers show them (C-4, C#4).
        TRACKER_NAMES = %w[C- C# D- D# E- F- F# G- G# A- A# B-].freeze

        # A note of the model: +index+ into its clip's (or kit row's)
        # events (NoteEdit.events_of: the indexes `notes:` picks), +row+
        # (a kit's row name, else nil), +lane+ (the tracker column: a
        # kit's row index, else the voice it was given), and the event's
        # fields.
        Note = Data.define(:index, :row, :lane, :start, :length, :value, :velocity, :accented, :slid, :flam) do
          def end_time = start + length
          def marks = [(:accent if accented), (:slide if slid), (:flam if flam)].compact
          def key = [row, start, value]
        end

        # What the editor edits: a clip's notes (or a kit's rows' notes)
        # with tracker lanes, the length, and the pitch range.
        class Model
          attr_reader :clip, :notes, :length, :rows, :lanes

          def initialize(clip)
            @clip = clip
            if clip.is_a?(Sequence::Kit)
              @rows = clip.rows.keys.freeze
              @row_values = {}
              @notes = clip.rows.each_with_index.flat_map { |(name, c), lane|
                evs = Sequence::NoteEdit.events_of(c)
                @row_values[name] = evs.first&.value
                evs.each_with_index.map { |e, i| note(e, i, name, lane) }
              }.sort_by { |n| [n.start, n.lane] }.freeze
              @length = clip.rows.each_value.map { |c| c.length.to_r }.max || 0r
              @loop = clip.rows.each_value.any?(&:looping?)
              @lanes = @rows.length
            else
              @rows = nil
              evs = Sequence::NoteEdit.events_of(clip)
              ends = []
              @notes = evs.each_with_index.map { |e, i|
                lane = ends.index { |t| t <= e.start } || ends.length
                ends[lane] = e.start + e.length
                note(e, i, nil, lane)
              }.freeze
              @length = clip.length.to_r
              @loop = clip.looping?
              @lanes = [ends.length, 1].max
            end
          end

          def kit? = !@rows.nil?
          def looping? = @loop

          # True if editing bakes a generator (Sequence::NoteEdit.bakes?).
          def bakes?
            clips = kit? ? @clip.rows.values : [@clip]
            clips.any? { |c| c.is_a?(Sequence::Clip) && Sequence::NoteEdit.bakes?(c) }
          end

          # The value a new hit on kit row +row+ plays: the row's notes',
          # else the General MIDI drum of its name, else 36.
          def row_value(row)
            @row_values[row] || Sequence::DrumMap.gm.note(row) || 36
          end

          # The note values (pitches), lowest first.
          def pitches = @pitches ||= @notes.filter_map { |n| n.value.is_a?(Numeric) ? n.value.round : nil }.uniq.sort.freeze

          # Where a note moved to +s+ starts (NoteEdit's rule).
          def placed(s) = Sequence::NoteEdit.placed(s, @length, @loop)

          private

          def note(e, i, row, lane)
            v = e.value
            v = v.number.round if v.is_a?(MB::Sound::Pitch) && v.respond_to?(:number)
            Note.new(index: i, row: row, lane: lane, start: e.start.to_r, length: e.length.to_r, value: v, velocity: e.velocity.to_f,
                     accented: !!e.accented, slid: !!e.slid, flam: !e.flam.nil?)
          end
        end

        # A note value as Ruby a console line can use: a note constant
        # (E2, Fs4) for MIDI note numbers, else the number.
        def self.note_text(v)
          Sequence::Event.note_value?(v) ? Sequence::Event.note_name(v) : (RubyValue.text(v) || v.inspect)
        end

        # A note value as a tracker shows it (C-4, C#4), three wide.
        def self.tracker_name(v)
          return v.to_s[0, 3].ljust(3) unless v.is_a?(Integer)
          "#{TRACKER_NAMES[v % 12]}#{(v / 12) - 1}"[0, 3]
        end

        # A grid step as text: "1/16", "1/16t" (a triplet), "1/4".
        def self.grid_text(grid, triplet)
          base = triplet ? grid / TRIPLET : grid
          "#{base.numerator == 1 ? "1/#{base.denominator}" : base}#{triplet ? 't' : ''}"
        end
      end

      module Panes
        # The clip editor pane (`:editor`, jump j; see UI::ClipEdit): the
        # track's clip (the one queued last, else playing) in a tracker or
        # a piano roll (Tab switches), a cursor, a grid with snap, and keys
        # that run note edits as console lines.  Opened by `ui.edit :bass`
        # or o on a clip matrix cell; any layout can take it for a while.
        class ClipEditor < Pane
          include ClipEdit
          jump 'j'

          class << self
            # The track the editor edits (nil: the clip matrix's cursor
            # track, else the first with a clip).  One screen at a time.
            attr_accessor :target
          end

          # The views (Tab switches).
          VIEWS = %i[roll tracker].freeze

          # Note entry keys: the keyboard's lower row (z = C), from the
          # entry octave's C up to the next C.
          NOTE_KEYS = 'zsxdcvgbhnjm,'.chars.freeze

          mode_keys do
            group 'Editor: move'
            on [:up], :arrow, :up, help: 'move the cursor', label: 'arrows'
            on [:down], :arrow, :down, help: 'move the cursor', label: 'arrows'
            on [:left], :arrow, :left, help: 'move the cursor', label: 'arrows'
            on [:right], :arrow, :right, help: 'move the cursor', label: 'arrows'
            on [:page_up], :page, -1, help: 'a page back, on', label: 'PgUp PgDn'
            on [:page_down], :page, 1, help: 'a page back, on', label: 'PgUp PgDn'
            on [:home], :home, :first, help: 'the start, the end', label: 'Home End'
            on [:end], :home, :last, help: 'the start, the end', label: 'Home End'
            on [:tab], :view, help: 'piano roll or tracker'
            on ' ', :select, help: 'select a note (Esc clears)', label: 'Space'
            group 'Editor: edit (tweak lines)'
            NOTE_KEYS.each_with_index { |k, i| on k, :note, i, help: 'enter a note (lower row from C)', label: 'z..m ,' }
            on :enter, :toggle, help: 'add a note here, or delete it'
            on [:delete], :delete, help: 'delete the note (or selection)'
            on [:insert], :step, 1, help: 'insert a step here'
            on [:backspace], :step, -1, help: 'remove the step here'
            on [:up, :shift], :shift_arrow, :up, help: 'move the note a step (roll Up: +1)', label: 'S-arrows'
            on [:down, :shift], :shift_arrow, :down, help: 'move the note a step (roll Up: +1)', label: 'S-arrows'
            on [:left, :shift], :shift_arrow, :left, help: 'move the note a step (roll Up: +1)', label: 'S-arrows'
            on [:right, :shift], :shift_arrow, :right, help: 'move the note a step (roll Up: +1)', label: 'S-arrows'
            on '[', :nudge, -1, help: 'nudge early, late (1/8 step)', label: '[ ]'
            on ']', :nudge, 1, help: 'nudge early, late (1/8 step)', label: '[ ]'
            on '+', :transpose, 1, help: 'transpose 1, 12 semitones', label: '+ - > <'
            on '-', :transpose, -1, help: 'transpose 1, 12 semitones', label: '+ - > <'
            on '>', :transpose, 12, help: 'transpose 1, 12 semitones', label: '+ - > <'
            on '<', :transpose, -12, help: 'transpose 1, 12 semitones', label: '+ - > <'
            on '{', :lengthen, -1, help: 'shorter, longer', label: '{ }'
            on '}', :lengthen, 1, help: 'shorter, longer', label: '{ }'
            on '1'..'9', :velocity, help: 'velocity 0.1..0.9 (0: 1.0)', label: '0-9'
            on '0', :velocity, 10, help: 'velocity 0.1..0.9 (0: 1.0)', label: '0-9'
            on 'a', :mark, :accent, help: 'accent, slide, flam', label: 'a ` f'
            on '`', :mark, :slide, help: 'accent, slide, flam', label: 'a ` f'
            on 'f', :mark, :flam, help: 'accent, slide, flam', label: 'a ` f'
            on 'D', :duplicate, help: 'duplicate right after it'
            on 'Q', :quantize, help: 'quantize to the grid'
            on 'u', :undo, help: 'undo (now)'
            group 'Editor: grid, view'
            on 'G', :grid, help: 'grid finer (1/64: back to 1/4)'
            on 'T', :triplet, help: 'triplet grid'
            on 'N', :snap, help: 'snap (off: 1/8 steps)'
            on 'i', :zoom, 1, help: 'zoom in, out (roll)', label: 'i o'
            on 'o', :zoom, -1, help: 'zoom in, out (roll)', label: 'i o'
            on '(', :octave, -1, help: 'note entry octave', label: '( )'
            on ')', :octave, 1, help: 'note entry octave', label: '( )'
            on 'p', :audition, help: 'play the note'
            on 'q', :close, help: 'close (put in for a while)'
          end

          keys do
            group 'Clip editor'
            doc 'Enter', 'edit notes (Esc back to NAV)'
          end

          def priority = :list

          def initialize = super(:editor, rate: 10, height: 20, width: 80, needs: [:edit], title: 'clip editor', min_height: 4,
                                          description: "a track's clip as a tracker or a piano roll: a cursor, a grid with snap, zoom, and keys that edit notes (tweak lines)")

          # Rows the editor takes when its jump letter (or ui.edit, or the
          # clip matrix's o) puts it in for a while.
          def temporary_rows(names) = names.include?(:editor) ? nil : 20

          ### Drawing

          def draw_body(c, s, state)
            state[:snap] = s
            state[:view] ||= :roll
            info = s&.editor
            if info.nil? || info.clip.nil?
              c.puts [info&.error || 'no clip (ui.edit :bass, or o on a clip matrix cell)', :dim]
              return
            end
            m = model(state, info)
            state[:track] = info.track
            clamp_cursor(state, m)
            body = c.sub(0, 1, c.w, c.h - 2)
            state[:view] == :tracker ? draw_tracker(body, s, state, m) : draw_roll(body, s, state, m)
            header(c, s, state, info, m)
            footer(c, state, m)
          end

          # The track the screen arms while the editor is in its mode
          # (Tiles#sync_mode_arm; clip-editor-2, the maintainer's "Set +
          # arm"): the one it edits, so auditions play its sound, also
          # while it is stopped.  Disarmed afterward only if the screen
          # armed it.
          def mode_arm(state) = ClipEditor.target || state[:track]

          # Escape in the mode: clears a selection first (nil: Esc leaves).
          def key_escape(state)
            return nil if (state[:sel] || []).empty?
            state[:sel] = []
            'selection cleared'
          end

          def enter_hint(state) = "Enter: #{under(state) ? 'delete the note' : 'add a note'}"

          ### Keys: the cursor

          def key_arrow(state, dir)
            m = state[:model] or return nil
            if state[:view] == :tracker
              case dir
              when :up, :down then state[:t] = step_time(state, m, dir == :up ? -1 : 1, rows: true)
              else state[:lane] = (state[:lane].to_i + (dir == :left ? -1 : 1)).clamp(0, m.lanes - 1)
              end
            else
              case dir
              when :left, :right then state[:t] = step_time(state, m, dir == :left ? -1 : 1)
              else
                if m.kit?
                  state[:lane] = (state[:lane].to_i + (dir == :up ? -1 : 1)).clamp(0, m.lanes - 1)
                else
                  state[:pitch] = (state[:pitch] || 60) + (dir == :up ? 1 : -1)
                end
              end
            end
            follow(state, m)
          end

          def key_page(state, d)
            m = state[:model] or return nil
            rows = state[:body_rows] || 8
            if state[:view] == :tracker
              state[:t] = step_time(state, m, d * rows, rows: true)
            elsif m.kit?
              state[:lane] = (state[:lane].to_i + d * rows).clamp(0, m.lanes - 1)
            else
              state[:pitch] = (state[:pitch] || 60) - d * rows
            end
            follow(state, m)
          end

          def key_home(state, where)
            m = state[:model] or return nil
            state[:t] = where == :first ? 0r : last_step(state, m)
            follow(state, m)
          end

          def key_view(state)
            state[:view] = state[:view] == :tracker ? :roll : :tracker
            n = under_note(state)
            state[:pitch] = n.value if n && n.value.is_a?(Integer) && !state[:model]&.kit?
            "#{state[:view] == :tracker ? 'tracker' : 'piano roll'} view"
          end

          def key_select(state)
            n = under(state) or return 'no note here to select'
            sel = (state[:sel] ||= [])
            sel.include?(n.key) ? sel.delete(n.key) : sel << n.key
            "#{sel.length} selected (Esc clears)"
          end

          def key_octave(state, d)
            state[:octave] = (entry_octave(state) + d).clamp(-1, 8)
            "note entry from C#{state[:octave]}"
          end

          def key_grid(state)
            i = GRIDS.index(base_grid(state)) || 2
            state[:grid] = GRIDS[(i + 1) % GRIDS.length]
            "grid #{ClipEdit.grid_text(grid(state), state[:triplet])}"
          end

          def key_triplet(state)
            state[:triplet] = !state[:triplet]
            "grid #{ClipEdit.grid_text(grid(state), state[:triplet])}"
          end

          def key_snap(state)
            state[:free] = !state[:free]
            state[:free] ? "no snap: moves by #{RubyValue.text(fine(state))} (1/#{FINE} step)" : "snap to #{ClipEdit.grid_text(grid(state), state[:triplet])}"
          end

          def key_zoom(state, d)
            state[:zoom] = ((state[:zoom] || state[:auto_zoom] || 2) + d).clamp(1, 16)
            "zoom #{state[:zoom]} cells a step"
          end

          def key_audition(state)
            n = under(state) or return 'no note here'
            audition(state, n)
          end

          # (now, like the edits: `undo on: :now`)
          def key_undo(_state) = PaneKeys::Run['undo on: :now', 'undo']

          def key_close(_state) = :close

          # (the clip matrix's o, or ui.edit: Focus here with the track)
          def key_open(state, track, view = nil, _from = nil)
            if track && track != ClipEditor.target
              ClipEditor.target = track
              state[:sel] = []
              state[:t] = 0r
              state[:pitch] = state[:ptop] = nil
              state[:pred] = state[:model] = nil
            end
            state[:view] = view if view
            state[:view] ||= :roll
            "editing #{(track || ClipEditor.target)&.inspect || 'the matrix cursor\'s track'} (#{state[:view] == :tracker ? 'tracker' : 'piano roll'}; Tab switches, ? lists keys)"
          end

          ### Keys: edits (each a tweak line)

          def key_note(state, semis)
            m = state[:model] or return no_clip
            return "#{state[:track].inspect} plays a kit: Enter adds a hit on the cursor's row" if m.kit?
            pitch = (entry_octave(state) + 1) * 12 + semis
            state[:pitch] = pitch if state[:view] == :roll
            state[:last_pitch] = pitch
            n = under(state)
            if n && n.value.is_a?(Integer)
              return audition(state, n) if n.value == pitch
              edit(state, m, :transpose, pitch - n.value, [n])
            else
              add(state, m, pitch)
            end
          end

          def key_toggle(state)
            m = state[:model] or return no_clip
            n = under(state)
            return edit(state, m, :delete, nil, [n]) if n
            pitch = m.kit? ? nil : (state[:view] == :roll ? state[:pitch] : state[:last_pitch]) || 60
            add(state, m, pitch)
          end

          def key_delete(state)
            m = state[:model] or return no_clip
            list = targets(state)
            return 'no note here to delete' if list.empty?
            state[:sel] = []
            edit(state, m, :delete, nil, list)
          end

          def key_step(state, d)
            m = state[:model] or return no_clip
            at = row_start(state, m)
            lines = (m.kit? ? m.rows : [nil]).map { |row|
              line(state, "shift: #{RubyValue.text(d * grid(state))}, from: #{RubyValue.text(at)}#{row ? ", row: #{row.inspect}" : ''}")
            }
            predict(state, m) { |c| m.kit? ? m.rows.reduce(c) { |k, r| k.edit(shift: d * grid(state), from: at, row: r) } : c.edit(shift: d * grid(state), from: at) }
            run(state, lines, d > 0 ? "a step inserted at #{pos_text(state, at)}" : "the step at #{pos_text(state, at)} removed")
          end

          def key_shift_arrow(state, dir)
            m = state[:model] or return no_clip
            if state[:view] == :roll && %i[up down].include?(dir)
              return "#{state[:track].inspect} plays a kit: rows are drums (Up/Down moves the cursor)" if m.kit?
              return key_transpose(state, dir == :up ? 1 : -1)
            end
            return 'tracker: Shift-Up/Down move notes (columns are voices)' if state[:view] == :tracker && %i[left right].include?(dir)
            d = (%i[up left].include?(dir) ? -1 : 1) * (state[:free] ? fine(state) : grid(state))
            move(state, m, d)
          end

          def key_nudge(state, d)
            m = state[:model] or return no_clip
            move(state, m, d * fine(state))
          end

          def key_transpose(state, n)
            m = state[:model] or return no_clip
            return "#{state[:track].inspect} plays a kit: rows are drums (no transpose)" if m.kit?
            list = targets(state) or return nil
            return 'no note here to transpose' if list.empty?
            r = edit(state, m, :transpose, n, list)
            state[:pitch] = (state[:pitch] || 60) + n if state[:view] == :roll && under_note(state).nil?
            state[:sel] = (state[:sel] || []).map { |row, st, v| [row, st, v.is_a?(Integer) ? v + n : v] }
            r
          end

          def key_lengthen(state, d)
            m = state[:model] or return no_clip
            list = targets(state)
            return 'no note here' if list.empty?
            edit(state, m, :lengthen, d * (state[:free] ? fine(state) : grid(state)), list)
          end

          def key_velocity(state, digit)
            m = state[:model] or return no_clip
            list = targets(state)
            return 'no note here' if list.empty?
            edit(state, m, :velocity, digit == 10 ? 1.0 : digit / 10.0, list)
          end

          def key_mark(state, mark)
            m = state[:model] or return no_clip
            list = targets(state)
            return 'no note here' if list.empty?
            on = !list.all? { |n| n.marks.include?(mark) }
            edit(state, m, mark, on, list)
          end

          def key_duplicate(state)
            m = state[:model] or return no_clip
            list = targets(state)
            return 'no note here to duplicate' if list.empty?
            span = list.map(&:end_time).max - list.map(&:start).min
            g = grid(state)
            edit(state, m, :duplicate, MB::M.max((span / g).ceil, 1) * g, list)
          end

          def key_quantize(state)
            m = state[:model] or return no_clip
            list = targets(state)
            return 'no note here to quantize' if list.empty?
            edit(state, m, :quantize, grid(state), list)
          end

          ### The model and the cursor

          # The cursor's note (its Note), or nil.
          def under(state) = under_note(state)

          private

          def no_clip = 'no clip to edit'

          # The model of the clip shown: an edit's prediction while the
          # snapshot hasn't caught up (PREDICT seconds at most), else the
          # snapshot's clip.
          def model(state, info)
            clip = info.clip
            if (pred = state[:pred])
              if same_notes?(pred[0], clip) || MB::U.clock_now - pred[1] > PREDICT || pred[2] != info.track
                state[:pred] = nil
              else
                clip = pred[0]
              end
            end
            unless state[:model]&.clip.equal?(clip)
              state[:model] = Model.new(clip)
              state[:baked] = state[:model].bakes?
            end
            state[:model]
          end

          def same_notes?(a, b)
            return a.events == b.events if a.is_a?(Sequence::Clip) && b.is_a?(Sequence::Clip)
            return a.rows.keys == b.rows.keys && a.rows.all? { |k, c| c.events == b.rows[k].events } if a.is_a?(Sequence::Kit) && b.is_a?(Sequence::Kit)
            false
          end

          # Applies the block (the edit the line makes) to the model's clip
          # and keeps the result as the clip to show and pick notes from
          # until the snapshot has it.
          def predict(state, m)
            clip = yield(m.clip)
            state[:pred] = [clip, MB::U.clock_now, state[:track]]
            state[:model] = Model.new(clip)
          rescue ArgumentError
            nil
          end

          def grid(state) = base_grid(state) * (state[:triplet] ? TRIPLET : 1)
          def base_grid(state) = state[:grid] || 1/16r
          def fine(state) = grid(state) / FINE

          def entry_octave(state)
            state[:octave] || ((state[:last_pitch] || state[:pitch] || state[:model]&.pitches&.first || 48) / 12 - 1)
          end

          def row_of(state, t) = (t / grid(state)).round
          def row_start(state, m) = (row_of(state, state[:t] || 0r) * grid(state)).clamp(0r, m.length)

          def last_step(state, m)
            g = grid(state)
            MB::M.max(((m.length / g).ceil - 1) * g, 0r)
          end

          # The cursor's time +n+ steps on (rows: grid rows; else the
          # roll's step: the grid, or a fine step without snap), within the
          # clip.
          def step_time(state, m, n, rows: false)
            step = rows || !state[:free] ? grid(state) : fine(state)
            t = state[:t] || 0r
            t = (t / step).round * step unless state[:free] && !rows
            (t + n * step).clamp(0r, rows || !state[:free] ? last_step(state, m) : MB::M.max(m.length - step, 0r))
          end

          def clamp_cursor(state, m)
            state[:t] = (state[:t] || 0r).clamp(0r, MB::M.max(m.length - fine(state), 0r))
            state[:lane] = state[:lane].to_i.clamp(0, m.lanes - 1)
            state[:pitch] ||= m.pitches[m.pitches.length / 2] || 60
            state[:sel] ||= []
          end

          # After a cursor move: auditions the note it lands on (once per
          # note).
          def follow(state, _m)
            n = under_note(state)
            if n && n.key != state[:heard]
              state[:heard] = n.key
              return audition(state, n)
            end
            state[:heard] = nil unless n
            nil
          end

          def audition(state, n)
            PaneKeys::Audition[n.value, (n.velocity * 127).round.clamp(1, 127), audition_seconds(state, n.length)]
          end

          # The note under the cursor: tracker, the cursor column's note in
          # the cursor's row; roll, a note at the cursor's pitch (a kit's
          # row) starting within half a step of the cursor, else one
          # sounding there.
          def under_note(state)
            m = state[:model] or return nil
            t = state[:t] || 0r
            if state[:view] == :tracker
              r = row_of(state, t)
              rows = (m.length / grid(state)).ceil
              return m.notes.find { |n| n.lane == state[:lane].to_i && wrap_row(row_of(state, n.start), rows, m) == r }
            end
            lane = m.kit? ? ->(n) { n.lane == state[:lane].to_i } : ->(n) { n.value == state[:pitch] }
            half = (state[:free] ? fine(state) : grid(state)) / 2
            list = m.notes.select(&lane)
            list.find { |n| n.start >= t - half && n.start < t + half } || list.find { |n| n.start <= t && n.end_time > t }
          end

          def wrap_row(r, rows, m) = m.looping? && rows > 0 ? r % rows : r

          # The notes an edit works on: the selection, else the cursor's
          # note (an empty Array for none).
          def targets(state)
            m = state[:model]
            sel = state[:sel] || []
            unless sel.empty?
              list = m.notes.select { |n| sel.include?(n.key) }
              return list unless list.empty?
            end
            n = under_note(state)
            n ? [n] : []
          end

          # The tweak line(s) for edit +op+ with +value+ on +notes+ (one
          # line per kit row), the prediction kept.
          def edit(state, m, op, value, notes)
            groups = notes.group_by(&:row)
            lines = groups.map { |row, list|
              idx = list.map(&:index).sort
              sel = idx.length == 1 ? idx[0] : idx
              text = Sequence::NoteEdit.text(op, value, notes: sel, row: row)
              line(state, text)
            }
            predict(state, m) { |c|
              groups.reduce(c) { |cl, (row, list)|
                idx = list.map(&:index).sort
                kw = Sequence::NoteEdit.op(op).kind == :flag ? {} : { op => value }
                args = Sequence::NoteEdit.op(op).kind == :flag ? [op] : []
                row ? cl.edit(*args, notes: idx, row: row, **kw) : cl.edit(*args, notes: idx, **kw)
              }
            }
            run(state, lines, "#{op}#{value.nil? || value == true || value == false ? '' : " #{value_label(op, value)}"} #{notes.length == 1 ? 'a note' : "#{notes.length} notes"}")
          end

          def value_label(op, v)
            return RubyValue.text(v) if %i[move lengthen duplicate quantize].include?(op)
            return format('%+d', v) if op == :transpose
            v.to_s
          end

          # Moves the target notes by +d+ (whole notes), the cursor and
          # selection with them.
          def move(state, m, d)
            list = targets(state)
            return 'no note here to move' if list.empty?
            on_cursor = list.include?(under_note(state))
            r = edit(state, m, :move, d, list)
            state[:t] = m.placed((state[:t] || 0r) + d).clamp(0r, m.length) if on_cursor
            state[:t] = 0r if state[:t] < 0
            state[:sel] = (state[:sel] || []).map { |row, st, v| [row, m.placed(st + d), v] }
            r
          end

          # Adds a note (+pitch+; a kit: the cursor row's hit) at the
          # cursor, a step long.
          def add(state, m, pitch)
            t = state[:view] == :tracker ? row_start(state, m) : (state[:t] || 0r)
            len = grid(state)
            if m.kit?
              row = m.rows[state[:lane].to_i]
              value = m.row_value(row)
              text = "add: [#{RubyValue.text(t)}, #{RubyValue.text(len)}, #{value}], row: #{row.inspect}"
              predict(state, m) { |c| c.edit(add: [t, len, value], row: row) }
              return run(state, [line(state, text)], "a #{row} hit at #{pos_text(state, t)}")
            end
            text = "add: [#{RubyValue.text(t)}, #{RubyValue.text(len)}, #{ClipEdit.note_text(pitch)}]"
            predict(state, m) { |c| c.edit(add: [t, len, pitch]) }
            r = run(state, [line(state, text)], "#{ClipEdit.note_text(pitch)} added at #{pos_text(state, t)}")
            [*Array(r), PaneKeys::Audition[pitch, 96, audition_seconds(state, len)]]
          end

          # Seconds a note +length+ whole notes long sounds at the
          # snapshot's tempo, from 0.1 up to AUDITION.
          def audition_seconds(state, length)
            secs = Sequence::TempoMap.seconds_at(length, (state[:snap]&.bpm || 120).to_r).to_f
            secs.clamp(0.1, AUDITION)
          end

          # An edit's console line.  It lands now, as a swap that keeps the
          # loop's phase, so each edit is heard at once (the maintainer's
          # pick, 2026-12-12: "Right away"); the line says `on: :now` so a
          # take replays it the same way (typed tweak lines keep the
          # track's launch point).
          def line(state, text) = "tweak #{state[:track].inspect}, #{text}, on: :now"

          def run(state, lines, note)
            note = "#{note} (generated: baked to its first cycle as a literal)" if state[:baked]
            # (a stopped track's edits set the clip its next launch plays)
            lane = state[:snap]&.lane_state(state[:track]) rescue nil
            note = "#{note} (stopped: the clip it plays next)" if lane == :stopped
            lines.map { |l| PaneKeys::Run[l, note] }
          end

          # "bar 1 beat 2 +1/32"-style text of time +t+ in the clip.
          def pos_text(state, t)
            bar = (state[:snap]&.bar_length || 1r).to_r
            beat = bar / ((bar * 4).ceil.nonzero? || 1) # (quarter-note beats)
            b = (t / bar).floor
            rest = t - b * bar
            k = (rest / beat).floor
            off = rest - k * beat
            "#{b + 1}.#{k + 1}#{off.zero? ? '' : "+#{RubyValue.text(off)}"}"
          end

          ### Drawing

          def header(c, s, state, info, m)
            lstate = s.lane_state(info.track)
            on = %i[playing starting].include?(lstate)
            x = c.text(0, 0, on ? c.glyph(:play) : ' ', on ? :ok : :dim)
            x = c.text(x, 0, "#{info.track} ", :name)
            x = c.text(x, 0, "#{info.name} ", :key)
            bars = s.bar_length.to_r > 0 ? m.length / s.bar_length.to_r : m.length
            x = c.text(x, 0, "#{Panes.fmt(bars.to_f)} bar#{bars == 1 ? '' : 's'}#{m.looping? ? ' loop' : ''}  ", :dim)
            x = c.text(x, 0, "grid #{ClipEdit.grid_text(grid(state), state[:triplet])}", :text)
            x = c.text(x, 0, state[:free] ? ' free' : ' snap', state[:free] ? :warn : :dim)
            x = c.text(x, 0, "  #{state[:view] == :tracker ? 'tracker' : "roll x#{state[:zoom] || state[:auto_zoom]}"}", :dim)
            c.text(x, 0, '  generated: the first edit bakes it to a literal', :warn) if state[:baked]
          end

          def footer(c, state, m)
            y = c.h - 1
            n = under_note(state)
            sel = state[:sel] || []
            x = c.text(0, y, "#{pos_text(state, state[:t] || 0r)} ", :key)
            if n
              off = n.start - row_of(state, n.start) * grid(state)
              x = c.text(x, y, "#{m.kit? ? n.row : ClipEdit.note_text(n.value)} ", :name)
              x = c.text(x, y, "@#{RubyValue.text(n.start)} +#{RubyValue.text(n.length)} v#{format('%.2f', n.velocity)}#{n.marks.map { |k| " #{k}" }.join}", :text)
              x = c.text(x, y, " #{off.negative? ? 'early' : 'late'} #{RubyValue.text(off.abs)}", :warn) unless off.zero?
              x = c.text(x, y, "  note #{n.index}#{n.row ? " of #{n.row}" : ''}", :dim)
            elsif !m.kit? && state[:view] == :roll
              x = c.text(x, y, "#{ClipEdit.note_text(state[:pitch])} ", :dim)
            end
            x = c.text(x, y, "  #{sel.length} selected", :queued) unless sel.empty?
            c.text(x, y, "  #{m.notes.length} notes", :dim)
          end

          # The tracker: a row per grid step going down, a column per voice
          # (a kit: per row); cells "C-4 75!>2": note, velocity (00-99),
          # a mark (! accent, ~ slide, f flam), and an off-grid note's
          # offset in eighths of a step (< early, > late; drum-grid-1).
          def draw_tracker(c, s, state, m)
            g = grid(state)
            rows = MB::M.max((m.length / g).ceil, 1)
            label_w = 5
            cell_w = m.kit? ? 8 : 10
            head = 1
            body = c.h - head
            state[:body_rows] = body
            return if body < 1
            cur = row_of(state, state[:t] || 0r).clamp(0, rows - 1)
            top = state[:ttop].to_i
            top = cur if cur < top
            top = cur - body + 1 if cur >= top + body
            state[:ttop] = top = top.clamp(0, MB::M.max(rows - body, 0))
            vis = MB::M.max((c.w - label_w) / cell_w, 1)
            lane = state[:lane].to_i
            left = state[:lleft].to_i
            left = lane if lane < left
            left = lane - vis + 1 if lane >= left + vis
            state[:lleft] = left = left.clamp(0, MB::M.max(m.lanes - vis, 0))
            # Column headings
            c.text(0, 0, left > 0 ? '…' : ' ', :dim)
            (left...[left + vis, m.lanes].min).each do |l|
              name = m.kit? ? m.rows[l].to_s : "voice #{l + 1}"
              c.text_fit(label_w + (l - left) * cell_w, 0, name, cell_w - 1, :title)
            end
            # Cells by [row, lane]: starts, then held rows
            cells = {}
            held = {}
            m.notes.each do |n|
              r = wrap_row(row_of(state, n.start), rows, m)
              cells[[r, n.lane]] ||= n
              last = ((n.end_time - 1/1_000_000r) / g).floor
              ((r + 1)..last).each { |h| held[[h, n.lane]] = true } if last > r
            end
            sel = state[:sel] || []
            play = playhead(s, m)
            prow = play && (play / g).floor
            body.times do |y|
              r = top + y
              break if r >= rows
              t = r * g
              beat = (t % (1/4r)).zero?
              barline = (t % (s.bar_length.to_r.nonzero? || 1r)).zero?
              mark = prow == r ? c.glyph(:play) : ' '
              c.text(0, head + y, mark, :ok)
              c.text(1, head + y, format('%3d', r), barline ? :title : beat ? :text : :dim)
              (left...[left + vis, m.lanes].min).each do |l|
                x = label_w + (l - left) * cell_w
                n = cells[[r, l]]
                text, role =
                  if n
                    [cell_text(state, m, n, g, r), sel.include?(n.key) ? :queued : n.accented || n.velocity >= 0.86 ? :warn : n.velocity < 0.4 ? :dim : :text]
                  elsif held[[r, l]]
                    [' │', :dim]
                  else
                    [m.kit? ? ' ·' : '··· ··', :dim]
                  end
                cursor = state[:mode] && r == cur && l == lane
                c.run(x, head + y, text.ljust(cell_w - 1)[0, cell_w - 1], cursor ? :key : role, reverse: cursor)
              end
            end
          end

          def cell_text(state, m, n, g, r)
            off = n.start - r * g
            off -= m.length if m.looping? && off > g # (a wrapped early note)
            eighths = (off / g * FINE).round
            ofs = if off.zero? then '  '
                  elsif eighths.zero? then off.negative? ? '< ' : '> '
                  else "#{off.negative? ? '<' : '>'}#{eighths.abs}"
                  end
            mk = n.accented ? '!' : n.slid ? '~' : n.flam ? 'f' : ' '
            vel = format('%02d', (n.velocity * 100).round.clamp(0, 99))
            m.kit? ? "#{n.accented ? 'X' : 'x'} #{vel}#{mk}#{ofs}" : "#{ClipEdit.tracker_name(n.value)} #{vel}#{mk}#{ofs}"
          end

          # The piano roll: pitch rows (a kit: its rows) down, time across
          # at +zoom+ cells a grid step, notes as bars whose ends land on
          # half cells (▌ ▐), grid dots, beat and bar lines, the cursor and
          # the play head.
          def draw_roll(c, s, state, m)
            label_w = m.kit? ? [[m.rows.map { |r| r.to_s.length }.max.to_i, 3].max, 8].min + 1 : 5
            ruler = 1
            body = c.h - ruler
            state[:body_rows] = body
            return if body < 1 || c.w < label_w + 4
            g = grid(state)
            steps = MB::M.max((m.length / g).ceil, 1)
            span = c.w - label_w
            state[:auto_zoom] = (span / steps).clamp(1, 8)
            z = state[:zoom] || state[:auto_zoom]
            per = g / z # (whole notes a cell)
            vis_t = span * per
            # Sideways: the cursor in view
            t = state[:t] || 0r
            left = state[:left] || 0r
            left = (t / g).floor * g if t < left
            left = ((t - vis_t + per) / g).ceil * g if t >= left + vis_t
            state[:left] = left = left.clamp(0r, MB::M.max(((m.length - vis_t) / g).ceil * g, 0r))
            # Rows: pitches high to low (a kit: its rows)
            keys = roll_keys(state, m, body)
            # Ruler: bar.beat at beats
            bar = (s.bar_length.to_r.nonzero? || 1r)
            span.times do |x|
              tx = left + x * per
              next unless (tx % (1/4r)).zero?
              label = (tx % bar).zero? ? (tx / bar).floor.+(1).to_s : '.'
              c.text(label_w + x, 0, label, (tx % bar).zero? ? :title : :dim)
            end
            c.text(0, 0, left > 0 ? '…' : ' ', :dim)
            play = playhead(s, m)
            px = play && play >= left && play < left + vis_t ? ((play - left) / per).floor : nil
            sel = state[:sel] || []
            cx = ((t - left) / per).floor
            keys.each_with_index do |k, y|
              yy = ruler + y
              label = m.kit? ? m.rows[k].to_s : roll_label(k)
              c.text_fit(0, yy, label, label_w - 1, !m.kit? && k % 12 == 0 ? :key : :dim)
              line = Array.new(span) { |x|
                tx = left + x * per
                if (tx % bar).zero? then '│'
                elsif (tx % (1/4r)).zero? then '┊'
                elsif (tx % g).zero? then '·'
                else ' '
                end
              }
              roles = Array.new(span, :dim)
              line[px] = '┃' if px && [' ', '·', '┊', '│'].include?(line[px])
              roles[px] = :warn if px
              m.notes.each do |n|
                next unless m.kit? ? n.lane == k : n.value == k
                h0 = ((n.start - left) / per * 2).round
                h1 = MB::M.max(((n.end_time - left) / per * 2).round, h0 + 1)
                next if h1 <= 0 || h0 >= span * 2
                role = sel.include?(n.key) ? :queued : n.accented || n.velocity >= 0.86 ? :warn : n.velocity < 0.4 ? :dim : :armed
                (h0 / 2..(h1 - 1) / 2).each do |x|
                  next if x < 0 || x >= span
                  first = x == h0 / 2
                  last = x == (h1 - 1) / 2
                  ch = if first && h0.odd? && last && h1.even? then '▐'
                       elsif first && h0.odd? then '▐'
                       elsif last && h1.odd? then '▌'
                       else '█'
                       end
                  line[x] = ch
                  roles[x] = role
                end
                mk = n.accented ? '!' : n.slid ? '~' : n.flam ? 'f' : nil
                hx = h0 / 2
                if mk && hx >= 0 && hx < span && h1 - h0 > 2
                  line[hx] = mk
                  roles[hx] = :"#{role}_mark"
                end
              end
              cur_row = m.kit? ? k == state[:lane].to_i : k == state[:pitch]
              x = 0
              while x < span
                role = roles[x]
                z2 = x
                z2 += 1 while z2 < span && roles[z2] == role && !(state[:mode] && cur_row && z2 == cx)
                if state[:mode] && cur_row && x == cx
                  c.run(label_w + x, yy, line[x], :key, reverse: true)
                  x += 1
                  next
                end
                str = line[x...z2].join
                if role.to_s.end_with?('_mark')
                  c.run(label_w + x, yy, str, role.to_s.delete_suffix('_mark').to_sym, reverse: true)
                else
                  c.text(label_w + x, yy, str, role)
                end
                x = z2
              end
            end
          end

          # The rows the roll shows: a kit's row indexes, else pitches from
          # the top (state[:ptop]) down, the cursor's pitch in view.
          def roll_keys(state, m, rows)
            if m.kit?
              top = state[:ktop].to_i
              lane = state[:lane].to_i
              top = lane if lane < top
              top = lane - rows + 1 if lane >= top + rows
              state[:ktop] = top = top.clamp(0, MB::M.max(m.lanes - rows, 0))
              return (top...[top + rows, m.lanes].min).to_a
            end
            pitch = state[:pitch]
            top = state[:ptop]
            unless top
              lo, hi = m.pitches.minmax
              lo ||= pitch
              hi ||= pitch
              lo = [lo, pitch].min
              hi = [hi, pitch].max
              top = hi - lo + 1 <= rows ? hi + (rows - (hi - lo + 1)) / 2 : hi
            end
            top = pitch if pitch > top
            top = pitch + rows - 1 if pitch <= top - rows
            state[:ptop] = top = top.clamp(rows - 1, 127)
            top.downto(top - rows + 1).to_a
          end

          def roll_label(k) = ClipEdit.tracker_name(k).sub('-', '')

          # Where the clip plays now (the transport's position in its
          # loop; a one-shot: nil), in whole notes.
          def playhead(s, m)
            return nil unless s && m.length > 0 && m.looping? && s.playing
            s.pos.to_r % m.length
          end
        end
      end
    end
  end
end
