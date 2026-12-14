module MB
  module Sound
    module Surface
      # A text map of the surface's controls by group and position, with
      # what each does in the focus showing (`surface.map`; the maintainer,
      # 2026-12-13: "I don't know which button 44 is; I'd need a spatial map
      # or names").  Columns 1-8 left to right: encoders, the two rows of
      # keys under them, faders; then the page keys (2x2) and the user keys
      # (2x2) by position.  Never a device's own button numbers.
      #
      #     surface.map
      module PanelMap
        # Characters a column's label keeps.
        CELL = 10

        # What `surface.map` returns: prints as the map.
        View = Data.define(:text) do
          def to_s = text
          def inspect = text
          def pretty_print(q) = q.text(text)
        end

        module_function

        # The map of +mapper+'s focus (a Mapper) as a String.
        def text(mapper)
          model = mapper.model
          cols = mapper.columns.to_h { |n, f, e| [n, [f, e]] }
          eight = mapper.page&.eight
          lines = [mapper.title, '']
          lines << row('', (1..8).map(&:to_s))
          lines << row('encoders', (1..8).map { |n| cols[n]&.last || (n == 8 && !eight ? master_encoder(mapper) : '-') })
          lines << row('upper row', (1..8).map { |n| mapper.role(:"upper#{n}") || '-' }) if model.controls.key?(:upper1)
          lines << row('lower row', (1..8).map { |n| mapper.role(:"lower#{n}") || '-' }) if model.controls.key?(:lower1)
          lines << row('faders', (1..8).map { |n| cols[n]&.first || (n == 8 && !eight ? 'level' : '-') })
          lines << ''
          lines.concat(pair_group('page keys', mapper, (1..4).map { |i| :"page#{i}" }) { |i| page_label(mapper, i) })
          if model.controls.key?(:user1)
            lines.concat(pair_group('user keys', mapper, (1..4).map { |i| :"user#{i}" }) { |i| user_label(mapper, i) })
          end
          marks = cols.values.flatten.compact
          if marks.any? { |l| l.end_with?(Mapper::UNBOUND) } || marks.any? { |l| l.end_with?(Mapper::FIXED) }
            lines << "#{Mapper::UNBOUND} no knob yet: the first touch binds it (a rebuild at the track's launch point)  " \
                     "#{Mapper::FIXED} fixed when the patch builds"
          end
          shifted = mapper.focus.pages[4]
          lines << "SHIFT + page key 4: #{shifted.name.to_s.upcase.tr('_', ' ')}" if shifted
          lines.join("\n")
        end

        # (a row: its name, then eight cells)
        def row(name, cells)
          name.ljust(10) + cells.map { |c| c.to_s[0, CELL - 1].ljust(CELL) }.join.rstrip
        end

        # (a 2x2 group: [1 2] over [3 4], each cell from the block)
        def pair_group(name, mapper, ids)
          return [] unless ids.all? { |id| mapper.model.controls.key?(id) }

          w = 30
          cell = ->(i) { "[#{yield(i)}]"[0, w].ljust(w) }
          ["#{name.ljust(10)}#{cell.(1)}#{cell.(2)}".rstrip, "#{' ' * 10}#{cell.(3)}#{cell.(4)}".rstrip]
        end

        def page_label(mapper, i)
          p = mapper.focus.pages[i - 1]
          "#{i} #{p ? p.name.to_s.upcase.tr('_', ' ') : '-'}"
        end

        def user_label(mapper, i)
          c = mapper.model.controls[:"user#{i}"]
          "#{c.name.delete_prefix('user ')}: #{mapper.role(c.id) || '-'}"
        end

        def master_encoder(mapper)
          mapper.respond_to?(:master_encoder_name) ? mapper.master_encoder_name : 'phones'
        end
      end
    end
  end
end
