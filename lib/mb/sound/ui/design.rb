module MB
  module Sound
    module UI
      # `design :bass` (sound-design-nav-1; design/notes/sound_design_ui.md,
      # Design): one command from a track (or an instrument and a clip) to
      # turning its filter.  Makes the track if needed, plays it on MAIN
      # (the maintainer, 2026-10-29: "MAIN always": a design audition is
      # just another part), shows `ui :sound` (fewer panes on small
      # screens: UI.tile_layout_levels) with the inspector on the track's
      # filter and its keys live, and `design off` puts back the screen
      # that was up before.
      module Design
        # What `design` did, printed as one line by the console.
        # +blank+: true when the track is new and design picked the init
        # voice for it (none given).  +keys+: what happened to the keyboards
        # (Arrangement::Keys::Moved).
        # +effects+: what it is where it isn't a track ("bus :verb").
        # +silent+: true where its clip was left silent (#clip_for_you?).
        Opened = Data.define(:track, :instrument, :created, :clip, :played, :knobs, :row, :entry, :blank, :keys, :effects, :silent) do
          def initialize(blank: false, keys: [].freeze, effects: nil, silent: false, **rest)
            super
          end

          def to_s
            what =
              # (said plainly, as a typo would make it: the maintainer's
              # Linux test of M2/M3, note 12; it said only "(new)")
              if created && blank then "no track #{track.inspect}, so this designs a new init voice"
              elsif instrument then "#{instrument} on track #{track.inspect}#{created ? ' (new)' : ''}"
              elsif effects then effects
              else "track #{track.inspect}"
              end
            play = if played then "plays #{clip} on MAIN#{entry.respond_to?(:lands) && entry.lands ? " from #{entry.lands}" : ''}"
                   elsif clip&.start_with?('nothing') then "plays #{clip}"
                   elsif silent then "its clip is silent, the keys play it (bg #{track.inspect} starts it)"
                   else 'playing'
                   end
            k =
              if effects then "every number in it is a knob (knobs #{track.inspect}, :all)"
              elsif knobs.nil? then 'its knobs show once it lands'
              elsif knobs.empty? then 'no knobs yet (Enter on a dim · binds a literal)'
              else "knobs #{knobs.first(5).join(' ')}#{knobs.length > 5 ? " ... (#{knobs.length})" : ''}"
              end
            "design #{track.inspect}: #{what}, #{play}; #{k}#{row ? "; #{row} picked" : ''}#{keys.map { |m| "; #{m}" }.join}"
          end

          include MB::Sound::OneLinePrint # (pp prints the inspect below: Pry results in one line)
          def inspect = "#<#{self}>"
        end

        # The instrument a new track starts from when `design` gets none:
        # the init voice (presets/init.mbg.rb, bin/synths/init_voice.rb).
        BLANK = :init

        # The layouts that are the sound screen (ui :sound, and the tuner's
        # step 3, ui :tuning: the sound screen with the tune strip).
        SOUND_LAYOUTS = %i[sound tuning].freeze

        class << self
          # The last track designed (`design` alone opens it again).  Set
          # back by ui.perf :capture after its temporary track.
          attr_accessor :last

          # The screen up before the first `design` ([:tiles, name], [:band,
          # name], or [:none]), for `design off`.
          attr_reader :before

          # Opens track +name+ for design (see DesignMethods#design), or the
          # effects of a bus or of :master, which play already and take no
          # keyboard.
          # +values+ are an instrument (a Library::Entry or a preset's
          # name) and a clip, in either order.  A keyboard follows it
          # (Arrangement::Keys): the one armed first, the one +keys+ names,
          # or none with +keys+ false.  Returns an Opened.
          def open(name = nil, *values, keys: nil)
            return open_effects(name, values) if Session.current.chain_name?(name || @last)

            keyboard = keyboard_for(keys)
            moved = nil
            r = open_track(name, *values) { |t| moved ||= Session.current.arrangement.design_keys(t, keyboard) } or return r
            moved ||= Session.current.arrangement.design_keys(r.track, keyboard)
            moved.empty? ? r : r.with(keys: moved)
          end

          # #open for the effects of bus +name+ or of the master.
          private def open_effects(name, values)
            name ||= @last
            raise ArgumentError, "design #{name.inspect} takes no instrument or clip: it is #{name == Session::ChainSounds::MASTER ? 'the master' : 'a bus'}, whose effects its own line gives" unless values.empty?
            session = Session.current
            unless session.ui_graphs.key?(name)
              raise ArgumentError, "design #{name.inspect}: #{name.inspect} has no effects yet (#{name == Session::ChainSounds::MASTER ? 'master { |mix| ... }' : "bus(#{name.inspect}) { |sig| ... }"} gives it some)"
            end
            opened(session, name, nil, false, nil, false, nil).with(effects: name == Session::ChainSounds::MASTER ? "the master's effects" : "bus #{name.inspect}")
          end

          # #open but for the keyboard: the block moves it, called with the
          # track's name before its clip starts, so the keys play it at once
          # though the clip waits for its launch point.
          private def open_track(name = nil, *values)
            name ||= @last or raise ArgumentError, "design names a track: design :bass (an existing track), or design :bass, L.inst.dnb.dnb_reese, riff (makes it)"
            raise ArgumentError, "Track names are Symbols (got #{name.inspect})" unless name.is_a?(Symbol)
            session = Session.current
            arr = session.arrangement
            # (a track whose patch was just refused: his patch's error again,
            # not the init voice under its name with only "(new)" to say so;
            # ux-test of live knobs M3, friction 7)
            if arr.tracks[name].nil? && split(values)[1].nil? && (why = arr.failed_track(name))
              raise ArgumentError, "#{why}: fix it and run track #{name.inspect} again, or design #{name.inspect}, :init designs the init voice there"
            end
            # (the track under your hands is a container: its numbers are
            # cells you turn by path; live knobs M1a, Session::Containers;
            # every track's are since M3b, unless Containers.every_track is
            # switched off)
            was_inner = !!session.container?(name)&.inner && arr.tracks.key?(name)
            session.container_track!(name)
            clip, instrument = split(values)
            existing = arr.tracks[name]
            own = existing && own_clip(arr, name, existing)
            created = existing.nil?
            clip_text = nil
            blank = existing.nil? && instrument.nil?
            silent = clip.nil? && !own.nil? && !arr.clip_playing?(name) && clip_for_you?(arr, name)
            if instrument || existing.nil?
              # (a new track without an instrument starts from the init
              # voice: sound-design-2, the maintainer's "Init, based on 2osc
              # morph with optional am/fm/sync")
              instrument ||= BLANK
              unless silent || arr.clip_playing?(name)
                # (the clip it plays next, known now: the track's check
                # builds the instrument for it, and the play below takes
                # that build instead of building it again)
                clip ||= own
                clip, clip_text = preview_for(session, name, instrument) unless clip
                entry = nil
                if clip.nil? # (something else sounds: the keys play it, or a clip)
                  MB::Sound.track(name, instrument) or return nil
                  return opened(session, name, instrument, created, clip_text, false, nil, blank: blank)
                end
                arr.building_for(name, clip) {
                  MB::Sound.track(name, instrument) or return nil
                  yield name
                  entry = start_clip(name, clip, clip_text)
                }
                previewing(session, name, clip, clip_text) if clip_text && entry
                return opened(session, name, instrument, created, clip_text || clip_name(clip), true, entry, blank: blank)
              end
              MB::Sound.track(name, instrument) or return nil
            end
            tr = arr.tracks[name]
            clip ||= tr && own_clip(arr, name, tr)
            played = (!silent && !arr.clip_playing?(name)) || values.any? { |v| v.is_a?(Sequence::Clip) || v.is_a?(Sequence::Kit) }
            if clip.nil?
              clip, clip_text = played ? preview_for(session, name, instrument) : [tr&.clip, arr.design_preview_playing(name)]
              return opened(session, name, instrument, created, clip_text, false, nil, blank: blank) if played && clip.nil?
            end
            yield name if played
            entry = played ? start_clip(name, clip, clip_text) : nil
            previewing(session, name, clip, clip_text) if clip_text && entry
            # (a track already playing opens its inner parameters now, not
            # at its next build: rebuilt, carrying its state, on the next
            # buffer as a designed track's rebuilds land)
            if !played && !was_inner && !instrument && tr
              @last = name
              @open = true
              session.arrangement.open_inner(name)
            end
            arr.keys_ready(name) if silent
            r = opened(session, name, instrument, created, clip_text || clip_name(clip), played, entry, blank: blank)
            silent ? r.with(silent: true) : r
          end

          # True where `design` starts no clip on track +name+, which isn't
          # playing its own: a keyboard is armed on it, so the hands play it, and
          # `bg` is there for the clip (the maintainer, 2026-12-26: "clip started
          # playing again even though I have the kronos").  This is the one
          # place that decides it.  A take keeps the answer in its line; one from
          # before starts the clip, as it did.
          private def clip_for_you?(arr, name)
            return !!Take.replay_choice(:clip, name) if Session.context&.replaying?
            return false unless arr.keyboard_on?(name)
            Take.note_choice(:clip, name, :silent)
            true
          end

          # Plays track +name+ on MAIN as `design` plays a track that isn't
          # playing: its clip, else a phrase for its sound (Phrase), whatever
          # else plays.  Returns [what bg returned, what it plays].
          def play_track(name)
            session = Session.current
            arr = session.arrangement
            tr = arr.tracks[name] or raise ArgumentError, "no track #{name.inspect}"
            clip = own_clip(arr, name, tr)
            text = clip && clip_name(clip)
            preview = !clip
            clip, text = preview_for(session, name, Arrangement::InstrumentPatch.entry_of(tr.patch), always: true) unless clip
            entry = start_clip(name, clip, preview && text)
            previewing(session, name, clip, text) if preview && entry
            [entry, text]
          end

          # Puts back the screen that was up before `design` (ui off when
          # none was).  Returns a line saying so.
          # True while track +name+ is in sound design: opened by `design`
          # (until `design off`), or the track the sound screen inspects
          # (`ui :sound`).  Its rebuilds land on the next buffer when every
          # state carries, else on the next beat (Arrangement#rebuild_track;
          # the maintainer, 2026-10-30/31).
          def designing?(name)
            return false if name.nil?
            return true if @open && @last == name
            # (a control surface's DESIGN focus on the track: its binds land
            # on the next beat too, not the next bar)
            return true if defined?(SurfaceMethods) && SurfaceMethods.current_console&.mapper&.designing?(name)

            t = UI.tiles
            target = Inspect.target
            !!(t&.active? && SOUND_LAYOUTS.include?(t.layout_name) && target.is_a?(Hash) && target[:track] == name)
          rescue StandardError
            false
          end

          def close
            @open = false
            keys = Session.current.arrangement.keys_home
            was = @before
            @before = nil
            kind, name = was
            case kind
            when :tiles, :band
              UI.show(name)
              keep_surface_pane
            else UI.off
            end
            playing = @last && !Session.current.chain_name?(@last) && Session.current.arrangement.clip_playing?(@last) ? "; #{@last.inspect} plays on (stop #{@last.inspect})" : ''
            "design off: #{kind == :tiles || kind == :band ? "back to ui #{name.inspect}" : 'ui off'}#{playing}#{keys.map { |m| "; #{m}" }.join}"
          end

          private

          # The keyboard `keys:` names, as Arrangement::Keys#design_keys
          # takes it ([its input's name]; nil: the default one; false:
          # none), its MIDI opened if nothing reads it yet.
          def keyboard_for(keys)
            return keys if keys.nil? || keys == false || Session.context&.replaying?
            keys = Internal.midi_port_text(keys, :in) || raise(ArgumentError, "keys: no MIDI input matches #{keys.inspect}") if keys.is_a?(Regexp)
            name = Session.current.arrangement.keyboard_named(keys)
            MB::Sound.send(:attach_session_midi, Session.current, name)
            [name]
          end

          # The Opened for track +name+ just opened, with the inspector on it.
          def opened(session, name, instrument, created, clip_text, played, entry, blank: false)
            @last = name
            @open = true

            Inspect.target = { track: name, node: nil }.freeze
            show_screen
            info = Inspect::Gatherer.new.call(session, Inspect.target) rescue nil
            info = nil unless info&.track == name # (not playing yet: it lands at its launch point)
            row = info&.selected && "#{Inspect::SECTION_TITLES[info.selected.section] || 'row'} #{info.selected.label}"
            Opened.new(track: name, instrument: instrument_name(instrument), created: created, clip: clip_text, played: played,
                       knobs: info ? info.knobs : nil, row: row, entry: entry, blank: blank)
          end

          # [clip, instrument] from design's values.
          def split(values)
            clip = instrument = nil
            values.each do |v|
              if v.is_a?(Sequence::Clip) || v.is_a?(Sequence::Kit) || (v.is_a?(Library::Entry) && (v.kind == :clip || v.kind == :generator))
                raise ArgumentError, 'design: give it one clip (got two)' if clip
                clip = v.is_a?(Library::Entry) ? v.call : v
              else
                raise ArgumentError, 'design: give it one instrument (got two)' if instrument
                instrument = v
              end
            end
            [clip, instrument]
          end

          # Track +tr+'s clip, unless it is only a phrase `design` played on
          # it: that is no clip of the track's.  (A take from before phrases
          # took it for one: its replay does.)
          def own_clip(arr, name, tr)
            return tr.clip if tr.clip.nil? || (Session.context&.replaying? && !Take.replay_choice(:phrase, name))
            arr.design_previewed?(name, tr.clip) ? nil : tr.clip
          end

          # What `design` plays on track +name+ with no clip, as [clip, the
          # text saying so]: a phrase for its sound (Phrase), or [nil, why]
          # while anything else sounds (+always+: then too).  A take keeps
          # which in its line; one from before phrases played the sound's
          # role's note, and its replay does.
          def preview_for(session, name, instrument, always: false)
            if Session.context&.replaying?
              style = Take.replay_choice(:phrase, name) or return default_clip_text(name, instrument)
            else
              style = always || quiet?(session, name) ? phrase_style(session, name, instrument) : :none
              Take.note_choice(:phrase, name, style)
            end
            return [nil, "nothing yet: the keys play it, or bg #{name.inspect}, clip"] if style == :none
            made = Phrase.make(style)
            [made.clip, made.text]
          end

          # Plays +clip+ on track +name+: at its launch point, or a phrase
          # (+phrase+ its text) at once.
          def start_clip(name, clip, phrase)
            return MB::Sound.bg(name, clip) if !phrase || (Session.context&.replaying? && !Take.replay_choice(:phrase, name))
            MB::Sound.bg(name, clip, on: :now)
          end

          # True while no other player sounds in +session+ and no key is
          # down.
          def quiet?(session, name)
            others = session.sounding_names.reject { |n| n == name || n == session.phrase_watched || Session::Name.monitored(n) || session.arrangement.resting?(n) }
            others.empty? && session.held_notes.empty?
          end

          def phrase_style(session, name, instrument)
            tr = session.arrangement.tracks[name]
            entry = instrument.is_a?(Library::Entry) ? instrument : (instrument.nil? && tr ? Arrangement::InstrumentPatch.entry_of(tr.patch) : nil)
            Phrase.style_of(name, entry, words: instrument_name(instrument) || entry&.name, graph: -> { session.arrangement.idle_graph(name) if instrument.nil? && tr })
          end

          # Notes that +clip+ plays on track +name+ as its preview, which
          # the first note from anywhere else stops (a note preview from an
          # old take plays until `arm`, as it did).
          def previewing(session, name, clip, text)
            session.arrangement.design_preview(name, clip, text)
            replaying = Session.context&.replaying?
            return if replaying && !Take.replay_choice(:phrase, name)
            over = replaying ? Take.replay_choice(:phrase_over, name) : session.phrase_watched
            if over && over != name # (another track's phrase makes way)
              Take.note_choice(:phrase_over, name, over) unless replaying
              session.drop_phrase
            end
            session.watch_phrase(name) { |n|
              session.controls_say("\e[2mdesign's phrase on #{n.inspect} stops for what you play (bg #{n.inspect} plays it again)\e[0m") unless session.midi_replaying?
            }
          end

          # The preview of a take from before phrases: the track's role's note (PatchRender.ROLES,
          # from the track's and the instrument's names), a half note looping.
          def default_clip(name, instrument)
            row = PatchRender.role_of("#{name} #{instrument_name(instrument)}")
            note = Note.new(row[:note])
            [MB::Sound.seq(note, key: nil).n2.loop, note.name]
          end

          # [default_clip's clip, the text saying so].
          def default_clip_text(name, instrument)
            clip, note = default_clip(name, instrument)
            [clip, "#{note} (its role's note)"]
          end

          def instrument_name(v)
            case v
            when nil then nil
            when Library::Entry then v.name
            else v.respond_to?(:library_entry) && v.library_entry ? v.library_entry.name : v.to_s
            end
          end

          def clip_name(c)
            return 'a clip' unless c
            n = c.respond_to?(:name) ? c.name : nil
            n ? n.to_s : 'its clip'
          end

          # True if a terminal can show the screen (the tiles' REPL is one).
          def terminal?
            $stdout.tty? || !UI.tiles.nil? || !UI.screen.nil?
          rescue StandardError
            false
          end

          # A connected control surface's pane on the screen design shows
          # (SurfaceMethods::Console#show_pane).
          def keep_surface_pane
            SurfaceMethods.current_console&.show_pane if defined?(SurfaceMethods)
          rescue StandardError => e
            Internal.console_puts("design: the surface pane: #{e.message}")
          end

          # ui :sound, remembering the screen before the first design, with
          # the inspector focused and its keys live.
          def show_screen
            # (no terminal, e.g. a script or a pipe: the track is set up and
            # plays; `ui :sound` shows it in a terminal)
            return nil unless terminal?
            t = UI.tiles
            now =
              if t&.active? then [:tiles, t.layout_name]
              elsif (b = UI.screen) then [:band, b.layout.name]
              else [:none]
              end
            @before = now unless (now[0] == :tiles && SOUND_LAYOUTS.include?(now[1])) || @before
            screen = UI.show(TunerScreen.design_layout)
            # (a connected control surface keeps its pane: the maintainer,
            # 2026-12-14, "design should have a surface panel if there is a
            # surface"; before the inspector takes the focus, so the pane
            # goes beside the REPL)
            keep_surface_pane
            screen.enter(:inspector) if screen.respond_to?(:enter) && screen.respond_to?(:tiler) && screen.tiler.layout.panes.include?(:inspector)
            screen
          end
        end
      end

      # The console's `design` (MB::Sound extends itself with it).
      module DesignMethods
        # Opens a track for sound design: `design :bass` shows `ui :sound`
        # on track :bass's voice with the inspector on its filter (its
        # keys live: s f a o x jump to SOURCE FILTER AMP MOD FX, arrows
        # turn, Enter types or binds, P the panel), playing it on MAIN if
        # it isn't playing (with a keyboard armed on it, you play it, and
        # `bg` starts its clip).  `design :bass, L.inst.dnb.dnb_reese, riff`
        # makes the track with that instrument first (either order; any
        # instrument `track` takes; a new track without one starts from the
        # init voice, `preset :init`), and plays riff (else its clip, else a
        # phrase for its sound in the session's key, until the first note
        # from anywhere else; nothing while something else plays).  `design` alone opens the last one again; `design
        # off` puts back the screen that was up before.  Returns what it
        # did (one line).
        #
        # The keyboard follows: the one armed first plays the track, and
        # the panel of a device whose panel goes with its keys turns it,
        # until `design off` gives them back to the tracks armed on them.
        # Other keyboards stay where they are.  `keys:` names another
        # keyboard for this time, as arm's `input:` does, or leaves them all
        # with false.  With none armed nothing moves: the on-screen keyboard
        # and clips play the track.
        #
        #     bass = seq(E1, E1, G1, A1).n8.loop
        #     design :bass, L.inst.dnb.dnb_reese, bass
        #     design :lead              # a new track on the init voice
        #     design :bass, keys: 'nanoKEY'   # that one, the others stay
        #     design :bass, keys: false       # the keys stay where they are
        #     design off
        def design(name = nil, *values, keys: nil)
          return UI::Design.close if name == :off || name == false
          UI::Design.open(name, *values, keys: keys)
        end
      end
    end

    extend UI::DesignMethods
  end
end
