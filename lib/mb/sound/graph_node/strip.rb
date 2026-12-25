module MB
  module Sound
    module GraphNode
      # A mixer strip (live knobs M3b; plan.md section 1, the maintainer's
      # answers 5 and K11): a sum whose every wire has its own level, plus
      # an offset, so each level is a parameter.  Sums of signals made
      # where operands are knobs (a designed or inner track, a console
      # line: MapNode.operands_here?) build one:
      #
      #     (v.hz.saw + v.hz.transpose(7).square * 0.4).lp4(900)
      #     # one strip into lp4's input: :"lead/lp4/input/saw.level" at 1,
      #     # :"lead/lp4/input/square.level" at 0.4
      #
      #     v.hz.saw.lp4(env * 1500 + lfo * 200 + 400)
      #     # one strip into the cutoff: its offset the knob (400), each
      #     # wire's level a cable's amount (env 1500, lfo 200)
      #
      # It computes what the Mixer it replaces computes, in the same float
      # steps (a level of 1 skips its multiply while it is a number; a
      # level that is a cell multiplies by the cell, 1.0 exactly), with
      # the offset added where the code wrote it: `x * a + y * c + b` adds
      # b last, `b + x * a + y * c` after the first wire, as the nested
      # Mixers did.  A Mixer is still what sums elsewhere.
      #
      # Plans describe it with the Mixer's ops (a fill, then a multiply and
      # an add per wire), levels and the offset read as parameters; a
      # dedicated C op is the Linux pass, and these steps are its contract
      # (#plan_describe and #combine mirror them):
      #
      # - every level a number and the offset a number added first: the
      #   Mixer's own steps (Kernels.mix);
      # - else `out = 0` (complex if a wire is), then for each wire in
      #   order the offset where it sits (before wire offset_at), and
      #   `out += level * wire` (a level that is the number 1 adds the wire
      #   alone; a cell multiplies, 1.0 exactly), the offset last if it
      #   sits after every wire;
      # - a lone wire (FourPole#input_strip!): `out = level * wire`, no
      #   fill;
      # - ending as the Mixer's (a ringing sum lasts until every wire that
      #   can end has; levels and the offset are steady).
      class Strip < Mixer
        include Declared

        # Makes a strip from +wires+ ([[node, level], ...]: a level is a
        # number or a node), with +offset+ (a number, nil for none) added
        # before wire +offset_at+ (0 first, wires.length last).  +branches+
        # ({ node => sampler branch }) hands over branches another node
        # read already (see #folded_from).
        def initialize(wires, offset: nil, offset_at: nil, sample_rate:, stop_early: nil, branches: {}, lone: false)
          super([], sample_rate: sample_rate, stop_early: stop_early)
          # (one wire standing where the code wrote no sum: no fill of 0
          # first, so the wire's samples pass exactly, -0.0 too)
          @lone = lone
          @levels = []
          @offset_value = nil
          @offset_at = nil
          @has_offset = false
          @handed = false
          @declared = nil
          @declared_n = nil
          @declared_offset = nil
          @folded_into = nil
          @folded_names = nil
          @twins = nil
          @slot_cells = nil # (Session::Container#attach_slot)
          @declared_cells = nil
          @container_path = nil
          wires.each { |node, level| wire!(node, level, branch: branches[node]) }
          offset!(offset, at: offset_at) unless offset.nil?
        end

        # Adds +node+ as a wire at +level+ (a number or a node).  Returns
        # the wire's index.  Raises for a node already wired (a Mixer sums
        # their gains, which a strip doesn't: the caller builds a Mixer).
        def wire!(node, level, branch: nil)
          raise ArgumentError, 'a strip wires each node once' if @orig_to_samp.include?(node)

          check_rate(node)
          samp = branch || node.get_sampler
          @orig_to_samp[node] = samp
          lv = level.is_a?(Numeric) ? level.to_f : level.get_sampler
          @gains[samp] = level.is_a?(Numeric) ? lv : 1.0
          @levels << lv
          @live = nil
          @levels.length - 1
        end

        # Sets the offset (a number or a node) added before wire +at+ (the
        # end when nil).
        def offset!(value, at: nil)
          @offset_at = at || @levels.length
          if value.is_a?(Numeric) && @offset_at == 0
            @constant = value.to_f
            @offset_value = nil
          else
            @offset_value = value.is_a?(Numeric) ? value.to_f : value.get_sampler
            @constant = 0
          end
          @has_offset = true
          self
        end

        # A parameter by Symbol (Declared: strip[:offset], strip[:"level[0]"]),
        # else a summand's gain as on a Mixer.
        def [](key)
          key.is_a?(Symbol) ? super : Mixer.instance_method(:[]).bind_call(self, key)
        end

        # True if the code wrote an offset (`+ 400`).
        def offset? = !!@has_offset

        # The offset: a number, a sampler branch, or nil.
        def offset
          return nil unless @has_offset
          @offset_value.nil? ? @constant : @offset_value
        end

        # Where the offset is added (before wire n), or nil.
        attr_reader :offset_at

        # `strip + c` as a new strip with offset +c+ added last (see
        # MapNode.operator): the wires' branches move to it.
        def self.with_offset(strip, c)
          w, b = strip.handed_over
          s = new(w, offset: c, offset_at: w.length, sample_rate: strip.sample_rate, branches: b)
          names = { offset: [:offset, 1.0] }
          w.length.times { |i|
            n = level_name(i)
            names[n] = [n, 1.0]
          }
          strip.folded_into = s
          Strip.twin_levels(strip, s, w.length)
          strip.folded_names = names
          s
        end

        # The wires' levels in order (numbers or sampler branches).
        def levels = @levels.dup

        # The wires' original nodes in order.
        def wires = @orig_to_samp.keys

        # Hands this strip's wires and offset to a new strip (`(a + b) + c`
        # as one strip: see MapNode.sum): the new one reads the branches
        # this one read, so no branch is left unread; this one takes new
        # branches if it is sampled after all.  A strip something reads
        # already (or that handed its branches on before) hands over new
        # branches of its wires and keeps its own, so `(a + b) + c` is one
        # strip whether or not `a + b` was read first: the graph doesn't
        # depend on the order the code ran (K40, knobs fixes 3: a script
        # folding `mix + 1` before reading `mix`, its printed code reading
        # it first, built two graphs).
        def handed_over
          w = wires.zip(@levels).map { |n, l| [n, l.is_a?(Numeric) ? l : GraphNode.climb_tee_tree(l)] }
          if @handed || !instance_variable_get(:@internal_tee).nil?
            return [w, @orig_to_samp.keys.each_with_object({}.compare_by_identity) { |n, h| h[n] = n.get_sampler }]
          end

          @handed = true
          [w, @orig_to_samp.dup]
        end

        # True if nothing reads this strip yet (it can grow in place of a
        # new node: see MapNode.sum).
        def unread? = instance_variable_get(:@internal_tee).nil? && !@handed

        # The strip this one's wires went to (see #handed_over), and how
        # its parameter names map there ({ :"level[0]" => :"level[0]",
        # offset: :offset }), for printing the code's numbers.
        attr_accessor :folded_into, :folded_names

        # The level of another strip this one's +name+ (:"level[0]") is the
        # same written number as (a strip folded into another, both in the
        # graph: `mix + 1` after `mix` was read, or `mix` read after `mix +
        # 1`): [strip, name], or nil.  A container gives both one cell
        # (Session::Container#adopt_affine), so a turn moves both sums and
        # the printed code, which writes the number once, says what plays
        # (review 2 of K40, finding 14).
        def twin_of(name) = @twins&.[](name)

        # Notes levels 0...+count+ of strips +a+ and +b+ as twins (see
        # #twin_of).
        def self.twin_levels(a, b, count)
          count.times do |i|
            n = level_name(i)
            a.twin!(n, b, n)
            b.twin!(n, a, n)
          end
        end

        def twin!(name, strip, other)
          (@twins ||= {})[name] = [strip, other]
        end

        # The names and declarations of wires' levels by number, filled as
        # asked for: every strip has them, and a sum of twelve wires makes
        # eleven strips on the way.
        LEVEL_NAMES = []
        LEVEL_DECLARATIONS = []
        private_constant :LEVEL_NAMES, :LEVEL_DECLARATIONS

        # The parameter that is wire +i+'s level (:"level[0]").
        def self.level_name(i) = LEVEL_NAMES[i] ||= :"level[#{i}]"

        # The Declaration of wire +i+'s level.
        def self.level_declaration(i)
          LEVEL_DECLARATIONS[i] ||= Declared::Declaration.new(
            name: level_name(i), declaration: ->(node) { l = node.levels[i]; l = l.is_a?(Numeric) ? l : 1.0; ([l.abs * 2, 2.0].max * (l < 0 ? -1 : 0)..[l.abs * 2, 2.0].max).at(l) },
            kind: :param, tier: :live, role: :level, off: 0.0, place: level_name(i), description: "Wire #{i + 1}'s level",
            reader: -> { @levels[i] }, writer: ->(node) { set_level_node(i, node) }
          )
        end

        # Declared parameters, one per wire plus the offset (see
        # GraphNode::Declared): a container makes each a cell where the
        # strip feeds an audio input or a parameter.
        def declared
          n = @levels.length
          return @declared if @declared && @declared_n == n && @declared_offset == @has_offset
          @declared_n = n
          @declared_offset = @has_offset
          h = {}
          if @has_offset
            h[:offset] = Declared::Declaration.new(
              name: :offset, declaration: ->(node) { MB::Sound::Param.fit_range(MB::Sound::Param.guess_range(node.offset.is_a?(Numeric) ? node.offset : 0.0), node.offset.is_a?(Numeric) ? node.offset : 0.0) },
              kind: :param, tier: :live, role: :mod, off: nil, place: :offset, description: 'The value the wires move around',
              reader: -> { offset }, writer: ->(node) { set_offset_node(node) }
            )
          end
          n.times { |i| h[Strip.level_name(i)] = Strip.level_declaration(i) }
          @declared = h
        end

        # The offset as a node (a cell, or a derived slot: Container).
        def set_offset_node(node)
          raise ArgumentError, 'this strip has no offset' unless @has_offset
          @offset_value = node.respond_to?(:sample) ? node : node.to_f
          @constant = 0 if node.respond_to?(:sample)
          @offset_at = 0 if @offset_at.nil?
          @live = nil
          Plan.changed(self, structure: true)
        end
        private :set_offset_node

        # Wire +i+'s level as a node (a cell, or a derived slot).
        def set_level_node(i, node)
          samp = @gains.keys[i]
          @levels[i] = node
          @gains[samp] = node.respond_to?(:sample) ? 1.0 : node.to_f
          @live = nil
          Plan.changed(self, structure: true)
        end
        private :set_level_node

        # True when every level is a number and the offset is a number
        # added first: the Mixer's own paths (and its C kernel) compute
        # it.
        def plain?
          !@lone && @levels.all?(Numeric) && (@offset_value.nil? || !@has_offset) && (!@has_offset || @offset_at == 0)
        end

        # True for a strip of one wire where the code wrote no sum (see
        # FourPole#input_strip!).
        def lone? = @lone

        def sources
          s = super
          @levels.each_with_index { |l, i| s[Traversable.port(:level, i + 1)] = l if l.respond_to?(:sample) }
          s[:offset] = @offset_value if @offset_value.respond_to?(:sample)
          s
        end

        def sample(count)
          resample_handed if @handed
          return super if plain?

          gains = live_gains
          return nil if @ended && gains.each_key.all? { |s| steady?(s) }

          keys = @gains.keys
          lv = @levels.map { |l| l.is_a?(Numeric) ? l : read(l, count) }
          return nil if lv.any?(&:nil?)
          off = @has_offset ? (@offset_value.nil? ? @constant : (@offset_value.is_a?(Numeric) ? @offset_value : read(@offset_value, count))) : nil
          return nil if @has_offset && off.nil?

          sampled = arithmetic_inputs(count, gains)
          tagged = sampled.each_with_index.map { |(v, _), i| [v, keys.index(gains.keys[i])] }
          if !@stop_early && ending?(count, sampled)
            longest = 0
            others = false
            gk = gains.keys
            sampled.each_with_index do |(v, _), idx|
              unless steady?(gk[idx])
                others = true
                longest = v.length if v && v.length > longest
              end
              next unless v.nil? || v.length < count
              (@ended ||= {}.compare_by_identity)[gk[idx]] = true
            end
            @live = nil
            Plan.changed(self, structure: :ended)
            return nil if others && longest == 0

            out = combine(count, tagged, gains, lv, off, stop_early: false)
            return others && out && out.length > longest ? out[0...longest] : out
          end
          combine(count, tagged, gains, lv, off, stop_early: @stop_early)
        end

        # Plan layer: the Mixer's ops in its order (see the class
        # description): the offset where the code wrote it (a fill when it
        # comes first), then each wire times its level (skipped for a level
        # that is the number 1), added in order.
        def plan_describe(p)
          return super if plain?

          keys = @gains.keys
          if @lone
            m = keys[0]
            l = @levels[0]
            return l.is_a?(Numeric) ? (l == 1 ? p[m] : p[m] * l) : p[m] * plan_value(p, l)
          end
          complex = plan_complex_buffer?
          at = @has_offset ? (@offset_at || 0) : nil
          acc = if at == 0 && @offset_value.nil?
                  p.const(@constant, complex: complex)
                else
                  p.const(0.0, complex: complex)
                end
          added = at.nil? || (at == 0 && @offset_value.nil?)
          live_gains.each_key do |m|
            i = keys.index(m)
            if !added && i >= at
              acc += plan_value(p, @offset_value)
              added = true
            end
            l = @levels[i]
            acc += if l.is_a?(Numeric)
                     l == 1 ? p[m] : p[m] * l
                   else
                     p[m] * plan_value(p, l)
                   end
          end
          acc += plan_value(p, @offset_value) unless added
          acc
        end

        def plan_inputs
          [*live_gains.keys, *@levels.select { |l| l.respond_to?(:sample) }, *([@offset_value] if @offset_value.respond_to?(:sample))]
        end

        def plan_unsupported_reason
          return 'every summand has ended' if @ended && live_gains.each_key.all? { |x| steady?(x) }
          return "a #{@buf.class} buffer" unless @buf.is_a?(Numo::SFloat) || @buf.is_a?(Numo::SComplex)

          nil
        end

        def to_s
          "#{super} (a strip)"
        end

        private

        # A node's real buffer of +count+ samples, or nil if it ended.
        def read(node, count)
          d = node.sample(count)
          return nil if d.nil? || d.empty?
          d = d.real if d.is_a?(Numo::SComplex) || d.is_a?(Numo::DComplex)
          d.length > count ? d[0...count] : d
        end

        def plan_value(p, v)
          return p.const(v.to_f) if v.is_a?(Numeric)
          x = p[v]
          x.complex? ? x.real : x
        end

        # The sum of +tagged+ ([buffer, wire index]) with levels +lv+ and
        # offset +off+ (numbers or buffers), in the Mixer's float steps.
        def combine(count, tagged, gains, lv, off, stop_early:)
          at = @has_offset ? (@offset_at || 0) : nil
          arithmetic_combine(count, tagged, sources: gains, pad: 0, fill: 0, stop_early: stop_early) do |retbuf, inputs|
            added = at.nil?
            add_offset = lambda {
              if off.is_a?(Numeric)
                retbuf.inplace + off
              else
                retbuf.inplace + off[0...retbuf.length]
              end
              added = true
            }
            add_offset.() if at == 0
            if @lone && inputs.length == 1
              v, i = inputs[0]
              g = lv[i]
              if g.is_a?(Numeric)
                g == 1 ? (retbuf[true] = v) : (BufferHelper.fill(retbuf, g).inplace * v)
              else
                retbuf[true] = g[0...v.length]
                retbuf.inplace * v
              end
              inputs = []
            end
            inputs.each do |v, i|
              add_offset.() if !added && i >= at
              tmp = @tmpbuf[0...v.length]
              g = lv[i]
              if g.is_a?(Numeric)
                BufferHelper.fill(tmp, g).inplace * v
              else
                tmp[true] = g[0...v.length]
                tmp.inplace * v
              end
              retbuf.inplace + tmp
            end
            add_offset.() unless added
          end
        end

        # A strip that handed its wires over (#handed_over) takes new
        # branches as soon as something reads it, while the graph builds:
        # taken at its first sample instead, after a fold's strip had read
        # its share of the wires' first block, they started a block late
        # (K40, knobs fixes 3: a script's `mix + 1` before `mix` was read;
        # strip_spec "folds a strip whether or not something read it first").
        def get_sampler
          resample_handed if @handed
          super
        end
        public :get_sampler

        # A strip that handed its wires over (#handed_over) and is read
        # anyway reads new branches.
        def resample_handed
          @handed = false
          old = @orig_to_samp.dup
          @orig_to_samp = {}
          gains = @gains.values
          @gains = {}
          old.each_with_index do |(n, _), i|
            s = n.get_sampler
            @orig_to_samp[n] = s
            @gains[s] = gains[i]
          end
          @live = nil
        end
      end
    end
  end
end
