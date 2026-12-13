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
          def initialize(port, link_in:, link_out:, api: nil, allow: [], out: nil, err: $stderr, script: 'midi_bridge.rb', status: nil, own: false,
                         device: nil)
            @policy = Policy.new(allow)
            @err = err
            @status = status.nil? ? err.respond_to?(:tty?) && err.tty? : status
            if device
              @input, @output = device
            else
              in_port = Ports.find(port, :in, api: api, own: own)
              out_port = Ports.find(out || port, :out, api: api, own: own)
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
            @shown = 0
            @status_text = nil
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
          # link to the device, the status line.
          def step
            read_device
            read_link
            @link.flush_some
            show_status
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
            clear_status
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
                     "  from the device: #{n.(@counts[:in], 'message')}; to it: #{@counts[:out]} sent, #{@counts[:refused]} refused"]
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
            v = @policy.check(bytes)
            if v.ok
              begin
                @output.write(bytes)
              rescue StandardError => e
                return refuse(id, bytes, v.klass, "the device's port failed: #{e.message}")
              end
              @counts[:out] += 1
              @link.write_line({ 'bridge' => 'ok', 'id' => id }) if Bridge.checked?(bytes)
            else
              refuse(id, bytes, v.klass, v.reason)
            end
          end

          def refuse(id, bytes, klass, reason)
            @counts[:refused] += 1
            r = @refusals[klass]
            r[0] += 1
            r[1] = reason
            desc = bytes.getbyte(0) == 0xF0 ? SysEx.describe(bytes.bytes) : EventLog.hex(bytes)
            say "midi bridge: refused (#{klass}): #{reason}: #{desc}"
            @link.write_line({ 'bridge' => 'refused', 'id' => id, 'class' => klass.to_s, 'reason' => reason })
          end

          # Prints a line above the status line.
          def say(text)
            clear_status
            @err.puts(text)
            @shown = 0
          end

          def status_text
            [
              "midi bridge: #{@input.connected_to} (#{@input.api})",
              @connected ? 'hub up' : 'waiting for the hub',
              "#{@clients} client#{'s' unless @clients == 1}",
              "from the device #{@counts[:in]}", "to it #{@counts[:out]}", "refused #{@counts[:refused]}",
            ].join(' | ')
          end

          def show_status
            return unless @status

            now = MB::U.clock_now
            return if now - @shown < 0.5

            @shown = now
            @status_text = status_text
            @err.print("\r\e[K#{@status_text}")
            @err.flush
          end

          def clear_status
            return unless @status && @status_text

            @err.print("\r\e[K")
            @status_text = nil
          end
        end
      end
    end
  end
end
