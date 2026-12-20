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
        node_traits memory: :none

        # The curves (see the class description).
        CURVES = [:linear, :pitch, :db].freeze

        # Curve aliases accepted by +curve:+.
        CURVE_ALIASES = { exp: :pitch, oct: :pitch, octaves: :pitch, lin: :linear, decibels: :db }.freeze

        # log2(10) / 20: dB to octaves of gain (10 ** (x / 20) is 2 ** (x * DB_OCTAVES)).
        DB_OCTAVES = Math.log2(10) / 20

        # :linear, :pitch, or :db.
        attr_reader :curve

        # How the code wrote it: :around, or :at (by its ends; printed back
        # as `at(lo..hi)`).
        attr_reader :spelling

        # The source (a sampler branch).
        attr_reader :source

        # Creates a map node moving +base+ by +source+ times +amount+ (see
        # the class description).  +base+ and +amount+ are numbers, unit
        # values, or nodes.
        def initialize(source, base:, amount:, curve: nil, spelling: :around)
          raise ArgumentError, 'around needs a graph node to move the value (an LFO, an envelope, a key source)' unless source.respond_to?(:sample)

          @curve = MapNode.curve_of(amount, curve)
          @spelling = spelling
          @source = source.get_sampler
          @sample_rate = @source.sample_rate.to_f
          @base = MapNode.operand(base, 'base', pitch: true)
          @amount = MapNode.operand(amount, 'amount')
          [@base, @amount].each { |v| check_rate(v) if v.respond_to?(:sample) }
          @copier = FrozenCopy.new
          @two = nil
          @node_type_name = 'around'
        end

        # The curve for +amount+ (see the class description) and an explicit
        # +curve+ (nil to let the units pick).
        def self.curve_of(amount, curve = nil)
          if curve
            c = CURVE_ALIASES.fetch(curve, curve)
            raise ArgumentError, "Unknown curve #{curve.inspect} for around (#{CURVES.map(&:inspect).join(', ')})" unless CURVES.include?(c)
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

        # A MapNode for +source+.at(+range+) when +range+ is a Range of
        # frequencies (`400.hz..1600.hz`: its center in pitch, the
        # geometric mean, and half its span in octaves), else nil (plain
        # ranges stay GraphNode#at's scale and offset until arithmetic
        # moves to map nodes, plan.md M3).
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
        param :base, ->(n) { n.base_declaration }, role: :mod, place: 0, description: 'The value the source moves around'
        param :amount, ->(n) { n.amount_declaration }, role: :mod, off: 0.0, place: 1, description: 'How far the source moves it'

        # The base: a number or a sampler branch.
        def base = @base

        # The amount: a number (octaves, dB, or the base's units) or a
        # sampler branch.
        def amount = @amount

        # The base's declaration: Hz for a pitch curve, else a guessed range
        # around the written value.
        def base_declaration
          v = @base.is_a?(Numeric) ? @base : nil
          if @curve == :pitch
            hz = v && v > 0 ? v : 1000.0
            lo = [20.0, hz].min
            hi = [20000.0, hz].max
            (lo.hz..hi.hz).at(hz.hz)
          else
            MB::Sound::Param.value_range(:base, v || 0.0)[0]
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
          { source: @source, base: @base, amount: @amount }.select { |_, v| v.respond_to?(:sample) }
        end

        # The next +count+ samples: the base moved by the source times the
        # amount along the curve, or nil once the source (or a node base or
        # amount) ends.
        def sample(count)
          s = @source.sample(count)
          return nil if s.nil? || s.empty?

          n = s.length
          amount = read(@amount, n)
          return nil if amount.nil?
          base = read(@base, n)
          return nil if base.nil?

          s = s.real if s.is_a?(Numo::SComplex) || s.is_a?(Numo::DComplex)
          t = Numo::SFloat.zeros(n)
          t[true] = s
          t.inplace!
          t = (t * (amount.is_a?(Numeric) ? fill(amount, n, 0) : amount)).not_inplace!
          case @curve
          when :linear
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
          "#{super} -- #{@spelling} (#{@curve})"
        end

        # Plan layer: the same float steps as #sample (see the class
        # description).
        include Plan::Describable

        def plan_describe(p)
          s = p[@source]
          s = s.real if s.complex?
          t = s * plan_operand(p, @amount)
          return t + plan_operand(p, @base) if @curve == :linear

          t = t * p.const(DB_OCTAVES) if @curve == :db
          two = p.fill(p.const(2.0))
          (two ** t) * plan_operand(p, @base)
        end

        def plan_inputs
          [@source, @base, @amount].select { |v| v.respond_to?(:sample) }
        end

        private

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
