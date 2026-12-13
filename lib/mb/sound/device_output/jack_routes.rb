module MB
  module Sound
    class DeviceOutput
      # Where a JACK output's playback ports are connected, and who decides
      # (reconnect-3; the maintainer's Linux desktop, 2026-12-06: after
      # restarting PipeWire and WirePlumber the sound did not come back,
      # since the sound card's ports came back late or under other names,
      # and the reconnect only remade connections by the remembered names).
      #
      # A new output connects its ports by a rule (Jack.targets): the
      # physical playback ports for the default device, the ports whose
      # names contain its device name (OUTPUT_DEVICE, +device:+), or none
      # for 'none'.  The output keeps the connections that rule made, and
      # when their ports go away (the server restarted, the card was
      # unplugged, a session manager set the card up again under other
      # names) it connects again: to the same ports when they come back,
      # else by the same rule once ROUTE_GRACE seconds have passed (so a
      # card that is still being set up gets its turn first).  The ports
      # may appear at any time: MB::Sound::Reconnector's thread checks
      # (#check_routes) whenever the server announces a change, for as long
      # as the output is open.
      #
      # Connections someone else made or removed (qpwgraph, a patchbay,
      # another program) are theirs: once the output's connections differ
      # from what its rule made while those ports are still there, it
      # leaves them alone (:user), and after a server restart Reconnector
      # only remakes them by name.  A typed `reconnect` connects an output
      # that plays into nothing by its rule anyway (#connect_by_rule), and
      # one asked for by name whose ports are gone to the physical playback
      # ports (#fallback?), as with miniaudio's named devices.
      #
      # States (ROUTE_TRANSITIONS): :rule (connected by its rule), :waiting
      # (its rule's ports went away or were never there: connected by the
      # rule when they appear), :user (rewired by someone else: left
      # alone), :none (device 'none': never connected).
      module JackRoutes
        # Seconds after the ports an output played into went away before it
        # connects to other ports by its rule (the same ports, if they come
        # back, are connected at once).
        ROUTE_GRACE = 3.0

        # Seconds before its server goes away within which an output's
        # ports losing their connections counts as part of the outage, not
        # as someone removing them (a `systemctl restart` of PipeWire and
        # WirePlumber stops the session manager first: the sound card's
        # nodes go, and the server announces their connections removed
        # while the client still runs, so its memory of them is empty when
        # the server stops a moment later).
        TEARDOWN_WINDOW = 5.0

        # Seconds a connection that went while its port is still there is
        # given before it counts as removed by someone (:rewired): a sound
        # card's node going away announces its connections removed a moment
        # before its ports.
        REWIRE_DOUBT = 0.5

        # [state, event] => the next state.  Events: :linked (connected by
        # the rule, or the rule's remembered ports came back), :gone (every
        # port it played into went away), :rewired (someone else changed
        # the connections while the ports were there).
        ROUTE_TRANSITIONS = {
          [:rule, :linked] => :rule,
          [:rule, :gone] => :waiting,
          [:rule, :rewired] => :user,
          [:waiting, :linked] => :rule,
          [:waiting, :gone] => :waiting,
          [:waiting, :rewired] => :user,
          [:user, :linked] => :rule,
          [:user, :gone] => :user,
          [:user, :rewired] => :user,
          [:none, :linked] => :none,
          [:none, :gone] => :none,
          [:none, :rewired] => :none,
        }.freeze

        # :rule, :waiting, :user, or :none for a JACK output (see
        # ROUTE_TRANSITIONS), nil for other backends.
        attr_reader :route_state

        # The connections of this output's ports as [[our port (full
        # name), other port], ...] ([] for other backends or while its
        # client is gone).
        def jack_links
          return [] unless @jack && !closed? && !reconnect_needed?

          (jack_ports || []).flat_map { |p| FastAudio.jack_connections(p).map { |o| [p, o] } }
        rescue FastAudio::Error
          []
        end

        # True if this JACK output's ports are connected to nothing.
        def unconnected?
          @jack ? jack_links.empty? : false
        end

        # True if this output waits for its ports to be connected before
        # its Session plays on (Reconnector): a JACK output that was
        # connected when its server went away and is connected to nothing
        # now.  An output that played into nothing before (no sound card
        # when it opened, or 'none') doesn't wait.
        def waiting_for_ports?
          @jack && !@links_at_loss.empty? && @route_state != :none && !reconnect_needed? && unconnected?
        end

        # The ports this output was connected to when its server went away
        # (full names), for the lines Reconnector prints.
        def lost_targets
          @links_at_loss.map(&:last).uniq
        end

        # Called by Reconnector once audio is back: the connections at the
        # loss no longer hold the Session back.
        def reconnected
          @links_at_loss = []
        end

        # Called by Reconnector before the reopen with the connections the
        # old client's ports had ([[our port without the client prefix,
        # other port, ours is the output], ...]).  Returns the connections
        # this output waits for, in the same form, for Reconnector to
        # remake by name.
        #
        # When the server announced them removed just before it went away
        # (within TEARDOWN_WINDOW: a session manager stopping first), they
        # count as lost with the server: the ones its rule made (or, for a
        # route made by hand, the last ones seen).  A server that goes away
        # again before audio was back keeps the connections of the first
        # loss (the new client had none yet).
        def links_lost(remembered)
          return [] unless @jack

          names = @jack_names || []
          found = remembered.select { |port, _, out| out && names.include?(port) }.map { |port, other, _| [port, other] }
          forget_own_unlinks(found)
          if !found.empty?
            @links_at_loss = found
          elsif @links_at_loss.empty?
            if @route_state == :rule && !@rule_links.empty?
              @links_at_loss = @rule_links.dup # (removed after the watch's last look)
            elsif @unlinked_at && clock - @unlinked_at <= TEARDOWN_WINDOW
              @links_at_loss = @seen_links.dup
            end
          end
          @route_state = :waiting if @route_state == :rule
          @links_at_loss.map { |port, other| [port, other, true] }
        end

        # The client reopened (#reopen): a waiting output's grace counts
        # from now.
        def routes_reopened
          @waiting_since = clock if @route_state == :waiting
        end

        # Looks at this output's connections (Reconnector's thread, after the
        # server announced a change; +now+ is the time) and moves its state:
        # someone else's changes make it :user, the ports it played into
        # going away make it :waiting, and a waiting output connects to its
        # old ports when they are back, else by its rule after ROUTE_GRACE.
        # Returns nil, or a Hash for the line to print: { gone: [ports] }
        # when it started waiting, { connected: [ports], moved: bool } when
        # it connected (+moved+ if not to the ports it had).
        def check_routes(now = clock)
          return nil unless @jack && !closed? && !reconnect_needed? && @route_state && @route_state != :none

          links = jack_links.map { |ours, other| [short(ours), other] }
          # (a look the server's loss cut short read nothing, or part of the
          # connections, from a client that is gone: it says nothing about
          # the ports, so it changes nothing; before, a loss landing between
          # the check above and the reads made the output :waiting with
          # "the ports it played into went away" printed before "PipeWire
          # went away", or cut its rule's connections to those read first)
          return nil if reconnect_needed?

          forget_own_unlinks(links)
          if !links.empty?
            @seen_links = links
            @unlinked_at = nil
          elsif !@seen_links.empty? && @unlinked_at.nil?
            @unlinked_at = now # (see #links_lost)
          end

          case @route_state
          when :rule
            if links.sort == @rule_links.sort
              @doubt_since = nil
              return nil
            end

            extra = links - @rule_links
            missing = @rule_links - links
            unless extra.empty?
              route(:rewired)
              return nil
            end
            if missing.any? { |_, other| Jack.port?(other) }
              @doubt_since ||= now
              return nil if now - @doubt_since < REWIRE_DOUBT # (its ports may be about to go too)
              @doubt_since = nil
              route(:rewired)
              return nil
            end
            @doubt_since = nil
            if links.empty?
              gone = @rule_links.map(&:last)
              route(:gone)
              @waiting_since = now
              return { gone: gone }
            end
            @rule_links = links # (one of several ports went away)
            nil

          when :waiting
            unless links.empty?
              route(links.all? { |l| @rule_links.include?(l) || @links_at_loss.include?(l) } ? :linked : :rewired)
              @rule_links = links if @route_state == :rule
              return nil
            end

            old = (@rule_links + @links_at_loss).uniq
            back = old.select { |_, other| Jack.port?(other) }
            unless back.empty?
              made = connect_links(back)
              return made.empty? ? nil : linked(made, false)
            end

            return nil if !old.empty? && @waiting_since && now - @waiting_since < ROUTE_GRACE
            made = connect_links(rule_pairs(@open_settings[:device]))
            made.empty? ? nil : linked(made, !old.empty?)
          end
        end

        # Seconds until this output's state may change with nothing
        # announced (Reconnector looks again then): a waiting output's grace
        # before its rule connects it to other ports, or the doubt over a
        # connection that went while its port is still there; nil if none.
        def route_grace_left(now = clock)
          left =
            if @route_state == :waiting && @waiting_since
              ROUTE_GRACE - (now - @waiting_since)
            elsif @route_state == :rule && @doubt_since
              REWIRE_DOUBT - (now - @doubt_since) + 0.01
            end
          left && left > 0 ? left : nil
        end

        # Connects this output's ports by its rule now, whatever its state
        # (the console's `reconnect` for an output that plays into nothing):
        # its device's ports, or with +fallback+ the physical playback ports
        # when an output asked for by name finds none (#fallback?).  Returns
        # the ports connected ([] if there were none to connect to).
        def connect_by_rule(fallback: false)
          return [] unless @jack && !closed? && !reconnect_needed? && @route_state != :none

          made = connect_links(rule_pairs(@open_settings[:device]))
          if made.empty? && fallback && named_device
            made = connect_links(rule_pairs(nil))
            @fallback = !made.empty?
          elsif !made.empty?
            @fallback = false
          end
          return [] if made.empty?
          @rule_links = made
          @route_state = ROUTE_TRANSITIONS.fetch([@route_state, :linked])
          made.map(&:last)
        end

        # Moves an output on its fallback (the physical playback ports, by a
        # typed `reconnect` while its named device's ports were gone) back to
        # the ports matching its name: the console's `reconnect` once they are
        # there again.  Returns the ports connected.
        def switch_to_named
          return [] unless @jack && @fallback && named_device

          pairs = rule_pairs(named_device)
          return [] if pairs.empty?
          jack_links.each { |ours, other| Jack.disconnect(ours, other) }
          made = connect_links(pairs)
          @fallback = false
          @rule_links = made
          @route_state = made.empty? ? :waiting : :rule
          @waiting_since = clock
          made.map(&:last)
        end

        private

        def init_routes
          @route_state = nil
          @rule_links = []
          @links_at_loss = []
          @waiting_since = nil
          @seen_links = [] # (the last connections #check_routes saw)
          @unlinked_at = nil # (when they were gone at a look)
          @doubt_since = nil # (see REWIRE_DOUBT)
        end

        # Connects a new output by its rule (#open_playback): :rule if
        # anything was connected, :waiting if its rule found no ports yet,
        # :none for 'none'.
        def open_routes(device)
          @links_at_loss = []
          if device.to_s == 'none'
            @route_state = :none
            @rule_links = []
            return
          end
          @rule_links = connect_links(rule_pairs(device), say_failures: true)
          @seen_links = @rule_links.dup
          @route_state = @rule_links.empty? ? :waiting : :rule
          @waiting_since = nil
        end

        # [[our port (no client prefix), target], ...] for +device+'s rule.
        def rule_pairs(device)
          (@jack_names || []).zip(Jack.targets(device, output: true)).select(&:last)
        end

        # Connects +pairs+ ([[our port, other port], ...]); returns the ones
        # that connected.
        def connect_links(pairs, say_failures: false)
          name = Jack.client_name or return []
          pairs.select { |port, other|
            ok = FastAudio.jack_connect("#{name}:#{port}", other)
            Jack.connected("#{name}:#{port}", other) if ok
            warn "Could not connect JACK port #{name}:#{port} to #{other}" if say_failures && !ok
            ok
          }
        rescue FastAudio::Error
          []
        end

        # Connected again (+made+, by the remembered ports or, +moved+, by
        # the rule to others): the line's Hash.
        def linked(made, moved)
          @rule_links = made
          @links_at_loss = [] if moved
          route(:linked)
          { connected: made.map(&:last), moved: moved }
        end

        def route(event)
          @route_state = ROUTE_TRANSITIONS.fetch([@route_state, event])
        end

        # Drops the connections this process removed (Jack.disconnect: a
        # typed disconnection, #switch_to_named) from what the rule made and
        # what was last seen, so they never count as lost with the server
        # nor connect again by the rule; an output connected by its rule
        # that lost some this way was rewired (:user).  Before (fixes-25), a
        # removal made here followed by the server going away within
        # TEARDOWN_WINDOW counted as part of the outage and was relinked.
        # +current+ ([[our port, other port], ...]) are connected now: if one
        # was removed here, someone connected it again, so it counts again.
        def forget_own_unlinks(current)
          name = Jack.client_name or return
          current.each { |port, other| Jack.connected("#{name}:#{port}", other) }
          own = ->((port, other)) { Jack.unlinked_by_us?("#{name}:#{port}", other) }
          mine = @rule_links.select(&own)
          @seen_links = @seen_links.reject(&own)
          @links_at_loss = @links_at_loss.reject(&own)
          return if mine.empty?

          @rule_links -= mine
          route(:rewired) if @route_state == :rule
        end

        # +port+'s name without the client prefix.
        def short(port)
          port.split(':', 2).last
        end
      end

      include JackRoutes
    end
  end
end
