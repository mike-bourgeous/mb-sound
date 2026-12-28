require_relative '../node_traits'

module MB
  module Sound
    module Sequence
      # A value that moves with the song: a drawn Curve read by a clock (made by
      # MB::Sound#tween and Clip#tween; tween-clock-2; the maintainer,
      # 2026-12-26: "Tweens should be pure functions of their clock, with the
      # default clock being the session").
      #
      #     value(frame) = curve(clock.position(frame) - start)
      #
      # Nothing else decides it.  In bars it follows the song, also when that
      # seeks; in seconds it runs by the time played since it began.  It hears of
      # no tempo change, pause, or seek, so a frame has the same value in
      # whatever order it is asked for, at any buffer size, and after any history.  The clock (the Session's Transport, or a
      # MB::Sound::Clock) answers with straight lines (Places#pieces), and the
      # curve is walked along them (Curve::Points#walk).
      #
      # A sample's value is the curve's where the song is at the sample's end,
      # as a glide's is: a step's first sample has begun to move, and its last
      # has arrived.
      #
      # A node isn't told which frame it is read for, so it counts, as a knob's
      # readers do (Knob::ByFrame): from the Session's frame on, and further
      # where what reads it reads ahead.  Inside `.oversample` (some 3 ms) and
      # `.with_buffer` (a buffer) it plays the song as it is foretold: a tempo
      # or a seek typed just then is heard that much later there.
      class Tween
        include GraphNode
        include GraphNode::SampleRateHelper
        include GraphNode::Knob::ByFrame
        include TimelineNode
        include Plan::Describable

        node_traits memory: :none, timeline: :pure, carry: :adopt

        # The Curve::Points it walks, its x in #unit.
        attr_reader :curve

        # What x counts: :whole_notes from the start, :seconds played since it
        # began, or :bars, the song's own bar numbers.
        attr_reader :unit

        # When it began: [place on the song's timeline, run frame], both exact
        # (the second nil where nothing knows it any more), or nil before it has.
        # All it keeps: where that is on a clock is asked of the clock (#zero), so
        # a clock or a line that changes later changes nothing it remembers.
        attr_reader :began

        # The Clock it is on, or a named one's name; nil on the song.
        attr_reader :clocking

        # What tween +spec+ (a Hash of #initialize's) is on +clock+.
        #
        # - +curve+: its Curve::Points.
        # - +unit+: see #unit.
        # - +ends+: where a looping one starts over (x), nil for one that plays
        #   once.  +align+ is a looping clip's (Clip#loop).
        # - +whole+: what one cycle of a period clock spans (x).
        # - +pace+: whole notes in 1 of x, where a clock counts them.
        # - +redraw+: gives the curve for a meter map (a beat in a bar among its
        #   times), or nil.
        def initialize(curve:, unit: :whole_notes, ends: nil, align: :timeline, whole: 0r, pace: 1r, redraw: nil, clock: nil, name: 'tween', transport: nil, sample_rate: 48000)
          @spec = { curve: curve, unit: unit, ends: ends, align: align, whole: whole, pace: pace, redraw: redraw, name: name, transport: transport }.freeze
          @curve = curve.ready
          @unit = unit
          @loop = ends
          @align = align
          @whole = whole
          @pace = pace
          @redraw = redraw
          @clocking = clock
          @transport = transport
          @sample_rate = sample_rate.to_f
          @scale = unit == :whole_notes ? 1 / pace : 1r # (x for one of what the clock counts)
          @began = nil
          @landed = nil     # ([origin, launch, session] #began is for)
          @turned = false   # (#start_followed)
          @from_turn = false # (it counts from there, looping too)
          @kept = nil       # (#carry_adopt)
          @clock_zero = nil # (#clock_zero)
          @drawn = nil      # (#drawn)
          @ahead_by = 0r
          @session = nil
          @free = nil
          @free_frame = 0 # (outside a Session: the next to read)
          @clock = @frame = nil # (ByFrame: the Session's frame last read at, and the next to read)
          @ahead = 0
          @woke = nil # (#wake_frame)
          @bufs = nil
          @flip = 0
          @walk = @walk_row = @walk_first = @walk_from = nil # (#keep)
          @steady = @steady_value = nil
          @timeline_paused = nil
          @timeline_launch = nil
          @timeline_origin = nil
          @node_type_name = 'Tween'
          @graph_node_name = name
        end

        def looping? = !@loop.nil?

        # The whole notes of a loop on the song's own timeline (Session#clip_grid), or nil.
        def loop_length = (@loop * @pace if @loop && @align != :launch && @unit == :whole_notes && @clocking.nil?)

        # What `plot` draws #curve's x times: bars, or seconds.
        def shown_scale = @unit == :whole_notes ? (@pace / transport.bar_length).to_f : 1.0

        # What `plot` says over it.
        def shown_title
          over = ", over again at #{MB::M.sigfigs((@loop * shown_scale).to_f, 4)}" if @loop
          "#{graph_node_name} (#{@unit == :seconds ? 'seconds' : 'bars'}#{over})"
        end

        # A tween like this one on +clock+ (GraphNode#clocked), nil for the song.
        def on_clock(clock)
          unless clock.nil?
            raise ArgumentError, "A tween between bar numbers follows the song's own bars; give it times from its start to put it on a clock (tween(0 => 0, 8 => 1).clocked(...))" if @unit == :bars
            clock = MB::Sound::Clock.coerce(clock)
            clock = Clocked.check_name(clock) if clock.is_a?(Symbol)
            raise ArgumentError, 'A tween on a loop period needs a length (it spans one period); this one has one value' if clock.is_a?(MB::Sound::Clock) && clock.unit == :cycles && !(@whole > 0)
          end
          Tween.new(**@spec, clock: clock, sample_rate: @sample_rate)
        end

        # The `clock:` of what plays it (Clocked.apply): the tween goes by it as
        # clips do, unless it is on one, or counts the song's bars or seconds.
        def reclock(clock)
          @clocking ||= clock if @unit == :whole_notes
          self
        end

        # The lead of the track it is in (MIDI::ClipSource#ahead): what goes by
        # the timeline goes by the one its notes play.
        def ahead=(whole_notes)
          @ahead_by = whole_notes.to_r
          @walk_row = nil
        end

        # Its value at frame +frame+ of its clock (Session frames), in any
        # order; or at timeline position +pos+, for one on the song.
        def value_at(pos = nil, frame: nil, transport: nil, stream: nil)
          if frame.nil?
            raise ArgumentError, 'A tween on a clock, or in seconds, has its value at a frame (value_at(frame: n))' if pos.nil? || @clocking || @unit == :seconds
            x = (@unit == :bars ? (transport || self.transport).bar_at(pos) : pos.to_r * @scale) - zero
            return @curve.walk(@loop ? x + back(x) : x, 0, 0).value
          end
          v = values(frame, 1, keep: false)
          v.is_a?(Numeric) ? v : v[0]
        end

        # A knob follows it from timeline position +time+ on: it starts there,
        # a looping one too.
        def start_followed(time, transport:)
          @turned = true
          @landed = nil
          start_at(time, transport: transport)
        ensure
          @turned = false
        end

        # Stands with the song by itself, as clips do.
        def timeline_hold_mode = :native

        # The player waited to start again on its clock (Session#render_player).
        def clock_resync(time)
          return if @began.nil?
          @began = [@began[0], run_when_at(time)].freeze
          @clock_zero = nil
        end

        # The graph it is in is launched anew: it begins again, at the same bar
        # too.
        def begin_again = @landed = nil

        def carry_fits?(old) = old.class == self.class

        # It began when +old+ did (a line typed again; a voice that joins).
        # On the same clock it takes over where that was then, which the clock may
        # have forgotten since.
        def carry_adopt(old) = @kept = old.began && [old.began[1], old.clock_zero_kept]

        protected def clock_zero_kept = @clock_zero

        def sources = {}

        def sample(count)
          return nil if count == 0
          v = read(count)
          return v unless v.is_a?(Numeric)
          return @steady if @steady && @steady.length == count && @steady_value.eql?(v)
          @steady_value = v
          @steady = BufferHelper.fill(Numo::SFloat.new(count), v).freeze
        end

        # Moves past +count+ samples without reading them.
        def advance(count)
          next_frame(count)
          self
        end

        # Plan layer: read every block as a param is, a number where it holds.
        def plan_describe(p) = p.param(self, complex: false)
        def plan_inputs = []
        def plan_param(count) = read(count)
        def plan_complex? = false
        def plan_snapshot = [@frame, @clock, @ahead, @free_frame, @woke]
        def plan_restore(state) = (@frame, @clock, @ahead, @free_frame, @woke = state)

        def value_string = "#{@curve.points.length} points#{', looping' if @loop}#{" on #{@clocking}" if @clocking}"

        private

        # (see TimelineNode#start_at: a start elsewhere is another start; the
        # same one again, after a seek or a pause, says nothing new)
        def timeline_start(time, origin)
          (@free ||= new_free).move(time) if Session.span.nil?
          @woke = wake_frame(time)
          at = [origin, @timeline_launch, Session.span&.session.__id__]
          return if @landed == at
          @landed = at
          @from_turn = @turned
          from = @align == :launch && @loop && !@turned ? @timeline_launch : origin
          @began = [from, @kept ? @kept[0] : run_when_at(from)].freeze
          @clock_zero = @kept&.last
          @kept = @walk_row = nil
        end

        # The frame that timeline position +time+ is at inside the span being
        # rendered, or nil at its start: a bus chain that wakes there, or a
        # master chain that begins, reads its first sample there.
        def wake_frame(time)
          span = Session.span
          return nil if span.nil? || span.per_sample.nil? || !(span.per_sample > 0) || time <= span.pos
          span.frame + ((time - span.pos) / span.per_sample).round
        end

        # The run frame of its clock at timeline position +pos+: when it was
        # last there, or nil if the song was and that is forgotten.
        def run_when_at(pos)
          session = Session.span&.session
          return (@free ||= new_free).run_frame if session.nil?
          bends = session.transport.bends
          bends.run_when_at(pos) || (session.run_frame_of(pos) unless bends.forgot? && pos < session.transport.position)
        end

        # True if it counts from where it began; a looping one on the song's
        # timeline or a clock, and bar numbers, count from the start of those.
        def from_began? = @unit != :bars && (@from_turn || @loop.nil? || @align == :launch)

        # Where x is 0, on what #lines gives (@scale made it x), for a read of
        # frame +from+ on.
        def zero(ctx = nil, from = nil, keep = false)
          return clock_zero(ctx, from, keep) if @clocking
          return 0r if @began.nil?
          return (@began[1] || begin_now(ctx, from, keep)) * @scale if @unit == :seconds
          return @began[0] * @scale if from_began?
          return 0r if @ahead_by == 0
          # (a track's lead: the timeline that its notes play)
          @unit == :bars ? -@ahead_by / transport.bar_length : -@ahead_by * @scale
        end

        # The same on its clock: where that was when the tween began, asked
        # once for each clock (one whose speed moves forgets).
        def clock_zero(ctx, from, keep)
          return 0r unless from_began? && @began
          clock = clock_in(ctx)
          kept = @clock_zero
          return kept[1] * @scale if kept && kept[0] == clock.defined
          run = @began[1]
          run = begin_now(ctx, from, keep) unless run && clock.remembers?(run, ctx)
          at = clock.run_position(run, ctx)
          @clock_zero = [clock.defined, at].freeze if keep
          at * @scale
        end

        # Begins anew at frame +from+, and says so: what it counts by no longer
        # knows when that was.  Returns the run frame there.
        def begin_now(ctx, from, keep)
          run = ctx.timeline.pieces(from..., unit: :run) { |_, _, at, _| break at }
          return run unless keep
          @began = [@began[0], run].freeze
          warn "A tween #{@clocking ? "on #{@clocking.is_a?(Symbol) ? @clocking.inspect : @clocking.to_ruby}" : 'in seconds'} begins again: its start is older than what the clock remembers"
          run
        end

        # The clock in +ctx+, with #curve's unit in one of its (@scale).
        def clock_in(ctx)
          c = MB::Sound::Clock.resolve(@clocking, ctx)
          @scale = c.unit == :cycles ? @whole : 1 / @pace
          c
        end

        def new_free = MB::Sound::Clock::Free.new(rate: @sample_rate, transport: @transport)

        # Its next +count+ samples: a number if it holds one, else a buffer.
        def read(count)
          values(next_frame(count), count)
        end

        # The frame of the next sample read, +count+ of them.
        def next_frame(count)
          span = Session.span
          unless span
            @session = nil
            free = (@free ||= new_free)
            start_at(0r) if @landed.nil?
            f = @free_frame
            free.read(@free_frame += count)
            return f
          end

          session = span.session
          unless session.equal?(@session)
            @session = session
            @clock = @frame = nil
            @ahead = 0
          end
          start_at(session.transport.position) if @landed.nil?
          c = session.frame_read
          f = if @woke && @woke > c then frame_after(@woke)
              elsif c == @clock && @frame && @frame > c then @frame
              else frame_after(c)
              end
          @clock = c
          @woke = nil
          @frame = f + count * frames_a_sample
          f
        end

        # Session frames to one of its samples (exact; under 1 inside
        # `.oversample`).
        def frames_a_sample
          return 1 if @session.nil?
          rate = @session.clock_rate
          return 1 if rate == @sample_rate
          @per = nil unless @per_rate == @sample_rate
          @per_rate = @sample_rate
          @per ||= rate / @sample_rate.to_r
        end

        # The curve for the meters there were at frame +frame+ of +ctx+.
        def drawn(ctx, frame)
          return @curve if @redraw.nil?
          meters = ctx.timeline.meters(frame)
          kept = @drawn
          return kept[1] if kept && kept[0].equal?(meters)
          curve = @redraw.call(meters)
          @drawn = [meters, curve].freeze
          curve
        end

        # +count+ values from frame +from+ on: the function itself.  Each
        # depends on its own frame alone; samples are numbered from the clock's
        # first frame, so where a block begins changes no rounding.  Without
        # +keep+ it leaves alone what the next block reads (a question from
        # another thread).
        def values(from, count, keep: true)
          per = frames_a_sample
          number = per == 1 ? from.floor : (from / per).floor
          first = number - number % GRID
          i = number - first
          row = @clocking || per != 1 || @session.nil? ? nil : @session.transport.bends.holds(from, from + count)
          if keep && row && row.equal?(@walk_row) && first == @walk_first && i >= @walk_from && (@walk.over.nil? || i + count <= @walk.over)
            return @walk.value if @walk.value
            out = buffer(count)
            @walk.draw(out, 0, count, i)
            return out
          end

          @walk_row = nil if keep
          ctx = @session || @free || (@free = new_free)
          @scale = 1 / ctx.clock_rate if @unit == :seconds && !@clocking
          zero = zero(ctx, from, keep)
          curve = drawn(ctx, from)
          out = nil
          at = 0
          to = from + count * per
          lines(ctx, from, to) do |a, b, pos, step|
            n = (b >= to ? count : ((b - from) / per).ceil) - at
            next if n <= 0

            unless @scale == 1
              pos *= @scale
              step *= @scale
            end
            x = pos + (from + (first - number) * per - a) * step + step * per - zero
            step *= per
            while n > 0
              k = i + at
              walk = curve.walk(@loop ? x + back(x + k * step) : x, step, k)
              m = walk.over && walk.over - k < n ? walk.over - k : n
              if m == count
                keep(walk, row, first, k) if keep
                return walk.value if walk.value
              end
              walk.draw(out ||= keep ? buffer(count) : Numo::SFloat.zeros(count), at, m, k)
              at += m
              n -= m
            end
          end
          out
        end

        # The walk under way, kept while its row of the clock's lasts: most
        # blocks go on in one.
        def keep(walk, row, first, from)
          return if row.nil? || (@unit == :bars && row.meters.last.pos > row.pos)
          @walk = walk
          @walk_row = row
          @walk_first = first
          @walk_from = from
        end

        # Samples counted from one number (seconds of them, so their products
        # stay small).
        GRID = 48000

        # Its clock's straight lines over frames [+a+, +b+).
        def lines(ctx, a, b, &)
          return clock_in(ctx).pieces(a...b, ctx, &) if @clocking
          ctx.timeline.pieces(a...b, unit: @unit == :seconds ? :run : @unit, &)
        end

        # What takes +x+ back into the loop.
        def back(x) = x % @loop - x

        # One of two SFloats of +count+ samples, in turn (the last block's
        # stays as it was while the next is made).
        def buffer(count)
          @flip ^= 1
          @bufs ||= [nil, nil]
          b = @bufs[@flip]
          b = @bufs[@flip] = Numo::SFloat.zeros(count) if b.nil? || b.length != count || b.frozen?
          b
        end
      end
    end
  end
end

MB::Sound::NodeTraits.attach(MB::Sound::Sequence::Tween)
