module MB
  module Sound
    class Session
      class Container
        # What adopting a Synth's first voice found, for the voices after it
        # (Container#adopt_lanes): they are the same recorded calls, so their
        # declared nodes sit at the same places in the build order and read
        # the same cells wherever the code wrote the same values.  Finding
        # each again (its routes, its declaration, its cell) for all eight
        # voices was half of what a track's knobs cost a typed line.
        class SharedLane
          def initialize
            @cells = {}
          end

          # Notes the first voice: its nodes +order+ and their +keys+
          # ([[node, key], ...], Container#keys_for).
          def first(order, keys)
            return if @classes
            at = {}.compare_by_identity
            order.each_with_index do |n, i|
              sec = section(n)
              at[sec || Container.holder(n)] ||= [i, !sec.nil?]
            end
            @places = keys.map { |n, _| at[n] }
            @classes = @places.include?(nil) ? [] : order.map(&:class)
          end

          # The nodes of +order+, another voice, at the places of the first's
          # keyed ones, as Container#keys_for lists them (without their keys:
          # [[node], ...]); nil before #first and for a voice of another
          # shape.  The block says whether a node can have a key.
          def nodes(order)
            return nil unless @classes && order.length == @classes.length && order.each_with_index.all? { |n, i| n.instance_of?(@classes[i]) }

            list = @places.map { |i, sec| (sec ? section(order[i]) : yield(order[i]) && Container.holder(order[i])) || (return nil) }
            list.map { |n| [n] }
          end

          # What #add gave for declaration +d+ at +path+, or nil.
          def cell(d, path)
            was = @cells[path]
            was[1] if was && was[0].equal?(d)
          end

          # Keeps +found+ for declaration +d+ at +path+.
          def add(d, path, found) = @cells[path] = [d, found]

          # Forgets what was kept at +path+.
          def forget(path) = @cells.delete(path)

          private

          def section(n) = n.respond_to?(:builder_section) ? n.builder_section : nil
        end
      end
    end
  end
end
