module MB
  module Sound
    class Notes
      # What the newest note says, for a filter (or any setting) that all the
      # notes of a track share: the source of a live cable there
      # (GraphNode::Knob::SharedPlace; the maintainer, 2026-12-24: "Mapping a
      # per-note control to a shared filter could take whatever the most
      # recent event was").  +word+ is one of WORDS:
      #
      # - :velocity, the velocity of the latest note-on;
      # - :key, its distance from C4 in octaves (as Notes#keytrack);
      # - :pressure, the latest key pressure moved, of whichever key;
      # - :gate, 1 while any note is held, else 0.
      #
      # A release moves none of them but the gate: what rings on isn't changed
      # by a key let go.  On a stream of one voice (+mono+: a Synth's only lane,
      # or notes without a synth) the note that sounds is followed instead:
      # letting go of the newest of two held keys returns to the older one's
      # pitch, and a new note's pressure starts at 0.
      #
      # Of notes that start at the same time the highest counts, so a chord
      # gives the same whatever order its notes came in.
      #
      # Every move is smoothed as a controller's is (Notes.control_smoothing):
      # sound is going through the filter as the next note starts, and a step
      # would click.
      class Newest < NoteNode
        # The words, each with the value before any note.
        WORDS = { velocity: 0.0, key: 0.0, pressure: 0.0, gate: 0.0 }.freeze

        attr_reader :word

        def initialize(stream, word:, mono: false, notes: nil, sample_rate: 48000)
          raise ArgumentError, "Unknown word #{word.inspect} (#{WORDS.keys.join(', ')})" unless WORDS.key?(word)
          super(stream, notes: notes, sample_rate: sample_rate)
          @word = word
          @mono = mono
          @value = WORDS[word]
          @on_time = nil
          @on_note = nil
          first_value
          smooth_with(nil, :control)
          @node_type_name = "Notes Newest #{word.to_s.capitalize}"
        end

        def value = level

        # Starts from the notes that sound as it joins them (+list+:
        # MIDI::Allocator#notes_now): a pad held as `wire :cut, :gate, 2.oct` is
        # typed has its gate open.
        def start_from(list)
          list.each { |n| @stack.hold(n.channel, n.note, n.velocity, n.held) if n.held > 0 }
          newest = (@mono && @stack.top) || list.last
          take(newest) if newest
          state_moved!
        end

        private

        def first_value
          first = @stream.first_note
          take(first) if first
        end

        def level
          @word == :gate ? (@stack.held? ? 1.0 : 0.0) : @value
        end

        def note_on(event)
          return if event.time && event.time == @on_time && event.note < @on_note
          @on_time = event.time
          @on_note = event.note
          take(event)
        end

        def uncovered(entry)
          @value = key_of(entry) if @mono && @word == :key
        end

        def chase(event)
          take(event)
        end

        def other(event)
          @value = event.value.to_f if @word == :pressure && event.type == :poly_pressure
        end

        def take(event)
          case @word
          when :velocity then @value = event.velocity.to_f
          when :key then @value = key_of(event)
          when :pressure then @value = 0.0 if @mono
          end
        end

        def key_of(note) = (number_of(note.note) - 60.0) / 12
      end
    end
  end
end
