module MB
  module Sound
    class Curve
      # What joins the points of a drawn curve (Points) where the way from one
      # to the next depends on the points beside them.
      #
      # A joiner makes one stretch's Curve (0 to 1) from the stretch and at most
      # one point past each of its ends; a plain Curve is a joiner that doesn't
      # look.  Its names (NAMES) go where a stretch's shape goes, in a point or
      # for all of the curve:
      #
      #     Curve[0 => 0, 0.2 => 1, 0.6 => 0.3, 1 => 0, curve: :through]
      #     Curve[0 => 0, 0.2 => 1, 0.6 => [0.3, :hold], 1 => 0, curve: :through]
      #
      # :through goes smoothly through the points and never past them: a cubic
      # whose slope at a point is the weighted harmonic mean of the straight
      # lines on both sides (Fritsch and Butland), 0 at a turning point.  It is
      # the line that knob gestures play (Dynamics::Transfer.pchip_slopes).
      # Beside a stretch of another kind it takes that one's slope, so there is
      # no corner; it looks at nothing across a jump.  A point that moves changes
      # four stretches at most.
      #
      # A joint is all of this as one number (Curve.join, Join): 0 held, 0.5
      # straight, 1 :through, and everything between, never past a point.  It
      # turns while a sound plays (Handles).
      #
      #     Curve[0 => 0, 0.2 => 1, 0.6 => 0.3, 1 => 0, curve: Curve.join(0.7)]
      module Joiner
        NAMES = %i[through].freeze

        # Other words for them (what prints and saves is the name).
        ALIASES = { spline: :through }.freeze

        # How much steeper than its stretch an end's slope may be and still
        # never pass a point.
        LIMIT = 3.0

        module_function

        # The joints that have a name of their own.
        JOINTS = { hold: 0.0, linear: 0.5, through: 1.0 }.freeze

        # How far, as power, the steps of a wave fall over the held half of a joint
        # (.line).  Fitted: the harmonics above the 8th of eight
        # random points fall by 2.7 to 4.3 dB in each quarter of that half (with
        # the line coming in as the joint turns, by 1, 2, 3, and 9).
        LINES = 0.014

        # +shape+, by its name here where it is one of ALIASES or a String, and
        # a Join at one of JOINTS by that.
        def named(shape)
          return JOINTS.key(shape.joint) || shape if shape.is_a?(Join)
          return shape unless shape.is_a?(Symbol) || shape.is_a?(String)
          s = ALIASES.fetch(shape.to_sym, shape.to_sym)
          NAMES.include?(s) ? s : shape
        end

        # The slope where straight lines of slopes +d0+ over +h0+ and +d1+ over
        # +h1+ meet.
        def slope(d0, h0, d1, h1)
          return 0.0 if d0 * d1 <= 0
          w0 = 2 * h1 + h0
          w1 = h1 + 2 * h0
          (w0 + w1) / (w0 / d0 + w1 / d1)
        end

        # The Curve of a stretch +h+ wide that rises by +dy+, with slopes +m0+
        # and +m1+ at its ends (nil: the straight line's), or nil for a line.
        def through(h, dy, m0, m1)
          return nil if dy == 0
          a, b = [m0, m1].map { |m| m.nil? ? 1.0 : (h * m / dy).clamp(0.0, LIMIT) }
          return nil if a == 1 && b == 1
          Curve.new(
            :through, monotonic: true, slopes: [a, b], key: [:through, a, b], form: [:poly, [0.0, a, 3 - 2 * a - b, a + b - 2]],
            scalar: ->(u) { Gesture.hermite(u, a, b) },
            vector: ->(u) {
              u2 = u * u
              u3 = u2 * u
              (u2 * 3 - u3 * 2) + (u3 - u2 * 2 + u) * a + (u3 - u2) * b
            }
          )
        end

        # The joint of a stretch joined by +kind+ (as .curves takes them), or nil
        # for a shape that isn't one.
        def joint(kind)
          case kind
          when nil then 0.5
          when :through then 1.0
          when Join then kind.joint
          when Curve then 0.0 if held?(kind)
          end
        end

        # What joins two points at joint +j+, as .curves takes it.
        def kind(j)
          case j
          when 0 then Curve.named(:hold)
          when 0.5 then nil
          when 1 then :through
          else Join.new(j)
          end
        end

        # How much of its line a stretch at joint +j+ goes along before it jumps
        # the rest at its end: 0 held, 1 from straight on.
        # Between them the line comes in so that what is heard of the steps, the
        # top of a wave, falls by as many dB for each bit of the turn.
        def line(j) = j >= 0.5 ? 1.0 : 1 - Math.sqrt((LINES**(2 * j) - LINES) / (1 - LINES))

        # How far its ends have turned from the line to the slope that both sides
        # of a point share: 0 up to straight, 1 :through.
        def bend(j) = j > 0.5 ? 2 * j - 1 : 0.0

        def between(a, b, t) = t == 0 ? a : t == 1 ? b : a + (b - a) * t

        # The curve of every stretch (nil for a straight line).  +xs+ are the
        # points' x, +rises+ each stretch's rise in its own scale (octaves, dB,
        # or plain), +jumps+ true at the points with a jump, and +kinds+ each
        # stretch's curve as given (one of NAMES, a Curve, a Join, or nil for a
        # line).  With +looped+ the last stretch is beside the first.
        def curves(xs, rises, jumps, kinds, looped: false)
          return kinds if kinds.none? { |k| k == :through || k.is_a?(Join) }

          joints = kinds.map { |k| joint(k) }
          kinds.each_with_index.map { |kind, k|
            next kind unless kind == :through || kind.is_a?(Join)
            next partly(line(joints[k])) if joints[k] < 0.5
            through(xs[k + 1] - xs[k], rises[k], *ends(k, xs, rises, jumps, joints, looped) { |other, slope, side| end_slope(kinds[other], slope, side) })
          }
        end

        # The slopes at both ends of stretch +k+, which bends (nil: its own
        # line's), from +joints+ (nil where a stretch isn't joined by one: the
        # block gives its slope at that side, from its index and its line's).
        def ends(k, xs, rises, jumps, joints, looped, &)
          [end_of(k, 0, xs, rises, jumps, joints, looped, &), end_of(k, 1, xs, rises, jumps, joints, looped, &)]
        end

        # The slope of stretch +k+ at its start or end (+side+ 0 or 1): from its
        # own line's to the one it finds at that point, as far as it bends.
        def end_of(k, side, xs, rises, jumps, joints, looped)
          p = k + side
          return nil if jumps[p]
          n = joints.length
          other = side == 0 ? k - 1 : k + 1
          other %= n if looped
          return nil if other < 0 || other >= n
          w = xs[k + 1] - xs[k]
          v = xs[other + 1] - xs[other]
          own = rises[k] / w
          theirs = rises[other] / v
          j = joints[other]
          seen = if j.nil? then yield(other, theirs, 1 - side)
                 elsif bend(j) > 0 then between(theirs, side == 0 ? slope(theirs, v, own, w) : slope(own, w, theirs, v), bend(j))
                 # (it comes to the point by a jump, all of it or in part: that
                 # much of it isn't seen)
                 elsif side == 0 then between(own, theirs, line(j))
                 else theirs * line(j)
                 end
          between(own, seen, bend(joints[k]))
        end

        # A cycle through points at +xs+ and +ys+ (plain numbers, no jumps),
        # each going on to the next by its joint and the last to the first a
        # cycle later, as the polynomials of Points#polynomials.
        def polynomials(xs, ys, joints)
          n = xs.length
          xs = xs + [xs[0] + 1]
          rises = Array.new(n) { |k| ys[(k + 1) % n] - ys[k] }
          jumps = []
          Array.new(n) { |k|
            w = xs[k + 1] - xs[k]
            dy = rises[k]
            next [xs[k], w, [ys[k], dy * line(joints[k])]] if joints[k] <= 0.5 || dy == 0
            a, b = ends(k, xs, rises, jumps, joints, true).map { |m| (w * m / dy).clamp(0.0, LIMIT) }
            [xs[k], w, [ys[k], dy * a, dy * (3 - 2 * a - b), dy * (a + b - 2)]]
          }
        end

        # The Curve of a stretch that goes along +part+ of its line, and jumps
        # the rest at its end.
        def partly(part)
          Curve.new(
            :partly, monotonic: true, slopes: [part, part], key: [:partly, part],
            scalar: ->(u) { u >= 1 ? 1.0 : u * part },
            vector: ->(u) { (u * part).tap { |y| (y[u.ge(1)] = 1.0) if u.length > 0 && u.max >= 1 } }
          )
        end

        # True for a curve that stays where it starts until its end.
        def held?(curve) = !curve.nil? && curve.call(0.999) == curve.call(0.0)

        # The slope at an end of a stretch along +curve+ whose straight line has
        # slope +line+.
        def end_slope(curve, line, side) = curve.nil? ? line : line * curve.slopes[side]
      end

      # A joint between two points of a drawn curve (Curve.join).  By itself, on
      # the way from one value to another (a glide), nothing is beside it: from
      # straight on it is a line.
      class Join < Curve
        # 0 held, 0.5 straight, 1 smooth through the points.
        attr_reader :joint

        def initialize(joint)
          @joint = joint
          part = Joiner.line(joint)
          super(
            "join(#{joint})", monotonic: true, slopes: [part, part],
            scalar: ->(u) { u >= 1 ? 1.0 : u * part }, vector: ->(u) { Joiner.partly(part).map(u) }
          )
        end

        def to_ruby = "Curve.join(#{RubyValue.to_ruby(@joint)})"
        alias inspect to_ruby
      end

      # A joint: what joins a point of a drawn curve to the next, as one number.
      # 0 holds the point's value and jumps to the next, 0.5 is a straight line,
      # 1 goes smoothly through the points (`:through`); between them the jump
      # gets smaller as the line rises, then the line bends.  No value ever
      # passes a point.
      #
      #     Curve[0 => 0, 0.2 => 1, 0.6 => 0.3, 1 => 0, curve: Curve.join(0.7)]
      #     Curve[0 => 0, 0.2 => [1, Curve.join(0.2)], 1 => 0]
      #
      # Each is a knob while the curve plays (`help :curves`).
      def self.join(joint)
        n = GraphNode.build_setting(joint)
        unless n.is_a?(Numeric) && !n.is_a?(Decibels) && n.real? && n >= 0 && n <= 1
          raise ArgumentError, "Curve.join is a number from 0 (held) over 0.5 (straight) to 1 (smooth through the points) (got #{joint.inspect})"
        end
        Join.new(n.to_f)
      end
    end
  end
end
