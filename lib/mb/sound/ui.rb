require 'fileutils'

require_relative 'ui/smooth'
require_relative 'ui/snapshot'
require_relative 'ui/bus_meter'
require_relative 'ui/poll'
require_relative 'ui/inspect'
require_relative 'ui/yielding'
require_relative 'ui/console_yield'
require_relative 'ui/patch_render'
require_relative 'ui/chart_worker'
require_relative 'ui/tone_cycle'
require 'mb/term'
require_relative 'ui/canvas'
require_relative 'ui/styled_text'
require_relative 'ui/sections'
require_relative 'ui/density'
require_relative 'ui/listing'
require_relative 'ui/pane'
require_relative 'ui/pane_keys'
require_relative 'ui/plot_look'
require_relative 'ui/turn_gesture'
require_relative 'ui/carried_values'
require_relative 'ui/knob_turns'
require_relative 'ui/panes'
require_relative 'ui/tree_text'
require_relative 'ui/midi_channel_option'
require_relative 'ui/session_panes'
require_relative 'ui/midi_ports_pane'
require_relative 'ui/surface_pane'
require_relative 'ui/midi_chart_panes'
require_relative 'ui/midi_events_pane'
require_relative 'ui/set_panes'
require_relative 'ui/clip_editor'
require_relative 'ui/rack_pane'
require_relative 'ui/wiring_pane'
require_relative 'ui/player_panes'
require_relative 'ui/recorder_panes'
require_relative 'ui/buffer_feed'
require_relative 'ui/sound_panes'
require_relative 'ui/wave_view'
require_relative 'ui/picker'
require_relative 'ui/note_log'
require_relative 'ui/stage_panes'
require_relative 'ui/pane_files'
require_relative 'ui/layout'
require_relative 'ui/follow'
require_relative 'ui/pacer'
require_relative 'ui/terminal_profile'
require_relative 'ui/pane_rates'
require_relative 'ui/frame_rate'
require_relative 'ui/perf'
require_relative 'ui/file_watch'
require_relative 'ui/signals'
require_relative 'ui/band'
require_relative 'ui/reline_guard'
require_relative 'ui/above_prompt'
require_relative 'ui/console'
require_relative 'ui/design'
require_relative 'ui/design_phrase'
require_relative 'ui/tuner'
require_relative 'ui/library_popup'
require_relative 'ui/prompt'
require_relative 'ui/line_widths'
require_relative 'ui/nudge_keys'
require_relative 'ui/repl_history'
require_relative 'ui/messages'
require_relative 'ui/warm_up'
require_relative 'ui/chrome'
require_relative 'ui/keyboard'
require_relative 'ui/keys'
require_relative 'ui/console_keys'
require_relative 'ui/facade'
require_relative 'ui/tiles'
require_relative 'ui/switch'
require_relative 'ui/help_index'

