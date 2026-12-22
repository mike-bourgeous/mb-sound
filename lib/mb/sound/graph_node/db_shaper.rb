module MB
  module Sound
    module GraphNode
      # A waveshaper whose transfer curve is drawn on a dB-in / dB-out scale
      # (after Sonic Foundry's DirectX Distortion): each sample x becomes
      #
      #     y = sign(x) * 10^(T(20 log10 |x|) / 20)
      #
      # where T is a Dynamics::Transfer built from compander-style points
      # (GraphNode#shape_db; Dynamics::Transfer.points with outputs free to
      # fall, so curves may fold back), straight lines between the points by
      # default (:linear) or monotone cubics (:cubic), with vertical steps
      # where two points share an input (the second point's output at the
      # step and above; the antiderivative only bends there, so the ADAA
      # integral stays exact across it).  Negative samples go
      # through +negative+ (another Transfer), or through the positive curve
      # mirrored (nil, odd symmetry).  Zero stays zero.
      #
      # Above the last point (+above+) the curve continues its last segment
      # (:line, the default), so inputs over full scale keep following it
      # (no clamp: add #clip after it for a ceiling), or continues from the
      # last point with slope 1 (:unity, a fixed gain, as the DirectX
      # Distortion does).  Below the first point (+below+):
      # - :line (default, as the compander does) continues the first
      #   segment's line; its slope must be above 0 (else quiet input would
      #   come out louder, and silence as noise)
      # - :unity continues from the first point with slope 1 (a fixed gain)
      # - :silence gives 0 (a per-sample gate: crossover distortion)
      #
      # With +table+ (DbShaper.build, GraphNode#shape_db), the curve is read
      # as a table with an entry every +table+ dB of input (on a grid from 0
      # dB) and straight lines in AMPLITUDE between entries, wherever that
      # differs from the drawn curve by more than CHORD_DB: a vertical step
      # becomes an amplitude ramp over the entry below it, and a segment
      # drawn steeper than an entry is wide plays as that ramp too, as
      # table-driven plug-ins (the DirectX Distortion's 0.1 dB table) play
      # them.  The ramps are written as dB-linear chords within CHORD_DB of
      # the amplitude line, so both versions (and the ADAA integral, closed
      # form per chord) use the same curve.  See DbShaper.tabulate.
      #
      # +mix+ (0..1) blends the shaped signal with the input, phase-aligned
      # in the antialiased version too (it scales the shaper's departure
      # from the input inside the ADAA).
      #
      # Antialiasing (+antialias+ true, the default) is the curve shapers'
      # (FastClip.shape_curve, CurveShaper): first-order ADAA of the curve's
      # excess over the input plus a half-sample allpass on the input, so
      # the output is half a sample late with a flat level.  A straight
      # line in dB is a power law (f(u) = f0 (u / u0)^p), so the curve
      # integrates in closed form (the kernel's dB form, rows of [u0, f0,
      # p, c0]): exact at every level, no table and no input range.  Cubic
      # segments are cut into dB-linear chords within CHORD_DB of the cubic
      # for the antialiased version.  The plain version (+antialias+ false,
      # GraphNode#ashape_db) evaluates T itself (FastClip.shape_db, mirror
      # .plain_ruby), exact, for control signals.
      class DbShaper
        include GraphNode
        include SampleRateHelper
        # (its antialiasing state moves to a rebuilt shaper: #carry_adopt)
        node_traits memory: :short, carry: :adopt

        include Declared # (before Presettable, whose `param` is a preset's)
        extend MB::Sound::Presettable

        # The ways below the first point (see the class description).
        BELOW = %i[line unity silence].freeze

        # The ways above the last point (see the class description).
        ABOVE = %i[line unity].freeze

        # Settings a preset may give (GraphNode#shape_db's keywords).
        KEYS = %i[points negative interpolation below above mix].freeze

        # Largest dB distance of the antialiased version's chords from a
        # cubic segment.
        CHORD_DB = 0.01

        # The most chords per cubic segment.
        MAX_CHORDS = 4096

        # The table entry spacing in dB that +table: true+ means (the
        # DirectX Distortion's).
        TABLE_DB = 0.1

        # Evaluations per table interval when looking for the drawn curve's
        # departure from the amplitude line (DbShaper.tabulate).
        TABLE_PROBES = 16

        # The deepest bisection of an amplitude ramp into dB-linear chords
        # (2^12 = 4096 chords at most).
        TABLE_DEPTH = 12

        # Exponents this close to -1 integrate as a logarithm (the C
        # kernel's DB_LOG_Q).
        LOG_Q = 1e-9

        # The kernel's map (identity in and out, natural, unbounded range)
        # and edge mode (:none: the dB form holds for every input).
        MAP = Numo::DFloat[0.0, 1.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 0.0, 1.0, -Float::INFINITY, Float::INFINITY].freeze
        EDGES = CurveShaper::EDGES[:none]

        preset_family :shape_db, kind: :effect, label: 'shape_db preset', keys: KEYS,
          about: 'dB-domain waveshapers (transfer curves in dB): sig.shape_db(:fuzz)',
          apply: ->(name, input, **options) { input.shape_db(name, **options) },
          code: ->(e) { "sig.shape_db(#{e.name.inspect})" }

        # Its settings on the node itself (live knobs M5; GraphNode::Declared;
        # the lines below are its presets'), each from the next block on.
        own = Declared::ClassMethods
        own.instance_method(:param).bind_call(self, :mix, -> { (0.0..1.0).at(1.0) }, role: :mix, deliver: true, description: 'Shaped share (0 dry, 1 all shaped)',
                                              write: ->(v) { @mix = v; refresh })
        { interpolation: [%i[linear cubic], 'Lines between points in dB, or monotone cubics'], above: [ABOVE, 'Above the last point: its line, or unity slope'],
          below: [->(node) { node.below_choices }, 'Below the first point: its line, unity slope, or silence'] }.each do |name, (list, about)|
          own.instance_method(:option).bind_call(self, name, list, role: :shape, description: about, write: ->(v) { turn_shape(name, v) })
        end
        own.instance_method(:option).bind_call(self, :antialias, [true, false], role: :tone, place: [:antialias], description: 'Antialiased (half a sample late), or plain',
                                               write: ->(on) { @antialias = on; refresh })
        exempt :positive, :negative, :table, :remake, "the curve's points: data"

        param :mix, 1.0, range: 0.0..1.0, description: 'Shaped share (0 dry, 1 all shaped; phase-aligned)'
        param :interpolation, :linear, range: %i[linear cubic], description: 'Lines between points in dB, or monotone cubics'
        param :below, :line, range: BELOW, description: 'Below the first point: continue its line, unity slope, or silence'
        param :above, :line, range: ABOVE, description: 'Above the last point: continue its line, or unity slope'

        # Generic curves (never the maintainer's plugin settings).
        preset :soft_knee, points: { -84.db => -84.db, -24.db => -24.db, -12.db => -14.db, 0.db => -9.db }.freeze, interpolation: :cubic,
          tags: %i[gentle saturation warm], about: 'Unity up to -24 dB, then a soft knee leveling off near -9 dB'
        preset :fuzz, points: { -84.db => -60.db, -48.db => -18.db, -24.db => -9.db, 0.db => -6.db }.freeze,
          tags: %i[fuzz loud dirty], about: 'Quiet parts raised by up to 30 dB, peaks held near -6 dB: a dense fuzz'
        preset :fold_back, points: { -84.db => -84.db, -12.db => -6.db, 0.db => -24.db }.freeze,
          tags: %i[harsh fold aggressive], about: 'Rises to -6 dB at -12 dB in, then folds back down to -24 dB at full scale'
        preset :gate, points: { -84.db => -120.db, -40.db => -100.db, -30.db => -30.db, 0.db => 0.db }.freeze,
          tags: %i[gate crossover sputter], about: 'Unity above -30 dB, almost nothing below -40 dB: a per-sample gate (crossover grit)'
        preset :asymmetric, points: { -84.db => -84.db, -20.db => -20.db, 0.db => -6.db }.freeze,
          negative: { -84.db => -84.db, -30.db => -30.db, -12.db => -14.db, 0.db => -14.db }.freeze,
          tags: %i[even warm tube], about: 'A soft top half and a flat-topped bottom half: even harmonics'

        # The positive and negative Dynamics::Transfer curves (negative nil
        # when mirrored).
        attr_reader :positive, :negative

        # How the curves continue below their first points (see BELOW).
        attr_reader :below

        # How the curves continue above their last points (see ABOVE).
        attr_reader :above

        # The shaped share (0..1).
        attr_reader :mix

        # True if antialiased.
        attr_reader :antialias

        # Shapes +source+ through Dynamics::Transfer +positive+ (and
        # +negative+ for negative samples, or nil to mirror the positive
        # curve), continuing below the first points by +below+, mixed by
        # +mix+ (see the class description).
        def initialize(source, positive:, negative: nil, below: :line, above: :line, mix: 1.0, antialias: true, interpolation: :linear, remake: nil)
          @source = source.get_sampler
          @sample_rate = @source.sample_rate
          [positive, negative].compact.each do |t|
            raise ArgumentError, "dB shaper curves are Dynamics::Transfers (got #{t.class})" unless t.is_a?(Dynamics::Transfer)
          end
          raise ArgumentError, "below must be one of #{BELOW.inspect} (got #{below.inspect})" unless BELOW.include?(below)
          raise ArgumentError, "above must be one of #{ABOVE.inspect} (got #{above.inspect})" unless ABOVE.include?(above)
          raise ArgumentError, "mix must be a number from 0 to 1 (got #{mix.inspect})" unless mix.is_a?(Numeric) && (0..1).cover?(mix)

          @positive = positive
          @negative = negative
          @below = below
          @above = above
          @mix = mix.to_f
          @steady_in = nil
          @antialias = !!antialias
          @interpolation = interpolation
          @remake = remake # (interpolation -> the two halves' curves)
          refresh

          @state = [0.0, 0.0, 0.0, 0]
          @buf = nil
          @steady_in = FrozenView::Key.new # (see FrozenView)
          @steady_out = nil
          @node_type_name = "#{'a' unless @antialias}shape_db"
        end

        # The tables the kernels read, from the settings as they are now.
        def refresh
          pos = DbShaper.half(@positive, @below, @above)
          neg = @negative && DbShaper.half(@negative, @below, @above)
          @pos_table = pos[:table]
          @neg_table = neg && neg[:table]
          @pos_floor = pos[:floor]
          @neg_floor = neg ? neg[:floor] : pos[:floor]
          rows = pos[:rows] + (neg ? neg[:rows] : [])
          @rows = [@mix, pos[:rows].length.to_f / 4, neg ? neg[:rows].length.to_f / 4 : 0.0, *rows].freeze
          @coeffs = @antialias ? Numo::DFloat.cast(@rows).freeze : nil
          @steady_in&.clear
          @steady_out = nil
        end
        private :refresh

        # What can stand below the first point: its line only where it falls
        # toward silence, for every curve the interpolation may give.
        def below_choices
          curves = @remake ? %i[linear cubic].flat_map { |i| @remake.(i) }.compact : [@positive, @negative].compact
          curves.any? { |t| DbShaper.below_problem(t) } ? BELOW - [:line] : BELOW
        end

        def turn_shape(name, v)
          instance_variable_set(:"@#{name}", v)
          @positive, @negative = @remake.(v) if name == :interpolation && @remake
          refresh
        end

        # Call +c+ as `shape_db` or `ashape_db` by its antialiasing, for
        # printing (Session::Container).
        def print_setting_call(c, _values)
          return nil unless %i[shape_db ashape_db].include?(c.name)
          c.dup.tap { |d|
            d.name = @antialias ? :shape_db : :ashape_db
            d.kwargs = c.kwargs.except(:antialias)
          }
        end

        def sources
          { input: @source }
        end

        # Session::Carry's adoption (NodeTraits' +carry+ :adopt): true if
        # shaper +old+ antialiases alike (its state fits; the curve may
        # differ).
        def carry_fits?(old)
          old.class == self.class && old.instance_variable_get(:@antialias) == @antialias
        end

        # Takes over shaper +old+'s antialiasing state (the previous input
        # and the allpass).
        def carry_adopt(old)
          NodeTraits.swap_ivars(self, old, ADOPT_IVARS)
        end

        ADOPT_IVARS = %i[@state].freeze

        def sample(count)
          data = @source.sample(count)
          return nil if data.nil?
          raise ArgumentError, 'dB shapers take real signals' if data.is_a?(Numo::SComplex) || data.is_a?(Numo::DComplex)

          @buf = Numo::SFloat.zeros(data.length) if @buf.nil? || @buf.length != data.length
          @buf[0..] = data unless MB::Sound::Kernels.copy(@buf, data)

          unless @antialias
            # A steady input (the same frozen buffer again with the same
            # generation; see FrozenView) gives the same output, as in
            # CurveShaper
            if @steady_in.match?(data)
              return @steady_out if @steady_out

              plain_in_place(@buf)
              return @steady_out = @buf.dup.freeze
            end
            @steady_in.set(data)
            @steady_out = nil

            return plain_in_place(@buf)
          end

          Kernels.shape_curve(@buf.inplace!, CurveShaper::FORMS[:db], @coeffs, nil, nil, nil, MAP, EDGES, false, @state).not_inplace!
        end

        # The plain (exact) shaper of +buf+, in place.
        def plain_in_place(buf)
          Kernels.shape_db(buf.inplace!, @pos_table, @neg_table, @mix, @pos_floor, @neg_floor).not_inplace!
        end

        # The plain (exact) shaper of +data+ (a new SFloat).
        def plain(data)
          plain_in_place(Numo::SFloat.cast(data).dup)
        end

        def to_s
          "#{super} -- #{@node_type_name}(#{@positive}#{", negative #{@negative}" if @negative}, below #{@below}#{", above #{@above}" if @above != :line}#{", mix #{@mix}" if @mix != 1})"
        end

        # Builds the shaper of GraphNode#shape_db on +input+: +points+ (a
        # preset name, nil for :soft_knee, or compander-style points plus
        # keyword points +more+) with the other settings over the preset's.
        # A first segment that can't continue below (:line with a slope at
        # most 0) goes through MB::Sound.live_error (live mode: :unity).
        #
        # +table+ (nil, true for TABLE_DB, or an entry spacing like 0.1.db)
        # reads both curves as tables straight in amplitude between entries
        # (DbShaper.tabulate).
        def self.build(input, points, more, negative: nil, interpolation: nil, below: nil, above: nil, mix: nil, antialias: true, table: nil)
          bad = more.keys.reject { |k| k.is_a?(Numeric) }
          raise ArgumentError, "Unknown shape_db options: #{bad.map(&:inspect).join(', ')}#{Library.suggest(bad[0], KEYS + [:antialias])}" unless bad.empty?

          settings = {}
          if points.is_a?(Symbol) || (points.nil? && more.empty?)
            settings = preset_settings(points || :soft_knee)
            points = settings[:points]
          end
          negative = settings.fetch(:negative, :mirror) if negative.nil?
          interpolation ||= settings.fetch(:interpolation, :linear)
          below ||= settings.fetch(:below, :line)
          above ||= settings.fetch(:above, :line)
          mix = settings.fetch(:mix, 1.0) if mix.nil?
          mix = GraphNode.build_setting(mix) # (a param or knob is read once while building)
          raise ArgumentError, "negative must be :mirror or points (got #{negative.inspect})" if negative.is_a?(Symbol) && negative != :mirror
          raise ArgumentError, "below must be one of #{BELOW.inspect} (got #{below.inspect})" unless BELOW.include?(below)

          width = table_width(table)
          remake = ->(interp) {
            halves = [transfer(points, more, interp), (transfer(negative, {}, interp) unless negative == :mirror)]
            width ? halves.map { |t| t && tabulate(t, width) } : halves
          }
          pos, neg = remake.(interpolation)
          if below == :line
            problem = [pos, neg].compact.lazy.map { |t| below_problem(t) }.find(&:itself)
            if problem
              MB::Sound.live_error(ArgumentError.new(problem))
              below = :unity
            end
          end

          new(input, positive: pos, negative: neg, below: below, above: above, mix: mix, antialias: antialias, interpolation: interpolation, remake: remake)
        end

        # A Dynamics::Transfer from compander-style +points+ and keyword
        # points +more+ (DynamicsMethods.point_rows), outputs free to fall.
        def self.transfer(points, more, interpolation)
          rows = DynamicsMethods.point_rows(points, more, 'shape_db')
          t = Dynamics::Transfer.points(rows, interpolation: interpolation, monotonic: false, steps: true)
          Dynamics::Transfer.new(t.segments, description: t.description.sub(/\Acompand /, ''))
        end

        # The table entry spacing in dB for #build's +table+ option (nil for
        # none).
        def self.table_width(table)
          return nil if table.nil? || table == false
          return TABLE_DB if table == true
          unless table.is_a?(MB::Sound::Decibels) && table.to_db > 0 && table.to_db.finite?
            raise ArgumentError, "shape_db's table is true (#{TABLE_DB} dB entries) or an entry spacing in dB above 0, like 0.1.db (got #{table.inspect})"
          end
          table.to_db.to_f.round(9) # (0.25.db.to_db is 0.2500000000000005)
        end

        # Dynamics::Transfer +transfer+ read as a table with an entry every
        # +width+ dB of input (entries at whole multiples of +width+, each
        # the curve's value there, the later point at a vertical step) and
        # straight lines in amplitude between them, where those differ from
        # the curve by more than CHORD_DB somewhere in the interval: those
        # intervals become dB-linear chords within CHORD_DB of the amplitude
        # line; the rest of the curve is unchanged.  Only whole intervals
        # between the first and last points count (below and above them the
        # +below+ and +above+ rules apply).
        def self.tabulate(transfer, width)
          segs = transfer.segments
          x_first = segs[0][0]
          x_last = segs[-1][0]
          curve = ->(x) { Dynamics::Transfer.evaluate(segs, x) }
          k0 = (x_first / width - 1e-9).ceil
          k1 = (x_last / width + 1e-9).floor
          ramps = []
          (k0...k1).each do |k|
            ta = (k * width).round(9) # (entries at whole tenths read as written: -34.1, not -34.10000000000001)
            tb = ((k + 1) * width).round(9)
            ea = curve.(ta)
            eb = curve.(tb)
            line = amplitude_line(ta, ea, tb, eb)
            probes = (1...TABLE_PROBES).map { |j| ta + (tb - ta) * j / TABLE_PROBES } << (tb - (tb - ta) * 1e-9)
            next if probes.all? { |x| (curve.(x) - line.(x)).abs <= CHORD_DB }
            if ramps.last && (ramps.last[1] - ta).abs < 1e-9 * width
              ramps.last[1] = tb # (adjacent ramps merge their bounds; their chords still follow each entry)
              ramps.last[2] << [tb, eb]
            else
              ramps << [ta, tb, [[ta, ea], [tb, eb]]]
            end
          end
          return transfer if ramps.empty?

          inner = []
          starts = (segs[1...-1].map(&:first) + ramps.flat_map { |r| r[0, 2] }).uniq.sort
          starts.each do |a|
            next if a >= x_last
            next if ramps.any? { |ra, rb, _| a > ra && a < rb } # (inside a ramp)
            ramp = ramps.find { |ra, _, _| ra == a }
            if ramp
              ramp[2].each_cons(2) { |(xa, ya), (xb, yb)| inner.concat(ramp_chords(xa, ya, xb, yb)) }
            else
              inner << rebase(segs, a)
            end
          end
          described = "#{transfer.description}, table #{fmt(width)} dB"
          Dynamics::Transfer.new([segs[0], *inner, segs[-1]].map(&:freeze).freeze, description: described)
        end

        # The amplitude line from (+xa+ dB in, +ya+ dB out) to (+xb+, +yb+)
        # as a function of dB in giving dB out.
        def self.amplitude_line(xa, ya, xb, yb)
          ua = 10.0**(xa / 20.0)
          ub = 10.0**(xb / 20.0)
          va = 10.0**(ya / 20.0)
          vb = 10.0**(yb / 20.0)
          ->(x) { 20.0 * Math.log10(va + (vb - va) * (10.0**(x / 20.0) - ua) / (ub - ua)) }
        end

        # dB-linear segments within CHORD_DB of the amplitude line from
        # (+xa+, +ya+) to (+xb+, +yb+) (dB in, dB out), by bisection.
        def self.ramp_chords(xa, ya, xb, yb)
          line = amplitude_line(xa, ya, xb, yb)
          out = []
          split = lambda do |x0, y0, x1, y1, depth|
            ok = depth >= TABLE_DEPTH || [0.25, 0.5, 0.75].all? { |f|
              x = x0 + (x1 - x0) * f
              (y0 + (y1 - y0) * f - line.(x)).abs <= CHORD_DB
            }
            if ok
              out << [x0, y0, (y1 - y0) / (x1 - x0), 0.0, 0.0]
            else
              xm = (x0 + x1) * 0.5
              ym = line.(xm)
              split.(x0, y0, xm, ym, depth + 1)
              split.(xm, ym, x1, y1, depth + 1)
            end
          end
          split.(xa, ya, xb, yb, 0)
          out
        end

        # The segment of +segs+ in effect at +x+ (the last starting at or
        # below it), rewritten to start at +x+ (a Taylor shift of its cubic).
        def self.rebase(segs, x)
          s = segs.select { |seg| seg[0] <= x }.last
          return s if s[0] == x
          h = x - s[0]
          _, y0, a, b, c = s
          [x, y0 + h * (a + h * (b + h * c)), a + h * (2 * b + 3 * c * h), b + 3 * c * h, c]
        end

        # Why +transfer+ can't continue its first segment's line below its
        # first point (a slope at most 0), or nil.
        def self.below_problem(transfer)
          x0, _, slope = transfer.segments[0]
          return nil if slope > 0
          "the shape_db curve below its first point (#{fmt(x0)} dB) falls or stays flat (slope #{fmt(slope)}), " \
            'so quiet input would come out louder; give below: :unity or :silence, or a lower point'
        end

        # The plain shaper's segment table, floor, and the antialiased
        # version's power-law rows for one half's Dynamics::Transfer
        # +transfer+ with +below+ and +above+ ({ table:, floor:, rows: },
        # rows flat).
        def self.half(transfer, below, above = :line)
          segs = transfer.segments.dup
          x0, y0, = segs[0]
          problem = below == :line && below_problem(transfer)
          raise ArgumentError, problem if problem
          segs[0] = [x0, y0, 1.0, 0.0, 0.0].freeze if below == :unity
          segs[-1] = [*segs[-1][0, 2], 1.0, 0.0, 0.0].freeze if above == :unity
          {
            table: Numo::DFloat.cast(segs.flatten).freeze,
            floor: below == :silence ? x0.to_f : -Float::INFINITY,
            rows: power_rows(segs, below == :silence).flatten,
          }
        end

        # Rows [u0, f0, p, c0] of the dB form (see the class description)
        # for transfer segments +segs+ (the first is the line below the
        # first point; +silent+ zeroes it).  Linear segments map to one row
        # each; cubic ones to chords within CHORD_DB.
        def self.power_rows(segs, silent)
          pieces = []
          segs.each_with_index do |s, i|
            if (s[3] == 0 && s[4] == 0) || i == segs.length - 1
              pieces << [s[0], s[1], s[2]]
              next
            end

            x1 = segs[i + 1][0]
            h = x1 - s[0]
            curv = [(2 * s[3]).abs, (2 * s[3] + 6 * s[4] * h).abs].max
            n = (h * Math.sqrt(curv / (8 * CHORD_DB))).ceil.clamp(1, MAX_CHORDS)
            n.times do |k|
              xa = s[0] + h * k / n
              xb = k == n - 1 ? x1 : s[0] + h * (k + 1) / n
              ya = Dynamics::Transfer.evaluate([s], xa)
              yb = Dynamics::Transfer.evaluate([s], xb)
              pieces << [xa, ya, (yb - ya) / (xb - xa)]
            end
          end

          rows = []
          pieces.each_with_index do |(x, y, p), k|
            u0 = 10.0 ** (x / 20.0)
            if k == 0
              rows << (silent ? [u0, 0.0, 1.0, 0.0] : [u0, 10.0 ** (y / 20.0), p, 10.0 ** (y / 20.0) * u0 / (p + 1.0)])
            else
              rows << [u0, 10.0 ** (y / 20.0), p, half_integral_row(rows[-1], u0)]
            end
          end
          rows
        end

        # The integral from 0 to +u+ of one row's power law (the C
        # db_half_integral for a known row).
        def self.half_integral_row(r, u)
          q = r[2] + 1.0
          v = u / r[0]
          return r[3] + r[1] * r[0] * Math.log(v) if q.abs < LOG_Q
          r[3] + r[1] * r[0] * (v**q - 1.0) / q
        end

        # The row of +rows+ (a flat Array from +start+, +n+ rows) for
        # magnitude +u+ (the C db_row): its index in rows.
        def self.row_index(rows, start, n, u)
          lo = 0
          hi = n - 1
          while lo < hi
            mid = (lo + hi + 1) / 2
            if rows[start + mid * 4] <= u
              lo = mid
            else
              hi = mid - 1
            end
          end
          start + lo * 4
        end

        # Ruby mirror of the C db_f: the dB form at signed +x+ for the flat
        # coefficient Array +c+ ([mix, positive rows, negative rows, rows...]).
        def self.form_f(c, x)
          neg = x < 0 && c[2] > 0
          start = neg ? 3 + c[1].to_i * 4 : 3
          n = neg ? c[2].to_i : c[1].to_i
          u = x.abs
          f = if u > 0
                j = row_index(c, start, n, u)
                c[j + 1] * (u / c[j])**c[j + 2]
              else
                0.0
              end
          f = -f if x < 0
          c[0] == 1.0 ? f : x + c[0] * (f - x)
        end

        # Ruby mirror of the C db_integral.
        def self.form_integral(c, x)
          neg = x < 0 && c[2] > 0
          start = neg ? 3 + c[1].to_i * 4 : 3
          n = neg ? c[2].to_i : c[1].to_i
          u = x.abs
          big_f = if u > 0
                    j = row_index(c, start, n, u)
                    half_integral_row(c[j, 4], u)
                  else
                    0.0
                  end
          return big_f if c[0] == 1.0
          half = 0.5 * x * x
          half + c[0] * (big_f - half)
        end

        # Ruby mirror of MB::Sound::FastClip.shape_db (the same arguments,
        # the result written in place like the C kernel).
        def self.shape_db_ruby(buf, positive, negative, mix, floor_positive, floor_negative)
          pos = positive.to_a.each_slice(5).to_a
          neg = negative ? negative.to_a.each_slice(5).to_a : pos
          m = mix.to_f
          out = Numo::SFloat.cast(buf.to_a.map { |s|
            x = s.to_f
            y = 0.0
            if x != 0
              is_neg = x < 0
              l = 20.0 * Math.log10(x.abs)
              unless l < (is_neg ? floor_negative : floor_positive)
                y = 10.0**(Dynamics::Transfer.evaluate(is_neg ? neg : pos, l) / 20.0)
                y = -y if is_neg
              end
            end
            m == 1.0 ? y : x + m * (y - x)
          })
          Kernels.inplace_result(buf, out)
        end

        def self.fmt(v)
          v == v.round ? v.round.to_s : MB::M.sigfigs(v, 4).to_s
        end
        private_class_method :fmt
      end

      Kernels.register :shape_db, c: FastClip.method(:shape_db), ruby: DbShaper.method(:shape_db_ruby),
        about: 'the exact dB-domain waveshaper (DbShaper with antialias off)'
    end
  end
end
