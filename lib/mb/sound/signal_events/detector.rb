module MB
  module Sound
    module SignalEvents
      # The detector core: one detection channel's state machines, run
      # sample by sample, that find the moments of a signal's shape and
      # report each to a +sink+ the moment it is known.  Pure Ruby, no
      # graph: GraphNode::SignalDetector (the bundle behind GraphNode#detect)
      # runs one per detection channel, SignalEvents::NoteSource (the notes
      # adapter) and SignalEvents.find run their own.  The same settings
      # give the same events in all of them.
      #
      # Kinds (the +kind+ the sink receives):
      # - :up, :down: zero crossings.  A Schmitt trigger: the signal must
      #   pass +hysteresis+ beyond zero before a crossing counts, and the
      #   event is placed where it actually crossed zero (the last crossing
      #   before the confirmation, linearly interpolated).  A signal that
      #   starts past zero has no crossing until it comes back.
      # - :peak, :trough: the largest (smallest) sample of each half-cycle
      #   between confirmed crossings, refined by a parabola through its
      #   neighbors.  Known at the half-cycle's end, or, in a half-cycle
      #   longer than +window+ samples, once the running extreme has held
      #   for +window+ samples and the signal has come back by the
      #   hysteresis (after that only a value beating it by the hysteresis
      #   counts again), so a lookahead of +window+ + 2 samples puts every
      #   one on its exact sample.
      # - :local_peak, :local_trough: turning points, where the signal
      #   changes direction by more than +hysteresis+ (every wiggle when it
      #   is 0); parabola refined, with the curvature as +accel+ and the
      #   travel since the last turn as #last_swing.  Only with +turns+.
      # - :mid_up, :mid_down: the fastest point of each rising or falling
      #   swing between turning points (mid-travel), known at the next turn.
      #   Only with +turns+.
      # - Level crossings (#add_level): a Schmitt trigger around a level,
      #   kinds Level#up_key and Level#down_key.
      # - Limits (#add_limit): the signal going past +level (Limit#above_key)
      #   or -level (Limit#below_key), reported once the excursion ends or
      #   +window+ samples pass (with the largest magnitude so far as the
      #   amplitude), and a release (Limit#above_end_key,
      #   Limit#below_end_key) where it comes back inside by the hysteresis.
      # - Onsets (#add_onset): one event per hit, for drums.  The magnitude
      #   crossing a level while armed fires (at the interpolated crossing);
      #   the detector re-arms when the magnitude has stayed under the level
      #   for the onset's +hold+ (the hit is over).  Once the hit has stopped
      #   growing (a half-cycle smaller than the last of its polarity), a
      #   half-cycle reaching the level whose steepest slope is the onset's
      #   +jump+ above the steepest of the two half-cycles before it is a
      #   new hit over the ring of the last one (the attack of a new drum
      #   hit is steep; two decaying notes beating against each other
      #   swell in level but not in slope).  Reported once the hit stops
      #   growing or +window+ samples pass, with its peak magnitude as the
      #   amplitude.
      #
      # +holdoff+ (samples) is the shortest time between two events of one
      # kind: an event sooner than that after the last one of its kind is
      # not reported, but the state machines still follow the signal (so a
      # hit ending inside the holdoff is not lost; turning points are the
      # exception: a turn inside the holdoff is not confirmed, merging
      # wiggles into one swing).
      #
      # The sink's #signal_event(kind, n, idx, t, value, amplitude, slope,
      # accel) receives: +n+, the input sample at which the event became
      # known; +idx+, the sample the event belongs to (one-sample impulses
      # land there); +t+, its fractional time; +value+, the signal there;
      # +amplitude+, the size of the moment (a peak's magnitude, the last
      # half-cycle's for crossings, half the travel for turns and
      # mid-travel, the largest magnitude for limits and onsets); +slope+
      # (units per second) and +accel+ (units per second squared).  During
      # the call #last_hz (1 / the time since the last event of the kind,
      # counting ones the holdoff dropped), #last_interval (seconds since
      # the last reported one), #last_count (how many of the kind came
      # before) and #last_swing (the travel since the previous extreme)
      # describe it too.
      #
      # Decisions depend only on sample indices, so a signal read in
      # buffers of any size gives the same events.
      class Detector
        # The default hysteresis (-60 dB of full scale).
        HYSTERESIS = 0.001

        # A Schmitt trigger around one level (zero crossings use one at 0).
        class Schmitt
          attr_reader :level
          attr_accessor :state, :up_t, :up_idx, :up_slope, :down_t, :down_idx, :down_slope

          def initialize(level)
            @level = level
            @state = 0 # 0 unknown, 1 above, -1 below
            @up_t = nil
            @up_idx = nil
            @up_slope = 0.0
            @down_t = nil
            @down_idx = nil
            @down_slope = 0.0
          end
        end

        # A level crossing detector (see #add_level).
        class Level < Schmitt
          # The kinds reported for crossings up and down.
          attr_reader :up_key, :down_key

          def initialize(level)
            super
            @up_key = [:level_up, level].freeze
            @down_key = [:level_down, level].freeze
          end
        end

        # An excursion detector (see #add_limit).
        class Limit
          attr_reader :level, :above_key, :below_key, :above_end_key, :below_end_key

          # One side's state: inside the excursion, the entry, the largest
          # magnitude, the last crossing back of the level, whether the
          # entry was reported (pending until the excursion ends or the
          # window passes) or dropped by the holdoff.
          Side = Struct.new(:inside, :entry_t, :entry_idx, :entry_n, :entry_slope, :max, :exit_t, :pending, :dropped)

          def initialize(level)
            @level = level
            @above_key = [:above, level].freeze
            @below_key = [:below, level].freeze
            @above_end_key = [:above_end, level].freeze
            @below_end_key = [:below_end, level].freeze
            @above = Side.new(false, 0.0, 0, 0, 0.0, 0.0, nil, false, false)
            @below = Side.new(false, 0.0, 0, 0, 0.0, 0.0, nil, false, false)
          end

          attr_reader :above, :below
        end

        # An onset detector (see #add_onset).
        class Onset
          attr_reader :level, :jump, :hold, :key
          # :armed, :rising (fired, the hit still growing), :falling
          attr_accessor :state, :peak, :slope1, :slope2, :last_loud, :last_amp,
                        :pending, :pend_t, :pend_idx, :pend_n, :pend_slope, :hc_t, :hc_idx, :hc_slope, :ref, :attack_idx, :carry, :quiet_idx, :start_t

          def initialize(level, jump, hold)
            @level = level
            @jump = jump
            @hold = hold
            @key = [:onset, level].freeze
            @state = :armed
            @peak = 0.0
            @slope1 = 0.0
            @slope2 = 0.0
            @last_loud = -Float::INFINITY
            @last_amp = { 1 => nil, -1 => nil }
            @pending = false
            @pend_t = 0.0
            @pend_idx = 0
            @pend_n = 0
            @pend_slope = 0.0
            @hc_t = nil
            @hc_idx = nil
            @hc_slope = 0.0
            @ref = Float::INFINITY
            @attack_idx = nil
            @carry = false
            @quiet_idx = nil
            @start_t = nil
          end
        end

        attr_reader :hysteresis, :holdoff, :window, :sample_rate

        # Whether turning points and mid-travel are tracked (see the class
        # description); set before the first #run.
        attr_reader :turns

        # The input sample the next #run reads first.
        attr_reader :position

        # See the class description (valid during a sink call).
        attr_reader :last_hz, :last_interval, :last_count, :last_swing

        # How far past a level counts as a crossing, and the shortest time
        # (samples) between two events of a kind, from the next sample on.
        def hysteresis=(v)
          @hysteresis = @hyst = v.to_f
        end

        def holdoff=(samples)
          @holdoff = samples.to_f
        end

        # +sink+ receives events (see the class description).  +hysteresis+
        # and +holdoff+ (samples) as described there; +window+ the samples a
        # long half-cycle's extreme (and a limit's or onset's report) waits
        # before it counts (nil: until the half-cycle or excursion ends),
        # normally the lookahead less 2.
        def initialize(sink, hysteresis: HYSTERESIS, holdoff: 0, window: nil, sample_rate: 48000, turns: false)
          raise ArgumentError, "hysteresis must be a number >= 0 (got #{hysteresis.inspect})" unless hysteresis.is_a?(Numeric) && hysteresis >= 0
          raise ArgumentError, "holdoff must be a number >= 0 (got #{holdoff.inspect})" unless holdoff.is_a?(Numeric) && holdoff >= 0

          @sink = sink
          @hysteresis = hysteresis.to_f
          @hyst = @hysteresis
          @holdoff = holdoff.to_f
          @window = window && window >= 1 ? Integer(window) : nil
          @sample_rate = sample_rate.to_f
          @turns = turns

          @position = 0
          @prev = nil
          @finished = false

          @zero = Schmitt.new(0.0)
          @levels = []
          @limits = []
          @onsets = []

          # Half-cycle extreme of the zero crossings
          @hc_on = false     # (a half-cycle that started at a real crossing)
          @hc_val = nil
          @hc_idx = nil
          @hc_prev = nil
          @hc_next = nil
          @hc_armed = true
          @hc_record = 0.0
          @hc_absmax = 0.0   # (the half-cycle's largest magnitude, for onsets)
          @hc_maxslope = 0.0 # (and its steepest slope)
          @last_extreme = 0.0
          @last_extreme_value = nil

          # Per kind: true time of the last reported event, of the last
          # event (reported or not), and the count reported
          @last_t = {}
          @last_raw = {}
          @counts = Hash.new(0)

          @last_hz = nil
          @last_interval = nil
          @last_count = 0
          @last_swing = 0.0

          # (#parabola's results)
          @par_t = 0.0
          @par_v = 0.0
          @par_c = 0.0

          reset_turns
        end

        # Tracks turning points and mid-travel from now on (resets them).
        def turns=(on)
          return if on == @turns
          @turns = on
          reset_turns
        end

        # True if a level crossing detector at +level+ exists.
        def level?(level)
          @levels.any? { |s| s.level == level }
        end

        # Adds a level crossing detector at +level+ (a Float); returns it.
        def add_level(level)
          @levels.find { |s| s.level == level } || Level.new(level).tap { |l| @levels << l }
        end

        # Adds an excursion detector past +-+level+ (a Float > 0); returns it.
        def add_limit(level)
          raise ArgumentError, "A limit must be above 0 (got #{level})" unless level > 0
          @limits.find { |s| s.level == level } || Limit.new(level).tap { |l| @limits << l }
        end

        # Adds an onset detector at +level+ (a magnitude > 0) with +jump+ (a
        # ratio > 1) and +hold+ (samples); returns it.
        def add_onset(level, jump: 2.0, hold: 2400)
          raise ArgumentError, "An onset level must be above 0 (got #{level})" unless level > 0
          raise ArgumentError, "An onset jump must be above 1 (+0 dB; got #{jump})" unless jump > 1
          found = @onsets.find { |o| o.level == level }
          if found
            unless found.jump == jump && found.hold == hold
              raise ArgumentError, "An onset at #{level} already exists with other settings (jump #{found.jump}, hold #{found.hold})"
            end
            return found
          end
          Onset.new(level, jump.to_f, hold.to_f).tap { |o| @onsets << o }
        end

        # Runs the state machines over the first +length+ samples of +buf+
        # (a Numo array or an Array), the input samples #position..., then
        # reporting events to the sink.
        def run(buf, length = buf.length)
          return self if @finished || length <= 0

          # (Numo arrays are read in place: no Array per buffer)
          values = buf.is_a?(Numo::NArray) ? Finite.clean(buf) : buf # (an event at a NaN has no time or height)
          prev = @prev
          n = @position
          levels = @levels
          limits = @limits
          onsets = @onsets
          turns = @turns
          i = 0
          while i < length
            cur = values[i].to_f
            prev = cur if prev.nil?
            zero_step(n, prev, cur)
            unless levels.empty?
              li = 0
              while li < levels.length
                level_step(levels[li], n, prev, cur)
                li += 1
              end
            end
            unless limits.empty?
              li = 0
              while li < limits.length
                limit_step(limits[li], n, prev, cur)
                li += 1
              end
            end
            unless onsets.empty?
              li = 0
              while li < onsets.length
                onset_step(onsets[li], n, prev, cur)
                li += 1
              end
            end
            turn_step(n, prev, cur) if turns
            prev = cur
            n += 1
            i += 1
          end
          @prev = prev
          @position = n
          self
        end

        # Ends the input: reports what is still open (a half-cycle's
        # extreme that the signal turned back from, limits with their
        # releases at the end, onsets waiting for their peak).  Later #run
        # calls do nothing.
        def finish
          return self if @finished
          @finished = true
          n = @position

          if @hc_on && @hc_armed && @hc_val && @hc_idx < n - 1 && @zero.state * (@hc_val - @prev.to_f) >= @hyst
            emit_extreme(n, @zero.state > 0 ? :peak : :trough)
          end
          @limits.each do |l|
            [[l.above, l.above_key, l.above_end_key, 1.0], [l.below, l.below_key, l.below_end_key, -1.0]].each do |side, key, end_key, sign|
              next unless side.inside
              flush_limit(side, key, sign, l.level, n)
              release_limit(side, end_key, sign, l.level, n, n.to_f)
            end
          end
          @onsets.each { |o| flush_onset(o, n) }
          self
        end

        private

        # Reports an event unless the holdoff drops it (see the class
        # description); returns whether it was reported.
        def emit(kind, n, idx, t, value, amplitude, slope, accel, swing = 0.0)
          raw = @last_raw[kind]
          @last_raw[kind] = t
          last = @last_t[kind]
          return false if last && t - last < @holdoff

          @last_hz = raw && t > raw ? @sample_rate / (t - raw) : nil
          @last_interval = last && (t - last) / @sample_rate
          @last_count = @counts[kind]
          @last_swing = swing
          @counts[kind] = @last_count + 1
          @last_t[kind] = t
          @sink.signal_event(kind, n, idx, t, value, amplitude, slope, accel)
          true
        end

        # Candidates and confirmations of one Schmitt trigger at input sample
        # +n+.  Returns 1 or -1 on a confirmed up or down crossing, 0 when
        # the unknown start state settles without one, nil otherwise.
        def schmitt(s, n, prev, cur)
          lv = s.level
          # Candidates: the last crossing of the level each way
          if prev <= lv && cur > lv
            s.up_t = (n - 1) + (lv - prev) / (cur - prev)
            s.up_idx = n
            s.up_slope = cur - prev
          elsif prev >= lv && cur < lv
            s.down_t = (n - 1) + (prev - lv) / (prev - cur)
            s.down_idx = n
            s.down_slope = cur - prev
          end

          # Confirmations: past the level by the hysteresis, at the last
          # crossing of the level before it.  From the unknown start state
          # a crossing counts only if the signal was seen on the other side
          # (a sound starting from silence); one starting past it has none.
          if s.state != 1 && cur > lv + @hyst
            if s.state == 0 && s.up_t.nil?
              s.state = 1
              s.down_t = nil
              return 0
            elsif s.up_t
              s.state = 1
              s.down_t = nil
              return 1
            end
          elsif s.state != -1 && cur < lv - @hyst
            if s.state == 0 && s.down_t.nil?
              s.state = -1
              s.up_t = nil
              return 0
            elsif s.down_t
              s.state = -1
              s.up_t = nil
              return -1
            end
          end
          nil
        end

        def zero_step(n, prev, cur)
          s = @zero
          phase = s.state

          # Half-cycle extreme (while above or below, after a real crossing)
          if @hc_on && phase != 0
            if @hc_armed
              if @hc_val.nil? || phase * cur > phase * @hc_val
                @hc_val = cur
                @hc_idx = n
                @hc_prev = prev
                @hc_next = nil
              else
                @hc_next = cur if @hc_next.nil? && n == @hc_idx + 1
                # A long half-cycle: its extreme counts after the window
                if @window && n - @hc_idx >= @window && phase * (@hc_val - cur) >= @hyst
                  emit_extreme(n, phase > 0 ? :peak : :trough)
                  @hc_record = @hc_val
                  @hc_val = nil
                  @hc_armed = false
                end
              end
            elsif phase * (cur - @hc_record) >= @hyst && phase * (cur - @hc_record) > 0
              # (only a value beating the counted one starts another)
              @hc_armed = true
              @hc_val = cur
              @hc_idx = n
              @hc_prev = prev
              @hc_next = nil
            end
          end

          r = schmitt(s, n, prev, cur)
          if r.nil?
            # (the half-cycle's largest magnitude and steepest slope, for
            # onsets; a confirming sample belongs to the next half-cycle)
            if @hc_on && phase != 0
              ac = cur.abs
              @hc_absmax = ac if ac > @hc_absmax
              sl = (cur - prev).abs
              @hc_maxslope = sl if sl > @hc_maxslope
            end
            return
          end

          if r == 0
            @hc_on = false
            return
          end

          # The half-cycle that ends here
          if @hc_on
            emit_extreme(n, r > 0 ? :trough : :peak) if @hc_armed && @hc_val
            ended_half_cycle(n, -r, @hc_absmax, @hc_maxslope) unless @onsets.empty?
          end

          if r > 0
            emit(:up, n, s.up_idx, s.up_t, 0.0, @last_extreme, s.up_slope * @sample_rate, 0.0)
          else
            emit(:down, n, s.down_idx, s.down_t, 0.0, @last_extreme, s.down_slope * @sample_rate, 0.0)
          end

          # A new half-cycle starts at this sample
          @hc_on = true
          @hc_val = cur
          @hc_idx = n
          @hc_prev = prev
          @hc_next = nil
          @hc_armed = true
          @hc_absmax = cur.abs
          @hc_maxslope = (cur - prev).abs
          unless @onsets.empty?
            t0 = r > 0 ? s.up_t : s.down_t
            @onsets.each { |o| start_half_cycle(o, t0) }
          end
        end

        def emit_extreme(n, kind)
          parabola(@hc_idx, @hc_prev, @hc_val, @hc_next)
          t = @par_t
          v = @par_v
          curv = @par_c
          @last_extreme = v.abs
          swing = @last_extreme_value ? (v - @last_extreme_value).abs : 0.0
          @last_extreme_value = v
          emit(kind, n, @hc_idx, t, v, v.abs, 0.0, curv * @sample_rate * @sample_rate, swing)
        end

        # The vertex of a parabola through (idx - 1, a), (idx, b), (idx +
        # 1, c), in @par_t (time), @par_v (value), and @par_c (curvature,
        # the second difference): the sample itself if a neighbor is
        # missing or the points are collinear.  (Instance variables, not
        # an Array: no object per extreme or turn.)
        def parabola(idx, a, b, c)
          den = a.nil? || c.nil? ? 0 : a - 2.0 * b + c
          if den == 0
            @par_t = idx.to_f
            @par_v = b
            @par_c = 0.0
            return
          end
          d = 0.5 * (a - c) / den
          d = 0.5 if d > 0.5
          d = -0.5 if d < -0.5
          @par_t = idx + d
          @par_v = b - 0.25 * (a - c) * d
          @par_c = den
        end

        def level_step(s, n, prev, cur)
          r = schmitt(s, n, prev, cur)
          if r == 1
            emit(s.up_key, n, s.up_idx, s.up_t, s.level, 0.0, s.up_slope * @sample_rate, 0.0)
          elsif r == -1
            emit(s.down_key, n, s.down_idx, s.down_t, s.level, 0.0, s.down_slope * @sample_rate, 0.0)
          end
        end

        # --- Limits ---

        def limit_step(l, n, prev, cur)
          limit_side(l, l.above, l.above_key, l.above_end_key, 1.0, n, prev, cur)
          limit_side(l, l.below, l.below_key, l.below_end_key, -1.0, n, -prev, -cur)
        end

        # One side of a limit; +x+ and +xp+ are the signal times +sign+.
        def limit_side(l, side, key, end_key, sign, n, xp, x)
          lv = l.level
          if !side.inside
            if x >= lv
              t = xp < lv && x != xp ? (n - 1) + (lv - xp) / (x - xp) : n.to_f
              side.inside = true
              side.entry_t = t
              side.entry_idx = n
              side.entry_n = n
              side.entry_slope = (x - xp) * sign * @sample_rate
              side.max = x
              side.exit_t = nil
              side.pending = true
              side.dropped = false
            end
          else
            side.max = x if x > side.max
            side.exit_t = (n - 1) + (xp - lv) / (xp - x) if xp >= lv && x < lv
            side.exit_t = nil if x >= lv
            if x < lv - @hyst
              flush_limit(side, key, sign, lv, n)
              release_limit(side, end_key, sign, lv, n, side.exit_t || n.to_f)
              side.inside = false
              return
            end
          end

          flush_limit(side, key, sign, lv, n) if side.pending && @window && n - side.entry_n >= @window
        end

        def flush_limit(side, key, sign, lv, n)
          return unless side.pending
          side.pending = false
          side.dropped = !emit(key, n, side.entry_idx, side.entry_t, sign * lv, side.max, side.entry_slope, 0.0)
        end

        def release_limit(side, end_key, sign, lv, n, t)
          return if side.dropped
          idx = t.ceil
          idx = side.entry_idx + 1 if idx <= side.entry_idx
          # (releases are never dropped by the holdoff: they end a note)
          @last_t.delete(end_key)
          emit(end_key, n, idx, t, sign * lv, side.max, 0.0, 0.0)
        end

        # --- Onsets ---

        def onset_step(o, n, prev, cur)
          ac = cur.abs
          ap = prev.abs
          lv = o.level
          o.last_loud = n if ac >= lv
          # (the foot of an attack: the last sample well under the level)
          o.quiet_idx = n if ac < lv * 0.125

          if ap < lv && ac >= lv
            # The magnitude crossing the level (through zero if the sign
            # changed: then on the side of +cur+)
            if (prev < 0) == (cur < 0) || prev == 0
              t = (n - 1) + (lv - ap) / (ac - ap)
            else
              z = (n - 1) + prev / (prev - cur)
              t = z + (n - z) * lv / ac
            end
            if o.hc_t.nil?
              o.hc_t = t
              o.hc_idx = n
              o.hc_slope = (cur - prev) * @sample_rate
            end
            if o.state == :armed
              # (from the attack's foot, or the half-cycle's start if later)
              foot = o.quiet_idx
              if foot && foot < n
                ft = foot.to_f
                ft = o.start_t if o.start_t && o.start_t > ft
                fire_onset(o, n, ft.ceil, ft, (cur - prev) * @sample_rate)
              else
                fire_onset(o, n, n, t, (cur - prev) * @sample_rate)
              end
            end
          end

          o.peak = ac if o.state == :rising && ac > o.peak

          # The first steep step of the half-cycle (where a new hit's attack
          # starts, while the last one decays)
          if o.state == :falling && o.attack_idx.nil? && (cur - prev).abs >= o.ref
            o.attack_idx = n - 1
            o.hc_slope = (cur - prev) * @sample_rate
          end

          # Report a fired onset once its window has passed
          flush_onset(o, n) if o.pending && @window && n - o.pend_n >= @window

          # The hit is over: re-arm after the hold
          if o.state != :armed && n - o.last_loud >= o.hold
            flush_onset(o, n)
            o.state = :armed
          end
        end

        def fire_onset(o, n, idx, t, slope)
          flush_onset(o, n)
          o.state = :rising
          o.peak = 0.0
          o.last_amp[1] = nil
          o.last_amp[-1] = nil
          o.pending = true
          o.pend_t = t
          o.pend_idx = idx
          o.pend_n = n
          o.pend_slope = slope
        end

        def flush_onset(o, n)
          return unless o.pending
          o.pending = false
          emit(o.key, n, o.pend_idx, o.pend_t, 0.0, o.peak, o.pend_slope, 0.0)
        end

        # A half-cycle of polarity +sign+ with largest magnitude +amp+ and
        # steepest slope +slope+ ended at input sample +n+.
        def ended_half_cycle(n, sign, amp, slope)
          @onsets.each do |o|
            last = o.last_amp[sign]
            o.last_amp[sign] = amp
            case o.state
            when :rising
              o.peak = amp if amp > o.peak
              # (the hit stops growing: its envelope turned)
              if last && amp < last
                flush_onset(o, n)
                o.state = :falling
              end
            when :falling
              if amp >= o.level && o.attack_idx
                # A new hit over the ring of the last one: it fired where
                # this half-cycle (or the one before) first rose that
                # steeply
                fire_onset(o, n, o.attack_idx, o.attack_idx.to_f, o.hc_slope)
                o.peak = amp
                o.last_amp[sign] = amp
                o.carry = false
              elsif o.attack_idx && !o.carry
                # (a steep start in a half-cycle that ended short of the
                # level: the next half-cycle may carry the new hit)
                o.carry = true
                next
              else
                o.carry = false
              end
            end
            o.slope2 = o.slope1
            o.slope1 = slope
          end
        end

        def start_half_cycle(o, t)
          o.start_t = t
          o.hc_t = nil
          o.hc_idx = nil
          return if o.carry
          o.ref = o.jump * MB::M.max(o.slope1, o.slope2)
          o.attack_idx = nil
        end

        # --- Turning points and mid-travel ---

        def reset_turns
          @dir = 0
          @ext = nil
          @ext_idx = nil
          @ext_prev = nil
          @ext_next = nil
          @last_turn_idx = -Float::INFINITY
          @seg_start_val = nil
          @seg_started = false # (true after the first turn: segments before it have no midpoint)
          @opp = nil
          @opp_idx = nil
          @opp_prev = nil
          @opp_next = nil

          # Fastest slope of the current segment and of the next one (the
          # segment after the current extreme): v, idx, v before, v after,
          # and the signal there
          @cur_v = nil
          @cur_v_idx = nil
          @cur_v_prev = nil
          @cur_v_next = nil
          @cur_v_x = 0.0
          @next_v = nil
          @next_v_idx = nil
          @next_v_prev = nil
          @next_v_next = nil
          @next_v_x = 0.0
          @prev_v = nil
        end

        def turn_step(n, prev, cur)
          v = cur - prev

          if @ext.nil?
            @ext = cur
            @ext_idx = n
            @seg_start_val = cur
            @prev_v = v
            return
          end

          if @dir == 0
            if cur > @ext + @hyst
              start_direction(1, n, prev, cur, v)
            elsif cur < @ext - @hyst
              start_direction(-1, n, prev, cur, v)
            end
            @prev_v = v
            return
          end

          dir = @dir
          track_slope(v, n, dir, (prev + cur) * 0.5)
          @ext_next = cur if @ext_next.nil? && n == @ext_idx + 1
          if cur * dir > @ext * dir
            set_extreme(n, prev, cur)
          else
            # The opposite extreme since this one (the next turn's
            # candidate)
            @opp_next = cur if @opp_next.nil? && @opp_idx && n == @opp_idx + 1
            if @opp.nil? || cur * dir < @opp * dir
              @opp = cur
              @opp_idx = n
              @opp_prev = prev
              @opp_next = nil
            end
            turn(n, -dir) if (@ext - cur) * dir > @hyst && n - @last_turn_idx >= @holdoff
          end
          @prev_v = v
        end

        # The first direction (no turn before it).
        def start_direction(dir, n, prev, cur, v)
          @dir = dir
          @cur_v = v
          @cur_v_idx = n
          @cur_v_prev = @prev_v
          @cur_v_next = nil
          @cur_v_x = (prev + cur) * 0.5
          set_extreme(n, prev, cur)
        end

        def set_extreme(n, prev, cur)
          @ext = cur
          @ext_idx = n
          @ext_prev = prev
          @ext_next = nil
          # The next segment starts after this extreme
          @opp = nil
          @opp_idx = nil
          @opp_prev = nil
          @opp_next = nil
          @next_v = nil
          @next_v_idx = nil
          @next_v_prev = nil
          @next_v_next = nil
        end

        # Keeps the fastest slope of the current segment (direction +dir+)
        # and of the next one (after the current extreme), with their
        # neighbors for the parabola.
        def track_slope(v, n, dir, x)
          @cur_v_next = v if @cur_v_next.nil? && @cur_v_idx == n - 1
          if @cur_v.nil? || v * dir > @cur_v * dir
            @cur_v = v
            @cur_v_idx = n
            @cur_v_prev = @prev_v
            @cur_v_next = nil
            @cur_v_x = x
          end

          return if n == @ext_idx
          @next_v_next = v if @next_v_next.nil? && @next_v_idx == n - 1
          if @next_v.nil? || v * dir < @next_v * dir
            @next_v = v
            @next_v_idx = n
            @next_v_prev = @prev_v
            @next_v_next = nil
            @next_v_x = x
          end
        end

        # A confirmed turn at input sample +n+: the extreme so far was a
        # local peak (+new_dir+ -1) or trough (+1).  Reports it and its
        # segment's midpoint (amplitude: half the segment's travel), then
        # starts the next segment from the opposite extreme seen since.
        def turn(n, new_dir)
          parabola(@ext_idx, @ext_prev, @ext, @ext_next)
          t = @par_t
          val = @par_v
          curv = @par_c
          travel = (val - @seg_start_val).abs
          r = @sample_rate

          if @cur_v && @seg_started
            parabola(@cur_v_idx, @cur_v_prev, @cur_v, @cur_v_next)
            vt = @par_t
            vv = @par_v
            # (the slope v[n] = x[n] - x[n - 1] belongs at n - 0.5)
            emit(new_dir == -1 ? :mid_up : :mid_down, n, @cur_v_idx, vt - 0.5, @cur_v_x, travel * 0.5, vv * r, 0.0, travel)
          end
          emit(new_dir == -1 ? :local_peak : :local_trough, n, @ext_idx, t, val, travel * 0.5, 0.0, curv * r * r, travel)

          @last_turn_idx = @ext_idx
          @seg_start_val = val
          @seg_started = true
          @dir = new_dir
          @cur_v = @next_v
          @cur_v_idx = @next_v_idx
          @cur_v_prev = @next_v_prev
          @cur_v_next = @next_v_next
          @cur_v_x = @next_v_x
          opp, opp_idx, opp_prev, opp_next = @opp, @opp_idx, @opp_prev, @opp_next
          set_extreme(opp_idx, opp_prev, opp)
          @ext_next = opp_next
        end
      end
    end
  end
end
