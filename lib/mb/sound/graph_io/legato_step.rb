require 'prism'

module MB
  module Sound
    module GraphIO
      # The Step from graph format 53 and library format 11: the words for how
      # notes meet became others (the maintainer, 2026-12-26: "legato 1.0
      # (touching) and above, and overlapping midi notes, would be considered
      # legato").  What a part does with a legato and a struck note is `legato:`
      # true or false and `retrigger:` from 0 to 1.
      #
      # Only words change.  A set from before plays by the new rule: a written
      # note sounds for 0.99 of its length, so notes that stood end to end are
      # struck.
      module LegatoStep
        # What the words are now.
        WORDS = { touching: true, overlap: true, zero: 1, restart: 0 }.freeze

        module_function

        # +text+ (a document or a library file) in the words of now.
        def call(text, _kind = nil)
          edits = []
          stack = [Prism.parse(text).value]
          while (n = stack.pop)
            edits.concat(call_edits(n)) if n.is_a?(Prism::CallNode)
            stack.concat(n.compact_child_nodes)
          end
          # (Prism counts bytes; from the end, so the offsets before stay)
          out = text.b
          edits.uniq.sort_by { |at, _, _| -at }.each { |at, s, cut| out[at, cut] = s.b }
          out.force_encoding(text.encoding)
        end

        # +value+ of setting +name+ as it is said now.
        def word(name, value)
          value.is_a?(Symbol) && %w[legato retrigger].include?(name.to_s) ? WORDS.fetch(value, value) : value
        end

        # Setting +key+ (a path, for a `with`) with +value+ of call or setting
        # +owner+ as [key, value] of today, or nil where it is what goes unsaid
        # now: a synth's word for touching notes, whose parts say it themselves,
        # and a melodic 808's default, that slides alone glide without a strike.
        # A glide's `legato: false` had every note glide, which `retrigger: 0`
        # says.
        def option(owner, key, value)
          at, name = Session::Name.cut(key)
          owner = Session::Name.segments(at).last || owner
          under = ->(k) { t = at.empty? ? k : "#{at}/#{k}"; key.is_a?(Symbol) ? t.to_sym : t }
          case [name, value]
          in ['legato', :touching | :overlap] if owner.to_s.match?(/\Asynth(\[\d+\])?\z/) then nil
          in ['legato', false] if owner.to_s.match?(/\Aglide(\[\d+\])?\z/) then [under.('retrigger'), 0]
          in ['retrigger', :legato] then nil
          in ['retrigger', :always] then [under.('legato'), false]
          else [key, word(name, value)]
          end
        end

        # The same for a line about knob +name+ (a knob line, a snapshot's, a
        # scene's turn); nil also for an envelope's `:add`, which no knob has.
        def line(name, value)
          return nil if value == :add && Session::Name.cut(name)[1] == 'retrigger'
          option(nil, name, value)
        end

        # What gives Prism call +n+ the words of now: [the offset, the text to
        # put there, how many bytes it takes the place of] each.
        def call_edits(n)
          args = n.arguments&.arguments || []
          kw = args.last if args.last.is_a?(Prism::KeywordHashNode)
          plain = kw ? args[0...-1] : args
          return line_edits(n, plain, kw) if n.receiver.nil? && %i[knob turn].include?(n.name) && plain.length == 2 && !literal(plain[0]).nil?
          return snap_edits(kw, plain.last) if n.receiver.nil? && n.name == :snap && kw

          words = plain.filter_map { |a|
            now = a.is_a?(Prism::SymbolNode) ? word(n.name, a.unescaped.to_sym) : nil
            [a.location.start_offset, now.to_s, a.location.length] unless now.nil? || now.is_a?(Symbol)
          }
          words + (kw ? option_edits(n.name, kw.elements, plain.last) : [])
        end

        # The same for the options +elements+ of call or setting +owner+, which
        # come after argument +before+ (or nil).
        def option_edits(owner, elements, before)
          elements.each_with_index.flat_map { |e, i|
            next [] unless e.is_a?(Prism::AssocNode) && e.key.is_a?(Prism::SymbolNode)
            next option_edits(e.key.unescaped, e.value.elements, nil) if e.value.is_a?(Prism::HashNode)
            value = literal(e.value)
            next [] unless value.is_a?(Symbol) || value == false
            key = e.key.unescaped.to_sym
            replace(elements, i, before, key, value, option(owner, key, value)) { |k| "#{k.inspect.delete_prefix(':')}: " }
          }
        end

        # The same for a snapshot's knobs (`"lead/env/legato" => :touching`).
        def snap_edits(kw, before)
          kw.elements.each_with_index.flat_map { |e, i|
            next [] unless e.is_a?(Prism::AssocNode) && (key = literal(e.key))
            value = literal(e.value)
            next [] unless value.is_a?(Symbol) || value == false
            replace(kw.elements, i, before, key, value, line(key, value)) { |k| "#{k.inspect} => " }
          }
        end

        # What puts +now+ ([key, value] or nil: gone, with a comma) in the place
        # of element +i+ of +elements+; the block writes a key.
        def replace(elements, i, before, key, value, now)
          e = elements[i]
          return [] if now == [key, value]
          return [[e.location.start_offset, "#{yield now[0]}#{now[1].inspect}", e.location.length]] if now
          from = (elements[i - 1] if i > 0) || before
          return [[from.location.end_offset, '', e.location.end_offset - from.location.end_offset]] if from
          to = elements[i + 1]
          [[e.location.start_offset, '', (to ? to.location.start_offset : e.location.end_offset) - e.location.start_offset]]
        end

        # The same for a `knob` or `turn` line about a number of a sound; one
        # that isn't said any more is a comment.
        def line_edits(n, plain, kw)
          name, value = plain.map { |a| literal(a) }
          range = kw&.elements&.find { |e| e.is_a?(Prism::AssocNode) && literal(e.key) == :range }
          words = range&.value.is_a?(Prism::ArrayNode) ? range.value.elements.map { |v| literal(v) } : []
          return [] if n.name == :knob && (words & WORDS.keys).empty?
          return [] unless value.is_a?(Symbol) || value == true || value == false
          now = line(name, value)
          return [[n.location.start_offset, "# (gone in format 54) #{n.slice.gsub(/\s*\n\s*/, ' ')}", n.location.length]] if now.nil?

          edits = plain.zip(now).map { |node, v| [node.location.start_offset, v.inspect, node.location.length] }
          return edits unless n.name == :knob
          amount = Session::Name.cut(now[0])[1] == 'retrigger'
          edits << [range.value.location.start_offset, amount ? '0.0..1.0' : '[false, true]', range.value.location.length]
          kw.elements.each_with_index do |e, i|
            next unless e.is_a?(Prism::AssocNode) && literal(e.key) == :written
            was = literal(e.value)
            # (what the code wrote; another knob's now: unsaid)
            edits.concat(replace(kw.elements, i, plain.last, :written, was, now[0] == name ? [:written, word(Session::Name.cut(name)[1], was)] : nil) { |k| "#{k}: " })
          end
          edits
        end

        # A literal's value (a Symbol, String, true, or false), or nil.
        def literal(node)
          case node
          when Prism::SymbolNode then node.unescaped.to_sym
          when Prism::StringNode then node.unescaped
          when Prism::TrueNode then true
          when Prism::FalseNode then false
          end
        end
      end
    end
  end
end
