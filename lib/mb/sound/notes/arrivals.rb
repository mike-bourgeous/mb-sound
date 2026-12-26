module MB
  module Sound
    class Notes
      # The Notes nodes and note envelopes that a graph reads by itself
      # (`midi.hz.saw * midi.gate`), listed with its timeline nodes, so a
      # Session tells them where the graph starts, wakes, or is moved by a seek:
      # they go on from their stream's present then (Node#arrive), as a Synth
      # does by its MIDI::Transform::Place.  Two tracks on one stream, one muted
      # for a second: it came back a second late and stayed so (graph-start-1).
      #
      # Not a node: it is made once, on the thread that builds the graph, from
      # the list of its nodes.
      class Arrivals
        include Sequence::TimelineNode
        node_traits memory: :none, timeline: :events

        # +timeline+ (a graph's timeline nodes) with the Arrivals of its nodes
        # +found+ at the end, if it has any.
        def self.with(timeline, found)
          streams = nil
          found.each { |n|
            stream = case n
                     when Node then n.stream
                     when NoteEnvelope then n.notes.note_stream
                     end
            next if stream.nil?
            ((streams ||= {}.compare_by_identity)[stream] ||= []) << n
          }
          return timeline if streams.nil?

          # (a Synth reads its voices' nodes, and those on what it plays)
          found.each { |n| streams.delete(n.allocator.stream) if n.is_a?(Synth) }
          streams.delete_if { |s, _| own_time?(s) }
          streams.empty? ? timeline : [*timeline, new(streams)]
        end

        # True for a stream that a Synth moves on: a voice's, or after a place.
        def self.own_time?(stream)
          while (s = stream&.source).is_a?(MIDI::Transform)
            return true if s.is_a?(MIDI::Allocator::LaneSource) || s.is_a?(MIDI::Transform::Place)
            stream = s.is_a?(MIDI::Transform::Merge) ? s.inputs[0] : s.parent
          end
          false
        end

        # +streams+ is { MIDI::Stream => [node, ...] }, by identity.
        def initialize(streams)
          @streams = streams
        end

        # The MIDI sources the nodes read (MIDI::Source#midi_roots).
        def midi_roots
          @midi_roots ||= @streams.each_key.flat_map { |s| s.source.midi_roots }.uniq(&:__id__)
        end

        private

        def timeline_start(time, _origin)
          span = Session.span or return
          frame = span.frame_of(time)
          @streams.each { |stream, nodes|
            now = stream.source.present(span.session, frame, span.sample_rate)
            shared = span.session.source_shared?(stream.source.midi_roots)
            span.session.reading_from(frame) { nodes.each { |n| n.arrive(now, shared) } }
          }
        end
      end
    end
  end
end
