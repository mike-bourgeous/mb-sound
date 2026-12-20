module MB
  module Sound
    module Surface
      # A surface connected: a Profile, the device's MIDI input and output
      # (found by name like any port, the bridge's included), a Model, and
      # one thread that reads the device every 2 ms (decoding NRPNs and
      # pairs with MIDI::ParamDecoder, stamping with the input's own
      # spacing), feeds the model, runs its timers, and flushes the
      # MIDI::Feedback the model writes through.  SysEx from the device
      # goes to whoever asked (#request_lines, #sysex_input for a send's
      # replies), never to the model except the profile's hello.
      #
      #     link = Surface::Link.new(BControl::Profile.new, 'BCF2000')
      #     link.model.on_event { |e| puts e }
      #     link.model.set(:fader1, 0.5)
      #     link.close
      class Link
        # Seconds between reads of the device.
        POLL = 0.002

        # Seconds the thread waits for the device at most while nothing is
        # pending (its timers' grain: the mapper's 20 ms previews).
        IDLE = 0.02

        attr_reader :profile, :model, :input, :output, :feedback, :name, :errors, :started

        # Opens +connect+ (part of the device's port name, both directions)
        # on +api+ (default: as MIDI::Input finds it; :bridge for a bridged
        # device).  +run+ false leaves the thread off (#step by hand:
        # specs).
        def initialize(profile, connect, api: nil, run: true, clock: nil)
          @profile = profile
          @clock = clock || -> { MB::U.clock_now }
          # (sharing the source's port with the console's live inputs on it:
          # MIDI::Input::Share)
          @input = MIDI::Input.shared(connect: connect, api: api, from_env: false, max_message: 1 << 20, queue_size: 4096)
          unless @input.connected_to
            @input.close
            gone = MIDI::Bridge.hubs.find { |h| h['device'] == 'gone' && h['in'].to_s.include?(connect.to_s) }
            raise ArgumentError, "the bridge's host for #{MIDI::Bridge::PREFIX}#{gone['in']} says #{MIDI::Bridge::DEVICE_GONE}" if gone
            raise ArgumentError, "no MIDI source matches #{connect.inspect} for the surface (midi_ports lists them)"
          end
          begin
            @output = MIDI::Output.new(connect: connect, api: api || @input.api, same_key: :raw)
          rescue StandardError
            @input.close
            raise
          end
          @name = @input.connected_to
          @out_lock = Mutex.new
          @locked_output = LockedOutput.new(@output, @out_lock)
          @feedback = MIDI::Feedback.new(@locked_output, rates: profile.rates, clock: @clock)
          @model = Model.new(profile.controls, shift: profile.shift, quiet: profile.quiet, guard: profile.guard,
                             sink: method(:to_device), clock: @clock)
          @decoder = MIDI::ParamDecoder.new(**profile.decoder_options)
          profile.decoder = @decoder if profile.respond_to?(:decoder=)
          @stamper = MIDI::Bridge::Stamper.new
          @assembler = MIDI::SysEx::Assembler.new
          @raw = [] # (read into, reused: MIDI::Input#read_raw_into)
          @origin = @clock.call
          @taps = []
          @tap_lock = Mutex.new
          @errors = []
          @stop = false
          @thread = nil
          @started = @origin
          @received = 0
          @tickers = []
          @busy_checks = []
          @moves = {}
          @move_slots = {}
          @raw_state = {}
          @closed = false
          ExitClose.register(self)
          warm if run
          start if run
        end

        # Rounds of #warm.
        WARM_ROUNDS = 40

        # Bytes collected by #warm.
        class Collect < Array
          def write(bytes) = push(bytes.is_a?(String) ? bytes.b : bytes.pack('C*'))
        end

        # Runs the reading path (the profile's decoding, the model's input,
        # dispatch, and timers) over messages the device would send for
        # every control, on a model of its own, before the thread starts.
        # With YJIT on, the first runs of each path compile it, holding the
        # GVL ~0.5-1.6 ms each; on the reading thread a first move compiled
        # several at once (a render-thread wait of 3.5-5.5 ms beside a
        # playing song, Linux).  Here, on the caller's thread with a pass
        # between messages, they happen at connect.  Nothing reaches the
        # device or the real model.  Returns self.
        def warm(rounds: WARM_ROUNDS)
          t = 0.0
          out = Collect.new
          fb = MIDI::Feedback.new(out, rates: @profile.rates, clock: -> { t })
          @profile.controls.each do |c|
            2.times do |i|
              t += 1.0
              # (a button's light goes out in the form its press comes in)
              @profile.transmit(fb, c, c.kind == :button ? :led : :value, c.kind == :button ? i == 0 : i * 0.5)
              fb.flush
            end
          end
          real = @model
          @model = Model.new(@profile.controls, shift: @profile.shift, quiet: @profile.quiet, guard: @profile.guard,
                             sink: ->(*) {}, clock: -> { t })
          @model.on_event { |_e| nil }
          rounds.times do
            out.each do |data|
              t += 0.01
              take(t, data)
              flush_moves
              @model.tick(t)
              Thread.pass
            end
          end
          self
        ensure
          @model = real if real
          @moves.clear
          @raw_state.clear
          @received = 0
        end

        # Starts the reading thread.  Returns self.
        def start
          return self if @thread

          @stop = false
          @thread = Thread.new do
            Thread.current.name = 'surface'
            Thread.current.report_on_exception = false
            until @stop
              begin
                step
              rescue MIDI::Bridge::Closed => e
                note_error(e)
                break
              rescue StandardError => e
                note_error(e)
              end
              # (the device's wake IO, or a poll: POLL while moves, a half
              # parameter, or feedback wait, else up to IDLE for the timers:
              # holds, quiet periods, the mapper's previews and polls)
              @input.wait_readable(busy? ? POLL : IDLE)
            end
          end
          self
        end

        # One pass: read the device, feed the model, run its timers, send
        # what is due.
        def step
          now = @clock.call
          # (into a list of its own, reused: no Array or String per message)
          n = @input.read_raw_into(@raw)
          msgs = @stamper.stamp(@raw, now: now, frames: @input.frame_times?, rate: @input.frame_rate, count: n)
          i = 0
          while i < n
            m = msgs[i]
            take(m[0], m[1])
            # (a burst, e.g. a snapshot or eight faders at once: let the render
            # thread have the GVL between every 16 messages; measured: a busy
            # pass held it up to ~3 ms)
            Thread.pass if i & 15 == 15
            i += 1
          end
          if @decoder.pending?
            # (a half whose other half never came: out at the end of its window)
            @decoder.expire(Rational(((now - @origin) * 1_000_000).round, 1_000_000))
            @decoder.emitted.dup.each { |e| dispatch(e, now) }
          end
          flush_moves
          @model.tick(now)
          @tickers.each { |t| t.call(now) }
          @feedback.flush
        end

        # True while something waits for the next pass soon (held moves, a
        # parameter's other half, feedback held back by its rates); the
        # model's and the mapper's timers (holds at 0.5 s, quiet periods,
        # blinks, 20 ms previews, 0.1 s polls) keep to IDLE's grain.
        def busy? = !@moves.empty? || @decoder.pending? || @feedback.pending? || @busy_checks.any?(&:call)

        # Calls the block with the time at every pass of the reading
        # thread (a Mapper's timers).  Returns the block.
        def on_tick(&block)
          @tickers << block
          block
        end

        def off_tick(block) = @tickers.delete(block)

        # Keeps the thread passing every POLL instead of IDLE while the block
        # returns true: timers that need a finer grain than IDLE's (a motor
        # follow's 200 positions a second ticks on these passes; at IDLE it
        # sent 50).  Returns the block (for #off_busy).
        def busy_while(&check)
          @busy_checks << check
          check
        end

        def off_busy(check) = @busy_checks.delete(check)

        # Messages received so far.
        def received = @received

        # Writes a SysEx message (Array or String) to the device (between
        # feedback messages, never inside an NRPN's four).
        def write_sysex(bytes) = @locked_output.write(bytes)

        # The output a SysExSend writes to (shares the feedback's lock).
        def sysex_output = @locked_output

        # A SysEx input for a send's replies (#read_raw like MIDI::Input's,
        # from this link's thread; closing it stops the tap).
        def sysex_input = Tap.new(self)

        # Sends request +bytes+ and collects the BCL lines of the answer
        # until its $end (MIDI::ReplyWait: per line, the first within
        # FIRST, the next within GAP of the last, +backstop+ seconds in
        # all).  Returns the lines' texts; raises MIDI::ReplyWait::Timeout
        # saying how many lines came and which was last.  +what+ names the
        # answer for that text.
        def request_lines(bytes, what: 'the answer', backstop: MIDI::ReplyWait::BACKSTOP)
          tap = sysex_input
          write_sysex(bytes)
          texts = []
          wait = MIDI::ReplyWait.new(what, backstop: backstop, clock: @clock)
          loop do
            tap.read_raw.each do |_, data|
              l = BControl.line(data.bytes) or next
              texts << l.text
              wait.got(l.text)
            end
            break if texts.last&.strip&.start_with?('$end')

            wait.check!
            sleep 0.005
          end
          texts
        ensure
          tap&.close
        end

        # Stops the thread and closes the ports.  Safe to call more than once.
        def close
          return if @closed

          @closed = true
          ExitClose.unregister(self)
          @stop = true
          @thread&.join(1)
          @feedback.clear
          @output.close
          @input.close
        end

        def closed? = !!@closed

        # True while the device's bridge or port is gone.
        def ended? = @errors.any? { |e| e.is_a?(MIDI::Bridge::Closed) }

        def to_s = "#<Surface::Link #{@profile.name} on #{@name}#{' closed' if closed?}>"
        alias inspect to_s

        # (Tap) Adds or removes a SysEx tap.
        def tap_add(t) = @tap_lock.synchronize { @taps << t }
        def tap_remove(t) = @tap_lock.synchronize { @taps.delete(t) }

        private

        # One message from the device.
        def take(t, data)
          @received += 1
          # (the profile's own messages read straight from the bytes: no
          # Event objects, the busy path; measured beside a playing song)
          unless @assembler.receiving? || data.getbyte(0) == 0xF0
            r = @profile.decode_raw(data, @raw_state)
            return if r == :part
            return take_input(r[0], r[1], r[2], r[3], t) if r # (r may be the profile's reused Array)
          end
          time = Rational(((t - @origin) * 1_000_000).round, 1_000_000)
          if data.getbyte(0) == 0xF0 || @assembler.receiving?
            @assembler.push(data).each do |bytes, complete|
              next unless complete

              taps = @tap_lock.synchronize { @taps.dup }
              taps.each { |tp| tp.push(bytes) }
              ev = MIDI::Event.parse_all(bytes, time: time).first
              dispatch(ev, t) if ev
            end
            return
          end
          events = MIDI::Event.parse_all(data, time: time)
          @decoder.decode(events, time).each do |e|
            # (an NRPN's parts, an opted-in pair's halves: what the decoder
            # claims; a detected pair's halves also pass, for the profile
            # to drop if it reads the pair)
            next if e.type == :cc && @decoder.claims?(e.channel, e.note)

            dispatch(e, t)
          end
        end

        def dispatch(e, t)
          return if @profile.drop?(e)

          r = @profile.decode(e)
          if r
            take_input(*r, t)
          else
            @model.input(nil, :stray, e.bytes, raw: e.type, time: t)
          end
        end

        # One decoded input: values held for the end of the pass (see
        # #flush_moves), the rest to the model at once.
        # (named so: a private #input hid the public reader of the device's
        # MIDI::Input, so the surface's watch never saw a port go)
        def take_input(id, type, value, raw, t)
          if type == :value
              # (moves of one control in one pass: only the latest goes on,
              # so a burst after a stall costs one session move per control;
              # measured on a replayed busy surface beside a playing song)
            m = @move_slots[id] ||= [nil, nil, nil] # (one Array per control, reused)
            @moves.delete(id)
            m[0] = value
            m[1] = raw
            m[2] = t
            @moves[id] = m
            return
          end
          flush_moves
          @model.input(id, type, value, raw: raw, time: t)
        end

        # The moves held back in this pass, in their order (see #dispatch).
        def flush_moves
          return if @moves.empty?

          @moves.each { |id, (v, raw, t)| @model.input(id, :value, v, raw: raw, time: t) }
          @moves.clear
        end

        def to_device(control, what, value)
          @profile.transmit(@feedback, control, what, value)
        end

        def note_error(e)
          @errors << e
          @errors.shift if @errors.length > 20
        end

        # A MIDI output whose writes take a lock (feedback and SysEx share it).
        #
        # On JACK the feedback's values go timed (MIDI::Feedback, #write_at:
        # up to a period or two ahead), while #write (SysEx: uploads, ring
        # styles, requests) leaves at the start of the next cycle, so a SysEx
        # written right after a value could reach the device before it (a
        # snapshot request answered with the faders' old positions while
        # the new ones are still on their way).  So #write first waits until
        # the timed messages written before it have left
        # (MIDI::Output#wait_timed: at most WAIT; then it goes anyway), and
        # the device gets everything in the order it was written.  Values
        # written meanwhile take their own turn.
        class LockedOutput
          # Seconds #write waits at most for timed messages to leave (a
          # value is due a period or two after it was written: 43 ms at a
          # 1024-frame period).
          WAIT = 0.25

          def initialize(output, lock)
            @output = output
            @lock = lock
            @timed = output.respond_to?(:timed?) && output.timed? ? true : false
          end

          def write(m)
            @output.wait_timed(timeout: WAIT) if @timed
            @lock.synchronize { @output.write(m) }
          end
          alias << write

          def timed? = @timed

          def write_at(frame, status, data1, data2)
            @lock.synchronize { @output.write_at(frame, status, data1, data2) }
          end

          def write_group_at(frame, messages)
            @lock.synchronize { @output.write_group_at(frame, messages) }
          end

          def frame_time = @output.frame_time
          def frame_rate = @output.frame_rate
          def period = @output.period

          def connected_to = @output.connected_to
          def port = @output.port
          def device_gone = @output.device_gone
        end

        # SysEx from the device for one reader (MIDI::Input's #read_raw:
        # [[0, bytes], ...]).
        class Tap
          def initialize(link)
            @link = link
            @queue = Queue.new
            link.tap_add(self)
          end

          def push(bytes) = @queue << bytes

          def device_gone = @link.input.device_gone

          def read_raw
            out = []
            out << [0.0, @queue.pop(true)] until @queue.empty?
            out
          rescue ThreadError
            out
          end

          def close
            @link.tap_remove(self)
            nil
          end
        end
      end
    end
  end
end
