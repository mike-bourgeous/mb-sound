module MB
  module Sound
    module RenderWindow
      # Where on the timeline a graph's sound ends, worked out from the graph
      # without playing it: a song sought into (`--from 9 --seek`) leaves out
      # the parts that were over by then (Session::Seeks#skip_over_parts).
      #
      # A part left out wrongly is missing from the file; one kept wrongly
      # starts over there, as all did before.  So it says NEVER wherever it
      # isn't sure.  What ends:
      #
      # - what is cut at a length (GraphNode#for, a silence), a sample played
      #   once by itself, a one-shot envelope;
      # - an envelope whose gate comes from a clip that doesn't loop, once its
      #   release after the last note is over.  Only that: a clip's pitch and
      #   velocity hold their last value, and samples and resonators ring on
      #   after their notes.  In a synth's voices it only falls silent, so a
      #   part of a voice's level that stays (`amp_env + 0.1`) sounds on;
      # - a product when its first factor ends, a sum when its last part does,
      #   a sequence after its parts, and an effect TAIL_SECONDS after its
      #   input.
      #
      # Seconds need a tempo that never changed (+seconds+ false: NEVER).
      class Ends
        NEVER = Float::INFINITY

        # How long effects may ring on: as long as a render waits for them.
        TAIL_SECONDS = Session::MAX_TAIL_SECONDS

        # Constant while they play: a sum doesn't wait for them.
        STEADY = [Numeric, GraphNode::Constant, GraphNode::Knob, GraphNode::Knob::Reader].freeze

        # +transport+ gives the tempo; +seconds+ is whether it has been the
        # same all along.
        def initialize(transport, seconds: true)
          @transport = transport
          @seconds = seconds
          @memo = {}.compare_by_identity
          @effects = false
          @voice = false
        end

        # True if every one of +nodes+ (a player's channels), started at
        # +start+ (whole notes), has ended by +time+, tails included.
        def over_by?(nodes, start, time)
          return false if nodes.empty?

          last = nodes.map { |n| ends_at(n, start) }.max
          last = after(last, TAIL_SECONDS) if @effects
          last <= time
        end

        # The timeline position (whole notes) where +node+ ends if it starts
        # at +start+, without the tail of effects, or NEVER.
        def ends_at(node, start)
          return NEVER if start == NEVER

          node = GraphNode.climb_tee_tree(node)
          return NEVER unless node.respond_to?(:sources)

          seen = (@memo[node] ||= {})
          return seen[start] if seen.key?(start)

          seen[start] = NEVER # (a loop in the graph)
          seen[start] = find(node, start)
        end

        private

        def find(node, start)
          case node
          when *STEADY, Notes::Node, GraphNode::Ringdown
            NEVER
          when GraphNode::TimeLimit
            [ends_at(node.source, start), after(start, node.length)].min
          when GraphNode::Silence
            after(start, node.length)
          when GraphNode::NodeSequence
            node.sources.each_value.reduce(start) { |from, n| ends_at(n, from) }
          when GraphNode::SamplerVoice
            after(start, once_seconds(node))
          when Synth
            in_voice { all(node.sources.values, start).max || NEVER }
          when GraphNode::MapNode
            return NEVER if @voice
            effect_end(node, start)
          when Envelope
            envelope_end(node, start)
          when GraphNode::Multiplier
            node.stop_early? ? all(node.sources.values, start).min || NEVER : NEVER
          when GraphNode::Mixer
            steady, moving = node.sources.values.partition { |n| STEADY.any? { |k| k === GraphNode.climb_tee_tree(n) } }
            return NEVER if @voice && !steady.empty?
            ends = all(moving, start)
            (node.stop_early? ? ends.min : ends.max) || NEVER
          when Tone
            all(node.sources.values, start).reject { |t| t == NEVER }.max || NEVER
          else
            effect_end(node, start)
          end
        end

        def effect_end(node, start)
          @effects = true
          all(node.sources.select { |name, _| name.match?(GraphNode::Traversable::MAIN_INPUT) }.values, start).max || NEVER
        end

        def in_voice
          was = @voice
          @voice = true
          yield
        ensure
          @voice = was
        end

        def all(nodes, start) = nodes.map { |n| ends_at(n, start) }

        # +start+ and +length+ (seconds, or any length) later; NEVER for one
        # that moves (a graph node) or nil.
        def after(start, length)
          return NEVER if start == NEVER

          case length
          when Sequence::Duration
            length.fixed? ? start + length.to_whole_notes(transport: @transport).to_r : NEVER
          when MB::Sound::Length
            @seconds && length.fixed? ? start + length.to_whole_notes(transport: @transport).to_r : NEVER
          when Numeric
            @seconds && length.to_f.finite? ? start + @transport.whole_notes_of(length.to_r) : NEVER
          else
            NEVER
          end
        end

        # How long +voice+ plays its sample by itself, or nil if that isn't
        # sure (notes, a loop, a pitch that moves).
        def once_seconds(voice)
          region = voice.instrument.regions.first
          sample = region.sample
          return nil unless voice.once? && voice.instrument.regions.length == 1 && (voice.sources.keys - %i[trigger number]).empty?
          return nil if %i[forward ping_pong].include?(sample.loop_mode)

          sample.length / sample.sample_rate.to_f / 2**((sample.tune + region.tune.to_f + voice.semitones) / 12.0)
        end

        # Every segment and the time held (more than it may take: the hold
        # counts from the start), from its own start or from the end of the
        # last note at its gate.
        def envelope_end(env, start)
          return NEVER if env.loop_node

          # (a clip without controllers leaves the times as given)
          times = env.is_a?(Notes::NoteEnvelope) ? env.base_times.values : env.segments.map { |s| s[:time] }
          if env.one_shot?
            return NEVER if env.hold == false
            times << env.hold
          else
            start = notes_end(env, start)
          end
          times.reduce(start) { |from, t| after(from, t) }
        end

        # Where the last note ends of the clips that +node+ hears; NEVER with
        # one that loops, was swapped in, moves its notes or has controllers (a
        # pedal), or anything else that plays (a stream's echo, keys).
        def notes_end(node, start)
          sources = node.graph.grep(MIDI::Source)
          return NEVER if sources.empty? || !sources.all? { |s| s.is_a?(MIDI::ClipSource) && plain?(s) }

          sources.map { |s| start + [s.clip.length, *s.clip.events.map { |e| e.start + e.length }].max }.max
        end

        def plain?(source)
          clip = source.clip
          !source.swapped? && source.port.nil? && !clip.looping? && clip.clocking.nil? && clip.variations.empty? && (clip.controls.nil? || clip.controls.empty?)
        end
      end
    end
  end
end
