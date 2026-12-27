module MB
  module Sound
    module UI
      module Inspect
        # The knobs that set where a moving param starts (NodeInfo#bases): of
        # `(knob(:cutoff) * 2 ** (env * knob(:env_mod))).clip(20, 16000)`,
        # `cutoff`.  "I am on the cutoff line, and it still bugs me that I
        # cannot change the base cutoff from there" (his note, 2026-12-26).
        #
        # It reads the param's arithmetic with everything that moves at rest: a
        # signal (an envelope, an LFO, a velocity) is 0, a sum is what is left
        # of it, a product with a signal in it is nothing (the other factor is
        # how far it moves), and a power is 1.  Where no knob is left so, the
        # knobs in its powers set it (`(freq + 150) * 2 ** (mallet * 3 + ...)`).
        module Bases
          # Nodes looked at for one param, at most.
          MOST = 200

          NONE = {}.freeze

          class << self
            # { param => [knob names] } of +node+'s params that a signal moves:
            # one name where one knob sets its base, more where several do, none
            # where no knob does.  Params that one knob turns already (+turned+:
            # Inspect.param_knobs) are left out, as are those that only follow
            # something (a gate, a note's frequency): no knob is in them (+feeds+:
            # Inspect.param_feeds, the knobs of those with two or more).
            def of(node, turned, feeds)
              return NONE unless node.respond_to?(:params)

              (node.params rescue {}).each_with_object({}) { |(name, src), h|
                next if turned.key?(name) || src.is_a?(Numeric) || ValueSource.knob_of(Settings.unwrap(src))

                found = [false, true].lazy.map { |powers| rest(src, [MOST, powers]) || [] }.find(&:any?).to_a.uniq
                next if found.empty? && !feeds.key?(name)

                # (a sum's own number, a knob at 0 as the code has it: `knob(:cutoff)
                # + env * 900` starts at the other)
                found = found.reject { |k| inner?(k) && k.cell.written == 0 } if found.any? { |k| !inner?(k) || k.cell.written != 0 }
                h[name] = found.map(&:name).uniq.freeze
              }.freeze
            end

            private

            # What +x+ is with its signals at rest: the Knobs that set it ([] for
            # a number), or nil for nothing (0).  +left+: how many more nodes to
            # look at, and whether powers count.
            def rest(x, left)
              return x == 0 ? nil : [] if x.is_a?(Numeric)
              return nil if (left[0] -= 1) < 0

              x = Settings.unwrap(x)
              k = ValueSource.knob_of(x)
              return k.name ? [k] : [] if k

              case x
              when GraphNode::Constant then rest(x.constant, left)
              when Notes::Frequency then [] # (a pitch: never 0)
              when Notes::Control then rest(x.spec.default_value, left) # (a controller nobody moved: the brightness is 1, the mod wheel 0)
              when GraphNode::MapNode then map_node(x, left)
              when GraphNode::Multiplier then product([*x.sources.values, x.constant], left)
              when GraphNode::Mixer then sum([*x.sources.reject { |n, _| n.match?(LEVEL) }.values, *number(x)], left)
              when GraphNode::BinaryOperation then operation(x, left)
              when GraphNode::Shaper then rest(x.sources[:input], left)
              when GraphNode::ProcNode then sum(x.sources.values, left)
              end
            end

            # The number a sum adds, when it is one (a Strip's offset, a knob
            # maybe, is among its sources).
            def number(mixer) = [mixer.is_a?(GraphNode::Strip) ? mixer.offset : mixer.constant].grep(Numeric)

            # The port of a wire's level into a Strip.
            LEVEL = /\Alevel\W?_?\d/

            def map_node(x, left)
              base = rest(x.base, left)
              return base && left[1] ? base | (rest(x.source, left) || []) : base unless x.curve == :linear

              from = rest(x.source, left)
              by = rest(x.amount, left)
              # (how far a knob moves it is a cable's amount, not a base; a note's
              # frequency times a number starts at that number)
              by = by.reject { |k| inner?(k) } if by && from && !from.empty?
              moved = from | by if from && by
              base && moved ? base | moved : base || moved
            end

            # True for a knob that is a number in the code.
            def inner?(k) = k.cell&.literal? == true

            def operation(x, left)
              a, b = x.sources.values_at(:input, :operand)
              case x.operator.to_s
              when '**' then (rest(a, left) || []) | ((rest(b, left) if left[1]) || [])
              when '*', '/' then product([a, b], left)
              else sum([a, b], left)
              end
            end

            def product(list, left)
              list.compact.reduce([]) { |all, v| all | (rest(v, left) || (return nil)) }
            end

            def sum(list, left)
              list.filter_map { |v| rest(v, left) }.reduce { |a, b| a | b }
            end
          end
        end
      end
    end
  end
end
