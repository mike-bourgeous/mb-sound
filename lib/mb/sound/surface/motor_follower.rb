module MB
  module Sound
    module Surface
      # Moves motor faders toward values the session changed by itself
      # (the inspector's arrow keys, a console `turn`, undo, WATCH's heard
      # levels, a fader following its encoder) in small steps at a fixed
      # rate, so a fader glides instead of jumping (the maintainer,
      # 2026-12-13: "As an alternative to delaying fader moves from
      # keyboard, you could smooth the fader moves and send updates once per
      # buffer or at a fixed frame rate like 50Hz, so fader movements are
      # smoother").  Page and focus changes move faders directly.
      #
      # Each fader's sent position glides to its latest target at a steady
      # speed, arriving GLIDE seconds after the target came (the mapper's
      # poll: values the session changes all the time, a held key or a
      # scene fade, arrive 10 times a second, so the fader moves on without
      # stopping between them), never faster than MAX_SPEED, one position
      # a 1/rate seconds; moves under one step of the fader's resolution
      # wait for the next tick, and a target within the fader's grit of a
      # fader at rest is sent at once.  The last position is the target
      # exactly.  The steps go one way, so the commanded travel is the
      # direct jump's.  (Before, an exponential approach with a 30 ms time
      # constant reached each 10 Hz value in ~40 ms and waited: the
      # maintainer saw "short steps, not smooth" on the unit, 2026-12-14.)  A held
      # fader (Model#held?, or in its quiet period) gets nothing; it goes on
      # from where the hand left it once free.  The rate is the surface
      # thread's clock, not the audio buffer's.
      #
      # When many faders follow at once the rate drops so that together
      # they send at most BUDGET positions a second.
      #
      #     follower = MotorFollower.new(model, rate: 50)
      #     follower.target(:fader2, 0.7)
      #     follower.tick(now)   # from the link's thread
      class MotorFollower
        # Positions a second per fader by default: at the unit
        # (2026-12-14, a sine written straight to a fader at 50, 100, and
        # 200 a second) the maintainer: "200/s definitely looked smoothest
        # and had the least noise".
        RATE = 200

        # Seconds a glide to a new target takes (Mapper::POLL, the time to
        # the next one when the session keeps changing the value).
        GLIDE = 0.1

        # Most travel a second (0..1 positions): the unit's motor crosses
        # the whole fader in ~150 ms; this asks for 200 ms, never more than
        # it can do.
        MAX_SPEED = 5.0

        # Most fader positions a second for all faders together: an NRPN is
        # 12 bytes, so 200 a second is 2400 bytes, 77% of a 5-pin MIDI
        # cable's 3125 (the unit sits on USB, whose limit is far higher).
        # One fader at 200 a second was clean on his unit; eight together
        # (25 each under this cap) are not measured.  It was 100 while the
        # rate was 50.
        BUDGET = 200

        attr_reader :rate

        # +setting+ (:smooth, :stepped, or a rate in positions a second) if
        # it is one, else raises naming them.
        def self.check(setting)
          return setting if %i[smooth stepped].include?(setting)
          return setting if setting.is_a?(Numeric) && setting.between?(1, 200)

          raise ArgumentError, "motor follow settings are :smooth, :stepped, or a rate in positions a second (25, 50; got #{setting.inspect})"
        end

        # +model+: the Surface::Model to set faders on; +rate+: positions a
        # second per fader.
        def initialize(model, rate: RATE)
          @model = model
          @rate = Float(rate)
          raise ArgumentError, "a motor follow rate is 1 to 200 positions a second (got #{rate.inspect})" unless @rate.between?(1, 200)

          @targets = {}
          @sent = {}
          @last = {}
          @aim_at = {}
          @aim = {}
          @lock = Mutex.new
        end

        # Fader +id+ should go to +value+ (0..1).
        def target(id, value)
          @lock.synchronize { @targets[id] = value.to_f.clamp(0.0, 1.0) }
          nil
        end

        # Stops following fader +id+ (a page change moved it directly).
        def cancel(id)
          @lock.synchronize do
            @targets.delete(id)
            @sent.delete(id)
            @aim.delete(id)
          end
          nil
        end

        # True while fader +id+ still has a target to reach.
        def following?(id) = @lock.synchronize { @targets.key?(id) }

        # True while any fader has a target to reach (its link then polls at
        # its finer grain: Link#busy_while).
        def active? = !@targets.empty?

        # Sends the positions due at +now+ (seconds).
        def tick(now)
          return if @targets.empty?

          due = @lock.synchronize do
            interval = [1.0 / @rate, @targets.length.to_f / BUDGET].max
            @targets.filter_map { |id, t| [id, t, interval] if (l = @last[id]).nil? || now - l >= interval }
          end
          due.each { |id, t, interval| step(id, t, interval, now) }
          nil
        end

        private

        def step(id, tgt, interval, now)
          c = @model.control(id)
          return if @model.held?(id) || @model.quiet?(id)

          gliding = @sent.key?(id)
          cur = @sent[id] || @model.value(id) || tgt
          d = tgt - cur
          res = 1.0 / ((1 << (c.bits || 7)) - 1)
          unless @aim[id] == tgt
            @aim[id] = tgt
            @aim_at[id] = now
          end
          v = if d.abs <= (gliding ? res : @model.grit(c))
                tgt
              else
                left = GLIDE - (now - @aim_at[id])
                s = left > interval ? d * interval / left : d
                lim = MAX_SPEED * interval
                s = s.clamp(-lim, lim)
                if s.abs < res && (d - s).abs > res
                  # (under one position: wait for the next tick)
                  @lock.synchronize { @last[id] = now }
                  return
                end
                (d - s).abs <= res ? tgt : cur + s
              end
          @lock.synchronize do
            @last[id] = now
            if v == tgt
              # (arrived: the target exactly, then done, unless a newer one came)
              if @targets[id] == tgt
                @targets.delete(id)
                @sent.delete(id)
                @aim.delete(id)
              else
                @sent[id] = v
              end
            else
              @sent[id] = v
            end
          end
          @model.set(id, v)
        end
      end
    end
  end
end
