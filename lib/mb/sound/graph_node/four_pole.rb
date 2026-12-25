module MB
  module Sound
    module GraphNode
      # A CEM3379-style 4-pole resonant filter node, or a diode ladder (see
      # MB::Sound::Filter::FourPole for the sound and options), created by
      # GraphNode#lp4 (aliases #four_pole, #lowpass4), GraphNode#diode
      # (+mode: :diode+), or `filter(:lp4, cutoff:, resonance:)`.
      #
      # The cutoff (Hz) and resonance (0..1) are numbers or graph nodes read
      # per sample, so envelopes, LFOs, and audio-rate filter FM all work.
      # A Pitch (`800.hz`, `C5`) as the cutoff gives its frequency.  A drive
      # node (delays-2: a knob turns lp4's drive without a rebuild) is read
      # per sample too; a number drive is the filter's own.  Nodes that end
      # keep their last value.
      class FourPole
        include GraphNode
        include SampleRateHelper
        node_traits memory: :short

        # Declared parameters (live knobs M1a, M5; see GraphNode::Declared): in
        # a container each is a cell the filter reads per sample, turned
        # without a re-plan; the switches and the compensation land at the
        # next block, the filter keeping its state.  `filter(:lp4, ...)` takes
        # only the cutoff, resonance, and mode: the rest print as turn lines.
        include Declared
        param :cutoff, -> { (20.0.hz..20000.0.hz).at(1000.0.hz) }, role: :tone, place: { nil => 0, filter: :cutoff }, description: 'Cutoff frequency'
        param :resonance, -> { (0.0..1.0).at(0.0) }, role: :tone, place: [:resonance], description: 'Resonance (1 at the edge of self-oscillation)' # (#print_setting_call)
        param :drive, -> { (0.0..16.0).at(0.0) }, role: :tone, off: 0.0, place: { nil => :drive, filter: nil },
          description: 'Saturation at about the same level (0 linear)', read: -> { @drive_cell || @drive || @filter.drive.to_f }, write: ->(node) { read_drive(node) }
        param :compensation, -> { (0.0..1.0).at(MB::Sound::Filter::FourPole::COMPENSATION) }, role: :tone, deliver: true, place: [:compensation], # (#print_setting_call)
          description: 'How much bass the resonance leaves', read: -> { @code_compensation }, write: ->(v) { @filter.compensation = v }
        option :mode, -> { MB::Sound::Filter::FourPole::LADDER_MODES }, role: :tone, place: [:mode], description: 'What the filter passes: low, band, or high, 2 or 4 poles',
          read: -> { @filter.diode? ? nil : @filter.mode }, write: ->(mode) { @filter.mode = mode }
        option :drive_mode, ->(node) { node.drive_modes }, role: :tone, place: [:drive_mode], description: 'Where the drive saturates',
          read: -> { @filter.drive_mode }, write: ->(m) { @filter.drive_mode = m; drive_changed }
        option :clip, -> { MB::Sound::Filter::FourPole::CLIPS.keys }, role: :tone, place: [:clip], description: 'How the feedback saturates',
          read: -> { @filter.clip if @code_drive_mode == :feedback }, write: ->(c) { @filter.clip = c }
        option :self_oscillate, [false, true], role: :tone, place: { nil => :self_oscillate, filter: nil }, description: 'Whether the top of the resonance sings',
          read: -> { @filter.self_oscillate? if saturates_freely? }, write: ->(on) { @filter.self_oscillate = on; drive_changed }
        option :resonance_curve, -> { %i[db linear] }, role: :tone, place: [:resonance_curve], description: 'How the peak rises: even in dB, or the loop gain itself',
          read: -> { @filter.resonance_curve }, write: ->(c) { @filter.resonance_curve = c }
        option :tuning, -> { MB::Sound::Filter::FourPole::TUNINGS }, role: :tone, place: [:tuning], description: 'What the cutoff means: the peak, or the stages',
          read: -> { @filter.tuning }, write: ->(t) { @filter.tuning = t }
        option :drive_makeup, [true, false], role: :level, place: { nil => :drive_makeup, filter: nil }, description: 'Keeps the level as the drive rises',
          read: -> { @filter.drive_makeup? }, write: ->(on) { @filter.drive_makeup = on }
        option :normalize, [true, false], role: :level, place: { nil => :normalize, filter: nil }, description: "The diode ladder's bass and level matched to lp4's",
          read: -> { @filter.normalize? if @filter.diode? }, write: ->(on) { @filter.normalize = on }

        # True if the drive has the floor a saturating filter needs whatever
        # turns: any but a node the code gave a filter that didn't need it.
        def saturates_freely? = @drive.nil? || @drive.is_a?(FromHeld) || !@drive_clip.nil? || MB::Sound::Filter::FourPole.needs_saturation?(@filter.drive_mode, @filter.self_oscillate?)

        # The drive modes it can turn to.
        def drive_modes
          list = MB::Sound::Filter::FourPole::DRIVE_MODES.keys
          list -= MB::Sound::Filter::FourPole::SATURATING_DRIVE_MODES unless saturates_freely?
          @filter.diode? ? list - [:stages] : list
        end

        CALLS = %i[lp4 four_pole lowpass4 diode diode_ladder filter].freeze
        private_constant :CALLS

        # Call +c+ (`lp4(800, ...)`, `filter(:lp4, ...)`) with the settings
        # that hang together as they play, for printing (Session::Container):
        # a clip only where the feedback saturates; a resonance in place of a
        # quality the code gave, once it, the curve, or the tuning turned
        # (they say what a quality means).  Nil for a `filter` call that has
        # no place for one that turned.
        def print_setting_call(c, values)
          return nil unless CALLS.include?(c.name)
          kwargs = c.kwargs.dup
          turned = SWITCH_DEFAULTS.filter_map { |n, default| n if values[n] && values[n] != (c.kwargs[n] || default) }
          return nil if c.name == :filter && !turned.empty?
          # (a clip needs the feedback mode it was written with: another mode
          # is a line then, `turn :"x/lp4/drive_mode", :input`)
          clip = values[:clip] || c.kwargs[:clip] || :soft
          if clip != :soft && (values[:drive_mode] || c.kwargs[:drive_mode]) != :feedback
            values.delete(:drive_mode)
            turned -= [:drive_mode]
          end
          turned.each { |n| kwargs[n] = values[n] }
          args = print_mode(c, values, kwargs)
          if (r = values[:resonance])
            was = cell_of(:resonance)&.cell&.written
            moved = !(was.is_a?(Numeric) && (r - was).abs <= 1e-9)
            if moved || (c.kwargs[:quality] && turned.intersect?(%i[resonance_curve tuning]))
              kwargs.delete(:quality)
              kwargs[:resonance] = r
            end
          end
          c.dup.tap { |d| d.args = args; d.kwargs = kwargs }
        end

        # (#print_setting_call) Writes the mode and the compensation, which a
        # call that leaves it out takes from its mode, into +kwargs+; returns
        # the arguments.  `filter(:lp4, ...)` takes no compensation: another
        # one is a line, and so is a mode that would change it.
        def print_mode(c, values, kwargs)
          args = c.args
          said = c.name == :filter ? args[0] : c.kwargs[:mode]
          said = :lp4 if said.nil? || said == :four_pole
          mode = values[:mode] || said
          share = values[:compensation]
          own = ->(m) { MB::Sound::Filter::FourPole.own_compensation(m) }
          if c.name == :filter
            if share && (own.(mode) - share).abs > 1e-9
              values.delete(:compensation)
              values.delete(:mode) if own.(mode) != own.(said)
            end
            return values[:mode] && mode != said ? [mode, *args.drop(1)] : args
          end
          kwargs[:mode] = mode if mode != said
          kwargs[:compensation] = share if share && (kwargs.key?(:compensation) ? kwargs[:compensation] != share : (own.(mode) - share).abs > 1e-9)
          args
        end
        private :print_mode
        SWITCH_DEFAULTS = { drive_mode: :output, clip: :soft, resonance_curve: :db, tuning: :musical }.freeze
        private_constant :SWITCH_DEFAULTS

        # The drive mode the filter took from where it was built, not from
        # its code, when that isn't the default (:input on an old set's
        # track); nil otherwise.  Recipes print it (Recipe
        # .note_implied_drive_mode).
        attr_accessor :implied_drive_mode

        # True where the call that made this filter (`filter(:lp4)`) can't
        # print its implied drive mode, so a set says it in a knob line
        # (Recipe.note_implied_drive_mode).
        attr_accessor :unsaid_drive_mode

        # The MB::Sound::Filter::FourPole holding the state and options (not
        # +filter+, which is the DSL method that adds another filter).
        def kernel_filter = @filter

        # The cutoff and resonance: numbers or graph nodes.  Given a value
        # (`lp4(1500).resonance(0.3)`), they say where it goes instead
        # (Declared.reader_given).
        def cutoff(*given) = given.empty? ? @cutoff : Declared.reader_given(self, :cutoff, given)
        def resonance(*given) = given.empty? ? @resonance : Declared.reader_given(self, :resonance, given)

        # A live drive (a graph node's sampler branch), or nil for the
        # filter's own drive (a number).
        def drive(*given) = given.empty? ? @drive : Declared.reader_given(self, :drive, given)

        # Filters +source+ with +filter+ (a MB::Sound::Filter::FourPole),
        # whose cutoff and resonance are set by +cutoff+ and +resonance+,
        # and its drive by +drive+ if that is a node (a number sets the
        # filter's drive).
        def initialize(source, filter, cutoff:, resonance: 0.0, drive: nil)
          raise ArgumentError, "Filter must be a MB::Sound::Filter::FourPole (got #{filter.class})" unless filter.is_a?(MB::Sound::Filter::FourPole)

          @source = source.get_sampler
          @sample_rate = @source.sample_rate
          @filter = filter
          @filter.sample_rate = @sample_rate if @filter.sample_rate != @sample_rate

          @cutoff = self.class.coerce_param(cutoff, 'Cutoff', pitch: true)
          @resonance = self.class.coerce_param(resonance, 'Resonance')
          @drive_cell = @drive_clip = nil # (#read_drive)
          # (what the code gave, whatever turns: a clip is a setting where it
          # acts; a compensation left out is its mode's own, and stays when
          # the mode turns, as its knob says)
          @code_drive_mode = filter.drive_mode
          @code_compensation = filter.compensation
          @drive = drive.nil? ? nil : self.class.coerce_param(drive, 'Drive')
          if @drive.is_a?(Numeric)
            @filter.drive = @drive
            @drive = nil
          end
          [@cutoff, @resonance, @drive].compact.each { |p| check_rate(p) }

          @filter.cutoff = @cutoff if @cutoff.is_a?(Numeric)
          @filter.resonance = @resonance if @resonance.is_a?(Numeric)

          @implied_drive_mode = nil
          @unsaid_drive_mode = false
          @last = {}
          @buf = nil
          @node_type_name = filter.mode.to_s
        end

        # A parameter as a Float or a graph node's sampler branch.  With
        # +pitch+, a Pitch gives its frequency (a constant, or a node that
        # follows the tuning for Notes).
        def self.coerce_param(value, name, pitch: false)
          if pitch && value.is_a?(MB::Sound::Pitch) && !value.is_a?(MB::Sound::Tone)
            value = value.constant? ? value.frequency : value.freq
          end

          return value.to_f if value.is_a?(Numeric)
          raise ArgumentError, "#{name} must be a number or graph node (got #{value.inspect})" unless value.respond_to?(:sample) && !value.is_a?(Array)

          value.get_sampler
        end

        # A resonance (a number, or a node from +quality+'s node) giving the
        # gain at the cutoff of a 2-pole filter of quality +quality+ (a
        # number or node such as Notes#quality; see
        # Filter::FourPole.quality_to_resonance).
        def self.quality_resonance(quality, curve = :db, diode: false, tuning: :musical)
          return MB::Sound::Filter::FourPole.quality_to_resonance(quality, curve: curve, diode: diode, tuning: tuning) if quality.is_a?(Numeric)
          raise ArgumentError, "Quality must be a number or graph node (got #{quality.inspect})" unless quality.respond_to?(:sample)

          held = from_knob(quality) { |q| MB::Sound::Filter::FourPole.quality_to_resonance(q, curve: curve, diode: diode, tuning: tuning) }
          return held if held

          QualityResonance.new(quality, curve: curve, diode: diode, tuning: tuning)
        end

        # The 2-pole quality (a number, or a node from +resonance+'s node)
        # whose gain at the cutoff is lp4's (or the diode ladder's) at
        # +resonance+ (0..1 on the :db curve; a number or node such as a
        # param or knob): the inverse of .quality_resonance (see
        # Filter::FourPole.resonance_to_quality).  `filter(:lowpass,
        # resonance:)` reads it.
        def self.resonance_quality(resonance, diode: false, tuning: :musical)
          return MB::Sound::Filter::FourPole.resonance_to_quality(resonance, diode: diode, tuning: tuning) if resonance.is_a?(Numeric)
          raise ArgumentError, "Resonance must be a number or graph node (got #{resonance.inspect})" unless resonance.respond_to?(:sample)

          held = from_knob(resonance) { |r| MB::Sound::Filter::FourPole.resonance_to_quality(r, diode: diode, tuning: tuning) }
          held || QualityResonance.new(resonance, diode: diode, tuning: tuning, function: :resonance_quality)
        end

        # What the block works out from the knob +node+ is or reads
        # (FromHeld), which plans fuse as they do a number: a voice whose
        # filter was given a knob sleeps, or doesn't, as one given its number
        # does, so its oscillators start each note from the same place.  Nil
        # for other nodes.
        def self.from_knob(node, &number)
          knob = case node
                 when Knob then node
                 when Knob::Reader then node.knob
                 end
          return nil unless knob
          reader = knob.get_sampler
          reader.sample_rate = node.sample_rate if reader.sample_rate != node.sample_rate
          FromHeld.new(reader, sample_rate: node.sample_rate, &number)
        end
        private_class_method :from_knob

        def sources
          s = {}
          s[:input] = @source if @source.respond_to?(:sample)
          s[:cutoff] = @cutoff if @cutoff.respond_to?(:sample)
          s[:resonance] = @resonance if @resonance.respond_to?(:sample)
          s[:drive] = @drive if @drive.respond_to?(:sample)
          s
        end

        # Gives the audio input a mixer strip of its one wire (live knobs
        # M3b: every wire into a declared input has a level, at 1): the
        # strip reads the branch this filter read, so the graph keeps its
        # shape and its samples.  Returns the strip, or nil when the input
        # already is a strip.  (Session::Container while it adopts, before
        # plans are built.)
        def input_strip!
          orig = GraphNode.climb_tee_tree(@source)
          return nil if orig.is_a?(Strip)

          strip = Strip.new([[orig, 1.0]], sample_rate: @sample_rate, branches: { orig => @source }.compare_by_identity, lone: true)
          @source = strip.get_sampler
          Plan.changed(self, structure: true) if defined?(Plan) && Plan.respond_to?(:changed)
          strip
        end

        def sample(count)
          data = @source.sample(count)
          return nil if data.nil? || data.empty?

          count = data.length
          data = data.real if data.is_a?(Numo::SComplex) || data.is_a?(Numo::DComplex)

          cutoff = read(:cutoff, @cutoff, count)
          resonance = read(:resonance, @resonance, count)
          drive = @drive ? read(:drive, @drive, count) : @filter.drive

          @buf = Numo::SFloat.zeros(count) if @buf.nil? || @buf.length != count
          @buf[0..] = data # a copy, so shared (frozen) inputs are never written
          @filter.dynamic_process(@buf.inplace!, cutoff: cutoff, resonance: resonance, drive: drive).not_inplace!
        end

        # Sets the filter state as if +value+ had been the input for a long
        # time (see MB::Sound::Filter::FourPole#reset).
        include Plan::Describable
        include Plan::EndedInputs

        # Plan layer (see Plan::Describable and Plan::Op::FourPole): the
        # filter as one op, its cutoff and resonance numbers or Values.  Node
        # parameters outside the region are optional boundary inputs: when
        # one ends, the block replays unfused (#read keeps its last value)
        # and it is that number from the next plan on, as for envelopes.
        def plan_describe(p)
          a = p[@source]
          a = a.real if a.complex?
          p.four_pole(@filter, a, cutoff: plan_param(p, :cutoff, @cutoff), resonance: plan_param(p, :resonance, @resonance),
                      drive: @drive && plan_param(p, :drive, @drive))
        end

        def plan_inputs
          [@source, @cutoff, @resonance, @drive].select { |v| v.respond_to?(:sample) }
        end

        # True: short parameter buffers are padded with their last value
        # (see #read), so a block with one runs unfused.
        def plan_pads_inputs?
          true
        end

        def plan_snapshot
          [@filter.instance_variable_get(:@state).dup, @filter.cutoff, @filter.resonance, @last.dup]
        end

        def plan_restore(snapshot)
          state, cutoff, resonance, last = snapshot
          @filter.instance_variable_get(:@state).replace(state)
          @filter.instance_variable_set(:@cutoff, cutoff)
          @filter.instance_variable_set(:@resonance, resonance)
          @last.replace(last)
        end

        def reset(value = 0)
          @filter.reset(value)
          self
        end

        # Changes the sample rate of this node, its sources, and the filter.
        def sample_rate=(new_rate)
          super
          @filter.sample_rate = @sample_rate
          self
        end
        alias at_rate sample_rate=

        def to_s
          "#{super} -- #{@filter}"
        end

        # The filter's settings for its response preview (Plot::Panels,
        # registered for this class; sound-design-nav-1): mode, cutoff and
        # resonance (numbers, knobs, and constants at their values; other
        # nodes at the last value the filter read, listed in +:moving+ so
        # copies with the same settings still group), tuning, resonance
        # curve, normalization, self-oscillation, compensation, drive, and
        # the sample rate.
        def preview_data
          f = @filter
          moving = []
          value = ->(key, v) {
            next v.to_f if v.is_a?(Numeric)
            known = GraphNode::Traversable.describe_param(v).value
            next known.to_f if known.is_a?(Numeric)
            moving << key
            last_of(key).to_f
          }
          cutoff = value.(:cutoff, @cutoff)
          resonance = value.(:resonance, @resonance)
          drive = @drive ? value.(:drive, @drive) : f.drive
          word = f.mode == :lp4 ? 'lp4' : f.diode? ? 'diode' : "lp4 #{f.mode}"
          {
            kind: :four_pole, mode: f.mode, cutoff: cutoff, resonance: resonance, tuning: f.tuning,
            resonance_curve: f.resonance_curve, normalize: f.normalize?, self_oscillate: f.self_oscillate?,
            compensation: f.compensation, drive: drive, drive_mode: f.drive_mode, clip: f.clip,
            sample_rate: @sample_rate.to_f, moving: moving.freeze,
            label: "#{word} #{moving.include?(:cutoff) ? '~' : ''}#{Plot::Panels.hz_text(cutoff)} reso #{moving.include?(:resonance) ? '~' : ''}#{format('%.3g', resonance)}#{f.tuning == :musical ? '' : " #{f.tuning}"}",
          }
        end

        private

        # Reads +node+ as the drive: a cell's reader through the least drive
        # the filter needs now (FromHeld: exact while it rests), another node
        # clipped to it.
        def read_drive(node)
          @drive_cell = node
          @drive_clip = nil
          if node.is_a?(Knob::Reader)
            check_rate(node)
            @drive = FromHeld.new(node, sample_rate: @sample_rate) { |d| @filter.drive_floor(d) }
          else
            @drive_clip = node.aclip(least_drive, Float::INFINITY)
            @drive = @drive_clip.get_sampler
          end
          check_rate(@drive)
        end

        def least_drive
          MB::Sound::Filter::FourPole.needs_saturation?(@filter.drive_mode, @filter.self_oscillate?) ? MB::Sound::Filter::FourPole::MIN_LIVE_DRIVE : 0.0
        end

        # The filter needs saturation now, or no longer: the drive is worked
        # out again.
        def drive_changed
          @drive.changed! if @drive.is_a?(FromHeld)
          @drive_clip&.set_param(0, least_drive)
        end

        # A parameter as a number or a Value (its real part), keeping its
        # last sample in @last as #read does (see #plan_describe).
        def plan_param(p, key, value)
          return value if value.is_a?(Numeric)

          return last_of(key) if plan_ended?(p, value)

          v = p.optional(value)
          v = v.real if v.complex?
          p.keep_last(v, @last, key)
          v
        end

        # A node parameter's last value, or before it gave one, the filter's.
        def last_of(key)
          @last.fetch(key) { key == :cutoff ? @filter.cutoff : (key == :drive ? @filter.drive : @filter.resonance) }
        end

        # A parameter's value for this buffer: a number, or the node's
        # buffer fitted to +count+ (padded with its last value; a node that
        # ended keeps its last value).  A knob that held one number for the
        # whole buffer gives that number (the double, as the number written
        # in its place; GraphNode::Held.exact_value, as plans read it).
        def read(key, value, count)
          return value if value.is_a?(Numeric)

          data = value.sample(count)
          return last_of(key) if data.nil? || data.empty?

          data = data.real if data.is_a?(Numo::SComplex) || data.is_a?(Numo::DComplex)
          @last[key] = data[-1].to_f

          if data.length >= count && (held = Held.exact_value(value))
            return held
          end

          if data.length > count
            data = data[0...count]
          elsif data.length < count
            padded = Numo::SFloat.new(count).fill(@last[key])
            padded[0...data.length] = data
            data = padded
          end

          data
        end
      end
    end
  end
end
