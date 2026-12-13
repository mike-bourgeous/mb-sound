module MB
  module Sound
    module MIDI
      # How long to wait for a device's answer of several messages (a preset
      # read back, a global setup, preset names, "all presets"): per
      # message, not in total (the maintainer, 2026-12-13: "A preset
      # read-back should probably have an intra-line timeout rather than a
      # total process timeout"; "Or the total process timeout should be
      # much longer").  An answer ends when its caller says (a chain's
      # $end, the dumps it asked for), and fails when the first message
      # does not come within +first+ seconds, when no message has come for
      # +gap+ seconds after one did, or past +backstop+ seconds in all (only
      # against a device that never stops sending).
      #
      # The numbers, measured on a B-Control BCF2000 through the MIDI bridge
      # (2026-12-13, its transmit interval 2 ms): a read back of the
      # 235-line base preset came 3 ms after the request and ended after
      # 6.5 s, one line every 26 ms (median), the longest gap 60 ms; the
      # global setup (10 lines) in 0.23 s; the 32 preset names in 0.76 s
      # (longest gap 38 ms).  So FIRST (2 s) and GAP (1 s, ~16 times the
      # longest gap) are generous, and the backstops are far past any real
      # answer: BACKSTOP 60 s for one preset (~9 times 6.5 s), BACKSTOP_ALL
      # 600 s for "all presets" (the global setup and up to 32 presets:
      # ~3.5 minutes at that pace).  The old 5 s total cut a read back short.
      #
      #     w = MB::Sound::MIDI::ReplyWait.new('the preset read back')
      #     ... w.got(text) for each message ...
      #     raise MB::Sound::MIDI::ReplyWait::Timeout, w.failure if w.failure
      class ReplyWait
        # Seconds for the first message.
        FIRST = 2.0

        # Seconds between messages.
        GAP = 1.0

        # Seconds in all for one answer (a backstop; see the class comment).
        BACKSTOP = 60

        # Seconds in all for an "all presets" kind of answer (a backstop).
        BACKSTOP_ALL = 600

        # An answer that did not come, stopped, or never ended (#failure).
        class Timeout < StandardError; end

        # The backstop for a request of +what+ (:all: BACKSTOP_ALL).
        def self.backstop_for(what) = what == :all ? BACKSTOP_ALL : BACKSTOP

        attr_reader :count, :last

        # +what+ names the answer for people ("the preset read back").
        def initialize(what = 'the answer', first: FIRST, gap: GAP, backstop: BACKSTOP, clock: nil)
          @what = what
          @first = first
          @gap = gap
          @backstop = backstop
          @clock = clock || -> { MB::U.clock_now }
          start
        end

        # Starts waiting now (the request went).  Returns self.
        def start(now = @clock.call)
          @started = now
          @at = nil
          @count = 0
          @last = nil
          self
        end

        # One message arrived (+text+: what it was, for the failure text).
        def got(text = nil, now = @clock.call)
          @count += 1
          @at = now
          @last = text
          self
        end

        # Why the answer failed so far (a String), or nil while it may still
        # come.
        def failure(now = @clock.call)
          if @count.zero?
            return "no answer to #{@what} in #{@first} s" if now - @started > @first
          elsif now - @at > @gap
            last = @last ? " (the last: #{@last.to_s.strip.inspect})" : ''
            return "#{@what} stopped after #{@count} message#{'s' unless @count == 1}#{last}: nothing more for #{@gap} s"
          end
          return nil unless now - @started > @backstop

          "#{@what} went on past #{@backstop} s (#{@count} messages; a backstop no real answer reaches)"
        end

        # Raises Timeout with #failure when there is one.
        def check!(now = @clock.call)
          f = failure(now)
          raise Timeout, f if f
        end
      end
    end
  end
end
