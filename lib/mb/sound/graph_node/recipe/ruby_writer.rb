require 'set'

module MB
  module Sound
    module GraphNode
      module Recipe
        # Prints a recorded graph as Ruby DSL code (see GraphNode#to_ruby).
        #
        # Rules:
        # - Objects used more than once, named by a local variable in a build
        #   block, or used inside a block become variables (in the order of
        #   their last recorded touch); everything else stays a chain.
        # - Values print in their units (Lengths, Intervals, Durations, Notes,
        #   Pitches; floats exactly k/10 dB as k.db).
        # - Build blocks print with their parameter names; synth lane blocks
        #   print once, with per_voice(...) where lanes differ only in values
        #   (lane 0 and a warning if they differ in structure).
        # - Runtime blocks print as their own source text (Prism).
        # - Anything unrepresentable prints as `nil` with a
        #   `# FIXME(graph-io): ...` comment on its line and in the header.
        # - Free inputs (objects without a recipe that aren't values) are
        #   named from +inputs+ or automatically (midi, input, ...), and
        #   listed in the header.
        #
        # The output uses only literals, unit methods, recorded DSL calls,
        # local variables, and build blocks (no flow control), the subset a
        # later loader can read without eval.
        class RubyWriter
          # Operator precedence for parentheses.
          # (| and & join and layer clips; Ruby binds & tighter than |, both
          # looser than + and -)
          PREC = { :| => 0, :& => 1, :+ => 2, :- => 2, :* => 3, :/ => 3, :** => 5 }.freeze
          ATOM = 10
          UNARY = 4
          BINARY = PREC.keys.freeze

          IDENT = /\A[a-z_][a-zA-Z0-9_]*\z/
          KEYWORDS = %w[
            alias and begin break case class def defined? do else elsif end ensure false for if in module next nil
            not or redo rescue retry return self super then true undef unless until when while yield
          ].freeze

          # Free inputs by name (name => object).
          attr_reader :inputs

          # Problems: descriptions of what couldn't be printed.
          attr_reader :problems

          # Warnings (e.g. synth lanes that differ in structure).
          attr_reader :warnings

          # +root+ is the graph (a node, bundle, Synth, ...); +inputs+ names
          # free inputs ({ midi: notes }); +seeds: true+ prints the random
          # seeds drawn (seed: N) so the code rebuilds the same noise in any
          # order (off by default for reading; documents will include them);
          # +seeds: :marked+ (graph documents) prints them as
          # `seed: drawn_seed(N)`, so a loader can tell them from seeds the
          # code gave (GraphIO.load's seeds: :fresh redraws only those).
          # +knobs+ ({ 'drive' => 1.0 }) prints Constants named after a
          # knob with its value as the knob's bare name, as do the nodes of
          # +knob_nodes+ ({ node => 'drive' }; graph documents' params).
          #
          # +assets+ (a GraphIO::Assets, for bundles) names files for tables
          # that aren't library tables and for Strings naming sound or MIDI
          # files.
          #
          # +define_racks+ (graph documents) prints a definition of each
          # named rack the graph applies before the graph
          # (`arack(:dub, side: :audio) { |sig, side:| ... }`, see
          # .rack_definition), so the document loads where the rack isn't
          # defined.  +rack_defs+ (a Hash) collects them for an outer writer
          # instead (they aren't printed here).
          # Recorded calls that read a file whose data graph documents keep
          # instead (clips and kits of MIDI files).
          FILE_DATA = Set[:midi_clip, :midi_kit].freeze

          # +values+ (a Proc of an object and its Call, returning a Call)
          # puts live values in place of recorded ones: a container's
          # parameters (live knobs M1a; Session::Container#to_ruby).
          def initialize(root, inputs: {}, seeds: false, knobs: {}, knob_nodes: {}, assets: nil, define_racks: false, rack_defs: nil, values: nil, copies: nil)
            @root = root
            @values = values
            @copies = copies # (true for a unison copies' values that are kept elsewhere: no warning)
            @define_racks = define_racks
            @shared_rack_defs = rack_defs
            @assets = assets
            @given_inputs = inputs
            @seeds = seeds
            @knobs = knobs.transform_keys(&:to_s)
            @knob_nodes = knob_nodes.each_with_object({}.compare_by_identity) { |(k, v), h| h[k] = v.to_s }
          end

          # Clock names printed in `clocked(:name)` calls (graph documents
          # write their `clock` header lines).
          def clocks_used
            to_s
            @clocks_used.to_a
          end

          # Knob names printed (see #initialize).
          def knobs_used
            to_s
            @knobs_used.to_a
          end

          # The text of a plain value (a literal or unit value), e.g. for a
          # document header.
          def literal(v)
            reset! unless @names
            leaf(v, '')
          end

          # The names of the objects printed as free inputs beside those
          # given (objects without a recipe).
          def free_inputs
            to_s
            @inputs.keys - @given_inputs.keys.map(&:to_s)
          end

          # The objects the text is made of that a call made (not inside a
          # block), each after those its call reads.
          def recorded
            reset!
            @text = nil
            analyze(nil, @root.is_a?(Array) ? @root : [@root])[:order]
          end

          # The text split into [variable lines, the final expression's
          # lines] (without the header comments), for writers that put the
          # expression into a statement of their own (set documents).
          def parts
            to_s
            @parts
          end

          # The Ruby text.
          def to_s
            @text ||= begin
              reset!
              text = build
              if @seed_warning && @seeds
                # Some seeds can't be printed: print none, so every seed is
                # drawn in the original order
                @seeds = false
                @fallback = true
                reset!
                text = build
              end
              text
            end
          end

          private

          def reset!
            @names = {}.compare_by_identity
            @used = Set.new
            @inputs = {}
            @given_inputs.each do |name, obj|
              @names[obj] = name.to_s
              @used << name.to_s
              @inputs[name.to_s] = obj
            end
            @problems = []
            @warnings = []
            @fixmes = []
            @template = nil
            @locals = nil
            @scope = nil
            @seed_warning = false
            @output_owner = {}.compare_by_identity
            @given_inputs.each_value { |obj| register_outputs(obj) }
            @knobs_used = Set.new
            @clocks_used = Set.new
            @rack_defs = @shared_rack_defs || {}
            @commented = Set.new.compare_by_identity
            # Build blocks printed with implicit parameters (`it`, `_1`):
            # the block depth naming each such parameter, and the depths
            # whose parameter a deeper block referred to (see #block_text)
            @block_depth = 0
            @implicit_at = {}.compare_by_identity
            @shadow_hits = Set.new
            @used.merge(@knobs.keys)
            @used.merge(@knob_nodes.values)
          end

          # The knob name +o+ prints as, or nil (see #initialize).
          def knob_for(o)
            return @knob_nodes[o] if @knob_nodes.key?(o)
            return nil if @knobs.empty? || !o.is_a?(Constant)
            n = o.graph_node_name
            return nil unless n && @knobs.key?(n) && live_constant(o) == @knobs[n]
            n
          end

          def build
            roots = @root.is_a?(Array) ? @root : [@root]
            lines = emit_scope(nil, roots, [], '')
            lines.concat(comment_lines(@root, '')) if Recipe.graph_object?(@root)
            final = Recipe.graph_object?(@root) ? expr(@root, top: true) : value(@root)
            @parts = [finish_lines(lines.join("\n").split("\n")), finish_lines(final.split("\n"))]
            lines << final
            lines = @rack_defs.values.compact + lines unless @rack_defs.empty? || @shared_rack_defs
            body = finish_lines(lines.join("\n").split("\n"))

            header = []
            header << "# inputs: #{@inputs.keys.join(', ')}" unless @inputs.empty?
            header += @problems.uniq.map { |p| "# FIXME(graph-io): #{p}" }
            header += @warnings.uniq.map { |w| "# WARNING(graph-io): #{w}" }
            (header + body).join("\n")
          end

          # Replaces FIXME markers with nil and a comment at the line's end.
          def finish_lines(lines)
            lines.map { |l|
              notes = []
              l = l.gsub(/\u0003(\d+)\u0003/) { notes << @fixmes[$1.to_i]; 'nil' }
              l = l.gsub(/\u0004(\d+)\u0004/) { notes << @fixmes[$1.to_i]; '' }
              notes.empty? ? l : "#{l} # FIXME(graph-io): #{notes.uniq.join('; ')}"
            }
          end

          # A marker that adds a FIXME comment to its line (and the header).
          def note_fixme(problem)
            "\u0004#{fixme_index(problem)}\u0004"
          end

          # The index of +problem+ in @fixmes (the same for the same text, so
          # synth lanes with the same problem print alike).
          def fixme_index(problem)
            @problems << problem
            idx = @fixmes.index(problem)
            return idx if idx
            @fixmes << problem
            @fixmes.length - 1
          end

          # A placeholder that prints as nil with a FIXME comment.
          def fixme(problem)
            "\u0003#{fixme_index(problem)}\u0003"
          end

          ### Scopes and variables

          # Returns lines defining variables for objects made in block scope
          # +scope+ (nil for the top level) reachable from +roots+.
          def emit_scope(scope, roots, lines, indent)
            info = analyze(scope, roots)
            # Objects that drew random seeds are made in their original order
            # (seeds come from MB::Sound's generator in creation order)
            seeded = info[:order].select { |o| seeded_key(o) }
            seeded = [] if seeded.length < 2
            vars = info[:order].select { |o|
              next false if scope.nil? && o.equal?(@root)
              next false if knob_for(o) || o.is_a?(Knob) || o.is_a?(Knob::Reader) || o.is_a?(BusTap::Channel)
              info[:counts][o] > 1 || info[:forced].include?(o) || local_name(o) || seeded.include?(o) ||
                # (two or more comment notes print as leading lines of a
                # statement of their own: a chain link takes only one
                # trailing comment, GraphIO::Comments)
                comment_notes(o).to_a.length > 1
            }
            # (each variable after the variables its code reads: a call
            # made on an object later, `.with_meta` or `.named`, moves its
            # order key past objects built from it, and a variable printed
            # after one that reads it was printed inline there instead,
            # once per reader; relation fuzz seed 818598)
            var_set = Set.new(vars).compare_by_identity
            emit = nil
            emit = ->(o, visiting) {
              next if @names.key?(o) || visiting.include?(o)

              visiting << o
              vars_read(o, scope, var_set).each { |d| emit.(d, visiting) }
              # The name first: in `noise = noise()`, the right side must
              # see the new local (see #call_text)
              name = unique(local_name(o) || base_name(o))
              lines.concat(comment_lines(o, indent))
              text = expr(o, top: true, indent: indent)
              lines << "#{indent}#{name} = #{text}"
              @names[o] = name
            }
            vars.sort_by.with_index { |o, i| [order_key(o), i] }.each { |o| emit.(o, Set.new.compare_by_identity) }
            lines
          end

          # The variables of +var_set+ that +o+'s code reads in +scope+
          # (through objects printed inline, not through other variables).
          def vars_read(o, scope, var_set)
            found = []
            seen = Set.new.compare_by_identity
            walk = nil
            walk = ->(x) {
              c = Recipe.call_of(x, scope)
              ds = c.nil? ? unrecorded_deps(x) : (c.scope == scope ? deps(x, c) : [])
              ds.each do |d|
                next if seen.include?(d) || d.equal?(o)

                seen << d
                var_set.include?(d) ? found << d : walk.(d)
              end
            }
            walk.(o)
            found
          end

          # Counts references to objects of +scope+ from +roots+, and finds
          # objects that blocks capture from this scope (they must be
          # variables).  Returns { order:, counts:, forced:, captures: }.
          def analyze(scope, roots)
            counts = Hash.new(0).compare_by_identity
            forced = Set.new.compare_by_identity
            captures = []
            order = []
            visit = nil
            visit = ->(o) {
              counts[o] += 1
              next if counts[o] > 1 || @names.key?(o)
              register_outputs(o)
              c = Recipe.call_of(o, scope)
              if c.nil?
                unrecorded_deps(o).each { |d| visit.(d) }
                next
              end
              if c.scope != scope
                captures << o
                next
              end
              deps(o, c).each { |d| visit.(d) }
              block_captures(c).each { |x|
                if Recipe.call_of(x, scope)&.scope == scope
                  visit.(x)
                  forced << x
                else
                  captures << x
                end
              }
              order << o
            }
            roots.each { |r| visit.(r) if r }
            { order: order, counts: counts, forced: forced, captures: captures }
          end

          # Objects from outer scopes that +call+'s build block invocations
          # use (each invocation's own captures).
          def block_captures(call)
            invs = call.invocations
            return [] unless invs && !invs.empty?

            invs.flat_map { |inv|
              saved = @names
              @names = @names.dup
              inv.args.each { |a| @names[a] = 'param' if Recipe.graph_object?(a) }
              info = analyze(inv, invocation_roots(inv))
              stmt = (inv.statements || []).flat_map { |s| block_captures(s) }
              @names = saved
              info[:captures] + stmt
            }.select { |o| !inv_arg?(call, o) }
          end

          def inv_arg?(call, o)
            call.invocations.any? { |inv| inv.args.any? { |a| a.equal?(o) } }
          end

          def invocation_roots(inv)
            roots = []
            roots << inv.result if Recipe.graph_object?(inv.result) || inv.result.is_a?(Array)
            roots
          end

          # Graph objects that +o+'s recipe refers to directly.
          def deps(o, c)
            list = objects_in([c.receiver, c.args, c.kwargs.values])
            Recipe.config_of(o).each { |k| list.concat(objects_in([k.args, k.kwargs.values])) }
            list
          end

          # Graph objects an unrecorded object prints through (a bundle made
          # by the library prints as channels(...) of its channels).
          def unrecorded_deps(o)
            return [@output_owner[o][0]] if @output_owner.key?(o)
            o.is_a?(Channels) && channels_printable?(o) ? o.to_a : []
          end

          # Remembers the outputs of multichannel node +o+ (not a bundle), so
          # a channel taken with o.outputs[i] prints that way.
          def register_outputs(o)
            return if o.is_a?(Channels) || o.is_a?(Array) || !o.respond_to?(:outputs) || !o.respond_to?(:channel_count)
            return unless o.channel_count > 1

            o.outputs.each_with_index { |out, i| @output_owner[out] ||= [o, i] unless out.equal?(o) }
          rescue StandardError
            nil
          end

          # The seq of the first call that drew a random seed for +o+, or nil.
          def seeded_key(o)
            ([Recipe.call_of(o, @scope)] + Recipe.config_of(o)).compact.select(&:seeds).map(&:seq).min
          end

          def objects_in(v, acc = [])
            case v
            when Array then v.each { |x| objects_in(x, acc) }
            when Hash then v.each { |k, x| objects_in(k, acc); objects_in(x, acc) }
            when Range then objects_in([v.begin, v.end], acc)
            when MB::Sound::Length::Seconds, MB::Sound::Length::Samples
              objects_in(v.origin[0], acc) if v.origin
              objects_in(v.value, acc)
            when MB::Sound::Sequence::NodeDuration then objects_in(v.count, acc)
            when MB::Sound::Phase then objects_in(v.cycles, acc) unless v.cycles.is_a?(Numeric)
            when ChannelValues then objects_in(v.values, acc)
            when MB::Sound::PerHarmonic then objects_in(v.items, acc)
            else
              acc << v if Recipe.graph_object?(v)
              objects_in(tempo_origin(v), acc) if v.is_a?(MB::Sound::Pitch) && tempo_origin(v)
            end
            acc
          end

          # Order by the last recorded call touching an object.
          def order_key(o)
            seeded = seeded_key(o)
            return seeded if seeded
            c = Recipe.call_of(o, @scope)
            ([c&.seq || 0] + Recipe.config_of(o).map(&:seq)).max
          end

          def local_name(o)
            @locals&.[](o)
          end

          def unique(name)
            name = name.to_s.gsub(/[^a-zA-Z0-9_]/, '_').sub(/\A_+/, '').downcase
            name = "n_#{name}" unless name.match?(/\A[a-z_]/)
            name = "#{name}_" if KEYWORDS.include?(name)
            n = name
            i = 2
            while @used.include?(n)
              n = "#{name}#{i}"
              i += 1
            end
            @used << n
            n
          end

          # Methods whose results are effects (named fx).
          FX = %i[
            filter lp4 lowpass4 four_pole diode diode_ladder peq peq_series bandpass_series smooth hilbert_iir clip_rate
            delay feedback_delay multitap multitap_delay reverb chorus juno_chorus feedback fb oversample resample
            softclip clip asoftclip aclip quantize aquantize ease aease shape_curve ashape_curve
          ].freeze

          # A variable name for +o+: the name given with #named, else a role
          # (voice for synths, osc, lfo, env, notes, clip, kit, fx for effect results,
          # out for the final output, sig otherwise).
          def base_name(o)
            named = Recipe.config_of(o).reverse.find { |k| k.name == :named }
            return named.args[0].to_s if named && named.args[0] && !named.args[0].to_s.empty?
            return 'out' if o.equal?(@root)

            c = Recipe.call_of(o, @scope)
            case o
            when MB::Sound::Synth then 'voice'
            when MB::Sound::Tone then o.lfo? ? 'lfo' : 'osc'
            when MB::Sound::Envelope then 'env'
            when MB::Sound::Notes then 'notes'
            when MB::Sound::Sequence::Clip then 'clip'
            when MB::Sound::Sequence::Kit then 'kit'
            else
              c && FX.include?(c.name) ? 'fx' : 'sig'
            end
          end

          ### Expressions

          # The text of +o+ (the name if it has one).
          def expr(o, top: false, indent: '')
            text, _ = expr_p(o, indent: indent, arith: false)
            text
          end

          # [text, precedence] of +o+.  +arith+ is true where a number would
          # do (operands of arithmetic): an unrecorded Constant prints as its
          # value there.
          def expr_p(o, indent: '', arith: false, receiver: false)
            text, prec = expr_raw(o, indent: indent, arith: arith)
            return [text, prec] if receiver || @names.key?(o) || @commented.include?(o)

            # Notes a document's comments gave (GraphIO::Comments) where no
            # comment can go (an argument or an operand): as calls
            notes = comment_notes(o) or return [text, prec]
            @commented << o
            ["#{prec < ATOM ? "(#{text})" : text}.note(#{notes.map { |n| value(n) }.join(', ')})", ATOM]
          end

          # The comment notes of +o+ (GraphIO::Comments.notes_of), or nil.
          def comment_notes(o)
            return nil unless o.is_a?(GraphNode) || o.is_a?(Channels) || o.is_a?(MB::Sound::Sequence::Named)
            GraphIO::Comments.notes_of(o)
          end

          # Leading comment lines for statement object +o+'s comment notes
          # (marking them printed), or none.
          def comment_lines(o, indent)
            notes = comment_notes(o) or return []
            @commented << o
            notes.map { |n| "#{indent}# #{n}" }
          end

          # [text, precedence] of +o+ without its comment notes (see #expr_p).
          def expr_raw(o, indent: '', arith: false)
            if @names.key?(o)
              # (an implicit parameter named from a deeper block would name
              # that block's own, or be a syntax error: see #block_text)
              d = @implicit_at[o]
              @shadow_hits << d if d && d != @block_depth
              return [@names[o], ATOM]
            end
            if (k = knob_for(o))
              @knobs_used << k
              return [k, ATOM]
            end

            c = Recipe.call_of(o, @scope)
            return unrecorded(o, indent, arith) unless c

            c = live_call(o, c)
            c = @values.call(o, c) if @values
            if @seeds == :marked && FILE_DATA.include?(c.name)
              # Graph documents keep what a MIDI file gave, not the file
              # (midi-import-1): its clip as events, its kit as clip rows
              case o
              when MB::Sound::Sequence::Clip then return [clip_events_text(o, indent), ATOM]
              when MB::Sound::Sequence::Kit then return [kit_rows_text(o, indent), ATOM]
              end
            end
            if @seeds && o.is_a?(MB::Sound::Sequence::Clip) && unprintable_seeds?(c) && o.variations.empty?
              # A clip whose recipe drew seeds that can't be given (e.g.
              # bake through humanize) is saved as the events it made
              return [clip_events_text(o, indent), ATOM]
            end
            recv_obj = c.receiver
            if BINARY.include?(c.name) && c.args.length == 1 && c.kwargs.empty? && c.block.nil?
              prec = PREC[c.name]
              l, lp = operand(recv_obj, indent)
              r, rp = operand(c.args[0], indent)
              l = "(#{l})" if c.name == :** ? lp <= prec : lp < prec
              r = "(#{r})" if c.name == :** ? rp < prec : rp <= prec
              text = "#{l} #{c.name} #{r}"
              config = Recipe.config_of(o)
              return [text, prec] if config.empty? && !named_config?(o)
              text = "(#{text})"
            elsif c.name == :[] && c.block.nil?
              text = "#{receiver_text(recv_obj, indent)}[#{c.args.map { |a| value(a, indent) }.join(', ')}]"
            else
              text = call_text(receiver_text(recv_obj, indent), c, indent, obj: o)
            end
            Recipe.config_of(o).each { |k|
              # (a configuring call with values in place too, a tone's
              # `.at(0.1..0.6)` whose range turned: values: takes config:)
              k = @values.call(o, k, config: true) if @values
              text = call_text(text, k, indent)
            }
            [text, ATOM]
          end

          def named_config?(o)
            Recipe.config_of(o).any?
          end

          # An operand of arithmetic.
          def operand(v, indent)
            if Recipe.graph_object?(v)
              expr_p(v, indent: indent, arith: true)
            elsif v.is_a?(Numeric) && num_prec(v) < ATOM
              [num(v), num_prec(v)]
            else
              [value(v, indent), ATOM]
            end
          end

          # How a number's text binds (see MB::Sound::RubyValue.precedence):
          # `-3` as a unary minus, `3/4r` as a quotient.
          def num_prec(v)
            case MB::Sound::RubyValue.precedence(v)
            when :unary then UNARY
            when :quotient then PREC[:/]
            else ATOM
            end
          end

          # The receiver part of a call: nil for MB::Sound (printed bare).
          def receiver_text(r, indent)
            return nil if r.equal?(MB::Sound)
            return class_name(r) if r.is_a?(Module)

            t, p = Recipe.graph_object?(r) ? expr_p(r, indent: indent, receiver: true) : [value(r, indent), r.is_a?(Numeric) ? num_prec(r) : ATOM]
            # Unary note marks bind after calls: (!A1).n8
            t = p < ATOM || t.match?(/\A[!~]/) ? "(#{t})" : t
            # A chain link's comment notes (GraphIO::Comments) trail it,
            # the next link on the next line
            notes = !@names.key?(r) && !@commented.include?(r) && comment_notes(r)
            return t unless notes

            @commented << r
            "#{t} # #{notes[0]}\n#{notes.drop(1).map { |n| "#{indent}  # #{n}\n" }.join}#{indent}  "
          end

          def class_name(k)
            n = k.name
            return fixme("anonymous class #{k.inspect}") unless n
            n.start_with?('MB::Sound::') ? n.delete_prefix('MB::Sound::') : n
          end

          # Live values win over recorded ones (Constant#constant= queues a
          # change; Multiplier and Mixer constants may be set later).
          def live_call(o, c)
            case o
            when Constant
              if c.name == :constant && c.receiver.is_a?(Numeric)
                live = live_constant(o)
                return c.dup.tap { |d| d.receiver = live } if live != c.receiver
              end
            when Strip
              # (a strip's offset added after its wires is its offset, not
              # the Mixer's constant, which stays 0 there: `x * 4 + y * 1.5
              # + 3.5` printed `+ 0`, so night_bus and tunnel_vision lost
              # numbers on a save; knobs fixes 2.  An offset a cell holds is
              # a node: the container prints it, Session::Container)
              if [:+, :-].include?(c.name) && c.args.length == 1 && c.args[0].is_a?(Numeric) && !c.receiver.is_a?(Numeric) && o.offset.is_a?(Numeric)
                live = c.name == :- ? -o.offset : o.offset
                return c.dup.tap { |d| d.args = [live] } if live != c.args[0]
              end
            when Multiplier, Mixer
              if [:*, :+, :-].include?(c.name) && c.args.length == 1 && c.args[0].is_a?(Numeric) && !c.receiver.is_a?(Numeric)
                live = c.name == :- ? -o.constant : o.constant
                return c.dup.tap { |d| d.args = [live] } if live != c.args[0] && live.is_a?(Numeric)
              end
            end
            c
          end

          def live_constant(o)
            queued = o.instance_variable_get(:@changes)&.max_by(&:first)
            queued ? queued.last : o.constant
          end

          # Text for an object without a recipe: a value, a bundle of
          # printable channels, or a free input.
          def unrecorded(o, indent, arith)
            if (owner = @output_owner[o])
              return ["#{receiver_text(owner[0], indent)}.outputs[#{owner[1]}]", ATOM]
            end

            case o
            when Constant
              v = live_constant(o)
              t = num(v)
              return [t, v.is_a?(Numeric) ? num_prec(v) : ATOM] if arith
              return ["#{v.is_a?(Numeric) && num_prec(v) < ATOM ? "(#{t})" : t}.constant", ATOM]
            when Knob, Knob::Reader
              # A Session knob (or a graph document's, without knob_nodes):
              # each knob(:name) is its own reader, so it prints inline
              # (2026-10-12: before, as a free input)
              return [knob_text(o), ATOM]
            when BusTap::Channel
              # A reader of a Session bus or track: bus(:name) (see #bus_text)
              return [bus_text(o), ATOM]
            when MB::Sound::Notes::NotePitch
              # falls through to an input
            when MB::Sound::Pitch
              return [pitch_text(o), ATOM]
            when Channels
              tap = o.to_a.first.is_a?(BusTap::Channel) && o.to_a.first.original_source
              return [bus_text(tap), ATOM] if tap && o.to_a == tap.outputs
              if channels_printable?(o)
                return ["channels(#{o.to_a.map { |x| expr(x, indent: indent) }.join(', ')})", ATOM]
              end
            when MB::Sound::Sequence::Clip
              # A clip without a recipe (captured, recorded, Clip.new):
              # its events
              return [clip_events_text(o, indent), ATOM]
            when MB::Sound::Sequence::Kit
              # A kit without a recipe whose rows are clips without one (a
              # kit after a note edit, Kit#edit: clip-editor-1): grid(row:
              # events(...), ...)
              # (a row read from this kit, kit[:kick], has that call: still
              # its own literal)
              if o.rows.each_value.all? { |c| c.is_a?(MB::Sound::Sequence::Clip) && Recipe.call_of(c, @scope).then { |rc| rc.nil? || rc.receiver.equal?(o) } }
                text = kit_rows_text(o, indent)
                text += ".named(#{o.name.inspect})" if o.named?
                return [text, ATOM]
              end
            when MB::Sound::Sequence::Rhythm, MB::Sound::Sequence::Groove
              # (rhythm(...) / groove_template(...) values; midi-import-1)
              return [o.to_ruby, ATOM]
            end

            [input_name(o), ATOM]
          end

          # bus(:name), bus(:name, only: :node), or one channel of a bus,
          # bus(:name)[1], for a BusTap or one of its channels.
          def bus_text(o)
            tap = o.is_a?(BusTap) ? o : o.original_source
            text = "bus(#{tap.source_name.inspect}#{tap.only ? ", only: #{tap.only.inspect}" : ''})"
            return text if o.is_a?(BusTap) || tap.outputs.length == 1
            "#{text}[#{tap.outputs.index(o)}]"
          end

          # knob(:name) for a Knob or Knob::Reader; a rack's knob as the
          # knob call that makes it (inside its rack's block, each
          # knob(:name, ...) of one application returns the same knob).
          def knob_text(o)
            k = ValueSource.knob_of(o)
            return rack_knob_text(k) if k.rack_knob
            "knob(#{k.name.to_sym.inspect})"
          end

          public

          # knob(:space, 0.3, range: ...) for rack knob +k+, with the value
          # it holds (a moving knob: where it is) and its options.
          def rack_knob_text(k)
            "knob(#{Recipe::RubyWriter.knob_args(k, method(:literal)).join(', ')})"
          end

          # A knob setting as text: numbers exactly (never as dB; see
          # MB::Sound::RubyValue), others as literals.
          def knob_literal(v)
            v.is_a?(Numeric) && !v.is_a?(MB::Sound::Decibels) ? MB::Sound::RubyValue.number(v) : leaf(v, '')
          end

          # The arguments that make knob +k+ again (name or a knob's own
          # name, held value, options as the console's knob takes them,
          # share:/follow:/description: of a knob), as text, each value
          # printed by +literal+.
          def self.knob_args(k, literal, name: nil)
            value = k.moving? || k.target.nil? ? k.value : k.target
            parts = k.spec.call_args(value: value, cc: k.cc, bits: k.bits, literal: literal, name: name || (k.rack_knob ? k.rack_knob.knob : k.name))
            if (m = k.rack_knob)
              parts << 'share: true' if m.share
              parts << "follow: #{m.follow.inspect}" if m.follow
              parts << "description: #{literal.(m.description)}" if m.description
            end
            parts
          end

          private

          def channels_printable?(o)
            o.to_a.all? { |x| @names.key?(x) || Recipe.call_of(x, @scope) || x.is_a?(Constant) || x.is_a?(MB::Sound::Pitch) || x.is_a?(BusTap::Channel) }
          end

          # Names a free input.
          def input_name(o)
            name = unique(o.is_a?(MB::Sound::Notes) ? 'midi' : (o.is_a?(MB::Sound::Sequence::Clip) ? 'clip' : 'input'))
            file = (Object.const_source_location(o.class.name)&.first if o.class.name)
            unless file&.start_with?(LIB_DIR)
              @problems << "#{name} is a #{o.class.name || o.class.inspect}, a class defined outside the library (an input here)"
            end
            @names[o] = name
            @inputs[name] = o
            name
          end

          # Calls whose delay keywords print in their current spelling (see
          # #call_text).
          DELAY_CALLS = [:delay, :feedback_delay, :multitap, :multitap_delay].freeze

          # receiver.name(args) { block } for call +c+.
          # Calls whose first argument may name a Session clock.
          CLOCK_CALLS = Set[:clocked].freeze

          def call_text(recv, c, indent, obj: nil)
            if c.name == LAMBDA && recv.nil? && c.receiver.equal?(MB::Sound) && c.block_kind == :build && c.invocations && !c.invocations.empty?
              return block_text(c, indent, lambda: true)
            end
            if c.name == :events && recv.nil? && c.receiver.equal?(MB::Sound) && c.block.nil?
              return events_text(c.args, c.kwargs, indent)
            end
            if c.name == :then && c.args.length == 1 && c.args[0].is_a?(MB::Sound::Rack)
              return "#{recv}.then(&#{rack_text(c.args[0], c, indent)})"
            end
            args = c.args.map { |a| value(a, indent) }
            # Clock periods read as seconds (`clocked(19.7.seconds)`, not 19700.ms)
            args[0] = MB::Sound::Clock.base_ruby(c.args[0]) if CLOCK_CALLS.include?(c.name) && c.args[0].is_a?(MB::Sound::Length::Seconds) && c.args[0].fixed?
            kwargs = c.kwargs.dup
            @clocks_used << c.args[0] if CLOCK_CALLS.include?(c.name) && c.args[0].is_a?(Symbol)
            @clocks_used << kwargs[:clock] if c.name == :follow && kwargs[:clock].is_a?(Symbol)
            if DELAY_CALLS.include?(c.name)
              # Current spellings: delay(t), not the deprecated
              # delay(seconds: t); smooth:, not smoothing:
              args = [value(kwargs.delete(:seconds), indent)] if kwargs.key?(:seconds) && args.empty?
              kwargs = kwargs.to_h { |k, v| [k == :smoothing && !kwargs.key?(:smooth) ? :smooth : k, v] }
            end
            if c.name == :reverb && kwargs.key?(:makeup)
              moves = kwargs[:makeup].equal?(Reverb::OldLevels::OWN) && !Thread.current[:mb_sound_reverb_marks] && Reverb::OldLevels.moves?(kwargs)
              kwargs = Reverb::OldLevels.printed(Reverb.preset_of(c.args[0], kwargs), kwargs)
            end
            seed = drawn_seed(c)
            kwargs[:seed] = seed if seed
            args += kwargs.map { |k, v|
              if k == :seed && seed && @seeds == :marked
                # Graph documents mark drawn seeds, so seeds: :fresh can
                # redraw them and keep the ones the code gave
                "seed: drawn_seed(#{seed})"
              elsif k.is_a?(Symbol)
                "#{key_text(k)} #{value(v, indent)}"
              else
                "#{value(k, indent)} => #{value(v, indent)}"
              end
            }
            named = c.block && c.block_kind == :runtime && proc_name(c.block)
            args << "&named_proc(#{named.inspect})" if named

            name = c.name.to_s
            text = recv ? "#{recv}.#{name}" : name
            arg_notes = obj && !args.empty? && (obj.is_a?(GraphNode) || obj.is_a?(Channels)) && GraphIO::Comments.args_of(obj)
            arg_notes = { **(arg_notes || {}), level: Reverb::OldLevels::MOVES } if moves
            if arg_notes && !arg_notes.empty?
              # (a document's argument comments, GraphIO::Comments: one
              # argument a line, each comment after its argument)
              keys = (0...c.args.length).to_a + kwargs.keys
              inner = "#{indent}    "
              rows = args.each_with_index.map { |a, i|
                note = arg_notes[keys[i]]
                "#{inner}#{a}#{',' if i < args.length - 1}#{" # #{note}" if note}"
              }
              text += "(\n#{rows.join("\n")}\n#{indent}  )"
            elsif args.any?
              text += "(#{args.join(', ')})"
            elsif c.receiver.is_a?(MB::Sound::Library::Generators::Path)
              # A library entry's call at its defaults: `L.gen.beat.techno.()`
              # (the bare head path is the Entry)
              text += '.()'
            elsif recv.nil? && @used.include?(name)
              # A local of that name would shadow the bare call
              text += '()'
            end

            if c.block_kind == :build && c.invocations && !c.invocations.empty?
              text += block_text(c, indent)
            elsif c.block_kind == :build && c.block
              # Not called yet (e.g. kept for later): print its source
              text += runtime_block(c, c.block)
            elsif c.block && !named
              text += runtime_block(c, c.block)
            end
            text
          end

          # A Rack applied by call +c+ (`src.then(&rack)`): a named rack as
          # rack(:name), an anonymous one as its constructor with the block
          # printed from the application's recorded body (parameters named
          # after its ports, so `it` blocks print with names), and bound
          # ports as .with(...).
          def rack_text(rack, c, indent)
            text =
              if rack.name
                define_rack(rack, c, indent) if @define_racks
                "rack(#{rack.name.inspect})"
              else
                args = []
                args << "in: #{rack.input.type.inspect}" if rack.constructor == :rack
                args << "out: #{rack.out.inspect}" if rack.out && rack.constructor != :irack
                rack.ports.each_value { |p| args << "#{key_text(p.name)} #{p.type.inspect}" }
                body = if c.block_kind == :build && c.invocations && !c.invocations.empty?
                         rack_block_text(c, rack, indent)
                       else
                         runtime_block(c, rack.block)
                       end
                "#{rack.constructor}#{"(#{args.join(', ')})" unless args.empty?}#{body}"
              end
            text = "#{text}.with(#{rack.bound.map { |k, v| "#{key_text(k)} #{value(v, indent)}" }.join(', ')})" unless rack.bound.empty?
            using = rack.name ? using_args(rack, c) : []
            using.empty? ? text : "#{text}.using(#{using.join(', ')})"
          end

          # The settings an application of named rack +rack+ (call +c+)
          # needs to rebuild exactly (see Rack#using): the seed its block
          # built under (a drawn one as drawn_seed(N) in documents, left
          # out without seeds and in synth lanes, whose seeds derive from
          # the lane's), and its knobs' current values where they differ
          # from the definition's defaults (shared and following knobs
          # belong to their session knobs).
          def using_args(rack, c)
            st = rack.settings
            args = []
            if (seed = st[:seed]) && (!st[:drawn] || (@seeds && c.lane.nil?))
              args << "seed: #{st[:drawn] && @seeds == :marked ? "drawn_seed(#{seed})" : seed}"
            end
            (st[:application]&.knobs || {}).each do |name, k|
              next if k.rack_knob.share || k.rack_knob.follow
              cur = k.joined || k
              v = cur.moving? || cur.target.nil? ? cur.value : cur.target
              args << "#{key_text(name)} #{knob_literal(v)}" unless v == k.spec.default
            end
            # Swapped slots print their content playing (racks R3)
            (st[:application]&.slots || {}).each do |name, sl|
              next if sl.default?
              text = slot_content_text(sl.content, name)
              args << "#{key_text(name)} #{text}" if text
            end
            args
          end

          # A slot's content (a Rack or block) as document Ruby: rack(:x)
          # for a named rack (its definition printed too), an anonymous
          # rack's constructor and block, a block as an arack.  Nil (and a
          # problem) if the block's source wasn't found.
          def slot_content_text(content, name)
            if content.is_a?(MB::Sound::Rack)
              if content.name
                define_rack(content, nil, nil) if @define_racks
                return "rack(#{content.name.inspect})"
              end
              return content.to_ruby
            end
            src = GraphNode::Recipe.block_source(content, :arack)
            if src && (m = src.match(/\A->\s*\(([^)]*)\)\s*(\{.*\}|do.*end)\z/m))
              body = m[2]
              src = body.start_with?('{') ? "{ |#{m[1]}|#{body[1..]}" : "do |#{m[1]}|#{body[2..]}"
            end
            unless src&.start_with?('{', 'do')
              @problems << "slot #{name.inspect} plays a block whose source wasn't found"
              return nil
            end
            "arack #{src}"
          end

          # Remembers the definition of named rack +rack+ for the lines
          # before the graph (see #initialize), once per name; racks used
          # inside it come first.
          def define_rack(rack, _c, _indent)
            return if @rack_defs.key?(rack.name)

            @rack_defs[rack.name] = nil # (a rack applying itself)
            text, problems = RubyWriter.rack_definition(rack, rack_defs: @rack_defs, assets: @assets)
            @problems.concat(problems)
            @rack_defs.delete(rack.name)
            @rack_defs[rack.name] = text
          end

          public

          # The definition of named rack +rack+ as Ruby, and the problems
          # found printing it: its constructor call with the block printed
          # from a build on stand-ins for its ports (Rack#build_on_stand_ins;
          # every port a parameter, knobs as knob(...) at their defaults,
          # seeds left out so each application draws its own).  Racks used
          # inside go into +rack_defs+.  The same rack always prints the
          # same text, which is how documents compare a saved definition
          # with a session's (GraphIO::Loader).
          def self.rack_definition(rack, rack_defs: {}, assets: nil)
            result, stand, _app = rack.build_on_stand_ins
            w = new(result, inputs: stand.transform_keys(&:to_s), seeds: false, define_racks: true, rack_defs: rack_defs, assets: assets)
            lines = w.to_s.lines(chomp: true)
            lines.shift while lines.first&.match?(/\A# (inputs:|FIXME\(graph-io\)|WARNING\(graph-io\))/)
            args = [rack.name.inspect]
            args << "in: #{rack.input.type.inspect}" if rack.constructor == :rack
            args << "out: #{rack.out.inspect}" if rack.out && !%i[irack instrument_rack lrack amrack listener_rack].include?(rack.constructor)
            rack.ports.each_value { |p| args << "#{w.key_text(p.name)} #{p.type.inspect}" }
            args << 'slot: true' if rack.slot? # (racks-r3-2: instance slots are opt-in)
            text = "#{rack.constructor}(#{args.join(', ')}) { |#{rack.param_list}|\n#{lines.map { |l| "  #{l}" }.join("\n")}\n}"
            [text, w.problems.uniq]
          end

          private

          # The block of a rack application, from its one invocation.
          def rack_block_text(c, rack, indent)
            inv = c.invocations[0]
            present = rack.ports.keys.select { |k| rack.bound.key?(k) }
            names = [rack.input.name, *present].map(&:to_s)
            inner = indent + '  '
            body = block_body(c, inv, names, inner)
            " { |#{rack.param_list}|\n#{body}\n#{indent}}"
          end

          # The name of +block+ in MB::Sound.named_proc's registry, or nil.
          def proc_name(block)
            procs = defined?(MB::Sound::GraphIO) && MB::Sound::GraphIO.procs
            return nil unless procs
            procs.each { |k, v| return k if v.equal?(block) }
            nil
          end

          public

          # The text of Hash key +k+ (`name:` or `"odd name":`).
          def key_text(k)
            MB::Sound::RubyValue.key(k)
          end

          private

          # The seed drawn by +c+ if it should be printed (see the class
          # description), else nil.
          def drawn_seed(c)
            return nil unless c.seeds && !c.kwargs.key?(:seed) && c.lane.nil?

            synth = c.name == :synth || (c.name == :new && c.receiver.is_a?(Class) && c.receiver <= MB::Sound::Synth)
            if synth
              # Lanes draw from the synth's seed; it matters only if they did
              return nil unless c.invocations&.any?(&:seeded)
              return @seeds ? c.seeds.first : nil
            end
            return (@seeds ? c.seeds.first : nil) if c.seeds.length == 1 && accepts_seed?(c)

            # Can't be given (no seed:, or several seeds)
            @seed_warning = true
            seed_warning(c) if @seeds || @fallback
            nil
          end

          # Warns that +c+'s random seeds aren't printed.  Returns nil.
          def seed_warning(c)
            @warnings << "#{c.name} draws random seeds that aren't printed; " \
              'rebuilds match only in the same order after the same MB::Sound.seed'
            nil
          end

          # True if call +c+ drew random seeds that can't be printed as
          # seed: (see #drawn_seed).
          def unprintable_seeds?(c)
            c.seeds && !c.kwargs.key?(:seed) && c.lane.nil? && !(c.seeds.length == 1 && accepts_seed?(c))
          end

          def accepts_seed?(c)
            m = unwrapped(c.receiver.method(c.name))
            # (a bundle's per-channel call: the method each channel ran,
            # which gets the seed given; channels that draw nothing ignore it)
            m ||= unwrapped(GraphNode.instance_method(c.name)) if c.receiver.is_a?(Channels)
            m && m.parameters.any? { |type, n| (n == :seed && (type == :key || type == :keyreq)) || type == :keyrest }
          rescue NameError
            false
          end

          # Method +m+ without the wrappers around it (nil if nothing is left).
          def unwrapped(m)
            m = m.super_method while m && wrapper?(m.owner)
            m
          end

          def wrapper?(mod)
            mod.name.nil? || mod == ChannelDispatch::Generated || mod == NewRecording || mod == SeedRecording
          end

          ### Blocks

          # The parameter names of +c+'s block, as the body names them: a
          # block written with `it` has one unnamed parameter (Ruby gives
          # [[:opt]], or [[:req]] for a lambda) and prints as `it`; one
          # written with `_1`, `_2` names them so (fx-recipes-1: both
          # printed as invalid Ruby before, `{ || .synth }` and `|_1|`).
          def block_params(c)
            ps = c.block&.parameters || []
            ps.map { |type, n|
              case type
              when :rest then "*#{n}"
              when :keyrest then "**#{n}"
              when :block then "&#{n}"
              else n.nil? && ps.length == 1 ? 'it' : n.to_s
              end
            }
          end

          # True if +params+ (see #block_params) are a block's implicit
          # parameters (`it`, or `_1`, `_2`, ...), which print without a
          # parameter list.
          def implicit_params?(params)
            params == ['it'] || (!params.empty? && params.each_with_index.all? { |p, i| p == "_#{i + 1}" })
          end

          # The build block of +c+, printed from its invocations.  A block
          # written with `it` or `_1` prints so, unless a block inside it
          # refers to that parameter (`{ c = it; it.synth { it.hz * c.x } }`,
          # where `it` in the inner block is the inner block's own, and
          # `_1` there a syntax error): then it prints again with the
          # parameter named (`{ |clip| ... }`).
          #
          # With +lambda+ (a call named LAMBDA, see #call_text), the block
          # prints as a lambda literal: `->(sig) { sig.lp4(900) }`, on one
          # line when its body is one short line.
          def block_text(c, indent, lambda: false)
            params = block_params(c)
            return block_text_with(c, params, indent, lambda: lambda) unless implicit_params?(params)

            snap = writer_state
            depth = @block_depth + 1
            text = block_text_with(c, params, indent, lambda: lambda)
            return text unless @shadow_hits.delete?(depth)

            restore_writer_state(snap)
            block_text_with(c, explicit_params(c, params), indent, lambda: lambda)
          end

          # Names for implicit +params+ (see #block_text): the roles of
          # the first invocation's arguments (clip, voice, sig).
          def explicit_params(c, params)
            args = c.invocations&.first&.args || []
            taken = Set.new
            params.each_with_index.map { |_, i|
              base = Recipe.graph_object?(args[i]) ? base_name(args[i]) : 'v'
              n = base
              k = 2
              while @used.include?(n) || taken.include?(n)
                n = "#{base}#{k}"
                k += 1
              end
              taken << n
              n
            }
          end

          # What printing a block changes in the writer, to print it again
          # (see #block_text).
          def writer_state
            [@names.dup, @used.dup, @inputs.dup, @problems.dup, @warnings.dup, @fixmes.dup, @template&.dup, @seed_warning,
             @output_owner.dup, @knobs_used.dup, @clocks_used.dup, @rack_defs.dup, @commented.dup]
          end

          def restore_writer_state(s)
            @names, @used, @inputs, @problems, @warnings, @fixmes, @template, @seed_warning,
              @output_owner, @knobs_used, @clocks_used, @rack_defs, @commented = s
          end

          def block_text_with(c, params, indent, lambda: false)
            inner = indent + '  '
            invs = c.invocations
            body =
              if invs.length == 1
                block_body(c, invs[0], params, inner)
              else
                lane_bodies(c, invs, params, inner)
              end
            implicit = params.empty? || implicit_params?(params)
            if lambda
              head = implicit ? '->' : "->(#{params.join(', ')})"
              line = body.strip
              return "#{head} { #{line} }" if !line.include?("\n") && indent.length + head.length + line.length <= LAMBDA_LINE
              return "#{head} {\n#{body}\n#{indent}}"
            end
            plist = implicit ? '' : " |#{params.join(', ')}|"
            " {#{plist}\n#{body}\n#{indent}}"
          end

          # A recorded call of this name on MB::Sound with a build block
          # prints as a lambda literal (a track's effect block, built on a
          # stand-in input by GraphIO::SetWriter#fx_block_code).
          LAMBDA = :lambda

          # The longest one-line lambda body (see #block_text_with).
          LAMBDA_LINE = 72

          # Prints several invocations (synth lanes, unison layers) once:
          # values that differ become per_voice(...).
          def lane_bodies(c, invs, params, indent)
            saved_template = @template
            templates = invs.map { |inv|
              @template = []
              text = block_body(c, inv, params, indent)
              [text, @template]
            }
            @template = saved_template

            skeletons = templates.map(&:first)
            if skeletons.uniq.length > 1
              if ENV['MB_SOUND_RECIPE_DEBUG']
                skeletons.uniq.first(2).each_with_index { |sk, i| warn "--- variant #{i}\n#{fill(sk) { |j| templates[skeletons.index(sk)][1][j][0] }}" }
              end
              @warnings << "#{c.name}'s block built #{skeletons.uniq.length} different graphs over #{invs.length} calls; printed the first call's"
              text, slots = templates[0]
              return fill(text) { |i| slots[i][0] }
            end

            text = skeletons[0]
            per_voice = c.name == :synth || (c.receiver.is_a?(Class) && c.receiver <= MB::Sound::Synth)
            fill(text) { |i|
              printed = templates.map { |(_, slots)| slots[i][0] }
              if printed.uniq.length == 1
                printed[0]
              elsif per_voice
                per_voice_text(templates.map { |(_, slots)| slots[i][1] }, printed)
              elsif @copies&.call(templates.map { |(_, slots)| slots[i][1] })
                printed[0]
              else
                @warnings << "#{c.name}'s block calls differ in values (#{printed.uniq.join(', ')}); printed the first call's"
                printed[0]
              end
            }
          end

          def fill(text)
            text.gsub(/\u0001(\d+)\u0002/) { yield $1.to_i }
          end

          # per_voice(...) for lane values +values+ (printed as +printed+):
          # a Range when they spread evenly, else the shortest repeating list.
          def per_voice_text(values, printed)
            count = values.length
            if values.all? { |v| v.is_a?(Numeric) && v.real? } && count > 2
              range = values.first..values.last
              spread = ChannelSpread.new(range)
              if values.each_with_index.all? { |v, i| spread.value(i, count) == v }
                return "per_voice(#{printed.first}..#{printed.last})"
              end
            end
            period = (1..count).find { |p| printed.each_with_index.all? { |t, i| t == printed[i % p] } }
            "per_voice(#{printed.first(period).join(', ')})"
          end

          # The lines of one invocation's body.
          def block_body(c, inv, params, indent)
            saved = [@names.dup, @used.dup, @locals, @scope, @block_depth, @implicit_at.dup]
            @scope = inv
            @block_depth += 1
            implicit = implicit_params?(params)
            inv.args.each_with_index do |a, i|
              next unless Recipe.graph_object?(a) && params[i]
              @names[a] = params[i].delete_prefix('*').delete_prefix('&')
              @used << @names[a]
              if implicit
                @implicit_at[a] = @block_depth
              else
                @implicit_at.delete(a)
              end
            end
            @used.merge(params)
            @locals = {}.compare_by_identity
            inv.locals.each do |k, v|
              next if params.include?(k.to_s) || !Recipe.graph_object?(v) || @locals.key?(v)
              @locals[v] = k.to_s
            end

            roots = invocation_roots(inv)
            stmts = inv.statements || []
            roots += stmts.flat_map { |s| (s.invocations || []).flat_map { |si| block_captures_for(s, si) } }
            lines = emit_scope(inv, roots, [], indent)
            stmts.each { |s| lines << "#{indent}#{call_text(receiver_text(s.receiver, indent), s, indent)}" }
            if Recipe.graph_object?(inv.result)
              lines << "#{indent}#{expr(inv.result, top: true, indent: indent)}"
            elsif inv.result.is_a?(Array) && inv.result.all? { |x| Recipe.graph_object?(x) }
              lines << "#{indent}[#{inv.result.map { |x| expr(x, indent: indent) }.join(', ')}]"
            elsif stmts.empty?
              lines << "#{indent}#{value(inv.result, indent)}"
            end
            lines.join("\n")
          ensure
            @names, @used, @locals, @scope, @block_depth, @implicit_at = saved
            # Free inputs found inside keep their names everywhere
            @inputs.each { |n, obj| @names[obj] = n; @used << n }
          end

          # Objects a statement's block uses from the enclosing scope.
          def block_captures_for(stmt, _inv)
            block_captures(stmt)
          end

          # A runtime block's source text, found with Prism.
          def runtime_block(c, block)
            src = Recipe.block_source(block, c.written || c.name)
            if src
              outer = Recipe.outer_locals(block, src)
              return " #{src}" if outer.empty?

              note = note_fixme("the #{c.name} block uses #{outer.join(', ')} from the code around it")
              first, rest = src.split("\n", 2)
              return " #{first}#{note}#{"\n#{rest}" if rest}"
            end

            " { |*| #{fixme("the #{c.name} block's source wasn't found")} }"
          end

          ### Values

          # Text for a value (literal, unit value, or graph object).
          def value(v, indent = '')
            return expr(v, indent: indent) if Recipe.graph_object?(v) || @names.key?(v)

            if @template && leaf?(v)
              @template << [leaf(v, indent), v]
              return "\u0001#{@template.length - 1}\u0002"
            end
            leaf(v, indent)
          end

          def leaf?(v)
            case v
            when Numeric, Symbol, String, true, false, nil, MB::Sound::Interval, MB::Sound::Tempo
              true
            when MB::Sound::Sequence::NodeDuration
              false
            when MB::Sound::Length::Seconds, MB::Sound::Length::Samples
              v.value.is_a?(Numeric)
            when MB::Sound::Pitch
              true
            else
              false
            end
          end

          # Writer-only values first (assets, lengths read from graph
          # objects, files, instruments, steps, blocks), then MB::Sound::
          # RubyValue for plain values, nested values printed by #value.
          def leaf(v, indent)
            case v
            when Integer, Float, Rational, Complex, MB::Sound::Decibels then return num(v)
            when String
              # A file name, in a bundle: the asset's name
              return (@assets && @assets.file(v))&.inspect || v.inspect
            when MB::Sound::Sequence::NodeDuration
              return origin_text(v, indent)
            when MB::Sound::Length::Samples, MB::Sound::Length::Seconds
              return origin_text(v, indent) if v.origin
              unless v.value.is_a?(Numeric)
                unit = v.is_a?(MB::Sound::Length::Samples) ? 'samples' : 'seconds'
                return unit_value(v.value, unit, indent)
              end
            when MB::Sound::Phase
              return phase_text(v, indent)
            when ChannelValues then return "per_channel(#{v.values.map { |x| value(x, indent) }.join(', ')})"
            when ChannelSpread then return "per_channel(#{leaf(v.range, indent)})"
            when MB::Sound::PerHarmonic then return v.to_ruby { |x| value(x, indent) }
            when Module then return class_name(v)
            when MB::Sound::Wavetable then return wavetable_text(v, indent)
            when MB::Sound::Sample then return sample_text(v, indent)
            when MB::Sound::Sample::Slices then return slices_text(v, indent)
            when MB::Sound::Sampler::Instrument then return instrument_text(v, indent)
            when MB::Sound::MIDI::Destination then return v.to_ruby
            when MB::Sound::Sampler::ZoneMap then return zone_map_text(v, indent)
            when MB::Sound::Generative::Dice then return "dice(#{[v.seed, *v.path].map { |x| value(x, indent) }.join(', ')})"
            when MB::Sound::Sequence::Seq::Step then return step_text(v)
            when MB::Sound::MIDI::Transform::Spec then return transform_spec_text(v, indent)
            when Proc then return ((n = proc_name(v)) && "named_proc(#{n.inspect})") || Recipe.block_source(v, nil) || fixme("a #{v.lambda? ? 'lambda' : 'proc'} whose source wasn't found")
            end

            text = MB::Sound::RubyValue.text(v, gains: true) { |x| value(x, indent) }
            return text if text

            case v
            when MB::Sound::Interval then fixme("an Interval of #{v.semitones.inspect} semitones")
            when MB::Sound::Pitch then fixme("a #{v.class} with a node frequency")
            when MB::Sound::Scale then fixme("a Scale with a period of #{v.period}")
            when MB::Sound::Curve then fixme("a Curve that doesn't print as Ruby (#{v})")
            when Data then fixme("anonymous class #{v.class.inspect}")
            else fixme("can't print a #{v.class}")
            end
          end

          # A Range end: negative numbers need no parentheses in a range.
          def range_end(x, indent)
            value(x, indent)
          end

          def unit_value(x, unit, indent)
            return MB::Sound::RubyValue.unit(x, unit) if x.is_a?(Numeric)
            t, p = expr_p(x, indent: indent)
            p < ATOM ? "(#{t}).#{unit}" : "#{t}.#{unit}"
          end

          # A length read from an object (Length::Quantity#origin), printed as
          # the call that made it: `220.hz.period`, `osc.period_samples`.
          def origin_text(v, indent)
            obj, name = v.origin
            if Recipe.graph_object?(obj) || @names.key?(obj)
              t, p = expr_p(obj, indent: indent)
              t = "(#{t})" if p < ATOM
            else
              t = leaf(obj, indent)
            end
            "#{t}.#{name}"
          end

          def seconds_text(v, indent)
            s = v.value
            s.is_a?(Numeric) ? MB::Sound::RubyValue.seconds(s) : unit_value(s, 'seconds', indent)
          end

          def interval_text(v)
            MB::Sound::RubyValue.interval(v) || fixme("an Interval of #{v.semitones.inspect} semitones")
          end

          def duration_text(v)
            MB::Sound::RubyValue.duration(v)
          end

          def phase_text(v, indent)
            if (deg = v.instance_variable_get(:@degrees))
              unit_value(deg, 'degrees', indent)
            elsif (rad = v.instance_variable_get(:@radians))
              unit_value(rad, 'radians', indent)
            else
              unit_value(v.cycles, 'cycles', indent)
            end
          end

          # A Scale as the top-level call that makes it: `scale(:minor, A4)`.
          def scale_text(s)
            MB::Sound::RubyValue.scale(s) || fixme("a Scale with a period of #{s.period}")
          end

          # A rest or tie step, or a note with marks (`!A1`, `~C2`,
          # `G2.chance(0.5)`; other steps print through their recipes).
          def step_text(v)
            return 'Rest' if v.equal?(MB::Sound::Rest)
            return 'Tie' if v.equal?(MB::Sound::Tie)
            marked_step_text(v) || fixme("can't print a #{v.class} (#{v.to_h.compact.inspect})")
          end

          # The marks of a note step as Ruby (`~!A1.chance(0.5).every(2)`),
          # checked by building the step again, or nil.
          def marked_step_text(v)
            return nil if v.clip || v.length || v.legato || v.tie || v.value.nil?
            return nil unless v.value.is_a?(Integer) && v.value.between?(0, 127)

            note = MB::Sound::Note.new(v.value)
            base = pitch_text(note)
            return nil unless base.match?(/\A([A-G]|Note\.new\()/)

            # Applied innermost first, as `~!A1.chance(p)` evaluates
            suffix = []
            rebuilt = note
            unrecorded_calls {
              if v.probability
                suffix << ".chance(#{num(v.probability)})"
                rebuilt = rebuilt.chance(v.probability)
              end
              if v.condition
                n, from = v.condition
                suffix << (from == 1 ? ".every(#{n})" : ".every(#{n}, from: #{from})")
                rebuilt = rebuilt.every(n, from: from)
              end
              if v.fill_mark
                mode, name = v.fill_mark
                suffix << ".#{mode}#{"(#{name.inspect})" if name}"
                rebuilt = rebuilt.public_send(mode, name)
              end
              if v.pitch
                suffix << ".pitch(#{num(v.pitch)})"
                rebuilt = rebuilt.pitch(v.pitch)
              end
              if v[:flam]
                suffix << (v[:flam] == true ? '.flam' : ".flam(#{num(v[:flam])})")
                rebuilt = rebuilt.flam(v[:flam])
              end
              rebuilt = MB::Sound::Sequence::Seq.step(rebuilt)
              prefix = ''
              if v.accented
                rebuilt = rebuilt.accent
                prefix = '!'
              end
              if v.slid == true
                rebuilt = rebuilt.slide
                prefix = "~#{prefix}"
              elsif v.slid
                suffix << ".slide(#{num(v.slid)})"
                rebuilt = rebuilt.slide(v.slid)
              end
              return nil unless rebuilt == v
              # Method calls bind before unary marks; .slide(x) must come last
              if v.slid && v.slid != true && !prefix.empty?
                return "(#{prefix}#{base}#{suffix[0...-1].join})#{suffix[-1]}"
              end
              return "#{prefix}#{base}#{suffix.join}"
            }
          end

          # An unattached MIDI transform chain as the calls that make it:
          # `echo(3.n16, 3, pitch: 7.st).strum(20.ms)`.
          def transform_spec_text(spec, indent)
            return fixme('an empty MIDI transform chain') if spec.steps.empty?
            first = true
            spec.steps.map { |name, args, kwargs, block|
              return fixme("a MIDI transform chain with a #{name} block") if block
              unless !first || MB::Sound.respond_to?(name)
                return fixme("a MIDI transform chain starting with #{name}")
              end
              first = false
              parts = args.map { |a| value(a, indent) } + kwargs.map { |k, x| "#{key_text(k)} #{value(x, indent)}" }
              "#{name}#{"(#{parts.join(', ')})" unless parts.empty?}"
            }.join('.')
          end

          # Runs the block without recording its calls.
          def unrecorded_calls
            st = Recipe.state
            st.depth += 1
            begin
              yield
            ensure
              st.depth -= 1
            end
          end

          # A clip without a recipe as Ruby: seq(...) when its notes fit
          # one (Sequence::SeqLiteral; clip-editor-2, the maintainer's "seq
          # when possible"), else events(...) (see SequenceMethods#events)
          # with note names for note numbers (C3, as Clip#to_s decides:
          # names unless some Integer value isn't a note), or a FIXME for
          # one with per-cycle variations (code, not data).
          def clip_events_text(clip, indent)
            unless clip.variations.empty?
              return fixme("a clip without a recipe that has per-cycle variations (#{clip.variations.map(&:name).join(', ')})")
            end
            if (text = seq_literal_text(clip, indent))
              text += ".named(#{clip.name.inspect})" if clip.named?
              return text
            end
            names = clip.events.all? { |e| !e.value.is_a?(Integer) || MB::Sound::Sequence::Event.note_value?(e.value) }
            # (one share of their lengths for every note: a call after the rows)
            shares = clip.events.reject(&:slid).map(&:legato).uniq
            legato = shares[0] if shares.length == 1 && shares[0]
            rows = clip.events.map { |e|
              marks = MB::Sound::SequenceMethods::EVENT_MARKS.to_h { |k| [k, e[k]] }.compact
              marks.delete(:legato) if legato || e.legato == false
              v = names && e.value.is_a?(Integer) ? NoteName.new(MB::Sound::Sequence::Event.note_name(e.value)) : e.value
              [e.start, e.length, v, e.velocity, *(marks.empty? ? [] : [marks])]
            }
            kwargs = { length: clip.length }
            kwargs[:loop] = true if clip.looping?
            kwargs[:seed] = clip.seed unless clip.seed == 0
            kwargs[:align] = clip.align unless clip.align == :timeline
            kwargs[:performed] = true if clip.performed?
            kwargs[:controls] = clip.controls.to_h { |l| [l.name, l.to_spec] } if clip.controls?
            ck = MB::Sound::Sequence::Keyed.key_of(clip)
            kwargs[:key] = KeyValue.new(ck.to_ruby) if ck
            text = events_text(rows, kwargs, indent)
            text += ".legato(#{num(legato)})" if legato
            text += ".named(#{clip.name.inspect})" if clip.named?
            text
          end

          # A note number's name in an events row (C3), printed as is.
          NoteName = Struct.new(:text)

          # A clip's written key as events(key: ...) prints it, as is.
          KeyValue = Struct.new(:text)

          # True if a seq(...) literal of +clip+ says its key: a seq of
          # notes without key: is written in the key where it is read
          # (Sequence::Keyed; seq-key-1), so one that has a key, or is
          # atonal, says so (`key: :f`, `key: nil`).
          def literal_key?(clip)
            !MB::Sound::Sequence::Keyed.key_of(clip).nil? || MB::Sound::Sequence::Keyed.tonal?(clip.events)
          end

          # seq(...) of +clip+ (a clip without a recipe) when its notes fit
          # one (Sequence::SeqLiteral.plan), else nil: each step a note's
          # name and marks (#step_text), its length calls when it isn't the
          # default (`.n4`, `.n8.d`, `.len(5/16r)`) and a velocity of its
          # own (`.vel(0.9)`), then the default length and the loop.
          def seq_literal_text(clip, indent)
            plan = MB::Sound::Sequence::SeqLiteral.plan(clip) or return nil
            items = plan.items.map { |it|
              base = it.step.equal?(MB::Sound::Rest) ? 'Rest' : marked_step_text(it.step)
              return nil unless base
              next base if it.calls.empty?
              base = "(#{base})" if base.start_with?('!', '~')
              base + it.calls.map { |name, *args| ".#{name}#{args.empty? ? '' : "(#{args.map { |a| value(a, indent) }.join(', ')})"}" }.join
            }
            items << "seed: #{plan.seed}" unless plan.seed == 0
            items << "key: #{MB::Sound::Sequence::Keyed.key_of(clip)&.to_ruby || 'nil'}" if literal_key?(clip)
            text = "seq(#{items.join(', ')})"
            # (one line, as the recipe of a typed seq prints: a loaded
            # literal prints the same text again)
            text += ".#{plan.default[0]}" if plan.default
            text += ".vel(#{value(plan.vel, indent)})" if plan.vel
            text += ".legato(#{num(plan.legato)})" if plan.legato
            text += plan.align ? ".loop(align: #{plan.align.inspect})" : '.loop' if plan.loop
            text
          end

          # grid(row: events(...), ...) of a Kit whose rows are clips
          # without recipes (see SequenceMethods#grid).
          def kit_rows_text(kit, indent)
            inner = indent + '  '
            rows = kit.rows.map { |name, clip| "#{key_text(name)} #{clip_events_text(clip, inner)}" }
            "grid(\n#{rows.map { |r| "#{inner}#{r}" }.join(",\n")}\n#{indent})"
          end

          # events(rows..., kwargs) with one event per line.
          def events_text(rows, kwargs, indent)
            row_texts = rows.map { |r| event_row_text(r, indent) }
            kw = kwargs.map { |k, v| "#{key_text(k)} #{k == :length ? event_number(v) : (k == :controls ? controls_text(v, indent) : v.is_a?(KeyValue) ? v.text : value(v, indent))}" }
            parts = row_texts + (kw.empty? ? [] : [kw.join(', ')])
            return "events(#{parts.join(', ')})" if row_texts.length <= 2 && parts.join(', ').length < 80

            inner = indent + '  '
            "events(\n#{parts.map { |t| "#{inner}#{t}" }.join(",\n")}\n#{indent})"
          end

          # The controls: Hash of events(...): one lane per line, points
          # as exact positions and values.
          def controls_text(lanes, indent)
            inner = indent + '    '
            lines = lanes.map { |name, spec|
              if spec.is_a?(Array)
                "#{key_text(name)} #{points_text(spec, inner)}"
              else
                rest = spec.except(:points).map { |k, v| "#{key_text(k)} #{k == :resolution ? event_number(v) : value(v, inner)}" }
                "#{key_text(name)} { #{(rest + ["points: #{points_text(spec[:points], inner)}"]).join(', ')} }"
              end
            }
            "{\n#{lines.map { |l| "#{indent}  #{l}" }.join(",\n")}\n#{indent}}"
          end

          # [[position, value], ...], eight to a line.
          def points_text(points, indent)
            items = points.map { |p, v| "[#{event_number(p)}, #{event_number(v)}]" }
            return "[#{items.join(', ')}]" if items.length <= 8
            "[\n#{items.each_slice(8).map { |sl| "#{indent}  #{sl.join(', ')}" }.join(",\n")}\n#{indent}]"
          end

          def event_row_text(row, indent)
            return value(row, indent) unless row.is_a?(Array)

            start, len, val, vel, marks = row
            items = [event_number(start), event_number(len), val.is_a?(NoteName) ? val.text : val.is_a?(Numeric) ? event_number(val) : value(val, indent), event_number(vel)]
            items << value(marks, indent) if marks
            "[#{items.join(', ')}]"
          end

          # A number exactly, never as dB (velocities, positions).
          def event_number(n)
            n.is_a?(Float) && n.finite? ? n.to_s : num(n)
          end

          def pitch_text(p)
            d = tempo_origin(p)
            return "#{origin_text(d, '')}.hz" if d
            MB::Sound::RubyValue.pitch(p) || fixme("a #{p.class} with a node frequency")
          end

          # The Sequence::NodeDuration of tempo-synced Pitch +p+
          # (`lfo_bars.bars.hz`; GraphNode#bars), else nil.  Never calls a
          # Notes pitch's #freq: it builds the frequency node on first use
          # (Notes#frequency_for), so printing a graph would change the
          # samples it renders afterward (reese-slope-1: batch 18's smoke
          # failure, stereo_graph_synth_example.rb, 1e-3 off after
          # printing); tempo pitches are plain Pitches anyway.
          def tempo_origin(p)
            return nil unless p.is_a?(MB::Sound::Pitch) && !p.constant?
            return nil if p.is_a?(MB::Sound::Notes::NotePitch)
            src = p.freq
            src.is_a?(MB::Sound::Sequence::TempoNode) && src.mode == :hz && !src.freewheel? ? src.origin : nil
          end

          def wavetable_text(t, indent = '')
            # Built by a recorded call (wavetable_of)
            return expr(t, indent: indent) if Recipe.record_of(t)&.call
            name = t.name
            if name
              cached = MB::Sound::Wavetable.instance_variable_get(:@cache)&.[](name.to_sym)
              return "Wavetable[#{name.to_sym.inspect}]" if cached.equal?(t)
            end
            if @assets && (asset = @assets.wavetable(t))
              return "Wavetable[#{asset.inspect}]"
            end
            fixme("a Wavetable#{" (#{name})" if name} that isn't a library table (bundles save it as a file: GraphIO.save(..., bundle: true))")
          end

          # A Sample: the calls that cut or edited it (Sample#lineage) on its
          # origin, which prints as an asset in bundles (or its file).
          def sample_text(s, indent)
            # Edits (new audio: bits, lofi, stretch, mono) save as assets in
            # bundles, so loading neither redoes them nor rounds differently
            if @assets && s.lineage && MB::Sound::Sample::EDITS.include?(s.lineage[1]) && (asset = @assets.sample(s))
              return "Sample[#{asset.inspect}]"
            end
            if s.lineage
              parent, name, args, kwargs = s.lineage
              return "#{lineage_receiver(parent, indent)}#{lineage_call(name, args, kwargs, indent)}"
            end
            # (a break that ships with mb-sound)
            if s.file && (brk = MB::Sound::SamplerMethods.breakbeat_name(s.file))
              return "breakbeat(#{brk.inspect})"
            end
            if @assets && (asset = @assets.sample(s))
              return "Sample[#{asset.inspect}]"
            end
            return "Sample[#{s.file.inspect}]" if s.file

            fixme("a Sample made from audio in memory (bundles save it as a file: GraphIO.save(..., bundle: true))")
          end

          def slices_text(s, indent)
            return fixme('Slices without a recipe') unless s.lineage
            parent, name, args, kwargs = s.lineage
            "#{lineage_receiver(parent, indent)}#{lineage_call(name, args, kwargs, indent)}"
          end

          # An Instrument: from slices (keymap), an SFZ file, or a SoundFont
          # preset; others print as their constructor with a block.
          def instrument_text(i, indent)
            if i.lineage
              parent, name, args, kwargs = i.lineage
              if parent == :sfz || parent == :sf2
                extra = kwargs.map { |k, v| ", #{key_text(k)} #{value(v, indent)}" }.join
                return "#{parent}(#{leaf(args[0], indent)}#{extra})"
              end
              return "#{lineage_receiver(parent, indent)}#{lineage_call(name, args, kwargs, indent)}"
            end
            instrument_block_text(i, indent)
          end

          # An Instrument built region by region, as its constructor with a
          # block of `i.region` calls (only settings that differ from
          # Instrument#region's defaults).
          def instrument_block_text(inst, indent)
            if inst.layers
              args = inst.layers.map { |l| instrument_text(l, indent) }
              args << "mips: #{value(inst.mips, indent)}" unless inst.mips == :default
              args << "taps: #{value(inst.taps, indent)}" if inst.taps
              args << "name: #{value(inst.name, indent)}" if inst.name
              args << "ends: #{value(inst.ends, indent)}" unless inst.ends == MB::Sound::Sampler::Instrument::DEFAULT_ENDS
              args << "dc: #{value(inst.dc, indent)}" unless inst.dc == :keep
              return "Sampler::Instrument.layered(#{args.join(', ')})"
            end

            kw = {}
            kw[:split] = inst.split if inst.split
            kw[:mips] = inst.mips unless inst.mips == :default
            kw[:taps] = inst.taps if inst.taps
            kw[:envelope] = inst.envelope if inst.envelope
            kw[:filter] = inst.filter if inst.filter
            kw[:modulation] = inst.modulation if inst.modulation
            kw[:name] = inst.name if inst.name
            kw[:ends] = inst.ends unless inst.ends == MB::Sound::Sampler::Instrument::DEFAULT_ENDS
            kw[:dc] = inst.dc unless inst.dc == :keep
            args = kw.map { |k, v| "#{key_text(k)} #{value(v, indent)}" }
            inner = "#{indent}  "
            lines = inst.regions.map { |r|
              opts = {}
              opts[:keys] = r.keys[0]..r.keys[1] unless r.keys == [0, 127]
              opts[:vel] = r.vel[0]..r.vel[1] unless r.vel == [0, 127]
              opts[:seq] = r.seq if r.seq
              opts[:rand] = r.rand[0]...r.rand[1] if r.rand
              opts[:root] = r.root if r.root
              opts[:keytrack] = r.keytrack unless r.keytrack == 1
              opts[:veltrack] = r.veltrack unless r.veltrack == 0
              opts[:tune] = r.tune unless r.tune == 0
              opts[:gain] = r.gain unless r.gain == 1
              opts[:offset] = r.offset unless r.offset == 0
              opts[:pan] = r.pan unless r.pan.to_f == 0
              if r.group && r.group == r.off_by
                opts[:choke] = r.group
              else
                opts[:group] = r.group if r.group
                opts[:off_by] = r.off_by if r.off_by
              end
              list = [value(r.sample, inner)] + opts.map { |k, v| "#{key_text(k)} #{value(v, inner)}" }
              "#{inner}i.region(#{list.join(', ')})"
            }
            head = args.empty? ? 'Sampler::Instrument.new' : "Sampler::Instrument.new(#{args.join(', ')})"
            "#{head} { |i|\n#{lines.join("\n")}\n#{indent}}"
          end

          # A Sampler::ZoneMap as its constructor: [keys, velocities, value]
          # rows (and the default when it isn't the first row's value).
          def zone_map_text(map, indent)
            rows = map.zones.map { |k0, k1, v0, v1, x| "[#{k0}..#{k1}, #{v0}..#{v1}, #{value(x, indent)}]" }
            extra = map.default == map.zones[0][4] ? '' : ", default: #{value(map.default, indent)}"
            "Sampler::ZoneMap.new([#{rows.join(', ')}]#{extra})"
          end

          # (Samples, Slices, and Instruments print as postfix chains, so
          # they need no parentheses as receivers)
          def lineage_receiver(parent, indent)
            leaf(parent, indent)
          end

          def lineage_call(name, args, kwargs, indent)
            list = args.map { |a| value(a, indent) } + kwargs.map { |k, v| "#{key_text(k)} #{value(v, indent)}" }
            return "[#{list.join(', ')}]" if name == :[]
            list.empty? ? ".#{name}" : ".#{name}(#{list.join(', ')})"
          end

          # A number (see MB::Sound::RubyValue.number): Decibels as k.db, and
          # Float gains that are exactly k/10 dB as k.db too.
          def num(n)
            MB::Sound::RubyValue.number(n, gains: true)
          end
        end

        class << self
          # Local variables from the code around +block+ that its source
          # text +src+ reads (it can't be printed on its own).
          def outer_locals(block, src)
            return [] if block.respond_to?(:graph_io_source)
            outer = block.binding.local_variables
            return [] if outer.empty?

            require 'prism'
            names = []
            walk = ->(node) {
              return if node.nil?
              if node.is_a?(Prism::CallNode) && node.receiver.nil? && node.variable_call?
                names << node.name
              elsif node.is_a?(Prism::LocalVariableReadNode) && node.depth > 0
                names << node.name
              end
              node.compact_child_nodes.each { |n| walk.(n) }
            }
            walk.(Prism.parse(src).value)
            (names & outer).uniq
          rescue StandardError
            []
          end

          # The source text of +block+ (a `{ ... }`/`do ... end` literal or a
          # lambda literal) from the file it was written in, found with Prism
          # from its source location; +call_name+ picks among several blocks
          # on one line.  nil if not found (e.g. eval'd code).
          def block_source(block, call_name = nil)
            # Blocks loaded from graph documents keep their text
            return block.graph_io_source if block.respond_to?(:graph_io_source)

            file, line = block.source_location
            require 'prism'
            # (one typed at the console: the lines Pry ran, numbered as it does)
            if file == '(pry)' && defined?(::Pry) && ::Pry.respond_to?(:line_buffer)
              tree = Prism.parse(::Pry.line_buffer.drop(1).join).value
            else
              return nil unless file && File.file?(file)
              @parsed ||= {}
              tree = (@parsed[file] ||= Prism.parse_file(file).value)
            end
            found = []
            walk = ->(node, parent) {
              return if node.nil?
              if (node.is_a?(Prism::BlockNode) || node.is_a?(Prism::LambdaNode)) && node.location.start_line == line
                found << [node, parent]
              end
              node.compact_child_nodes.each { |n| walk.(n, node) }
            }
            walk.(tree, nil)
            return nil if found.empty?

            if found.length > 1 && call_name
              named = found.select { |_, parent| parent.is_a?(Prism::CallNode) && parent.name == call_name }
              found = named unless named.empty?
            end
            return nil if found.length > 1 && found.map { |n, _| n.slice }.uniq.length > 1

            found[0][0].slice
          end
        end
      end
    end
  end
end
