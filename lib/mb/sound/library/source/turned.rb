module MB
  module Sound
    module Library
      module Source
        # Writes numbers turned inside a sound into its code where the code
        # has them: `lp4(900, resonance: 0.3)` with its resonance turned is
        # `lp4(900, resonance: 0.6)`.  The recorder knows which call made a node
        # and with what; the call in the text is the one of that name whose
        # arguments agree.  A number is written only where one call in the text
        # and one node of the sound go together (a line that builds four
        # oscillators has one number for all of them).
        class Turned
          # +body+ is the block's text; +calls+ what the sound's nodes were made by,
          # [path, GraphNode::Recipe::Call] for every one.  The block given
          # prints a value as code.
          def initialize(body, calls, &print)
            @body = body
            @calls = calls.uniq { |path, c| [path, c.name, c.args.length, c.kwargs.keys] }
            @print = print
            @edits = [] # ([from, to, text] in bytes)
            @found = []
            find(Prism.parse(body).value)
          end

          # Writes the arguments that +now+ (a Call) has and +was+, the call that
          # made the node at +path+, doesn't, once.  Returns true, or false where the
          # call can't be told from another.
          def write(path, was, now)
            args = now.args.each_index.reject { |i| same?(was.args[i], now.args[i]) }
            keys = now.kwargs.keys.reject { |k| was.kwargs.key?(k) && same?(was.kwargs[k], now.kwargs[k]) }
            return false unless args.all? { |i| i < was.args.length && plain?(was.args[i]) && plain?(now.args[i]) } &&
              keys.all? { |k| (!was.kwargs.key?(k) || plain?(was.kwargs[k])) && plain?(now.kwargs[k]) }

            nodes = @found.select { |n| of?(n, was) }
            return false unless nodes.length == 1 && @calls.none? { |p, c| p != path && of?(nodes[0], c) }

            node = nodes[0]
            given = keywords(node)
            return false unless keys.all? { |k| given.key?(k) || (!was.kwargs.key?(k) && takes?(was, k)) }

            args.each { |i| replace(node.arguments.arguments[i], now.args[i]) }
            more = keys.reject { |k| given[k] && replace(given[k].value, now.kwargs[k]) }
            add(node, more.map { |k| "#{k}: #{@print.(now.kwargs[k])}" }) unless more.empty?
            true
          end

          # The text with what was written.
          def text
            out = @body.b
            @edits.sort_by { |a, b, _| [-a, -b] }.each { |a, b, t| out[a...b] = t.b }
            out.force_encoding(@body.encoding)
          end

          private

          def find(node)
            @found << node if node.is_a?(Prism::CallNode)
            node.compact_child_nodes.each { |c| find(c) }
          end

          def keywords(node)
            hash = node.arguments&.arguments&.last
            return {} unless hash.is_a?(Prism::KeywordHashNode)
            hash.elements.grep(Prism::AssocNode).select { |e| e.key.is_a?(Prism::SymbolNode) }.to_h { |e| [e.key.unescaped.to_sym, e] }
          end

          # True if +node+ may be the text of call +c+: its name, as many
          # arguments, and the same numbers where both have one.
          def of?(node, c)
            return false unless node.name == c.name
            list = node.arguments&.arguments.to_a.reject { |a| a.is_a?(Prism::KeywordHashNode) }
            given = keywords(node)
            return false if list.length != c.args.length || list.any?(Prism::SplatNode) || !(given.keys - c.kwargs.keys).empty?
            splat = node.arguments&.arguments&.last.then { |h| h.is_a?(Prism::KeywordHashNode) && h.elements.length > given.length }
            return false unless splat || given.length == c.kwargs.length
            list.zip(c.args).all? { |a, v| agree?(a, v) } && given.all? { |k, e| agree?(e.value, c.kwargs[k]) }
          end

          def agree?(node, v)
            case node
            when Prism::IntegerNode, Prism::FloatNode then v.is_a?(Numeric) && same?(node.value, v)
            when Prism::SymbolNode then node.unescaped.to_sym == v
            else true
            end
          end

          # True if the method that +c+ calls takes keyword +k+ (`acid_env` makes
          # an envelope, and takes few of an envelope's settings).
          def takes?(c, k)
            return true unless c.receiver.respond_to?(c.name)
            # (the recorder's own method, which takes anything, is in front)
            m = c.receiver.method(c.name)
            m = m.super_method while m.super_method && m.parameters.any? { |type, _| type == :keyrest }
            m.parameters.any? { |type, n| type == :keyrest || (%i[key keyreq].include?(type) && n == k) }
          end

          def plain?(v) = v.is_a?(Numeric) || v.is_a?(Symbol) || v == true || v == false || !RubyValue.text(v).nil?

          def same?(a, b)
            return a == b unless a.is_a?(Numeric) && b.is_a?(Numeric)
            x = Param.magnitude(a).to_f
            y = Param.magnitude(b).to_f
            (x - y).abs <= 1e-9 * [x.abs, y.abs, 1].max
          end

          def replace(node, v) = @edits << [node.location.start_offset, node.location.end_offset, @print.(v)]

          def add(node, texts)
            if node.arguments
              at = node.arguments.location.end_offset
              @edits << [at, at, ", #{texts.join(', ')}"]
            else
              @edits << (node.opening_loc ? [node.opening_loc.end_offset, node.opening_loc.end_offset, texts.join(', ')] : [node.message_loc.end_offset, node.message_loc.end_offset, "(#{texts.join(', ')})"])
            end
          end
        end
      end
    end
  end
end
