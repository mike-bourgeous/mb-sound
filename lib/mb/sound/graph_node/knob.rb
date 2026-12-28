require 'weakref'

module MB
  module Sound
    module GraphNode
      # A named value that a performer turns (contract K6 in
      # design/notes/arrangement.md): `knob :cut, (100.hz..8000.hz).at(800.hz)`
      # in the console, then `knob(:cut)` wherever a graph
      # takes a number or a node, and `turn :cut, 3000, over: 2.bars` to move
      # it.  One object everywhere: its Spec is ControlSpec-shaped (name,
      # default, range, curve, unit, cc, takeover), plans read it as a param
      # (Plan::Op::Param, a fill while it holds still, so planned graphs keep
      # fusing), MIDI controllers can move it (#listen, #learn), and
      # MIDI::ControlMap lists it.
      #
      # A knob's value is a function of the session frame: a list of
      # segments, each starting on an exact frame (a held value, a ramp over
      # a number of frames shaped by an MB::Sound::Curve, or a node it
      # follows).  So changes land on their exact sample and ramps have the
      # same values at any buffer size (ramps and holds are computed from
      # the frame alone; a followed node gives what it gives at that buffer
      # size).
      #
      # Every consumer gets its own Reader (#get_sampler), and readers never
      # advance the knob: a Session advances each of its knobs once per
      # buffer (Session::Knobs), and readers return that buffer's values, so
      # one knob can drive any number of graphs, including players that are
      # muted and asleep.  A knob outside a Session advances as its readers
      # read it (each reader counts its own frames).
      #
      # Ramps start from the value on the frame before they land (a ramp
      # interrupting another ramp, or a node being followed, carries on from
      # where it was), and move in the knob's own scale: linearly for
      # +curve: :linear+ knobs, in octaves (log) for +curve: :exp+ ones.
      #
      #     cut = GraphNode::Knob.new(:cut, 800, range: 100..8000, curve: :exp)
      #     play 110.hz.saw.lp4(cut)
      #     cut.ramp_to(3000, frames: 96000, frame: cut.next_frame)   # (Session#turn does this)
      class Knob
        include GraphNode
        node_traits memory: :none

        # How a knob's value relates to a 0..1 position (its scale for
        # ramps, MIDI controllers, and snapshot crossfades): MB::Sound::Param's
        # curve names (canonical :linear and :exp; :lin, :exponential, :log,
        # and :db are aliases).
        CURVES = MB::Sound::Param::CURVES.reject { |_, c| c == :switch }.freeze

        # How a MIDI controller takes over: :pickup waits until the
        # controller passes the knob's position (no jumps), :jump moves the
        # knob right away.
        TAKEOVERS = [:pickup, :jump].freeze

        # The knob's description, built from an MB::Sound::Param (+param+,
        # the declaration: typed values, names-table ranges, checks) and
        # shaped like MIDI::ControlSpec (contract K6): +name+ (a Symbol),
        # +default+ (the starting value as a plain number in the param's
        # base unit: Hz for 2400.hz, seconds, the gain of -12.db), +range+
        # (a Range of Floats in that unit; 0..1 when the declaration has
        # none), +curve+ (:linear or :exp), +unit+ (a String for display,
        # or nil), +cc+ (a MIDI controller number, or nil), +takeover+
        # (:pickup or :jump), and +smooth+ (seconds over which a turn
        # without +over:+ glides, a declick; 0 for exact jumps).
        # +description:+ goes into the Param (rack knobs and document knob
        # lines have one).  +clamp: false+ lets the knob's default, turns,
        # follows, and modulation leave its range (the range still scales
        # controllers and the TUI; "sometimes going out of bounds is
        # interesting").
        #
        # The default may be a typed value or a ranged default:
        # `Spec.new(name: :cut, default: (150.hz..8000.hz).at(2400.hz))`.
        #
        # +bits+ (midi-params-1): a controller 0..31 follows its 14-bit pair
        # (n with n + 32) by itself while the input's decoder holds the two
        # as a detected pair (MIDI::ParamDecoder#decodes_pair?), else its
        # 7 bits; +bits: 7+ pins it to 7 bits; +bits: 14+ asks for the pair
        # outright and becomes `cc: [n, n + 32]` (MIDI::ParamNumber).
        #
        # +step+ (midi-params-2; the maintainer, 2026-12-12: "Steps move the
        # knob"): how far one unit step of a parameter's Data Increment or
        # Decrement (CC 96/97: a stepping encoder) moves the knob, a
        # fraction of its range (PARAM_STEP, 1/128, when nil: 128 clicks
        # across the range).  Steps move the knob from where it is.
        class Spec < Data.define(:name, :default, :unit, :cc, :takeover, :smooth, :param, :bits, :step)
          def initialize(name:, default: nil, range: nil, curve: nil, unit: nil, cc: nil, takeover: :pickup, smooth: Session::Fades::DECLICK_SECONDS, description: nil, clamp: true, param: nil, bits: nil, step: nil)
            unless step.nil? || (step.is_a?(Numeric) && step.real? && step > 0 && step <= 1)
              raise ArgumentError, "step: is a fraction of the knob's range for each step of a stepping parameter, above 0 and at most 1 (1/128r by default; got #{step.inspect})"
            end
            raise ArgumentError, "Knob names must be Symbols (got #{name.inspect})" unless name.is_a?(Symbol)
            cc, bits = Spec.bits_of(cc || param&.cc, bits)
            if curve && !CURVES.key?(curve)
              raise ArgumentError, "Unknown knob curve #{curve.inspect} (#{CURVES.keys.map(&:inspect).join(', ')})"
            end
            param ||= MB::Sound::Param.new(name: name, default: default, range: range, curve: curve, unit: unit, cc: cc, description: description, clamp: clamp)
            # (a list of choices, an option's `range: %i[lp4 lp2]`: whole
            # steps through them, the value a choice's place, counted from 0)
            choices = param.choices? ? param.range : nil
            raise ArgumentError, "Knob #{name.inspect} needs two choices or more (got #{choices.inspect})" if choices && choices.length < 2
            raise ArgumentError, "Knob #{name.inspect} holds numbers, not #{MB::Sound::Param.describe_type(param.type)}" unless choices || param.numeric? || (param.default.nil? && param.range.nil?)
            raise ArgumentError, "Knob #{name.inspect} needs a range with two ends (got #{param.range.inspect})" if param.range && !choices && !param.bounded?
            raise ArgumentError, "Takeover must be #{TAKEOVERS.map(&:inspect).join(' or ')} (got #{takeover.inspect})" unless TAKEOVERS.include?(takeover)

            r = choices ? (0.0..(choices.length - 1).to_f) : param.magnitude_range || (0.0..1.0)
            lo = r.begin
            hi = r.end
            raise ArgumentError, "Range must go up (got #{param.range.inspect})" unless hi > lo
            c = param.curve
            c = :linear if c == :switch # (a pedal's declaration as a knob: turned through its range)

            default = if param.default.nil? then lo
                      elsif choices then choices.index(param.default)
                      else MB::Sound::Param.magnitude(param.default)
                      end
            raise ArgumentError, "Default must be a number (got #{default.inspect})" unless default.is_a?(Numeric) && default.real?
            if param.range.nil? && param.clamp && !default.to_f.between?(lo, hi)
              # (ux-1 item 30: `knob(:drive, 10)` was silently 1)
              MB::Sound.live_error(ArgumentError.new(
                "Knob #{name.inspect} starts at #{Knob.number(default)}, outside the default range 0..1, so it would be limited to " \
                "#{Knob.number(default.to_f.clamp(lo, hi))}; give it a range: knob #{name.inspect}, #{Knob.number(default)}, range: #{Spec.suggest_range(default)}"
              ))
            end
            default = param.clamp ? default.to_f.clamp(lo, hi) : default.to_f
            smooth = MB::Sound::Length.seconds(smooth).to_f
            raise ArgumentError, "smooth: must be 0 or more seconds (got #{smooth})" unless smooth >= 0

            unit = param.unit || (MB::Sound::Param::TYPE_UNITS[param.type] if param.type != :number)
            @scale = MB::Sound::Param::Scale.new(lo: lo, hi: hi, curve: c)
            @range = (lo..hi).freeze
            param = param.with(cc: cc) if param.cc != cc
            super(name: name, default: default, unit: unit&.to_s&.freeze, cc: param.cc, takeover: takeover, smooth: smooth, param: param, bits: bits, step: step)
          end

          # [cc, bits] for a knob's controller +cc+ and +bits+ (nil, 7, or
          # 14; see the class description): 14 turns a controller 0..31 into
          # its pair, 7 needs a plain controller.
          def self.bits_of(cc, bits)
            case bits
            when nil then [cc, nil]
            when 7
              raise ArgumentError, "bits: 7 pins a plain controller to 7 bits (cc: 1, bits: 7; got cc: #{cc.inspect})" unless cc.nil? || cc.is_a?(Integer)
              [cc, 7]
            when 14
              return [cc, nil] if cc.is_a?(MIDI::ParamNumber)
              raise ArgumentError, "bits: 14 is for a controller 0..31 and its pair (cc: 1, bits: 14 is cc: [1, 33]; got cc: #{cc.inspect})" unless cc.is_a?(Integer) && cc < 32
              [MIDI::ParamNumber.new(kind: :cc14, number: cc), nil]
            else
              raise ArgumentError, "bits: is 7 or 14 (got #{bits.inspect})"
            end
          end

          # The knob's MB::Sound::Param::Scale (#range along #curve): the one
          # range mapping its positions, ramps, crossfades, controller moves,
          # and #mod read.
          attr_reader :scale

          # The range in the param's base unit (a Range of Floats; 0..1 when
          # the declaration has none): the #scale's span.
          attr_reader :range

          # :exp or :linear (a :switch declaration turns linearly): the
          # #scale's curve.
          def curve
            @scale.curve
          end

          # True when the declaration was a typed value (2400.hz rather
          # than 2400.0): #to_ruby prints it typed.
          def typed?
            v = param.default.nil? ? param.range&.begin : param.default
            !v.nil? && !(v.is_a?(Numeric) && !v.is_a?(MB::Sound::Decibels))
          end

          # The same Spec with +changes+ (the knob's options: default:,
          # range:, curve:, unit:, cc:, bits:, takeover:, smooth:): a new
          # declaration when any of the param's fields change.
          def respec(**changes)
            keep = changes.slice(:takeover, :smooth, :bits, :step)
            decl = changes.except(:takeover, :smooth, :bits, :step)
            return Spec.new(**to_h.merge(keep)) if decl.empty?
            fields = {
              default: choices? ? param.default : param.typed(default), range: param.implied ? nil : param.range, curve: param.curve == param.default_curve ? nil : param.curve,
              unit: param.unit, cc: cc, description: param.description, clamp: param.clamp,
            }
            if decl.key?(:range) && !decl.key?(:default) && decl[:range].is_a?(Range) &&
               MB::Sound::Param.type_of(decl[:range].begin || decl[:range].end) != MB::Sound::Param.type_of(fields[:default])
              fields[:default] = default # (a plain range for a typed knob: its plain value)
              fields[:unit] = unit unless decl.key?(:unit)
            end
            if decl.key?(:default) && !decl.key?(:range) && MB::Sound::Param.type_of(decl[:default]) == :number && typed?
              decl = decl.merge(default: param.typed(decl[:default])) # (a plain number for a typed knob: in its base unit)
            end
            # (a line pasted again, `knob :x, (lo..hi).at(value)`: its own
            # range, unit, and curve, not the old ones beside them)
            fields = fields.except(:range, :unit, :curve) if decl[:default].is_a?(MB::Sound::Param::Ranged)
            Spec.new(name: name, takeover: takeover, smooth: smooth, bits: keep.key?(:bits) ? keep[:bits] : bits, step: keep.key?(:step) ? keep[:step] : step,
                     **fields.merge(decl))
          end

          # The 0..1 position of +value+ (a number or a Numo::DFloat) in the
          # range (beyond 0..1 outside it; Param::Scale.position).
          def position(value)
            MB::Sound::Param::Scale.position(value, range.begin, range.end, curve)
          end

          # The value at position +pos+ (a Float or a Numo::DFloat;
          # Param::Scale.value).
          def value(pos)
            MB::Sound::Param::Scale.value(pos, range.begin, range.end, curve)
          end

          # True for a param of whole steps: its range is Integers
          # (Param#stepped?: `param :sync, (0..1).at(0)`, `knob :n, 4,
          # range: 1..8`), as the inspector's keys, the surface's encoder
          # detents, and the value's digits already read it.  Which knobs
          # hold only whole steps: GraphNode::Knob#steps?.
          def stepped?
            !!param&.stepped? || choices?
          end

          # True for a knob of a list of choices (an option's cell).
          def choices? = !!param&.choices?

          # The choice at value +v+ (its place in the list), for a knob of
          # choices (#choices?).
          def choice(v)
            list = param.range
            return param.default.nil? ? list[0] : param.default unless v.finite?
            list[v.round.clamp(0, list.length - 1)]
          end

          # The place of +choice+ in the list as the knob's value, or nil.
          def choice_value(choice) = param.range.index(choice)&.to_f

          # How far past the midpoint between two steps (a fraction of a
          # step) a controller must go before a stepped knob takes the next
          # step (#stepped_value's +from+): a 0..1 switch turns on above 0.6
          # and off below 0.4, so a fader resting near the middle doesn't
          # flip it back and forth.
          STEP_HYSTERESIS = 0.1

          # +v+ as a #stepped? param's knob holds it (Knob#stepped_value):
          # the nearest whole step (as a Float), else +v+ itself.  With +from+ (the value the
          # knob holds now: a fader or slider moving it), it stays at +from+'s
          # step until +v+ is more than STEP_HYSTERESIS past the midpoint
          # (his hardware test of live knobs M4, notes 8-10: a fader gave
          # the init voice's sync 0.29, 0.44, 0.82, all "on", each a rebuild).
          def stepped_value(v, from: nil)
            return v unless stepped? && v.is_a?(Numeric) && v.real? && v.finite?

            if from.is_a?(Numeric) && from.finite?
              n = from.round
              return n.to_f if (v - n).abs <= 0.5 + STEP_HYSTERESIS
            end
            v.round.to_f
          end

          # A range holding +value+ (for the hint when a default or a turn
          # is out of range): 0 to a round number above it, or from a
          # round number below it to 0.
          def self.suggest_range(value)
            v = value.to_f
            mag = 10**Math.log10([v.abs, 1e-9].max).ceil
            mag *= 10 if mag <= v.abs
            v >= 0 ? "0..#{Knob.number(mag)}" : "#{Knob.number(-mag)}..0"
          end

          # +value+ limited to the range (as a Float as it is, for a knob
          # declared with clamp: false).
          def clamp(value)
            param.clamp ? value.to_f.clamp(range.begin, range.end) : value.to_f
          end

          # Where a hand that moves the knob to +value+ from +from+ gets: a hand
          # stops at the range's ends, also on a knob whose code may leave the
          # range (clamp: false, an envelope's times).  One beyond an end already
          # (12 s, written in code) comes back step by step.
          def reached(value, from: nil)
            lo = range.begin
            hi = range.end
            if from.is_a?(Numeric) && from.real? && from.finite?
              lo = from if from < lo
              hi = from if from > hi
            end
            value.to_f.clamp(lo, hi)
          end

          # True where +value+ is at an end of the range, or past it (not for
          # steps: a switch is always at one).
          def end?(value) = !stepped? && (value <= range.begin || value >= range.end)

          # True unless the knob was declared with clamp: false.
          def clamp?
            param.clamp
          end

          # A MIDI::ControlSpec for this knob's controller +number+ (its
          # +cc+ by default; for MIDI::ControlMap and ACID XML), or nil
          # without one.
          def to_control_spec(number = cc)
            # (RPNs, NRPNs, and 14-bit pairs have no ControlSpec yet)
            return nil if number.nil? || number.is_a?(MIDI::ParamNumber)
            MIDI::ControlSpec.from_param(
              param, number: number, range: range, default_value: default, name: name.to_s,
              description: "Knob #{name.inspect}#{unit ? " (#{unit})" : ''}"
            )
          end

          # The arguments that declare this knob at +value+ (its default
          # unless given; a base-unit number), as text (+literal+ prints
          # values; Param.literal unless given): Param#declaration_args with
          # the name (+name+ unless nil), +cc+ (the knob's controller,
          # learned or declared; +bits+ 7 adds bits: 7), the knob's
          # takeover: and smooth: when they
          # aren't the defaults, and the description when +description+.
          # The same spelling for the console, recipes, and graph documents
          # (format 5).
          def call_args(value: default, cc: self.cc, bits: self.bits, literal: nil, name: self.name, description: false)
            lit = literal || MB::Sound::Param.method(:literal)
            options = []
            options << 'bits: 7' if bits == 7 && cc
            options << "step: #{lit.(step)}" if step
            options << "takeover: #{takeover.inspect}" unless takeover == :pickup
            options << "smooth: #{lit.(smooth)}" unless smooth == Session::Fades::DECLICK_SECONDS
            parts = param.declaration_args(value: choices? ? choice(value) : param.typed(value), literal: lit, cc: cc, description: description, options: options)
            parts[0] = name.to_sym.inspect
            parts
          end

          # The console line that defines this knob (`knob :cut,
          # (150.hz..8000.hz).at(2400.hz)`; see #call_args).
          def to_ruby
            "knob #{call_args.join(', ')}"
          end

          def to_s
            return "#{name.inspect} #{param.range.map(&:inspect).join(', ')}" if choices?
            "#{name.inspect} #{MB::M.sigfigs(range.begin, 4)}..#{MB::M.sigfigs(range.end, 4)}#{unit}" \
              "#{curve == :linear ? '' : " #{curve}"}#{cc ? " #{MIDI::ParamNumber.text(cc)}#{' (7-bit)' if bits == 7}" : ''}"
          end
        end

        # A value held from frame +start+ on.
        Hold = Struct.new(:start, :value)

        # A ramp from frame +start+ over +length+ frames to +to+ (the value
        # on frame start + length - 1 and after), shaped by +curve+ (an
        # MB::Sound::Curve or nil for linear).  +from+ is the value on the
        # frame before +start+, filled in when the ramp begins (unless
        # given).
        # +length+ is a Sequence::BarMove for a ramp in bars, which arrives on
        # its bar.  +terms+ are the ramp's Param::Scale#ramp_terms, filled in
        # when it first renders.
        Ramp = Struct.new(:start, :length, :to, :curve, :from, :terms)

        # Follows +source+ (a sampler) from frame +start+ on.  +map+ (a
        # Proc given each buffer as a Numo::DFloat) turns its output into
        # values, or nil to clamp it to the range.  +timeline_nodes+ are
        # Sequence::TimelineNodes in the source's graph (see #follow), and
        # +time+ the landing position in whole notes.  +label+ describes
        # it.  +pure+ is the followed node when its value is a function of
        # the timeline position alone (tempo LFOs, constants, their sums
        # and products: MIDI::Param::Graph), counted from +time+, so
        # #value_at can answer any position exactly (beats-timing-1).
        # +knobs+ are the knobs that the source reads (#follows_me?).
        # +glide+ is how many frames (or a Sequence::BarMove) it takes to go
        # over to the source from +from+ (the knob's value as it starts, unless given), in the knob's
        # scale and along +curve+ (nil: evenly); +gate+ is how far it is,
        # and +last+ where it goes if the source ends on the way.
        Follow = Struct.new(:start, :source, :map, :timeline_nodes, :label, :time, :pure, :knobs, :glide, :from, :curve, :gate, :last)

        # A MIDI controller move landing on frame +start+: +position+ (0..1)
        # from controller +cc+.
        # (+delta+: a step of a stepping parameter, a fraction of the range
        # to move from where the knob is; +position+ nil then; +takeover+:
        # the controller's own, :pickup or :jump, nil for the knob's: a
        # control without a motor picks up whatever the knob says, live
        # knobs M2)
        Move = Struct.new(:start, :position, :cc, :delta, :takeover)

        # How far one unit step of a stepping parameter moves a knob
        # without its own +step:+ (Spec): 1/128 of its range, so an encoder
        # sending one step per click turns it across in 128 clicks.
        PARAM_STEP = 1/128r

        @controller_generation = 0
        @cable_changes = 0

        class << self
          # Counts changes to any knob's list of cables, for what is kept
          # about their sources (Session::Strip#cable_reads).
          attr_accessor :cable_changes

          # Counts changes to any knob's own controller (cc:, bits:, a
          # stream it listens to): the controller layer keeps its list of
          # the sound's bindings until it moves (Controls::Layer).
          attr_reader :controller_generation

          # Notes a change to a knob's controller (see
          # .controller_generation).
          def controllers_changed! = @controller_generation += 1

          # A number for each knob made, counting up (Knob#serial).
          def next_serial = @serials += 1
        end
        @serials = 0

        # Reads a knob for one consumer (see Knob#get_sampler): the values of
        # the buffer its Session is rendering, or (outside a Session) the
        # next frames by its own count.
        class Reader
          include GraphNode
          include ByFrame
          node_traits memory: :none

          # The Knob read.
          attr_reader :knob

          # The params it is of the instrument whose graph this is
          # (Arrangement::TrackKnobs.declaring), or nil.
          attr_reader :declares

          def initialize(knob, declares: nil)
            @knob = knob
            @declares = declares
            @frame = nil
            @node_type_name = 'Knob'
            @held = nil
            @rate = nil
            @steady = nil
            @steady_value = nil
            @by_name = nil # (#by_name!)
            @leaving = nil # (#go_on_to: [the knob before, the frame it left, the glide's frames])
            @home = nil
            @home_knob = nil # (@home's own copy of the knob, once read there)
            @clock = nil
            @ahead = 0 # (#frame_after)
            @reads_ahead = false # (#read_ahead!)
            @steps = nil # (#sample_at_rate)
          end

          # The voice this reader is in (Session::Container::Voice), whose own
          # copy of the knob it reads while the voice holds a source on it.
          attr_reader :home

          def home=(voice)
            @home = voice
            @home_knob = nil
          end

          # The voice's copy of the knob, or nil where it reads the knob
          # itself.
          private def voice_knob
            return @home_knob = nil unless @home && @knob.in_voices? && !@by_name
            @home_knob ||= begin
              @clock = @frame = nil # (its frames are the voice's from here)
              @home.knob_here(@knob)
            end
          end

          def sample(count)
            return nil if count == 0
            return follow_read(count) if @follow
            return sample_at_rate(count) if @rate
            v = read_knob(next_frame_for(count), count)
            if v.is_a?(Numo::NArray)
              @held = nil
              v
            else
              @held = v.to_f
              @knob.steady_buffer(count, v)
            end
          end

          # The number the knob held for the whole of the last buffer read
          # (#sample), or nil while it moved (GraphNode::Held: nodes with a
          # number path read a holding knob as that number, exactly).
          def held_value
            @held
          end

          # Moves past +count+ samples without reading them (a Synth lane
          # skipped while idle), returning self.
          def advance(count)
            return self if @home && voice_knob # (a voice's own time stands still as it sleeps)
            return next_frame_for(count) && self unless @rate

            @steps = Port::Steps.new(@knob.sample_rate, @rate) unless @steps&.between?(@knob.sample_rate, @rate)
            n = @steps.need(count)
            next_frame_for(n) if n > 0
            @steps.pass(count, n, @knob.latest_value)
            self
          end

          def sample_rate
            @rate || @knob.sample_rate
          end

          # Reads the knob at another rate than its Session's (inside an
          # oversampled or resampled part of a graph; live-params-6: a knob
          # everywhere put under an oversampled lp4 raised
          # SampleRateSupportError): each buffer of +count+ frames at that
          # rate reads the knob's frames for the same span of time, a
          # holding knob as its number, a moving one held per sample.
          def sample_rate=(rate)
            rate = rate.to_f
            @rate = rate == @knob.sample_rate ? nil : rate
            self
          end

          # How many frames of +knob+ (the knob read, or a voice's copy of it)
          # +count+ samples read.
          def knob_frames(count, knob = @knob) = @rate ? [(count * knob.sample_rate / @rate).round, 1].max : count

          # A plan read the knob for this reader (it held) up to frame +frame+,
          # further than the block at the Session's frame +clock+ went: from
          # here on the reader is asked itself, every block, and keeps count
          # (Plan::Region#watch_pace).
          def read_ahead!(clock, frame)
            @reads_ahead = true
            return if @home_knob || @clock == clock # (it counts the voice's frames, or was asked in that block)

            @clock = clock
            @frame = frame
          end

          def reads_ahead? = @reads_ahead

          # Itself (GraphNode::FromHeld has several).
          def knob_readers = [self]

          # The knob's frames for +count+ of this reader's, each held until the next
          # (Port::Steps): counted, so that a part inside `.oversample`, which reads
          # ahead for its filter, reads the frames it is at.
          private def sample_at_rate(count)
            k = voice_knob || @knob
            @steps = Port::Steps.new(k.sample_rate, @rate) unless @steps&.between?(k.sample_rate, @rate)
            n = @steps.need(count)
            if n == 0 && @clock != (@home_knob ? @home.frame_here : @knob.clock_frame)
              # (its part rested: a sampler asks at its notes alone)
              @steps.restart
              n = @steps.need(count)
            end
            v = n > 0 ? read_knob(next_frame_for(n), n) : @steps.last || @knob.latest_value
            if v.is_a?(Numo::NArray)
              @held = nil
              return @steps.hold(v, count)
            end

            @steps.pass(count, n, v)
            @held = v.to_f
            return @steady if @steady && @steady.length == count && @steady_value.eql?(v)

            @steady_value = v
            @steady = Numo::SFloat.new(count).fill(v).freeze
          end

          # Port type of the output (see GraphNode::Traversable#port_type).
          def port_type
            :control
          end

          def sources
            { knob: @knob }
          end

          def name
            @knob.name.to_s
          end

          def to_s
            "Knob #{@knob.name.inspect} (#{@knob.value_string})"
          end

          # MIDI controllers this knob listens to (see MIDI::ControlMap).
          def control_specs
            @knob.control_specs
          end

          # The knob's value at a timeline position (see Knob::ValueAt), so
          # a reader works as a MIDI::Param too.
          def value_at(pos = nil, frame: nil, transport: nil, stream: nil)
            @knob.value_at(pos, frame: frame)
          end

          # See Knob::ValueAt#choose.
          def choose(*choices)
            @knob.choose(*choices)
          end

          # Plan layer: a param read every block (Plan::Op::Param), a fill
          # while the knob holds still.
          include Plan::Describable

          def plan_describe(p)
            p.param(self, complex: false)
          end

          def plan_inputs
            []
          end

          # This block's value (a Float while the knob holds still over the
          # block) or its buffer.
          def plan_param(count)
            return follow_read(count) if @follow
            if @rate
              buf = sample_at_rate(count)
              return @held || buf # (holding: its number, as the unplanned path reads it)
            end
            read_knob(next_frame_for(count), count)
          end

          # The node this reader passes on instead of its knob (a member
          # cable's map node on this reader's lane; live knobs M4), or nil.
          attr_reader :follow

          # Reads +node+ in place of the knob from the next read on, until
          # #unfollow!: a plan compiled when this reader fed its node keeps
          # running, with the cable, until a rebuild elsewhere fuses the
          # map node that took this reader's place (see
          # Knob::MemberCable).  The knob stops holding for plans meanwhile
          # (Knob#follows_begin), so every block calls #plan_param.
          def follow!(node)
            raise ArgumentError, "#{name}: a reader at #{sample_rate} Hz can't follow a node at #{node.sample_rate}" if node.sample_rate != sample_rate
            @follow = node
            @held = nil
            self
          end

          # The Session frame of the span this reader last read (nil
          # before the first or outside a Session).
          def last_clock = @clock

          # Stops following (see #follow!).
          def unfollow!
            @follow = nil
            self
          end

          # (see #follow!: the followed node's samples, the reader's own
          # frames kept counting)
          private def follow_read(count)
            next_frame_for(@rate ? [(count * @knob.sample_rate / @rate).round, 1].max : count)
            @held = nil
            @follow.sample(count)
          end

          # The knob's (see Knob#plan_param_state), or this reader's own copy of
          # it (#by_name!).
          def plan_param_state
            return nil if @rate || @reads_ahead || (@home && @knob.in_voices? && !@by_name) # (the voice's copy: asked in Ruby)
            @by_name ? @by_name.state : @knob.plan_param_state
          end

          def plan_complex?
            false
          end

          def value_string
            @knob.value_string
          end

          # The reader's own frame count, or nil for a Session's knob: its
          # readers take their frames from the Session (#clock_frame), and a
          # plan reading a holding knob in C skips the call that counts them
          # (Knob#plan_param_state; live-params-4).
          def plan_snapshot
            @knob.session ? nil : [@frame, @clock]
          end

          # (nil, a Session's knob: the next read starts at the Session's
          # frame, as a reader that hasn't read this span does)
          def plan_restore(snapshot)
            @frame, @clock = snapshot || [nil, nil]
          end

          # Reads +knob+ from now on instead (a graph document's knob
          # joining a Session knob of the same name; see
          # Session::Knobs#adopt_knobs).
          def rebind(knob)
            raise ArgumentError, "Readers read Knobs (got #{knob.class})" unless knob.is_a?(Knob)
            @by_name&.leave(@knob)
            @knob = knob
            @frame = nil
            @clock = nil
            @by_name&.join(knob)
            self
          end

          # Reads by name: a reader outside the sound that owns the knob (a
          # pad's filter on :"lead/cutoff"), which goes on to the knob of that
          # name in the sound heard next (#go_on_to; Session::Sounds).  Plans
          # read it from a state of its own, so they keep running when it
          # does.
          def by_name!
            return self if @by_name
            @by_name = ByName.new(self).tap { |b| b.join(@knob) }
            Plan.settings_changed! # (a plan compiled before reads the knob's own state)
            self
          end

          # True for a reader that reads by name (#by_name!).
          def by_name? = !@by_name.nil?

          # What has the state plans read (#plan_param_state) and passes it on
          # (Knob#add_state_mirror): its knob, or its own.
          def state_source = @by_name || @knob

          # Reads +knob+ from session frame +frame+ on, gliding there from the
          # value the one before had, as a turn does.
          def go_on_to(knob, frame)
            glide = knob.spec.choices? ? 0 : (knob.spec.smooth.to_f * knob.sample_rate).round
            old = @leaving ? @leaving[0] : @knob
            rebind(knob)
            @leaving = [old, frame, glide]
            @by_name.asked
            GraphNode.structure_changed(self, only: true) # (lists of the graph's nodes have the knob)
            self
          end

          # What a by-name reader keeps: the state plans read (Knob's
          # #plan_param_state, copied each span), through a mirror that
          # doesn't keep the reader's graph alive.  It passes the state on as a
          # knob does (#add_state_mirror: FromHeld).
          class ByName
            attr_reader :state
            alias plan_param_state state

            def initialize(reader)
              @reader = WeakRef.new(reader)
              @state = Numo::DFloat[0, 0]
              @asked = false
              @mirrors = nil
            end

            def add_state_mirror(m)
              @mirrors = (@mirrors || []).reject { |x| x.respond_to?(:gone?) && x.gone? } + [m]
              m.mirror(@state)
            end

            def remove_state_mirror(m) = @mirrors &&= @mirrors - [m]

            def join(knob) = knob.add_state_mirror(self)
            def leave(knob) = knob.remove_state_mirror(self)

            # The state while the reader is between two knobs: asked in Ruby.
            def asked
              @asked = true
              @state[0] = 0
              @mirrors&.each { |m| m.mirror(@state) }
            end

            def settled(knob)
              @asked = false
              mirror(knob.plan_param_state)
            end

            def mirror(state)
              return if @asked
              @state[1] = state[1]
              @state[0] = state[0]
              @mirrors&.each { |m| m.mirror(@state) }
            end

            # True once the reader left with its graph.
            def gone? = !@reader.weakref_alive?
          end

          private

          # The knob's values for frames [+f+, +f+ + +count+), or those of the
          # one before it up to the frame it left (#go_on_to).
          def read_knob(f, count)
            return @home_knob.read(f, count) if @home_knob
            return @knob.read(f, count) unless @leaving

            old, at, glide = @leaving
            return old.read(f, count) if f + count <= at
            if f >= at + glide
              @leaving = nil
              @by_name.settled(@knob)
              return @knob.read(f, count)
            end
            out = Numo::SFloat.zeros(count)
            n = (at - f).clamp(0, count)
            out[0...n] = old.read(f, n) if n > 0
            now = @knob.read(f + n, count - n)
            m = [at + glide - f - n, count - n].min
            if m > 0
              was = old.value
              t = (Numo::DFloat.new(m).seq + (f + n - at + 1)) / glide
              out[n...(n + m)] = was + ((now.is_a?(Numo::NArray) ? now[0...m] : now) - was) * t
            end
            out[(n + m)..] = now.is_a?(Numo::NArray) ? now[m..] : now if n + m < count
            out.freeze
          end

          # The first frame of the block this read covers: the first frame
          # the Session is rendering for this reader's player (see
          # Knob#clock_frame), then on from there for further reads in the
          # same buffer (a graph read in pieces, e.g. a Synth's lanes split
          # where they fall asleep), or this reader's own count outside a
          # Session.
          def next_frame_for(count)
            c = @home && voice_knob ? @home.frame_here : @knob.clock_frame
            f = if c.nil?
                  @frame || @knob.block_frame
                elsif c == @clock && @frame && @frame > c
                  @frame
                elsif c != @clock
                  frame_after(c)
                else
                  c
                end
            @clock = c
            @frame = f + count
            f
          end
        end

        # The knob's Spec.
        attr_reader :spec

        # The Session that advances this knob every buffer (nil outside
        # one).
        attr_reader :session

        # The sound that owns this knob (a Session::Container, whose #table
        # has it; Session::Sounds), or nil for the Session's own: a knob made
        # with `knob`, a track's level, an effect's.
        attr_accessor :sound

        # True for a knob of a track's effects or its clip
        # (Arrangement::TrackKnobs.knob_for), which stays while its sounds
        # change.
        attr_accessor :of_track

        # Its place among all knobs, in the order they were made: how a
        # Session lists them.
        attr_reader :serial

        # The sample rate frames are counted at.
        attr_reader :sample_rate

        # Runs the block (a save, or code printed to keep) with the knobs
        # COMPARE has at their definition reading as the edits it put aside
        # (Session::SoundEdits#put_aside), on this thread: a save keeps what
        # was made, whatever is listened to.  The sound is computed on
        # another thread, or outside the block, and doesn't change.
        def self.as_edited(&) = Internal.with_local(:mb_sound_knobs_as_edited, true, &)

        # Runs the block with the knobs as they play, also inside .as_edited.
        def self.as_heard(&) = Internal.with_local(:mb_sound_knobs_as_edited, nil, &)

        # Inside .as_edited, the edit COMPARE put aside: [:hold, value] or
        # [:follow, Follow] as #state_at gives them; else nil.
        def put_aside
          return nil unless @cell && Thread.current[:mb_sound_knobs_as_edited]

          @session&.put_aside(self)
        end

        # The value on the last frame rendered (the default before any).
        def value
          how, v = put_aside
          how == :hold ? v : @value
        end

        # What its readers hear: #value moved by its cables, on the last frame
        # rendered (a frame or so behind, read without a lock: for a picture,
        # which the painter draws).
        def heard
          out = @span_out
          out = out[-1] if out.is_a?(Numo::NArray) && !out.empty?
          (out.is_a?(Numeric) ? out : value).to_f
        end

        # The value a graph building now reads (GraphNode.build_value): the
        # value a turn of a build knob is heading to (#build_value=, set by
        # Session#turn before the rebuild it causes, which may build before
        # the turn lands), else #value with a turn landing with the next
        # block and its glide (#settled_value; not where an `over:` ramp ends):
        # `turn :"lead/sync", 1; start` in a console that has rendered nothing
        # yet built the value before the turn.
        def build_value
          return @build_value unless @build_value.nil?
          settled_value(ramps: :glide) || @value
        end

        # True while a turn of this build knob rebuilds its tracks
        # (#build_value=).
        def build_turned? = !@build_value.nil?

        # See #build_value (nil: #value).
        attr_writer :build_value

        # The next frame to render.
        attr_reader :next_frame

        # The first frame of the last block computed (where a new reader
        # outside a Session starts, so readers created for one graph read in
        # step), or the next frame before any.
        def block_frame
          @span_frame || @next_frame
        end

        # The MIDI controller learned or given (overrides the Spec's +cc+),
        # or nil.
        attr_reader :cc

        # 7 when the controller is pinned to 7 bits, else nil: a controller
        # 0..31 then follows its 14-bit pair while the input's decoder
        # holds it as one (see Spec; learned or given, overrides the Spec's
        # +bits+).
        attr_reader :bits

        # For a rack's knob (MB::Sound::RackMethods#rack_knob), its
        # Rack::KnobInfo (the rack, the knob's own name, the application
        # that made it, share:, follow:); nil for other knobs.
        attr_reader :rack_knob

        # The Session knob this standalone knob's readers were moved to
        # when it joined one of the same name (see #redirect), or nil.
        attr_reader :joined

        # Creates a knob named +name+ starting at +default+ (see Spec for
        # the options).  +session+ is the Session that advances it (see
        # Session::Knobs; Session#knob makes knobs), and +frame+ the first
        # frame it renders (the Session's frame counter).
        #
        # +initial+ starts the knob at another value than its Spec's
        # default (a rack instance's saved knob value; see Rack#using).
        def initialize(name, default = nil, session: nil, sample_rate: 48000, frame: 0, rack_knob: nil, initial: nil, **spec)
          @spec = Spec.new(name: name, default: default, **spec)
          @rack_knob = rack_knob
          @joined = nil
          @session = session
          @sound = nil
          @of_track = false
          @serial = Knob.next_serial
          @sample_rate = sample_rate.to_f
          @value = initial.nil? ? @spec.default : @spec.clamp(initial)
          @segment = Hold.new(frame, @value)
          @pending = []
          @next_frame = frame
          init_kept
          # (see #plan_param_state)
          @param_state = Numo::DFloat[0, 0]
          @steady = nil
          @steady_value = nil
          # Reused render buffers (two, alternating), their frozen views,
          # and scratch for ramps and follows (see #render; dropouts-2)
          @render_bufs = nil # (made on the first span rendered into a buffer: a knob at rest never needs them)
          @render_flip = 0
          @render_views = nil
          @ramp_t = nil
          @ramp_scratch = nil
          @follow_buf = nil
          @follow_range = nil
          @bad_follow = nil # (the follow whose bad numbers were reported)
          @cc = @spec.cc
          @bits = @spec.bits
          Knob.controllers_changed! if @cc
          @midi = nil
          @learning = nil
          @learn_from = nil
          @learn_bits = nil
          @step_segment = nil # (the segment the last controller move made, and its position: steps add up from there)
          @step_position = nil
          @step_value = nil # (a stepped knob's value from that move: Spec#stepped_value's +from+)
          @spent_moves = nil # (Moves that landed: #controller_move uses them again)
          @picked_up = false
          @cc_position = nil
          @cc_source = nil # (the control the last controller move came from: Move#cc)
          @lock = Mutex.new
          @node_type_name = 'Knob'
          @self_reader = nil
          @decisions = nil # timeline position => value decided there (see ValueAt; made on the first)
          @stepped = nil # read through #choose (see #stepped?)
          @implicit = false
          @build_value = nil
          @cell = nil
          @cable_amount = nil # (set at birth like the rest: a knob's shapes stay few)
          @cables = nil
          # (set as cables come, a controller is learned, the first mix is
          # rendered: named here so every knob has one shape)
          @cables_wired = 0 # (Cable#wired of the last)
          @leaving = nil # (cables taken out that still fade: #let_go)
          @waiting_cables = nil
          @in_voices = false # (#in_voices?)
          @follows = nil
          @state_mirrors = nil
          @deliveries = @delivering = nil # (nodes that take this knob's value at a block's start: #deliver_to)
          @delivered = nil
          @deliver_failed = nil
          @taken = nil # (the last value every node took: #put_back)
          @paced_at = nil # (the frame a moving knob's paced settings last took: #in_pace)
          @awake = true # (see #wake; its first span puts its number into its plan state)
        end

        # True for a knob a live graph read before it was defined
        # (Session::Knobs#knob: 0.5 of 0..1 until `knob :x, ...` defines it).
        attr_accessor :implicit

        # True for a knob that is a live cable's amount, or was one's: it
        # stays when the cable is unwired, and the next `wire` there takes
        # it over (Session::SoundEdits#cable_amount_knob).
        attr_accessor :cable_amount

        # A parameter's cell (live knobs M1a; Session::Container): what
        # the code wrote and what the sound's definition holds, beside the
        # knob's own value (live), so COMPARE, REVERT, and `update!` work
        # in situ (the maintainer's answer 1, 2026-12-18: "the baseline
        # lives in each parameter").  Nil for a knob that isn't a cell.
        # +base+ is the number the code itself wrote where a `with` wrote
        # another (Library::Variants), else nil.
        Cell = Struct.new(:container, :path, :kind, :written, :defined, :next_written, :base, keyword_init: true) do
          # The sound that holds it (for a knob of the track's own effects or
          # clip, the one there: Session::Sounds::TrackSound).
          def container
            c = self[:container]
            c.is_a?(Session::Sounds::TrackSound) ? c.sound : c
          end

          # The paths of the kinds a re-run carries (plan.md §1): the
          # panel, nodes named in the code, cables under them; role paths
          # (:"wah/lp4/resonance") start fresh.
          def kept? = kind == :panel || kind == :named

          def role? = kind == :role

          # True for a cell made from a number the code wrote at a declared
          # parameter (Session::Container#cell: a named or role path), which
          # plans and nodes read as that number while it holds
          # (GraphNode::Held.exact?); a panel cell is the instrument's knob,
          # read as knobs are.
          def literal? = kind == :named || kind == :role
        end

        # The knob's Cell, or nil (see Cell).
        attr_reader :cell

        # True if this knob holds only whole steps: a track's declared
        # param (it has a #cell) whose range is Integers (Spec#stepped?:
        # the init voice's `param :sync, (0..1).at(0)`).  Turns, faders,
        # sliders, and encoders land on whole steps (#stepped_value).  A
        # knob made by `knob` keeps every value its range holds, whatever
        # its range's type (`knob :energy, 0, range: 0..1` is a level).
        def steps?
          !@cell.nil? && @spec.stepped?
        end

        # +v+ as this knob holds it: a whole step for a knob that #steps?
        # (Spec#stepped_value, with +from+ for a controller's hysteresis),
        # else +v+ itself.
        def stepped_value(v, from: nil)
          steps? ? @spec.stepped_value(v, from: from) : v
        end

        # Sets the knob's Cell (+c+, or nil); its Session counts the change
        # (Session#knob_generation), since a cell decides whether a knob is on
        # a panel (Session::Knobs.panel_knob?).
        def cell=(c)
          @cell = c
          @session.knobs_changed! if @session.respond_to?(:knobs_changed!)
        end

        # True if this cell's value now differs from its definition (see
        # Cell): an edit COMPARE flips, REVERT undoes, and `update!` keeps.
        def edited?
          c = @cell or return false
          d = c.defined
          v = latest_value
          return false unless d.is_a?(Numeric) && v.is_a?(Numeric)
          (v - d).abs > 1e-9 * [d.abs, 1.0].max
        end

        # Changes the Spec (keeping the value and anything in progress),
        # e.g. when a knob is defined again.  +options+ as for Spec.
        def respec(**options)
          @spec = @spec.respec(**options)
          Session::Container::Run.wires_changed! if @in_voices
          # (ramps in progress move in the new scale)
          [@segment, *@pending].each { |seg| seg.terms = nil if seg.is_a?(Ramp) }
          if options.key?(:cc) || options.key?(:bits)
            @cc = @spec.cc
            Knob.controllers_changed!
            @bits = @spec.bits
            pair_on_source
          end
          self
        end

        # Takes +spec+ whole, with the sound that lands now
        # (Session::SoundEdits#turn_with_sound; made beforehand, so the
        # render thread only swaps it in).  The knob keeps its value and its
        # controller.
        def land_spec(spec)
          @lock.synchronize {
            @spec = spec
            [@segment, *@pending].each { |seg| seg.terms = nil if seg.is_a?(Ramp) }
            Session::Container::Run.wires_changed! if @in_voices
            next unless @deliveries
            @delivered = nil # (another list's nodes may follow it now: #takes_list?)
            wake
          }
          self
        end

        def name
          @spec.name
        end

        # What takes and sets from before live knobs M6 say for a cable around
        # the knob: `source.around(knob, amount)`, which this makes (and prints
        # as), with +depth+ a fraction of the knob's range in its own scale
        # (octaves for an :exp knob), kept within the range.  Write `around`, or
        # `wire :cut, 0.2.hz.lfo, 1.oct`, whose amount turns.
        def mod(source, depth: 0.25)
          raise ArgumentError, "mod needs a graph node to modulate by (got #{source.inspect})" unless source.respond_to?(:sample)
          raise ArgumentError, "depth: must be a number (got #{depth.inspect})" unless depth.is_a?(Numeric) && depth.real?

          lo, hi = range.begin, range.end
          amount = @spec.scale.exp? ? (depth * Math.log2(hi / lo)).oct : depth.to_f * (hi - lo)
          moved = source.around(self, amount)
          @spec.clamp? ? moved.aclip(lo, hi) : moved
        end

        # Joins +session+ (Session::Knobs#adopt_knobs): a standalone knob,
        # e.g. one from a graph document loaded outside the Session, counts
        # the Session's frames from +frame+ on, keeping its value and any
        # move in progress (shifted to the Session's frame count).  Raises
        # if the knob already belongs to a Session.
        def attach(session, frame:, sample_rate: @sample_rate)
          @lock.synchronize {
            raise ArgumentError, "Knob #{name.inspect} already belongs to a Session" if @session
            offset = frame - @next_frame
            @segment.start += offset
            @pending.each { |s| s.start += offset }
            @next_frame = frame
            @span_frame = nil
            @span_count = 0
            @span_out = nil
            @param_state[0] = 0
            @session = session
            @sample_rate = sample_rate.to_f
            wake
          }
          self
        end

        # Reads +knob+ instead where this knob is read directly (#sample),
        # after its readers were rebound to it (see Reader#rebind).
        def redirect(knob)
          @lock.synchronize { @joined = knob; wake }
          (@self_reader ||= Reader.new(self)).rebind(knob)
          self
        end

        def range
          @spec.range
        end

        # The knob its name means for what isn't part of its sound (a clip's
        # feel read from :"lead/cutoff", another track's path to it): itself
        # while its sound is the track's, else the one of the sound there now
        # (Session::Sounds#knob_now).
        def now = @sound && @session ? @session.knob_now(self) : self

        # A new Reader for one consumer (see the class description), so a
        # knob used by several nodes never needs a Tee.  While a warm-up
        # sandbox builds a graph (Session#warm_sandbox, the current
        # session), the Reader reads the sandbox's copy of this knob
        # instead (#sandbox_twin).
        def get_sampler
          Reader.new(sandbox_twin || self, declares: Arrangement::TrackKnobs.declared_as(self))
        end

        # The copy of this knob in the warm-up sandbox building a graph now
        # (Session.context's session, when it is a sandbox other than this
        # knob's session with a knob of this name), else nil.  A patch that
        # captured a session's knob (a set document's `cut = knob :cut, ...`
        # read by a track's block) built in a sandbox read the live knob,
        # so the warm-ups only built it: playing it there would have moved
        # the live knob ahead of its session.  Every built-only track in the
        # demos was one (tunnel_vision 2 of 8, night_bus 4 of 12, n109 13
        # of 18), and their first live buffers compiled and built their
        # tables on the render thread at a cold `start` (demo-cold-start-1).
        def sandbox_twin
          return nil if @session.nil?
          box = Session.context&.session
          return nil if box.nil? || box.equal?(@session) || !box.sandbox?
          twin = box.knob_named(name)
          twin.is_a?(Knob) && !twin.equal?(self) ? twin : nil
        end

        # Reads the knob directly (as one consumer).
        def sample(count)
          (@self_reader ||= Reader.new(self)).sample(count)
        end

        # Port type of the output (see GraphNode::Traversable#port_type).
        def port_type
          :control
        end

        def sources
          {}
        end

        def to_s
          "Knob #{name.inspect} (#{latest_value_string})"
        end

        def inspect
          "#<Knob #{name.inspect} #{typed_shown? ? latest_typed_string : latest_value_string}#{state_suffix}>"
        end

        # +v+ (a number this knob holds; its latest value by default) as the
        # console types it in the knob's unit, as `ruby :lead` prints it
        # (live knobs M1a's UX test): 900.hz for a frequency, 2.oct for
        # octaves, 3.db for an amount in dB, a gain that is exactly a tenth
        # of a dB as 6.db; else the number (Knob.number).
        def typed_text(v = latest_value)
          return v.inspect unless v.is_a?(Numeric)
          return @spec.choice(v).inspect if @spec.choices?
          Knob.typed_text(v, MB::Sound::Param.implied_unit(@spec, name))
        end

        # Number +v+ as typed in +unit+ (a Param's unit: 900.hz, 2.oct,
        # 6.db; a gain that is a short number of dB as 6.db).
        def self.typed_text(v, unit)
          n = Knob.number(v)
          case unit
          when 'Hz' then "#{n}.hz"
          when 'oct' then "#{n}.oct"
          when 'dB' then "#{n}.db"
          else
            t = MB::Sound::RubyValue.number(v.to_f, gains: true)
            t.end_with?('.db') ? t : n
          end
        end

        # True for a container's knobs (its cells, its cables' amounts:
        # Session::Container), which show their values as typed
        # (#typed_text).
        def typed_shown?
          return true if @cell
          n = MB::Sound::Session::Name[name]
          !!(!n.plain? && @session.respond_to?(:container?) && @session.container?(n.owner))
        end

        # #latest_value_string in the knob's unit (#typed_text), for a
        # container's knobs (#typed_shown?).
        def latest_typed_string
          v, note = @session.respond_to?(:knob_wait) ? @session.knob_wait(self) : [latest_value, nil]
          "#{typed_text(v)}#{" (#{note})" if note}"
        end

        # #value_string of the value the knob is heading to, with when it
        # lands when that is further than Session::Knobs::SHOWN_WAIT away
        # (Session#knob_wait: "900 (when playback starts)" in a fresh
        # console, "900 (lands 5:1)" for a turn at a launch point).
        def latest_value_string
          v, note = @session.respond_to?(:knob_wait) ? @session.knob_wait(self) : [latest_value, nil]
          return value_string if !v.is_a?(Numeric) || (v == @value && note.nil?)
          return "#{@spec.choice(v).inspect}#{" (#{note})" if note}" if @spec.choices?

          "#{Knob.number(MB::M.sigfigs(v, 4))}#{@spec.unit ? " #{@spec.unit}" : ''}#{" (#{note})" if note}"
        end

        def pretty_print(q)
          q.text(inspect)
        end

        # The value with its unit, e.g. "800 Hz".
        def value_string
          return @spec.choice(@value).inspect if @spec.choices?
          "#{Knob.number(MB::M.sigfigs(@value, 4))}#{@spec.unit ? " #{@spec.unit}" : ''}"
        end

        # MIDI controllers this knob listens to (see MIDI::ControlMap): its
        # ControlSpec if it has a controller.
        def control_specs
          s = @spec.to_control_spec(@cc)
          s ? [s] : []
        end

        # Plan layer, for a knob read directly (see Reader).
        include Plan::Describable

        def plan_describe(p)
          p.param(self, complex: false)
        end

        def plan_inputs
          []
        end

        def plan_param(count)
          (@self_reader ||= Reader.new(self)).plan_param(count)
        end

        # The state a plan reads this knob's value from in C without a Ruby
        # call (Plan::Region#gather, FastPlan.gather_params; live-params-4):
        # [1, value] while a Session's knob holds for the span its players
        # are rendering (#begin_span, #end_span), else
        # [0, ...] (the region calls the reader's #plan_param).  Readers in
        # a Session take their frames from it (#clock_frame), so one that
        # skips its call keeps time.
        def plan_param_state
          @param_state
        end

        # Starts a span the Session renders (Session::Knobs#advance_knobs,
        # after #read for it): plans read the knob in C while it holds for
        # the span (see #plan_param_state).
        def begin_span(frame, count)
          # (a knob at rest keeps its state from the last span: nothing to
          # render, plans read its number in C; research-knobs-s1 measured
          # 0.85 us a held knob a block otherwise, 2-3 points on an idle
          # designed voice)
          return if resting?

          poll_follows(frame) if @follows
          turn_gates if @broadcast
          out = read(frame, count)
          if out.is_a?(Numo::NArray) || @follows
            # (a reader following a member cable's map node until it fuses
            # is read in Ruby: Reader#follow!)
            @param_state[0] = 0
          else
            @param_state[1] = out.to_f
            @param_state[0] = 1
          end
          @state_mirrors&.each { |m| m.mirror(@param_state) }
          deliver(out.is_a?(Numo::NArray) ? out[0].to_f : out.to_f, moving: out.is_a?(Numo::NArray) ? frame : nil) if @deliveries
        end

        # Hands this knob's value to +node+'s setting +name+ at the start
        # of every block it changed in (GraphNode::Declared#deliver_setting:
        # an option's choice, or a number read once a block), and once now.
        # The nodes are held weakly: an old build's leave with it.  A value
        # +node+ refuses is said, and leaves it as the code made it.
        def deliver_to(node, name)
          @lock.synchronize {
            (@deliveries ||= ObjectSpace::WeakMap.new)[node] = name
          }
          v = latest_value
          put_back(@cell&.written) if v.is_a?(Numeric) && takes_list?(node, name) && !deliver_one(node, name, delivered_value(v))
          @lock.synchronize { @delivered = nil if @delivered != v; wake }
          self
        end

        # True if some node takes this knob's value (#deliver_to).
        def delivers? = !@deliveries.nil?

        # Has those nodes get ready for value +v+ (Declared#prepare_setting).
        def prepare_delivery(v)
          list = @lock.synchronize { @deliveries.to_a } # (WeakMap: [[node, name], ...])
          x = delivered_value(@spec.clamp(v))
          list.each { |node, name| node.prepare_setting(name, x) if node.respond_to?(:prepare_setting) }
          self
        end

        # Gives the nodes of #deliver_to value +v+, if it isn't what they
        # have.  While the knob moves, +moving+ is the block's first frame,
        # and a setting with a pace (Declared::Declaration#pace) waits for it.
        private def deliver(v, moving: nil)
          return if v == @delivered || (v.is_a?(Float) && v.nan?)

          @delivered = v
          x = delivered_value(v)
          # (node, name, node, name, ...: a moving knob comes here every block)
          list = []
          @lock.synchronize { @deliveries.each { |node, name| list << node << name } }
          list = in_pace(list, moving)
          refused = busy = false
          @delivering = Thread.current
          i = 0
          while i < list.length
            node = list[i]
            name = list[i + 1]
            i += 2
            next unless takes_list?(node, name)
            took = deliver_one(node, name, x, wait: false)
            took.nil? ? busy = true : refused ||= !took
          end
          @delivered = nil if busy # (a build is setting that node: again next block)
          return (@taken = v unless busy) unless refused
          put_back(@taken || @cell&.written)
        ensure
          @delivering = nil
        end

        # True where a node is given this knob's value as a block begins, and not
        # as the node is built (#deliver_to), which may be on the same thread: a
        # take that replays has its lines between, or inside, its blocks.
        def delivering? = @delivering.equal?(Thread.current)
        public :delivering?

        # Those of +list+ (#deliver) that take a value on this block.
        private def in_pace(list, moving)
          if moving.nil?
            @paced_at = nil
            return list
          end
          due = list
          if @paced_at
            due = []
            list.each_slice(2) { |node, name|
              pace = node.respond_to?(:declared) ? node.declared[name]&.pace : nil
              due << node << name unless pace && moving - @paced_at < pace * @sample_rate
            }
          end
          # (one that waits has yet to take where the knob lands)
          due.length == list.length ? @paced_at = moving : @delivered = nil
          due
        end

        # A switch some node refused goes back to +was+, the choice it had,
        # from the next frame: left there, it would show what doesn't play,
        # and a saved set would build with it.  (A number stays: it may be
        # on its way through.)
        private def put_back(was)
          return unless @spec.choices? && was.is_a?(Numeric) && was != latest_value
          set(was, frame: frame_to_come)
        end

        # True if +node+'s setting +name+ has the choices this knob holds now.
        # Two sounds may have other lists at one path (an instrument whose
        # `filter` is another filter): each one's nodes follow the knob while
        # it holds theirs, the one heard until the other lands.
        private def takes_list?(node, name)
          return true unless @spec.choices?
          d = node.respond_to?(:declared) ? node.declared[name] : nil
          d.nil? || !d.option? || d.param_for(node).range == @spec.param.range
        end

        # (this runs in the Session's knob walk, before any player: an error
        # here would stop everything that plays.  The node keeps the setting
        # it has, the others get theirs, and each error is said once.)
        # Returns whether it took it, or with +wait+ false nil while another
        # thread is setting it.
        private def deliver_one(node, name, x, wait: true)
          node.deliver_setting(name, x, wait: wait) ? true : nil
        rescue StandardError => e
          raise if @session.respond_to?(:raise_errors?) && @session.raise_errors?
          return false if (@deliver_failed ||= []).include?(e.message)
          @deliver_failed << e.message
          warn "#{self.name.inspect} at #{x.inspect}: #{e.class}: #{e.message}; what it sets stays as it was"
          false
        end

        # +v+ as #deliver_to gives it: a knob of choices' choice.
        private def delivered_value(v) = @spec.choices? ? @spec.choice(v) : v

        # Member cables whose lanes still follow (Knob::MemberCable): the
        # knob stops holding for plans until they fuse.  +watch+ is
        # polled each span (#poll_follows) and removed when it says so.
        def follows_begin(watch)
          @lock.synchronize {
            @follows = (@follows || []) + [watch]
            @param_state[0] = 0
            wake
          }
          self
        end

        # Readers made for a cable's amount (Knob::AmountReader) that copy
        # this knob's plan state each span (+reader+ #mirror), so they hold
        # in C as the knob does yet can fade on their own; and numbers worked
        # out from it (FromHeld::Mirror).  Those whose graph is gone leave
        # here, since a knob at rest never asks them.
        def add_state_mirror(reader)
          @lock.synchronize { @state_mirrors = (@state_mirrors || []).reject { |m| m.respond_to?(:gone?) && m.gone? } + [reader] }
          reader.mirror(@param_state)
          self
        end

        def remove_state_mirror(reader)
          @lock.synchronize {
            @state_mirrors = (@state_mirrors || []) - [reader]
            @state_mirrors = nil if @state_mirrors.empty?
          }
          self
        end

        # Has the gates of cables that came on or went off follow, gliding if
        # someone hears this knob.
        private def turn_gates
          @broadcast.each { |c| c.turn_gate(@session.nil? || @session.knob_heard?(self)) if c.turning? }
        end

        private def poll_follows(frame)
          list = @follows
          done = list.select { |w| w.fused?(frame) }
          return if done.empty?

          @lock.synchronize {
            @follows = @follows - done
            @follows = nil if @follows.empty?
          }
        end

        # Ends the span (see #begin_span): plans read it in Ruby until the
        # next, so a copy read between spans (the render pane's) reads it
        # at its own frames.  A knob at rest (#resting?) keeps its number,
        # the same at every frame, and goes to sleep: true then, and the
        # Session leaves it out of its walk until something wakes it (#wake).
        def end_span
          return true if @lock.synchronize { resting? ? (@awake = false; true) : false }

          @param_state[0] = 0
          @state_mirrors&.each { |m| m.mirror(@param_state) }
          false
        end

        # False while the knob sleeps: it rests (#resting?), and its Session
        # doesn't look at it each block (Session::Knobs#advance_knobs;
        # looking cost 0.7 us a cell a block, a quarter of a 128-frame
        # block at 1,000 cells: live knobs M5, spike 1).
        def awake? = @awake

        # The knob's place in its Session's walk (Session::Knobs): the knobs
        # move in the order they were made.
        def walk_order = @serial

        # True if the knob sleeps though it doesn't rest: something changed
        # it without waking it (Session::Knobs.walk = :check).
        def missed_wake?
          @lock.synchronize { !@awake && !resting? }
        end

        # Puts the knob back in its Session's walk.  Every write of a state
        # #resting? reads calls this inside the same @lock block, after the
        # write: #end_span decides under that lock too, so a wake from
        # another thread is never lost.
        private def wake
          return if @awake

          @awake = true
          @session&.knob_woken(self)
        end

        # True while the knob holds one number with nothing that could move
        # it by itself: a hold, no segment waiting, no live cable, no MIDI
        # controller it follows or is learning, not redirected, and plans
        # already reading that number (see #begin_span).  A turn (a new
        # segment), a cable, or a controller wakes it (#wake).
        def resting?
          s = @segment
          @param_state[0] == 1 && s.is_a?(Hold) && @pending.empty? && @broadcast.nil? && @follows.nil? && @midi.nil? && !@learning && @joined.nil? &&
            @param_state[1] == s.value && (@deliveries.nil? || @delivered == s.value) && !@in_voices
        end

        # The number held for the last buffer read as a node (see
        # Reader#held_value), or nil.
        def held_value
          @self_reader&.held_value
        end

        def plan_complex?
          false
        end

        def plan_snapshot
          @self_reader&.plan_snapshot
        end

        def plan_restore(snapshot)
          @self_reader&.plan_restore(snapshot)
        end

        # The first frame the knob's Session is rendering for the player
        # being rendered (a player starting or waking partway through a
        # buffer starts there), or nil when no Session is rendering it
        # (readers then count frames themselves).
        def clock_frame
          @session&.knob_frame
        end

        # What the knob is doing: :hold, :ramp, or :follow.
        def mode
          how, = put_aside
          return how if how

          case @segment
          when Ramp then :ramp
          when Follow then :follow
          else :hold
          end
        end

        # Where the knob is heading: the held value or the ramp's target
        # (nil while it follows a node).  Changes landing later aren't
        # counted.
        def target
          how, v = put_aside
          return (v if how == :hold) if how

          s = @segment
          s.is_a?(Follow) ? nil : s.is_a?(Ramp) ? s.to : s.value
        end

        # Where the knob ends up after the changes queued so far: [:follow,
        # source node] or [:hold, value] (a ramp counts as its target), from
        # the last queued hold, ramp, or follow, else the current segment
        # (set documents save send levels set but not yet rendered).
        def queued_state
          how, v = put_aside
          return [how, how == :follow ? v.source : v] if how

          @lock.synchronize {
            seg = @pending.reverse_each.find { |s| s.is_a?(Hold) || s.is_a?(Ramp) || s.is_a?(Follow) } || @segment
            case seg
            when Follow then [:follow, seg.source]
            when Ramp then [:hold, seg.to]
            else [:hold, seg.value]
            end
          }
        end

        # The source node while following one (else nil).
        def following
          how, v = put_aside
          return (v.source if how == :follow) if how

          @segment.is_a?(Follow) ? @segment.source : nil
        end

        # What the knob follows once the changes queued so far land: the
        # node given to #follow (a Knob for a knob followed by name, not the
        # branch or reader it samples) and the Follow's map (nil for a
        # plain follow), or nil when it ends up holding a value.  Printers
        # and documents write it as the `turn` that makes the follow
        # (knobs fixes 2, his hardware test's note 14: a followed LFO
        # printed and saved as one sampled number).
        def follow_source
          seg = put_aside&.last || @lock.synchronize { @pending.reverse_each.find { |s| s.is_a?(Hold) || s.is_a?(Ramp) || s.is_a?(Follow) } || @segment }
          return nil unless seg.is_a?(Follow)
          src = GraphNode.climb_tee_tree(seg.source)
          src = src.knob if src.is_a?(Reader)
          [src, seg.map]
        end

        # The knobs that what it follows reads (`knob(:m) * 2`: :m), or [].
        def followed_knobs
          seg = @lock.synchronize { @pending.reverse_each.find { |s| s.is_a?(Hold) || s.is_a?(Ramp) || s.is_a?(Follow) } || @segment }
          seg.is_a?(Follow) ? seg.knobs.to_a : []
        end

        # The value the knob holds once the changes landing on its next
        # frame have landed (a hold's value, a ramp's target), when it holds
        # still now and nothing rendered them yet; nil when none lands
        # there, it ramps or follows now, or what lands is a follow.
        # Documents save it (GraphIO::Document#knob_lines): a turn made just
        # before saving, like a song script's `level :vox, -14.db` landing
        # on the first frame, is the knob's value, not a move
        # (track-strip-2).  With +ramps+ false only a hold counts (readers
        # showing a value: a ramp starting now is still moving), with :glide
        # a ramp no longer than the knob's own smoothing too (a plain turn).
        def settled_value(ramps: true)
          how, v = put_aside
          return (v if how == :hold) if how

          @lock.synchronize {
            return nil unless @segment.is_a?(Hold)
            f = frame_to_come
            seg = @pending.select { |x| x.start <= f && !x.is_a?(Move) }.last
            case seg
            when Hold then seg.value
            when Ramp then seg.to if ramps && (ramps != :glide || glide?(seg))
            end
          }
        end

        # The value with the changes landing on the knob's next frame
        # (#settled_value), else the value on the last frame rendered: what
        # a reader showing, comparing, or saving the knob means.  In a
        # Session that renders nothing yet (a fresh console), turns, undo
        # steps, and a control surface's moves wait for its next frame, so
        # #value alone would show them only once something plays.
        def latest_value = settled_value || value

        # The number the knob was given last: #latest_value, but where the glide
        # of a plain turn ends while it still glides there.  An `over:` ramp
        # that moves is where it is, not where it ends.
        def given_value
          how, v = put_aside
          return (how == :hold ? v : latest_value) if how

          # (in one go: a turn landing between two looks gave a number between)
          @lock.synchronize {
            f = frame_to_come
            seg = @pending.select { |x| x.start <= f && !x.is_a?(Move) }.last
            case seg || @segment
            when Hold then seg ? seg.value : @value
            when Ramp then glide?(seg || @segment) || (seg && @segment.is_a?(Hold)) ? (seg || @segment).to : @value
            else @value
            end
          }
        end

        # True if changes land after the knob's next frame (moves a
        # document can't save; see #settled_value).
        def moves_after_next_frame?
          return false if put_aside

          @lock.synchronize { f = frame_to_come; @pending.any? { |x| x.start > f } }
        end

        # True for a Ramp no longer than the knob's own smoothing: a plain turn.
        private def glide?(ramp) = ramp.length.is_a?(Integer) && ramp.length <= (@spec.smooth.to_f * @sample_rate).round

        # The next frame anything can read: a knob at rest doesn't count
        # frames (#resting?), so its Session's where that is later (a turn
        # and a line reading the knob typed in one gap between blocks: the
        # line saw the number before the turn).
        private def frame_to_come
          f = @session.respond_to?(:frame) ? @session.frame : nil
          f && f > @next_frame ? f : @next_frame
        end

        # True while the knob ramps, follows a node, or has changes queued
        # (graph-io can't save moves yet, only values).
        def moving?
          how, = put_aside
          return how == :follow if how

          @lock.synchronize { !@segment.is_a?(Hold) || !@pending.empty? }
        end

        # The knob's state for undo (see Session::Knobs): [:hold, value] (a
        # ramp in progress counts as its target) or [:follow, Follow], with
        # the changes landing up to frame +frame+ (those already added for
        # that frame count; later ones don't).
        def state_at(frame)
          @lock.synchronize {
            s = ([@segment] + @pending).select { |x| !x.is_a?(Move) && x.start <= frame }.last || @segment
            case s
            when Follow then [:follow, s]
            when Ramp then [:hold, s.to]
            else [:hold, s.value]
            end
          }
        end

        # Holds +value+ from the start, exactly (a new cell at the number its
        # code wrote, before anything reads or turns it).
        def start_at(value)
          @lock.synchronize {
            next if @segment.value.eql?(value.to_f) || !@segment.is_a?(Hold) || !@pending.empty?
            @value = value.to_f
            @segment = Hold.new(@segment.start, @value)
            wake
          }
          self
        end

        # Holds +value+, forgetting what it held and what waits: a knob taken up
        # again that nothing reads (a send that comes back).
        def restart(value)
          @lock.synchronize {
            @pending.clear
            @value = @spec.clamp(value).to_f
            @segment = Hold.new(@next_frame, @value)
            wake
          }
          self
        end

        # Jumps to +value+ on frame +frame+ (gliding over the Spec's +smooth+
        # seconds unless +smooth+ is given; 0 for an exact jump).  The value
        # is limited to the range.  Returns self.
        def set(value, frame:, smooth: nil)
          smooth = @spec.smooth if smooth.nil?
          smooth = 0 if @spec.choices? # (a switch lands; it never passes through the choices between)
          frames = (smooth.to_f * @sample_rate).round
          return ramp_to(value, frames: frames, frame: frame) if frames > 1

          add_segment(Hold.new(frame, @spec.clamp(value)))
        end

        # Ramps to +value+ over +frames+ frames (or a Sequence::BarMove: a
        # length in bars) starting on frame +frame+,
        # shaped by +curve+ (an MB::Sound::Curve, a curve name like :smooth,
        # or nil for straight in the knob's scale), from where the knob is
        # (or from +from+: a jump there first).  Returns self.
        def ramp_to(value, frames:, frame:, curve: nil, from: nil)
          bars = frames.is_a?(Sequence::BarMove)
          frames = frames.round unless bars
          return add_segment(Hold.new(frame, @spec.clamp(value))) if !bars && frames <= 1
          # (a switch over a length lands at its end)
          return add_segment(bars ? Ramp.new(frame, frames, @spec.clamp(value)) : Hold.new(frame + frames, @spec.clamp(value))) if @spec.choices?

          curve = MB::Sound::Curve.from(curve)
          curve = nil if curve.respond_to?(:name) && curve.name == :linear
          add_segment(Ramp.new(frame, frames, @spec.clamp(value), curve, from && @spec.clamp(from)))
        end

        # Follows +node+ (any GraphNode; its output in the knob's units,
        # limited to the range, or through +map+, a Proc given each buffer
        # as a Numo::DFloat) from frame +frame+ until the next change.
        # With +transport+ (a Session's), nodes in its graph that follow
        # the timeline (tweens, tempo-synced LFOs) start counting
        # from the follow's first frame, as if launched there (automation
        # started by a turn plays from its beginning).  +time+ is the
        # landing position (for listings).  With +glide+ (frames) it goes over
        # to the node in that time, evenly in the knob's scale (octaves for a
        # cutoff) or along +curve+, from where it is or from +from+.  Returns
        # self.
        def follow(node, frame:, map: nil, time: nil, transport: nil, label: nil, glide: nil, from: nil, curve: nil)
          raise ArgumentError, "A knob follows a graph node (got #{node.inspect})" unless node.respond_to?(:sample) && node.respond_to?(:get_sampler)
          raise ArgumentError, "Knob #{name.inspect} can't follow itself" if node.equal?(self) || (node.is_a?(Reader) && node.knob.equal?(self))

          source = node.get_sampler
          rejoin(source)
          nodes = [node, *(node.respond_to?(:graph) ? node.graph : [])]
          @session&.read_by_name([source, *nodes].uniq(&:__id__))
          read = nodes.filter_map { |n| n.is_a?(Reader) ? n.knob : (n if n.is_a?(Knob)) }.uniq(&:__id__)
          nodes = nodes.grep(Sequence::TimelineNode).uniq
          if transport
            nodes.each { |n| start_followed(n, time, transport) }
          end
          pure = transport && time && map.nil? && Knob.timeline_pure?(node) ? node : nil
          curve = curve.nil? || curve == :linear ? nil : MB::Sound::Curve[curve]
          glide = nil if glide.is_a?(Integer) && glide <= 1
          add_segment(Follow.new(frame, source, map, nodes, label || Knob.label_of(node), time, pure, read, glide, (@spec.clamp(from) if from && glide), curve))
        end

        # True if +node+'s value is a function of the timeline position
        # alone, counted from where a follow starts it (see Follow):
        # tempo LFOs with fixed lengths, constants, and sums and products of
        # them (MIDI::Param::Graph's trees, without knobs).
        def self.timeline_pure?(node)
          MIDI::Param::Graph.check(node, 'A follow')
          MIDI::Param::Graph.nodes(node).all? { |n|
            case n
            when Knob, Reader then false
            when MB::Sound::Tone
              f = MIDI::Param::Graph.unwrap(n.frequency)
              f.respond_to?(:count) && f.count.nil? && f.respond_to?(:duration) && !f.duration.nil?
            else true
            end
          }
        rescue MIDI::Param::NotAParam
          false
        end

        # Follows again what +state+ (a Follow from #state_at) followed,
        # from frame +frame+ (for undo; the source carries on from where it
        # was), going over to it in +glide+ frames (+from+, +curve+: #follow).
        # With +transport+ what follows the timeline in it starts over, as
        # #follow has it start, at landing position +time+.  +last+ is the
        # number to go to if the source has no more to give.  Returns self.
        def refollow(state, frame:, glide: nil, from: nil, curve: nil, transport: nil, time: nil, last: nil)
          seg = state.dup
          if transport
            seg.time = time
            seg.timeline_nodes.each { |n| start_followed(n, time, transport) }
          end
          seg.start = frame
          seg.glide = (glide unless glide.is_a?(Integer) && glide <= 1)
          seg.from = (@spec.clamp(from) if from && seg.glide)
          seg.curve = curve.nil? || curve == :linear ? nil : MB::Sound::Curve[curve]
          seg.gate = nil
          seg.last = last
          rejoin(seg.source)
          add_segment(seg)
        end

        # Starts timeline node +n+ for a follow that lands at +time+: a tween
        # there, for good; others count from the turn (TimelineNode).
        private def start_followed(n, time, transport)
          n.start_followed(time || transport.position, transport: transport)
        end

        # Moves +source+, which nothing read for a while, to where the others
        # that read what it reads are, as a change lands (Knob.catch_up).
        private def rejoin(source)
          Knob.catch_up(source, @session.read_now) if @session&.landing_here?
        end

        # Listens to controller changes on +stream+ (a MIDI::Stream, e.g.
        # MB::Sound.midi_stream, or anything Stream.for takes) for the
        # knob's +cc+ (or the next controller moved, with #learn).
        # Controller values move the knob in its own scale (see Spec#value);
        # with +takeover: :pickup+ (the default) only once the controller
        # has passed the knob's position.  Pass nil to stop listening.
        # Returns self.
        #
        # A Session's MIDI input (Session::MidiInput) may be given instead
        # of a stream: the knob then reads each span's events on the frames
        # where the Session put them (the Session reads its inputs before
        # advancing knobs), so takes replay controller moves exactly.
        #
        # +at+: the stream's second to read from (see MIDI::Stream#reader).
        def listen(stream, at: nil)
          @lock.synchronize {
            @midi.close if @midi.respond_to?(:close)
            @midi = stream.is_a?(Session::MidiInput) ? stream : (stream && MIDI::Stream.for(stream).reader(at: at))
            @picked_up = false
            @cc_position = nil
            wake
          }
          Knob.controllers_changed!
          pair_on_source
          self
        end

        # The MIDI::Stream reader (or Session::MidiInput) this knob listens
        # to, or nil.
        def listening
          @midi
        end

        # Waits for the next controller moved on the stream given to
        # #listen (which must be set) and controls the knob with it from
        # then on (see #listen).  +from_frame+ ignores controllers moved
        # before that session frame (a learn landing partway through a
        # buffer).  Returns self.
        #
        # An RPN or NRPN moved is learned as that parameter, at its full
        # 14-bit resolution (the controllers carrying it, Data Entry and
        # the selection, are never learned while a parameter is selected
        # on their channel: MIDI::ParamDecoder#claims?).  A controller is
        # learned as itself (`cc: 1`), which follows its 14-bit pair by
        # itself while the decoder holds it as one; +bits: 14+ asks for
        # the pair outright (`cc: [1, 33]`), +bits: 7+ pins 7 bits.
        def learn(from_frame: nil, bits: nil)
          raise ArgumentError, "Knob #{name.inspect} isn't listening to MIDI (see #listen)" if @midi.nil?
          raise ArgumentError, "bits: is 7 or 14 (got #{bits.inspect})" unless [nil, 7, 14].include?(bits)
          @lock.synchronize { @learning = true; @learn_from = from_frame; @learn_bits = bits; @picked_up = false; @cc_position = nil; wake }
          self
        end

        # True while waiting for a controller to learn.
        def learning?
          !!@learning
        end

        # Sets the controller: a number 0..127, an RPN or NRPN ({ nrpn: 151
        # }, { rpn: 0 }, or by halves { nrpn: [1, 23] }), or a 14-bit pair ([1, 33]; see
        # MIDI::ParamNumber), nil to forget it.  Returns the controller.
        def cc=(number)
          number = MIDI::ParamNumber.of(number)
          @lock.synchronize { @cc = number; @bits = nil if number.is_a?(MIDI::ParamNumber); @learning = false; @picked_up = false; @cc_position = nil }
          Knob.controllers_changed!
          pair_on_source
        end

        # Pins the controller to 7 bits (7) or lets a controller 0..31
        # follow its 14-bit pair while the decoder holds it as one (nil);
        # 14 makes it the pair (`cc: [n, n + 32]`).  Returns the bits.
        def bits=(bits)
          cc, b = Spec.bits_of(@cc, bits)
          @lock.synchronize { @cc = cc; @bits = b; @picked_up = false; @cc_position = nil }
          Knob.controllers_changed!
          pair_on_source
          bits
        end

        # Follows the controller +other+ follows, as +other+ does (the knob of
        # this name in the sound before: Session::Container#knob_made).
        def take_controller(other)
          return self if other.cc.nil? && other.spec.takeover == @spec.takeover && other.spec.step == @spec.step
          respec(takeover: other.spec.takeover, step: other.spec.step)
          return self if other.cc.nil?
          self.cc = other.cc
          self.bits = other.bits if other.bits
          midi = other.listening
          # (a reader of its own on the same stream, from where that one is: the
          # stream's slowest may be a knob undo keeps, with moves long over)
          listen(midi.is_a?(MIDI::Stream::Reader) ? midi.stream : midi, at: (midi.cursor if midi.is_a?(MIDI::Stream::Reader))) if midi
          self
        end

        # True while this knob's plain controller follows its 14-bit pair
        # (on any channel; see Spec).
        def following_pair?
          cc = @cc
          return false unless @bits.nil? && cc.is_a?(Integer) && cc < 32
          d = midi_params
          !d.nil? && (0...16).any? { |ch| d.decodes_pair?(ch, cc) }
        end

        # The MIDI::ParamDecoder of the input this knob listens to (a
        # Session input's, or its stream's; a Session knob with its own
        # controller and no stream of its own, which the controller layer
        # serves: its Session's knob input's), or nil.
        def midi_params
          m = @midi
          m = @session.knob_midi if m.nil? && @cc && @session && !@session.closed?
          return m.param_decoder if m.is_a?(Session::MidiInput)
          m.respond_to?(:stream) && m.stream.respond_to?(:param_decoder) ? m.stream.param_decoder : nil
        end

        # True once a :pickup controller has caught the knob (reset when
        # something else moves it).
        def picked_up?
          @picked_up
        end

        # The values for frames [+frame+, +frame+ + +count+): a Float while
        # the knob holds that value over the whole block, else a frozen
        # Numo::SFloat.  Each block is computed once (a Session renders it
        # first; readers asking again get the same values), so this never
        # moves the knob back.  A block that starts after the last one
        # renders the frames in between first; one that starts before it
        # (a reader that fell behind) gets the current value.
        def read(frame, count)
          # (the body outside the block: a return from inside the block made
          # an imemo each read, ~4000 a second in tunnel_vision; dropouts-2)
          @lock.synchronize { read_locked(frame, count) }
        end
        include Kept # (#read_locked)

        # A frozen buffer of +count+ samples of +value+, reused while both
        # stay the same.
        def steady_buffer(count, value)
          buf = @steady
          return buf if buf && buf.length == count && @steady_value.eql?(value)
          @steady_value = value
          @steady = Numo::SFloat.new(count).fill(value).freeze
        end

        # +v+ as Ruby for listings: whole numbers without ".0", others with
        # up to 6 significant figures.
        def self.number(v)
          v = v.to_f
          v == v.round && v.abs < 1e15 ? v.round.to_s : MB::M.sigfigs(v, 6).to_s
        end

        # A short description of a node a knob follows.
        def self.label_of(node)
          node.is_a?(Reader) || node.is_a?(Knob) ? "knob(#{(node.is_a?(Reader) ? node.knob : node).name.inspect})" : node.to_s.lines.first.to_s.strip[0, 40]
        end

        private

        def state_suffix
          case @segment
          when Ramp then " -> #{MB::M.sigfigs(@segment.to, 4)}"
          when Follow then " following #{@segment.label}"
          else ''
          end
        end

        # Adds a segment (replacing any other change landing on the same
        # frame; a :pickup controller must catch the knob again).  A segment
        # for a frame already rendered lands on the next frame.
        def add_segment(seg)
          @lock.synchronize {
            seg.start = @next_frame if seg.start < @next_frame
            seg.length = seg.length.from(seg.start) if seg.is_a?(Ramp) && seg.length.is_a?(Sequence::BarMove)
            seg.glide = seg.glide.from(seg.start) if seg.is_a?(Follow) && seg.glide.is_a?(Sequence::BarMove)
            @pending.reject! { |s| s.start == seg.start && !s.is_a?(Move) }
            idx = @pending.bsearch_index { |s| s.start > seg.start } || @pending.length
            @pending.insert(idx, seg)
            @picked_up = false unless seg.is_a?(Move)
            wake
          }
          order_changed if seg.is_a?(Follow)
          self
        end

        # Moves on to +frame+: at once over a held number (a knob that
        # rested counts no frames; walking them took the render thread 0.3 us
        # a second rested, 100 ms for 100 knobs after an hour), rendering and
        # discarding what moves, or waits to, before then.
        def skip_to(frame)
          while @next_frame < frame
            if @segment.is_a?(Hold) && @midi.nil?
              nxt = @pending.first
              # (to the frame before it: what a follow reads, it reads from
              # its own first frame when that is inside the piece; #render)
              held = nxt && nxt.start < frame ? nxt.start - 1 : frame
              next @next_frame = held if held > @next_frame
            end
            render(@next_frame, MB::M.min(frame - @next_frame, 48000))
          end
        end

        # Computes frames [+frame+, +frame+ + +count+) (frame must be
        # @next_frame): a Float if one held value covers them, else a frozen
        # SFloat.
        def render(frame, count)
          read_midi(frame, count) if @midi

          out = nil
          pos = 0
          while pos < count
            f = frame + pos
            begin_segment(@pending.shift) while @pending.first && @pending.first.start <= f

            stop = count
            nxt = @pending.first
            stop = MB::M.min(stop, nxt.start - frame) if nxt

            seg = @segment
            if seg.is_a?(Hold) && pos == 0 && stop == count
              @next_frame = frame + count
              return seg.value
            end

            out ||= render_buffer(count)
            n = stop - pos
            case seg
            when Hold
              out[pos...stop] = seg.value unless MB::Sound::Kernels.fill_range(out, pos, stop, seg.value)
              @value = seg.value
            when Ramp
              if seg.length.is_a?(Sequence::BarMove)
                # (as far as its line goes straight, or it is there)
                n = seg.length.line(f, n)
                ends = MB::M.max(seg.length.arrival, f + 1)
                n = MB::M.min(n, ends - f)
                stop = pos + n
              else
                ends = seg.start + seg.length
              end
              out[pos...stop] = ramp_values(seg, f, n) unless ramp_into(out, pos, seg, f, n)
              if f + n >= ends
                # Done: hold the target from here on
                @value = out[stop - 1] = seg.to
                @segment = Hold.new(ends, seg.to)
              else
                @value = out[stop - 1]
              end
            when Follow
              # (a followed Session knob is read from this piece's first
              # frame, not the span's: a follow landing inside a span read
              # its source up to a buffer early; fix-batch27-1110)
              v = f != frame && @session&.knob_frame ? @session.with_knob_frame(f) { follow_values(seg, n) } : follow_values(seg, n)
              if seg.gate
                seg.last = v.is_a?(Numo::NArray) ? v[-1] : v
                v = go_over(seg, v, f, n)
              else
                seg.last = nil
              end
              if v.is_a?(Float) && n == count # (linked to a knob that holds: a number, as that one's)
                @next_frame = frame + count
                return @value = v
              end
              out[pos...stop] = v unless v.is_a?(Numo::SFloat) && MB::Sound::Kernels.copy_range(out, pos, v, 0, n)
              @value = out[stop - 1]
            end

            pos = stop
          end

          @next_frame = frame + count
          (@render_views ||= FrozenView.new).of(out)
        end

        # One of two reused SFloats of +count+ samples for #render, which
        # writes every sample (in turn, so the last span's view stays
        # valid while the next is made; its readers see a frozen view with
        # a new generation each span: GraphNode::FrozenView).
        def render_buffer(count)
          @render_flip ^= 1
          bufs = (@render_bufs ||= [nil, nil])
          buf = bufs[@render_flip]
          buf = bufs[@render_flip] = Numo::SFloat.zeros(count) if buf.nil? || buf.length != count
          buf
        end

        # True if a knob that +seg+ reads follows this one, by itself or through
        # others, on the frame where +seg+ starts.
        def follows_me?(seg)
          todo = seg.knobs.to_a.dup
          seen = {}.compare_by_identity
          while (k = todo.pop)
            return true if k.equal?(self)
            next if seen[k]

            seen[k] = true
            mode, f = k.state_at(seg.start)
            todo.concat(f.knobs.to_a) if mode == :follow
          end
          false
        end

        # Starts +seg+ (from the pending list) on its frame.
        def begin_segment(seg)
          if seg.is_a?(Move)
            mv = seg
            seg = move_segment(mv)
            (@spent_moves ||= []) << mv if @spent_moves.nil? || @spent_moves.length < 64
            return if seg.nil?
          end

          if seg.is_a?(Follow) && follows_me?(seg)
            # (rendering it would wait for itself: the audio stopped.  Checked
            # here, where all that lands on this frame is in: a scene may turn
            # a link around)
            warn "Knob #{name.inspect} can't follow #{seg.label}, which follows it; it stays at #{typed_text(@value)}"
            seg = Hold.new(seg.start, @value)
          end
          seg.from ||= @value if seg.is_a?(Ramp) || (seg.is_a?(Follow) && seg.glide)
          seg.gate = Gate.new(frames: seg.glide).turn(true) if seg.is_a?(Follow) && seg.glide
          @value = seg.value if seg.is_a?(Hold)
          order_changed if seg.is_a?(Follow) || @segment.is_a?(Follow)
          @segment = seg
        end

        # A follow came or went: the knob may wait for a track now, or no
        # longer (Session::WireOrder).
        def order_changed
          Session::Container::Run.wires_changed! if Session::Container::Run.enabled
        end

        # A ramp's values for +n+ frames from frame +f+: the value on frame
        # start + j is from + (to - from) * curve((j + 1) / length), in the
        # knob's scale, and exactly +to+ from the last frame on.  A ramp in
        # bars has its line (Sequence::BarMove#line) for (j + 1) / length.
        def ramp_values(seg, f, n)
          j0 = f - seg.start
          t = @ramp_t
          t = @ramp_t = Numo::DFloat.new(n) if t.nil? || t.length != n
          t.seq(j0 + 1)
          if (bars = seg.length).is_a?(Sequence::BarMove)
            t.inplace * bars.step + bars.first
            ends = f + n >= bars.arrival
            t[n - 1] = 1.0 if ends
          else
            t.inplace / seg.length
            ends = j0 + n >= seg.length
          end
          t.inplace.clip(0.0, 1.0) if ends
          # (in place but on the last frames, which read t again below)
          c = seg.curve ? (ends ? seg.curve.map(t) : seg.curve.map!(t, ramp_scratch(n))) : t
          k, a, b = ramp_terms(seg)
          c = c.dup if c.equal?(t) && ends
          c.inplace * k
          if @spec.curve == :exp
            c.inplace + a + b
            v = Numo::NMath.exp(c.inplace)
          elsif @spec.curve == :fader
            v = @spec.scale.value(c.inplace + a)
          else
            v = c.inplace + a
          end
          if ends
            done = t.ge(1.0)
            v[done] = seg.to
          end
          v
        end

        # #ramp_values written into out[pos, n] in C (Kernels.knob_ramp and
        # .knob_ramp_fader, the fader taper's: the same values) for ramps
        # without a curve or with a linear or smoothstep one; false for
        # others.  A ramp in bars goes there one line at a time: a straight one
        # as a ramp that never ends, by its slope and where it would start; a
        # smoothstep one as a ramp of whole frames at its speed there, less than
        # a frame off its line.  A switch holds what it was until it is there.
        def ramp_into(out, pos, seg, f, n)
          bars = seg.length if seg.length.is_a?(Sequence::BarMove)
          return !!MB::Sound::Kernels.fill_range(out, pos, pos + n, seg.from) if bars && @spec.choices?
          cv = seg.curve
          kind = cv.nil? || cv.equal?(MB::Sound::Curve.linear) ? 0 : (cv.equal?(MB::Sound::Curve.smoothstep) ? 1 : nil)
          return false unless kind

          k, a, b = ramp_terms(seg)
          length = seg.length
          j0 = f - seg.start
          if bars && kind == 1
            return false if bars.step == 0
            length = (1 / bars.step).round
            j0 += (bars.first / bars.step).round
          elsif bars
            a += k * bars.first
            k *= bars.step * ENDLESS
            length = ENDLESS
          end
          if @spec.curve == :fader
            sc = @spec.scale
            return !!MB::Sound::Kernels.knob_ramp_fader(out, pos, n, j0, length, kind, k, a, sc.lo.to_f, (sc.hi - sc.lo).to_f, seg.to)
          end
          !!MB::Sound::Kernels.knob_ramp(out, pos, n, j0, length, kind, @spec.curve == :exp, k, a, b, seg.to)
        end

        # More frames than any ramp has (a power of two divides exactly).
        ENDLESS = 1 << 40

        # Ramp +seg+'s Param::Scale#ramp_terms (computed once per ramp).
        def ramp_terms(seg)
          seg.terms ||= @spec.scale.ramp_terms(seg.from, seg.to).freeze
        end

        # A reused DFloat of +n+ samples for Curve#map! in #ramp_values.
        def ramp_scratch(n)
          sc = @ramp_scratch
          sc = @ramp_scratch = Numo::DFloat.zeros(n) if sc.nil? || sc.length != n
          sc
        end

        # Follow +seg+'s values +v+ for +n+ frames from frame +f+ while it goes
        # over to them (Follow#glide): between where the knob was and there, in
        # its scale, and exactly +v+ from the glide's last frame on.
        def go_over(seg, v, f, n)
          if seg.glide.is_a?(Sequence::BarMove)
            levels = seg.glide.progress(f, n, 1)
            done = seg.glide.arrival_in(f, n)&.-(f + 1)
            seg.gate = nil if done
          else
            levels = seg.gate.glide(n, @sample_rate)
            seg.gate = nil unless seg.gate.moving?
            return v if levels.nil?
            done = seg.start + seg.glide - f - 1
          end

          to = v.is_a?(Numo::NArray) ? Numo::DFloat.cast(v) : Numo::DFloat.new(n).fill(v)
          levels = seg.curve.map(Numo::DFloat.cast(levels)) if seg.curve
          scale = @spec.scale
          if scale.curve == :send || scale.curve == :linear # (straight in gain, as a send's ramps are: Param::Scale#ramp_terms)
            out = to - seg.from
            out.inplace * levels + seg.from
          else
            here = scale.position(seg.from)
            out = scale.position(to)
            out.inplace - here
            out.inplace * levels + here
            out = scale.value(out.not_inplace!)
          end
          out = out.not_inplace!
          out[done..] = to[done..] if done && done < n
          out
        end

        # #followed_values with the last finite value before each one that
        # isn't (the knob's own if the piece starts with one; levels, sends,
        # and pans read knobs after the strip's check, Session::BadNumbers),
        # warning once per follow.
        def follow_values(seg, n)
          values = followed_values(seg, n)
          return values if !values.is_a?(Numo::NArray) || Finite.all?(values)

          unless seg.equal?(@bad_follow)
            @bad_follow = seg
            nodes = seg.source.respond_to?(:graph) ? seg.source.graph : [seg.source]
            warn "Knob #{name.inspect} follows numbers that aren't finite (NaN or infinity), and holds its last value there.  #{Session::BadNumbers.hint(nodes)}"
          end
          Finite.hold(values, @value.to_f)
        end

        # +n+ frames of the followed node (holding its last value once it
        # ends), limited to the range or through the Follow's map; a Float where
        # a link's leader holds one number.
        def followed_values(seg, n)
          buf = seg.source.sample(n)
          if buf.nil? || buf.empty?
            v = seg.last || @value
            # (one that ends on the way there: the glide goes on to its last value)
            @segment = Hold.new(@next_frame, v) unless seg.gate
            return v
          end

          buf = buf[0...n] if buf.length > n
          if buf.length < n
            last = buf[-1]
            buf = buf.concatenate(buf.class.new(n - buf.length).fill(last))
          end
          if seg.map
            held = seg.source.held_value if seg.map.is_a?(Session::Links::Link) && seg.source.respond_to?(:held_value)
            return held ? seg.map.number(held) : seg.map.call(Numo::DFloat.cast(buf))
          end
          return buf unless @spec.clamp?

          # (inside the range already, as a followed knob or LFO usually
          # is: clip would change nothing; found without allocating)
          lo = @spec.range.begin
          hi = @spec.range.end
          r = (@follow_range ||= [0.0, 0.0])
          return buf if MB::Sound::Kernels.min_max(buf, r) && r[0] >= lo && r[1] <= hi

          # (clipped in a reused copy of the same type: the same values as
          # buf.clip)
          c = @follow_buf
          c = @follow_buf = buf.class.new(n) if c.nil? || c.class != buf.class || c.length != n
          c[0..] = buf unless MB::Sound::Kernels.copy(c, buf)
          c.inplace.clip(lo, hi)
          c
        end

        # Queues a controller move landing on session frame +frame+ (the
        # controller layer's, Controls::Layer: one binding per event, on
        # the event's own frame): +position+ 0..1 in the knob's scale, or
        # +delta+ (a step, a fraction of the range from where it is);
        # +takeover+ the control's (:pickup without a motor, :jump with
        # one; nil: the knob's); +source+ names the control (a move from
        # another control must pick the knob up again).  Returns self.
        def controller_move(frame, position, delta: nil, takeover: nil, source: nil)
          @lock.synchronize {
            f = frame < @next_frame ? @next_frame : frame
            # (one that landed, used again: a hand on a slider makes hundreds a second)
            mv = @spent_moves&.pop || Move.new
            mv.start = f
            mv.position = position&.to_f
            mv.cc = source
            mv.delta = delta
            mv.takeover = takeover
            idx = @pending.bsearch_index { |s| s.start > mv.start } || @pending.length
            @pending.insert(idx, mv)
            wake
          }
          self
        end
        public :controller_move

        # True if controller event +e+ (a MIDI::Event: :cc, or a decoded
        # :param) is this knob's +cc+: a plain controller, an RPN or NRPN,
        # or a controller 0..31 following its 14-bit pair while +decoder+
        # (the input's MIDI::ParamDecoder, or nil) holds it as one.
        def controller_match?(e, decoder = midi_params)
          cc = @cc
          return false if cc.nil?
          return false unless e.type == :cc || e.type == :param
          if cc.is_a?(MIDI::ParamNumber)
            cc.match?(e)
          elsif @bits.nil? && cc.is_a?(Integer) && cc < 32
            if e.type == :param
              e.param.kind == :cc14 && e.note == cc
            else
              e.note == cc && !(decoder && decoder.decodes_pair?(e.channel.to_i, cc))
            end
          else
            e.type == :cc && e.note == cc
          end
        end
        public :controller_match?

        # Reads controller events for frames [+frame+, +frame+ + +count+)
        # and queues them as Moves: plain controllers, and decoded RPNs,
        # NRPNs, and 14-bit pairs (:param Events, full resolution) for a
        # knob following one (MIDI::ParamNumber).
        def read_midi(frame, count)
          midi_events(frame, count).each do |off, e|
            next unless e.type == :cc || e.type == :param

            if @learning && (@learn_from.nil? || frame + off >= @learn_from)
              learned = learned_controller(e)
              if learned
                @cc = learned
                @bits = @learn_bits == 7 && learned.is_a?(Integer) ? 7 : nil
                @learning = false
                @picked_up = false
                @cc_position = nil
                pair_on_source if learned.is_a?(MIDI::ParamNumber)
              end
            end
            next if @learning
            cc = @cc
            if cc.is_a?(MIDI::ParamNumber)
              next unless cc.match?(e)
            elsif @bits.nil? && cc.is_a?(Integer) && cc < 32
              # (a controller 0..31 follows its 14-bit pair while the
              # decoder holds it as one, its 7 bits otherwise.  The pair's
              # values exist only while it decodes, or for the lone half
              # that drops it, so all of them count; the plain controller
              # counts unless the decoder holds the pair after the span, so
              # live and replays agree)
              if e.type == :param
                next unless e.param.kind == :cc14 && e.note == cc
              else
                next unless e.note == cc && !((d = midi_params) && d.decodes_pair?(e.channel.to_i, cc))
              end
            else
              next unless e.type == :cc && e.note == cc
            end

            mv = if e.type == :param && e.param.step
                   # (a step moves the knob from where it is, by its own
                   # step size; midi-params-2)
                   Move.new(frame + off, nil, e.note, e.param.step * (@spec.step || PARAM_STEP))
                 else
                   Move.new(frame + off, e.value.to_f, e.note, nil)
                 end
            idx = @pending.bsearch_index { |s| s.start > mv.start } || @pending.length
            @pending.insert(idx, mv)
          end
        end

        # What a knob learning takes from event +e+: a decoded RPN or NRPN
        # as itself (a 14-bit pair only if asked with bits: 14), a plain
        # controller as its number (with bits: 14, 0..63 as the pair), or
        # nil for controllers that carry a parameter (see #learn).
        def learned_controller(e)
          if e.type == :param
            kind = e.param.kind
            return nil if kind == :cc14 && @learn_bits != 14
            return MIDI::ParamNumber.new(kind: kind, number: e.note)
          end
          n = e.note
          return nil unless n.is_a?(Integer)
          return nil if midi_params&.claims?(e.channel.to_i, n)
          return MIDI::ParamNumber.new(kind: :cc14, number: n & 31) if @learn_bits == 14 && n < 64
          # (an LSB controller of a pair the decoder holds: learned as its
          # MSB controller, which follows the pair)
          return n - 32 if @learn_bits.nil? && n >= 32 && n < 64 && midi_params&.decodes_pair?(e.channel.to_i, n - 32)
          n
        end

        # Opts the input's decoder in to this knob's 14-bit pair, if it
        # follows one (MIDI::ParamDecoder#pair).
        def pair_on_source
          cc = @cc
          return unless cc.is_a?(MIDI::ParamNumber) && cc.kind == :cc14
          midi_params&.pair(cc.number)
        end

        # [frame offset, MIDI::Event] pairs of the events for frames
        # [+frame+, +frame+ + +count+): from a Session::MidiInput's span on
        # its frames, or read from a stream reader.
        def midi_events(frame, count)
          if @midi.is_a?(Session::MidiInput)
            span = @midi.span
            return [] if span.nil?
            return span.events.filter_map { |st|
              [st.frame - frame, st.event] if st.frame >= frame && st.frame < frame + count
            }
          end

          from = @midi.cursor
          @midi.next(count.to_r / @sample_rate.to_r).map { |e|
            [((e.time - from) * @sample_rate.to_r).floor.clamp(0, count - 1), e]
          }
        end

        # The segment a controller move starts (nil if a :pickup controller
        # hasn't caught the knob yet).
        def move_segment(mv)
          # (a stepped knob's step: the last controller move's while its
          # segment plays, else where the knob is)
          held = @segment.equal?(@step_segment) && @step_value ? @step_value : @value
          if mv.delta
            # (from the last controller move's position while its segment
            # plays, so steps in one burst add up exactly; else from where
            # the knob is; an end stays an end)
            base = @segment.equal?(@step_segment) && @step_position ? @step_position : @spec.position(@value).to_f
            mv.position = if steps?
                            # (a stepped knob: a whole step a click)
                            @spec.position(@spec.clamp(held.round + (mv.delta <=> 0))).to_f.clamp(0.0, 1.0)
                          else
                            (base + mv.delta).clamp(0.0, 1.0).to_f
                          end
            @picked_up = true
          end
          if mv.cc != @cc_source
            # (another control: it picks the knob up for itself)
            @cc_source = mv.cc
            @cc_position = nil
            @picked_up = false unless mv.delta
          end
          prev = @cc_position
          @cc_position = mv.position

          unless @picked_up || (mv.takeover || @spec.takeover) == :jump
            here = @spec.position(@value)
            crossed = prev && ((prev - here) * (mv.position - here) <= 0)
            return nil unless crossed || (mv.position - here).abs <= 0.5 / 127
            @picked_up = true
          end
          @picked_up = true

          value = stepped_value(@spec.value(mv.position.clamp(0.0, 1.0)), from: held)
          @step_value = value
          frames = (@spec.smooth * @sample_rate).round
          seg = if frames > 1
                  Ramp.new(mv.start, frames, @spec.clamp(value), nil, nil)
                else
                  Hold.new(mv.start, @spec.clamp(value))
                end
          @step_segment = seg
          @step_position = mv.position.clamp(0.0, 1.0)
          seg
        end
      end
    end
  end
end
