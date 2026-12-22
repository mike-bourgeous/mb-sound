module MB
  module Sound
    module GraphNode
      # This node quantizes the amplitude of incoming audio to a given
      # increment.
      class Quantize
        include GraphNode
        include SampleRateHelper
        # (each sample's value from that sample alone)
        node_traits memory: :none

        # Declared parameters (live knobs M5; GraphNode::Declared).
        include Declared
        param :increment, -> { (0.0001..1.0).at(0.1) }, role: :tone, curve: :exp, place: 0, description: 'The size of a step (0: none)',
          read: -> { @increment unless @increment == 0 }, write: ->(n) { @increment = n.is_a?(Knob::Reader) ? n : n.get_sampler; check_rate(@increment, 'increment') }
        exempt :upstream, 'its input'

        # Sample rate (does not affect behavior of this node).
        attr_reader :sample_rate

        # Quantization increment (e.g. 0.1 to quantize to steps of 0.1).
        attr_reader :increment

        # Creates a quantization graph node with the given +:upstream+ node and
        # quantization +:increment+ which may be a Number or another GraphNode.
        # The sample rate for this node will be taken from the upstream node.
        #
        # An +:increment+ of zero, NaN, or Infinity means no quantization.  The
        # sign (positive or negative) of the +:increment+ does not matter.
        def initialize(upstream:, increment:)
          raise 'Upstream must respond to :sample' unless upstream.respond_to?(:sample)
          raise 'Upstream must respond to :sample_rate' unless upstream.respond_to?(:sample_rate)

          @upstream = upstream.get_sampler
          @sample_rate = upstream.sample_rate

          unless increment.is_a?(Numeric) || (increment.respond_to?(:sample) && !increment.is_a?(Array))
          end

          case increment
          when Numeric
            @increment = increment.to_f # (Numo arrays divide by Floats, not Rationals)
            @increment = 0 unless @increment.finite? # clear NaN or Infinity

          when GraphNode
            check_rate(increment, 'increment')
            @increment = increment.get_sampler # (a node used elsewhere too branches through a Tee)

          else
            raise "Increment must be a Numeric or a GraphNode (got #{increment.class})"
          end
        end

        # Returns a Hash with the upstream and increment sources.
        def sources
          {
            input: @upstream,
            increment: @increment,
          }
        end

        # Requests +count+ samples from the upstream node given to the
        # constructor, quantizes the samples to the increment given to the
        # constructor (or the sample-by-sample increment if the increment is a
        # GraphNode), and returns the result.
        def sample(count)
          data = @upstream.sample(count)
          return nil if data.nil? || data.empty?

          if @increment.respond_to?(:sample)
            inc = @increment.sample(count)
            return nil if inc.nil? || inc.empty?
          else
            inc = @increment
            return data if inc == 0
          end

          if inc.is_a?(Numo::NArray)
            data = data[0...inc.length] if inc.length < data.length
            inc = inc[0...data.length] if data.length < inc.length

            mask = inc.ne(0) & inc.isfinite
            unless mask.all?
              # There are zeros, nans, or infinities, so we need to mask them.
              # FIXME: this only handles zeros, not nans or infinities
              # TODO: should we just let nan and infinity do what they do??
              inc = inc.dup + ~mask
              result = (data.dup.inplace / inc).round * inc
              return data * ~mask + result * mask
            end
          end

          (data / inc).round * inc
        end

        # Plan layer (see MB::Sound::Plan): a numeric increment is a
        # division, a round, and a product, as Numo computes them on
        # SFloats (fuse-more-1); a moving increment (its zero and
        # non-finite masks) stays unfused.
        include Plan::Describable

        def plan_inputs
          [@upstream, (@increment if @increment.is_a?(Knob::Reader))].compact
        end

        def plan_unsupported_reason
          return 'a moving increment' if @increment.respond_to?(:sample) && !@increment.is_a?(Knob::Reader)

          nil
        end

        def plan_describe(p)
          x = p[@upstream]
          return x if @increment == 0

          step = @increment.is_a?(Knob::Reader) ? p[@increment] : @increment
          p.unary(:round, p.div(x, step)) * step
        end
      end
    end
  end
end
