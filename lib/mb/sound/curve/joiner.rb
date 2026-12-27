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
      module Joiner
        NAMES = %i[through].freeze

        # Other words for them (what prints and saves is the name).
        ALIASES = { spline: :through }.freeze

        # How much steeper than its stretch an end's slope may be and still
        # never pass a point.
        LIMIT = 3.0

        module_function

        # +shape+, by its name here where it is one of ALIASES or a String.
        def named(shape)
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
            :through, monotonic: true, slopes: [a, b], key: [:through, a, b],
            scalar: ->(u) { Gesture.hermite(u, a, b) },
            vector: ->(u) {
              u2 = u * u
              u3 = u2 * u
              (u2 * 3 - u3 * 2) + (u3 - u2 * 2 + u) * a + (u3 - u2) * b
            }
          )
        end

        # The curve of every stretch (nil for a straight line).  +xs+ are the
        # points' x, +rises+ each stretch's rise in its own scale (octaves, dB,
        # or plain), +jumps+ true at the points with a jump, and +kinds+ each
        # stretch's curve as given (one of NAMES, a Curve, or nil for a line).
        # With +looped+ the last stretch is beside the first.
        def curves(xs, rises, jumps, kinds, looped: false)
          return kinds unless kinds.include?(:through)

          n = kinds.length
          widths = xs.each_cons(2).map { |a, b| b - a }
          at = lambda { |k| # the slope at point k, or nil where nothing is beside it
            next nil if jumps[k]
            left = k > 0 ? k - 1 : (looped ? n - 1 : nil)
            right = k < n ? k : (looped ? 0 : nil)
            next nil if left.nil? || right.nil?
            before = rises[left] / widths[left]
            after = rises[right] / widths[right]
            if kinds[left] != :through
              # (a held stretch jumps at its end: nothing to see across it)
              next held?(kinds[left]) ? nil : end_slope(kinds[left], before, 1)
            end
            next end_slope(kinds[right], after, 0) if kinds[right] != :through
            slope(before, widths[left], after, widths[right])
          }
          kinds.each_with_index.map { |kind, k| kind == :through ? through(widths[k], rises[k], at.(k), at.(k + 1)) : kind }
        end

        # True for a curve that stays where it starts until its end.
        def held?(curve) = !curve.nil? && curve.call(0.999) == curve.call(0.0)

        # The slope at an end of a stretch along +curve+ whose straight line has
        # slope +line+.
        def end_slope(curve, line, side) = curve.nil? ? line : line * curve.slopes[side]
      end
    end
  end
end
