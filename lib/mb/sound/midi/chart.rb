module MB
  module Sound
    module MIDI
      # The last value of every controller and the last velocity of every
      # note, per channel and for all channels at once (midi-charts-1,
      # 2026-12-12: what the terminal UI's :midi_ccs and :midi_notes panes
      # show, in the console and in bin/midi/midi_cc_chart.rb and
      # midi_note_chart.rb).  A Session keeps one (Session#midi_chart),
      # written by its MidiInputs from every span's events on the render
      # thread, where they track the held notes (MidiInput#held_notes), and
      # read by any thread without a lock: the tables are preallocated
      # Arrays of Integers and booleans, so a write allocates nothing, and
      # a reader may see a span's events half applied (a chart, not a log).
      #
      #     chart = MB::Sound::MIDI::Chart.new
      #     chart.event(MB::Sound::MIDI::Event.parse([0xB0, 7, 100], time: 0r), 480)
      #     chart.cc(7)            # => 100 (any channel)
      #     chart.cc(7, channel: 2) # => nil (channels counted from 1)
      #     chart.cc_frame(7)      # => 480 (the frame it changed on)
      #
      # Channels are counted from 1 here, as people type and see them;
      # nil means all channels, merged (the last event on any channel
      # wins, as the old charts showed).
      class Chart
        # Controllers and notes per channel.
        NUMBERS = 128

        # MIDI channels.
        CHANNELS = 16

        # The table row of all channels merged.
        ANY = CHANNELS

        # The sentinel of the recent-controller list (see #recent_ccs).
        HEAD = CHANNELS * NUMBERS

        # Decoded parameters kept (RPN, NRPN, 14-bit pairs: MIDI::ParamDecoder;
        # the least recent is replaced), after HEAD in the recent list.
        PARAM_SLOTS = 64

        # Parameter kinds by table code.
        KINDS = %i[rpn nrpn cc14].freeze

        # Controllers that select and enter RPN/NRPN data (hidden in #recent
        # by the parameter they made).
        PARAM_CCS = [6, 38, 96, 97, 98, 99, 100, 101].freeze

        # Changes so far (an Integer that grows with every event charted;
        # panes may skip work while it stands still).
        attr_reader :version

        def initialize
          size = (CHANNELS + 1) * NUMBERS
          @cc = Array.new(size)
          @cc_frame = Array.new(size)
          @velocity = Array.new(size)
          @held = Array.new(size, false)
          @note_frame = Array.new(size)
          @version = 0
          @last_cc = nil # (the table index of the last controller that changed)
          @last_note = nil # (the table index of the last note event)
          # The controllers per channel in the order they last moved, most
          # recent first (#recent_ccs): a doubly linked list through the
          # table indexes 0...CHANNELS * NUMBERS, HEAD its sentinel, so a
          # move to the front writes Integers only
          @next = Array.new(HEAD + 1 + PARAM_SLOTS)
          @prev = Array.new(HEAD + 1 + PARAM_SLOTS)
          @next[HEAD] = HEAD
          @prev[HEAD] = HEAD
          # Decoded parameters (#event of :param Events), per slot: kind
          # code, number, 0-based channel, 14-bit value, frame, and when it
          # was last used (for replacing); the latest RPN/NRPN frame per
          # channel and the latest 14-bit pair frame per channel and
          # controller (#recent hides the controllers they came from); how
          # the pair decoder classified each channel's controller pairs
          @p_kind = Array.new(PARAM_SLOTS)
          @p_number = Array.new(PARAM_SLOTS)
          @p_channel = Array.new(PARAM_SLOTS)
          @p_value = Array.new(PARAM_SLOTS)
          @p_step = Array.new(PARAM_SLOTS) # (the last step, Data Increment/Decrement; nil after a value)
          @p_bits = Array.new(PARAM_SLOTS) # (7 for a parameter that has only sent MSBs, else 14)
          @p_frame = Array.new(PARAM_SLOTS)
          @p_used = Array.new(PARAM_SLOTS, 0)
          @p_count = 0
          @p_clock = 0
          @rpn_frame = Array.new(CHANNELS)
          @pair_frame = Array.new(CHANNELS * 32)
          @pair_states = Array.new(CHANNELS * 32, 0)
        end

        # Charts +event+ (a MIDI::Event), which landed on Session frame
        # +frame+: a controller's value, a note-on's attack velocity (held
        # until its note-off), a note-off's release velocity (a note-on with
        # velocity 0 releases at 64, as MIDI::Event reads it).  Other
        # events are ignored.  Returns self.
        def event(event, frame)
          case event.type
          when :cc
            set_cc(event.channel, event.note, event.raw, frame)
          when :param
            pv = event.param
            set_param(pv.kind, event.note, event.channel, event.raw, frame, pv.step || nil, pv.bits == 7 ? 7 : 14)
          when :note_on
            set_note(event.channel, event.note, event.raw, true, frame)
          when :note_off
            set_note(event.channel, event.note, event.raw, false, frame)
          end
          self
        end

        # The last value (0..127) of controller +number+ on +channel+
        # (1..16; nil for any), or nil if it hasn't moved.
        def cc(number, channel: nil)
          @cc[index(number, channel)]
        end

        # The Session frame controller +number+ last moved on (+channel+ as
        # in #cc), or nil.
        def cc_frame(number, channel: nil)
          @cc_frame[index(number, channel)]
        end

        # The controller number that moved last (on any channel), or nil.
        def last_cc
          i = @last_cc
          i && i % NUMBERS
        end

        # The channel (1..16) of the controller that moved last, or nil.
        def last_cc_channel
          i = @last_cc
          i && i / NUMBERS + 1
        end

        # The note number that played or ended last (on any channel), or
        # nil.
        def last_note
          i = @last_note
          i && i % NUMBERS
        end

        # The channel (1..16) of the note that played or ended last, or nil.
        def last_note_channel
          i = @last_note
          i && i / NUMBERS + 1
        end

        # Note +note+'s last velocity (0..127) on +channel+ (as in #cc): its
        # attack velocity while held (see #held?), else the release
        # velocity of its note-off; nil if it hasn't played.
        def velocity(note, channel: nil)
          @velocity[index(note, channel)]
        end

        # True while note +note+ is held on +channel+ (as in #cc; for all
        # channels: the last event on any channel was a note-on).
        def held?(note, channel: nil)
          @held[index(note, channel)]
        end

        # The Session frame of note +note+'s last event (+channel+ as in
        # #cc), or nil.
        def note_frame(note, channel: nil)
          @note_frame[index(note, channel)]
        end

        # Yields what moved, most recent first, each once however often it
        # moved: controllers and decoded parameters (RPN, NRPN, 14-bit
        # pairs), as |kind (:cc, :rpn, :nrpn, :cc14), number (a controller,
        # or MSB * 128 + LSB, or a pair's MSB controller), channel (1..16),
        # value (0..127, or 0..16383 for parameters; nil for a parameter
        # that only ever stepped), frame, step (a parameter's last step,
        # Data Increment or Decrement: its signed size, a burst's on one
        # frame summed; nil after a value), bits (a parameter's: 7 while it has sent only MSBs, its
        # value then MSB * 128; else 14; nil for controllers)|, at most
        # +limit+, on +channel+ (1..16; nil: every channel).  A controller
        # that went into a decoded parameter (Data Entry and the RPN/NRPN
        # selection while that channel's parameters are newer; a pair's
        # two controllers while the pair's value is newer) is left out,
        # so a parameter moving is one row, not four.  Allocates nothing
        # per entry.  Returns the number yielded.
        def recent(limit, channel: nil)
          want = channel.nil? ? nil : Channel.of(channel)
          i = @next[HEAD]
          seen = 0
          steps = 0
          while !i.nil? && i != HEAD && seen < limit && steps < HEAD + PARAM_SLOTS
            if i > HEAD
              k = i - HEAD - 1
              ch = @p_channel[k]
              if want.nil? || ch == want
                yield KINDS[@p_kind[k]], @p_number[k], ch + 1, @p_value[k], @p_frame[k], @p_step[k], @p_bits[k]
                seen += 1
              end
            else
              ch = i / NUMBERS
              if (want.nil? || ch == want) && !absorbed?(ch, i % NUMBERS, @cc_frame[i])
                yield :cc, i % NUMBERS, ch + 1, @cc[i], @cc_frame[i]
                seen += 1
              end
            end
            i = @next[i]
            steps += 1
          end
          seen
        end

        # How the pair decoder classified controller +number+ (0..31, or
        # 32..63) on +channel+ (1..16): :unknown, :pair, or :independent
        # (MIDI::ParamDecoder#pair_state; for the history's hint).
        def pair_state(number, channel:)
          return :unknown unless number.is_a?(Integer) && number.between?(0, 63)
          ParamDecoder::STATES[@pair_states[Channel.of(channel) * 32 + (number & 31)]]
        end

        # Called by a MIDI::ParamDecoder when it classifies a pair anew
        # (+channel+ 0-based, +number+ 0..31, +state+ its Integer code).
        def pair_state_changed(channel, number, state)
          @pair_states[(channel & 15) * 32 + number] = state
          @version += 1
        end

        # Called by a MIDI::ParamDecoder that forgot its classifications.
        def clear_pair_states
          @pair_states.fill(0)
        end

        # Yields the controllers that moved, most recent first, each once
        # however often it moved (a knob turned for a while is one entry,
        # moved to the front): |number, channel (1..16), value, frame|, at
        # most +limit+ of them, only those on +channel+ (1..16; nil: every
        # channel).  Allocates nothing per entry.  A reader racing the
        # render thread may see one move half done (an entry left out or
        # seen twice for a frame), never a loop.  Returns the number
        # yielded.
        def recent_ccs(limit, channel: nil)
          want = channel.nil? ? nil : Channel.of(channel)
          i = @next[HEAD]
          seen = 0
          steps = 0
          while !i.nil? && i != HEAD && seen < limit && steps < HEAD + PARAM_SLOTS
            ch = i / NUMBERS
            if i < HEAD && (want.nil? || ch == want)
              yield i % NUMBERS, ch + 1, @cc[i], @cc_frame[i]
              seen += 1
            end
            i = @next[i]
            steps += 1
          end
          seen
        end

        # The last values of the controllers that moved on +channel+ (nil:
        # any), as { number => value } (the MIDI pane's knob rows, through
        # UI::Poll; allocates the Hash).
        def ccs(channel: nil)
          base = row(channel) * NUMBERS
          out = {}
          NUMBERS.times { |n| v = @cc[base + n]; out[n] = v unless v.nil? }
          out
        end

        # True if nothing has been charted (since the start or #clear).
        def empty?
          @version == 0
        end

        # Forgets every value.  Returns self.
        def clear
          [@cc, @cc_frame, @velocity, @note_frame, @p_kind, @p_number, @p_channel, @p_value, @p_step, @p_bits, @p_frame, @rpn_frame, @pair_frame].each { |a| a.fill(nil) }
          @p_used.fill(0)
          @pair_states.fill(0)
          @p_count = 0
          @held.fill(false)
          @next.fill(nil)
          @prev.fill(nil)
          @next[HEAD] = HEAD
          @prev[HEAD] = HEAD
          @last_cc = nil
          @last_note = nil
          @version = 0
          self
        end

        # Checks +channel+ (1..16, or nil for all), raising ArgumentError
        # with MIDI::Channel's count-from-1 hint otherwise.  Returns it.
        def self.channel!(channel)
          Channel.of(channel) unless channel.nil?
          channel
        end

        private

        # The table row of people's +channel+ (1..16, nil: ANY).
        def row(channel)
          channel.nil? ? ANY : Channel.of(channel)
        end

        def index(number, channel)
          raise ArgumentError, "MIDI numbers are 0 to #{NUMBERS - 1} (got #{number.inspect})" unless number.is_a?(Integer) && number >= 0 && number < NUMBERS
          row(channel) * NUMBERS + number
        end

        def set_cc(channel, number, value, frame)
          return if channel.nil? || number.nil? || value.nil?
          i = (channel & 15) * NUMBERS + number
          a = ANY * NUMBERS + number
          @cc[i] = value
          @cc[a] = value
          @cc_frame[i] = frame
          @cc_frame[a] = frame
          @last_cc = i
          to_front(i)
          @version += 1
        end

        # Moves table index +i+ to the front of the recent-controller list
        # (Integer writes only).
        def to_front(i)
          return if @next[HEAD] == i
          n = @next[i]
          unless n.nil?
            p = @prev[i]
            @next[p] = n
            @prev[n] = p
          end
          f = @next[HEAD]
          @next[i] = f
          @prev[i] = HEAD
          @prev[f] = i
          @next[HEAD] = i
        end

        # True if controller +n+ on 0-based channel +ch+, moved on
        # +frame+, went into a decoded parameter charted since (see
        # #recent).
        def absorbed?(ch, n, frame)
          return false if frame.nil?
          if PARAM_CCS.include?(n)
            f = @rpn_frame[ch]
            return !f.nil? && f >= frame
          end
          return false unless n < 64
          f = @pair_frame[ch * 32 + (n & 31)]
          !f.nil? && f >= frame
        end

        # Charts a decoded parameter (see #event) in its slot, moved to the
        # front of the recent list (Integer writes only).
        def set_param(kind, number, channel, value, frame, step = nil, bits = 14)
          return if channel.nil? || number.nil? || (value.nil? && step.nil?)
          code = kind == :rpn ? 0 : (kind == :nrpn ? 1 : 2)
          ch = channel & 15
          k = 0
          slot = nil
          while k < @p_count
            if @p_kind[k] == code && @p_number[k] == number && @p_channel[k] == ch
              slot = k
              break
            end
            k += 1
          end
          if slot.nil?
            if @p_count < PARAM_SLOTS
              slot = @p_count
              @p_count += 1
            else
              slot = 0
              k = 1
              while k < PARAM_SLOTS
                slot = k if @p_used[k] < @p_used[slot]
                k += 1
              end
            end
            @p_kind[slot] = code
            @p_number[slot] = number
            @p_channel[slot] = ch
          end
          @p_value[slot] = value
          # (a burst of steps on one frame shows as its sum, as the monitor's
          # summed row: EventFormat::StepBursts)
          step += @p_step[slot] if step && @p_step[slot] && @p_frame[slot] == frame
          @p_step[slot] = step
          @p_bits[slot] = bits
          @p_frame[slot] = frame
          @p_used[slot] = (@p_clock += 1)
          if code == 2
            @pair_frame[ch * 32 + (number & 31)] = frame
          else
            @rpn_frame[ch] = frame
          end
          to_front(HEAD + 1 + slot)
          @version += 1
        end

        def set_note(channel, note, velocity, held, frame)
          return if channel.nil? || note.nil? || velocity.nil?
          i = (channel & 15) * NUMBERS + note
          a = ANY * NUMBERS + note
          @velocity[i] = velocity
          @velocity[a] = velocity
          @held[i] = held
          @held[a] = held
          @note_frame[i] = frame
          @note_frame[a] = frame
          @last_note = i
          @version += 1
        end
      end
    end
  end
end
