module MB
  module Sound
    module Sequence
      # Note-level edits of a clip (clip-editor-1, 2026-12-12): the engine
      # behind the terminal UI's clip editor (its tracker and piano roll
      # views) and `tweak :bass, move: 1/16r, notes: 3`.  One edit per call,
      # on the notes +notes:+ picks (indexes into the clip's events, in
      # order of their starts; all of them when not given), returning a new
      # clip written as a literal: no recipe, so it prints (and saves) as
      # `seq(...)` where its notes fit one, else `events(...)`
      # (SeqLiteral; clip-editor-2), that can be edited by hand (the maintainer's pick,
      # 2026-12-12: "Rewrite as a literal").  A generator clip (or one with
      # per-cycle variations) is baked first: its first cycle becomes the
      # literal's events (#bakes?).
      #
      #     riff.edit(move: 1/16r, notes: 3)          # a 16th later (loops wrap)
      #     riff.edit(move: -1/128r, notes: 0)        # nudged early
      #     riff.edit(lengthen: 1/16r, notes: [2, 3])
      #     riff.edit(transpose: 2, notes: 1..2)
      #     riff.edit(velocity: 0.9, notes: 3)
      #     riff.edit(accent: true, notes: 3)         # also slide:, flam:
      #     riff.edit(add: [1/4r, 1/16r, E4])         # [start, length, note, velocity, { marks }]
      #     riff.edit(:delete, notes: 3)
      #     riff.edit(duplicate: 1/4r, notes: 0..1)   # copies a beat later
      #     riff.edit(quantize: 1/16r, notes: 3)
      #     riff.edit(shift: 1/16r, from: 1/4r)       # a step inserted at 1/4 (-1/16r: the step at 1/4 removed)
      #     beat.edit(add: [3/8r, 1/16r, 38], row: :sd)   # a Kit: one row's notes
      #
      # Times are whole notes (exact Rationals) or lengths like 1.n16.
      # The edited clip keeps the clip's length, looping, seed, alignment,
      # and controller lanes.  Each op is in OPS (one table for Clip#edit,
      # Kit#edit, `tweak`, and the editor's keys and help).
      module NoteEdit
        # The shortest note an edit leaves (lengthen: with a negative
        # amount stops here).
        MIN_LENGTH = 1/512r

        # Notes moved to within this much before a loop's end are written
        # before its start instead, as an early downbeat (a grid's `<x`,
        # drum-grid-1): the same sound, the start the tracker shows them on.
        EARLY = 1/64r

        # An edit: its +name+, +kind+ (:value, the keyword takes a value;
        # :flag, a bare Symbol), +select+ (:optional, `notes:` picks the
        # notes, else all; :required; :none), what its value is, and help.
        Op = Data.define(:name, :kind, :select, :value, :help)

        OPS = [
          Op.new(:move, :value, :optional, 'whole notes or a length (negative: earlier)', 'moves notes later or earlier (loops wrap; a nudge is a small move)'),
          Op.new(:lengthen, :value, :optional, 'whole notes or a length (negative: shorter)', 'makes notes longer or shorter'),
          Op.new(:transpose, :value, :optional, 'semitones', 'moves notes up or down'),
          Op.new(:velocity, :value, :optional, 'a number from 0 to 1', 'sets the velocity'),
          Op.new(:accent, :value, :optional, 'true or false', 'accents notes (velocity 1.0) or takes the accent off'),
          Op.new(:slide, :value, :optional, 'true or false', 'slides notes into the next (overlapping it) or takes the slide off'),
          Op.new(:flam, :value, :optional, 'true, a time, or false', 'flams notes or takes the flam off'),
          Op.new(:add, :value, :none, '[start, length, note, velocity, { marks }]', 'adds a note (velocity 0.75 when left out)'),
          Op.new(:delete, :flag, :required, nil, 'deletes notes'),
          Op.new(:duplicate, :value, :optional, 'whole notes or a length', 'copies notes that much later'),
          Op.new(:quantize, :value, :optional, 'a grid (16, 1/16r, 1.n8t) or true', 'moves notes onto the grid'),
          Op.new(:shift, :value, :none, 'whole notes or a length; from: where', 'moves every note from from: on later (a step inserted there) or earlier (the steps from from: removed)'),
        ].to_h { |op| [op.name, op] }.freeze

        # Keywords that go with an op: which notes, the kit row, where a
        # shift starts.
        KEYWORDS = %i[notes row from].freeze

        class << self
          # The Op named +name+, or raises with the names (and a did-you-
          # mean).
          def op(name)
            OPS.fetch(name) {
              near = DidYouMean::SpellChecker.new(dictionary: OPS.keys.map(&:to_s)).correct(name.to_s).first
              raise ArgumentError, "No note edit #{name.inspect}#{near ? " (did you mean #{near}?)" : ''}; edits: #{names_text}"
            }
          end

          # The edits as a call takes them: "move: x, ..., :delete, ...".
          def names_text
            OPS.values.map { |o| o.kind == :flag ? o.name.inspect : "#{o.name}:" }.join(', ')
          end

          # True for the names of note edits (Symbols).
          def op?(name) = OPS.key?(name)

          # The one [name, value] of an edit call: +op+ (a flag's Symbol, or
          # nil) and +opts+ (keyword ones), else raises naming what it got.
          def one_op(op, opts)
            ops = (op ? [[op, nil]] : []) + opts.to_a
            if ops.length != 1
              raise ArgumentError, "A note edit is one op (#{names_text}; got #{ops.empty? ? 'none' : ops.map(&:first).map(&:inspect).join(', ')})"
            end
            name, value = ops[0]
            o = self.op(name)
            if o.kind == :flag && !(value.nil? || value == true)
              raise ArgumentError, "#{name} takes no value: write #{name.inspect}, notes: ... (got #{name}: #{value.inspect})"
            end
            raise ArgumentError, "#{name}: needs a value (#{o.value})" if o.kind == :value && value.nil?
            [name, value]
          end

          # True if editing +clip+ bakes it: its events come from a
          # generator or change per cycle (Clip#variations), so the edit
          # starts from its first cycle.
          def bakes?(clip) = !clip.variations.empty?

          # The events an edit of +clip+ starts from, in their order (the
          # indexes `notes:` picks from): the clip's events, or its first
          # cycle's (see #bakes?).
          def events_of(clip)
            bakes?(clip) ? clip.send(:first_cycle_events) : clip.events
          end

          # +clip+ as a literal: its events (see #events_of) with its
          # length, looping, seed, alignment, controller lanes, and
          # performed velocities, no recipe and no name.
          def literal(clip, events = events_of(clip))
            Clip.new(events, length: clip.length, loop: clip.looping?, seed: clip.seed, align: clip.align,
                             performed: clip.performed?, controls: clip.controls? ? clip.controls : nil)
          end

          # The note indexes +notes+ picks among +count+ notes: nil (all),
          # an Integer, an Array of them, or a Range.  Returns a sorted
          # Array, or raises for indexes past the notes.
          def selection(notes, count)
            list =
              case notes
              when nil then (0...count).to_a
              when Integer then [notes]
              when Range
                raise ArgumentError, "notes: ranges are of note indexes (got #{notes.inspect})" unless [notes.begin, notes.end].all? { |x| x.nil? || x.is_a?(Integer) }
                (0...count).to_a[notes] || []
              when Array
                bad = notes.reject { |i| i.is_a?(Integer) }
                raise ArgumentError, "notes: lists note indexes (Integers; got #{bad.first.inspect})" unless bad.empty?
                notes
              else
                raise ArgumentError, "notes: picks notes by index: 3, [1, 4], or 2..5 (got #{notes.inspect})"
              end
            out = list.uniq.sort
            past = out.find { |i| i < 0 || i >= count }
            if past
              raise ArgumentError, "No note #{past}: the clip has #{count} note#{count == 1 ? '' : 's'}#{count > 0 ? " (0..#{count - 1})" : ''}"
            end
            out
          end

          # Applies edit +name+ with +value+ to +events+ (an Array of
          # Events, in order) of a clip +length+ long (+loop+: looping),
          # on the notes +notes+ picks; +from+ is where a shift starts.
          # Returns the new Array of Events.
          def apply(events, name, value, notes: nil, from: nil, length:, loop:)
            o = op(name)
            raise ArgumentError, "#{name} works on the notes it is given, so it needs notes: (an index, an Array, or a Range)" if o.select == :required && notes.nil?
            raise ArgumentError, "#{name} takes no notes: (#{o.help})" if o.select == :none && !notes.nil?
            raise ArgumentError, "from: goes with shift: (where it starts)" if !from.nil? && name != :shift

            picked = o.select == :none ? [] : selection(notes, events.length)
            mark = Array.new(events.length, false)
            picked.each { |i| mark[i] = true }
            map = ->(&blk) { events.each_with_index.map { |e, i| mark[i] ? blk.call(e) : e } }
            case name
            when :move
              d = offset(value, name)
              map.() { |e| e.with(start: place(e.start + d, length, loop)) }
            when :lengthen
              d = offset(value, name)
              map.() { |e| e.with(length: MB::M.max(e.length + d, MIN_LENGTH)) }
            when :transpose
              raise ArgumentError, "transpose: takes semitones (an Integer; got #{value.inspect})" unless value.is_a?(Integer)
              map.() { |e| one(e, length, loop).transpose(value).events.first }
            when :velocity
              v = Feel.fixed_velocity(value)
              map.() { |e| e.with(velocity: v) }
            when :accent
              flag!(name, value)
              map.() { |e|
                if value
                  e.with(accented: true, velocity: Clip::ACCENT_VELOCITY)
                else
                  e.with(accented: nil, velocity: e.accented && e.velocity == Clip::ACCENT_VELOCITY ? Clip::DEFAULT_VELOCITY : e.velocity)
                end
              }
            when :slide
              flag!(name, value)
              starts = events.map(&:start)
              map.() { |e|
                if value
                  e.with(slid: true, length: MB::M.max(e.length, slide_length(e, starts, length, loop)), legato: nil, last: nil)
                elsif e.slid
                  e.with(slid: nil, length: e.length / Seq::SLIDE_LEGATO, legato: Clip::LEGATO)
                else
                  e
                end
              }
            when :flam
              flam = value == false || value.nil? ? nil : Clip.check_flam(value)
              map.() { |e| e.with(flam: flam) }
            when :add
              events + [added(value)]
            when :delete
              events.each_with_index.reject { |_, i| mark[i] }.map(&:first)
            when :duplicate
              d = offset(value, name)
              events + picked.map { |i| events[i].with(start: place(events[i].start + d, length, loop)) }
            when :quantize
              grid = value == true ? Feel::GRID : value
              Duration.whole_notes(grid)
              map.() { |e| one(e, length, loop).quantize(grid).events.first }
            when :shift
              d = offset(value, name)
              at = from.nil? ? 0r : offset(from, :from)
              events.filter_map { |e|
                next e if e.start < at
                next nil if d < 0 && e.start < at - d
                s = e.start + d
                e.with(start: s) if s < length || length <= 0
              }
            end
          end

          # The text of an edit as #tweak and Clip#edit take it, e.g.
          # "move: 1/16r, notes: 3" or ":delete, notes: [1, 2]".
          def text(name, value, notes: nil, row: nil, from: nil)
            o = op(name)
            parts = [o.kind == :flag ? name.inspect : "#{name}: #{value_text(value)}"]
            parts << "notes: #{value_text(notes)}" unless notes.nil?
            parts << "from: #{value_text(from)}" unless from.nil?
            parts << "row: #{row.inspect}" unless row.nil?
            parts.join(', ')
          end

          # Where an edit puts a note moved to +s+ in a clip +length+ long
          # (+loop+: looping): see move:.
          def placed(s, length, loop) = place(s, length, loop)

          private

          def value_text(v)
            case v
            when Range then "#{v.begin}..#{v.exclude_end? ? '.' : ''}#{v.end}"
            when Array then "[#{v.map { |x| value_text(x) }.join(', ')}]"
            else RubyValue.text(v) || v.inspect
            end
          end

          # An amount in whole notes (a Duration, Length, or number).
          def offset(value, name)
            Clip.offset_of(value)
          rescue ArgumentError
            raise ArgumentError, "#{name}: is whole notes (1/16r) or a length (1.n16, -1.n64; got #{value.inspect})"
          end

          # Where a note moved to +s+ starts: within a loop (wrapped, the
          # last EARLY before its end as an early downbeat), else from 0 to
          # just before the end.
          def place(s, length, loop)
            if loop && length > 0
              s %= length
              s -= length if s > length - EARLY
              s
            elsif length > 0
              s.clamp(0r, MB::M.max(length - MIN_LENGTH, 0r))
            else
              MB::M.max(s, 0r)
            end
          end

          def flag!(name, value)
            raise ArgumentError, "#{name}: is true or false (got #{value.inspect})" unless value == true || value == false
          end

          # A one-note clip of +e+, for transforms that work per note.
          def one(e, length, loop)
            Clip.new([e], length: length, loop: loop && length > 0)
          end

          # A slid note's length: it reaches SLIDE_LEGATO of the way to the
          # next note's start (a loop's first note after the end), as `~A1`
          # in a seq does.
          def slide_length(e, starts, length, loop)
            nxt = starts.select { |s| s > e.start }.min
            nxt ||= starts.min + length if loop && length > 0
            return e.length unless nxt
            (nxt - e.start) * Seq::SLIDE_LEGATO
          end

          # The Event an add: row makes: [start, length, note, velocity, {
          # marks }] with times as whole notes or lengths, a Note as its
          # number (Event.from_row), and the default velocity when left out.
          def added(row)
            raise ArgumentError, "add: is a row [start, length, note, velocity, { marks }] (got #{row.inspect})" unless row.is_a?(Array) && row.length.between?(3, 5)
            start, len, value, *rest = row
            start = Clip.offset_of(start) if start.is_a?(Duration) || start.is_a?(MB::Sound::Length)
            len = Duration.whole_notes(len) if len.is_a?(Duration) || len.is_a?(MB::Sound::Length)
            e = Event.from_row([start, len, value, *rest], velocity: Clip::DEFAULT_VELOCITY)
            # (written, as a seq's: Clip#legato)
            rest.last.is_a?(Hash) && (rest.last.key?(:legato) || rest.last[:slid]) ? e : e.with(legato: Clip::LEGATO)
          end
        end

        # Clip#edit: see NoteEdit.
        module ClipMethods
          # Returns this clip with one note edit (NoteEdit::OPS) on the
          # notes +notes:+ picks (indexes into its events in order, all when
          # not given), as a literal (no recipe: it prints as seq(...) or events(...);
          # a generator clip is baked to its first cycle).  See NoteEdit.
          #
          #     riff.edit(move: 1/16r, notes: 3)
          #     riff.edit(:delete, notes: [0, 2])
          def edit(op = nil, notes: nil, from: nil, **opts)
            name, value = NoteEdit.one_op(op, opts)
            # (not recorded: the result is a literal; the per-note
            # transforms inside aren't either)
            MB::Sound::GraphNode::Recipe.quietly {
              events = NoteEdit.apply(NoteEdit.events_of(self), name, value, notes: notes, from: from, length: @length, loop: @loop)
              NoteEdit.literal(self, events)
            }
          end
        end

        # Kit#edit: see NoteEdit.
        module KitMethods
          # Returns this kit with one note edit (see Clip#edit) on row
          # +row+ (its name), every row written as a literal (no recipe:
          # it prints as grid(row: seq(...) or events(...), ...)).
          #
          #     beat.edit(add: [3/8r, 1/16r, 38], row: :sd)
          #     beat.edit(:delete, notes: 1, row: :hh)
          def edit(op = nil, row: nil, notes: nil, from: nil, **opts)
            raise ArgumentError, "A kit's note edits name the row: row: #{@rows.keys.first.inspect} (rows: #{@rows.keys.map(&:inspect).join(', ')})" if row.nil?
            unless @rows.key?(row)
              near = DidYouMean::SpellChecker.new(dictionary: @rows.keys.map(&:to_s)).correct(row.to_s).first
              raise ArgumentError, "No row #{row.inspect}#{near ? " (did you mean :#{near}?)" : ''} (rows: #{@rows.keys.map(&:inspect).join(', ')})"
            end
            Kit.new(@rows.to_h { |name, c|
              [name, name == row ? c.edit(op, notes: notes, from: from, **opts) : NoteEdit.literal(c)]
            })
          end
        end
      end

      Clip.include(NoteEdit::ClipMethods)
      Kit.include(NoteEdit::KitMethods)
    end
  end
end
