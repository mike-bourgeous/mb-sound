module MB
  module Sound
    class Notes
      # Base for channel-wide values (controllers, bend, pressure), which
      # Notes shares among every Notes instance on the same control stream
      # (see Notes.control_stream).  Reset all controllers (CC 121) returns
      # the value to its default where MIDI RP-15 says so (see #reset?).
      #
      # The output is smoothed (Notes::Smoother) over +:smooth+ (seconds or
      # a Length; :adaptive or a Range for adaptive smoothing; nil or true
      # for the default, Notes.control_smoothing or Notes.bend_smoothing,
      # followed live when it changes; false or 0 for exact steps on the
      # event samples), so controller steps don't zipper.
      class ChannelNode < Node::Held
        # The current value.
        def value
          level
        end

        private

        def handle(event)
          if event.reset_controllers?
            reset_value if reset?
          else
            update(event)
          end
        end

        # Updates the value from +event+.
        def update(event)
          raise NotImplementedError
        end

        # True if reset all controllers resets this value.
        def reset?
          true
        end

        # Returns the value to its default.
        def reset_value
          raise NotImplementedError
        end
      end

      # Pitch bend (see Notes#bend and Notes#bend_semitones): -1..1, or
      # semitones with the stream's bend range (MIDI::Event#bend_semitones)
      # or a fixed range.
      class Bend < ChannelNode
        declare_smooth
        param :range, -> { (0.0..48.0).at(2.0) }, role: :pitch, place: { nil => nil }, deliver: true, description: 'Semitones at full bend',
          read: -> { @range.is_a?(Numeric) ? @range : nil }, write: ->(v) { @range = v.to_f }

        # The output unit: nil for -1..1, :stream for semitones with the
        # stream's bend range, or a number of semitones for full bend.
        attr_reader :range

        def initialize(stream, range: nil, sample_rate: 48000, smooth: nil)
          super(stream, sample_rate: sample_rate)
          smooth_with(smooth, :bend)
          raise ArgumentError, "Bend range must be nil, :stream, or semitones (got #{range.inspect})" unless range.nil? || range == :stream || range.is_a?(Numeric)

          @range = range
          @bend = 0.0
          @event_range = nil
          @node_type_name = range.nil? ? 'Notes Bend' : "Notes Bend (#{range == :stream ? 'semitones' : "#{range} st"})"
          @spec = case range
                  when nil
                    MIDI::ControlSpec.bend
                  when :stream
                    st = MIDI::Event::DEFAULT_BEND_RANGE.to_f
                    MIDI::ControlSpec.bend(range: -st..st, description: "Pitch bend in semitones (the stream's bend range, #{MB::M.sigfigs(st, 3)} by default)")
                  else
                    MIDI::ControlSpec.bend(range: -range.to_f..range.to_f, description: "Pitch bend, #{MB::M.sigfigs(range.to_f, 3)} semitones")
                  end
        end

        settings :@range

        # The MIDI::ControlSpec describing this node's pitch bend (see
        # MIDI::ControlSpec.bend).
        attr_reader :spec

        # [#spec], for MIDI::ControlMap.
        def control_specs
          [@spec]
        end

        private

        def level
          case @range
          when nil then @bend
          when :stream then @bend * (@event_range || MIDI::Event::DEFAULT_BEND_RANGE).to_f
          else @bend * @range
          end
        end

        def update(event)
          return unless event.type == :bend
          @bend = event.value.to_f
          @event_range = event.bend_range
        end

        def reset_value
          @bend = 0.0
        end
      end

      # A MIDI controller's value mapped through its MIDI::ControlSpec (see
      # Notes#cc and the GM-named controls such as Notes#mod), starting at
      # the spec's default.  Reset all controllers (CC 121) returns the
      # controllers that MIDI RP-15 resets (RESET_CONTROLLERS) to their
      # defaults.  Values use the raw 7-bit number (MSB only for now),
      # except values between 7-bit steps (a clip's fitted controller lane
      # sends Float values; midi-import-1), which keep their fraction.
      class Control < ChannelNode
        declare_smooth
        exempt :spec, 'the controller and its range: what a knob declares'

        # Controllers reset by reset all controllers (RP-15): modulation,
        # expression (to its default, 127), and the pedals 64 to 69.
        RESET_CONTROLLERS = [1, 11, 64, 65, 66, 67, 68, 69].freeze

        # The MIDI::ControlSpec describing this controller.
        attr_reader :spec

        # Switches (ControlSpec curve :switch, e.g. portamento on/off) step
        # unless +:smooth+ gives a time.
        def initialize(stream, spec, sample_rate: 48000, smooth: nil)
          super(stream, sample_rate: sample_rate)
          @spec = spec
          smooth_with(smooth, spec.curve == :switch ? nil : :control)
          @value = spec.default_value
          @moved = nil # (the raw value it was last moved to, and of which controller)
          @moved_number = nil
          @plan_relevance_key = nil
          @node_type_name = "Notes CC #{spec.number} #{spec.name}"
        end

        # [#spec], for MIDI::ControlMap (which finds controller nodes in
        # graphs).
        def control_specs
          [@spec]
        end

        private

        def level
          @value
        end

        def update(event)
          return unless event.cc?(@spec.number)
          raw = event.raw || (event.value * 127).round
          fine = event.value * 127
          raw = fine if fine >= 0 && fine <= 127 && (fine - raw).abs > 1e-6 # (values outside 0..1 keep their clamped raw)
          @moved = raw
          @moved_number = @spec.number
          @value = @spec.value(raw)
        end

        # (where the controller stands, on this node's own range; of another
        # controller, nothing)
        def settings_kept(_was)
          @moved = nil unless @moved_number == @spec.number
          @value = @moved ? @spec.value(@moved) : @spec.default_value
        end

        def reset?
          RESET_CONTROLLERS.include?(@spec.number)
        end

        def reset_value
          @moved = nil
          @value = @spec.default_value
        end
      end

      # A decoded MIDI parameter (an NRPN, an RPN, or a 14-bit controller
      # pair; MIDI::ParamNumber), or a controller learned from the first
      # one moved, mapped onto +range+ along +curve+ (see Notes#nrpn and
      # Notes#learn).  It follows the same Events a knob with that +cc:+
      # follows: values at full 14-bit resolution (a parameter that has
      # only sent MSBs reaches its whole range in 7 bits), and Data
      # Increment/Decrement steps moving it 1/128 of the range each.
      # Reset all controllers leaves it where it is.
      class ParamControl < ChannelNode
        declare_smooth
        param :low, ->(n) { n.range_bounds.at(n.range.begin) }, role: :mod, place: { nil => nil }, deliver: true, description: 'Value at the bottom of the controller',
          read: -> { @range.begin }, write: ->(v) { move_range(v.to_f..@range.end) }
        param :high, ->(n) { n.range_bounds.at(n.range.end) }, role: :mod, place: { nil => nil }, deliver: true, description: 'Value at the top of the controller',
          read: -> { @range.end }, write: ->(v) { move_range(@range.begin..v.to_f) }
        option :curve, -> { MB::Sound::Param::CURVES.values.uniq }, role: :mod, place: { nil => nil }, description: 'How values run between them',
          read: -> { @scale }, write: ->(c) { @curve = c; @scale = MB::Sound::Param::CURVES[c]; move_range(@range) }
        exempt :default, 'the value until the controller first moves'
        exempt :param, 'which controller, not a number'

        # Controllers that carry RPNs and NRPNs (Data Entry, Increment,
        # Decrement, and the selections), never learned as themselves.
        CARRIERS = [6, 38, 96, 97, 98, 99, 100, 101].freeze

        # How far one step (Data Increment/Decrement) moves the position:
        # GraphNode::Knob::PARAM_STEP.
        STEP = 1/128r

        # The parameter followed: a MIDI::ParamNumber, a plain controller
        # number, or nil while learning.
        attr_reader :param

        # The output Range (its begin at position 0).
        attr_reader :range

        settings :@range, :@scale, :@param, :@default_position

        # The curve name (MB::Sound::Param::CURVES).
        attr_reader :curve

        # +param+ is anything MIDI::ParamNumber.of takes, or nil to learn
        # the first controller or parameter moved.  +default+ is the
        # starting value in +range+'s units (its begin if nil).
        def initialize(stream, param, range: 0.0..1.0, default: nil, curve: :linear, sample_rate: 48000, smooth: nil)
          super(stream, sample_rate: sample_rate)
          smooth_with(smooth, :control)
          raise ArgumentError, "Range must be a Range of numbers (got #{range.inspect})" unless range.is_a?(Range) && range.begin.is_a?(Numeric) && range.end.is_a?(Numeric)
          @scale = MB::Sound::Param::CURVES[curve] or
            raise ArgumentError, "Unknown curve #{curve.inspect} (#{MB::Sound::Param::CURVES.keys.join(', ')})"
          @curve = curve
          @range = range.begin.to_f..range.end.to_f
          @param = MIDI::ParamNumber.of(param)
          d = default.nil? ? @range.begin : default.to_f
          @default_position = value_position(d)
          @position = @default_position
          @value = position_value(@position)
          @plan_relevance_key = nil
          @node_type_name = "Notes #{@param ? MIDI::ParamNumber.text(@param) : 'learning'}"
          pair_on_decoder(stream)
        end

        # True while waiting for the first controller or parameter moved.
        def learning?
          @param.nil?
        end

        # Learns the next controller or parameter moved (see Notes#learn).
        # Returns self.
        def learn!
          @param = nil
          @node_type_name = 'Notes learning'
          self
        end

        # Nothing for MIDI::ControlMap yet: its specs name plain
        # controllers only.
        def control_specs
          []
        end

        # How far a hand moves the ends of the range.
        def range_bounds
          m = [@range.begin.abs, @range.end.abs, 0.5].max * 2
          (@range.begin < 0 || @range.end < 0 ? -m : 0.0)..m
        end

        private

        # (one that learns keeps what the old one learned)
        def settings_kept(was)
          @param ||= was[:@param]
          @position = @default_position unless @param == was[:@param]
          @value = position_value(@position)
        end

        # Values run over +range+ from the next block on.
        def move_range(range)
          @range = range
          @value = position_value(@position)
        end

        def level
          @value
        end

        def update(event)
          return unless event.type == :cc || event.type == :param

          if @param.nil?
            learned = learned_param(event) or return
            @param = learned
            @node_type_name = "Notes #{MIDI::ParamNumber.text(learned)}"
          end

          want = @param
          if want.is_a?(MIDI::ParamNumber)
            return unless want.match?(event)
          else
            return unless event.type == :cc && event.note == want
          end

          if event.type == :param && event.param.step && event.value.nil?
            @position = (@position + event.param.step * STEP).clamp(0, 1)
          else
            @position = event.value.to_f.clamp(0.0, 1.0)
          end
          @value = position_value(@position)
        end

        # What learning takes from +event+: a decoded RPN or NRPN as
        # itself, a plain controller as its number, nil for a 14-bit pair's
        # Event (its plain controller comes too) and the carriers.
        def learned_param(event)
          if event.type == :param
            return nil if event.param.kind == :cc14
            return MIDI::ParamNumber.new(kind: event.param.kind, number: event.note)
          end
          n = event.note
          n.is_a?(Integer) && !CARRIERS.include?(n) ? n : nil
        end

        # Opts the decoder making +stream+'s parameters (the stream's own,
        # or a live Session input's) in to a 14-bit pair (as
        # GraphNode::Knob#pair_on_source).
        def pair_on_decoder(stream)
          p = @param
          return unless p.is_a?(MIDI::ParamNumber) && p.kind == :cc14
          d = stream.respond_to?(:param_decoder) ? stream.param_decoder : nil
          if d.nil?
            hub = stream.respond_to?(:source) && stream.source.respond_to?(:hub) ? stream.source.hub : nil
            d = hub.param_decoder if hub.respond_to?(:param_decoder)
          end
          d&.pair(p.number)
        end

        # Where the :exp curve starts, as a share of the range's larger end,
        # for an end at 0: 60 dB below it, since there is no such curve
        # from 0.
        EXP_FLOOR = 1e-3

        # The value at position +pos+, whichever of the ends and the curve
        # was turned first: a range from 0 rises from EXP_FLOOR, and one
        # across 0 bends the same way over its span.
        def position_value(pos)
          lo, hi, by = curve_ends
          MB::Sound::Param::Scale.value(pos.to_f, lo, hi, @scale).to_f + by
        end

        # The position of value +v+ (the inverse), within 0..1.
        def value_position(v)
          lo, hi, by = curve_ends
          p = MB::Sound::Param::Scale.position(v - by, lo, hi, @scale).to_f
          p.finite? ? p.clamp(0.0, 1.0) : 0.0
        end

        # The ends the curve runs between, and what is added to it.
        def curve_ends
          lo = @range.begin
          hi = @range.end
          return [lo, hi, 0.0] if @scale != :exp || (lo * hi > 0 && lo.finite? && hi.finite?)
          return [1.0, 1.0, lo - 1.0] if lo == hi
          span = hi - lo
          return [span * EXP_FLOOR, span * (1 + EXP_FLOOR), lo - span * EXP_FLOOR] if lo * hi < 0
          lo == 0 ? [hi * EXP_FLOOR, hi, 0.0] : [lo, lo * EXP_FLOOR, 0.0]
        end

        def reset?
          false
        end

        def reset_value
        end
      end

      # Channel pressure (aftertouch), 0..1 (see Notes#pressure).
      class Pressure < ChannelNode
        declare_smooth

        def initialize(stream, sample_rate: 48000, smooth: nil)
          super(stream, sample_rate: sample_rate)
          smooth_with(smooth, :control)
          @pressure = 0.0
          @node_type_name = 'Notes Pressure'
        end

        # The MIDI::ControlSpec of channel pressure (MIDI::ControlSpec.pressure).
        def spec
          MIDI::ControlSpec.pressure
        end

        # [#spec], for MIDI::ControlMap.
        def control_specs
          [spec]
        end

        # Starts at the pressure +node+ (a Pressure on the same stream that
        # has read it for longer) holds.
        def start_from(node)
          @pressure = node.value
          state_moved!
        end

        private

        def level
          @pressure
        end

        def update(event)
          @pressure = event.value.to_f if event.type == :channel_pressure
        end

        def reset_value
          @pressure = 0.0
        end
      end
    end
  end
end
