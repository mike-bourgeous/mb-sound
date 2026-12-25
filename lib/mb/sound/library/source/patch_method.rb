module MB
  module Sound
    module Library
      module Source
        # A genre patch's method (Genre::Patches) as the inside of a track's
        # block: its keywords become lines (`param`s where a track has a
        # knob, plain values elsewhere), `MB::Sound.` goes (the console
        # answers those words itself), and the library level is written as
        # the `.at` it is, and the tuning (Former) as the one the sound has.
        module PatchMethod
          module_function

          def parts(entry)
            path, line = Genre::Patches.method(entry.name).source_location
            source = File.read(path)
            node = definition(Prism.parse(source).value, entry.name, line)
            params = entry.params
            values = Variants.split(entry)[0]
            input = node.parameters.requireds.first.name.to_s
            keys = node.parameters.keywords
            plain = keys.reject { |k| params.key?(k.name) }
            # (in the tuning its `with` says: Former)
            body = Former.building(entry) { Rewrite.new(node.body, locals: [*keys.map(&:name), *node.locals], plain: plain.map(&:name)).text }
            Parts.new(
              params: keys.map { |k|
                if params.key?(k.name) then Source.param_line(params[k.name])
                else "#{k.name} = #{values.key?(k.name) ? RubyValue.text(values[k.name]) : k.value.slice.gsub('MB::Sound.', '')}"
                end
              },
              body: body.lines(chomp: true), input: input,
              notes: input.start_with?('_') ? ['it plays by itself: the notes only start it'] : []
            )
          end

          def definition(node, name, line)
            return node if node.is_a?(Prism::DefNode) && node.name == name && node.location.start_line == line
            node.compact_child_nodes.each { |c| found = definition(c, name, line) and return found }
            nil
          end

          # Edits a method body's source by its syntax tree.
          class Rewrite
            # +locals+: names of variables in the method, which a bare word
            # would read (`noise` the setting, `noise()` the source);
            # +plain+: keywords that are plain numbers in the printed code.
            def initialize(node, locals:, plain:)
              @node = node
              @locals = locals
              @plain = plain
              @edits = [] # ([from, to, text] in bytes)
            end

            def text
              visit(@node)
              from = @node.location.start_offset
              out = @node.location.slice.dup.b
              @edits.sort_by { |a, b, _| [-a, -b] }.each { |a, b, t| out[(a - from)...(b - from)] = t.b }
              out = out.force_encoding(Encoding::UTF_8)
              indent = @node.location.start_column
              out.lines.map { |l| l.sub(/\A {0,#{indent}}/, '') }.join
            end

            private

            def visit(node)
              if node.is_a?(Prism::CallNode)
                return if level(node) || tuning(node) || number_test(node)
                bare(node)
              elsif node.is_a?(Prism::IfNode) && number_test(node)
                return
              end
              node.compact_child_nodes.each { |c| visit(c) }
            end

            def cut(from, to, text = '') = @edits << [from, to, text]

            # MB::Sound.noise -> noise
            def bare(node)
              r = node.receiver
              return unless r.is_a?(Prism::ConstantPathNode) && r.slice == 'MB::Sound'
              cut(r.location.start_offset, node.message_loc.start_offset)
              return unless @locals.include?(node.name) && node.arguments.nil? && node.opening_loc.nil?
              cut(node.message_loc.end_offset, node.message_loc.end_offset, '()')
            end

            # leveled(:acid, out) -> out.at(-4.6.db)
            def level(node)
              return false unless node.name == :leveled && node.receiver.nil?
              name, value = node.arguments.arguments
              db = Genre::Patches.level(name.unescaped.to_sym, old: Former.old?)
              simple = value.is_a?(Prism::LocalVariableReadNode)
              cut(node.location.start_offset, value.location.start_offset, simple ? '' : '(')
              cut(value.location.end_offset, node.location.end_offset, "#{')' unless simple}#{".at(#{db}.db)" if db}")
              visit(value)
              true
            end

            # Library::Former.old? -> what it is for this sound
            def tuning(node)
              return false unless node.slice == 'Library::Former.old?'
              cut(node.location.start_offset, node.location.end_offset, Former.old?.to_s)
              true
            end

            # reso.respond_to?(:sample) ? 0.6 : reso -> reso, where reso is a
            # plain number (the test is for knobs)
            def number_test(node)
              return false unless node.is_a?(Prism::IfNode)
              test = node.predicate
              return false unless test.is_a?(Prism::CallNode) && test.name == :respond_to? && test.receiver && @plain.include?(test.receiver.slice.to_sym)
              cut(node.location.start_offset, node.location.end_offset, node.subsequent.statements.slice)
              true
            end
          end
        end
      end
    end
  end
end
