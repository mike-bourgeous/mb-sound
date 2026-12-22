module MB
  module Sound
    class Session
      class Container
        # The names sets saved before format 38 gave the numbers inside a
        # sound, as the code of format 37 made them (dd1b6095a): a frozen
        # copy, words and all, so an old set's lines find their nodes
        # whatever a class declares or a word becomes today
        # (Container#legacy!).
        #
        # Nothing here may call today's naming (Routes, Container.route_word,
        # .anchor_name, .word_of, .source_word, #port_parameter, #declared),
        # and nothing here changes when they do
        # (spec/lib/mb/sound/session/old_names_spec.rb).  Both reviews of
        # live knobs M5 found old sets losing lines because this rule was
        # worked out with today's code.
        module OldNames
          # The classes that took a key then, and the inputs of each that a
          # route went through by name.
          SETTINGS = {
            'MB::Sound::GraphNode::FourPole' => %i[cutoff resonance drive],
            'MB::Sound::GraphNode::MapNode' => %i[base amount],
            'MB::Sound::GraphNode::Strip' => %i[offset],
            'MB::Sound::Envelope' => %i[attack decay sustain release],
            'MB::Sound::Notes::Glide' => %i[time],
            'MB::Sound::Tone' => %i[scan],
          }.each_value(&:freeze).freeze

          class << self
            # The SETTINGS inputs of +node+'s class (or the one it descends
            # from), or nil.
            def settings(node)
              node.class.ancestors.each { |c| (list = SETTINGS[c.name]) && (return list) }
              nil
            end

            # True for a node container +name+ gave a key then.
            def keyed?(n, name)
              !settings(n).nil? &&
                !(n.is_a?(GraphNode::MapNode) && n.derived?) &&
                !(n.container_path && !n.container_path.to_s.start_with?("#{name}/"))
            end

            # { node => key } by format 37's rule, the first route (K40 C),
            # for the nodes +order+ of container +name+.
            def routes(order, name)
              inside = order.each_with_object({}.compare_by_identity) { |n, h| h[n] = true }
              readers = {}.compare_by_identity
              order.each do |n|
                next unless n.respond_to?(:sources)
                n.sources.each_value { |x| readers[x] = true unless x.is_a?(Numeric) }
              end
              roots = order.reject { |n| readers.key?(n) }
              keys = {}.compare_by_identity
              counts = Hash.new(0)
              seen = {}.compare_by_identity
              tops = {}.compare_by_identity
              # (each entry: node, anchor segments (names), route segments below them)
              stack = roots.reverse.map { |r| [r, [], [], true] }
              until stack.empty?
                n, sc, pre, root = stack.pop
                next if seen.key?(n)
                seen[n] = true
                srcs = n.respond_to?(:sources) ? n.sources.to_a : []
                inner = ->(_port) { [sc, pre] }
                if n.is_a?(MB::Sound::Drums::Voice)
                  vs = sc + [n.name.to_s]
                  tops[GraphNode.climb_tee_tree(n.graph)] = true
                  inner = ->(_) { [vs, []] }
                elsif keyed?(n, name)
                  copy = channel_twin(n, keys)
                  own = anchor(n, tops)
                  if copy
                    key = keys[copy].split('/')
                  elsif own
                    key = sc + [own]
                  else
                    w = word(n)
                    place = (sc + pre + [w]).join('/')
                    i = counts[place]
                    counts[place] += 1
                    key = sc + pre + [i == 0 ? w : "#{w}[#{i}]"]
                  end
                  keys[n] = key.join('/')
                  params = settings(n)
                  rel = own ? [own] : key.drop(sc.length)
                  through = own ? [own] : pre
                  map = n.is_a?(GraphNode::MapNode)
                  inner = ->(port) { params.include?(port) && !(map && port == :base) ? [sc, rel + [port.to_s]] : [sc, through] }
                elsif !root && (own = anchor(n, tops))
                  ns = sc + [own]
                  inner = ->(_) { [ns, []] }
                end
                srcs.reverse_each { |port, x| stack << [x, *inner.(port), false] if inside.key?(x) && !seen.key?(x) }
              end
              keys
            end

            # { node => key } by the rule before format 37: names, else a
            # call's place among calls of its word, else build order.
            def calls(order, name)
              counts = Hash.new(0)
              order.each_with_object({}.compare_by_identity) { |n, keys|
                next unless keyed?(n, name)
                twin = channel_twin(n, keys)
                keys[n] = twin ? keys[twin] : call_key(n, counts)
              }
            end

            # The word of source +src+ in a sum's level or a cable's amount
            # (`mix/saw.level`).
            def source_word(src, depth = 0)
              n = GraphNode.climb_tee_tree(src)
              k = n.is_a?(GraphNode::Knob::Reader) ? n.knob : n
              return k.name.to_s.split('/').last.to_s.sub(/\[\d+\]\z/, '') if k.is_a?(GraphNode::Knob) && k.name
              call = GraphNode::Recipe.record_of(n)&.call
              w = call&.name&.to_s
              w = 'lfo' if w.nil? && n.is_a?(MB::Sound::Tone) && n.respond_to?(:lfo?) && n.lfo?
              operator = w&.match?(/\A(\*|\+|-|\/|\*\*)\z/)
              named = n.respond_to?(:named?) && n.named?
              return w if w && !operator && !(named && GraphNode::Recipe.config_of(n).any? { |c| c.name == :named })

              if named
                nw = n.graph_node_name.to_s.downcase.gsub(/[^a-z0-9]+/, '_').gsub(/\A_+|_+\z/, '')
                return nw unless nw.empty?
              end
              product = n.is_a?(GraphNode::Multiplier) || n.is_a?(GraphNode::BinaryOperation) || (n.is_a?(GraphNode::Mixer) && !n.is_a?(GraphNode::Strip))
              if (w.nil? && product) || operator
                first = (n.respond_to?(:sources) ? n.sources.values : []).find { |x|
                  x.respond_to?(:sample) && !GraphNode.climb_tee_tree(x).is_a?(GraphNode::Constant)
                }
                return source_word(first, depth + 1) if first && !first.equal?(src) && depth < 8
              end
              w || class_word(n)
            end

            private

            def channel_twin(n, keys)
              group = n.respond_to?(:channel_group) && n.channel_group or return nil
              group.members.find { |m| !m.equal?(n) && m.instance_of?(n.class) && keys.key?(m) }
            end

            def anchor(n, tops)
              return nil unless n.respond_to?(:named?) && n.named? && !tops.key?(n)
              return nil if n.is_a?(GraphNode::Tee) || n.is_a?(GraphNode::Tee::Branch)
              nm = n.instance_variable_get(:@graph_node_name).to_s
              nm.match?(/\A[A-Za-z_]\w*\z/) ? nm : nil
            end

            def word(n)
              return 'mix' if n.is_a?(GraphNode::Strip)
              call_word(n)&.name&.to_s || class_word(n)
            end

            # The call that made +n+ (a channel copy's: its bundle's).
            def call_word(n)
              call = GraphNode::Recipe.record_of(n)&.call
              call = Arrangement::LiteralBinding.call_of(n.channel_group.bundle) if call&.name == :[] && n.channel_group&.bundle
              call
            end

            def class_word(n)
              case n
              when GraphNode::FourPole then n.kernel_filter.mode == :diode ? 'diode' : 'lp4'
              when GraphNode::MapNode then 'around'
              when MB::Sound::Envelope then 'env'
              else (n.class.name || 'node').split('::').last.gsub(/([a-z])([A-Z])/, '\1_\2').downcase
              end
            end

            def call_key(n, counts)
              return n.instance_variable_get(:@graph_node_name).to_s if n.named?
              if n.is_a?(GraphNode::Strip)
                w = 'sum'
              else
                call = call_word(n)
                w = call&.name&.to_s || class_word(n)
                ord = call&.ordinal
              end
              unless ord
                ord = counts[w]
                counts[w] += 1
              end
              ord.to_i == 0 ? w : "#{w}[#{ord}]"
            end
          end
        end
      end
    end
  end
end
