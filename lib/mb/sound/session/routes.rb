module MB
  module Sound
    class Session
      class Container
        # The route keys of the settings-holding nodes of one graph (K40 C,
        # knobs fixes 3; live knobs M5): each node is named by the nearest
        # name downstream and the parameters its route enters on the way
        # (Container#keys_for says how; :"filter/cutoff/env").  Two kinds
        # of place stand for more than one node:
        #
        # - a builder's section (GraphNode::BuilderSection: `.flanger(:jet)`):
        #   one key, the builder's word, for its settings; the nodes it
        #   built inside have none;
        # - a unison (GraphNode::ChannelMixer::Unison): what its block
        #   builds for every copy is one place under its word,
        #   :"unison/lp4", which the copies share, each a member of it by
        #   index (:"unison[3]/lp4").  A node the copies share already (an
        #   envelope read by all of them) is no member.  A second unison at
        #   one place is `unison2`.
        #
        # +groups: false+ names as sets before format 38 did: no sections,
        # and each copy's nodes counted apart (`lp4`, `lp4[1]`, ...).
        class Routes
          # Copy +index+ of the group whose place is +group+
          # (:"unison"): #path(key) gives the member's own key.
          Member = Data.define(:group, :index) do
            # +key+ (a group key, "unison/lp4") as this copy's
            # ("unison[3]/lp4").
            def path(key)
              raise ArgumentError, "#{key} isn't in #{group}" unless key == group || key.start_with?("#{group}/")
              "#{group}[#{index}]#{key.delete_prefix(group)}"
            end
          end

          # { node (or section) => key }, by identity.
          attr_reader :keys

          # { node (or section) => Member } of the copies' nodes.
          attr_reader :members

          # +order+ lists the graph's nodes (Container.walk); the block says
          # which of them take a key.
          def initialize(order, groups: true, &keyable)
            @keyable = keyable
            @groups = groups
            @inside = order.each_with_object({}.compare_by_identity) { |n, h| h[n] = true }
            readers = {}.compare_by_identity
            order.each do |n|
              next unless n.respond_to?(:sources)
              n.sources.each_value { |x| readers[x] = true unless x.is_a?(Numeric) }
            end
            @keys = {}.compare_by_identity
            @members = {}.compare_by_identity
            @seen = {}.compare_by_identity
            @tops = {}.compare_by_identity # (a kit voice's own graph top: the voice's name names it)
            @member = nil
            @only = nil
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
              if @only && !@only.key?(n)
                @shared[n] ||= [n, sc, pre, false]
                next
              end
              @seen[n] = true
              stack.concat(place(n, sc, pre, root, counts).select { |x, *| @inside.key?(x) && !@seen.key?(x) }.reverse)
            end
          end

          # Keys +n+ and returns the entries below it.
          def place(n, sc, pre, root, counts)
            if @groups && n.respond_to?(:builder_section) && (sec = n.builder_section)
              return section(sec, sc, pre, counts)
            end
            return unison(n, sc, pre, counts) if @groups && n.is_a?(GraphNode::ChannelMixer::Unison)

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
                param = map && port == :base ? nil : n.port_parameter(port)
                [x, sc, param ? rel + param.to_s.split('/') : through, false]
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
            @members[n] = @member if @member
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

          # A unison: each copy's own nodes named apart, as if it were the
          # only copy, under one key; then what the copies share.
          def unison(mixer, sc, pre, counts)
            copies = mixer.inputs.map { |x| GraphNode.climb_tee_tree(x) }
            word = mixer.group_word.to_s
            at = (sc + pre + [word]).join('/')
            counts[at] += 1
            word = "#{word}#{counts[at]}" if counts[at] > 1
            rel = pre + [word]
            group = (sc + rel).join('/')

            reach = copies.map { |c| reached(c) }
            times = Hash.new(0).compare_by_identity
            reach.each { |set| set.each_key { |x| times[x] += 1 } }
            shared = {}.compare_by_identity
            outer = [@only, @member, @shared]
            begin
              copies.each_with_index do |c, i|
                @only = reach[i].select { |x, _| times[x] == 1 && (outer[0].nil? || outer[0].key?(x)) }.compare_by_identity
                @shared = shared
                # (nested: the outer copy is the member; the inner copies
                # are named by it, one of them for all)
                @member = outer[1] || Member.new(group: group, index: i)
                walk([[c, sc, rel, false]], Hash.new(0))
              end
            ensure
              @only, @member, @shared = outer
            end
            shared.values + mixer.sources.reject { |k, x| x.is_a?(Numeric) || k.to_s.start_with?('input_') }.map { |k, x| [x, sc, rel + [k.to_s], false] }
          end

          # The nodes +n+'s graph holds inside this one, itself included.
          def reached(n)
            set = {}.compare_by_identity
            stack = [n]
            until stack.empty?
              x = stack.pop
              next if set.key?(x) || !@inside.key?(x)
              set[x] = true
              stack.concat(x.sources.values.reject { |y| y.is_a?(Numeric) }) if x.respond_to?(:sources)
            end
            set
          end
        end
      end
    end
  end
end
