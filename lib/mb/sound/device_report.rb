module MB
  module Sound
    # What the sound card gives the live console (console-offers-1,
    # 2026-11-21; the PipeWire quantum study's option A, "say what it
    # gets"): one line when a DeviceOutput opens (also after `latency` and
    # `use_output` change it), the pull size (frames the sound server or
    # card takes per callback) once it is known, a one-time warning when
    # the pull is larger than mb-sound's buffer, and a line when the JACK
    # server's period changes.  JACK through PipeWire locks the period
    # ("quantum") at whatever it was when the client joined, often 1024, so
    # 512-frame writes were pulled in 1024-frame blocks: the screens got new
    # audio half as often and the sound came later, and nothing said so.
    #
    # Only in the live console: bin/sound.rb calls .poll after each line it
    # runs (and once at startup), on its own thread, and a poll looks at
    # the default Session's output (a new one is a new open: the first
    # play, `latency :low`, `use_output`).  Nothing here runs on the render
    # or device threads, nothing blocks, and DeviceOutput knows nothing of
    # it (the audio I/O layer stays free of the console).  The JACK pull is
    # known at open (the server's buffer size); other backends' is the
    # largest callback so far, read once a second of audio has played.
    # Outputs used outside the default Session (an explicit
    # MB::Sound.output) aren't reported; `latency` reports the default's.
    #
    #     Audio out: jack client "sound" (PipeWire's JACK) at 48000 Hz, buffer 512 frames (latency :default), pulls 1024 frames
    #
    # `latency` with no argument prints .report (the same, the queue, and
    # the underruns so far).
    module DeviceReport
      # Seconds of audio played before a measured (non-JACK) pull counts.
      PULL_AFTER = 1.0

      # What .poll follows: the output it reported and the pull it last
      # reported (nil until known).
      State = Struct.new(:output, :pull)

      @state = nil
      @warned = false

      class << self
        # Prints what changed since the last call (the console's thread,
        # after each line) about +session+'s output (default: the default
        # Session's, if it has opened one; nothing is opened here): a new
        # output's open line, a pull measured later, a JACK period change;
        # warns once when a pull is larger than the buffer.  Returns nil.
        def poll(session = Session.existing)
          out = session&.output_open? ? session.output : nil
          return nil unless out.is_a?(DeviceOutput) && !out.closed?

          st = @state
          unless st&.output.equal?(out)
            p = pull(out)
            @state = State.new(out, p)
            Internal.console_puts(open_line(out, p))
            check(out, p)
            return nil
          end

          p = pull(st.output)
          return nil if p.nil? || p == st.pull

          was = st.pull
          st.pull = p
          Internal.console_puts(was ? "Audio out: #{server(st.output)} now pulls #{p} frames at a time (was #{was})" : "Audio out: #{server(st.output)} pulls #{p} frames at a time")
          check(st.output, p)
          nil
        end

        # Frames the sound server or card takes at a time from +out+: a
        # JACK output's server buffer size, else the largest callback so
        # far once PULL_AFTER seconds have played (nil before, and for
        # outputs that aren't a DeviceOutput).
        def pull(out)
          return nil unless out.is_a?(DeviceOutput) && !out.closed?

          if out.backend == :jack
            n = Jack.info&.dig(:buffer_size).to_i
            n > 0 ? n : nil
          else
            s = out.stats
            s[:frames_played] >= out.device_rate * PULL_AFTER && s[:max_callback] > 0 ? s[:max_callback] : nil
          end
        end

        # mb-sound's buffer in the card's frames (the Session's block, at
        # the card's rate when it resamples).
        def buffer_frames(out)
          (out.buffer_size * out.device_rate / out.sample_rate).round
        end

        # The open line: backend, device, rate, buffer, profile, period,
        # and the pull when known (+pull+, else how it will be known).
        def open_line(out, pull = pull(out))
          rate = out.resampling? ? "#{out.sample_rate.round} Hz resampled to #{out.device_rate.round} Hz" : "#{out.device_rate.round} Hz"
          name = out.backend == :jack ? "client #{out.device_name.inspect}" : out.device_name.inspect
          period = out.backend == :jack ? '' : ", period #{out.period}"
          tail = pull ? ", pulls #{pull} frames" : ", pull size known after a second of sound (`latency` shows it)"
          asked = out.respond_to?(:asked_period) ? out.asked_period : nil
          tail += " (asked #{server(out)} for #{asked})" if asked
          "Audio out: #{out.backend} #{name}#{pipewire_jack?(out) ? " (PipeWire's JACK)" : ''} at #{rate}, buffer #{out.buffer_size} frames (latency #{out.profile.inspect})#{period}#{tail}"
        end

        # What `latency` prints before the output opens (it opens nothing):
        # when it will open and with which profile.
        def unopened
          env = ENV['AUDIO_PROFILE'].to_s.delete_prefix(':')
          how = if !env.empty? then "latency :#{env} (AUDIO_PROFILE)"
                elsif Internal.detect_output == :device then 'latency :default, or :low if live MIDI opens first'
                else "no sound card (OUTPUT_TYPE=#{Internal.detect_output})"
                end
          "Audio out: not open yet (it opens when something plays: #{how})"
        end

        # What `latency` prints for +out+ (lines): the open line, the queue
        # and latency, the underruns (xruns) so far; #unopened for nil.
        def report(out)
          return unopened if out.nil?
          return "Audio out: #{out.class.name.split('::').last} at #{out.sample_rate.round} Hz, buffer #{out.buffer_size} frames (no sound card#{Internal.detect_output == :null ? ', OUTPUT_TYPE=null' : ''})" unless out.is_a?(DeviceOutput)
          return "Audio out: #{out.inspect}" if out.closed?

          s = out.stats
          st = out.adapt_state
          ms = ->(frames) { (frames * 1000.0 / out.device_rate).round }
          queue = "Queue: #{ms.(st[:base_queue])} ms"
          now = st[:queue_limit] == st[:base_queue] ? '' : ", now #{ms.(st[:queue_limit])} ms"
          queue +=
            if !st[:adaptive]
              ' (fixed)'
            elsif st[:rule] == :hold
              " (held: it rises only for #{st[:dropouts]} dropouts within #{st[:within].round} s or a render over 100 %, " \
                "up to #{ms.(st[:ceiling])} ms#{now}#{st[:mode] == :capped ? ', at its ceiling' : ''})"
            else
              " (adaptive#{now}, up to #{ms.(out.max_queue)} ms#{now.empty? ? '' : ", lowering after #{st[:shrink_wait].round} s without dropouts"})"
            end
          queue += "; latency now #{(out.latency * 1000).round} ms (the queue plus the card's buffer)"
          xruns = "Underruns (xruns): #{s[:underruns]} so far"
          xruns += ", #{s[:concealed_gaps]} concealed (#{ms.(s[:concealed])} ms)" if s[:concealed_gaps].to_i > 0
          if out.backend == :jack && (j = Jack.info)
            xruns += "; JACK skipped #{j[:skipped_cycles]} cycle#{'s' unless j[:skipped_cycles] == 1}"
          end
          p = pull(out)
          lines = [open_line(out, p), queue, xruns]
          lines << "Pull: #{pull_advice(out, p)}" if p && p > buffer_frames(out)
          lines.join("\n")
        end

        # True if +out+ is a JACK output through PipeWire's libjack (see
        # Jack.pipewire?).
        def pipewire_jack?(out)
          out.respond_to?(:backend) && out.backend == :jack && Jack.pipewire?
        end

        # The path of the libjack the process loaded, or nil (Jack.library).
        def jack_library
          Jack.library
        end

        # Plain words for what pulls: "PipeWire", "the JACK server", or
        # "the sound card".
        def server(out)
          return 'PipeWire' if pipewire_jack?(out)
          out.backend == :jack ? 'the JACK server' : 'the sound card'
        end

        # What to do when +out+ is pulled in blocks of +pull+ frames,
        # larger than its buffer.
        def pull_advice(out, pull)
          b = buffer_frames(out)
          rate = out.device_rate.round
          times = pull % b == 0 ? (pull / b == 2 ? 'twice' : "#{pull / b} times") : format('%.1f times', pull.fdiv(b))
          often = pull == 2 * b ? 'half as often' : 'less often'
          what = "#{server(out)} pulls #{pull} frames at a time, #{times} mb-sound's #{b}-frame buffer, " \
                 "so the screens get new audio #{often} and sound comes later"
          limited = limit_advice(out, pull)
          return limited if limited

          fix =
            if pipewire_jack?(out)
              "#{out.respond_to?(:ask_period?) && !out.ask_period? ? "only :low asks PipeWire for its buffer as the period; AUDIO_ASK_PERIOD=1 bin/sound.rb makes every latency profile ask (#{out.profile.inspect} too), " : ''}" \
                "PipeWire keeps the period (quantum) it had when mb-sound joined: start with PIPEWIRE_QUANTUM=#{b}/#{rate} bin/sound.rb, " \
                "or set it for everything with `pw-metadata -n settings 0 clock.force-quantum #{b}` (0 undoes it)"
            elsif out.backend == :jack
              "set the JACK server's period (buffer size) to #{b} frames (jackd -p #{b}, or your JACK control app)"
            else
              "set the sound server's period (buffer size) to #{b} frames"
            end
          "#{what}; #{fix}"
        end

        # Warns once per process when +pull+ is larger than +out+'s buffer.
        def check(out, pull)
          return if @warned || pull.nil? || pull <= buffer_frames(out)

          @warned = true
          warn "Audio out: #{pull_advice(out, pull)}"
        end

        # What limits the period when the server pulls more than mb-sound
        # asked for (see Jack.ask_period), or nil.
        def limit_advice(out, pull)
          asked = out.respond_to?(:asked_period) ? out.asked_period : nil
          return nil unless asked && pull && pull > asked

          "#{server(out)} still pulls #{pull} frames after mb-sound asked for #{asked}: a forced quantum outranks the request " \
            "(`pw-metadata -n settings` shows a global clock.force-quantum; `pw-top` shows each client's QUANT), " \
            "or the device's own limits (clock.min-quantum, clock.quantum-floor)"
        end

        # Forgets what was reported (specs).
        def reset!
          @state = nil
          @warned = false
        end
      end
    end
  end
end
