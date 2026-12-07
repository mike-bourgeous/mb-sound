module MB
  module Sound
    # How a realtime Session's render thread is scheduled by the OS
    # (render-rt-1, 2026-12-06; the maintainer: "Just ship it; set priority
    # lower than the audio thread so we don't starve the whole jack/pipewire
    # process").  Session#start_thread calls .apply on each new render
    # thread: an output opening, `latency`, `use_output`, and each
    # reconnect start a new one, so each gets it again.
    #
    # On Linux, a sound card output (DeviceOutput) whose device thread runs
    # realtime (JACK's process thread, from jackd or PipeWire's libjack)
    # gets its render thread SCHED_FIFO below that thread's priority (see
    # .choose), so the render thread wakes on time when the machine is busy
    # but can never delay the sound server's own thread.  The audio thread's
    # policy and priority are read from inside its callback
    # (FastAudio::Playback#audio_thread_scheduling), not guessed.  Where
    # realtime is refused (RLIMIT_RTPRIO is 0 and no CAP_SYS_NICE), the
    # thread asks for nice NICE instead, and stays normal if that is refused
    # too: `latency` and `debug_dump` say what it got
    # (DeviceOutput#render_scheduling), and the live console says once,
    # dimmed, when it first happens (DeviceOutput#render_refused, read by
    # DeviceReport on the console's thread; the maintainer, 2026-12-06:
    # "dim warning on startup if unavailable").  An audio thread that isn't
    # realtime (jackd --no-realtime, miniaudio's PulseAudio and ALSA
    # threads) leaves the render thread at normal priority, which isn't a
    # refusal and says nothing.  Realtime is asked with
    # SCHED_RESET_ON_FORK, so threads and processes the render thread starts
    # begin at normal priority.
    #
    # On macOS the render thread gets the user-interactive QoS class as
    # before (FastAudio.boost_thread_priority), not realtime.
    #
    # Off with AUDIO_RENDER_PRIORITY=0 (which wins) or DeviceOutput's
    # +render_priority: false+.
    module RenderPriority
      # The highest SCHED_FIFO priority a render thread asks for, whatever
      # the audio thread's: below the threaded interrupt handlers (SCHED_FIFO
      # 50 by default on Linux), so a long render can't delay an interrupt,
      # such as a USB sound card's.
      CAP = 40

      # The most a render thread stays below the audio thread; an audio
      # thread at a low priority gets half its priority as the margin (at
      # least 1): 88 -> 78 (then CAP), 20 -> 10, 9 -> 5, 2 -> 1, 1 -> none.
      MARGIN = 10

      # The nice value asked for where realtime is refused (as the latency
      # probe; PipeWire's own threads use -11).
      NICE = -10

      # Seconds a new render thread waits for the device's first callback
      # to tell the audio thread's scheduling (one period at most when the
      # device is running; the first buffers wait for the queue anyway).
      WAIT = 0.1

      # The environment variable that turns it off ('0').
      ENV_NAME = 'AUDIO_RENDER_PRIORITY'

      class << self
        # Schedules the calling thread (a Session's render thread writing
        # to +output+) as described above, records the summary on the
        # output (DeviceOutput#render_scheduling), and returns it, e.g.
        # "SCHED_FIFO 40, below the audio thread's SCHED_FIFO 88".
        def apply(output)
          rt = nil
          why = nil
          audio = nil
          if !linux?
            # (macOS: the QoS class, whatever the arguments)
          elsif !output.respond_to?(:audio_thread_scheduling)
            why = 'no sound card output'
          elsif !enabled?(output)
            why = "turned off (#{ENV_NAME}=0 or render_priority: false)"
          else
            audio = wait_for_audio(output)
            rt, why = choose(audio)
          end

          got = FastAudio.boost_thread_priority(rt || 0, rt ? NICE : 0)
          summary = summarize(got, rt, why, audio)
          # (refusal first: DeviceReport reads it once the summary is there)
          output.render_refused = refused(got, rt) if output.respond_to?(:render_refused=)
          output.render_scheduling = summary if output.respond_to?(:render_scheduling=)
          summary
        rescue StandardError => e
          # (never stops the render thread: it renders at whatever
          # priority it has)
          "normal priority: #{e.class}: #{e.message}"
        end

        # The SCHED_FIFO priority for a render thread below an audio thread
        # scheduled +audio+ ([policy, value] from
        # Playback#audio_thread_scheduling, or nil if unknown), as
        # [priority, nil], or [nil, reason] when the render thread stays at
        # normal priority.  +limit+ is RLIMIT_RTPRIO's soft limit (asking
        # within it needs no privileges; 0 still asks, for CAP_SYS_NICE).
        def choose(audio, limit: rtprio_limit)
          return [nil, "the audio thread's scheduling isn't known yet"] if audio.nil?

          return [nil, "the audio thread isn't realtime (#{describe(audio)})"] unless realtime?(audio)

          value = audio[1]
          margin = (value / 2).clamp(1, MARGIN)
          priority = [value - margin, CAP].min
          priority = [priority, limit].min if limit && limit >= 1
          return [nil, "no realtime priority below the audio thread's #{describe(audio)}"] if priority < 1

          [priority, nil]
        end

        # False if AUDIO_RENDER_PRIORITY=0, or +output+ was opened with
        # +render_priority: false+.
        def enabled?(output = nil)
          return false if ENV[ENV_NAME] == '0'
          return output.render_priority? if output.respond_to?(:render_priority?)
          true
        end

        # Plain words for a [policy, value] scheduling: "SCHED_FIFO 88",
        # "SCHED_OTHER, nice 0".
        def describe(sched)
          return 'unknown' if sched.nil?

          policy, value = sched
          name = policy.is_a?(Symbol) ? "SCHED_#{policy.to_s.upcase}" : "policy #{policy}"
          realtime?(sched) ? "#{name} #{value}" : "#{name}, nice #{value}"
        end

        # RLIMIT_RTPRIO's soft limit (the highest realtime priority this
        # process may ask for without CAP_SYS_NICE; `ulimit -r`), or nil
        # where Ruby doesn't know it.
        def rtprio_limit
          return nil unless defined?(Process::RLIMIT_RTPRIO)

          Process.getrlimit(Process::RLIMIT_RTPRIO)[0]
        rescue SystemCallError
          nil
        end

        private

        # What the thread got instead ("nice -10", "normal priority") when
        # realtime priority +rt+ was asked for and refused (+got+ from
        # FastAudio.boost_thread_priority), else nil.
        def refused(got, rt)
          return nil if rt.nil? || got.start_with?('SCHED_FIFO')

          how = got.split(' (', 2).first
          how == 'normal' ? 'normal priority' : how
        end

        def linux?
          RUBY_PLATFORM.include?('linux')
        end

        def realtime?(sched)
          sched && (sched[0] == :fifo || sched[0] == :rr)
        end

        # The audio thread's scheduling, waiting up to WAIT for the device's
        # first callback.
        def wait_for_audio(output)
          deadline = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC) + WAIT
          loop do
            audio = output.audio_thread_scheduling
            return audio if audio || ::Process.clock_gettime(::Process::CLOCK_MONOTONIC) >= deadline

            sleep 0.001
          end
        end

        # The line for `latency`: what the thread got (+got+, from
        # FastAudio.boost_thread_priority) and why.
        def summarize(got, rt, why, audio)
          if rt && got.start_with?('SCHED_FIFO')
            "#{got}, below the audio thread's #{describe(audio)}"
          elsif rt
            # (refused: "nice -10 (SCHED_FIFO 40: Operation not permitted)"
            # or "normal (...)")
            how, reasons = got.split(' (', 2)
            how = 'normal priority' if how == 'normal'
            reasons = reasons.to_s.delete_suffix(')')
            "#{how}: realtime not permitted (#{reasons}; the audio thread is #{describe(audio)})"
          elsif why
            "normal priority: #{why}"
          else
            got
          end
        end
      end
    end
  end
end
