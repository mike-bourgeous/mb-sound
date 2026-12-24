module MB
  module Sound
    module UI
      module Inspect
        # One setting of a node a sound design screen or a control surface
        # can show and turn (live-params-1, 2026-12-14: the gatherer view;
        # design/notes/sound_design_ui.md, "Entries").  Frozen and
        # Ractor-shareable, like the rest of an InspectInfo.
        #
        # - +id+: a stable identity: [:knob, name] for a setting a knob
        #   drives, else [recipe key, slot] (the same in every synth lane and
        #   rebuild), or [row label, param] when the setting has no call.
        # - +name+: the knob name a write turns (`:"bass/resonance"`): the
        #   knob, or the one the setting's bind makes.
        # - +label+: short, unique within its section (Entries.labels).
        # - +kind+: :declared (a knob: a preset's param, a rack's, a bound
        #   literal's), :written (a number in the code), :default (a
        #   setting the code left at its default), :structural (a count,
        #   choice, or flag).
        # - +state+: :live (turns now: a knob), :rebuild (each turn rebuilds
        #   the track, carried: a build knob, or a default bound while
        #   building), :bind (the first turn binds it, rebuilding the track
        #   once, then it is a knob), :fixed (read-only; +reason+ says why).
        # - +value+: the number in base units (Hz, seconds, linear gain), or
        #   a Symbol, true, or false for choices and flags.
        # - +param+: an MB::Sound::Param (range, curve, unit, default), or
        #   nil for a choice whose other choices are unknown.
        # - +range_from+: :declared, :names, :time, :setting, :envelope, or
        #   :guess (Param.value_range).
        # - +relevance+: 1 primary, 2 secondary, 3 rare (Entries.relevance),
        #   4 detail (an inner number that is no main setting, on the pages
        #   after the others: Entries::DETAIL, Settings).
        # - +touched+: turned this session (Inspect.touched).
        # - +reason+: why :fixed (or :rebuild), or nil.
        # - +line+: the console line a first write runs before its turn (the
        #   bind), or nil.
        # - +row+: the node row's index in InspectInfo#nodes.
        # - +voice+: the drum voice the setting belongs to (a kit's :kick),
        #   or nil (the whole kit's, or not a kit).
        # - +focus+: true for the short list a focused zoom level shows
        #   (Entries.focus?: an instrument's own knobs, its primary
        #   controls, a drum voice's tune, decay, and level).
        Entry = Data.define(:id, :name, :label, :kind, :state, :value, :param, :range_from, :relevance, :touched, :reason, :line, :row, :voice, :focus) do
          def initialize(id:, name:, label:, kind:, state:, value:, param:, range_from:, relevance:, touched: false, reason: nil, line: nil, row: nil,
                         voice: nil, focus: false)
            super
          end

          # True when a write lands without a rebuild.
          def live? = state == :live
        end

        class << self
          # The knob names turned in +session+ this session (a frozen Set;
          # Session#touched_knobs).
          def touched(session)
            session.respond_to?(:touched_knobs) ? session.touched_knobs : Set.new.freeze
          end

          # Writes +value+ (a number in the entry's base unit) to Entry
          # +entry+ in +session+: one `turn` console line, journaled and
          # recorded by a take (UI.run_line); a setting that isn't a knob
          # yet runs its bind line first (`bind ..., on: :now; turn ...`:
          # the track rebuilds on the next buffer, carried).  Raises
          # ArgumentError for a :fixed entry.  Returns the line's result.
          def write(session, entry, value)
            raise ArgumentError, "#{entry.label} is fixed: #{entry.reason}" if entry.state == :fixed || entry.name.nil?

            number = TurnGesture.number(value)
            turn = "turn #{entry.name.inspect}, #{number}"
            line = session.heard_view { session.knob_named(entry.name) } || entry.line.nil? ? turn : "#{entry.line}, on: :now; #{turn}"
            UI.run_line(line, session)
          end
        end

        # Builds a track's entries (Gatherer#entries_of): every setting of
        # every row in a section, as the inspector and DESIGN pages offer
        # them, plus the defaults each row's DSL call left out.
        module Entries
          # Settings that read as rare (relevance 3) by name.
          RARE = /\A(phase|stereo_phase|seed|jitter|interpolation)\z|_curve\z|\Anormalize\z/

          # An effect's main amount (relevance 1, on its first page): how
          # much of it is heard (wet, dry, mix, level) and how hard it works
          # (feedback, depth, amount); mix, feedback, and depth are names-table
          # controls already (a reverb's wet sat 8th on its FX page).
          MAIN_AMOUNTS = %w[mix wet dry level feedback depth amount].freeze

          # The relevance of detail: an inner number behind the panel's knobs
          # and the main settings, from the next page on.
          DETAIL = 4

          # A drum voice's settings shown first (relevance 1).
          KIT_FIRST = %w[tune decay level].freeze

          module_function

          # Relevance of setting +name+ of +kind+ on a node made by DSL
          # call +call+ (or nil): 1 a knob, a primary control by name (the
          # names table, a time, or an effect's main amount, MAIN_AMOUNTS),
          # or a positional argument of the method;
          # 3 structural or rare (phases, seeds), 4 a point's curve; else 2.
          def relevance(name, kind, call, voice = nil)
            return 1 if kind == :declared && voice.nil?
            # (a kit voice's tune, decay, and level first: a kit has many)
            return KIT_FIRST.include?(name.to_s.delete_prefix("#{voice}_")) ? 1 : 2 if voice
            return DETAIL if kind != :structural && name.to_s.end_with?('_curve') # (an envelope written in points has one a point)
            # (a quantizer the code gave no dither: most round a control, a
            # pitch to its steps, where noise is no main setting)
            return DETAIL if kind == :default && name.to_s == 'dither'
            return 3 if kind == :structural || name.to_s.match?(RARE)
            return 1 if Param.name_entry(name) || Param.time_entry(name) || MAIN_AMOUNTS.include?(name.to_s)
            return 1 if call && Arrangement::LiteralBinding.positional_names(call)&.include?(name)

            2
          end

          # Entries ([[section, row label, voice, link, Entry], ...]) with
          # their labels made short and unique within each section (and drum
          # voice; detail gives way to a front setting): a kit
          # voice's prefix dropped (`kick_level` is `level` on the kick's
          # row), then a label that repeats gets its row's label first
          # (`highpass quality`), a track insert's its effect's number
          # (`2 cutoff`), and a numbered row label when it still repeats
          # (`env2 attack`).  Returns the Entries in order.
          def labels(rows)
            base = rows.map { |_sec, _row, voice, _link, e|
              l = e.label.to_s
              l = l.delete_prefix("#{voice}_") if voice && l.start_with?("#{voice}_") && l.length > voice.to_s.length + 1
              l
            }
            out = base.dup
            # (unique within a section of one drum voice: screens show one
            # voice at a time, so a kick's tune and a snare's are both "tune")
            rows.each_index.group_by { |i| [rows[i][0], rows[i][2]] }.each_value do |idx|
              dup = idx.group_by { |i| out[i] }.select { |_, v| v.length > 1 }
              dup.each_value do |list|
                # (a front setting keeps its short label beside detail of the
                # same one: a snare's decay, its resonator's decay behind it)
                front = list.reject { |i| rows[i][4].relevance == DETAIL }
                list -= front if front.length == 1
                list.each { |i| out[i] = rows[i][3] ? "#{rows[i][3]} #{base[i]}" : "#{rows[i][1]} #{base[i]}" }
              end
              again = idx.group_by { |i| out[i] }.select { |_, v| v.length > 1 }
              again.each_value do |list|
                front = list.reject { |i| rows[i][4].relevance == DETAIL }
                list = front + (list - front)
                list.each_with_index { |i, k| out[i] = k == 0 ? out[i] : "#{numbered(rows[i][1], k + 1)} #{base[i]}" }
              end
            end
            # (a kit page shows the whole kit's settings beside one voice's:
            # a voice-less label that a voice's repeats gets its row's
            # label, `kit tune` beside the kick's `tune`)
            voiced = Hash.new { |h, k| h[k] = {} }
            rows.each_index { |i| voiced[rows[i][0]][out[i]] = true if rows[i][2] }
            rows.each_index do |i|
              next if rows[i][2] || !voiced[rows[i][0]][out[i]]

              out[i] = "#{rows[i][1]} #{out[i]}"
            end
            rows.each_with_index.map { |r, i| r[4].with(label: out[i].dup.freeze, voice: r[2]) }
          end

          # Row label +row+ as the +n+th of its name: `env2`; one that ends in a
          # range by a space, `aclip 0..1 2` (`aclip 0..12` is another row's).
          def numbered(row, n) = row.to_s.match?(/\.\.\S*\d\z/) ? "#{row} #{n}" : "#{row}#{n}"

          # True for the short list of a focused zoom level: an instrument's
          # declared knobs (its preset params), a drum voice's tune, decay,
          # and level, and the primary controls (relevance 1) of a row
          # without a drum voice that the instrument didn't declare knobs
          # for (a patch block's).
          def focus?(e, declared_any)
            return KIT_FIRST.include?(e.label.to_s) if e.voice
            return e.kind == :declared if declared_any

            e.relevance == 1
          end

          # +e+ with only shareable parts (InspectInfo crosses threads, and
          # Ractor.make_shareable on a graph value would freeze the graph,
          # a Pitch's or a knob's, or the transport a Duration reads): a
          # plain value (a number, Symbol, true, false; other values by
          # their magnitude, else nil), a Param only if already shareable,
          # frozen id, label, and line.
          def shareable(e)
            v = e.value
            v = (Param.magnitude(v).to_f rescue nil) unless v.nil? || v.is_a?(Symbol) || v.equal?(true) || v.equal?(false) || (v.is_a?(Numeric) && !v.is_a?(GraphNode))
            param = e.param && (Ractor.shareable?(e.param) ? e.param : plain_param(e.param))
            id = Ractor.make_shareable(deep_dup(e.id))
            e.with(value: v, param: param, id: id, label: e.label && String.new(e.label).freeze, line: e.line && String.new(e.line).freeze, reason: e.reason && String.new(e.reason).freeze).freeze
          end

          # +p+ (a Param whose range or default holds unit values made at
          # run time, a cell's: 800.hz, 10.ms) with plain numbers there, its
          # type and unit kept, shareable; nil if it can't be.
          def plain_param(p)
            r = p.magnitude_range
            d = p.default.nil? ? nil : Param.magnitude(p.default).to_f
            q = p.with(range: r || p.range, default: d)
            Ractor.shareable?(q) ? q : Ractor.make_shareable(q)
          rescue StandardError
            nil
          end

          # +x+ (nested Arrays) copied with plain leaves (Symbols, Integers,
          # Strings; anything else as its String), so freezing it leaves the
          # recipe's keys alone and reaches nothing else.
          def deep_dup(x)
            case x
            when Array then x.map { |y| deep_dup(y) }
            when Symbol, Integer, nil, true, false then x
            else String.new(x.to_s) # (no ivars: a document's text carries FileGuard's mark)
            end
          end

          # A frozen Param for +name+ at +ranged+ (a Param::Ranged), or nil
          # when it doesn't make one.
          def param_for(name, ranged)
            # (fresh values: a literal Length or Pitch from the code, or a
            # names-table range end, stays the graph's and unfrozen)
            fresh = ->(x) { x.is_a?(Length) ? x.dup : (x.is_a?(Numeric) && !x.is_a?(GraphNode) ? x : Param.retype(x, Param.magnitude(x))) }
            r = ranged.range
            Ractor.make_shareable(Param.new(name: name.to_sym, default: (fresh.(r.begin)..fresh.(r.end)).at(fresh.(ranged.default))))
          rescue StandardError
            nil
          end

          # [Param, from] for a count at +value+: the names table's steps,
          # else 1 up to four times it.
          def count_param(name, value)
            r = Param.name_entry(name)&.dig(:range)
            r = 1..[value * 4, 8].max unless r.is_a?(Range) && r.begin.is_a?(Integer) && r.cover?(value)
            [param_for(name, r.at(value)), :guess]
          end
        end
      end
    end
  end
end
