module MB
  module Sound
    module SignalEvents
      # One detected moment of a signal's shape (see SignalEvents and
      # Detector), as an immutable value: what NoteSource turns into notes
      # and SignalEvents.find returns.
      #
      # Fields:
      # - +kind+: the base kind (:up, :down, :peak, :trough, :local_peak,
      #   :local_trough, :mid_up, :mid_down, :level_up, :level_down,
      #   :above, :below, :onset; see Detector).
      # - +frame+: the output frame (an Integer) the event lands on: its
      #   sample plus the latency, or the frame where it was known if that
      #   was later (then +late+ says by how many frames).
      # - +time+: the true time in input frames (a Float, sub-sample).
      # - +value+: the signal's value at the event.
      # - +amplitude+: the size of the moment, always positive (see
      #   Detector).
      # - +slope+: units per second (signed); +accel+: units per second
      #   squared (signed: how hard the signal turned around).
      # - +swing+: the travel since the previous extreme.
      # - +interval+: seconds since the previous Hit of the kind, or nil.
      # - +hz+: 1 / the time since the previous event of the kind (also one
      #   the holdoff dropped), or nil.
      # - +pitch+: for upward crossings, the frequency a PitchFollower
      #   measures over several crossings (robust on voices), or nil.
      # - +count+: how many Hits of the kind came before.
      # - +late+: frames later than the latency allowed (0 when in time).
      # - +release+: true on the Hit marking the end of an excursion past a
      #   limit (:above, :below).
      Hit = Data.define(:kind, :frame, :time, :value, :amplitude, :slope, :accel, :swing, :interval, :hz, :pitch, :count, :late, :release) do
        def initialize(kind:, frame:, time:, value: 0.0, amplitude: 0.0, slope: 0.0, accel: 0.0, swing: 0.0, interval: nil, hz: nil, pitch: nil, count: 0, late: 0, release: false)
          super
        end

        # True if the Hit landed later than the detector's latency.
        def late?
          late > 0
        end

        def to_s
          "#{kind}#{' release' if release} @#{frame} (#{MB::M.sigfigs(time, 6)}) amp #{MB::M.sigfigs(amplitude, 3)}" \
            "#{" #{MB::M.sigfigs(hz, 4)} Hz" if hz}#{" late #{late}" if late?}"
        end
      end
    end
  end
end
