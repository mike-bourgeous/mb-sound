module MB
  module Sound
    module Sequence
      # The keyframes of MB::Sound#tween's `time => value` form as clips for
      # Clip#tween (carols-answers-1; four of six musicians asked for a value
      # that moves over a whole song, and a tween took only gaps).  Times are
      # what `turn` takes: 0, bars (a number), or lengths, counted from where
      # the tween starts; or `bar(n)`, places on the timeline.
      module TweenKeys
        # What the last keyframe of a tween that plays once lasts (it holds
        # its value from there on).
        LAST = 1/64r

        # A clip whose times are places on the timeline (0 is the start of bar
        # 1), wherever its graph is launched, and which plays once (looping
        # clips are on the timeline already; MIDI::ClipSource#clip_origin).
        class PlacedClip < Clip
          def placed? = true
        end

        module_function

        # The clip of keyframes +keys+ ({ time => value }) for Clip#tween.
        def clip(keys, transport:, loop: false, align: :timeline)
          placed = keys.each_key.map { |t| t.is_a?(LaunchPoint::Bar) }.uniq
          raise ArgumentError, "A tween's times are all bar numbers (bar(9) => 0.5) or all lengths from its start (0 => 0, 8.bars => 0.5), not both" if placed.length > 1
          placed = placed.first
          frames = keys.map { |t, v| [time(t, transport), v] }.sort_by(&:first)
          raise ArgumentError, "Two of a tween's times are the same (#{keys.keys.map(&:inspect).join(', ')})" if frames.uniq(&:first).length < frames.length

          if loop
            raise ArgumentError, 'A tween between bar numbers plays once: loop: is for times from its start (0 => 0, 4.bars => 1, 8.bars => 0)' if placed
            first, last = [frames[0], frames[-1]].map { |_, v| v.is_a?(Pitch) ? v.frequency : v }
            unless frames.length > 1 && first == last
              raise ArgumentError, "A looping tween ends on the value it starts with, where the next time around begins: give #{RubyValue.text(frames[0][1]) || frames[0][1].inspect} a later time too"
            end
          end

          # (its first value until the first keyframe)
          frames.unshift([0r, frames[0][1]]) if frames[0][0] > 0
          ends = loop ? frames.pop[0] : frames[-1][0] + LAST
          events = frames.each_with_index.map { |(at, v), i|
            Event.new(start: at, length: (i + 1 < frames.length ? frames[i + 1][0] : ends) - at, value: v, velocity: Clip::DEFAULT_VELOCITY)
          }
          (placed ? PlacedClip : Clip).new(events, length: ends, loop: loop, align: align)
        end

        # The curves for #clip's steps: +curve+, with a list's first given to
        # the wait before the first keyframe too, where there is one.
        def curves(curve, keys, transport:)
          return curve unless MB::Sound::Curve.list?(curve) && keys.each_key.none? { |t| time(t, transport) == 0 }
          [curve[0], *Array.new(keys.length) { |i| curve[i % curve.length] }]
        end

        # Time +t+ of a keyframe in whole notes.
        def time(t, transport)
          case t
          when LaunchPoint::Bar then t.whole_notes(transport)
          when Numeric
            raise ArgumentError, "A tween's times are 0 or more bars (got #{t.inspect})" unless t.real? && t >= 0 && t.to_f.finite?
            Duration.rational(t) * transport.bar_length
          when Length
            # (0.seconds starts a list of seconds; as a step's length it is refused)
            t.respond_to?(:value) && t.value == 0 ? 0r : Duration.whole_notes(t)
          else raise ArgumentError, "A tween's times are bars (0, 8), lengths (2.bars, 10.seconds), or bar numbers (bar(9)); got #{t.inspect}"
          end
        end

        # The step between keyframes for +count+ of them that take +over+ (a
        # number of bars or a length) together, there and back when looping.
        def step(over, count, transport:, loop: false)
          gaps = loop ? count : count - 1
          raise ArgumentError, "tween over: goes from one value to another; give it two or more (got #{count})" if gaps < 1
          whole = time(over, transport) if over.is_a?(Length) || (over.is_a?(Numeric) && over.real? && over > 0)
          raise ArgumentError, "tween over: is a number of bars or a length over 0 (over: 8, over: 8.bars, over: 10.seconds; got #{over.inspect})" unless whole && whole > 0
          whole / gaps
        end
      end
    end
  end
end
