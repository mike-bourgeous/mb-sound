module MB
  module Sound
    class Session
      class Container
        # The route keys of the settings-holding nodes of one graph (K40 C,
        # knobs fixes 3; live knobs M5): each node is named by the nearest
        # name downstream and the parameters its route enters on the way
        # (Container#keys_for says how; :"filter/cutoff/env").  A builder's
        # section (GraphNode::BuilderSection: `.flanger(:jet)`) stands for
        # what the builder wired: one key, its word, for its settings; the
        # nodes it built inside have none.
        #
        # How sets before format 38 named nodes: OldNames, a frozen copy that
        # nothing here changes.
        class Routes
          # { node (or section) => key }, by identity.
          attr_reader :keys

          # +order+ lists the graph's nodes (Container.walk); the block says
          # which of them take a key.
          def initialize(order, &keyable)
            @keyable = keyable
            @inside = order.each_with_object({}.compare_by_identity) { |n, h| h[n] = true }
            readers = {}.compare_by_identity
            order.each do |n|
              next unless n.respond_to?(:sources)
              n.sources.each_value { |x| readers[x] = true unless x.is_a?(Numeric) }
            end
            @keys = {}.compare_by_identity
            @seen = {}.compare_by_identity
            @tops = {}.compare_by_identity # (a kit voice's own graph top: the voice's name names it)
            # (each entry: node, anchor segments (names), route segments below them)
            walk(order.reject { |n| readers.key?(n) }.map { |r| [r, [], [], true] }, Hash.new(0))
          end

          private

          # Names what +list+ ([[node, anchors, route, root?], ...]) reaches,
          # depth-first in its order, counting words by place in +counts+.
          def walk(list, counts)
            stack = list.reverse
            until stack.empty?
              n, sc, pre, root = stack.pop
              next if @seen.key?(n)
              @seen[n] = true
              stack.concat(place(n, sc, pre, root, counts).select { |x, *| @inside.key?(x) && !@seen.key?(x) }.reverse)
            end
          end

          # Keys +n+ and returns the entries below it.
          def place(n, sc, pre, root, counts)
            if n.respond_to?(:builder_section) && (sec = n.builder_section)
              return section(sec, sc, pre, counts)
            end

            srcs = n.respond_to?(:sources) ? n.sources.to_a.reject { |_, x| x.is_a?(Numeric) } : []
            if n.is_a?(MB::Sound::Drums::Voice)
              # (a kit voice: its library name anchors what it plays,
              # :"drums/kick/mix/resonator.level")
              vs = sc + [n.name.to_s]
              @tops[GraphNode.climb_tee_tree(n.graph)] = true
              return srcs.map { |_, x| [x, vs, [], false] }
            end
            if @keyable.call(n)
              key, own = key_of(n, sc, pre, counts)
              rel = own ? [own] : key.drop(sc.length)
              through = own ? [own] : pre
              map = n.is_a?(GraphNode::MapNode)
              return srcs.map { |port, x|
                # (a parameter's input routes through it; a signal input,
                # and a map node's base, are transparent)
                param = map && port == :base ? nil : Container.holder(n).port_parameter(port)
                [x, sc, param ? rel + Name[param.to_sym].parts.map(&:to_s) : through, false]
              }
            end
            if !root && (own = Container.anchor_name(n, @tops))
              # (a node the code named that has no parameters, a library
              # method's named mix: an anchor for what feeds it; the output
              # itself never is, so a named instrument keeps short paths)
              return srcs.map { |_, x| [x, sc + [own], [], false] }
            end
            srcs.map { |_, x| [x, sc, pre, false] }
          end

          # [key segments, own name or nil] of keyable node or section +n+
          # at this place, noted in #keys.
          def key_of(n, sc, pre, counts)
            copy = Container.channel_twin(n, @keys)
            own = Container.anchor_name(n, @tops)
            key = if copy then @keys[copy].split('/')
                  elsif own then sc + [own] # (a name is an anchor: never under a route)
                  else sc + pre + [counted(Container.route_word(n), sc + pre, counts)]
                  end
            @keys[n] = key.join('/')
            [key, own]
          end

          def counted(word, place, counts)
            at = (place + [word]).join('/')
            i = counts[at]
            counts[at] += 1
            i == 0 ? word : "#{word}[#{i}]"
          end

          # A builder's section: its key, then the nodes given for its
          # settings (under their names) and its audio inputs and block
          # (transparent: in its place).
          def section(sec, sc, pre, counts)
            return [] if @keys.key?(sec)

            key, own = key_of(sec, sc, pre, counts)
            rel = own ? [own] : key.drop(sc.length)
            through = own ? [own] : pre
            sec.given_nodes.map { |name, x| [x, sc, rel + [name.to_s], false] } +
              sec.block_nodes.map { |x| [x, sc, rel, false] } +
              sec.inputs.map { |x| [x, sc, through, false] }
          end
        end
      end
    end
  end
end
