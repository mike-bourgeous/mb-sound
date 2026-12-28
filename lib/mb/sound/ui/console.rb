module MB
  module Sound
    module UI
      # Console commands for the terminal UI (MB::Sound extends itself with
      # them; see MB::Sound::UI).
      module UIMethods
        # Shows the dashboard band above the console (Pry keeps the rest of
        # the screen): `ui` (the default layout, or the band on screen),
        # `ui :deck` (a layout by name: :band, :deck, :mini, or one made
        # with #layout or saved with `ui.save`), `ui off` (or `ui :off`,
        # `ui false`).  +at:+ :bottom (default; scrolled lines reach the
        # terminal's scrollback) or :top, +color:+ :ansi256 (default),
        # :truecolor, :ansi16, :none, +look:+ the scope's Plot look (:auto
        # default: :braille at every size; :quad, :blocks, ...).
        # Returns the band (`ui.save`, `ui.stats`).
        #
        # A layout with a `repl` pane takes the whole screen instead (`ui
        # :tiles`, `ui :studio`): panes tiled around the console, NAV mode
        # on Ctrl-] (see UI::Tiles; `help :ui`).  +mouse:+ true turns on
        # mouse reports there, +nav_esc:+ seconds lets a lone Esc enter NAV.
        #
        # Returns the `ui` facade (UI::Facade): the same commands whatever
        # is on screen (`ui.keys` from the band opens the tiles; `ui.screen`
        # is the Band or Tiles itself).
        #
        # With nothing on screen, a bare `ui` shows the band when the
        # console prints it (`ui` alone at the prompt) or a screen command
        # follows (`ui.split`), but not for commands that need no screen
        # (`ui.note 'text'`, `ui.notes`, `ui.bind`; tuner-fixes-1: the
        # maintainer's "Running ui.note without a UI up caused a UI to
        # appear"): UI::Pending.
        def ui(layout = nil, at: nil, color: nil, look: nil, mouse: nil, nav_esc: nil)
          return nil if Session.context&.replaying? # (a replay opens no screen, nor do keys and fg)
          return UI.off if layout == :off || layout == false
          if layout.nil? && at.nil? && color.nil? && look.nil? && mouse.nil? && nav_esc.nil? && UI.screen.nil?
            return UI::Pending.new
          end
          # (building a screen and its first frames runs on the console's
          # thread: it hands the GVL to the render thread whenever that
          # waits; ux-friction-12)
          Internal.yielding_to_render { UI.show(layout, at: at, color: color, look: look, mouse: mouse, nav_esc: nav_esc) } && UI.facade
        end

        # The virtual keyboard: KEYS mode in the tiled screen (the computer
        # keyboard plays notes into the session; Ctrl-] or F2 back), opening
        # `ui :keys` if no tiled screen is up (or bringing hidden tiles
        # back).  Options as for UI::Tiles#keys: +off:+ the note-off mode,
        # +step:+ true for step entry, +patch:+ the default patch.  F2
        # also switches between the REPL and KEYS.
        #
        #     keys                 # play
        #     keys step: true      # step entry
        def keys(off: nil, step: nil, patch: :keep)
          return nil if Session.context&.replaying?
          t = UI.tiles
          t = UI.show(:keys) unless t&.active? || t&.hidden?
          t.keys(off: off, step: step, patch: patch)
        end

        # Brings back the tiled screen hidden with Ctrl-Z, as `fg` does for a
        # shell's stopped job (the same as `ui`).  Returns the screen, or nil
        # (with a hint) if nothing is hidden.
        def fg
          return nil if Session.context&.replaying?
          t = UI.tiles
          return UI.show if t&.hidden?
          return UI.screen if UI.screen
          puts "\e[2mfg: no hidden UI (Ctrl-Z in the tiles hides them; `ui :tiles` shows them)\e[0m"
          nil
        end

        # What runs in the background, as a shell's `jobs` lists: a hidden
        # (or shown) terminal UI and the session's players.  Returns the
        # lines (also printed).
        def jobs
          lines = []
          t = UI.tiles
          if t&.hidden?
            lines << "[ui]+ hidden   ui #{t.layout_name.inspect}   (fg or Ctrl-Z brings it back)"
          elsif (s = UI.screen)
            lines << "[ui]  on screen   ui #{(s.is_a?(UI::Tiles) ? s.layout_name : s.layout.name).inspect}"
          end
          session = Session.existing
          players = session ? session.players.keys : []
          lines << "[bg]  playing   #{players.map(&:inspect).join(', ')}" unless players.empty?
          lines << 'nothing in the background' if lines.empty?
          puts lines
          lines
        end

        # :off, so `ui off` reads as it sounds.
        def off
          :off
        end

        # Defines a pane for layouts: the block draws it from a snapshot
        # into a canvas (`c.puts`, `c.text`, `c.meter`, `c.sparkline`; see
        # UI::Canvas and UI::Snapshot), at most +rate+ times a second, in
        # +height+ rows; +needs:+ :meters or :scope makes the render
        # thread collect master meters or scope samples.  Without a block,
        # returns the pane.
        #
        #     pane :where, height: 1 do |c, s|
        #       c.puts ['bar ', :dim], [s.stamp, :key], ['  ', nil], [s.form&.section.to_s, :name]
        #     end
        def pane(name, rate: 10, height: 3, width: 24, needs: [], title: nil, &block)
          return UI.panes.fetch(name) { raise ArgumentError, "No pane #{name.inspect} (panes: #{UI.panes.keys.map(&:inspect).join(', ')})" } unless block
          UI.define_pane(name, rate: rate, height: height, width: width, needs: needs, title: title, &block)
        end

        # Defines a band layout from panes in rows and columns (see
        # UI::Layout); `ui :name` shows it.  Without a block, returns the
        # layout.
        #
        #     layout :mine do
        #       cols { pane :transport; pane :form }
        #       cols { pane :meters; pane :scope, width: 50 }
        #     end
        #
        # With a `repl` pane (`repl`), and tabs (`tabs :meters, :cpu`), it is
        # a tiled layout: `ui :name` takes the whole screen.
        #
        #     layout :mine, focus: :repl do
        #       cols do
        #         repl
        #         rows(width: 40) { pane :meters; pane :scope }
        #       end
        #     end
        def layout(name, at: nil, focus: nil, zoom: nil, gap: nil, &block)
          return UI.layout_named(name) unless block
          UI.define_layout(name, **{ at: at, focus: focus, zoom: zoom, gap: gap }.compact, &block)
        end
      end

      # Tab completion of session names for Pry: after a command that takes
      # one (`go :`, `turn :`, `stop :`, `ui :`, ...) only the names it
      # takes; any other Symbol lists track, scene, knob, bus, and player
      # names first.  Prepended to Pry::InputCompleter by bin/sound.rb.
      module Completion
        # Commands and the names they complete.
        CONTEXTS = {
          scenes: %i[go scene],
          knobs: %i[turn move knob learn unlearn assign unassign snap recall xfade wire unwire link revert plot],
          tracks: %i[level pan design plot stop mute unmute solo unsolo arm disarm rec record capture resume swap track bg ahead forget launch tweak ruby],
          buses: %i[bus route feed],
          layouts: %i[ui layout],
          panes: %i[pane],
        }.freeze

        def self.install
          LibraryPopup.install # (find-as-you-type for L. chains: a Reline dialog)
          install_pry
        end

        # The Pry part of .install: prepends this module to
        # Pry::InputCompleter (also for the screen's own REPL thread,
        # UI::Tiles; idempotent).
        def self.install_pry
          require 'pry'
          return unless defined?(::Pry::InputCompleter)
          ::Pry::InputCompleter.prepend(self) unless ::Pry::InputCompleter.ancestors.include?(self)
        end

        # Names for Symbol completion of +str+ on +line+ (an Array of
        # ":name" Strings, or nil when nothing applies).
        def self.names_for(str, line, session = Session.existing)
          return nil unless str.empty? || str.start_with?(':')
          before = line.to_s[0, line.to_s.length - str.length]
          cmd = before[/(?:\A|[\s;(.])(\w+)[\s(]+(?:[^\s(]*,\s*)?\z/, 1]&.to_sym
          kinds = CONTEXTS.select { |_, cmds| cmds.include?(cmd) }.keys
          return nil if kinds.empty? && str.empty?

          names = (kinds.empty? ? CONTEXTS.keys : kinds).flat_map { |k| names_of(k, session) }.uniq
          prefix = str.delete_prefix(':')
          # (a path needs quotes, `:"lead/cutoff"`: its track alone here, and Tab
          # after the slash puts them in, #quote_path)
          found = names.map { |n| n.to_s.sub(%r{/.*}m, '/') }.uniq.select { |n| n.start_with?(prefix) }.sort.map { |n| ":#{n}" }
          found.empty? ? nil : found
        end

        # Names of one +kind+ (see CONTEXTS).
        def self.names_of(kind, session)
          case kind
          when :layouts then UI.layouts.keys + UI.tile_layouts.keys + UI.saved_layouts + [:off]
          when :panes then UI.panes.keys
          else
            return [] unless session
            case kind
            when :scenes then session.arrangement.scenes.keys
            when :knobs then session.knobs.keys
            when :buses then session.bus_names
            when :tracks
              snap = UI.band&.active? && UI.band.feed.latest
              players = snap ? snap.players.map(&:name) : session.players.keys
              (session.arrangement.tracks.keys + players).select { |n| n.is_a?(Symbol) }.uniq
            end
          end
        rescue StandardError
          []
        end

        # Knob paths completing +str+, what is typed of one, a section at a time
        # as directories do ("lead/", "lead/env/", "lead/env/attack"); a short
        # name too ("bass/wave/3" for :"bass/wavetable/wave/3").  A section alone
        # gives what is in it, since Reline closes the quote after a lone word.
        # Nil where nothing fits.  (His note of 2026-12-27: `turn :'lead/` and Tab.)
        def self.knob_paths(str, session = Session.existing)
          return nil if session.nil?

          names = (names_of(:knobs, session) + names_of(:tracks, session)).map(&:to_s).uniq
          found = path_level(names, str)
          if found.empty? && (cut = str.index('/'))
            owner = str[0..cut]
            typed = str[(cut + 1)..]
            tails = names.select { |n| n.start_with?(owner) }.flat_map { |n|
              parts = n.delete_prefix(owner).split('/')
              (1...parts.length).map { |i| parts.drop(i).join('/') }
            }
            found = path_level(tails.uniq, typed).map { |t| "#{owner}#{t}" } unless typed.empty?
          end
          return found.empty? ? nil : found unless found.length == 1 && found[0].end_with?('/') && found[0] != str

          knob_paths(found[0], session)
        end

        # +names+ starting with +str+, each cut after the section below it.
        def self.path_level(names, str)
          names.select { |n| n.start_with?(str) && n != str }.map { |n| (i = n.index('/', str.length)) ? n[0..i] : n }.uniq.sort + (names.include?(str) ? [str] : [])
        end

        # What #knob_paths has for +str+ inside an open quote of +line+: a quoted
        # Symbol's anywhere (`turn :'lead/`), a String's after a command that takes
        # knobs; nil elsewhere.
        def self.quoted_paths(str, line, session = Session.existing)
          return nil if str.match?(/['"]/) || !line.end_with?(str)

          before = line[0, line.length - str.length]
          return nil unless before.match?(/(?<![\w:]):['"]\z/) ||
            ((m = before.match(/(?:\A|[\s;(.])(\w+)[\s(]+(?:[^'"]*,\s*)?['"]\z/)) && CONTEXTS[:knobs].include?(m[1].to_sym))
          knob_paths(str, session)
        end

        # The path typed without quotes, +str+ (`:lead/`), as it has to be written,
        # and as far as Tab gets with it (`:"lead/`), or nil for no path.
        def self.quote_path(str, session = Session.existing)
          return nil unless str.match?(%r{\A:\w+/})

          found = knob_paths(str.delete_prefix(':'), session) or return nil
          common = found.reduce { |a, b| a[0, a.each_char.zip(b.each_char).take_while { |x, y| x == y }.length] }
          ":\"#{common}#{'"' if found.length == 1 && !common.end_with?('/')}"
        end

        # Puts +text+ in place of the word +str+ before Reline's cursor.
        def self.replace_word(str, text)
          return false unless defined?(::Reline) && !::Reline.autocompletion

          editor = ::Reline.core.line_editor
          line = editor.current_line
          at = editor.byte_pointer
          return false unless line.byteslice(0, at).end_with?(str)
          before = line.byteslice(0, at - str.bytesize) + text
          editor.set_current_line(before + line.byteslice(at..), before.bytesize)
          true
        end

        # +line+ up to the cursor, where Reline's word +str+ ends.
        def self.to_cursor(line, str)
          return line if line.end_with?(str) || !defined?(::Reline) || !::Reline.respond_to?(:point) || ::Reline.point.to_i > line.bytesize
          line.byteslice(0, ::Reline.point)
        end

        # Commands whose string argument names a file: Tab inside the
        # quotes completes paths (the maintainer's UI note, 2026-11-21,
        # after typing an sf2 path by hand: "Would like tab completion
        # and/or a filesystem navigator for loading fonts").  The document
        # loaders' file readers (GraphIO::Registry::FILE_METHODS) and the
        # console's own.
        PATH_COMMANDS = (GraphIO::Registry::FILE_METHODS.to_a + %i[read write play bg rec_audio soundfont loops mod_import tracker_import mod_samples Sample]).freeze

        # At most this many paths are offered for one Tab.
        PATH_LIMIT = 200

        # Paths completing +str+ (a word Reline completes) when +line+ has
        # it inside an open quote given to a PATH_COMMANDS method
        # (`sf2('/usr/share/so<Tab>`, `read "tmp/a`, `Sample['dr`): the
        # directory's entries starting with the word's last part,
        # directories ending in a slash; nil otherwise.  The file system is
        # read only here, on Tab (never per keystroke, never on the render
        # path).
        def self.paths_for(str, line)
          str = str.to_s
          return nil if str.match?(/['"]/)
          line = to_cursor(line.to_s, str)
          return nil unless line.end_with?(str)
          before = line[0, line.length - str.length]
          m = before.match(/(?:\A|[\s;(=.,\[])(\w+)(?:\s+|\s*\(\s*|\[\s*)(?:[^'"()]*,\s*)?(['"])\z/) or return nil
          return nil unless PATH_COMMANDS.include?(m[1].to_sym)

          slash = str.rindex('/')
          dir = slash ? str[0..slash] : ''
          base = slash ? str[(slash + 1)..] : str
          fsdir = dir.empty? ? '.' : File.expand_path(dir)
          # (a font command's word without a slash: also the names of the
          # fonts on the SoundFont search path, Sampler::FontPath; drum-gen-1)
          fonts = !slash && FONT_COMMANDS.include?(m[1].to_sym) ? font_names(str) : []
          return (fonts.empty? ? nil : fonts) unless File.directory?(fsdir)

          found = fonts + path_entries(fsdir, dir, base)
          # (one directory: its entries, so Reline completes to "dir/"
          # without closing the quote, as it does after a lone candidate)
          if found.length == 1 && found[0].end_with?('/')
            inner = path_entries(File.join(fsdir, File.basename(found[0])), found[0], '')
            found = inner unless inner.empty?
          end
          found.empty? ? nil : found
        rescue SystemCallError
          nil
        end

        # Commands whose bare word may be a SoundFont's name.
        FONT_COMMANDS = %i[sf2 soundfont].freeze

        # Names of installed SoundFonts (Sampler::FontPath.names) starting
        # with +word+, ignoring case.
        def self.font_names(word)
          w = word.downcase
          Sampler::FontPath.names.select { |n| n.downcase.start_with?(w) }.first(PATH_LIMIT)
        rescue StandardError
          []
        end

        # Entries of file system directory +fsdir+ (written +dir+) starting
        # with +base+ (hidden ones only for a dotted +base+), directories
        # ending in a slash.
        def self.path_entries(fsdir, dir, base)
          names = Dir.children(fsdir).select { |n| n.start_with?(base) && (base.start_with?('.') || !n.start_with?('.')) }.sort.first(PATH_LIMIT)
          names.map { |n| File.directory?(File.join(fsdir, n)) ? "#{dir}#{n}/" : "#{dir}#{n}" }
        end

        def call(str, options = {})
          # File paths inside a file command's quotes (Completion.paths_for)
          line = defined?(::Reline) ? ::Reline.line_buffer : nil
          paths = Completion.paths_for(str.to_s, line || str.to_s)
          return paths if paths

          # Knob paths in quotes, and `:lead/` typed without them
          knobs = Completion.quoted_paths(str.to_s, Completion.to_cursor((line || str).to_s, str.to_s))
          return knobs if knobs
          quoted = Completion.quote_path(str.to_s)
          return [] if quoted && Completion.replace_word(str.to_s, quoted)

          # Library heads (L.fx.reverb.<Tab>): their words, walked without
          # running the chain (see Library::Heads.completions)
          heads = Library::Heads.completions(str.to_s)
          return heads if heads

          names = Completion.names_for(str.to_s, line || str.to_s)
          return names if names && Completion.contextual?(str.to_s, line || str.to_s)

          # (Pry's completer evaluates the receiver before a dot, `Tie)` of
          # `seq(Tie).n8<Tab>` too, and Ruby's parser warns about the half
          # expression before the syntax error: pane_keys_spec seed 55214;
          # a receiver that doesn't parse completes nothing there)
          return names || [] unless Completion.receiver_parses?(str.to_s)

          rest = super
          names ? (names + rest).uniq : rest
        end

        # True unless +str+ (a word Reline completes) has a receiver before
        # its last dot that isn't Ruby on its own (Pry's completer would
        # evaluate it, e.g. `Tie)` from `seq(Tie).n8`).
        def self.receiver_parses?(str)
          receiver = str[/\A(.+)\.[^.]*\z/m, 1] or return true
          receiver = receiver.delete_suffix('.') # (`a..b` ranges and `::` paths stay Pry's to judge)
          return true if receiver.empty?
          Prism.parse(receiver).errors.empty?
        rescue StandardError
          true
        end

        # True when +line+ names a command whose names complete +str+.
        def self.contextual?(str, line)
          before = line.to_s[0, line.to_s.length - str.length]
          cmd = before[/(?:\A|[\s;(.])(\w+)[\s(]+(?:[^\s(]*,\s*)?\z/, 1]&.to_sym
          CONTEXTS.any? { |_, cmds| cmds.include?(cmd) }
        end
      end
    end

    extend UI::UIMethods
  end
end
