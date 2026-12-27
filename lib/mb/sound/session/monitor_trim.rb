module MB
  module Sound
    class Session
      # The monitor trim: a listening gain for live playback only, applied
      # to what a Session writes to its output, after the master chain (and
      # any limiter in it) and the master gain.  It is one process-wide
      # value (like a volume knob on the speakers), set by
      # PlaybackMethods#monitor_gain and by the listening level check
      # (Help::Level, `help.level`), and it never reaches #render, stems,
      # #record_audio files, taps (vis), or takes: those all see the mix
      # before the trim (maintainer, 2026-10-13: "makes sense then to set a
      # monitor gain").
      #
      # Sessions apply it when +monitor+ is true, by default when they are
      # realtime (the console's background Session); renders use
      # non-realtime Sessions, so they never hear it.
      #
      # The trim only turns down (0 dB at most; audio-safety-2, 2026-11-01:
      # a +15 dB trim from the level check hard-clipped everything over
      # -15 dBFS after the master gain, the maintainer's "limiting and
      # clipping" on a -10 dBFS sine).  A louder request is set to 0 dB
      # with a note to raise the system or interface volume instead, so
      # live output is the mix's own up to full scale.
      #
      # What is written over full scale after the trim (a hot mix under a
      # master chain, which replaces the safety limiter) clips at the sound
      # card, so it gets a warning, at most one every MONITOR_WARN_SECONDS;
      # the samples go on as they are (`master { it }` promises an untouched
      # mix, and a mixer after JACK may still turn it down).
      module MonitorTrim
        # The most the trim may be: 0 dB (it only attenuates).
        MAX_MONITOR_GAIN = 1.0

        # What a louder request says (the trim is set to 0 dB).
        # (knobs fixes-2: the maintainer's note, "should also point at
        # track level and pre-mastering-chain level")
        LOUDER_NOTE = 'The monitor trim only turns down (0 dB at most, so live output never clips from it); ' \
                      'set it to 0 dB.  For more level, raise a track (level :lead, 3.db), ' \
                      'the mix before the master chain (master_gain 3.db), ' \
                      'or the system or audio interface volume'

        # Seconds between clip warnings.
        MONITOR_WARN_SECONDS = 10

        # The peak that warns: full scale, and 0.01 dB for a limiter whose
        # ceiling is 0 dB and rounds.
        OVER_FULL_SCALE = 10**(0.01 / 20)

        # How long a changed trim glides to its new gain (seconds).
        RAMP_SECONDS = 0.02

        def self.included(base)
          base.extend(ClassMethods)
        end

        module ClassMethods
          # The monitor trim (linear; 1.0 by default).
          def monitor_gain
            @monitor_gain || 1.0
          end

          # Sets the monitor trim (linear, 0 to MAX_MONITOR_GAIN, e.g.
          # `-6.db`).  More than 0 dB sets 0 dB with a warning
          # (LOUDER_NOTE).
          def monitor_gain=(gain)
            unless gain.is_a?(Numeric) && gain.real? && gain >= 0
              raise ArgumentError, "The monitor gain must be a gain of 0 dB or less, e.g. -6.db (got #{gain.inspect})"
            end
            if gain > MAX_MONITOR_GAIN * (1 + 1e-9)
              warn format("\e[33mMonitor trim %+.1f dB asked: %s\e[0m", 20 * Math.log10(gain), LOUDER_NOTE)
              gain = MAX_MONITOR_GAIN
            end
            @monitor_gain = [gain.to_f, MAX_MONITOR_GAIN].min
          end

          # Warns, at most once every MONITOR_WARN_SECONDS, that live output
          # peaked at +peak+ (linear, over 1).  +limiter+: whether `master
          # nil` would bring a safety limiter back.
          def warn_over(peak, limiter: true)
            now = MB::U.clock_now
            return if @monitor_warned_at && now - @monitor_warned_at < MONITOR_WARN_SECONDS

            @monitor_warned_at = now
            warn format(
              "\e[33mLive output %.1f dB over full scale: it clips at the sound card.  master_gain turns the mix down, " \
              "monitor_gain only what you hear%s\e[0m", 20 * Math.log10(peak), limiter ? '; `master nil` brings back the safety limiter' : ''
            )
          end
        end

        # True if this Session applies the monitor trim (see MonitorTrim).
        attr_accessor :monitor

        # The number of buffers written over full scale (see .warn_over).
        attr_reader :monitor_clips

        private

        def init_monitor(monitor)
          @monitor = monitor
          @monitor_clips = 0
          @monitor_applied = nil # (the trim the last buffer ended at; see #monitored)
        end

        # The buffer to write: +mix+ times the trim, with a warning if that is
        # over full scale (see .warn_over).
        def monitored(mix)
          return mix unless @monitor

          out = trimmed(mix)
          # (nothing passes the safety limiter's ceiling: no need to look)
          unless safety_limiting? || out[0].nil? || out[0].empty?
            peak = 0.0
            out.each { |c| p = abs_peak(c); peak = p if p > peak }
            if peak > OVER_FULL_SCALE && peak.finite?
              @monitor_clips += 1
              Session.warn_over(peak, limiter: @safety_limiter)
            end
          end
          out
        end

        # +mix+ times the trim: +mix+ itself when there is none.  A changed trim glides from the gain the
        # last buffer ended at, at most a full-scale change per
        # RAMP_SECONDS (linear in gain), so turning the volume doesn't
        # click (play-ui-1: bin/play.rb's volume keys).
        def trimmed(mix)
          gain = Session.monitor_gain
          from = @monitor_applied || gain
          if gain == 1.0 && from == 1.0
            @monitor_applied = 1.0
            return mix
          end

          k, @monitor_applied = gain_glide(from, gain, mix[0]&.length.to_i)
          mix.map { |c| c * k }
        end

        # What takes +n+ frames from gain +from+ toward +gain+, at most a
        # full-scale change per RAMP_SECONDS (so a big step takes several
        # buffers and a small one a few milliseconds): the gain or a ramp,
        # and the gain it ends at.
        def gain_glide(from, gain, n)
          return [gain, gain] if from == gain || n <= 0

          step = 1.0 / (RAMP_SECONDS * output.sample_rate)
          k = ((gain - from).abs / step).ceil.clamp(1, n)
          to = from + (gain - from).clamp(-k * step, k * step)
          ramp = Numo::SFloat.new(n).fill(to)
          ramp[0...k] = Numo::SFloat.linspace(from, to, k + 1)[1..]
          [ramp, to]
        end
      end
    end
  end
end
