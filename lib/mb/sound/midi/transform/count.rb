module MB
  module Sound
    module MIDI
      class Transform
        # Transforms that count played notes (signal events,
        # 2026-12-04: detections as a clock): each note-on is numbered
        # 0, 1, 2, ... as it comes (across channels and keys), and the
        # number decides what plays.  Counting goes on through jumps.
        class Counted < NoteMap
          def initialize(parent, **options)
            super(parent, **options)
            @count = 0
          end

          private

          def map_on(e)
            i = @count
            @count += 1
            counted(e, i)
          end

          # The output for note-on +e+, number +i+ (see NoteMap#map_on).
          def counted(e, _i)
            [[e, 0r]]
          end

          # Chased notes don't count (they were played before the jump).
          def map_note(event)
            event
          end
        end

        # Keeps every +n+th note (a clock divider; see Stream#divide).
        class Divide < Counted
          def initialize(parent, n, phase: 0, **options)
            raise ArgumentError, "divide takes a whole number of notes >= 1 (got #{n.inspect})" unless n.is_a?(Integer) && n >= 1
            raise ArgumentError, "divide phase: is a whole number (got #{phase.inspect})" unless phase.is_a?(Integer)
            super(parent, **options)
            @n = n
            @phase = phase % n
            @node_type_name = "divide(#{n}#{", phase: #{phase}" if phase != 0})"
          end

          private

          def counted(e, i)
            i % @n == @phase ? [[e, 0r]] : []
          end
        end

        # Keeps the notes that fall on the hits of a Euclidean pattern
        # counted over notes (see Stream#euclid).
        class EuclidCount < Counted
          def initialize(parent, hits, steps, rotate: 0, **options)
            super(parent, **options)
            @pattern = Sequence::Generators.euclid_pattern(hits, steps, rotate: rotate)
            @node_type_name = "euclid(#{hits}, #{steps}#{", rotate: #{rotate}" if rotate != 0})"
          end

          private

          def counted(e, i)
            @pattern[i % @pattern.length] ? [[e, 0r]] : []
          end
        end

        # Plays the next note of a list at each note-on (see Stream#step).
        class StepNotes < Counted
          def initialize(parent, notes, velocity: nil, **options)
            notes = notes.flatten
            raise ArgumentError, 'step needs notes to step through: step(C3, E3, G3)' if notes.empty?
            notes = notes.flat_map { |n| n.is_a?(Range) ? n.to_a : [n] }
            super(parent, **options)
            @notes = notes.map { |n|
              next nil if n.nil? || n.equal?(MB::Sound::Rest)
              next n.number if n.respond_to?(:number)
              next n if n.is_a?(Numeric)
              raise ArgumentError, "step notes are note numbers, Notes (C3), or nil/Rest for a skipped step (got #{n.inspect})"
            }
            @velocity = velocity
            @node_type_name = "step(#{notes.length} notes)"
          end

          private

          def counted(e, i)
            n = @notes[i % @notes.length]
            return [] if n.nil?

            out = e.with_note(n)
            out = out.with_velocity(@velocity.to_f) if @velocity
            [[out, 0r]]
          end
        end
      end
    end
  end
end
