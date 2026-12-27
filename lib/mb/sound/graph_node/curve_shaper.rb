module MB
  module Sound
    module GraphNode
      # Shapes a signal through a tweening curve (MB::Sound::Curve): the
      # input range (default 0..1) is mapped onto the curve's 0..1, and the
      # curve's 0..1 onto the output range (default 0..1).  Created by
      # GraphNode#ease (antialiased) and #aease (plain).  It generalizes the
      # smoothstep: `ease(:smoothstep)` is the smoothstep shaper, and any
      # curve works, e.g. an LFO reshaped into bounces or rhythmic steps, or
      # a sine through an elastic or bouncing transfer curve (a waveshaper).
      #
      # A curve drawn by its points (`Curve[0 => 0, 0.2 => 1, 1 => 0]`,
      # Curve::Points) reads the input as its x and gives its values, both as
      # typed: its input range is the curve's own unless given another, which
      # stretches it.  Values in a unit come out in it (Hz, a gain, octaves).
      # A curve over notes reads a key or a frequency, and any other with units
      # for x is refused unless it is stretched (Curve::Points#fit), over the
      # source's own range or the input range given (Curve::Reading.signal).
      #
      # Inputs outside the input range (+edges+):
      # - :clamp (default) - hold the curve's end values
      # - :extend - the formula itself where it holds outside 0..1 (linear,
      #   sine, dB curves), else a line with the curve's slope at that end
      # - :wrap - repeat the curve (a phasor or ramp becomes a sawtooth of
      #   curve shapes)
      # - :mirror - ping-pong (0..1 forward, 1..2 backward, ...)
      # - :none (alias :raw) - the raw formula (plain shapers, or curves
      #   with a closed form when antialiased)
      # With +symmetric+ the curve shapes the magnitude (input range 0..m)
      # and the sign is restored, an odd waveshaper for bipolar audio
      # (output -k..k for an output range 0..k).
      #
      # Antialiasing (+antialias+ true, the default) works like #softclip's
      # (see MB::Sound::Shaper): first-order antiderivative antialiasing of
      # the curve's excess over the straight line from the input range to
      # the output range, plus a half-sample Thiran allpass on that straight
      # line, so the output is delayed by half a sample and its level stays
      # flat.  The allpass's high band is scaled by the curve's mean slope
      # (limited to -1..1) and the output limited to the curve's extent for
      # :clamp, :wrap, and :mirror (2026-11-10: bright input no longer
      # leaks through flat parts).  The edge mode is part of the integrated function, so the
      # kinks of :clamp and the jumps of :wrap and :steps are antialiased
      # too.  Polynomial, cosine, and exponential curves integrate in closed
      # form; the others (elastic, bounce, squiggle, bezier, composed curves,
      # Procs) through a table of the antiderivative (4096 cells, cubic
      # Hermite).  The kernel is MB::Sound::FastClip.shape_curve; .shape_ruby
      # is its exact mirror.  Plain shapers (#aease) apply the curve
      # exactly, for control signals (LFO gates, stepped automation).
      class CurveShaper
        include GraphNode
        include SampleRateHelper
        include OctaveRange
        # (its antialiasing state moves to a rebuilt shaper: #carry_adopt)
        node_traits memory: :short, carry: :adopt, slept: :slept

        # Declared parameters (live knobs M5; GraphNode::Declared), each from
        # the next block on: the ends of the input and output ranges, and what
        # `ease` was told of its curve (a name, its overshoot or cycles).
        include Declared

        # Seconds between two curves of a moving overshoot or count of cycles
        # (0.3 to 1.2 ms each, for most a table of 4096 cells).
        CURVE_PACE = 0.01

        %i[in_low in_high out_low out_high].each_with_index do |name, i|
          param name, ->(node) { node.range_span(i) }, role: :level, deliver: true, place: [name],
            description: ['Input where the curve starts', 'Input where the curve ends', 'What it gives at the start', 'What it gives at the end'][i],
            read: -> { (i < 2 ? @input : @output).then { |x| i.even? ? x.begin : x.end } unless @whole_call || (i < 2 ? @convert : @curve.unit) }, write: ->(v) { turn_range(i, v) }
        end
        option :curve, -> { MB::Sound::Curve.names }, role: :shape, place: [:curve], description: 'Its shape', prepare: -> { MB::Sound::Curve.prepare_names },
          read: -> { @curve_name if @curve_options.empty? && @code_edges != :none }, write: ->(name) { self.curve = name }
        param :overshoot, -> { (0.0..1.0).at(0.1) }, role: :shape, deliver: true, pace: CURVE_PACE, place: [:overshoot], description: 'How far the curve passes its end',
          read: -> { @curve_options[:overshoot]&.to_f }, write: ->(v) { turn_curve(:overshoot, v) }
        param :cycles, -> { (0.5..12.0).at(3.0) }, role: :shape, deliver: true, pace: CURVE_PACE, place: [:cycles], description: 'How often the curve swings',
          read: -> { @curve_options[:cycles]&.to_f }, write: ->(v) { turn_curve(:cycles, v) }
        option :edges, ->(node) { node.edge_choices }, role: :shape, description: 'What the curve does past its ends', read: -> { @edges unless @whole_call }, write: ->(e) { @edges = e; refresh }
        option :symmetric, [false, true], role: :shape, description: 'The same curve below zero, upside down', read: -> { @symmetric unless @whole_call || @below }, write: ->(on) { @symmetric = on; refresh }
        option :antialias, [true, false], role: :tone, place: { nil => :antialias, aease: nil, ashape_curve: nil }, description: 'Antialiased (half a sample late), or plain', read: -> { @antialias unless @whole_call }, write: ->(on) { @antialias = on; refresh }
        # (the points of a drawn curve, each move faded over #fade_length)
        MB::Sound::Curve::Handles.declare(self, :curve)
        exempt :points, 'what its points are, where its call draws the curve another way (Curve#lfo, MapNode)'
        exempt :range, :input, :output, 'their ends: in_low, in_high, out_low, out_high'
        exempt :written, 'how the call said its curve'
        exempt :branch, 'its source, as the cable that makes it reads it (MapNode)'
        exempt :reading, 'how its source\'s numbers become the curve\'s x (MapNode, Curve#lfo)'

        # Curve sources of the C kernel (:db is GraphNode::DbShaper's
        # dB-domain curve, piecewise power laws on the signed input).
        FORMS = { table: 0, poly: 1, cos: 2, exp: 3, db: 4 }.freeze

        # Edge modes of the C kernel (see the class description).
        EDGES = { clamp: 0, extend: 1, wrap: 2, mirror: 3, none: 4 }.freeze

        # Inputs closer than this use the curve at their midpoint (as
        # MB::Sound::Shaper::TINY).
        TINY = 1e-6

        # The half-sample Thiran allpass coefficient (MB::Sound::Shaper::ALLPASS).
        ALLPASS = 1.0 / 3.0

        # Curvatures of Curve.db below this use a table instead of the
        # closed form (whose e^(cx) - 1 loses precision).
        EXP_MIN_CURVATURE = 1e-3

        # The MB::Sound::Curve, as given (a drawn one over its own x).
        attr_reader :curve

        # The input and output ranges (Ranges of Floats).
        attr_reader :input, :output

        # The edge mode (see the class description).
        attr_reader :edges

        # True for an odd (symmetric) shaper.
        attr_reader :symmetric

        # True if antialiased.
        attr_reader :antialias

        # Shapes +source+ through +curve+ (anything Curve.from takes) from
        # +input+ (nil for the curve's own) to +output+ (Ranges; a number n
        # means 0..n) with +edges+ (see the class description).  +branch+ is
        # +source+'s sampler where the caller has one, and +reading+ how the
        # curve reads it (a Curve::Reading::Signal).  +points+ is the curve's
        # points where they turn (Curve::Handles) and a Proc that reads the curve
        # they make as +reading+ does; false: they don't turn here.
        def initialize(source, curve:, input: nil, output: nil, edges: :clamp, symmetric: false, antialias: true, written: nil, branch: nil, reading: nil, points: nil)
          @source = branch || source.get_sampler
          @reads_real = !branch.nil? # (a cable reads a complex source's real part: MapNode)
          @sample_rate = @source.sample_rate
          @curve = curve.is_a?(MB::Sound::Curve) ? curve : MB::Sound::Curve.from(curve)
          raise ArgumentError, 'A curve shaper needs a curve' if @curve.nil?
          given = @curve
          read = ->(c) { MB::Sound::Curve::Reading.signal(c, source, input: input, call: antialias ? :ease : :aease) }
          @reading = reading || read.(@curve)
          points = [MB::Sound::Curve::Handles.for(given), read] if points.nil? && reading.nil? && given.points
          (@handles, @shared), @redraw = points
          @seen = 0        # (Handles#turns at the last #redraw)
          @left = 0        # (samples of a fade from @was to come)
          @was = nil       # (what the curve was: #look)
          @curve = @reading.curve
          input = @reading.input
          @convert = !@reading.convert.nil?
          @travel = @reading.travel
          @whole_call = @reading.whole # (a call that says all of it: no setting of this node's has a place there)
          if output && @curve.unit
            raise ArgumentError, "This curve gives #{MB::Sound::Curve::Points::UNITS[@curve.unit]} already (#{@curve.inspect}), so it takes no out: or range:"
          end
          @octave_range = @curve.unit == :oct

          edges = :none if edges == :raw
          raise ArgumentError, "Edges must be one of #{EDGES.keys.inspect} or :raw (got #{edges.inspect})" unless EDGES.include?(edges)
          @edges = @code_edges = edges
          name, options = written
          @curve_name = (name.to_sym if name.is_a?(Symbol) || name.is_a?(String))
          @curve_options = (@curve_name && options) || {}
          @follows = nil # (#follow)
          @steady_in = nil
          @symmetric = !!symmetric
          @antialias = !!antialias
          @below = input.nil? && @curve.domain.begin < 0
          if symmetric && @below
            raise ArgumentError, "A symmetric curve shaper reads a curve from 0 up (this one starts at #{@curve.domain.begin}; in: gives another range)"
          end
          @input = input ? CurveShaper.range(input, 'input') : CurveShaper.own_input(@curve)
          @stretched = !input.nil? # (over a range of its own, whatever its x)
          # (a phase goes round: what joins the points sees the first after the last)
          @phase = @curve.points && CurveShaper.phase?(source)
          @curve = @curve.closed if @curve.points && @curve.through? && (@edges == :wrap || (@phase && @input == (0.0..1.0)))
          @code_input = @input
          @output = CurveShaper.range(output || (0.0..1.0), 'output')

          refresh
          @state = [0.0, 0.0, 0.0, 0]
          @buf = nil
          @steady_in = FrozenView::Key.new # (see FrozenView)
          @steady_out = nil
          @plain_x = nil # (reused by #plain)
          @plain_scratch = nil
          # The exact shaper in C for linear and smoothstep curves
          # (Kernels.ease_plain, the same values; dropouts-2)
          @node_type_name = "#{'a' unless @antialias}ease"
        end

        # The range of an end's knob: past the larger end of its range, either
        # way.
        def range_span(i)
          x = i < 2 ? @input : @output
          m = [x.begin.abs, x.end.abs].max
          m = 1.0 if m == 0
          (-2 * m..2 * m).at(0.0)
        end

        # What the edges can turn to: a curve needs a closed form to go on
        # past its ends.
        def edge_choices = @code_edges == :none ? EDGES.keys : EDGES.keys - [:none]

        # Another end of the input (+i+ 0 and 1) or output (2 and 3) range.
        # An input range of nothing is kept a hair wide.
        def turn_range(i, v)
          x = i < 2 ? @input : @output
          lo, hi = i.even? ? [v, x.end] : [x.begin, v]
          return if lo == x.begin && hi == x.end
          hi = lo + [lo.abs, 1.0].max * 1e-6 if i < 2 && lo == hi
          i < 2 ? @input = lo..hi : @output = lo..hi
          @stretched = true if i < 2
          refresh
        end

        # The points of its drawn curve (Curve::Handles), or nil (none, or
        # another node's: a unison's copies follow the first).
        def curve_handles = (@handles unless @shared)

        # Samples over which it fades from what the curve was before a point
        # moved, and from one curve to the next at least.
        def fade_length = (0.01 * @sample_rate).round

        # What #refresh works out, and the antialiasing state.
        LOOK = %i[@curve @whole @plain_curve @plain_lo @plain_scale @in_lo @in_scale @out_lo @out_scale @params @ease_kind @state].freeze
        private_constant :LOOK

        def look = LOOK.map { |iv| instance_variable_get(iv) }
        def look=(values)
          LOOK.each_with_index { |iv, i| instance_variable_set(iv, values[i]) }
        end
        private :look, :look=

        # (NodeTraits: a voice that slept) What turned meanwhile is there from the
        # next sample, with no fade from what played before.
        def slept(_frames)
          @played = false
          @was = nil
          @left = 0
        end

        # The curve its points make now, before a block: faded to, unless
        # nothing has played yet.
        def follow_points
          first = !@played
          @played = true
          return if @left > 0 || @seen == @handles.turns
          @seen = @handles.turns
          was = look
          r = @redraw.(@handles.curve)
          curve = r.is_a?(MB::Sound::Curve) ? r : r.curve
          round = @edges == :wrap || (@phase && (@stretched ? @input : CurveShaper.own_input(curve)) == (0.0..1.0))
          curve = curve.closed if curve.points && curve.through? && round
          @curve = curve
          @input = CurveShaper.own_input(curve) unless @stretched
          refresh
          # (the state's inputs are in shares of the range)
          lo, scale = was.values_at(5, 6)
          @state = @state.each_with_index.map { |x, i| i < 3 ? (x / scale + lo - @in_lo) * @in_scale : x } unless lo == @in_lo && scale == @in_scale
          return if first
          @state = @state.dup
          @was = was
          @left = fade_length
        end
        private :follow_points

        # Adds what the curve was to +out+ (the samples it makes of +data+ now),
        # over the rest of the fade.
        def fade_points(out, data)
          now = look
          self.look = @was
          before = Numo::SFloat.zeros(data.length)
          before[0..] = data
          if @antialias
            @reading.convert!(before) if @convert
            p = @params
            before = Kernels.shape_curve(before.inplace!, p[:form], p[:coeffs], p[:ti], p[:tfl], p[:tfr], p[:map], p[:edges], @symmetric, @state).not_inplace!
          else
            before[0..] = plain(data)
          end
          @was = look
          n = fade_length
          part = ((Numo::SFloat.new(data.length).seq + (n - @left + 1)) / n).clip(0, 1)
          @left -= data.length
          @was = nil if @left <= 0
          self.look = now
          out[0..] = before + (out - before) * part
          out
        end
        private :fade_points

        # Another curve (a name, a Curve), from the next block on.
        def curve=(curve)
          @curve_name = curve if curve.is_a?(Symbol)
          @curve = MB::Sound::Curve.from(curve)
          refresh
        end

        def turn_curve(option, v)
          return if v == @curve_options[option]
          @curve_options = @curve_options.merge(option => v)
          @curve = MB::Sound::Curve.named(@curve_name, **CurveShaper.playable(@curve_name, @curve_options))
          refresh
        end

        # Curve options that +name+ takes together, nearest to +options+: how
        # far a spring can swing past its end depends on its cycles.
        def self.playable(name, options)
          overshoot, cycles = options.values_at(:overshoot, :cycles)
          case name.to_s
          when /\Aelastic/
            cycles = MB::M.max(cycles || 3.0, 0.75)
            most = MB::Sound::Curve.elastic_limit(cycles) * 0.999
            { overshoot: MB::M.min(overshoot || MB::M.min(0.3, most), most), cycles: cycles }
          when /\Abounce/ then { **options, overshoot: MB::M.min(overshoot || 0.25, 0.99) }
          when /\Asteps/ then { cycles: MB::M.max(cycles, 1.0) }
          else options
          end
        end

        # Works its curve out from +settings+ (a builder's,
        # BuilderSection::Setting), read once a block: the block takes their
        # numbers and gives a Curve (chebyshev's harmonics).
        def follow(settings, &curve)
          @follows = [settings, curve, settings.map(&:held_number)]
          self
        end

        # Call +c+ with its ranges and curve, for printing
        # (Session::Container): `ease(:sine, in: -1.0..1.0)`.
        def print_setting_call(c, values)
          c = print_points(c, values) || c
          return c if c.name == :lfo
          return nil unless %i[ease shape_curve aease ashape_curve].include?(c.name)
          kwargs = c.kwargs.dup
          %i[in out].each { |k|
            was = c.kwargs[k] || c.kwargs[:range]
            was = was ? CurveShaper.range(was, k.to_s) : (k == :in ? @code_input : 0.0..1.0)
            low, high = %i[low high].map { |e| :"#{k}_#{e}" }
            fit_pair(values, low, high, was.begin, was.end) { |lo, hi| k == :out || lo != hi }
            lo = turned_value(values, low)
            hi = turned_value(values, high)
            kwargs[k] = (lo || was.begin)..(hi || was.end) if lo || hi
          }
          # (an overshoot and cycles the curve takes together, else a line)
          options = { overshoot: c.kwargs[:overshoot], cycles: c.kwargs[:cycles] }
          fit_pair(values, :overshoot, :cycles, *options.values) { |o, n|
            both = { overshoot: o, cycles: n }.compact
            both.empty? || CurveShaper.playable(@curve_name, both).then { |x| both.all? { |k, v| x[k] == v } }
          }
          options.each_key { |k| (v = turned_value(values, k)) && kwargs[k] = v }
          args = c.args
          args = [values[:curve], *args.drop(1)] if values[:curve] && values[:curve] != (args[0] || :smoothstep)
          c.dup.tap { |d| d.args = args; d.kwargs = kwargs }
        end

        # Call +c+ with its drawn curve as +values+ have its points.
        def print_points(c, values)
          return nil if @handles.nil?
          curve = @handles.printed(values, :curve)
          return c.dup.tap { |d| d.receiver = curve } if c.name == :lfo && c.receiver.is_a?(MB::Sound::Curve)
          c.dup.tap { |d| d.args = [curve, *c.args.drop(1)] } if c.args[0].is_a?(MB::Sound::Curve)
        end
        private :print_points

        # (a builder's settings are its own to show, chebyshev's amounts)
        def param_info = @follows ? super.except(*@follows[0].map(&:setting)).freeze : super

        def follow_settings(count)
          settings, curve, was = @follows
          now = settings.map { |s|
            v = s.sample(count)
            s.held_value || v[0].to_f
          }
          return if now == was
          @follows[2] = now
          self.curve = curve.(*now)
        end
        private :follow_settings

        # The plain curves with a kernel of their own (0 linear, 1
        # smoothstep), or nil.
        def plain_kind
          return nil if @antialias || @symmetric || !%i[clamp raw none].include?(@edges)
          @whole.equal?(MB::Sound::Curve.linear) ? 0 : (@whole.equal?(MB::Sound::Curve.smoothstep) ? 1 : nil)
        end
        private :plain_kind

        # The numbers the kernels read, from the settings as they are now.
        def refresh
          # (over 0 to 1: a drawn curve's x are stretched to the input range)
          @whole = @curve.progress
          own = @curve.points && @input == CurveShaper.own_input(@curve) && !(@symmetric && @input.begin != 0)
          if @symmetric
            @in_lo = 0.0
            m = [@input.begin.abs, @input.end.abs].max
            raise ArgumentError, 'A symmetric curve shaper needs a nonzero input range' if m == 0
            @in_scale = 1.0 / m
            @out_lo = 0.0
            @out_scale = @output.end
          else
            raise ArgumentError, 'The input range must not be empty' if @input.end == @input.begin
            @in_lo = @input.begin
            @in_scale = 1.0 / (@input.end - @input.begin)
            @out_lo = @output.begin
            @out_scale = @output.end - @output.begin
          end

          # The exact shaper reads a drawn curve at the x typed: a jump falls on
          # its number whatever the rounding of a scale
          @plain_curve = own ? @curve : @whole
          @plain_lo = own ? 0.0 : @in_lo
          @plain_scale = own ? 1.0 : @in_scale

          @params = CurveShaper.kernel_params(@whole, @edges, [@in_lo, @in_scale, @out_lo, @out_scale], symmetric: @symmetric) if @antialias
          @ease_kind = plain_kind
          @steady_in&.clear
          @steady_out = nil
        end
        private :refresh

        def sources
          @follows ? { input: @source, **@follows[0].to_h { |s| [s.setting, s] } } : { input: @source }
        end

        # Session::Carry's adoption (NodeTraits' +carry+ :adopt): true if
        # shaper +old+ antialiases alike (its state fits; the curve may
        # differ).
        def carry_fits?(old)
          old.class == self.class && old.instance_variable_get(:@antialias) == @antialias
        end

        # Takes over shaper +old+'s antialiasing state (the previous input
        # and its integral).
        def carry_adopt(old)
          NodeTraits.swap_ivars(self, old, ADOPT_IVARS)
        end

        ADOPT_IVARS = %i[@state].freeze

        def sample(count)
          follow_settings(count) if @follows
          follow_points if @handles
          data = @source.sample(count)
          return nil if data.nil?
          if data.is_a?(Numo::SComplex) || data.is_a?(Numo::DComplex)
            raise ArgumentError, 'Curve shapers take real signals' unless @reads_real
            data = data.real
          end

          @buf = Numo::SFloat.zeros(data.length) if @buf.nil? || @buf.length != data.length
          @steady_in.clear if @convert && travel_moved?
          unless @antialias
            # A steady input (the same frozen buffer again with the same
            # generation, e.g. a held Notes value like v.velocity; see
            # FrozenView) gives the same output: a frozen copy is kept and
            # returned while it lasts, instead of shaping every sample again
            # (fuse-more-1: plain shapers on note values ran per voice per
            # buffer through Numo)
            if @left <= 0 && @steady_in.match?(data)
              return @steady_out if @steady_out

              plain_into(@buf, data)
              return @steady_out = @buf.dup.freeze
            end
            return fade_points(@buf.tap { |b| plain_into(b, data) }, data) if @left > 0
            @steady_in.set(data)
            @steady_out = nil

            plain_into(@buf, data)
            return @buf
          end

          @buf[0..] = data unless MB::Sound::Kernels.copy(@buf, data)
          @reading.convert!(@buf) if @convert
          p = @params
          out = Kernels.shape_curve(@buf.inplace!, p[:form], p[:coeffs], p[:ti], p[:tfl], p[:tfr], p[:map], p[:edges], @symmetric, @state).not_inplace!
          @left > 0 ? fade_points(out, data) : out
        end

        # True once where the knob it reads has another range or scale now.
        def travel_moved?
          travel = @reading.travel
          return false if travel.equal?(@travel)
          @travel = travel
          true
        end
        private :travel_moved?

        def to_s
          "#{super} -- #{@node_type_name}(#{@curve}, #{@input} -> #{@output}, #{@edges}#{', symmetric' if @symmetric})"
        end

        # The plain (exact) shaper of +data+ (a Numo::DFloat result; a
        # reused one when the curve maps in place: Curve#map_edges!).
        def plain(data)
          return plain_reused(data) unless @symmetric

          x = Numo::DFloat.cast(data)
          x = @reading.convert!(x.dup) if @convert
          x = (x - @plain_lo) * @plain_scale
          y = @plain_curve.map_edges(x.abs, @edges)
          neg = x.lt(0)
          y[neg] = -y[neg] if neg.any?
          y * @out_scale + @out_lo
        end

        # @buf[0..] = plain(data), in C for linear and smoothstep curves.
        def plain_into(buf, data)
          return if @ease_kind && MB::Sound::Kernels.ease_plain(buf, data, @in_lo, @in_scale, @ease_kind, @edges == :clamp, @out_scale, @out_lo)

          buf[0..] = plain(data)
        end

        # #plain in reused DFloats (the same operations in place; dropouts-2:
        # a smoothstep shaper's temporaries were ~5 MB/s of garbage).
        def plain_reused(data)
          n = data.length
          x = @plain_x
          x = @plain_x = Numo::DFloat.zeros(n) if x.nil? || x.length != n
          sc = @plain_scratch
          sc = @plain_scratch = Numo::DFloat.zeros(n) if sc.nil? || sc.length != n
          x[0..] = data unless MB::Sound::Kernels.copy(x, data)
          @reading.convert!(x) if @convert
          x.inplace - @plain_lo
          x.inplace * @plain_scale
          y = @plain_curve.map_edges!(x, @edges, sc)
          y.inplace * @out_scale
          y.inplace + @out_lo
          y
        end

        # True for a phase from 0 to 1, again and again (Tone#phasor).
        def self.phase?(source) = GraphNode.climb_tee_tree(source).then { |n| n.is_a?(MB::Sound::Tone) && n.phasor? }

        # The input range +curve+ reads unless given one: its own x (one
        # point's is a hair of nothing: any).
        def self.own_input(curve)
          d = curve.domain
          d.begin == d.end ? d.begin..d.begin + 1 : d
        end

        # Converts a range argument: a Range, or a number n for 0..n.
        def self.range(r, name)
          r = 0..r if r.is_a?(Numeric)
          raise ArgumentError, "The #{name} range must be a Range or a number (got #{r.inspect})" unless r.is_a?(Range)
          r.begin.to_f..r.end.to_f
        end

        # The arguments for MB::Sound::FastClip.shape_curve: :form, :coeffs,
        # :ti, :tfl, :tfr, :map, and :edges for +curve+ with +edges+ and the
        # input/output +mapping+ [in_lo, in_scale, out_lo, out_scale].  The
        # map ends with the shaper's range in curve units (.range_of), to
        # which the antialiased output is limited.
        def self.kernel_params(curve, edges, mapping, symmetric: false)
          form = curve.form
          form = nil if form && form[0] == :exp && form[1].abs < EXP_MIN_CURVATURE
          form = nil if form && form[0] == :poly && form[1].length > 16

          if form.nil? && edges == :none
            raise ArgumentError, "Antialiased curve shapers with edges: :none need a closed-form curve (#{curve} has none); use aease or another edge mode"
          end

          params = { edges: EDGES.fetch(edges), ti: nil, tfl: nil, tfr: nil, coeffs: nil }
          case form&.first
          when :poly
            params[:form] = FORMS[:poly]
            params[:coeffs] = Numo::DFloat.cast(form[1]).freeze
          when :cos
            params[:form] = FORMS[:cos]
            params[:coeffs] = Numo::DFloat.cast(form[1..4]).freeze
          when :exp
            c = form[1]
            params[:form] = FORMS[:exp]
            params[:coeffs] = Numo::DFloat[c, 1.0 / (1.0 - Math.exp(c))].freeze
          else
            params[:form] = FORMS[:table]
            params[:ti], params[:tfl], params[:tfr] = curve.integral_table
          end

          natural = curve.natural? && !form.nil?
          s0, s1 = curve.slopes
          map = [*mapping.map(&:to_f), *curve.ends, s0, s1, 0.0, natural ? 1.0 : 0.0, *range_of(curve, edges, symmetric)]
          map[8] = integral(params, 1.0)
          params[:map] = Numo::DFloat.cast(map).freeze
          params
        end

        # Points sampled by .range_of.
        RANGE_POINTS = 4097

        # The lowest and highest values [lo, hi] of +curve+ with +edges+ (odd
        # if +symmetric+) in curve units: its extent on 0..1 for the edge
        # modes that repeat or hold it (:clamp, :wrap, :mirror), else
        # unbounded (-/+Infinity).  The antialiased shaper's output is
        # limited to it (the C clip_limit in shape_curve).
        def self.range_of(curve, edges, symmetric)
          return [-Float::INFINITY, Float::INFINITY] unless %i[clamp wrap mirror].include?(edges)

          lo, hi = curve.extent(RANGE_POINTS)
          lo = [lo, *curve.ends].min.to_f
          hi = [hi, *curve.ends].max.to_f
          symmetric ? [[lo, -hi].min, [hi, -lo].max] : [lo, hi]
        end

        # Ruby mirror of the C curve_integral (the curve's integral from 0
        # to +x+) for kernel +params+.
        def self.integral(params, x)
          case params[:form]
          when FORMS[:poly]
            c = params[:coeffs]
            v = 0.0
            (c.length - 1).downto(0) { |k| v = v * x + c[k] / (k + 1).to_f }
            v * x
          when FORMS[:cos]
            a, b, w, ph = params[:coeffs].to_a
            a * x + (b / w) * (Math.sin(w * x + ph) - Math.sin(ph))
          when FORMS[:exp]
            c, inv = params[:coeffs].to_a
            (x - (Math.exp(c * x) - 1.0) / c) * inv
          when FORMS[:db]
            DbShaper.form_integral(params[:db_rows] ||= params[:coeffs].to_a, x)
          else
            table_eval(params, x, false)
          end
        end

        # Ruby mirror of the C curve_f.
        def self.base_f(params, x)
          case params[:form]
          when FORMS[:poly]
            c = params[:coeffs]
            v = 0.0
            (c.length - 1).downto(0) { |k| v = v * x + c[k] }
            v
          when FORMS[:cos]
            a, b, w, ph = params[:coeffs].to_a
            a + b * Math.cos(w * x + ph)
          when FORMS[:exp]
            c, inv = params[:coeffs].to_a
            (1.0 - Math.exp(c * x)) * inv
          when FORMS[:db]
            DbShaper.form_f(params[:db_rows] ||= params[:coeffs].to_a, x)
          else
            table_eval(params, x, true)
          end
        end

        # The Hermite table interpolation of the C kernel: the integral, or
        # its derivative with +derivative+.
        def self.table_eval(params, x, derivative)
          ti = params[:ti]
          cells = ti.length - 1
          pos = x * cells.to_f
          pos = 0.0 if pos < 0
          pos = cells.to_f if pos > cells.to_f
          j = pos.nan? ? cells : pos.to_i # (the last cell, as in C)
          j = cells - 1 if j >= cells
          t = pos - j.to_f
          h = 1.0 / cells.to_f
          if derivative
            d00 = 6.0 * t * t - 6.0 * t
            d10 = 3.0 * t * t - 4.0 * t + 1.0
            d11 = 3.0 * t * t - 2.0 * t
            (d00 * (ti[j] - ti[j + 1])) / h + d10 * params[:tfr][j] + d11 * params[:tfl][j + 1]
          else
            t2 = t * t
            t3 = t2 * t
            h00 = 2.0 * t3 - 3.0 * t2 + 1.0
            h10 = t3 - 2.0 * t2 + t
            h01 = -2.0 * t3 + 3.0 * t2
            h11 = t3 - t2
            h00 * ti[j] + h10 * h * params[:tfr][j] + h01 * ti[j + 1] + h11 * h * params[:tfl][j + 1]
          end
        end

        # Ruby mirror of the C curve_edge_f.
        def self.edge_f(params, u)
          _, _, _, _, f0, f1, s0, s1, _, natural = params[:map].to_a
          case params[:edges]
          when EDGES[:clamp] then u < 0 ? f0 : (u > 1 ? f1 : base_f(params, u))
          when EDGES[:extend]
            return base_f(params, u) if natural != 0
            u < 0 ? f0 + s0 * u : (u > 1 ? f1 + s1 * (u - 1.0) : base_f(params, u))
          when EDGES[:wrap] then base_f(params, u - Finite.floor(u))
          when EDGES[:mirror]
            r = u - 2.0 * Finite.floor(u * 0.5)
            base_f(params, r <= 1.0 ? r : 2.0 - r)
          else base_f(params, u)
          end
        end

        # Ruby mirror of the C curve_edge_integral.
        def self.edge_integral(params, u)
          _, _, _, _, f0, f1, s0, s1, i1, natural = params[:map].to_a
          case params[:edges]
          when EDGES[:clamp]
            return f0 * u if u < 0
            return i1 + f1 * (u - 1.0) if u > 1
            integral(params, u)
          when EDGES[:extend]
            return integral(params, u) if natural != 0
            return f0 * u + 0.5 * s0 * u * u if u < 0
            if u > 1
              d = u - 1.0
              return i1 + f1 * d + 0.5 * s1 * d * d
            end
            integral(params, u)
          when EDGES[:wrap]
            n = Finite.floor(u)
            n * i1 + integral(params, u - n)
          when EDGES[:mirror]
            n = Finite.floor(u * 0.5)
            r = u - 2.0 * n
            part = r <= 1.0 ? integral(params, r) : 2.0 * i1 - integral(params, 2.0 - r)
            2.0 * n * i1 + part
          else
            integral(params, u)
          end
        end

        # Ruby mirror of MB::Sound::FastClip.shape_curve: returns +data+
        # through the antialiased curve shaper with kernel +params+ (see
        # .kernel_params), updating +state+ like the C version.
        def self.shape_ruby(data, params, symmetric, state)
          map = params[:map].to_a
          in_lo, in_scale, out_lo, out_scale = map
          range_lo, range_hi = map[10], map[11]
          x1, ap_x1, ap_y1, primed = Finite.state!(state)
          primed = primed != 0
          sf = symmetric ? ->(u) { v = edge_f(params, u.abs); u < 0 ? -v : v } : ->(u) { edge_f(params, u) }
          fx1 = primed ? sf.(x1) : 0.0

          out = Numo::SFloat.zeros(data.length)
          Numo::SFloat.cast(data).to_a.each_with_index do |s, i|
            x = (s - in_lo) * in_scale
            unless primed
              x1 = ap_x1 = ap_y1 = x
              fx1 = sf.(x)
              primed = true
            end

            d = x - x1
            mid = 0.5 * (x + x1)
            fx = sf.(x)
            g = if d.abs < TINY
                  sf.(mid) - mid
                else
                  fa = symmetric ? edge_integral(params, x.abs) : edge_integral(params, x)
                  fb = symmetric ? edge_integral(params, x1.abs) : edge_integral(params, x1)
                  (fa - fb) / d - 0.5 * (x + x1)
                end

            w = MB::Sound::Shaper.band_gain(x, x1, fx, fx1, mid, &sf)

            dry = ALLPASS * x + ap_x1 - ALLPASS * ap_y1
            ap_x1 = x
            ap_y1 = dry
            x1 = x
            fx1 = fx

            out[i] = out_lo + out_scale * MB::Sound::Shaper.limit(dry + g + (w - 1.0) * (dry - mid), range_lo, range_hi)
          end

          state.replace([x1, ap_x1, ap_y1, 1]) if data.length > 0
          out
        end

        # The Ruby mirror with FastClip.shape_curve's arguments (the shaped
        # buffer written in place like the C kernel).
        def self.shape_curve_ruby(buf, form, coeffs, ti, tfl, tfr, map, edges, symmetric, state)
          params = { form: form, coeffs: coeffs, ti: ti, tfl: tfl, tfr: tfr, map: map, edges: edges }
          Kernels.inplace_result(buf, shape_ruby(buf, params, symmetric, state))
        end
      end

      Kernels.register :shape_curve, c: FastClip.method(:shape_curve), ruby: CurveShaper.method(:shape_curve_ruby)
    end
  end
end