module MB
  module Sound
    # The terminal model every MB::Term::VT.new makes (the REPL pane's
    # ReplHost): mb-term's VT in C (NativeVT) or its Ruby mirror (RubyVT),
    # driving mb-term's VT.native as :cell_grid drives Grid.native.
    Kernels.register :term_vt, c: MB::Term::NativeVT, ruby: MB::Term::RubyVT, group: :fast_term,
      covers: %w[Term::FastTerm::VT],
      check: "a VT is a whole terminal model, not a call a pair can run; mb-term's vt_native_spec.rb compares both states over streams and fuzz"
    Kernels.on_change { |e, mode| MB::Term::VT.native = mode == :ruby ? nil : MB::Term::NativeVT if e.name == :term_vt }
    MB::Term::VT.native = nil if Kernels.mode_of(:term_vt) == :ruby

    # The live terminal UI (design/notes/terminal_ui.md), step 1: a
    # read-only dashboard band above (or below) the console, with Pry
    # unchanged in the scroll region below it.
    #
    # The Session's render thread publishes a frozen Snapshot per buffer
    # (UI::Feed; only while the painter keeps up) and a painter thread draws
    # the panes from snapshots ("snapshots in, cells out"), each at its own
    # rate, into a native cell grid (FastUI::Grid), passing the GVL between
    # panes, and writes only the cells that changed.
    #
    #     ui                    # the default band (transport, form, tracks, queued, meters, scope)
    #     ui :deck              # the taller band with knobs and CPU
    #     ui off                # (or ui :off, ui false)
    #     pane :hi, height: 1 do |c, s| c.puts ['bar ', :dim], [s.stamp, :key] end
    #     layout :mine do cols { pane :transport; pane :hi } end
    #     ui :mine
    #     ui.save               # saves the layout as Ruby (ui :mine loads it next time)
    module UI
      class << self
        # The band on screen (or last shown), or nil.
        attr_reader :band

        # The tiled screen on screen (or last shown), or nil.
        attr_reader :tiles

        # True while `ui.smooth` is on: every-buffer snapshots, frames timed
        # to them, and echo wake (see Facade#smooth).
        def smooth? = Feed.every_buffer && FrameRate.snapshot_timed && Tiles.echo_wake ? true : false

        # The binding the console evaluates in (set before each line by
        # the hook from .install_pry!): the palette evaluates there.
        attr_accessor :console_binding

        # State glyphs (:unicode or :ascii; see UI::GLYPHS).
        attr_accessor :glyphs

        # The layout `ui` shows without a name.
        attr_accessor :default_layout

        # False turns off the console prompt's status (see .prompt_status).
        attr_accessor :prompt_status_enabled
      end
      self.glyphs = ENV['MB_SOUND_UI_GLYPHS'] == 'ascii' ? :ascii : :unicode
      MB::Term::Themes.dir = -> { File.join(UI.layouts_dir, 'themes') }
      self.default_layout = :band
      self.prompt_status_enabled = true
      install_messages! # (only acts while a screen is up; see UI::Messages)

      # The panes by name (built-in and defined with `pane`).
      def self.panes
        @panes ||= [
          Panes::Transport.new, Panes::Form.new, Panes::Tracks.new, Panes::Queue.new,
          Panes::Knobs.new, Panes::Meters.new, Panes::CPU.new, Panes::Scope.new, Panes::Spectrum.new, Panes::Messages.new, Panes::MessageDetail.new, Panes::Page.new, Panes::PlotView.new, Panes::Keyboard.new,
          Panes::Buses.new, Panes::Log.new, Panes::Lane.new, Panes::Clips.new, Panes::ClipDetail.new, Panes::ClipEditor.new, Panes::Racks.new, Panes::RackDetail.new, Panes::Midi.new, Panes::MidiPorts.new, Panes::MidiCCs.new, Panes::MidiNotes.new, Panes::MidiCCHistory.new, Panes::MidiEvents.new, Panes::Surface.new,
          Panes::Inspector.new, Panes::Preview.new, Panes::Code.new, Panes::Picker.new, Panes::Audition.new, Panes::SoundKeys.new, Panes::Render.new, Panes::Wiring.new,
          Panes::Tuner.new, Panes::TuneStrip.new,
          Panes::Stage.new, Panes::Typed.new, Panes::BigScope.new,
        ].to_h { |p| [p.name, p] }
      end

      # The virtual keyboard (one per process; see UI::Keyboard and the
      # `keyboard` pane): its notes go to the current Session's MIDI input
      # through a Keyboard::Link.
      def self.keyboard
        @keyboard ||= Keyboard.new(out: Keyboard::Link.new)
      end

      # The layouts by name (built-in and defined with `layout`; saved ones
      # load when first shown).
      def self.layouts
        @layouts ||= {
          band: Layout.new(:band) {
            cols { pane :transport; pane :form }
            cols { pane :tracks; pane :queue; pane :meters; pane :scope; pane :spectrum, only: :big }
          },
          # (On a big terminal, UI::Density boxes it, grows it to a third of
          # the rows, and adds the `only: :big` panes)
          deck: Layout.new(:deck) {
            cols { pane :transport; pane :form }
            cols { pane :tracks; pane :queue; pane :knobs; pane :messages, only: :big }
            cols { pane :meters; pane :cpu; pane :scope; pane :spectrum, only: :big }
          },
          mini: Layout.new(:mini) {
            cols { pane :transport; pane :form }
          },
          # `vis`, play's live view, --plot, and plotting
          # outputs (play-ui-1: the old text meters gave way to these)
          vis: Layout.new(:vis) {
            cols { pane :meters, width: 34; pane :scope, height: 12 }
          },
          vis_spectrum: Layout.new(:vis_spectrum) {
            cols { pane :meters, width: 34; pane :spectrum, height: 12 }
          },
        }
      end

      # What each built-in layout is for, and the terminal size it wants
      # (help :ui lists them).
      LAYOUT_NOTES = {
        band: ['the default band: transport, form, tracks, queue, meters, scope', '7 rows'],
        deck: ['a taller band with knobs and CPU per part (bigger, boxed, with spectrum and messages from 160x50)', '13 rows'],
        mini: ['one line: transport and form', '1 row'],
        vis: ['master meters beside a big scope: `vis`, play, --plot', '12 rows'],
        vis_spectrum: ['master meters beside a big spectrum: `vis spectrum: true`', '12 rows'],
        tiles: ['the whole screen: the console beside tracks, queue, meters, scope', '80x24 and up'],
        studio: ['tracks | the console over a scope | tabs of meters, knobs, cpu, buses', '120x40 and up'],
        session: ['the set: launch lane, the clip matrix and clip detail, racks and the picked rack drawn, landed changes, buses, MIDI, around the console', '160x45 and up'],
        mixer: ['the mix: buses with input, output, and send meters, the master meters, CPU, the console over a scope', '120x40 and up'],
        keys: ['the console over the keyboard, starting in KEYS mode', '100x30 and up'],
        blank: ['just the console under the one-row transport bar (ui.close :transport: the console alone; NAV, ?, flashes, and messages still show)', 'any size'],
        edit: ['the clip editor (ui.edit :bass): a track\'s clip as a piano roll or a tracker over the console and the clip matrix (80x24: the console alone below)', '80x24 and up'],
        sound: ['sound design: the voice in sections or as a front panel (a track\'s knobs and params to turn), the picked row\'s preview, the graph\'s code, a render of one note, the CUE line, the console below, the library picker beside the tracks; fewer panes on smaller screens (80x24: the panel, its preview, the console, NAV l the picker for a while; the keys pane from 160x50)', '80x24 and up'],
        tuner: ['hand-tuning, steps 1 and 2 (tuner, NAV h): the tuner\'s list of references, then of synths to pair, with lengths, summaries, and scores; the tracks, the CUE line, the console', '80x24 and up'],
        tuning: ['hand-tuning, step 3: ui :sound with the tune strip (the reference, what is heard, refine, the keys: b A/B, R refine, A apply, E retune, # note, w W back to the tuner\'s steps)', '80x24 and up'],
        stage: ['large letters and a thick scope over the console, moved by knobs and cables (big :title, \'Hello\'; help :stage)', '100x40 and up'],
        wall: ['the performance panes at once (tracks, queue, knobs, cpu, the keyboard, meters, scope, spectrum, messages; the set panes are on ui :session), for big terminals', '200x60 and up'],
        show: ['song_script --ui: a big scope and spectrum, no console', '120x40 and up'],
        play: ['synth_script --ui: the keyboard, scope, spectrum, no console', '120x40 and up'],
        player_audio: ['bin/play.rb, a sound file: its overview with the play head, scope, spectrum, meters, file info, playlist', '80x24 and up'],
        player_module: ['bin/play.rb, a tracker module: its pattern rows with a VU per channel, scope, meters, info, playlist', '80x24 and up'],
        player_midi: ['bin/play.rb, a MIDI file: its notes as a piano roll, scope, meters, info, playlist', '80x24 and up'],
        player: ['bin/play.rb, anything else: scope, spectrum, meters, info, playlist', '80x24 and up'],
        midi_ccs: ['bin/midi/midi_cc_chart.rb: the last value of every MIDI controller beside the controller history, over the event log and messages (80x24: the chart over the log)', '80x24 and up'],
        midi_notes: ['bin/midi/midi_note_chart.rb: note velocities by octave and pitch class over the event log and messages', '80x24 and up'],
      }.freeze

      # Every layout `ui` can show, as [name, kind (:band, :tiles, :script),
      # description, size hint, pane names, current?] rows: built-in,
      # defined with `layout`, and saved in .layouts_dir.
      def self.layout_table
        current = screen && (screen.is_a?(Tiles) ? screen.layout_name : screen.layout.name)
        names = (layouts.keys + tile_layouts.keys + show_layouts.keys + saved_layouts).uniq
        names.filter_map do |name|
          l = show_layouts[name] || (layout_named(name) rescue nil) or next
          kind = show_layouts.key?(name) ? :script : l.is_a?(MB::Term::Viewports::Layout) ? :tiles : :band
          panes = l.is_a?(MB::Term::Viewports::Layout) ? l.panes : l.pane_names
          desc, size = LAYOUT_NOTES[name] || [saved_layouts.include?(name) ? "saved in #{layouts_dir}" : 'defined with layout', nil]
          [name, kind, desc, size, panes, name == current]
        end
      end

      # Options saved with layouts (e.g. at: :bottom), by name.
      def self.layout_options
        @layout_options ||= {}
      end

      # The tiled layouts by name (those with a `repl` pane; built-in,
      # defined with `layout`, or saved).
      def self.tile_layouts
        @tile_layouts ||= {
          tiles: MB::Term::Viewports.layout(:tiles, focus: :repl) {
            cols(height: 1) { pane :transport; pane :form }
            cols {
              repl
              rows(width: 46) { pane :tracks; pane :queue, height: 5; pane :meters, height: 6; pane :scope, height: 8 }
            }
          },
          keys: MB::Term::Viewports.layout(:keys, focus: :keyboard) {
            cols(height: 1) { pane :transport; pane :form }
            cols {
              rows { repl; pane :keyboard, height: 8 }
              rows(width: 46) { pane :tracks; pane :queue, height: 5; pane :meters, height: 6 }
            }
          },
          # For big terminals (about 200x60 and up): the performance panes at once (the set panes: ui :session)
          wall: MB::Term::Viewports.layout(:wall, focus: :repl) {
            cols(height: 1) { pane :transport; pane :form }
            cols {
              rows(width: 40) { pane :tracks; pane :queue, height: 8; pane :knobs, height: 10; pane :cpu, height: 10 }
              rows(weight: 3) { repl; pane :keyboard, height: 8 }
              rows(width: 60) { pane :meters, height: 6; pane :scope, height: 14; pane :spectrum, height: 14; pane :messages }
            }
          },
          studio: MB::Term::Viewports.layout(:studio, focus: :repl) {
            cols(height: 1) { pane :transport; pane :form }
            cols {
              rows(width: 32) { pane :tracks; pane :queue, height: 6 }
              rows(weight: 3) { repl; pane :scope, height: 8 }
              tabs :meters, :knobs, :cpu, :buses, width: 34
            }
          },
          # The set at a glance (ux-1 r3 item 32): where it is and what comes,
          # what landed, the clips, buses and sends, MIDI, around the console
          # (ux-r4: the clip matrix and the clip under its cursor below the
          # console, racks with their knobs at the left; racks-v-2: the
          # picked rack instance drawn below them)
          session: MB::Term::Viewports.layout(:session, focus: :repl) {
            cols(height: 1) { pane :transport; pane :form }
            pane :lane, height: 4
            cols {
              rows(width: 40) { pane :racks; pane :rack; pane :log, height: 7 }
              rows(weight: 3) { repl; cols(height: 10) { pane :clips, weight: 3; pane :clip, weight: 2 } }
              rows(width: 40) { pane :meters, height: 6; pane :buses; pane :midi, height: 8 }
            }
          },
          # The clip editor (clip-editor-1): the editor over the console
          # and the clip matrix (`ui.edit :bass`)
          edit: MB::Term::Viewports.layout(:edit, focus: :editor) {
            cols(height: 1) { pane :transport; pane :form }
            pane :editor, weight: 3, min: 8
            cols(weight: 2) { repl; pane :clips, width: 60 }
          },
          # Sound design (sound-design-ui-1): the patch inspector beside
          # the node's preview and the graph's code with the patch's
          # offline render (sound-design-ui-2), the library picker
          # (ui-scaffold-1) and the tracks at the left, the CUE line and the console below at full width
          sound: MB::Term::Viewports.layout(:sound, focus: :repl) {
            cols(height: 1) { pane :transport; pane :form }
            cols(weight: 5) {
              rows(width: 30) { pane :tracks, height: 7; pane :picker }
              rows(weight: 3) { pane :inspector, weight: 3; pane :preview, weight: 2, min: 8 }
              rows(weight: 3) { pane :code; pane :render, weight: 2, min: 8; pane :sound_keys, height: 9 }
            }
            pane :audition, height: 1
            repl weight: 2, min: 8
          },
          # Hand-tuning (hand-tune-3, UI::TunerScreen): the tuner's lists
          # (steps 1 and 2) beside the tracks, the CUE line, the console
          tuner: MB::Term::Viewports.layout(:tuner, focus: :repl) {
            cols(height: 1) { pane :transport; pane :form }
            cols(weight: 5) {
              rows(width: 30) { pane :tracks, height: 7; pane :meters, height: 6; pane :scope }
              pane :tuner, weight: 4
            }
            pane :audition, height: 1
            repl weight: 2, min: 8
          },
          # Step 3: the sound screen with the tune strip
          tuning: MB::Term::Viewports.layout(:tuning, focus: :repl) {
            cols(height: 1) { pane :transport; pane :form }
            pane :tune_strip, height: 2
            cols(weight: 5) {
              rows(width: 30) { pane :tracks, height: 7; pane :picker }
              rows(weight: 3) { pane :inspector, weight: 3; pane :preview, weight: 2, min: 8 }
              rows(weight: 3) { pane :code; pane :render, weight: 2, min: 8; pane :sound_keys, height: 9 }
            }
            pane :audition, height: 1
            repl weight: 2, min: 8
          },
          # Just the console (ui-looks-1, the maintainer, 2026-12-06: "a
          # truly empty layout like `ui :blank` that just has the REPL and
          # _maybe_ the transport bar at the top"): the one-row transport
          # bar over the REPL; `ui.close :transport` leaves the REPL alone
          blank: MB::Term::Viewports.layout(:blank, focus: :repl) {
            pane :transport, height: 1
            repl
          },
          # Pictures over the console (stage-1; help :stage)
          stage: MB::Term::Viewports.layout(:stage, focus: :repl) {
            cols(height: 1) { pane :transport; pane :form }
            pane :stage, weight: 3
            repl weight: 1, min: 5
          },
          # The mix (ux-r4): buses with their input, output, and send
          # meters beside the master's, the console over a scope
          mixer: MB::Term::Viewports.layout(:mixer, focus: :repl) {
            cols(height: 1) { pane :transport; pane :form }
            cols {
              rows(weight: 3) { repl; pane :scope, height: 8 }
              rows(width: 52) { pane :meters, height: 6; pane :buses; pane :cpu, height: 8 }
            }
          },
        }
      end

      # Smaller versions of built-in tiled layouts for UI::Density levels
      # below :big ({ name => { level => layout } }; sound-design-nav-1, the
      # maintainer's "ui :sound with density rules"): the tiles show the
      # one for the screen's level while the layout on screen is one of
      # them as built (a split, a resize, or a pane closed keeps it as the
      # user left it).  `ui.list` names them.
      def self.tile_layout_levels
        @tile_layout_levels ||= {
          **player_layout_levels,
          **tuner_layout_levels,
          **midi_chart_layout_levels,
          **recorder_layout_levels,
          # 80x24: the editor over the console (no clip matrix)
          edit: {
            compact: MB::Term::Viewports.layout(:edit, focus: :editor) {
              cols(height: 1) { pane :transport; pane :form }
              pane :editor, weight: 3, min: 8
              repl weight: 2, min: 4
            },
          },
          sound: {
            # 80x24: the voice (its panel by default), the picked row's
            # preview, the console (NAV l puts the library picker in for a
            # while: Panes::Picker#temporary_rows)
            compact: MB::Term::Viewports.layout(:sound, focus: :repl) {
              cols(height: 1) { pane :transport; pane :form }
              pane :inspector, weight: 3, min: 6
              pane :preview, height: 6
              repl weight: 2, min: 4
            },
            # 120x40: the tracks over the library picker, the voice in
            # sections over its preview, the code over the render, the
            # CUE line, the console (the keys pane only on big screens)
            normal: MB::Term::Viewports.layout(:sound, focus: :repl) {
              cols(height: 1) { pane :transport; pane :form }
              cols(weight: 5) {
                rows(width: 26) { pane :tracks, height: 7; pane :picker }
                rows(weight: 3) { pane :inspector, weight: 3; pane :preview, weight: 2, min: 8 }
                rows(weight: 3) { pane :code; pane :render, weight: 2, min: 8 }
              }
              pane :audition, height: 1
              repl weight: 2, min: 8
            },
          },
        }
      end

      # The tuner's layouts at :compact and :normal (UI::TunerScreen):
      # step 3 is ui :sound's version with the tune strip (one row at
      # 80x24).
      def self.tuner_layout_levels
        {
          tuner: {
            compact: MB::Term::Viewports.layout(:tuner, focus: :repl) {
              cols(height: 1) { pane :transport; pane :form }
              pane :tuner, weight: 3, min: 8
              repl weight: 2, min: 4
            },
            normal: MB::Term::Viewports.layout(:tuner, focus: :repl) {
              cols(height: 1) { pane :transport; pane :form }
              cols(weight: 5) {
                rows(width: 26) { pane :tracks, height: 7; pane :meters }
                pane :tuner, weight: 4
              }
              pane :audition, height: 1
              repl weight: 2, min: 8
            },
          },
          tuning: {
            compact: MB::Term::Viewports.layout(:tuning, focus: :repl) {
              cols(height: 1) { pane :transport; pane :form }
              pane :tune_strip, height: 1
              pane :inspector, weight: 3, min: 6
              pane :preview, height: 5
              repl weight: 2, min: 4
            },
            normal: MB::Term::Viewports.layout(:tuning, focus: :repl) {
              cols(height: 1) { pane :transport; pane :form }
              pane :tune_strip, height: 2
              cols(weight: 5) {
                rows(width: 26) { pane :tracks, height: 7; pane :picker }
                rows(weight: 3) { pane :inspector, weight: 3; pane :preview, weight: 2, min: 8 }
                rows(weight: 3) { pane :code; pane :render, weight: 2, min: 8 }
              }
              pane :audition, height: 1
              repl weight: 2, min: 8
            },
          },
        }
      end

      # Smaller versions of the player screens (bin/play.rb): at 80x24 the
      # row for what plays, the file's view, the meters, and the playlist.
      def self.player_layout_levels
        views = { player_audio: [:overview, 8], player_module: [:pattern, nil], player_midi: [:roll, nil], player: [:scope, nil] }
        views.to_h { |name, (view, h)|
          compact = MB::Term::Viewports.layout(name) {
            pane :now, height: 1
            h ? pane(view, height: h) : pane(view)
            pane(:scope) if h
            cols(height: 6) { pane :meters, weight: 1; pane :playlist, weight: 1 }
          }
          [name, { compact: compact }]
        }
      end

      # Smaller versions of bin/midi's chart screens (MidiViewer): at 80x24
      # the chart over the event log, without the messages (and without the
      # controller history: the chart needs the room).
      def self.midi_chart_layout_levels
        { midi_ccs: 16, midi_notes: 14 }.to_h { |name, h|
          compact = MB::Term::Viewports.layout(name, focus: name) {
            pane name, height: h
            pane :midi
          }
          [name, { compact: compact }]
        }
      end

      # The recorder screen (bin/record.rb) at 80x24: the inputs over the
      # meters and the files.
      def self.recorder_layout_levels
        compact = MB::Term::Viewports.layout(:record) {
          pane :take, height: 1
          pane :inputs
          cols(height: 5) { pane :meters, weight: 1; pane :files, weight: 1 }
        }
        { record: { compact: compact } }
      end

      # Layout +name+ for Density +level+: its smaller version, else the
      # built-in one itself (big terminals), else nil (no versions).
      def self.tile_layout_at(name, level)
        versions = tile_layout_levels[name] or return nil
        versions[level] || tile_layouts[name] || show_layouts[name]
      end

      # Tiled layouts without a console, for scripts' screens (song_script
      # --ui, synth_script --ui; see ScriptRunner and Tiles' repl: :none).
      def self.show_layouts
        @show_layouts ||= {
          # A song: where it is, the tracks, a big scope and spectrum, meters, knobs
          show: MB::Term::Viewports.layout(:show) {
            cols(height: 1) { pane :transport; pane :form }
            cols {
              rows(width: 36) { pane :tracks; pane :queue, height: 6; pane :knobs, height: 8 }
              rows(weight: 3) { pane :scope; pane :spectrum, height: 12 }
              rows(width: 34) { pane :meters, height: 7; pane :cpu; pane :messages, height: 6 }
            }
          },
          # bin/play.rb (MB::Sound::Player; play-ui-1): a row for what plays,
          # the file's own view, the meters, its info, and the playlist
          player_audio: MB::Term::Viewports.layout(:player_audio) {
            pane :now, height: 1
            cols {
              rows(weight: 3) { pane :overview, height: 8; pane :scope; pane :spectrum, height: 10 }
              rows(width: 36) { pane :meters, height: 7; pane :info, height: 10; pane :playlist; pane :messages, height: 5 }
            }
          },
          player_module: MB::Term::Viewports.layout(:player_module) {
            pane :now, height: 1
            cols {
              rows(weight: 3) { pane :pattern; pane :scope, height: 8 }
              rows(width: 36) { pane :meters, height: 7; pane :info, height: 9; pane :form, height: 1; pane :playlist; pane :messages, height: 5 }
            }
          },
          player_midi: MB::Term::Viewports.layout(:player_midi) {
            pane :now, height: 1
            cols {
              rows(weight: 3) { pane :roll; pane :scope, height: 8 }
              rows(width: 36) { pane :meters, height: 7; pane :info, height: 8; pane :playlist; pane :messages, height: 5 }
            }
          },
          player: MB::Term::Viewports.layout(:player) {
            pane :now, height: 1
            cols {
              rows(weight: 3) { pane :scope; pane :spectrum, height: 10 }
              rows(width: 36) { pane :meters, height: 7; pane :info, height: 6; pane :playlist; pane :messages, height: 5 }
            }
          },
          # bin/midi/midi_cc_chart.rb and midi_note_chart.rb (MB::Sound::
          # MidiViewer; midi-charts-1): the chart over the MIDI pane's event
          # log and the messages
          midi_ccs: MB::Term::Viewports.layout(:midi_ccs, focus: :midi_ccs) {
            cols(height: 17) { pane :midi_ccs, width: 66; pane :midi_cc_history }
            cols { pane :midi, weight: 3; pane :messages, width: 36 }
          },
          midi_notes: MB::Term::Viewports.layout(:midi_notes, focus: :midi_notes) {
            pane :midi_notes, height: 15
            cols { pane :midi, weight: 3; pane :messages, width: 36 }
          },
          # bin/record.rb (MB::Sound::InputRecorder; record-inputs-1): what
          # records, every input, and the armed ones' scope and spectrum
          record: MB::Term::Viewports.layout(:record) {
            pane :take, height: 1
            cols {
              pane :inputs, weight: 3
              rows(width: 44) { pane :scope; pane :spectrum, height: 9; pane :meters, height: 7; pane :files, height: 6; pane :messages, height: 4 }
            }
          },
          # A synth or effect: the keyboard, scope, spectrum, meters
          play: MB::Term::Viewports.layout(:play, focus: :keyboard) {
            cols(height: 1) { pane :transport; pane :form }
            cols {
              rows(weight: 3) { pane :scope; pane :spectrum, height: 10; pane :keyboard, height: 10 }
              rows(width: 34) { pane :meters, height: 7; pane :knobs; pane :cpu, height: 7; pane :messages, height: 6 }
            }
          },
        }
      end

      # The tiled layout named +name+ (a MB::Term::Viewports::Layout with a repl
      # pane): defined, built in, or saved.  Raises with suggestions.
      def self.tiles_layout_named(name)
        return canonical_looks(name) if name.is_a?(MB::Term::Viewports::Layout)
        l = layout_named(name)
        raise ArgumentError, "Layout #{name.inspect} has no repl pane, so it shows as a band (`ui #{name.inspect}`); a tiled layout needs `repl`" unless l.is_a?(MB::Term::Viewports::Layout)
        canonical_looks(l)
      end

      # Tiled layout +layout+ with its panes' `look:` options in their
      # canonical names (`look: :scope`, the Braille look's name until
      # ui-looks-1, becomes `look: :braille`, so listings and `ui.save`
      # print the new name); +layout+ itself when nothing changes.
      def self.canonical_looks(layout)
        root = canonical_looks_of(layout.root)
        root.equal?(layout.root) ? layout : layout.with(root: root)
      end

      # (one node of .canonical_looks: a Viewports Pane, Split, or Tabs)
      private_class_method def self.canonical_looks_of(node)
        case node
        when MB::Term::Viewports::Pane
          look = node.opts[:look]
          return node if look.nil?
          name = Plot::Text.look_name(look)
          name == look ? node : node.with(opts: node.opts.merge(look: name))
        when MB::Term::Viewports::Split, MB::Term::Viewports::Tabs
          kids = node.children.map { |c| canonical_looks_of(c) }
          kids.each_with_index.all? { |c, i| c.equal?(node.children[i]) } ? node : node.with(children: kids)
        else
          node
        end
      end

      # Writes layout text +text+ as +name+ in .layouts_dir, unless a file
      # is there that can't be read (ArgumentError).  Returns the path.
      def self.save_layout_text(name, text)
        raise ArgumentError, "Layout names are Symbols (got #{name.inspect})" unless name.is_a?(Symbol)
        dir = layouts_dir
        FileUtils.mkdir_p(dir)
        path = File.join(dir, "#{name}.rb")
        Internal.readable!(path) { check_layout(File.read(path), path) }
        Internal.replace_file(path, "# mb-sound terminal UI layout: `ui #{name.inspect}` shows it (see help :ui)\n#{text}")
        @layout_mtimes&.delete(path)
        path
      end

      # Raises when layout file text +text+ is neither a tiled layout nor a
      # band's.
      private_class_method def self.check_layout(text, path)
        MB::Term::Viewports::Loader.parse(text, path, extra: %i[at color look])
      rescue MB::Term::DataFile::LoadError => e
        LayoutLoader.parse(text, path) rescue raise(e)
      end

      # Runs console +code+ for a UI action (KEYS mode's Enter capture,
      # step entry's swap) in +session+'s context, as a line of the
      # console's take when that take records +session+, so a replay of
      # the take repeats it where it landed.  +from+ says what ran it
      # ('surface', 'ui key l'; the take saves it as a comment: Take::Line).
      # Within .from_key (a screen key's action) it is that key's.  Returns
      # the result.
      def self.run_line(code, session, from: nil)
        take = Take.active
        b = Take.console_binding
        from ||= Session.context&.line_from
        # (a hand ran it: the knobs it names are those of the sound heard,
        # Session::Sounds#meant)
        Session.with_context(session: session) do
          Session.with_context_fields(hand: :heard) { take&.session_ok?(session) ? take.line(code, b, from: from, hand: true) : b.eval(code, '(ui)', 1) }
        end
      end

      # Runs the block with .run_line's lines marked as from +text+ ('ui
      # key l': a screen key's action), on this thread.
      def self.from_key(text, &block)
        Session.with_context_fields(line_from: text, &block)
      end

      # Where +error+ came from in the user's code (see
      # Internal.error_origin).
      def self.error_origin(error) = Internal.error_origin(error)

      # Records the console's binding before each line (for the palette).
      # Called by bin/sound.rb.
      def self.install_pry!
        ConsoleKeys.install # (Ctrl-], F2, and the IDE editing keys in the plain console and the band)
        return unless defined?(::Pry)
        ::Pry.config.hooks.add_hook(:before_eval, :mb_sound_ui) { |code, pry| UI.console_binding = pry.current_binding; UI.typed_line = code.to_s.dup.freeze }
        PryPages.install
      end

      # Pry's paged output (show-doc, show-source, cat, ls, whereami, ...)
      # in the tiled screen's page pane while the tiles are up (omnibus15;
      # the maintainer's take: "show-doc should go in page if it can", "the
      # pry cat command went into the repl pane; could go into the pager
      # pane"), titled with the command line; in the REPL as before when
      # the tiles are down.  show-doc, show-source, and cat always go there;
      # other commands only when their text is taller than the REPL pane.
      module PryPages
        # Commands whose output always goes to the page pane.
        ALWAYS = %w[show-doc show-source cat ri].freeze

        # The running Pry command's line, for the pager (see #call_safely).
        module CommandLine
          def call_safely(*args)
            Internal.with_local(:mb_sound_pry_command, [command_name, *args].join(' ').strip) { super }
          end
        end

        # Prepended to Pry::Pager.
        module ToPage
          def page(text)
            line = Thread.current[:mb_sound_pry_command]
            screen = UI.screen
            return super unless line && screen.is_a?(Tiles) && PryPages.to_page?(line, text, screen)
            screen.page(text.to_s, title: line) # (in its colors: StyledText)
            nil
          end
        end

        # Prepended to Pry::Pager: no pager while a tiled screen hosts the
        # REPL pane (sd-ux-fixes-1, the review's #5: a result taller than
        # the pane, `snaps` or `design` at 80x24, opened Pry's pager in
        # the pane and the next typed lines went into it; the console's Pry
        # copied Pry.config.pager when it started, so only its own config
        # turns it off).  Output prints as it comes; the pane's scrollback
        # (Alt-PgUp) has it all.  Back to the pager once the tiles go.
        module NoPagerInTiles
          private

          def best_available
            return PryPages.buffered_pager.new(pry_instance.output) if PryPages.tiles_own_repl?
            super
          end
        end

        # A pager that doesn't page: the output written at once when the
        # result is done, as Pry's SystemPager does for output under a page
        # (a NullPager writes every piece pp prints separately, each a trip
        # through the REPL pane's reader).  Pry's NullPager subclass, made
        # when first used (Pry loads after mb-sound).
        module BufferedWrites
          def initialize(out)
            super
            @text = +''
          end

          def write(str)
            @text << str
          end

          def close
            @out.write(@text) unless @text.empty?
            @text = +''
          end
        end

        # The pager class of NoPagerInTiles (see BufferedWrites).
        def self.buffered_pager
          @buffered_pager ||= Class.new(::Pry::Pager::NullPager) { include BufferedWrites }
        end

        # True while a tiled screen is up and hosts the console (its REPL
        # pane).
        def self.tiles_own_repl?
          screen = UI.screen
          screen.is_a?(Tiles) && screen.active? && !screen.hidden? && !screen.host.nil?
        end

        # True if Pry command +line+'s +text+ goes to +tiles+' page pane.
        def self.to_page?(line, text, tiles)
          return true if ALWAYS.include?(line.split(' ', 2).first)
          rows = tiles.send(:repl_rect)&.h || tiles.rows
          text.to_s.count("\n") + 1 > rows - 2
        end

        def self.install
          return if @installed
          ::Pry::Command.prepend(CommandLine)
          ::Pry::Pager.prepend(ToPage)
          ::Pry::Pager.prepend(NoPagerInTiles)
          @installed = true
        end
      end

      # Where Band#save writes layouts: $MB_SOUND_UI_DIR, else the user data
      # directory's mb-sound/ui.
      def self.layouts_dir
        env = ENV['MB_SOUND_UI_DIR']
        return File.expand_path(env) unless env.to_s.empty?
        Internal.user_data_dir('ui')
      end

      # The names among +choices+ (Symbols or Strings) nearest +given+, as
      # Strings, best first (at most +max+), for the UI's did-you-means
      # (layouts, panes, ui actions): DidYouMean's spell checker; else the
      # choices one or two edits away keeping all but one of its letters in
      # order (it found nothing near :omn for :on); else, for a name of four
      # or more letters, the one choice starting with the same letter within
      # half its length in edits and keeping over half its letters in order
      # (ux-friction-11: the maintainer's `ui :table` for :tiles, three
      # edits, past the spell checker's two for five letters; :knobs finds
      # no :keys, :tiles no :tuner).  Empty if nothing is near.
      def self.near_names(given, choices, max: 1)
        word = given.to_s
        names = choices.map(&:to_s)
        return [] if word.empty? || names.empty?

        near = DidYouMean::SpellChecker.new(dictionary: names).correct(word)
        return near.first(max) unless near.empty?

        d = names.to_h { |c| [c, [DidYouMean::Levenshtein.distance(c, word), common_letters(c, word)]] }
        close = d.select { |_, (edits, common)| edits <= 2 && common >= word.length - 1 }
        unless close.empty?
          best = close.values.map(&:first).min
          return close.select { |_, (edits, _)| edits == best }.keys.first(max)
        end
        return [] if word.length < 4

        loose = d.select { |c, (edits, common)|
          c[0].casecmp?(word[0]) && edits <= (word.length + 1) / 2 && common * 2 > word.length
        }
        return [] if loose.empty?
        best = loose.values.map(&:first).min
        top = loose.select { |_, (edits, _)| edits == best }.keys
        top.length == 1 ? top : []
      end

      # The length of the longest run of letters +a+ and +b+ share in order
      # (not necessarily together; "table" and "tiles" share "tle").
      def self.common_letters(a, b)
        prev = Array.new(b.length + 1, 0)
        a.each_char do |ca|
          row = [0]
          b.each_char.with_index { |cb, j| row << (ca == cb ? prev[j] + 1 : MB::M.max(prev[j + 1], row[j])) }
          prev = row
        end
        prev.last
      end
      private_class_method :common_letters

      # The layout named +name+: defined, built in, or saved in
      # .layouts_dir (loaded with LayoutLoader).  Raises with suggestions.
      def self.layout_named(name)
        return name if name.is_a?(Layout) || name.is_a?(MB::Term::Viewports::Layout)
        raise ArgumentError, "Layout names are Symbols (got #{name.inspect})" unless name.is_a?(Symbol)

        # Another capitalization of one layout's name means that layout
        # (ux-friction-5: the maintainer's `ui :Mine` for his :mine; on a
        # case-insensitive disk the file would load under a second name)
        unless layouts.key?(name) || tile_layouts.key?(name) || saved_layouts.include?(name)
          same = (layouts.keys + tile_layouts.keys + saved_layouts).uniq.select { |k| k.to_s.casecmp?(name.to_s) }
          return layout_named(same.first) if same.length == 1
        end

        path = File.join(layouts_dir, "#{name}.rb")
        reload = File.file?(path) && (@layout_mtimes ||= {})[path] != File.mtime(path)
        return tile_layouts[name] if tile_layouts.key?(name) && !reload
        return layouts[name] if layouts.key?(name) && !reload

        if File.file?(path)
          text = File.read(path)
          tiled, opts = MB::Term::Viewports::Loader.parse(text, path, extra: %i[at color look]) rescue nil
          @layout_mtimes[path] = File.mtime(path)
          if tiled&.repl?
            layouts.delete(name)
            tile_layouts[name] = tiled
            layout_options[name] = opts
            return tiled
          end
          layout, opts = LayoutLoader.parse(text, path)
          tile_layouts.delete(name)
          layouts[name] = layout
          layout_options[name] = opts
          return layout
        end

        known = (layouts.keys + tile_layouts.keys + saved_layouts).uniq
        hint = near_names(name, known).first
        raise ArgumentError, "No layout #{name.inspect}#{hint ? " (did you mean :#{hint}?)" : ''} (layouts: #{known.map(&:inspect).join(', ')})#{missing_layout_note(name)}"
      end

      # Console commands that open a screen, by the layout name people
      # guess for them (take-friction-2: the maintainer's `ui :design`), and
      # what to type.
      COMMAND_SCREENS = {
        design: 'design :bass opens the sound-design screen on a track (ui :sound)',
      }.freeze

      # The end of .layout_named's refusal of +name+ (ux-friction-10: the
      # maintainer's `ui :mine`, a layout he saved before, on the Mac where
      # the user data folder is another than in a container): a pane by
      # that name and how to show it, then the folder saved layouts load
      # from and how to share one between machines.
      def self.missing_layout_note(name)
        pane = [name, name.to_s.delete_suffix('s').to_sym, :"#{name}s"].find { |n| panes.key?(n) }
        note = pane ? "; #{pane.inspect} is a pane: ui.show #{pane.inspect} puts it on the screen" : ''
        note += "; #{name} is a command: #{COMMAND_SCREENS[name]}" if COMMAND_SCREENS.key?(name)
        "#{note}; saved layouts load from #{layouts_dir} (ui.save writes there; a layout saved on another machine or in a container " \
          'is in that one\'s folder: MB_SOUND_UI_DIR points both at one)'
      end

      # Names of layouts saved in .layouts_dir.
      def self.saved_layouts
        Dir.glob(File.join(layouts_dir, '*.rb')).map { |f| File.basename(f, '.rb').to_sym }.sort
      end

      # Shows the band with layout +name+ (the default layout if nil),
      # replacing the layout of a band already on screen.  Options as for
      # Band.new.  Returns the Band.
      def self.show(name = nil, io: $stdout, **opts)
        opts = opts.compact
        if name.nil? && opts.empty?
          return @tiles if @tiles&.active?
          return @band if @band&.active?
          return show_tiles(@tiles.layout) if @tiles&.hidden? # back from Ctrl-Z
        end

        layout = layout_named(name || (@tiles&.active? ? @tiles.layout_name : @band&.active? ? @band.layout.name : default_layout))
        return show_tiles(layout, **opts) if layout.is_a?(MB::Term::Viewports::Layout)
        # (out of the tiles: their REPL lines printed again, by the console
        # itself when asked from the palette; see Switch)
        return Switch.defer_to_console(Switch.console_line(name || layout.name, opts)) if Switch.defer?
        todo = Switch.leave_tiles(:band)
        @tiles&.stop
        opts = opts.except(:mouse, :nav_esc)
        opts = (layout_options[layout.name] || {}).merge(opts)
        if @band&.active?
          same = opts.all? { |k, v| k == :at ? @band.position == v : k == :color ? @band.mode == v : k == :look ? @band.look == v : false }
          if same
            @band.layout = layout
            return @band
          end
          @band.stop
        end

        warm_up # once, before the first band (YJIT compiles the painter)
        @band = Band.new(layout: layout, io: io, **opts)
        @band.start
        Switch.finish(todo)
        unless @at_exit
          at_exit { @band&.stop rescue nil }
          @at_exit = true
        end
        @band
      end

      # Shows the tiled screen with MB::Term::Viewports::Layout +layout+ (or switches
      # the one on screen to it).  Options as for Tiles.new.
      def self.show_tiles(layout, at: nil, **opts)
        if @tiles&.hidden?
          # Hidden with Ctrl-Z: the same layout comes back as it was left
          if opts.empty? && (layout.equal?(@tiles.layout) || layout.name == @tiles.layout_name)
            @band&.stop
            return @tiles.start
          end
          @tiles.stop
        end
        if @tiles&.active?
          @tiles.layout(layout) if opts.empty?
          return @tiles if opts.empty?
          @tiles.stop
        end
        @band&.stop
        warm_up
        @tiles = Tiles.new(layout: layout, **opts)
        @tiles.start
        unless @at_exit_tiles
          at_exit { @tiles&.stop rescue nil }
          @at_exit_tiles = true
        end
        @tiles
      end

      # Turns the band or the tiled screen off.  Returns nil.
      def self.off
        return Switch.defer_to_console(Switch.console_line(:off)) && nil if Switch.defer?
        was = screen || @tiles&.hidden?
        @band&.stop
        todo = Switch.leave_tiles(:off)
        @tiles&.stop
        Switch.finish(todo)
        # What was hidden from the terminal while the screen owned it
        if was && (text = messages.summary)
          $stdout.puts "\e[33m#{text}\e[0m"
          messages.clear
        end
        # (how to bring it back, when a key closed it: Tiles#ui_off)
        if (note = @off_note)
          $stdout.puts "\e[2m#{note}\e[0m" if was
          @off_note = nil
        end
        nil
      end

      class << self
        # A line UI.off prints once after the screen is off (plumbing: NAV
        # q sets it, Tiles#ui_off), or nil.
        attr_accessor :off_note
      end

      class << self
        # The last UI::Perf `ui.perf` started (kept after it stops, for
        # its report).
        attr_accessor :last_perf
      end

      # The screen on (the tiled screen or the band), or nil.
      def self.screen
        return @tiles if @tiles&.active?
        @band if @band&.active?
      end

      # [columns, rows] the console has while a screen is up (the tiled
      # screen's REPL pane; the terminal less the band's rows), or nil:
      # text plots size to it (Plot::Plotter.console_size).
      def self.console_size
        t = @tiles
        return t.repl_size if t&.active? && t.repl_size
        b = @band
        return [b.cols, [b.rows - b.height, 5].max] if b&.active? && b.cols && b.rows && b.height
        nil
      rescue StandardError
        nil
      end
      Plot::Plotter.console_size = -> { UI.console_size }

      # Shows +figure+ in the tiled screen's plot pane (Tiles#plot) when a
      # tiled screen with a REPL is up; true if it did (Plot::Plotter.sink).
      def self.show_plot(figure)
        t = @tiles
        return false unless t&.active? && t.repl_size
        t.plot(figure)
        true
      rescue StandardError
        false
      end
      Plot::Plotter.sink = ->(figure) { UI.show_plot(figure) }

      # Defines (or replaces) a pane kind: the block makes a Pane from a
      # name and options (`pane :x, kind: :mine, ...` in pane files).
      #
      #     UI.pane_kind(:big_clock) { |name, **o| UI::Pane.new(name, height: 1, **o) { |c, s| c.puts [s&.stamp.to_s, :key] } }
      def self.pane_kind(kind, &block)
        raise ArgumentError, "Pane kinds are Symbols (got #{kind.inspect})" unless kind.is_a?(Symbol)
        raise ArgumentError, 'pane_kind needs a block making a Pane' unless block
        PaneFiles.kinds[kind] = block
      end

      # Defines (or replaces) pane +p+ (a Pane) by its name; redraws it if
      # it is on screen.
      def self.define_pane_object(p)
        panes[p.name] = p
        @band.layout = @band.layout if @band&.active? && @band.layout.pane_names.include?(p.name)
        @tiles&.invalidate
        p
      end

      # Reloads data files that changed (pane files, the current theme,
      # saved layouts): called by the screens' painters about once a second.
      # Returns {panes:, theme:, layouts:, errors:}.
      def self.reload_files
        errors = []
        panes_defined = PaneFiles.reload(errors)
        theme = begin
          MB::Term::Themes.reload_changed
        rescue MB::Term::DataFile::LoadError, ArgumentError => e
          errors << e.message
          false
        end
        layouts = []
        (@layout_mtimes || {}).each do |path, m|
          next unless File.file?(path) && File.mtime(path) != m
          name = File.basename(path, '.rb').to_sym
          begin
            layout_named(name)
            layouts << name
          rescue MB::Term::DataFile::LoadError, LayoutLoader::LoadError, ArgumentError => e
            @layout_mtimes[path] = File.mtime(path)
            errors << e.message
          end
        end
        { panes: panes_defined, theme: theme, layouts: layouts, errors: errors }
      end

      # Defines (or replaces) a pane; redraws it if it is on screen.
      def self.define_pane(name, **opts, &block)
        p = Pane.new(name, **opts, &block)
        panes[name] = p
        @tiles&.invalidate
        @band.layout = @band.layout if @band&.active? && @band.layout.pane_names.include?(name)
        p
      end

      # Defines (or replaces) a layout; shows it if the band shows a layout
      # of that name.
      def self.define_layout(name, **opts, &block)
        tiled = begin
          MB::Term::Viewports.layout(name, **opts.slice(:focus, :zoom, :gap), &block)
        rescue MB::Term::Viewports::Error, NoMethodError, ArgumentError
          nil
        end
        if tiled&.repl?
          layouts.delete(name)
          tile_layouts[name] = tiled
          @tiles.layout(tiled) if @tiles&.active? && @tiles.layout_name == name
          return tiled
        end
        opts = opts.except(:focus, :zoom, :gap)
        l = Layout.new(name, &block)
        tile_layouts.delete(name)
        layouts[name] = l
        layout_options[name] = opts unless opts.empty?
        @band.layout = l if @band&.active? && @band.layout.name == name
        l
      end

      # A short status for the console prompt: what only commands change
      # (the prompt is drawn once per line, so a playback position or load
      # would be stale at once; the band, the tiles' status line, and `now`
      # show those): recording and armed tracks, the keyboard `design` moved
      # and where (Arrangement::Keys), and the form's section (or the
      # scene), e.g. "●rec:lead arm:pad keys:KRONOS>bass drop"; nil when
      # there is none.
      # With +color+, colors are wrapped in \1 and \2 for Reline's prompt
      # width.  Reads nothing that takes the render lock.
      def self.prompt_status(color: true)
        return nil unless prompt_status_enabled
        s = Session.existing
        return nil if s.nil?

        c = ->(code, text) { color ? "\1\e[#{code}m\2#{text}\1\e[0m\2" : text }
        out = []
        armed = s.arrangement.armed.keys
        pos = s.transport.position
        recording = s.journal.changes.select { |e| e.kind == :rec && e.status == :landed && e.data[:ends]&.pos.to_r > pos }.map(&:subject)
        out << c.('31', "#{glyphs == :ascii ? '*' : '●'}rec:#{recording.join(',')}") unless recording.empty?
        out << c.('33', "arm:#{(armed - recording).join(',')}") unless (armed - recording).empty?
        keys = s.arrangement.keys_status
        out << c.('35', "keys:#{keys.join(',')}") unless keys.empty?
        pb = s.arrangement.playback
        where = pb && !pb.ended? && pb.section ? pb.section : s.arrangement.current_scene
        out << c.('36', where.to_s) if where
        out.empty? ? nil : out.join(' ')
      rescue StandardError
        nil
      end

      # p50, p99, and max of +values+ (rounded to 3 significant figures).
      def self.percentiles(values)
        return { p50: nil, p99: nil, max: nil } if values.empty?
        v = values.sort
        pick = ->(q) { MB::M.sigfigs(v[((v.length - 1) * q).round].to_f, 3) }
        { p50: pick.(0.5), p99: pick.(0.99), max: MB::M.sigfigs(v[-1].to_f, 3) }
      end
    end
  end
end
