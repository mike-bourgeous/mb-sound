module MB
  module Sound
    module SignalEvents
      # A period measured over several crossings: the time the last +n+
      # cycles took, divided by +n+ (a pitch follower that averages away
      # the jitter a single cycle's period has on voices and noisy
      # signals).  #push takes each event's fractional time (samples) and
      # returns the period in samples once +n+ cycles have passed (nil
      # before).  Allocates nothing per event.
      class Cycles
        attr_reader :n

        def initialize(n)
          n = Integer(n)
          raise ArgumentError, "cycles must be a whole number of 1 or more (got #{n})" if n < 1
          @n = n
          @times = Array.new(n + 1, 0.0)
          @count = 0
          @head = 0
        end

        # Adds the time +t+ of the next event; returns the period or nil.
        def push(t)
          size = @n + 1
          @times[@head] = t
          @head = (@head + 1) % size
          @count += 1 if @count < size
          return nil if @count < size
          # (@head is now the oldest of the n + 1 times)
          span = t - @times[@head]
          span > 0 ? span / @n : nil
        end

        # Forgets the times pushed so far.
        def reset
          @count = 0
          @head = 0
          self
        end
      end
    end
  end
end
