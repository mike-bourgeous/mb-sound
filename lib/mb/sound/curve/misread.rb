require 'prism'

module MB
  module Sound
    class Curve
      # Raised where a drawn curve comes to something that can't read it as its
      # points were typed (bars at a knob, Hz in a wave), and Points#fit would
      # stretch it to what that takes.  The message says what reads such a
      # curve; #hint is the same call with `.fit` in it, which the console
      # prints dim on a line of its own (ErrorFormat.console,
      # LiveMethods#live_error).
      class Misread < ArgumentError
        # Other names of the calls, which the typed line may have.
        ALIASES = {
          tremolo: %i[trem amplitude_modulation], ease: %i[shape_curve], aease: %i[ashape_curve], wavetable: %i[phase_table],
        }.freeze

        # The call that refused the curve (`:aease`), or nil where one isn't
        # known.
        attr_reader :call

        # +at+ says where in the call the curve is: a number for an argument, a
        # keyword (:shape), or :receiver.  +add+ is what the call needs besides
        # (`over: 8.bars`), and +over+ says what the curve would be stretched
        # over.
        def initialize(message, curve:, over:, call: nil, at: 0, add: nil)
          super(message)
          @curve = curve
          @call = call
          @at = at
          @add = add
          @over = over
        end

        # "to stretch it over a cycle: 110.hz.wavetable(wave.fit)", from +code+,
        # the line that was typed, where it has the call, else from the curve.
        def hint(code = nil) = "to stretch it over #{@over}: #{(code && fitted(code)) || example}"

        def detailed_message(highlight: false, **) = "#{super}\n(#{hint})"

        # The call with `.fit` after its curve.
        def example
          text = "#{@curve.to_ruby || 'curve'}.fit"
          return text if @call.nil?
          return "#{text}.#{@call}(#{@add})" if @at == :receiver
          return text if @at.is_a?(Integer) && @at > 0
          "#{'.' unless @call == :tween}#{@call}(#{"#{@at}: " if @at.is_a?(Symbol)}#{[text, @add].compact.join(', ')})"
        end

        # +code+ with `.fit` after the curve in it, or nil where the call isn't
        # there once, as written, in one line.
        def fitted(code)
          code = code.strip
          return nil if @call.nil? || code.empty? || code.include?("\n")
          parsed = Prism.parse(code)
          return nil unless parsed.success?

          calls = []
          todo = [parsed.value]
          while (node = todo.pop)
            calls << node if node.is_a?(Prism::CallNode) && (node.name == @call || ALIASES[@call]&.include?(node.name))
            todo.concat(node.compact_child_nodes)
          end
          return nil unless calls.length == 1 && (curve = curve_in(calls[0]))

          text = curve.slice
          text = "(#{text})" unless plain?(curve)
          edits = [[curve.location, "#{text}.fit"]]
          if @add && !given?(calls[0])
            last = @at == :receiver ? nil : calls[0].arguments&.arguments&.last
            return nil if @at == :receiver && (calls[0].arguments || calls[0].opening_loc)
            edits << (last ? [last.location, ", #{@add}", :after] : [calls[0].message_loc, "(#{@add})", :after])
          end
          Misread.edit(code, edits)
        end

        # +code+ with +edits+ made: [location, text], or with :after put behind
        # it.
        def self.edit(code, edits)
          bytes = code.b
          edits.each_with_index.sort_by { |(at, _, after), i| [-(after ? at.end_offset : at.start_offset), -i] }.each do |(at, text, after), _|
            from = after ? at.end_offset : at.start_offset
            bytes[from...at.end_offset] = text.b
          end
          bytes.force_encoding(code.encoding)
        end

        private

        # True if +node+ (a call) has the keyword that #hint would add.
        def given?(node)
          name = @add[/\A(\w+):/, 1]
          (node.arguments&.arguments || []).grep(Prism::KeywordHashNode).flat_map(&:elements).any? { |e| e.is_a?(Prism::AssocNode) && e.key.is_a?(Prism::SymbolNode) && e.key.unescaped == name }
        end

        # True for code that `.fit` can follow as it is.
        def plain?(node)
          case node
          when Prism::CallNode then node.receiver.nil? || !node.call_operator.nil? || node.name == :[]
          when Prism::LocalVariableReadNode, Prism::InstanceVariableReadNode, Prism::GlobalVariableReadNode, Prism::ConstantReadNode, Prism::ParenthesesNode then true
          end
        end

        def curve_in(node)
          return node.receiver if @at == :receiver
          args = node.arguments&.arguments || []
          return if args.any?(Prism::SplatNode)
          return (args[@at] unless args[@at].is_a?(Prism::KeywordHashNode)) if @at.is_a?(Integer)
          pair = args.grep(Prism::KeywordHashNode).flat_map(&:elements).find { |e| e.is_a?(Prism::AssocNode) && e.key.is_a?(Prism::SymbolNode) && e.key.unescaped == @at.to_s }
          pair.value unless pair.nil? || pair.value.is_a?(Prism::ImplicitNode)
        end
      end
    end
  end
end
