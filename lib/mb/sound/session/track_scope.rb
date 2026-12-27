module MB
  module Sound
    class Session
      # The last samples of one player as it reaches the mix (after its fades,
      # level, and pan), for a picture of it (`plot :bass`; Plot::TrackSound).
      # The render thread adds; any other thread reads, at worst a few samples of
      # two buffers.
      class TrackScope
        # Samples kept (170 ms at 48 kHz).
        SIZE = 8192

        # How far back #latest looks for a rising zero crossing (a 25 Hz period).
        BACK = 2000

        attr_reader :name

        def initialize(name, channels)
          @name = name
          @rings = Array.new(channels) { Numo::SFloat.zeros(SIZE) }
          @ends = Array.new(channels, nil)
        end

        # The render thread: +length+ samples of channel +c+ of player +name+ from
        # session frame +frame+, times +ramp+ (Samples or nil).  Two players of one
        # name (one fading out) add up.
        def add(name, c, data, frame, length, ramp)
          return if name != @name || length <= 0 || length > SIZE
          ring = @rings[c] or return
          data = Numo::SFloat.cast(data) unless data.is_a?(Numo::SFloat)
          stop = frame + length
          was = @ends[c]
          clear(ring, was && was > stop - SIZE ? was : stop - SIZE, stop) if was.nil? || stop > was
          at = frame % SIZE
          first = MB::M.min(length, SIZE - at)
          put(ring, at, data, 0, first, ramp)
          put(ring, 0, data, first, length - first, ramp) if first < length
          @ends[c] = stop if was.nil? || stop > was
        end

        # Samples added so far (the most of any channel's end), or nil.
        def heard = @ends.compact.max

        # The newest +count+ samples of each channel (new SFloats), from a rising
        # zero crossing of the first where one is near, so that a steady sound
        # stands still.  Nil where nothing was added lately before session frame
        # +now+: a player that is muted, stopped, or gone adds nothing.
        def latest(count, now)
          stop = heard or return nil
          return nil if now - stop > SIZE / 2
          count = count.clamp(2, SIZE - BACK)
          Kernels.circular_read(@rings[0], (stop - count - BACK) % SIZE, count + BACK, w = Numo::SFloat.zeros(count + BACK))
          from = BACK
          from -= 1 while from > 0 && !(w[from - 1] < 0 && w[from] >= 0)
          from = BACK if from == 0
          @rings.map { |r|
            out = Numo::SFloat.zeros(count)
            Kernels.circular_read(r, (stop - count - BACK + from) % SIZE, count, out)
            out
          }
        end

        # What a Session has of it: one player watched at a time.
        module Watching
          # Keeps what player +name+ adds to the mix from now on; returns the
          # TrackScope.
          def watch_track(name) = @track_scope = TrackScope.new(name, @channels)

          # Stops keeping +scope+, unless another is watched by now.
          def unwatch_track(scope)
            @track_scope = nil if @track_scope.equal?(scope)
          end
        end

        private

        def clear(ring, from, to)
          a = from % SIZE
          n = to - from
          first = MB::M.min(n, SIZE - a)
          Kernels.fill_range(ring, a, a + first, 0)
          Kernels.fill_range(ring, 0, n - first, 0) if first < n
        end

        def put(ring, at, data, from, length, ramp)
          return if from == 0 && Kernels.add_at(ring, at, data, length, ramp)
          d = data[from...(from + length)]
          d = d * ramp[from...(from + length)] if ramp
          ring[at...(at + length)] = ring[at...(at + length)] + d
        end
      end
    end
  end
end
