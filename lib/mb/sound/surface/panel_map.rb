module MB
  module Sound
    module Surface
      # The picture of the surface's controls by group and position, with
      # what each does in the focus showing and its value: `surface.map`
      # and the surface pane draw the same rows (the maintainer, 2026-12-13:
      # "I don't know which button 44 is; I'd need a spatial map or names",
      # then "The surface UI panel is not laid out like the hardware or like
      # surface.map.  I want to see the actual parameters in a UI panel like
      # surface.map").  As on the unit: columns 1-8 left to right, encoders
      # on top, the two rows of keys under them, faders at the bottom, each
      # param's value in its unit under its name; the page keys and the user
      # keys as 2x2 groups at the side (below when the width is short).
      # Never a device's own button numbers.
      #
      #     surface.map
      module PanelMap
        # Characters a column takes at most, and at least.
        CELL = 10
        MIN_CELL = 5

        # Characters of a row's name ("encoders  ").
        NAME = 10

        # Characters of a key in a 2x2 group ("[2 FILTER]"), of a group's
        # name at the side ("page "), and the width of a side group with its
        # name and the gap before it.
        KEY = 14
        SIDE_NAME = 5
        SIDE = 3 + SIDE_NAME + 2 * KEY

        # The width `surface.map` lays out for.
        TEXT_WIDTH = 120

        # Marks for lit keys (a blinking one shows its own).
        LIT = { on: '●', slow: '◐', fast: '◑', held: '■' }.freeze

        # What `surface.map` returns: prints as the map.
        View = Data.define(:text) do
          def to_s = text
          def inspect = text
          def pretty_print(q) = q.text(text)
        end

        module_function

        # The map of +mapper+'s focus (a Mapper) as a String.
        def text(mapper, width: TEXT_WIDTH)
          rows(mapper, width: width).map { |segs| segs.map(&:first).join.rstrip }.join("\n")
        end

        # The map as rows of [text, role] segments (roles of UI::Canvas:
        # :key the title, :dim row names and empty cells, :name params and
        # keys, :warn lit keys, :text values) for +width+ characters, from
        # the mapper's published state and the model's +snapshot+ (no
        # session reads: a pane draws it on the painter's thread).
        def rows(mapper, width: TEXT_WIDTH, snapshot: mapper.model.snapshot)
          model = mapper.model
          leds = snapshot[:leds]
          # (a key held now shows as held, over its light)
          held = snapshot[:pressed]
          leds = leds.merge(held.to_h { |id| [id, :held] }) unless held.nil? || held.empty?
          side = width >= NAME + 8 * 7 + SIDE
          cell = ((width - NAME - (side ? SIDE : 0)) / 8).clamp(MIN_CELL, CELL)
          cols = mapper.columns.to_h { |n, f, e| [n, [f, e]] }
          texts = mapper.texts
          eight = !mapper.focus.tracks? # (column 8 the page's, not the master's)
          knobs = mapper.respond_to?(:column_knobs) ? mapper.column_knobs.to_h { |n, f, e| [n, [f, e]] } : {}
          flabels = labels((1..8).map { |n| cols[n]&.first }, cell - 1, (1..8).map { |n| knobs[n]&.first })
          elabels = labels((1..8).map { |n| cols[n]&.last }, cell - 1, (1..8).map { |n| knobs[n]&.last })

          grid = []
          grid << [[''.ljust(NAME), :dim], *(1..8).map { |n| [n.to_s.ljust(cell), :dim] }]
          grid << labeled('encoders', (1..8).map { |n| elabels[n - 1] || (n == 8 && !eight ? master_encoder(mapper) : nil) }, cell)
          grid << values((1..8).map { |n| texts[:encoders][n] }, cell) if texts[:encoders].any? { |_, v| v }
          %w[upper lower].each do |r|
            next unless model.controls.key?(:"#{r}1")

            grid << [["#{r} row".ljust(NAME), :dim], *(1..8).map { |n| key_cell(mapper, :"#{r}#{n}", leds, cell) }]
          end
          grid << labeled('faders', (1..8).map { |n| flabels[n - 1] || (n == 8 && !eight ? 'level' : nil) }, cell)
          grid << values((1..8).map { |n| texts[:faders][n] }, cell) if texts[:faders].any? { |_, v| v }

          nw = side ? SIDE_NAME : NAME
          pages = group(mapper, side ? 'page' : 'page keys', (1..4).map { |i| :"page#{i}" }, leds, nw) { |i| page_label(mapper, i) }
          users = if model.controls.key?(:user1)
                    group(mapper, side ? 'user' : 'user keys', (1..4).map { |i| :"user#{i}" }, leds, nw) { |i| mapper.role(:"user#{i}") || '-' }
                  else
                    []
                  end
          if side
            # (page keys beside the top rows, user keys beside the bottom
            # ones, as on the unit)
            pad = ->(segs) { segs + [[' ' * [NAME + 8 * cell - segs.sum { |t, _| t.length }, 0].max, :dim]] }
            pages.each_with_index { |g, i| grid[i] = pad.(grid[i]) + [[' │ ', :dim], *g] }
            at = grid.length - users.length
            users.each_with_index { |g, i| grid[at + i] = pad.(grid[at + i]) + [[' │ ', :dim], *g] if at + i >= 0 }
          else
            grid << [['', :dim]]
            grid.concat(pages, users)
          end

          out = [[[mapper.title, :key]]]
          out << [[mapper.message, :text]] if mapper.respond_to?(:message) && mapper.message
          out << [['', :dim]]
          out.concat(grid)
          marks = cols.values.flatten.compact
          legend = { Mapper::UNBOUND => 'no knob yet: the first touch binds it (a rebuild)', Mapper::FIXED => 'fixed when the patch builds',
                     Mapper::REBUILD => 'each turn rebuilds the track' }.select { |m, _| marks.any? { |l| l.end_with?(m) } }
          out << [[legend.map { |m, t| "#{m} #{t}" }.join('  '), :dim]] unless legend.empty?
          # (what DESIGN left off the controls, so it is known to exist:
          # params that can't turn from the surface, pages skipped for
          # having nothing that turns; surface-friction-2)
          left = mapper.respond_to?(:left_off) ? mapper.left_off : nil
          out << [[left, :dim]] if left
          # (the keys with nothing to act on, drawn dim above, and why:
          # surface-friction-3)
          keys = mapper.respond_to?(:keys_note) ? mapper.keys_note : nil
          out << [[keys, :dim]] if keys
          unless mapper.focus.tracks?
            shifted = mapper.focus.pages[4]
            out << [['hold a page key: its pages on the two rows (tap the lit one: the next)', :dim]]
            out << [['faders: the curve\'s points; the encoder above one: the way from it to the next, held, line, smooth; SHIFT + an encoder: all of them', :dim]] if mapper.joints?
            out << [["SHIFT + fader 8: the listening level#{" (#{mapper.level_text})" if mapper.level_text}  lower row 8: motors  page key 3: MOD (live cables)" \
                     "#{"  page key 4: #{shifted.name.to_s.upcase.tr('_', ' ')}" if shifted}", :dim]]
          end
          out.concat(mapper.keyboard_lines.map { |l| [[l, :dim]] }) if mapper.respond_to?(:keyboard_lines)
          out
        end

        # Short words for labels that don't fit their column ("highpass
        # quality" as "hp q").
        SHORT = {
          'highpass' => 'hp', 'lowpass' => 'lp', 'bandpass' => 'bp', 'envelope' => 'env', 'resonator' => 'res', 'quality' => 'q',
          'resonance' => 'reso', 'frequency' => 'freq', 'cutoff' => 'cut', 'attack' => 'att', 'release' => 'rel', 'sustain' => 'sus',
        }.freeze

        # The columns' labels as shown (+names+, nil where nothing is
        # bound) in +fit+ characters: a prefix two or more of them share
        # dropped ("kick_level", "kick_tune" show as level, tune), the words
        # of one that doesn't fit shortened ("hp cut"), marks kept, and
        # every label different from the others (see #distinct; +knobs+ the
        # columns' knob names).  The one place labels are made short, so it
        # can take the library's own short labels later (they stay the
        # fallback).
        def labels(names, fit = CELL - 1, knobs = [])
          distinct(shorten(names, fit), knobs, fit).map { |l| keep_mark(l, fit) }
        end

        # +label+ cut to +fit+ characters with its mark kept (a cell cut
        # "sine phase*" to "sine ph" and "env decay#" to "env dec": the
        # marks were gone where they mattered; surface-friction-2).
        def keep_mark(label, fit)
          return label if label.nil? || label.length <= fit

          bare = strip_mark(label)
          mark = label[bare.length..]
          "#{bare[0, [fit - mark.length, 1].max].rstrip}#{mark}"
        end

        # Labels that repeat on a page made different (surface-hands-on-2,
        # train 82: a kit's whole "tune" beside its kick's "tune"): each one
        # whose knob sits under a part of the track's name space takes that
        # part before it, shortened to fit ("kick/kick/tune" as "kic tune"
        # beside "kick/tune"'s plain "tune"); any still alike take their
        # column's number ("3 tune").
        def distinct(labels, knobs, fit)
          bare = labels.map { |l| strip_mark(l) }
          dups = bare.compact.tally.select { |_, c| c > 1 }.keys
          return labels if dups.empty?

          out = labels.each_with_index.map do |l, i|
            next l unless l && dups.include?(bare[i])

            mark = l[bare[i].length..]
            parts = knobs[i] ? (Session::Name[knobs[i]].parts rescue []) : []
            q = parts.length > 2 ? parts[-2] : nil
            next l unless q

            room = fit - bare[i].length - mark.length - 1
            room >= 1 ? "#{q[0, room]} #{bare[i]}#{mark}" : l
          end
          again = out.map { |l| strip_mark(l) }
          left = again.compact.tally.select { |_, c| c > 1 }.keys
          return out if left.empty?

          out.each_with_index.map { |l, i| l && left.include?(again[i]) ? "#{i + 1} #{l}" : l }
        end

        # (see #labels: prefixes and long words)
        def shorten(names, fit)
          words = names.map { |l| strip_mark(l) }
          prefixed = words.compact.filter_map { |w| w[/\A[a-z0-9]+_/] }
          common = prefixed.tally.select { |_, c| c > 1 }.max_by { |_, c| c }&.first
          names.each_with_index.map do |l, i|
            next nil unless l

            w = words[i]
            mark = l[w.length..]
            w = w.delete_prefix(common) if common && w.start_with?(common) && w.length > common.length
            w = w.split.map { |x| SHORT.fetch(x) { x.length > 4 ? x[0, 3] : x } }.join(' ') if w.length + mark.length > fit && w.include?(' ')
            "#{w}#{mark}"
          end
        end

        # +label+ without its mark (Mapper::MARKS), or nil.
        def strip_mark(label)
          return nil unless label

          m = Mapper::MARKS.find { |x| label.end_with?(x) }
          m ? label.delete_suffix(m) : label
        end

        # (a row: its name, then eight cells; empty ones a dot)
        def labeled(name, cells, cell)
          [[name.ljust(NAME), :dim], *cells.map { |c| c ? [c.to_s[0, cell - 1].ljust(cell), :name] : ['·'.ljust(cell), :dim] }]
        end

        # (a row of values under their names)
        def values(cells, cell)
          [[''.ljust(NAME), :dim], *cells.map { |c| [c.to_s[0, cell - 1].ljust(cell), :text] }]
        end

        # (a key's role, marked when lit; dim when it has nothing to act
        # on, Mapper#idle_key?)
        def key_cell(mapper, id, leds, cell)
          role = mapper.role(id)
          return ['-'.ljust(cell), :dim] unless role
          return [role[0, cell - 1].ljust(cell), :dim] if mapper.respond_to?(:idle_key?) && mapper.idle_key?(id)

          mark = LIT[leds[id]]
          ["#{mark}#{role}"[0, cell - 1].ljust(cell), mark ? :warn : :name]
        end

        # (a 2x2 group: [1 2] over [3 4], each key's label from the block,
        # lit ones marked)
        def group(mapper, name, ids, leds, width)
          return [] unless ids.all? { |id| mapper.model.controls.key?(id) }

          cell = lambda do |i|
            mark = LIT[leds[ids[i - 1]]]
            t = "#{mark}#{yield(i)}"[0, KEY - 3]
            ["[#{t}]".ljust(KEY), mark ? :warn : :name]
          end
          [[[name.ljust(width), :dim], cell.(1), cell.(2)], [[' ' * width, :dim], cell.(3), cell.(4)]]
        end

        def page_label(mapper, i)
          p = mapper.focus.pages[i - 1]
          "#{i} #{p ? p.name.to_s.upcase.tr('_', ' ') : '-'}"
        end

        def master_encoder(mapper)
          mapper.respond_to?(:master_encoder_name) ? mapper.master_encoder_name : 'phones'
        end
      end
    end
  end
end
