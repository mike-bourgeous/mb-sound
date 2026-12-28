module MB
  module Sound
    module MIDI
      class Transform
        # Interleaves the events of several streams in time order (see
        # Stream#merge).  Each input stays balanced on its own; notes on the
        # same key from different inputs overlap (an Allocator gives each
        # its own voice).
        class Merge < Transform

          # The Streams merged.
          attr_reader :inputs

          def initialize(streams)
            raise ArgumentError, 'Merge at least two streams' if streams.length < 2
            @inputs = streams.map { |s| Stream.for(s) }.freeze
            @readers = @inputs.map(&:reader)
            @position = @readers.map(&:cursor).max
            @node_type_name = "merge(#{@inputs.length})"
          end

          # The sum of the inputs' generations, so a jump in any input is a
          # jump of the merged stream.
          def generation
            @inputs.sum(&:generation)
          end

          def jumped_at = @inputs.filter_map(&:jumped_at).max

          def seek(time)
            @inputs.each { |s| s.seek(time) }
            self
          end

          def restart
            @inputs.each(&:restart)
            self
          end

          def ended?
            @readers.all?(&:ended?)
          end

          # Merged streams don't chase notes (see Source#chase).
          def chase
            nil
          end

          def first_note
            @inputs.map(&:first_note).compact.min_by(&:time)
          end

          def midi_roots = @inputs.flat_map { |s| s.source.midi_roots }.uniq(&:__id__)
          def present(session, frame, rate) = @inputs.map { |s| s.source.present(session, frame, rate) }.max
          def catch_up = @inputs.each { |s| s.source.catch_up if s.source.is_a?(Transform) }
          def time_at(session, frame, rate) = @inputs.filter_map { |s| s.source.time_at(session, frame, rate) }.max
          def standing_epoch = @inputs.sum(&:standing_epoch)

          # What stands on any of the inputs (see Source#standing_controls).
          def standing_controls
            @inputs.flat_map(&:standing_controls)
          end

          def music_end
            ends = @inputs.map(&:music_end)
            ends.include?(nil) ? nil : ends.max
          end

          # True if any input is fed from a real-time input.
          def realtime_input?
            @inputs.any?(&:realtime_input?)
          end

          def sources
            @inputs.each_with_index.to_h { |s, i| [:"input_#{i + 1}", s] }
          end

          # See Transform#past.
          def past(time, seconds)
            @past ||= @inputs.flat_map { |s| s.past(time, seconds) }.sort_by.with_index { |e, i| [e.time, i] }
          end

          private

          def balance_notes?
            false
          end

          def read_events(from, to)
            lists = @readers.zip(@inputs).map { |r, s|
              events = r.events(from, to)
              (handed = s.handed) ? events.reject { |e| handed.any? { |h| h.equal?(e) } } : events
            }
            return Stream::NO_EVENTS if lists.all?(&:empty?)

            lists.each_with_index.flat_map { |list, i| list.each_with_index.map { |e, j| [e.time, i, j, e] } }.sort.map(&:last)
          end
        end
      end
    end
  end
end
