module MB
  module Sound
    module Sequence
      # What people type for a tween (MB::Sound#tween, Clip#tween) as the points
      # of the Curve a Tween walks.  Times are what `turn` takes: 0, bars (a
      # number), or lengths, counted from where the tween starts; or `bar(n)`,
      # places on the timeline (carols-answers-1).
      module TweenKeys
        module_function

        # The Tween through +rows+ ([[time, value], ...], times exact in +unit+,
        # earliest first; see Tween#unit), over by +ends+ if it loops.  +curve+
        # (one, or a list with one for each step), +overshoot+, +cycles+,
        # +log+, and +time+ (what a step takes, a length; it holds after it) are
        # MB::Sound#tween's, +whole+ what a clock's period spans (nil: from the
        # first value to the last, or the loop).
        def tween(rows, unit:, ends: nil, curve: :smoothstep, overshoot: nil, cycles: nil, log: nil, time: nil, whole: nil, align: :timeline, clock: nil, transport: nil, redraw: nil)
          raise ArgumentError, 'A tween needs at least one value' if rows.empty?

          values, log = Clip.tween_values(rows.map(&:last), log)
          values = values.map(&:hz) if log
          rows = rows.map(&:first).zip(values)
          rows += [[ends, rows[0][1]]] if ends
          shapes = Array(shapes(curve, overshoot, cycles))
          name = "tween #{shapes.join(', ')}"
          rows = rows.each_with_index.map { |(t, v), i| [t, v, shapes[i % shapes.length]] }
          rows = arrivals(rows, arrival(time, unit)) unless time.nil?
          drawn = Curve[rows.to_h { |t, v, shape| [t, [v, shape]] }]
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

        # +rows+ ([time, value, shape]) with each step there after +time+, and
        # holding from then on (a step shorter than that takes all of itself).
        def arrivals(rows, time)
          held = rows.each_cons(2).filter_map { |(from, _, _), (to, v, _)| [from + time, v, Curve.linear] if from + time < to }
          (rows + held).sort_by(&:first)
        end

        # The tween of keyframes +keys+ ({ time => value }).
        def keyed(keys, transport:, loop: false, **options)
          placed = keys.each_key.map { |t| t.is_a?(LaunchPoint::Bar) }.uniq
          raise ArgumentError, "A tween's times are all bar numbers (bar(9) => 0.5) or all lengths from its start (0 => 0, 8.bars => 0.5), not both" if placed.length > 1
          placed = placed.first
          raise ArgumentError, 'A tween between bar numbers plays once: loop: is for times from its start (0 => 0, 4.bars => 1, 8.bars => 0)' if placed && loop

          unit = placed ? :bars : unit(keys.keys.reject { |t| zero?(t) })
          rows = rows(keys, unit, transport)
          raise ArgumentError, "Two of a tween's times are the same (#{keys.keys.map(&:inspect).join(', ')})" if rows.uniq(&:first).length < rows.length
          if loop
            first, last = [rows[0], rows[-1]].map { |_, v| v.is_a?(Pitch) ? v.frequency : v }
            unless rows.length > 1 && first == last
              raise ArgumentError, "A looping tween ends on the value it starts with, where the next time around begins: give #{RubyValue.text(rows[0][1]) || rows[0][1].inspect} a later time too"
            end
            ends = rows.pop[0]
            # (its first value until its first time: the wait is a step of the loop)
            if rows[0][0] > 0
              rows.unshift([0r, rows[0][1]])
              options[:curve] = [options[:curve][0], *Array.new(keys.length) { |i| options[:curve][i % options[:curve].length] }] if Curve.list?(options[:curve])
            end
          end

          # (a beat in a bar is another part of it in another meter)
          redraw = ->(meters) { keyed(keys, transport: Transport.new.tap { |t| t.meters = meters }, **options).curve } if placed && keys.each_key.any? { |b| b.beat != 1 }
          tween(rows, unit: unit, ends: ends, redraw: redraw, **options)
        end

        # The tween that reads drawn curve +curve+ (Curve::Reading): its x are
        # bars, or the lengths or seconds they were drawn in, from the start; or
        # with Points#fit all of it takes +over+.  With +loop+ it goes round from
        # 0 to its last x, a jump there if its ends differ.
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
          unit = (over.nil? ? curve.x_unit == :seconds : unit([over]) == :seconds) ? :seconds : :whole_notes
          bar = over.nil? && curve.x_unit.nil?
          curve = curve.stretched(step(over, 2, unit, transport: transport)) unless over.nil?
          if loop
            raise ArgumentError, "A looping tween goes from 0 to a last x after it (this curve's go from #{curve.domain.begin} to #{curve.domain.end})" if curve.domain.begin < 0 || curve.domain.end <= 0
            curve = curve.round
          end
          pace = if unit == :seconds then transport.whole_notes_per_second
                 else bar ? transport.bar_length : 1r
                 end
          Tween.new(
            curve: curve, unit: unit, pace: pace, ends: (curve.domain.end.to_r if loop), align: align, whole: curve.domain.end.to_r - curve.domain.begin.to_r,
            name: name, transport: transport
          )
        end

        # +keys+ as rows of [time in +unit+, value], earliest first.
        def rows(keys, unit, transport)
          keys.map { |t, v| [unit == :bars ? transport.bar_at(t.whole_notes(transport)) : unit == :seconds ? (zero?(t) ? 0r : seconds(t)) : time(t, transport), v] }.sort_by(&:first)
        end

        # What +lengths+ (steps, or times) count: :seconds if all of them are
        # seconds or samples, else :whole_notes.  (In a list of both, seconds
        # are whole notes at the tempo where the line ran: one ruler for all.)
        def unit(lengths)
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
        # number of bars or a length) together, there and back when looping, in
        # +unit+.
        def step(over, count, unit, transport:, loop: false)
          gaps = loop ? count : count - 1
          raise ArgumentError, "tween over: goes from one value to another; give it two or more (got #{count})" if gaps < 1
          whole = unit == :seconds && !zero?(over) ? seconds(over) : time(over, transport) if over.is_a?(Length) || (over.is_a?(Numeric) && over.real? && over > 0)
          raise ArgumentError, "tween over: is a number of bars or a length over 0 (over: 8, over: 8.bars, over: 10.seconds; got #{over.inspect})" unless whole && whole > 0
          whole / gaps
        end
      end
    end
  end
end
