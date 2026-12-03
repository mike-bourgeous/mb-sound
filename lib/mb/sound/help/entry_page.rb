module MB
  module Sound
    module Help
      # `help L.inst.house_bass` explains a library entry the way a
      # musician picks one: what it is (its description and tags), its
      # settings with their ranges, and the lines that play or use it for
      # its kind (an instrument on notes or a track, an effect after a
      # sound, a generator on a track).  Before this page, an entry fell
      # through to the graph page (its node types and plan).
      class EntryPage
        include Page
        include Text

        def initialize(entry, index, full: false)
          @entry = entry
          @index = index
          @full = full
        end

        # The same page with where the entry came from (its metadata's
        # origin; the maintainer, 2026-12-02: besides entry.meta[:origin]).
        def full
          EntryPage.new(@entry, @index, full: true)
        end

        def title = @entry.head_path

        def to_s
          e = @entry
          d = Doc.new
          d.title(e.head_path, "#{e.kind}#{e.tags.empty? ? '' : " [#{e.tags.join(', ')}]"}, #{e.shelf}")
          d.para(e.about) if e.about
          params = (e.params rescue {}) || {}
          unless params.empty?
            # (Params: what entry.params returns; entry.settings is the
            # entry's build data; fixes-21, a persona read the old
            # "Settings" heading and called entry.settings)
            d.heading('Params  (name, default, range; entry.params)')
            d.rows(params.map { |n, p| [n.to_s, setting(p)] }, max_label: 16, wrap: true)
          end
          uses = uses_for(e)
          unless uses.empty?
            d.heading('Use it')
            d.code_block(uses)
          end
          d.note("find '#{e.name_words.join(' ')}' finds others like it; help :library has more.")
          # (where it came from is metadata, out of the default page;
          # fixes-21)
          if origin?(e) && @full
            d.heading('Where it came from')
            d.para(e.meta[:origin].to_s, indent: 2)
          elsif origin?(e)
            d.note("help(#{e.head_path}).full or #{e.head_path}.meta[:origin] says where it came from.")
          end
          d.to_s
        end

        private

        def origin?(e)
          e.meta.respond_to?(:[]) && !e.meta[:origin].nil?
        rescue StandardError
          false
        end

        def setting(p)
          span = case p.range
                 when Range then Param.literal(p.range)
                 when Array then "one of #{p.range.map(&:inspect).join(', ')}"
                 end
          span = "#{span} #{p.unit}" if span && p.unit
          [Param.literal(p.default), span && "(#{span})", p.description].compact.join('  ')
        end

        # Lines that use the entry, by kind.
        def uses_for(e)
          path = e.head_path
          first = (e.params rescue {}).to_h.keys.find { |k| k != :seed }
          case e.kind
          when :instrument
            [
              "audition #{path}                      # a demo phrase (audition off stops it)",
              "bg :part, #{path}.(seq(A1, C2, E2, G2).n8.loop).at(-14.db)",
              "track :part, seq(A1, C2, E2, G2).n8.loop, #{path}#{first ? "   # its settings are knobs: turn :\"part/#{first}\", ..." : ''}",
            ]
          when :effect
            [
              "play #{path}                          # on a short demo mix",
              "bg :part, 110.hz.saw.at(-20.db).then(&#{path})   # after a sound (on a track: fx :name, #{path})",
            ]
          when :generator
            ["play #{path}", "track :part, #{path}#{first ? "   # knobs: turn :\"part/#{first}\", ..." : ''}", "#{path}(seed: 3)                   # another take of it"]
          when :kit
            ["bg :drums, #{path}.(grid(16, kick: 'x...x...x...x...', hat: '..x...x...x...x.').loop).at(-14.db)"]
          when :flow
            ["flow #{path}   # plays over scenes named like its sections (help :long_form)"]
          else
            (code = (e.to_ruby rescue nil)) ? [code] : []
          end
        end
      end
    end
  end
end
