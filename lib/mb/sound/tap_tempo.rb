module MB
  module Sound
    # Tap tempo: the tempo from the times of taps (a key, a control
    # surface's button, the console's `tap_tempo`).  The average interval
    # of the last MAX taps, once there are MIN; a pause longer than RESET
    # seconds starts again.
    #
    #     taps = []
    #     TapTempo.tap(taps, t)   # => nil until four taps, then the BPM (one decimal)
    module TapTempo
      MIN = 4
      MAX = 8
      RESET = 2.0

      module_function

      # Adds a tap at +time+ (seconds) to +taps+ (an Array kept by the
      # caller) and returns the tempo they make, or nil.
      def tap(taps, time)
        taps.clear if taps.last && time - taps.last > RESET
        taps << time.to_f
        taps.shift(taps.length - MAX) if taps.length > MAX
        return nil if taps.length < MIN

        (60.0 * (taps.length - 1) / (taps.last - taps.first)).round(1)
      end
    end
  end
end
