module MB
  module Sound
    module UI
      # Following a Session for a screen (Band, Tiles): attaches the screen's
      # Feed to Session.existing (or a given Session), runs the Poll for slow
      # data, and takes the newest Snapshot.  Uses @feed, @session, @source,
      # @attached, @poll, @polled_at, @polled_target, @last.
      module Follow
        # Seconds between Poll runs (slow data).
        POLL = 0.25

        private

        # The Session #attach follows (nil with a recorded source).
        def follow_target
          @source ? nil : (@session || Session.existing)
        end

        # Follows Session.existing (or the given Session): attaches the feed.
        def attach
          return if @source

          s = follow_target
          return if s.equal?(@attached)

          detach
          @attached = s
          @poll = s && Poll.new(s)
          @polled_at = nil
          s.ui_feed = @feed if s
        end

        def detach
          WaveView.clear(@feed) if WaveView.target && WaveView.feed.equal?(@feed)
          @attached.ui_feed = nil if @attached && @attached.ui_feed.equal?(@feed)
          @poll&.close
          @poll = nil
          @attached = nil
        end

        # Slow data every POLL seconds; between polls, the inspector's info
        # again when Inspect.target changed (a key picked another row: its
        # params and preview now), else its envelope playhead each frame
        # (inspector-nav-1).
        def poll(now)
          return if @poll.nil?
          target = Inspect.target
          if @polled_at && now - @polled_at < Follow::POLL
            slow = @feed.slow
            return unless slow&.inspector
            if target.equal?(@polled_target)
              live = @poll.live_again(slow)
              @feed.slow = live unless live.equal?(slow)
              return
            end
            @polled_target = target
            again = @poll.inspect_again(slow)
            return @feed.slow = again if again
          end
          @polled_at = now
          @polled_target = target
          slow, refs = @poll.call(@feed.needs)
          @feed.polled(slow, refs)
        rescue => e
          warn "UI poll: #{e.class}: #{e.message}" unless @poll_warned
          @poll_warned = true
        end

        # Snapshots kept to find what is heard now.
        HEARD = 32

        # The snapshot whose audio is reaching the speakers now (ux-1 r3
        # item 32b): +snap+ (the newest) when the output has no latency,
        # else the newest kept snapshot whose time plus the output's latency
        # has passed, so meters and scopes match what is heard instead of
        # running 10-50 ms early (`vis` compensates the same way).
        def heard(snap, now)
          return snap if snap.nil? || snap.latency.to_f <= 0
          ring = (@heard ||= [])
          ring << snap unless ring.last.equal?(snap)
          ring.shift while ring.length > HEARD
          # (with frames timed to snapshots, the one heard nearest this
          # frame: up to half a period ahead, so a heard time just after a
          # frame starts doesn't wait a whole frame; an output latency near
          # a frame period otherwise made the visible updates 33 ms apart
          # now and then, ui-perf-1); +now+ is the frame's clock time (a
          # second clock read here made the choice depend on how long the
          # frame took to get this far)
          wall = now + (FrameRate.snapshot_timed && @pacer ? @pacer.period * 0.5 : 0.0)
          i = ring.length - 1
          while i >= 0
            x = ring[i]
            return x if x.heard_at <= wall
            i -= 1
          end
          ring.first
        end

        # The latest snapshot (nil without a Session; a still transport
        # before its first buffer), with the latest Poll's slow data: a
        # snapshot carries the slow data of when the render thread built
        # it, and a kept one (no new buffer since) kept old tracks and
        # clips (ux-fix-1 item 18: TRACKS said `bass  no clip` while `now`
        # said `roll (playing)`).
        def snapshot
          return @source.call if @source
          return nil unless @attached
          snap = @feed.take || @last || Snapshot.fake(slow: @feed.slow)
          slow = @feed.slow
          snap = snap.with(slow: slow) unless snap.slow.equal?(slow)
          @last = snap
        end

      end
    end
  end
end
