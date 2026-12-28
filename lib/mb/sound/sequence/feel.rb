module MB
  module Sound
    module Sequence
      # The shared core of the feel transforms (midi-consol-1, 2026-10-16:
      # "shared core, two front ends"): one event-level implementation of
      # humanize, quantize, swing, and cycle conditions, used by the Clip
      # methods (Clip#humanize, #quantize, #swing, #every, which know the
      # future, so they move notes both ways and wrap loops) and by the MIDI
      # stream transforms (MIDI::Stream#humanize, #quantize, #swing, #every,
      # which only delay, since live input has no lookahead).  Both front
      # ends take the same option names and defaults where the physics
      # allows (a stream can't move a note earlier than it was played).
      module Feel
        # The default largest timing offset of humanize (4 ms; user,
        # 2026-10-10: 1/64 was too much).  Clips move notes up to this much
        # earlier or later, streams up to this much later (maintainer
        # decision 7, 2026-10-16).
        HUMANIZE_TIME = MB::Sound::Length::Seconds.new(0.004)

        # The default swing amount (a light shuffle; 0.5 is straight).
        SWING = 0.58

        # The default grid of quantize and swing (16th notes).
        GRID = 16

        # Quantize directions: :nearest step (clips), or :next step (live
        # streams, which can only delay).
        DIRECTIONS = [:nearest, :next].freeze

        class << self
          # The fixed velocity of Clip#vel, Seq#vel, and MIDI::Stream#vel
          # (one rule for both front ends): +velocity+ as a Float clamped to
          # 0..1.  Raises ArgumentError for anything but a real number.
          def fixed_velocity(velocity)
            unless velocity.is_a?(Numeric) && velocity.real? && !velocity.to_f.nan?
              raise ArgumentError, "vel takes a velocity from 0 to 1 (got #{velocity.inspect})"
            end
            velocity.to_f.clamp(0.0, 1.0)
          end

          # Validates a 0..1 amount (quantize's +:amount+, humanize's
          # +:velocity+), returning it.
          def check_fraction(name, value)
            raise ArgumentError, "#{name} must be from 0 to 1 (got #{value.inspect})" unless value.is_a?(Numeric) && value.between?(0, 1)
            value
          end

          # Validates a swing amount: over 0 and under 1 (0.5 straight), or
          # from 0.5 with +delay_only+ (streams can't move notes earlier).
          # Returns it as a Rational.
          def check_swing(amount, delay_only: false)
            unless amount.is_a?(Numeric) && amount > 0 && amount < 1
              raise ArgumentError, "Swing must be between 0 and 1 (got #{amount.inspect})"
            end
            if delay_only && amount < 0.5
              raise ArgumentError, "A stream's swing only delays offbeats, so it goes from 0.5 (straight) up (got #{amount.inspect}); clips can swing early (Clip#swing)"
            end
            Duration.rational(amount)
          end

          # One note's humanize draws from +rng+ (two draws, timing then
          # velocity, whether or not the velocity changes, so every front
          # end draws the same sequence): returns [offset, velocity], where
          # +offset+ is a fraction of the humanize time (-1..1 with
          # +both_ways+, else 0..1, later only), and +velocity+ is
          # +velocity_in+ changed by up to +amount+ (a fraction; 0 or a nil
          # velocity leaves it as given).
          def humanize_draw(rng, velocity_in, amount, both_ways:)
            r = rng.rand
            offset = both_ways ? r * 2 - 1 : r
            v = rng.rand * 2 - 1
            velocity = velocity_in
            velocity = MB::M.clamp(velocity_in * (1 + v * amount), 1 / 127.0, 1.0) if amount > 0 && velocity_in
            [offset, velocity]
          end

          # The step of +grid+ (whole notes) that +position+ (whole notes)
          # quantizes to: the nearest (+:nearest+, halfway rounds away from
          # 0) or the next at or after it (+:next+).  Returns nil if the step
          # is more than +window+ (whole notes, nil for any distance) away.
          def quantize_step(position, grid, direction: :nearest, window: nil)
            target = case direction
                     when :nearest then (position / grid).round * grid
                     when :next then (position / grid).ceil * grid
                     else raise ArgumentError, "Quantize direction must be one of #{DIRECTIONS.map(&:inspect).join(', ')} (got #{direction.inspect})"
                     end
            return nil if window && (target - position).abs > window
            target
          end

          # Where a groove template (Sequence::Groove) puts a note at
          # +position+ (whole notes): its quantize step on +grid+ (whole
          # notes; #quantize_step, +direction+ :nearest for clips, :next
          # for streams) plus the template's offset for that step, cycling
          # through +offsets+ from position 0.  Returns [target, index].
          def groove_target(position, grid, offsets, direction: :nearest)
            step = quantize_step(position, grid, direction: direction)
            i = (step / grid).to_i % offsets.length
            [step + offsets[i], i]
          end

          # +position+ (whole notes) through the swing time warp: within each
          # pair of +grid+ steps, the second step starts at +amount+ of the
          # pair instead of halfway, and times in between stretch to match
          # (so note starts and ends move smoothly).  Exact for Rationals.
          def swing_warp(position, amount, grid)
            pair = grid * 2
            base = (position / pair).floor * pair
            p = (position - base) / grid # 0..2 within the pair
            base + (p <= 1 ? p * amount * 2 : amount * 2 + (p - 1) * (2 - amount * 2)) * grid
          end

          # Clip event +e+ moved to +start+ by a warp of time (the block:
          # position => position): its end and a tied note's last step
          # follow, so notes written end to end stay so.
          def swung(e, start)
            stop = yield(e.end_time)
            last = e.last && MB::M.max(stop - yield(e.end_time - e.last), 0r)
            e.with(start: start, length: MB::M.max(stop - start, 0r), last: last)
          end

          # #keep_gaps (and Clip.rejoined, so that `.legato(1)` still joins the
          # line) of notes that wrap around a loop of +length+ (nil:
          # that don't move before 0).
          def moved_notes(events, moved, length)
            moved = moved.map { |e| e.start < 0 ? e.with(start: 0r) : e } unless length
            moved = keep_gaps(events, Clip.rejoined(events, moved, length) { moved }, length)
            length && length > 0 ? moved.map { |e| e.start.between?(0, length) && e.start != length ? e : e.with(start: e.start % length) } : moved
          end

          # The gap a note keeps before the next one where moving them would
          # have closed it, at most (whole notes: 2 ms at 120 BPM); a shorter
          # one is kept as it was.
          KEPT_GAP = 1/1024r

          # +moved+ (+events+ with other starts, one for one, by a humanize, a
          # quantize, or a groove) with each note as it met the next one: a
          # note that ended before the next began still does, and one that
          # reached it still does, by where the notes end, never by where they
          # start (the maintainer, 2026-12-27: `humanize` and `quantize` "keep
          # the gap that was written").  A gap is all that says "struck", over
          # MIDI too, and a few ms of movement closed or opened it.  +length+
          # is the loop's (nil: no loop), and +after+ the next cycle's events,
          # moved.
          def keep_gaps(events, moved, length, after = moved)
            return moved if events.empty?

            order = events.each_index.sort_by { |i| [events[i].start, i] }
            order = [*order.map { |i| [events[i].start, moved[i].start] }, *(order.map { |i| [events[i].start + length, after[i].start + length] } if length)]
            from = order.map(&:first)
            to = order.map(&:last)
            # (the first of the notes from each on: they can pass each other)
            first = to.dup
            (first.length - 2).downto(0) { |j| first[j] = first[j + 1] if first[j + 1] < first[j] }
            furthest = from.zip(to).map { |a, b| (b - a).abs }.max

            events.each_with_index.map { |e, i|
              m = moved[i]
              heard = e.start + e.sounds
              next m if heard <= e.start

              stop = m.start + m.sounds
              j = from.bsearch_index { |s| s >= heard } || from.length
              reach = from[j] == heard ? to[j] : nil # (it ends where that one starts)
              k = j - 1
              while k >= 0 && from[k] > e.start && heard - from[k] <= furthest * 2
                reach = to[k] if reach.nil? || to[k] > reach # (that one starts while it sounds)
                k -= 1
              end
              stop = reach if reach && reach > stop
              if j < from.length && from[j] > heard
                gap = MB::M.min(from[j] - heard, KEPT_GAP)
                stop = first[j] - gap if first[j] - stop < gap / 2
              end
              stop > m.start && stop != m.start + m.sounds ? m.sounding(stop - m.start) : m
            }
          end

          # The position #swing_warp moved to +position+ (whole notes): its
          # inverse, so a swung note's place on the straight grid
          # (Clip#to_grid reads played notes against the grid this way).
          # Exact for Rationals.
          def unswing(position, amount, grid)
            pair = grid * 2
            base = (position / pair).floor * pair
            q = (position - base) / grid # 0..2 within the swung pair
            split = amount * 2
            base + (q <= split ? q / split : 1 + (q - split) / (2 - split)) * grid
          end

          # The fewest offbeat notes .detect_swing reads a swing from.
          SWING_MIN_HITS = 3

          # Swings closer to straight than this read as straight.
          SWING_STRAIGHT = 0.02

          # The swing amount (see #swing_warp) that notes starting at
          # +starts+ (whole notes) play with on +grid+ (whole notes per
          # step), or nil when they play straight or too few play offbeats:
          # the median of where each note on the second step of a pair
          # starts, as a share of the pair (notes nudged around it don't
          # move a median), rounded to hundredths (Clip#to_grid).
          def detect_swing(starts, grid)
            pair = grid * 2
            shares = starts.filter_map { |t|
              q = ((t.to_r % pair) / grid).to_f
              q / 2 if q > 0.5 && q < 1.6
            }.sort
            return nil if shares.length < SWING_MIN_HITS

            mid = shares.length / 2
            median = shares.length.odd? ? shares[mid] : (shares[mid - 1] + shares[mid]) / 2
            amount = (median * 100).round / 100.0
            return nil if (amount - 0.5).abs < SWING_STRAIGHT || amount <= 0 || amount >= 1
            amount
          end

          # True if a cycle condition [n, from] (Clip#every, Seq::Step#every;
          # nil for none) lets a note play in 0-based +cycle+ (a loop cycle
          # for clips, a bar of the timeline for streams).
          def condition_plays?(condition, cycle)
            return true unless condition
            n, from = condition
            cycle >= from - 1 && (cycle - (from - 1)) % n == 0
          end
        end
      end
    end
  end
end
