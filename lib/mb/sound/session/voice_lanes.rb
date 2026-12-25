module MB
  module Sound
    class Session
      class Container
        # The voices of the Synths one build of a track's sound made, and
        # the keys of the nodes in them (Container#adopt).
        #
        # A synth built inside another's voice block is there once for each
        # of its voices: those copies are one group, with one set of names,
        # as the voices themselves are.
        class VoiceLanes
          # The Synths, in the order they were built.
          attr_reader :synths

          # { Synth => [[node, key], ...] } of each one's first voice, once
          # named (#name).
          attr_reader :keys

          # +synths+ are Synths not prepared yet (Synth#lane_roots), of
          # Container +container+.  +known+: see Container.walk.
          def initialize(container, synths, known = {}.compare_by_identity)
            @container = container
            @synths = synths
            @whole = by_synth { |s| s.lane_roots.map { |roots| Container.walk(roots, known) } }
            @nested = by_synth { |s| @whole[s].map { |order| order.grep(MB::Sound::Synth).select { |x| @whole.key?(x) } } }
            @own = by_synth { |s| @whole[s].each_with_index.map { |order, i| without(order, @nested[s][i]) } }
            @group = by_synth { |s| [s] }
            @inner = {}.compare_by_identity
            within = @nested.each_value.with_object({}.compare_by_identity) { |lanes, h| lanes.each { |l| l.each { |s| h[s] = true } } }
            @synths.each { |s| gather([s]) unless within.key?(s) }
            @routes = {}.compare_by_identity
            @keys = {}.compare_by_identity
            @places = []
          end

          # { node => key } of every node that takes a word, keyed or not, of
          # each synth named (#name).
          attr_reader :places

          # Gives every key the name +words+ (a PlayerWords) has for it.
          def rename(words)
            lists = {}.compare_by_identity
            @keys.transform_values! { |l| lists[l] ||= l.map { |n, k| [n, words.name(k)] } }
          end

          # Every node of every voice, by identity ({ node => true }).
          def nodes
            @whole.each_value.with_object({}.compare_by_identity) { |lanes, h| lanes.each { |g| g.each { |n| h[n] = true } } }
          end

          # The nodes of each voice of +synth+, without those of a synth in it.
          def orders(synth) = @own[synth]

          # The nodes of the first voice of +synth+, with those of a synth in
          # it.
          def whole(synth) = @whole[synth][0]

          # The Routes of the first voice adopted, +synth+'s, by its own names;
          # nil for a later synth, whose nodes may read ones changed since.
          def first_routes(synth) = (routes(synth) if @keys.each_key.first.equal?(synth))

          # True for the one of its group whose first voice names them all.
          def first?(synth) = @group[synth][0].equal?(synth)

          # The keys each synth's nodes would have if it were the only one.
          def alone
            leaders.flat_map { |s| @container.keys_for(first(s), routes(s)).map(&:last) }
          end

          # Names every synth's nodes: +order+ lists the Synths from the
          # output, and +chain+ the keys of the nodes after them ([[node, key],
          # ...]).  The first keeps what it has alone, unless they are +hidden+
          # (the graph shows none of them): then the chain's names go first.
          def name(order, chain, hidden: false)
            used = hidden ? Routes.beginnings(chain.map(&:last)) : nil
            given = {}.compare_by_identity
            nested_too(order.select { |s| @whole.key?(s) }).each do |s|
              r = routes(s)
              r = @container.routes_of(first(s), used: used, given: given) if used
              list = @container.keys_for(first(s), r)
              @group[s].each { |x| @keys[x] = list }
              given.merge!(r.places)
              @places << r.places
              used ||= Routes.beginnings(chain.map(&:last))
              used.merge(Routes.beginnings(r.places.values))
            end
            self
          end

          private

          def by_synth = @synths.each_with_object({}.compare_by_identity) { |s, h| h[s] = yield(s) }

          def first(synth) = @own[synth][0]

          def leaders = @synths.select { |s| first?(s) }

          def routes(synth) = @routes[synth] ||= @container.routes_of(first(synth))

          # +order+ without the voices of +synths+.
          def without(order, synths)
            return order if synths.empty?

            inside = synths.each_with_object({}.compare_by_identity) { |s, h| @whole[s].each { |g| g.each { |n| h[n] = true } } }
            order.reject { |n| inside.key?(n) }
          end

          # Groups the copies of each synth in the voices of +copies+ (one
          # synth, or its copies in another's voices), by their place in the
          # voice, and those in them.
          def gather(copies)
            copies.each { |s| @group[s] = copies }
            lists = copies.flat_map { |s|
              @own[s].each_with_index.map { |order, i|
                next [] if @nested[s][i].empty?
                @container.routes_of(order).places.keys.grep(MB::Sound::Synth) | order.grep(MB::Sound::Synth)
              }
            }
            @inner[copies[0]] = lists.flatten
            (lists.map(&:length).max || 0).times { |at|
              list = lists.filter_map { |l| l[at] }.uniq(&:__id__).reject { |s| @group[s].length > 1 }
              gather(list) unless list.empty?
            }
          end

          # +order+ with the synths in each one's voices after it; those not
          # reached (another voice's, of another shape) at the end.
          def nested_too(order)
            seen = {}.compare_by_identity
            visit = ->(s) {
              s = @group[s][0]
              next if seen.key?(s)
              seen[s] = true
              @inner[s]&.each(&visit)
            }
            order.each(&visit)
            leaders.each(&visit)
            seen.keys
          end
        end
      end
    end
  end
end
