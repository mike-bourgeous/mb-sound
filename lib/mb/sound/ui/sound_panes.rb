# frozen_string_literal: true

module MB
  module Sound
    module UI
      # The sound-design screen's panes (sound-design-ui-1; `ui :sound`,
      # design/notes/sound_design_ui.md): the patch inspector (a track's
      # knobs to turn and its nodes' params), the selected node's preview,
      # the graph's code, the render, the CUE line, and the keys (the
      # library picker is in ui/picker.rb).  Every pane draws from Slow#inspector (Inspect, gathered by
      # Poll while a pane needs :inspect) and the snapshot's knobs; keys
      # change the set only through console lines (PaneKeys::Run).
      module Panes
        # The patch inspector: a track's voice in sections (SOURCE FILTER
        # AMP MOD FX, the Minimoog way: each envelope in the section it
        # shapes; sound-design-nav-1, design/notes/sound_design_ui.md,
        # Sections), the picked row open with its params as rows to turn
        # (a knob's meter, value with unit, what else moves it; literals
        # dim, with Enter offering their `bind` line), knobs no row reads
        # above the sections; or the same knobs as a front panel (P; the
        # default at 80x24); or every node as chips, plumbing included (p;
        # the old list).  Follows the clip matrix's track (else the first
        # playing one) until t (or a row) picks one; opens on the filter.
        #
        # Mode keys (NAV Enter, or NAV d): s f a o x jump to SOURCE FILTER
        # AMP MOD FX (again: the next row there), n/N (] [, Tab) the
        # next/previous row, Up/Down pick a param (or a loose knob),
        # Left/Right turn it (Shift or H/L fine; a held key is a live sweep
        # and one `turn` line when it stops; a param a knob drives turns
        # that knob), Enter types a value (`turn :cut, 3000.hz`) or, on a
        # param no knob drives (a literal like `resonance: 0.25`, an
        # envelope time), offers its `bind` line (Arrangement::LiteralBinding:
        # a new knob, the patch rebuilt with it on the track's launch point;
        # the status line says so first), 0 its default, m learns a MIDI
        # controller for it (`learn :cut`), t/T the next/previous track, v/V
        # a kit's next/previous voice, P the panel, p the plumbing.
        class Inspector < Pane
          include KnobTurns
          jump 'd'

          mode_keys do
            group 'Inspector'
            on [:up, 'k'], :pick, -1, help: 'previous param or knob (past the first: the row above)', label: 'Up Down'
            on [:down, 'j'], :pick, 1, help: 'next param or knob', label: 'Up Down'
            on '/', :only, help: 'find settings by name (as surface.only; Esc clears)'
            on [:right, 'l'], :turn, KnobTurns::STEP, help: 'turn the knob up (held: a live sweep, one turn line)', label: 'Left Right'
            on [:left, 'h'], :turn, -KnobTurns::STEP, help: 'turn the knob down (held: a live sweep, one turn line)', label: 'Left Right'
            on [:right, :shift], :turn, KnobTurns::FINE, help: 'turn up, fine'
            on [:left, :shift], :turn, -KnobTurns::FINE, help: 'turn down, fine'
            on ['L'], :turn, KnobTurns::FINE, help: 'turn up, fine'
            on ['H'], :turn, -KnobTurns::FINE, help: 'turn down, fine'
            on :enter, :ask, help: 'type a value, or bind a literal param (turn :cut, 3000.hz)', label: 'Enter'
            on '0', :reset, help: "the knob's default"
            on 'm', :learn, help: 'learn a MIDI controller for the knob (learn :cut: turn one)'
            on ['s'], :section, :source, help: 'SOURCE: oscillators, samples, glide (again: the next row)', label: 's f a o x'
            on ['f'], :section, :filter, help: 'FILTER: filters and the filter envelope', label: 's f a o x'
            on ['a'], :section, :amp, help: 'AMP: drive, the amp envelope', label: 's f a o x'
            on ['o'], :section, :mod, help: 'MOD: LFOs and other modulators', label: 's f a o x'
            on ['x'], :section, :fx, help: 'FX: effects, post-amp filters, pans', label: 's f a o x'
            on ['n', ']'], :node, 1, help: 'the next row (preview and params)', label: 'n N'
            on ['N', '['], :node, -1, help: 'the previous row', label: 'n N'
            on :tab, :node, 1, help: 'the next row (preview and params)', label: 'Tab S-Tab'
            on [:tab, :shift], :node, -1, help: 'the previous row', label: 'Tab S-Tab'
            on ['t'], :track, 1, help: 'the next track', label: 't T'
            on ['T'], :track, -1, help: 'the previous track', label: 't T'
            on ['v'], :voice, 1, help: "a kit's next voice", label: 'v V'
            on ['V'], :voice, -1, help: "a kit's previous voice", label: 'v V'
            on ['P'], :view, help: 'the front panel or the sections', label: 'P F'
            on ['F'], :fixed, help: "a preset's numbers as panel cells, or not", label: 'P F'
            on ['p'], :plumbing, help: 'every node as chips, the hidden plumbing too (again: back)', label: 'p'
            on ['b'], :ab, help: 'A/B: the reference or the patch (ab)', label: 'b B'
            on ['B'], :before, help: 'the version before its last line, or after (compare :x, :before)', label: 'b B'
            # (hand-tune-3: the tuner's step 3 keys, named by the tune strip)
            on ['R'], :refine, help: 'refine against the reference (again: stop; then A/B it)', label: 'R A C'
            on ['A'], :apply, help: "apply refine's proposal (one undo step)", label: 'R A C'
            on ['C'], :refine_clear, help: "clear refine's proposal (refine.off)", label: 'R A C'
            on ['S'], :save_fit, help: "save the knobs into the fit's file (save_fit)", label: 'S Y'
            on ['Y'], :fit_saves, help: "the fit's saves (fit_saves; restore_fit)", label: 'S Y'
            on ['E'], :retune, help: "reload the fit's edited file (retune; not a save)", label: 'E G'
            on ['G'], :generator, help: 'another clip or generator: bg :kick, ... (its reference follows)', label: 'E G'
            on ['#'], :note, help: 'a note about what you hear (ui.note)'
            on ['w'], :tuner_back, help: 'the tuner: back to the synths, the references', label: 'w W'
            on ['W'], :tuner_restart, help: 'the tuner: back to the synths, the references', label: 'w W'
          end

          keys do
            group 'Inspector'
            doc 'Enter', 'turn the track\'s knobs, pick sections and rows (Esc back to NAV)'
          end

          # Params a section row leaves out (note plumbing: they come from
          # the notes, nothing to turn) when no number is set.
          NOTE_PARAMS = Inspect::NOTE_PARAMS

          # Short names for row summaries and panel cells.
          SHORTS = { resonance: 'reso', attack: 'A', decay: 'D', sustain: 'S', release: 'R', quality: 'q', cutoff: 'cut', frequency: 'freq' }.freeze

          def priority = :live

          def initialize = super(:inspector, rate: 15, height: 14, width: 52, needs: [:inspect], title: 'sound', min_height: 4,
                                             description: 'a track\'s voice in sections (SOURCE FILTER AMP MOD FX) with its knobs and params to turn, or as a front panel')

          # The view shown: :plumbing (p), else state[:view] (P flips), else
          # by the screen's size (the maintainer, 2026-10-29: the panel at
          # 80x24, sections from 120x40 up).
          def view(state, info = state[:snap]&.inspector)
            return :plumbing if state[:plumbing] || (info && !info.sections?)
            state[:view] || (state[:level] == :compact ? :panel : :sections)
          end

          # What Enter does now, for the status line (the design's rule:
          # name Enter's action before it is pressed).
          def enter_hint(state)
            # (kept while the info, view, pick, and knob list stay: the
            # status line asks every frame; ui-perf-2 round 3)
            s = state[:snap]
            info = s&.inspector
            return enter_hint_of(state) unless info
            v = view(state, info)
            m = state[:enter_hint]
            return m[5] if m && m[0].equal?(info) && m[1] == v && m[2] == state[:fixed] && m[3] == state[:pick] && (m[4].equal?(s.knobs) || same_knob_names?(m[4], s.knobs))
            h = enter_hint_of(state)
            h = -h if h # (frozen: kept)
            state[:enter_hint] = [info, v, state[:fixed], state[:pick], s.knobs, h].freeze
            h
          end

          # True when KnobValue lists +a+ and +b+ name the same knobs in the
          # same order (the hint reads which knobs exist, not their values:
          # a turning knob keeps it).
          def same_knob_names?(a, b)
            return false unless a.length == b.length
            i = 0
            while i < a.length
              return false unless a[i].name.equal?(b[i].name)
              i += 1
            end
            true
          end

          # (#enter_hint's text)
          def enter_hint_of(state)
            if (pp = picked_param(state)) && !knob_of(state, pp)
              b = pp[2]
              return nil unless b
              return "#{pp[0]}: #{b.reason}" unless b.line
              track = state[:snap]&.inspector&.track
              return "make #{pp[0]} knob #{b.knob.inspect}: rebuilds #{track} at its launch point (notes play on; delays and reverbs start fresh; Left/Right bind it now and turn)"
            end
            cell = picked(state)
            return nil unless cell
            info = state[:snap]&.inspector
            if info&.build_knobs&.include?(cell[0])
              return "type #{cell[0]}'s value: read when #{info.track} builds, so each turn rebuilds it at its launch point"
            end
            "type #{cell[0]}'s value"
          end

          # A turn key on a literal param binds it (#literal_turn); knobs
          # turn as in KnobTurns (a build knob, read while the track builds:
          # the init voice's sync, one `turn` line a step, each rebuilding
          # the track, never a held sweep).
          # / : a find the inspector and a control surface share
          # (Inspect.filter; surface.only): each letter narrows, Enter keeps
          # it, Esc clears it (the line starts empty).
          def key_only(state)
            PaneKeys::Ask['only: ', '', :only_kept, changed: :only_typed]
          end

          # Each edit of the find line: the text as a case-insensitive
          # Regexp of itself (no parsing: what is typed is matched as is).
          def key_only_typed(state, text)
            Inspect.filter = text.to_s.empty? ? nil : Regexp.new(Regexp.escape(text.to_s), Regexp::IGNORECASE)
            nil
          end

          def key_only_kept(state, text)
            key_only_typed(state, text)
            f = Inspect.filter
            f ? "#{Inspect::Filter.describe(f)} (here and on a control surface's DESIGN pages; / then Esc clears)" : 'every setting again'
          end

          def key_turn(state, step)
            return literal_turn(state, step) || base_note(state) || super if picked(state).nil?
            super
          end

          # What a key says on a picked param that something moves and no one
          # knob starts (#base_text), else nil.
          def base_note(state)
            name, _, _, row = picked_param(state)
            text = name && base_text(state[:snap].inspector.nodes[row], name)
            "#{name}#{text.sub(';', ':')}" unless text.to_s.empty?
          end

          # The inspected track's build knobs (InspectInfo#build_knobs: also
          # those its graph reads that no build noted yet), else the set's.
          def build_knob?(state, kn) = state[:snap]&.inspector&.build_knobs&.include?(kn) == true || super

          # A turn key on a literal param that can be bound (sound-design-2,
          # the envelope editor: an envelope's point, a segment list's time
          # or level, a chained `.curve(release: 30)`): the first press binds
          # it now (`bind ..., on: :now`: the patch rebuilds on the next
          # buffer, its running state carried, so notes play on) and turns
          # the new knob one step; later presses turn that knob (`turn`
          # lines) until the inspector shows it.  Nil for other params.
          def literal_turn(state, step)
            pp = picked_param(state) or return nil
            name, v, b = pp
            return nil unless b&.line && v.value.is_a?(Numeric)
            kn = b.knob
            bound = (state[:bound] ||= {})
            if (spec = bound[kn])
              last, = state[:pending]&.[](kn)
              to = KnobTurns.turned(spec, last || spec.default, step)
              return set(state, kn, to, spec)
            end
            # (the Bind's ranged default is the knob bind makes: a tempo
            # length's is in whole notes over the musical lengths, where the
            # shown value is seconds; take-friction-3)
            default = b.default || Param.for_value(name, v.value)
            spec = GraphNode::Knob::Spec.new(name: kn, default: default)
            bound[kn] = spec
            to = KnobTurns.turned(spec, Param.magnitude(default.default).to_f, step)
            (state[:pending] ||= {})[kn] = [to, self.class.clock.call]
            PaneKeys::Run["#{b.line}, on: :now; turn #{kn.inspect}, #{KnobTurns.value_text(spec, to)}", "#{name} -> knob #{kn}"]
          end

          def draw_body(c, s, state)
            state[:snap] = s
            c = turn_line_canvas(c, state)
            info = s&.inspector
            if info.nil? || info.track.nil?
              c.puts ['nothing to inspect ', :dim], ['(play a track: bg :bass, clip)', :dim]
              return
            end
            # (by name, kept while the snapshot's knob list is the same)
            knobs = state[:knobs_by_name] if state[:knobs_of].equal?(s.knobs)
            unless knobs
              # (no pair Array per knob: a snapshot holds every track's
              # inner numbers too since live knobs M3b, and a moving knob
              # makes a new list every frame)
              knobs = {}
              s.knobs.each { |k| knobs[k.name] = k }
              state[:knobs_by_name] = knobs
              state[:knobs_of] = s.knobs
            end
            list = pick_list(state, info)
            # (nothing picked yet: the panel starts on the picked row's first cell)
            state[:pick] ||= list.index { |e| e[0] == :param && e[3] == info.node } if view(state, info) == :panel
            pick =
              if list.empty? then nil
              elsif view(state, info) == :sections then stop_index(state, info, list)
              else state[:pick] = state[:pick].to_i.clamp(0, list.length - 1)
              end
            case view(state, info)
            when :plumbing then draw_plumbing(c, info, knobs, list, pick, state)
            when :panel then draw_panel(c, info, knobs, list, pick, state)
            else draw_sections(c, info, knobs, list, pick, state)
            end
          end

          # The section keys ("s f a o x") and the views' header hints.
          SECTION_KEY_LIST = Inspect::SECTIONS.filter_map { |sec| Inspect::SECTION_KEYS[sec] }.join(' ').freeze
          SECTIONS_HINT = "#{SECTION_KEY_LIST}  n N rows  P panel".freeze
          PANEL_HINT = "#{SECTION_KEY_LIST}  P sections".freeze
          PANEL_HINT_HIDE = "#{PANEL_HINT}  F hide numbers".freeze
          PANEL_HINT_SHOW = "#{PANEL_HINT}  F show numbers".freeze

          # The track line: name, which of the tracks, and the keys.
          def draw_header(c, info, state, hint)
            # (its texts kept while the info, mode, and hint stay: drawn
            # every frame; ui-perf-2 round 3)
            mode = !!state[:mode]
            hd = state[:header]
            only = Inspect::Filter.describe(Inspect.filter)
            unless hd && hd[0].equal?(info) && hd[1] == mode && hd[2] == hint && hd[7] == only
              idx = info.tracks.index(info.track)
              name = info.document || info.instrument # (a preset's document, else a library instrument's name: acid)
              # (a track that isn't playing shows what it will play)
              hd = state[:header] = [info, mode, -hint, info.track.to_s.freeze, (name ? "  #{name}" : '').freeze,
                                     "  #{idx ? idx + 1 : '?'}/#{info.tracks.length}#{'  not playing' if info.idle}".freeze, (mode ? "  #{hint}" : '').freeze,
                                     only, (only ? "  #{only}" : '').freeze].freeze
            end
            x = c.text(0, 0, hd[3], :name)
            x = c.text(x, 0, hd[4], :text)
            x = c.text(x, 0, hd[5], :dim)
            x = c.text(x, 0, hd[8], :key) unless hd[8].empty?
            c.text_fit(x, 0, hd[6], [c.w - x, 0].max, :dim)
            y = 1
            if (flip = Session.existing&.version_shown(info.track))
              # (which of two versions is heard, and what differs)
              c.text_fit(0, y, flip.to_s, c.w, flip.side == :before ? :key : :text)
              y += 1
            end
            if info.error
              c.text_fit(0, y, info.error, c.w, :warn)
              y += 1
            end
            if info.voices.length > 1
              # A kit: one voice at a time (v V), its sections below
              x = c.text(0, y, 'voice ', :dim)
              info.voices.each do |v|
                break if x >= c.w
                sel = v == info.voice
                x = c.run(x, y, " #{v} ", sel ? :key : :name, reverse: sel)
              end
              c.text_fit(x, y, '  v V', [c.w - x, 0].max, :dim)
              y += 1
              # (the voice's knob values: the kit's per-voice settings,
              # `tr909(clip, kick: { decay: 0.4 })`)
              if (vk = info.voice_knobs[info.voice]) && !vk.empty? && y < c.h - 2
                text = vk.map { |k, v| "#{k} #{v.is_a?(Float) ? Panes.fmt(v) : v}" }.join('  ')
                c.text_fit(1, y, "#{info.voice}: #{text}", c.w - 1, :dim)
                y += 1
              end
            end
            y
          end

          # Knob rows (name, meter on the knob's curve, value, range) for
          # +names+ from row +y+; +first+ the pick index of the first.
          def draw_knob_rows(c, y, names, knobs, pick, state, first = 0, bottom: c.h - 1)
            # (texts kept per knob in the pane's state, the value's rebuilt
            # when it changes: drawn every frame; ui-perf-2 round 3)
            memo = (state[:knob_rows] ||= {})
            i = 0
            while i < names.length
              kn = names[i]
              break if y >= bottom && i > 0
              k = knobs[kn]
              value, turning = shown_value(state, kn, k)
              spec = k&.spec
              sel = state[:mode] && first + i == pick
              km = (memo[kn] ||= Array.new(5))
              x = c.run(0, y, (km[0] ||= " #{c.fit(kn.to_s, 9).ljust(9)}".freeze), sel ? :key : :name, reverse: sel)
              unless spec
                c.text(x + 1, y, '(not in the session yet)', :dim)
                y += 1
                i += 1
                next
              end
              unless km[4] && km[2].equal?(spec)
                km[2] = spec
                km[4] = " #{Panes.fmt(spec.range.begin)}..#{Panes.fmt(spec.range.end)}#{spec.curve == :exp ? ' exp' : ''}".freeze
              end
              range = c.w < 40 ? '' : km[4]
              # (the bar to the range, at most 40 cells, the value over its
              # end: its width never moves; ui-friction-7)
              x = Panes.knob_meter(c, x + 1, y, (c.w - x - range.length - 2).clamp(3, 40), spec, value,
                                   role: turning ? :queued : :text, over: turning ? :queued : :key)
              c.text_fit(x, y, range, [c.w - x, 0].max, :dim)
              y += 1
              i += 1
            end
            y
          end

          # The sections view: SOURCE FILTER AMP MOD FX with their rows, the
          # picked row open (every row open when they all fit; sections
          # other than the picked one on one line each when short of
          # room).
          def draw_sections(c, info, knobs, list, pick, state)
            y = draw_header(c, info, state, SECTIONS_HINT)
            y = draw_chain(c, info, y) if c.h >= 14
            loose = info.loose
            y = draw_knob_rows(c, y, loose, knobs, pick, state, 0, bottom: c.h - 3) unless loose.empty?

            # (the open row is the picked stop's: before the next poll
            # brings its info, the shown node is still the last one)
            stop = pick && list[pick]
            sel = stop&.[](3) || info.node
            cur = sel && info.nodes[sel]&.section
            secs, srows, open, collapsed, foot = section_plan(info, sel, cur, c.h - y, state)
            # (the picked param's place in its row, or nil: a knob, or the
            # row itself when it has no params)
            psel = stop && stop[0] == :param ? shown_params(info.nodes[sel]).index { |name, _| name == stop[1] } : nil
            row_picked = stop && stop[0] == :row

            secs.each do |sec|
              break if y >= c.h - foot
              list = srows[sec]
              title = Inspect::SECTION_TITLES[sec]
              key = Inspect::SECTION_KEYS[sec]
              next if collapsed[sec] == :omit
              if collapsed[sec]
                x = heading(c, y, sec, title, key, false, state, chip: chip_width(state))
                c.text_fit(x + 1, y, collapsed_titles(info, sec, list), [c.w - x - 1, 0].max, :text)
                y += 1
                next
              end
              heading(c, y, sec, title, key, sec == cur, state)
              y += 1
              # (the picked section's rows scroll to keep the picked row and
              # its params on screen)
              if sel && list.include?(sel)
                before = list.index(sel)
                fit = c.h - foot - y - shown_params(info.nodes[sel]).length - 1
                list = list.drop(before - [fit, 0].max) if before > fit
              end
              list.each do |i|
                break if y >= c.h - foot
                n = info.nodes[i]
                on = i == sel
                x = c.run(0, y, on ? '▸' : ' ', :key)
                x = c.run_pad(x, y, row_title(n), 14, on && psel.nil? ? :key : :name, reverse: on && state[:mode] && row_picked)
                c.text_fit(x + 1, y, row_tail(n, knobs), [c.w - x - 1, 0].max, :dim)
                y += 1
                next unless on || open == :all
                # (a picked param below the pane's bottom: the row's params
                # scroll so it shows)
                skip = on && psel ? [psel - (c.h - foot - y) + 1, 0].max : 0
                # (a while loop: each_with_index makes an imemo a call)
                ps = shown_params(n)
                pi = skip
                while pi < ps.length
                  break if y >= c.h - foot
                  name, v = ps[pi]
                  y = draw_param(c, y, info, n, name, v, knobs, state, sel: on && state[:mode] && pi == psel)
                  pi += 1
                end
              end
            end
            c.text_fit(0, c.h - 1, 'plumbing hidden (p shows it)', c.w, :dim) if foot == 1 # (no count: 1708 read as noise)
          end

          # A collapsed section's row titles ("saw ×6 · sub"), kept per info
          # and section (drawn every frame).
          def collapsed_titles(info, sec, list)
            per = COLLAPSED[info] ||= {}
            hit = per[sec]
            return hit[1] if hit && hit[0].equal?(list)
            text = list.map { |i| row_title(info.nodes[i]) }.join(' · ').freeze
            per[sec] = [list, text].freeze
            text
          end

          # #collapsed_titles by info (weak, by identity).
          COLLAPSED = ObjectSpace::WeakMap.new

          # The sections view's plan for +info+ with row +sel+ (in section
          # +cur+) open and +left+ rows below the header: [sections, rows by
          # section, :all or :picked open, collapsed sections, footer rows],
          # kept in +state+ while those stay the same (drawn every frame).
          def section_plan(info, sel, cur, left, state)
            p = state[:section_plan]
            return p[5] if p && p[0].equal?(info) && p[1] == sel && p[2] == left
            rows = info.shown
            secs = Inspect::SECTIONS.select { |sec| rows.any? { |i| info.nodes[i].section == sec } }
            hidden = info.hidden.values.sum
            foot = hidden > 0 && left > secs.length + 3 ? 1 : 0
            room = left - foot
            params = ->(i) { shown_params(info.nodes[i]).length }
            # (every row open when all fit; else the picked row open, and
            # sections collapsed to one line each, farthest from the
            # picked one first, until the rest fit)
            srows = secs.to_h { |sec| [sec, info.section_rows(sec, rows)] }
            all_open = secs.sum { |sec| 1 + srows[sec].sum { |i| 1 + params.(i) } }
            open = all_open <= room ? :all : :picked
            need = ->(sec) { 1 + srows[sec].length + (srows[sec].include?(sel) ? params.(sel) : 0) }
            collapsed = {}
            if open == :picked
              total = secs.sum { |sec| need.(sec) }
              ci = secs.index(cur) || 0
              far = secs.each_with_index.sort_by { |sec, i| [-(i - ci).abs, -need.(sec)] }.map(&:first) - [cur]
              far.each do |sec|
                break if total <= room
                collapsed[sec] = true
                total -= need.(sec) - 1
              end
              # (still too tall: the farthest collapsed lines go too)
              far.each do |sec|
                break if total <= room
                collapsed[sec] = :omit
                total -= 1
              end
            end
            plan = [secs, srows, open, collapsed, foot].freeze
            state[:section_plan] = [info, sel, left, nil, nil, plan]
            plan
          end

          # Section heading roles (the theme's section colors).
          SECTION_ROLES = { source: :band_source, filter: :band_filter, amp: :band_amp, mod: :band_mod, fx: :band_fx, track_fx: :band_fx }.freeze

          # A section heading (inspector-headers-1, the maintainer's
          # 2026-11-02 note: "I'd like the inspector to use foreground
          # colors and lines rather than background colors for headers";
          # ux-notes-2 made them background bands): the title in the
          # section's color, the picked section bold and marked ▸, its jump
          # key only while the inspector's keys are live (its mode: outside
          # it, s is NAV's split; ux-notes-2's "Keys only when focused"),
          # then a rule in the section's color to the row's end.  Given a
          # +chip+ width (a collapsed line's title), no rule: the title
          # padded to it.  Returns the column after it.
          def heading(c, y, sec, title, key, cur, state, chip: nil)
            role = SECTION_ROLES[sec] || :band_knobs
            # (its text kept per section while what decides it stays: drawn
            # every frame)
            heads = (state[:headings] ||= {})
            h = heads[sec]
            mode = !!state[:mode]
            unless h && h[0] == cur && h[1] == mode && h[2] == c.w && h[3] == chip && h[4].equal?(title) && h[5].equal?(key)
              k = mode && key && !key.empty? ? "  #{key}" : ''
              text = "#{cur ? '▸' : ' '}#{title}#{k}"
              chipped = chip ? c.pad("#{text} ", [chip, text.length + 1].max.clamp(0, c.w)) : nil
              rule = chip ? nil : " #{c.glyph(:hrule) * [c.w - text.length - 2, 0].max}"
              h = heads[sec] = [cur, mode, c.w, chip, title, key, text.freeze, chipped.freeze, rule.freeze]
            end
            return c.text(0, y, h[7], role, bold: cur) if chip
            x = c.text(0, y, h[6], role, bold: cur)
            c.text(x, y, h[8], role)
          end

          # A collapsed line's title chip width (a section title, its key
          # while the keys are live).
          def chip_width(state) = state[:mode] ? 12 : 9

          # The one-line signal chain over the sections (the spike's strip:
          # `notes → saw ×6 → lp4 → softclip → amp → highpass ×2 → out`):
          # the audio path's rows in section order, the amp where an amp
          # envelope is, the picked row bright.  Returns the next row.
          def draw_chain(c, info, y)
            blocks = chain_blocks(info)
            return y if blocks.length < 2
            x = c.text(0, y, 'notes', :dim)
            prev = nil
            blocks.each do |b, j, sec|
              # (sources side by side are layers: +, not a chain)
              x = c.text(x, y, prev == :source && sec == :source ? ' + ' : CHAIN_ARROWS[c.glyph(:arrow)], :dim)
              x = c.text(x, y, b == :amp ? 'amp' : b, j && j == info.node ? :key : :name)
              prev = sec
              break if x >= c.w
            end
            c.text(x, y, CHAIN_OUT[c.glyph(:arrow)], :dim) if x < c.w
            y + 1
          end

          # " → " and " → out" by arrow glyph (made once each).
          CHAIN_ARROWS = Hash.new { |h, g| h[g] = " #{g} ".freeze }
          CHAIN_OUT = Hash.new { |h, g| h[g] = " #{g} out".freeze }

          # Rows the chain leaves out by what they are.
          CHAIN_SKIP = ['pitch', 'FM operator'].freeze

          # The chain's blocks for InspectInfo +info+: [title or :amp, row,
          # section], kept per info (by identity: a poll's info is new when
          # anything in it changed).
          def chain_blocks(info)
            hit = CHAINS[info]
            return hit if hit
            rows = info.shown.sort_by { |j| [Inspect::SECTIONS.index(info.nodes[j].section) || 99, j] }
            blocks = []
            amp = false
            rows.each do |j|
              n = info.nodes[j]
              next if n.section == :mod || n.label == 'unison' || CHAIN_SKIP.include?(n.what)
              if n.what.to_s.end_with?(' env') || n.what == 'bursts'
                amp ||= n.what == 'amp env'
                next
              end
              blocks << [:amp, nil, nil] if n.section == :fx && amp && blocks.none? { |b, _, _| b == :amp }
              blocks << [row_title(n), j, n.section]
            end
            blocks << [:amp, nil, nil] if amp && blocks.none? { |b, _, _| b == :amp }
            CHAINS[info] = blocks.freeze
          end

          # #chain_blocks by info (weak, by identity).
          CHAINS = ObjectSpace::WeakMap.new

          # A row's title: its DSL words and copies ("saw ×6", "lp4").
          def row_title(n)
            hit = TITLES[n]
            return hit if hit
            label = n.label == 'env' && n.what&.end_with?(' env') ? n.what : n.label
            TITLES[n] = "#{label}#{n.count > 1 ? " ×#{n.count}" : ''}".freeze
          end

          # #row_title by row (weak, by identity; drawn every frame).
          TITLES = ObjectSpace::WeakMap.new

          # A row's dim tail: its role, where it goes, its first settings.
          def row_tail(n, knobs)
            # (kept per row with the values of the knobs it shows: drawn
            # every frame, rebuilt when a knob it shows turns)
            hit = TAILS[n]
            return hit[1] if hit && tail_knobs_same?(hit[0], n, knobs)
            text = build_row_tail(n, knobs)
            TAILS[n] = [tail_knobs(n, knobs), text].freeze
            text
          end

          # #row_tail by row (weak, by identity).
          TAILS = ObjectSpace::WeakMap.new

          # The values of the knobs row +n+'s shown params read (an Array).
          def tail_knobs(n, knobs)
            shown_params(n).filter_map { |name, _| (kn = n.turned_by(name)) && knobs[kn]&.value }.freeze
          end

          # True when the knobs row +n+'s params read have +vals+ (no objects
          # made).
          def tail_knobs_same?(vals, n, knobs)
            i = 0
            shown_params(n).each do |name, _|
              kn = n.turned_by(name) or next
              v = knobs[kn]&.value
              next if v.nil?
              return false unless i < vals.length && vals[i] == v
              i += 1
            end
            i == vals.length
          end

          # (#row_tail's text)
          def build_row_tail(n, knobs)
            bits = []
            bits << n.what if n.what && !%w[drive lfo pitch].include?(n.what) && n.what != n.label && !(n.label == 'env' && n.what.end_with?(' env'))
            bits << "→ #{n.dest.join(', ')}" unless n.dest.empty?
            bits << 'stereo' if n.channels > 1
            sum = shown_params(n).filter_map { |name, v|
              kn = n.turned_by(name)
              # (a knob setting it through arithmetic: named, not its number
              # in this param's unit; tuner-fixes-1)
              next "#{SHORTS[name] || name} ← #{Session::Name[kn].leaf}" if kn && v.label != kn && n.param_knobs.key?(name)
              based = kn && !n.knob_of(name)
              unit = (v.unit.nil? || based) && kn && knobs[kn]&.spec ? Panes.unit_of(knobs[kn].spec, name) : v.unit
              t = value_text(v, param_value(n, name, v, knobs), unit: unit)
              # (a knob's param by the knob's name, as its knob row says it:
              # "resonance", not "reso"; the review's minor items)
              t && "#{kn ? Session::Name[kn].leaf : SHORTS[name] || name} #{t}"
            }.first(4)
            (bits + sum).join('  ')
          end

          # A param's value now: its knob's (turned values follow), else
          # the snapshot's.
          def param_value(n, name, v, knobs)
            kn = n.turned_by(name)
            kn && knobs[kn] ? knobs[kn].value : v.value
          end

          # +value+ (of ParamValue +v+) as text with its +unit+ (v's by
          # default; seconds as ms below 1 s), or nil.
          def value_text(v, value = v.value, unit: v.unit)
            Panes.with_unit(value, unit)
          end

          # A knob's value +value+ as param row +v+ (named +name+) shows it
          # (see #draw_param): in the param's unit when the knob sets it
          # directly (+direct+), else in the knob's (Knob::Spec +spec+).
          def param_value_text(v, value, spec, name, direct)
            ((direct ? value_text(v, value, unit: v.unit || Panes.unit_of(spec, name)) : value_text(v, value, unit: spec.unit)) ||
             Panes.fmt(value)).freeze
          end

          # What a row says while a held key has its knob at an end.
          END_TAIL = '  the end of its range'

          # The column of row +n+'s param +name+ on its section's pages ("5",
          # "2.5" on the second), as the faders and sliders have it; '' for
          # one that is on none.
          def column_tag(n, name)
            at = n.columns[name] || base_column(n, name) or return ''
            COLUMN_TAGS[at] ||= (at[0] == 1 ? at[1].to_s : at.join('.')).freeze
          end

          COLUMN_TAGS = {}

          # The column of the knob that sets +name+'s base, where the pages have
          # it under the knob's own name (`tone` for a lowpass's cutoff).
          def base_column(n, name)
            return if n.bases.empty? || (kn = n.turned_by(name)).nil? || n.knob_of(name)

            n.columns.each { |x, at| return at if n.params.values[x]&.label == kn }
            nil
          end

          # One param row: its column (#column_tag), name, a meter for a
          # knob, the value, what else moves it (a knob's name dim).
          # Returns the next row.
          def draw_param(c, y, info, n, name, v, knobs, state, sel:, indent: 4)
            tag = column_tag(n, name)
            c.text(indent - 1 - tag.length, y, tag, :dim) unless tag.empty?
            x = c.run_pad(indent, y, name.is_a?(Symbol) ? name.name : name.to_s, 10, sel ? :key : :name, reverse: sel)
            kn = n.turned_by(name)
            k = kn && knobs[kn]
            mods = modulators(info, n, name)
            masked = n.masked[name]
            # (the row's texts kept per row and param, by identity: a poll's
            # rows are new objects; values rebuilt when they change; drawn
            # every frame; ui-perf-2 round 3)
            pm = ((PARAM_TEXTS[n] ||= {})[name] ||= Array.new(14))
            if k&.spec
              value, turning = shown_value(state, kn, k)
              # (a knob that sets the param through arithmetic, a click's
              # tone into its lowpass's cutoff: its own value and unit, not
              # the param's; tuner-fixes-1, the maintainer's "What is this
              # 0.4Hz filter doing?")
              direct = v.label == kn || !(n.param_knobs.key?(name) || n.bases.key?(name))
              unless pm[3] && pm[0].eql?(value) && pm[1] == direct && pm[2].equal?(k.spec)
                # (the value column's width: as wide as the range's ends
                # print, growing to the widest value shown since, so the
                # meter keeps its width while the knob turns; ux-friction-6)
                pm[13] = nil unless pm[1] == direct && pm[2].equal?(k.spec)
                pm[0] = value
                pm[1] = direct
                pm[2] = k.spec
                pm[3] = param_value_text(v, value, k.spec, name, direct)
                pm[13] ||= MB::M.max(param_value_text(v, k.spec.range.begin, k.spec, name, direct).length, param_value_text(v, k.spec.range.end, k.spec, name, direct).length)
                pm[13] = pm[3].length if pm[3].length > pm[13]
              end
              vtext = pm[3]
              vw = pm[13]
              more = (pm[4] ||= (mods.empty? ? '' : "← #{mods.join(', ')}").freeze)
              mw = (c.w - x - vw - more.length - (kn.is_a?(Symbol) ? kn.length : kn.to_s.length) - 6).clamp(3, 16)
              x = c.meter(k.spec.position(value.to_f).to_f, width: mw, x: x + 1, y: y, role: :key)
              c.text(x + 1, y, vtext, turning ? :queued : (masked ? :dim : :text))
              x += 1 + vw
              x = c.text(x + 1, y, more, :dim) unless more.empty?
              tail =
                if turning && k.spec.end?(value) then END_TAIL
                elsif masked then sel ? (pm[5] ||= "  #{masked}".freeze) : NOT_HEARD_TAIL
                elsif direct then (pm[6] ||= "  #{kn}".freeze)
                else (pm[7] ||= "  #{n.knob_of(name) ? 'via' : 'base'} #{kn}".freeze)
                end
              c.text_fit(x, y, tail, [c.w - x, 0].max, :dim)
            elsif !v.value.nil?
              x = c.text(x + 1, y, (pm[8] ||= (value_text(v) || v.value.to_s).freeze), masked ? :dim : :text)
              hint = sel ? pm[9] : pm[10]
              unless hint
                hint = sel && (b = n.binds[name]) ? (b.line ? "  Enter: knob #{b.knob.inspect}" : "  #{b.reason}") : (v.detail == Inspect::LITERAL ? '  ·' : '')
                # (a turn this voice and clip can't make heard, with why when
                # picked: Inspect.masked_of; inspector-nav-1)
                hint = sel ? "  #{masked}" : '  · not heard here' if masked
                hint = -hint
                sel ? (pm[9] = hint) : (pm[10] = hint)
              end
              c.text_fit(x, y, hint, [c.w - x, 0].max, :dim)
            else
              # (the knobs that set a modulated param's base: the maintainer's
              # "It says cutoff comes from mod env but mod env does not have a
              # cutoff control; it should say where to adjust the base
              # frequency"; tuner-fixes-1)
              unless pm[11] && pm[12] == c.glyph_set
                base = base_text(n, name)
                pm[11] = (mods.empty? ? "#{c.glyph(:arrow)} #{v.label || v.detail}#{base}" : "← #{mods.join(', ')}#{base}").freeze
                pm[12] = c.glyph_set
              end
              c.text_fit(x + 1, y, pm[11], [c.w - x - 1, 0].max, :dim)
            end
            y + 1
          end

          # Why the keys turn nothing on a param something moves: no knob sets
          # where it starts, or several do.
          def base_text(n, name)
            bases = n.bases[name]
            return '' if bases.nil?

            words = ->(list) { list.map { |f| Session::Name[f].leaf }.join(', ') }
            return "; several set its base: #{words.(bases)}" unless bases.empty?

            "; no base to turn, only #{words.(n.param_feeds[name] || [])}"
          end

          # #draw_param's texts by row (weak, by identity): { param => [...] }.
          PARAM_TEXTS = ObjectSpace::WeakMap.new

          # A masked param's tail when not picked.
          NOT_HEARD_TAIL = '  not heard here'.freeze

          # The envelopes and modulators going to row +n+'s param +name+
          # ("lfo", "filter env"), from their rows' destinations.
          def modulators(info, n, name)
            # (kept per info and row by identity: drawn every frame)
            per = MODS[info] ||= {}.compare_by_identity
            row = per[n] ||= {}
            hit = row[name]
            return hit if hit
            row[name] = modulators_of(info, n, name).freeze
          end

          # #modulators by info (weak, by identity): { row => { param => list } }.
          MODS = ObjectSpace::WeakMap.new

          # (#modulators' list)
          def modulators_of(info, n, name)
            want = "#{n.label} #{name}"
            info.nodes.filter_map { |m|
              next if m.section == :plumbing || m.equal?(n) || (n.voice && m.voice && m.voice != n.voice)
              row_title(m) if m.dest.include?(want)
            }.uniq
          end

          # The params a row shows: note plumbing left out (see NOTE_PARAMS).
          # Kept per row (NodeInfo, by identity; a new snapshot's rows are
          # new objects): drawing reads it several times a frame
          # (sd-ux-fixes-1).
          def shown_params(n)
            if (f = Inspect.filter)
              # (the shared filter: / here, `surface.only`; never kept)
              return shown_unfiltered(n).select { |name, _| Inspect.param_matches?(n, name, f) || (b = n.bases[name]&.first) && Inspect::Filter.match?(f, label: name.to_s, name: b) }.freeze
            end

            shown_unfiltered(n)
          end

          def shown_unfiltered(n)
            hit = SHOWN[n]
            return hit if hit
            vals = n.params.values.to_a
            vals = vals.reject { |name, v| v.value.nil? && NOTE_PARAMS.include?(name) } if n.section
            # (a knob that sets the base of a param here is that param's row:
            # one place to look and to turn it; `cutoff ← acid_env` with
            # `bell/cutoff` a row below was his "still bugs me", 2026-12-26)
            based = n.bases.each_key.filter_map { |name| n.turned_by(name) if vals.any? { |x, _| x == name } }
            vals = vals.reject { |name, v| v.detail == Inspect::KNOB && based.include?(v.label) } unless based.empty?
            # (an oscillator's start phase last: rarely what you came for,
            # and bound it rebuilds the track on every press; the review's
            # #22, where it was the first SOURCE stop)
            vals = vals.partition { |name, v| !(name == :phase && v.value.is_a?(Numeric)) }.flatten(1) if vals.any? { |name, _| name == :phase }
            # (as on a control surface: the slider's order is the inspector's;
            # live knobs M5)
            unless n.columns.empty?
              last = Inspect::Slots::NO_COLUMN
              vals = vals.each_with_index.sort_by { |(name, _), i| [n.columns[name] || base_column(n, name) || last, i] }.map(&:first)
            end
            SHOWN[n] = vals.freeze
          end

          # #shown_params by row (weak, by identity).
          SHOWN = ObjectSpace::WeakMap.new

          # Columns of a panel cell, at least.
          CELL = 24

          # The front panel (P; the default at 80x24): each section's knobs
          # and bindable literals as cells side by side (name, a meter for a
          # knob, dim dots for a literal, the value), like a synth's panel;
          # when the pane is too short for every section, the picked one is
          # open and the others are one line each.  Up/Down step the cells
          # (the row a cell belongs to becomes the picked row: its preview
          # follows), Left/Right turn, Enter types or binds.
          def draw_panel(c, info, knobs, list, pick, state)
            y = draw_header(c, info, state, info.document ? (state[:fixed] ? PANEL_HINT_HIDE : PANEL_HINT_SHOW) : PANEL_HINT)
            if list.empty?
              text = info.voices.length > 1 ? "no knobs: the voice's settings are above (a kit's knob Hash: #{info.voice}: { decay: 0.4 }); P the sections" : 'no knobs or literals to show (P: the sections, p: every node)'
              c.text_fit(0, y, text, c.w, :dim)
              return
            end
            groups = list.each_with_index.group_by { |e, _| cell_section(info, e) }
            order = [nil, *Inspect::SECTIONS].select { |sec| groups.key?(sec) }
            per = [c.w / CELL, 1].max
            cw = c.w / per
            room = c.h - y
            cur = pick && cell_section(info, list[pick])
            need = order.sum { |sec| 1 + (groups[sec].length + per - 1) / per }
            tight = need > room
            psel = state[:mode] ? pick : nil
            order.each do |sec|
              break if y >= c.h
              cells = groups[sec]
              title = sec ? Inspect::SECTION_TITLES[sec] : 'KNOBS'
              key = sec ? Inspect::SECTION_KEYS[sec] : ''
              names = cell_names(info, cells.map(&:first))
              if tight && sec != cur
                x = heading(c, y, sec, title, key, false, state, chip: chip_width(state))
                summary = cells.each_with_index.map { |(e, _), j| "#{names[j]} #{cell_value_text(info, e, knobs, state)}" }.join('  ')
                c.text_fit(x + 1, y, summary, [c.w - x - 1, 0].max, :dim)
                y += 1
                next
              end
              heading(c, y, sec, title, key, sec == cur, state)
              y += 1
              cells.each_slice(per).with_index do |slice, si|
                break if y >= c.h
                slice.each_with_index do |(e, idx), j|
                  draw_cell(c.sub(j * cw, y, cw - 1, 1), info, e, names[si * per + j], knobs, state, idx == psel)
                end
                y += 1
              end
            end
          end

          # The section a panel entry goes in (nil: a knob no row shows).
          def cell_section(info, e)
            e[0] == :knob ? nil : info.nodes[e[3]]&.section
          end

          # Cell names for +entries+ of one section: the param's short name,
          # with its row's title before it where two rows share it (an amp
          # env's and a layer env's attack).
          def cell_names(info, entries)
            base = entries.map { |e|
              kn = e[0] == :knob ? e[1] : info.nodes[e[3]].turned_by(e[1])
              # (a knob's cell is named after the knob: bass/glide is glide, not time)
              kn ? Session::Name[kn].leaf.to_s : (SHORTS[e[1]] || e[1]).to_s
            }
            dup = base.tally.select { |_, n| n > 1 }.keys
            entries.each_with_index.map { |e, i|
              next base[i] unless e[0] == :param
              tag = column_tag(info.nodes[e[3]], e[1])
              name = dup.include?(base[i]) ? "#{row_title(info.nodes[e[3]]).split(' ').first}.#{base[i]}" : base[i]
              tag.empty? ? name : "#{tag} #{name}"
            }
          end

          # A panel entry's value as text ("2400 Hz", "4ms").
          def cell_value_text(info, e, knobs, state)
            kn = e[0] == :knob ? e[1] : info.nodes[e[3]].turned_by(e[1])
            if kn && (k = knobs[kn])&.spec
              value, = shown_value(state, kn, k)
              v = e[0] == :param ? e[2] : GraphNode::Traversable::ParamValue.new(value: value, type: :control, unit: nil, range: nil, label: kn, detail: nil)
              return value_text(v, value, unit: v.unit || Panes.unit_of(k.spec, e[1])) || Panes.fmt(value)
            end
            e[0] == :param ? (value_text(e[2]) || '-') : '-'
          end

          # One panel cell on +c+ (a one-row canvas): name, a meter (a knob)
          # or dots (a literal), the value.
          def draw_cell(c, info, e, name, knobs, state, sel)
            x = c.run_pad(0, 0, name, 10, sel ? :key : :name, reverse: sel)
            kn = e[0] == :knob ? e[1] : info.nodes[e[3]].turned_by(e[1])
            vtext = cell_value_text(info, e, knobs, state)
            mw = (c.w - x - vtext.length - 2).clamp(2, 10)
            if kn && (k = knobs[kn])&.spec
              value, turning = shown_value(state, kn, k)
              x = c.meter(k.spec.position(value.to_f).to_f, width: mw, x: x + 1, y: 0, role: :key)
              c.text_fit(x + 1, 0, vtext, [c.w - x - 1, 0].max, turning ? :queued : :text)
            else
              x = c.text(x + 1, 0, '·' * mw, :dim)
              c.text_fit(x + 1, 0, vtext, [c.w - x - 1, 0].max, :dim)
            end
          end

          # The plumbing view (p): every knob the graph reads as knob rows,
          # every node as chips (plumbing too), the picked node's params.
          def draw_plumbing(c, info, knobs, list, pick, state)
            y = draw_header(c, info, state, 't: next track')
            if info.knobs.empty?
              # (bind, not a hand-written knob line; the review's #27)
              c.text_fit(0, y, "no knobs yet: Enter on a dim · binds a literal (bind #{info.track.inspect}, lp4: :cutoff)", c.w, :dim)
              y += 1
            end
            y = draw_knob_rows(c, y, info.knobs, knobs, pick, state)
            if pick && state[:mode] && y < c.h && pick < info.knobs.length && (desc = knobs[info.knobs[pick]]&.spec&.param&.description)
              c.text_fit(1, y, desc, c.w - 1, :dim)
              y += 1
            end
            draw_node(c, info, y + (y < c.h - 2 ? 1 : 0), state[:mode] && pick && pick >= info.knobs.length ? pick - info.knobs.length : nil) if y < c.h - 1
          end

          # The selected node (title row: label, copies, which of how many)
          # and its params below (param +psel+ picked: reversed, and a
          # literal's Enter action after it).
          def draw_node(c, info, y, psel = nil)
            n = info.selected
            unless n
              c.text(0, y, 'no nodes with params', :dim)
              return
            end
            # The nodes as a row of chips (the selected one reversed), then
            # the selected node's class and params
            x = c.text(0, y, 'nodes ', :dim)
            info.nodes.each_with_index do |m, i|
              chip = "#{m.label}#{m.count > 1 ? "×#{m.count}" : ''}"
              if x + chip.length + 1 > c.w
                y += 1
                x = 6
                break if y >= c.h - 1
              end
              x = c.run(x, y, chip, i == info.node ? :key : m.knobs.empty? ? :text : :name, reverse: i == info.node)
              x += 1
            end
            y += 1
            return if y >= c.h
            role = n.role && n.role != n.label ? "  #{n.role}" : ''
            x = c.line(y, [n.label, :key], ["#{role}#{n.count > 1 ? " ×#{n.count}" : ''}", :dim], ["  #{info.node + 1}/#{info.nodes.length}", :dim])
            c.text_fit(x, y, '  n N: other nodes', [c.w - x, 0].max, :dim)
            y += 1
            # (a picked param below the pane's last row scrolls the list)
            vals = n.params.values.to_a
            first = psel && psel >= c.h - y ? psel - (c.h - y) + 1 : 0
            vals.each_with_index do |(name, v), i|
              next if i < first
              break if y >= c.h
              sel = i == psel
              x = c.run_pad(1, y, name.to_s, 10, sel ? :key : :name, reverse: sel)
              text, role =
                if v.label.is_a?(Symbol) then ["#{c.glyph(:arrow)} knob #{v.label} #{Panes.fmt(v.value)}#{v.unit ? " #{v.unit}" : ''}", :key]
                elsif !v.value.nil? then ["#{Panes.fmt(v.value)}#{v.unit ? " #{v.unit}" : ''}", :text]
                else ["#{c.glyph(:arrow)} #{v.label || v.detail}", :dim]
                end
              x = c.text_fit(x + 1, y, text, [c.w - x - 1, 0].max, role)
              if sel && (b = n.binds[name])
                c.text_fit(x, y, b.line ? "  Enter: knob #{b.knob.inspect}" : "  #{b.reason}", [c.w - x, 0].max, :dim)
              end
              y += 1
            end
            c.text(1, y, '(no params of its own)', :dim) if n.params.values.empty? && y < c.h
          end

          # Up/Down (inspector-nav-1, the maintainer, 2026-11-02: "Arrow key
          # up/down navigation in the inspector is pretty flaky ... Doesn't
          # loop around from very top to very bottom"): one rule in every
          # view, the next (previous) stop of #pick_list in display order,
          # wrapping from the last to the first and back.  In the sections
          # view the stops are every drawn row's params (a row with none is
          # one stop of its own) after the loose knobs, so Down crosses
          # rows and sections (ux-notes-1's "glide time up to osc2"); the
          # stop is kept by name (#stop_key), not by an index into the
          # picked row's params, so presses before the next poll (4/s)
          # brings the new row's info keep counting from where they are.
          def key_pick(state, d)
            out = flush(state)
            info = state[:snap]&.inspector
            return out unless info
            list = pick_list(state, info)
            return out if list.empty?
            from = view(state, info) == :sections ? stop_index(state, info, list) : state[:pick].to_i.clamp(0, list.length - 1)
            i = (from + d) % list.length
            e = list[i]
            state[:pick] = i
            if view(state, info) == :sections
              state[:at] = stop_key(e)
              state[:at_track] = info.track
            end
            return out if view(state, info) == :plumbing
            # (the stop's row becomes the picked row, so the preview follows
            # and its literals' bind lines are ready; the picked param is
            # what the preview marks: an envelope's point)
            node = e[3] || Inspect.target&.[](:node) || info.node
            param = e[0] == :param ? e[1] : nil
            want = { track: info.track, node: node, voice: info.voice, param: param }.compact.freeze
            Inspect.target = want unless Inspect.target == want
            out
          end

          def key_ask(state)
            if (info = state[:snap]&.inspector) && view(state, info) == :sections
              list = pick_list(state, info)
              e = list.empty? ? nil : list[state[:pick].to_i.clamp(0, list.length - 1)]
              return "#{row_title(info.nodes[e[3]])}: no settings to turn" if e && e[0] == :row
            end
            if (pp = picked_param(state)) && !knob_of(state, pp)
              name, _v, b = pp
              return base_note(state) || "#{name}: driven by #{pp[1].detail || 'a node'}" unless b
              return "#{name}: #{b.reason}" unless b.line
              return [*flush(state), PaneKeys::Ask['', b.line, :bind]]
            end
            super
          end

          # The `bind` line #key_ask offered, as typed (Enter runs it).
          def key_bind(state, text)
            text = text.to_s.strip
            return 'nothing typed' if text.empty?
            PaneKeys::Run[text, "#{text}: the patch rebuilds at the track's launch point"]
          end

          # b: flips the inspected track's A/B (Reference: `ab :kick`, one
          # console line, in the take; its result, which one is heard now,
          # on the status line; without a reference, the error says how to
          # set one up).
          def key_ab(state)
            info = state[:snap]&.inspector
            track = info&.track or return 'nothing to inspect'
            [*flush(state), PaneKeys::Run["ab #{track.inspect}", "ab #{track}: the patch or its reference"]]
          end

          # B: flips the inspected track between its last line and the one before
          # (Session::Versions); the header says which one is heard.
          def key_before(state)
            track = state[:snap]&.inspector&.track or return 'nothing to inspect'
            [*flush(state), PaneKeys::Run["compare #{track.inspect}, :before", "compare #{track}: before or after"]]
          end

          # R: refine's next step for the inspected track (start a search
          # without waiting, stop one running, A/B a proposal).
          def key_refine(state)
            info = state[:snap]&.inspector
            track = info&.track or return 'nothing to inspect'
            s = Session.existing
            r = s && HandTune.refinements[s]
            r = nil unless r&.track == track
            code, note =
              if r && !r.done?
                ['refine.stop', "refine #{track}: stopping (the best so far stays)"]
              elsif r && r.state == :done && r.proposal && !r.proposal.empty?
                ['refine.ab', "refine #{track}: yours, the refined copy, the reference (R or b again)"]
              else
                ["refine #{track.inspect}, wait: false", "refine #{track}: searching from your knobs (R again: stop)"]
              end
            [*flush(state), PaneKeys::Run[code, note]]
          end

          # C: refine's proposal and A/B copy gone (refine.off).
          def key_refine_clear(state)
            track = state[:snap]&.inspector&.track or return 'nothing to inspect'
            s = Session.existing
            r = s && HandTune.refinements[s]
            return "refine #{track}: no proposal to clear" unless r && r.track == track
            [*flush(state), PaneKeys::Run['refine.off', "refine #{track}: proposal cleared (R searches again)"]]
          end

          # G: `bg :kick, L.gen.` on the console line, to finish with a
          # generator or a clip (Tab completes): the track plays it, and its
          # A/B reference follows (Reference.follow).
          def key_generator(state)
            track = state[:snap]&.inspector&.track or return 'nothing to inspect'
            PaneKeys::Paste["bg #{track.inspect}, L.gen.", "a generator (Tab completes) or a clip for #{track}; Enter plays it (the reference follows)"]
          end

          def key_apply(state)
            return 'nothing to inspect' unless state[:snap]&.inspector&.track
            [*flush(state), PaneKeys::Run['refine.apply', 'refine: the proposal applied (undo takes it back)']]
          end

          # S: the inspected track's knobs written into its fit's file
          # (save_fit; tuner-fixes-1: E, reload, looked like save, and his
          # tunings stayed only in the take).
          def key_save_fit(state)
            track = state[:snap]&.inspector&.track or return 'nothing to inspect'
            [*flush(state), PaneKeys::Run["save_fit #{track.inspect}", "save_fit #{track}: its knobs into its fit's file (the console says where)"]]
          end

          # Y: the fit's save history on the console (fit_saves).
          def key_fit_saves(state)
            track = state[:snap]&.inspector&.track or return 'nothing to inspect'
            [*flush(state), PaneKeys::Run["fit_saves #{track.inspect}", "fit_saves #{track}: its saves on the console (restore_fit #{track.inspect}, n)"]]
          end

          def key_retune(state)
            track = state[:snap]&.inspector&.track or return 'nothing to inspect'
            n = unsaved_count(track)
            more = n > 0 ? "; #{n} turn#{'s' unless n == 1} not saved (they carry; S saves)" : ''
            [*flush(state), PaneKeys::Run["retune #{track.inspect}", "retune #{track}: reloaded from its fit's file#{more}"]]
          end

          # How many of +track+'s knobs its fit's file doesn't hold
          # (HandTune.unsaved).
          def unsaved_count(track) = HandTune.unsaved_somewhere(track).length

          # #: a note, typed on a prompt line (key_noted runs ui.note).
          def key_note(_state) = PaneKeys::Ask['ui note: ', '', :noted]

          def key_noted(state, text)
            return 'no note saved' if text.to_s.strip.empty?
            [*flush(state), PaneKeys::Run["ui.note #{text.to_s.strip.inspect}", 'note saved (ui.notes lists them)']]
          end

          def key_tuner_back(state) = tuner_step(state, :back)
          def key_tuner_restart(state) = tuner_step(state, :restart)

          def key_learn(state)
            cell = picked(state) or return no_knob_note
            [*flush(state), PaneKeys::Run["learn #{cell[0].inspect}", "learn #{cell[0]}: move a panel control within #{Controls::Layer::LEARN_WAIT} s"]]
          end

          # The tuner a step back (+event+ :back or :restart), its screen
          # shown.
          #
          # With turns its fit's file doesn't hold, the first press says so
          # and a second leaves (no prompts: the key again is the answer).
          def tuner_step(state, event)
            w = HandTune::Wizard.current or return 'no tuner open (tuner, or NAV h)'
            return 'the tuner is at its lists already (NAV h)' unless w.state == :tuning || event == :restart
            track = w.tuned
            n = track ? HandTune.unsaved_somewhere(track, w.session).length : 0
            key = event == :back ? 'w' : 'W'
            if n > 0 && state[:leaving] != [event, track]
              state[:leaving] = [event, track]
              return "#{track}: #{n} turn#{'s' unless n == 1} not saved in its fit's file: S saves; #{key} again leaves without saving"
            end
            state[:leaving] = nil
            out = flush(state)
            w.public_send(event)
            TunerScreen.show(w)
            [*out, "tuner step #{w.step}"]
          end

          def key_track(state, d)
            info = state[:snap]&.inspector or return 'nothing to inspect'
            return 'no tracks playing' if info.tracks.empty?
            i = info.tracks.index(info.track) || 0
            t = info.tracks[(i + d) % info.tracks.length]
            state[:pick] = state[:at] = nil
            Inspect.target = { track: t, node: nil }.freeze
            [*flush(state), "inspecting #{t}"]
          end

          def key_node(state, d)
            info = state[:snap]&.inspector or return 'nothing to inspect'
            rows = view(state, info) == :plumbing ? info.nodes.each_index.to_a : section_rows(info)
            return 'no nodes' if rows.empty?
            at = rows.index(info.node)
            i = rows[at ? (at + d) % rows.length : (d > 0 ? 0 : -1)]
            pick_row(state, info, i)
          end

          # s f a o x: the first row of section +sec+, or (in it already)
          # its next row.
          def key_section(state, sec)
            info = state[:snap]&.inspector or return 'nothing to inspect'
            rows = info.section_rows(sec)
            return "no #{Inspect::SECTION_TITLES[sec]} rows in #{info.track}" if rows.empty?
            at = rows.index(info.node)
            state[:plumbing] = nil
            pick_row(state, info, at ? rows[(at + 1) % rows.length] : rows.first)
          end

          # v V: a kit's next/previous drum voice.
          def key_voice(state, d)
            info = state[:snap]&.inspector or return 'nothing to inspect'
            return "#{info.track} has no drum voices (a kit's voices appear once played)" if info.voices.length < 2
            v = info.voices[((info.voices.index(info.voice) || 0) + d) % info.voices.length]
            state[:pick] = state[:at] = nil
            Inspect.target = { track: info.track, node: nil, voice: v }.freeze
            [*flush(state), "voice #{v}"]
          end

          # P: the panel or the sections.
          def key_view(state)
            info = state[:snap]&.inspector
            now = view(state, info)
            state[:plumbing] = nil
            state[:view] = now == :panel ? :sections : :panel
            state[:pick] = state[:at] = nil
            "#{state[:view]} view (P flips)"
          end

          # F: a preset's numbers (its code's literals) as panel cells, or
          # not.  They bind like any track's literals (editability-1: Enter
          # or Left/Right makes one a knob; before, read-only cells, "fixed
          # in dnb_reese", while the sections view bound the same numbers);
          # hidden by default, since a preset's params are the track's
          # knobs already (the maintainer, 2026-10-30: "Toggle").
          def key_fixed(state)
            info = state[:snap]&.inspector
            unless info&.document
              # (why not, by what the track plays; the review's #26)
              track = info&.track || 'the track'
              return "#{track} plays #{info.instrument}, library code rather than a graph document: its knobs are the cells, its other numbers are set in its code (F shows a preset document's numbers)" if info&.instrument
              return "#{track} plays a patch block: its literals are cells already (F shows a preset document's numbers)"
            end
            state[:fixed] = !state[:fixed]
            state[:pick] = state[:at] = nil
            state[:fixed] ? "#{info.document}'s numbers shown (Enter or Left/Right binds one; F hides them)" : "#{info.document}'s numbers hidden (F shows them)"
          end

          # p: the plumbing view (every node as chips) or back.
          def key_plumbing(state)
            state[:plumbing] = !state[:plumbing]
            state[:pick] = state[:at] = nil
            state[:plumbing] ? 'every node, plumbing too (p: back to the sections)' : 'sections'
          end

          private

          def no_knob_note = 'no knob to turn here: Enter on a dim · binds a literal to one (bind :track, lp4: :cutoff)'

          # Picks row +i+ (the inspector, preview, and code follow).
          def pick_row(state, info, i)
            n = info.nodes[i]
            state[:pick] =
              case view(state, info)
              when :plumbing then info.knobs.length
              when :panel then pick_list(state, info).index { |e| e[0] == :param && e[3] == i } || state[:pick]
              else
                list = pick_list(state, info)
                at = list.index { |e| e[3] == i } || info.loose.length
                state[:at] = list[at] && stop_key(list[at])
                state[:at_track] = info.track
                at
              end
            Inspect.target = { track: info.track, node: i, voice: info.voice }.freeze
            sec = n.section && n.section != :plumbing ? "#{Inspect::SECTION_TITLES[n.section]} " : ''
            "#{sec}#{row_title(n)}#{n.what ? " (#{n.what})" : ''}#{n.notes.empty? ? '' : "  #{Meta.notes_text(n.notes)}"}"
          end

          # What Up/Down step through, in display order: the knobs (the
          # plumbing view: every knob; the others: the knobs no row shows),
          # then the plumbing view's selected node's params; the sections
          # view's every drawn row's params, a row without shown params a
          # [:row] stop of its own (its title is what's picked); the panel's
          # every shown row's knob-driven and literal params.  The sections
          # and panel lists don't depend on the picked row, so a press
          # before the next poll steps the same list.
          #
          # Entries are [:knob, name], [:param, name, ParamValue, row], or
          # [:row, nil, nil, row].
          def pick_list(state, info)
            v = view(state, info)
            hit = state[:pick_list]
            return hit[3] if hit && hit[0].equal?(info) && hit[1] == v && hit[2] == state[:fixed]
            list = build_pick_list(state, info, v).freeze
            state[:pick_list] = [info, v, state[:fixed], list].freeze
            list
          end

          # The stops of #pick_list (built once per snapshot, view, and F:
          # a frame asks for them several times; sd-ux-fixes-1).
          def build_pick_list(state, info, view)
            n = info.selected
            case view
            when :plumbing
              info.knobs.map { |k| [:knob, k] } + (n ? n.params.values.map { |name, v| [:param, name, v, info.node] } : [])
            when :panel
              rows = section_rows(info)
              info.loose.map { |k| [:knob, k] } + rows.flat_map { |j|
                m = info.nodes[j]
                shown_params(m).filter_map { |name, v|
                  # (counts stay out: read once while the patch builds, never knobs)
                  # (and a preset's numbers: its params are the knobs already, so F
                  # shows them, bindable: the maintainer, 2026-10-30: "Toggle")
                  next [:param, name, v, j] if m.turned_by(name)
                  # (a written literal, or a plain number a node keeps, an
                  # envelope's attack: the review's #26, where a hand-written
                  # patch's panel showed one cell and none of its env's)
                  literal = v.detail == Inspect::LITERAL || (v.detail.nil? && v.value.is_a?(Numeric) && name != :phase)
                  next unless literal && !Arrangement::LiteralBinding.count?(name, v.value)
                  [:param, name, v, j] if !info.document || state[:fixed]
                }
              }
            else
              info.loose.map { |k| [:knob, k] } + section_rows(info).flat_map { |j|
                ps = shown_params(info.nodes[j])
                ps.empty? ? [[:row, nil, nil, j]] : ps.map { |name, v| [:param, name, v, j] }
              }
            end
          end

          # The sections view's rows in display order (SECTIONS, then each
          # section's rows as #shown lists them): what #draw_sections draws
          # and #pick_list steps, from one place.
          def section_rows(info)
            rows = info.shown
            Inspect::SECTIONS.flat_map { |sec| info.section_rows(sec, rows) }
          end

          # A #pick_list entry's identity: [kind, name, row].
          def stop_key(e) = [e[0], e[1], e[3]]

          # True for a stop a row's pick skips past when it has others: an
          # oscillator's start phase, an unnamed input, a count, or a param a
          # build knob drives.
          def last_resort_stop?(info, e)
            return false unless e[0] == :param
            # (a start phase; an unnamed node input, a filter bank's param_1;
            # a count, read-only; the review's #14 and #22)
            return true if e[1] == :phase || e[1].to_s.match?(/\Aparam_\d+\z/) || (e[2] && Arrangement::LiteralBinding.count?(e[1], e[2].value))
            kn = info.nodes[e[3]]&.turned_by(e[1])
            !kn.nil? && info.build_knobs&.include?(kn) == true
          end

          # The index in +list+ (the sections view's #pick_list) of the
          # picked stop (state[:at]), kept by name across polls; a row
          # picked from outside the keys (design, a voice or track switch,
          # Inspect.target set elsewhere: neither the shown row nor the
          # target's is the stop's) or a stop gone starts on the shown
          # row's first stop.  Sets state[:pick] and state[:at].
          def stop_index(state, info, list)
            at = state[:at]
            if at && (state[:at_track] != info.track || (at[2] && at[2] != info.node && at[2] != Inspect.target&.[](:node)))
              at = nil
              state[:pick] = nil
            end
            i = at && list.index { |e| e[0] == at[0] && e[1] == at[1] && e[3] == at[2] } # (stop_key(e) == at, made without Arrays)
            i ||= at && at[2] && list.index { |e| e[3] == at[2] }
            # (an index a caller set, without a stop: that stop)
            i ||= state[:pick] if at.nil? && state[:pick].is_a?(Integer) && state[:pick].between?(0, list.length - 1)
            # (a row's first stop that isn't a last resort: a start phase,
            # or a build knob, which rebuilds the track on every press)
            i ||= list.index { |e| e[3] == info.node && !last_resort_stop?(info, e) } || list.index { |e| e[3] == info.node } || 0
            state[:at] = stop_key(list[i])
            state[:at_track] = info.track
            state[:pick] = i
          end

          # The knob param row +pp+ ([name, ParamValue, Bind, row]) turns, or
          # nil.
          def knob_of(state, pp)
            n = state[:snap]&.inspector&.nodes&.[](pp[3])
            n&.turned_by(pp[0]) || (pp[1].label.is_a?(Symbol) ? pp[1].label : nil)
          end

          # The picked knob: a knob row, or a param row a knob drives
          # ([name, KnobValue]), else nil.
          def picked(state)
            s = state[:snap] or return nil
            info = s.inspector or return nil
            list = pick_list(state, info)
            return nil if list.empty?
            e = list[state[:pick].to_i.clamp(0, list.length - 1)]
            return nil if e[0] == :row
            kn = e[0] == :knob ? e[1] : knob_of(state, [e[1], e[2], nil, e[3]])
            return nil unless kn
            k = s.knobs.find { |kv| kv.name == kn } or return nil
            [kn, k]
          end

          # The picked param row of the selected node: [name, ParamValue,
          # Bind or nil], or nil on a knob row.
          def picked_param(state)
            info = state[:snap]&.inspector or return nil
            list = pick_list(state, info)
            return nil if list.empty?
            e = list[state[:pick].to_i.clamp(0, list.length - 1)]
            return nil unless e[0] == :param
            [e[1], e[2], info.nodes[e[3]]&.binds&.[](e[1]), e[3]]
          end
        end

        # The selected node's preview (Plot::Panels: a filter's response, a
        # shaper's curve, an envelope's note), drawn through Plot::Live like
        # the scope; follows turned knobs (the node's snapshot is taken
        # again every poll).  An envelope's playhead (NodeInfo#live, read
        # 4 times a second) moves on between polls by the clock while its
        # segment runs (Clock: a lambda for specs).
        class Preview < Pane
          class << self
            # The clock the playhead moves by (monotonic seconds; specs set
            # a lambda).
            attr_writer :clock

            def now = @clock ? @clock.call : Process.clock_gettime(Process::CLOCK_MONOTONIC)
          end

          # The playhead's time step: elapsed time is rounded to it, finer
          # than a frame at 120 fps, so the playhead moves every frame
          # while a segment runs or the sustain is held (tuner-fixes-1; it
          # stood at the sustain point while the key was down, over the
          # sustain's breakpoint rule).
          PLAYHEAD_STEP = 1 / 240.0

          def initialize
            super(:preview, rate: 8, height: 10, width: 48, needs: [:inspect, :render, :preview], title: 'preview', min_height: 3,
                            description: 'the inspected node\'s preview: a filter\'s response, a shaper\'s transfer curve, an envelope\'s note with a playhead, one cycle of an oscillator')
            @playhead = false
          end

          # A live pane (UI::PaneRates: the painter's target rate, slowing
          # under load like the meters) while the inspected node has a
          # playhead (an envelope's note: maintainer 2026-10-28, "can it
          # reach 60+ like other parts of the UI?"), else a list pane at its
          # own rate (a filter's response changes only when turned).
          # Measured per frame (48x10 and 100x20, YJIT): the envelope chart
          # 0.18 ms, Plot::Live#draw 0.27-0.34 ms, so the chart is rebuilt
          # whole rather than caching it and moving only the playhead.
          def priority = @playhead ? :live : :list

          include PlotLook

          def draw(c, s, state, look: nil)
            w = c.w
            h = c.h
            return if w <= 0 || h <= 0
            n = s&.inspector&.selected
            @playhead = !n&.live.nil?
            why = nil
            key = nil
            if n && Preview.tone?(n) && !Preview.drawn?(n)
              key, why = tone_key(n, s, state)
            elsif n&.preview
              key = node_key(n)
            end
            cells = c.grid.class
            lk = PlotLook.resolve(look, w, h)
            if key && @playhead
              # (an envelope's playhead moves every frame: built and drawn
              # here, as the frame's own picture)
              chart = chart_of(key, n, state)
              if chart
                live = state[:live]
                if live.nil? || live.width != w || live.height != h || state[:cells] != cells || state[:look] != lk
                  live = state[:live] = Plot::Live.new(width: w, height: h, look: lk, cells: cells)
                  state[:cells] = cells
                  state[:look] = lk
                end
                live.draw(chart, c.grid, x: c.x, y: c.y)
                return
              end
            elsif key
              # (a turned knob's chart: built and drawn on a ChartWorker,
              # the cells copied here; the last picture stays meanwhile)
              cw = (state[:chart_worker] ||= ChartWorker.new)
              pic = cw.draw(key, w, h, lk, cells, s&.render_source) { Preview.chart_of_key(key, n) }
              if pic
                c.grid.blit(pic, c.x, c.y)
                return
              end
            end
            c.clear
            c.text_fit(0, 0, why || (n ? "#{n.label}: no preview (filters, shapers, envelopes, and oscillators have one)" : 'no node selected (the inspector: n)'), w, :dim)
          end

          # True if NodeInfo +n+ is an oscillator (its preview is one cycle,
          # UI::ToneCycle).
          def self.tone?(n) = !n.params.node_class.nil? && n.params.node_class <= Tone

          # True for a row that plays a drawn curve: its picture is the curve,
          # points and all (Plot::Panels::CurveView).
          def self.drawn?(n) = n.params.respond_to?(:preview) && n.params.preview.is_a?(Hash) && n.params.preview[:kind] == :curve

          # The chart for +key+ (#tone_key's or #node_key's) of row +n+, or
          # nil.  Pure (no pane state): ChartWorker threads call it.
          def self.chart_of_key(key, n)
            b = Plot::ChartBuilder.new(title: nil, x: nil, y: nil, legend: false, grid: true)
            if key[0] == :tone
              _, r, pending = key
              ms = (r.frames - 1) * 1000.0 / r.rate
              what = r.noise ? "noise  #{Panes.fmt(ms)} ms" : "#{Plot::Panels.hz_text(r.frequency)}  one cycle #{Panes.fmt(ms)} ms#{r.synced ? ' (its sync master\'s)' : ''}"
              label = "#{n.label} #{what}" \
                      "#{r.partial ? " (the first #{Panes.fmt(ToneCycle::MAX_SECONDS)} s)" : ''}  #{r.input}#{pending ? ' …' : ''}"
              live = { cycle: r.cycle, rate: r.rate, frequency: r.frequency, frames: r.frames, synced: r.synced, partial: r.partial, label: label }
              Plot::Panels.preview(n.params.node_class, n.params, b, live: live) ? b.build : nil
            else
              _, params, live = key
              Plot::Panels.preview(params.node_class, params, b, live: live) ? b.build : nil
            end
          rescue StandardError => e
            warn "preview of #{n.label}: #{e.class}: #{e.message}"
            nil
          end

          private

          # An oscillator's chart key (one cycle of it rendered by a copy of
          # the voice, UI::ToneCycle; ux-notes-2: [:tone, the render, whether
          # a newer one is coming]) and, without one, why: [key or nil, text
          # or nil].
          def tone_key(n, s, state)
            src = s&.render_source
            return [nil, "#{n.label}: #{src&.note || 'its cycle needs a voice to copy (a synth track)'}"] unless src&.synth
            driver = (state[:tone_driver] ||= ToneCycle::Driver.new)
            driver.tick(src, n.recipe_key, s.knobs, s.inspector&.knobs || [].freeze)
            r = driver.shown
            return [nil, "#{n.label}: rendering one cycle..."] unless r
            return [nil, "#{n.label}: #{r.error}"] if r.error
            [[:tone, r, driver.pending?], nil]
          end

          # A node's chart key: [:node, its params, its live state (a
          # playhead) with the inspector's picked param as +:focus+].
          def node_key(n)
            live = live_now(n.live)
            # (the inspector's picked param: an envelope marks its point)
            focus = Inspect.target&.[](:param)
            live = (live || {}).merge(focus: focus) if focus
            [:node, n.params, live]
          end

          # The chart for +key+ built here, kept while the key stays.
          def chart_of(key, n, state)
            return state[:chart] if state[:chart_of] == key
            state[:chart_of] = key
            state[:chart] = Preview.chart_of_key(key, n)
          end

          # +live+ (NodeInfo#live) with +:elapsed+, the seconds since it was
          # read while its segment runs or its sustain is held (in
          # PLAYHEAD_STEPs).
          def live_now(live)
            e = elapsed_now(live)
            e ? live.merge(elapsed: e) : live
          end

          # The +:elapsed+ of #live_now (nil when it adds none), allocating
          # nothing (the live wave view's envelope, every frame).
          def elapsed_now(live)
            return nil unless live && live[:at] && (live[:stage] == :segment || (live[:stage] == :sustain && live[:note]))
            ((Preview.now - live[:at]) / PLAYHEAD_STEP).floor * PLAYHEAD_STEP
          end
        end

        # A preview of the inspected track's voice (sound-design-ui-2: "a
        # one-shot render of the processed waveform updated periodically
        # when parameters change"): a second copy of one voice
        # (UI::PatchRender) plays one note (the clip's first, else a guess
        # from the track's role) from a reset state, drawn as one settled
        # cycle from a rising zero crossing (a few cycles when detuned
        # unison copies never repeat) above the settled sound's spectrum,
        # with the note's envelope (half a second, min/max) below them in a
        # tall pane; the render before it faintly behind; LUFS, peak, and
        # RMS on the first row.  It renders again 0.1 s after the knobs the
        # voice reads stop moving, at most every 0.2 s while they move; the
        # live graph is never touched.
        #
        # Mode keys (NAV Enter, or NAV w): s the views (all that fit, the
        # cycle, the envelope, the spectrum), o the faint previous render on
        # or off, p the role's guessed note instead of the clip's first, +
        # and - the envelope's length, r render again.
        class Render < Pane
          jump 'w'

          mode_keys do
            group 'Render'
            on 's', :view, help: 'the views: all that fit, the cycle, the envelope, the spectrum'
            on 'o', :overlay, help: 'the previous render (faint) on or off'
            on 'p', :phrase, help: "the role's guessed note or the clip's first note"
            on ['+', '='], :length, 1, help: 'a longer envelope view', label: '+ -'
            on '-', :length, -1, help: 'a shorter envelope view', label: '+ -'
            on 'r', :again, help: 'render again'
            on ',', :cursor_time, -1, help: 'the time marker earlier (a ui.note names the spot)', label: ', .'
            on '.', :cursor_time, 1, help: 'the time marker later', label: ', .'
            on '<', :cursor_freq, -1, help: 'the frequency marker lower (the spectrum)', label: '< >'
            on '>', :cursor_freq, 1, help: 'the frequency marker higher', label: '< >'
            on 'x', :cursor_clear, help: 'no markers'
            on 'f', :reference, help: "the A/B reference's envelope over the patch's (ab), on or off"
          end

          # The color of the A/B reference's envelope over the patch's.
          REFERENCE = '#61afef'

          # Steps of the markers: the envelope view's length over
          # CURSOR_STEPS, a sixth of an octave.
          CURSOR_STEPS = 50
          CURSOR_OCTAVES = 1 / 6r

          # The color of the previous render behind the current one.
          PREVIOUS = '#5c6370'

          # The markers' color (, . < >).
          MARKER = '#e5c07b'

          # Render lengths + and - step through (seconds).
          LENGTHS = [0.1, 0.2, 0.3, 0.5, 0.75, 1.0, 1.5, 2.0, 3.0, 4.0, 6.0, 8.0, 12.0, 16.0, 20.0].freeze

          # Views s cycles through.
          VIEWS = %i[all cycle envelope spectrum].freeze

          # The fewest rows of each plot when both are stacked, and the
          # fewest columns of each side by side.
          STACK_ROWS = 5
          SIDE_COLS = 45

          def initialize = super(:render, rate: 10, height: 12, width: 48, needs: [:inspect, :render], title: 'render', min_height: 3,
                                          description: 'a preview of one note through a copy of the inspected voice: a settled cycle, its spectrum, the envelope, peak, RMS, LUFS, redone when its knobs change')

          include PlotLook

          # The pane's PatchRender::Driver in +state+ (made on first use).
          def self.driver(state) = (state[:driver] ||= PatchRender::Driver.new)

          def draw(c, s, state, look: nil)
            c.clear
            return if c.w <= 0 || c.h <= 0
            if @title && !state[:title_in_rule]
              c.text(0, 0, 'RENDER', :title)
              c = c.sub(0, 1, c.w, c.h - 1)
              return if c.h <= 0
            end
            src = s&.render_source
            unless src
              c.text_fit(0, 0, 'nothing to render (play a track: bg :bass, clip)', c.w, :dim)
              return
            end
            unless src.synth
              c.text_fit(0, 0, src.note || 'no voice to copy', c.w, :dim)
              return
            end
            driver = Render.driver(state)
            driver.guess = !!state[:guess]
            body = c.h >= 2 ? c.sub(0, 1, c.w, c.h - 1) : nil
            # (renders come back with their plots drawn on the worker for
            # this want: the painter copies their cells)
            driver.picturer ||= Render.method(:pictures)
            driver.want = body && Render.want(body, state, look)
            driver.tick(src, s.knobs, s.inspector&.knobs || [].freeze)
            r = driver.shown
            r = nil if r && r.track != src.track
            draw_header(c, r, driver, Render.cursor_text(state))
            return if c.h < 2
            if r.nil? || r.error
              c.text_fit(0, 1, r ? r.error : 'rendering...', c.w, r ? :warn : :dim)
              return
            end
            prev = state[:overlay] == false ? nil : driver.previous
            pics = r.pictures
            if pics && pics[0].equal?(driver.want) && pics[1] == prev&.seq
              pics[0][0].each_with_index do |area, i|
                cells = pics[2][i] or next
                body.grid.blit(cells, body.x + area[1], body.y + area[2])
              end
              return
            end
            # (the want changed since the render started: a marker key, the
            # overlay, a resize; built here)
            state[:ref_env] = state[:reference] == false ? nil : Render.reference_envelope(r)
            areas(body, state[:view] || :all).each do |view, area|
              chart = chart_for(r, prev, view, state)
              plot(area, chart, state, view, look) if chart
            end
          end

          # What the pane draws in +body+ (a Canvas) with +state+ and
          # +look+, for a render's pictures (PatchRender::Driver#want): a
          # frozen [areas, cursor time, cursor frequency, reference on],
          # areas [[view, x, y, w, h, look, cells class], ...] relative to
          # +body+.  The same object while none of it changes (Result#pictures
          # are matched by identity), made without objects otherwise.
          def self.want(body, state, look)
            of = state[:want_of]
            if of && of[0] == body.w && of[1] == body.h && of[2].equal?(state[:view]) && of[3].equal?(look) && of[4].equal?(body.grid.class) &&
               of[5] == state[:cursor_time] && of[6] == state[:cursor_freq] && of[7] == state[:reference]
              return state[:want]
            end
            state[:want_of] = [body.w, body.h, state[:view], look, body.grid.class, state[:cursor_time], state[:cursor_freq], state[:reference]]
            areas = Render.areas_of(body, state[:view] || :all).map { |view, a|
              lk = PlotLook.resolve(look, a.w, a.h)
              [view, a.x - body.x, a.y - body.y, a.w, a.h, lk, body.grid.class].freeze
            }.freeze
            state[:want] = [areas, state[:cursor_time], state[:cursor_freq], state[:reference] != false].freeze
          end

          # The pictures of Result +r+ (with +prev+ faintly behind, or nil)
          # for +want+ (.want): [want, prev's seq, [cells per area (nil
          # where there is no chart)]], each area's chart (.chart_of) drawn
          # by a Plot::Live kept per area on the calling thread (the
          # Worker's: renders draw their plots there, pausing between them
          # with +pace+), or nil for a failed render.
          def self.pictures(r, prev, want, pace = false)
            return nil if r.error
            areas, ct, cf, ref_on = want
            ref = ref_on ? reference_envelope(r) : nil
            lives = (Thread.current[:mb_sound_render_lives] ||= {})
            cells = areas.map { |area|
              view, _x, _y, w, h, lk, klass = area
              chart = chart_of(r, prev, view, ct, cf, view == :envelope ? ref : nil)
              PatchRender.send(:rest, pace)
              next nil unless chart
              live = (lives[area] ||= Plot::Live.new(width: w, height: h, look: lk, cells: klass))
              lives.shift while lives.length > 8
              out = klass.new(w, h)
              live.draw(chart, out, x: 0, y: 0)
              PatchRender.send(:rest, pace)
              out
            }
            [want, prev&.seq, cells.freeze].freeze
          rescue StandardError => e
            warn "render pane: #{e.class}: #{e.message}"
            nil
          end

          # [key, hi, lo] of the A/B reference of Result +r+'s track (ab):
          # its first channel's highest and lowest sample in as many columns
          # as +r+'s envelope over the same length, scaled by the
          # reference's matched level (as ab plays it), or nil without a
          # reference.  Cached per reference, render length, and level.
          def self.reference_envelope(r)
            return nil unless r&.hi && r.track
            session = UI.tiles&.session || Session.existing or return nil
            pair = Reference.pairs(session)[r.track] or return nil
            smp = pair.sample
            cols = r.hi.length
            key = [smp.__id__, r.frames, r.rate, cols, pair.level_db]
            @ref_envelopes ||= {}
            hit = @ref_envelopes[key]
            return hit if hit
            data = smp.to_a.first
            sr = smp.sample_rate.to_f
            n = [(r.frames.to_f / r.rate * sr).round, 1].max
            gain = 10**(pair.level_db.to_f / 20)
            hi = Numo::SFloat.zeros(cols)
            lo = Numo::SFloat.zeros(cols)
            cols.times do |i|
              a = (i * n / cols)
              b = [((i + 1) * n / cols), a + 1].max
              next if a >= data.length
              seg = data[a...[b, data.length].min]
              hi[i] = seg.max * gain
              lo[i] = seg.min * gain
            end
            @ref_envelopes.shift while @ref_envelopes.length > 8
            @ref_envelopes[key] = [key, hi.freeze, lo.freeze].freeze
          rescue StandardError
            nil
          end

          # f: the A/B reference's envelope on or off.
          def key_reference(state)
            state[:reference] = state[:reference] == false
            state[:reference] ? "the reference's envelope over the patch's (blue)" : "no reference envelope"
          end

          # [[view, canvas], ...]: the plots that fit +body+ for +view+ (:all:
          # the cycle above the spectrum above the envelope, as many as fit
          # STACK_ROWS rows each; side by side in a wide, short pane).
          def areas(body, view) = Render.areas_of(body, view)

          # (see #areas)
          def self.areas_of(body, view)
            return [[view, body]] unless view == :all
            rows = body.h / STACK_ROWS
            if rows >= 2
              list = rows >= 3 ? %i[cycle spectrum envelope] : %i[cycle spectrum]
              h = body.h / list.length
              list.each_with_index.map { |v, i| [v, body.sub(0, i * h, body.w, i == list.length - 1 ? body.h - i * h : h)] }
            elsif body.w >= 2 * SIDE_COLS
              left = body.w / 2
              [[:cycle, body.sub(0, 0, left, body.h)], [:spectrum, body.sub(left, 0, body.w - left, body.h)]]
            else
              [[:cycle, body]]
            end
          end

          # Draws +chart+ into +body+ through a Plot::Live kept per view.
          def plot(body, chart, state, view, look)
            cells = body.grid.class
            lk = PlotLook.resolve(look, body.w, body.h)
            lives = (state[:lives] ||= {})
            live, was = lives[view]
            if live.nil? || live.width != body.w || live.height != body.h || was != [cells, lk]
              live = Plot::Live.new(width: body.w, height: body.h, look: lk, cells: cells)
              lives[view] = [live, [cells, lk]]
            end
            live.draw(chart, body.grid, x: body.x, y: body.y)
          end

          # The first row: the track and its figures, what it played (and
          # whether its period settled), the copy's rate, the render's time,
          # and a mark while a newer render waits or runs.
          def draw_header(c, r, driver, marks = nil)
            x = c.text(0, 0, r&.track.to_s, :name)
            x = c.text(x, 0, "  #{marks}", :key) if marks && x + marks.length + 2 <= c.w
            if r && !r.error
              x = c.line(0, ['  ', :dim], [Panes.db(r.lufs), :text], [' LUFS', :dim], ['  peak ', :dim], [Panes.db(r.peak), :text],
                         ['  rms ', :dim], [Panes.db(r.rms), :text], x: x)
              how = r.settled ? "settled #{(r.settled * 1000).round} ms" : "#{r.periods} cycles"
              tail = "  #{r.input}, #{how}, #{Panes.fmt(r.rate / 1000.0)} kHz, #{r.ms.round} ms"
            else
              tail = r ? "  #{r.input}" : ''
            end
            x = c.text_fit(x, 0, tail, [c.w - x - 2, 0].max, :dim)
            c.text(x, 0, ' …', :queued) if driver.pending? && x + 2 <= c.w
          end

          def key_view(state)
            i = VIEWS.index(state[:view] || :all) || 0
            state[:view] = VIEWS[(i + 1) % VIEWS.length]
            { all: 'render: the cycle, the spectrum, and the envelope (where they fit)', cycle: 'render: the settled cycle',
              envelope: 'render: the envelope', spectrum: 'render: the spectrum' }[state[:view]]
          end

          def key_overlay(state)
            state[:overlay] = state[:overlay] == false
            # (on by default: o turns it off first; sd-ux-fixes-1, the
            # review's #20, where "no previous render" read as a missing one)
            state[:overlay] ? 'render: overlay on (the previous render, faint, behind)' : 'render: overlay off'
          end

          def key_phrase(state)
            state[:guess] = !state[:guess]
            state[:guess] ? "render: the role's guessed note" : "render: the clip's first note (a guess without a clip)"
          end

          def key_length(_state, d)
            now = PatchRender.seconds
            i = LENGTHS.index { |l| l >= now - 1e-9 } || LENGTHS.length - 1
            i += 1 if d > 0 && LENGTHS[i] <= now + 1e-9
            i -= 1 if d < 0
            PatchRender.seconds = LENGTHS[i.clamp(0, LENGTHS.length - 1)]
            "render: the envelope #{Panes.fmt(PatchRender.seconds)} s (PatchRender.seconds)"
          end

          def key_again(state)
            Render.driver(state).again
            'render: again'
          end

          # , and . move the time marker (seconds into the rendered note,
          # drawn on the envelope view; ui.note keeps it), starting at a
          # tenth of the view.
          def key_cursor_time(state, d)
            len = PatchRender.seconds.to_f
            t = state[:cursor_time] || len * 0.1 - d * len / CURSOR_STEPS
            state[:cursor_time] = (t + d * len / CURSOR_STEPS).clamp(0.0, len)
            "render: marker at #{Render.time_text(state[:cursor_time])}"
          end

          # < and > move the frequency marker (drawn on the spectrum),
          # starting at 1 kHz.
          def key_cursor_freq(state, d)
            f = state[:cursor_freq] || 1000.0 / 2**(d * CURSOR_OCTAVES.to_f)
            state[:cursor_freq] = (f * 2**(d * CURSOR_OCTAVES.to_f)).clamp(20.0, 24000.0)
            "render: marker at #{Render.freq_text(state[:cursor_freq])}"
          end

          def key_cursor_clear(state)
            state[:cursor_time] = state[:cursor_freq] = nil
            'render: no markers'
          end

          # `0.120 s` / `12 ms` for a marker time in seconds.
          def self.time_text(t) = t < 0.1 ? "#{(t * 1000).round(1)} ms".sub('.0 ms', ' ms') : "#{format('%.3f', t)} s"

          # `3.00 kHz` / `440 Hz` for a marker frequency.
          def self.freq_text(f) = f >= 1000 ? "#{format('%.2f', f / 1000.0)} kHz" : "#{f.round} Hz"

          # The markers as text for the header (`@ 120 ms 3.00 kHz`), or nil.
          def self.cursor_text(state)
            parts = [state[:cursor_time] && time_text(state[:cursor_time]), state[:cursor_freq] && freq_text(state[:cursor_freq])].compact
            parts.empty? ? nil : "@ #{parts.join(' ')}"
          end

          # What Enter does in the pane (the status line).
          def enter_hint(_state) = nil

          private

          # The chart for Result +r+ (and +prev+ faintly behind, if any) in
          # +view+ (:cycle, :envelope, or :spectrum), rebuilt only when they
          # change.
          def chart_for(r, prev, view, state)
            charts = (state[:charts] ||= {})
            ref = view == :envelope || view == :all ? state[:ref_env] : nil
            key = [r.seq, prev&.seq, view == :spectrum ? state[:cursor_freq] : (view == :envelope ? state[:cursor_time] : nil), ref&.first]
            hit = charts[view]
            return hit[1] if hit && hit[0] == key
            chart = Render.chart_of(r, prev, view, state[:cursor_time], state[:cursor_freq], ref)
            charts[view] = [key, chart]
            chart
          rescue StandardError => e
            charts[view] = [key, nil]
            warn "render pane: #{e.class}: #{e.message}"
            nil
          end

          public

          # The chart of Result +r+ (and +prev+ faintly behind, if any) in
          # +view+ (:cycle, :envelope, or :spectrum), with the markers at
          # +cursor_time+ (seconds, the envelope) and +cursor_freq+ (Hz, the
          # spectrum) and +ref+ (.reference_envelope, the envelope), or nil
          # when there is nothing to draw.
          def self.chart_of(r, prev, view, cursor_time, cursor_freq, ref)
            b = Plot::ChartBuilder.new(title: nil, x: nil, y: nil, legend: false, grid: true)
            case view
            when :spectrum
              return nil unless r.spectrum
              f, db = r.spectrum
              ps = prev&.spectrum
              top = [db.max, ps ? ps[1].max : -Float::INFINITY].max
              b.x :frequency, 20.0..[r.rate / 2.0, ps ? prev.rate / 2.0 : 0].max
              b.y Plot::Scale::DB.new(-90.0..[(top / 10.0).ceil * 10, -40].max.to_f)
              b.line(ps[1], x: ps[0], color: PREVIOUS) if ps
              b.line(db, x: f)
              b.rule(x: cursor_freq, color: MARKER) if cursor_freq
            when :cycle
              return nil unless r.cycle && r.cycle[0].length > 1
              ms = ->(res) { (0..(res.cycle[0].length - 1) * 1000.0 / res.rate) }
              peak = [*r.cycle.map { |d| d.abs.max }, *(prev&.cycle || []).map { |d| d.abs.max }].max.to_f
              peak = 1.0 if peak <= 0
              b.x :linear, label: 'ms'
              b.y Plot::Scale::Symmetric.new(-peak..peak, label: nil)
              prev&.cycle&.each { |d| b.line(d, x: ms.(prev), color: PREVIOUS) }
              r.cycle.each_with_index { |d, i| b.line(d, x: ms.(r), color: i) }
            else
              b.x :time, sample_rate: r.rate
              peak = [r.hi.max, -r.lo.min, prev ? [prev.hi.max, -prev.lo.min].max : 0, ref ? [ref[1].max, -ref[2].min].max : 0].max.to_f
              peak = 1.0 if peak <= 0
              b.y Plot::Scale::Symmetric.new(-peak..peak, label: nil)
              # (two areas from 0 draw the min/max envelope: in C, where a
              # band mark's fill is Ruby, 1.3-3 ms a draw)
              if prev
                b.area(prev.hi, x: 0..(prev.frames * r.rate / prev.rate), base: 0.0, color: PREVIOUS)
                b.area(prev.lo, x: 0..(prev.frames * r.rate / prev.rate), base: 0.0, color: PREVIOUS)
              end
              b.area(r.hi, x: 0..r.frames, base: 0.0, color: 0)
              b.area(r.lo, x: 0..r.frames, base: 0.0, color: 0)
              if ref
                # (the reference's envelope, loudness-matched as ab plays it,
                # over the patch's: tuner-fixes-1, the maintainer's "I need
                # to see overlaid waveforms of the reference and the synth")
                _, rhi, rlo = ref
                b.line(rhi, x: 0..r.frames, color: REFERENCE)
                b.line(rlo, x: 0..r.frames, color: REFERENCE)
              end
              b.rule(x: cursor_time * r.rate, color: MARKER) if cursor_time
            end
            b.build
          end
        end

        # The inspected graph's code: the knobs it reads at their values now
        # (`knob :cut, (150.hz..8000.hz).at(3100.hz)`), then its Ruby
        # (`to_ruby`), redrawn only when either changes.  Arrows scroll.
        class Code < Pane
          jump 'c'

          def initialize = super(:code, rate: 4, height: 12, width: 56, needs: [:inspect], title: 'code', min_height: 3,
                                        description: 'the inspected graph\'s Ruby (to_ruby) with the knobs it reads at their values now')

          mode_keys do
            group 'Code'
            on 'y', :copy_text, help: "copy the pane's text (OSC 52)"
            on [:up, 'k'], :scroll, -1, help: 'scroll up', label: 'Up Down'
            on [:down, 'j'], :scroll, 1, help: 'scroll down', label: 'Up Down'
            on :page_up, :scroll, -10, help: 'a page up', label: 'PgUp PgDn'
            on :page_down, :scroll, 10, help: 'a page down', label: 'PgUp PgDn'
          end

          # The code's lines for +info+ with the snapshot's +knobs+ (cached
          # in +state+ while neither changes).
          def self.lines(info, knobs, state = {})
            # (the same info and knob list: the last lines, nothing made;
            # ui-perf-2 round 3)
            return state[:lines] if state[:lines] && state[:lines_info].equal?(info) && state[:lines_knobs].equal?(knobs)
            read = info.knobs.filter_map { |kn| knobs.find { |k| k.name == kn } }
            key = [info.code, read.map(&:value)]
            unless state[:lines_of] == key
              # (a knob turn rebuilds its knob line; the graph's text and
              # the other knobs' lines are kept)
              out = read.map { |k| KNOB_LINES[k] ||= Code.knob_line(k).freeze }
              out << '' unless out.empty?
              out.concat(Code.code_lines(info))
              state[:lines_of] = key
              state[:lines] = out.freeze
            end
            state[:lines_info] = info
            state[:lines_knobs] = knobs
            state[:lines]
          end

          # The header and the graph's Ruby as lines, kept per info.
          def self.code_lines(info)
            CODE_LINES[info] ||= ["# #{info.track}: the graph it plays (to_ruby)", *(info.code || '# (no recipe: this graph was not built by the DSL)').lines.map(&:chomp)].freeze
          end

          # .lines' knob lines by KnobValue, and .code_lines by info (weak,
          # by identity).
          KNOB_LINES = ObjectSpace::WeakMap.new
          CODE_LINES = ObjectSpace::WeakMap.new

          def self.knob_line(k)
            # (a value a crossfade or a ramp left as 0.30000000000000004:
            # 12 significant figures, then RubyValue's exact literal; the
            # review's #25)
            v = k.value.is_a?(Float) && k.value.finite? ? Float(format('%.12g', k.value)) : k.value
            "knob #{k.spec.call_args(value: v).join(', ')}"
          rescue StandardError
            "knob #{k.name.inspect}, #{TurnGesture.number(k.value)}"
          end

          def draw_body(c, s, state)
            info = s&.inspector
            unless info&.track
              c.puts ['no graph (the inspector follows a playing track)', :dim]
              return
            end
            lines = Code.wrapped(Code.lines(info, s.knobs, state), c.w, state)
            top = state[:top] = state[:top].to_i.clamp(0, [lines.length - c.h, 0].max)
            y = 0
            while y < c.h && top + y < lines.length
              l, role = lines[top + y]
              c.text_fit(0, y, l, c.w, role)
              y += 1
            end
            c.text(c.w - 6, c.h - 1, ' more ', :dim) if top + c.h < lines.length && c.w > 12
          end

          # +lines+ wrapped to +width+ (a hanging indent of 4 past each
          # line's own), as [text, role] pairs (knob lines in the key color,
          # comments dim), cached in +state+ per lines and width.
          def self.wrapped(lines, width, state = {})
            return state[:wrapped] if state[:wrapped] && state[:wrapped_lines].equal?(lines) && state[:wrapped_width] == width
            # (each line's rows kept per line and width: a knob turn
            # rewraps its own line, not the graph's text)
            out = []
            lines.each do |l|
              rows = WRAPS[l]
              unless rows && rows[0] == width
                rows = WRAPS[l] = [width, wrap_line(l, width)].freeze
              end
              out.concat(rows[1])
            end
            state[:wrapped_lines] = lines
            state[:wrapped_width] = width
            state[:wrapped] = out.freeze
          end

          # One line's [text, role] rows at +width+.
          def self.wrap_line(l, width)
            role = l.start_with?('knob ') ? :key : l.lstrip.start_with?('#') ? :dim : :text
            ind = l[/\A */].length
            return [[l, role].freeze].freeze if l.length <= width || width - ind < 12
            Canvas.wrap(l.lstrip, width - ind, indent: 4).map { |x| [' ' * ind + x, role].freeze }.freeze
          end

          # .wrapped's rows by line (weak, by identity).
          WRAPS = ObjectSpace::WeakMap.new

          def key_scroll(state, d = 1)
            state[:top] = state[:top].to_i + d
            nil
          end

          # The pane's text for `y` (Tiles#copy_pane copies what is drawn;
          # this is the whole code).
          def full_text(state) = (state[:lines] || []).join("\n")
        end

        # One line about CUE (the phones): parts on CUE, the phones level
        # and CUE/MAIN blend knobs, and what an audition would play.
        class Audition < Pane
          def initialize = super(:audition, rate: 4, height: 1, width: 60, description: 'CUE (the phones): parts cued, the phones level and blend, the audition')

          def draw_body(c, s, _state)
            return c.text(0, 0, 'CUE  no session', :dim) unless s
            cued = s.players.filter_map { |p| Session::Name.cued(p.name)&.to_s }
            # (no Hash of them all: a track has hundreds, its inner numbers)
            ph = s.knobs.find { |kv| kv.name == :phones }
            mx = s.knobs.find { |kv| kv.name == :cue_mix }
            x = c.line(0, ['CUE ', :title], [cued.empty? ? c.glyph(:off) : c.glyph(:on), cued.empty? ? :dim : :ok], ' ')
            x = c.text(x, 0, cued.empty? ? 'nothing cued' : cued.join(' '), cued.empty? ? :dim : :name)
            if ph
              x = c.line(0, ['  phones ', :dim], [Panes.fmt(ph.value), :text], x: x)
            end
            if mx
              x = c.line(0, ['  cue_mix ', :dim], [Panes.fmt(mx.value), :text], x: x)
            end
            aud = s.players.find { |p| %i[audition audition/cue].include?(p.name) }
            where = s.cue_heard ? 'on CUE' : 'on MAIN -6 dB'
            if aud
              c.line(0, ["  #{c.glyph(:sep)} audition ", :dim], ['playing ', :ok], [where, :text], ['  (a again or audition off: stop)', :dim], x: x)
            else
              c.line(0, ["  #{c.glyph(:sep)} audition: ", :dim], ["the library picker's a plays #{where}", :dim], x: x)
            end
          end
        end

        # The sound-design screen's keys: the inspector's (from its keymap,
        # so they can't drift) and the ones the design plans (dim, marked
        # later).
        class SoundKeys < Pane
          def initialize = super(:sound_keys, rate: 1, height: 9, width: 40, title: 'keys', min_height: 2,
                                              description: 'the sound-design screen\'s keys: the inspector\'s, the library picker\'s, and the planned ones')

          # Keys the design plans but this build doesn't have yet.
          PLANNED = [
            ['*', 'favorite'],
          ].freeze

          # The library picker's keys in one line (NAV l goes in; its own
          # keys are in the ? overlay there).
          PICKER = ['l', 'library: / find, a audition, Enter load into the track, e edit the line'].freeze

          # [built, planned]: [[keys, help], ...] each; the inspector's
          # bindings grouped by their label ("Up Down": "previous knob /
          # next knob"; the ? page names each binding's own keys), fine
          # turns left out (Shift is on the status line).
          def self.rows
            groups = {}
            Inspector.mode_keymap.entries.each do |b|
              next if b.help.nil? || b.help.include?('fine')
              label = b.label || MB::Term::Input::Keymap.keys_name(b.keys)
              (groups[label] ||= []) << b.help.sub(/ \(.*\z/, '')
            end
            # (labels saying the same things: the first one's line, n N for
            # Tab S-Tab too; the ? page names each)
            merged = {}
            groups.each { |label, helps| merged[helps.uniq] ||= label }
            [[PICKER] + merged.map { |helps, label| [label, helps.join(' / ')] }, PLANNED]
          end

          def draw_body(c, _s, _state)
            built, planned = SoundKeys.rows
            w = [[built.map { |l, _| l.length }.max.to_i, 10].min, 6].max
            y = 0
            built.each do |label, help|
              break if y >= c.h
              x = c.text_pad(0, y, label, w, :key)
              c.text_fit(x + 1, y, help, [c.w - x - 1, 0].max, :text)
              y += 1
            end
            planned.each do |label, help|
              break if y >= c.h
              x = c.text_pad(0, y, label, w, :dim)
              c.text_fit(x + 1, y, "#{help} (later)", [c.w - x - 1, 0].max, :dim)
              y += 1
            end
          end
        end
      end
    end
  end
end
