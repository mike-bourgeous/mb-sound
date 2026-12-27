module MB
  module Sound
    module GraphNode
      # A cable as a node (live knobs M1a; plan.md §1, "the map node"): a
      # source (an LFO, an envelope, key tracking) moves a value around its
      # base by an amount, along a curve the units pick.  Made by
      # GraphNode#around and by #at with a Range of frequencies:
      #
      #     lfo.around(800.hz, 1.oct)        # 400..1600 Hz, even in pitch
      #     lfo.at(400.hz..1600.hz)          # the same node, written by its ends
      #     env.around(cutoff, 2)            # cutoff × 2 ** (env × 2) (a plain amount: linear)
      #     env.around(cutoff, 2.oct)        # the same in octaves
      #     lfo.around(-6.db, 3.db)          # a gain moved ±3 dB
      #     lfo.around(0.5, 0.2)             # 0.3..0.7, linear
      #
      # The units pick the curve (the maintainer, 2026-12-19): an amount in
      # octaves (an Interval) moves in pitch, `base * 2 ** (source *
      # octaves)`; an amount in dB moves in dB, `base * 10 ** (source * dB /
      # 20)`; a plain or Hz amount moves linearly, `base + source * amount`.
      # +curve:+ overrides (:linear, :pitch, :db).
      #
      # A Curve as +curve:+ bends the source before the amount (the units still
      # pick how it moves): `v.keytrack.around(800.hz, 1.oct, curve:
      # Curve[-2 => -1, 0 => 0, 2 => 0.5])` is key scaling with a bend at C4.
      # It is read exactly, as #aease does, with a drawn curve's x as typed
      # (`Curve[C2 => -1, C4 => 0, C6 => 0.5]` over notes) and a named one over
      # 0..1.
      #
      # The base and the amount are declared parameters (GraphNode::Declared),
      # so in a container each is a cell: the base is the parameter's knob
      # (a knob reader passed in is that knob), the amount is the cable's
      # amount (:"lead/cutoff/env.amount").  A base that is another map node
      # nests: the inner one's base is the knob, and each map node is one
      # cable on it.
      #
      # Plans describe it with the arithmetic ops it computes (a Mul, the
      # fast 2^x of Op::Pow, a Mul or an Add), in the same float steps as
      # #sample, so it fuses with no op of its own (a dedicated C op is
      # Linux's later pass: the contract is these steps).
      class MapNode
        include GraphNode
        include SampleRateHelper
        node_traits memory: :none, slept: :slept

        # The curves (see the class description).
        CURVES = [:linear, :pitch, :db].freeze

        # Curve aliases accepted by +curve:+.
        CURVE_ALIASES = { exp: :pitch, oct: :pitch, octaves: :pitch, lin: :linear, decibels: :db }.freeze

        # log2(10) / 20: dB to octaves of gain (10 ** (x / 20) is 2 ** (x * DB_OCTAVES)).
        DB_OCTAVES = Math.log2(10) / 20

        # :linear, :pitch, or :db.
        attr_reader :curve

        # The Curve that bends the source, or nil.
        attr_reader :shape

        # How the code wrote it: :around, :at (by its ends; printed back
        # as `at(lo..hi)`), or :ops (an operator with a number, `env * 1500
        # + 250`, inside a designed sound: live knobs M3).
        attr_reader :spelling

        # The source (a sampler branch).  A map node whose branch went to
        # the operator composed from it (`x * a` then `+ b`: one map node,
        # see .operator) takes a new branch if it is used after all.
        def source
          @source ||= @source_node.get_sampler
        end

        # What the amount multiplies: the source, or the source through #shape
        # (an exact CurveShaper of this node's own, which #sources leaves out:
        # it is part of the cable).
        def moving
          return source if @shape.nil?
          return @bent if @bend.equal?(source)
          @bend = source
          @bent = CurveShaper.new(source, curve: @shape, antialias: false, branch: source, reading: @reading, points: turning_points).get_sampler
        end
        private :moving

        # (NodeTraits: a voice that slept)
        def slept(frames)
          GraphNode.climb_tee_tree(@bent).slept(frames) if @bent && @handles
        end

        # The points of #shape (Curve::Handles), or nil.
        def curve_handles = (@handles unless @shared)

        # What a shaper of #shape needs to follow its points (CurveShaper).
        def turning_points
          @handles ? [[@handles, true], ->(c) { MB::Sound::Curve::Reading.signal(c, @source_node, call: :around, at: :curve) }] : false
        end
        private :turning_points

        # Call +c+ (`around(..., curve: Curve[...])`) with its points as
        # +values+ have them.
        def print_setting_call(c, values)
          return nil unless curve_handles && c.kwargs[:curve].is_a?(MB::Sound::Curve)
          c.dup.tap { |d| d.kwargs = c.kwargs.merge(curve: @handles.printed(values, :curve)) }
        end

        # What #shape makes of source value +x+.
        def bend(x)
          return x if @shape.nil?
          return CurveShaper.new(@source_node, curve: @handles.curve, antialias: false, branch: 0.constant, points: false).plain(Numo::DFloat[x.to_f])[0] if @handles && @handles.turns > 0
          @bender ||= CurveShaper.new(@source_node, curve: @shape, antialias: false, branch: 0.constant, reading: @reading, points: false)
          @bender.plain(Numo::DFloat[x.to_f])[0]
        end

        # The range this node moves in, from what the block says of its source's
        # (nil: unknown), or nil where it isn't a plain number times that.
        def linear_range
          return nil unless @curve == :linear && @shape.nil? && @base.is_a?(Numeric) && @amount.is_a?(Numeric)
          r = yield(@source_node) or return nil
          a, b = [@base + @amount * r.begin, @base + @amount * r.end].minmax
          a..b
        end

        # True for a map node a container built as a slot between a cell and
        # the number it stands for (Container#slot_node): never adopted.
        def derived? = @spelling == :derived

        # True for the map node of written arithmetic (a plain `at(lo..hi)`
        # or an operator with a number, live knobs M3), whose numbers are
        # cells only where they drive a declared parameter (a cable on its
        # knob): arithmetic elsewhere (an output level, an AM depth) keeps
        # its numbers, so a designed sound's listing isn't flooded.
        def arithmetic? = @arithmetic

        # Creates a map node moving +base+ by +source+ times +amount+ (see
        # the class description).  +base+ and +amount+ are numbers, unit
        # values, or nodes.
        def initialize(source, base:, amount:, curve: nil, spelling: :around, arithmetic: false, branch: nil)
          raise ArgumentError, 'around needs a graph node to move the value (an LFO, an envelope, a key source)' unless source.respond_to?(:sample)

          if curve.is_a?(MB::Sound::Curve)
            if curve.unit
              raise ArgumentError, "around's curve says how much of the amount, in plain numbers; this one has its own #{MB::Sound::Curve::Points::UNITS[curve.unit]}: " \
                                   "source.ease(#{curve.inspect}) goes there by itself"
            end
            @shape = curve
            @reading = MB::Sound::Curve::Reading.signal(curve, source, call: :around, at: :curve)
            @handles, @shared = MB::Sound::Curve::Handles.for(curve) if curve.points
            curve = nil
          else
            @shape = nil
            @handles = @shared = nil
            @reading = nil
          end
          @bender = nil # (#bend)
          @bend = @bent = nil # (the source branch that is bent, and what comes of it)
          @curve = MapNode.curve_of(amount, curve)
          @spelling = spelling
          @arithmetic = arithmetic
          @source_node = source
          @source = branch || source.get_sampler
          @sample_rate = @source.sample_rate.to_f
          @base = MapNode.operand(base, 'base', pitch: true)
          @amount = MapNode.operand(amount, 'amount')
          [@base, @amount].each { |v| check_rate(v) if v.respond_to?(:sample) }
          @copier = FrozenCopy.new
          @two = nil
          @fills = nil
          @complex = false
          @composed_into = nil
          @octave_range = nil
          @octaves_read = nil
          @folded_into = nil
          @folded_names = nil
          @slot_cells = nil # (Session::Container#attach_slot)
          @declared_cells = nil
          @container_path = nil
          @live_cable = nil
          @node_type_name = 'around'
        end

        # The live cable (Knob::MemberCable) that made this map node for one
        # lane, or nil for one written in code.
        attr_accessor :live_cable

        # The curve for +amount+ (see the class description) and an explicit
        # +curve+ (nil to let the units pick).
        def self.curve_of(amount, curve = nil)
          if curve
            c = CURVE_ALIASES.fetch(curve, curve)
            unless CURVES.include?(c)
              bend = curve.is_a?(MB::Sound::Curve) ? curve : (curve.is_a?(Symbol) && (MB::Sound::Curve[curve] rescue nil))
              raise ArgumentError, "Unknown curve #{curve.inspect} (#{CURVES.map(&:inspect).join(', ')})#{"; to bend the source itself: source.aease(#{bend.to_ruby || 'curve'})" if bend}"
            end
            return c
          end
          case amount
          when Interval then :pitch
          when Decibels then :db
          else
            UNIT_CURVES.fetch(unit_of(amount), :linear)
          end
        end

        # Curves picked by a node amount's unit (a knob's or Constant's:
        # a plain param declared with `unit: "oct"`).
        UNIT_CURVES = { 'oct' => :pitch, 'octaves' => :pitch, 'dB' => :db, 'db' => :db }.freeze

        # The unit text of +node+ (a knob, its reader, or a Constant,
        # through Tees), or nil.
        def self.unit_of(node)
          return nil unless node.respond_to?(:sample)
          n = GraphNode.climb_tee_tree(node)
          case n
          when Knob then n.spec.unit
          when Knob::Reader then n.knob.spec.unit
          when Constant then n.unit
          end
        end

        # +value+ as a map node's number or sampler branch: Intervals in
        # octaves, Decibels in dB, Pitches in Hz (with +pitch+ for a base).
        def self.operand(value, what, pitch: false)
          case value
          when Interval then return value.to_octaves.to_f
          when Decibels then return value.db_value
          when Numeric then return value.to_f
          end
          if value.is_a?(MB::Sound::Pitch) && !value.is_a?(MB::Sound::Tone)
            return value.constant? ? value.frequency.to_f : value.freq.get_sampler
          end
          raise ArgumentError, "around's #{what} must be a number, a unit value, or a graph node (got #{value.inspect})" unless value.respond_to?(:sample) && !value.is_a?(Array)

          value.get_sampler
        end

        # A linear MapNode for +source+.at(+lo+..+hi+) with plain numbers
        # (live knobs M3; the maintainer's answer, 2026-12-19): the base is
        # the range's center, the amount half its span, so `lfo.at(400..2000)`
        # is a cable around a knob at 1200 by 800, the same samples as
        # `lfo * 800 + 1200` (the same float steps), printed back as written.
        def self.at_numbers(source, lo, hi, branch: nil)
          half = (hi - lo) / 2.0
          mid = (lo + hi) / 2.0
          new(source, base: mid, amount: half, curve: :linear, spelling: :at, arithmetic: true, branch: branch)
        end

        # Marks this node's output as octaves (`node.at(0.oct..6.oct)`; see
        # Tone#octave_range?).  Returns self.
        def in_octaves
          @octave_range = true
          self
        end

        # (octave_range?, octaves_read!, and the check in #get_sampler)
        include OctaveRange

        # True while a track's sound builds (a container is current: its
        # inner numbers are cells once it is designed, and a `with` reaches
        # them either way) and at the console (live mode: `bg :wah, 220.hz.saw.lp4(lfo * 1500 + 250)`
        # builds its graph before `bg` names it; the maintainer's K10,
        # 2026-12-19): there an operator with a number makes a map node
        # (.operator) and a sum of signals a Strip (.sum), so their
        # operands turn once a container adopts them (live knobs M3, M3b).
        # Elsewhere arithmetic builds today's Multiplier and Mixer (song
        # scripts, the golden set's songs, specs); both compute the same
        # samples.
        def self.operands_here?
          return false if Thread.current[:mb_sound_plain_operands]
          return true if MB::Sound.live? || Thread.current[:mb_sound_knob_operands]
          # (any track's build: a container is current; its cells come where
          # it is inner or a `with` writes them, but the shapes are the same
          # either way, so a `with` reaches a level an undesigned track has)
          defined?(MB::Sound::Session::Container) && !MB::Sound::Session::Container.current.nil?
        end

        # Runs the block with operators building today's Multiplier and
        # Mixer even at the console (library code whose graphs must stay
        # as they were: a spec's reference render).
        def self.plain_operands
          Internal.with_local(:mb_sound_plain_operands, true) { yield }
        end

        # Runs the block with operators building map nodes and strips as at
        # the console (a spec's sweep of the node types).
        def self.knob_operands
          Internal.with_local(:mb_sound_knob_operands, true) { yield }
        end

        # True for a plain real number an operator may hold as a cell
        # (not Complex, not a unit value with its own meaning).
        def self.plain_number?(x)
          (x.is_a?(Float) || x.is_a?(Integer) || x.is_a?(Rational)) && x.real? && x.finite?
        end

        # The map node for +node+ +op+ (:*, :+, :-) +number+ while a designed
        # sound builds (see .operands_here?), or nil for today's arithmetic.
        # `x * a` is `x.around(0, a)` and `x + b` is `x.around(b, 1)`
        # (linear), and `x * a + b` composes into one node, `x.around(b,
        # a)`: the same float steps as the Multiplier and Mixer they replace
        # (s × a, then + b), so a designed sound plays as before.  Pitches
        # (frequency arithmetic warnings) and bundles keep their own rules.
        def self.operator(node, op, number)
          return nil unless plain_number?(number) && operands_here?
          return nil if node.is_a?(MB::Sound::Pitch) && !node.is_a?(MB::Sound::Tone)
          return nil if node.is_a?(GraphNode::Channels) || !node.respond_to?(:get_sampler)

          c = number.to_f
          case op
          when :*
            # (on arithmetic too: `(env * 1500 + 250) * 2` scales what it
            # reads, the Multiplier's one multiply; the container composes
            # the chain into one knob and a cable per source, live knobs M3b)
            new(node, base: 0.0, amount: c, curve: :linear, spelling: :ops, arithmetic: true)
          when :+, :-
            c = -c if op == :-
            if node.is_a?(MapNode) && node.composable?
              node.composed(c)
            elsif node.is_a?(Strip) && !node.lone? && !node.offset?
              Strip.with_offset(node, c)
            else
              new(node, base: c, amount: 1.0, curve: :linear, spelling: :ops, arithmetic: true)
            end
          end
        end

        # The Strip for +left+ +op+ (:+ or :-) +right+, two signals, while
        # operands are knobs (see .operands_here?), or nil for today's
        # Mixer.  The left side's wires join the strip when nothing reads
        # it yet (a strip, `x * a`, `x * a + b`: their numbers become the
        # strip's levels and offset), and so does a right side `y * c`; any
        # other side is one wire at level 1 (or -1 subtracted).  The sum is
        # the Mixer's, in its float steps (see Strip).
        def self.sum(left, op, right)
          return nil unless operands_here?
          return nil unless left.respond_to?(:get_sampler) && right.respond_to?(:get_sampler)
          return nil if [left, right].any? { |n| n.is_a?(GraphNode::Channels) || (n.is_a?(MB::Sound::Pitch) && !n.is_a?(MB::Sound::Tone)) || n.is_a?(Array) }
          return nil if left.equal?(right)

          sign = op == :- ? -1.0 : 1.0
          l = left
          r = right
          # (a strip folds whether or not something reads it yet: Strip#handed_over)
          lkind = if l.is_a?(Strip) && !l.lone? && (l.offset.nil? || l.offset.is_a?(Numeric)) then :strip
                  elsif l.is_a?(MapNode) && l.wire_ready? then :map
                  end
          rkind = r.is_a?(MapNode) && r.composable? ? :map : nil
          lsrc = case lkind
                 when :strip then l.wires
                 when :map then [l.source_node]
                 else [l]
                 end
          rsrc = rkind == :map ? r.source_node : r
          # (a node wired twice: a Mixer sums its gains, a strip doesn't)
          return nil if (lsrc + [rsrc]).uniq(&:object_id).length != lsrc.length + 1

          wires = []
          offset = nil
          offset_at = nil
          branches = {}.compare_by_identity
          folds = [] # [node, { param => [strip param, factor] }]
          case lkind
          when :strip
            w, b = l.handed_over
            wires.concat(w)
            b.each { |n, br| branches[n] = br }
            unless l.offset.nil?
              offset = l.offset
              offset_at = l.offset_at
            end
            names = { offset: [:offset, 1.0] }
            w.length.times { |i|
              n = Strip.level_name(i)
              names[n] = [n, 1.0]
            }
            folds << [l, names]
          when :map
            src, br = l.hand_over
            wires << [src, l.amount]
            branches[src] = br
            if l.base != 0
              offset = l.base
              offset_at = 1
              folds << [l, { amount: [:"level[0]", 1.0], base: [:offset, 1.0] }]
            else
              folds << [l, { amount: [:"level[0]", 1.0] }]
            end
          else
            wires << [l, 1.0]
          end

          if rkind == :map
            src, br = r.hand_over
            wires << [src, sign * r.amount]
            branches[src] = br
            folds << [r, { amount: [Strip.level_name(wires.length - 1), sign] }]
          else
            wires << [r, sign]
          end

          s = Strip.new(wires, offset: offset, offset_at: offset_at, sample_rate: left.sample_rate, branches: branches)
          folds.each { |n, names| n.folded_into = s; n.folded_names = names }
          Strip.twin_levels(l, s, l.wires.length) if lkind == :strip
          s
        end

        # True if +node+ is itself arithmetic (a map node, a sum, a product,
        # a quotient or power): an operator on it is a shape M3 doesn't
        # compose (`b - x * a`, `x * a + y * c + b`, `(x * a + b) * c`), so it
        # builds today's Multiplier or Mixer, its numbers as they were, until
        # the maintainer picks how such chains compose (one cable per source,
        # or one map node per operator: the M3 UX test's design item 3).
        # As map nodes they made knobs named by their operator
        # (`lp4/cutoff/*.amount`) and a cutoff knob at 0 Hz (bugs 4-6).
        def self.arithmetic_node?(node)
          n = GraphNode.climb_tee_tree(node)
          n.is_a?(MapNode) || n.is_a?(Mixer) || n.is_a?(Multiplier) || n.is_a?(BinaryOperation)
        end

        # True if `self + b` can be one map node with this one's source
        # and amount (an operator's `x * a`, base 0, nothing reading it yet).
        def composable?
          wire_ready? && @base == 0
        end

        # True if this map node can be a strip's wire (see .sum): written
        # arithmetic with numbers (`x * a`, `x * a + b`), linear, nothing
        # reading it yet, and its branch not handed on.
        def wire_ready?
          @spelling == :ops && @curve == :linear && @base.is_a?(Numeric) && @amount.is_a?(Numeric) &&
            instance_variable_get(:@internal_tee).nil? && !@source.nil? && @composed_into.nil? && @folded_into.nil?
        end

        # Hands this node's source and branch to a strip (.sum): this one
        # takes a new branch if it is used after all.  Returns [source,
        # branch].
        def hand_over
          branch = @source
          @source = nil
          [@source_node, branch]
        end

        # Its source, where arithmetic may read a knob (`knob * 2`; WiredInputs);
        # the base and the amount are parameters.
        include WiredInputs
        def wired_inputs = [source]

        private def put_input(_index, node)
          @source_node = @source = node
        end

        # The node this one's source is (not its branch).
        def source_node = @source_node

        # The strip this map node went into as a wire (see .sum), and how
        # its parameters map there ({ amount: [:"level[1]", factor] }: its
        # written number is the strip's times factor), for printing.
        attr_accessor :folded_into, :folded_names

        # `self + b` as one map node (see .operator): the new node takes
        # this one's branch; this one takes a new branch if used after all.
        def composed(b)
          branch = @source
          @source = nil
          @composed_into = MapNode.new(@source_node, base: b, amount: @amount, curve: :linear, spelling: :ops, arithmetic: true, branch: branch)
        end

        # The map node `self + b` composed into (see #composed), or nil:
        # its amount prints where this one's `* a` was written.
        attr_reader :composed_into

        # The map node for a number on the left of an operator (+number+
        # +op+ +node+: `250 + lfo * 1500`, `1 - mix`) while a designed sound
        # builds, or nil.  GraphNode#coerce made the Constant the operator
        # was called on (so the recorder prints the number where it was
        # written); `b - x` is `x × -1 + b`, the float steps of today's Mixer.
        def self.left_operator(number, op, node)
          return nil unless node.is_a?(GraphNode) && node.respond_to?(:get_sampler)
          case op
          when :+, :* then operator(node, op, number)
          when :-
            return nil unless plain_number?(number) && operands_here?
            return nil if node.is_a?(GraphNode::Channels) || (node.is_a?(MB::Sound::Pitch) && !node.is_a?(MB::Sound::Tone))
            # (on arithmetic too, `2000 - env * 1500`: the Mixer's c + x * -1;
            # the container composes it, live knobs M3b)
            new(node, base: number.to_f, amount: -1.0, curve: :linear, spelling: :ops, arithmetic: true)
          end
        end

        # A MapNode for +source+.at(+range+) when +range+ is a Range of
        # frequencies (`400.hz..1600.hz`: its center in pitch, the
        # geometric mean, and half its span in octaves), else nil (plain
        # ranges: .at_numbers).
        def self.at_range(source, range)
          lo = range.begin
          hi = range.end
          pitch = ->(x) { x.is_a?(MB::Sound::Pitch) && !x.is_a?(MB::Sound::Tone) && x.constant? }
          return nil unless pitch.(lo) && pitch.(hi)

          lo = lo.frequency.to_f
          hi = hi.frequency.to_f
          raise ArgumentError, "at: a Range of frequencies needs both ends above 0 Hz (got #{range.inspect})" unless lo > 0 && hi > 0

          center = Math.sqrt(lo * hi)
          octaves = Math.log2(hi / lo) / 2.0
          new(source, base: center, amount: octaves, curve: :pitch, spelling: :at)
        end

        # Declared parameters (see GraphNode::Declared): the base (the
        # parameter's knob) and the amount (the cable's), each declared with
        # this node's units.
        include Declared
        param :base, ->(n) { n.base_declaration }, role: :mod, place: { around: 0, nil => nil }, description: 'The value the source moves around'
        param :amount, ->(n) { n.amount_declaration }, role: :mod, off: 0.0, place: { around: 1, nil => nil }, description: 'How far the source moves it'
        # (the points of the curve that bends the source)
        MB::Sound::Curve::Handles.declare(self, :curve)

        exempt :curve, "the amount's unit: along another curve the same amount is another distance"

        # The base: a number or a sampler branch.
        def base = @base

        # The amount: a number (octaves, dB, or the base's units) or a
        # sampler branch.
        def amount = @amount

        # The base's declaration: Hz for a pitch curve, else a guessed range
        # around the written value (no name's: `base` is a frequency's
        # setting elsewhere, which gave a resonance 0.35..20000 Hz; ux-test
        # of live knobs M3, bug 1).  A container gives a chain's base the
        # declaration of the parameter it drives (Container#adopt_chain).
        def base_declaration
          v = @base.is_a?(Numeric) ? @base : nil
          if @curve == :pitch
            hz = v && v > 0 ? v : 1000.0
            lo = [20.0, hz].min
            hi = [20000.0, hz].max
            (lo.hz..hi.hz).at(hz.hz)
          else
            MB::Sound::Param.fit_range(MB::Sound::Param.guess_range(v || 0.0), v || 0.0)
          end
        end

        # The amount's declaration: octaves (-8..8) for a pitch curve, dB
        # (-60..60) for a dB curve, else a guessed range around the value.
        def amount_declaration
          v = @amount.is_a?(Numeric) ? @amount : 0.0
          case @curve
          when :pitch
            m = [8.0, v.abs].max
            (-m..m).at(v)
          when :db
            m = [60.0, v.abs].max
            (-m..m).at(v)
          else
            m = [v.abs * 4, 1.0].max
            (-m..m).at(v)
          end
        end

        # The unit text of the amount ('oct', 'dB', or nil).
        def amount_unit
          { pitch: 'oct', db: 'dB' }[@curve]
        end

        def sources
          s = {}
          src = source
          s[:source] = src if src.respond_to?(:sample)
          s[:base] = @base if @base.respond_to?(:sample)
          s[:amount] = @amount if @amount.respond_to?(:sample)
          s
        end

        # The next +count+ samples: the base moved by the source times the
        # amount along the curve, or nil once the source (or a node base or
        # amount) ends.
        def sample(count)
          s = moving.sample(count)
          return nil if s.nil? || s.empty?

          n = s.length
          amount = read(@amount, n)
          return nil if amount.nil?
          base = read(@base, n)
          return nil if base.nil?

          if s.is_a?(Numo::SComplex) || s.is_a?(Numo::DComplex)
            # (written arithmetic keeps a complex signal complex, as the
            # Multiplier and Mixer it replaces did; a cable on a parameter
            # reads its real part)
            return sample_complex(s, amount, base, n) if @spelling == :ops && @curve == :linear
            s = s.real
          end
          t = Numo::SFloat.zeros(n)
          t[true] = s
          t.inplace!
          # (an amount of the number 1, `x + b` and a container's slots:
          # no multiply, x * 1.0 is x exactly; live knobs M3b)
          t = (t * (amount.is_a?(Numeric) ? fill(amount, n, 0) : amount)).not_inplace! unless amount.is_a?(Numeric) && amount == 1
          case @curve
          when :linear
            return t if base.is_a?(Numeric) && base == 0 # (x * a alone: no + 0, so -0.0 stays as a Multiplier leaves it)
            t.inplace!
            (t + (base.is_a?(Numeric) ? fill(base, n, 1) : base)).not_inplace!
          else
            if @curve == :db
              t.inplace!
              t = (t * fill(DB_OCTAVES, n, 2)).not_inplace!
            end
            e = power_of_two(t)
            e.inplace!
            (e * (base.is_a?(Numeric) ? fill(base, n, 1) : base)).not_inplace!
          end
        end

        # The plan's Op::Pow of 2 ** x uses the fast 2^x at
        # MB::Sound.precision :fast, as #sample does.
        def fast_power_base = true

        def to_s
          "#{super} -- #{@spelling} (#{@curve}#{", #{@shape}" if @shape})"
        end



        # Plan layer: the same float steps as #sample (see the class
        # description).
        include Plan::Describable

        def plan_describe(p)
          s = p[moving]
          s = s.real if s.complex? && !(@spelling == :ops && @curve == :linear)
          t = @amount.is_a?(Numeric) && @amount == 1 ? s : s * plan_operand(p, @amount)
          return t if @curve == :linear && @base.is_a?(Numeric) && @base == 0
          return t + plan_operand(p, @base) if @curve == :linear

          t = t * p.const(DB_OCTAVES) if @curve == :db
          two = p.fill(p.const(2.0))
          (two ** t) * plan_operand(p, @base)
        end

        def plan_inputs
          [moving, @base, @amount].select { |v| v.respond_to?(:sample) }
        end

        # :complex once written arithmetic has passed a complex signal
        # through (see #sample).
        def plan_output_type
          @complex ? :complex : :real
        end

        private

        # Written arithmetic on a complex signal: the source times the
        # amount, plus the base, kept complex (the Multiplier's and Mixer's
        # steps).
        def sample_complex(s, amount, base, n)
          @complex = true
          t = s * (amount.is_a?(Numeric) ? amount : amount[0...n])
          return t if base.is_a?(Numeric) && base == 0
          t + (base.is_a?(Numeric) ? base : base[0...n])
        end

        def plan_operand(p, v)
          return p.const(v.to_f) if v.is_a?(Numeric)
          x = p[v]
          x.complex? ? x.real : x
        end

        # A number, or the node's buffer of +n+ samples (real part), or nil
        # if it ended.
        def read(v, n)
          return v if v.is_a?(Numeric)
          d = v.sample(n)
          return nil if d.nil? || d.empty?
          d = d.real if d.is_a?(Numo::SComplex) || d.is_a?(Numo::DComplex)
          return d if d.length == n
          return d[0...n] if d.length > n
          raise "around: a parameter gave #{d.length} samples for #{n}"
        end

        # A reused SFloat of +n+ samples filled with +x+ (slot +k+), as the
        # plan's Const operands are filled.
        def fill(x, n, k)
          @fills ||= []
          b = @fills[k]
          b = @fills[k] = Numo::SFloat.zeros(n) if b.nil? || b.length != n
          b.fill(x)
        end

        # 2 ** +t+ (an SFloat) as Op::Pow computes it: the fast 2^x at
        # MB::Sound.precision :fast, else Kernels.power.
        def power_of_two(t)
          n = t.length
          @two = Numo::SFloat.zeros(n) if @two.nil? || @two.length != n
          two = @two.fill(2.0)
          out = Numo::SFloat.zeros(n)
          out[true] = two
          if Precision.fast?
            MB::Sound::Kernels.power_fast(out, t) || (out[true] = Plan::VecExp2.pow(two, t))
          else
            MB::Sound::Kernels.power(out, t) || (out[true] = out**t)
          end
          out
        end
      end
    end
  end
end
