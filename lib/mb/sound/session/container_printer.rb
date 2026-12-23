module MB
  module Sound
    class Session
      class Container
        # What #to_ruby has printed so far: the knobs whose values its calls
        # hold (+in_place+), and those the calls have no place for
        # (+unplaced+; #unplaced_lines).
        class Printed
          attr_reader :in_place, :unplaced

          def initialize
            @in_place = Set.new.compare_by_identity
            @unplaced = []
          end
        end

        # The code of this container's sound with its values in place (live
        # knobs M1a: `ruby :lead`, "its code: paste it into your file, run
        # it"): a designed track as the `track` block that defines it again,
        # its panel as `param` lines at their values now, every cell's value
        # where its node's call takes it, and live cables on the panel
        # around their params (on inner cells as the `wire` lines that make
        # them).  A console player prints as the `bg :pad, ...` line that
        # plays it again, its live cables as `wire` lines.  Running it is a
        # re-run (#rerun!): what it holds is written, so a re-run keeps
        # every value as it plays now.  Returns the text, or nil when the
        # sound isn't playing or built.
        def to_ruby
          @printed = Printed.new
          nodes = @session.player_graph(@name) || (@session.arrangement.idle_graph(@name) rescue nil)
          return nil if nodes.nil? || Array(nodes).empty?
          nodes = Array(nodes)
          root = nodes.length == 1 ? nodes[0] : nodes
          return player_ruby(root) unless @session.arrangement.tracks.key?(@name)

          panel = panel_knobs
          leaf = ->(k) { k.name.to_s.delete_prefix("#{@name}/") }
          all = Container.walk(nodes)
          knob_nodes = {}.compare_by_identity
          all.each { |n|
            k = GraphNode::Declared.knob_of(n)
            knob_nodes[n] = leaf.(k) if k && panel.include?(k)
          }
          panel.each { |k| knob_nodes[k] = leaf.(k) }
          synth = all.grep(MB::Sound::Synth).first
          call = synth && GraphNode::Recipe.record_of(synth)&.call
          src = call&.args&.first
          # (`midi.synth { ... }`: the clip it plays is the receiver; the
          # track block's midi, not a literal copy of the clip; ux-test of
          # live knobs M1b, friction 13)
          src ||= call.receiver if call && !call.receiver.nil? && !call.receiver.is_a?(MB::Sound::Synth)
          inputs = src ? { midi: src } : {}

          cables = cable_rows(knobs)
          wires = wire_text(cables)
          writer = GraphNode::Recipe::RubyWriter.new(root, inputs: inputs.merge(wires.inputs), knob_nodes: knob_nodes, values: method(:print_values))
          body = writer.to_s.lines(chomp: true).drop_while { |l| l.start_with?('# inputs:') }
          follows = follow_lines
          wires.settle(body, taken: [*panel.map(&leaf), 'midi', 'clip'])
          lines = panel.map { |k| "#{leaf.(k)} = #{param_text(k, leaf.(k), cables, wires)}" } + body
          # (a muted cable on the panel too: code has no muted cable, so
          # its wire and mute lines follow the block; and a panel knob's
          # member cables, which need the voice's own source the panel
          # lines above the voice can't name)
          around = panel.flat_map { |k| k.cables.select { |cb| written_around?(cb, cables, wires) } }
          wired = wires.lines(cables.printed(wires, follows, except: around))
          wires.named([*wires.variables, "track #{@name.inspect} do |#{src ? 'midi' : 'clip'}|",
                       *lines.map { |l| "  #{l}" }, 'end', *wired, *unplaced_lines, *follows]).join("\n")
        ensure
          @printed = nil
        end

        # A section of this sound (+rel+, :"filter" or :"lp4[1]") as the
        # `turn` lines that set its parameters as they are now, in their
        # units, and the `wire` lines of its live cables; nil if no
        # parameter is under it.
        def section_ruby(rel)
          rel = Container.normal(rel).to_s
          list = entries.values.select { |e| e.knob && e.path.to_s.start_with?("#{rel}/") }.uniq(&:knob)
          return nil if list.empty?

          turns = list.map { |e| "turn #{Name.join(@name, e.path).inspect}, #{e.knob.typed_text}" }
          cables = cable_rows(list.map(&:knob))
          wires = wire_text(cables).settle
          [*turns, *wires.variables, *wires.lines(cables.printed(wires, turns))].join("\n")
        end

        # A RubyWriter +values:+ hook printing this container's cells at
        # their definitions (what the code wrote, or what `update!` set
        # since) where their nodes' calls take them: a set document's code
        # (live knobs M3b, his K14), whose knob lines then carry only the
        # live values that differ.  Each knob whose definition the code now
        # holds (printed in place, or the code's own number) joins +placed+
        # (a Set), so the writer knows which cells need no knob line.
        def definition_values(placed)
          ->(o, c, config: false) { print_values(o, c, config: config, defined: placed) }
        end

        private

        # A console player's code (`bg :pad, ...`): its graph with every
        # cell's value in place, and its live cables as the `wire` lines
        # that make them.  Statements before the graph's last expression
        # (its local variables) come first, as the console takes them.
        def player_ruby(root)
          cables = cable_rows(knobs)
          wires = wire_text(cables)
          writer = GraphNode::Recipe::RubyWriter.new(root, inputs: wires.inputs, values: method(:print_values))
          body = writer.to_s.lines(chomp: true).drop_while { |l| l.start_with?('# inputs:') }
          # (the last expression starts on the last line at the left edge
          # that doesn't close a block)
          start = body.rindex { |l| l.match?(/\A[^\s#})\]]/) && !l.start_with?('end') } || 0
          body[start] = "bg #{@name.inspect}, #{body[start]}"
          follows = follow_lines
          wires.settle(body)
          wires.named([*wires.variables, *body, *wires.lines(cables.printed(wires, follows)), *unplaced_lines, *follows]).join("\n")
        end

        # The `turn` lines of values the printed calls have no place for
        # (#print_values_of), and of turned cells whose nodes a call made
        # inside its own (a stereo lp4's filters, `saw.adsr(...)`'s
        # envelope), which the writer never prints by themselves; a
        # following knob has its own line.
        def unplaced_lines
          inside = knobs.select { |k|
            c = k.cell
            c&.container.equal?(self) && c.literal? && !@printed.in_place.include?(k) && c.written.is_a?(Numeric) && k.latest_value.is_a?(Numeric) && !same?(k.latest_value, c.written)
          }
          (@printed.unplaced | inside).reject(&:follow_source).map { |k| "turn #{k.name.inspect}, #{k.typed_text}" }
        end

        # The live cables of +list+ (knobs) as rows to print.
        def cable_rows(list)
          CableRows.new(list.flat_map { |k| k.cables.map { |cb| [k, cb, cb.muted?] } })
        end

        # The printer of +cables+ (CableRows) for code to paste.
        def wire_text(cables)
          WireText.new(cables.rows) { |node, named| GraphNode::Recipe::RubyWriter.new(node, inputs: named) }
        end

        # True for a panel knob's cable that code can write around the
        # param (see #param_text).
        def written_around?(cb, cables, wires)
          !cb.muted? && !cb.member? && wires.printable?(cables.of(cb))
        end

        # The `turn` lines of this container's knobs that follow a node
        # (`turn :"wah/lp4/drive", 3.beats.hz.lfo.at(0..1)`), so the code
        # makes the follow again where it printed the knob's definition
        # (knobs fixes 2, his hardware test's note 14: a followed LFO
        # printed as one sampled number).  A follow through a map (an
        # xfade, a rack knob's) has no `turn`: a comment says so.
        def follow_lines
          knobs.select { |k| k.cell&.container.equal?(self) }.filter_map { |k|
            node, map = k.follow_source
            next unless node
            next "# #{k.name.inspect} follows #{GraphNode::Knob.label_of(node)} through a mapping no turn line makes" if map
            "turn #{k.name.inspect}, #{Container.follow_text(node)}"
          }
        end

        # The Ruby of +node+, a followed source (a knob by name).
        def self.follow_text(node, knob_nodes: nil)
          return "knob(#{node.name.inspect})" if node.is_a?(GraphNode::Knob) && knob_nodes.nil?
          GraphNode::Recipe::RubyWriter.new(node, knob_nodes: knob_nodes || {}).to_s.lines(chomp: true).drop_while { |l| l.start_with?('#') }.join(' ')
        end

        # The panel's knobs (the instrument's params, :"lead/cutoff") in
        # the order the Session made them (the code's param order).
        def panel_knobs
          all = @session.knobs
          mine = knobs.select { |k| k.cell&.kind == :panel && k.cell.container.equal?(self) }
          # (and the instrument's params nothing declared reads: a build
          # knob such as the init voice's sync)
          all.each_value do |k|
            leaf = k.name.to_s.delete_prefix("#{@name}/")
            next if leaf == k.name.to_s || leaf.include?('/') || mine.include?(k)
            next if Arrangement::TrackKnobs.written_value(k).nil?
            panel_cell(k)
            mine << k
          end
          order = all.keys
          mine.sort_by { |k| order.index(k.name) || order.length }
        end

        # `param(:cutoff, (20.0..20000.0).at(900.0), description: "...")`
        # for panel knob +k+ at its value now, around which its live cables
        # move it (`lfo.around(param(...), 1.oct)`).
        def param_text(k, leaf, cables, wires)
          p = k.spec.param
          # (a following panel knob: its definition, the follow a `turn`
          # line after the block; #follow_lines)
          v = k.follow_source && k.cell&.defined.is_a?(Numeric) ? k.cell.defined : k.latest_value
          # (a stepped param, an Integer range like sync's (0..1), prints
          # its value as an Integer too: (0..1).at(1))
          r = p.range
          v = v.round if v.is_a?(Float) && v == v.round && r.is_a?(Range) && [r.begin, r.end].compact.all?(Integer)
          decl = p.with(name: leaf.to_sym, range: p.range_holding(p.typed(v)), default: p.typed(v))
          text = decl.to_ruby.sub(/\Aparam /, 'param(') + ')'
          k.cables.select { |cb| written_around?(cb, cables, wires) }.reduce(text) { |t, cb| wires.around(cables.of(cb), t) }
        end

        # The recorded call +c+ of +o+ with this container's cells' values
        # in place (see #to_ruby): each declared parameter whose cell this
        # container made, where the call takes it.
        def print_values(o, c, config: false, defined: nil)
          @defined = defined
          print_values_of(o, c, config)
        ensure
          @defined = nil
        end

        def print_values_of(o, c, config)
          return c if o.is_a?(PrintedCall)
          if config
            # (a configuring call: only a tone's `at(lo..hi)` whose range a
            # cable took, Tone#range_cable!)
            return c unless c.name == :at && o.respond_to?(:range_cable) && (m = o.range_cable)
            return arithmetic_print?(m) ? print_arithmetic(m, c) : c
          end
          if (o.is_a?(GraphNode::MapNode) || o.is_a?(GraphNode::Strip)) && arithmetic_print?(o)
            return print_arithmetic(o, c)
          end
          return c unless o.is_a?(GraphNode::Declared) && o.container_path&.to_s&.start_with?("#{@name}/")

          args = c.args.dup
          kwargs = c.kwargs.dup
          changed = false
          if o.is_a?(GraphNode::MapNode) && o.spelling == :at && c.name == :at
            base = print_value(o, :base)
            amt = print_value(o, :amount)
            if base || amt
              b = base || o.base
              a = amt || o.amount
              return c unless b.is_a?(Numeric) && a.is_a?(Numeric)
              lo = b * 2**-a
              hi = b * 2**a
              # (read back as Math.sqrt(lo * hi) and log2(hi / lo) / 2: a
              # definition counts as placed only where that is exact)
              placed!(o, :base, b, Math.sqrt(lo * hi)) if base
              placed!(o, :amount, a, Math.log2(hi / lo) / 2) if amt
              return c.dup.tap { |d| d.args = [lo.hz..hi.hz] }
            end
            return c
          end
          o.declared.each_value do |d|
            next if d.option?
            v = print_value(o, d.name) or next
            # (a filter object given whole holds its settings itself)
            place = args.first.is_a?(MB::Sound::Filter) ? nil : d.place_in(c.name)
            if place.nil?
              # (this call has no place for it: `filter(:lp4, ...)`'s drive)
              next placed!(o, d.name, v, v) if same?(v, o.cell_of(d.name).cell.written)
              @printed&.unplaced&.push(o.cell_of(d.name))
              next
            end
            other, meant = d.instead_of
            if other && kwargs.key?(other) && !kwargs.key?(place)
              # (the code said it another way, lp4's `quality: 3`: it stands
              # until the value changes)
              next placed!(o, d.name, v, v) if same?(v, meant.(o, kwargs[other]))
              kwargs.delete(other)
            end
            # (`amp_env(release: 0.5)`: where the code gave it)
            place = d.name if place.is_a?(Integer) && kwargs.key?(d.name)
            if place.is_a?(Integer)
              if args.length > place
                next placed!(o, d.name, v, v) if written_same?(args[place], v) # (unedited: as the code wrote it, 800 not 800.0)
                args[place] = typed(v, args[place], o, d)
                placed!(o, d.name, v, args[place])
              else
                default = d.param_for(o).default
                next if default.nil?
                next placed!(o, d.name, v, v) if left_out?(o, d, v, default)
                args.fill(nil, args.length...place)
                args[place] = typed(v, nil, o, d)
                placed!(o, d.name, v, args[place])
              end
            else
              if kwargs.key?(place)
                next placed!(o, d.name, v, v) if written_same?(kwargs[place], v)
                kwargs[place] = typed(v, kwargs[place], o, d)
                placed!(o, d.name, v, kwargs[place])
              else
                default = d.param_for(o).default
                next placed!(o, d.name, v, v) if left_out?(o, d, v, default)
                kwargs[place] = typed(v, nil, o, d)
                placed!(o, d.name, v, kwargs[place])
              end
            end
            changed = true
          end
          c = c.dup.tap { |d| d.args = args; d.kwargs = kwargs } if changed
          lone_level(o, c)
        end

        # True if a call that doesn't give +o+'s parameter +d+ needn't for it
        # to be +v+: its declared +default+, and what the code made of it
        # (a call's own default can be another: acid_env's attack).
        def left_out?(o, d, v, default)
          !default.nil? && same?(v, MB::Sound::Param.magnitude(default).to_f) && same?(v, o.cell_of(d.name).cell.written)
        end

        # Call +c+ of a node whose audio input is a strip of one wire (a
        # level the code didn't write: FourPole#input_strip!) with the
        # level on its receiver once it isn't 1 (`(saw * 0.5).lp4(900)`).
        def lone_level(o, c)
          src = o.sources[:input] or return c
          st = GraphNode.climb_tee_tree(src)
          return c unless st.is_a?(GraphNode::Strip) && st.lone? && c.receiver.equal?(st.wires[0])
          lv = value_of(st, :"level[0]")
          return c if lv.nil? || same?(lv, 1.0)
          num = lv.is_a?(Float) && lv == lv.round && lv.abs < 1e15 ? lv.round : (@defined ? lv.to_f : MB::M.sigfigs(lv, 6))
          c.dup.tap { |d| d.receiver = PrintedCall.scaled(c.receiver, num, c) }
        end

        # True if written arithmetic +o+ (a map node of an operator or a
        # plain `at`, a strip) has a number this container holds as a cell,
        # through the strips and map nodes it went into (see #value_of).
        def arithmetic_print?(o)
          return false if o.is_a?(GraphNode::MapNode) && !(o.arithmetic? && o.curve == :linear) && o.spelling != :ops
          f = final_of(o)
          f[0].instance_variable_get(:@slot_cells)&.any? { |_, m| m[0].cell&.container.equal?(self) } ||
            (f[0].is_a?(GraphNode::Declared) && f[0].container_path&.to_s&.start_with?("#{@name}/"))
        end

        # The node +o+'s numbers went into (a strip it is a wire of, the map
        # node `x * a + b` composed into) and the parameter mapping there
        # ({ param => [param there, factor] }).
        def final_of(o)
          map = nil
          n = o
          16.times do
            nxt, names = if n.respond_to?(:folded_into) && n.folded_into
                           [n.folded_into, n.folded_names]
                         elsif n.is_a?(GraphNode::MapNode) && n.composed_into
                           [n.composed_into, { amount: [:amount, 1.0], base: [:base, 1.0] }]
                         end
            break unless nxt
            map = map.nil? ? names : map.to_h { |k, (nm, fc)| names.key?(nm) ? [k, [names[nm][0], fc * names[nm][1]]] : [k, [nm, fc]] }
            n = nxt
          end
          [n, map]
        end

        # The number +o+'s parameter +name+ stands for now (the code's
        # number with this container's turns in it), or nil where no cell
        # of this container holds it.
        def value_of(o, name)
          n, map = final_of(o)
          fc = 1.0
          if map
            m = map[name] or return nil
            name, fc = m
          end
          slot = n.instance_variable_get(:@slot_cells)&.[](name)
          if slot
            k, f, exposed, w = slot
            @printed&.in_place&.add(k)
            return nil unless k.cell&.container.equal?(self) || k.cell.nil?
            v = (@defined || k.follow_source) && k.cell ? k.cell.defined : k.latest_value
            return nil unless v.is_a?(Numeric)
            v = f == 1.0 && w == exposed ? v : w + (v - exposed) / f
            return v * fc
          end
          v = print_value(n, name)
          v && v * fc
        end

        # The recorded operator, sum, or plain `at(lo..hi)` +c+ of written
        # arithmetic +o+ with its numbers as they play now: `* a` an amount
        # or a level, `+ b` and `- b` a base or an offset, `at(lo..hi)` its
        # base minus and plus its amount, a wire written without a level
        # with one (`+ lfo * 0.5`) once it isn't 1, and a number the code
        # didn't write (the knob of `env * 1500` alone) added after.
        def print_arithmetic(o, c)
          # (a definition prints exactly, so it reads back as itself; the
          # arithmetic's cells aren't counted placed (#placed!): their
          # numbers go through composed slots, so a cell whose definition
          # moved keeps its knob line too)
          num = ->(v) { v.is_a?(Float) && v == v.round && v.abs < 1e15 ? v.round : (@defined ? v.to_f : MB::M.sigfigs(v, 6)) }
          c = case c.name
              when :at
                b = value_of(o, :base)
                a = value_of(o, :amount)
                return c if b.nil? && a.nil?
                b ||= o.base
                a ||= o.amount
                return c unless b.is_a?(Numeric) && a.is_a?(Numeric)
                r = c.args.first
                return c if r.is_a?(Range) && written_same?(r.begin, b - a) && written_same?(r.end, b + a)
                return c.dup.tap { |d| d.args = [num.(b - a)..num.(b + a)] }
              when :*, :+, :-
                print_operator(o, c, num)
              else
                c
              end
          extra_offset(o, c, num)
        end

        def print_operator(o, c, num)
          r = c.receiver
          if c.args.length == 1 && r.is_a?(GraphNode::Constant) && r.instance_variable_get(:@coerced_number) && o.is_a?(GraphNode::MapNode)
            # (a number on the left, `250 + env * 1500`, `2000 - x`: the receiver)
            v = value_of(o, c.name == :* ? :amount : :base) or return c
            return c if written_same?(r.constant, v)
            return c.dup.tap { |d| d.receiver = GraphNode::Constant.new(num.(v), sample_rate: r.sample_rate) }
          end
          return c unless c.args.length == 1
          arg = c.args[0]
          if arg.is_a?(Numeric)
            v = if o.is_a?(GraphNode::Strip)
                  value_of(o, :offset)
                else
                  value_of(o, c.name == :* ? :amount : :base)
                end
            return c if v.nil?
            v = -v if c.name == :-
            return c if written_same?(arg, v)
            return c.dup.tap { |d| d.args = [num.(v)] }
          end
          return c unless o.is_a?(GraphNode::Strip) && %i[+ -].include?(c.name)

          # (a sum's wires written without a number: their levels, printed
          # once they aren't 1)
          wires = o.wires
          d = c
          ri = wires.index { |w| w.equal?(arg) }
          if ri
            lv = value_of(o, :"level[#{ri}]")
            lv = -lv if lv && c.name == :-
            d = d.dup.tap { |x| x.args = [PrintedCall.scaled(arg, num.(lv), c)] } if lv && !same?(lv, 1.0)
          end
          li = wires.index { |w| w.equal?(r) }
          if li
            lv = value_of(o, :"level[#{li}]")
            d = d.dup.tap { |x| x.receiver = PrintedCall.scaled(r, num.(lv), c) } if lv && !same?(lv, 1.0)
          end
          d
        end

        # A number the container added that the code didn't write (the knob
        # of `env * 1500` alone, a sum of cables' offset), printed after the
        # call once it isn't 0.
        def extra_offset(o, c, num)
          return c unless o.instance_variable_get(:@slot_cells)
          name = o.is_a?(GraphNode::Strip) ? :offset : :base
          return c if o.is_a?(GraphNode::Strip) ? (c.name == :+ && c.args[0].is_a?(Numeric)) : (c.name != :*)
          return c if o.is_a?(GraphNode::Strip) && !o.instance_variable_get(:@slot_cells).key?(:offset)
          return c if o.respond_to?(:folded_into) && o.folded_into
          return c if o.is_a?(GraphNode::Strip) && o.offset_at != o.wires.length
          v = value_of(o, name)
          return c if v.nil? || same?(v, 0.0)
          v.negative? ? PrintedCall.wrap(c, :-, num.(-v)) : PrintedCall.wrap(c, :+, num.(v))
        end

        # A stand-in for printing only (never sampled): a recorded call
        # the code didn't make, `lfo * 0.5` for a wire whose level was
        # turned, `env * 1500 + 300` for a knob the code didn't write.
        class PrintedCall
          # (Recipe.graph_object?: printed as a call)
          def printed_call? = true

          # +node+ * +v+ as a printed operand.
          def self.scaled(node, v, like)
            make(like.dup.tap { |d| d.receiver = node; d.name = :*; d.args = [v]; d.kwargs = {}; d.block = nil })
          end

          # Call +c+ (as written) followed by +op+ +v+.
          def self.wrap(c, op, v)
            inner = make(c)
            c.dup.tap { |d| d.receiver = inner; d.name = op; d.args = [v]; d.kwargs = {}; d.block = nil }
          end

          def self.make(call)
            pc = allocate
            pc.instance_variable_set(:@graph_recipe, GraphNode::Recipe::Record.new(pc, call))
            pc
          end

          def named? = false
        end

        # The value to print for +o+'s parameter +name+ (its cell's, a
        # number), or nil (no cell of this container, or a panel knob,
        # which prints as its param's name).
        def print_value(o, name)
          k = o.cell_of(name) or return nil
          c = k.cell
          return nil unless c&.container.equal?(self) && c.kind != :panel
          @printed&.in_place&.add(k)
          # (a knob following a node prints its definition here and the
          # follow as a `turn` line after the code: #follow_lines)
          return k.latest_value unless @defined || k.follow_source
          c.defined.is_a?(Numeric) ? c.defined : nil
        end

        # For #definition_values: notes that the code now holds the
        # definition +v+ of +o+'s parameter +name+ as +printed+ (a number
        # or unit value; a range's end read back), when it reads back as
        # exactly +v+ (a Decibels or a range's ends may not).
        def placed!(o, name, v, printed)
          return unless @defined
          k = o.cell_of(name) or return
          back = read_back(printed)
          @defined << k if !back.nil? && v.is_a?(Numeric) && back == v.to_f
        rescue StandardError
          nil
        end

        # The number a cell reads from +was+ (a number or unit value the
        # code wrote; octaves for an Interval, whole notes for a
        # Duration), or nil.
        def read_back(was)
          case was
          when MB::Sound::Interval then was.to_octaves.to_f
          when MB::Sound::Decibels then was.to_f
          when MB::Sound::Pitch then was.constant? ? was.frequency.to_f : nil
          when MB::Sound::Sequence::Duration then was.whole_notes.to_f
          when Numeric then was.to_f
          end
        end

        # True if +was+ (a number or unit value the code wrote) holds the
        # number +v+ (a cell's value in its base unit), so it prints as
        # written.
        def written_same?(was, v)
          n = read_back(was)
          !n.nil? && v.is_a?(Numeric) && same?(n, v.to_f)
        end

        # Whole notes +v+ (a tempo-length cell's value) as the length it
        # is (1.n4, 3.n16 printed 1.n8.dotted; Rationals within a
        # millionth, as UI::KnobTurns.value_text reads them).
        def self.length(v)
          MB::Sound::Sequence::Duration.new(Rational(v.to_f).rationalize(Rational(1, 1_000_000)))
        end

        # +v+ printed in the type the code wrote +was+ in (800.hz, 0.5.oct,
        # -6.db; a whole number where the code wrote an Integer, lp4(5000)),
        # else a Float.
        def typed(v, was, o, d)
          case was
          when Integer then v.to_f == v.to_f.round && v.to_f.abs < 1e15 ? v.to_f.round : v.to_f
          when MB::Sound::Interval then v.to_f.oct
          when MB::Sound::Decibels
            db = v.to_f > 0 ? MB::Sound::Decibels.new(20 * Math.log10(v.to_f)) : nil
            # (a definition prints as a gain where its dB don't read back exactly)
            db && (!@defined || db.to_f == v.to_f) ? db : v.to_f
          when MB::Sound::Pitch then v.to_f.hz
          when MB::Sound::Sequence::Duration then Container.length(v)
          else
            if o.is_a?(GraphNode::MapNode) && d.name == :amount && o.curve == :pitch then v.to_f.oct
            else v.to_f
            end
          end
        end
      end
    end
  end
end
