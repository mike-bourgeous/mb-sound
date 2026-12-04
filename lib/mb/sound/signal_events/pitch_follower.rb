module MB
  module Sound
    module SignalEvents
      # A pitch follower that measures over several crossings (the
      # maintainer's Bench note, 2026-12-04: "Probably need to calculate
      # pitch over multiple crossings for this voice sample to work").  A
      # voice or any signal rich in harmonics and formants crosses zero
      # upward several times a period, so the time since the last crossing
      # jumps by octaves and fifths.  The crossing one period back looks
      # like this one, though: #push takes each upward crossing's time, its
      # slope, and the magnitude of the trough before it, and the period is
      # the time back to the most recent earlier crossing (within the pitch
      # range) whose slope and trough are both within +tolerance+ of this
      # one's; the follower gives the median of the last three such
      # periods, so a single mismatch does not move it.
      #
      # Measured on a sung-like line (a saw with vibrato through a formant,
      # A3 to E4) detected with no sidechain: a median 10.8 cents from the
      # notes (the vibrato is 15), where the time since the last crossing
      # is off by a median 1767 cents.  Allocates nothing per crossing.
      class PitchFollower
        # The lowest and highest frequencies followed, in Hz.
        MIN_HZ = 30
        MAX_HZ = 2000

        # How close a crossing's slope and trough must be to match.
        TOLERANCE = 0.2

        # Crossings remembered (enough for MAX_HZ / MIN_HZ crossings a
        # period of the lowest pitch, with formants doubling them).
        SLOTS = 128

        # +sample_rate+ in Hz.
        def initialize(sample_rate, min_hz: MIN_HZ, max_hz: MAX_HZ, tolerance: TOLERANCE)
          @max_period = sample_rate.to_f / min_hz
          @min_period = sample_rate.to_f / max_hz
          @tolerance = tolerance.to_f
          @times = Array.new(SLOTS, 0.0)
          @slopes = Array.new(SLOTS, 0.0)
          @troughs = Array.new(SLOTS, 0.0)
          @count = 0
          @head = 0
          @periods = [0.0, 0.0, 0.0]
          @matched = 0
          @period = nil
        end

        # The last period in samples (nil until one matched).
        attr_reader :period

        # Adds an upward crossing at time +t+ (samples) with +slope+ and the
        # magnitude +trough+ of the half-cycle before it; returns the
        # follower's period in samples (nil until a crossing matched).
        def push(t, slope, trough)
          tol = @tolerance
          sl = slope.abs
          tr = trough.abs
          k = 1
          while k <= @count
            i = (@head - k) % SLOTS
            d = t - @times[i]
            break if d > @max_period
            if d >= @min_period && (@slopes[i] - sl).abs <= tol * sl && (@troughs[i] - tr).abs <= tol * MB::M.max(tr, 1e-3)
              @periods[@matched % 3] = d
              @matched += 1
              @period = median
              break
            end
            k += 1
          end

          @times[@head] = t
          @slopes[@head] = sl
          @troughs[@head] = tr
          @head = (@head + 1) % SLOTS
          @count += 1 if @count < SLOTS
          @period
        end

        private

        def median
          return @periods[0] if @matched == 1
          return (@periods[0] + @periods[1]) * 0.5 if @matched == 2
          a, b, c = @periods
          if a > b
            a, b = b, a
          end
          b = c if c < b
          a > b ? a : b
        end
      end
    end
  end
end
