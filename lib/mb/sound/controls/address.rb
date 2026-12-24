module MB
  module Sound
    module Controls
      # Where a control's value comes from on the wire (live knobs M2): a
      # +kind+ of message, its +number+, and the +channel+ (1-16; nil for
      # any).  Kinds: :cc (a 7-bit controller), :cc14 (a 14-bit controller
      # pair by its MSB controller, 0..31), :nrpn and :rpn (14-bit numbers
      # 0..16383, as MIDI::ParamNumber has them), :note (a key or a
      # note button; number nil for every note), :bend (the pitch bend),
      # :pressure (channel aftertouch).  Bindings, profiles, and set
      # documents name controls by it; the Session's MIDI inputs decode
      # NRPNs, RPNs, and pairs into :param events it matches.
      #
      #     Address.new(kind: :cc, number: 74)
      #     Address.new(kind: :nrpn, number: 129, channel: 16)  # a BCF2000 fader
      #     Address.of(event)                                   # what an event came on
      Address = Data.define(:kind, :number, :channel) do
        include OneLinePrint

        def initialize(kind:, number: nil, channel: nil)
          kind = kind.to_sym
          raise ArgumentError, "an address kind is one of #{KINDS.map(&:inspect).join(', ')} (got #{kind.inspect})" unless KINDS.include?(kind)
          limit = { cc: 127, cc14: 31, nrpn: 16_383, rpn: 16_383, note: 127 }[kind]
          if limit && !(number.nil? && kind == :note)
            raise ArgumentError, "#{kind} takes a number 0..#{limit} (got #{number.inspect})" unless number.is_a?(Integer) && number.between?(0, limit)
          end
          number = nil unless limit
          channel = MIDI::Channel.of(channel) + 1 unless channel.nil? # (counting from 1: refuses 0 with the hint)
          super(kind: kind, number: number, channel: channel)
        end

        # The address on any channel ([kind, number]: index keys), the same
        # Array each time.
        def key = Address.key(kind, number)

        def self.key(kind, number) = (@keys[kind] ||= {})[number] ||= [kind, number].freeze
        @keys = {}

        # (the addresses .of gave: { kind, number, and channel as one Integer
        # => Address }, a few hundred at most in an evening)
        @seen = {}

        # The address event +e+ (a MIDI::Event, decoded :param events
        # included) came on, with its channel, or nil for messages that are
        # no control's (program changes, SysEx, clock).  The same Address
        # each time: a slider sends hundreds of events a second, and each asks.
        def self.of(e)
          kind = case e.type
                 when :cc then :cc
                 when :param then e.param.kind
                 when :note_on, :note_off then :note
                 when :bend then :bend
                 when :channel_pressure then :pressure
                 else return nil
                 end
          number = e.note unless kind == :bend || kind == :pressure
          channel = e.channel&.to_i
          # (in a take from when channels counted from 0, #initialize counts so)
          return new(kind: kind, number: number, channel: channel && channel + 1) if MIDI::Channel.zero_based? || !(number.nil? || number.is_a?(Integer))

          id = (((number || -1) + 1) * 17 + (channel || -1) + 1) * KINDS.length + KINDS.index(kind)
          @seen[id] ||= new(kind: kind, number: number, channel: channel && channel + 1)
        end

        # An Address from a knob's controller (`cc:`: an Integer, a
        # MIDI::ParamNumber, or the forms MIDI::ParamNumber.of takes) or
        # the keywords a set document's `assign` line has (cc: 74, nrpn:
        # 129, rpn: 0, note: 36 or note: true for every note, bend: true,
        # pressure: true; channel: 1-16).
        def self.from(value = nil, channel: nil, **kw)
          return value.with(channel: channel || value.channel) if value.is_a?(Address)
          if value.nil?
            raise ArgumentError, "name the address: #{FORMS}" unless kw.length == 1
            kind, v = kw.first
            case kind
            when :cc then value = v
            when :nrpn, :rpn then value = { kind => v }
            when :note then return new(kind: :note, number: v == true ? nil : v, channel: channel) # (note: true, every note)
            when :bend, :pressure then return new(kind: kind, channel: channel)
            else raise ArgumentError, "name the address: #{FORMS} (got #{kind}:)"
            end
          end
          pn = MIDI::ParamNumber.of(value)
          return new(kind: :cc, number: pn, channel: channel) if pn.is_a?(Integer)
          new(kind: pn.kind, number: pn.number, channel: channel)
        end

        # The forms #from takes, for messages.
        FORMS = 'cc: 74, cc: [1, 33], nrpn: 129, rpn: 0, note: 36, bend: true, pressure: true (channel: 1-16)'

        # The kinds of message an address can be.
        KINDS = %i[cc cc14 nrpn rpn note bend pressure].freeze

        # True if event +e+ came on this address (any channel when
        # #channel is nil).
        def match?(e)
          a = Address.of(e) or return false
          a.kind == kind && (number.nil? || a.number == number) && (channel.nil? || a.channel == channel)
        end

        # The resolution of a value on it (7 or 14 bits).
        def bits = %i[cc note pressure].include?(kind) ? 7 : 14

        # Half a step of its resolution (0..1): values closer than this are
        # the same value on the wire.
        def half_step = 0.5 / ((1 << bits) - 1)

        # The value event +e+ carries, 0..1 (a bend from -1..1 at 0.5 for
        # the center; a note 1 while down, 0 when up).
        def value_of(e)
          case e.type
          when :bend then ((e.value.to_f + 1) / 2).clamp(0.0, 1.0)
          when :note_on then e.raw.to_i > 0 || e.value.to_f > 0 ? 1.0 : 0.0
          when :note_off then 0.0
          else e.value.to_f
          end
        end

        # The messages (Arrays of bytes) that send +value+ (0..1) on this
        # address: what a device sends, and what feedback sends it back
        # (an NRPN as its four controllers, a pair as MSB then LSB, a note
        # on with velocity 127 for on and 0 for off).
        def messages(value)
          v = value.to_f.clamp(0.0, 1.0)
          st = 0xb0 | ((channel || 1) - 1)
          case kind
          when :cc then [[st, number, (v * 127).round]]
          when :cc14
            raw = (v * 16_383).round
            [[st, number, raw >> 7], [st, number + 32, raw & 0x7f]]
          when :nrpn, :rpn
            raw = (v * 16_383).round
            sel = kind == :nrpn ? [99, 98] : [101, 100]
            [[st, sel[0], number >> 7], [st, sel[1], number & 0x7f], [st, 6, raw >> 7], [st, 38, raw & 0x7f]]
          when :note then [[0x90 | ((channel || 1) - 1), number || 60, v >= 0.5 ? 127 : 0]]
          when :bend
            raw = (v * 16_383).round
            [[0xe0 | ((channel || 1) - 1), raw & 0x7f, raw >> 7]]
          when :pressure then [[0xd0 | ((channel || 1) - 1), (v * 127).round]]
          end
        end

        # The keywords that name it (`cc: 74, channel: 16`), as #from and
        # `assign` take them.
        def to_ruby
          what = case kind
                 when :cc then "cc: #{number}"
                 when :note then "note: #{number.nil? ? 'true' : number}"
                 when :cc14 then "cc: [#{number}, #{number + 32}]"
                 when :nrpn, :rpn then "#{kind}: #{number}"
                 when :bend, :pressure then "#{kind}: true"
                 end
          channel ? "#{what}, channel: #{channel}" : what
        end

        # For people: "cc 74", "nrpn 129 (ch 16)", "bend".
        def label
          what = case kind
                 when :cc14 then "cc #{number}+#{number + 32}"
                 when :bend, :pressure then kind.to_s
                 when :note then number ? "note #{number}" : 'notes'
                 else "#{kind} #{number}"
                 end
          channel ? "#{what} (ch #{channel})" : what
        end

        def to_s = label
        def inspect = "#<Controls::Address #{label}>"
      end
    end
  end
end
