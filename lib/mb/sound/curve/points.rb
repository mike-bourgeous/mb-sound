module MB
  module Sound
    class Curve
      # A curve drawn by its points, made with Curve[x => value]:
      #
      #     Curve[0 => 0, 0.2 => 1, 0.6 => 0.3, 1 => 0]               # straight lines between them
      #     Curve[0 => 0, 0.2 => [1, :fast], 1 => 0]                  # a point's shape is for the way from it
      #     Curve[0 => 0, 0.2 => 1, 1 => 0, curve: :smooth]           # one shape for every stretch
      #     Curve[0 => 1, 0.25 => [1, -1], 1 => -1]                   # a jump: arrives at 1, leaves from -1
      #     Curve[0 => 1, 0.25 => [1, -1, :hold], 1 => 1]             # and stays there until the next point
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
      # A shape is anything Curve.from takes, or :through (alias :spline),
      # smoothly through the points and never past them (Joiner): in a point, for
      # the way from it to the next, or as +curve:+, for every point without one.
      # Beside one value a shape can't be a number (`[1, -30]` is a jump):
      # `Curve.db(-30)`.  The last point's shape is for the way on from there, so
      # it counts only where a reader goes round before the end of its cycle, back
      # to the first point (#cycle).
      #
      # x may have units too, all of one kind (#x_unit), which say what reads
      # it:
      #
      #     Curve[0 => 200.hz, 8.bars => 6000.hz]     # bars, note lengths, or seconds: the song (tween, #lfo)
      #     Curve[C2 => -1, C4 => 0, C6 => 0.5]       # notes, Hz, or octaves from C4: a key (v.keytrack, v.freq)
      #     Curve[-60.db => -60.db, 0.db => -12.db]   # dB: a level (compand, shape_db)
      #
      # In lengths a jump may also be written as two points, just before a place
      # and there (Length#before): `4.bars.before => 1, 4.bars => -1`.
      #
      # (0 needs no unit where time or octaves start there.)  Notes and Hz are
      # even in pitch.  Plain x are what the place reads: bars in a tween,
      # seconds in an LFO, a cycle in a wavetable, the signal's own numbers in
      # GraphNode#ease.  A place that can't read a curve refuses it (Misread),
      # unless #fit says to stretch it over what the place takes.
      #
      # What takes a curve as the way from one value to another (a glide, a
      # tween's +curve:+, a fade; Curve.from) has it over 0 to 1 (#progress),
      # whatever its own plain x are; GraphNode#ease, GraphNode#around, and
      # GraphNode#tremolo read its x as typed.
      #
      #     220.hz.saw.lp4(1.bar.hz.phasor.aease(Curve[0 => 200.hz, 0.2 => 3000.hz, 1 => 200.hz]))   # a drawn LFO
      #     v.hz.saw.lp4(v.keytrack.around(800.hz, 1.oct, curve: Curve[-2 => -1, 0 => 0, 2 => 0.5])) # key scaling
      class Points < Curve
        # What the units are called in messages.
        UNITS = { hz: 'Hz', db: 'dB', oct: 'octaves' }.freeze

        # What the units of x are called in messages (#x_unit).
        X_UNITS = { bars: 'bars', seconds: 'seconds', key: 'notes', db: 'dB' }.freeze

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

        # The points as typed, left to right: [[x, value], ...] (a list where the
        # value is a jump or has a shape).
        attr_reader :points

        # The points as numbers: [[x, the value arrived at, the value left
        # from], ...] (Hz for :hz, gains for :db).
        attr_reader :rows

        # The x of the first point and the last (a Range of Floats), in what
        # #x_unit counts.
        attr_reader :domain

        # What its x are: :bars (musical lengths, in whole notes here), :seconds,
        # :key (notes, Hz, or octaves; octaves from C4 here), or :db, or nil for
        # plain numbers.
        attr_reader :x_unit

        # :hz, :db, or :oct, or nil for plain numbers.
        attr_reader :unit

        # The curve through +points+ (a Hash of x to value, or [x, value]
        # rows); see the class description.  With +fit+ it is #fit's, and with
        # +closed+ #closed's, +from+ the curve whose points these are: its
        # numbers are kept (a note's is another frequency in another tuning).
        # With +wraps+ it is one cycle, 0 to 1, whose last point goes on to its
        # first a cycle later (#cycle).
        def initialize(points, curve: nil, fit: false, closed: false, from: nil, wraps: false)
          raise ArgumentError, 'A drawn curve needs at least one point (Curve[0 => 0, 1 => 1])' if points.empty?

          # (what is made once it is asked for)
          @progress = @fitted = @closed = @cycle = @round = @extents = @ends = @slopes = @value_tables = @integral_tables = @text = nil
          @x_unit, xs = from ? from.numbers[0..1] : Points.places(points.map(&:first))
          points, xs, @typed = Points.jumps(points, xs) unless from
          @fit = fit
          @is_closed = closed || wraps
          @wraps = wraps
          read = points.zip(xs).map { |(x, v), n| [n, x, v] }
          read = read.each_with_index.sort_by { |(x, _, _), i| [x, i] }.map(&:first)
          read.each_cons(2) do |a, b|
            next unless a[0] == b[0]
            raise ArgumentError, "A drawn curve has x #{Points.said(a[1])} twice (a jump there is #{Points.said(a[1])} => [arriving, leaving])"
          end

          split = from ? from.numbers[2] : read.map { |_, _, v| Points.split(v) }
          @numbers = [@x_unit, read.map(&:first).freeze, split.freeze].freeze
          @points = read.map { |_, x, v| [x, v.is_a?(Array) ? v.map { |e| Joiner.named(e) }.freeze : v].freeze }.freeze
          @typed = from ? from.typed : (@typed || @points)
          values = read.zip(split).map { |(x, _, _), (from, to, _)| [x, from, to] }
          units = values.flat_map { |_, a, b| [a[0], b[0]] }.uniq
          if units.length > 1
            raise ArgumentError, "A drawn curve's values are all plain numbers or all in one unit (got #{units.map { |u| UNITS.fetch(u, 'plain numbers') }.join(' and ')})"
          end
          @unit = units[0]
          @rows = values.map { |x, a, b| [x, a[1], b[1]].freeze }.freeze
          @domain = wraps ? (0.0..1.0) : (@rows[0][0]..@rows[-1][0]).freeze
          @written_curve = curve.is_a?(Array) ? curve.dup.freeze : Joiner.named(curve)
          if Curve.list?(curve)
            raise ArgumentError, "A drawn curve's curve: is one shape for every stretch; a shape of its own goes in the point it starts from: Curve[0 => [0, #{(curve[0].inspect if curve[0].is_a?(Symbol)) || ':fast'}], 1 => 1]"
          end
          default = Points.shape(curve)
          # (what joins each point to the next, the last one's to what comes after it)
          @kinds = split.map { |_, _, shape| shape.nil? ? default : Points.shape(shape) }.freeze
          rise = ->(from, to) { @unit == :hz ? Math.log(to[1] / from[1]) : (@unit == :db ? to[2] - from[2] : to[1] - from[1]) }
          jumps = values.map { |_, a, b| a[1] != b[1] }
          way = values # (the points its stretches go between)
          if wraps
            first = values[0]
            way = values + [[first[0] + 1, first[1], first[2]]]
            jumps << jumps[0]
          elsif closed
            # (a cycle whose ends don't meet jumps there)
            jumps[0] = jumps[-1] = jumps[0] || jumps[-1] || values[0][2][1] != values[-1][1][1]
          end
          joined = Joiner.curves(
            way.map(&:first), way.each_cons(2).map { |a, b| rise.(a[2], b[1]) }, jumps,
            @kinds[0...way.length - 1], looped: @is_closed
          )

          @stretches = way.each_cons(2).with_index.map { |((x0, _, from), (x1, to, _)), i|
            c = joined[i]
            y0 = from[1]
            edge = Points.edge_of(x0)
            case @unit
            when :hz then Stretch.new(x0, y0, x1 - x0, Math.log(to[1] / y0), c, true, edge)
            when :db then Stretch.new(x0, y0, x1 - x0, (to[2] - from[2]) * Math.log(10) / 20, c, true, edge)
            else Stretch.new(x0, y0, x1 - x0, to[1] - y0, c, false, edge)
            end
          }
          # (the same way from the last point to the first, a cycle earlier)
          @stretches.unshift(@stretches[-1].dup.tap { |s| s.x -= 1; s.edge = 0.0 }) if wraps && @rows[0][0] > 0
          @stretches.freeze
          @ends_at = wraps ? [@stretches[-1].at(1.0)] * 2 : [@rows[0][2], @rows[-1][2]]
          # (without shapes of their own, all in one go)
          @end_edge = Points.edge_of(@domain.end)
          @columns = @stretches.none?(&:curve) ? %i[x y width rise].map { |k| Numo::DFloat.cast(@stretches.map(&k)).freeze } : nil

          ups = @rows.all? { |_, a, b| b >= a } && @stretches.all? { |s| s.rise >= 0 && (s.curve.nil? || s.curve.monotonic?) }
          super(
            :points, kind: @stretches.length == 1 && @stretches[0].curve.nil? && !@stretches[0].log ? :linear : :in_out, monotonic: ups,
            scalar: ->(x) { value(x) }, vector: ->(x) { values(x) }, cells: cells_for(@rows.map(&:first)), key: [:points, object_id]
          )
        end

        # (its text is made once it is asked for: a point under a hand makes a
        # curve every few milliseconds)
        def key
          return @key if @text || (@text = to_ruby || :none) == :none
          @key = [:points, @text, @rows, @is_closed, @wraps].freeze # (a note's name is another frequency in another tuning)
        end

        def to_s
          key
          return super if @text == :none
          "points(#{@text.delete_prefix('Curve[').sub(/\](\.fit)?\z/, '')})#{'.fit' if @fit}"
        end
        alias name to_s

        # Where a signal has reached +x+: +x+, or the single-precision number
        # just under it that a signal has for it (0.7 is 0.69999999 there, and
        # a jump at 0.7 has happened at a knob on 0.7).
        def self.edge_of(x) = [x, Numo::SFloat[x][0].to_f].min

        # Shape +shape+ as what joins two points: a Curve, nil for a straight
        # line, or a name of Joiner.
        def self.shape(shape)
          return shape if (shape = Joiner.named(shape)).nil? || Joiner::NAMES.include?(shape)
          c = Curve.from(shape)
          c unless c.equal?(Curve.linear)
        end

        # Point value +v+ as [value arrived at, value left from, shape or nil],
        # the values as .reading has them.
        def self.split(v)
          return [reading(v)] * 2 << nil unless v.is_a?(Array)
          from, to, shape = parts(v)
          [reading(from), reading(to), shape]
        end

        # The same as typed.
        def self.parts(v)
          return [v, v, nil] unless v.is_a?(Array)
          shaped = v.length == 3 || (v.length == 2 && shape?(v[1]))
          values = shaped ? v[0...-1] : v
          unless values.length == 2 || (shaped && values.length == 1)
            raise ArgumentError, "A point is a value, a value with the shape of the way from it (0.2 => [1, :fast]), or a jump of two values, [arriving, leaving] or [arriving, leaving, shape] (got #{v.inspect})"
          end
          [values[0], values[-1], (v[-1] if shaped)]
        end

        # +points+ ([x, value] rows, their x the numbers +xs+) with each
        # `4.bars.before => 5000.hz` (Length#before) and the point it is before
        # as one, that arrives at the first value and leaves from the second.
        # Without a point there it is one itself: it arrives, and goes on from
        # there.  Returns the rows, their numbers, and the rows as typed, left to
        # right (nil if none says `before`).
        def self.jumps(points, xs)
          return [points, xs, nil] if points.none? { |x, _| x.is_a?(Length::Before) }

          rows = points.map(&:to_a).zip(xs)
          before, there = rows.partition { |(x, _), _| x.is_a?(Length::Before) }
          if (twice = before.group_by(&:last).each_value.find { |same| same.length > 1 })
            raise ArgumentError, "Two values just before the same place (#{twice.map { |(x, _), _| said(x) }.join(', ')}); give it one"
          end
          before.each do |(x, v), n|
            at = said(x.length)
            to, leaves, shape = parts(v)
            raise ArgumentError, "Just before a place there is one value, the one it arrives at (#{said(x)} => #{said(to)}); the one it goes on from is at the place: #{at} => #{said(leaves)}" unless to == leaves
            i = there.index { |_, m| m == n }
            next there << [[x.length, v], n] if i.nil?

            from, leaves, own = parts(there[i][0][1])
            raise ArgumentError, "The shape just before #{at} has no way to go; give it to the point there: #{at} => [#{said(leaves)}, #{said(shape)}]" unless shape.nil?
            raise ArgumentError, "Two values arrive at #{at} (#{said(x)} => #{said(to)}, and #{at} => #{said(there[i][0][1])}); keep one" unless from == leaves
            there[i] = [[there[i][0][0], [to, leaves, *own]], n]
          end
          typed = rows.each_with_index.sort_by { |((x, _), n), i| [n, x.is_a?(Length::Before) ? 0 : 1, i] }
          typed = typed.map { |((x, v), _), _| [x, v.is_a?(Array) ? v.map { |e| Joiner.named(e) }.freeze : v].freeze }.freeze
          [there.map(&:first), there.map(&:last), typed]
        end

        # True for what can only be a shape beside a value.
        def self.shape?(v) = v.is_a?(Symbol) || v.is_a?(String) || v.is_a?(Curve) || v.is_a?(Proc) || v.is_a?(Array)

        # The value +v+ of a point of +what+, which moves by plain values and
        # can't jump (a turn), as [value, shape or nil].
        def self.shaped(v, what)
          return [v, nil] unless v.is_a?(Array)
          return v if v.length == 2 && shape?(v[1])
          raise ArgumentError, "A point of #{what} is a value, or a value with the shape of the way from it (0 => [200, :fast]; got #{v.inspect})"
        end

        # A point's value from values +a+ and +b+ (one, or a jump) and +shape+.
        def self.joined(a, b, shape)
          values = a == b ? [b] : [a, b]
          return values.length == 1 ? b : values if shape.nil?
          [*values, shape.is_a?(Numeric) ? Curve.db(shape) : shape]
        end

        # What x values +xs+ are (#x_unit) and each as a Float in it.
        def self.places(xs)
          read = xs.map { |x| [x, *place(x)] }
          kinds = read.map { |_, kind, _| kind }.uniq
          units = kinds.compact
          if units.length > 1
            raise ArgumentError, "A drawn curve's x are all of one kind (got #{units.map { |u| X_UNITS[u] }.join(' and ')}: #{xs.map { |x| said(x) }.join(', ')})"
          end
          return [nil, read.map(&:last)] if units.empty?

          plain, typed = read.partition { |_, kind, _| kind.nil? }
          # (0 is a place in time, and C4 in octaves; among notes, Hz, or dB it could be several)
          zero = %i[bars seconds].include?(units[0]) || typed.all? { |x, _, _| x.is_a?(Interval) }
          if (bad = plain.find { |_, _, n| n != 0 || !zero })
            raise ArgumentError, "A drawn curve's x are all of one kind: #{said(bad[0])} needs a unit beside #{said(typed[0][0])}" +
                                 (bad[2] == 0 && units[0] == :key ? ' (notes and Hz have no 0; start at the lowest note)' : '')
          end
          [units[0], read.map(&:last)]
        end

        # +x+ as it was typed.
        def self.said(x) = RubyValue.text(x) || x.inspect

        # The kind of x value +x+ (nil for a plain number) and its Float.
        def self.place(x)
          n = GraphNode.build_setting(x)
          n = n.length if n.is_a?(Length::Before)
          kind, at = case n
                     when Sequence::Duration then [:bars, n.whole_notes.to_f]
                     when Length::Seconds, Length::Samples then [:seconds, n.to_seconds(sample_rate: 48000).to_f]
                     when Interval then [:key, n.to_octaves.to_f]
                     when Decibels then [:db, n.db_value.to_f]
                     when MB::Sound::Note then [:key, (n.number - 60) / 12.0]
                     when MB::Sound::Pitch
                       hz = n.constant? && !n.is_a?(MB::Sound::Tone) ? n.frequency.to_f : 0.0
                       [:key, hz > 0 ? Math.log2(hz / middle_c) : Float::NAN]
                     when LaunchPoint::Bar
                       raise ArgumentError, "A drawn curve's x count from where it starts (0, 8.bars); for the song's own bar numbers: tween(#{x} => 0.2, bar(9) => 0.8)"
                     else return [nil, number(x)]
                     end
          return [kind, at] if at.finite?
          raise ArgumentError, "A drawn curve's x is a number, a length, a note, a frequency above 0, or a level (got #{x.inspect})"
        end

        # C4 in Hz, where x in octaves are 0.
        def self.middle_c = MB::Sound::Note.new(60).frequency.to_f

        # +x+ as a Float (a graph document's param is its number).
        def self.number(x)
          n = GraphNode.build_setting(x)
          return n.to_f if n.is_a?(Numeric) && !n.is_a?(Decibels) && n.real? && n.to_f.finite?
          raise ArgumentError, "A drawn curve's x is a number (got #{x.inspect})"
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
          return @wraps ? @ends_at[0] : @rows[0][side == :left ? 1 : 2] if x < @domain.begin
          if side == :left && (row = @rows.find { |r| r[0] == x })
            return row[1]
          end
          return @ends_at[1] if x >= @end_edge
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
        # (Sequence::Tween), walks at a fraction of #map's cost.  Its x are exact,
        # so a jump is at its own x, not at Points.edge_of it.
        def walk(x, step, k)
          here = x + k * step
          return Walk.new(@rows[0][2], nil, nil, nil, step > 0 ? ((@domain.begin.to_r - here) / step).ceil + k : nil) if here < @domain.begin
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
          @progress ||= stretched(1)
        end

        # This curve over 0 to +length+, its x plain numbers.
        def stretched(length)
          lo = @domain.begin
          width = @domain.end - lo
          Points.new(redrawn { |x| width == 0 ? 0.0 : (x - lo) / width * length }, curve: @written_curve, closed: @is_closed)
        end

        # Makes the tables that #walk reads, so that none is made while it plays.
        # Returns self.
        def ready
          @stretches.each { |s| s.curve&.value_table }
          self
        end

        # True if its x go from 0 to 1 (plain numbers).
        def progress? = @x_unit.nil? && @domain.begin == 0 && (@domain.end == 1 || @domain.end == 0)

        # This curve, to be stretched over what the place that reads it takes:
        # x over a cycle, a knob's range, or the length given beside it, and
        # where only some values fit (a wave's -1 to 1) y too, in its own unit's
        # way (Hz by octaves).
        #
        #     knob(:scrub).aease(Curve[0.bars => 200.hz, 8.bars => 6000.hz].fit)   # the sweep, by hand
        def fit = @fit ? self : (@fitted ||= Points.new(@points, curve: @written_curve, fit: true, from: self))

        # True for #fit's.
        def fit? = @fit

        # This curve for what goes round and round over all of it: what joins
        # its points sees the first after the last.
        def closed
          return self if @is_closed || @domain.begin == @domain.end
          @closed ||= Points.new(@points, curve: @written_curve, fit: @fit, closed: true, from: self)
        end

        # This curve as one cycle, a phase from 0 to 1.  From its last point it
        # goes on to its first, a cycle later: by the last point's joint
        # (straight unless it has one), across the wrap if the first is after 0,
        # or by a shape of another kind, which is there at 1 and stays until the
        # first.  Its x are plain and within 0 to 1.
        def cycle
          return closed if @domain.end == 1 && @domain.begin == 0
          @cycle ||= begin
            drawn = redrawn { |x| x }
            if Joiner.joint(@kinds[-1])
              Points.new(drawn, curve: @written_curve, wraps: true)
            else
              first = @rows[0][1]
              drawn.unshift([0.0, in_unit(first)]) if @domain.begin > 0
              drawn << [1.0, in_unit(first)] if @domain.end < 1
              Points.new(drawn, curve: @written_curve, closed: true)
            end
          end
        end

        # Each point's joint to the next (Joiner.joint), nil for a shape that
        # isn't one.
        def joints = @kinds.map { |k| Joiner.joint(k) }

        # Its +curve:+, or nil.
        attr_reader :written_curve

        # True for one cycle whose last point goes on to its first (#cycle).
        def wraps? = @wraps

        # This curve from 0 to its last x, for what goes round and round over
        # that: before its first point it has its value.
        def round
          return closed if @domain.begin == 0
          @round ||= Points.new([[0.0, first_value], *redrawn { |x| x }], curve: @written_curve, closed: true)
        end

        # This curve for what plays up to its first point: with a jump there after
        # 0, the value it arrives at until then.
        def waiting
          return self if @domain.begin <= 0 || @rows[0][1] == @rows[0][2]
          Points.new([[0.0, fixed_end(false)], *redrawn { |x| x }], curve: @written_curve)
        end

        # This curve for what goes round and round over 0 to +length+, its x
        # times +scale+: from its last point it goes back to its first by the
        # last one's shape (none, a jump, if it ends there), and before its first
        # it has that one's value.
        def looped(length, scale: 1)
          drawn = redrawn { |x| x * scale }
          back = fixed_end(false)
          drawn.unshift([0.0, back]) if drawn[0][0] > 0
          drawn << [length, back] if length > drawn[-1][0]
          Points.new(drawn, curve: @written_curve, closed: true)
        end

        # #round over 0 to 1.
        def from_zero = round.progress

        # This curve over 0 to 1 with plain values from +low+ (its lowest) to
        # +high+ (its highest), or nil if it is flat.  Between them it runs as it
        # does in its own unit: Hz by octaves, levels by dB.
        def leveled(low, high)
          own = ->(y) { @unit == :hz || @unit == :db ? Math.log(y) : y }
          from, to = extent.map(&own)
          return nil unless to - from > 1e-12 * [from.abs, to.abs, 1e-3].max
          at = ->(y) { low + (own.(y) - from) / (to - from) * (high - low) }
          p = progress
          drawn = p.points.zip(p.rows).map { |(_, v), (x, a, b)| [x, Points.joined(at.(a), a == b ? at.(a) : at.(b), Points.split(v)[2])] }
          Points.new(drawn, curve: @written_curve, closed: @is_closed)
        end

        # Curve#at: +x+ is a value like those of its points (`2.bars`, `C3`), or
        # a number or array of them in what #x_unit counts (whole notes, seconds,
        # octaves from C4, dB; plain x as they are).  With +round+ it goes from 0
        # to its last x again and again.
        def at(x, round: false)
          if x.is_a?(Length::Before)
            n = place_of(x)
            n = (n % @domain.end).then { |r| r == 0 ? @domain.end : r } if round && @domain.end > 0
            return value(n, side: :left)
          end
          x = x.is_a?(Array) ? Numo::DFloat.cast(x.map { |v| place_of(v) }) : place_of(x) unless x.is_a?(Numo::NArray) || (x.is_a?(Numeric) && !x.is_a?(Decibels))
          return x.is_a?(Numo::NArray) ? map(x) : call(x) unless round

          length = @domain.end
          if length <= 0 || @domain.begin < 0
            raise ArgumentError, "What goes round goes from 0 to a last x after it (this curve's go from #{@domain.begin} to #{length})"
          end
          # (the remainder first: a place on a point stays on it)
          return from_zero.call((x % length).to_f / length) unless x.is_a?(Numo::NArray)
          x = Numo::DFloat.cast(x) % length
          low = x.lt(0)
          x[low] = x[low] + length if low.any?
          from_zero.map(x / length)
        end

        # Each stretch of a cycle (#cycle) of plain values as a polynomial, for
        # its harmonics (Wavetable.from_curve): [[x where it starts, its width,
        # its value there and its derivatives over the whole width], ...], or nil
        # where one has a shape that isn't a polynomial.
        def polynomials
          return nil if @unit
          list = @wraps && @rows[0][0] > 0 ? @stretches.drop(1) : @stretches
          rows = list.map { |s|
            c = case s.curve
                when nil then LINE
                else s.curve.form&.first == :poly ? s.curve.form[1] : s.curve.key.is_a?(Array) && s.curve.key[0] == :partly ? [0.0, s.curve.key[1]] : Joiner.held?(s.curve) ? [0.0] : (return nil)
                end
            [s.x, s.width, c.each_with_index.map { |v, m| v * s.rise + (m == 0 ? s.y : 0) }]
          }
          rows unless rows.empty?
        end
        LINE = [0.0, 1.0].freeze
        private_constant :LINE

        # The rows of Dynamics::Transfer.points for a curve with levels both
        # ways: [x in dB, y in dB, the stretch's curve], a jump as two rows.
        def level_rows
          db = ->(y) { 20 * Math.log10(y) }
          @rows.each_with_index.flat_map { |(x, a, b), i|
            shape = @stretches[i]&.curve || :linear
            a == b ? [[x, db.(b), shape]] : [[x, db.(a), shape], [x, db.(b), shape]]
          }
        end

        # True if something joins its points that sees the ones beside
        # (Joiner).
        def through? = @kinds.any? { |k| k == :through || (k.is_a?(Join) && k.joint > 0.5) }

        # True if its points are joined by anything but straight lines, the
        # last one's way on too.
        def shaped? = @kinds.any?

        # Its lowest and highest values, the points' own among them.
        def extent(points = 2001)
          (@extents ||= {})[points] ||= begin
            y = @rows.flat_map { |_, a, b| [a, b] }
            # (only a shape that turns back can leave the points' values)
            y.concat(map(Numo::DFloat.linspace(@domain.begin, @domain.end, points)).minmax) unless @stretches.all? { |s| s.curve.nil? || s.curve.monotonic? }
            y.minmax.freeze
          end
        end

        def ends = @ends ||= @ends_at.dup.freeze

        # The slopes at its ends, inside them (a jump at an end has none).
        def slopes
          @slopes ||= begin
            lo = @domain.begin
            hi = @domain.end
            h = (hi - lo) * 1e-6
            h == 0 ? [0.0, 0.0] : [(call(lo + 2 * h) - call(lo + h)) / h, (call(hi - h) - call(hi - 2 * h)) / h]
          end.freeze
        end

        def integral_table(cells = nil)
          return progress.integral_table(cells) unless progress?
          cells = Integer(cells || @cells || 4096)
          (@integral_tables ||= {})[cells] ||= polynomial_table(cells) || super
        end

        # #integral_table for stretches that are polynomials: exact, and a tenth of
        # the work, since a point under a hand makes one every few milliseconds.
        def polynomial_table(cells)
          rows = polynomials or return nil
          rows = [[rows[-1][0] - 1, *rows[-1].drop(1)], *rows] if @wraps && @rows[0][0] > 0
          left, right, integral = Array.new(3) { Numo::DFloat.zeros(cells + 1) }
          sum = 0.0
          before = nil
          rows.each do |x0, w, c|
            from = [x0, 0.0].max
            to = [x0 + w, 1.0].min
            a = (from * cells - 1e-7).ceil
            b = (to * cells + 1e-7).floor
            # (the integral over the stretch, from its start)
            whole = c.each_with_index.map { |v, m| v * w / (m + 1) }
            area = ->(t) { whole.reverse.reduce(0.0) { |y, v| (y + v) * t } }
            start = area.((from - x0) / w)
            if a <= b
              t = (((Numo::DFloat.new(b - a + 1).seq + a) / cells - x0) / w).clip(0.0, 1.0)
              y = c.reverse.reduce(0.0) { |s, v| s * t + v }
              y = Numo::DFloat.new(t.length).fill(y) if y.is_a?(Numeric)
              i = whole.reverse.reduce(0.0) { |s, v| (s + v) * t }
              left[a..b] = y
              right[a..b] = y
              left[a] = before if before && (a - from * cells).abs < 1e-6
              integral[a..b] = i - start + sum
            end
            sum += area.((to - x0) / w) - start
            before = c.sum # (where this one comes to)
          end
          left[0] = right[0]
          right[-1] = @ends_at[1]
          [integral, left, right].map(&:freeze).freeze
        end
        private :polynomial_table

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
          pairs = @typed.map { |x, v| "#{nested.call(x)} => #{nested.call(v)}" }
          pairs << "curve: #{nested.call(@written_curve)}" unless @written_curve.nil?
          "Curve[#{pairs.join(', ')}]#{'.fit' if @fit}"
        rescue RubyValue::Unprintable
          nil
        end

        def inspect = to_ruby || super

        private

        # Its points with the block's x (from #rows), as numbers where they were
        # notes or a graph document's params when it was drawn.
        def redrawn
          @points.zip(@rows).map { |(_, v), (x, a, b)|
            given = v.is_a?(Array) ? v : [v]
            leaves = given[1].nil? || Points.shape?(given[1]) ? given[0] : given[1]
            [yield(x), Points.joined(fixed(given[0], a), fixed(leaves, b), Points.split(v)[2])]
          }
        end

        def fixed(given, number)
          return given unless given.is_a?(GraphNode)
          @unit == :hz ? number.hz : number
        end

        # Number +n+ of #rows as a point's value in #unit.
        def in_unit(n)
          case @unit
          when :hz then n.hz
          when :db then (20 * Math.log10(n)).db
          when :oct then n.oct
          else n
          end
        end

        # The value its first point leaves from.
        def first_value = fixed_end(true)

        # The value its first point leaves from, or with +leaves+ false the one
        # it arrives at.
        def fixed_end(leaves)
          v = Points.parts(redrawn { |x| x }[0][1])
          leaves ? v[1] : v[0]
        end

        # Its x and values as .places and .split read them.
        protected def numbers = @numbers

        # Its points as #to_ruby writes them: #points, but for a jump typed as
        # two (Length#before).
        protected def typed = @typed

        # x value +x+ (`2.bars`, `C3`) as a number of what #x_unit counts.
        def place_of(x)
          kind, n = Points.place(x)
          return n if kind == @x_unit || kind.nil?
          raise ArgumentError, "This curve's x are #{X_UNITS.fetch(@x_unit, 'plain numbers')} (got #{Points.said(x)})"
        end

        # The values at every element of +x+ (a Numo::DFloat), as #value
        # gives them.
        def values(x)
          first, last = @ends_at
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
