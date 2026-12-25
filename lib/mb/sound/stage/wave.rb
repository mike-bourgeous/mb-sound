module MB
  module Sound
    module Stage
      # What a thick scope shows of the latest sound: from where the wave goes
      # up through zero, so that a steady note stands still, about three
      # cycles of it, magnified by whole doublings when it is quiet.  Keeps
      # its magnification from picture to picture, so one per scope.
      class Wave
        # Samples shown, the fewest that hold CYCLES of the wave.
        SPANS = [256, 512, 1024, 2048].freeze
        CYCLES = 2.5

        # The most a quiet sound is magnified.
        MOST = 16

        attr_reader :zoom

        def initialize
          @zoom = 1
          @span = SPANS.last
        end

        # The part of +channels+ (SFloats, the latest samples; nil or empty
        # for none) to draw, as an SFloat of -1..1.
        def of(channels)
          x = channels && !channels.empty? ? channels.reduce { |a, b| a + b } / channels.length : nil
          return @flat ||= Numo::SFloat.zeros(64).freeze if x.nil? || x.length < 64

          low, high = x.minmax
          return @flat ||= Numo::SFloat.zeros(64).freeze unless low.finite? && high.finite? && high - low > 1e-4

          peak = [low.abs, high.abs].max

          magnify(peak)
          at, cycle = start(x, low)
          @span = SPANS.find { |n| n >= cycle * CYCLES } || SPANS.last if cycle
          n = [@span, x.length].min
          at = [at, x.length - n].min
          (x[at...(at + n)] * @zoom).dup
        end

        private

        # Twice as large when it would still fit with room, half when it no
        # longer does (between the two it stays).
        def magnify(peak)
          @zoom /= 2 while @zoom > 1 && peak * @zoom > 1.0
          @zoom *= 2 while @zoom < MOST && peak * @zoom < 0.4
        end

        # [the first sample at or above zero after the wave was well below it,
        # the cycle's length in samples or nil].
        def start(x, low)
          ups = ((x[0..-2] < 0) & (x[1..] >= 0)).where.to_a
          deep = (x < low * 0.4).where.to_a
          return [0, nil] if ups.empty? || deep.empty?

          from = 0
          found = []
          ups.each do |i|
            d = deep.bsearch { |v| v >= from }
            next unless d && d <= i
            found << i + 1
            from = i + 1
            break if found.length > 8
          end
          return [0, nil] if found.empty?
          [found.first, found.length > 1 ? (found.last - found.first) / (found.length - 1.0) : nil]
        end
      end
    end
  end
end
