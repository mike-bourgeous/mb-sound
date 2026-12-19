module MB
  module Sound
    class Session
      class Container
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

          writer = GraphNode::Recipe::RubyWriter.new(root, inputs: inputs, knob_nodes: knob_nodes, values: method(:print_values))
          body = writer.to_s.lines(chomp: true).drop_while { |l| l.start_with?('# inputs:') }
          lines = panel.map { |k| "#{leaf.(k)} = #{param_text(k, leaf.(k))}" } + body
          wires = knobs.reject { |k| panel.include?(k) }.flat_map { |k| k.cables.map { |cb| wire_text(k, cb) } }
          ["track #{@name.inspect} do |#{src ? 'midi' : 'clip'}|",
           *lines.map { |l| "  #{l}" }, 'end', *wires].join("\n")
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
          wires = list.flat_map { |e| e.knob.cables.map { |cb| wire_text(e.knob, cb) } }
          [*turns, *wires].join("\n")
        end

        private

        # A console player's code (`bg :pad, ...`): its graph with every
        # cell's value in place, and its live cables as the `wire` lines
        # that make them.  Statements before the graph's last expression
        # (its local variables) come first, as the console takes them.
        def player_ruby(root)
          writer = GraphNode::Recipe::RubyWriter.new(root, values: method(:print_values))
          body = writer.to_s.lines(chomp: true)
          # (the last expression starts on the last line at the left edge
          # that doesn't close a block)
          start = body.rindex { |l| l.match?(/\A[^\s#})\]]/) && !l.start_with?('end') } || 0
          body[start] = "bg #{@name.inspect}, #{body[start]}"
          wires = knobs.flat_map { |k| k.cables.map { |cb| wire_text(k, cb) } }
          [*body, *wires].join("\n")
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
        def param_text(k, leaf)
          p = k.spec.param
          v = k.latest_value
          # (a stepped param, an Integer range like sync's (0..1), prints
          # its value as an Integer too: (0..1).at(1))
          r = p.range
          v = v.round if v.is_a?(Float) && v == v.round && r.is_a?(Range) && [r.begin, r.end].compact.all?(Integer)
          decl = p.with(name: leaf.to_sym, default: p.typed(v))
          text = decl.to_ruby.sub(/\Aparam /, 'param(') + ')'
          k.cables.reduce(text) { |t, cb| "#{source_text(cb)}.around(#{t}, #{amount_text(cb)})" }
        end

        # A live cable on an inner cell as the `wire` line that makes it.
        def wire_text(k, cb)
          "wire #{k.name.inspect}, #{source_text(cb)}, #{amount_text(cb)}"
        end

        def source_text(cb)
          GraphNode::Recipe::RubyWriter.new(GraphNode.climb_tee_tree(cb.source)).to_s.lines(chomp: true).drop_while { |l| l.start_with?('#') }.join(' ')
        end

        def amount_text(cb)
          v = cb.amount_value
          n = MB::Sound::RubyValue.number(v)
          case cb.curve
          when :pitch then "#{n}.oct"
          when :db then "#{n}.db"
          else n
          end
        end

        # The recorded call +c+ of +o+ with this container's cells' values
        # in place (see #to_ruby): each declared parameter whose cell this
        # container made, where the call takes it.
        def print_values(o, c)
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
              return c.dup.tap { |d| d.args = [lo.hz..hi.hz] }
            end
            return c
          end
          o.declared.each_value do |d|
            next if d.option?
            v = print_value(o, d.name) or next
            place = d.place
            if place.is_a?(Integer)
              if args.length > place
                next if written_same?(args[place], v) # (unedited: as the code wrote it, 800 not 800.0)
                args[place] = typed(v, args[place], o, d)
              else
                default = d.param_for(o).default
                next if default.nil? || same?(v, MB::Sound::Param.magnitude(default).to_f)
                args.fill(nil, args.length...place)
                args[place] = typed(v, nil, o, d)
              end
            else
              if kwargs.key?(place)
                next if written_same?(kwargs[place], v)
                kwargs[place] = typed(v, kwargs[place], o, d)
              else
                default = d.param_for(o).default
                next if !default.nil? && same?(v, MB::Sound::Param.magnitude(default).to_f)
                kwargs[place] = typed(v, nil, o, d)
              end
            end
            changed = true
          end
          changed ? c.dup.tap { |d| d.args = args; d.kwargs = kwargs } : c
        end

        # The value to print for +o+'s parameter +name+ (its cell's, a
        # number), or nil (no cell of this container, or a panel knob,
        # which prints as its param's name).
        def print_value(o, name)
          k = o.cell_of(name) or return nil
          c = k.cell
          return nil unless c&.container.equal?(self) && c.kind != :panel
          k.latest_value
        end

        # True if +was+ (a number or unit value the code wrote) holds the
        # number +v+ (a cell's value in its base unit), so it prints as
        # written.
        def written_same?(was, v)
          n = case was
              when MB::Sound::Interval then was.to_octaves.to_f
              when MB::Sound::Decibels then was.to_f
              when MB::Sound::Pitch then was.constant? ? was.frequency.to_f : nil
              when Numeric then was.to_f
              end
          !n.nil? && v.is_a?(Numeric) && same?(n, v.to_f)
        end

        # +v+ printed in the type the code wrote +was+ in (800.hz, 0.5.oct,
        # -6.db; a whole number where the code wrote an Integer, lp4(5000)),
        # else a Float.
        def typed(v, was, o, d)
          case was
          when Integer then v.to_f == v.to_f.round && v.to_f.abs < 1e15 ? v.to_f.round : v.to_f
          when MB::Sound::Interval then v.to_f.oct
          when MB::Sound::Decibels then v.to_f > 0 ? MB::Sound::Decibels.new(20 * Math.log10(v.to_f)) : v.to_f
          when MB::Sound::Pitch then v.to_f.hz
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
