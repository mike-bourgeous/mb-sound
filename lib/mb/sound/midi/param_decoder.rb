module MB
  module Sound
    module MIDI
      # What a decoded parameter Event (+type+ :param; see ParamDecoder)
      # carries besides the Event's own fields (+channel+, +note+ the
      # parameter number as one number, +raw+ the 14-bit value 0..16383,
      # +value+ that over 16383, +time+ when the decoder gave it):
      # - +kind+: :rpn (Registered Parameter Number, CC 101/100), :nrpn
      #   (Non-Registered, CC 99/98), or :cc14 (a 14-bit controller pair
      #   opted in with ParamDecoder#pair: CC n with n + 32).
      # - +msb+, +lsb+: the number's halves (the parameter number's MSB and
      #   LSB; for :cc14 the two controllers, n and n + 32).
      # - +value+: the 14-bit value (the Event's +raw+), whose halves are
      #   #value_msb and #value_lsb.
      # - +msb_received+, +lsb_received+: which halves of the value came.
      #   An MSB alone has LSB 0 (the MIDI 1.0 specification: an MSB resets
      #   the LSB); an LSB alone is a fine adjustment of the remembered MSB;
      #   a step has neither.
      # - +step+: for a Data Increment or Decrement (CC 96/97), the signed
      #   step it asked for (an Integer: +1, -3: an NRPN's data byte, else
      #   one; the value may move less at an end); false otherwise.  A step
      #   of a parameter with no remembered value still comes out, as a
      #   relative step: +value+ nil (midi-params-2: an encoder that only
      #   ever steps).
      # - +bits+: 7 while the parameter has only ever sent MSBs (its value
      #   a 7-bit one: #value7, and the Event's +value+ is value7 / 127.0
      #   so a knob reaches its whole range), 14 once an LSB (or a step
      #   that moved its value) came, for good until MIDI::ParamDecoder
      #   #reset (the maintainer, 2026-12-12: "Treat as 7-bit").
      # - +half_time+: the stream time of the last half that came (the
      #   Event's +time+ is later for a half that waited out the window).
      class ParamValue < Data.define(:kind, :msb, :lsb, :value, :msb_received, :lsb_received, :step, :half_time, :bits)
        def initialize(kind:, msb:, lsb:, value:, msb_received:, lsb_received:, step:, half_time:, bits: 14)
          super
        end

        # The parameter number as one number: msb * 128 + lsb (for :cc14,
        # the MSB controller, 0..31).
        def number
          kind == :cc14 ? msb : (msb << 7) | lsb
        end

        # The value's upper 7 bits (nil for a relative step).
        def value_msb
          value && value >> 7
        end

        # The value's lower 7 bits (nil for a relative step).
        def value_lsb
          value && value & 127
        end

        # True for a 7-bit value (see +bits+).
        def seven_bit?
          bits == 7
        end

        # True for a step with no remembered value (see +step+).
        def relative?
          value.nil?
        end
      end

      # A parameter a knob (or anything matching decoded Events) follows:
      # an RPN, an NRPN, or a 14-bit controller pair, as people write it
      # in a knob's +cc:+ (midi-params-1, 2026-12-12):
      #
      #     knob :cut, 800.hz, 100.hz..8000.hz, cc: { nrpn: 151 }      # NRPN 151 (MSB 1, LSB 23)
      #     knob :bend, 2, 0..24, cc: { rpn: 0 }                       # RPN 0 (pitch bend sensitivity)
      #     knob :mod, cc: [1, 33]                                     # controllers 1 and 33 as one 14-bit value
      #
      # An NRPN or RPN is its 14-bit number (0..16383, MSB times 128 plus
      # LSB, as a BCF2000 shows it), which is how it prints; its halves
      # (`{ nrpn: [1, 23] }`, each 0..127) are accepted too and print back
      # as the number (the maintainer, 2026-12-12).  A plain controller
      # stays an Integer (`cc: 74`).
      class ParamNumber < Data.define(:kind, :number)
        include MB::Sound::OneLinePrint

        KINDS = %i[rpn nrpn cc14].freeze

        # Returns +value+ as a ParamNumber (a ParamNumber; a Hash { nrpn:
        # number | [msb, lsb] } or { rpn: ... }; an Array [n, n + 32] of a
        # controller from 0 to 31 and its LSB), an Integer (a plain
        # controller, 0..127) as it is, nil as nil; raises ArgumentError
        # naming the forms otherwise.
        def self.of(value)
          case value
          when nil, ParamNumber then value
          when Integer
            raise ArgumentError, "cc must be 0..127 (got #{value})" unless value.between?(0, 127)
            value
          when Hash
            raise ArgumentError, form_error(value) unless value.length == 1 && %i[rpn nrpn].include?(value.keys.first)
            kind, num = value.first
            new(kind: kind, number: number_of(num, value))
          when Array
            n, l = value
            raise ArgumentError, form_error(value) unless value.length == 2 && n.is_a?(Integer) && n.between?(0, 31) && l == n + 32
            new(kind: :cc14, number: n)
          else
            raise ArgumentError, form_error(value)
          end
        end

        # One number from [msb, lsb] or 0..16383.
        def self.number_of(num, whole)
          if num.is_a?(Array) && num.length == 2 && num.all? { |b| b.is_a?(Integer) && b.between?(0, 127) }
            (num[0] << 7) | num[1]
          elsif num.is_a?(Integer) && num.between?(0, 16383)
            num
          else
            raise ArgumentError, form_error(whole)
          end
        end
        private_class_method :number_of

        def self.form_error(value)
          "A MIDI controller is a number 0..127 (cc: 74), an NRPN or RPN by its 14-bit number 0..16383 " \
            "({ nrpn: 151 }, { rpn: 0 }) or its MSB and LSB, each 0..127 ({ nrpn: [1, 23] }, { rpn: [0, 0] }), " \
            "or a 14-bit controller pair ([1, 33]: a controller 0..31 and the one 32 above) " \
            "(got #{value.inspect})"
        end

        def initialize(kind:, number:)
          raise ArgumentError, "Parameter kinds are #{KINDS.map(&:inspect).join(', ')} (got #{kind.inspect})" unless KINDS.include?(kind)
          super
        end

        # The number's MSB (for :cc14, the controller).
        def msb
          kind == :cc14 ? number : number >> 7
        end

        # The number's LSB (for :cc14, the LSB controller, number + 32).
        def lsb
          kind == :cc14 ? number + 32 : number & 127
        end

        # True if +event+ is a decoded value of this parameter (any
        # channel, as knobs match plain controllers).
        def match?(event)
          event.type == :param && event.note == number && event.param.kind == kind
        end

        # The Ruby that names it in a knob's +cc:+ ("{ nrpn: 151 }", "[1,
        # 33]").
        def to_ruby
          kind == :cc14 ? "[#{msb}, #{lsb}]" : "{ #{kind}: #{number} }"
        end

        # As people read it: "nrpn 151 (1:23)", "rpn 0 (0:0) Bend Range",
        # "cc 1+33 Mod Wheel".
        def label
          ParamNames.label(kind, number)
        end

        def to_s
          label
        end

        def inspect
          to_ruby
        end

        # A knob's controller as text: "cc74" for a plain controller, the
        # #label for a parameter, nil for none.
        def self.text(cc)
          cc.is_a?(ParamNumber) ? cc.label : (cc && "cc#{cc}")
        end
      end

      # Decodes RPN, NRPN, and 14-bit controller pairs from the controller
      # messages that carry them (midi-params-1, 2026-12-12; the
      # maintainer's rule, written in design/notes/midi.md with the MIDI
      # 1.0 specification's text it follows and where it differs).  One
      # state machine for every reader: MIDI::Stream runs one on what its
      # source gives, Session::MidiInput one on each span's events (live
      # and in take replays alike).  The controllers themselves still pass
      # through unchanged; the decoder only adds Events of type :param
      # (ParamValue in Event#param).
      #
      # Per channel there is one selected parameter (Selection), shared by
      # RPN (CC 101/100) and NRPN (CC 99/98): both number halves must
      # come, in either order, before data applies; a lone half later
      # changes only that half; a switch between RPN and NRPN needs both
      # halves again; the null parameter (127, 127) and nothing selected
      # ignore data; Reset All Controllers (CC 121) selects null (RP-015).
      # For the selected parameter's Data Entry (CC 6 MSB, CC 38 LSB) and
      # for each 14-bit pair (CC n with n + 32, n 0..31: opted in with
      # #pair, or detected, below), within #window seconds of EVENT times
      # (never a clock):
      #
      # - an MSB, then its LSB within the window: one value, at once;
      # - an LSB not yet matched to an MSB, then an MSB within the window:
      #   one value, at once (the LSB is kept);
      # - an MSB and no LSB by the window's end: the MSB with LSB 0, at
      #   the end of the window (an MSB resets the LSB);
      # - an LSB and no MSB by the window's end: a fine adjustment, the
      #   remembered MSB with the new LSB (nothing if no value is known);
      # - a second MSB (or LSB) before the first was paired: the first
      #   goes at once, alone; the new one waits;
      # - a new selection or a reset: anything waiting goes first;
      # - after LONE_LIMIT MSBs in a row with no LSB for one parameter (a
      #   sender that never sends that parameter's LSB), its MSBs go at
      #   once; any LSB for it re-arms the wait (counted per channel and
      #   parameter; per channel and controller for pairs);
      # - Data Increment / Decrement (CC 96/97): registered parameters as
      #   RP-018 says (the data byte ignored): RPN 0 steps its LSB (cents),
      #   wrapping at 100 into the MSB; RPN 2, 3, and 4 step the MSB;
      #   other RPNs the 14-bit value by one.  NRPNs (RP-018 leaves them
      #   to each manufacturer) step the 14-bit value by the data byte, 0
      #   counting as 1 (.nrpn_step = :one steps by one).  Clamped to
      #   0..16383; nothing without a remembered value.
      #
      # Pair detection (the maintainer, 2026-12-12: "14-bit pairs can be
      # detected if the MSB/LSB are always seen immediately together,
      # though knob bindings etc. could still be opt-in"; refined the same
      # day after a capture of two plain faders moved together: a control
      # surface that scans its controls sends every changed one in one
      # burst, so two independent controllers 32 apart also arrive
      # together, in the same order, every time).  Arriving together is
      # therefore not evidence; per channel and controller n a classifier
      # (unknown, pair, independent) looks at each time both halves came
      # within the window, against the values before:
      #
      # - evidence of a pair: the MSB re-sent unchanged beside a changed
      #   LSB (an independent control that didn't move isn't sent), or the
      #   MSB stepping by one while the whole 14-bit value moves by at most
      #   WRAP_LIMIT (the LSB wrapped the matching way);
      # - evidence of two controls: the MSB moving while the LSB moves by a
      #   small step (1..SMOOTH_LIMIT) without wrapping, both ramping like
      #   two faders; COUNTER_LIMIT of those in a row mark the controllers
      #   independent;
      # - unknown or independent controllers become a pair at the first
      #   evidence of one; a pair goes back to unknown at a lone half (its
      #   window passes unpaired).
      #
      # A detected pair decodes like an opted-in one from the evidence on,
      # when ParamDecoder.pair_detection (the one switch; or +detect:+) is
      # :merge (the default); :hint classifies without decoding (the UI
      # marks the controller as a possible pair), :off does neither.
      # Controllers always pass through; knobs bind a pair only when asked
      # (`cc: [1, 33]`).
      #
      # Feed events in time order (#feed), and call #expire with each
      # read's end so a half whose window ended before it goes out: what
      # a reader gets is then the same for any read size.  A value goes
      # out at the time it was decided: the last half's time for a pair or
      # a step, the end of the window for a half that waited (its
      # ParamValue#half_time is when it came).  Values are remembered per
      # channel and parameter (#value, #reset).
      #
      #     d = MB::Sound::MIDI::ParamDecoder.new
      #     [[99, 1], [98, 23], [6, 64], [38, 0]].each { |n, v| d.feed(MB::Sound::MIDI::Event.cc_raw(n, v)) }
      #     d.emitted.last.param  # => kind :nrpn, msb 1, lsb 23, value 8192
      class ParamDecoder
        # The selected parameter of each channel (see the class
        # description), shared by the decoder, Stream::BendTracker, and the
        # importer's bend ranges: one rule for which parameter Data Entry
        # goes to.
        class Selection
          # Controllers that select parameters: the kind and the half each
          # sets.
          SELECT = { 101 => [:rpn, 0], 100 => [:rpn, 1], 99 => [:nrpn, 0], 98 => [:nrpn, 1] }.freeze

          # The null parameter number's halves.
          NULL = 127

          # Reset All Controllers.
          RESET = 121

          def initialize
            reset
          end

          # Forgets every selection.  Returns self.
          def reset
            @kind = Array.new(16)
            @msb = Array.new(16)
            @lsb = Array.new(16)
            self
          end

          # Follows controller +number+ at raw value +value+ on +channel+
          # (0-based): a selection half or Reset All Controllers.  Returns
          # true if it changed the selection's state.
          def follow(channel, number, value)
            if (sel = SELECT[number])
              kind, which = sel
              unless @kind[channel] == kind
                # (a switch between RPN and NRPN: both halves again)
                @kind[channel] = kind
                @msb[channel] = nil
                @lsb[channel] = nil
              end
              which == 0 ? @msb[channel] = value : @lsb[channel] = value
              true
            elsif number == RESET
              # (RP-015: the RPN and NRPN numbers go to null)
              @kind[channel] = nil
              @msb[channel] = NULL
              @lsb[channel] = NULL
              true
            else
              false
            end
          end

          # True if +channel+ has a parameter selected: both halves, not
          # null.
          def selected?(channel)
            m = @msb[channel]
            l = @lsb[channel]
            !@kind[channel].nil? && !m.nil? && !l.nil? && !(m == NULL && l == NULL)
          end

          # True if +channel+ has registered parameter +number+ (MSB * 128
          # + LSB) selected.
          def rpn?(channel, number)
            @kind[channel] == :rpn && @msb[channel] == number >> 7 && @lsb[channel] == (number & 127)
          end

          # The selected parameter's kind (:rpn or :nrpn), or nil.
          def kind(channel)
            selected?(channel) ? @kind[channel] : nil
          end

          # The selected parameter's number (MSB * 128 + LSB), or nil.
          def number(channel)
            selected?(channel) ? (@msb[channel] << 7) | @lsb[channel] : nil
          end
        end

        # Seconds an MSB waits for its LSB (and an LSB for an MSB).
        WINDOW = 5r / 1000

        # MSBs without LSBs in a row (per channel and parameter for Data
        # Entry, per channel and controller for an opted-in pair) after
        # which MSBs no longer wait.
        LONE_LIMIT = 3

        # The most the 14-bit value may move when its MSB steps by one for
        # the step to count as the LSB wrapping (evidence of a pair).
        WRAP_LIMIT = 32

        # The largest LSB step that counts as a smooth ramp beside a moving
        # MSB (evidence of two controls), and how many of those in a row
        # mark the controllers independent.
        SMOOTH_LIMIT = 8
        COUNTER_LIMIT = 3

        # Pair classifier states (Integers in the tables, so writing one
        # allocates nothing).
        UNKNOWN = 0
        PAIR = 1
        INDEPENDENT = 2
        STATES = { UNKNOWN => :unknown, PAIR => :pair, INDEPENDENT => :independent }.freeze

        # Pair detection modes (see the class description).
        DETECTION = %i[merge hint off].freeze

        # How NRPN increments and decrements step (see .nrpn_step).
        NRPN_STEPS = %i[data one].freeze

        @pair_detection = :merge
        @nrpn_step = :data

        class << self
          # How every new decoder steps an NRPN on Data Increment and
          # Decrement (CC 96/97): :data (default) by the message's data
          # byte, 0 counting as 1; :one by 1, for senders whose byte isn't
          # a step size (127 as "pressed").  RP-018 leaves NRPNs to each
          # manufacturer; registered parameters ignore the byte as it says.
          attr_reader :nrpn_step

          def nrpn_step=(mode)
            raise ArgumentError, "nrpn_step is #{NRPN_STEPS.map(&:inspect).join(' or ')} (got #{mode.inspect})" unless NRPN_STEPS.include?(mode)
            @nrpn_step = mode
          end

          # How every new decoder (Streams, Session inputs) treats detected
          # pairs: :merge (decoded as one 14-bit value), :hint (classified
          # only: the UI marks possible pairs), or :off.
          attr_reader :pair_detection

          def pair_detection=(mode)
            mode = :off if mode == false
            mode = :merge if mode == true
            raise ArgumentError, "pair_detection is #{DETECTION.map(&:inspect).join(', ')} (got #{mode.inspect})" unless DETECTION.include?(mode)
            @pair_detection = mode
          end
        end

        SELECT = Selection::SELECT
        NULL = Selection::NULL
        RESET = Selection::RESET

        # Data Entry MSB and LSB, Data Increment and Decrement.
        DATA_MSB = 6
        DATA_LSB = 38
        INCREMENT = 96
        DECREMENT = 97

        CHANNELS = 16

        # Slots: one per channel for Data Entry, then one per channel and
        # pairable controller (0..31).
        SLOTS = CHANNELS + CHANNELS * 32

        # Registered parameters whose increment and decrement step the MSB
        # (RP-018: coarse tuning, tuning program, tuning bank).
        MSB_STEPS = [2, 3, 4].freeze

        # The window in seconds (a Rational).
        attr_reader :window

        # Decoded Events from the last #feed or #expire (a reused Array:
        # read it before the next call).
        attr_reader :emitted

        # The selected parameters (a Selection).
        attr_reader :selections

        # Something with #pair_state_changed(channel, number, state) and
        # #clear_pair_states, told when a pair's classification changes
        # (Session::MidiInput gives its MIDI::Chart, for the UI's hints),
        # or nil.
        attr_accessor :pair_sink

        # +window+: seconds (a Rational, a number, or a Length) an MSB waits
        # for its LSB; +pairs+: controllers 0..31 always decoded as 14-bit
        # pairs with n + 32 (see #pair); +detect+: :merge, :hint, or :off
        # (true and false mean :merge and :off; ParamDecoder.pair_detection
        # by default); +nrpn_step+: :data or :one (ParamDecoder.nrpn_step
        # by default); +lone_limit+: see LONE_LIMIT.
        def initialize(window: WINDOW, pairs: nil, detect: nil, nrpn_step: nil, lone_limit: LONE_LIMIT)
          self.window = window
          @lone_limit = Integer(lone_limit)
          @pairs = Array.new(32, false)
          @pair_count = 0
          @emitted = []
          @values = {}
          @selections = Selection.new
          @pair_sink = nil
          reset_state
          self.detect = detect.nil? ? ParamDecoder.pair_detection : detect
          self.nrpn_step = nrpn_step || ParamDecoder.nrpn_step
          pair(*pairs) if pairs
        end

        # :data or :one (see ParamDecoder.nrpn_step).
        attr_reader :nrpn_step

        def nrpn_step=(mode)
          raise ArgumentError, "nrpn_step: is #{NRPN_STEPS.map(&:inspect).join(' or ')} (got #{mode.inspect})" unless NRPN_STEPS.include?(mode)
          @nrpn_step = mode
        end

        # :merge, :hint, or :off (see the class description).
        attr_reader :detect

        # Sets the pair detection mode (:off forgets what was classified).
        def detect=(mode)
          mode = :off if mode == false
          mode = :merge if mode == true
          raise ArgumentError, "detect: is #{DETECTION.map(&:inspect).join(', ')} (got #{mode.inspect})" unless DETECTION.include?(mode)
          @detect = mode
          @classify = mode != :off
          @merge = mode == :merge
          return if @classify
          @state.fill(UNKNOWN)
          @counter.fill(0)
        end

        # Sets the window (seconds; see #initialize).
        def window=(seconds)
          w = MB::Sound::Length.seconds(seconds)
          w = w.to_r if w.is_a?(Integer) || w.is_a?(Rational)
          w = w.rationalize(1r / 1_000_000) if w.is_a?(Float)
          raise ArgumentError, "The parameter window is 0 or more seconds (got #{seconds.inspect})" unless w.is_a?(Rational) && w >= 0
          @window = w
        end

        # Decodes controllers +numbers+ (0..31) with their LSB controllers
        # (n + 32) as 14-bit pairs on every channel from now on, detected
        # or not (a knob bound to `cc: [1, 33]` asks for it).  Returns
        # self.
        def pair(*numbers)
          numbers.flatten.each do |n|
            raise ArgumentError, "14-bit pairs are controllers 0..31 with 32..63 (got #{n.inspect})" unless n.is_a?(Integer) && n.between?(0, 31)
            next if @pairs[n]
            @pairs[n] = true
            @pair_count += 1
          end
          self
        end

        # Stops decoding controllers +numbers+ as opted-in pairs (all with
        # none given; detection still applies).  Returns self.
        def unpair(*numbers)
          list = numbers.flatten
          list = (0..31).to_a if list.empty?
          list.each { |n| (@pairs[n] = false; @pair_count -= 1) if n.is_a?(Integer) && n.between?(0, 31) && @pairs[n] }
          self
        end

        # The controllers opted in as pairs (0..31).
        def pairs
          (0..31).select { |n| @pairs[n] }
        end

        # True if controller +number+ (0..31) was opted in as a pair.
        def pair?(number)
          number.is_a?(Integer) && number.between?(0, 31) && @pairs[number]
        end

        # How controller +number+ (0..31, or its LSB 32..63) on +channel+
        # (0-based) is classified now: :unknown, :pair, or :independent
        # (see the class description).
        def pair_state(channel, number)
          return :unknown unless number.is_a?(Integer) && number.between?(0, 63)
          STATES[@state[CHANNELS + (channel.to_i & 15) * 32 + (number & 31)]]
        end

        # True if controller +number+ (0..31, or its LSB 32..63) on
        # +channel+ (0-based) decodes as a 14-bit pair now: opted in
        # (#pair), or classified as a pair while detection merges.  A knob
        # on a plain controller follows the pair's value while this holds.
        def decodes_pair?(channel, number)
          return false unless number.is_a?(Integer) && number.between?(0, 63)
          n = number & 31
          @pairs[n] || (@merge && @state[CHANNELS + (channel.to_i & 15) * 32 + n] == PAIR)
        end

        # True if controller +number+ (0..31, or 32..63) on +channel+
        # (0-based) is classified as a pair now.
        def detected?(channel, number)
          pair_state(channel, number) == :pair
        end

        # True if a raw controller +number+ on +channel+ (0-based) is part
        # of what this decoder decodes into a parameter right now:
        # parameter selection always, Data Entry and Increment/Decrement
        # while a parameter is selected, an opted-in pair's two
        # controllers.  Knobs learning skip these and learn the decoded
        # parameter.  (Detected pairs aren't claimed: a knob learns the
        # plain controller, which follows the pair by itself.)
        def claims?(channel, number)
          return true if SELECT.key?(number)
          return @selections.selected?(channel.to_i & 15) if number == DATA_MSB || number == DATA_LSB || number == INCREMENT || number == DECREMENT
          number.is_a?(Integer) && number < 64 && @pairs[number & 31]
        end

        # True if channel +channel+ (0-based) has a parameter selected
        # (both halves, not null).
        def selected?(channel)
          @selections.selected?(channel.to_i & 15)
        end

        # The selected parameter on +channel+ (1..16, as people count
        # channels) as a ParamNumber, or nil.
        def selection(channel)
          ch = Channel.of(channel)
          kind = @selections.kind(ch)
          kind ? ParamNumber.new(kind: kind, number: @selections.number(ch)) : nil
        end

        # The remembered 14-bit value of parameter +param+ (a ParamNumber
        # or anything ParamNumber.of takes) on +channel+ (1..16), or nil.
        def value(param, channel: 1)
          p = ParamNumber.of(param)
          raise ArgumentError, 'Give a parameter ({ nrpn: 151 } or { nrpn: [1, 23] }, { rpn: 0 }, [1, 33])' unless p.is_a?(ParamNumber)
          @values[key(p.kind, Channel.of(channel), p.number)]
        end

        # Forgets remembered values, selections, detected pairs, and
        # anything waiting (nothing goes out).  Returns self.
        def reset
          @values.clear
          @selections.reset
          reset_state
          self
        end

        # Forgets how controller pairs were classified (every pair unknown
        # again, their last values forgotten), keeping selections, values,
        # and anything waiting.  A take's start does this to its Session
        # inputs (Session::MidiInput#reset_pairs!), since its replay
        # starts from an empty decoder.  Returns self.
        def reset_pairs
          @state.fill(UNKNOWN)
          @counter.fill(0)
          @last_msb.fill(nil)
          @last_lsb.fill(nil)
          @pair_sink&.clear_pair_states
          self
        end

        # True if a half is waiting for its other half.
        def pending?
          !@waiting.empty?
        end

        # True if +event+ could change the decoder's state (a controller it
        # reads), so readers can skip #feed for everything else.
        def reads?(event)
          return false unless event.type == :cc
          n = event.note
          return false unless n.is_a?(Integer)
          SELECT.key?(n) || n == DATA_MSB || n == DATA_LSB || n == INCREMENT || n == DECREMENT || n == RESET ||
            (n < 64 && (@classify || @pairs[n & 31]))
        end

        # Sends out every waiting half whose window ended before +time+
        # (Rational seconds), at the end of its window.  Returns the number
        # of Events in #emitted.
        def expire(time)
          @emitted.clear
          return 0 if @waiting.empty?
          # (oldest first, so what goes out stays in time order)
          while (s = due_slot(time))
            release(s, @deadline[s])
          end
          @emitted.length
        end

        # Decodes controller Event +event+ (events in time order; call
        # #expire with its time first, so halves whose window ended before
        # it go out before it).  Returns true if the controller was part
        # of a parameter or pair it decoded; the decoded Events it made are
        # in #emitted.
        def feed(event)
          @emitted.clear
          return false unless event.type == :cc
          n = event.note
          ch = event.channel
          return false unless n.is_a?(Integer) && ch.is_a?(Integer)
          ch &= 15
          v = event.raw.to_i
          t = event.time

          if SELECT.key?(n) || n == RESET
            flush_channel(ch, t)
            @selections.follow(ch, n, v)
            return SELECT.key?(n)
          end

          if (n == DATA_MSB || n == DATA_LSB) && @selections.selected?(ch)
            half(ch, ch, n == DATA_MSB, v, t)
            return true
          end

          if (n == INCREMENT || n == DECREMENT) && @selections.selected?(ch)
            flush_slot(ch, t)
            step(ch, n == INCREMENT ? 1 : -1, v, t)
            return true
          end

          return false unless n < 64 && (@classify || @pairs[n & 31])
          s = CHANNELS + ch * 32 + (n & 31)
          half(s, ch, n < 32, v, t)
          @pairs[n & 31] || (@merge && @state[s] == PAIR)
        end

        # Runs +events+ (in time order) through the decoder and returns
        # them with the decoded Events in place (+events+ itself when
        # nothing was decoded), sending out halves whose window ended before
        # +to+ (the read's end).
        def decode(events, to)
          out = nil
          i = 0
          while i < events.length
            e = events[i]
            if !@waiting.empty? && expire(e.time) > 0
              out ||= events[0...i]
              out.concat(@emitted)
            end
            if reads?(e)
              feed(e)
              unless @emitted.empty?
                out ||= events[0...i]
                out << e
                out.concat(@emitted)
                i += 1
                next
              end
            end
            out << e if out
            i += 1
          end
          if !@waiting.empty? && expire(to) > 0
            out ||= events.dup
            out.concat(@emitted)
          end
          out || events
        end

        private

        def reset_state
          # Per slot: :msb or :lsb waiting, its value byte, the time it
          # came, the end of its window; MSBs alone in a row; for pair
          # slots the classification (UNKNOWN, PAIR, INDEPENDENT), evidence
          # of two controls in a row, and the halves' last values
          @wait = Array.new(SLOTS)
          @wait_byte = Array.new(SLOTS)
          @wait_time = Array.new(SLOTS)
          @deadline = Array.new(SLOTS)
          @lone = Array.new(SLOTS, 0) # (pair slots; Data Entry counts per parameter in @lone_params)
          @lone_params = {}
          # Parameters (keys as @values) and pair slots that sent an LSB:
          # their values are 14-bit (see ParamValue#bits)
          @lsb_params = {}
          @lsb_slots = Array.new(SLOTS, false)
          @state = Array.new(SLOTS, UNKNOWN)
          @counter = Array.new(SLOTS, 0)
          @last_msb = Array.new(SLOTS)
          @last_lsb = Array.new(SLOTS)
          @pair_sink&.clear_pair_states
          # The slots waiting (Integers; a short list instead of a scan)
          @waiting = []
        end

        def key(kind, ch, number)
          k = kind == :rpn ? 0 : (kind == :nrpn ? 1 : 2)
          (k << 18) | (ch << 14) | number
        end

        # True if slot +s+ gives values: Data Entry, an opted-in pair, a
        # detected pair.
        def decoding?(s)
          s < CHANNELS || @pairs[(s - CHANNELS) & 31] || (@merge && @state[s] == PAIR)
        end

        # The waiting slot whose window ended first before +time+, or nil.
        def due_slot(time)
          best = nil
          bd = nil
          i = 0
          w = @waiting
          while i < w.length
            s = w[i]
            d = @deadline[s]
            if d < time && (bd.nil? || d < bd)
              best = s
              bd = d
            end
            i += 1
          end
          best
        end

        # A Data Entry or pair half (+msb+ true for the MSB) of value byte
        # +v+ at time +t+, in slot +s+ of channel +ch+.
        def half(s, ch, msb, v, t)
          w = @wait[s]
          if w && w != (msb ? :msb : :lsb) && t <= @deadline[s]
            # (the other half, within the window: one value now)
            m = msb ? v : @wait_byte[s]
            l = msb ? @wait_byte[s] : v
            clear_wait(s)
            set_lone(s, ch, 0)
            classify(s, ch, m, l) if s >= CHANNELS && @classify
            give(s, ch, (m << 7) | l, true, true, false, t, t) if decoding?(s)
            return
          end

          # (a second MSB, or LSB, before the first was paired: the first
          # goes alone, at once; a window already over goes at its end)
          release(s, w && @deadline[s] < t ? @deadline[s] : t) if w

          if msb
            if s < CHANNELS || @pairs[(s - CHANNELS) & 31]
              if lone(s, ch) >= @lone_limit
                # (a sender that never sends LSBs: no more waiting)
                give(s, ch, v << 7, true, false, false, t, t)
                return
              end
            end
          else
            set_lone(s, ch, 0)
          end
          @wait[s] = msb ? :msb : :lsb
          @wait_byte[s] = v
          @wait_time[s] = t
          @deadline[s] = t + @window
          @waiting << s
        end

        # MSBs alone in a row for slot +s+ on channel +ch+: per selected
        # parameter for Data Entry (the maintainer, 2026-12-12: "Per
        # parameter"; kept beside the value memory, under the same keys,
        # so it grows only with the parameters that sent an MSB alone), per
        # channel and controller for pairs.
        def lone(s, ch)
          return @lone[s] if s >= CHANNELS
          kind = @selections.kind(ch) or return 0
          @lone_params[key(kind, ch, @selections.number(ch))] || 0
        end

        def set_lone(s, ch, count)
          if s >= CHANNELS
            @lone[s] = count
            return
          end
          kind = @selections.kind(ch) or return
          k = key(kind, ch, @selections.number(ch))
          # (no entry for a parameter that never sent an MSB alone)
          return if count == 0 && !@lone_params.key?(k)
          @lone_params[k] = count
        end

        # Classifies pair slot +s+ on channel +ch+ from both halves (+m+,
        # +l+) arriving together, against their last values (see the class
        # description).
        def classify(s, ch, m, l)
          m0 = @last_msb[s]
          l0 = @last_lsb[s]
          @last_msb[s] = m
          @last_lsb[s] = l
          return if m0.nil? || l0.nil?

          dm = m - m0
          dl = l - l0
          d14 = (dm << 7) + dl
          if (dm == 0 && dl != 0) || ((dm == 1 || dm == -1) && d14.abs <= WRAP_LIMIT)
            # (the MSB re-sent unchanged, or a wrap: only a pair does that)
            @counter[s] = 0
            set_state(s, ch, PAIR)
          elsif dm != 0 && dl != 0 && dl.abs <= SMOOTH_LIMIT
            # (both moving smoothly: two controls moved together)
            return if @state[s] == PAIR
            @counter[s] += 1
            set_state(s, ch, INDEPENDENT) if @counter[s] >= COUNTER_LIMIT
          end
        end

        def set_state(s, ch, state)
          return if @state[s] == state
          @state[s] = state
          @pair_sink&.pair_state_changed(ch, (s - CHANNELS) & 31, state)
        end

        # Sends slot +s+'s waiting half out alone at time +at+ (and drops a
        # pair's detection).
        def release(s, at)
          w = @wait[s]
          return unless w
          ch = s < CHANNELS ? s : (s - CHANNELS) / 32
          byte = @wait_byte[s]
          came = @wait_time[s]
          clear_wait(s)
          decode = decoding?(s)
          if s >= CHANNELS
            # (a lone half: a pair always comes together)
            if w == :msb
              @last_msb[s] = byte
            else
              @last_lsb[s] = byte
            end
            @counter[s] = 0 if @state[s] == UNKNOWN
            set_state(s, ch, UNKNOWN) if @state[s] == PAIR
          end
          return unless decode

          if w == :msb
            set_lone(s, ch, lone(s, ch) + 1)
            give(s, ch, byte << 7, true, false, false, at, came)
          else
            kind, number = param_of(s, ch)
            old = kind && @values[key(kind, ch, number)]
            # (an LSB alone: a fine adjustment of the remembered MSB;
            # nothing to adjust without one)
            give(s, ch, (old & ~127) | byte, false, true, false, at, came) if old
          end
        end

        def clear_wait(s)
          @wait[s] = nil
          @wait_byte[s] = nil
          @wait_time[s] = nil
          @deadline[s] = nil
          @waiting.delete(s)
        end

        # Sends out everything waiting on channel +ch+ at +t+ (a new
        # selection or a reset).
        def flush_channel(ch, t)
          return if @waiting.empty?
          flush_slot(ch, t)
          base = CHANNELS + ch * 32
          32.times { |n| flush_slot(base + n, t) if @wait[base + n] }
        end

        def flush_slot(s, t)
          release(s, t) if @wait[s]
        end

        # [kind, number] of slot +s+ on channel +ch+: the selected
        # parameter for Data Entry, the pair's controller.
        def param_of(s, ch)
          if s < CHANNELS
            kind = @selections.kind(ch)
            kind ? [kind, @selections.number(ch)] : nil
          else
            [:cc14, (s - CHANNELS) & 31]
          end
        end

        # Steps the selected parameter's remembered value (see the class
        # description).
        def step(ch, dir, byte, t)
          kind, number = param_of(ch, ch)
          return unless kind
          old = @values[key(kind, ch, number)]
          ask = kind == :nrpn && @nrpn_step == :data ? dir * (byte > 0 ? byte : 1) : dir
          if old.nil?
            # (nothing to step: a relative step, its sign and size only)
            give(ch, ch, nil, false, false, ask, t, t, kind: kind, number: number)
            return
          end
          m = old >> 7
          l = old & 127
          if kind == :rpn && number == 0
            # (pitch bend sensitivity: cents, wrapping at 100 into semitones)
            l += dir
            if l >= 100
              m < 127 ? (m += 1; l = 0) : l = 99
            elsif l < 0
              m > 0 ? (m -= 1; l = 99) : l = 0
            end
            new = (m << 7) | l
          elsif kind == :rpn && MSB_STEPS.include?(number)
            new = ((m + dir).clamp(0, 127) << 7) | l
          else
            # (an NRPN by its data byte, 0 as 1, the maintainer, 2026-12-12;
            # other RPNs by one)
            new = (old + ask).clamp(0, 16383)
          end
          give(ch, ch, new, false, false, ask, t, t, kind: kind, number: number)
        end

        # Records and sends out a value of slot +s+'s parameter.
        def give(s, ch, value, msb_received, lsb_received, step, at, came, kind: nil, number: nil)
          kind, number = param_of(s, ch) unless kind
          return unless kind
          k = key(kind, ch, number)
          @values[k] = value unless value.nil?
          bits = seven_bit(s, k, lsb_received || (step && !value.nil?)) ? 7 : 14
          info = ParamValue.new(
            kind: kind, msb: kind == :cc14 ? number : number >> 7, lsb: kind == :cc14 ? number + 32 : number & 127,
            value: value, msb_received: msb_received, lsb_received: lsb_received, step: step, half_time: came, bits: bits
          )
          norm = value.nil? ? nil : (bits == 7 ? (value >> 7) / 127.0 : value / 16383.0)
          @emitted << Event.new(type: :param, channel: ch, note: number, value: norm, raw: value, time: at, param: info)
        end

        # True while the parameter (key +k+; pair slot +s+) has sent only
        # MSBs, after noting an LSB (+lsb+ true) if one came now.
        def seven_bit(s, k, lsb)
          if s >= CHANNELS
            @lsb_slots[s] = true if lsb
            !@lsb_slots[s]
          else
            @lsb_params[k] = true if lsb && !@lsb_params.key?(k)
            !@lsb_params.key?(k)
          end
        end
      end
    end
  end
end
