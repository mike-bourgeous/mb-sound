module MB
  module Sound
    module RenderWindow
      # Where on the timeline a graph's sound ends, worked out from the
      # graph without playing it: a song sought into (`--from 9 --seek`)
      # leaves out the parts that were over by then
      # (Session::Seeks#skip_over_parts).
      #
      # It answers only where it is sure: what is cut at a length
      # (GraphNode#for), a sample played once, a one-shot envelope, and notes
      # of clips that don't loop, through products, sums, sequences, and
      # effects.  Anything else NEVER ends, so it plays, as it did before.
      # Tails (a reverb's, a note's release, a long sample past its note)
      # don't count: a seek starts without what rang from before it.
      #
      # Lengths in seconds count at the tempo of the moment.
      module Ends
        NEVER = Float::INFINITY

        # Constant while they play: a sum doesn't wait for them.
        STEADY = [Numeric, GraphNode::Constant, GraphNode::Knob, GraphNode::Knob::Reader].freeze

        class << self
          # True if every one of +nodes+ (a player's channels), started at
          # +start+ (whole notes), has ended by +time+.
          def over_by?(nodes, start, time, transport:)
            memo = {}.compare_by_identity
            !nodes.empty? && nodes.all? { |n| ends_at(n, start, transport, memo) <= time }
          end

          # The timeline position (whole notes) where +node+ ends if it
          # starts at +start+, or NEVER.
          def ends_at(node, start, transport, memo = {}.compare_by_identity)
            node = GraphNode.climb_tee_tree(node)
            return NEVER unless node.respond_to?(:sources)

            seen = (memo[node] ||= {})
            return seen[start] if seen.key?(start)

            seen[start] = NEVER # (a loop in the graph)
            seen[start] = find(node, start, transport, memo)
          end

          private

          def find(node, start, transport, memo)
            at = ->(n, from = start) { ends_at(n, from, transport, memo) }

            case node
            when *STEADY
              NEVER
            when GraphNode::TimeLimit
              [at.(node.source), after(start, node.length, transport)].min
            when GraphNode::Silence
              after(start, node.length, transport)
            when GraphNode::NodeSequence
              node.sources.each_value.reduce(start) { |from, n| from == NEVER ? NEVER : at.(n, from) }
            when GraphNode::SamplerVoice
              node.once? ? after(start, once_seconds(node), transport) : notes_end(node, start)
            when Synth, Notes::Node
              notes_end(node, start)
            when Envelope
              node.one_shot? ? envelope_end(node, start, transport) : notes_end(node, start)
            when GraphNode::Multiplier
              first_or_last(node.sources.values.map(&at), node.stop_early?)
            when GraphNode::Mixer
              moving = node.sources.values.reject { |n| STEADY.any? { |k| k === GraphNode.climb_tee_tree(n) } }
              first_or_last(moving.map(&at), node.stop_early?)
            when Tone
              node.sources.values.map(&at).reject { |t| t == NEVER }.max || NEVER
            else
              main = node.sources.select { |name, _| node.port_role(name) == :main }.values
              main.map(&at).max || NEVER
            end
          end

          def first_or_last(ends, first) = (first ? ends.min : ends.max) || NEVER

          # +start+ and +length+ (seconds, or any length) later; NEVER for one
          # that moves (nil, a graph node).
          def after(start, length, transport)
            case length
            when MB::Sound::Length
              return NEVER unless length.fixed?
              start + length.to_whole_notes(transport: transport).to_r
            when Numeric
              length.to_f.finite? ? start + transport.whole_notes_of(length.to_r) : NEVER
            else
              NEVER
            end
          end

          # The longest sample +voice+ could play, in seconds; nil if one
          # loops.
          def once_seconds(voice)
            samples = voice.instrument.regions.map(&:sample)
            return nil if samples.any? { |s| %i[forward ping_pong].include?(s.loop_mode) }
            samples.map { |s| s.length / s.sample_rate.to_f / 2**(s.tune / 12.0) }.max
          end

          # Every segment and the time held (more than it may take: the hold
          # counts from the start).
          def envelope_end(env, start, transport)
            return NEVER if env.hold == false || env.loop_node
            [*env.segments.map { |s| s[:time] }, env.hold].reduce(start) { |from, t| from == NEVER ? NEVER : after(from, t, transport) }
          end

          # Where the last of the clips that +node+ plays ends; NEVER with one
          # that loops, runs at a clock's tempo, or a player's hands.
          def notes_end(node, start)
            sources = node.graph.grep(MIDI::Source)
            return NEVER if sources.empty? || !sources.all? { |s| s.is_a?(MIDI::ClipSource) && !s.clip.looping? && s.clip.clocking.nil? }
            sources.map { |s| start + s.clip.length }.max
          end
        end
      end
    end
  end
end
