module MB
  module Sound
    module UI
      class Keyboard
        # KEYS mode on the sound-design screen (ux-notes-2; the maintainer's
        # note 6, "Opening the keyboard in sound design mode should give me
        # control over the sound and stop whatever else was feeding it", and
        # his choice "Arm + hold the clip", 2026-11-02): entering KEYS with a
        # track inspected arms it with monitoring and holds what else plays
        # it (`hold`: its clip, cue player, and wired stream; Session::Holds)
        # until KEYS ends, which puts back what was there: the hold released
        # (the clip in time, as unmute does) and the arm as it was.  Every
        # step is a console line (journaled, undoable, in the take), printed
        # in the REPL pane.
        #
        # The keyboard plays into the input the track's monitor reads: the
        # default input, the one it was armed on (`arm :lead, input:
        # :keys`), or its wire input when it is wired (Link#input=).  Where
        # that one plays another track (its keys lent by `design`, or a
        # keyboard armed elsewhere while this track is designed), or where
        # lent keys play this one already, it plays as a keyboard of its own
        # (Arrangement::Keys#screen_keys): it is heard on the inspected track
        # and no other, and nobody's held notes are cut.
        #
        # States: :off and :on (one track taken over at a time):
        #
        #   state  event   to    does
        #   off    enter   on    arm (unless monitoring), hold (unless held), the keyboard's input
        #   off    leave   off   nothing
        #   on     enter   on    nothing (already taken over)
        #   on     leave   off   unhold (if it held), the arm put back (if it armed), the input back
        #
        # The clip editor takes its track over the same way without the
        # hold (clip-editor-2, the maintainer's "Set + arm": the track is
        # armed while the editor is in its mode, so auditions play its
        # sound and the loop keeps playing; it is disarmed afterward only
        # if the editor armed it): `Takeover.new(run:, hold: false, who:
        # 'editor', why: 'auditions play its sound')`.
        class Takeover
          TABLE = {
            [:off, :enter] => :on, [:off, :leave] => :off, [:on, :enter] => :on, [:on, :leave] => :off,
          }.freeze

          # What one takeover did (to put back on leave): +session+, +track+,
          # +arm+ (nil: left as it was; [:disarm, nil]: was disarmed;
          # [:silent, input]: was armed without a monitor; [:screen, nil]: its
          # own keyboard was lent to the track), +held+ (true if it held the track),
          # +input+ (the keyboard's input before).
          Taken = Data.define(:session, :track, :arm, :held, :input)

          attr_reader :state, :taken

          # +run+ runs a console line: ->(code, note) (UI::Tiles prints it
          # in the REPL pane through UI.run_line).  +hold+ false leaves the
          # track's clip playing (the clip editor's takeover); +who+ and
          # +why+ word the lines' notes.
          def initialize(run:, hold: true, who: 'keys', why: 'its patch plays the keyboard')
            @run = run
            @hold = hold
            @who = who
            @why = why
            @state = :off
            @taken = nil
          end

          # Takes track +track+ of +session+ over for keyboard +out+ (a
          # Keyboard::Link, or anything; only a Link's input follows).  Does
          # nothing for a track without a patch (a graph track has nothing
          # to monitor).  Returns the lines run.
          def enter(session, track, out = nil)
            go(:enter) { |was|
              next [] if was == :on
              tr = session&.arrangement&.tracks&.[](track)
              next [] unless tr.respond_to?(:patch?) && tr.patch?

              lines = []
              arr = session.arrangement
              arm = arr.arms[track]
              undo_arm = nil
              screen = own_keys?(arr, track, arm)
              if screen
                undo_arm = [:screen, nil]
                lines << run(SCREEN_KEYS % track.inspect, "#{@who}: the on-screen keyboard plays #{track} (#{@why})")
              # (a silent wired arm keeps its wire: its stream can't be
              # given again as a line)
              elsif !(arm&.monitoring? || arm&.wired? || arr.lent_keys.fetch(nil, false) == track)
                undo_arm = arm ? [:silent, arm.input] : [:disarm, nil]
                lines << run("arm #{track.inspect}#{arm&.input ? ", input: #{arm.input.inspect}" : ''}", "#{@who}: #{track} armed (#{@why})")
                arm = arr.arms[track]
                arr.screen_armed = track
              end
              held = false
              if @hold && !session.track_held?(track)
                lines << run("hold #{track.inspect}", "#{@who}: #{track}'s clip held until KEYS ends")
                held = true
              end
              input = nil
              if out.respond_to?(:input=)
                input = out.input
                out.input = screen ? Arrangement::Keys::SCREEN : arm&.input
              end
              @taken = Taken.new(session: session, track: track, arm: undo_arm, held: held, input: input)
              lines
            }
          end

          # Puts back what #enter changed (what still is as it left it: a
          # hold undone meanwhile isn't released again).  Returns the lines
          # run.
          def leave(out = nil)
            go(:leave) { |was|
              t = @taken
              @taken = nil
              next [] unless was == :on && t

              out.input = t.input if out.respond_to?(:input=)
              lines = []
              s = t.session
              next lines if s.closed?
              lines << run("unhold #{t.track.inspect}", "#{@who}: #{t.track}'s clip back in time") if t.held && s.track_held?(t.track)
              s.arrangement.screen_armed = nil
              if t.arm&.first == :screen
                lines << run(SCREEN_KEYS % 'nil', "#{@who}: the on-screen keyboard as before") if s.arrangement.lent_keys[Arrangement::Keys::SCREEN] == t.track
              elsif t.arm && s.arrangement.armed?(t.track)
                how, input = t.arm
                code = how == :disarm ? "disarm #{t.track.inspect}" : "arm #{t.track.inspect}, monitor: false#{input ? ", input: #{input.inspect}" : ''}"
                lines << run(code, "#{@who}: #{t.track} #{how == :disarm ? 'disarmed' : 'armed without a monitor'} as before")
              end
              lines
            }
          end

          # True while a track is taken over.
          def on? = @state == :on

          # The transition table as text (for help and specs).
          def self.table = TABLE

          # The line that lends the on-screen keyboard to a track, or ends it.
          SCREEN_KEYS = 'MB::Sound::Session.current.arrangement.screen_keys(%s)'

          private

          # True if the on-screen keyboard needs an input of its own to
          # play track +track+ (+arm+ its Arm, or nil) and nothing else.
          def own_keys?(arr, track, arm)
            return false if arm&.wired?
            on = arr.keys_on(track)
            return !on.include?(nil) unless on.empty?
            plays = arr.key_tracks(arm&.input)
            return !plays.include?(track) if arm
            !(plays - [track]).empty? && Design.designing?(track)
          end

          def go(event)
            was = @state
            @state = TABLE.fetch([was, event])
            yield was
          end

          def run(code, note)
            @run.call(code, note)
            code
          end
        end
      end
    end
  end
end
