module MB
  module Sound
    class Curve
      # The points of a drawn curve (Points) in a node that plays it, as numbers
      # that turn: each point's height, its place in x, and the joint to the next
      # (Joiner).  A node that reads a curve keeps one and declares them
      # (.declare), so in a track each is a knob: :"bass/wave/3",
      # :"bass/wave/3/x", :"bass/wave/3/joint", points counted from 1.
      #
      # It keeps the numbers alone; #curve is the curve they make, worked out
      # when the node asks for it (#turns), however many of them turned
      # meanwhile.  Any numbers make a curve: points that would pass each other
      # stand together (.apart), and a point with a jump moves with its jump.
      #
      # What has no number here has no knob: a stretch with a shape of another
      # kind (:fast), the joint after the last point of a curve that doesn't go
      # round, and the end of an LFO's own length.
      class Handles
        # The least two points are apart, in shares of the curve's width.
        GAP = 1e-4

        # The curve as written (Points).
        attr_reader :written

        # +round+: true if it goes on from its last point to its first (a wave,
        # an LFO at a rate); +still+: true if its last x says how long it is, for
        # good (an LFO at its own); +range+: what
        # its heights reach at least, where the place that reads them says so (a
        # wave's -1..1).
        def initialize(written, round: false, still: false, range: nil)
          @written = written
          rows = written.rows
          @xs = rows.map(&:first)
          @heights = rows.map(&:last)
          @range = range
          @still = still
          lo = @xs.min
          hi = @xs.max
          @span = round && written.x_unit.nil? && !written.fit? && lo >= 0 && hi <= 1 ? (0.0..1.0) : (lo..hi)
          @round = round && (@xs[-1] < @span.end || @xs[0] > @span.begin)
          @joints = written.joints
          @joints = @joints[0...-1] + [nil] unless @round
          @gap = [GAP * (@span.end - @span.begin), *@xs.each_cons(2).map { |a, b| b - a }].min
          @now = { height: @heights.dup, x: @xs.dup, joint: @joints.dup }
          @turns = 0 # (how often anything turned)
          @touched = nil
          @curve = [0, written]
          @cycle = nil
          @ranges = @heights.map { |y| height_span(y) }.freeze
        end

        # A copy turns by itself, and nobody watches it.
        def initialize_copy(other)
          super
          @now = other.now
          @watching = nil
        end

        # How many points it has.
        def count = @xs.length

        # Setting +kind+ (:height, :x, :joint) of point +i+ (from 0) now, as its
        # knob counts it, or nil where it has none.
        def [](kind, i)
          v = @now[kind][i]
          return nil if v.nil? || (kind == :x && !movable?(i))
          kind == :x ? shown(v) : v
        end

        # Turns it to +v+.
        def []=(kind, i, v)
          v = kind == :x ? place(v) : v.to_f
          return if @now[kind][i] == v
          @now[kind][i] = v
          @touched = [i, kind].freeze
          @turns += 1
          @watching&.each(&:turned)
        end

        # Has +node+ told (#turned) of every turn, on the thread that turns it.
        def watch(node) = (@watching ||= []) << node

        # Goes up with every turn, so a node knows when to ask again.
        attr_reader :turns

        # The curve as it is now.  Several of one written curve at the same
        # numbers (a synth's voices) have one.
        def curve
          at, c = @curve
          return c if at == @turns
          at = @turns
          (@curve = [at, Handles.kept(@written, now) { |n| moved(n) }])[1]
        end

        # #curve as one cycle (Points#cycle), for what goes round.
        def cycle
          at, c = @cycle
          return c if at == @turns
          at = @turns
          # (made as that at once: its points make another curve otherwise)
          c = if at == 0 || !@round || @joints[-1].nil? || @written.fit? then curve.cycle
              else
                Handles.kept(@written, n = now, :cycle) {
                  xs = apart(n[:x])
                  xs[0] == 0 && xs[-1] == 1 ? moved(n).cycle : moved(n, wraps: true)
                }
              end
          (@cycle = [at, c])[1]
        end

        # The cycle of settings +n+ (#now) as polynomials (Points#polynomials),
        # without making it: a wave under a hand asks every few milliseconds.
        # Nil where only the curve itself says what it is (values to be
        # stretched, a jump, a shape of another kind, ends that are one place).
        def polynomials(n = now)
          return nil if !@round || n[:joint].any?(&:nil?) || @written.unit || @written.fit? || @written.rows.any? { |_, a, b| a != b }
          xs = apart(n[:x])
          Joiner.polynomials(xs, n[:height], n[:joint]) unless xs[0] == 0 && xs[-1] == 1
        end

        # The settings as they are now, { kind => numbers by point }: one copy, for
        # a key and what is made under it, while another thread may turn them.
        def now = @now.transform_values(&:dup)

        # The written curve with the settings of +now+ ({ kind => numbers by
        # point }; what isn't in it, or is nil, as written), its points as they
        # would be typed.
        def moved(now, wraps: false)
          xs = apart(@xs.each_index.map { |i| now[:x]&.[](i) || @xs[i] })
          heights = now[:height] || []
          joints = now[:joint] || []
          points = @written.points.each_with_index.map { |(x, v), i|
            [xs[i] == @xs[i] ? x : typed_x(xs[i]), height_and_joint(v, i, heights[i], joints[i])]
          }
          Points.new(points, curve: @written.written_curve, fit: @written.fit?, wraps: wraps)
        end

        # +xs+ as the points can stand: in their order, each at least the gap
        # from the next.  Two that would pass each other meet halfway, whichever
        # moved.
        def apart(xs)
          return round_apart(xs) if xs.each_cons(2).all? { |a, b| b - a >= @gap } && @span.cover?(xs[0]) && @span.cover?(xs[-1])
          high = -Float::INFINITY
          up = xs.map { |x| high = [high, x].max }
          low = Float::INFINITY
          down = xs.reverse.map { |x| low = [low, x].min }.reverse
          out = up.zip(down).map { |a, b| a == b ? a : (a + b) / 2 }
          last = nil
          out = out.map { |x| last = last.nil? ? [x, @span.begin].max : [x, last + @gap].max }
          n = count
          round_apart(out.each_with_index.map { |x, i| [x, @span.end - @gap * (n - 1 - i)].min })
        end

        # True where points +xs+ in this order are how #curve has them.
        def stand?(xs) = apart(xs) == xs

        # The range of a point's height, its default the one written.
        def height_range(i) = with_unit(@ranges[i], @heights[i])

        # The range of its x: all of the curve, in the units it was written in.
        def x_range(i)
          lo, hi = [@span.begin, @span.end].map { |x| read(x) }
          x = read(@xs[i])
          case @written.x_unit
          when :key then (lo.hz..hi.hz).at(x.hz)
          when :db then (lo.db..hi.db).at(x.db)
          when :seconds then (lo.seconds..hi.seconds).at(x.seconds)
          else (lo..hi).at(x)
          end
        end

        # What a panel draws of it (Plot::Panels::CurveView), plain values: the
        # line, the points, how each reads, and the setting that turned last.
        def preview
          c = @round && !@written.fit? ? cycle : curve
          unit = @written.unit
          lo, hi = @span.begin, @span.end
          hi = lo + 1 if hi == lo
          x = Numo::DFloat.linspace(lo, hi, Plot::Panels::CurveView::COUNT)
          show = ->(y) { unit == :db ? 20 * Math.log10([y, 1e-6].max) : y }
          y = c.map(x).to_a.map(&show)
          rows = curve.rows
          ends = @ranges.map(&:begin).min, @ranges.map(&:end).max
          ends = y.minmax if unit == :hz # (the audible range is ten octaves: near what it draws)
          ends = [show.(ends[0]), show.(ends[1])] unless unit == :hz
          ends = [ends[0] / 1.2, ends[1] * 1.2] if unit == :hz
          {
            kind: :curve, x: x.to_a.map { |v| read(v) }, y: y, points: rows.map { |px, _, py| [read(px), show.(py)] },
            range: ends, log: unit == :hz, unit: Points::UNITS[unit], x_label: { bars: 'beats', key: 'Hz', seconds: 's', db: 'dB' }[@written.x_unit],
            texts: rows.each_index.map { |i| "#{MB::M.sigfigs(show.(rows[i][2]), 3)}#{" #{Points::UNITS[unit]}" if unit} at #{MB::M.sigfigs(read(rows[i][0]), 3)}#{", #{Handles.joint_text(@now[:joint][i])}" if @now[:joint][i]}" },
            touched: @touched,
          }
        end

        # A point's settings, in the order a row lists them.
        KINDS = %i[height joint x].freeze

        # The name of setting +kind+ of point +i+ (from 0) in family +word+:
        # :"wave/3", :"wave/3/joint".
        def self.name_of(word, i, kind) = Session::Name.join(word, i + 1, *(kind unless kind == :height)).to_sym

        # [the path of its curve, its point from 0, :height, :joint, or :x] where
        # +name+ is the knob of a curve's point (:"bass/wavetable/wave/3/x"), or
        # nil.
        def self.point_of(name)
          m = NAME.match(name) or return nil
          [m[1].to_sym, m[2].to_i - 1, (m[3] || :height).to_sym]
        end
        NAME = %r{\A(.+/(?:wave|curve))/(\d+)(?:/(x|joint))?\z}

        # How joint +j+ reads: held, line, smooth, or its number (a word fits a
        # column of the surface's pane).
        def self.joint_text(j)
          { 0.0 => 'held', 0.5 => 'line', 1.0 => 'smooth' }.find { |v, _| (v - j).abs < 5e-3 }&.last || format('%.2f', j)
        end

        # What a node whose curve has points shows of itself (#curve_handles).
        module Shown
          # How many points it has (0 for most: asked on every look at a node's
          # settings, so a method, where a Proc makes objects).
          def curve_point_count = curve_handles&.count || 0

          # The points' settings, after the node's own: all heights, then the
          # joints, then the places.
          def param_info
            h = curve_handles or return super
            word = declared.each_value.find { |d| %i[wave curve].include?(d.respond_to?(:family) && d.family) }&.family or return super
            points = {}
            KINDS.each do |kind|
              h.count.times do |i|
                name = Handles.name_of(word, i, kind)
                k = cell_of(name)
                points[name] = GraphNode::Traversable.describe_param(k) if k.is_a?(GraphNode::Knob)
              end
            end
            points.empty? ? super : super.merge(points).freeze
          end

          def preview_data = curve_handles&.preview || super
        end

        # The Handles of +curve+ (a node's: .new's arguments), and whether another
        # node has them already.  In a unison's copies (.sharing) the first
        # copy's are everyone's: its node has the knobs, and the others follow.
        def self.for(curve, **options)
          shared, seen = Thread.current[:mb_sound_shared_curves]
          return [new(curve, **options), false] if shared.nil?
          key = [curve, options]
          n = seen[key] = (seen[key] || 0) + 1
          had = shared[[key, n]]
          [had || (shared[[key, n]] = new(curve, **options)), !had.nil?]
        end

        # What the copies of a new unison share (.sharing): one in a copy of
        # another shares with the same one in the others.
        def self.shared_by_copies
          shared, seen = Thread.current[:mb_sound_shared_curves]
          return {} if shared.nil?
          n = seen[:unison] = (seen[:unison] || 0) + 1
          shared[[:unison, n]] ||= {}
        end

        # Runs the block, a copy of a unison, with the Handles that the copies
        # before it left in +shared+ (a Hash).
        def self.sharing(shared, &) = Internal.with_local(:mb_sound_shared_curves, [shared, {}], &)

        # Declares the settings of a class's curve points, in a family named
        # +word+: :"wave/3" its third point's height, :"wave/3/x", and
        # :"wave/3/joint".  A node says which it has with #curve_handles (nil:
        # none), and writes them into its call with .print.
        def self.declare(owner, word)
          owner.include(Shown)
          what = { height: ['Height of point ', ''], joint: ['How point ', ' goes to the next: 0 held, 0.5 straight, 1 smooth through both'], x: ['Place of point ', ' in x'] }
          KINDS.each do |kind|
            owner.param kind, ->(node, i) { node.curve_handles.range(kind, i) }, per: word, named: ->(i) { name_of(word, i, kind) }, count: :curve_point_count,
              role: :shape, deliver: true, place: ->(_) { [:points] }, description: ->(i) { what[kind].join((i + 1).to_s) },
              read: ->(i) { curve_handles[kind, i] }, write: ->(v, i) { curve_handles[kind, i] = v }
          end
        end

        # The range of setting +kind+ of point +i+, its default the one written.
        def range(kind, i)
          case kind
          when :height then height_range(i)
          when :x then x_range(i)
          else (0.0..1.0).at(@joints[i] || 0.5)
          end
        end

        # The curve as written with the +values+ of its settings that a call can
        # say ({ setting's name => number }, a family of +word+'s); one it can't
        # leaves +values+.
        def printed(values, word)
          now = { height: [], x: [], joint: [] }
          count.times do |i|
            now[:height][i] = values[Handles.name_of(word, i, :height)]&.to_f
            now[:joint][i] = values[Handles.name_of(word, i, :joint)]&.to_f
            now[:x][i] = values[Handles.name_of(word, i, :x)]&.then { |v| place(v) }
          end
          # (points that would pass each other: their knobs say where they are)
          xs = @xs.each_index.map { |i| now[:x][i] || @xs[i] }
          unless stand?(xs)
            now[:x] = []
            count.times { |i| values.delete(Handles.name_of(word, i, :x)) }
          end
          moved(now)
        end

        private

        # +xs+ of a cycle, whose last point and first are neighbors too: nearer
        # than the gap they are one place, the cycle's start and end.
        def round_apart(xs)
          return xs unless @round && @span == (0.0..1.0) && xs.length > 1 && xs[0] + 1 - xs[-1] < @gap
          [0.0, *xs[1...-1], 1.0]
        end

        def movable?(i) = @span.begin < @span.end && !(@still && i == count - 1)

        # x +x+ as it reads: beats, seconds, Hz, dB, or as it is.
        def read(x) = @written.x_unit == :db ? x : shown(x)

        # x +x+ as its knob counts it: a level as a gain (Param.magnitude).
        def shown(x)
          case @written.x_unit
          when :bars then x * 4.0
          when :db then 10**(x / 20.0)
          when :key then Points.middle_c * 2.0**x
          else x
          end
        end

        # The other way.
        def place(v)
          v = v.to_f
          case @written.x_unit
          when :bars then v / 4
          when :db then 20 * Math.log10([v, 1e-10].max)
          when :key then Math.log2([v, 1e-3].max / Points.middle_c)
          else v
          end
        end

        # x +x+ as a point would have it.
        def typed_x(x)
          n = MB::M.sigfigs(read(x), 6)
          n = n.round if n == n.round
          case @written.x_unit
          when :bars then n.beats
          when :key then n.hz
          when :db then n.db
          when :seconds then n.seconds
          else x
          end
        end

        # Point value +v+ with height +y+ and joint +j+ in place of its own.
        def height_and_joint(v, i, y, j)
          y = nil if y == @heights[i]
          j = nil if j == @joints[i]
          return v if y.nil? && j.nil?

          list = v.is_a?(Array) ? v.dup : [v]
          shape = list.length == 3 || (list.length == 2 && Points.shape?(list[1])) ? list.pop : nil
          unless y.nil?
            from = @written.rows[i][1]
            list = list.length == 2 ? [with(level_by(from, i, y)), with(y)] : [with(y)]
          end
          shape = Joiner::JOINTS.key(j) || Curve.join(j) unless j.nil?
          list << shape unless shape.nil?
          list.length == 1 ? list[0] : list
        end

        # The value +from+ a jump arrives at, moved as its height went to +y+.
        def level_by(from, i, y)
          was = @heights[i]
          %i[hz db].include?(@written.unit) ? from * (y / was) : from + (y - was)
        end

        # Number +y+ as a value of the curve's.
        def with(y)
          case @written.unit
          when :hz then y.hz
          when :db then MB::M.sigfigs(20 * Math.log10([y, 1e-7].max), 6).db
          when :oct then y.oct
          else y
          end
        end

        # The range a height written as +y+ has.
        def height_span(y)
          case @written.unit
          when :hz then [20.0, *@heights].min..[20_000.0, *@heights].max
          when :db then [1e-3, *@heights].min..[10**(12 / 20.0), *@heights].max
          when :oct
            m = [4.0, *@heights.map(&:abs)].max
            -m..m
          else
            return [@range.begin, *@heights].min..[@range.end, *@heights].max if @range
            m = @heights.map(&:abs).max
            m = m <= 1 ? 1.0 : m * 2
            (@heights.min < 0 ? -m : 0.0)..m
          end
        end

        def with_unit(range, y)
          case @written.unit
          when :hz then (range.begin.hz..range.end.hz).at(y.hz)
          when :db then (with(range.begin)..with(range.end)).at(with(y))
          else (range.begin.to_f..range.end.to_f).at(y)
          end
        end

        @kept = {}
        @lock = Mutex.new

        # The curves made last ({ [written, numbers] => Points }).
        KEPT = 64

        # The one of +written+ at the settings +now+ (#now) for +what+, else the
        # block's of them.
        def self.kept(written, now, what = nil)
          key = [written.object_id, now, what].freeze
          hit = @lock.synchronize { @kept[key] }
          return hit[1] if hit
          made = yield now
          @lock.synchronize {
            @kept[key] = [written, made] # (which keeps its id its own)
            @kept.shift while @kept.length > KEPT
          }
          made
        end
      end
    end
  end
end
