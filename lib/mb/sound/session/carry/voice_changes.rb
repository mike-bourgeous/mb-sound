module MB
  module Sound
    class Session
      module Carry
        # What the voices of a rebuild's Synths hold that starts fresh in the
        # new graph, or that only the old one had, by Synth: which hand over
        # inside the new Synth (Synth#hand_over) and which cut (Carry.plan).
        #
        # A landing moves delay lines, phasers' stages, and the like to the new
        # graph (NodeTraits' carry :adopt).  So voices that hold one can't
        # crossfade: the old ones would sound without it, and an echo that drops
        # out for 5 ms is a louder click than the start of what is new.
        class VoiceChanges
          # The nodes among +fresh+ (new nodes that start fresh) no voice holds.
          attr_reader :outside

          # +matcher+ has paired the graphs; +nodes+ are the new graph's (those
          # Voices doesn't place), +taking+ the pairs whose state moves whole.
          def initialize(matcher, fresh, nodes, taking)
            inner = {}
            @tops = matcher.synths.map { |o, n| [o, n, ids(o), ids(n)] }
            @tops.each { |_, n, _, has| matcher.synths.each { |_, x| inner[x.__id__] = true if !x.equal?(n) && has[x.__id__] } }
            matcher.voices.each { |v| v.inside = inner.key?(v.new.__id__) }
            @tops.reject! { |_, n, _, _| inner[n.__id__] }
            @fresh, out = fresh.partition { |x| voice?(x) }
            @outside = out.length
            @moves = (taking.map(&:last).reject { |x| x.is_a?(MIDI::ClipSource) } + nodes.select { |x| Carry.uncarried?(x) }).to_h { |x| [x.__id__, true] }
          end

          # True if a voice of the new graph, or of the old one, holds node +x+.
          def voice?(x) = @tops.any? { |_, _, _, has| has[x.__id__] }
          def old_voice?(x) = @tops.any? { |_, _, had, _| had[x.__id__] }

          # True if every Synth has as many channels as before (else the graphs
          # crossfade whole: Plan#voices_alone?).
          def same_channels? = @tops.all? { |o, n, _, _| o.channel_count == n.channel_count }

          # The Synths that hand over ([[old, new], ...]), how many of the fresh
          # nodes are in voices that cut instead, and how many of +gone+ (the
          # old voices' nodes no new one goes on for) are in those that don't.
          def settle(gone)
            return [[], 0, 0] unless Carry.counts

            handing = []
            forgiven = changed = 0
            @tops.each do |o, n, had, has|
              new, @fresh = @fresh.partition { |x| has[x.__id__] }
              went, gone = gone.partition { |x| had[x.__id__] }
              next if new.empty? && went.empty?

              if has.each_key.any? { |id| @moves[id] }
                forgiven += new.length
              else
                handing << [o, n]
                changed += went.length
              end
            end
            [handing, forgiven, changed]
          end

          private

          def ids(synth) = synth.lane_graphs.each_with_object({}) { |g, all| g.each { |x| all[x.__id__] = true } }
        end
      end
    end
  end
end
