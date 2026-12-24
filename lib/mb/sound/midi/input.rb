require 'tempfile'

module MB
  module Sound
    module MIDI
      # Live MIDI input: JACK MIDI ports on the script's one JACK client (with
      # its audio ports; see MB::Sound::Jack and FastAudio::JackMIDIInput) when
      # a JACK server answers (jackd, or PipeWire's JACK), else RtMidi (the
      # fast_midi C extension; MB::Sound::FastMIDI::Input): CoreMIDI on
      # macOS, the ALSA sequencer on Linux.  A C thread queues messages and
      # #read_raw polls them (once per audio buffer, from MIDI::LiveSource),
      # so no Ruby code runs on a MIDI thread, and no JACK server is ever
      # started.
      #
      # By default the input is a port for other programs (DAWs, keyboards'
      # software, qjackctl, qpwgraph, aconnect, Audio MIDI Setup) to connect
      # to: midi_in on JACK, else a virtual port named after the script (see
      # DeviceOutput.client_name).  With +:connect+ (or MIDI_DEVICE), it also
      # connects to the first MIDI source whose name contains it (or to that
      # index; see .ports), searching the other API's ports too (see
      # .find_port).
      #
      # Environment variables take precedence:
      #   MIDI_API=jack        API: core (macOS), alsa or jack (Linux); by
      #                        default JACK when a JACK server answers
      #                        (jackd, or PipeWire's JACK), else ALSA;
      #                        bridge for a device bridged from another
      #                        machine (MIDI::Bridge)
      #   MIDI_DEVICE=name     a source to connect to instead of a virtual port
      #
      # Timing messages (MIDI time code quarter frames 0xF1, clock 0xF8,
      # tick 0xF9, active sensing 0xFE; .timing_message?) are dropped as
      # they arrive, in the C thread, unless +realtime: true+ keeps them
      # (the MIDI monitor scripts' --realtime): nothing in mb-sound follows
      # an external clock, and a clock flood (12,000 a second from a MIDI
      # loop, midi-clock-flood-1) would otherwise cost Ruby work per
      # message, fill the history captures read, and be logged into takes
      # one line per message.  Start, continue, stop, song position, and
      # reset pass.  #timing_dropped counts what was dropped.
      #
      # Example:
      #     input = MB::Sound::MIDI::Input.new(connect: 'Launchkey')
      #     input.read_raw  # => [[0.0, "\x90<d"], [0.012, "\x80<\x00"]] (RtMidi deltas)
      class Input
        include ConnectionWait

        # The status bytes of timing messages (see the class comment and
        # .timing_message?).
        TIMING_STATUSES = [0xF1, 0xF8, 0xF9, 0xFE].freeze

        class << self
          # True if +bytes+ (a String of one MIDI message, or an Array of
          # bytes) is a timing message an input drops unless it keeps them
          # (see the class comment): the Ruby mirror of the C inputs'
          # filter (mb_midi_timing_message in mb_midi_read.h), for inputs
          # without a C reader (a bridged device), MIDI::LiveSource reading
          # stand-ins, and the Session's MIDI inputs.
          def timing_message?(bytes)
            status = bytes.is_a?(String) ? bytes.getbyte(0) : bytes[0]
            status == 0xF8 || status == 0xFE || status == 0xF1 || status == 0xF9
          end

          # True once an input has warned about a repeated JACK cycle.
          attr_accessor :repeats_reported

          # The MIDI APIs available: RtMidi's (:core, :alsa) plus :jack (the
          # shared JACK client, loaded at run time) except on macOS, where
          # CoreMIDI covers everything; plus :bridge while a MIDI bridge's
          # hub runs here (MIDI::Bridge).
          def apis
            rtmidi = FastMIDI.compiled_apis - [:jack]
            list = RUBY_PLATFORM =~ /darwin/ ? rtmidi : rtmidi + [:jack]
            Bridge.any? ? list + [:bridge] : list
          end

          # The MIDI API to use for +api+, MIDI_API, or the platform default
          # (see the class comment).
          def api(api = nil)
            api = ENV['MIDI_API'] if ENV['MIDI_API'] && !ENV['MIDI_API'].empty?
            return api.to_s.delete_prefix(':').to_sym if api

            if apis.include?(:jack) && apis.include?(:alsa)
              DeviceOutput.jack_running? ? :jack : :alsa
            else
              apis.first
            end
          end

          # Names of the MIDI sources (+kind+ :input) or destinations
          # (:output) on +api+.  JACK lists open the shared client.
          def port_names(api, kind)
            if api == :bridge
              Bridge.port_names(kind)
            elsif api == :jack
              Jack.open
              flags = kind == :input ? FastAudio::JACK_PORT_IS_OUTPUT : FastAudio::JACK_PORT_IS_INPUT
              FastAudio.jack_ports(nil, true, flags)
            else
              client = DeviceOutput.client_name
              rtmidi_quietly { kind == :input ? FastMIDI.input_ports(api, client) : FastMIDI.output_ports(api, client) }
            end
          end

          # Finds the first MIDI port +connect+ names (part of its name, a
          # Regexp, or every word of it, as MIDI::Ports.matching; or, in
          # the first API searched, its index): sources for +kind+
          # :input, destinations for :output.  Without an explicit +api+ or
          # MIDI_API, ports of the other compiled APIs are searched after the
          # default one: ALSA sequencer ports (hardware that plain jackd
          # doesn't bridge) when JACK is the default, and JACK only when a
          # JACK server answers (DeviceOutput.jack_running?).
          #
          # Returns [api, index, name, {api => [names]}] (index and name nil
          # when nothing matched; api is then the default API).
          def find_port(connect, kind:, api: nil)
            lists = {}
            search_apis(api).each_with_index do |a, i|
              names = begin
                port_names(a, kind)
              rescue FastMIDI::Error, FastAudio::Error
                # e.g. no ALSA sequencer device; the other APIs may still work
                raise if i == 0 && search_apis(api).length == 1
                []
              end
              lists[a] = names

              index = nil
              index = Integer(connect) if i == 0 && (connect.is_a?(Integer) || connect.to_s =~ /\A\d+\z/)
              # (Ports' tiers: a Regexp, the text, every word; a whole-name
              # match first; fixes-24)
              index ||= Ports.index_in(names, connect.is_a?(Regexp) ? connect : connect.to_s, api: a, direction: kind == :input ? :in : :out)
              return [a, index, names[index], lists] if index && index < names.length
            end

            [lists.keys.first, nil, nil, lists]
          end

          # Runs the block (RtMidi calls) with the process's stderr (file
          # descriptor 2) captured, since RtMidi and ALSA print their errors
          # there: a FastMIDI::Error raised by the block is raised again
          # with that text in its message (one line, instead of a wall of
          # ALSA and RtMidi messages for every attempt when there is no MIDI
          # device; the looper persona, 2026-10-13), and on success the text
          # is printed after all.  Other threads' output to stderr in the
          # meantime is held until the block returns.
          def rtmidi_quietly(&block)
            Internal.quiet_stderr(FastMIDI::Error, &block)
          rescue FastMIDI::Error => e
            raise unless e.respond_to?(:stderr_summary)

            detail = e.stderr_summary
            message = e.message.sub(" (see RtMidi's message above)", '')
            raise FastMIDI::Error, detail.empty? ? message : "#{message}: #{detail}"
          end

          # Formats the port lists from .find_port for error messages:
          # grouped by device, each port once across APIs
          # (MIDI::Ports.error_list).
          def port_list(lists, kind: :input)
            Ports.error_list(Ports.rows_of(lists, kind == :input ? :in : :out))
          end

          # The APIs' names in messages.
          API_NAMES = { jack: 'JACK', alsa: 'ALSA', core: 'CoreMIDI', bridge: 'bridge' }.freeze

          # What .open_live prints while an input waits for a connection:
          # the port to connect to and its API, then +sources+ (Port rows)
          # grouped by device (MIDI::Ports::Listing; midi-port-list-1) and
          # an example command line, +command+ given a text that finds one
          # source alone; one short line when there are no sources.
          def waiting_notice(port, api, sources, command: $PROGRAM_NAME, width: Ports::Listing.width, color: ColorPolicy.color?)
            virtual = port.end_with?(' (virtual)')
            where = "Waiting for MIDI on #{port.delete_suffix(' (virtual)')} (#{API_NAMES.fetch(api, api.to_s)}#{', virtual' if virtual})"
            return "#{where}\nNo MIDI sources found; connect one to that port." if sources.empty?

            listing = Ports::Listing.new(sources)
            example = listing.example
            [
              where,
              'Connect a source to that port, or pass part of a name:',
              '',
              *listing.lines(width: width, color: color),
              *(example ? ['', "  e.g. #{command} #{Ports::Listing.shell_word(example)}"] : []),
            ].join("\n")
          end

          # Lists the names of the MIDI sources that an input can connect to.
          def ports(api: nil)
            port_names(self.api(api), :input)
          end

          # Opens an input for a script: connected to +connect+ (part of a
          # source's name) if given, else a virtual port, and prints what it
          # reads: "Reading live MIDI from NAME (JACK; Ctrl-C quits)" when
          # connected, else the waiting notice (.waiting_notice), a blank
          # line, and "Reading live MIDI (Ctrl-C quits)".  +note+ adds a
          # word to that line's parentheses (the charts' "all channels");
          # +color+ (default ColorPolicy.color?) colors the notice;
          # +realtime+ keeps timing messages (see the class comment).  The
          # one wording of the bin/midi scripts' first lines (.reading_text;
          # a file's is "Reading MIDI from PATH").
          def open_live(connect = nil, note: nil, color: nil, realtime: false)
            input = new(connect: connect, realtime: realtime)
            if input.connected_to
              puts reading_text(input.connected_to, api: input.api, note: note)
            else
              sources = begin
                Ports.list(:in, api: input.api).reject(&:own)
              rescue FastMIDI::Error, FastAudio::Error
                []
              end
              puts waiting_notice(input.port, input.api, sources, color: color.nil? ? ColorPolicy.color? : color)
              puts
              puts reading_text(nil, note: note)
            end
            input
          end

          # The line a bin/midi script prints for what it reads: "Reading
          # MIDI from PATH" for a +file+, "Reading live MIDI from NAME
          # (JACK; Ctrl-C quits)" for a live source by +name+, "Reading live
          # MIDI (Ctrl-C quits)" for a port waiting for one; +note+ joins
          # the parentheses ("all channels").  "Ctrl-C quits" only inside
          # MB::Sound::CtrlC.quits, which makes it true (midi-ctrl-c-1).
          def reading_text(name, api: nil, note: nil, file: nil)
            return "Reading MIDI from #{file}#{" (#{note})" if note}" if file

            parts = [(API_NAMES.fetch(api, api.to_s) if name && api), note, ('Ctrl-C quits' if CtrlC.armed?)].compact
            return "Reading live MIDI#{" from #{name}" if name}" if parts.empty?
            "Reading live MIDI#{" from #{name}" if name} (#{parts.join('; ')})"
          end

          private

          # The default API, then (without an explicit choice) the others.
          def search_apis(api)
            chosen = self.api(api)
            return [chosen] if api || (ENV['MIDI_API'] && !ENV['MIDI_API'].empty?)

            others = apis - [chosen]
            others.delete(:jack) unless DeviceOutput.jack_running?
            [chosen, *others]
          end
        end

        attr_reader :api, :port_name, :connected_to

        # Opens MIDI input (see the class comment).  +:connect+ is a source
        # index or part of a source's name (nil to only wait for
        # connections); +:port_name+ names our port (default: midi_in, or
        # midi_in_2 etc. on JACK if taken; the script's name for CoreMIDI
        # virtual sources); +:queue_size+ messages are kept between reads.
        # +:max_message+ is the longest message RtMidi input returns
        # (FastMIDI::Input; default 64 KiB; longer ones are dropped and
        # counted by #dropped); JACK input keeps messages up to 64 KiB.
        # +:from_env+ false ignores MIDI_DEVICE (for a caller that already
        # chose the source, e.g. MIDI::SysExCapture).  +:realtime+ true
        # keeps timing messages (clock, active sensing, MIDI time code; see
        # the class comment), which are dropped by default.
        def initialize(connect: nil, port_name: nil, api: nil, queue_size: 1024, max_message: nil, from_env: true, realtime: false)
          @api = self.class.api(api)
          @realtime = !!realtime
          @timing_dropped = 0 # (a bridged input's; the C readers count their own)
          @wake_io = nil
          @wake_src = nil
          connect = ENV['MIDI_DEVICE'] if from_env && ENV['MIDI_DEVICE'] && !ENV['MIDI_DEVICE'].empty?
          client = DeviceOutput.client_name

          index = nil
          if connect
            found_api, index, @connected_to, lists = self.class.find_port(connect, kind: :input, api: api)
            if index
              @api = found_api
            else
              # Like the old JACK input: open an unconnected port that can be
              # wired later (e.g. with qpwgraph) instead of failing.
              warn "No MIDI source matches #{connect.inspect}; opening an unconnected port.  Sources:\n#{self.class.port_list(lists)}" unless NoDevices.unsaid?
              connect = nil
            end
          end

          @queue_bytes = queue_size * 16
          @jack_generation = nil
          if @api == :jack
            @port_name = port_name || Jack.port_names('midi_in', 1, numbered: false).first
            @input = FastAudio::JackMIDIInput.new(client, @port_name, @queue_bytes)
            @rate = Jack.info[:sample_rate].to_f
            @jack_generation = Jack.generation
            FastAudio.jack_connect(@connected_to, @input.port_name) if @connected_to
          elsif @api == :bridge
            raise ArgumentError, 'a bridged MIDI device has no virtual port: name the device (connect:)' unless @connected_to

            @port_name = @connected_to
            @input = Bridge::ClientInput.new(Bridge.hub_for(@connected_to, :input))
          else
            @port_name = port_name || (@api == :core && connect.nil? ? client : 'midi_in')
            @input = self.class.rtmidi_quietly { FastMIDI::Input.new(@api, client, index, @port_name, queue_size, max_message) }
          end
          @input.timing = @realtime if @input.respond_to?(:timing=)

          DeviceOutput.track(self, true)
        end

        # Returns the messages received since the last read with their
        # timestamps as the API gives them (for MIDI::LiveSource): on JACK
        # (#frame_times?), [[frame, bytes], ...] with absolute JACK frame
        # times (JACK's 32-bit frame counter, which wraps; #frame_rate
        # frames per second); with RtMidi,
        # [[delta, bytes], ...] with each message's time in seconds after the
        # previous message received (across reads; 0 for the first message
        # since opening).  Never waits.
        def read_raw
          return drop_timing(@input.read) if @api == :bridge
          return @input.read unless @api == :jack

          events = @input.read(false)
          warn_repeats if @input.repeated != 0
          events
        rescue FastAudio::Error
          raise unless reconnect_needed?

          # Nothing arrives while the JACK server is gone (Reconnector
          # reopens the port)
          Reconnector.stopped(self)
          NO_EVENTS
        end

        NO_EVENTS = [].freeze

        # Like #read_raw, into +list+ (an Array the caller keeps and passes
        # again): list[0, count] are the messages, [time, bytes] each, and
        # count is returned.  The pairs and Strings +list+ already holds are
        # reused (FastMIDI::Input#read_into, FastAudio::JackMIDIInput
        # #read_into), so a poll allocates nothing, idle or busy, once
        # +list+ has grown to a read's length; entries past count are
        # stale.  Copy a String to keep it.  A bridged input (no C reader)
        # stores its new pairs in +list+.
        def read_raw_into(list)
          return copy_into(list, read_raw) unless @input.respond_to?(:read_into)

          n = @input.read_into(list)
          warn_repeats if @api == :jack && @input.repeated != 0
          n
        rescue FastAudio::Error
          raise unless reconnect_needed?

          Reconnector.stopped(self)
          0
        end

        # True if this input keeps timing messages (+:realtime+; see the
        # class comment).
        def realtime?
          @realtime
        end

        # Timing messages dropped so far (see the class comment).
        def timing_dropped
          case @api
          when :jack then @input.stats[:timing]
          when :bridge then @timing_dropped
          else @input.respond_to?(:timing_dropped) ? @input.timing_dropped : 0
          end
        end

        # +raw+ without its timing messages unless this input keeps them
        # (a bridged input; the C readers drop them themselves).
        def drop_timing(raw)
          return raw if @realtime || raw.empty?

          kept = raw.reject { |_, bytes| self.class.timing_message?(bytes) }
          @timing_dropped += raw.length - kept.length
          kept
        end
        private :drop_timing

        # (see #read_raw_into)
        def copy_into(list, raw)
          i = 0
          while i < raw.length
            list[i] = raw[i]
            i += 1
          end
          i
        end
        private :copy_into

        # True if this input has to #reopen to receive again: its JACK port
        # went with a shared client that the server dropped (Reconnector).
        # RtMidi inputs (ALSA sequencer, CoreMIDI) don't depend on an audio
        # server.
        def reconnect_needed?
          @api == :jack && !@input.closed? && (Jack.lost? || @jack_generation != Jack.generation)
        end

        # Opens the same JACK port again on the shared client (which must
        # be open again; Reconnector makes the port's old connections).
        # Messages queued in the old port are gone.  Returns self.
        def reopen
          return self unless @api == :jack

          old = @input
          @input = FastAudio::JackMIDIInput.new(DeviceOutput.client_name, @port_name, @queue_bytes)
          @input.timing = @realtime
          @rate = Jack.info[:sample_rate].to_f
          @jack_generation = Jack.generation
          old.close
          self
        end

        # Messages lost before #read_raw: too long for RtMidi's buffer (see
        # +:max_message+), or (JACK) too long or with the queue full.
        def dropped
          @api == :jack ? @input.stats[:dropped] : @input.dropped
        end

        # For a bridged input: the bridge's host's reason while its device is
        # gone (Bridge::DEVICE_GONE), else nil (always nil for other APIs).
        def device_gone = @input.respond_to?(:device_gone) ? @input.device_gone : nil

        # True if #read_raw gives JACK frame times, false for RtMidi deltas.
        def frame_times?
          @api == :jack
        end

        # The rate of #read_raw's JACK frame times (the JACK server's sample
        # rate), or nil for RtMidi.
        def frame_rate
          @rate
        end

        # This input's port: the full JACK name (client:port), or a
        # description of the RtMidi port.
        def port
          return @port_name if @api == :bridge

          @api == :jack ? (@input.port_name || "#{Jack.client_name}:#{@port_name}") : "#{DeviceOutput.client_name}:#{@port_name} (virtual)"
        end

        # The sources this input is connected to.
        # On JACK these are its live connections (including any made in
        # qpwgraph etc.), or the port itself while unconnected.
        def connections
          if @api == :jack
            live = @input.closed? ? [] : Jack.connections(@input.port_name)
            return live.empty? ? [port] : live
          end

          [@connected_to || port]
        end

        # Closes the port.  Safe to call more than once.
        def close
          @input.close
          @wake_io = nil # (never closed here: the C reader owns its pipe)
          DeviceOutput.track(self, false)
          nil
        end

        # An IO that becomes readable when a message arrives (midi-wait-c-1:
        # the C reader's wake pipe, FastMIDI::Input#wake_fd and
        # FastAudio::JackMIDIInput#wake_fd; a bridged input's socket), for
        # IO.select beside other IOs; nil for an input without one (then
        # poll).  Empty it by reading (#read_raw, #read_raw_into).
        def to_io
          src = @input
          return @wake_io if @wake_io && @wake_src.equal?(src)

          @wake_src = src
          @wake_io = if src.respond_to?(:wake_fd)
                       IO.for_fd(src.wake_fd, autoclose: false)
                     elsif src.respond_to?(:to_io)
                       src.to_io
                     end
        rescue FastAudio::Error, IOError, SystemCallError
          @wake_io = nil
        end

        # Waits up to +timeout+ seconds for a message (without polling where
        # #to_io has an IO; else sleeps +timeout+).  True when something may
        # be there to read.
        def wait_readable(timeout)
          io = to_io
          unless io
            sleep(timeout)
            return true
          end
          !io.wait_readable(timeout).nil?
        rescue IOError, SystemCallError
          true # (a closed or reopened reader: read and see)
        end

        def closed?
          @input.closed?
        end

        def to_s
          "#<#{self.class.name} #{@api} #{connections.first}#{' closed' if closed?}>"
        end
        alias inspect to_s

        private

        # Says once per process that JACK ran a cycle twice for an input
        # (the input received its messages once; see Jack.info).
        def warn_repeats
          return if Input.repeats_reported

          Input.repeats_reported = true
          skipped = Jack.info&.dig(:skipped_cycles)
          warn "JACK ran a cycle twice for MIDI input #{port}: the server is asynchronous and this " \
            "client was late, so its #{@input.repeated} repeated messages were dropped.  The " \
            "#{skipped || 'unknown number of'} cycles it skipped lost whatever arrived in them.  " \
            '`jackd --sync` or a lighter load avoids this (MB::Sound::Jack.info counts them).'
        end
      end
    end
  end
end
