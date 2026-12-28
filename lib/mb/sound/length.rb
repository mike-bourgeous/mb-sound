module MB
  module Sound
    # Lengths of time with units: Length::Seconds (`4.seconds`, `250.ms`),
    # Length::Samples (`5.samples`, counted at the sample rate where they're
    # used, so they follow oversampling), and Sequence::Duration (`3.n16`,
    # `2.bars`, following the tempo).  Every method that takes a length of
    # time accepts any of them, plus plain numbers in that method's usual
    # unit (seconds for delays and envelopes, bars for fades and schedules).
    #
    # Seconds and Samples may also wrap a graph node (`lfo.samples`,
    # `lfo.seconds`) where a length can change every sample (delays); plain
    # nodes are seconds.
    #
    # This module is the protocol shared by the length classes (including
    # Duration): #to_seconds, #to_samples, #to_whole_notes, and #fixed?.
    # Lengths convert at the sample rate and tempo where they're used; a
    # Duration used where a fixed time is needed (e.g. an envelope time) is
    # converted at the current tempo.
    module Length
      # Methods shared by Seconds and Samples.
      module Quantity
        include Comparable

        # The number of seconds or samples (a Numeric), or a graph node.
        attr_reader :value

        # Where this length was read from, as [object, method name] (e.g.
        # [220.hz, :period] for `220.hz.period`), so graph export prints
        # the call instead of the number; nil otherwise.  Arithmetic
        # results have no origin.  Doesn't affect equality.
        attr_reader :origin

        def initialize(value, origin: nil)
          unless value.is_a?(Numeric) || value.respond_to?(:sample)
            raise ArgumentError, "A #{self.class.name.split('::').last} length needs a number or a graph node (got #{value.inspect})"
          end
          @value = value
          @origin = origin
        end

        # True if this is a number rather than a graph node.
        def fixed?
          @value.is_a?(Numeric)
        end

        # The graph node for a node-valued length (nil for numbers).
        def node
          fixed? ? nil : @value
        end

        def +(other)
          self.class.new(numeric_value + same_unit(other))
        end

        def -(other)
          self.class.new(numeric_value - same_unit(other))
        end

        def -@
          self.class.new(-numeric_value)
        end

        # Scales by a number, or divides by a length of the same unit (giving
        # their ratio).
        def *(other)
          raise ArgumentError, "#{self.class.name.split('::').last} lengths can only be multiplied by numbers" unless other.is_a?(Numeric)
          self.class.new(numeric_value * other)
        end

        def /(other)
          other.is_a?(self.class) ? numeric_value.to_f / other.numeric_value : self.class.new(numeric_value / other.to_f)
        end

        # Allows e.g. `2 * 3.samples`.
        def coerce(other)
          raise TypeError, "#{other.class} can't be coerced into a length" unless other.is_a?(Numeric)
          [Scalar.new(other), self]
        end

        def <=>(other)
          other.is_a?(self.class) && fixed? && other.fixed? ? numeric_value <=> other.numeric_value : nil
        end

        def hash
          [self.class, @value].hash
        end

        def eql?(other)
          other.is_a?(self.class) && other.value.eql?(@value)
        end

        def to_f
          numeric_value.to_f
        end

        def to_r
          numeric_value.to_r
        end

        def zero?
          fixed? && @value == 0
        end

        def abs
          self.class.new(numeric_value.abs)
        end

        def inspect
          "#<#{self.class.name} #{self}>"
        end

        protected

        def numeric_value
          raise ArgumentError, "#{self} is a graph node, not a fixed length" unless fixed?
          @value
        end

        private

        def same_unit(other)
          unless other.is_a?(self.class)
            raise ArgumentError, "Can only add or subtract #{self.class.name.split('::').last} to #{self.class.name.split('::').last} (got #{other.inspect}; convert with a sample rate or tempo first)"
          end
          other.numeric_value
        end
      end

      # Lets a number come first when scaling a length (`2 * 3.samples`).
      class Scalar
        def initialize(value)
          @value = value
        end

        def *(length)
          length * @value
        end
      end

      # A length in seconds.  Created with Numeric#seconds (also #second,
      # #ms, #milliseconds) or GraphNode#seconds.
      class Seconds
        include Length
        include Quantity

        def to_seconds(sample_rate: 48000, transport: nil)
          numeric_value.to_f
        end

        def to_whole_notes(sample_rate: 48000, transport: Sequence.current_transport)
          Sequence::Duration.rational(transport.whole_notes_of(numeric_value))
        end

        def to_s
          fixed? ? "#{MB::M.sigfigs(@value.to_f, 6)} s" : "#{@value} (seconds)"
        end
      end

      # A length in samples at the sample rate where it's used (e.g. inside
      # #oversample, 5.samples is 5 samples at the oversampled rate).
      # Created with Numeric#samples or GraphNode#samples.
      class Samples
        include Length
        include Quantity

        def to_seconds(sample_rate: 48000, transport: nil)
          numeric_value.to_f / sample_rate
        end

        def to_samples(sample_rate: 48000, transport: nil)
          numeric_value.to_f
        end

        def to_whole_notes(sample_rate: 48000, transport: Sequence.current_transport)
          Sequence::Duration.rational(transport.whole_notes_of(to_seconds(sample_rate: sample_rate)))
        end

        # Rounds to whole samples.
        def round
          Samples.new(numeric_value.round)
        end

        def to_s
          if fixed?
            "#{MB::M.sigfigs(@value.to_f, 6)} #{@value == 1 ? 'sample' : 'samples'}"
          else
            "#{@value} (samples)"
          end
        end
      end

      # The place just before this long after the start (Before): where a drawn
      # curve or a tween arrives, to jump from there.
      #
      #     tween(0 => 200.hz, 4.bars.before => 5000.hz, 4.bars => 200.hz, 8.bars => 900.hz)
      #     Curve[0 => 0, 2.seconds.before => 1, 2.seconds => 0.3, 5.seconds => 0]
      def before = Before.new(self)

      # The length in samples at +sample_rate+ (default protocol method).
      def to_samples(sample_rate: 48000, transport: Sequence.current_transport)
        to_seconds(sample_rate: sample_rate, transport: transport) * sample_rate
      end

      # True for numbers (Duration and fixed Seconds/Samples).
      def fixed?
        true
      end

      # The place just before +length+ (Length#before; the maintainer's idea,
      # 2026-12-27): no time at all before it, so what arrives there and what
      # goes on from +length+ make an exact jump (Curve::Points.jumps).  Not a
      # Length: only the times of a drawn curve and a tween take one.
      Before = Data.define(:length) do
        def initialize(length:)
          raise ArgumentError, "before goes with a fixed length (4.bars.before), not something that moves (got #{length})" unless length.fixed?
          raise ArgumentError, "before goes with a length over 0 (4.bars.before; got #{RubyValue.text(length) || length}.before)" unless length.to_f > 0
          super
        end

        def to_ruby = "#{RubyValue.to_ruby(length)}.before"

        def to_s = "just before #{length}"

        include MB::Sound::OneLinePrint # (pp prints the inspect below: Pry results in one line)
        def inspect = "#{RubyValue.text(length) || length}.before"
      end

      # True if +value+ is a fixed length or number below zero (`-1.n8`,
      # `-5.ms`, -0.5); false for nodes and anything else.
      def self.negative?(value)
        case value
        when Sequence::Duration then value.negative?
        when Quantity then value.fixed? && value.value.real? && value.value < 0
        when Numeric then value.real? && value < 0
        else false
        end
      end

      # Returns +value+, raising ArgumentError with one line if it is a
      # negative fixed length (see .negative?): for times that can't run
      # backwards (delays, envelope and smoothing times, note lengths).
      # +what+ names the time in the message.  Negative Durations are
      # offsets (Clip#shift, Clip#rotate).
      def self.check_time(value, what = 'A length of time')
        return value unless negative?(value)

        raise ArgumentError, "#{what} can't be negative (got #{value.is_a?(Length) ? value : value.inspect}); negative lengths are offsets for shift, rotate, and the like"
      end

      # Returns +value+ in seconds: plain numbers are already seconds; lengths
      # convert at +sample_rate+ and +transport+'s tempo.  A param or knob
      # (a graph document's param, a track's knob) is its number of seconds
      # while the graph builds (GraphNode.build_setting; fit-patch-2).
      # Raises an error for other graph nodes.
      def self.seconds(value, sample_rate: 48000, transport: Sequence.current_transport)
        value = GraphNode.build_setting(value)
        case value
        when Length then value.to_seconds(sample_rate: sample_rate, transport: transport)
        when Numeric then value
        else raise ArgumentError, "Expected a length of time (seconds, a Length, a Duration, or a param; got #{value.inspect})"
        end
      end

      # Returns +value+ as a number of samples at +sample_rate+: plain numbers
      # (and params, as for .seconds) are seconds.
      def self.samples(value, sample_rate: 48000, transport: Sequence.current_transport)
        value = GraphNode.build_setting(value)
        case value
        when Length then value.to_samples(sample_rate: sample_rate, transport: transport)
        when Numeric then value * sample_rate
        else raise ArgumentError, "Expected a length of time (seconds, a Length, a Duration, or a param; got #{value.inspect})"
        end
      end

      # A length of time that may change every sample, as a delay time or
      # a time limit uses it: a number (seconds), a Seconds or Samples length
      # (fixed or wrapping a node), a Duration (following the tempo through a
      # Sequence::TempoNode), or a graph node (seconds; musical-time nodes
      # like `2.bars.lfo.at(3.n16..5.n16)` follow the tempo).  It keeps the
      # unit it was given and converts to samples when read (#samples), at
      # the sample rate of that moment, so sample rate changes need no
      # rebuilding and add no graph branches.
      class Source
        # The time as given.
        attr_reader :length

        # :seconds or :samples.
        attr_reader :unit

        # The graph node (a sampler branch) for a changing length, or nil.
        attr_reader :node

        # The Sequence::TempoNode for a Duration, or nil.
        attr_reader :tempo_node

        def initialize(length)
          Length.check_time(length)
          @length = length
          @unit = :seconds
          @value = nil
          @node = nil
          @tempo_node = nil
          @max_seconds = nil

          case length
          when Sequence::Duration
            @tempo_node = Sequence::TempoNode.new(length, mode: :seconds)
            @node = @tempo_node
            @max_seconds = Sequence::TempoNode.max_seconds(length)

          when Samples, Seconds
            @unit = length.is_a?(Samples) ? :samples : :seconds
            if length.fixed?
              @value = length.value
            else
              @node = node_seconds(length.node)
            end

          when Numeric
            @value = length

          else
            raise ArgumentError, "Expected a length of time: seconds, a Length (e.g. 5.samples), a Duration (e.g. 3.n16), or a graph node (got #{length.inspect})" unless length.respond_to?(:sample)
            @node = node_seconds(length)
          end

          @node = @node.get_sampler if @node
        end

        # True if the length comes from a graph node (changes per sample).
        def node?
          !@node.nil?
        end

        # The fixed length in samples at +sample_rate+ (snapped to whole
        # samples within a billionth; see Length.snap).
        def constant_samples(sample_rate)
          raise ArgumentError, "#{self} changes every sample" if node?
          Length.snap(@unit == :seconds ? @value * sample_rate : @value.to_f)
        end

        # Returns +count+ samples of the length in samples at +sample_rate+: a
        # Numeric for fixed lengths, an NArray for nodes, or nil if the node
        # ended.
        def samples(count, sample_rate)
          return constant_samples(sample_rate) unless node?

          buf = @node.sample(count)
          return nil if buf.nil?
          @unit == :seconds ? scaled(buf, sample_rate) : buf
        end

        # The length in samples at +sample_rate+ as #constant_samples gives it
        # when the node held one number for all of the buffer #samples just
        # read (a knob or a Constant at rest: GraphNode::Held), else nil.
        def held_samples(sample_rate)
          h = node? && GraphNode::Held.exact_value(@node) or return nil
          Length.snap(@unit == :seconds ? h * sample_rate : h)
        end

        # +buf+ (seconds) times +sample_rate+, as Numo's buf * sample_rate:
        # when the same frozen buffer comes back (a steady node), one frozen
        # result (so consumers can cache it by identity); otherwise a reused
        # buffer (Kernels.product, which multiplies the same way), so
        # nothing is allocated per buffer.
        private def scaled(buf, sample_rate)
          from = (@scaled_from ||= GraphNode::FrozenView::Key.new)
          if sample_rate == @scaled_rate && from.match?(buf)
            return @scaled ||= (buf * sample_rate).freeze
          end
          from.set(buf)
          @scaled_rate = sample_rate
          @scaled = nil

          out = @scaled_buf
          out = @scaled_buf = buf.class.new(buf.length) if out.nil? || out.class != buf.class || out.length != buf.length
          pair = (@scaled_pair ||= [[nil, nil]])
          pair[0][0] = buf
          return out if MB::Sound::Kernels.product(out, sample_rate, pair)

          buf * sample_rate
        end

        # The longest this length can be, in samples at +sample_rate+, if
        # known (fixed lengths, and Durations at the slowest tempo), or nil.
        def max_samples(sample_rate)
          return constant_samples(sample_rate) unless node?
          @max_seconds && @max_seconds * sample_rate
        end

        def to_s
          @length.respond_to?(:graph_node_name) ? "#{@length} (#{@unit})" : @length.to_s
        end

        private

        # A node giving seconds or samples; musical-time nodes (Durations as
        # ranges, see Tone#musical_time?) are scaled by the tempo.
        def node_seconds(node)
          @max_seconds = Sequence::TempoNode.max_seconds(node)
          @tempo_node = nil
          Sequence::TempoNode.seconds_source(node)
        end
      end

      # A length measured in a patch's attack times: `1.attack` is the
      # attack of the patch's amplitude envelope, `0.5.attack` half of it
      # (Numeric#attack).  It has no fixed length of its own: what uses it
      # knows the patch and resolves it with #of (a track's +lead:+, see
      # Arrangement#track: `track(:pad, lead: 0.5.attack) { ... }`).  Not a
      # Length (no #to_seconds), so methods that need a time now reject it.
      class Attack
        include Comparable

        # How many attack times (a real number above 0).
        attr_reader :fraction

        def initialize(fraction)
          unless fraction.is_a?(Numeric) && fraction.real? && fraction.finite? && fraction.positive?
            raise ArgumentError, "An attack length needs a number of attacks above 0 (e.g. 0.5.attack; got #{fraction.inspect})"
          end
          @fraction = fraction
        end

        # This many of +attack+ (seconds, a Length, or a Duration) as a
        # Length::Seconds.
        def of(attack, transport: Sequence.current_transport)
          t = Length.seconds(attack, transport: transport).to_f
          Seconds.new(@fraction == 1 ? t : t * @fraction)
        end

        def *(other)
          raise ArgumentError, "Scale an attack length by a number (got #{other.inspect})" unless other.is_a?(Numeric)
          Attack.new(@fraction * other)
        end

        def <=>(other)
          other.is_a?(Attack) ? @fraction <=> other.fraction : nil
        end

        def hash = [Attack, @fraction].hash
        def eql?(other) = other.is_a?(Attack) && @fraction.eql?(other.fraction)

        # Prints as the Ruby that makes it: `0.5.attack`.
        def to_ruby
          f = @fraction
          f = f.to_i if f.is_a?(Float) && f == f.to_i
          RubyValue.unit(f, 'attack')
        end
        alias to_s to_ruby
        alias inspect to_ruby
      end

      # Snaps +samples+ to the nearest whole sample if it is within a
      # billionth of it (e.g. 0.1 * 48000), so computed whole-sample lengths
      # stay whole.
      def self.snap(samples)
        rounded = samples.round
        (samples - rounded).abs < 1e-9 ? rounded.to_f : samples.to_f
      end
    end
  end
end
