require_relative 'midi/sysex'

module MB
  module Sound
    # Behringer B-Control BCF2000 (motor faders) and BCR2000 (encoders)
    # presets over SysEx: a reader and writer for their text language, BCL,
    # sent one line per message.  The format comes from Mark van den Berg's
    # "B-Control MIDI Implementation" 1.2.9 (2017, reverse engineered; the
    # vendor never published it), checked against the open-source
    # jvconnected bcf_sysex module; sources, what is verified, and what is
    # not are in design/notes/midi.md (SysEx tools).  Not yet tried on a
    # device here.
    #
    # A BCL message is F0 00 20 32 (Behringer), the device ID (0..15, the
    # unit's ID minus one, or 7F for any), the model (14 BCF2000, 15
    # BCR2000, 7F any), 20 (a BCL line), the line's 14-bit index (MSB
    # first), the line's text (ASCII 32..127), F7.  No checksum.  A dump
    # is a chain of lines from index 0: `$rev F1` (R1 on the BCR), then
    # sections (`$preset` with dot statements, `$encoder 1`, `$button 33`,
    # `$fader 2`, ...), then `$end`.  The unit answers every line it
    # receives with 21 (BCL reply): the same index and an error code
    # (ERRORS; 0 is OK).
    #
    #     sysex.device('BCF').request(:preset).preset   # the preset being edited
    #     p.fader(2).nrpn = [1, 23]; p.fader(2).bits = 14
    #     dev.transmit p, store: 3
    module BControl
      BEHRINGER = [0x00, 0x20, 0x32].freeze

      # Model bytes.
      MODELS = { 0x14 => 'BCF2000', 0x15 => 'BCR2000', 0x7F => 'any model' }.freeze

      # The model byte by name.
      MODEL_BYTES = { bcf: 0x14, bcf2000: 0x14, bcr: 0x15, bcr2000: 0x15, any: 0x7F }.freeze

      # Device ID byte for any unit.
      ANY = 0x7F

      # Command bytes (MIDI Implementation 1.2.9, section 6.1).
      COMMANDS = {
        0x01 => 'identity request', 0x02 => 'identity', 0x20 => 'BCL line', 0x21 => 'BCL reply',
        0x22 => 'select preset', 0x34 => 'firmware', 0x35 => 'firmware reply', 0x40 => 'data request',
        0x41 => 'global setup request', 0x42 => 'preset name request', 0x43 => 'snapshot request', 0x78 => 'text',
      }.freeze

      LINE = 0x20
      REPLY = 0x21

      # BCL reply error codes: [BC-EDIT's identifier, meaning] (MIDI
      # Implementation 1.2.9, section 21.2).
      ERRORS = {
        0 => ['noerr', 'no error'],
        1 => ['unknowntoken', "invalid identifier after '$' or '.'"],
        2 => ['datawithouttoken', "'$' or '.' expected"],
        3 => ['argumentmissing', 'MIDI output argument expected'],
        4 => ['wrongdevice', 'invalid model (the $rev letter does not match the unit)'],
        5 => ['wrongrevision', 'unsupported revision'],
        6 => ['missingrevision', 'no block defined (no $rev before this line)'],
        7 => ['internal', 'unknown (internal)'],
        8 => ['modemissing', 'no section defined'],
        9 => ['baditemindex', 'element number out of range'],
        10 => ['notanumber', 'invalid numerical argument'],
        11 => ['valoutofrange', 'argument value out of range'],
        12 => ['invalidargument', 'invalid text argument'],
        13 => ['invalidcommand', 'setting not allowed in the current section'],
        14 => ['wrongnumberofargs', 'invalid number of arguments'],
        15 => ['toomuchdata', 'too much MIDI output data (.tx)'],
        16 => ['alreadydefined', 'unknown (already defined)'],
        17 => ['presetmissing', 'unknown (preset missing)'],
        18 => ['presettoocomplex', 'preset too complex'],
        19 => ['wrongpreset', 'unknown (wrong preset)'],
        20 => ['presettoonew', 'unknown (preset too new)'],
        21 => ['presetcheck', 'unknown (preset check)'],
        22 => ['sequence', 'invalid message index (lines must count up from 0)'],
        23 => ['wrongcontext', 'unknown (wrong context)'],
      }.freeze

      # One BCL line message: +device+ and +model+ bytes, the line's
      # +index+ (0..16383), its +text+.
      Line = Data.define(:device, :model, :index, :text) do
        # The message's bytes (an Array).
        def to_a = [0xF0, *BEHRINGER, device, model, LINE, (index >> 7) & 0x7F, index & 0x7F, *text.bytes, 0xF7]
      end

      # A unit's reply to a line: +index+ and +code+ (ERRORS).
      Reply = Data.define(:device, :model, :index, :code) do
        def ok? = code == 0
        def meaning = BControl.error_text(code)
      end

      module_function

      # The model byte for +model+ (a byte, :bcf, :bcr, or :any).
      def model_byte(model)
        return model if model.is_a?(Integer) && MODELS.key?(model)

        MODEL_BYTES.fetch(model.to_s.downcase.delete('-').to_sym) do
          raise ArgumentError, "B-Control models are #{MODEL_BYTES.keys.map(&:inspect).join(', ')} or a model byte (got #{model.inspect})"
        end
      end

      # The device ID byte for +device+: :any (7F), or the unit's device
      # number as its global setup shows it (1..16; the byte is one less).
      def device_byte(device)
        return ANY if device == :any || device == ANY
        raise ArgumentError, "B-Control device numbers are 1..16 or :any (got #{device.inspect})" unless device.is_a?(Integer) && device.between?(1, 16)

        device - 1
      end

      # True if +bytes+ (an Array) is a Behringer B-Control message.
      def b_control?(bytes)
        bytes.length >= 7 && bytes[0] == 0xF0 && bytes[1, 3] == BEHRINGER && MODELS.key?(bytes[5])
      end

      # The command byte of +bytes+, or nil.
      def command(bytes) = b_control?(bytes) ? bytes[6] : nil

      # +bytes+ (an Array) as a Line, or nil if it isn't a BCL line.
      def line(bytes)
        return nil unless command(bytes) == LINE && bytes.length >= 10 && bytes.last == 0xF7

        Line.new(device: bytes[4], model: bytes[5], index: (bytes[7] << 7) | bytes[8], text: bytes[9...-1].pack('C*'))
      end

      # +bytes+ (an Array) as a Reply, or nil if it isn't a BCL reply (the
      # 11-byte form; the preset name message shares the command byte).
      def reply(bytes)
        return nil unless command(bytes) == REPLY && bytes.length == 11 && bytes.last == 0xF7

        Reply.new(device: bytes[4], model: bytes[5], index: (bytes[7] << 7) | bytes[8], code: bytes[9])
      end

      # "error 11 (valoutofrange: argument value out of range)".
      def error_text(code)
        id, meaning = ERRORS[code]
        id ? "error #{code} (#{id}: #{meaning})" : "error #{code} (unknown code)"
      end

      # A BCL line message's bytes (an Array) for +text+ at +index+.
      def line_bytes(text, index:, device: ANY, model: ANY)
        text = text.to_s
        raise ArgumentError, "BCL lines are ASCII 32..127 (got #{text.inspect})" unless text.bytes.all? { |b| b >= 32 && b <= 127 }
        raise ArgumentError, "BCL line indexes are 0..16383 (got #{index})" unless index.between?(0, 16383)

        Line.new(device: device, model: model, index: index, text: text).to_a
      end

      # The bytes (an Array) asking a unit for +what+ (MIDI
      # Implementation section 6.1): :preset (the preset being edited, as
      # a BCL chain), 1..32 (a memory preset), :all (the global setup and
      # every filled memory preset; may run to thousands of lines),
      # :global, :identity ("BCF2000 1.10"), :names (32 preset name
      # messages), :snapshot (the current element values).  +device+ :any
      # or 1..16, +model+ :any, :bcf, or :bcr.
      def request(what = :preset, device: :any, model: :any)
        head = [0xF0, *BEHRINGER, device_byte(device), model_byte(model)]
        body = case what
               when :preset, :temporary, :current then [0x40, 0x7F]
               when :all then [0x40, 0x7E]
               when Integer
                 raise ArgumentError, "B-Control memory presets are 1..32 (got #{what})" unless what.between?(1, 32)

                 [0x40, what - 1]
               when :global, :setup then [0x41]
               when :identity, :id then [0x01]
               when :names then [0x42, 0x7E]
               when :snapshot then [0x43]
               else
                 raise ArgumentError, "B-Control requests are :preset, 1..32, :all, :global, :identity, :names, :snapshot (got #{what.inspect})"
               end
        head + body + [0xF7]
      end

      # The bytes (an Array) selecting memory preset +number+ (1..32) on
      # the unit (command 22; no reply).
      def select(number, device: :any, model: :any)
        raise ArgumentError, "B-Control memory presets are 1..32 (got #{number})" unless number.is_a?(Integer) && number.between?(1, 32)

        [0xF0, *BEHRINGER, device_byte(device), model_byte(model), 0x22, number - 1, 0xF7]
      end

      # The unit's name for +bytes+' header: "BCF2000 (device 1)", "any
      # B-Control".
      def unit(bytes)
        dev = bytes[4] == ANY ? 'any device' : "device #{bytes[4] + 1}"
        "#{MODELS[bytes[5]] == 'any model' ? 'B-Control' : MODELS[bytes[5]]}, #{dev}"
      end

      # A description for MIDI::SysEx.describe; nil for other messages.
      def describe(bytes)
        return nil unless b_control?(bytes)

        name = "Behringer B-Control #{COMMANDS[bytes[6]] || format('command %02X', bytes[6])}"
        if (l = line(bytes))
          "#{name} #{l.index}: #{l.text.inspect} (#{unit(bytes)})"
        elsif (r = reply(bytes))
          "#{name} to line #{r.index}: #{r.ok? ? 'OK' : error_text(r.code)} (#{unit(bytes)})"
        elsif bytes[6] == 0x02
          "#{name} #{bytes[7...-1].pack('C*').inspect}"
        else
          "#{name} (#{unit(bytes)})"
        end
      end

      # Header fields for hex views (see MIDI::SysEx.register).
      def header(bytes)
        return nil unless b_control?(bytes)

        f = [[0, 1, nil], [1, 3, 'Behringer'],
             [4, 1, bytes[4] == ANY ? 'any device' : "device #{bytes[4] + 1}"],
             [5, 1, MODELS[bytes[5]]], [6, 1, COMMANDS[bytes[6]] || 'command']]
        if (l = line(bytes))
          f << [7, 2, "index #{l.index}"]
          f << [9, l.text.bytesize, "#{l.text.bytesize} text bytes", false] unless l.text.empty?
        elsif (r = reply(bytes))
          f << [7, 2, "index #{r.index}"] << [9, 1, r.ok? ? 'OK' : "error #{r.code}"]
        elsif [0x40, 0x42].include?(bytes[6]) && bytes.length == 9
          f << [7, 1, { 0x7F => 'the preset being edited', 0x7E => 'all' }[bytes[7]] || "memory preset #{bytes[7] + 1}"]
        end
        f << [bytes.length - 1, 1, nil] if bytes.last == 0xF7
        f
      end

      # Where +bytes+ stands in a BCL chain: :start ($rev), :end ($end),
      # :part (another line), nil (not a line).
      def chain(bytes)
        l = line(bytes) or return nil
        t = l.text.lstrip
        return :start if t.start_with?('$rev')
        return :end if t.start_with?('$end')

        :part
      end

      # What +bytes+ would do to a unit, for the MIDI bridge's rules
      # (MIDI::SysEx.register's +classify+; MIDI::Bridge::Policy): :read
      # for the requests (identity, data, global setup, preset names,
      # snapshot), :upload for a BCL line, :store for `$store`, :recall for
      # `$recall`, :global for the `$global` section's lines, :select for
      # selecting a preset, :firmware for the firmware commands (34, 35:
      # whatever the model byte says), :other for the rest (replies,
      # identity answers, text, unknown commands, other Behringer
      # devices); nil for other manufacturers.  +state+ (a Hash kept per
      # device by the caller) remembers the section of the chain being
      # sent, from its first line ($rev, index 0) on.
      def classify(bytes, state = {})
        return nil unless bytes.length >= 7 && bytes[0] == 0xF0 && bytes[1, 3] == BEHRINGER
        return :firmware if [0x34, 0x35].include?(bytes[6])
        return :other unless MODELS.key?(bytes[5])

        case bytes[6]
        when 0x01, 0x40, 0x41, 0x42, 0x43 then :read
        when 0x22 then :select
        when LINE
          l = line(bytes) or return :other
          state[:section] = nil if l.index == 0
          word = l.text.strip.split(/[\s;]/).first.to_s
          if word.start_with?('$')
            state[:section] = word
            case word
            when '$store' then :store
            when '$recall' then :recall
            when '$global' then :global
            else :upload
            end
          else
            state[:section] == '$global' ? :global : :upload
          end
        else :other
        end
      end

      # A file-name part for messages of their own.
      def slug(bytes)
        return nil unless b_control?(bytes)

        "b-control-#{COMMANDS[bytes[6]] || 'message'}"
      end

      # What a chain of BCL lines (Arrays of bytes) holds, for MIDI::SysEx:
      # a ChainInfo with a Preset (when the chain has a $preset section).
      def read_chain(list)
        chain = Chain.from_messages(list)
        model = chain.model_name
        preset = chain.preset? ? Preset.new(chain) : nil
        what = if preset
                 "#{model} preset #{preset.name.inspect} (#{preset.element_names.length} elements)"
               elsif chain.global?
                 "#{model} global setup"
               else
                 "#{model} BCL chain"
               end
        MIDI::SysEx::ChainInfo.new(description: "Behringer B-Control #{what}, #{chain.lines.length} lines",
                                   slug: preset ? "#{model}-preset-#{preset.name.strip}" : "#{model}-bcl",
                                   objects: preset ? [preset] : [chain])
      end

      # Waits for the unit's reply to each line sent (MIDI::SysExSend):
      # the reply carries the line's index and an error code.
      module Handshake
        module_function

        # True if the unit answers +sent+ (BCL lines; requests are answered
        # with dumps instead).
        def expects_reply?(sent) = !BControl.line(sent).nil?

        # True if +received+ is the reply to the line +sent+ (Arrays).
        def reply?(sent, received)
          l = BControl.line(sent) or return false
          r = BControl.reply(received) or return false
          r.index == l.index
        end

        # nil for an OK reply, else the error's description.
        def error(_sent, received)
          r = BControl.reply(received)
          r.ok? ? nil : "the unit answered #{r.meaning}"
        end

        # "line 12: .easypar NRPN ..." for status lines.
        def label(sent)
          l = BControl.line(sent)
          l ? "line #{l.index}: #{l.text.strip}" : nil
        end
      end

      # The port names of B-Control units (USB names them BCF2000 and
      # BCR2000).
      PORTS = /\bBC[FR](2000)?\b|B-?Control/i
    end
  end
end

require_relative 'b_control/chain'
require_relative 'b_control/preset'
require_relative 'b_control/profile'

MB::Sound::MIDI::SysEx.register(
  MB::Sound::BControl::BEHRINGER, 'B-Control',
  describe: MB::Sound::BControl.method(:describe),
  slug: MB::Sound::BControl.method(:slug),
  header: MB::Sound::BControl.method(:header),
  chain: MB::Sound::BControl.method(:chain),
  read_chain: MB::Sound::BControl.method(:read_chain),
  request: MB::Sound::BControl.method(:request),
  handshake: MB::Sound::BControl::Handshake,
  ports: MB::Sound::BControl::PORTS,
  classify: MB::Sound::BControl.method(:classify),
)
