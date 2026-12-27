module MB
  module Sound
    class Notes
      # What a part does where notes meet (#retrigger, #legato), among the
      # parameters its row and pages show (GraphNode::Traversable#param_info),
      # where they have a knob: in a mono voice on a track.
      module MeetSettings
        def param_info
          return super unless notes_meet?
          mine = meet_settings.filter_map { |name| (k = cell_of(name)) && k.name && [name, GraphNode::Traversable.describe_param(k)] }
          mine.empty? ? super : super.merge(mine.to_h).freeze
        end

        private

        def meet_settings = %i[retrigger legato]

        # (in a voice for each note of a chord none does)
        def notes_meet? = @notes.nil? || @notes.mono_voice?
      end

      # How one envelope takes the notes of a mono voice (legato-1; the
      # maintainer, 2026-12-26: "Ideally each instrument can have its own
      # choice for per-oscillator reset and per-envelope reset on non-legato
      # vs. legato"; design/notes/midi.md, "How notes meet"): each note either
      # goes on from the last one (a legato note, where the envelope is
      # NoteEnvelope#legato), or strikes.  One that strikes while the last
      # still sounds starts NoteEnvelope#retrigger of the way down to zero:
      # the last note fades that far first, along the choke (3 ms to zero),
      # so there is no step.
      #
      # It is worked out from the notes and the envelope's times alone, so
      # whoever asks gets the same answer: the envelope's own inputs
      # (EnvelopeInputs), and the waves that wait for the volume to be at zero
      # (KeyTrigger), whichever is computed first in a block and whatever its
      # size.  Places are samples of the stream's time at the reader's rate,
      # kept in a Hash that is the asking node's own (its state, which goes
      # along when a graph is rebuilt), four for each envelope.  Not an Array:
      # Node#plan_snapshot leaves out what has a #sample, and an Array does.
      class Strikes
        # The envelope.
        attr_reader :envelope

        # Where nothing was struck yet: the samples where the note struck last
        # starts (after the fade), and where it is at zero; where the last key
        # went up, and where it would have been at zero had it not; for +count+
        # envelopes.
        def self.none(count = 1) = (0...count * 4).to_h { |i| [i, -Float::INFINITY] }

        def initialize(envelope, rate, marks, index = 0)
          @envelope = envelope
          @rate = rate
          @marks = marks
          @begins = index * 4
          @ends = @begins + 1
          @up = @begins + 2
          @kept = @begins + 3
        end

        # True if the envelope is above zero at sample +at+.
        def sounding?(at) = at < @marks[@ends]

        # Takes note-on +event+ at sample +at+, legato or not (+joined+): the
        # samples it fades before it strikes (0: at once), or nil if the
        # envelope goes on.
        def note_on(event, at, joined)
          if joined && @envelope.goes_on?(event)
            # (the last note's end, on this very sample, was none: its gate
            # stayed up)
            @marks[@ends] = @marks[@kept] if @marks[@up] == at
            return nil
          end

          fade = at < @marks[@ends] ? (@envelope.strike_depth * Envelope::CHOKE_TIME * @rate).round : 0
          @marks[@begins] = (at + fade).to_f
          @marks[@ends] = @marks[@begins] + @envelope.struck_seconds * @rate
          fade
        end

        # The last key goes up at sample +at+.  Returns true if the note never
        # started: it was let go within the fade, or where it was struck.
        def let_go(at, lift = nil)
          @marks[@up] = at.to_f
          @marks[@kept] = @marks[@ends]
          if at <= @marks[@begins] && @marks[@begins] > -Float::INFINITY && at < @marks[@ends]
            @marks[@begins] = at.to_f
            @marks[@ends] = at + Envelope::CHOKE_TIME * @rate
            return true
          end
          @marks[@ends] = at + @envelope.release_seconds(lift) * @rate if at < @marks[@ends]
          false
        end

        def choke(at)
          stop = at + Envelope::CHOKE_TIME * @rate
          @marks[@ends] = stop if stop < @marks[@ends]
        end
      end
    end
  end
end
