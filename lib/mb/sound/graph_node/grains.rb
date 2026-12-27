module MB
  module Sound
    module GraphNode
      # A granular cloud of one Sample (see Sample#grains and
      # design/notes/granular.md): grains start on exact samples at
      # +density+ per second (Poisson-spaced at +jitter+ 1, regular at 0),
      # each a windowed read of +size+ seconds centered at +position+ (0..1
      # of the sample, plus a +scan+ playhead, plus ± +spread+), pitched by
      # +pitch+ semitones (or a random choice of an Array) ± +pitch_spread+,
      # panned ± +pan_spread+, backwards with chance +reverse+.  Every
      # parameter is a number or a node read per sample; a grain keeps the
      # values of its onset sample.  Reads use the sample's band-limited
      # levels (or its drop-sample read), so pitched-up grains don't alias.
      #
      # Stereo out: a MultiOutput node whose two outputs (#outputs) must be
      # sampled in turn every buffer.  Kernel FastSampler.grains (exact
      # Ruby mirror Granular::KernelRuby.grains); the same output at any
      # buffer size.  A plan boundary.  Never ends unless an input does.
      class Grains
        include MultiOutput
        include Nameable
        # (draws per onset, caught up by sleepers: #catch_up_grains;
        # carried by adoption, #carry_adopt)
        node_traits memory: :short, random: :catch_up_grains, carry: :adopt

        # (GraphNode's: its outputs are the graph's channels, never it)
        def channel_group = nil

        # Settings (GraphNode::Declared): each grain reads them as it starts.
        include Declared

        # (it's no GraphNode, its outputs are: what naming, recipes,
        # and #config set later has one order here too)
        IvarPreset.declare(self, :@graph_node_name, :@named, :@graph_recipe, :@config_a4)
        IvarPreset.attach(self)
        {
          density: [-> { (0.5.hz..500.0.hz).at(20.0.hz) }, :time, 'Grains a second'],
          size: [-> { (0.001.seconds..2.0.seconds).at(0.1.seconds) }, :time, "A grain's length"],
          position: [-> { (0.0..1.0).at(0.0) }, :shape, 'Where in the sample grains start (0..1)'],
          scan: [-> { (-4.0..4.0).at(1.0) }, :time, 'Speed the position moves at (1 the sample\'s own)'],
          spread: [-> { (0.0..1.0).at(0.0) }, :shape, 'How far around the position grains start'],
          pitch: [-> { (-48.0..48.0).at(0.0) }, :pitch, 'Pitch in semitones'],
          pitch_spread: [-> { (0.0..24.0).at(0.0) }, :pitch, 'How far around the pitch grains play, in semitones'],
          pan_spread: [-> { (0.0..1.0).at(0.5) }, :mix, 'How wide grains are placed'],
          reverse: [-> { (0.0..1.0).at(0.0) }, :shape, 'Share of grains played backward'],
          jitter: [-> { (0.0..1.0).at(1.0) }, :time, 'How uneven the time between grains is'],
        }.each do |name, (declaration, role, text)|
          param name, declaration, role: role, description: text, clamp: false, read: -> { @inputs[name] }, write: ->(n) { @inputs[name] = Held.source(n, @sample_rate) }
        end
        param :freq, -> { (20.0.hz..20000.0.hz).at(440.0.hz) }, role: :pitch, description: 'Pitch grains play at, where it is fixed',
          read: -> { @inputs[:freq] }, write: ->(n) { @inputs[:freq] = Held.source(n, @sample_rate) }
        option :window, -> { Granular::WINDOWS.keys }, role: :shape, default: :hann, description: "A grain's envelope",
          read: -> { @window_shape.is_a?(Symbol) ? @window_shape : nil }, write: ->(w) { use_window(w) }
        option :normalize, [:power, :amplitude, false], role: :level, description: 'How overlapping grains are kept level',
          read: -> { { 1 => :power, 2 => :amplitude, 0 => false }[@normalize] }, write: ->(n) { @normalize = NORMALIZE.fetch(n); use_window(@window_shape) }
        option :interpolation, -> { MB::Sound::Wavetable::INTERPOLATIONS.keys }, role: :tone, tier: :swap, description: 'How samples are read between points'
        option :mips, [:default, true, false], role: :tone, tier: :swap, description: 'Whether high grains read band-limited copies'
        exempt :trigger, 'starts a grain: a signal'
        exempt :sample, 'the sound, not a number'
        exempt :max_grains, 'how many are kept: a cost'
        exempt :seed, 'a new seed is a new take'

        # One output channel (0 left, 1 right).
        class Output
          include GraphNode
          include GraphNode::SampleRateHelper
          include GraphNode::NodeOutput
          node_traits memory: :none

          attr_reader :index

          def initialize(grains, index)
            @owner = grains
            @grains = grains
            @index = index
            @node_type_name = "Grains #{index == 0 ? 'L' : 'R'}"
          end

          def sample(count)
            @grains.sample_internal(count, @index)
          end

          def sample_rate
            @grains.sample_rate
          end

          def sample_rate=(rate)
            @grains.sample_rate = rate
            self
          end

          def sources
            { grains: @grains }
          end

          def plan_unsupported_reason
            'grains are a plan boundary for now'
          end

          def to_s
            "#{@grains} #{@index == 0 ? 'left' : 'right'}"
          end
        end

        # normalize: options and their kernel codes.
        NORMALIZE = { true => 1, power: 1, amplitude: 2, false => 0, nil => 0 }.freeze

        # The signal inputs in kernel order.
        INPUTS = %i[trigger density size position spread pitch pitch_spread pan_spread reverse freq scan jitter].freeze

        # The Sample played.
        attr_reader :sample

        # The random seed.
        attr_reader :seed

        # The most grains sounding at once.
        attr_reader :max_grains

        attr_reader :sample_rate

        # See Sample#grains for the options.
        def initialize(sample, density: 20, size: 0.1, position: nil, scan: nil, spread: 0, pitch: 0, pitch_spread: 0, pan_spread: 0.5,
                       reverse: 0, window: :hann, jitter: 1, normalize: true, max_grains: Granular::MAX_GRAINS, seed: nil,
                       interpolation: nil, mips: nil, freq: nil, trigger: nil, sample_rate: 48000)
          raise ArgumentError, "Grains play a Sample (got #{sample.inspect})" unless sample.is_a?(MB::Sound::Sample)
          raise ArgumentError, 'Grains need a sample of at least 2 samples' if sample.length < 2
          @sample = sample
          @sample_rate = sample_rate.to_f
          @max_grains = Integer(max_grains)
          unless @max_grains.between?(1, Granular::KernelRuby::MAX_SLOTS)
            raise ArgumentError, "max_grains: is 1 to #{Granular::KernelRuby::MAX_SLOTS} (got #{max_grains})"
          end

          scan = position.nil? ? 1 : 0 if scan.nil?
          position = 0 if position.nil?
          choices = []
          if pitch.is_a?(Array)
            choices = pitch.map { |p| Interval.semitones(p).to_f }
            raise ArgumentError, 'Give 1 to 64 pitch choices' if choices.empty? || choices.length > 64
            pitch = 0
          end
          @choices = choices.freeze

          @inputs = {
            trigger: trigger.nil? ? 0.0 : input(trigger, :trigger),
            density: input(density, :density),
            size: input(size, :size),
            position: input(position, :position),
            spread: input(spread, :position),
            pitch: input(pitch, :semitones),
            pitch_spread: input(pitch_spread, :semitones),
            pan_spread: input(pan_spread, :number),
            reverse: input(reverse == true ? 1 : (reverse == false ? 0 : reverse), :number),
            freq: freq.nil? ? nil : input(freq, :hz),
            scan: input(scan, :number),
            jitter: input(jitter, :number),
          }

          @normalize = NORMALIZE.fetch(normalize) { raise ArgumentError, "normalize: is true/:power, :amplitude, or false (got #{normalize.inspect})" }
          use_window(window)
          @interpolation = (interpolation || sample.interpolation || MB::Sound::Sampler::INTERPOLATION).to_sym
          MB::Sound::Wavetable::INTERPOLATIONS.fetch(@interpolation) { raise ArgumentError, "Unknown interpolation #{interpolation.inspect}" }
          @mips = mips.nil? ? (sample.mips.nil? ? :default : sample.mips) : mips
          raise ArgumentError, 'Grains read band-limited levels or mips: false; mips: :raw is the sampler\'s no-build read' if @mips == :raw
          @seed = seed.nil? ? MB::Sound.next_seed : Integer(seed)
          @outputs = [Output.new(self, 0), Output.new(self, 1)].freeze
          @node_type_name = 'Grains'
          @sampled = []
          @out = nil
          @bufs = nil
          @flip = 0
          @held_values = Array.new(INPUTS.length) # (inputs last read, for #catch_up_grains)
          build_tables
          reset
        end

        def outputs
          @outputs
        end

        # Silences every grain and restarts the random state and playhead.
        def reset
          @slots = Numo::DFloat.zeros(@max_grains, Granular::KernelRuby::COLS)
          @state = Numo::DFloat[1.0, 1.0, 0.0]
          @rng = Numo::UInt64[@seed & Tone::MASK64]
          self
        end

        def sample_rate=(rate)
          return self if rate.to_f == @sample_rate
          @sample_rate = rate.to_f
          @inputs.each_value { |v| v.sample_rate = rate if v.respond_to?(:sample_rate=) }
          build_tables
          self
        end

        # The number of grains sounding now.
        def active_grains
          (@slots[true, Granular::KernelRuby::ACTIVE].ne 0).count_true
        end

        # Computes both outputs once per buffer and returns output +index+.
        def sample_internal(count, index)
          if @sampled.include?(index) || @out.nil?
            # (one output read alone, e.g. `grains[0]`, is fine: the other
            # is simply not used)
            @sampled.clear
            @out = compute(count)
          end
          return nil if @out.nil?
          @sampled << index
          @out[index]
        end

        def sources
          @inputs.reject { |_, v| v.nil? || v.is_a?(Numeric) }
        end

        def plan_unsupported_reason
          'grains are a plan boundary for now'
        end

        def to_s
          "Grains of #{@sample}"
        end

        private

        # Plays grains through window +shape+ from the next block.
        def use_window(shape)
          @window_shape = shape
          @window = Granular.window(shape)
          @mean_square = @normalize == 2 ? @window[0...-1].mean.to_f : Granular.mean_square(@window)
          @config = nil
        end

        def compute(count)
          values = INPUTS.map { |k|
            v = @inputs[k]
            next v if v.nil? || v.is_a?(Numeric)
            b = Held.read(v, count)
            next b if b.is_a?(Numeric)
            return nil if b.nil? || b.empty?
            raise ArgumentError, 'Grain inputs must give the buffer size asked for' if b.length != count
            b
          }

          # Two sets of output buffers alternate, so the last buffer stays
          # valid while a Tee shares it
          @bufs = Array.new(2) { Array.new(2) { Numo::SFloat.zeros(count) } } if @bufs.nil? || @bufs[0][0].length != count
          @flip ^= 1
          l, r = @bufs[@flip]
          held = @held_values
          i = 0
          while i < values.length
            held[i] = NodeTraits.held(values[i])
            i += 1
          end
          held[0] = 0.0 unless held[0].nil? # (no triggers while asleep)
          Kernels.grains(l, r, @specs, @slots, @state, @rng, @window, values, config)
          [l, r]
        end

        public

        # NodeTraits' catch-up: renders (and drops) +frames+ samples of the
        # cloud with its inputs at the values last read (no triggers), so
        # a voice that slept starts the grains, draws, and playhead it
        # would have awake (exact while the inputs hold still, as constants
        # and an idle voice's values do).
        def catch_up_grains(frames)
          return if @held_values[1].nil? # (never rendered)

          Kernels.grains(NodeTraits.scratch(frames, 0), NodeTraits.scratch(frames, 1), @specs, @slots, @state, @rng, @window, @held_values, config)
          nil
        end

        # Session::Carry's adoption (NodeTraits' +carry+ :adopt): true if
        # +old+ has as many grain slots and plays a sample of the same
        # length and channels at this rate (so its grains' read positions
        # fit this one's sample).
        def carry_fits?(old)
          return false unless old.class == self.class && old.max_grains == @max_grains && old.sample_rate == @sample_rate

          o = old.sample
          o.equal?(@sample) || (o.length == @sample.length && o.channel_count == @sample.channel_count)
        end

        # Takes over +old+'s sounding grains, onset phase and playhead,
        # random stream, and the inputs it last read (for a sleeper's
        # catch-up); the old one gets this one's fresh state.  A grain
        # keeps the settings of its onset, so new settings start with the
        # next grain.  On the swap frame; O(1).
        def carry_adopt(old)
          NodeTraits.swap_ivars(self, old, ADOPT_IVARS)
          @out = nil # (computed again from the adopted state on the next read)
          @sampled.clear
          nil
        end

        ADOPT_IVARS = %i[@slots @state @rng @held_values].freeze

        private

        def config
          a4 = MB::Sound.tuning.frequency_of(69).to_f
          return @config if @config && @config_a4 == a4

          s = @sample
          @config_a4 = a4
          sinc = @interpolation == :sinc ? MB::Sound::Wavetable::SINC_KERNEL : nil
          @config = [
            @sample_rate, MB::Sound.tuning.frequency_of(s.root).to_f, @choices, MB::Sound::Wavetable::INTERPOLATIONS.fetch(@interpolation), sinc,
            @normalize, @mean_square, s.start.to_f, s.stop.to_f, s.reversed?, s.sample_rate / @sample_rate, s.tune, s.level,
            (Granular::MAX_SIZE * @sample_rate).round,
          ].freeze
        end

        def build_tables
          s = @sample
          @specs = Array.new([s.channel_count, 2].min) { |c| s.audio.table(c, @mips).kernel_spec(@sample_rate, @interpolation) }.freeze
          @config = nil
        end

        # +x+ as a kernel input: a number (converted from +kind+'s units) or
        # a node's sampler.
        def input(x, kind)
          case x
          when Numeric
            x.to_f
          when MB::Sound::Interval
            Interval.semitones(x).to_f
          when MB::Sound::Length
            case kind
            when :size then Length.seconds(x, sample_rate: @sample_rate)
            when :position then @sample.position(x).to_f / @sample.length
            when :density then 1.0 / Length.seconds(x, sample_rate: @sample_rate)
            else raise ArgumentError, "A length doesn't fit #{kind} (got #{x.inspect})"
            end
          when MB::Sound::Pitch
            f = x.oscillator_frequency
            f.is_a?(Numeric) ? f.to_f : f.get_sampler
          else
            raise ArgumentError, "Grain parameters are numbers or nodes (got #{x.inspect})" unless x.respond_to?(:sample)
            x.get_sampler
          end
        end
      end
    end
  end
end
