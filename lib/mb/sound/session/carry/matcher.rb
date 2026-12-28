module MB
  module Sound
    class Session
      module Carry
        # Pairs the nodes of an old graph with those of the new one that take
        # their state (see Carry): for the two graphs of a rebuild, and for a
        # voice of each when a synth's voices are counted anew (Voices).
        class Matcher
          # [[old node, new node], ...] with state to carry; the pairs of
          # Synths; and the Voices of those whose lanes don't go by number.
          attr_reader :pairs, :synths, :voices

          # Ids of the new graph's nodes that have a partner, and of the old
          # graph's that are one (or that Voices pairs where the swap lands).
          attr_reader :seen, :taken

          # Ids of the nodes that only one lane of a synth in #voices has.
          attr_reader :own

          # +nested+ inside a voice: a synth in there whose voices are counted
          # anew as well starts fresh.
          def initialize(nested: false)
            @nested = nested
            @pairs = []
            @synths = []
            @voices = []
            @seen = {}
            @taken = {}
            @own = {}
          end

          # Pairs +o+ with +n+.
          def pair(o, n)
            @seen[n.__id__] = true
            @taken[o.__id__] = true
            @pairs << [o, n] if Carry.stateful?(n)
          end

          # Pairs nodes of the same class at the same place, from the pairs
          # in +queue+ on: through the same source names (or those its
          # #carry_names gives: a unison with more copies), and through Tees.
          def places(queue)
            counted = []
            until queue.empty?
              o, n = queue.shift
              o = GraphNode.climb_tee_tree(o)
              n = GraphNode.climb_tee_tree(n)
              next if @seen[n.__id__] || @taken[o.__id__] || o.equal?(n) || o.class != n.class
              anew = o.is_a?(Synth) && Voices.for?(o, n)
              next fresh(n) if anew && @nested
              pair(o, n)
              if o.is_a?(Synth)
                @synths << [o, n]
                queue.concat(Container::Voice.held_pairs(o, n)) unless anew # (what its voices hold is carried with them; else Voices#land)
              end
              counted << [o, n] if anew
              next unless o.respond_to?(:sources) && n.respond_to?(:sources)
              os = o.sources
              n.carry_from(o) if Carry.counts? && n.respond_to?(:carry_from)
              names = Carry.counts? && n.respond_to?(:carry_names) ? n.carry_names(o) : nil
              n.sources.each do |name, src|
                next if anew && name != :gain
                next if src.is_a?(Numeric) || !(old = os[names ? names[name] : name]) || old.is_a?(Numeric)
                queue << [old, src]
              end
            end
            # (last, so what the voices share with the rest is paired there)
            counted.each { |o, n| @voices << Voices.new(o, n, self) }
          end

          # Pairs the nodes of +news+ that have no partner because #sources
          # don't lead to them (inside a multiband compander's bands): the
          # k-th node of a class with the k-th of that class in the block's
          # list when both have as many (Synths first, so their lanes pair by
          # voice).
          def inside(news)
            return if news.all? { |x| @seen[x.__id__] || @own[x.__id__] || !carries?(x) }

            olds = by_class(yield)
            news = by_class(news)
            news.keys.sort_by.with_index { |k, i| [k <= Synth ? 0 : 1, i] }.each do |klass|
              list = news[klass]
              old_list = olds[klass] || []
              unless @own.empty?
                list = list.reject { |x| @own[x.__id__] }
                old_list = old_list.reject { |x| @own[x.__id__] }
              end
              next unless old_list.length == list.length
              # (what both read goes on as itself, wherever it is in the lists)
              both = old_list.to_h { |o| [o.__id__, true] }
              list.each { |x| pair(x, x) if both.key?(x.__id__) && !@seen[x.__id__] && !@taken[x.__id__] && !x.is_a?(Synth) }
              list.zip(old_list).each do |x, o|
                next if @seen[x.__id__] || @taken[o.__id__]
                anew = o.is_a?(Synth) && Voices.for?(o, x)
                next fresh(x) if anew && @nested
                pair(o, x)
                next unless o.is_a?(Synth)
                @synths << [o, x]
                @voices << Voices.new(o, x, self) if anew
              end
            end
          end

          # Pairs the Notes nodes that voice +news+ has where voice +olds+ had
          # none (a unison whose detune became a knob reads note numbers of
          # its own): each takes the state of an old node of its kind, since
          # every note node of a voice follows its notes (a controller only
          # one of the same number).
          def notes(olds, news)
            kind = ->(x) { [x.class, x.instance_variable_get(:@node_type_name)] }
            by_kind = olds.select { |x| Carry.notes_side?(x) }.group_by(&kind)
            news.each do |x|
              next unless Carry.notes_side?(x) && !@seen[x.__id__] && !@own[x.__id__] && Carry.stateful?(x)
              partner = by_kind[kind.(x)]&.first or next
              @seen[x.__id__] = true
              @pairs << [partner, x]
            end
            tones(olds, news) if Carry.counts?
          end

          private

          # An oscillator of voice +olds+ that has no partner (the line has it
          # in another place: `v.hz.saw` became `v.hz.saw + ...`) goes on as the
          # first new one of its wave: one each, so one added starts as new.
          def tones(olds, news)
            kind = ->(x) { [x.class, x.wave_type] }
            free = olds.select { |x| x.is_a?(Tone) && !@taken[x.__id__] }.group_by(&kind)
            return if free.empty?
            news.each { |x| (o = !@seen[x.__id__] && x.is_a?(Tone) && free[kind.(x)]&.shift) && pair(o, x) }
          end

          # Leaves what the voices of synth +n+ hold as it was built (else every
          # new voice took the state of the old one's first, and played its note).
          def fresh(n)
            n.lane_graphs.each { |g| g.each { |x| @own[x.__id__] = true } }
          end

          def carries?(x) = Carry.stateful?(x) || x.is_a?(Synth)

          def by_class(list) = list.select { |x| carries?(x) }.group_by(&:class)
        end
      end
    end
  end
end
