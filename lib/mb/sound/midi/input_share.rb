module MB
  module Sound
    module MIDI
      class Input
        # True if this input keeps timing messages (see #realtime?); set
        # while open (Share keeps them when any of its readers does).
        def realtime=(keep)
          @realtime = !!keep
          @input.timing = @realtime if @input.respond_to?(:timing=)
        end

        # One port per MIDI source in a process (midi-clock-flood-1): the
        # console's live inputs (`midi('x')`, `arm ..., input: 'x'`,
        # through MIDI::LiveSource) and control surfaces (`surface 'x'`)
        # open a source through .shared, so words that name the same
        # source ('KRONOS', 'mioXL Korg KRONOS') share one port instead of
        # opening another (the maintainer had three JACK ports on one
        # node, two on the same source, during a clock flood).  Each
        # opener gets a Share::Reader of its own, with #read_raw,
        # #read_raw_into, #wait_readable, and #close like an Input's: a
        # read takes everything the port has queued and hands every
        # reader its copy, waking the others through their own pipes; the
        # port closes with its last reader.  An opener whose words match
        # no source gets an Input of its own (an unconnected port, as
        # before), and so does one with no words (a port to connect to).
        module Share
          # Queue size and longest message of a shared port: the largest
          # any opener asks for (Surface::Link's).
          QUEUE_SIZE = 4096
          MAX_MESSAGE = 1 << 20

          @ports = {}
          @lock = Mutex.new

          class << self
            # A reader of the source +connect+ names (see Share), or an
            # Input of its own (see Share).  +realtime+ keeps timing
            # messages for this reader (Input's class comment).
            def open(connect: nil, api: nil, realtime: false, from_env: true, **input_options)
              connect = ENV['MIDI_DEVICE'] if from_env && ENV['MIDI_DEVICE'] && !ENV['MIDI_DEVICE'].empty?
              return Input.new(connect: connect, api: api, realtime: realtime, from_env: false, **input_options) if connect.nil?

              found_api, _index, source, = Input.find_port(connect, kind: :input, api: api)
              return Input.new(connect: connect, api: api, realtime: realtime, from_env: false, **input_options) if source.nil?

              key = [found_api, source].freeze
              @lock.synchronize {
                port = @ports[key]
                port = nil if port&.closed?
                port ||= @ports[key] = Port.new(key, Input.new(connect: source, api: found_api, from_env: false, realtime: realtime,
                                                               queue_size: QUEUE_SIZE, max_message: MAX_MESSAGE))
                port.reader(realtime)
              }
            end

            # The open shared ports (for specs and `midi_ports`-style
            # listings): { [api, source] => Port }.
            def ports
              @lock.synchronize { @ports.reject { |_, p| p.closed? } }
            end

            # (Port) Forgets +port+ once its last reader closed.
            def forget(port)
              @lock.synchronize { @ports.delete(port.key) if @ports[port.key].equal?(port) }
            end
          end

          # One open Input and its readers (see Share).
          class Port
            attr_reader :key, :input

            def initialize(key, input)
              @key = key
              @input = input
              @readers = []
              @lock = Mutex.new
            end

            # A new Reader (+realtime+: it keeps timing messages).
            def reader(realtime)
              @lock.synchronize {
                r = Reader.new(self, realtime)
                @readers << r
                keep_timing
                r
              }
            end

            # Moves what the input has queued into every reader's queue,
            # waking the readers other than +by+, and returns +by+'s
            # messages (Reader#take, under the lock).
            def drain(by)
              @lock.synchronize {
                unless @input.closed?
                  raw = @input.read_raw
                  @readers.each { |r| r.deliver(raw, wake: !r.equal?(by)) } unless raw.empty?
                end
                by.take
              }
            end

            # (Reader#close) Closes the input with its last reader.
            def release(reader)
              last = @lock.synchronize {
                @readers.delete(reader)
                keep_timing unless @readers.empty?
                @readers.empty?
              }
              return unless last

              Share.forget(self)
              @input.close
            end

            def closed? = @input.closed?

            # Readers on this port (open ones).
            def readers = @lock.synchronize { @readers.dup }

            private

            # The input keeps timing messages while a reader wants them.
            def keep_timing
              keep = @readers.any?(&:realtime?)
              @input.realtime = keep unless keep == @input.realtime?
            end
          end

          # One opener's view of a shared Port: an Input's reading methods
          # over its own queue (see Share).
          class Reader
            def initialize(port, realtime)
              @port = port
              @realtime = realtime
              @queue = []
              @carry = 0 # (dropped timing messages' RtMidi deltas)
              @timing_dropped = 0
              @closed = false
              @wake_r, @wake_w = IO.pipe
              @wake_pending = false
            end

            def realtime? = @realtime

            # (Port#drain) Takes a copy of +raw+ (messages are new Strings
            # each read, shared read-only among readers), dropping timing
            # messages unless this reader keeps them (their deltas carried,
            # as Input's C readers do); wakes this reader's waits.
            def deliver(raw, wake:)
              return if @closed

              frames = @port.input.frame_times?
              raw.each do |stamp, bytes|
                if !@realtime && Input.timing_message?(bytes)
                  @timing_dropped += 1
                  @carry += stamp unless frames
                elsif @carry != 0
                  @queue << [stamp + @carry, bytes]
                  @carry = 0
                else
                  @queue << [stamp, bytes]
                end
              end
              return unless wake && !@wake_pending && !@queue.empty?

              @wake_pending = true
              @wake_w.write_nonblock('.', exception: false)
            end

            # As Input#read_raw: this reader's messages since its last read.
            def read_raw
              clear_wake
              @port.drain(self)
            end

            # (Port#drain, under its lock) This reader's queue, emptied.
            def take
              return NO_EVENTS if @queue.empty?

              q = @queue
              @queue = []
              q
            end

            # As Input#read_raw_into.
            def read_raw_into(list)
              raw = read_raw
              i = 0
              while i < raw.length
                list[i] = raw[i]
                i += 1
              end
              i
            end

            # As Input#wait_readable: also true when another reader's read
            # left messages here.
            def wait_readable(timeout)
              return true unless @queue.empty?

              io = @port.input.to_io
              !IO.select(io ? [@wake_r, io] : [@wake_r], nil, nil, timeout).nil?
            rescue IOError, SystemCallError
              true
            end

            # This reader's wake pipe (see #wait_readable); the input's own
            # IO is the other half of a wait.
            def to_io = @wake_r

            # Timing messages kept from this reader: the input's (while no
            # reader keeps them) and this reader's own.
            def timing_dropped = (@port.input.realtime? ? 0 : @port.input.timing_dropped.to_i) + @timing_dropped

            def close
              return nil if @closed

              @closed = true
              @port.release(self)
              @wake_r.close
              @wake_w.close
              nil
            end

            def closed? = @closed || @port.closed?

            # The shared input (see Share), e.g. to compare readers' ports.
            def input = @port.input

            %i[api port connected_to frame_times? frame_rate connections dropped device_gone].each do |m|
              define_method(m) { @port.input.public_send(m) }
            end

            def to_s = "#<#{self.class.name} #{@port.input}#{' closed' if closed?}>"
            alias inspect to_s

            private

            def clear_wake
              return unless @wake_pending

              @wake_pending = false
              @wake_r.read_nonblock(64, exception: false)
            end
          end
        end

        # (see Share.open)
        def self.shared(**options) = Share.open(**options)
      end
    end
  end
end
