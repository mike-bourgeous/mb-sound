module MB
  module Sound
    class Take
      # What a replay leaves out of a console line: commands that wait, or
      # that only show something, and would hold up or draw over a replay.
      #
      # A statement is left out, not the line it stands in (takes-keep-1: the
      # line's first word used to decide for all of it, so `players; bg :a,
      # riff` replayed without the bass, and a pasted block that began with
      # `help` was gone from the file): #skipped? says whether a line has
      # nothing else in it, and #without gives a line's code without them.
      # Read with Prism, never run.
      #
      # `play` and `plot` aren't among them.  What they are given draws random
      # seeds as it is built, and the sounds after it get the next ones, so
      # their lines run and the commands themselves step aside (see
      # PlaybackMethods#play).
      module Foreground
        # The commands (Take::FOREGROUND) a replay runs.
        RUN = %w[play plot].freeze

        # The commands left out.
        QUIET = (FOREGROUND - RUN).map(&:to_sym).freeze

        # Nodes that make a statement more than a look at something: a block
        # it calls, a name it gives (by class name: Prism has a dozen kinds
        # of each).
        DOES = /(?:Block|BlockArgument|Lambda|Write)Node\z/

        class << self
          # True if every statement of +code+ is one a replay leaves out.
          # Code Prism can't read goes by its first word.
          def skipped?(code)
            list = statements(code)
            return first_word?(code) && !RUN.include?(first_word(code)) if list.nil?
            !list.empty? && list.all? { |s| quiet?(s) }
          end

          # True if the first word of +code+ is a foreground command (`play`
          # with no sound starts the transport: Take::TRANSPORT_PLAY).
          def first_word?(code)
            return false if code.to_s.match?(TRANSPORT_PLAY)
            FOREGROUND.include?(first_word(code))
          end

          # +code+ with each statement a replay leaves out as `()` (nil,
          # without Ruby's warning about a useless one; its line breaks
          # stay, so errors name the right line).  A line of nothing else
          # is kept as it is.
          def without(code)
            list = statements(code) or return code
            out = list.select { |s| quiet?(s) }
            return code if out.empty? || out.length == list.length
            src = code.b
            out.flat_map { |s| [[s.location, '()'], *heredocs(s).map { |l| [l, ''] }] }.sort_by { |l, _| -l.start_offset }.each do |l, text|
              range = l.start_offset...l.end_offset
              src[range] = text.b + "\n" * src[range].count("\n")
            end
            src.force_encoding(code.encoding)
          end

          private

          def first_word(code) = code.to_s[/\A\s*([a-z_]+[!?]?)/, 1]

          # The top-level statements of +code+, or nil if it isn't Ruby.
          def statements(code)
            tree = Prism.parse(code.to_s)
            tree.success? ? tree.value.statements.body : nil
          end

          # True for a foreground command alone, or calls on what it returns
          # (`take.save :tmp`, `knobs(:bass)`), without a block, a name given,
          # or a call that changes it (`x.y = 1`, `x << y`, `x.y!`).
          def quiet?(node)
            return false unless node.is_a?(Prism::CallNode)
            call = node
            while call.receiver
              return false if call.name == :<< || (call.name.end_with?('=', '!') && !%i[== != === ! <= >=].include?(call.name))
              call = call.receiver
              return false unless call.is_a?(Prism::CallNode)
            end
            return false unless QUIET.include?(call.name)
            each_node(node).none? { |n| n.class.name.match?(DOES) }
          end

          # Where the bodies of the heredocs in +node+ are (they stand after
          # its line, outside its own location).
          def heredocs(node)
            each_node(node).filter_map { |n|
              next unless n.respond_to?(:opening_loc) && n.opening_loc&.slice&.start_with?('<<')
              from = n.is_a?(Prism::StringNode) ? n.content_loc : n.parts.first&.location
              (from || n.closing_loc).join(n.closing_loc)
            }
          end

          def each_node(node)
            return enum_for(:each_node, node) unless block_given?
            stack = [node]
            while (n = stack.pop)
              yield n
              stack.concat(n.compact_child_nodes)
            end
          end
        end
      end
    end
  end
end
