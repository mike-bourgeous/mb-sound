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
        #   builds for copy 3 is under :"unison[3]", so every node has a key
        #   of its own, and the copies share a place by the same key without
        #   the index (:"unison/lp4"; Container.group_of).  A node the
        #   copies share already (an envelope read by all of them) has no
        #   index.  A second unison at one place is `unison2`.
        #
        # +old: true+ names nodes as sets before format 38 did: no sections,
        # each copy's nodes counted apart (`lp4`, `lp4[1]`, ...), and only
        # what OLD_SETTINGS lists.
        class Routes
          # The classes that took a key before format 38, and the inputs of
          # each that a route went through by name.  What a class declares
          # today must never change what an old set's paths meant, so this
          # list never changes (a new class joins only today's rule).
          OLD_SETTINGS = {
            'MB::Sound::GraphNode::FourPole' => %i[cutoff resonance drive],
            'MB::Sound::GraphNode::MapNode' => %i[base amount],
            'MB::Sound::GraphNode::Strip' => %i[offset],
            'MB::Sound::Envelope' => %i[attack decay sustain release],
            'MB::Sound::Notes::Glide' => %i[time],
            'MB::Sound::Tone' => %i[scan],
          }.freeze

          # The OLD_SETTINGS inputs of +node+'s class (or the one it
          # descends from), or nil.
          def self.old_settings(node)
            node.class.ancestors.each { |c| (list = OLD_SETTINGS[c.name]) && (return list) }
            nil
          end

          # { node (or section) => key }, by identity.
          attr_reader :keys

          # +order+ lists the graph's nodes (Container.walk); the block says
          # which of them take a key.
          def initialize(order, old: false, &keyable)
            @keyable = old ? ->(n) { Routes.old_settings(n) && keyable.call(n) } : keyable
            @old = old
            @inside = order.each_with_object({}.compare_by_identity) { |n, h| h[n] = true }
            readers = {}.compare_by_identity
            order.each do |n|
              next unless n.respond_to?(:sources)
              n.sources.each_value { |x| readers[x] = true unless x.is_a?(Numeric) }
            end
            @keys = {}.compare_by_identity
            @seen = {}.compare_by_identity
            @tops = {}.compare_by_identity # (a kit voice's own graph top: the voice's name names it)
            @only = nil
            @shared = nil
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
            if !@old && n.respond_to?(:builder_section) && (sec = n.builder_section)
              return section(sec, sc, pre, counts)
            end
            return unison(n, sc, pre, counts) if !@old && n.is_a?(GraphNode::ChannelMixer::Unison)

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
                param = if map && port == :base then nil
                        elsif @old then (port if Routes.old_settings(n).include?(port))
                        else Container.holder(n).port_parameter(port)
                        end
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

          # A unison: each copy's own nodes under its own place, which is an
          # anchor (a node the block names is :"unison[1]/filt"), counted as
          # if it were the only copy; then what the copies share, under the
          # place without an index.
          def unison(mixer, sc, pre, counts)
            copies = mixer.inputs.map { |x| GraphNode.climb_tee_tree(x) }
            word = mixer.group_word.to_s
            at = (sc + pre + [word]).join('/')
            counts[at] += 1
            word = "#{word}#{counts[at]}" if counts[at] > 1
            place = sc + pre

            reach = copies.map { |c| reached(c) }
            times = Hash.new(0).compare_by_identity
            reach.each { |set| set.each_key { |x| times[x] += 1 } }
            shared = {}.compare_by_identity
            outer = [@only, @shared]
            begin
              copies.each_with_index do |c, i|
                @only = reach[i].select { |x, _| times[x] == 1 && (outer[0].nil? || outer[0].key?(x)) }.compare_by_identity
                @shared = {}.compare_by_identity
                walk([[c, place + ["#{word}[#{i}]"], [], false]], Hash.new(0))
                @shared.each { |n, (x, s, p, r)| shared[n] ||= [x, place + [word] + s.drop(place.length + 1), p, r] }
              end
            ensure
              @only, @shared = outer
            end
            shared.values + mixer.sources.reject { |k, x| x.is_a?(Numeric) || k.to_s.start_with?('input_') }.map { |k, x| [x, place + [word], [k.to_s], false] }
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
