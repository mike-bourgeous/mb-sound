module MB
  module Sound
    class Filter
      # Follows the value (or absolute value) of incoming samples with some
      # maximum velocity up or down.  If the signal's derivative is always
      # lower than the max, then the signal passes unaltered.
      #
      # If the derivative is greater than the max, then the output rises at the
      # maximum rate until it either reaches the input value, or the input
      # drops below the output.
      #
      # Different upward and downward maximums may be set.
      #
      # Applications of this class include smoothing control parameter changes
      # and following signal envelopes.
      #
      # This is analogous to a slew rate limiter, and will have strange
      # nonlinear effects if applied to audio.  Specifically, on audio it acts
      # kind of like a low-pass filter plus distortion, where the distortion
      # goes up and the cutoff frequency goes down as a signal gets louder.
      class LinearFollower < Filter
        node_traits memory: :short

        # Declared parameters (live knobs M5; read and written on the
        # SampleWrapper around it, as Filter::SVF's are), once a block:
        # `clip_rate(rise, fall)`.  A fall the call leaves out is its rise's
        # number, so it prints once they differ.
        extend GraphNode::Declared::ClassMethods
        param :max_rise, -> { (0.01..100000.0).at(10.0) }, role: :time, curve: :exp, clamp: false, deliver: true, place: { nil => nil, clip_rate: 0 },
          description: 'Fastest rise, per second', read: -> { @base_filter.rise }, write: ->(v) { @base_filter.rise = v }
        param :max_fall, ->(node) { (0.01..100000.0).at((node.base_filter.rise || 10.0).clamp(0.01, 100000.0)) }, role: :time, curve: :exp, clamp: false, deliver: true,
          place: { nil => nil, clip_rate: 1 }, description: 'Fastest fall, per second', read: -> { @base_filter.fall }, write: ->(v) { @base_filter.fall = v }
        option :absolute, [false, true], role: :shape, place: { nil => nil }, description: "Follows the signal's size, not its value",
          read: -> { @base_filter.absolute }, write: ->(v) { @base_filter.absolute = v }
        exempt :reset, 'where the output starts: read once, before the first block'

        # The fastest rise and fall in units per second (positive), or nil
        # for no limit.
        attr_reader :rise, :fall

        def rise=(v)
          return if v == @rise
          @rise = v && v.abs.to_f
          @max_rise = @rise && @rise / @sample_rate
        end

        def fall=(v)
          return if v == @fall
          @fall = v && v.abs.to_f
          @max_fall = @fall && @fall / @sample_rate
        end

        # The sample rate given to the constructor or to #sample_rate=, in Hz.
        attr_reader :sample_rate

        # The computed maximum fall rate, in units *per sample*.
        attr_reader :max_fall

        # The computed maximum rise rate, in units *per sample*.
        attr_reader :max_rise

        # Whether the absolute value of the signal is followed (true), or the
        # original unmodified signal (false).
        attr_accessor :absolute

        # Initializes a velocity-limited signal follower.
        #
        # +:sample_rate+ is the sample rate of the system in Hz.  Pass 1.0 if
        #                you want to specify +:max_rise+ and +:max_fall+ as
        #                per-sample, rather than per-second, values.
        # +:max_rise+ is the maximum positive derivative, in units per second
        #             (not per sample!).  This may be positive or negative as
        #             the absolute value of +:max_rise+ is used.  Set to nil to
        #             allow through all signals that rise above the current
        #             output.
        # +:max_fall+ is the maximum negative derivative, in units per second
        #             (not per sample).  This may be positive or negative, as
        #             the negative absolute value of +:max_fall+ is used.  Set
        #             to nil to allow through all signals that fall below the
        #             current output.
        # +:absolute+ toggles the use of the absolute value of the input
        #             signal.  If true, then the signal's absolute value is
        #             used and this functions like a linear envelope follower.
        #             If false, then the positive and negative values of the
        #             signal are preserved.
        def initialize(sample_rate:, max_rise:, max_fall:, absolute: false)
          # TODO: would there be some way of doing this with complex numbers?
          # maybe impose different limits on +re, -re, +im, and -im?  Or limits
          # on +/-mag and +/-phase.  Would that have any use?

          raise 'Sample rate must be a positive number' unless sample_rate.is_a?(Numeric) && sample_rate > 0
          @sample_rate = sample_rate.to_f

          # parameters are rate per second, internal storage is rate per sample
          @max_fall = max_fall && max_fall.abs.to_f / @sample_rate
          @max_rise = max_rise && max_rise.abs.to_f / @sample_rate

          @fall = max_fall && max_fall.abs.to_f
          @rise = max_rise && max_rise.abs.to_f

          @absolute = !!absolute

          @s = 0.0
          @range = [nil, nil] # (#settled_at?'s min and max, reused)
        end

        # True if every value of +buf+ (a real NArray) equals where this
        # follower stands, so #process would return it unchanged
        # (DelayLine.smooth).  Allocates nothing for contiguous buffers
        # (Kernels.min_max into a kept Array; NArray#minmax made three
        # objects per delay line per buffer: jit-gc-1).
        def settled_at?(buf)
          min, max = Kernels.min_max(buf, @range) || buf.minmax
          min == max && min == @s
        end

        # Changes the sample rate of this filter (used to convert rise and fall
        # rates from inverse seconds to inverse samples).  The rates per second
        # stay the same, so the rates per sample shrink as the sample rate
        # grows.
        def sample_rate=(new_rate)
          new_rate = new_rate.to_f
          raise "Sample rate must be positive" unless new_rate > 0

          @max_fall = @max_fall && @max_fall * @sample_rate / new_rate
          @max_rise = @max_rise && @max_rise * @sample_rate / new_rate

          @sample_rate = new_rate

          self
        end
        alias at_rate sample_rate=

        # Resets the output to 0, or to the given value.
        def reset(initial_value = 0.0)
          @s = initial_value
        end

        # Processes the given array of samples, updating the state of the
        # follower along the way.  Returns the velocity-limited result.
        # Supports in-place processing of NArray.  Real SFloat and DFloat
        # data runs in C (FastControl.slew, mb_smooth.h); #process_ruby is
        # its exact mirror (and handles anything else).  (#process is the
        # :slew kernel's dispatcher; see MB::Sound::Kernels.)
        def process_c(samples)
          return process_ruby(samples) unless (samples.is_a?(Numo::SFloat) || samples.is_a?(Numo::DFloat)) && @s.is_a?(Numeric) && !@s.is_a?(Complex)

          out = samples.inplace? && samples.contiguous? && !samples.frozen? ? samples : samples.dup
          @s = MB::Sound::FastControl.slew(out, @s, @max_rise, @max_fall, @absolute)
          out
        end

        # The Ruby mirror of #process's C kernel (also for other inputs),
        # in place where the kernel works in place.
        def process_ruby(samples)
          @s = Finite.value(@s)
          values = samples.map { |s|
            s = s.abs if @absolute

            rise = @max_rise && @s + @max_rise
            fall = @max_fall && @s - @max_fall

            if rise && s > rise
              @s = rise
            elsif fall && s < fall
              @s = fall
            else
              @s = s
            end
          }
          return values unless samples.is_a?(Numo::NArray) && samples.inplace? && samples.contiguous? && !samples.frozen?

          samples[true] = values
          samples
        end

        # Returns the current output value without changing the filter state.
        def peek
          @s
        end
      end

      Kernels.register :slew, on: LinearFollower, as: :process, c: :process_c, ruby: :process_ruby, state: %i[@s], covers: %w[FastControl.slew]
    end
  end
end
