require 'json'
require 'socket'
require 'tmpdir'

module MB
  module Sound
    module MIDI
      # The MIDI bridge (midi-bridge-1, 2026-12-12): one MIDI device plugged
      # into another machine (or into the host of this container) reached
      # through a byte stream, a pipe first (`podman exec -i`), so a
      # container with no MIDI hardware can talk to that one device and
      # nothing else.  Two halves speak one line protocol:
      #
      # - the host (MIDI::Bridge::Host, `bin/midi/midi_bridge.rb PORT -- COMMAND`)
      #   opens only the named device's ports where the device is plugged
      #   in, stamps what the device sends, and checks every message sent
      #   to it against its rules (MIDI::Bridge::Policy: SysEx denied by
      #   default, firmware never);
      # - the hub (MIDI::Bridge::Hub, `midi_bridge.rb --hub`, what COMMAND
      #   runs) offers the device on this machine through a Unix socket in
      #   Bridge.dir, so any number of local processes read it and send to
      #   it.
      #
      # Here the bridged device is an ordinary MIDI port: MIDI::Ports lists
      # it as "bridge:NAME" (its own group), and MIDI::Input and
      # MIDI::Output open it by name like any port (the :bridge API;
      # ClientInput and ClientOutput below), with RtMidi-style timestamps
      # taken from the host's stamps (ClockMap).
      #
      # The protocol is the MIDI event log's (MIDI::EventLog): the host
      # writes a header line (with a "bridge" object: the protocol version,
      # the ports, the host's clock), then one event-log line per message
      # the device sent (+time+ in seconds since the host's origin, +bytes+
      # in hex, the convenience fields), so a saved link replays as a log.
      # Lines of the bridge's own carry a "bridge" key and no "bytes":
      #
      #     {"bridge":"hello","version":1,"role":"hub"}          hub -> host, once
      #     {"id":7,"time":1.5,"port":0,"bytes":"F0 ... F7",...}  a send (client -> hub -> host)
      #     {"bridge":"ok","id":7}                               the host sent it (SysEx, program changes, system messages)
      #     {"bridge":"refused","id":7,"class":"store","reason":"..."}  the host refused it
      #     {"bridge":"clients","count":2}                       hub -> host
      #     {"bridge":"device","state":"gone","reason":"..."}   host -> hub -> clients: the device's ports are gone
      #     {"bridge":"device","state":"back"}                   ... and listed again, reopened
      #     {"bridge":"bye","reason":"..."}                      either side ends
      #     {"notice":"...","time":3.2}                          for people (an event log's notice)
      #
      # Clients say {"bridge":"client","wants":"in"|"out"} first; the hub
      # answers with the host's header line.  Readers ("in") get every
      # message line; writers ("out") only their answers.
      module Bridge
        # The protocol's version (the header's "bridge" object).
        VERSION = 1

        # What port lists put before a bridged device's port names.
        PREFIX = 'bridge:'.freeze

        # Seconds a writer waits for the host's answer to a checked message.
        VERDICT_TIMEOUT = 2.0

        # Seconds a client waits for the hub's header.
        HELLO_TIMEOUT = 5.0

        # Problems with the bridge: its host refused a message (Refused),
        # it ended (Closed), or it didn't answer.
        class Error < StandardError; end

        # A message the bridge's host refused (its rules; Bridge::Policy):
        # +klass+ (a String: "store", "firmware", ...) and +reason+.
        class Refused < Error
          attr_reader :klass, :reason

          def initialize(reason, klass = nil)
            @reason = reason
            @klass = klass
            super("refused by the bridge: #{reason}")
          end
        end

        # The bridge ended (its host or hub stopped).
        class Closed < Error; end

        # What the host says while its device's ports are gone.
        DEVICE_GONE = 'the device is gone (unplugged or powered off)'.freeze

        # A send refused because the host's device is gone (its ports no
        # longer listed, or a write failed): raised at once, before a send,
        # once the hub has said so (a Refused, class "device").
        class DeviceGone < Refused
          def initialize(reason = DEVICE_GONE)
            super(reason, 'device')
          end
        end

        class << self
          # The folder of the hubs' sockets: MB_SOUND_BRIDGE_DIR, else
          # mb-sound-bridge-UID in XDG_RUNTIME_DIR or the temporary folder.
          def dir
            env = ENV['MB_SOUND_BRIDGE_DIR'].to_s
            return env unless env.empty?

            run = ENV['XDG_RUNTIME_DIR'].to_s
            File.join(run.empty? ? Dir.tmpdir : run, "mb-sound-bridge-#{Process.uid}")
          end

          # The hubs running on this machine: Hashes from their info files
          # ("in" and "out": the device's port names on the host, "socket",
          # "pid", "api": the host's MIDI API, "slug").  None in a process that
          # opens no devices.
          def hubs
            return [] if NoDevices.shut?

            Dir.glob(File.join(dir, '*.json')).sort.filter_map { |f|
              h = begin
                JSON.parse(File.read(f))
              rescue JSON::ParserError, SystemCallError
                nil
              end
              h if h.is_a?(Hash) && File.socket?(h['socket'].to_s) && alive?(h['pid'])
            }
          end

          # True if a hub runs here (so the :bridge API has ports).
          def any?
            Dir.exist?(dir) && !hubs.empty?
          end

          # Bridged port names: sources (+kind+ :input) or destinations
          # (:output), "bridge:NAME".  A hub whose host says the device is
          # gone lists nothing (a client's first look tells the truth, and a
          # surface's watch sees its port go and come back; .gone?).
          def port_names(kind)
            key = kind == :input ? 'in' : 'out'
            hubs.filter_map { |h| h[key] && h['device'] != 'gone' && "#{PREFIX}#{h[key]}" }
          end

          # True if the hub for bridged port +name+ (either direction, with
          # or without "bridge:") says its host's device is gone.
          def gone?(name)
            bare = name.to_s.delete_prefix(PREFIX)
            hubs.any? { |h| h['device'] == 'gone' && (h['in'] == bare || h['out'] == bare) }
          end

          # The hub serving port +name+ (from .port_names) for +kind+, or
          # raises Closed (DeviceGone when its host says the device is gone).
          def hub_for(name, kind)
            key = kind == :input ? 'in' : 'out'
            h = hubs.find { |x| "#{PREFIX}#{x[key]}" == name } or raise Closed, "no MIDI bridge serves #{name.inspect} (its hub ended?)"
            raise DeviceGone if h['device'] == 'gone'

            h
          end

          # True if the host answers a send of +bytes+ (a binary String)
          # with "ok" or "refused": anything but notes, controllers,
          # pressure, and bends (SysEx, program changes, system messages).
          def checked?(bytes)
            st = bytes.getbyte(0).to_i
            !(st >= 0x80 && st < 0xF0 && st & 0xF0 != 0xC0)
          end

          # Why +bytes+ (Integers) isn't one whole MIDI message, or nil.
          def malformed(bytes)
            st = bytes[0]
            return 'an empty message' if st.nil?
            return format('a message starting with a data byte (%02X)', st) if st < 0x80
            if st == 0xF0
              return 'an unfinished SysEx message (no F7 at its end)' unless bytes.last == 0xF7 && bytes.length >= 3
              return 'a SysEx message with a status byte inside' if bytes[1...-1].any? { |b| b >= 0x80 }
              return nil
            end

            want = if st < 0xF0
                     [0xC0, 0xD0].include?(st & 0xF0) ? 2 : 3
                   else
                     { 0xF1 => 2, 0xF2 => 3, 0xF3 => 2 }.fetch(st, 1)
                   end
            return 'an F7 without a SysEx message' if st == 0xF7
            return "#{bytes.length} bytes for a message of #{want} (one message per send)" if bytes.length != want
            return 'a data byte over 7F' if bytes[1..].any? { |b| b >= 0x80 }

            nil
          end

          # Reads lines from +io+ (a LineIO) until the header line arrives
          # (or +timeout+ passes: Closed).  Returns the header (a Hash).
          def await_header(io, timeout = HELLO_TIMEOUT, what: 'the bridge')
            deadline = MB::U.clock_now + timeout
            loop do
              lines = io.read_lines
              lines.each_with_index do |(h, _text), i|
                if h['type'] == 'header'
                  # (lines after the header in the same read are the link's next ones)
                  io.unread(lines[(i + 1)..])
                  return check_header(h)
                end
                raise Closed, "#{what} ended: #{h['reason']}" if h['bridge'] == 'bye'
              end
              raise Closed, "#{what} closed the connection" if io.eof?
              left = deadline - MB::U.clock_now
              raise Closed, "no answer from #{what} in #{timeout} s" if left <= 0

              io.wait_readable(left)
            end
          end

          # Raises unless +h+ is a bridge's header of a version this code reads.
          def check_header(h)
            b = h['bridge']
            unless h['format'] == EventLog::FORMAT && b.is_a?(Hash)
              raise Error, "not a MIDI bridge (its first line isn't an #{EventLog::FORMAT} header with a \"bridge\" object)"
            end
            if b['version'] != VERSION
              raise Error, "the bridge's host speaks protocol version #{b['version'].inspect}; this side reads #{VERSION} (update the older side)"
            end

            h
          end

          private

          def alive?(pid)
            return false unless pid.is_a?(Integer) && pid > 0

            Process.kill(0, pid)
            true
          rescue Errno::ESRCH
            false
          rescue Errno::EPERM
            true
          end
        end

        # JSON lines over a pair of IOs (a pipe's ends, a socket), without
        # blocking: #read_lines returns what has arrived, #write_line
        # queues and writes what the other side takes now (#flush waits for
        # the rest).
        class LineIO
          # The longest line kept (a 16 MiB SysEx dump in hex is 48 MiB).
          MAX_LINE = 64 * 1024 * 1024

          attr_reader :reader, :writer

          def initialize(reader, writer = reader)
            @reader = reader
            @writer = writer
            @in = +''.b
            @out = +''.b
            @eof = false
            @broken = false
            @back = []
          end

          # Puts +lines+ (from #read_lines) back to be read first.
          def unread(lines)
            @back = lines + @back
          end

          # True once the other side closed its end (nothing more to read).
          def eof? = @eof

          # True once writing failed (the other side is gone).
          def broken? = @broken

          # The lines that have arrived (without waiting): [[Hash, text], ...]
          # (lines that aren't JSON objects are left out).
          def read_lines
            back = @back
            @back = []
            unless @eof
              loop do
                chunk = @reader.read_nonblock(65_536, exception: false)
                break if chunk == :wait_readable
                if chunk.nil?
                  @eof = true
                  break
                end
                @in << chunk
                raise Error, "a line longer than #{MAX_LINE} bytes" if @in.bytesize > MAX_LINE && !@in.include?("\n")
              end
            end
            lines = []
            while (i = @in.index("\n"))
              text = @in.byteslice(0, i + 1)
              @in = @in.byteslice(i + 1, @in.bytesize - i - 1)
              h = begin
                JSON.parse(text)
              rescue JSON::ParserError
                nil
              end
              lines << [h, text] if h.is_a?(Hash)
            end
            back.empty? ? lines : back + lines
          rescue IOError, SystemCallError
            @eof = true
            back
          end

          # Queues +hash+ as a line (or +text+, a line already encoded) and
          # writes what the other side takes now.  False once broken.
          def write_line(hash, text = nil)
            return false if @broken

            @out << (text || "#{JSON.generate(hash)}\n").b
            flush_some
          end

          # Bytes waiting to be written.
          def pending = @out.bytesize

          # Writes what can be written now; false once broken.
          def flush_some
            until @out.empty?
              n = @writer.write_nonblock(@out, exception: false)
              break if n == :wait_writable

              @out = @out.byteslice(n, @out.bytesize - n)
            end
            true
          rescue IOError, SystemCallError
            @broken = true
            @out = +''.b
            false
          end

          # Writes everything queued, waiting up to +timeout+ seconds.
          # True when all went.
          def flush(timeout = 1.0)
            deadline = MB::U.clock_now + timeout
            until @out.empty?
              return false unless flush_some
              break if @out.empty?
              left = deadline - MB::U.clock_now
              return false if left <= 0

              @writer.wait_writable(left)
            end
            true
          rescue IOError, SystemCallError
            @broken = true
            false
          end

          # Waits up to +timeout+ seconds for something to read.
          def wait_readable(timeout)
            return true unless @back.empty? && !@in.include?("\n")

            @reader.wait_readable(timeout)
          rescue IOError
            @eof = true
            nil
          end

          def close
            [@reader, @writer].uniq.each { |io| io.close unless io.closed? }
          rescue IOError
            nil
          end
        end

        # Maps the host's stamps onto this machine's monotonic clock: a
        # message stamped +t+ seconds after the host's origin +origin+
        # (both on the host's CLOCK_MONOTONIC) arrives here at +arrival+;
        # the offset between the clocks (zero when the host and this
        # container share a kernel, plus the transport's least delay) is
        # the smallest arrival - (origin + t) seen over the last WINDOW
        # seconds (a minimum over 1 s buckets, so a drifting clock is
        # followed and a slow moment never moves the estimate up).  The
        # local time of a message is origin + t + offset; what remains,
        # arrival - local time (#residual), is the transport's jitter.
        class ClockMap
          WINDOW = 30

          # Arrival delays (arrival - origin - t, seconds) of the last
          # messages, newest last (at most KEEP), for measurements.
          KEEP = 4096

          attr_reader :origin

          def initialize(origin)
            @origin = origin.to_f
            @mins = Array.new(WINDOW)
            @bucket = nil
            @offset = nil
            @delays = []
          end

          # The local time of a message stamped +t+ that arrived at +arrival+.
          def map(t, arrival)
            d = arrival - (@origin + t)
            @delays << d
            @delays.shift if @delays.length > KEEP
            b = arrival.floor
            if @bucket != b
              # (buckets of seconds passed since the last message are stale)
              if @bucket.nil? || b - @bucket >= WINDOW
                @mins.fill(nil)
              else
                ((@bucket + 1)..b).each { |s| @mins[s % WINDOW] = nil }
              end
              @bucket = b
            end
            i = b % WINDOW
            @mins[i] = d if @mins[i].nil? || d < @mins[i]
            @offset = @mins.compact.min
            @origin + t + @offset
          end

          # The current offset estimate (seconds; nil before a message).
          def offset = @offset

          # The arrival delays kept (see KEEP).
          def delays = @delays.dup
        end

        # A bridged source for MIDI::Input (the :bridge API): reads the
        # hub's message lines in #read without waiting, with RtMidi-style
        # deltas: the differences of the host's stamps, so the spacing is
        # the host's exactly (MIDI::LiveSource places them as it does
        # RtMidi's); #clock maps the stamps onto this machine's clock and
        # keeps the arrival delays (measurements, the transport's jitter).
        class ClientInput
          attr_reader :hub, :header, :clock

          def initialize(hub)
            @hub = hub
            @sock = UNIXSocket.new(hub['socket'])
            @io = LineIO.new(@sock)
            @io.write_line({ 'bridge' => 'client', 'wants' => 'in', 'pid' => Process.pid, 'script' => File.basename($PROGRAM_NAME.to_s) })
            @io.flush(HELLO_TIMEOUT)
            @header = Bridge.await_header(@io, what: "the MIDI bridge's hub")
            @clock = ClockMap.new(@header.dig('bridge', 'clock', 'origin').to_f)
            @last = nil
            @ended = nil
            @gone = nil
            @closed = false
          end

          # The host's reason while its device is gone (Bridge::DEVICE_GONE),
          # else nil.  Messages come again when it is back, on this input.
          def device_gone = @gone

          # [[delta, bytes], ...] for the messages that arrived (see
          # MIDI::Input#read_raw); [] once the bridge ended.
          def read
            return [] if @closed || @ended

            lines = @io.read_lines
            # (after reading: every line had arrived by then, so a delay is
            # never negative, even across a pause between the two)
            now = MB::U.clock_now
            out = []
            lines.each do |h, _text|
              if (hex = h['bytes']).is_a?(String)
                t = h['time'].to_f
                @clock.map(t, now)
                out << [@last ? [t - @last, 0.0].max : 0.0, [hex.delete(' ')].pack('H*')]
                @last = t
              elsif h['bridge'] == 'bye'
                end_with(h['reason'])
              elsif h['bridge'] == 'device'
                device_state(h)
              end
            end
            end_with('the hub stopped') if @io.eof? && !@ended
            out
          end

          # Why the bridge ended (nil while it runs).
          def ended = @ended

          def dropped = 0

          # The hub's socket (readable when lines arrive; MIDI::Input#to_io).
          def to_io = @sock

          def close
            return if @closed

            @closed = true
            @io.close
          end

          def closed? = @closed

          private

          def end_with(reason)
            @ended = reason || 'the bridge ended'
            warn "MIDI bridge #{PREFIX}#{@hub['in']}: #{@ended}; no more messages from it"
          end

          def device_state(h)
            if h['state'] == 'gone'
              @gone = h['reason'] || DEVICE_GONE
              warn "MIDI bridge #{PREFIX}#{@hub['in']}: the bridge's host says #{@gone}; messages come again when it is back"
            else
              @gone = nil
              warn "MIDI bridge #{PREFIX}#{@hub['in']}: the device is back"
            end
          end
        end

        # A bridged destination for MIDI::Output (the :bridge API):
        # #send_bytes writes one message to the hub, and for a checked one
        # (Bridge.checked?: SysEx, program changes, system messages) waits
        # for the host's answer, raising Refused with the host's reason.
        class ClientOutput
          attr_reader :hub, :header

          def initialize(hub)
            @hub = hub
            @sock = UNIXSocket.new(hub['socket'])
            @io = LineIO.new(@sock)
            @io.write_line({ 'bridge' => 'client', 'wants' => 'out', 'pid' => Process.pid, 'script' => File.basename($PROGRAM_NAME.to_s) })
            @io.flush(HELLO_TIMEOUT)
            @header = Bridge.await_header(@io, what: "the MIDI bridge's hub")
            @origin = @header.dig('bridge', 'clock', 'origin').to_f
            @id = 0
            @lock = Mutex.new
            @ended = nil
            @gone = nil
            @closed = false
            @late = nil
          end

          # The host's reason while its device is gone, else nil (see
          # #send_bytes).
          def device_gone
            @lock.synchronize { take_lines }
            @gone
          end

          # Sends one message (a binary String); raises Refused, Closed, or
          # ArgumentError (not one whole message).
          def send_bytes(bytes)
            arr = bytes.bytes
            if (why = Bridge.malformed(arr))
              raise ArgumentError, "MIDI bridge: #{why}"
            end

            @lock.synchronize do
              raise IOError, 'closed MIDI bridge output' if @closed
              take_lines
              raise Closed, "the MIDI bridge to #{@hub['out']} ended: #{@ended}" if @ended
              raise DeviceGone, @gone if @gone # (at once: no send, no wait for a verdict)
              if (late = @late)
                @late = nil
                raise late
              end

              id = (@id += 1)
              line = { 'id' => id, 'time' => (MB::U.clock_now - @origin).round(6), 'port' => 0, 'bytes' => EventLog.hex(bytes) }
              @io.write_line(line.merge!(EventLog.fields(arr)))
              unless @io.flush(VERDICT_TIMEOUT)
                end_with('the hub stopped')
                raise Closed, "the MIDI bridge to #{@hub['out']} ended: #{@ended}"
              end
              wait_verdict(id) if Bridge.checked?(bytes)
            end
            nil
          end

          # Why the bridge ended (nil while it runs).
          def ended = @ended

          def close
            @lock.synchronize do
              return if @closed

              @closed = true
              @io.flush(0.2)
              @io.close
            end
          end

          def closed? = @closed

          private

          # Waits for the answer to message +id+ (see #send_bytes).
          def wait_verdict(id)
            deadline = MB::U.clock_now + VERDICT_TIMEOUT
            loop do
              v = take_lines(id)
              return if v == :ok
              raise v if v.is_a?(Refused)
              raise DeviceGone, @gone if @gone
              raise Closed, "the MIDI bridge to #{@hub['out']} ended: #{@ended}" if @ended

              left = deadline - MB::U.clock_now
              raise Error, "no answer from the MIDI bridge's host in #{VERDICT_TIMEOUT} s" if left <= 0

              @io.wait_readable(left)
            end
          end

          # Reads the lines that arrived: the answer to +id+ (:ok or a
          # Refused), else nil; answers to other messages are kept for the
          # next send (a refusal there raises).
          def take_lines(id = nil)
            found = nil
            @io.read_lines.each do |h, _text|
              case h['bridge']
              when 'ok'
                found = :ok if h['id'] == id
              when 'refused'
                e = h['class'] == 'device' ? DeviceGone.new(h['reason'] || DEVICE_GONE) : Refused.new(h['reason'].to_s, h['class'])
                h['id'] == id ? (found = e) : (@late = e unless h['class'] == 'device')
              when 'device'
                @gone = h['state'] == 'gone' ? (h['reason'] || DEVICE_GONE) : nil
              when 'bye'
                end_with(h['reason'])
              end
            end
            end_with('the hub stopped') if @io.eof? && !@ended
            found
          end

          def end_with(reason)
            @ended ||= reason || 'the bridge ended'
          end
        end
      end
    end
  end
end
