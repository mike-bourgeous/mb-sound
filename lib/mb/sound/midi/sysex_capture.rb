require 'fileutils'

module MB
  module Sound
    module MIDI
      # Receives SysEx dumps from live MIDI inputs in the background and
      # saves each message to a .syx file as it completes (the console's
      # `sysex.capture`; SysExMethods).  Listens on one or more MIDI sources
      # (every source by default, or those whose names contain +from+), so
      # a dump is caught whichever port of a multi-port interface it comes
      # in on, and says which port it came from.
      #
      # A thread polls the inputs every POLL seconds and builds messages
      # with SysEx::Assembler (whole messages, or pieces from JACK bridges).
      # A dump a registered reader knows as several messages (SysEx.group;
      # a control surface's preset, one text line per message) is kept
      # together: one file and one printed line for the whole dump.  The
      # capture ends after +count+ dumps (a message of its own counts as
      # one), +timeout+ seconds (a dump still arriving then gets GRACE
      # seconds after its last bytes), or #stop, and closes its inputs.
      # Files never replace others (see
      # SysEx.save): by default <handoff inbox>/sysex/<date>_<time>_<what>.syx
      # (Internal.checkout_inbox: tmp/sysex/ of the main checkout,
      # $MB_SOUND_CHECKOUT_TMP, or the user data directory's tmp/).
      #
      #     cap = MIDI::SysExCapture.start('USB', timeout: 120)
      #     cap.wait
      #     cap.messages.last.decode   # e.g. SQ80::Programs
      #
      # States and transitions are declared in TRANSITIONS.
      class SysExCapture
        # State => { event => next state }.  The ended states take no
        # events (a #stop after the end does nothing).
        TRANSITIONS = {
          listening: { count: :finished, timeout: :timed_out, stop: :stopped, error: :failed },
          finished: {},
          timed_out: {},
          stopped: {},
          failed: {},
        }.freeze

        # Every state.
        STATES = TRANSITIONS.keys.freeze

        # How the end states read in status lines.
        ENDINGS = {
          finished: 'done', timed_out: 'timed out', stopped: 'stopped', failed: 'failed',
        }.freeze

        # Seconds between polls of the inputs.
        POLL = 0.01

        # Seconds a dump in progress may go on past the timeout once no new
        # bytes arrive.
        GRACE = 1.0

        # The default listening time in seconds.
        DEFAULT_TIMEOUT = 60

        # The longest message RtMidi input keeps (1 MiB; JACK input keeps 64
        # KiB per piece, and dumps arrive in pieces there).
        MAX_MESSAGE = 1 << 20

        # One input listened to: the source's +name+, the +input+ (anything
        # with #read_raw ([[time, bytes], ...]) and #close; #dropped
        # optional), its Assembler, and the messages of a multi-message dump
        # in progress (+chain+; see SysEx.group), or nil.
        Listener = Struct.new(:name, :input, :assembler, :dropped, :chain)

        class << self
          # The MIDI sources to listen on for +from+ (MIDI::Ports, direction
          # :in), as MIDI::Ports::Port values: nil for every source (Ports.list;
          # every compiled API if the default one has none), part of a name
          # for every source it matches (Ports.find; an Ambiguous match
          # means all of its candidates, so 'USB' covers every port of an
          # interface), a Regexp for every source it matches, an Integer
          # for that entry of Ports.list.  Ports of this process are left
          # out.  Raises ArgumentError (Ports::NotFound) with the sources
          # when nothing matches.
          def sources(from = nil, api: nil)
            unless from.nil? || from.is_a?(Integer) || from.is_a?(String) || from.is_a?(Regexp) || from.is_a?(Symbol)
              raise ArgumentError, "Listen on MIDI sources by part of a name (a String), a Regexp, or an index (got #{from.class})"
            end

            found = case from
                    when String, Symbol
                      begin
                        [Ports.find(from.to_s, :in, api: api)]
                      rescue Ports::Ambiguous => e
                        e.candidates
                      end
                    else
                      list = Ports.list(:in, api: api).reject { |p| own_port?(p) }
                      list = Ports.list(:in, api: :all).reject { |p| own_port?(p) } if list.empty? && api.nil?
                      case from
                      when nil then list
                      when Integer then from >= 0 && from < list.length ? [list[from]] : []
                      else list.select { |p| from.match?(p.name) }
                      end
                    end
            found = found.reject { |p| own_port?(p) }
            return found unless found.empty?

            rows = Ports.list(:in, api: api).reject { |p| own_port?(p) }
            what = from.nil? ? 'No MIDI sources found' : "No MIDI source matches #{from.inspect}"
            what += " (sources count from 0 to #{rows.length - 1}, in sysex.ports' order)" if from.is_a?(Integer) && !rows.empty?
            raise Ports::NotFound.new("#{what}.  Sources:\n#{Ports.error_list(rows)}", rows.map(&:name))
          end

          # True if +port+ (a MIDI::Ports::Port) belongs to this process (our
          # own MIDI outputs): Ports marks JACK ones, and RtMidi ones carry
          # our client name.
          def own_port?(port)
            port.own || [DeviceOutput.client_name, Jack.client_name].compact.any? { |c| port.name.start_with?("#{c}:") }
          end

          # Opens inputs on the sources for +from+ (see .sources) and starts
          # a capture on them (options as for #initialize).
          def start(from = nil, api: nil, **opts)
            found = sources(from, api: api)
            inputs = []
            begin
              found.each do |port|
                # RtMidi opens by index; JACK by the full name
                inputs << [port.name, Input.new(connect: port.index || port.name, api: port.api, queue_size: 8192,
                                                max_message: MAX_MESSAGE, from_env: false)]
              end
            rescue StandardError
              inputs.each { |_, inp| inp.close }
              raise
            end
            new(inputs, **opts)
          end

          # The default folder for captured files: sysex/ in the handoff
          # inbox (Internal.checkout_inbox).
          def default_dir
            Internal.checkout_inbox('sysex')
          end
        end

        attr_reader :state, :error, :timeout, :count

        # Captures SysEx from +inputs+ (pairs of [source name, input]; see
        # Listener).  +timeout+ seconds (nil: until #stop or +count+),
        # +count+ dumps (a message of its own, or a multi-message dump; nil:
        # until the timeout or #stop).  +path+ names
        # the first file (later messages get -2, -3, ...; see SysEx.save),
        # else files go in +dir+ (.default_dir) with generated names; +save+
        # false keeps messages in memory only.  +out+ is called with each
        # line to print (Internal.console_puts by default).  +thread+ false
        # starts no thread (call #poll; specs), +clock+ gives seconds.
        def initialize(inputs, timeout: DEFAULT_TIMEOUT, count: nil, path: nil, dir: nil, save: true,
                       out: nil, thread: true, clock: nil)
          raise ArgumentError, 'A SysEx capture needs at least one input' if inputs.empty?
          raise ArgumentError, "timeout: is seconds or nil (got #{timeout.inspect})" unless timeout.nil? || (timeout.is_a?(Numeric) && timeout > 0)
          raise ArgumentError, "count: is a number of dumps or nil (got #{count.inspect})" unless count.nil? || (count.is_a?(Integer) && count > 0)

          @listeners = inputs.map { |name, input| Listener.new(name.to_s, input, SysEx::Assembler.new, 0, nil) }
          @timeout = timeout
          @count = count
          @path = path && File.expand_path(path.to_s)
          @dir = dir && File.expand_path(dir.to_s)
          @save = save
          @out = out || Internal.method(:console_puts)
          @clock = clock || -> { MB::U.clock_now }
          @lock = Mutex.new
          @messages = []
          @dumps = []
          @paths = []
          @lines = []
          @state = :listening
          @error = nil
          @started = @clock.call
          @ended = nil
          @last_bytes = @started
          @reply = nil
          @reply_failure = nil
          @thread = nil
          ExitClose.register(self)
          @thread = Thread.new { run } if thread
        end

        # The source names listened to.
        def sources = @listeners.map(&:name)

        # Waits until every input's connection is live (MIDI::ConnectionWait;
        # at most +timeout+ seconds), so a request sent next can't be
        # answered before the capture hears it.  True when they all are.
        def wait_connected(timeout = ConnectionWait::CONNECT_TIMEOUT)
          deadline = MB::U.clock_now + timeout
          @listeners.all? do |l|
            !l.input.respond_to?(:wait_connected) || l.input.wait_connected([deadline - MB::U.clock_now, 0.01].max)
          end
        end

        # Waits for the answer to a request sent now message by message
        # (MIDI::ReplyWait: the first within its FIRST, each next within
        # its GAP, +backstop+ seconds in all) instead of the capture's
        # timeout alone: an answer that stops ends the capture at once,
        # saying how many messages came and which was last (what came is
        # kept).  +what+ names the answer.  Returns self.
        def expect_reply(what, backstop: ReplyWait::BACKSTOP)
          @lock.synchronize { @reply = ReplyWait.new(what, backstop: backstop, clock: @clock) }
          self
        end

        # The messages received so far (SysEx::Messages, a copy).
        def messages = @lock.synchronize { @messages.dup }

        # The dumps received so far (SysEx::Dumps, one per saved file: a
        # multi-message dump together, other messages one each; a copy).
        def dumps = @lock.synchronize { @dumps.dup }

        # The files written so far (a copy).
        def paths = @lock.synchronize { @paths.dup }

        # True while listening.
        def listening? = @state == :listening

        # Seconds since the start (until the end, once ended).
        def elapsed = (@ended || @clock.call) - @started

        # Reads the inputs once, saving finished messages, and ends the
        # capture when +count+ or the timeout is reached.  Returns true while
        # still listening.
        def poll
          listening = @lock.synchronize do
            next false unless @state == :listening

            read_inputs
            now = @clock.call
            if @count && @dumps.length >= @count
              finish(:count)
            elsif @reply && (f = @reply.failure(now))
              @reply_failure = f
              finish(:timeout)
            elsif @timeout && now - @started >= @timeout && !(receiving? && now - @last_bytes < GRACE)
              finish(:timeout)
            end
            @state == :listening
          end
          flush_lines
          listening
        rescue StandardError => e
          @lock.synchronize { finish(:error, e) if @state == :listening }
          flush_lines
          false
        end

        # Stops listening (keeping what arrived; a dump cut short is kept
        # as incomplete).  Does nothing once ended.  Returns self.
        def stop
          @lock.synchronize { finish(:stop) if @state == :listening }
          flush_lines
          @thread&.join(2) unless Thread.current == @thread
          self
        end
        alias close stop

        # Waits until the capture ends (at most +seconds+, nil for no
        # limit).  Returns self.
        def wait(seconds = nil)
          if @thread
            @thread.join(seconds)
          else
            deadline = seconds && MB::U.clock_now + seconds
            sleep POLL while poll && (deadline.nil? || MB::U.clock_now < deadline)
          end
          self
        end

        # One line: what the capture does or did.
        def status
          @lock.synchronize do
            n = @messages.length
            got = "#{n} message#{'s' unless n == 1}"
            if @state == :listening
              limit = @timeout ? " of #{clock(@timeout)}" : ''
              rx = @listeners.find { |l| l.assembler.receiving? }
              chain = @listeners.find(&:chain)
              receiving = if rx
                            ", receiving #{rx.assembler.pending_bytes} bytes from #{rx.name}"
                          elsif chain
                            ", receiving a dump (#{chain.chain.length} messages so far) from #{chain.name}"
                          else
                            ''
                          end
              "sysex: listening on #{source_names} for #{clock(elapsed)}#{limit}, #{got}#{receiving} (sysex.stop to stop)"
            else
              saved = @paths.empty? ? '' : "; saved #{@paths.length == 1 ? @paths.first : "#{@paths.length} files in #{File.dirname(@paths.first)}"}"
              err = @error ? " (#{@error.class}: #{@error.message})" : ''
              "sysex: #{ENDINGS[@state]} after #{clock(elapsed)}, #{got}#{saved}#{err}"
            end
          end
        end
        alias to_s status

        def inspect = "#<MIDI::SysExCapture #{status}>"

        private

        def run
          Thread.current.name = 'sysex capture'
          Thread.current.report_on_exception = false
          sleep POLL while poll
        end

        def receiving? = @listeners.any? { |l| l.assembler.receiving? || l.chain }

        # (under @lock) Queues a line to print once the lock is released
        # (#flush_lines), so printing (a screen's lock) never waits inside it.
        def say(line) = @lines << line

        # Prints the queued lines.
        def flush_lines
          lines = @lock.synchronize do
            l = @lines
            @lines = []
            l
          end
          lines.each { |l| @out.call(l) }
        end

        # (under @lock)
        def read_inputs
          @listeners.each do |l|
            l.input.read_raw.each do |_time, bytes|
              @last_bytes = @clock.call if bytes.include?("\xF0".b) || l.assembler.receiving?
              l.assembler.push(bytes).each { |b, complete| add(b, complete, l) }
            end

            next unless l.input.respond_to?(:dropped)

            d = l.input.dropped.to_i
            if d > l.dropped
              say("sysex: #{d - l.dropped} message#{'s' if d - l.dropped > 1} from #{l.name} were lost (too long or the queue was full)")
              l.dropped = d
            end
          end
        end

        # (under @lock) Takes a message from listener +l+: a message of its
        # own is a dump at once; the messages of a multi-message dump wait
        # for its end (SysEx.chain_kind).
        def add(bytes, complete, l)
          msg = SysEx::Message.new(bytes: bytes, port: l.name, time: Time.now, complete: complete)
          @messages << msg
          @reply&.got(msg.to_s[0, 60])
          kind = complete ? SysEx.chain_kind(msg.to_a) : nil
          case kind
          when :start
            close_chain(l, partial: true) if l.chain
            l.chain = [msg]
          when :part, :end
            if l.chain
              l.chain << msg
              close_chain(l) if kind == :end
            else
              add_dump([msg])
            end
          else
            add_dump([msg])
          end
        end

        # (under @lock) Ends listener +l+'s multi-message dump (+partial+:
        # cut short by the end of the capture or a new dump).
        def close_chain(l, partial: false)
          list = l.chain
          l.chain = nil
          add_dump(list, partial: partial) if list
        end

        # (under @lock) Saves and prints +list+ (Messages) as one dump.
        def add_dump(list, partial: false)
          info = SysEx.read_chain(list) if list.length > 1 || SysEx.chain_kind(list.first.to_a)
          path = @save ? save(list, info, partial) : nil
          @paths << path if path
          @dumps << SysEx::Dump.new(messages: list, path: path)
          line = if info
                   bytes = list.sum(&:size)
                   "#{info.description}, #{list.length} messages, #{bytes} bytes#{' (CUT SHORT: no end)' if partial} from #{list.first.port}"
                 else
                   list.first.to_s
                 end
          say("sysex: #{line}#{"\n  saved #{path}" if path}")
        end

        def save(list, info, partial)
          first = list.first
          slug = info&.slug ? SysEx.clean_slug(info.slug) : first.slug
          cut = partial || !first.complete? ? (info ? '_partial' : '_incomplete') : ''
          path = @path || File.join(@dir || self.class.default_dir, "#{first.time.strftime('%Y-%m-%d_%H%M%S')}_#{slug}#{cut}.syx")
          SysEx.save(path, list.map(&:bytes).join)
        end

        # (under @lock) Moves to the state for +event+, flushes dumps in
        # progress, closes the inputs, and prints the end.
        def finish(event, error = nil)
          to = TRANSITIONS.fetch(@state)[event]
          return unless to

          unless event == :error
            @listeners.each do |l|
              l.assembler.flush.each { |b, complete| add(b, complete, l) }
              close_chain(l, partial: true)
            end
          end
          @error = error
          @state = to
          @ended = @clock.call
          @listeners.each do |l|
            l.input.close
          rescue StandardError
            nil
          end
          ExitClose.unregister(self)
          n = @messages.length
          if event == :error
            say("sysex: capture failed: #{error.class}: #{error.message}")
          elsif @reply_failure
            say("sysex: #{@reply_failure}#{n.zero? ? '' : "; #{n} message#{'s' unless n == 1} kept"}")
          elsif n == 0
            say("sysex: #{ENDINGS[to]} after #{clock(elapsed)}, nothing received")
          elsif event != :count
            say("sysex: #{ENDINGS[to]} after #{clock(elapsed)}, #{n} message#{'s' unless n == 1}")
          end
        end

        def source_names
          return @listeners.first.name if @listeners.length == 1

          "#{@listeners.length} sources"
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
