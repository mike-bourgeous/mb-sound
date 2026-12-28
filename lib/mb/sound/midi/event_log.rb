require 'json'
require 'time'

module MB
  module Sound
    module MIDI
      # MIDI event logs: what a MIDI monitor saw, saved one JSON object per
      # line (.jsonl) for people, scripts, and agents to read and analyze,
      # and read back as a MIDI Source that replays the same bytes at the
      # same times (midi-port-list-1, 2026-12-12; the maintainer asked for
      # "a useful format that midi_events could save for you or a subagent
      # to parse and analyze").  `bin/midi/midi_events.rb --save FILE.jsonl`
      # writes one; `bin/midi/midi_events.rb FILE.jsonl` replays it.
      #
      # Line 0 is the header:
      #
      #     {"type":"header","format":"mb-sound MIDI event log","version":1,
      #      "script":"midi_events.rb","timing":"exact","rate":48000,
      #      "sources":["pads:out"],"start":"2026-12-12T15:04:05-07:00",
      #      "mb_sound":"0.12.0.usegit","git":"0378027"}
      #
      # ("sources" is null and "names" false when names were left out: port
      # names can be private.)  Then, in the order they arrived, one line
      # per raw event, a decoded parameter, or a notice:
      #
      #     {"time":0.104,"frame":5000,"port":0,"bytes":"B0 07 64","ch":1,"kind":"cc","number":7,"value":100,"name":"Volume"}
      #     {"time":0.25,"port":0,"bytes":"F0 7E 7F 06 01 F7","kind":"sysex","length":6}
      #     {"derived":true,"time":0.271,"ch":1,"kind":"nrpn","number":151,"msb":1,"lsb":23,"value":8192,"from":[3,4,5,6]}
      #     {"derived":true,"time":0.3,"ch":1,"kind":"nrpn","number":2,"msb":0,"lsb":2,"value":null,"step":1,"from":[7,8,9]}
      #     {"notice":"clock stopped","time":1.5}
      #
      # +time+ is seconds since the reading started, as the shortest
      # decimal that reads back to the same Float, read back as that
      # decimal (0.1 is 1/10); +exact+ ("617/48000") is added when the
      # event's time (a Rational) isn't exactly that decimal.  +frame+ is
      # the JACK frame it arrived at (live JACK input only).  +port+ indexes
      # the header's sources.  +bytes+ is the whole message in hex (a SysEx
      # message too, however long).  The rest is for convenience, as the
      # monitor's rows show it: +ch+ counted from 1, +kind+, +number+ (a
      # controller's, a note's (C4 = 60), a program's counted from 1),
      # +value+ (a velocity, a controller value, a bend from -8192, ...),
      # +name+.  Derived lines are decoded parameters (MIDI::ParamDecoder:
      # RPNs, NRPNs, 14-bit pairs) with +from+, the line numbers (0-based,
      # the header being 0) of the controllers on their channel that made
      # them (+step+: an increment's or decrement's signed size, +value+
      # null when none was known; +bits+ 7: a parameter that has only sent
      # MSBs, +value+ then MSB * 128); replays ignore them and decode again.  Notices are what the
      # monitor said (realtime messages summarized, forwarding); realtime
      # messages themselves are only in a log made with --realtime.
      #
      # A log cut short (Ctrl-C, a crash) is valid up to its last whole line.
      module EventLog
        FORMAT = 'mb-sound MIDI event log'.freeze
        VERSION = 1

        # Controllers that select and set RPNs and NRPNs (Data Entry MSB and
        # LSB, increment, decrement, NRPN and RPN numbers).
        PARAM_CCS = [6, 38, 96, 97, 98, 99, 100, 101].freeze

        # Kept controller lines per channel waiting for a decoded parameter
        # (older ones drop).
        PENDING = 32

        # True if +path+ names an event log (a .jsonl file).
        def self.path?(path)
          path.is_a?(String) && path.downcase.end_with?('.jsonl')
        end

        # The convenience fields of a log line for +bytes+ (Integers):
        # "ch", "kind", "number", "value", "name", "length", as the
        # monitor's rows show them (MIDI::EventFormat).
        def self.fields(bytes, format = EventFormat.new)
          kind, ch, _n, name, _v = format.decode(bytes)
          h = {}
          h['ch'] = ch if ch
          h['kind'] = kind || 'unknown'
          st = bytes[0]
          number = value = nil
          if st < 0xF0
            case st & 0xF0
            when 0x80, 0x90
              number = bytes[1]
              value = bytes[2]
              name = EventFormat::NOTES[bytes[1] & 127]
            when 0xA0, 0xB0 then number = bytes[1]; value = bytes[2]
            when 0xC0 then number = bytes[1] + 1
            when 0xD0 then value = bytes[1]
            else value = (bytes[2].to_i << 7 | bytes[1].to_i) - 8192
            end
          else
            case st
            when 0xF0 then h['length'] = bytes.length; name = nil
            when 0xF1, 0xF3 then value = bytes[1]
            when 0xF2 then value = bytes[2].to_i << 7 | bytes[1].to_i
            end
          end
          h['number'] = number if number
          h['value'] = value if value
          h['name'] = name if name && !name.empty?
          h
        end

        # A log's header line (a Hash; see Writer#initialize for the
        # arguments), for writers of their own (the MIDI bridge's link
        # starts with one).
        def self.header(script: nil, timing: nil, rate: nil, sources: [], names: true, start: Time.now, git: nil)
          sources = Array(sources)
          header = { 'type' => 'header', 'format' => FORMAT, 'version' => VERSION, 'script' => script,
                     'timing' => timing&.to_s, 'rate' => rate }
          if names
            header['sources'] = sources
          else
            header['sources'] = nil
            header['source_count'] = sources.length
            header['names'] = false
          end
          header['start'] = start.iso8601(3)
          header['mb_sound'] = MB::Sound::VERSION
          header['git'] = git if git
          header
        end

        # Hex text of +bytes+ (a String): "B0 07 64".
        def self.hex(bytes)
          bytes.unpack1('H*').upcase.scan(/../).join(' ')
        end

        # Writes an event log line by line (each line flushed as written, so
        # a log cut short is valid up to its last line).  Never replaces a
        # file (Internal.create_free: FILE-2.jsonl if FILE.jsonl is taken).
        #
        #     log = MIDI::EventLog::Writer.create('faders.jsonl', script: 'x', timing: :exact, rate: 48000, sources: ['pads:out'])
        #     log.event(e)         # a raw Event (with bytes); returns its line number
        #     log.derived(e)       # a decoded parameter Event (+type+ :param)
        #     log.notice('clock stopped', 1.5)
        #     log.close
        class Writer
          # The path written (may differ from the one asked for).
          attr_reader :path

          # Lines written so far (the next line's number).
          attr_reader :lines

          # Creates a log at +path+ (or the first free name like it) with
          # +header+ (see #initialize).
          def self.create(path, **header)
            io, used = Internal.create_free(path)
            new(io, path: used, **header)
          end

          # Writes the header to +io+: +script+, +timing+ (:exact, :asap,
          # or :file), +rate+ (the frames' sample rate, or nil), +sources+
          # (names, the +port+ of event lines indexing them), +names+ false
          # to leave the sources' names out, +start+ (a Time), and +git+
          # (a commit, or nil).
          def initialize(io, path: nil, script: nil, timing: nil, rate: nil, sources: [], names: true, start: Time.now, git: nil)
            @io = io
            @path = path
            @lines = 0
            @format = EventFormat.new
            @pending_rn = Hash.new { |h, k| h[k] = [] }
            @pending14 = Hash.new { |h, k| h[k] = [] }
            write(EventLog.header(script: script, timing: timing, rate: rate, sources: sources, names: names, start: start, git: git))
          end

          # Writes a raw Event +e+ (one with bytes) that arrived on source
          # +port+ (an index into the header's sources), at JACK +frame+ if
          # known.  Returns its line number.
          def event(e, frame: nil, port: 0)
            bytes = e.bytes.bytes
            h = time_fields(e.time)
            h['frame'] = frame if frame
            h['port'] = port
            h['bytes'] = EventLog.hex(e.bytes)
            h.merge!(EventLog.fields(bytes, @format))
            line = write(h)
            follow(bytes, line)
            line
          end

          # Writes a decoded parameter Event +e+ (+type+ :param), with the
          # line numbers of the controllers that made it.  Returns its line
          # number.
          def derived(e)
            pv = e.param
            ch = e.channel
            from = pv.kind == :cc14 ? @pending14.delete([ch, pv.msb]) : @pending_rn.delete(ch)
            h = { 'derived' => true }.merge!(time_fields(e.time))
            h['ch'] = ch + 1 if ch
            h['kind'] = pv.kind.to_s
            h['number'] = pv.number
            h['msb'] = pv.msb
            h['lsb'] = pv.lsb
            h['value'] = pv.value # (null for a step of a parameter with no known value)
            h['bits'] = 7 if pv.respond_to?(:seven_bit?) && pv.seven_bit? && !pv.value.nil?
            h['step'] = pv.step if pv.step
            h['from'] = from || []
            write(h)
          end

          # Writes a notice (+text+ at +time+ seconds).  Returns its line
          # number.
          def notice(text, time)
            write({ 'notice' => text.to_s }.merge!(time_fields(time)))
          end

          # Closes the file.  Safe to call more than once.
          def close
            @io.close unless @io.closed?
            nil
          end

          def closed? = @io.closed?

          private

          def time_fields(time)
            t = time.to_r
            f = t.to_f
            h = { 'time' => f }
            # (the decimal written reads back as that Rational, or exact says it)
            # (Rational#to_s: "958027/3000000", data for JSON readers, not Ruby)
            h['exact'] = t.to_s if Rational(f.to_s) != t
            h
          end

          # Remembers controller lines a decoded parameter may come from.
          def follow(bytes, line)
            st = bytes[0]
            return unless st & 0xF0 == 0xB0 && bytes.length >= 3

            ch = st & 15
            n = bytes[1]
            list = if PARAM_CCS.include?(n)
                     @pending_rn[ch]
                   elsif n < 64
                     @pending14[[ch, n & 31]]
                   end
            return unless list

            list << line
            list.shift(list.length - PENDING) if list.length > PENDING
          end

          def write(hash)
            @io.write(JSON.generate(hash), "\n")
            @io.flush
            n = @lines
            @lines += 1
            n
          end
        end
      end

      # Replays a MIDI event log (MIDI::EventLog) as a Source: its raw
      # events with their times and bytes, in the order they were written,
      # as a FileSource does a MIDI file (so scripts that read files, like
      # bin/midi/midi_events.rb and the charts, replay logs the same way and
      # end at the log's end).  Derived and notice lines are skipped (a
      # Stream decodes parameters again); a last line cut short is ignored.
      #
      #     MB::Sound::MIDI::Stream.for('faders.jsonl')
      #     MB::Sound::MIDI::EventLogSource.new('faders.jsonl').header['sources']
      class EventLogSource < FileSource
        # The log's header (a Hash), and its path.
        attr_reader :header, :path

        # True if the log's last line was cut short (and left out).
        def cut?
          @cut
        end

        # Reads the log at +path+; +:loop+ repeats it as FileSource does.
        def initialize(path, loop: false)
          @path = path.to_s
          @cut = false
          @header = nil
          events = []
          index = 0
          text = File.read(@path, encoding: Encoding::UTF_8)
          lines = text.split("\n", -1)
          last = lines.length - 1
          lines.each_with_index do |line, n|
            next if line.empty?

            begin
              h = JSON.parse(line)
              raise JSON::ParserError, 'not an object' unless h.is_a?(Hash)
            rescue JSON::ParserError => e
              # (a log cut short ends in a partial line)
              if n == last
                @cut = true
                next
              end
              raise ArgumentError, "#{@path}:#{n + 1}: not a line of an event log (#{e.message})"
            end

            if n == 0
              raise ArgumentError, "#{@path} isn't an #{EventLog::FORMAT} (no header line)" unless h['type'] == 'header' && h['format'] == EventLog::FORMAT
              @header = h.freeze
              next
            end
            next if h['derived'] || h.key?('notice') || !h['bytes'].is_a?(String)

            time = h['exact'] ? Rational(h['exact']) : Rational(h['time'].to_s)
            bytes = [h['bytes'].delete(' ')].pack('H*')
            Event.parse_all(bytes, time: time).each do |ev|
              events << [ev, index]
              index += 1
            end
          end
          raise ArgumentError, "#{@path} is empty" unless @header

          @midi_file = nil
          @tempo_map = nil
          @loop = !!loop
          @offset = 0r
          @events = events.sort_by { |ev, i| [ev.time, i] }.map(&:first).freeze
          @duration = @events.empty? ? 0r : @events.last.time
          @content_end = @duration
          raise ArgumentError, "Cannot loop a MIDI event log with no length (#{@path})" if @loop && @duration <= 0

          @node_type_name = "MIDI Log #{File.basename(@path)}"
          @position = nil
          @generation = @jumped_at = nil
          @jump_pending = nil
          @chase = nil
          @sounding = nil
          @music_end = nil
          @notes = nil
        end

        # The log's notes (see FileSource#notes).
        def notes
          @notes ||= NoteList.notes(EventLogSource.new(@path), end_time: @duration).each(&:freeze).freeze
        end
      end
    end
  end
end
