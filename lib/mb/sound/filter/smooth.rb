module MB
  module Sound
    class Filter
      # GraphNode#smooth's filter: MB::Sound::Notes::Smoother (the MIDI
      # controller smoother) on any signal, so `smooth` and controller
      # smoothing are one engine, in C (FastControl) and planned
      # (Plan::Op::Smooth).
      #
      # Without a curve it is a linear FIR filter whose kernel is a triangle
      # of +length+ (two moving averages), so each step becomes an S-shaped
      # quadratic B-spline transition over +length+ (continuous slope, the
      # shape of the smoothstep within 0.07 of the step), a stream of steps
      # (a 7-bit knob, note numbers) becomes their smooth interpolation, and
      # a moving signal passes delayed by half the length (a 3 Hz LFO
      # through smooth(0.01) keeps its level within 0.01 dB).  The output
      # reaches the input exactly once it has held for +length+.
      #
      # With +curve:+ (an MB::Sound::Curve name, a Curve, or a Proc) the
      # step response is that curve over +length+ (see Notes::Smoother):
      # a single step follows the curve exactly, overlapping steps add up.
      # A Range +length+ (5.ms..200.ms) is the controllers' adaptive
      # smoothing.
      #
      # With +keep_up: false+ it is a critically damped two-pole low-pass
      # instead (Notes::Smoother's damped kernel; gen-midi-2): half-way at
      # half the length like the default, then an exponential approach, so
      # a glide over fast notes lags behind them rather than landing on
      # each (the old analog-style portamento feel).
      #
      # The output starts on the input's first sample, or on +from+.
      #
      # Replaced Filter::Smoothstep (smoothing-1, 2026-10-30), which
      # restarted a smoothstep from the current output on every change: on
      # moving inputs it barely moved (a 3 Hz LFO through smooth(0.01) came
      # out 29.6 dB lower and 80 ms late) and on a turned knob it lagged a
      # whole step behind (see design/notes/curves.md).
      class Smooth < Filter
        node_traits memory: :short

        # Declared parameters (live knobs M5; read and written on the
        # SampleWrapper around it, as Filter::SVF's are), once a block: a
        # glide in progress goes on from where it is (Notes::Smoother#length=).
        extend GraphNode::Declared::ClassMethods
        param :length, -> { (0.0001.seconds..10.0.seconds).at(0.1.seconds) }, role: :time, clamp: false, deliver: true, place: 0, description: 'Time a step takes',
          read: -> { GraphNode::DeclaredTime.read(@base_filter.length, @base_filter.sample_rate) }, write: ->(v) { @base_filter.length = GraphNode::DeclaredTime.write(v, @base_filter.length) }
        option :curve, -> { MB::Sound::Curve.names }, role: :shape, description: "A step's shape", prepare: -> { MB::Sound::Curve.prepare_names },
          read: -> { @base_filter.curve_name }, write: ->(c) { @base_filter.curve = c }
        option :keep_up, [true, false], role: :shape, description: 'Lands on every step, or lags behind fast ones',
          read: -> { @base_filter.keep_up unless @base_filter.curve || @base_filter.length.is_a?(Range) }, write: ->(v) { @base_filter.keep_up = v }
        exempt :from, 'where the output starts: read once, before the first block'
        exempt :reset, 'a signal of triggers, not a number'

        # The smoothing time as given (seconds, a Length, or a Range).
        attr_reader :length

        # The curve's name, where the code gave one by name.
        attr_reader :curve_name

        # Another length, curve, or kernel, from the next block on.
        def length=(length)
          @smoother.length = @length = length unless length == @length
        end

        def curve=(name)
          return if name == @curve_name
          @curve_name = name
          @smoother.change_kernel(curve: name)
          @curve = @smoother.curve
        end

        def keep_up=(keep)
          @smoother.change_kernel(damped: !keep) unless keep == keep_up
        end

        # The step-response curve (an MB::Sound::Curve), or nil.
        attr_reader :curve

        # The starting value given to the constructor (nil: the input's
        # first sample).
        attr_reader :from

        # The Notes::Smoother doing the work.
        attr_reader :smoother

        # False for the damped kernel (see the class description).
        def keep_up
          !@smoother.damped?
        end

        # See the class description.
        def initialize(length, sample_rate:, curve: nil, from: nil, keep_up: true)
          raise ArgumentError, "Smoothing length must be positive (got #{length.inspect})" if length.is_a?(Numeric) && !(length > 0)
          MB::Sound::Length.check_time(length, 'A smoothing length')
          raise ArgumentError, "Smoothing start must be a number (got #{from.inspect})" unless from.nil? || from.is_a?(Numeric)
          raise ArgumentError, "smooth's keep_up: is true or false (got #{keep_up.inspect})" unless keep_up == true || keep_up == false
          raise ArgumentError, 'smooth with keep_up: false needs a time, not a Range (adaptive smoothing keeps up)' if !keep_up && length.is_a?(Range)
          raise ArgumentError, 'smooth takes keep_up: false or a curve:, not both' if !keep_up && curve

          @length = length
          @from = from&.to_f
          @smoother = MB::Sound::Notes::Smoother.new(length, sample_rate: sample_rate, curve: curve, damped: !keep_up)
          @curve = @smoother.curve
          @curve_name = curve if curve.is_a?(Symbol)
          @smoother.plan_start(@from) if @from
        end

        # The sample rate in Hz.
        def sample_rate
          @smoother.sample_rate
        end

        # Changes the sample rate (the length stays the same in time).
        def sample_rate=(rate)
          @smoother.sample_rate = rate
          self
        end
        alias at_rate sample_rate=

        # The transition's length in samples at the current rate.
        def kernel_samples
          @smoother.kernel_samples
        end

        # Holds +value+ with nothing moving (as if it had been the input for
        # a long time).
        def reset(value = 0.0)
          @smoother.plan_start(value.to_f)
          self
        end

        # Returns +samples+ smoothed (a reused SFloat).
        def process(samples)
          @smoother.process(real(samples))
        end

        # Like #process, but at every sample where +reset+ (an NArray of the
        # same length) is nonzero the output jumps to the input instead of
        # gliding (and any glide in progress stops), e.g. to glide only
        # between legato notes.  Used by GraphNode#smooth with +reset:+.
        def dynamic_process(samples, reset:)
          @smoother.process_reset(real(samples), reset)
        end

        def to_s
          "Smooth(#{@length.inspect}#{", curve: #{@curve}" if @curve}#{', keep_up: false' if @smoother.damped?})"
        end

        private

        def real(samples)
          raise ArgumentError, 'smooth takes real signals only' if samples.is_a?(Numo::DComplex) || samples.is_a?(Numo::SComplex)

          samples
        end
      end
    end
  end
end
