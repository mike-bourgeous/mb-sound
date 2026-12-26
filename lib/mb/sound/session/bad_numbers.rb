module MB
  module Sound
    class Session
      # Keeps a track, bus, or master chain that makes numbers that aren't
      # finite (NaN, infinities: a power of a negative number, a log of 0, a
      # division by zero) out of the mix, and says once whose they are.
      #
      # What a player's graph or a chain gives is checked before anything
      # hears it (its fades, sends, readers, and the mix): a block with a
      # bad number is silence on every channel, and everything else plays
      # on.  Checking a buffer is one pass of integer operations
      # (FastArithmetic.all_finite).  The kernels let go of a bad number by
      # themselves (Finite), so a graph is heard again from its first
      # finite block, and a fixed track (`track :x` again) at once.
      module BadNumbers
        # What messages call the master chain.
        MASTER = 'The master'

        # +data+ (an Array of one buffer per channel, from player or master
        # Chain +owner+) if its numbers are finite, else silence as long.
        def finite_data(data, owner)
          i = -1
          while (i += 1) < data.length # (no blocks: every player, every buffer)
            d = data[i]
            next if d.nil? || d.empty? || Finite.all?(d)

            note_bad_numbers(owner)
            return data.map { |x| x && Numo::SFloat.zeros(x.length) }
          end
          data
        end

        private

        # Warns that +owner+ makes bad numbers, once until its graph changes:
        # a track started again says nothing new, and one defined again and
        # still wrong does.  A rehearsal (Warming), which nobody hears and
        # which turns every knob to numbers of its own, says nothing.
        def note_bad_numbers(owner)
          return if owner.bad_warned || sandbox?

          owner.bad_warned = true
          return if bad_numbers_said?(owner)

          who = bad_numbers_owner(owner)
          rest = who == MASTER ? '' : ', and everything else plays on'
          warn "#{who} makes numbers that aren't finite (NaN or infinity): those blocks are silent#{rest}.  #{BadNumbers.hint(bad_numbers_nodes(owner))}"
        rescue StandardError => e
          warn "A graph makes numbers that aren't finite (NaN or infinity): those blocks are silent (#{e.class}: #{e.message})"
        end

        # True if an earlier player of +owner+'s name said so for the same
        # graph: the track's build (Arrangement::Track#build_rev), or for a
        # player of no track (`bg :x, graph`) the same kinds of nodes and
        # the same hint.  A bus's or the master's chain is built once for
        # each change.
        def bad_numbers_said?(owner)
          return false if owner.is_a?(Master::Chain)

          key = @arrangement&.tracks&.[](owner.name)&.build_rev
          key ||= bad_numbers_nodes(owner).then { |nodes| [BadNumbers.hint(nodes), nodes.map(&:class).tally] }
          said = (@bad_numbers_said ||= {})
          return true if said[owner.name] == key

          said[owner.name] = key
          false
        end

        # The nodes of +owner+'s graph, from the lists the Session keeps
        # (Strip#graph_node_set), not a new walk on the render thread.
        def bad_numbers_nodes(owner)
          graph = owner.is_a?(Master::Chain) ? owner.chain_graph : owner.input
          graph_node_set(graph, GraphNode.structure_changes)[0]
        end

        def bad_numbers_owner(owner)
          if owner.is_a?(Master::Chain)
            owner.label.nil? || owner.label == 'master' ? MASTER : "Bus #{owner.label.to_sym.inspect}"
          elsif @arrangement&.tracks&.key?(owner.name)
            "Track #{owner.name.inspect}"
          else
            "Player #{owner.name.inspect}"
          end
        end

        class << self
          # Where to look and what to write instead: the likeliest of
          # +nodes+ to make a bad number from a good one, by what its input
          # can be (.bounds): a power, then a logarithm, then a division.
          # Only a guess, since nothing records what each node made, and
          # worded as one; the code it gives plays for every x and y a
          # signal can hold.
          def hint(nodes)
            powers = nodes.select { |x| binary?(x, '**') }
            if (n = powers.find { |x| roots_negative?(x) } || powers.find { |x| negative_power?(x) } || powers.find { |x| open_power?(x) })
              power_hint(n)
            elsif (n = nodes.find { |x| x.is_a?(GraphNode::MathFunction) && %i[ln log2 log10].include?(x.function) && bounds(x.sources[:input])[0] <= 0 })
              name = n.function == :ln ? 'log' : n.function
              "Perhaps its `x.#{name}`: only an x above 0 has a logarithm.  `x.aclip(1e-6, nil).#{name}` always has one."
            elsif nodes.any? { |x| binary?(x, '/') && holds_zero?(x.sources[:operand]) }
              'Perhaps its `x / y`, which is infinite where y is 0.  `x / y.aclip(0.1, nil)` keeps y above 0.'
            else
              'Look for a power of a negative number, a log of 0, or a division by 0 in it.'
            end
          end

          # The lowest and highest value +v+ (a number or node) can have, as
          # far as its graph says ([-Infinity, Infinity] if it doesn't).
          # +seen+ keeps each node's, so one read in many places (or through
          # itself) is worked out once.
          def bounds(v, seen = {}.compare_by_identity)
            return [v.to_f, v.to_f] if v.is_a?(Numeric) && v.real?
            return ANY unless v.respond_to?(:sample)

            n = GraphNode.climb_tee_tree(v)
            return seen[n] if seen[n]

            seen[n] = ANY
            r = node_bounds(n, seen)
            seen[n] = r.any?(&:nan?) ? ANY : r
          rescue StandardError
            ANY
          end

          private

          def binary?(n, operator)
            n.is_a?(GraphNode::BinaryOperation) && n.operator == operator
          end

          # .bounds of node +n+ from its inputs'.
          def node_bounds(n, seen)
            case n
            when GraphNode::Constant then bounds(n.constant)
            when Tone # (a feedback sine passes its range)
              r = n.range
              r.is_a?(Range) && r.begin.is_a?(Numeric) && r.end.is_a?(Numeric) && !n.fm_feedback? ? [r.begin.to_f, r.end.to_f].minmax : ANY
            when GraphNode::Shaper then shaper_bounds(n, seen)
            when GraphNode::Mixer
              n.summands.zip(n.gains).map { |x, g| times(bounds(x, seen), bounds(g, seen)) }.reduce(bounds(n.constant)) { |a, b| plus(a, b) }
            when GraphNode::Multiplier
              n.multiplicand_counts.map { |x, c| c.even? ? [0.0, Float::INFINITY] : bounds(x, seen) }.reduce(bounds(n.constant)) { |a, b| times(a, b) }
            when GraphNode::MapNode
              if n.curve == :linear
                plus(bounds(n.base, seen), times(n.shape ? n.shape.extent : bounds(n.sources[:source], seen), bounds(n.amount, seen)))
              else # (a pitch or dB curve multiplies its base by a number above 0)
                bounds(n.base, seen)[0] > 0 ? [Float::MIN, Float::INFINITY] : ANY
              end
            when GraphNode::BinaryOperation
              e = n.sources[:operand]
              n.operator == '**' && (bounds(n.sources[:input], seen)[0] >= 0 || (e.is_a?(Integer) && e.even?)) ? [0.0, Float::INFINITY] : ANY
            else ANY
            end
          end

          # The sum of two .bounds.
          def plus(a, b)
            [a[0] + b[0], a[1] + b[1]]
          end

          # The product of two .bounds (0 times anything is 0 here).
          def times(a, b)
            a.product(b).map { |x, y| x == 0 || y == 0 ? 0.0 : x * y }.minmax
          end

          def shaper_bounds(n, seen)
            case n.mode
            when :abs then [0.0, Float::INFINITY]
            when :clip
              lo, hi = bounds(n.sources[:input], seen)
              [[lo, (n.p1 || lo).to_f].max, [hi, (n.p2 || hi).to_f].min]
            else ANY
            end
          end

          def holds_zero?(v)
            return false unless v.respond_to?(:sample)

            lo, hi = bounds(v)
            lo <= 0 && hi >= 0
          end

          # A `**` whose base can be negative and whose power isn't (or, for
          # a signal, may not be) a whole number, which always has a value.
          def roots_negative?(n)
            e = n.sources[:operand]
            return false unless bounds(n.sources[:input])[0] < 0

            e.respond_to?(:sample) || (e.is_a?(Numeric) && e.real? && e != e.round)
          end

          # A `**` with a power below 0 whose base can be 0.
          def negative_power?(n)
            e = n.sources[:operand]
            e.is_a?(Numeric) && e.real? && e < 0 && holds_zero?(n.sources[:input])
          end

          # A `**` with a signal's power that can be below 0 where its base
          # can be 0.
          def open_power?(n)
            e = n.sources[:operand]
            e.respond_to?(:sample) && bounds(e)[0] < 0 && holds_zero?(n.sources[:input])
          end

          # The hint for a `**`.
          def power_hint(n)
            e = n.sources[:operand]
            signed = bounds(n.sources[:input])[0] < 0
            if e.respond_to?(:sample)
              why = signed ? 'a negative x has no power that is not whole' : 'a power below 0 is infinite where x is 0'
              return "Perhaps its `x ** y`: #{why}.  `x.aabs.aclip(1e-3, nil) ** y` always has a value."
            end
            if e < 0
              return "Perhaps its `x ** #{e}`: a power below 0 is infinite where x is 0#{' (and a negative x has none)' if e != e.round}.  " \
                "`x.aclip(0.1, nil) ** #{e}` keeps x above 0."
            end

            # (a power below 0 needs its x kept off 0)
            sign = e < 1 ? "x * x.aabs.aclip(1e-6, nil) ** #{(e - 1).round(6)}" : "x * x.aabs ** #{(e - 1).round(6)}"
            "Perhaps its `x ** #{e}`: a negative x has no such power.  `x.aabs ** #{e}` always has one, and `#{sign}` keeps x's sign."
          end
        end

        # .bounds of a node that doesn't say.
        ANY = [-Float::INFINITY, Float::INFINITY].freeze
      end
    end
  end
end
