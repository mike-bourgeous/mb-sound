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
      # - A source without Ruby, or a row that no line can make: a comment in place of the line, and an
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
        # for a `wire` line to give it its path.  +refused+ says why no line
        # can make it, whatever its source (nil: one can).
        Row = Data.define(:to, :path, :source, :amount, :muted, :after, :refused) do
          def initialize(to:, path:, source:, amount:, muted: false, after: [], refused: nil) = super

          # The node it reads, or nil for a source with a name.  (A bus's
          # channel is a branch too, and prints as itself, `bus(:drums)[0]`.)
          def node
            return nil if source.is_a?(String)

            source.is_a?(GraphNode::BusTap::Channel) ? source : GraphNode.climb_tee_tree(source)
          end
        end

        # The Rows given.
        attr_reader :rows

        # [path, reason] of each row that has a comment and no line.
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
            if r.refused
              @reasons[r] = r.refused
              @unsaved << [r.path, r.refused]
              next
            end
            node = r.node or next
            if (why = problem(node) || check&.call(node))
              @reasons[r] = why
              @unsaved << [r.path, "its source has no Ruby a set can load (#{why})"]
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

        # The code of every node the rows read, each on its own.
        def code = @rows.select { |r| r.node && printable?(r) }.map { |r| code_of(r.node) }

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
            there = [] # (the paths wired so far)
            held = [] # (those of them that only keep a place)
            list.flat_map { |r| [*free(r, there, held), *row_lines(r, list, there, held)] } + unwire(held)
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

        # Takes out what keeps the place of row +r+, which comes itself now.
        def free(r, there, held)
          return [] unless held.delete(r.path)

          there.delete(r.path)
          unwire([r.path])
        end

        def unwire(paths) = paths.empty? ? [] : ["unwire #{paths.map(&:inspect).join(', ')}"]

        # Row +r+'s lines, one of +list+; +there+ holds the paths of the rows
        # wired before it to the same place, +held+ those wired only for
        # their name (by the amount of the row that takes the name later, if
        # one does: its amount's range is that one's).
        def row_lines(r, list, there, held)
          to = r.to.inspect
          if (why = @reasons[r])
            return ["# wire #{to}, #{r.node ? '...' : r.source}, #{r.amount} (#{r.path.inspect}: #{why})"]
          end

          *vars, src = r.node ? code_parts(r.node, names_but) : [r.source]
          wire = ->(amount) { "wire #{to}, #{src}, #{amount}" }
          gone = r.after - there
          there.push(*gone, r.path)
          held.concat(gone)
          names = gone.map(&:inspect).join(', ')
          note = gone.empty? ? [] : ["# (#{names}: wired for now and unwired below, so the next is #{r.path.inspect}, a name this set uses)"]
          [*vars, *note, *gone.map { |g| wire.((list.find { |x| x.path == g } || r).amount) }, wire.(r.amount), *(["mute #{r.path.inspect}"] if r.muted)]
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
