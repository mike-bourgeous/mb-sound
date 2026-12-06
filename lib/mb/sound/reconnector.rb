module MB
  module Sound
    # Brings audio back after the audio server or the sound card goes away
    # (reconnect-1; the maintainer's pick of 2026-12-06, "Auto, keep
    # playing": restarting PipeWire stopped the console's Session with "The
    # audio device stopped", and only `latency` or `use_output` brought
    # sound back, in a new Session without the set).
    #
    # When a Session's render thread finds its output stopped (or the JACK
    # server dropped the shared client), the thread stops without an error
    # and the Session waits here with its set: tracks, scenes, knobs, arms,
    # and the timeline stay as they are, nothing renders, and the timeline
    # waits where sound stopped.  A background thread (never the render
    # thread) then tries to reopen everything that went away, with growing
    # pauses (FIRST_WAIT doubling to MAX_WAIT) for GIVE_UP seconds:
    #
    # - on JACK (jackd, or PipeWire's JACK), a new shared client with the
    #   same name (Jack.reopen), then the same ports for every output,
    #   input, and MIDI port that was on the old client (each object's
    #   #reopen: the same objects, so Sessions, live MIDI sources, wires, and
    #   MIDI out tracks keep working), with the output's period request,
    #   and then every connection those ports had, as the server announced
    #   them (Jack.remembered_connections: audio playback ports, MIDI ins
    #   such as jack-keyboard, MIDI outs to a synth, wires, armed inputs;
    #   connections whose other port isn't back yet are retried until
    #   GIVE_UP);
    # - on miniaudio's backends (CoreAudio, PulseAudio, ALSA), the same
    #   device again (by name or index, or the default device): a named
    #   device is waited for, and only a typed `reconnect` falls back to the
    #   default device (DeviceOutput#reopen), and moves back later.  A
    #   device that stops pulling without saying so counts as stopped after
    #   its stall timeout (FastAudio::Playback#stalled?).
    #
    # Then each waiting Session's render thread starts again, playing on
    # from the sample after the last one it rendered, faded in like a pause
    # (Session::PauseFade), or staying paused if it was.  The audio that was
    # queued for the sound card when it went away (the output's queue,
    # about 11-63 ms by profile) is lost.  One line says when audio goes
    # away and one when it is back; after GIVE_UP seconds one line says to
    # type `reconnect` (#reconnect, the same attempt run by hand).
    #
    # States (TRANSITIONS): :connected, :retrying (the background thread
    # tries), :gave_up (waiting for `reconnect`).
    module Reconnector
      # Seconds the background thread keeps trying after audio goes away.
      GIVE_UP = 60.0

      # The first pause before an attempt (seconds), doubled after each
      # failed attempt up to MAX_WAIT.
      FIRST_WAIT = 0.2
      MAX_WAIT = 2.0

      # [state, event] => the next state.  Events: :lost (something went
      # away), :back (an attempt reopened everything), :give_up (GIVE_UP
      # seconds passed while retrying).
      TRANSITIONS = {
        [:connected, :lost] => :retrying,
        [:retrying, :lost] => :retrying,
        [:gave_up, :lost] => :gave_up,
        [:connected, :back] => :connected,
        [:retrying, :back] => :connected,
        [:gave_up, :back] => :connected,
        [:retrying, :give_up] => :gave_up,
      }.freeze

      @mutex = Mutex.new
      @wake = ConditionVariable.new
      @attempt_lock = Mutex.new
      @devices = ObjectSpace::WeakMap.new
      @sessions = []
      @state = :connected
      @thread = nil
      @stopping = false
      @lost_at = nil
      @what = nil
      @snapshot = nil
      @pending = []
      @restored = 0
      @last_error = nil
      @jack_reopen = false

      class << self
        # :connected, :retrying, or :gave_up (see TRANSITIONS).
        attr_reader :state

        # The error of the last failed attempt, or nil.
        attr_reader :last_error

        # Connections ([our port, other port, ours is the output]) waiting
        # for their port to come back after a reconnect.
        def pending
          @mutex.synchronize { @pending.dup }
        end

        # Remembers +device+ (a DeviceOutput, DeviceInput, MIDI::Input, or
        # MIDI::Output, as it opens; DeviceOutput.track) for reopening,
        # weakly.
        def track(device)
          return device unless device.respond_to?(:reopen) && device.respond_to?(:reconnect_needed?)
          @mutex.synchronize { @devices[device] = true }
          device
        end

        # Forgets +device+ (it closed).
        def untrack(device)
          @mutex.synchronize { @devices.delete(device) }
          device
        end

        # The open devices remembered (see #track).
        def devices
          list = []
          @mutex.synchronize { @devices.each_key { |d| list << d } }
          list.reject { |d| d.respond_to?(:closed?) && d.closed? && !(d.respond_to?(:stopped?) && d.stopped?) }
        end

        # Called by +session+'s render thread when it stopped on +error+:
        # true (and +session+ waits for the reconnect) if its output or the
        # JACK server went away, false for any other error.
        def session_stopped(session, error)
          out = session.output
          gone = (out.respond_to?(:reconnect_needed?) && out.reconnect_needed?) || Jack.lost?
          return false unless gone

          @mutex.synchronize { @sessions << session unless @sessions.include?(session) }
          stopped(out, error)
          true
        end

        # True if +session+ waits for a reconnect (its render thread
        # doesn't start until then).
        def waiting?(session)
          return false if @sessions.empty?
          @mutex.synchronize { @sessions.include?(session) }
        end

        # Forgets +session+ (it closed while waiting).
        def forget(session)
          return if @sessions.empty?
          @mutex.synchronize { @sessions.delete(session) }
        end

        # Called when +device+ found itself gone (a read or write failed
        # because its device stopped or the JACK server went away): starts
        # the background reconnect once per outage, saying so in one line
        # (+line+ instead of the usual one).  Cheap while one is under way
        # (the render path calls it).
        def stopped(device, error = nil, line: nil)
          return nil unless @state == :connected

          @mutex.synchronize {
            return nil unless @state == :connected
            @state = TRANSITIONS.fetch([@state, :lost])
            @lost_at = clock
            @what = describe(device, error)
            @snapshot = nil
            @pending = []
            @last_error = nil
            start_worker
          }
          say line || "Audio: #{@what}; reconnecting in the background for up to a minute (`reconnect` tries now)"
          nil
        end

        # The console's `reconnect`: one attempt now, the same as the
        # background thread's.  Returns true if audio is back (or was never
        # gone), false if the server or device still doesn't answer.
        def reconnect
          if @state == :connected && @sessions.empty? && !Jack.lost? && devices.none?(&:reconnect_needed?)
            return switch_back
          end

          @mutex.synchronize { @lost_at = clock if @lost_at.nil? || @state == :connected }
          if attempt(fallback: true)
            back
            true
          else
            puts "Audio: still gone (#{@last_error&.message || 'no answer'}); `reconnect` tries again"
            false
          end
        end

        # Stops the background thread (ExitClose, specs).  Waiting Sessions
        # stay waiting.
        def close
          t = @mutex.synchronize {
            @stopping = true
            @wake.broadcast
            @thread
          }
          t&.join(2)
          nil
        end

        # For specs: stops the background thread and forgets every outage,
        # waiting Session, and connection (the remembered devices stay).
        def reset!
          close
          @mutex.synchronize {
            @state = :connected
            @sessions.clear
            @pending.clear
            @snapshot = nil
            @lost_at = nil
            @last_error = nil
            @jack_reopen = false
            @stopping = false
          }
          nil
        end

        private

        # The time (MB::U.clock_now; specs move it).
        def clock
          MB::U.clock_now
        end

        def say(text)
          warn text
        end

        # What went away, for the first line.
        def describe(device, error)
          if Jack.lost?
            Jack.pipewire? ? 'PipeWire went away' : 'the JACK server went away'
          elsif device.respond_to?(:device_name)
            how = device.respond_to?(:stalled?) && device.stalled? ? 'stopped responding' : 'stopped'
            "#{device.is_a?(DeviceInput) ? 'the input' : 'the output'} #{device.device_name.inspect} #{how}"
          else
            "the audio device stopped#{" (#{error.message})" if error}"
          end
        end

        # Starts the background thread (call with @mutex held).
        def start_worker
          return if @thread&.alive?

          ExitClose.register(self)
          @stopping = false
          @thread = Thread.new { work }
          @thread.name = 'MB::Sound::Reconnector'
        end

        # The background thread: attempts with growing pauses until audio is
        # back and every connection is restored, or GIVE_UP seconds passed.
        def work
          wait = FIRST_WAIT
          loop do
            break if pause(wait)

            if @state == :retrying
              back if attempt
            elsif @state == :connected
              retry_pending
            end
            break if @state == :connected && @mutex.synchronize { @pending.empty? }

            lost = @lost_at
            if lost && clock - lost >= GIVE_UP
              give_up
              break
            end
            wait = [wait * 2, MAX_WAIT].min
          end
        ensure
          @mutex.synchronize { @thread = nil if @thread.equal?(Thread.current) }
        end

        # Waits +seconds+ (or until #close); true if stopping.
        def pause(seconds)
          @mutex.synchronize {
            @wake.wait(@mutex, seconds) unless @stopping
            @stopping
          }
        end

        # Reopens what went away, restores connections, and starts the
        # waiting Sessions.  True on success; false (with #last_error) if
        # something couldn't open yet (what did open stays open).
        def attempt(fallback: false)
          @attempt_lock.synchronize do
            # (Jack.reopen closes the lost client first, so a failed open
            # leaves no lost client behind to tell the next attempt)
            @jack_reopen = true if Jack.lost?
            if @jack_reopen
              @snapshot ||= Jack.remembered_connections
              Jack.reopen
              @jack_reopen = false
            end
            devices.select(&:reconnect_needed?).sort_by { |d| order_of(d) }.each do |d|
              d.is_a?(DeviceOutput) ? d.reopen(fallback: fallback) : d.reopen
            end
            restore_connections
            true
          end
        rescue FastAudio::Error, IOError, ArgumentError, SystemCallError => e
          @last_error = e
          false
        end

        # Outputs first (JACK runs playbacks first in each cycle), then
        # inputs, MIDI inputs, and MIDI outputs.
        def order_of(device)
          case device
          when DeviceOutput then 0
          when DeviceInput then 1
          when MIDI::Input then 2
          else 3
          end
        end

        # Makes the JACK connections of the snapshot again, keeping those
        # whose other port isn't there yet in @pending.
        def restore_connections
          snap = @snapshot or return
          @snapshot = nil
          name = Jack.client_name or return
          ours = FastAudio.jack_ports("^#{Regexp.escape(name)}:", nil, 0).map { |n| n.split(':', 2).last }
          wanted = []
          snap.each do |port, other, output|
            if ours.include?(port)
              wanted << [port, other, output]
            else
              FastAudio.jack_forget(port) # (closed while the server was gone)
            end
          end
          @mutex.synchronize { @pending = wanted }
          retry_pending
          @restored = wanted.length - @mutex.synchronize { @pending.length }
        end

        # Tries the pending connections again.
        def retry_pending
          list = @mutex.synchronize { @pending.dup }
          return if list.empty?

          name = Jack.client_name or return
          done = list.select { |port, other, output|
            ours = "#{name}:#{port}"
            output ? FastAudio.jack_connect(ours, other) : FastAudio.jack_connect(other, ours)
          }
          @mutex.synchronize { @pending -= done }
          @restored += done.length if @state == :connected
        end

        # Audio is back: starts the waiting Sessions and says so.
        def back
          sessions = @mutex.synchronize {
            @state = TRANSITIONS.fetch([@state, :back])
            s = @sessions.dup
            @sessions.clear
            s
          }
          sessions.each { |s| s.restart_after_reconnect unless s.closed? }

          after = @lost_at ? " after #{(clock - @lost_at).round(1)} s" : ''
          detail = []
          if Jack.open?
            n = FastAudio.jack_ports("^#{Regexp.escape(Jack.client_name)}:", nil, 0).length
            detail << "JACK client #{Jack.client_name}, #{n} port#{'s' unless n == 1}"
            detail << "#{@restored} connection#{'s' unless @restored == 1} restored"
            waiting = @mutex.synchronize { @pending.length }
            detail << "#{waiting} waiting for their ports" if waiting > 0
          end
          say "Audio is back#{after}#{" (#{detail.join(', ')})" unless detail.empty?}#{fallback_note}"
        end

        # "; the named device ... is still gone; using the default device"
        # for outputs on their fallback (see DeviceOutput#reopen), or ''.
        def fallback_note
          names = devices.select { |d| d.is_a?(DeviceOutput) && d.fallback? }.map { |d| d.named_device.to_s.inspect }
          return '' if names.empty?
          "; the named device #{names.join(', ')} #{names.length == 1 ? 'is' : 'are'} still gone; using the default device"
        end

        # The console's `reconnect` with nothing gone: outputs that fell back
        # to the default device go back to their named device if it is
        # there again (stopped and reopened like a device that went away,
        # with the usual lines), else it says so.  Never by itself while
        # playing: only when typed.
        def switch_back
          outputs = devices.select { |d| d.is_a?(DeviceOutput) && d.fallback? }
          if outputs.empty?
            puts 'Audio is connected; nothing to reconnect'
            return true
          end

          ready, gone = outputs.partition(&:named_device_present?)
          unless gone.empty?
            names = gone.map { |d| d.named_device.to_s.inspect }.join(', ')
            puts "Audio is connected (the named device #{names} #{gone.length == 1 ? 'is' : 'are'} still gone; using the default device)"
          end
          ready.each do |d|
            d.stop_device
            stopped(d, line: "Audio: switching back to the named device #{d.named_device.to_s.inspect}")
          end
          true
        end

        # GIVE_UP seconds passed: says what is still missing.
        def give_up
          gave = @mutex.synchronize {
            next false unless @state == :retrying
            @state = TRANSITIONS.fetch([@state, :give_up])
            true
          }
          if gave
            say "Audio: still gone after #{GIVE_UP.round} s (#{@last_error&.message || 'no answer'}); `reconnect` tries again"
          else
            list = @mutex.synchronize { p = @pending.dup; @pending.clear; p }
            unless list.empty?
              name = Jack.client_name
              text = list.map { |port, other, output| output ? "#{name}:#{port} -> #{other}" : "#{name}:#{port} <- #{other}" }
              say "Audio: #{list.length} connection#{'s' unless list.length == 1} not restored (the port did not come back): #{text.join(', ')}"
              list.each { |port, other, _| FastAudio.jack_forget(port, other) }
            end
          end
        end
      end
    end
  end
end
