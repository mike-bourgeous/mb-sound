module MB
  module Sound
    module Surface
      # The surface model: what every control is doing, device-independent
      # (a Profile turns device messages into #input calls and #set/#led
      # into device messages; the mapping listens to #on_event and calls
      # #set and #led).  Written once for every device:
      #
      # - values 0..1 per fader and encoder, pressed buttons, LED states
      #   (:off, :on, :slow, :fast; blinks are timed here, #tick);
      # - gestures: :press, :release, :hold (once per HOLD_TIMES entry while
      #   held), :step for relative encoders, every event marked +shift+
      #   while the shift key (+shift:+) is down;
      # - jump, never pickup (the maintainer, 2026-12-12: "Jump the value to
      #   the fader when I move it"): a moved control's value is its value;
      # - a quiet period per control after it moves (+quiet+: the device's
      #   own dead time, which ignores host values that long after a touch):
      #   host values for it wait and go out when it ends, the latest only;
      # - the motor guard (+guard+): after a host value moves a motor
      #   fader, input from that fader is ignored that long (it reports
      #   nothing while its motor runs; what comes right after is the motor
      #   settling, not a hand);
      # - a held fader (+held+): a motor fader a hand moved in the last
      #   +held+ seconds is never sent a host value (the unit reports no
      #   touch, so a hand resting on it is inferred from its last move); a
      #   value for it waits until it has been still that long, goes out
      #   then only if it differs from where the hand left it by more than
      #   the fader's grit (#grit), and is dropped when the hand moves it
      #   again first (a moved control's value is its value; surface-hands-
      #   on-2: the maintainer's "The fader #2 moved under my hand");
      # - motors on or off (+motors+): off, fader values stay on the host
      #   until #set(..., jump: true) (a page or focus change jumps them once);
      # - LEDs of momentary buttons: the device lights them while held and
      #   clears them on release, so the intended state goes out again at
      #   once on release;
      # - a requested snapshot (#expect_snapshot): values in the window are
      #   taken without :move events, then one :snapshot event;
      # - an unrequested one (a unit's own "send the values" key): a value
      #   from a still control (no input for STILL seconds) equal to the one
      #   the model has is a report, never a move; once BURST still controls
      #   report within BURST_WINDOW, the rest of the burst is a snapshot
      #   (its :snapshot event's raw is :unrequested).  A hand starts one or
      #   two controls at a time and sends many values from each; a unit
      #   sends every control once, back to back: a second value from one
      #   of them ends the window (a hand after all).
      # - keys inside any snapshot's window, requested or not, are their
      #   states, never presses or releases (measured on the unit,
      #   2026-12-13: its snapshot sends every key's state, note-on 127 for
      #   a lit one, 0 for the rest).
      #
      # Times come from +clock+ (seconds); #tick runs holds, blinks, and
      # quiet-period ends (the link calls it every few milliseconds).
      class Model
        # Seconds a button is held for each :hold event.
        HOLD_TIMES = [0.5, 1.0].freeze

        # Seconds without input after which a control is still (see the
        # class comment).
        STILL = 0.5

        # Still controls whose first values within BURST_WINDOW seconds make
        # an unrequested snapshot, and the seconds its window stays open
        # after each of its values.
        BURST = 4
        BURST_WINDOW = 0.05
        BURST_TAIL = 0.1

        # Seconds after a hand's last move during which a motor fader is
        # never sent a host value (see the class comment).  His take of
        # 2026-12-13: pauses inside one gesture up to 0.58 s (14 over the
        # unit's 0.45 s dead time in 3839 moves), and he came back to the
        # same fader within 1 s 32 times of 115 (median 1.7 s).
        HELD = 1.5

        # Steps of a fader's resolution its value wobbles by under a hand
        # (his unit's faders step ~1/1000 and stick after a motor move; see
        # Mapper::GRAB): a waiting host value within that many steps of where
        # the hand left the fader isn't worth moving the motor for.
        GRIT_STEPS = 4

        # How far (0..1) outside its last move (from where it stood to the
        # position last sent) a guarded fader may report and still be the
        # motor's own travel: a value beyond it is a hand, which wins at
        # once even while the host drives the fader continuously
        # (MotorFollower: a hand holding a gliding fader still falls behind
        # the latest positions by more than this within a step or two; an
        # estimate, about 20 steps of a 10-bit fader, not measured on the
        # unit).
        TRACK = 0.02

        # Seconds an LED stays on and off when blinking (slow 1.5 Hz, fast 5 Hz).
        BLINK = { slow: 1 / 3.0, fast: 0.1 }.freeze

        # LED states.
        LEDS = %i[off on slow fast].freeze

        attr_reader :controls, :shift_id, :guard, :held, :counts

        # +controls+: Controls (from a Profile); +shift+: the id of the
        # shift key (nil: none); +quiet+, +guard+, and +held+: seconds (see
        # the class comment); +sink+: called with (control, :value or :led,
        # value) for what goes to the device; +clock+ gives seconds.
        def initialize(controls, shift: nil, quiet: 0.45, guard: 0.25, held: HELD, sink: nil, clock: nil)
          @controls = controls.to_h { |c| [c.id, c] }.freeze
          @shift_id = shift
          @quiet = quiet
          @guard = guard
          @held = held
          @sink = sink
          @clock = clock || -> { MB::U.clock_now }
          @lock = Mutex.new
          @values = {}
          @shown = {}
          @leds = {}
          @led_lit = {}
          @pressed = {}
          @holds = {}
          @quiet_until = {}
          @last_input = {}
          @guard_until = {}
          @moved_at = {}
          @span = {}
          @deferred = {}
          @listeners = []
          @motors = true
          @snapshot_until = nil
          @snapshot_values = 0
          @unrequested = false
          @firsts = []
          @burst_ids = {}
          @counts = Hash.new(0)
          @recent = []
        end

        attr_accessor :sink, :quiet

        # The control +id+ (a Control), or raises.
        def control(id)
          @controls.fetch(id) { raise ArgumentError, "no control #{id.inspect} (#{@controls.keys.first(6).map(&:inspect).join(', ')}, ...)" }
        end

        # Calls the block with each Event (from the link's thread).
        def on_event(&block)
          @lock.synchronize { @listeners = (@listeners + [block]).freeze }
          block
        end

        # Stops calling +block+.
        def off_event(block)
          @lock.synchronize { @listeners = (@listeners - [block]).freeze }
        end

        # A value 0..1 of fader or encoder +id+ (nil before any).
        def value(id) = @lock.synchronize { @values[id] }

        # When control +id+ last moved or was pressed (seconds), or nil.
        def last_input(id) = @lock.synchronize { @last_input[id] }

        # The LED state of +id+.
        def led_state(id) = @lock.synchronize { @leds[id] || :off }

        # True while button +id+ is held.
        def pressed?(id) = @lock.synchronize { @pressed.key?(id) }

        # True while the shift key is held.
        def shift? = @shift_id ? pressed?(@shift_id) : false

        # Motor faders follow host values (true), or not (false).
        def motors? = @motors

        def motors=(on)
          @motors = !!on
        end

        # (from the link) Input from the device: +type+ :value (a fader or
        # encoder at +value+ 0..1), :step (+value+ a signed step), :press,
        # :release, :hello, :stray (+value+ the bytes); +raw+ the device's
        # number; at +time+ (default now).
        def input(id, type, value = nil, raw: nil, time: nil)
          now = time || @clock.call
          events = @lock.synchronize { input_locked(id, type, value, raw, now) }
          dispatch(events)
        end

        # Sets fader or encoder +id+ to +value+ (0..1) from the host: sent
        # unless the control is in its quiet period or is a held motor
        # fader (then when that ends; see the class comment) or it is a
        # motor fader with motors off (+jump+ true sends it anyway: a page
        # or focus change).
        def set(id, value, jump: false)
          c = control(id)
          raise ArgumentError, "#{c.label} has no value to set (a button: use #led)" if c.button?

          v = value.to_f.clamp(0.0, 1.0)
          now = @clock.call
          @lock.synchronize do
            if (q = free_at(c, now)) && now < q
              @deferred[id] = [v, jump]
              @counts[:deferred] += 1
              next
            end
            send_value(c, v, jump, now)
          end
          nil
        end

        # Puts fader or encoder +id+ at +value+ as #set does, unless the
        # unit already shows it there: within half a step of the control's
        # resolution of what it shows (its last report, or the last value
        # sent).  Then nothing goes out, and a value waiting for the
        # control (a #set under a hand) is dropped: the latest wish is
        # where it is.  A refresh that gathers the same params again puts
        # them with this (surface-friction-3: a rebuild knob's turn landing
        # at the launch point re-gathered the page, and every fader whose
        # knob held the gesture's rounded value, 0.3996 where the hand left
        # 0.39963, went out again: a motor engaged for no move).
        def place(id, value, jump: false)
          c = control(id)
          raise ArgumentError, "#{c.label} has no value to set (a button: use #led)" if c.button?

          v = value.to_f.clamp(0.0, 1.0)
          there = @lock.synchronize do
            s = @shown[id]
            next false unless s && (v - s).abs <= 0.5 / ((1 << (c.bits || 7)) - 1)

            @deferred.delete(id)
            @values[id] = v
            @counts[:placed] += 1
            true
          end
          set(id, v, jump: jump) unless there
          nil
        end

        # Sends control +id+ its value again (a motor that was off when it
        # changed), once no hand is on it.
        def resend(id)
          c = control(id)
          now = @clock.call
          @lock.synchronize do
            v = @values[id] or next
            if (q = free_at(c, now)) && now < q
              @deferred[id] ||= [v, true, true]
              next
            end
            send_value(c, v, true, now, force: true)
          end
          nil
        end

        # True while motor fader +id+ is held: a hand moved it in the last
        # +held+ seconds (see the class comment).
        def held?(id)
          now = @clock.call
          @lock.synchronize { (t = @moved_at[id]) && now - t < @held || false }
        end

        # The change of control +c+'s value (0..1) that is the hand's grit,
        # not a move worth a motor (GRIT_STEPS of its resolution).
        def grit(c) = GRIT_STEPS.to_f / ((1 << (c.bits || 7)) - 1)

        # Sets button +id+'s LED (:off, :on, :slow, :fast; true and false
        # for :on and :off).
        # A control without a light keeps the state (the pane shows it) and
        # sends nothing.
        def led(id, state)
          c = control(id)
          state = state == true ? :on : (state == false || state.nil? ? :off : state)
          raise ArgumentError, "LED states are #{LEDS.map(&:inspect).join(', ')} (got #{state.inspect})" unless LEDS.include?(state)

          @lock.synchronize do
            next if @leds[id] == state # (already so: nothing to send)

            @leds[id] = state
            next unless c.led

            lit = state != :off
            @led_lit[id] = [lit, @clock.call]
            @sink&.call(c, :led, lit)
          end
          nil
        end

        # Sends every value and LED again (the device came back, or its
        # preset was reloaded); faders move even with motors off.
        def resync
          now = @clock.call
          @lock.synchronize do
            @values.each do |id, v|
              c = @controls[id] or next
              if c.motor && (m = @moved_at[id]) && now - m < @held
                @deferred[id] ||= [v, true] # (a held fader: when the hand has left it; a host value waiting stays)
                next
              end
              send_value(c, v, true, now, force: true)
            end
            @controls.each_value do |c|
              next unless c.led

              lit = (@leds[c.id] || :off) != :off
              @led_lit[c.id] = [lit, now]
              @sink&.call(c, :led, lit)
            end
          end
          nil
        end

        # True while control +id+ is held or in its quiet period after a
        # touch (a hand on it: redefining it now would move it under the
        # hand).
        def quiet?(id)
          now = @clock.call
          @lock.synchronize { @pressed.key?(id) || ((q = @quiet_until[id]) && now < q) || false }
        end

        # Control +id+ was defined again on the device, which now shows
        # +shown+ (0..1: the redefinition's default); sends the host's
        # value when it differs (it changed meanwhile).
        def redefined(id, shown)
          c = control(id)
          now = @clock.call
          @lock.synchronize do
            @shown[id] = shown.to_f
            v = @values[id]
            send_value(c, v, true, now) if v && v != shown.to_f
          end
          nil
        end

        # Every motor fader's values count as motor echoes for the guard
        # from now (a partial upload engages the motors).
        def guard_motors
          now = @clock.call
          @lock.synchronize { @controls.each_value { |c| @guard_until[c.id] = now + @guard if c.motor } }
          nil
        end

        # Forgets every value (before asking the device for its own: a
        # snapshot then fills them in).
        def forget_values
          @lock.synchronize do
            @values.clear
            @shown.clear
          end
        end

        # Values that arrive in the next +seconds+ are a snapshot: taken
        # without :move events, then one :snapshot event (#tick).
        def expect_snapshot(seconds = 0.3)
          @lock.synchronize do
            @snapshot_until = @clock.call + seconds
            @snapshot_values = 0
            @unrequested = false
          end
        end

        # Runs timed behavior at +now+: holds, blinks, quiet-period ends, a
        # snapshot's end.
        def tick(now = nil)
          now ||= @clock.call
          events = @lock.synchronize { tick_locked(now) }
          dispatch(events)
        end

        # The last +n+ events (newest last), for the pane.
        def recent(n = 8) = @lock.synchronize { @recent.last(n) }

        # A frozen picture of the model (for panes): values, LEDs, pressed
        # buttons, quiet controls, counts.
        def snapshot
          now = @clock.call
          @lock.synchronize do
            {
              values: @values.dup.freeze, leds: @leds.dup.freeze, pressed: @pressed.keys.freeze,
              quiet: @quiet_until.select { |_, t| t > now }.keys.freeze, motors: @motors,
              counts: @counts.dup.freeze, recent: @recent.last(8).freeze,
            }.freeze
          end
        end

        private

        def input_locked(id, type, value, raw, now)
          c = @controls[id]
          shift = @shift_id ? @pressed.key?(@shift_id) : false
          case type
          when :value
            return nil unless c
            snap = @snapshot_until && now <= @snapshot_until
            # (a snapshot reports stored values, not a hand: never guarded)
            if c.motor && !snap && (g = @guard_until[id]) && now < g
              # (inside the positions it was sent: the motor's travel; beyond
              # them: a hand, the guard ends)
              lo, hi = @span[id]
              if lo.nil? || value.to_f.between?(lo - TRACK, hi + TRACK)
                @counts[:guarded] += 1
                return nil
              end

              @counts[:guard_hands] += 1
              @guard_until.delete(id)
            end
            if snap && @unrequested && @burst_ids.key?(id)
              # (a second value from one of the burst's controls: a hand after
              # all; from here on its values are moves)
              @snapshot_until = nil
              @unrequested = false
              @burst_ids.clear
              @counts[:burst_hands] += 1
              snap = false
            elsif snap
              if @unrequested
                @burst_ids[id] = true
                @snapshot_until = now + BURST_TAIL if @snapshot_until < now + BURST_TAIL
              end
            elsif (l = @last_input[id]).nil? || now - l > STILL
              old = @values[id]
              report = old && (value.to_f - old).abs <= 0.5 / ((1 << (c.bits || 7)) - 1)
              snap = burst?(id, now)
              if report && !snap
                @last_input[id] = now
                @counts[:reports] += 1
                return nil
              end
            elsif !@firsts.empty? && @firsts.any? { |_, i| i == id }
              @firsts.clear # (a second value from one of them: a hand, not a report)
            end
            from = @shown[id]
            @values[id] = value.to_f.clamp(0.0, 1.0)
            @shown[id] = @values[id]
            @last_input[id] = now
            @quiet_until[id] = now + @quiet
            unless snap
              @moved_at[id] = now if c.motor
              # (a value waiting for this control is older than the hand's:
              # the hand's is the control's value now)
              @counts[:dropped] += 1 if @deferred.delete(id)
            end
            if snap
              @snapshot_values += 1
              return nil
            end
            Event.new(type: :move, control: c, value: @values[id], raw: raw, time: now, shift: shift, from: from)
          when :step
            return nil unless c
            @quiet_until[id] = now + @quiet
            Event.new(type: :step, control: c, value: value, raw: raw, time: now, shift: shift)
          when :press
            return nil unless c
            if @snapshot_until && now <= @snapshot_until
              @counts[:snapshot_keys] += 1 # (a key's state in a snapshot, not a press)
              return nil
            end
            @pressed[id] = now
            @last_input[id] = now
            @holds[id] = 0
            Event.new(type: :press, control: c, raw: raw, time: now, shift: id == @shift_id ? false : shift)
          when :release
            return nil unless c
            held = @pressed.delete(id)
            if held.nil? && @snapshot_until && now <= @snapshot_until
              @counts[:snapshot_keys] += 1
              return nil
            end
            @holds.delete(id)
            # (the device cleared its own light: the intended state again)
            if c.led
              lit = (@leds[id] || :off) != :off
              @led_lit[id] = [lit, now]
              @sink&.call(c, :led, lit)
            end
            Event.new(type: :release, control: c, raw: raw, time: now, shift: shift, duration: held && (now - held).round(3))
          when :hello
            Event.new(type: :hello, time: now)
          when :stray
            Event.new(type: :stray, value: value, raw: raw, time: now)
          else
            raise ArgumentError, "input types are :value, :step, :press, :release, :hello, :stray (got #{type.inspect})"
          end
        end

        # (no events: the idle tick allocates nothing)
        NO_EVENTS = [].freeze

        # Until when control +c+ takes no host value: its quiet period, and
        # for a motor fader the hand's last move plus +held+; nil when free.
        def free_at(c, now)
          q = @quiet_until[c.id]
          if c.motor && (m = @moved_at[c.id]) && now - m < @held
            h = m + @held
            q = h if q.nil? || h > q
          end
          q
        end

        def tick_locked(now)
          events = NO_EVENTS
          @pressed.each do |id, t|
            # (every hold time passed since the last tick, in order)
            while (n = @holds[id] || 0) < HOLD_TIMES.length && now - t >= HOLD_TIMES[n]
              @holds[id] = n + 1
              events = [] if events.frozen?
              events << Event.new(type: :hold, control: @controls[id], time: now, duration: HOLD_TIMES[n],
                                  shift: !!(id != @shift_id && @shift_id && @pressed.key?(@shift_id)))
            end
          end
          @leds.each do |id, state|
            period = BLINK[state] or next
            next unless @controls[id].led

            lit, at = @led_lit[id]
            next unless now - at.to_f >= period

            @led_lit[id] = [!lit, now]
            @sink&.call(@controls[id], :led, !lit) unless @pressed.key?(id)
          end
          (@deferred.empty? ? NO_EVENTS : @deferred.keys).each do |id|
            c = @controls[id]
            next if (q = free_at(c, now)) && now < q

            v, jump, force = @deferred.delete(id)
            old = @values[id]
            # (a fader the hand left: only a real difference moves the motor)
            next if !force && old && (c.motor && @moved_at.key?(id) ? (v - old).abs <= grit(c) : v == old)

            send_value(c, v, jump, now, force: force)
          end
          if @snapshot_until && now > @snapshot_until
            events = [] if events.frozen?
            events << Event.new(type: :snapshot, value: @snapshot_values, time: now, raw: @unrequested ? :unrequested : nil)
            @counts[:unrequested_snapshots] += 1 if @unrequested
            @snapshot_until = nil
            @unrequested = false
            @burst_ids.clear
          end
          events
        end

        # (under the lock) Notes a first value from still control +id+;
        # true once BURST of them came within BURST_WINDOW (an unrequested
        # snapshot: its window opens here).
        def burst?(id, now)
          @firsts.shift while (f = @firsts.first) && now - f[0] > BURST_WINDOW
          @firsts << [now, id] unless @firsts.any? { |_, i| i == id }
          return false if @firsts.length < BURST

          @burst_ids.clear
          @firsts.each { |_, i| @burst_ids[i] = true }
          @firsts.clear
          @unrequested = true
          @snapshot_until = now + BURST_TAIL
          @snapshot_values = 0
          true
        end

        # (under the lock) Sends +v+ unless the control already shows it
        # (+force+: send anyway, a resync): an unchanged value never moves
        # a motor.
        def send_value(c, v, jump, now, force: false)
          return if !force && @values[c.id] == v && @shown[c.id] == v

          @values[c.id] = v
          return if c.motor && !@motors && !jump

          if c.motor
            # (its last move, from where it stood to where it was sent:
            # what the fader may report as its own travel)
            from = @shown[c.id] || v
            span = (@span[c.id] ||= [0.0, 0.0])
            span[0] = from < v ? from : v
            span[1] = from < v ? v : from
            @guard_until[c.id] = now + @guard
          end
          @shown[c.id] = v

          @sink&.call(c, :value, v)
        end

        # (a busy surface moves hundreds of times a second: nothing here
        # allocates but the events themselves; listeners are replaced, never
        # changed in place, so the list read under the lock stays whole)
        def dispatch(events)
          return if events.nil?

          if events.is_a?(Event) # (one event, the usual case: no Array)
            listeners = @lock.synchronize do
              note(events)
              @listeners
            end
            listeners.each { |l| l.call(events) }
            return
          end
          return if events.empty?

          listeners = @lock.synchronize do
            events.each { |e| note(e) }
            @listeners
          end
          events.each { |e| listeners.each { |l| l.call(e) } }
        end

        # (under the lock) Counts +e+ and keeps it among the recent ones.
        def note(e)
          @counts[e.type] += 1
          return if e.type == :stray && @recent.last&.type == :stray

          @recent << e
          @recent.shift if @recent.length > 32
        end
      end
    end
  end
end
