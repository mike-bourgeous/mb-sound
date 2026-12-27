module MB
  module Sound
    class Curve
      # A curve drawn by its points, made with Curve[x => value]:
      #
      #     Curve[0 => 0, 0.2 => 1, 0.6 => 0.3, 1 => 0]               # straight lines between them
      #     Curve[0 => 0, 0.2 => 1, 1 => 0, curve: :smooth]           # one shape for every stretch
      #     Curve[0 => 0, 0.2 => 1, 1 => 0, curve: [:fast, :sharp]]   # one per stretch, in turn
      #     Curve[0 => 1, 0.25 => [1, -1], 1 => -1]                   # a jump: arrives at 1, leaves from -1
      #     Curve[0 => 200.hz, 1 => 4000.hz]                          # values in Hz, even in pitch
      #
      # Both numbers are read as typed: x from the first point to the last
      # (#domain), and the values the curve gives (named curves go from 0 to
      # 1 instead).  Before the first point and after the last it holds
      # theirs.  At a jump it gives the second value.
      #
      # Values are all plain numbers or all in one unit (#unit), which says
      # how a stretch runs, as for GraphNode#around: frequencies (:hz) move
      # evenly in pitch and give Hz, Decibels (:db) evenly in dB and give a
      # gain, and octaves (:oct) give octaves.
      #
      # +curve:+ is Clip#tween's: anything Curve.from takes for every
      # stretch, or a list with one for each, starting over when it is
      # shorter.
      #
      # What takes a curve as the way from one value to another (a glide, a
      # tween, a fade; Curve.from) has it over 0 to 1 (#progress), whatever
      # its own x are; GraphNode#ease, GraphNode#around, and
      # GraphNode#tremolo read its x as typed.
      #
      #     220.hz.saw.lp4(1.bar.hz.phasor.aease(Curve[0 => 200.hz, 0.2 => 3000.hz, 1 => 200.hz]))   # a drawn LFO
      #     v.hz.saw.lp4(v.keytrack.around(800.hz, 1.oct, curve: Curve[-2 => -1, 0 => 0, 2 => 0.5])) # key scaling
      class Points < Curve
        # What the units are called in messages.
        UNITS = { hz: 'Hz', db: 'dB', oct: 'octaves' }.freeze

        # Table cells over the curve for the antialiased shaper, the first
        # where every point falls on a cell's edge (quarters and eighths,
        # thousandths, thirds, sevenths), else the first.
        CELLS = [4096, 4000, 4800, 5040].freeze

        # A stretch from (+x+, +y+), +width+ wide, moving by +rise+ along
        # +curve+ (nil for a straight line); with +log+, by e ** +rise+.
        # It is entered at +edge+ (.edge_of).
        Stretch = Struct.new(:x, :y, :width, :rise, :curve, :log, :edge) do
          def at(v)
            return y + rise * (v - x) / width unless curve || log
            t = (v - x) / width
            t = curve.call(t < 0 ? 0.0 : t) if curve
            log ? y * Math.exp(rise * t) : y + rise * t
          end

          def map(v)
            return (v - x) * rise / width + y unless curve || log
            t = (v - x) / width
            t = curve.map(t.clip(0.0, 1.0)) if curve
            log ? Numo::NMath.exp(t * rise) * y : t * rise + y
          end
        end

        # The points as typed, left to right: [[x, value], ...] (a jump's
        # value is a pair).
        attr_reader :points

        # The points as numbers: [[x, the value arrived at, the value left
        # from], ...] (Hz for :hz, gains for :db).
        attr_reader :rows

        # The x of the first point and the last (a Range of Floats).
        attr_reader :domain

        # :hz, :db, or :oct, or nil for plain numbers.
        attr_reader :unit

        # The curve through +points+ (a Hash of x to value, or [x, value]
        # rows); see the class description.
        def initialize(points, curve: nil)
          raise ArgumentError, 'A drawn curve needs at least one point (Curve[0 => 0, 1 => 1])' if points.empty?

          read = points.map { |x, v| [Points.number(x), x, v] }
          read = read.each_with_index.sort_by { |(x, _, _), i| [x, i] }.map(&:first)
          read.each_cons(2) do |a, b|
            next unless a[0] == b[0]
            raise ArgumentError, "A drawn curve has x #{a[1].inspect} twice (a jump there is #{a[1].inspect} => [arriving, leaving])"
          end

          @points = read.map { |_, x, v| [x, v.is_a?(Array) ? v.dup.freeze : v].freeze }.freeze
          values = read.map { |x, _, v| [x, *Points.pair(v)] }
          units = values.flat_map { |_, a, b| [a[0], b[0]] }.uniq
          if units.length > 1
            raise ArgumentError, "A drawn curve's values are all plain numbers or all in one unit (got #{units.map { |u| UNITS.fetch(u, 'plain numbers') }.join(' and ')})"
          end
          @unit = units[0]
          @rows = values.map { |x, a, b| [x, a[1], b[1]].freeze }.freeze
          @domain = (@rows[0][0]..@rows[-1][0]).freeze
          @written_curve = curve.is_a?(Array) ? curve.dup.freeze : curve
          curves = curve.nil? ? [nil] : (Curve.list?(curve) ? Curve.list(curve) : [Curve.from(curve)])

          @stretches = values.each_cons(2).with_index.map { |((x0, _, from), (x1, to, _)), i|
            c = curves[i % curves.length]
            c = nil if c.equal?(Curve.linear)
            y0 = from[1]
            edge = Points.edge_of(x0)
            case @unit
            when :hz then Stretch.new(x0, y0, x1 - x0, Math.log(to[1] / y0), c, true, edge)
            when :db then Stretch.new(x0, y0, x1 - x0, (to[2] - from[2]) * Math.log(10) / 20, c, true, edge)
            else Stretch.new(x0, y0, x1 - x0, to[1] - y0, c, false, edge)
            end
          }.freeze
          # (without shapes of their own, all in one go)
          @end_edge = Points.edge_of(@domain.end)
          @columns = @stretches.none?(&:curve) ? %i[x y width rise].map { |k| Numo::DFloat.cast(@stretches.map(&k)).freeze } : nil

          ups = @rows.all? { |_, a, b| b >= a } && @stretches.all? { |s| s.rise >= 0 && (s.curve.nil? || s.curve.monotonic?) }
          super(
            :points, kind: @stretches.length == 1 && @stretches[0].curve.nil? && !@stretches[0].log ? :linear : :in_out, monotonic: ups,
            scalar: ->(x) { value(x) }, vector: ->(x) { values(x) }, cells: cells_for(@rows.map(&:first)), key: [:points, object_id]
          )
          if (text = to_ruby)
            @name = text.delete_prefix('Curve[').delete_suffix(']').then { |t| "points(#{t})" }
            @key = [:points, text, @rows].freeze # (a note's name is another frequency in another tuning)
          end
        end

        # Where a signal has reached +x+: +x+, or the single-precision number
        # just under it that a signal has for it (0.7 is 0.69999999 there, and
        # a jump at 0.7 has happened at a knob on 0.7).
        def self.edge_of(x) = [x, Numo::SFloat[x][0].to_f].min

        # +x+ as a Float (a graph document's param is its number).
        def self.number(x)
          n = GraphNode.build_setting(x)
          return n.to_f if n.is_a?(Numeric) && !n.is_a?(Decibels) && n.real? && n.to_f.finite?
          raise ArgumentError, "A drawn curve's x is a number (got #{x.inspect})"
        end

        # The [value arrived at, value left from] of point value +v+, each
        # [unit, number, dB].
        def self.pair(v)
          return [reading(v)] * 2 unless v.is_a?(Array)
          raise ArgumentError, "A jump in a drawn curve is two values, [arriving, leaving] (got #{v.inspect})" unless v.length == 2
          v.map { |x| reading(x) }
        end

        # +v+ as [unit, number, dB for a Decibels].
        def self.reading(v)
          n = GraphNode.build_setting(v)
          case n
          when Decibels then return [:db, n.to_f, n.db_value] if n.db_value.finite?
          when Interval then return [:oct, n.to_octaves.to_f] if n.unit == :octaves
          when MB::Sound::Pitch
            hz = n.is_a?(MB::Sound::Note) || (n.constant? && !n.is_a?(MB::Sound::Tone)) ? n.frequency.to_f : 0 # (a note's in the tuning it is read in)
            return [:hz, hz] if hz > 0 && hz.finite?
          when Numeric then return [nil, n.to_f] if n.real? && n.to_f.finite?
          end
          raise ArgumentError, "A drawn curve's values are numbers, frequencies above 0 (200.hz, C4), levels (-6.db), or octaves (1.oct), not #{v.inspect}"
        end

        # The Hash of x => value for rows of [x, value] where a jump is two
        # rows at one x (tremolo's drawn shapes before GraphIO::FORMATS
        # :point_curves): the jump as a pair.
        def self.from_rows(rows)
          if (back = rows.each_cons(2).find { |a, b| number(b[0]) < number(a[0]) })
            raise ArgumentError, "Points go left to right (x #{back[1][0]} after #{back[0][0]})"
          end
          rows.slice_when { |a, b| number(a[0]) != number(b[0]) }.to_h { |same|
            [same[0][0], same.length == 1 ? same[0][1] : [same[0][1], same[-1][1]]]
          }
        end

        # The value at +x+ (a Float): at a jump the one left from, or with
        # +side+ :left the one arrived at.
        def value(x, side: :right)
          return @rows[0][side == :left ? 1 : 2] if x < @domain.begin
          if side == :left && (row = @rows.find { |r| r[0] == x })
            return row[1]
          end
          return @rows[-1][2] if x >= @end_edge
          (@stretches.reverse_each.find { |s| x >= s.edge } || @stretches[0]).at(x)
        end

        # A walk over x at a steady step, within one stretch (#walk): sample k is
        # at +a+ + k * +d+ of +stretch+, or the curve holds +value+; from sample
        # +over+ on it is in the next one (nil: never).
        Walk = Struct.new(:value, :stretch, :a, :d, :over) do
          # Writes samples k...k + n into out[at, n] (a Numo::SFloat).
          def draw(out, at, n, k)
            if value
              out[at...(at + n)] = value unless Kernels.fill_range(out, at, at + n, value)
              return
            end

            s = stretch
            t = Walk.scratch(n)
            t.seq(k)
            t.inplace!
            t * d
            t + a
            t.clip(0.0, 1.0)
            t.not_inplace!
            t = s.curve.lookup(t) if s.curve
            t.inplace!
            t * s.rise
            Numo::NMath.exp(t) if s.log
            s.log ? t * s.y : t + s.y
            t.not_inplace!
            n == out.length ? out.store(t) : out[at...(at + n)] = t
          end

          # A reused DFloat of +n+ samples (a thread's own: curves are shared).
          def self.scratch(n)
            t = Thread.current[:mb_sound_curve_walk]
            t = Thread.current[:mb_sound_curve_walk] = Numo::DFloat.zeros(n) if t.nil? || t.length != n
            t
          end
        end

        # The Walk that sample +k+ is in, sample i being at x + i * step (exact
        # numbers; +step+ 0 or more).  Each value depends on its k alone, so a
        # walk cut anywhere gives the same samples; shapes come from their
        # tables (Curve#lookup).  What moves along x evenly, as a clock does
        # (Sequence::Tween), walks at a fraction of #map's cost.
        def walk(x, step, k)
          here = x + k * step
          return Walk.new(@rows[0][1], nil, nil, nil, step > 0 ? ((@domain.begin.to_r - here) / step).ceil + k : nil) if here < @domain.begin
          return Walk.new(@rows[-1][2]) if here >= @domain.end

          s = @stretches[(@stretches.bsearch_index { |r| r.x > here } || @stretches.length) - 1]
          from = s.x.to_r
          width = s.width.to_r
          over = step > 0 ? k + [((from + width - here) / step).ceil, 1].max : nil
          return Walk.new(s.y, nil, nil, nil, over) if s.rise == 0
          return Walk.new(at_place((here - from) / width, s), nil, nil, nil, nil) if step == 0
          Walk.new(nil, s, ((x - from) / width).to_f, (step / width).to_f, over)
        end

        # This curve over 0 to 1, for what goes from one value to another
        # (Curve.from): itself where its x do.
        def progress
          return self if progress?
          @progress ||= begin
            lo = @domain.begin
            width = @domain.end - lo
            # (a note or a param as the number it was when this was drawn)
            fixed = ->(v, n) { v.is_a?(GraphNode) ? (@unit == :hz ? n.hz : n) : v }
            drawn = @points.zip(@rows).map { |(_, v), (x, a, b)|
              [width == 0 ? 0.0 : (x - lo) / width, v.is_a?(Array) ? [fixed.(v[0], a), fixed.(v[1], b)] : fixed.(v, b)]
            }
            Points.new(drawn, curve: @written_curve)
          end
        end

        # True if its x go from 0 to 1.
        def progress? = @domain.begin == 0 && (@domain.end == 1 || @domain.end == 0)

        # Its lowest and highest values, the points' own among them.
        def extent(points = 2001)
          (@extents ||= {})[points] ||= begin
            y = @rows.flat_map { |_, a, b| [a, b] }
            # (only a shape of its own can leave the points' values)
            y.concat(map(Numo::DFloat.linspace(@domain.begin, @domain.end, points)).minmax) unless @columns
            y.minmax.freeze
          end
        end

        def ends = @ends ||= [@rows[0][2], @rows[-1][2]].freeze

        # The slopes at its ends, inside them (a jump at an end has none).
        def slopes
          @slopes ||= begin
            lo = @domain.begin
            hi = @domain.end
            h = (hi - lo) * 1e-6
            h == 0 ? [0.0, 0.0] : [(call(lo + 2 * h) - call(lo + h)) / h, (call(hi - h) - call(hi - 2 * h)) / h]
          end.freeze
        end

        def integral_table(cells = nil) = progress? ? super : progress.integral_table(cells)

        # The table of #lookup (positions from 0 to 1, whatever its x are),
        # with the slope on each side of a point.
        def value_table(cells = nil)
          return progress.value_table(cells) unless progress?

          cells = Integer(cells || @cells)
          (@value_tables ||= {})[cells] ||= begin
            fl, fr, dl, dr = super.map(&:dup)
            h = 1e-6
            x = Numo::DFloat.new(cells + 1).seq / cells
            dr[0...-1] = (map(x[0...-1] + 2 * h) - map(x[0...-1] + h)) / h
            dl[1..] = (map(x[1..] - h) - map(x[1..] - 2 * h)) / h
            [fl, fr, dl, dr].map(&:freeze).freeze
          end
        end

        # Curve#map_edges, the edges those of its own x.
        def map_edges(x, edges = :clamp)
          x = Numo::DFloat.cast(x)
          lo = @domain.begin
          width = @domain.end - lo
          width = 1.0 if width == 0
          case edges
          when :clamp, :none, :raw then map(x)
          when :wrap then map(x - ((x - lo) / width).floor * width)
          when :mirror
            t = (x - lo) / width
            t -= (t * 0.5).floor * 2.0
            map((1.0 - (t - 1.0).abs) * width + lo)
          when :extend
            s0, s1 = slopes
            y = map(x)
            low = x.lt(lo)
            high = x.gt(@domain.end)
            y[low] = y[low] + s0 * (x[low] - lo) if low.any?
            y[high] = y[high] + s1 * (x[high] - @domain.end) if high.any?
            y
          else super
          end
        end

        def map_edges!(x, edges, _scratch) = map_edges(x, edges)

        # (combined with others, it is the way from 0 to 1)
        %i[reverse in out in_out out_in then >> blend steps].each do |name|
          define_method(name) { |*args| progress? ? super(*args) : progress.public_send(name, *args) }
        end

        # `Curve[0 => 0, 0.2 => 1, curve: :smooth]`, as typed, or nil if its
        # +curve:+ can't be written (a Proc).  A block prints the values (a
        # writer's, where a graph document's param is its name).
        def to_ruby(&nested)
          nested ||= ->(v) { RubyValue.to_ruby(v.is_a?(GraphNode) && !v.is_a?(MB::Sound::Pitch) ? GraphNode.build_setting(v) : v, &nested) }
          pairs = @points.map { |x, v| "#{nested.call(x)} => #{nested.call(v)}" }
          pairs << "curve: #{nested.call(@written_curve)}" unless @written_curve.nil?
          "Curve[#{pairs.join(', ')}]"
        rescue RubyValue::Unprintable
          nil
        end

        def inspect = to_ruby || super

        private

        # The values at every element of +x+ (a Numo::DFloat), as #value
        # gives them.
        def values(x)
          first = @rows[0][2]
          last = @rows[-1][2]
          return Numo::DFloat.new(x.length).fill(last) if @stretches.empty?

          # (a slow signal is in one stretch for most buffers)
          lowest, highest = x.minmax
          from = stretch_at(lowest)
          to = stretch_at(highest)
          inside = lowest >= @domain.begin && highest < @end_edge
          return @stretches[from].map(x) if from == to && inside

          if @columns
            i = Numo::Int32.new(x.length).fill(from)
            (from + 1..to).each { |k| i.inplace + Numo::Int32.cast(x.ge(@stretches[k].edge)) }
            x0, y0, width, rise = @columns.map { |c| c[i] }
            y = @unit == :hz || @unit == :db ? Numo::NMath.exp((x - x0) / width * rise) * y0 : (x - x0) * rise / width + y0
          else
            y = @stretches[from].map(x)
            (from + 1..to).each do |k|
              at = x.ge(@stretches[k].edge)
              y[at] = @stretches[k].map(x[at]) if at.any?
            end
          end
          return y if inside

          low = x.lt(@domain.begin)
          y[low] = first if low.any?
          high = x.ge(@end_edge)
          y[high] = last if high.any?
          y
        end

        # The value +t+ (0 to 1) of the way through stretch +s+, as #draw has it.
        def at_place(t, s)
          t = s.curve.lookup(Numo::DFloat[t.to_f])[0] if s.curve
          s.log ? Math.exp(t.to_f * s.rise) * s.y : t.to_f * s.rise + s.y
        end

        # The index of the stretch +x+ is in, or nearest to.
        def stretch_at(x)
          i = @stretches.length - 1
          i -= 1 while i > 0 && !(x >= @stretches[i].edge)
          i
        end

        def cells_for(xs)
          width = xs[-1] - xs[0]
          CELLS.find { |n| xs.all? { |x| width == 0 || ((x - xs[0]) / width * n).then { |c| (c - c.round).abs < 1e-6 } } } || CELLS[0]
        end
      end
    end
  end
end
