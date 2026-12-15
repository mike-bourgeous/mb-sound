module MB
  module Sound
    module MIDI
      # Watches whether a device's MIDI port is still there (still listed
      # by its API: RtMidi's ALSA sequencer or CoreMIDI, JACK, or the
      # bridge's hubs), polled by whoever owns the device: a control
      # surface (SurfaceMethods' watchdog) and the MIDI bridge's host
      # (bridge-device-watch-1, 2026-12-13: a unit powered off with the
      # studio's power strip went unnoticed all night; the host kept its
      # dead ports open and answered "ok" to every send).
      #
      # #poll(now) looks at most every +every+ seconds and returns :gone
      # once when the port stops being listed, :back once when it is
      # listed again, else nil.  A listing that fails says nothing (the
      # state stays).
      #
      #     watch = MB::Sound::MIDI::PortWatch.new('BCF2000:BCF2000 MIDI 1 20:0', api: :alsa)
      #     case watch.poll(MB::U.clock_now)
      #     when :gone then ...
      #     when :back then ...
      #     end
      class PortWatch
        # Seconds between looks.
        EVERY = 1.0

        # True if a source port named +name+ is listed by +api+ (a bridged
        # name is listed by its hub with or without the "bridge:" prefix).
        # Nil when the listing failed.
        def self.listed?(name, api: nil, direction: :in)
          bare = name.to_s.delete_prefix(Bridge::PREFIX)
          Ports.list(direction, api: api).any? { |p| p.name == name || p.name == bare }
        rescue StandardError
          nil
        end

        attr_reader :name, :api

        # +name+: the port's full name as its API lists it; +api+: that
        # API; +lister+: a callable answering true/false/nil instead of
        # the API's listing (a device a spec makes up).
        def initialize(name, api: nil, every: EVERY, direction: :in, lister: nil)
          @name = name
          @api = api
          @every = every
          @direction = direction
          @lister = lister
          @next = -Float::INFINITY
          @gone = false
        end

        # True while the port is gone.
        def gone? = @gone

        # Looks if it is time (see the class comment): :gone, :back, or nil.
        def poll(now = MB::U.clock_now)
          return nil if now < @next

          @next = now + @every
          there = listed
          return nil if there.nil?

          if !there && !@gone
            @gone = true
            :gone
          elsif there && @gone
            @gone = false
            :back
          end
        end

        # Makes the next #poll look at once, whenever the last one was (a
        # caller with news the port may be gone; a spec instead of waiting
        # out EVERY on the wall clock).
        def look!
          @next = -Float::INFINITY
          nil
        end

        # Marks the port gone now (a write the API refused): the next look
        # that finds it listed says :back.  Returns true if it changed.
        def gone!
          return false if @gone

          @gone = true
          true
        end

        private

        def listed
          @lister ? @lister.call : PortWatch.listed?(@name, api: @api, direction: @direction)
        end
      end
    end
  end
end
