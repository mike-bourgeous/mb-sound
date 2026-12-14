module MB
  module Sound
    module MIDI
      module Bridge
        # Turns what MIDI::Input#read_raw gives (RtMidi deltas, or JACK
        # frame times) into times on this machine's monotonic clock for
        # the bridge's host: the first message is placed at the read that
        # found it, each next one at the previous time plus its delta (so
        # the spacing is the input's own), never later than the read that
        # found it, and moved later when a read's last message would have
        # arrived before the read before it (more than +slack+ seconds:
        # the input's clock drifted from ours).
        class Stamper
          def initialize(slack: 0.002)
            @slack = slack
            @t = nil
            @frame = nil
            @since = nil
          end

          # [[seconds, bytes], ...] for +raw+ (from #read_raw) read at
          # +now+; +frames+ true for JACK frame times at +rate+.  With
          # +count+, only raw[0, count] (a list MIDI::Input#read_raw_into
          # filled, whose later entries are stale).
          def stamp(raw, now:, frames: false, rate: nil, count: nil)
            since = @since
            @since = now
            count ||= raw.length
            return raw if count == 0

            # (each entry's time written in place: the reader's entries are
            # its own Arrays, and a busy surface reads thousands a second;
            # the times replace the input's stamps)
            out = raw
            i = 0
            while i < count
              m = out[i]
              i += 1
              stamp = m[0]
              d = if frames
                    prev = @frame
                    @frame = stamp
                    prev && ((stamp - prev) & 0xFFFF_FFFF) / rate.to_f
                  else
                    @t && stamp.to_f
                  end
              t = d ? @t + d : now
              t = now if t > now
              @t = t
              m[0] = t
            end

            last = out[count - 1]
            if since && last[0] < since - @slack
              shift = since - last[0]
              i = 0
              while i < count
                out[i][0] += shift
                i += 1
              end
              @t = last[0]
            end
            out
          end
        end

        # The bridge's host half (see MIDI::Bridge; bin/midi/midi_bridge.rb
        # runs it where the device is plugged in): opens only the device's
        # two ports, writes what it sends to the link as event-log lines,
        # and sends what comes over the link to it when its Policy allows,
        # answering checked messages with "ok" or "refused" (refusals also
        # printed to +err+ and counted).
        class Host
          # Bytes queued for the link before messages from the device are
          # dropped (counted; a hub that stopped reading).
          MAX_PENDING = 16 * 1024 * 1024

          attr_reader :policy, :input, :output, :counts, :refusals, :clients, :ended

          # +port+: part of the device's port name (both directions; +out+
          # names its destination when that differs); +api+ its MIDI API;
          # +allow+ the Policy's flags; +link_in+/+link_out+ the link's
          # IOs; +err+ where people read (refusals, the status line);
          # +own+ true finds the device among this process's own JACK
          # ports too (a pretend device in specs).
          # +device+ ([input, output]: objects with MIDI::Input's and
          # MIDI::Output's methods) replaces opening +port+ (specs: an
          # RtMidi-style input that sends deltas).
          # +watch+: a callable answering whether the device is there (true,
          # false, nil for "can't tell") instead of its API's port listing
          # (specs: a device a spec unplugs).
          def initialize(port, link_in:, link_out:, api: nil, allow: [], out: nil, err: $stderr, script: 'midi_bridge.rb', status: nil, own: false,
                         device: nil, watch: nil, color: nil, clock: nil)
            @policy = Policy.new(allow)
            @err = err
            @status = status.nil? ? err.respond_to?(:tty?) && err.tty? : status
            @own = own
            @injected = !device.nil?
            if device
              @input, @output = device
            else
              open_device(port, out, api)
            end
            @in_name = @input.connected_to
            @out_name = @output.connected_to
            @api = @input.api
            @gone = nil
            @watch = PortWatch.new(@in_name, api: @api, lister: watch || (@injected ? -> { true } : nil))
            @link = LineIO.new(link_in, link_out)
            @origin = MB::U.clock_now
            @stamper = Stamper.new
            @assembler = SysEx::Assembler.new
            @format = EventFormat.new
            @counts = Hash.new(0)
            @refusals = Hash.new { |h, k| h[k] = [0, nil] }
            @clients = 0
            @connected = false
            @ended = nil
            @started = MB::U.clock_now
            @display = HostDisplay.new(err, color: color.nil? ? ColorPolicy.color?(err) : color, clock: clock) { display_header }
            @display.start if @status
            @closed = false
            @script = script
            @link.write_line(header)
          end

          # The link's first line: an event log header with the bridge's
          # "bridge" object (protocol version, role, API, ports, clock, rules).
          def header
            EventLog.header(script: @script, timing: :exact, sources: [@input.connected_to]).merge(
              'bridge' => {
                'version' => VERSION, 'role' => 'host', 'api' => @input.api.to_s,
                'in' => @input.connected_to, 'out' => @output.connected_to,
                'clock' => { 'kind' => 'monotonic', 'origin' => @origin },
                'allow' => @policy.allow,
              }
            )
          end

          # True once the hub said hello.
          def connected? = @connected

          # Why the device is gone (Bridge::DEVICE_GONE, or a write's
          # failure), or nil while it is there.
          def device_gone = @gone

          # The device watch looks at the host's next pass instead of at
          # its next second (PortWatch#look!; from any thread).  A write
          # the device's port refuses marks it gone at once without it.
          def look_now! = @watch.look!

          # Runs until the link ends, the hub says bye, or #stop (or an
          # Interrupt: the caller's).  Returns the reason it ended.
          def run
            until @ended
              step
              wait_for_input unless @ended
            end
            @ended
          end

          # Seconds the host waits for the device or the link at most (its
          # timers: the status line, the device watch).
          WAIT = 0.25

          # Waits in one IO.select for the device (MIDI::Input#to_io: its
          # reader's wake pipe) and the link (and the link's writer while
          # lines wait to go), WAIT at most; a device without an IO is
          # polled every millisecond as before (midi-wait-c-1).
          def wait_for_input
            dev = @input.respond_to?(:to_io) ? @input.to_io : nil
            return @link.wait_readable(0.001) unless dev

            IO.select([dev, @link.reader], @link.pending > 0 ? [@link.writer] : nil, nil, WAIT)
          rescue IOError, SystemCallError
            nil
          end

          # One pass: messages from the device to the link, lines from the
          # link to the device, the status line; whether the device is still
          # there (MIDI::PortWatch, once a second).
          def step
            watch_device
            read_device unless @gone
            read_link
            @link.flush_some
          end

          # Ends the run (from another thread, or before #close).
          def stop(reason = 'the host stopped')
            @ended ||= reason
          end

          # Says bye on the link (+reason+), closes the device's ports.
          # Safe to call more than once.
          def close(reason = nil)
            return if @closed

            @closed = true
            stop(reason) if reason
            @display.stop
            @link.write_line({ 'bridge' => 'bye', 'reason' => @ended || 'the host stopped' })
            @link.flush(1.0)
            begin
              @link.writer.close unless @link.writer.closed?
            rescue IOError
              nil
            end
            @output&.close
            @input&.close
          end

          # The closing summary (lines for people).
          def summary
            n = ->(c, word) { "#{c} #{word}#{'s' unless c == 1}" }
            lines = ["midi bridge: ended: #{@ended || 'stopped'}",
                     "  from the device: #{n.(@counts[:in], 'message')}; to it: #{@counts[:out]} sent, #{@counts[:refused]} refused",
                     *@display.summary]
            lines << "  #{@counts[:dropped]} messages from the device dropped (the link was full)" if @counts[:dropped] > 0
            @refusals.each { |klass, (n, reason)| lines << "    #{klass}: #{n} (#{reason})" }
            lines
          end

          private

          def read_device
            raw = @input.read_raw
            now = MB::U.clock_now
            msgs = @stamper.stamp(raw, now: now, frames: @input.frame_times?, rate: @input.frame_rate)
            msgs.each do |t, data|
              pieces = data.getbyte(0) == 0xF0 || @assembler.receiving? ? @assembler.push(data) : [[data, true]]
              pieces.each { |bytes, complete| forward(t, bytes, complete) }
            end
          end

          def forward(t, bytes, complete)
            if @link.pending > MAX_PENDING
              @counts[:dropped] += 1
              return
            end

            arr = bytes.bytes
            h = { 'time' => (t - @origin).round(6), 'port' => 0, 'bytes' => EventLog.hex(bytes) }
            h.merge!(EventLog.fields(arr, @format))
            h['complete'] = false unless complete
            @link.write_line(h)
            @counts[:in] += 1
            @display.count(HostDisplay.row_of(bytes, :from), :from)
          end

          def read_link
            @link.read_lines.each do |h, _text|
              if (hex = h['bytes']).is_a?(String)
                send_to_device(h['id'], [hex.delete(' ')].pack('H*'))
              else
                case h['bridge']
                when 'hello'
                  @connected = true
                  say "midi bridge: the hub is up (#{h['where'] || 'the other side'})"
                when 'clients'
                  @clients = h['count'].to_i
                when 'bye'
                  stop("the hub ended: #{h['reason']}")
                end
              end
            end
            stop('the link closed (the hub or its command ended)') if @link.eof? || @link.broken?
          end

          def send_to_device(id, bytes)
            return refuse(id, bytes, :device, @gone) if @gone

            v = @policy.check(bytes)
            if v.ok
              begin
                @output.write(bytes)
              rescue StandardError => e
                # (a port its API refuses a write to: gone as far as anyone
                # can tell; the watch says when it is listed and opens again)
                mark_gone("#{DEVICE_GONE}; its port refused a write: #{e.message}") if @watch.gone!
                return refuse(id, bytes, :device, @gone || DEVICE_GONE)
              end
              @counts[:out] += 1
              @display.count(HostDisplay.row_of(bytes, :to, v.klass), :to)
              @link.write_line({ 'bridge' => 'ok', 'id' => id }) if Bridge.checked?(bytes)
            else
              refuse(id, bytes, v.klass, v.reason)
            end
          end

          def refuse(id, bytes, klass, reason)
            @counts[:refused] += 1
            @display.count(HostDisplay.row_of(bytes, :to, klass), :refused)
            r = @refusals[klass]
            r[0] += 1
            r[1] = reason
            desc = bytes.getbyte(0) == 0xF0 ? SysEx.describe(bytes.bytes) : EventLog.hex(bytes)
            say "midi bridge: refused (#{klass}): #{reason}: #{desc}"
            @link.write_line({ 'bridge' => 'refused', 'id' => id, 'class' => klass.to_s, 'reason' => reason })
          end

          # The device's ports, found by name and opened (+port+ part of the
          # name, +out+ the destination's when it differs).
          def open_device(port, out, api)
            in_port = Ports.find(port, :in, api: api, own: @own)
            out_port = Ports.find(out || port, :out, api: api, own: @own)
            [in_port, out_port].each do |p|
              raise ArgumentError, "#{p.name} is a bridged port already: run the bridge where the device is plugged in" if p.api == :bridge
            end
            @input = Input.new(connect: in_port.name, api: in_port.api, from_env: false, max_message: 1 << 20)
            begin
              @output = Output.new(connect: out_port.name, api: out_port.api, same_key: :raw)
            rescue StandardError
              @input.close
              raise
            end
          end

          # The device went (its port no longer listed) or came back.
          def watch_device
            case @watch.poll
            when :gone then mark_gone(DEVICE_GONE)
            when :back then device_back
            end
          end

          def mark_gone(reason)
            @gone = reason
            @counts[:gone] += 1
            say "midi bridge: #{reason}: #{@in_name}; sends are refused until it is back"
            @link.write_line({ 'bridge' => 'device', 'state' => 'gone', 'reason' => reason })
            return if @injected

            # (its ports closed: the API's subscription to a dead port goes)
            [@output, @input].each do |io|
              io.close
            rescue StandardError
              nil
            end
          end

          def device_back
            unless @injected
              begin
                open_device(@in_name, @out_name, @api)
              rescue StandardError => e
                say "midi bridge: #{@in_name} is listed again but did not open (#{e.message}); trying again"
                @watch.gone!
                return
              end
            end
            @gone = nil
            @stamper = Stamper.new
            @assembler = SysEx::Assembler.new
            say "midi bridge: the device is back: #{@in_name}"
            @link.write_line({ 'bridge' => 'device', 'state' => 'back' })
          end

          # Prints a line above the status table (HostDisplay).
          def say(text)
            @status ? @display.say(text) : @err.puts(text)
          end

          # The status table's header parts (from the painter's thread).
          def display_header
            up = ((MB::U.clock_now - @started) / 60).floor
            [
              "#{@in_name} (#{@api})",
              @gone ? (@gone == DEVICE_GONE ? 'DEVICE GONE (unplugged or powered off)' : "DEVICE GONE: #{@gone.delete_prefix("#{DEVICE_GONE}; ")}") : nil,
              @connected ? 'hub up' : 'waiting for the hub',
              "#{@clients} client#{'s' unless @clients == 1}",
              "up #{up} min",
              "allow #{@policy.allow.empty? ? 'the defaults' : @policy.allow.join(',')}",
            ].compact
          end
        end
      end
    end
  end
end
