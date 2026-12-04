module MB
  module Sound
    module SignalEvents
      # Impulses waiting to be played: a ring of absolute output positions
      # that events add to (one-sample impulses with #add_at, band-limited
      # ones with #add_sinc) and that #render copies out buffer by buffer,
      # clearing what it played.  The one impulse placer of signal events:
      # GraphNode::SignalDetector's impulse outputs and
      # GraphNode::SpeakerCone's flap, pop, stop, and slip trains use it.
      # Grows by itself when an impulse lands further ahead than it holds.
      # Impulses add up in single precision, the precision of the output
      # buffers.
      class ImpulseRing
        # Half the width of a band-limited impulse's windowed sinc, in
        # samples (the sinc spans 2 * HALF_WIDTH + 1 samples).
        HALF_WIDTH = 8

        # The band-limited impulse's cutoff as a fraction of the Nyquist
        # frequency (a little below it, so the windowed sinc's transition
        # band stays mostly below Nyquist).
        CUTOFF = 0.9

        # The next output position #render plays.
        attr_reader :base

        def initialize
          @ring = Numo::SFloat.zeros(256)
          @mask = 255
          @base = 0     # (the next output position to render)
          @last = -1    # (the last position holding anything)
        end

        # True if an impulse waits at or after #base.
        def pending?
          @last >= @base
        end

        # Adds +height+ at output position +pos+ (an Integer, at least
        # #base).
        def add_at(pos, height)
          ensure_room(pos - @base + 1)
          k = pos & @mask
          @ring[k] = @ring[k] + height
          @last = pos if pos > @last
        end

        # Adds a Blackman-windowed sinc centered at +c+ (a fractional output
        # position, at least #base + HALF_WIDTH), normalized so its samples
        # sum to +height+.
        def add_sinc(c, height)
          w = HALF_WIDTH
          fc = CUTOFF
          first = (c - w).ceil
          last = (c + w).floor
          ensure_room(last - @base + 1)
          # (two passes: the sum, then the scaled taps; no Array)
          sum = 0.0
          k = first
          while k <= last
            sum += tap(k - c, w, fc)
            k += 1
          end
          scale = height / sum
          k = first
          while k <= last
            m = k & @mask
            @ring[m] = @ring[m] + tap(k - c, w, fc) * scale
            k += 1
          end
          @last = last if last > @last
        end

        # Copies positions #base...(#base + +length+) into +buf+ (from its
        # start), clears them in the ring, and moves #base past them.
        # Returns +buf+.
        def render(buf, length)
          if @last < @base
            BufferHelper.fill(buf, 0, 0, length)
          else
            ensure_room(length)
            cap = @ring.length
            pos = @base & @mask
            # (Kernels.copy_range copies without Numo views: no objects
            # per buffer for an SFloat output)
            if pos + length <= cap
              copy(buf, 0, pos, length)
              BufferHelper.fill(@ring, 0, pos, pos + length)
            else
              first = cap - pos
              copy(buf, 0, pos, first)
              BufferHelper.fill(@ring, 0, pos, cap)
              copy(buf, first, 0, length - first)
              BufferHelper.fill(@ring, 0, 0, length - first)
            end
          end
          @base += length
          buf
        end

        private

        # Copies +n+ ring samples from +from+ to +buf+ at +at+.
        def copy(buf, at, from, n)
          Kernels.copy_range(buf, at, @ring, from, n) || (buf[at...(at + n)] = @ring[from...(from + n)])
        end

        # Grows the ring to hold positions @base...(@base + need).
        def ensure_room(need)
          cap = @ring.length
          return if need <= cap
          new_cap = cap
          new_cap <<= 1 while new_cap < need
          grown = Numo::SFloat.zeros(new_cap)
          cap.times do |i|
            p = @base + i
            grown[p & (new_cap - 1)] = @ring[p & @mask]
          end
          @ring = grown
          @mask = new_cap - 1
        end

        def tap(x, w, fc)
          s = x == 0 ? fc : Math.sin(Math::PI * fc * x) / (Math::PI * x)
          u = (x + w) / (2.0 * w)
          s * (0.42 - 0.5 * Math.cos(2 * Math::PI * u) + 0.08 * Math.cos(4 * Math::PI * u))
        end
      end
    end
  end
end
