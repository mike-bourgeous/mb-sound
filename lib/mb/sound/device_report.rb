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

      # Where an inherited PIPEWIRE_QUANTUM usually comes from.
      ENV_SOURCE = "often exported for every program from /etc/profile.d, e.g. by Ubuntu Studio's audio configuration; `help :files`"

      # Seconds the console's thread waits, after a line opened the
      # output, for the new render thread to say how it is scheduled
      # (RenderPriority.apply: usually under a millisecond, at most
      # RenderPriority::WAIT), so the line below comes with the open line.
      RENDER_WAIT = 0.25

      @state = nil
      @warned = false
      @render_noted = false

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
            (o = unconnected_line(out)) && Internal.console_puts(o)
            (o = override_line(out)) && Internal.console_puts(o)
            (o = smaller_line(out, p)) && Internal.console_puts(o)
            check(out, p)
            render_note(out, session, wait: true)
            return nil
          end

          render_note(out, session)
          p = pull(st.output)
          return nil if p.nil? || p == st.pull

          was = st.pull
          st.pull = p
          Internal.console_puts(was ? "Audio out: #{server(st.output)} now pulls #{p} frames at a time (was #{was})" : "Audio out: #{server(st.output)} pulls #{p} frames at a time")
          # (the smaller-is-fine line only at open and in `latency`, not on
          # a change while playing: the maintainer, 2026-12-06, "Open and
          # latency only"; a change says only its plain line)
          check(st.output, p)
          nil
        end

        # Prints, once per process and only live, one dim line when the
        # render thread writing to +out+ asked for realtime and was refused
        # (DeviceOutput#render_refused; the maintainer, 2026-12-06: "dim
        # warning on startup if unavailable"): what it got and where help
        # says how to allow it.  The priority is known only once a render
        # thread has started on an open output, so the console says it with
        # the first open line where it happens (+wait+: for up to
        # RENDER_WAIT while +session+'s render thread runs), or after a
        # later line.  Nothing when realtime is off on purpose or the audio
        # thread isn't realtime (RenderPriority records no refusal then).
        # Returns the line, or nil.
        def render_note(out, session = nil, wait: false)
          return nil if @render_noted || !MB::Sound.live?

          if wait && out.render_scheduling.nil? && session.respond_to?(:running?) && session.running?
            deadline = MB::U.clock_now + RENDER_WAIT
            sleep 0.002 until out.render_scheduling || MB::U.clock_now >= deadline
          end
          how = out.render_scheduling && out.render_refused
          return nil unless how

          @render_noted = true
          line = refused_line(how)
          Internal.console_puts("\e[2m#{line}\e[0m")
          line
        end

        # The words of #render_note's line for a render thread that got
        # +how+ ("nice -10", "normal priority"; "QoS user-interactive" on
        # macOS, where the kernel refused the time-constraint policy)
        # instead of realtime.
        def refused_line(how, limit = RenderPriority.rtprio_limit)
          if how.start_with?('QoS')
            # (macOS: no limit to raise; the reason is in `latency`)
            return "Render thread: #{how} instead of realtime (the time-constraint policy was refused); " \
              '`latency` says why'
          end

          why = limit ? "not permitted: ulimit -r is #{limit}" : 'not permitted'
          "Render thread: #{how} instead of realtime (#{why}); help :files, \"A realtime render thread\", " \
            'says how to allow it (the audio group and an rtprio limit)'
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

        # Where a JACK output's ports are connected, for `latency`
        # (reconnect-3: an output connected to nothing plays into the void,
        # and nothing said so): "Ports: out_1 -> Card:playback_FL, ...", or
        # #unconnected_line's words; nil for other backends.
        def ports_line(out)
          return nil unless out.respond_to?(:route_state) && out.route_state

          links = out.jack_links
          return "Ports: #{unconnected_words(out)}" if links.empty?
          "Ports: #{links.map { |ours, other| "#{ours.split(':', 2).last} -> #{other}" }.join(', ')}"
        end

        # "Audio out: not connected to any port ..." for a JACK output whose
        # ports are connected to nothing (printed under the open line), or
        # nil.
        def unconnected_line(out)
          return nil unless out.respond_to?(:route_state) && out.route_state && out.unconnected?
          "Audio out: #{unconnected_words(out)}"
        end

        # Why a JACK output is connected to nothing, and what connects it.
        def unconnected_words(out)
          case out.route_state
          when :none then 'not connected to any port (device none: connect it with qpwgraph or a patchbay)'
          when :waiting then "not connected to any port (it is connected when #{out.named_device ? "ports matching #{out.named_device.to_s.inspect}" : 'playback ports'} appear; `reconnect` tries now)"
          else 'not connected to any port (`reconnect` connects it to the playback ports)'
          end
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
          lines = [open_line(out, p), ports_line(out), override_line(out), queue, xruns, render_line(out)].compact
          if p && p > buffer_frames(out)
            lines << "Pull: #{pull_advice(out, p)}"
          elsif (small = smaller_line(out, p))
            lines << "Pull: #{small.delete_prefix('Audio out: ')}"
          end
          lines.join("\n")
        end

        # How the render thread writing to +out+ is scheduled
        # (RenderPriority): "Render thread: SCHED_FIFO 40, below the audio
        # thread's SCHED_FIFO 88", or nil before one has started.
        def render_line(out)
          got = out.respond_to?(:render_scheduling) && out.render_scheduling
          got ? "Render thread: #{got}" : nil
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
        # larger than its buffer.  Under PipeWire's JACK this reads what
        # forces the quantum (the environment, then PipeWire.forces: a
        # global clock.force-quantum, other clients' node.force-quantum).
        def pull_advice(out, pull)
          b = buffer_frames(out)
          times = pull % b == 0 ? (pull / b == 2 ? 'twice' : "#{pull / b} times") : format('%.1f times', pull.fdiv(b))
          often = pull == 2 * b ? 'half as often' : 'less often'
          what = "#{server(out)} pulls #{pull} frames at a time, #{times} mb-sound's #{b}-frame buffer, " \
                 "so the screens get new audio #{often} and sound comes later"

          fix =
            if pipewire_jack?(out)
              pipewire_advice(out, pull)
            elsif out.backend == :jack
              "set the JACK server's period (buffer size) to #{b} frames (jackd -p #{b}, or your JACK control app)"
            else
              "set the sound server's period (buffer size) to #{b} frames"
            end
          "#{what}; #{fix}"
        end

        # The line printed when mb-sound asked PipeWire over an inherited
        # PIPEWIRE_QUANTUM or PIPEWIRE_LATENCY that names more frames (see
        # Jack::USER_PERIOD_POLICY), or nil.
        def override_line(out)
          asked = out.respond_to?(:asked_period) ? out.asked_period : nil
          name, value, q = Jack.user_period
          return nil unless asked && name && q && q > asked

          "Audio out: this process has #{name}=#{value} (#{q} frames; #{ENV_SOURCE}); " \
            "latency #{out.profile.inspect} overrode it, asking PipeWire for #{asked}"
        end
        # A line for a PipeWire pull smaller than what +out+ asked for (or
        # its buffer, when it asked nothing; Jack.ask_period never asks
        # when the period is already that small or smaller), naming what
        # keeps it small (PipeWire.forces), or nil.  Smaller is fine: the
        # sound comes sooner, and the writes still fit.
        def smaller_line(out, pull)
          return nil unless pull && pipewire_jack?(out)
          asked = out.respond_to?(:asked_period) ? out.asked_period : nil
          want = asked || buffer_frames(out)
          return nil unless pull < want

          than = asked ? "the #{asked} mb-sound asked for" : "latency #{out.profile.inspect}'s #{want}"
          "Audio out: #{server(out)} pulls #{pull} frames: #{smaller_reason(want)} keeps it smaller than #{than}, which is fine"
        end

        # What keeps PipeWire's quantum under +want+ frames: the global
        # force, other running programs' forces, else general words.
        def smaller_reason(want)
          if (pw = PipeWire.forces)
            g = pw[:settings]['clock.force-quantum'].to_i
            return "PipeWire's settings (clock.force-quantum #{g})" if g > 0 && g < want

            nodes = pw[:nodes].select { |n| n.force < want }
            running = nodes.select { |n| n.state.nil? || n.state == 'running' }
            nodes = running unless running.empty?
            unless nodes.empty?
              list = nodes.map { |n| "#{n.name}, node.force-quantum #{n.force}" }
              return nodes.length == 1 ? "another program (#{list.first})" : "other programs (#{list.join('; ')})"
            end
          end
          "another program's request or PipeWire's own quantum"
        end

        # Warns once per process when +pull+ is larger than +out+'s buffer.
        def check(out, pull)
          return if @warned || pull.nil? || pull <= buffer_frames(out)

          @warned = true
          warn "Audio out: #{pull_advice(out, pull)}"
        end

        # Why PipeWire pulls +pull+ frames from +out+, more than it wants
        # (what it asked for, else its buffer), and what to do, in order:
        # this process's environment, PipeWire's global force, other
        # clients' forces (read with PipeWire.forces only now), else the
        # general hints.
        def pipewire_advice(out, pull)
          b = buffer_frames(out)
          asked = out.respond_to?(:asked_period) ? out.asked_period : nil
          want = asked || b
          reasons = []

          env_set = false
          if (props = ENV['PIPEWIRE_PROPS'].to_s[/node\.(?:latency|force-quantum)\s*=\s*[^\s,}]+/])
            env_set = true
            reasons << "this process's PIPEWIRE_PROPS sets #{props}, so mb-sound asks PipeWire nothing"
          end
          name, value, q = Jack.user_period
          if name && !(asked && q && q > asked)
            env_set = true
            reasons << env_reason(out, name, value, q, want)
          end

          pw = PipeWire.forces
          if pw
            set = pw[:settings]
            g = set['clock.force-quantum'].to_i
            if g > want
              global = "PipeWire's settings force #{g} frames for every client (the global clock.force-quantum, which outranks " \
                       "each client's own force, mb-sound's request too): `pw-metadata -n settings 0 clock.force-quantum 0` clears it"
              if (svc = PipeWire.force_service)
                unit, who = svc
                global += " until #{unit} sets it again (#{who}: at every PipeWire start, from its audio configuration's buffer size; " \
                          "set the size there, or `systemctl --user mask #{unit}` to keep it off)"
              end
              reasons << global
            end
            nodes = pw[:nodes].select { |n| n.force > want }
            unless nodes.empty?
              list = nodes.map { |n| node_words(n) }.join(', ')
              reasons << "other programs force a quantum (node.force-quantum; the last one started wins while it runs): #{list}; " \
                         'start them with `env -u PIPEWIRE_QUANTUM <program>`, or `pw-jack -p 256 <program>` (`help :files`)'
            end
            min = set['clock.min-quantum'].to_i
            reasons << "PipeWire's clock.min-quantum is #{min}" if min > want
          end

          return reasons.join('; ') unless reasons.empty? || (!env_set && pw.nil? && asked)

          hints = []
          if asked
            hints << "#{server(out)} still pulls #{pull} frames after mb-sound asked for #{asked}: a forced quantum outranks the request " \
                     "(`pw-metadata -n settings` shows a global clock.force-quantum; `pw-top -bn2` shows each client's QUANT in its second block), " \
                     'or the device\'s own limits (clock.min-quantum, clock.quantum-floor)'
          elsif !env_set
            # (no PIPEWIRE_QUANTUM hint: exported, it forces every later
            # client's quantum, the trap of pw-quantum-1)
            hints <<
              if out.respond_to?(:ask_period?) && !out.ask_period?
                "this output doesn't ask PipeWire for its buffer (AUDIO_ASK_PERIOD=0 or ask_period: false), so PipeWire runs its own quantum"
              else
                "mb-sound's request for #{b} frames didn't reach PipeWire"
              end
            hints << "PipeWire's settings and other programs force nothing larger (`pw-top -bn2` shows each client's QUANT in its second block)" if pw && reasons.empty?
          end
          (reasons + hints).join('; ')
        end

        # Why this process's +name+=+value+ (+q+ frames, nil if unreadable)
        # leaves PipeWire's quantum where it is.
        def env_reason(out, name, value, q, want)
          setting = "this process has #{name}=#{value} (#{ENV_SOURCE})"
          if q.nil?
            "#{setting}, so mb-sound asks PipeWire nothing"
          elsif q > want
            fix = name == 'PIPEWIRE_QUANTUM' ? "it forces #{q} frames" : "it asks for #{q} frames"
            why = out.respond_to?(:ask_period?) && !out.ask_period? ? "this output doesn't ask PipeWire over it (AUDIO_ASK_PERIOD=0 or ask_period: false)" : "mb-sound's request over it didn't reach PipeWire"
            "#{setting}: #{fix}, and #{why}; start without it: `env -u #{name} bin/sound.rb`"
          elsif name == 'PIPEWIRE_LATENCY'
            "#{setting}: it only asks for #{q} frames (node.latency), which PipeWire ignores while another JACK program locks the quantum"
          else
            "#{setting}: it asks for #{q} frames, so mb-sound leaves it alone, and something else forces more"
          end
        end

        # A forcing node in words: "jack-keyboard 1024 (pid 4242, its
        # PIPEWIRE_QUANTUM=1024/48000)".
        def node_words(n)
          more = []
          more << "pid #{n.pid}" if n.pid
          if (v = PipeWire.environ(n.pid, 'PIPEWIRE_QUANTUM'))
            more << "its PIPEWIRE_QUANTUM=#{v}"
          end
          more << n.state if n.state && n.state != 'running'
          "#{n.name} #{n.force}#{more.empty? ? '' : " (#{more.join(', ')})"}"
        end

        # Forgets what was reported (specs).
        def reset!
          @state = nil
          @warned = false
          @render_noted = false
        end
      end
    end
  end
end
