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
    # type `reconnect` (#reconnect, the same attempt run by hand).  A script
    # has no prompt to type it at (.prompt=, set by bin/sound.rb): it keeps
    # trying, MAX_WAIT apart, with a line every STILL_TRYING_EVERY seconds,
    # until audio is back or Ctrl-C, and what waits for its song's end
    # (MB::Sound.wait, PlaybackEnd) waits through the outage
    # (Session#playing_on?; reconnect-scripts-1).
    #
    # Under JACK the server coming back is not yet the sound coming back
    # (reconnect-3: after `systemctl --user restart pipewire wireplumber`
    # the session manager sets the sound card up again seconds later,
    # perhaps under other port names): an output that was connected when
    # the server went away and is connected to nothing waits for ports
    # (:waiting_ports, "the server is back; waiting for the sound card's
    # ports"), its Session waiting with it, until its old ports come back
    # or its rule connects it to others (DeviceOutput::JackRoutes), then
    # "Audio is back".  The same thread watches JACK outputs for as long as
    # they are open, woken by the server's announcements
    # (FastAudio.jack_wait_graph): a card unplugged and plugged back in, or
    # one that takes longer than GIVE_UP, is connected when its ports
    # appear.
    #
    # States (TRANSITIONS): :connected, :retrying (the background thread
    # tries), :waiting_ports (the server is back, an output waits for its
    # ports), :gave_up (waiting for `reconnect`).
    module Reconnector
      # Seconds the background thread keeps trying after audio goes away.
      GIVE_UP = 60.0

      # The first pause before an attempt (seconds), doubled after each
      # failed attempt up to MAX_WAIT.
      FIRST_WAIT = 0.2
      MAX_WAIT = 2.0

      # Seconds the watch waits for the server's announcements to settle
      # (a card's ports register one at a time) before it looks.
      SETTLE = 0.15

      # Seconds the watch waits between looks when nothing changes and
      # nothing waits (it wakes at every announcement).
      WATCH_WAIT = 30.0

      # Seconds between the lines a script (no console prompt to type
      # `reconnect` at; see #prompt?) prints while it keeps trying past
      # GIVE_UP (reconnect-scripts-1; the maintainer's pick, 2026-12-12:
      # "keep waiting and retrying" until audio returns or Ctrl-C).
      STILL_TRYING_EVERY = 60.0

      # Seconds the line "Audio out: the ports it played into went away"
      # waits before it is said; it is dropped if the server goes away
      # meanwhile (reconnect-notice-order-1).  A server stopping gracefully
      # (`systemctl restart pipewire wireplumber` stops the session manager
      # first) takes the sound card's ports a moment before it goes itself,
      # and the watch, which can't tell that from a card unplugged (JACK
      # gives no reason), said the ports went away before "PipeWire went
      # away".  The output's state moves at once (it waits for ports): only
      # the line waits, the mirror image of
      # DeviceOutput::JackRoutes::TEARDOWN_WINDOW, which counts the
      # connections lost with a server that goes away soon after.
      #
      # How long: on the maintainer's Linux desktop (2026-12-12, three
      # `systemctl --user restart` runs, systemd's journal times, not the
      # client's callbacks) the session manager disconnected from PipeWire
      # (about when the card's ports go) 24.4, 5.3, and 7.7 ms before
      # PipeWire had stopped.  The watch looks SETTLE (0.15 s) after the
      # last announcement, and the server going away within that settle
      # already keeps the look from happening, so the hold is margin on top
      # of it for a slower or loaded machine: the line is said about
      # SETTLE + GONE_HOLD (0.35 s) after a card's ports go, and a server
      # that goes up to that long after its card's ports is the only line.
      GONE_HOLD = 0.2

      # [state, event] => the next state.  Events: :lost (something went
      # away), :server_back (an attempt reopened the client, but an output
      # waits for its ports), :back (everything is back), :give_up (GIVE_UP
      # seconds passed while retrying or waiting).
      TRANSITIONS = {
        [:connected, :lost] => :retrying,
        [:retrying, :lost] => :retrying,
        [:waiting_ports, :lost] => :retrying,
        [:gave_up, :lost] => :gave_up,
        [:retrying, :server_back] => :waiting_ports,
        [:waiting_ports, :server_back] => :waiting_ports,
        [:gave_up, :server_back] => :waiting_ports,
        [:connected, :back] => :connected,
        [:retrying, :back] => :connected,
        [:waiting_ports, :back] => :connected,
        [:gave_up, :back] => :connected,
        [:retrying, :give_up] => :gave_up,
        [:waiting_ports, :give_up] => :waiting_ports,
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
      @marked = false
      @said_waiting = false
      @look_now = false
      @noted_at = nil # (the last STILL_TRYING_EVERY line)
      @prompt = false # (see .prompt=)
      @resuming = [] # (Sessions whose render threads start again: see #reconnecting?)
      @held = [] # ([[output, note, when to say it, Jack.generation]], see GONE_HOLD)

      class << self
        # :connected, :retrying, or :gave_up (see TRANSITIONS).
        attr_reader :state

        # The error of the last failed attempt, or nil.
        attr_reader :last_error

        # True in the console (bin/sound.rb), which has a prompt to type
        # `reconnect` at: the lines name it, and the attempts stop after
        # GIVE_UP.  False (scripts): they go on until audio is back or
        # Ctrl-C (reconnect-scripts-1).
        attr_writer :prompt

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
          @mutex.synchronize {
            @devices[device] = true
            if routed?(device) # (the watch: see #work)
              @look_now = true
              start_worker
              wake
            end
          }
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

        # True if +session+ waits for a reconnect or is starting its render
        # thread again after one (Session#reconnecting?): no moment between
        # the two where a waiter sees neither (Session#playing_on?).
        def reconnecting?(session)
          return false if @sessions.empty? && @resuming.empty?
          @mutex.synchronize { @sessions.include?(session) || @resuming.include?(session) }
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
          return nil unless @state == :connected || @state == :waiting_ports

          @mutex.synchronize {
            return nil unless @state == :connected || @state == :waiting_ports
            again = @state == :waiting_ports # (keeps what still waits)
            @state = TRANSITIONS.fetch([@state, :lost])
            @lost_at = clock unless again
            @what = describe(device, error)
            @snapshot = again ? @pending.dup : nil
            @pending = []
            @restored = 0 unless again
            @marked = false
            @said_waiting = false
            @last_error = nil
            @held.clear # (the ports went with the server: see GONE_HOLD)
            @noted_at = nil unless again
            start_worker
            wake
          }
          say line || (prompt? ? "Audio: #{@what}; reconnecting in the background for up to a minute (`reconnect` tries now)" : "Audio: #{@what}; reconnecting in the background until it is back (Ctrl-C stops)")
          nil
        end

        # The console's `reconnect`: one attempt now, the same as the
        # background thread's.  Returns true if audio is back (or was never
        # gone), false if the server or device still doesn't answer.
        #
        # Under JACK, outputs that play into nothing (the ports they were
        # connected to did not come back, or nothing was there) are
        # connected by their rule now (DeviceOutput::JackRoutes#connect_by_rule;
        # an output asked for by name whose ports are gone, to the physical
        # playback ports), saying so.
        def reconnect
          if @state == :connected && @sessions.empty? && !Jack.lost? && devices.none?(&:reconnect_needed?)
            return connect_unconnected || switch_back
          end

          if @state == :waiting_ports
            return @attempt_lock.synchronize { connect_waiting(typed: true) }
          end

          @mutex.synchronize { @lost_at = clock if @lost_at.nil? || @state == :connected }
          if attempt(fallback: true)
            @attempt_lock.synchronize { server_back(typed: true) }
            # (and wakes it: it may be pausing between attempts, and now
            # watches for the card's ports; it slept out its pause, up to
            # MAX_WAIT, before connecting ports that appeared meanwhile)
            @mutex.synchronize { start_worker; wake } if @state == :waiting_ports
            @state == :connected
          else
            puts "Audio: still gone (#{@last_error&.message || 'no answer'}); #{prompt? ? '`reconnect` tries again' : 'still trying (Ctrl-C stops)'}"
            false
          end
        end

        # Stops the background thread (ExitClose, specs).  Waiting Sessions
        # stay waiting.
        def close
          t = @mutex.synchronize {
            @stopping = true
            wake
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
            @marked = false
            @said_waiting = false
            @held.clear
            @noted_at = nil
            @resuming = []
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

        # Wakes the background thread, whether it pauses (#pause) or
        # watches (FastAudio.jack_wait_graph).  Call with @mutex held.
        def wake
          @wake.broadcast
          FastAudio.jack_wake_graph
        end

        # True if +device+ is a JACK output whose connections the watch
        # follows (DeviceOutput::JackRoutes: by its rule, or waiting for
        # ports).
        def routed?(device)
          device.is_a?(DeviceOutput) && (s = device.route_state) && (s == :rule || s == :waiting)
        end

        # The open JACK outputs (DeviceOutput::JackRoutes).
        def jack_outputs
          devices.select { |d| d.is_a?(DeviceOutput) && d.route_state && !d.closed? }
        end

        # Starts the background thread (call with @mutex held).
        def start_worker
          return if @thread&.alive?

          ExitClose.register(self)
          @stopping = false
          @thread = Thread.new { work }
          @thread.name = 'MB::Sound::Reconnector'
        end

        # The background thread.  While something is gone (:retrying):
        # attempts with growing pauses until the server or device answers,
        # or GIVE_UP seconds passed.  Then (:waiting_ports, :connected) the
        # watch: woken by the JACK server's announcements, it retries the
        # remembered connections still waiting, follows the JACK outputs'
        # connections (DeviceOutput::JackRoutes#check_routes), and says
        # "Audio is back" once no output waits for ports; it ends when
        # nothing is left to watch.
        def work
          wait = FIRST_WAIT
          seen = FastAudio.jack_graph_changes
          @look_now = true
          loop do
            break if @stopping

            case @state
            when :retrying
              break if pause(wait)
              next unless @state == :retrying # (a typed `reconnect` got there first)

              if attempt
                @attempt_lock.synchronize { server_back }
                wait = FIRST_WAIT
              else
                wait = [wait * 2, MAX_WAIT].min
              end
              if @state == :retrying && @lost_at && clock - @lost_at >= GIVE_UP
                # (a script has no prompt to type `reconnect` at: it keeps
                # trying, MAX_WAIT apart, saying so now and then)
                next still_trying unless prompt?
                give_up
                break
              end

            when :gave_up
              break

            else
              break unless watching?

              if @look_now
                # (a look at once: when the thread starts, and for an output
                # just tracked, the announcements of what happened before the
                # thread first ran are not counted from; under load a new
                # thread ran after a rewiring by hand and waited WATCH_WAIT
                # without looking, reconnect-ports-spec-wait)
                @look_now = false
                seen = FastAudio.jack_graph_changes
              else
                n = FastAudio.jack_wait_graph(seen, watch_wait)
                break if @stopping
                # (nothing announced: a timed decision is due, so no settling)
                seen = n == seen ? n : settle(n)
              end
              watch_step unless @state == :retrying || Jack.lost?
            end
          end
        ensure
          @mutex.synchronize { @thread = nil if @thread.equal?(Thread.current) }
        end

        # True while the watch has something to follow: an output waiting
        # for ports, connections to retry, or a JACK output connected by its
        # rule (or waiting for its rule's ports), or a held line (GONE_HOLD).
        def watching?
          @state == :waiting_ports || !@mutex.synchronize { @pending.empty? && @held.empty? } || jack_outputs.any? { |d| routed?(d) }
        end

        # How long the watch waits for an announcement: MAX_WAIT while
        # something waits (remembered connections are retried, and a
        # waiting output's grace runs out), else WATCH_WAIT, or until a held
        # line is due (GONE_HOLD).
        def watch_wait
          busy = @state == :waiting_ports || !@mutex.synchronize { @pending.empty? }
          grace = jack_outputs.filter_map(&:route_grace_left).min
          held = @mutex.synchronize { @held.map { |_, _, due, _| due }.min }
          held &&= [held - clock, 0.001].max
          [busy ? MAX_WAIT : WATCH_WAIT, grace, held].compact.min
        end

        # Waits until the announcements stop for SETTLE seconds (at most a
        # second); returns the count.
        def settle(seen)
          deadline = clock + 1.0
          while clock < deadline && !@stopping
            n = FastAudio.jack_wait_graph(seen, SETTLE)
            break if n == seen
            seen = n
          end
          seen
        end

        # One look of the watch (see #work).
        def watch_step
          @attempt_lock.synchronize do
            retry_pending
            notes = check_outputs
            if @state == :waiting_ports
              if jack_outputs.none?(&:waiting_for_ports?)
                back(notes)
              elsif @lost_at && clock - @lost_at >= GIVE_UP && (!@said_waiting || (!prompt? && clock - @noted_at >= STILL_TRYING_EVERY))
                first = !@said_waiting
                @said_waiting = true
                @noted_at = clock
                say_still_waiting
                give_up_pending(jack_outputs.select(&:waiting_for_ports?).flat_map { |d| d.jack_ports.map { |p| p.split(':', 2).last } }) if first
              end
            else
              notes.each { |out, n|
                if n[:gone]
                  hold_route(out, n)
                else
                  say_held(out) # (what came before, first)
                  say_route(out, n)
                end
              }
              say_held(due: clock)
              give_up if !@mutex.synchronize { @pending.empty? } && @lost_at && clock - @lost_at >= GIVE_UP
            end
          end
        end

        # Each JACK output's DeviceOutput::JackRoutes#check_routes, as
        # [[output, note], ...] for those with something to say.  An output
        # connected by its rule to other ports forgets its old connections.
        def check_outputs
          jack_outputs.filter_map { |d|
            n = d.check_routes(clock)
            forget_output(d) if n&.dig(:moved)
            [d, n] if n
          }
        end

        # Drops the remembered connections of +out+'s ports (it was
        # connected to other ports by its rule).
        def forget_output(out)
          names = out.jack_ports&.map { |p| p.split(':', 2).last } || []
          @mutex.synchronize { @pending.reject! { |port, _, _| names.include?(port) } }
          names.each { |p| FastAudio.jack_forget(p) }
        end

        # The line for a JACK output's connections changing while audio is
        # connected (a sound card unplugged or plugged in; see #check_outputs).
        def say_route(out, note)
          if note[:gone]
            say "Audio out: the ports it played into went away (#{note[:gone].join(', ')}); it plays into nothing until playback ports appear#{' (`reconnect` tries now)' if prompt?}"
          elsif note[:moved]
            say "Audio out: connected to #{note[:connected].join(', ')} (the ports it played into did not come back)"
          else
            say "Audio out: connected to #{note[:connected].join(', ')} again"
          end
        end

        # Holds +out+'s line about its ports going away for GONE_HOLD
        # seconds (see #say_held).
        def hold_route(out, note)
          @mutex.synchronize { @held << [out, note, clock + GONE_HOLD, Jack.generation] }
        end

        # Says the held lines (see GONE_HOLD): +out+'s only, or those due by
        # +due+ (the time), or all.  A line whose server went away (or came
        # back as another client) meanwhile, or whose output closed, is
        # dropped: "PipeWire went away" tells of it.
        def say_held(out = nil, due: nil)
          list = @mutex.synchronize {
            take, @held = @held.partition { |o, _, at, _| (out.nil? || o.equal?(out)) && (due.nil? || at <= due) }
            take
          }
          list.each do |o, note, _, generation|
            next if Jack.lost? || Jack.generation != generation || o.closed?
            say_route(o, note)
          end
        end

        # Connects the outputs that wait for ports by their rule (the
        # console's `reconnect` while the server is back but an output waits:
        # with fallback for outputs asked for by name or rewired by hand),
        # then says "Audio is back" if none waits any more, else that there
        # is nothing to connect to.  Call with @attempt_lock held.  True if
        # audio is back.
        def connect_waiting(typed: false)
          notes = []
          jack_outputs.select(&:waiting_for_ports?).each do |d|
            lost = d.lost_targets
            made = d.connect_by_rule(fallback: typed)
            next if made.empty?
            # (the ports it played into may be back already, the watch not
            # having looked yet: then nothing moved, and the line says the
            # connections were restored, not "did not come back")
            moved = !(made - lost).empty?
            forget_output(d) if moved
            notes << [d, { connected: made, moved: moved }]
          end
          retry_pending
          if jack_outputs.none?(&:waiting_for_ports?)
            back(notes)
            return true
          end
          waiting = jack_outputs.select(&:waiting_for_ports?).flat_map(&:lost_targets).uniq
          puts "Audio: #{server_name} is back, but there are no playback ports to connect to yet (waiting for #{waiting.join(', ')}); they are connected when they appear"
          false
        end

        # The console's `reconnect` with nothing gone: JACK outputs that play
        # into nothing are connected by their rule (see #connect_waiting),
        # saying so.  nil if there were none.
        def connect_unconnected
          outs = jack_outputs.select { |d| d.route_state != :none && d.unconnected? }
          return nil if outs.empty?

          @attempt_lock.synchronize do
            outs.each do |d|
              say_held(d) # (the ports went away: said before what comes of it)
              made = d.connect_by_rule(fallback: true)
              if made.empty?
                puts 'Audio out: there are no playback ports to connect to; the output is connected when they appear'
              else
                forget_output(d)
                puts "Audio out: connected to #{made.join(', ')}#{fallback_note([d])}"
              end
            end
          end
          @mutex.synchronize { start_worker } if outs.any? { |d| routed?(d) }
          true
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
              @snapshot = (Jack.remembered_connections + (@snapshot || [])).uniq unless @marked
              unless @marked # (once per outage: the outputs keep what they had)
                # (and what a graceful teardown announced removed just before:
                # see DeviceOutput::JackRoutes#links_lost)
                @snapshot = (@snapshot + jack_outputs.flat_map { |d| d.links_lost(@snapshot) }).uniq
                @marked = true
              end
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
          @restored += done.length
        end

        # 'PipeWire' or 'the JACK server'.
        def server_name
          Jack.pipewire? ? 'PipeWire' : 'the JACK server'
        end

        # An attempt reopened what went away: audio is back (#back), or under
        # JACK an output waits for the ports it played into (:waiting_ports,
        # its Session waiting too; the watch says "Audio is back" once they
        # are there).  +typed+ (the console's `reconnect`) connects waiting
        # outputs by their rule at once.  Call with @attempt_lock held.
        def server_back(typed: false)
          notes = check_outputs
          if jack_outputs.none?(&:waiting_for_ports?)
            back(notes)
            return
          end

          @mutex.synchronize { @state = TRANSITIONS.fetch([@state, :server_back]) }
          return connect_waiting(typed: true) if typed

          waiting = jack_outputs.select(&:waiting_for_ports?).flat_map(&:lost_targets).uniq
          after = @lost_at ? " after #{(clock - @lost_at).round(1)} s" : ''
          say "Audio: #{server_name} is back#{after}; waiting for the sound card's ports (#{waiting.join(', ')})"
        end

        # Audio is back: starts the waiting Sessions and says so (+notes+:
        # outputs connected by their rule to other ports, see
        # #check_outputs).
        def back(notes = [])
          jack_outputs.each(&:reconnected)
          sessions = @mutex.synchronize {
            @state = TRANSITIONS.fetch([@state, :back])
            s = @sessions.dup
            @sessions.clear
            @resuming = s # (see #reconnecting?)
            s
          }
          begin
            sessions.each { |s| s.restart_after_reconnect unless s.closed? }
          ensure
            @mutex.synchronize { @resuming = [] }
          end

          # (everything that waited closed meanwhile, a script ended by
          # Ctrl-C while its output waited for ports: nothing came back for
          # anyone, so no "Audio is back"; reconnect-scripts-1)
          return if sessions.all?(&:closed?) && devices.empty?

          after = @lost_at ? " after #{(clock - @lost_at).round(1)} s" : ''
          detail = []
          # (remembered connections that the output's own route made in the
          # meantime count as restored: a connection already there connects
          # again as true; before, "0 connections restored, 2 waiting for
          # their ports" was said while they played)
          retry_pending if Jack.open?
          if Jack.open?
            n = FastAudio.jack_ports("^#{Regexp.escape(Jack.client_name)}:", nil, 0).length
            detail << "JACK client #{Jack.client_name}, #{n} port#{'s' unless n == 1}"
            detail << "#{@restored} connection#{'s' unless @restored == 1} restored"
            waiting = @mutex.synchronize { @pending.length }
            detail << "#{waiting} waiting for their ports" if waiting > 0
          end
          moved = notes.select { |_, n| n[:moved] }.flat_map { |_, n| n[:connected] }
          moved_note = moved.empty? ? '' : "; the ports it was connected to did not come back; connected to #{moved.join(', ')}"
          say "Audio is back#{after}#{" (#{detail.join(', ')})" unless detail.empty?}#{moved_note}#{fallback_note}"
        end

        # "; the named device ... is still gone; using the default device"
        # (JACK: "the physical playback ports") for outputs on their fallback
        # (see DeviceOutput#reopen and JackRoutes#connect_by_rule), or ''.
        def fallback_note(outputs = devices)
          outs = outputs.select { |d| d.is_a?(DeviceOutput) && d.fallback? }
          return '' if outs.empty?
          names = outs.map { |d| d.named_device.to_s.inspect }
          using = outs.all?(&:route_state) ? 'the physical playback ports' : 'the default device'
          "; the named device #{names.join(', ')} #{names.length == 1 ? 'is' : 'are'} still gone; using #{using}"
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
            using = gone.all?(&:route_state) ? 'the physical playback ports' : 'the default device'
            puts "Audio is connected (the named device #{names} #{gone.length == 1 ? 'is' : 'are'} still gone; using #{using})"
          end
          ready.each do |d|
            if d.route_state # (JACK: the ports matching its name)
              made = @attempt_lock.synchronize { d.switch_to_named }
              puts "Audio out: switched back to the named device #{d.named_device.to_s.inspect} (connected to #{made.join(', ')})"
              next
            end
            d.stop_device
            stopped(d, line: "Audio: switching back to the named device #{d.named_device.to_s.inspect}")
          end
          true
        end

        # GIVE_UP seconds passed while outputs wait for ports: says what is
        # missing, once.  Outputs connected by their rule go on waiting for
        # playback ports (no limit: the watch connects them when they
        # appear); outputs someone rewired wait quietly for `reconnect`.
        def say_still_waiting
          waiting = jack_outputs.select(&:waiting_for_ports?)
          user, rule = waiting.partition { |d| d.route_state == :user }
          after = prompt? ? "#{GIVE_UP.round} s" : elapsed_words(clock - @lost_at)
          unless rule.empty?
            say "Audio: still no sound card ports after #{after} (waiting for #{rule.flat_map(&:lost_targets).uniq.join(', ')}); " \
              "the output is connected when playback ports appear (#{prompt? ? '`reconnect` tries now' : 'Ctrl-C stops'})"
          end
          unless user.empty?
            how = prompt? ? 'it waits connected to nothing: `reconnect` connects it to the playback ports' : 'it waits for them, connected to nothing (Ctrl-C stops)'
            say "Audio: the ports the output was connected to did not come back after #{after} (#{user.flat_map(&:lost_targets).uniq.join(', ')}); #{how}"
          end
        end

        # True if a console prompt is there to type `reconnect` at (#prompt=,
        # set by bin/sound.rb): then the lines name it and the attempts stop
        # after GIVE_UP.  A script (bin/songs/..., a DSL script, bin/play.rb)
        # has none: it keeps trying until audio is back or Ctrl-C, and its
        # lines say so (#still_trying).
        def prompt?
          @prompt
        end

        # A script still trying after GIVE_UP: one line every
        # STILL_TRYING_EVERY seconds.
        def still_trying
          return if @noted_at && clock - @noted_at < STILL_TRYING_EVERY
          @noted_at = clock
          say "Audio: still gone after #{elapsed_words(clock - @lost_at)} (#{@last_error&.message || 'no answer'}); still trying every #{MAX_WAIT.round} s (Ctrl-C stops)"
        end

        # "60 s", "2 min", "1 h 5 min" for +seconds+.
        def elapsed_words(seconds)
          s = seconds.round
          return "#{s} s" if s < 90
          m = (seconds / 60.0).round
          m < 60 ? "#{m} min" : "#{m / 60} h #{m % 60} min"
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
            give_up_pending
          end
        end

        # Names the remembered connections whose ports did not come back
        # and forgets them, except those of +keep+ (our port names: outputs
        # still waiting for their ports, retried for as long as they wait).
        def give_up_pending(keep = [])
          list = @mutex.synchronize {
            p, @pending = @pending.partition { |port, _, _| !keep.include?(port) }
            p
          }
          return if list.empty?

          name = Jack.client_name
          text = list.map { |port, other, output| output ? "#{name}:#{port} -> #{other}" : "#{name}:#{port} <- #{other}" }
          say "Audio: #{list.length} connection#{'s' unless list.length == 1} not restored (the port did not come back): #{text.join(', ')}"
          list.each { |port, other, _| FastAudio.jack_forget(port, other) }
        end
      end
    end
  end
end
