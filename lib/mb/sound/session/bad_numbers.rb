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

        # Warns that +owner+ makes bad numbers, once per started graph (a
        # track built again and still wrong says so again).
        def note_bad_numbers(owner)
          return if owner.bad_warned

          owner.bad_warned = true
          who = bad_numbers_owner(owner)
          rest = who == MASTER ? '' : ', and everything else plays on'
          warn "#{who} makes numbers that aren't finite (NaN or infinity): those blocks are silent#{rest}.  #{BadNumbers.hint(bad_numbers_nodes(owner))}"
        rescue StandardError => e
          warn "A graph makes numbers that aren't finite (NaN or infinity): those blocks are silent (#{e.class}: #{e.message})"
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
          # Where to look and what to write instead: the first node of
          # +nodes+ that can make a bad number from a good one (a
          # power, then a logarithm, then a division by a signal; only a
          # guess, since nothing records what each node made).
          def hint(nodes)
            if (n = nodes.find { |x| power?(x) })
              e = n.sources[:operand]
              return 'Its graph has `x ** y`, and a negative x has no such power: write `x.aabs ** y`.' unless e.is_a?(Numeric)

              "Its graph has `x ** #{e}`, and a negative x has no such power: write `x.aabs ** #{e}`, " \
                "or `x * x.aabs ** #{(e - 1).round(6)}` to keep x's sign."
            elsif (n = nodes.find { |x| x.is_a?(GraphNode::MathFunction) && %i[ln log2 log10].include?(x.function) })
              name = n.function == :ln ? 'log' : n.function
              "Its graph has `x.#{name}`, and only an x above 0 has a logarithm: write `x.aclip(1e-6, nil).#{name}`."
            elsif nodes.any? { |x| x.is_a?(GraphNode::BinaryOperation) && x.operator == '/' && x.sources[:operand].respond_to?(:sample) }
              'Its graph has `x / y`, which is infinite where y is 0: keep y above 0, e.g. `x / y.aclip(1e-3, nil)`.'
            else
              'Look for a power of a negative number, a log of 0, or a division by 0 in it.'
            end
          end

          private


          # True for a `**` that has no value for a negative base: a whole
          # number's power always has one, and a base that is a number or a
          # knob above 0 isn't negative.
          def power?(n)
            return false unless n.is_a?(GraphNode::BinaryOperation) && n.operator == '**'
            return false if n.fast_power_base

            e = n.sources[:operand]
            !e.is_a?(Numeric) || (e.respond_to?(:real?) && e.real? && e != e.round)
          end
        end
      end
    end
  end
end
