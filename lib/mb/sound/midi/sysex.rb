module MB
  module Sound
    module MIDI
      # System Exclusive messages: patch and bank dumps, requests, anything
      # a device sends between F0 and F7.  Hardware-agnostic: who made a
      # message comes from its manufacturer ID (MANUFACTURERS), and readers
      # for one device family (SQ80::SysEx) register a description and a
      # decoder for their messages with .register.
      #
      #     dump = MIDI::SysEx.load('patch.syx')  # a Dump: prints one line per message
      #     dump.programs                         # decoded programs (registered readers)
      #     MIDI::SysEx.save('copy.syx', dump)    # never overwrites: copy-2.syx if taken
      #
      # MIDI::SysExCapture receives them from live MIDI inputs (the console's
      # `sysex.capture`; SysExMethods).
      module SysEx
        # Manufacturer IDs (one byte, or three starting with 0) and names, for
        # descriptions.  Not complete: other IDs print as hex.
        MANUFACTURERS = {
          [0x01] => 'Sequential',
          [0x04] => 'Moog',
          [0x06] => 'Lexicon',
          [0x07] => 'Kurzweil',
          [0x0F] => 'Ensoniq',
          [0x10] => 'Oberheim',
          [0x18] => 'E-mu',
          [0x40] => 'Kawai',
          [0x41] => 'Roland',
          [0x42] => 'Korg',
          [0x43] => 'Yamaha',
          [0x44] => 'Casio',
          [0x47] => 'Akai',
          [0x7D] => 'non-commercial',
          [0x7E] => 'universal non-real-time',
          [0x7F] => 'universal real-time',
          [0x00, 0x00, 0x0E] => 'Alesis',
          [0x00, 0x20, 0x29] => 'Novation',
          [0x00, 0x20, 0x32] => 'Behringer',
          [0x00, 0x20, 0x33] => 'Access',
          [0x00, 0x20, 0x3C] => 'Elektron',
          [0x00, 0x20, 0x6B] => 'Arturia',
          [0x00, 0x21, 0x09] => 'Native Instruments',
        }.freeze

        # The longest message the Assembler and the files keep (16 MiB).
        MAX_BYTES = 16 * 1024 * 1024

        # A complete message: F0, data bytes (0x00-0x7F), F7.
        COMPLETE = /\A\xF0[\x00-\x7F]*\xF7\z/n

        class FormatError < ArgumentError; end

        # A reader registered for one manufacturer's messages (see .register).
        Reader = Data.define(:id, :name, :describe, :decode, :slug, :header, :chain, :read_chain, :request, :handshake, :ports, :classify)

        # What Reader#read_chain returns for a multi-message dump: a
        # +description+ (one line), a file-name +slug+ (or nil), and the
        # decoded +objects+ (e.g. a preset; an Array, maybe empty).
        ChainInfo = Data.define(:description, :slug, :objects)

        @readers = {}

        class << self
          # Registers a reader for messages with manufacturer ID +id+ (an
          # Integer or Array of bytes) named +name+: +describe+ is called
          # with a message's bytes (an Array) and returns a short
          # description (or nil if it doesn't know the message), +decode+
          # returns the message's decoded objects (e.g. programs; an Array,
          # maybe empty), and +slug+ returns a short file-name part (or
          # nil).  Each Proc may raise; the message is then described
          # generically.  A later registration for the same ID and name
          # replaces the earlier one.
          #
          # Optional, for devices with more to say (see BControl):
          # +header+ returns a message's header fields for hex views
          # ([[offset, length, label], ...], or nil); +chain+ says where a
          # message stands in a dump sent as several messages (:start,
          # :part, :end, or nil for a message of its own; see .group), and
          # +read_chain+ reads such a dump (Arrays of bytes) into a
          # ChainInfo; +request+ returns the bytes asking the device for
          # something by name (`request.call(:preset, **options)`);
          # +handshake+ is an object whose #reply?(sent, received) and
          # #error(sent, received) (Arrays of bytes) let a send wait for the
          # device's acknowledgment of each message (MIDI::SysExSend);
          # +ports+ is a Regexp matching the device's MIDI port names, so a
          # device handle (`sysex.device`) knows its reader.  +classify+
          # says what a message would do to the device, for the MIDI
          # bridge's rules (MIDI::Bridge::Policy): called with the bytes
          # and a Hash the caller keeps per device (for state across a
          # chain), it returns :read (asks for data, changes nothing),
          # :upload (into the device's working memory), :store, :recall,
          # :global (settings of the whole device), :select, :firmware,
          # :other (a message of the device's the rules don't know), or nil
          # (not this reader's).
          def register(id, name, describe:, decode: nil, slug: nil, header: nil, chain: nil, read_chain: nil,
                       request: nil, handshake: nil, ports: nil, classify: nil)
            id = Array(id)
            list = (@readers[id] ||= [])
            list.reject! { |r| r.name == name }
            list << Reader.new(id: id, name: name, describe: describe, decode: decode, slug: slug, header: header,
                               chain: chain, read_chain: read_chain, request: request, handshake: handshake, ports: ports,
                               classify: classify)
            nil
          end

          # What SysEx +bytes+ (Integers) would do to a device (see
          # .register's +classify+): :identity for the universal identity
          # request, a registered reader's class, else :unknown.  +state+
          # is a Hash the caller keeps for each reader (by its name).
          def classify(bytes, state = {})
            return :identity if bytes.length == 6 && bytes[1] == 0x7E && bytes[3] == 0x06 && bytes[4] == 0x01 && bytes[5] == 0xF7

            readers(manufacturer_id(bytes)).each do |r|
              next unless r.classify

              k = begin
                r.classify.call(bytes, (state[r.name] ||= {}))
              rescue StandardError
                nil
              end
              return k if k
            end
            :unknown
          end

          # The readers registered for manufacturer ID +id+ (an Array).
          def readers(id)
            @readers.fetch(Array(id), [])
          end

          # Every registered reader.
          def all_readers = @readers.values.flatten

          # The reader whose +ports+ Regexp matches the MIDI port name
          # +port+, or whose name is +port+ (any case, ignoring spaces and
          # dashes); nil if none.
          def reader_for_port(port)
            key = port.to_s.downcase.delete(' -_')
            all_readers.find { |r| r.name.downcase.delete(' -_/') == key } ||
              all_readers.find { |r| r.ports&.match?(port.to_s) }
          end

          # Where +bytes+ (an Array) stands in a multi-message dump, by its
          # registered reader (see .register): :start, :part, :end, or nil
          # (a message of its own).
          def chain_kind(bytes)
            readers(manufacturer_id(bytes)).each do |r|
              next unless r.chain

              kind = begin
                r.chain.call(bytes)
              rescue StandardError
                nil
              end
              return kind if kind
            end
            nil
          end

          # The reader that knows the multi-message dump starting with
          # +bytes+ (an Array), or nil.
          def chain_reader(bytes)
            readers(manufacturer_id(bytes)).find { |r| r.read_chain && r.chain && (r.chain.call(bytes) rescue nil) }
          end

          # What the registered reader says about the multi-message dump
          # +list+ (Arrays of bytes, or Messages): a ChainInfo, or nil.
          def read_chain(list)
            list = list.map { |m| m.is_a?(Message) ? m.to_a : m }
            r = list.first && chain_reader(list.first)
            return nil unless r

            r.read_chain.call(list)
          rescue StandardError
            nil
          end

          # +messages+ (Messages) in dumps: each multi-message dump a
          # registered reader recognizes (.chain_kind; e.g. a control
          # surface's preset sent one text line per message) together, every
          # other message on its own, in the order their first messages
          # came.  A dump cut short (a new start, or the end of the list)
          # stays a group of its own.  Returns an Array of Arrays.
          def group(messages)
            groups = []
            open = nil
            messages.each do |m|
              kind = chain_kind(m.to_a)
              case kind
              when :start
                open = [m]
                groups << open
              when :part, :end
                if open
                  open << m
                else
                  groups << [m]
                end
                open = nil if kind == :end
              else
                groups << [m]
              end
            end
            groups
          end

          # The bytes asking a device for +what+ (a Symbol, e.g. :preset),
          # from the reader registered as +reader+ (a Reader, or a name for
          # .reader_for_port).  Raises ArgumentError naming the readers that
          # take requests when none fits.
          def request(reader, what, **options)
            r = reader.is_a?(Reader) ? reader : reader_for_port(reader)
            unless r&.request
              names = all_readers.select(&:request).map(&:name)
              raise ArgumentError, "No SysEx reader with named requests for #{reader.inspect} (readers with requests: #{names.join(', ')}); give the request's bytes instead"
            end

            r.request.call(what, **options)
          end

          # The manufacturer ID of +bytes+ (an Array starting with F0): one
          # byte, or three when the first is 0.  Nil if too short.
          def manufacturer_id(bytes)
            return nil if bytes.length < 2
            return bytes[1, 3] if bytes[1] == 0 && bytes.length >= 4

            [bytes[1]]
          end

          # The manufacturer's name (MANUFACTURERS) or its ID in hex.
          def manufacturer(bytes)
            id = manufacturer_id(bytes)
            return 'no manufacturer' unless id

            MANUFACTURERS[id] || "manufacturer #{id.map { |b| format('%02X', b) }.join(' ')}"
          end

          # A short description of SysEx +bytes+ (an Array or binary
          # String): what a registered reader says, else the manufacturer.
          def describe(bytes)
            bytes = bytes.bytes if bytes.is_a?(String)
            id = manufacturer_id(bytes)
            readers(id).each do |r|
              text = begin
                r.describe.call(bytes)
              rescue StandardError
                nil
              end
              return text if text
            end
            manufacturer(bytes)
          end

          # What registered readers decode from +bytes+ (e.g. programs), in
          # order; an empty Array if none knows the message.
          def decode(bytes)
            bytes = bytes.bytes if bytes.is_a?(String)
            readers(manufacturer_id(bytes)).flat_map do |r|
              next [] unless r.decode

              begin
                Array(r.decode.call(bytes))
              rescue StandardError
                []
              end
            end
          end

          # A short file-name part for +bytes+: a registered reader's slug,
          # else the manufacturer's name (lowercase, dashes).
          def slug(bytes)
            bytes = bytes.bytes if bytes.is_a?(String)
            text = readers(manufacturer_id(bytes)).lazy.map { |r|
              begin
                r.slug&.call(bytes)
              rescue StandardError
                nil
              end
            }.find(&:itself)
            clean_slug(text || manufacturer(bytes))
          end

          # +text+ for a file name: lowercase letters, digits, and dashes, at
          # most 48 characters ('sysex' if nothing is left).
          def clean_slug(text)
            s = text.to_s.downcase.gsub(/[^a-z0-9]+/, '-').gsub(/\A-+|-+\z/, '')[0, 48].sub(/-+\z/, '')
            s.empty? ? 'sysex' : s
          end

          # The messages in +source+ (a file name, a binary String, an Array
          # of bytes, or a Dump/Message/Array of them) as Messages: one per
          # F0 ... F7, plus incomplete ones (cut short by another status
          # byte or the end of the data; Message#complete? false).  Bytes
          # outside messages are skipped.  +port+ and +time+ go into each
          # Message.
          def messages(source, port: nil, time: nil)
            case source
            when Dump then return source.messages
            when Message then return [source]
            end
            if source.is_a?(Array) && source.all?(Message)
              return source
            end
            # Objects that make their own SysEx (e.g. BControl::Preset)
            return messages(source.to_sysex, port: port, time: time) if source.respond_to?(:to_sysex)

            data = case source
                   when Array then source.pack('C*')
                   when String then source.encoding == Encoding::BINARY ? source : File.binread(source)
                   else raise ArgumentError, "SysEx comes from a file name, a binary String, bytes, or Messages (got #{source.class})"
                   end
            asm = Assembler.new
            found = asm.push(data) + asm.flush
            found.map { |bytes, complete| Message.new(bytes: bytes, port: port, time: time, complete: complete) }
          end

          # The messages of the .syx file at +path+ as a Dump (one line per
          # message when printed; Dump#programs decodes them).  Raises
          # FormatError if the file has no SysEx message.
          def load(path)
            path = File.expand_path(path.to_s)
            list = messages(File.binread(path), port: path)
            raise FormatError, "#{path} has no SysEx messages (F0 ... F7)" if list.empty?

            Dump.new(messages: list, path: path)
          end

          # Writes +source+ (anything .messages takes) to +path+ as raw
          # SysEx bytes, never replacing a file: if +path+ is taken, the
          # first free of name-2.syx, name-3.syx, ... (made atomically, so
          # two writers never share a name).  Creates the folder.  Returns
          # the path written.
          def save(path, source)
            data = source.is_a?(String) && source.encoding == Encoding::BINARY ? source : messages(source).map(&:bytes).join
            Internal.create_free(path, binary: true) { |f| f.write(data) }
          end
        end

        # One SysEx message: +bytes+ (a frozen binary String from F0 to F7),
        # +port+ (the MIDI source it came from, or the file it was read
        # from; nil if neither), +time+ (when it arrived, or nil),
        # +complete+ (false if it was cut short: no F7 at the end).
        Message = Data.define(:bytes, :port, :time, :complete) do
          def initialize(bytes:, port: nil, time: nil, complete: true)
            super(bytes: bytes.b.freeze, port: port, time: time, complete: complete)
          end

          def complete? = complete
          def size = bytes.bytesize
          def to_a = bytes.bytes

          # The manufacturer's name (or its ID in hex).
          def manufacturer = SysEx.manufacturer(to_a)

          # What a registered reader says about the message, else the
          # manufacturer.
          def description = SysEx.describe(to_a)

          # What registered readers decode from the message (e.g. programs).
          def decode = SysEx.decode(to_a)

          # A short file-name part (see SysEx.slug).
          def slug = SysEx.slug(to_a)

          # The message as a MIDI::Event (type :sysex).
          def to_event = Event.parse(bytes)

          # Writes the message to +path+ (never replacing a file; see
          # SysEx.save).  Returns the path written.
          def save(path) = SysEx.save(path, bytes)

          # A hex dump of the message (SysEx::Hex: its description and
          # header fields on top, then 16 bytes a row with offsets and
          # ASCII), for reading and reverse engineering.
          def hex = Hex.new([self])

          # The bytes that differ from +other+ (a Message, Dump, bytes, or
          # a file name; SysEx::Diff prints both rows with the differing
          # bytes marked).
          def diff(other) = Diff.new(self, other)

          def to_s
            "#{description}, #{size} bytes#{' (INCOMPLETE: no F7)' unless complete?}#{" from #{port}" if port}"
          end

          def inspect = "#<SysEx::Message #{self}>"
          def pretty_print(q) = q.text(to_s)
        end

        # The messages of a .syx file (SysEx.load): +messages+ and the
        # +path+ they came from.  Prints one line per message.
        Dump = Data.define(:messages, :path) do
          include Enumerable

          def each(&) = messages.each(&)
          def [](i) = messages[i]
          def size = messages.size
          alias_method :length, :size

          # All the bytes, as a binary String.
          def bytes = messages.map(&:bytes).join

          # The messages in dumps (SysEx.group): a dump sent as several
          # messages (a control surface's preset, one text line each)
          # together, other messages one by one.  An Array of Arrays.
          def chains = SysEx.group(messages)

          # What registered readers decode from the messages, in order:
          # SQ-80 programs (SQ80::Program prints its panel values), a
          # B-Control preset from its text lines (BControl::Preset), ...
          def programs
            chains.flat_map do |list|
              info = SysEx.read_chain(list) if list.length > 1 || SysEx.chain_kind(list.first.to_a)
              info ? info.objects : list.flat_map(&:decode)
            end
          end
          alias_method :decode, :programs
          alias_method :presets, :programs

          # The first decoded object (see #programs), or nil.
          def preset = programs.first
          alias_method :program, :preset

          # Writes the messages to +path+ (never replacing a file; see
          # SysEx.save).  Returns the path written.
          def save(path) = SysEx.save(path, bytes)

          # A hex dump of every message (SysEx::Hex).
          def hex = Hex.new(messages)

          # The bytes that differ from +other+, message by message
          # (SysEx::Diff).
          def diff(other) = Diff.new(self, other)

          # One line for each dump in the file (see #chains).
          def lines
            chains.each_with_index.map do |list, i|
              info = SysEx.read_chain(list) if list.length > 1 || SysEx.chain_kind(list.first.to_a)
              n = list.sum(&:size)
              if info
                "#{i + 1}. #{info.description}, #{list.length} messages, #{n} bytes"
              else
                m = list.first
                "#{i + 1}. #{m.description}, #{m.size} bytes#{' (INCOMPLETE)' unless m.complete?}"
              end
            end
          end

          def to_s
            head = "#{path || 'SysEx'}: #{size} SysEx message#{'s' unless size == 1}, #{bytes.bytesize} bytes"
            ([head] + lines.map { |l| "  #{l}" }).join("\n")
          end

          def inspect = "#<SysEx::Dump #{path} (#{size} messages)>"
          def pretty_print(q) = q.text(to_s)
        end

        # Builds whole SysEx messages from MIDI input as it arrives: whole
        # messages (RtMidi joins a dump's pieces), or a dump split into
        # pieces (JACK MIDI from ALSA bridges, PipeWire: F0 and the first
        # bytes, then data bytes, the last piece ending in F7).  Real-time
        # bytes (F8-FF) inside a dump are skipped, as MIDI allows them
        # there; any other status byte ends a dump early (incomplete), and
        # so does a dump longer than +max_bytes+.  Other messages (notes,
        # controllers) are ignored.
        class Assembler
          def initialize(max_bytes: MAX_BYTES)
            @max = max_bytes
            @buf = nil
          end

          # True while a dump has started and not ended.
          def receiving? = !@buf.nil?

          # Bytes of the dump being received (0 if none).
          def pending_bytes = @buf ? @buf.bytesize : 0

          # Takes the bytes of one MIDI input message (a binary String) and
          # returns the messages it completes: [[bytes, complete], ...].
          def push(data)
            data = data.b
            if @buf.nil?
              return [[data, true]] if data.bytesize <= @max && COMPLETE.match?(data)
              return [] unless data.include?("\xF0".b)
            end

            out = []
            data.each_byte do |b|
              if b >= 0xF8
                next
              elsif b == 0xF0
                out << [@buf, false] if @buf
                @buf = +"\xF0".b
              elsif b == 0xF7
                next unless @buf

                @buf << b
                out << [@buf, true]
                @buf = nil
              elsif b >= 0x80
                out << [@buf, false] if @buf
                @buf = nil
              elsif @buf
                @buf << b
                if @buf.bytesize >= @max
                  out << [@buf, false]
                  @buf = nil
                end
              end
            end
            out
          end

          # Ends a dump in progress (at the end of a file or a capture):
          # [[bytes, false]], or [] if none.
          def flush
            return [] unless @buf

            out = [[@buf, false]]
            @buf = nil
            out
          end
        end
      end
    end
  end
end
