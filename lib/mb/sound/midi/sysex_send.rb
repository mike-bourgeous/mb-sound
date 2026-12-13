module MB
  module Sound
    module MIDI
      # Sends SysEx messages to a MIDI output, paced for instruments that
      # drop data sent at full speed, in the background when it takes time
      # (the console's `sysex.transmit`; SysExMethods).  Each message goes
      # out whole (no API here can split one: JACK takes a message as one
      # event, RtMidi's ALSA and CoreMIDI senders refuse a piece without
      # its F7), then the sender waits before the next one:
      #
      # - +gap+ seconds after each message (DEFAULT_GAP unless replies pace
      #   the send);
      # - with +rate+ (bytes per second), at least the time the message
      #   takes at that rate (3125 is a 5-pin MIDI cable's 31250 baud), so
      #   an old instrument has digested a long dump before the next;
      # - with a +handshake+ and an +input+ (the device's MIDI source; e.g.
      #   BControl::Handshake: the device answers every message), until the
      #   device's reply to the message arrives (at most +reply_timeout+
      #   seconds).  A reply with an error code, or none in time, ends the
      #   send as failed, naming the message.
      #
      # Measured on the dummy JACK server (256-frame periods, 2026-12-12):
      # messages written without a gap all leave in one cycle, on the same
      # frame (40 of 210 bytes: every frame delta 0); with a 5 ms gap, one
      # per cycle (256 frames apart); with 20 ms, 768-1024 frames apart.
      #
      # States and transitions are declared in TRANSITIONS (as
      # SysExCapture).  Never forks; the thread only sleeps between
      # messages, so the console stays free.
      #
      #     s = MIDI::SysExSend.new(messages, output: out, gap: 0.02)
      #     s.wait
      #     s.status   # => "sysex: sent 40 messages (8400 bytes) to ... in 0:01"
      class SysExSend
        # State => { event => next state }.
        TRANSITIONS = {
          sending: { done: :sent, stop: :stopped, error: :failed },
          sent: {},
          stopped: {},
          failed: {},
        }.freeze

        # Every state.
        STATES = TRANSITIONS.keys.freeze

        # How the end states read in status lines.
        ENDINGS = { sent: 'sent', stopped: 'stopped', failed: 'failed' }.freeze

        # Seconds between messages unless given (conservative: old
        # instruments buffer little; USB devices don't need it).
        DEFAULT_GAP = 0.02

        # Seconds to wait for a device's reply to one message.
        DEFAULT_REPLY_TIMEOUT = 2.0

        # Seconds between reads of the input while waiting for a reply.
        POLL = 0.001

        attr_reader :state, :error, :gap, :rate, :sent, :replies

        # Sends +messages+ (SysEx::Messages, or anything SysEx.messages
        # takes) to +output+ (anything with #write(bytes)).  +to+ names the
        # destination for status lines.  +gap+ seconds between messages (nil:
        # DEFAULT_GAP, or 0 with a handshake); +rate+ bytes per second (nil:
        # none).  +handshake+ and +input+ (with #read_raw) wait for replies
        # (see the class comment).  +out+ is called with lines to print
        # (Internal.console_puts by default).  +thread+ false sends in the
        # calling thread at once (#run; short sends and specs); +clock+ gives
        # seconds and +sleeper+ sleeps (specs use a virtual clock).
        # +no_reply_hint+ replaces the failure's last words when not even
        # the first reply came (what to try: another route, a probe).
        def initialize(messages, output:, to: nil, gap: nil, rate: nil, handshake: nil, input: nil,
                       reply_timeout: DEFAULT_REPLY_TIMEOUT, out: nil, thread: true, clock: nil, sleeper: nil, no_reply_hint: nil)
          @messages = SysEx.messages(messages)
          raise ArgumentError, 'Nothing to send: no SysEx messages (F0 ... F7)' if @messages.empty?
          raise ArgumentError, "gap: is seconds (got #{gap.inspect})" unless gap.nil? || (gap.is_a?(Numeric) && gap >= 0)
          raise ArgumentError, "rate: is bytes per second (got #{rate.inspect})" unless rate.nil? || (rate.is_a?(Numeric) && rate > 0)
          raise ArgumentError, "reply_timeout: is seconds (got #{reply_timeout.inspect})" unless reply_timeout.is_a?(Numeric) && reply_timeout > 0

          @output = output
          @to = to
          @handshake = input ? handshake : nil
          @input = @handshake ? input : nil
          @gap = gap || (@handshake ? 0 : DEFAULT_GAP)
          @rate = rate
          @reply_timeout = reply_timeout
          @no_reply_hint = no_reply_hint
          @out = out || Internal.method(:console_puts)
          @clock = clock || -> { MB::U.clock_now }
          @sleeper = sleeper || ->(s) { sleep(s) }
          @lock = Mutex.new
          @state = :sending
          @error = nil
          @sent = 0
          @replies = 0
          @bytes = @messages.sum(&:size)
          @started = @clock.call
          @ended = nil
          @printed = false
          @thread = nil
          ExitClose.register(self)
          @thread = Thread.new { run_thread } if thread
        end

        # The messages to send.
        def messages = @messages.dup

        # True while sending.
        def sending? = @state == :sending

        # True if every message went out (and every reply said OK).
        def sent? = @state == :sent

        # Seconds since the start (until the end, once ended).
        def elapsed = (@ended || @clock.call) - @started

        # The seconds the pacing alone adds (gaps and rate; replies not
        # counted), for deciding whether to send in the background.
        def self.pacing_time(messages, gap:, rate:)
          return 0.0 if messages.length < 2 && rate.nil?

          messages[0...-1].sum { |m| [gap || 0, rate ? m.size.to_f / rate : 0].max }
        end

        # Sends every message in the calling thread (see #initialize's
        # +thread+), then prints the end.  Returns self.
        def run
          @messages.each_with_index do |m, i|
            break unless sending?

            write(m)
            wait_reply(i, m) if @handshake && expects_reply?(m)
            break unless sending?

            pause(m) if i < @messages.length - 1
          end
          @lock.synchronize { finish(:done) if @state == :sending }
          print_end
          self
        rescue StandardError => e
          # (the bridge's errors say what happened in words: "refused by
          # the bridge: storing ... needs --allow upload,store on the host")
          text = e.is_a?(Bridge::Error) ? e.message : "#{e.class}: #{e.message}"
          @lock.synchronize { finish(:error, text) if @state == :sending }
          print_end
          self
        ensure
          close_input
        end

        # Stops after the message being sent.  Does nothing once ended.
        # Returns self.
        def stop
          @lock.synchronize { finish(:stop) if @state == :sending }
          @thread&.join(2) unless Thread.current == @thread
          print_end
          self
        end
        alias close stop

        # Waits until the send ends (at most +seconds+; nil: no limit).
        # Returns self.
        def wait(seconds = nil)
          @thread&.join(seconds)
          self
        end

        # One line: what the send does or did.
        def status
          @lock.synchronize do
            what = "#{@messages.length} message#{'s' unless @messages.length == 1}"
            dest = @to ? " to #{@to}" : ''
            if @state == :sending
              "sysex: sending #{@sent} of #{what} (#{@bytes} bytes)#{dest}, #{clock(elapsed)}#{pacing} (sysex.stop to stop)"
            elsif @state == :sent
              acks = @handshake ? (@replies == @messages.length ? ', every one acknowledged' : ", #{@replies} acknowledged") : ''
              "sysex: sent #{what} (#{@bytes} bytes)#{dest}#{" in #{clock(elapsed)}" if elapsed >= 0.5}#{acks}"
            else
              "sysex: #{ENDINGS[@state]} after #{@sent} of #{what}#{dest}#{": #{@error}" if @error}"
            end
          end
        end
        alias to_s status

        def inspect = status
        def pretty_print(q) = q.text(status)

        private

        def run_thread
          Thread.current.name = 'sysex send'
          Thread.current.report_on_exception = false
          run
        end

        def write(m)
          @output.write(m.bytes)
          @lock.synchronize { @sent += 1 }
        end

        # True if the handshake says the device answers +m+ (every message,
        # unless it has #expects_reply?).
        def expects_reply?(m)
          !@handshake.respond_to?(:expects_reply?) || @handshake.expects_reply?(m.to_a)
        end

        # Closes the reply input (the send opened it for itself).
        def close_input
          @input&.close
        rescue StandardError
          nil
        end

        # Waits after +m+: the gap, or the time +m+ takes at the rate.
        def pause(m)
          wait = [@gap, @rate ? m.size.to_f / @rate : 0].max
          return if wait <= 0

          deadline = @clock.call + wait
          while sending? && (left = deadline - @clock.call) > 0
            @sleeper.call([left, 0.05].min)
          end
        end

        # Reads the input until the reply to message +i+ (+m+) arrives, an
        # error comes back, or the reply timeout passes.
        def wait_reply(i, m)
          sent = m.to_a
          deadline = @clock.call + @reply_timeout
          asm = SysEx::Assembler.new
          while sending?
            @input.read_raw.each do |_time, data|
              asm.push(data).each do |bytes, complete|
                next unless complete

                got = bytes.bytes
                next unless @handshake.reply?(sent, got)

                err = @handshake.error(sent, got)
                @lock.synchronize do
                  if err
                    finish(:error, "message #{i + 1}#{label(sent)}: #{err}")
                  else
                    @replies += 1
                  end
                end
                return
              end
            end
            if (gone = device_gone)
              # (a bridge whose host's device went: no reply can come)
              @lock.synchronize { finish(:error, "message #{i + 1}#{label(sent)}: no reply: the bridge's host says #{gone}") }
              return
            end
            if @clock.call >= deadline
              hint = @replies == 0 && @no_reply_hint ? @no_reply_hint : "is the device's MIDI out connected?"
              @lock.synchronize { finish(:error, "no reply to message #{i + 1}#{label(sent)} within #{@reply_timeout} s (#{hint})") }
              return
            end
            @sleeper.call(POLL)
          end
        end

        # The bridge's host's reason while its device is gone (through the
        # output or the reply input), else nil.
        def device_gone
          [@output, @input].each do |x|
            g = x.respond_to?(:device_gone) && x.device_gone
            return g if g
          end
          nil
        end

        # What the handshake says message bytes are (e.g. a BCL line), in
        # parentheses, or ''.
        def label(bytes)
          text = @handshake.respond_to?(:label) ? @handshake.label(bytes) : nil
          text ? " (#{text})" : ''
        end

        def pacing
          parts = []
          parts << "#{(@gap * 1000).round} ms gaps" if @gap > 0
          parts << "#{@rate.round} bytes/s" if @rate
          parts << 'waiting for replies' if @handshake
          parts.empty? ? '' : ", #{parts.join(', ')}"
        end

        # (under @lock) Moves to the state for +event+; #print_end prints
        # the end once the lock is released.
        def finish(event, error = nil)
          to = TRANSITIONS.fetch(@state)[event]
          return unless to

          @state = to
          @error = error
          @ended = @clock.call
          ExitClose.unregister(self)
        end

        # Prints the end's status line once (outside the lock, so printing
        # never waits inside it).
        def print_end
          first = @lock.synchronize do
            next false if @printed || @state == :sending

            @printed = true
          end
          @out.call(status) if first
        end

        # m:ss
        def clock(seconds)
          m, s = seconds.to_f.round.divmod(60)
          format('%d:%02d', m, s)
        end
      end
    end
  end
end
