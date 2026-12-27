module MB
  module Sound
    # A tweening (easing) curve: maps progress from 0 to 1 onto 0 to 1,
    # possibly passing 1 (overshoot) or 0 (anticipation) on the way.  One
    # library of shapes shared by everything that moves from one value to
    # another over time or maps a value through a shape:
    #
    # - glides between notes (`v.hz.glide(200.ms, shape: :squiggle)`, also
    #   per unison copy, see Notes::NotePitch#glide and Pitch#swarm),
    # - control sequences tweened from value to value (MB::Sound.tween,
    #   Sequence::Clip#tween),
    # - step-change smoothing (GraphNode#smooth with +curve:+),
    # - shaping a signal through a curve (GraphNode#ease, a waveshaper or
    #   LFO reshaper; see GraphNode::CurveShaper),
    # - keyframe blends (TimelineInterpolator).
    #
    # Why "Curve": it is the word the library already uses (Envelope's
    # +curve:+ in signed dB is Curve.db here, and its :s shape is Curve.s),
    # and curves are useful for more than time (waveshaping, velocity), so
    # "easing" or "tween" would be too narrow; tweening is what the nodes
    # that use them do (MB::Sound.tween).
    #
    # Curves are immutable values.  Evaluate one with #call (alias #[]) on a
    # number, or #map on an Array or Numo::NArray (vectorized, returning a
    # Numo::DFloat; #call and #map give the same values).  Build them with
    # Curve.from (a name, a curve, a Proc, a dB number, or four bezier
    # control values) or Curve[name, options]:
    #
    #     Curve[:smoothstep].(0.25)                    # => 0.15625
    #     Curve[:elastic, overshoot: 0.4, cycles: 4]   # a springier spring
    #     Curve[:sine_in]                              # suffixes _in, _out, _in_out, _out_in
    #     Curve.db(30)                                 # Envelope's +30 dB curve
    #     Curve.bezier(0.25, 0.1, 0.25, 1)             # CSS's "ease"
    #     Curve.new { |x| x ** 0.5 }                   # any Proc
    #     Curve[:bounce].reverse                       # bounces before leaving instead
    #     Curve[:back] >> Curve.steps(8)               # one curve after another
    #     Curve[0 => 0, 0.2 => 1, 1 => 0]              # drawn by its points (Curve::Points)
    #
    # Named curves (NAMES; #kind says which way a curve leans: :in starts
    # slowly, :out arrives gently, :in_out both, :linear neither):
    # - :linear
    # - :smoothstep (aliases :smooth, :s), :smootherstep - zero slope at
    #   both ends (smootherstep also zero curvature)
    # - :sine (in-out), :sine_in, :sine_out
    # - :quad, :cubic, :quart, :quint (powers 2 to 5; in), Curve.power(n)
    # - :sqrt (Curve.power(0.5): out, quick off its start; effects-3)
    # - :exp (Curve.db(60): fast first, like an analog decay), Curve.db(d)
    #   for any signed dB (Envelope's curvature: positive fast first, 0
    #   linear, negative slow first); Curve.s(d) is Envelope's :s shape
    # - :back - passes the target by +overshoot+ (default 0.1) and settles
    #   back, with zero slope at both ends (Notes::Glide's overshoot curve);
    #   :anticipate is its reverse (backs up first, then goes)
    # - :elastic - a spring: shoots off, rings around the target with
    #   decaying swings (+overshoot+ is the first swing, default 0.3;
    #   +cycles+ the swings, default 3) and lands exactly on it
    # - :squiggle - a smooth glide with a decaying wiggle riding on it
    #   (+overshoot+ is how far it passes the target, default 0.2; +cycles+
    #   default 4), loudest as it arrives, settling onto the target
    # - :bounce - falls onto the target and bounces under it (+overshoot+
    #   is the first bounce's height, default 0.25; +cycles+ the bounces,
    #   default 3: Robert Penner's easeOutBounce)
    # - :steps - a staircase of +cycles+ (default 4) equal jumps, the first
    #   right after the start, holding the target for the last step
    #   (Curve.steps(n, curve) steps along another curve)
    # - :ease, :ease_in, :ease_out, :ease_in_out - CSS's cubic-bezier
    #   presets (Curve.bezier for any)
    # - :fast (1 - (1 - x)²), :slow (x²), :sharp (0.5 + 4(x - 0.5)³), :hold
    #   (the start until the end) - with :linear and :smooth, ACID's six
    #   fade and envelope curves (region fades, Region)
    #
    # Composition: #reverse (the same motion played backwards: an :in curve
    # becomes :out), #in / #out / #in_out / #out_in (Penner-style variants
    # of a curve), #then (alias #>>) to feed one curve into another,
    # #blend, #steps.
    #
    # Outside 0..1, #map_edges extends a curve for shapers (see
    # GraphNode::CurveShaper): clamped, wrapped, mirrored, extended (the
    # formula where it is defined, else a line with the end slope), or raw.
    class Curve
      # Which way a curve leans (see the class description).
      KINDS = [:in, :out, :in_out, :linear].freeze

      # Multiplies a curve in dB to give the curvature c of Curve.db
      # (Envelope::CURVE_SCALE, computed the same way so both are equal).
      DB_SCALE = -Math.log(10) / 20.0

      # Curvature below which Curve.db is a line (Envelope::LINEAR_LIMIT).
      LINEAR_LIMIT = 1e-9

      # Edge modes for #map_edges.
      EDGES = [:clamp, :extend, :wrap, :mirror, :none].freeze

      # Default options of the curves that take +overshoot:+ and +cycles:+.
      DEFAULTS = {
        back: { overshoot: 0.1 },
        anticipate: { overshoot: 0.1 },
        elastic: { overshoot: 0.3, cycles: 3 },
        squiggle: { overshoot: 0.2, cycles: 4 },
        bounce: { overshoot: 0.25, cycles: 3 },
        steps: { cycles: 4 },
      }.freeze

      # The name (with options) shown by #to_s.
      attr_reader :name

      # :in, :out, :in_out, or :linear (see the class description).
      attr_reader :kind

      # Options given to a named curve (e.g. { overshoot: 0.3, cycles: 3 }).
      attr_reader :options

      # Creates a curve from a scalar block (x -> y), or from lambdas:
      # +generic+ (x, math) -> y evaluated with Math for Floats and
      # Numo::NMath for arrays (one formula for both), or +scalar+ and
      # +vector+ (a Numo::DFloat in, a new array out).  Without a vector
      # form, arrays are mapped element by element; without a scalar form,
      # numbers go through a one-element array.
      #
      # +natural+ means the formula is meaningful outside 0..1 (for
      # #map_edges :extend); +monotonic+ that it never goes down on 0..1;
      # +slopes+ gives the end slopes [at 0, at 1] for :extend (measured
      # otherwise).
      #
      #     Curve.new { |x| x * x }
      #     Curve.new(:sqrt, kind: :out, monotonic: true) { |x| Math.sqrt(x) }
      def initialize(name = :custom, kind: :in_out, monotonic: false, natural: false, slopes: nil,
                     generic: nil, scalar: nil, vector: nil, options: {}, key: nil, form: nil, cells: nil, inplace: nil, &block)
        raise ArgumentError, "Curve kind must be one of #{KINDS.inspect} (got #{kind.inspect})" unless KINDS.include?(kind)
        scalar ||= block
        raise ArgumentError, 'A curve needs a block or a scalar, vector, or generic formula' unless generic || scalar || vector

        @name = name.to_s
        @kind = kind
        @monotonic = !!monotonic
        @natural = !!natural
        @slopes = slopes&.map(&:to_f)&.freeze
        @generic = generic
        @scalar = scalar
        @vector = vector
        @options = options.freeze
        @key = key || (block ? object_id : @name)
        @form = form&.freeze
        @cells = cells
        @inplace = inplace
      end

      # The closed form the antialiased shaper (GraphNode::CurveShaper)
      # integrates exactly, or nil to use a table: [:poly, coefficients
      # from x^0 up], [:cos, a, b, w, phase] for a + b cos(w x + phase), or
      # [:exp, c] for Curve.db's (1 - e^(cx)) / (1 - e^c).  These formulas
      # hold outside 0..1 too.
      attr_reader :form

      # Table cells over 0..1 for the antialiased shaper's antiderivative
      # table (a multiple of the step count for #steps, so jumps fall on
      # cell edges), or nil for the default (CurveShaper::TABLE_CELLS).
      attr_reader :cells

      # Where the curve is drawn: 0 to 1, but for a drawn one's own x
      # (Points).
      def domain = PROGRESS
      PROGRESS = (0.0..1.0).freeze
      private_constant :PROGRESS

      # The unit of its values (Points#unit), or nil for plain numbers.
      def unit = nil

      # Its points as typed (Points#points), or nil for a formula.
      def points = nil

      # The curve over 0 to 1 (Points#progress).
      def progress = self

      # This curve, to be stretched over what reads it (Points#fit); a named one
      # always is.
      def fit = self

      # Its value at +x+, a number or an array of them, and nothing else: the
      # same whatever was asked before.  Past its ends it has their values, or
      # with +round+ it starts again, a drawn curve from 0.
      #
      #     Curve[0 => 200.hz, 8.bars => 6000.hz].at(2.bars)       # => 468.069...
      #     Curve[0 => 0, 1.beat => 1].at(5.n8, round: true)       # => 0.5
      def at(x, round: false)
        x = Numo::DFloat.cast(x) if x.is_a?(Array)
        x.is_a?(Numo::NArray) ? map_edges(x, round ? :wrap : :clamp) : map_edges(Numo::DFloat[x.to_f], round ? :wrap : :clamp)[0]
      end

      # This curve again and again, as an LFO.
      #
      # A drawn curve says how long it takes itself, from 0 to its last x:
      # seconds when they are plain numbers, or lengths (`2.beats`, `1.bar`),
      # which follow the tempo and are locked to the song's place, as
      # `1.bar.lfo` is.  It gives the values drawn, in their unit, and jumps
      # where its last point and its first differ.
      #
      # With +rate+ (what any LFO's rate is: `2.hz`, a node of Hz, `1.bar`, or a
      # length per cycle, `3.seconds`) x is a cycle, 0 to 1, or the whole curve
      # with #fit.  A named curve needs one.
      #
      #     wob = Curve[0 => 200.hz, 0.5 => 3000.hz, 2 => 200.hz, curve: :through]
      #     play 55.hz.saw.at(-16.db).lp4(wob.lfo)                    # round every 2 seconds
      #     play 55.hz.saw.at(-16.db).lp4(wob.fit.lfo(1.bar))         # the same, a bar long
      #     play 55.hz.saw.at(-16.db).lp4(Curve[0 => 200.hz, 1.beat => 3000.hz, 1.bar => 200.hz].lfo)
      def lfo(rate = nil)
        own = rate.nil?
        given = rate
        curve, rate = Reading.round(self, rate)
        source = Reading.phase(rate)
        # (its points turn; where its last x says how long it takes, that one stays)
        turns = points && [Handles.for(self, round: !own, still: own), ->(c) { Reading.round(c, own ? nil : given)[0] }]
        GraphNode::CurveShaper.new(source, curve: curve, antialias: false, reading: Reading::Signal.new(curve: curve, input: 0.0..1.0, whole: true), points: turns || false)
      end

      # Returns the curve's value at +x+ (a Float).
      def call(x)
        x = x.to_f
        if @scalar
          @scalar.call(x).to_f
        elsif @generic
          @generic.call(x, Math).to_f
        else
          @vector.call(Numo::DFloat[x])[0].to_f
        end
      end
      alias [] call

      # Returns a Proc that calls #call.
      def to_proc
        method(:call).to_proc
      end

      # Returns the curve's values at every element of +x+ (an Array or
      # Numo::NArray) as a new Numo::DFloat (vectorized; the same values as
      # #call).  +x+ is never modified.
      def map(x)
        x = Numo::DFloat.cast(x)
        return Numo::DFloat[] if x.empty?

        y = if @vector
              @vector.call(x)
            elsif @generic
              @generic.call(x, Numo::NMath)
            else
              x.map { |v| @scalar.call(v).to_f }
            end
        y.is_a?(Numo::NArray) ? Numo::DFloat.cast(y) : Numo::DFloat.new(x.length).fill(y)
      end

      # Like #map, for inputs outside 0..1 too, handled by +edges+:
      # - :clamp (default) - clamps to 0..1 (holds the end values)
      # - :extend - the formula itself where it is defined outside 0..1
      #   (#natural?: linear, sine, dB), else a line with the curve's slope
      #   at that end
      # - :wrap - repeats the curve every 1 (sawtooth-like)
      # - :mirror - ping-pongs (0..1 forward, 1..2 backward, ...)
      # - :none (alias :raw) - the formula as is (may give anything)
      # Like #map for a Numo::DFloat +x+ the caller owns, which it
      # overwrites, with +scratch+ (a DFloat of x's length the caller
      # reuses): the same values without new arrays for curves with an
      # in-place form (+inplace:+ of #initialize: linear, smoothstep), for
      # render paths that run every buffer (CurveShaper's exact shaper,
      # knob ramps; dropouts-2: smoothstep's four temporaries per call were
      # 4.3 MB/s of garbage in night_bus_flow).  Returns +x+, +scratch+, or
      # (other curves and arguments) a new array from #map.
      def map!(x, scratch)
        return map(x) unless @inplace && x.is_a?(Numo::DFloat) && !x.frozen? && scratch.is_a?(Numo::DFloat) && scratch.length == x.length && !x.equal?(scratch)
        return x if x.empty?

        @inplace.call(x, scratch)
      end

      # #map_edges in place, as #map! for #map (:clamp, :none, and :raw;
      # other edges return #map_edges(x, edges)).
      def map_edges!(x, edges, scratch)
        case edges
        when :clamp
          return map_edges(x, edges) unless x.is_a?(Numo::DFloat) && !x.frozen?
          x.inplace.clip(0.0, 1.0)
          map!(x, scratch)
        when :none, :raw then map!(x, scratch)
        else map_edges(x, edges)
        end
      end

      def map_edges(x, edges = :clamp)
        x = Numo::DFloat.cast(x)
        case edges
        when :clamp then map(x.clip(0.0, 1.0))
        when :wrap then map(x - x.floor)
        when :mirror
          t = x - (x * 0.5).floor * 2.0
          map(1.0 - (t - 1.0).abs)
        when :none, :raw then map(x)
        when :extend
          return map(x) if @natural
          y = map(x.clip(0.0, 1.0))
          s0, s1 = slopes
          lo = x.lt(0.0)
          hi = x.gt(1.0)
          y[lo] = y[lo] + s0 * x[lo] if lo.any?
          y[hi] = y[hi] + s1 * (x[hi] - 1.0) if hi.any?
          y
        else
          raise ArgumentError, "Curve edges must be one of #{EDGES.inspect} or :raw (got #{edges.inspect})"
        end
      end

      # The antiderivative table of this curve over 0..1 for the antialiased
      # shaper (GraphNode::CurveShaper): [integral from 0, left limits,
      # right limits] at +cells+ + 1 nodes (frozen Numo::DFloats).  The
      # limits differ only at jumps (e.g. #steps, whose cells line up with
      # the jumps); each cell is integrated with Simpson's rule.  Made once
      # per cell count.
      def integral_table(cells = nil)
        cells = Integer(cells || @cells || 4096)
        (@integral_tables ||= {})[cells] ||= begin
          h = 1.0 / cells
          x = Numo::DFloat.new(cells + 1).seq * h
          x[-1] = 1.0
          f = map(x)
          delta = 1e-7
          fl = map((x - delta).clip(0.0, 1.0))
          fr = map((x + delta).clip(0.0, 1.0))
          jump = (fr - fl).abs.gt(1e-5)
          fl[~jump] = f[~jump]
          fr[~jump] = f[~jump]
          mid = map(x[0...cells] + 0.5 * h)
          cell = (fr[0...cells] + mid * 4.0 + fl[1..]) * (h / 6.0)
          integral = Numo::DFloat.zeros(cells + 1)
          integral[1..] = cell.cumsum
          [integral, fl, fr].map(&:freeze).freeze
        end
      end

      # Cells of the value table for #lookup (glides): fine enough that the
      # cubic Hermite between nodes matches #map within about 1e-9 for the
      # library's smooth curves.
      LOOKUP_CELLS = 2048

      # Positions within this fraction of a cell after a table node take
      # the node's value in #lookup (the C CURVE_NODE_SNAP), as Curve.steps
      # snaps rounding errors.
      NODE_SNAP = 1e-6

      # The value table of this curve for #lookup: [left values, right
      # values, left slopes, right slopes] at +cells+ + 1 nodes over 0..1
      # (frozen Numo::DFloats).  Left and right differ only at jumps (e.g.
      # #steps, whose jumps land on nodes) and the slopes also at kinks;
      # slopes are central differences, one-sided at the ends and at jumps.
      def value_table(cells = nil)
        cells = Integer(cells || @cells || LOOKUP_CELLS)
        (@value_tables ||= {})[cells] ||= begin
          h = 1e-6
          step = 1.0 / cells
          x = Numo::DFloat.new(cells + 1).seq * step
          x[-1] = 1.0
          f = map(x)
          fl = map((x - 1e-7).clip(0.0, 1.0))
          fr = map((x + 1e-7).clip(0.0, 1.0))
          jump = (fr - fl).abs.gt(1e-5)
          fl[~jump] = f[~jump]
          fr[~jump] = f[~jump]

          right = map((x + h).clip(0.0, 1.0))
          left = map((x - h).clip(0.0, 1.0))
          right2 = map((x + 2 * h).clip(0.0, 1.0))
          left2 = map((x - 2 * h).clip(0.0, 1.0))
          central = (right - left) / (2 * h)
          dr = central.dup
          dl = central.dup
          # One-sided inside each cell at jumps and at the ends
          dr[jump] = ((right2 - right) / h)[jump]
          dl[jump] = ((left - left2) / h)[jump]
          dr[0] = jump[0] == 1 ? (right2[0] - right[0]) / h : (right[0] - f[0]) / h
          dl[0] = dr[0]
          dl[-1] = jump[-1] == 1 ? (left[-1] - left2[-1]) / h : (f[-1] - left[-1]) / h
          dr[-1] = dl[-1]
          [fl, fr, dl, dr].map(&:freeze).freeze
        end
      end

      # Like #map for positions within 0..1 (clamped), from the value table
      # (#value_table) in C: about the cost of a plain smoothstep for any
      # curve (4 us per 512 positions, against 10 to 170 us for #map),
      # matching #map within about 1e-7 for smooth curves, exactly on the
      # table's nodes and for staircases, within 1e-4 at the bounce's
      # contacts (kinks inside cells), and only roughly in the first or
      # last cell of curves with a vertical slope there (sqrt-like
      # beziers and Procs; 1/2048 of the way).  At 1 it is the curve's value
      # at 1 even for a curve that jumps there (:hold; since tween-curves-1,
      # 2026-11-04, the jump's left value before).  Modifies +t+ in place if
      # it is a contiguous Numo::DFloat; returns the values.  Used by glides.
      def lookup(t)
        t = Numo::DFloat.cast(t) unless t.is_a?(Numo::DFloat) && t.contiguous?
        Kernels.curve_lookup(t, *value_table)
      end

      # The Ruby mirror of FastClip.curve_lookup (its arguments: positions
      # +t+, then the value table's four columns): .lookup_ruby for each
      # position, written into +t+ when it is a contiguous DFloat.
      def self.curve_lookup_ruby(t, fl, fr, dl, dr)
        table = [fl, fr, dl, dr]
        values = t.to_a.map { |x| lookup_ruby(table, x.to_f) }
        if t.is_a?(Numo::DFloat) && t.contiguous?
          t[true] = values
          t
        else
          Numo::DFloat.cast(values)
        end
      end

      # Ruby mirror of #lookup's C kernel (MB::Sound::FastClip.curve_lookup)
      # for one position +x+ with value +table+ (see #value_table).
      def self.lookup_ruby(table, x)
        fl, fr, dl, dr = table
        cells = fl.length - 1
        pos = x * cells.to_f
        pos = 0.0 unless pos > 0
        pos = cells.to_f if pos > cells.to_f
        j = pos.to_i
        u = pos - j.to_f
        return j == cells ? fr[j] : fl[j] if u < NODE_SNAP

        h = 1.0 / cells.to_f
        u2 = u * u
        u3 = u2 * u
        h00 = 2.0 * u3 - 3.0 * u2 + 1.0
        h10 = u3 - 2.0 * u2 + u
        h01 = -2.0 * u3 + 3.0 * u2
        h11 = u3 - u2
        h00 * fr[j] + h10 * h * dr[j] + h01 * fl[j + 1] + h11 * h * dl[j + 1]
      end

      # The slopes [at 0, at 1] used by #map_edges :extend.
      def slopes
        @slopes ||= begin
          h = 1e-6
          y = map(Numo::DFloat[0.0, h, 1.0 - h, 1.0])
          [(y[1] - y[0]) / h, (y[3] - y[2]) / h].freeze
        end
      end

      # True if the curve never goes down on 0..1 (as promised by its
      # definition; specs check it).
      def monotonic?
        @monotonic
      end

      # True if the formula is meaningful outside 0..1 (see #map_edges).
      def natural?
        @natural
      end

      # The lowest and highest values on 0..1 (sampled at +points+ points),
      # e.g. to see how far a curve overshoots.
      def extent(points = 2001)
        (@extents ||= {})[points] ||= begin
          y = map(Numo::DFloat.linspace(0, 1, points))
          [y.min, y.max].freeze
        end
      end

      # The values at 0 and 1.
      def ends = @ends ||= [call(0.0), call(1.0)].freeze

      # The same motion played backwards: 1 - f(1 - x).  An :in curve
      # becomes :out (Curve.db(d).reverse equals Curve.db(-d) on 0..1).
      # Composed curves are never #natural? (they extend with their end
      # slopes).
      def reverse
        f = self
        Curve.new(
          "#{@name}.reverse", kind: Curve.flip_kind(@kind), monotonic: @monotonic, key: [:reverse, key], cells: @cells,
          scalar: ->(x) { 1.0 - f.call(1.0 - x) },
          vector: ->(x) { 1.0 - f.map(1.0 - x) },
        )
      end

      # The curve leaning in (starting slowly): itself if :in or :linear,
      # the #reverse of an :out curve, and the first half of an :in_out
      # curve stretched to 0..1.
      def in
        case @kind
        when :in, :linear then self
        when :out then reverse
        else half(:in)
        end
      end

      # The curve leaning out (arriving gently); see #in.
      def out
        case @kind
        when :out, :linear then self
        when :in then reverse
        else half(:out)
        end
      end

      # The curve's #in form on the first half and its #out form on the
      # second, each at half size (Penner's in-out easing).
      def in_out
        @kind == :in_out ? self : Curve.halves(self.in, out, "#{@name}.in_out", :in_out)
      end

      # The #out form on the first half and the #in form on the second.
      def out_in
        Curve.halves(out, self.in, "#{@name}.out_in", :in_out)
      end

      # Feeds this curve's output into +other+ (anything Curve.from takes):
      # other(self(x)).
      #
      #     Curve[:sine] >> Curve.steps(8)    # a sine-shaped staircase
      def then(other)
        other = Curve.from(other)
        f = self
        Curve.new(
          "#{@name} >> #{other.name}", kind: @kind, monotonic: @monotonic && other.monotonic?,
          key: [:then, key, other.key],
          scalar: ->(x) { other.call(f.call(x)) },
          vector: ->(x) { other.map(f.map(x)) },
        )
      end
      alias >> then

      # Mixes this curve with +other+: (1 - +amount+) × self + +amount+ ×
      # other.
      #
      #     Curve[:linear].blend(:bounce, 0.5)   # half a bounce
      def blend(other, amount = 0.5)
        other = Curve.from(other)
        a = amount.to_f
        f = self
        Curve.new(
          "#{@name}.blend(#{other.name}, #{MB::M.sigfigs(a, 4)})", kind: @kind, monotonic: @monotonic && other.monotonic? && (0..1).cover?(a),
          key: [:blend, key, other.key, a],
          scalar: ->(x) { (1.0 - a) * f.call(x) + a * other.call(x) },
          vector: ->(x) { f.map(x) * (1.0 - a) + other.map(x) * a },
        )
      end

      # This curve in +count+ equal steps (see Curve.steps).
      def steps(count)
        Curve.steps(count, self)
      end

      # A value identifying the curve for #== and #hash (its name for
      # built-in curves; custom Procs are only equal to themselves).
      def key
        @key
      end

      def ==(other)
        other.is_a?(Curve) && other.key == key
      end
      alias eql? ==

      def hash
        [Curve, key].hash
      end

      def to_s
        @name
      end

      # Ruby code that rebuilds this curve (`Curve[:back, overshoot: 0.3]`,
      # `Curve[30.0]` for Curve.db, `Curve[[0.25, 0.1, 0.25, 1.0]]` for a
      # bezier, `Curve[:bounce].reverse`), or nil for curves that can't be
      # written that way (Procs, #then, #blend, #steps along another
      # curve).  Recipes and graph documents print curves with it.
      def to_ruby
        Curve.key_ruby(key)
      end

      # The code for a curve +key+ (see #to_ruby), or nil.
      def self.key_ruby(key)
        case key
        when Array
          return (key[1] if key[1].is_a?(String)) if key[0] == :points
          if key.length == 3 && key[0] == :steps && key[2].nil? && key[1].is_a?(Integer)
            return Curve.named(:steps, cycles: key[1]).key == key ? "Curve[:steps, cycles: #{key[1]}]" : nil
          end

          op, inner = key
          return nil unless key.length == 2 && %i[reverse in out in_out out_in].include?(op)
          text = key_ruby(inner)
          text && "#{text}.#{op}"

        when String
          m = key.match(/\A([a-z_0-9]+)(?:\((.*)\))?\z/)
          return nil unless m

          base = m[1]
          args = m[2]&.split(', ')
          if base == 'db' && args&.length == 1
            text = "Curve[#{args[0]}]"
            return Curve.db(Float(args[0])).key == key ? text : nil
          elsif base == 'bezier' && args&.length == 4
            return Curve.bezier(*args.map { |a| Float(a) }).key == key ? "Curve[[#{args.join(', ')}]]" : nil
          end

          begin
            named = Curve.named(base.to_sym)
          rescue ArgumentError
            return nil
          end
          options = named.instance_variable_get(:@options) || {}
          if args
            return nil unless args.length == options.length
            options = options.keys.zip(args.map { |a| Float(a) }).to_h
          end
          curve = Curve.named(base.to_sym, **options)
          return nil unless curve.key == key

          opts = options.empty? || Curve.named(base.to_sym).key == key ? '' : ", #{options.map { |k, v| "#{k}: #{v}" }.join(', ')}"
          "Curve[:#{base}#{opts}]"
        end
      rescue ArgumentError
        nil
      end

      def inspect
        "#<#{self.class.name} #{@name} (#{@kind})>"
      end

      # The opposite lean (:in <-> :out).
      def self.flip_kind(kind)
        { in: :out, out: :in }.fetch(kind, kind)
      end

      # Converts +value+ to a Curve over 0 to 1: a Curve (a drawn one's own
      # x become 0 to 1: Points#progress), a name (see .named), a Proc
      # (a scalar formula), a number (signed dB, like Envelope's +curve:+),
      # or four numbers (Curve.bezier).  nil stays nil.  +options+ go to
      # named curves.
      def self.from(value, **options)
        case value
        when nil then nil
        when Curve
          raise ArgumentError, "Options #{options} need a curve name, not a Curve (#{value})" unless options.empty?
          return value.progress unless value.unit || value.points && (value.x_unit || value.fit?)
          Reading.way(value)
        when Symbol, String then named(value, **options)
        when Proc then new(&value)
        when Numeric then db(value)
        when Array
          raise ArgumentError, "A list of curves (#{value.inspect}) goes where one curve per step is taken (tween's curve:), not here" if list?(value)
          raise ArgumentError, "A bezier curve needs four numbers (got #{value.inspect})" unless value.length == 4
          bezier(*value)
        when Hash then raise ArgumentError, "A curve drawn by its points is Curve[#{RubyValue.kwargs(value) rescue '0 => 0, 1 => 1'}]"
        else
          raise ArgumentError, "Expected a curve name, Curve, Proc, dB number, or bezier values (got #{value.inspect})"
        end
      end

      # True if +value+ is a list of curves, one per step (tween-curves-1,
      # 2026-11-04; see .list): an Array that isn't a bezier's numbers.
      # An Array of numbers only stays a bezier (.from), so per-step dB
      # curves go in as Curve.db(d) entries.
      def self.list?(value)
        value.is_a?(Array) && !value.all?(Numeric)
      end

      # Curves for a list of curve values (see .list?), one per step, e.g. a
      # tween's `curve: [:fast, :hold, Curve[:elastic, overshoot: 0.4]]`:
      # each entry anything .from takes (a bezier as its own Array of four
      # numbers).  +options+ (+overshoot:+, +cycles:+) go to every name in
      # the list, as with a single name (a name that takes none raises);
      # Curves and Procs are used as they are.  Returns a frozen Array of
      # Curves.
      def self.list(values, **options)
        raise ArgumentError, 'A list of curves needs at least one curve' if values.empty?

        options = options.compact
        if !options.empty? && values.none? { |v| v.is_a?(Symbol) || v.is_a?(String) }
          raise ArgumentError, "Options #{options} need curve names in the list (give each curve its options: Curve[:elastic, overshoot: 0.4])"
        end

        values.map { |v|
          raise ArgumentError, "A list of curves can't hold another list (got #{v.inspect})" if list?(v)
          v.is_a?(Symbol) || v.is_a?(String) ? named(v, **options) : from(v)
        }.freeze
      end

      # Returns the named curve (see the class description and NAMES),
      # with +options+ (+overshoot:+, +cycles:+) for the curves that take
      # them.  Names may end in _in, _out, _in_out, or _out_in.
      #
      # A name on its own is one Curve for the process, its tables built
      # once; the last few with options are kept too (the voices of a synth
      # turning one overshoot share its tables).
      def self.named(name, **options)
        name = name.to_sym
        options = options.compact
        return @plain_named[name] ||= build_named(name) if options.empty?

        key = [name, options].freeze
        if (c = @option_named[key]).nil?
          c = @option_named[key] = build_named(name, **options)
          @option_named.shift while @option_named.length > KEPT_CURVES
        end
        c
      end

      # Named curves kept with options (see .named).
      KEPT_CURVES = 16
      @plain_named = {}
      @option_named = {}

      # Builds the tables of the named curves a switch may turn to
      # (GraphNode::CurveShaper's integrals: 12 of 30 names have one, 1.3 MB
      # in all), once: 1 to 3 ms each, which a turn would take from the block
      # it lands in.
      def self.prepare_names
        @prepared ||= names.each { |n|
          c = named(n)
          c.slopes
          c.ends
          c.extent(GraphNode::CurveShaper::RANGE_POINTS)
          c.integral_table unless c.form
        }
        nil
      end

      def self.build_named(name, **options)
        if (builder = NAMES[name])
          return builder.call(**options)
        end

        if (m = name.to_s.match(/\A(.+?)_(in_out|out_in|in|out)\z/)) && (builder = NAMES[m[1].to_sym])
          return builder.call(**options).public_send(m[2].to_sym)
        end

        raise ArgumentError, "#{name.inspect} joins the points of a drawn curve by the ones beside them: Curve[0 => 0, 0.2 => 1, 1 => 0, curve: #{name.inspect}]" if Joiner::NAMES.include?(Joiner.named(name))
        raise ArgumentError, "Unknown curve #{name.inspect} (known: #{NAMES.keys.join(', ')}, with _in, _out, _in_out, or _out_in)"
      end

      private_class_method :build_named

      # Same as .named, or .from for anything else (e.g. Curve[curve_or_name]);
      # x => value pairs draw a curve by its points (Curve::Points).
      #
      #     Curve[0 => 0, 0.2 => 1, 0.6 => 0.3, 1 => 0]
      #     Curve[0 => [200.hz, :fast], 0.5 => [4000.hz, :slow], 1 => 200.hz]
      def self.[](value = NOT_GIVEN, **options)
        points = value.is_a?(Hash) ? value : options.reject { |k, _| k.is_a?(Symbol) }
        if points.empty? && !value.is_a?(Hash)
          raise ArgumentError, 'Curve[] takes a name (Curve[:smooth]) or points (Curve[0 => 0, 0.2 => 1, 1 => 0])' if value.equal?(NOT_GIVEN)
          return from(value, **options)
        end
        raise ArgumentError, "Curve[] takes a name or points, not both (got #{value.inspect} and #{points.inspect})" unless value.equal?(NOT_GIVEN) || value.is_a?(Hash)

        options = options.select { |k, _| k.is_a?(Symbol) } unless value.is_a?(Hash)
        extra = options.keys - [:curve]
        raise ArgumentError, "A drawn curve takes curve:, not #{extra.map { |k| "#{k}:" }.join(', ')} (its shape's options go with it: curve: Curve[:elastic, overshoot: 0.4])" unless extra.empty?
        drawn(points, **options)
      end

      NOT_GIVEN = Object.new.freeze
      private_constant :NOT_GIVEN

      # The Points through +points+; the last few are kept, so the voices of
      # a synth share the tables of one written in its block.
      def self.drawn(points, curve: nil)
        c = Points.new(points, curve: curve)
        # (one with a graph document's params prints their names: its own)
        return c if !c.key[1].is_a?(String) || c.points.flatten(2).any? { |v| GraphNode.build_param?(v) }
        kept = @drawn.delete(c.key) || c
        @drawn[c.key] = kept
        @drawn.shift while @drawn.length > KEPT_CURVES
        kept
      end
      @drawn = {}
      private_class_method :drawn

      # The names .named knows.
      def self.names
        NAMES.keys
      end

      # Joins +first+ (on 0..0.5) and +second+ (on 0.5..1) at half size.
      def self.halves(first, second, name, kind)
        Curve.new(
          name, kind: kind, monotonic: first.monotonic? && second.monotonic?, key: [:halves, first.key, second.key],
          scalar: ->(x) { x < 0.5 ? first.call(x * 2.0) * 0.5 : 0.5 + second.call(x * 2.0 - 1.0) * 0.5 },
          vector: ->(x) {
            y = Numo::DFloat.zeros(x.length)
            lo = x.lt(0.5)
            hi = ~lo
            y[lo] = first.map(x[lo] * 2.0) * 0.5 if lo.any?
            y[hi] = second.map(x[hi] * 2.0 - 1.0) * 0.5 + 0.5 if hi.any?
            y
          },
        )
      end

      private

      # The #in (or #out) part of an :in_out curve: its first (or second)
      # half stretched to 0..1.
      def half(which)
        f = self
        if which == :in
          Curve.new("#{@name}.in", kind: :in, monotonic: @monotonic, key: [:in, key],
                    scalar: ->(x) { f.call(x * 0.5) * 2.0 }, vector: ->(x) { f.map(x * 0.5) * 2.0 })
        else
          Curve.new("#{@name}.out", kind: :out, monotonic: @monotonic, key: [:out, key],
                    scalar: ->(x) { f.call(x * 0.5 + 0.5) * 2.0 - 1.0 }, vector: ->(x) { f.map(x * 0.5 + 0.5) * 2.0 - 1.0 })
        end
      end

      Kernels.register :curve_lookup, c: FastClip.method(:curve_lookup), ruby: Curve.method(:curve_lookup_ruby)
    end
  end
end

require_relative 'curve/library'
require_relative 'curve/joiner'
require_relative 'curve/points'
require_relative 'curve/handles'
require_relative 'curve/misread'
require_relative 'curve/reading'
