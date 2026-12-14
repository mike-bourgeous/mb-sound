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
      # Each fader's sent position approaches its latest target
      # exponentially (TAU) and never faster than MAX_SPEED, one position a
      # 1/rate seconds, only while it differs from the target by more than
      # the fader's grit; the last one is the target exactly.  The steps go
      # one way, so the commanded travel is the direct jump's.  A held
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
        # Positions a second per fader by default.
        RATE = 50

        # Seconds of the exponential approach: a small step is 95% there
        # in three of them (~90 ms).
        TAU = 0.03

        # Most travel a second (0..1 positions): the unit's motor crosses
        # the whole fader in ~150 ms; this asks for 200 ms, never more than
        # it can do.
        MAX_SPEED = 5.0

        # Most fader positions a second for all faders together: an NRPN is
        # 12 bytes, so 100 a second is 1200 bytes, under 40% of a 5-pin MIDI
        # cable's 3125 (the unit sits on USB, whose limit is far higher; its
        # own handling of a sustained stream is not measured).
        BUDGET = 100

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
          end
          nil
        end

        # True while fader +id+ still has a target to reach.
        def following?(id) = @lock.synchronize { @targets.key?(id) }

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

          cur = @sent[id] || @model.value(id) || tgt
          d = tgt - cur
          grit = @model.grit(c)
          v = if d.abs <= grit
                tgt
              else
                s = d * (1 - Math.exp(-interval / TAU))
                lim = MAX_SPEED * interval
                s = s.clamp(-lim, lim)
                (d - s).abs <= grit ? tgt : cur + s
              end
          @lock.synchronize do
            @last[id] = now
            if v == tgt
              # (arrived: the target exactly, then done, unless a newer one came)
              if @targets[id] == tgt
                @targets.delete(id)
                @sent.delete(id)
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
