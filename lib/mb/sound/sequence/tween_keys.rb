module MB
  module Sound
    module Sequence
      # What people type for a tween (MB::Sound#tween, Clip#tween) as the points
      # of the Curve a Tween walks.  Times are what `turn` takes: 0, bars (a
      # number), or lengths, counted from where the tween starts; or `bar(n)`,
      # places on the timeline (carols-answers-1).
      module TweenKeys
        module_function

        # The Tween through +rows+ ([[time, value], ...], or with what
        # Curve::Points.parts gives for a value, times exact in +unit+, earliest
        # first; see Tween#unit).  With +ends+ it starts over there: what is
        # left after the last row is the way back to the first value.  +curve+
        # (one, or a list with one for each step), +overshoot+, +cycles+,
        # +log+, and +time+ (what a step takes, a length; it holds after it) are
        # MB::Sound#tween's, +whole+ what a clock's period spans (nil: from the
        # first value to the last, or the loop).
        def tween(rows, unit:, ends: nil, curve: :smoothstep, overshoot: nil, cycles: nil, log: nil, time: nil, whole: nil, align: :timeline, clock: nil, transport: nil, redraw: nil)
          raise ArgumentError, 'A tween needs at least one value' if rows.empty?

          points = rows.map { |t, from, to = from, shape = nil| [t, from, to, shape] }
          values, log = Clip.tween_values(points.flat_map { |_, from, to, _| from.equal?(to) ? [from] : [from, to] }, log)
          values = values.map(&:hz) if log
          shapes = Array(shapes(curve, overshoot, cycles))
          name = "tween #{shapes.join(', ')}"
          points = points.each_with_index.map { |(t, from, to, shape), i|
            arrives = values.shift
            [t, arrives, from.equal?(to) ? arrives : values.shift, shape.nil? ? shapes[i % shapes.length] : Curve::Points.shape(shape) || Curve.linear]
          }
          points << [ends, points[0][1], points[0][1], Curve.linear] if ends && ends > points[-1][0]
          points = arrivals(points, arrival(time, unit)) unless time.nil?
          drawn = Curve[points.to_h { |t, from, to, shape| [t, from == to ? [to, shape] : [from, to, shape]] }]
          drawn = drawn.closed if ends && points[0][0] == 0
          node = Tween.new(
            curve: drawn, unit: unit, ends: ends, align: align, whole: whole || (ends || rows[-1][0]) - rows[0][0], pace: unit == :seconds ? Sequence.current_transport.whole_notes_per_second : 1r,
            redraw: redraw, name: name, transport: transport
          )
          clock.nil? ? node : node.on_clock(clock)
        end

        # +curve+ as Curve, or a list of them.
        def shapes(curve, overshoot, cycles)
          curve = :smoothstep if curve.nil?
          return Curve.list(curve, overshoot: overshoot, cycles: cycles) if Curve.list?(curve)
          options = { overshoot: overshoot, cycles: cycles }.compact
          return Curve.from(curve, **options) if options.empty? || curve.is_a?(Symbol) || curve.is_a?(String)
          raise ArgumentError, "A tween's overshoot: and cycles: go with a curve's name, not a #{curve.class} (give them to the curve: Curve[:elastic, overshoot: 0.4])"
        end

        # A tween's `time:` in +unit+: how long each step takes.
        def arrival(time, unit)
          unless time.is_a?(Numeric) || (time.is_a?(MB::Sound::Length) && time.fixed?)
            raise ArgumentError, "A tween's time: is a length (1.n8, 0.3.seconds), not something that moves (got #{ArgTypes.describe_value(time)}); for a hand or an LFO on the way, bend that: knob(:x).aease(Curve[0 => 200.hz, 1 => 4000.hz])"
          end
          raise ArgumentError, "A tween's time: is over 0 (got #{time.inspect})" unless time.to_f > 0
          return seconds(time.is_a?(Numeric) ? time.seconds : time) if unit == :seconds
          Duration.whole_notes(time.is_a?(Numeric) ? time.seconds : time)
        end

        # +points+ ([time, the value arrived at, the value left from, shape])
        # with each step there after +time+, and holding from then on (a step
        # shorter than that takes all of itself).
        def arrivals(points, time)
          held = points.each_cons(2).filter_map { |(from, *), (to, v, *)| [from + time, v, v, Curve.linear] if from + time < to }
          (points + held).sort_by(&:first)
        end

        # Where a tween with `loop:` +loop+ starts over, in +unit+, or nil for
        # one that plays once (or has one value, at its start): with true at
        # +last+, the last thing it plays, else after the length given (bars, if
        # a plain number).  +lengths+ are those it plays, as typed.
        #
        # A loop shorter than those is a mistake where both are of one kind.
        # Beats against bars or seconds are shorter in one tempo or meter and
        # longer in another: a line that was right when typed is built again
        # after a `tempo`, to launch or to save, so there it starts over as
        # written, before its last value, and says so.
        def ends(loop, last, unit, transport, lengths)
          case loop
          when nil, false then return nil
          when true then return (last if last > 0)
          when Numeric then good = loop.real? && loop.to_f.finite? && loop > 0 && !loop.is_a?(Decibels)
          when Length then good = loop.fixed? && loop.to_f > 0
          end
          raise ArgumentError, "A tween's loop: is true (over again at its last value) or the loop's length, over 0 (loop: 8.bars; got #{ArgTypes.describe_value(loop)})" unless good

          length = unit == :seconds ? seconds(loop) : time(loop, transport)
          return last if (length - last).abs < 1e-9 # (a drawn curve's x are Floats)
          return length if length > last
          played = said(last, unit, transport)
          short = "A tween's loop: #{RubyValue.text(loop) || loop} is shorter than what it plays"
          raise ArgumentError, "#{short}, #{played}; write loop: true (over again at its end) or #{played} and more" if lengths.map { |l| kind(l) }.uniq == [kind(loop)]
          warn "#{short} at this tempo and meter, #{played}: it starts over before its last value"
          length
        end

        # What length +l+ is measured in: :seconds, :bars, :beats, or :notes.
        def kind(l)
          l = l.length if l.is_a?(Length::Before)
          case l
          when Duration then l.in_bars ? :bars : (l.to_s.match?(/beats?\z/) ? :beats : :notes)
          when Length then :seconds
          else :bars
          end
        end

        # +length+ in +unit+ as someone types it, in bars or seconds (a little
        # more where that has no end).
        def said(length, unit, transport)
          n = unit == :seconds ? length : length / transport.bar_length
          n = n.to_f.round(6).ceil(3)
          n = n.to_i if n == n.to_i
          "#{n}.#{unit == :seconds ? 'second' : 'bar'}#{'s' unless n == 1}"
        end

        # The tween of keyframes +keys+ ({ time => value }).
        def keyed(keys, transport:, loop: false, **options)
          placed = keys.each_key.map { |t| t.is_a?(LaunchPoint::Bar) }.uniq
          raise ArgumentError, "A tween's times are all bar numbers (bar(9) => 0.5) or all lengths from its start (0 => 0, 8.bars => 0.5), not both" if placed.length > 1
          placed = placed.first
          raise ArgumentError, 'A tween between bar numbers plays once: loop: is for times from its start (0 => 0, 4.bars => 1, loop: 8.bars)' if placed && loop

          unit = placed ? :bars : unit([*keys.keys.reject { |t| zero?(t) }, *(loop unless loop == true || !loop)])
          rows = rows(keys, unit, transport)
          raise ArgumentError, "Two of a tween's times are the same (#{keys.keys.map(&:inspect).join(', ')})" if rows.uniq(&:first).length < rows.length
          ends = ends(loop, rows[-1][0], unit, transport, keys.keys.reject { |t| zero?(t) })
          whole = rows[-1][0] - rows[0][0] unless ends
          # (its first value until its first time: the wait is a step of the
          # loop, or what comes before a jump there)
          if rows[0][0] > 0 && (ends || !rows[0][1].equal?(rows[0][2]))
            count = rows.length
            rows.unshift([placed ? rows[0][0] - 1 : 0r, rows[0][1]])
            options[:curve] = [options[:curve][0], *Array.new(count) { |i| options[:curve][i % options[:curve].length] }] if Curve.list?(options[:curve])
          end

          # (a beat in a bar is another part of it in another meter)
          redraw = ->(meters) { keyed(keys, transport: Transport.new.tap { |t| t.meters = meters }, **options).curve } if placed && keys.each_key.any? { |b| b.beat != 1 }
          tween(rows, unit: unit, ends: ends, whole: whole, redraw: redraw, **options)
        end

        # The tween that reads drawn curve +curve+ (Curve::Reading): its x are
        # bars, or the lengths or seconds they were drawn in, from the start; or
        # with Points#fit all of it takes +over+.  With +loop+ it goes round from
        # 0: to its last x, or to a length and back to its first value until then
        # (Points#looped).
        def drawn(curve, transport:, loop: false, over: nil, align: :timeline, **options)
          given = options.compact.reject { |k, v| k == :curve && v == :smoothstep }
          raise ArgumentError, "A drawn curve has its values and shapes in it (got #{given.keys.map { |k| "#{k}:" }.join(', ')} too); give them to the curve: Curve[0 => [200.hz, :fast], 8 => 4000.hz]" unless given.empty?

          timed = [nil, :bars, :seconds].include?(curve.x_unit)
          if !over.nil? && !curve.fit?
            what = timed ? 'A drawn curve has its own times, so a tween along one takes no over:' : Curve::Reading.refusal(curve, 'a tween reads bars or seconds')
            raise Curve::Misread.new(what, curve: curve, call: :tween, over: 'the length given', add: "over: #{RubyValue.text(over) || '8.bars'}")
          elsif over.nil? && !timed
            what = Curve::Reading.refusal(curve, 'a tween reads bars or seconds')
            raise ArgumentError, "#{what}: tween(#{curve.inspect}, over: 8.bars)" if curve.fit?
            raise Curve::Misread.new(what, curve: curve, call: :tween, over: 'a length', add: 'over: 8.bars')
          end

          name = "tween #{curve}"
          in_seconds = over.nil? ? curve.x_unit == :seconds : unit([over]) == :seconds
          # (beside a loop in bars, seconds are bars too, as in a list)
          unit = in_seconds && [nil, false, true].none?(loop) && unit([loop]) == :whole_notes ? :whole_notes : (in_seconds ? :seconds : :whole_notes)
          bar = over.nil? && curve.x_unit.nil?
          curve = curve.stretched(step(over, 2, unit, transport: transport)) unless over.nil?
          pace = if unit == :seconds then transport.whole_notes_per_second
                 else bar ? transport.bar_length : 1r
                 end
          whole = curve.domain.end.to_r - curve.domain.begin.to_r
          if loop
            scale = in_seconds && over.nil? && unit == :whole_notes ? transport.whole_notes_per_second.to_r : 1
            raise ArgumentError, "A looping tween goes from 0 to a last x after it (this curve's go from #{curve.domain.begin} to #{curve.domain.end})" if curve.domain.begin < 0 || (loop == true && curve.domain.end <= 0)
            per = bar ? pace : 1
            last = curve.domain.end.to_r * scale
            lengths = over.nil? ? curve.points.map(&:first).reject { |x| zero?(x) } : [over]
            ends = ends(loop, last * per, unit, transport, lengths) / per
            curve = curve.looped(ends == last ? curve.domain.end * scale : ends, scale: scale)
            ends = curve.domain.end.to_r if ends >= last
            whole = ends
          else
            curve = curve.waiting
          end
          Tween.new(
            curve: curve, unit: unit, pace: pace, ends: ends, align: align, whole: whole,
            name: name, transport: transport
          )
        end

        # +keys+ as rows of [time in +unit+, the value arrived at, the value left
        # from, shape or nil], earliest first (Curve::Points.jumps, .parts).
        def rows(keys, unit, transport)
          times = keys.keys.map { |t|
            t = t.length if t.is_a?(Length::Before)
            unit == :bars ? transport.bar_at(t.whole_notes(transport)) : unit == :seconds ? (zero?(t) ? 0r : seconds(t)) : time(t, transport)
          }
          rows, times = Curve::Points.jumps(keys.to_a, times)
          times.zip(rows).map { |t, (_, v)| [t, *Curve::Points.parts(v)] }.sort_by(&:first)
        end

        # What +lengths+ (steps, or times) count: :seconds if all of them are
        # seconds or samples, else :whole_notes.  (In a list of both, seconds
        # are whole notes at the tempo where the line ran: one ruler for all.)
        def unit(lengths)
          lengths = lengths.map { |l| l.is_a?(Length::Before) ? l.length : l }
          !lengths.empty? && lengths.all? { |l| l.is_a?(Length::Seconds) || l.is_a?(Length::Samples) } ? :seconds : :whole_notes
        end

        # Length +l+ in exact seconds.
        def seconds(l)
          l = Sequence.current_transport.seconds_of(Duration.whole_notes(l)) if l.is_a?(Duration)
          s = l.is_a?(MB::Sound::Length) ? Length.seconds(l, sample_rate: 48000) : l
          s = s.is_a?(Float) ? MB::Sound::Tempo.exact(s) : s.to_r
          raise ArgumentError, "A tween's steps are longer than 0 (got #{l})" unless s > 0
          s
        end

        # True for a time that is the start in any unit.
        def zero?(t) = t.is_a?(Length) ? t.respond_to?(:value) && t.value == 0 : t == 0

        # Time +t+ of a keyframe in whole notes.
        def time(t, transport)
          case t
          when Numeric
            raise ArgumentError, "A tween's times are 0 or more bars (got #{t.inspect})" unless t.real? && t >= 0 && t.to_f.finite?
            Duration.rational(t) * transport.bar_length
          when Length
            # (0.seconds starts a list of seconds; as a step's length it is refused)
            zero?(t) ? 0r : Duration.whole_notes(t)
          else raise ArgumentError, "A tween's times are bars (0, 8), lengths (2.bars, 10.seconds), or bar numbers (bar(9)); got #{t.inspect}"
          end
        end

        # The steps of +count+ values (+step+, a length or a list of them,
        # cycling), in +unit+.
        def steps(step, count, unit, transport)
          list = Array(step).map { |s|
            next seconds(s) if unit == :seconds
            long = s.is_a?(Numeric) ? Duration.rational(s) * transport.bar_length : Duration.whole_notes(s)
            raise ArgumentError, "A tween's steps are longer than 0 (got #{s.inspect})" unless long > 0
            long
          }
          Array.new(count) { |i| list[i % list.length] }
        end

        # The step between keyframes for +count+ of them that take +over+ (a
        # number of bars or a length) together, in +unit+.
        def step(over, count, unit, transport:)
          raise ArgumentError, "tween over: goes from one value to another; give it two or more (got #{count})" if count < 2
          whole = unit == :seconds && !zero?(over) ? seconds(over) : time(over, transport) if over.is_a?(Length) || (over.is_a?(Numeric) && over.real? && over > 0)
          raise ArgumentError, "tween over: is a number of bars or a length over 0 (over: 8, over: 8.bars, over: 10.seconds; got #{over.inspect})" unless whole && whole > 0
          whole / (count - 1)
        end
      end
    end
  end
end
