module MB
  module Sound
    module MIDI
      # Waiting until a MIDI port's connection is live (included in
      # MIDI::Output and MIDI::Input): on JACK, connecting returns before
      # the server has necessarily run a cycle with the new link (PipeWire
      # negotiates links on its own thread), so a sender that writes at once
      # can't be sure the first message has a path.  #wait_connected waits
      # until the server lists the connection, then two periods more.
      # RtMidi ports connect synchronously: true at once.
      #
      # Measured on a private PipeWire 1.4.2 daemon and jackd (dummy
      # drivers, 2026-12-12): 100 of 100 first messages written at once
      # after connecting arrived (and 100 of 100 immediate replies on a
      # reply input opened at the same moment), so this is insurance for
      # graphs with real devices and session managers, not a measured fix.
      module ConnectionWait
        # Seconds #wait_connected waits by default.
        CONNECT_TIMEOUT = 2.0

        # Waits until this port's connection to #connected_to is live (at
        # most +timeout+ seconds).  True when it is (or there is nothing to
        # wait for: no connection asked, or an RtMidi port), false on the
        # timeout.
        def wait_connected(timeout = CONNECT_TIMEOUT)
          return true unless api == :jack && connected_to && !closed?

          deadline = MB::U.clock_now + timeout
          until connection_listed?
            return false if MB::U.clock_now > deadline

            sleep 0.002
          end
          info = Jack.info
          period = info[:buffer_size].to_f / info[:sample_rate]
          sleep([2 * period, 0.1].min) if period.finite? && period > 0
          true
        rescue FastAudio::Error
          false
        end

        private

        def connection_listed?
          Jack.connections(port).include?(connected_to)
        rescue FastAudio::Error
          false
        end
      end
    end
  end
end
