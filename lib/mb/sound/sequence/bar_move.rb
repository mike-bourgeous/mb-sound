module MB
  module Sound
    module Sequence
      # How far a move given in bars is (`turn :pad, cutoff: 4000, over: 8`, a
      # fade over 4 bars): the bars that have run since its first frame, by the
      # rows its clock writes down (Bends), over the bars it takes.  So it
      # arrives on its bar whatever the tempo, a ramp of it, or the meter does
      # on the way, it goes on from where it is when they change, `pause` holds
      # it, and a seek doesn't move it.
      #
      # Between two bends that is a straight line, first + (x - start) * step at
      # the start of frame x: the same numbers for any buffer size, and what the
      # ramp kernels take.  A move in seconds has a number of frames instead.
      class BarMove
        # The frame it starts on (nil until #from).
        attr_reader :start

        # The line that #line found: where it would be at #start, how much it
        # moves a frame, and the first frame at whose start it has arrived.
        attr_reader :first, :step, :arrival

        # A move over +amount+ bars (or whole notes: +unit+ :notes_run) of
        # +clock+ (a Transport).
        def initialize(clock, amount, unit: :bars_run, start: nil)
          @clock = clock
          @amount = amount.to_r
          @unit = unit
          @start = start
          @origin = @row = nil
        end

        # The same move from frame +start+ on.
        def from(start) = BarMove.new(@clock, @amount, unit: @unit, start: start)

        # The same move over +part+ of its length.
        def scaled(part) = BarMove.new(@clock, @amount * part.to_r, unit: @unit, start: @start)

        # How far it is at the start of frame +x+, 0.0 to 1.0, asked in any
        # order and from any thread; a frame to come as if nothing is typed
        # meanwhile (Transport#position).
        def at(x)
          return 0.0 if x <= @start
          ((@clock.position(x, unit: @unit) - origin) / @amount).to_f.clamp(0.0, 1.0)
        end

        # Finds the #first, #step, and #arrival in effect at the start of frame
        # +x+ (after #start), and returns how many of the +n+ frames from there
        # on share them.  For the thread that renders.
        def line(x, n)
          a = x - 1
          row = @clock.bends.holds(a, a + n)
          return n if row && row.equal?(@row) && a >= @since && a + n <= @straight

          @clock.pieces(a...(a + n), unit: @unit) do |from, to, ran, step|
            next if to < x
            set_line(from, ran, step)
            keep_line(row, a, from)
            return to.floor - a
          end
        end

        # How far it is at the start of each of the +n+ frames from +x+ on: a
        # DFloat of 0.0 to 1.0, 1.0 from its #arrival on.
        def progress(x, n)
          return along(x, n) if x > @start && line(x, n) == n && @arrival >= x + n

          out = Numo::DFloat.zeros(n)
          i = MB::M.max(@start + 1 - x, 0)
          while i < n
            c = line(x + i, n - i)
            out[i...(i + c)] = along(x + i, c)
            return out.tap { out[MB::M.max(@arrival - x, 0)..] = 1.0 } if @arrival < x + i + c
            i += c
          end
          out
        end

        # The frame at whose start it has arrived if that is before +limit+,
        # looking from frame +x+ on (+x+ itself if it had by then), else nil.
        def arrival_in(x, limit)
          x = MB::M.max(x, @start + 1)
          while x < limit
            c = line(x, limit - x)
            return MB::M.max(@arrival, x) if @arrival < x + c
            x += c
          end
          nil
        end

        private

        # The +n+ places from +x+ on along the line.
        def along(x, n) = (Numo::DFloat.new(n).seq(x - @start).inplace * @step + @first).not_inplace!

        # What had run at #start: kept once that frame was played.
        def origin
          return @origin if @origin
          at = @clock.position(@start, unit: @unit)
          @origin = at if @start <= @clock.bends.to
          at
        end

        def set_line(from, ran, step)
          first = (ran - origin - (from - @start) * step) / @amount
          step /= @amount
          @arrival = step > 0 ? @start + ((1 - first) / step).ceil : Float::INFINITY
          @arrival = @start if step == 0 && first >= 1
          @first = first.to_f
          @step = step.to_f
        end

        # Keeps the line while +row+ is the clock's last, from +from+ up to where
        # its meter changes next after frame +a+.
        def keep_line(row, a, from)
          @row = row
          @since = from
          return if row.nil?
          m = @unit == :bars_run && row.moves? && row.meters.length > 1 ? row.meters.find { |e| e.pos > row.pos_at(a) } : nil
          @straight = m ? row.frame + (m.pos - row.pos) / row.step : Float::INFINITY
        end
      end
    end
  end
end
