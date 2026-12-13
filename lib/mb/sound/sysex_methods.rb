module MB
  module Sound
    # The console's `sysex` command: receive SysEx dumps (patches, banks,
    # control surface presets) from hardware into .syx files without
    # blocking the console, look at them in hex, change them, and send them
    # back, paced, waiting for the device's replies where it gives them
    # (MIDI::SysEx, MIDI::SysExCapture, MIDI::SysExSend; design note
    # midi.md, SysEx).
    module SysExMethods
      # What `sysex` returns: the commands, and the capture's and send's
      # status lines when printed.
      class Console
        # Sends whose pacing alone takes longer than this many seconds run in
        # the background (so do sends that wait for replies).
        FOREGROUND_LIMIT = 0.2

        # Seconds `sysex.dump` waits for a device by default.
        DUMP_TIMEOUT = 60

        # Seconds `sysex.request` waits in all by default: nil, a backstop by
        # what is asked (MIDI::ReplyWait.backstop_for: 60 s, 600 s for
        # :all), the answer being waited for message by message
        # (MIDI::ReplyWait: the first within 2 s, each next within 1 s).
        REQUEST_TIMEOUT = nil

        # What `sysex` prints before anything happened: the lines to type
        # first.
        NOTHING_YET = <<~TEXT.chomp.freeze
          sysex: nothing captured yet.  Start with:
            sysex.ports              the MIDI sources (any part of a name works below)
            sysex.dump 'BCF2000'     waits for one dump from the device (start it there), returns it
            bcf = sysex.device('BCF2000')   then bcf.dump, bcf.request(:preset), bcf.transmit(x)
          help :sysex for more
        TEXT

        def initialize
          @capture = nil
          @send = nil
          @outputs = {}
        end

        # Listens for SysEx in the background and saves each dump to a .syx
        # file as it arrives (never replacing a file; a dump a registered
        # reader knows as several messages, like a control surface's preset
        # sent one text line per message, goes in one file), printing what
        # came from which MIDI port.  +from+: nil listens on every MIDI
        # source; part of a source's name (any case) listens on every
        # source matching it; an Integer on that source (its index in the
        # names sysex.ports returns).  Ends after +timeout+ seconds (nil: never), +count+
        # dumps (nil: no limit), or `sysex.stop`.  +path+ names the first
        # file (later ones get -2, -3, ...); by default files go in +dir+,
        # else tmp/sysex/ of the main checkout (the handoff inbox), named by
        # date, time, and what the dump is.  +api+ picks the MIDI API
        # (:alsa, :jack, :core).  +request+ (bytes, e.g.
        # `SQ80::SysEx.request(:program)`, or a name a registered reader
        # knows for the device +to+ names, e.g. :preset) is sent to the MIDI
        # destination +to+ once listening, for instruments that answer
        # dump requests.  Returns the console (printed as the status line).
        #
        #     sysex.capture                    # every source, 60 s
        #     sysex.capture 'USB', timeout: 300, count: 1
        #     sysex                            # status
        #     sysex.stop
        def capture(from = nil, timeout: MIDI::SysExCapture::DEFAULT_TIMEOUT, count: nil, path: nil, dir: nil, api: nil, request: nil, to: nil,
                    announce: nil)
          if @capture&.listening?
            puts "#{@capture.status.sub('sysex: listening', 'sysex: already listening')}"
            return self
          end
          raise ArgumentError, 'sysex.capture: request: needs to: (the MIDI destination to send it to)' if request && to.nil?

          asked = request
          request = MIDI::SysEx.request(to, request) if request.is_a?(Symbol) || request.is_a?(Integer)
          backstop = MIDI::ReplyWait.backstop_for(asked)
          @capture = MIDI::SysExCapture.start(from, api: api, timeout: timeout || (request && backstop), count: count, path: path, dir: dir)
          names = @capture.sources
          shown = names.length > 6 ? names.first(6) + ["... (#{names.length - 6} more)"] : names
          puts announce ? format(announce, shown.join(', ')) : "sysex: listening on #{shown.join(', ')}"
          if request
            # (the answer may come within a cycle: listen on a live link first)
            puts 'sysex: the capture input did not connect in time; asking anyway' unless @capture.wait_connected
            @capture.expect_reply("the answer to #{asked.is_a?(Symbol) || asked.is_a?(Integer) ? asked.inspect : 'the request'}", backstop: timeout || backstop)
            transmit(request, to: to, api: api)
          end
          self
        end

        # The request every MIDI device that implements the Universal
        # Identity Request answers (F0 7E 7F 06 01 F7: any device ID).
        IDENTITY_REQUEST = [0xF0, 0x7E, 0x7F, 0x06, 0x01, 0xF7].freeze

        # Asks the device behind +to+ who it is and listens on +from+
        # (default: the same name) for +timeout+ seconds: the Universal
        # Identity Request, plus the identity request of the device's
        # registered reader (a B-Control unit answers its own, not the
        # universal one).  Checks the route both ways without changing
        # anything on the device.  Prints what came back, or what to try;
        # returns the answers (MIDI::SysEx::Messages; [] for none).
        #
        #     sysex.probe to: 'BCF2000'
        #     sysex.probe to: 'BCF2000', api: :alsa
        def probe(to:, from: nil, api: nil, timeout: 2)
          bytes = IDENTITY_REQUEST.dup
          reader = MIDI::SysEx.reader_for_port(to)
          if reader&.request
            begin
              bytes = reader.request.call(:identity) + bytes
            rescue ArgumentError
              nil
            end
          end
          if @capture&.listening?
            puts @capture.status.sub('sysex: listening', 'sysex: a capture is listening; sysex.stop first. It listens')
            return []
          end

          @capture = MIDI::SysExCapture.start(from || to, api: api, timeout: timeout, save: false)
          route = MIDI::Input.singleton_class::API_NAMES.fetch(api || MIDI::Input.api(nil), api.to_s)
          puts "sysex: probe: asking #{to.inspect} who it is (#{route}); listening on #{@capture.sources.join(', ')} for #{timeout} s"
          @capture.wait_connected
          transmit(bytes, to: to, api: api, replies: false)
          out = @outputs[[to, api]]
          @capture.wait(timeout + 1)
          got = @capture.messages
          if got.empty?
            hint = out ? "  #{no_reply_hint(out, from || to, probe: false).sub(/\Anothing came back, so the message may not have reached the device\.  /, '').sub(/\A\w/, &:upcase)}" : ''
            puts "sysex: probe: no answer within #{timeout} s.  The request may not have reached the device, or it doesn't answer identity requests.#{hint}"
          else
            puts "sysex: probe: #{got.length} answer#{'s' unless got.length == 1} through #{route}: the route works both ways"
          end
          got
        end

        # Waits for one dump from a device, at the prompt, and returns it
        # (a MIDI::SysEx::Dump: prints one line per dump; `.hex`,
        # `.preset`, `.save`): press the device's dump button (or start its
        # dump from its menus) after typing this.  +from+ as for #capture;
        # +count+ dumps (an Array of them when more than one).  Saved to
        # the handoff inbox as #capture does.  Gives up after +timeout+
        # seconds (returning nil); Ctrl-C stops it.
        #
        #     d = sysex.dump 'BCF'        # then EDIT + PRESET < on the unit
        #     d.hex
        def dump(from = nil, timeout: DUMP_TIMEOUT, count: 1, path: nil, api: nil)
          capture(from, timeout: timeout, count: count, path: path, api: api,
                  announce: "sysex: waiting for a dump from %s (start it on the device; Ctrl-C stops)")
          finish_wait(timeout, count)
        end

        # Sends a dump request to a device and waits for its answer, at the
        # prompt (see #dump).  +what+: the request's bytes, or a name the
        # device's registered reader knows (e.g. :preset, 3, :identity for
        # a B-Control unit; +options+ go to it; +kind+ names the reader when
        # the port name doesn't find it).  +to+ is the device's MIDI
        # destination, +from+ its source (default: the same name).
        #
        #     sysex.request :preset, to: 'BCF'
        #     sysex.request SQ80::SysEx.request(:program), to: 'USB'
        def request(what, to:, from: nil, timeout: REQUEST_TIMEOUT, count: 1, path: nil, api: nil, kind: nil, **options)
          bytes = what.is_a?(Symbol) || what.is_a?(Integer) ? MIDI::SysEx.request(kind || to, what, **options) : what
          timeout ||= MIDI::ReplyWait.backstop_for(what)
          capture(from || to, timeout: timeout, count: count, path: path, api: api, request: bytes, to: to,
                  announce: "sysex: asked #{to} for #{what.is_a?(Symbol) || what.is_a?(Integer) ? what.inspect : 'a dump'}; listening on %s")
          finish_wait(timeout, count)
        end

        # A handle for one device: its name (part of its MIDI port names,
        # as for #capture) and API remembered, so dumps, requests, and sends
        # don't repeat them (Device).  +kind+ names the registered reader
        # for named requests (found from the port name when nil, e.g.
        # BCF2000 ports find the B-Control reader).
        #
        #     bcf = sysex.device('BCF')
        #     p = bcf.request(:preset).preset
        #     p.fader(2).nrpn = [1, 23]
        #     bcf.transmit p
        def device(name, api: nil, kind: nil)
          Device.new(self, name, api: api, kind: kind)
        end
        alias dev device

        # Stops the capture and any send in progress (keeping what
        # arrived).  Returns the console.
        def stop
          @capture&.stop
          @send&.stop
          self
        end

        # Waits until the capture and any send end (each at most +seconds+;
        # nil for no limit), for scripts.  Returns the console.
        def wait(seconds = nil)
          @capture&.wait(seconds)
          @send&.wait(seconds)
          self
        end

        # The messages of the latest capture (MIDI::SysEx::Messages; each
        # prints one line, `.hex` shows its bytes, `.decode` gives programs,
        # `.save(path)` writes it).
        def messages
          @capture ? @capture.messages : []
        end

        # The dumps of the latest capture (MIDI::SysEx::Dumps, one per file
        # saved: a multi-message dump together, other messages one each).
        def dumps
          @capture ? @capture.dumps : []
        end

        # The last message received, or nil.
        def last
          messages.last
        end

        # The files the latest capture wrote.
        def paths
          @capture ? @capture.paths : []
        end

        # The latest send (MIDI::SysExSend; prints its status), or nil.
        def sending = @send

        # Prints the MIDI sources a capture can listen on (+direction+ :in),
        # or the destinations sends go to (:out), grouped by device
        # (MIDI::Ports.grouped), and returns their full names: the index
        # of a source in that Array is what `capture(from: 2)` takes (the
        # order of SysExCapture.sources; this process's own ports left
        # out).  +api+ as for #capture.
        def ports(direction = :in, api: nil)
          unless %i[in out].include?(direction)
            raise ArgumentError, "sysex.ports lists :in (sources) or :out (destinations) (got #{direction.inspect})"
          end

          rows = if direction == :in
                   begin
                     MIDI::SysExCapture.sources(nil, api: api)
                   rescue MIDI::Ports::NotFound
                     []
                   end
                 else
                   MIDI::Ports.list(:out, api: api).reject(&:own)
                 end
          if rows.empty?
            puts "  (no MIDI #{direction == :in ? 'sources' : 'destinations'})"
          else
            MIDI::Ports.grouped(rows).print
          end
          rows.map(&:name)
        end

        # The messages of the .syx file at +path+ (a MIDI::SysEx::Dump: one
        # line per dump; `.programs`/`.preset` decode them, e.g. SQ-80
        # programs that print their panel values, a B-Control preset to
        # edit; `.hex`; `.save(path)`).
        def load(path)
          MIDI::SysEx.load(path)
        end

        # Sends SysEx to the MIDI destination whose name contains +to+ (an
        # index works too; see MIDI::Output): +source+ is a .syx file name,
        # a Dump or Message, bytes (an Array or binary String), or an object
        # that makes its own (a BControl::Preset; +store+ asks it to store
        # itself in that memory slot).  Each message goes out whole; between
        # messages the send waits +gap+ seconds (default 20 ms; none when
        # the device replies) and, with +rate+ (bytes per second; 3125 is a
        # MIDI cable's speed), the time the message takes at that rate.
        # Messages a registered reader says the device answers (a B-Control
        # unit answers every BCL line) wait for the reply on the source
        # +from+ (default: the name +to+) at most +reply_timeout+ seconds,
        # and an error reply stops the send, naming the line (+replies+
        # false skips this).  Short sends finish before returning; longer
        # ones run in the background with a status line (`sysex`).  The
        # output stays open for the next send (`sysex.close`).  Returns the
        # send (MIDI::SysExSend; prints its status).
        #
        #     sysex.transmit 'tmp/sysex/patch.syx', to: 'USB'
        #     sysex.transmit 'bank.syx', to: 'USB', gap: 0.1, rate: 3125
        #     sysex.transmit SQ80::SysEx.request(:program), to: 'USB'
        def transmit(source, to:, api: nil, gap: nil, rate: nil, from: nil, replies: true,
                     reply_timeout: MIDI::SysExSend::DEFAULT_REPLY_TIMEOUT, store: nil)
          source = with_store(source, store) if store
          list = MIDI::SysEx.messages(source)
          raise ArgumentError, 'sysex.transmit: no SysEx messages (F0 ... F7) to send' if list.empty?

          incomplete = list.reject(&:complete?)
          raise ArgumentError, "sysex.transmit: #{incomplete.length} message(s) have no F7 (incomplete); not sent" unless incomplete.empty?

          if @send&.sending?
            puts @send.status.sub('sysex: sending', 'sysex: already sending')
            return @send
          end

          out = midi_output(to, api)
          handshake, input = replies ? replies_for(list, from || to, api) : nil
          if input && !input.wait_connected
            input.close
            raise ArgumentError, "sysex.transmit: the reply input from #{input.connected_to} did not connect within #{MIDI::ConnectionWait::CONNECT_TIMEOUT} s (replies: false sends without waiting for them)"
          end
          gap ||= handshake ? 0 : MIDI::SysExSend::DEFAULT_GAP
          background = !handshake.nil? || MIDI::SysExSend.pacing_time(list, gap: gap, rate: rate) > FOREGROUND_LIMIT
          @send = MIDI::SysExSend.new(list, output: out, to: out.connected_to || out.port, gap: gap, rate: rate,
                                      handshake: handshake, input: input, reply_timeout: reply_timeout,
                                      thread: background, no_reply_hint: (no_reply_hint(out, from || to) if handshake))
          @send.run unless background
          @send
        end

        # Closes the outputs #transmit opened, once JACK has sent what they
        # still queue (MIDI::Output#drain: closing a JACK port drops it, and
        # a send that doesn't wait for replies ended with its last message
        # still queued; midi-stack-1).  Returns nil.
        def close
          @outputs.each_value do |o|
            o.drain if o.respond_to?(:drain) && !o.closed?
            o.close
          end
          @outputs.clear
          nil
        end

        # The capture's status line, and the latest send's.
        def status
          lines = [@capture ? @capture.status : NOTHING_YET]
          lines << @send.status if @send
          lines.join("\n")
        end
        alias to_s status

        def inspect = status
        def pretty_print(q) = q.text(status)

        private

        # The MIDI output for +to+ (kept open for the next send), its
        # connection live before anything is written (ConnectionWait).
        def midi_output(to, api)
          key = [to, api]
          out = @outputs[key]
          return out if out && !out.closed?

          out = MIDI::Output.new(connect: to, api: api, same_key: :raw)
          unless out.wait_connected
            out.close
            raise ArgumentError, "sysex.transmit: the MIDI output to #{out.connected_to} did not connect within #{MIDI::ConnectionWait::CONNECT_TIMEOUT} s"
          end
          @outputs[key] = out
        end

        # What to try when a device never answers the first message sent
        # through +out+ (replies expected from the source +from+): the
        # other route on Linux when this one is JACK (PipeWire's Midi-Bridge
        # carries JACK programs' MIDI to hardware through UMP; a BCF2000
        # took a preset through ALSA while the JACK route reached nothing,
        # 2026-12-12), a probe, and sending without replies.
        def no_reply_hint(out, from, probe: true)
          gone = out.respond_to?(:device_gone) && out.device_gone
          return "the bridge's host says #{gone}: switch it on or plug it in; the bridge opens it again by itself" if gone

          tries = []
          if out.api == :jack && alsa_available?
            bridge = out.connected_to.to_s.include?('Midi-Bridge') ? " (#{out.connected_to.to_s.split(':').first} is PipeWire's bridge to hardware)" : ''
            tries << "the ALSA route: --api alsa, or api: :alsa in the console#{bridge}"
          end
          tries << "sysex.rb probe --to #{from.to_s.inspect} (asks the device who it is)" if probe
          tries << 'sysex.rb ports (the names)'
          tries << '--no-replies (replies: false) to send without waiting' if probe
          "nothing came back, so the message may not have reached the device.  Try #{tries.join('; ')}"
        end

        # True if RtMidi's ALSA sequencer answers here (Linux with
        # /dev/snd/seq).
        def alsa_available?
          return false unless MIDI::Input.respond_to?(:apis) && MIDI::Input.apis.include?(:alsa)

          MIDI::Input.port_names(:alsa, :output)
          true
        rescue FastMIDI::Error, StandardError
          false
        end

        # [handshake, input] when a registered reader says the device
        # answers +list+'s messages and a source matches +name+; else nil
        # (saying why when there is no source).
        def replies_for(list, name, api)
          reader = MIDI::SysEx.readers(MIDI::SysEx.manufacturer_id(list.first.to_a)).find(&:handshake)
          return nil unless reader

          hs = reader.handshake
          return nil unless list.any? { |m| !hs.respond_to?(:expects_reply?) || hs.expects_reply?(m.to_a) }

          port = begin
            MIDI::SysExCapture.sources(name, api: api).first
          rescue ArgumentError
            nil
          end
          unless port
            puts "sysex: no MIDI source matches #{name.inspect}, so the #{reader.name} replies can't be checked; sending with gaps instead (from: names the source)"
            return nil
          end

          input = MIDI::Input.new(connect: port.index || port.name, api: port.api, queue_size: 8192,
                                  max_message: MIDI::SysExCapture::MAX_MESSAGE, from_env: false)
          [hs, input]
        end

        # +source+ made to store itself in memory slot +store+.
        def with_store(source, store)
          obj = source.respond_to?(:to_sysex) ? source : (source.preset if source.respond_to?(:preset))
          unless obj.respond_to?(:to_sysex) && obj.method(:to_sysex).parameters.any? { |_, n| n == :store }
            raise ArgumentError, "sysex.transmit: store: needs something that can store itself (a B-Control preset: dump.preset), not #{source.class}"
          end

          obj.to_sysex(store: store)
        end

        # Waits for the capture's dumps; returns the dump (or +count+ of
        # them), or nil if none came.  Ctrl-C stops the capture.
        def finish_wait(timeout, count)
          done = false
          @capture.wait(timeout && timeout + MIDI::SysExCapture::GRACE + 1)
          done = true
          got = @capture.dumps
          return nil if got.empty?

          count == 1 ? got.first : got
        ensure
          @capture.stop unless done
        end
      end

      # One device for `sysex` commands: the part of its MIDI port names
      # (+name+) and +api+, so its dumps, requests, and sends don't repeat
      # them; `kind` is the registered reader (MIDI::SysEx.register) that
      # knows its requests by name (found from the port name, or given).
      #
      #     bcf = sysex.device('BCF')
      #     d = bcf.dump                 # then EDIT + PRESET < on the unit
      #     p = bcf.request(:preset).preset
      #     bcf.transmit p, store: 3
      class Device
        attr_reader :name, :api, :reader

        def initialize(console, name, api: nil, kind: nil)
          raise ArgumentError, "A device is named by part of its MIDI port names (got #{name.inspect})" unless name.is_a?(String) || name.is_a?(Regexp)

          @console = console
          @name = name
          @api = api
          @reader = MIDI::SysEx.reader_for_port(kind || name)
          if kind && @reader.nil?
            names = MIDI::SysEx.all_readers.map(&:name)
            raise ArgumentError, "No SysEx reader named #{kind.inspect} (readers: #{names.join(', ')})"
          end
        end

        # The name of the registered reader, or nil.
        def kind = @reader&.name

        # Waits for a dump the device sends (its dump button) and returns
        # it (see Console#dump).
        def dump(timeout: Console::DUMP_TIMEOUT, count: 1, path: nil)
          @console.dump(@name, timeout: timeout, count: count, path: path, api: @api)
        end

        # Asks the device for +what+ (a name its reader knows, e.g.
        # :preset, or the request's bytes) and returns the answer (see
        # Console#request).
        def request(what = :preset, timeout: Console::REQUEST_TIMEOUT, count: 1, path: nil, **options)
          if (what.is_a?(Symbol) || what.is_a?(Integer)) && !@reader&.request
            raise ArgumentError, "#{self}: no reader knows requests by name here; give the request's bytes (or kind:)"
          end

          @console.request(what, to: @name, from: @name, timeout: timeout, count: count, path: path, api: @api, kind: @reader, **options)
        end

        # Sends +source+ to the device (see Console#transmit; replies come
        # back on the device's own source).
        def transmit(source, **options)
          @console.transmit(source, to: @name, from: @name, api: @api, **options)
        end
        alias tx transmit

        # Lists the device's MIDI sources and destinations, grouped by
        # device (MIDI::Ports.grouped).  Returns nil.
        def ports
          { 'in' => :in, 'out' => :out }.each do |label, dir|
            rows = MIDI::Ports.list(dir, api: @api).reject(&:own).select { |p| match?(p.name) }
            if rows.empty?
              puts "  #{label}: (none)"
            else
              puts "  #{label}:"
              MIDI::Ports.grouped(rows).print(indent: 4)
            end
          end
          nil
        end

        def to_s
          "sysex device #{@name.inspect}#{" (#{@api})" if @api}#{@reader ? ", #{@reader.name}" : ''}: .dump, .request#{@reader&.request ? '(:preset ...)' : '(bytes)'}, .transmit(x), .ports"
        end
        alias inspect to_s
        def pretty_print(q) = q.text(to_s)

        private

        def match?(port) = @name.is_a?(Regexp) ? @name.match?(port) : port.downcase.include?(@name.downcase)
      end

      class << self
        # The console's one Console.
        def console
          @console ||= Console.new
        end

        # Stops any capture and send and forgets the console (specs).
        def reset
          @console&.stop
          @console&.close
          @console = nil
        end
      end

      # SysEx dumps from hardware: `sysex.dump 'name'` waits for one and
      # returns it; `sysex.device('name')` keeps a device for dump, request,
      # and transmit.  More: `sysex.capture` receives dumps in the
      # background (each dump saved to a .syx file in tmp/sysex/, never
      # replacing one), `sysex.request :preset, to: 'name'`
      # asks a device for one, `sysex` prints the status, `sysex.stop` ends
      # it, `sysex.load(path)` reads a file back (`.programs` decodes
      # SQ-80 programs, `.preset` a B-Control preset; `.hex` shows the
      # bytes, `a.diff(b)` what differs), `sysex.transmit(x, to:)` sends,
      # paced, `sysex.device('name')` keeps a device's name for all of
      # these, `sysex.ports` lists the MIDI sources.
      #
      #     sysex.capture 'USB', timeout: 300   # then send the dump from the instrument
      #     sysex.last.decode.first             # an SQ-80 program's panel values
      #     sysex.load('tmp/sysex/x.syx').programs
      #     bcf = sysex.device('BCF'); p = bcf.request(:preset).preset
      def sysex
        SysExMethods.console
      end
    end
  end
end
