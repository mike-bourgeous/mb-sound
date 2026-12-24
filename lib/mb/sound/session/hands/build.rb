module MB
  module Sound
    class Session
      class Hands
        # One build of a track's graph for a clip (Hands#build): gives the
        # clip sources made in it their Ports, and once the graph is there
        # tells each Port what reads it.
        class Build
          # A drum voice's keys: the note numbers +keys+ play the row (nil:
          # all of them), at velocities through +velocity+ (nil: as played).
          Row = Data.define(:keys, :velocity)

          attr_reader :hands, :ports

          # Whether keys play the track already.
          attr_reader :aimed

          # The names of the kit's drums, of the one being built, that its clip
          # doesn't play (Drums.take_for_keys!).
          attr_accessor :for_keys

          def initialize(hands, clip, cue: false, aimed: false)
            @aimed = aimed
            @for_keys = []
            @hands = hands
            @cue = cue
            @clip = clip
            @rows = {}.compare_by_identity
            @ports = []
          end

          # Notes that sources of +clip+ (a kit's row, or the clip a kit
          # plays) hear only the note numbers +keys+, through +velocity+.
          def row(clip, keys, velocity = nil)
            @rows[clip] = Row.new(keys: keys, velocity: velocity)
          end

          # A Port for a new source of +clip+, or nil for one that has
          # nothing to do with the track's clip (a line of the patch's own).
          def port_for(clip)
            return unless (row = @rows[clip]) || (moves = moves_of(clip))
            Port.new(@hands, keys: row&.keys, velocity: row&.velocity, moves: moves || moves_of(clip) || [], cue: @cue).tap { |p|
              @ports << p
              p.mode = :all if row
            }
          end

          # Tells the Ports what reads their sources in +graph+:
          # - a drum kit's voices take every hit of both (:all);
          # - a synth with several voices plays both, a key one voice
          #   (:share), as a synth on a MIDI out does (:out);
          # - one voice (a mono synth, a patch without a synth): the hands
          #   win while a key is down (:hands; or the last note,
          #   :share, with Arrangement#hands_win= off).
          def fit(graph)
            return if @ports.empty?
            nodes = (graph.respond_to?(:outputs) ? graph.outputs : [graph]).grep(GraphNode).flat_map { |n| [n, *GraphNode.graph(n)] }.uniq(&:__id__)
            by = {}.compare_by_identity
            one = @hands.session.arrangement.hands_win? ? :hands : :share
            @ports.each { |p| by[p] = one unless p.mode == :all } # (a drum's: #row)
            ports = lambda { |root| GraphNode.graph(root).filter_map { |x| x.port if x.is_a?(MIDI::ClipSource) } }
            mark = lambda { |root, mode| ports.(root).each { |p| by[p] = mode if by.key?(p) } }
            synths = nodes.grep(MB::Sound::Synth)
            synths.each { |s| mark.(s.allocator.stream, :share) unless s.allocator.mono? }
            nodes.grep(MIDI::OutNode).each { |o| mark.(o, :out) }
            nodes.grep(Drums::Voice).each { |v| mark.(v, :all) }
            synths.each { |s| ports.(s.allocator.stream).each { |p| p.reserve(s.allocator) } if s.allocator.reserve > 0 }
            by.each { |p, mode| p.mode = mode }
          end

          private

          # The pitch moves the patch made from the track's clip to +clip+,
          # in order (the keys make them too), or nil if +clip+ doesn't come
          # from it.  Moves in time (swing, reverse) are the clip's own.
          def moves_of(clip)
            return nil unless @clip.is_a?(Sequence::Clip)
            line = clip.lineage
            i = line.index { |c| c.equal?(@clip) } or return nil
            line[0...i].reverse.filter_map { |c| c.derivation if PITCH_MOVES.include?(c.derivation&.first) }
          end

          PITCH_MOVES = %i[transpose within].freeze
        end
      end
    end
  end
end
