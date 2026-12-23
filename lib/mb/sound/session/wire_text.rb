module MB
  module Sound
    class Session
      # The rows of a patch (a source, where it goes, and how much) as the
      # lines that wire them again: `wire :"lead/cutoff", 3.hz.lfo,
      # 1.0.oct`, a muted one's `mute` after it.  One printer for a saved
      # set (GraphIO::SetWriter) and for `ruby :lead` (Container#to_ruby),
      # so both say the same.  It knows nothing of what a row is on: a live
      # cable gives its Row (GraphNode::Knob::Cable#row), and so can
      # anything else that a `wire` line makes.
      #
      # Three things a line alone can't say:
      #
      # - A source that something else in the text reads too (one `$l` for
      #   two rows, or a row and a track) is one node, so it prints as a
      #   variable above them (`lfo = 3.hz.lfo`), not once for each.  The
      #   other text is printed first, with #inputs given to its writers:
      #   they print a mark for each node a row reads.  #settle then finds
      #   the nodes read twice and names them, and #named puts the names in.
      # - A row can owe its path to others wired before it (`key[1]` is the
      #   second `key`).  Where one of those was unwired since, and the path
      #   has to stay, a row is wired in its place and taken out again, with
      #   a comment saying why.
      # - A source without Ruby: a comment in place of the line, and an
      #   entry in #unsaved for the caller to warn with.
      #
      # The rows of one destination print in the order given, which is the
      # order they were wired and is heard (octaves over hertz).
      class WireText
        # One row: +to+ is what it goes to (:"lead/cutoff"), +path+ what
        # mutes and unwires it (:"lead/cutoff/lfo"), +source+ the node read
        # or the Ruby text of a source with a name (":velocity"), +amount+
        # the Ruby text of its amount ("1.0.oct"), +muted+ true for one that
        # is off, and +after+ the paths that must have been wired before it
        # for a `wire` line to give it its path.
        Row = Data.define(:to, :path, :source, :amount, :muted, :after) do
          def initialize(to:, path:, source:, amount:, muted: false, after: []) = super

          # The node it reads, or nil for a source with a name.
          def node = source.is_a?(String) ? nil : GraphNode.climb_tee_tree(source)
        end

        # The Rows given.
        attr_reader :rows

        # [path, reason] of each row whose source has no Ruby.
        attr_reader :unsaved

        # +rows+ are the Rows.  The block makes a RubyWriter for a node,
        # given { name => node } for the nodes that have names.  +check+
        # returns why a node's code can't be used, or nil (a set document
        # reads less than Ruby does).
        def initialize(rows, check: nil, &writer)
          @rows = rows
          @writer = writer
          @marks = {}.compare_by_identity # (node => its mark in text printed so far)
          @names = {}.compare_by_identity # (node => its variable)
          @reasons = {}.compare_by_identity # (row => why it has no line)
          @unsaved = []
          @shared = []
          rows.each do |r|
            node = r.node or next
            if (why = problem(node) || check&.call(node))
              @reasons[r] = why
              @unsaved << [r.path, why]
            else
              readable(node).each { |n| @marks[n] ||= "\u0005#{@marks.length}\u0005" }
            end
          end
        end

        # { mark => node } for the writers of the rest of the text.
        def inputs
          @marks.to_h { |n, m| [m, n] }
        end

        # Decides which sources are variables, once the rest of the text
        # (+other+, Strings) is printed: those it reads, and those read
        # twice by +rows+.  +taken+ are names not to use.
        def settle(other = [], taken: [], rows: @rows)
          text = other.join("\n")
          reads = Hash.new(0).compare_by_identity
          @marks.each { |n, m| reads[n] += 2 if text.include?(m) }
          seen = {}.compare_by_identity
          order = []
          visit = ->(n) {
            next if seen[n]

            seen[n] = true
            code = code_of(n, inputs.reject { |_, x| x.equal?(n) })
            @marks.each { |x, m| (reads[x] += code.scan(m).length; visit.(x)) if code.include?(m) }
            # (a block over several lines would be the `wire` line's own)
            reads[n] += 2 if code.include?("\n")
            order << n
          }
          nodes = rows.reject { |r| @reasons[r] }.filter_map(&:node)
          nodes.each { |n| reads[n] += 1 }
          nodes.each(&visit)
          # (what the other text reads and no row's own code does)
          @marks.each_key { |n| visit.(n) if reads[n] > 1 }

          text = [text, *nodes.map { |n| code_of(n) }].join("\n")
          @shared = order.select { |n| reads[n] > 1 }
          @shared.each { |n| @names[n] = free_name(n, text, taken) }
          self
        end

        # The lines of the variables, each after those it reads.
        def variables
          @shared.flat_map { |n|
            *vars, last = code_parts(n, names_but(n))
            [*vars, *"#{@names[n]} = #{last}".split("\n")]
          }
        end

        # The lines that make +rows+ again.
        def lines(rows = @rows)
          rows.group_by(&:to).values.flat_map { |list|
            there = []
            list.flat_map { |r| row_lines(r, there) }
          }
        end

        # Row +r+'s source around +base+ (Ruby text), as code has it:
        # `(1.7.hz.lfo * 0.5).around(cutoff, 1.0.oct)`.
        def around(r, base)
          call = GraphNode::Recipe::Call.new(r.node, :around, [RubyValue::Code.new(base), RubyValue::Code.new(r.amount)], {})
          code_of(Container::PrintedCall.make(call), names_but)
        end

        # True if row +r+ has Ruby.
        def printable?(r) = !@reasons.key?(r)

        # +lines+ printed with #inputs, with the variables' names in them.
        def named(lines)
          return lines if @names.empty?

          by_mark = @names.to_h { |n, name| [@marks[n], name] }
          lines.map { |l| l.gsub(/\u0005\d+\u0005/) { |m| by_mark.fetch(m) } }
        end

        private

        # Row +r+'s lines; +there+ holds the paths of the rows wired before
        # it to the same place.
        def row_lines(r, there)
          to = r.to.inspect
          if (why = @reasons[r])
            return ["# wire #{to}, ..., #{r.amount} (#{r.path.inspect}: #{why})"]
          end

          *vars, src = r.node ? code_parts(r.node, names_but) : [r.source]
          wire = "wire #{to}, #{src}, #{r.amount}"
          gone = r.after - there
          there << r.path
          lines = [*vars, *gone.map { wire }, wire]
          unless gone.empty?
            names = gone.map(&:inspect).join(', ')
            lines.unshift("# (wired and unwired again: this set also says #{r.path.inspect}, a name counted from #{names})")
            lines << "unwire #{names}"
          end
          lines << "mute #{r.path.inspect}" if r.muted
          lines
        end

        # The nodes +node+'s code makes that a variable could hold: signals
        # with a recorded call, not knobs or numbers.
        def readable(node)
          @writer.call(node, {}).recorded.select { |o|
            o.is_a?(GraphNode) && !o.is_a?(GraphNode::Knob) && !o.is_a?(GraphNode::Knob::Reader) && !o.is_a?(GraphNode::Constant)
          }
        end

        # Why +node+ has no Ruby, or nil.
        def problem(node)
          w = @writer.call(node, {})
          w.to_s
          why = w.problems + w.free_inputs.map { |n| "#{n} has no recipe" }
          why.empty? ? nil : why.uniq.join('; ')
        end

        # +node+'s code: the lines before it, then its expression.
        def code_parts(node, names = {})
          vars, expr = @writer.call(node, names).parts
          [*vars, expr.join("\n")]
        end

        def code_of(node, names = {}) = code_parts(node, names).join("\n")

        # { name => node } of the variables but +node+.
        def names_but(node = nil)
          @names.reject { |n, _| n.equal?(node) }.to_h { |n, name| [name, n] }
        end

        # A variable's name for +node+: its word as a source (lfo), or lfo2
        # where +text+ or +taken+ has that name already.
        def free_name(node, text, taken)
          word = Container.source_word(node).to_s.gsub(/[^a-zA-Z0-9_]/, '_').sub(/\A_+/, '').downcase
          word = "n_#{word}" unless word.match?(/\A[a-z_]/)
          word = "#{word}_" if GraphNode::Recipe::RubyWriter::KEYWORDS.include?(word)
          used = [*taken.map(&:to_s), *@names.values]
          (1..).lazy.map { |i| i == 1 ? word : "#{word}#{i}" }.find { |n| !used.include?(n) && !text.match?(/(?<![\w.:\/@$])#{n}(?![\w:\/])/) }
        end
      end
    end
  end
end
