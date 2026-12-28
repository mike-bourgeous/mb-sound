module MB
  module Sound
    class Session
      class Container
        # The points of a curve that bends a cable (`v.keytrack.around(1200.hz,
        # 2.oct, curve: Curve[...])`), adopted as knobs once the cable has its
        # name: :"keys/lp4/cutoff/keytrack/curve/2", beside its amount,
        # :"keys/lp4/cutoff/keytrack.amount".  (Every other node's points are
        # adopted with its settings.)
        module CablePoints
          def adopt_keyed(keys, replan:, order: nil, shared: nil)
            super
            bent = keys.map(&:first).select { |n| n.is_a?(GraphNode::MapNode) && n.curve_handles && n.container_path }
            return if bent.empty?
            split = per_channel(keys)
            bent.each do |node|
              path = Name.below(node.container_path, @name)
              node.declared.each_value { |d| adopt_param(node, d, "#{path}/#{d.name}", node.named? ? :named : :role, {}.compare_by_identity, replan, split) if d.respond_to?(:family) && d.family == :curve }
            end
          end
        end
        prepend CablePoints
      end
    end
  end
end
