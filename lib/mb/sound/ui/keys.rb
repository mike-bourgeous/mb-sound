module MB
  module Sound
    module UI
      # The key table (ux-1 round 3, pattern C): every UI key, what it
      # does in each mode, and what it does where the tiled screen isn't up
      # (the band, no UI), in one place.  The `?` overlay, `help :ui`
      # (Tiles::KEY_HELP), and the specs read it, so they can't drift.
      #
      # Keymaps: MB::Term::Input::Router::NAV (the Router's own), NAV_EXTRA
      # (mb-sound's NAV keys), Keyboard::KEYMAP (KEYS mode), the REPL's
      # direct keys (REPL_DEFAULTS, minus what the user's inputrc binds,
      # plus `ui.bind`), and doc lines for keys the Router reads itself.
      #
      #     ui.bind ['k', :ctrl], :keys      # Ctrl-K: KEYS (instead of kill to end of line)
      #     ui.bind [:f5], :zoom, mode: :nav
      #     ui.unbind ['k', :ctrl]
      module Keys
        Keymap = MB::Term::Input::Keymap

        # NAV keys of mb-sound's own panes (after Router::NAV).
        NAV_EXTRA = Keymap.new(:tiles) do
          group 'Jump'
          on 'i', :jump, :repl, help: 'into: REPL i, KEYS k, tracks t, meters e', label: 'i k t e'
          on 'k', :jump, :keyboard, help: 'into: REPL i, KEYS k, tracks t, meters e', label: ''
          # (K as the docs and the keyboard pane's hint say; panel round 2,
          # K16/N7: "K: not a NAV key" in :studio, and the next letters
          # went to NAV)
          on 'K', :keys, help: 'KEYS: the keyboard (put in below the REPL if missing; F2 too)'
          on 't', :jump, :tracks, help: 'into: REPL i, KEYS k, tracks t, meters e', label: ''
          on 'e', :jump, :meters, help: 'into: REPL i, KEYS k, tracks t, meters e', label: ''
          on 'h', :jump, :tuner, help: 'the tuner (hand-tuning: pick a reference, then a synth; opens it when not on screen)'
          doc 'a b ...', "a pane's letter (by its number in NAV)"
          group 'Modes'
          on ' ', :pause, help: 'play / pause (starts the flow if nothing played yet)', label: 'Space'
          on 'm', :messages, help: 'messages (warnings) pane, again: away'
          on 'f', :show_fps, help: 'frame rate on the status line'
          on '#', :ui_note, help: 'a UI note for the next refinement round (a prompt; ui.notes lists them)'
          on '?', :key_help, help: 'this help (a key listed here closes it and acts)'
          doc 'Ctrl-]', 'back to where NAV came from (REPL, KEYS, a prompt)'
          # (one row with Ctrl-Z: the overlay keeps its height)
          on 'q', :ui_off, help: 'close the screen (ui off), hide it (the set plays on; Ctrl-Z or ui: back)', label: 'q Ctrl-Z'
        end

        # Jump letters of the built-in panes (pane name => letter, as bound
        # in NAV_EXTRA); other pane kinds declare theirs with
        # `jump 'a'` (UI::PaneKeys).  #check_jumps keeps them all clear of
        # NAV's keys and each other.
        JUMPS = NAV_EXTRA.entries.select { |b| b.action == :jump }.to_h { |b| [b.args[0], b.chord[0]] }.freeze

        # Letters a jump may not take: every key NAV binds (Router::NAV,
        # NAV_EXTRA but jumps; Ctrl-W reads the same keys once).
        def self.reserved_letters
          maps = [MB::Term::Input::Router::NAV, NAV_EXTRA]
          maps.flat_map { |m| m.entries.reject { |b| b.action == :jump }.map(&:chord) }.select { |k, mods| k.is_a?(String) && mods.empty? }.map(&:first).uniq.sort
        end

        # Problems with jump letters ({name => letter} of panes' declared
        # jumps): reserved letters and letters claimed twice.  Empty when
        # all is well.
        def self.check_jumps(declared)
          out = []
          reserved = reserved_letters
          all = JUMPS.to_a + declared.to_a
          all.each { |name, l| out << "#{name.inspect}'s jump #{l.inspect} is a NAV key" if reserved.include?(l) }
          all.group_by(&:last).each { |l, list| out << "jump #{l.inspect} is claimed by #{list.map { |n, _| n.inspect }.uniq.join(' and ')}" if list.map(&:first).uniq.length > 1 }
          out
        end

        # Direct REPL keys (scrolling without NAV), each taken only when
        # the user's inputrc doesn't bind it (MB::Term::Input::RelineKeys.user_bound?).
        REPL_DEFAULTS = Keymap.new(:repl) do
          group 'REPL'
          on [:page_up, :alt], :scroll, :page_up, help: 'scroll the REPL back, forward (typing: back to live)'
          on [:page_down, :alt], :scroll, :page_down, help: 'scroll the REPL back, forward (typing: back to live)'
        end

        # Keys of focused panes that several kinds share, for help :ui
        # (the `?` overlay lists the focused pane's own keys instead).
        PANE_DOCS = Keymap.new(:pane_docs) do
          group 'Focused panes'
          doc PlotLook::KEY, "a plot pane (scope, spectrum, plot): its next look (#{PlotLook::CYCLE.first(3).join(', ')}, ...; ui.look)"
        end

        # Keys the Router reads itself in the REPL (doc lines).
        REPL_DOCS = Keymap.new(:repl_docs) do
          group 'REPL'
          doc 'Ctrl-]', 'NAV (Ctrl-] again: back)'
          doc 'Ctrl-W then a NAV key', 'that one NAV action, then back (Ctrl-W Ctrl-W: the last pane)'
          doc 'F2', 'KEYS (the keyboard pane)'
          doc 'Ctrl-BkSp Ctrl-Del', 'delete the word before, after the cursor'
          doc 'Ctrl-S-Del', 'delete to the end of the line'
          doc 'Up Down', 'history in the order lines ran, as on the screen (repeats too); a recalled line edited but not run stays as it ran (UI::ReplHistory)'
          doc 'PgUp PgDn', 'the previous, next line in that history starting with the text before the cursor (an empty line: as Up, Down); Up and Down go on from there (Reline\'s history-search; your inputrc decides)'
          doc 'Alt-Up Alt-Down', 'step the number at the cursor and run the line again (UI::NudgeKeys)'
          doc 'Alt-S-Up/Down Ctrl-Alt-Up/Down', 'a fine step (one more decimal), a coarse step (10)'
          doc 'Alt-S-Left/Right', 'the cursor to the previous, next number'
          doc 'Tab Down (L. list)', 'into the library list typing L. shows (UI::LibraryPopup): Up Down PgUp PgDn move, Enter or Tab put it on the line, Esc back; until then Enter runs the line, Up is history'
          doc 'Ctrl-C Ctrl-Z', 'interrupt, hide the tiles'
        end

        # The one-shot NAV (Ctrl-W, the Router's :once; doc lines).
        ONCE_DOCS = Keymap.new(:once) do
          group 'Ctrl-W then (one NAV key, then back)'
          doc 'any NAV key', 'that action, then back where you were (z zooms, u undoes, ...)'
          doc 'arrows Tab 1-9 p', 'focus a pane and go into it, as Enter would'
          doc 'a k t e i ...', 'jump into that pane'
          doc 'q', 'close the screen, as NAV q (ui off)'
          doc 'Ctrl-W', 'the pane focused before, gone into (again: back)'
          doc 'Ctrl-]', 'stay in NAV'
          doc 'Esc', 'back, nothing done'
          doc 'other keys', 'this overlay (a key listed here then acts once)'
        end

        # Step entry's keys (StepEntry reads them; doc lines).
        STEP_DOCS = Keymap.new(:step) do
          group 'Step entry'
          doc 'z x c v ...', 'a note (several at once: a chord)'
          doc '1-7', 'whole .. 64th'
          doc '8 9', 'dotted, triplet'
          doc 'r t', 'rest, tie'
          doc 'a `', 'accent, slide the last step'
          doc 'BkSp Del', 'undo a step, clear'
          doc 'p', 'play the clip'
          doc 'w', 'swap it into the armed tracks'
          doc 'Enter', 'done: its Ruby on the REPL line'
          doc 'Tab', 'back to playing'
          doc 'Ctrl-]', 'NAV (Ctrl-] again: back)'
        end

        # Script screens' keys (bin/ scripts' --ui; items 42, 43): the
        # Router's :play state consults them first (Tiles.new(play_keys:)),
        # each binding an action the script handles (Tiles' on_action:).
        # Repeats act like presses (a held Left keeps stepping, kitty
        # repeat events too); releases are ignored.  One rule per screen
        # kind for Esc: song screens quit, synth and effect screens send
        # all notes off (twice: all sound off).
        SONG_SCREEN = Keymap.new(:song_screen) do
          group 'Song'
          on ['q', 'Q', :escape], :quit, help: 'quit (also Ctrl-C)', label: 'q Esc'
          on ' ', :pause, help: 'pause, play on'
          on :left, :bar_back, help: 'back, forward a bar (first press: to this bar\'s start; held: keeps going)', label: 'Left Right'
          on :right, :bar_forward, help: 'back, forward a bar (first press: to this bar\'s start; held: keeps going)', label: 'Left Right'
          on ['[', :up], :section_prev, help: 'previous, next section', label: '[ ] Up Down'
          on [']', :down], :section_next, help: 'previous, next section', label: '[ ] Up Down'
          on :page_up, :scene_prev, help: 'previous, next scene', label: 'PgUp PgDn'
          on :page_down, :scene_next, help: 'previous, next scene', label: 'PgUp PgDn'
          on 'r', :reconnect, help: 'reconnect now, while audio is gone (it also tries by itself)'
          doc 'Ctrl-] F2', 'NAV (zoom a pane, ...), the keyboard'
        end

        SYNTH_SCREEN = Keymap.new(:synth_screen) do
          group 'Synth'
          on ['q', 'Q'], :quit, help: 'quit (also Ctrl-C)', label: 'q'
          on :escape, :panic, help: 'all notes off (again: all sound off)'
          on ' ', :pause, help: 'pause, play on'
          doc 'Ctrl-] F2', 'NAV (zoom a pane, ...), the keyboard'
        end

        # bin/play.rb's player screen (play-ui-1; MB::Sound::Player acts on
        # them: Player::ACTIONS).
        PLAYER_SCREEN = Keymap.new(:player_screen) do
          group 'Player'
          on ['q', 'Q', :escape], :quit, help: 'quit (also Ctrl-C)', label: 'q Esc'
          on ' ', :pause, help: 'pause, play on (a 5 ms fade; on from the next sample)'
          on :left, :seek_back, help: 'back, forward 5 s (a module: a bar)', label: 'Left Right'
          on :right, :seek_forward, help: 'back, forward 5 s (a module: a bar)', label: 'Left Right'
          on [:up, '[', [:left, :shift]], :jump_back, help: 'back, forward 30 s (a module: a section)', label: 'Up Down [ ]'
          on [:down, ']', [:right, :shift]], :jump_forward, help: 'back, forward 30 s (a module: a section)', label: 'Up Down [ ]'
          on ['-', '_', '9'], :volume_down, help: 'volume down, up 2 dB (0 dB at most)', label: '- + (9 0)'
          on ['+', '=', '0'], :volume_up, help: 'volume down, up 2 dB (0 dB at most)', label: '- + (9 0)'
          on ['n', '>', :page_down], :next_item, help: 'next, previous file (p: the start first)', label: 'n p'
          on ['p', '<', :page_up], :prev_item, help: 'next, previous file (p: the start first)', label: 'n p'
          on :home, :restart, help: 'back to the start'
          on '?', :help, help: 'these keys'
          doc 'Ctrl-]', 'NAV (zoom a pane, ...)'
        end

        # bin/midi's chart screens (MB::Sound::MidiViewer acts on them:
        # MidiViewer::ACTIONS).
        MIDI_SCREEN = Keymap.new(:midi_screen) do
          group 'MIDI chart'
          on ['q', 'Q', :escape], :quit, help: 'quit (also Ctrl-C)', label: 'q Esc'
          on '?', :help, help: 'these keys'
          doc 'Ctrl-]', 'NAV (zoom a pane, ...)'
        end

        # bin/record.rb's screen (MB::Sound::InputRecorder acts on them:
        # InputRecorder::ACTIONS).
        RECORDER_SCREEN = Keymap.new(:recorder_screen) do
          group 'Recorder'
          on ' ', :record, help: 'record or pause (resuming into the same file)'
          on 's', :finish, help: 'finish the file (Space then starts another)'
          on :enter, :arm, help: 'arm (or disarm) this input'
          on 'p', :arm_pair, help: 'arm the pair (1-2, 3-4, ...), or disarm it'
          on :up, :up, help: 'move', label: 'Arrows'
          on :down, :down, help: 'move', label: 'Arrows'
          on :left, :left, help: 'move', label: 'Arrows'
          on :right, :right, help: 'move', label: 'Arrows'
          on 'n', :name_next, help: 'name the next file, or a folder/ to go to (empty: by input and time)'
          on 'a', :auto_split, help: 'auto-split (a file for each sound), or one file'
          on [',', '<'], :threshold_down, help: 'level that starts a sound: 3 dB down, up', label: '< >'
          on ['.', '>'], :threshold_up, help: 'level that starts a sound: 3 dB down, up', label: '< >'
          on 'k', :keep, help: 'keep the last 20 s (of the armed inputs, recorded or not)'
          on ['+', '='], :zoom_in, help: 'zoom the waveforms', label: '- +'
          on ['-', '_'], :zoom_out, help: 'zoom the waveforms', label: '- +'
          on 'c', :clear, help: 'clear the held peaks'
          on ['q', 'Q', :escape], :quit, help: 'quit (also Ctrl-C; an open file is finished)', label: 'q Esc'
          on '?', :help, help: 'these keys'
          doc 'Ctrl-]', 'NAV (zoom a pane, ...)'
        end

        # A screen's status-line hints from its keymap ("q Esc quit  Space
        # pause ..."): the first words of each help line.
        # Kept per keymap until its bindings change (the status line reads
        # them every frame; sd-ux-fixes-1: about 11k objects/s of the idle
        # inspector's 145k).
        def self.hints(map)
          groups = map.help_groups
          hit = HINTS[map]
          return hit[1] if hit && hit[0].equal?(groups)
          text = groups.flat_map { |_, lines| lines.map { |k, what| "#{k} #{what.split(/[(;]/).first.strip}" } }.join('  ').freeze
          HINTS[map] = [groups, text].freeze
          text
        end

        # .hints by keymap (identity, weak): [help groups, text].
        HINTS = ObjectSpace::WeakMap.new

        # What the UI keys do where the tiled screen isn't up: [key, in the
        # band, with no UI].  Every key the tiles read from the REPL has a
        # row (a spec checks), so none is dropped silently in another mode.
        ELSEWHERE = [
          ['Ctrl-]', 'the band\'s tiled screen, in NAV', 'the tiled screen, in NAV'],
          ['F2', 'KEYS (the tiled :keys screen)', 'KEYS (the tiled :keys screen)'],
          ['Ctrl-W', 'Reline: delete a word (in the tiles: one NAV key)', 'Reline: delete a word'],
          ['Alt-PgUp Alt-PgDn', 'the terminal\'s own (scrollback: Shift-PgUp)', 'the terminal\'s own'],
          ['Up Down PgUp PgDn', 'history in the order lines ran; PgUp PgDn: lines starting with the text before the cursor', 'history in the order lines ran; PgUp PgDn: lines starting with the text before the cursor'],
          ['Ctrl-BkSp Ctrl-Del', 'delete the word before, after', 'delete the word before, after'],
          ['Ctrl-S-Del', 'delete to the end of the line', 'delete to the end of the line'],
          ['Alt-Up Alt-Down', 'step the number at the cursor, run the line again (Esc then Up/Down within 0.5 s too)', 'step the number at the cursor, run the line again (Esc then Up/Down within 0.5 s too)'],
          ['Alt-S-Left/Right', 'the cursor to the previous, next number', 'the cursor to the previous, next number'],
          ['Tab Down (L. list)', 'into the library list (Enter while typing runs the line)', 'into the library list (Enter while typing runs the line)'],
          ['Ctrl-C', 'interrupt', 'interrupt'],
          ['Ctrl-Z', 'nothing (the band stays; ui off)', 'nothing (Reline ignores it)'],
        ].freeze

        class << self
          # Users' bindings by mode (:repl, :nav), from #bind.
          def user
            @user ||= { repl: Keymap.new(:user_repl) { group 'Yours' }, nav: Keymap.new(:user_nav) { group 'Yours' } }
          end

          # The REPL keymap a tiled screen's Router consults before Reline:
          # REPL_DEFAULTS not bound in the user's inputrc, plus #bind's.
          # Rebuilt by #rebuild (after #bind); +config+ a Reline::Config
          # (specs pass one read from a temporary INPUTRC).
          def repl_keymap(config: :default)
            @repl_keymap = nil if config != :default
            @repl_keymap ||= build_repl(config)
          end

          # The default keys the user's inputrc took (Keymap entries).
          def skipped = @skipped || []

          # Binds +key+ (as for Keymap#on: 'x', [:f5], ['k', :ctrl]) to
          # +action+ (a Tiles action: :keys, :zoom, :scroll, :panic, ...)
          # with +args+ in +mode+ (:repl, the default, or :nav).  A REPL key
          # the user's inputrc binds still binds (you asked), with a note.
          # Returns a note String.
          def bind(key, action, *args, mode: :repl, help: nil)
            map = user.fetch(mode) { raise ArgumentError, "ui.bind modes are :repl and :nav (got #{mode.inspect})" }
            k = key.is_a?(Array) ? MB::Term::Input::Key.of(*key) : MB::Term::Input::Key.of(key)
            raise ArgumentError, "#{Keymap.chord_name(k.chord)} is the NAV key; it stays" if k.chord == MB::Term::Input::Router::NAV_KEY.chord
            map.on(key.is_a?(Array) && key.length == 1 ? key[0] : key, action, *args, help: help || action.to_s.tr('_', ' '))
            rebuild
            note = "#{Keymap.chord_name(k.chord)} -> #{action}#{args.empty? ? '' : " #{args.map(&:inspect).join(', ')}"} (#{mode})"
            note += '; your inputrc binds it too, the UI takes it in the tiles' if mode == :repl && MB::Term::Input::RelineKeys.user_bound?(k)
            note
          end

          # Removes a #bind binding.
          def unbind(key, mode: :repl)
            user.fetch(mode).off(key.is_a?(Array) && key.length == 1 ? key[0] : key)
            rebuild
            self
          end

          # Rebuilds the REPL keymap in place (live Routers see it).
          def rebuild
            fresh = build_repl(:default)
            if @repl_keymap
              @repl_keymap.entries.each { |b| @repl_keymap.off(b.keys) }
              fresh.entries.each { |b| @repl_keymap.on(b.keys, b.action, *b.args, help: b.help) }
            else
              @repl_keymap = fresh
            end
            self
          end

          # Key-table groups for +mode+ (:repl, :nav, :once, :grab, :step).
          def groups(mode)
            case mode
            when :repl then merge(repl_keymap.help_groups, REPL_DOCS.help_groups)
            when :nav then merge(MB::Term::Input::Router::NAV.help_groups, NAV_EXTRA.help_groups, user[:nav].help_groups)
            when :once then ONCE_DOCS.help_groups
            when :grab then Keyboard::KEYMAP.help_groups
            when :step then STEP_DOCS.help_groups
            else raise ArgumentError, "Key table modes are :repl, :nav, :once, :grab, :step (got #{mode.inspect})"
            end
          end

          # The key table by mode, for help :ui ({mode => groups}).
          # +live+ false lists the REPL's default keys without reading the
          # inputrc (Tiles::KEY_HELP, built at load time).
          def table(live: true)
            %i[repl nav once grab step].to_h { |m|
              [m, m == :repl && !live ? merge(REPL_DEFAULTS.help_groups, REPL_DOCS.help_groups) : m == :nav ? groups(m) + PANE_DOCS.help_groups : groups(m)]
            }.merge(elsewhere: [['Outside the tiles', ELSEWHERE.map { |k, band, off| [k, band == off ? "band, no UI: #{band}" : "band: #{band}; no UI: #{off}"] }]])
          end

          private

          # Groups with the same title joined (in first-seen order).
          def merge(*lists)
            out = {}
            lists.each { |l| l.each { |g, keys| (out[g] ||= []).concat(keys) } }
            out.to_a
          end

          def build_repl(config)
            map = Keymap.new(:repl) { group 'REPL' }
            @skipped = []
            REPL_DEFAULTS.entries.each do |b|
              key = MB::Term::Input::Key.of(b.chord[0], *b.chord[1])
              taken = config == :default ? MB::Term::Input::RelineKeys.user_bound?(key) : MB::Term::Input::RelineKeys.user_bound?(key, config: config)
              if taken
                @skipped << b
              else
                map.on(b.keys, b.action, *b.args, help: b.help)
              end
            end
            user[:repl].entries.each { |b| map.on(b.keys, b.action, *b.args, help: b.help) }
            map
          end
        end
      end
    end
  end
end
