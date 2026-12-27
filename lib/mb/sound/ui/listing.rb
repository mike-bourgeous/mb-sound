module MB
  module Sound
    module UI
      # The terminal's size: `ui.size` (ux-1 r3 item 14), e.g. 40x120 (rows
      # x columns, as `stty size` prints them).
      Size = Data.define(:rows, :cols) do
        def to_s = "#{rows}x#{cols}"
        include MB::Sound::OneLinePrint # (pp prints the inspect below: Pry results in one line)
        def inspect = to_s
        def to_a = [rows, cols]
      end

      # One pane on screen for `ui.list`: its NAV +number+ (nil in a band),
      # +name+, +kind+ (the pane class, or :repl, :empty), +title+, its
      # +rect+ (WxH+X+Y), +focused+, +zoomed+, +rate+ (draws per second),
      # +look+ (plot panes), and where its +title_at+ (:rule, :inside, :none).
      PaneOnScreen = Data.define(:number, :name, :kind, :title, :rect, :focused, :zoomed, :rate, :look, :title_at)

      # What the terminal UI shows now (`ui.list`, like Thread.list: ux-1
      # r3 item 27): +mode+ (:band, :tiles, :hidden, :off), +layout+ name,
      # +size+, the size +density+ decision, +panes+ (PaneOnScreen, in
      # reading order), +keys+ (the keyboard: mode, note-off mode, entry),
      # +messages+ (total and unread), +pacing+ (refreshes and written
      # frames per second).  Frozen; prints as a table.
      Listing = Data.define(:mode, :layout, :size, :density, :panes, :keys, :messages, :pacing, :clocks) do
        # (+clocks+: the Session's clocks as UI::ClockInfos, a line after
        # the panes when there are any; time-automation)
        def initialize(mode:, layout:, size:, density:, panes:, keys:, messages:, pacing:, clocks: UI.clock_infos)
          super
        end

        def to_s = lines.join("\n")
        def inspect = to_s
        def pretty_print(q) = q.text(to_s)

        def lines
          head = "ui #{mode}#{layout ? " #{layout.inspect}" : ''} on #{size}#{density ? " (#{density.level}#{density.rule ? ', rule' : ''}#{density.boxes ? ', boxes' : ''}#{density.header_rule ? ', header rule' : ''})" : ''}"
          k = keys
          tail = "keyboard #{k[:active] ? 'playing' : 'idle'} (#{k[:entry]}, note-off #{k[:off]}) · messages #{messages[:total]} (#{messages[:unread]} unread)" \
                 "#{pacing ? " · #{pacing}" : ''}"
          extra = clocks.empty? ? [] : ["clocks: #{clocks.map(&:to_s).join(' · ')}"]
          return [head, tail, *extra] if panes.empty?

          rows = panes.map { |p|
            [p.number, p.name, p.kind, p.rect.to_s, [p.focused ? 'focus' : nil, p.zoomed ? 'zoom' : nil].compact.join(' '), p.rate, p.look, p.title_at]
          }
          [head, *Sound::Table.new(rows, header: %w[# pane kind rect state rate look title]).lines(color: false), tail, *extra]
        end
      end

      # One pane kind for `ui.panes` (ux-1 r3 item 40): +name+, +kind+ (the
      # class, or :custom for `pane :x do ... end`), +description+, +rate+,
      # +height+ (natural), +min_height+, the built-in +layouts+ that show
      # it, and +open+ (how to show it).
      PaneEntry = Data.define(:name, :kind, :description, :rate, :height, :min_height, :layouts, :open, :aliases)

      # Other names for panes, the one table (alias => pane name): every
      # place that takes a pane name (ui.show, ui.jump, ui.enter, ui.close,
      # ui.focus, layouts' pane and tabs lines, the palette) takes these,
      # and `ui.panes` lists them beside the name.  The maintainer,
      # 2026-11-21, after closing the help pager and not finding its name:
      # ":pager should be an alias"; and of the library picker, titled
      # "library" on screen, ":library should be an alias for it" (the
      # `help :library` topic is another namespace).
      # (desktop-notes-5: his `ui.show :midi_output_devices` after
      # :midi_devices worked; the pane lists destinations and sources
      # together)
      PANE_ALIASES = { pager: :page, library: :picker, midi_devices: :midi_ports, ports: :midi_ports, midi_outputs: :midi_ports, midi_inputs: :midi_ports }.freeze
      MB::Term::Viewports.pane_aliases = PANE_ALIASES

      # Every pane there is (`ui.panes`): built-in, defined with `pane`,
      # and from pane files.  Frozen; prints as a table; one registry feeds
      # it, help :ui, help search, and the palette's `show` completion.
      #
      # +query+ is the search a filtered catalog answers (`ui.panes(/midi/)`,
      # `ui.panes('midi')`; desktop-notes-5, the maintainer's "Pane search
      # would be nice"), and +total+ how many panes there are.  The table
      # fits the width the console prints into (UI.console_size: the tiled
      # screen's REPL pane, else the terminal), cutting the layouts column
      # first, then open, then the pane's other names, then what.
      PaneCatalog = Data.define(:entries, :query, :total) do
        def initialize(entries:, query: nil, total: nil)
          super(entries: entries, query: query, total: total || entries.length)
        end

        def to_s = lines.join("\n")
        def inspect = to_s
        def pretty_print(q) = q.text(to_s)
        def names = entries.map(&:name)
        def [](name) = entries.find { |e| e.name == name }

        # The table's lines, fit into +width+ columns.
        def lines(width: UI.print_width)
          if query && entries.empty?
            return ["no pane matches #{query.inspect} by name or description (ui.panes lists all #{total})"]
          end

          rows = entries.map { |e| [[e.name, *e.aliases].join(', '), e.description || '', e.layouts.map(&:inspect).join(' '), e.open] }
          title = query ? "#{entries.length} of #{total} panes matching #{query.inspect} (ui.panes lists them all)" : "#{entries.length} panes (ui.list: what is on screen)"
          Sound::Table.new(rows, header: %w[pane what layouts open], title: title, width: width, shrink: [2, 3, 0, 1], min: 12).lines(color: false)
        end
      end

      # A Proc telling whether text matches +query+ (a Regexp, or a String
      # or Symbol found ignoring case), or nil for no query.
      def PaneCatalog.matcher(query)
        case query
        when nil then nil
        when Regexp then ->(text) { text.match?(query) }
        when String, Symbol
          q = query.to_s.downcase
          ->(text) { text.downcase.include?(q) }
        else raise ArgumentError, "ui.panes takes a Regexp or words to find in pane names and descriptions (got #{query.inspect})"
        end
      end

      # Panes that commands open, not layouts (so no built-in layout shows
      # them): name => the command.
      ON_DEMAND_PANES = { message: 'ui.message n', page: 'help (a page while the tiled screen is up), ui.page false closes it',
                         plot: 'plot, spectrum, chart { } (while the tiled screen is up), ui.plot false closes it',
                         midi_ports: 'ui.show :midi_ports (or `pane :midi_ports` in a layout of yours)',
                         midi_ccs: 'ui.show :midi_ccs (or `pane :midi_ccs` in a layout of yours; bin/midi/midi_cc_chart.rb is a screen with it)',
                         midi_notes: 'ui.show :midi_notes (or `pane :midi_notes` in a layout of yours; bin/midi/midi_note_chart.rb is a screen with it)',
                         midi_cc_history: 'ui.show :midi_cc_history (beside the knobs while you `learn`; bin/midi/midi_cc_chart.rb shows it beside its chart)',
                         midi_events: 'ui.show :midi_events (a MIDI monitor; ui.show :midi_events, channel: 2 for one channel; bin/midi/midi_events.rb prints the same rows as lines)',
                         surface: 'ui.show :surface (a control surface connected with `surface "BCF2000"`)',
                         editor: 'ui.edit :bass (or o on a clip matrix cell, NAV j; ui :edit is a screen with it)' }.freeze

      # The set's panes, shown by `ui :session` (and buses in :studio's
      # tabs) rather than on the :wall, which shows every other pane.
      SESSION_PANES = %i[buses log lane clips clip racks rack midi].freeze

      # The sound-design screen's panes, shown by `ui :sound` (the
      # inspector, its preview and code, the picker, the CUE line, the
      # keys) rather than on the :wall.
      SOUND_PANES = %i[inspector preview code render picker audition sound_keys tuner tune_strip wiring].freeze

      # The panes of large pictures, shown by `ui :stage` or `ui.show`: they
      # want room rather than a place on the :wall.
      STAGE_PANES = %i[stage typed big_scope].freeze

      class << self
        # The terminal's size (the screen's, else the console's).
        def size
          s = screen
          return Size.new(rows: s.rows, cols: s.cols) if s
          rows, cols = IO.console&.winsize
          rows.to_i > 0 && cols.to_i > 0 ? Size.new(rows: rows, cols: cols) : Size.new(rows: MB::U.height, cols: MB::U.width)
        rescue StandardError
          Size.new(rows: 24, cols: 80)
        end

        # What the UI shows now (see Listing): the screen's #list, or an
        # empty listing with the terminal's size when no screen is up.
        def list
          s = screen
          return s.list if s
          Listing.new(mode: @tiles&.hidden? ? :hidden : :off, layout: @tiles&.hidden? ? @tiles.layout_name : nil, size: size,
                      density: nil, panes: [].freeze, keys: keys_info, messages: messages_info, pacing: nil)
        end

        # +name+ with a pane alias resolved (see PANE_ALIASES).
        def pane_name(name) = PANE_ALIASES.fetch(name, name)

        # +name+ with an alias resolved, raising ArgumentError with a
        # did-you-mean (pane names and aliases) unless it names a pane
        # kind, the REPL, or a pane in +also+ (a layout's own names).
        def pane_name!(name, also: [])
          n = pane_name(name)
          return n if n == :repl || panes.key?(n) || also.include?(n)

          known = (panes.keys + PANE_ALIASES.keys + [:repl]).map(&:to_s)
          hint = DidYouMean::SpellChecker.new(dictionary: known).correct(name.to_s).first(2)
          raise ArgumentError, "No pane #{name.inspect}#{hint.empty? ? '' : " (did you mean #{hint.map { |h| ":#{h}" }.join(', ')}?)"} (ui.panes lists them)"
        end

        # Every pane kind (see PaneCatalog; +open+ is how to show one in the
        # tiles: `ui.show :name`, `:show :name` in the palette, or a layout).
        def pane_catalog(query = nil)
          match = PaneCatalog.matcher(query)
          used = Hash.new { |h, k| h[k] = [] }
          { **layouts, **tile_layouts, **show_layouts }.each do |lname, l|
            names = l.is_a?(MB::Term::Viewports::Layout) ? l.panes : walk_names(l)
            names.each { |n| used[n] << lname }
          end
          entries = panes.values.map do |p|
            builtin = p.class.name.to_s.start_with?('MB::Sound::UI::Panes::')
            open = ON_DEMAND_PANES[p.name] || "ui.show #{p.name.inspect}"
            PaneEntry.new(name: p.name, kind: builtin ? p.class.name.split('::').last.downcase.to_sym : :custom,
                          description: p.description, rate: p.rate, height: p.height, min_height: p.min_height,
                          layouts: used[p.name].uniq.freeze, open: open, aliases: PANE_ALIASES.select { |_, n| n == p.name }.keys.freeze)
          end
          return PaneCatalog.new(entries: entries.freeze) unless match

          found = entries.select { |e| [e.name, *e.aliases].any? { |n| match.(n.to_s) } || match.(e.description.to_s) }
          PaneCatalog.new(entries: found.freeze, query: query, total: entries.length)
        end

        # The width console output fits (tables, listings): the tiled
        # screen's REPL pane or the console under the band
        # (UI.console_size), else the terminal's.
        def print_width
          s = console_size
          s ? s[0] : MB::U.width
        rescue StandardError
          80
        end

        # The current Session's clocks for Listing (none without a Session).
        def clock_infos(s = Session.existing)
          return [].freeze unless s
          return [].freeze if s.clocks.empty?
          rf = s.run_frame
          s.clocks.map { |name, c|
            pos = c.run_position(rf, s)
            ClockInfo.new(name: name, what: c.describe.freeze, unit: c.unit, count: pos.floor + 1, phase: (pos - pos.floor).to_f)
          }.freeze
        rescue StandardError
          [].freeze
        end

        # The keyboard's state for Listing.
        def keys_info
          kb = @keyboard
          return { active: false, entry: :play, off: :auto }.freeze unless kb
          { active: kb.active?, entry: kb.entry, off: kb.off_mode }.freeze
        rescue StandardError
          { active: false, entry: :play, off: :auto }.freeze
        end

        # The messages' counts for Listing.
        def messages_info
          { total: messages.total, unread: messages.unread }.freeze
        end

        private

        # Pane names of a band Layout (including `only:` panes).
        def walk_names(layout)
          walk = ->(n) { n.kind == :pane ? [n.name] : n.children.flat_map(&walk) }
          walk.(layout.root)
        end
      end

      # #size, #list, and #panes for a screen (Band, Tiles): the same
      # surface in every mode (ux-1 r3 items 14, 27, 40; the `ui` facade
      # delegates here).  Uses #rows, #cols, #density, and #listed_panes.
      module Listable
        # The terminal's size (rows x columns).
        def size = Size.new(rows: rows, cols: cols)

        # What is on screen (see UI::Listing).
        def list
          Listing.new(mode: listing_mode, layout: listing_layout, size: size, density: density, panes: listed_panes.freeze,
                      keys: UI.keys_info, messages: UI.messages_info, pacing: (@pacer.readout rescue nil))
        end

        # Every pane kind there is (see UI.pane_catalog), or those whose
        # name or description matches +query+ (`ui.panes(/midi/)`,
        # `ui.panes('midi')`).
        def panes(query = nil) = UI.pane_catalog(query)
      end
    end
  end
end
