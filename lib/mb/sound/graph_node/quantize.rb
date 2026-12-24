module MB
  module Sound
    module GraphNode
      # This node quantizes the amplitude of incoming audio to a given
      # increment, with noise before the rounding if given +:dither+ (see
      # Dither).
      class Quantize
        include GraphNode
        include SampleRateHelper
        # (each sample's value from that sample alone)
        node_traits memory: :none

        # Declared parameters (live knobs M5; GraphNode::Declared).
        include Declared
        param :increment, -> { (0.0001..1.0).at(0.1) }, role: :tone, curve: :exp, place: 0, description: 'The size of a step (0: none)',
          read: -> { @increment unless @increment == 0 }, write: ->(n) { @increment = n.is_a?(Knob::Reader) ? n : n.get_sampler; check_rate(@increment, 'increment') }
        param :dither, -> { Dither::PARAM }, role: :tone, description: Dither::PARAM.description,
          read: -> { @dither&.amount }, write: ->(n) { @dither.amount = n; check_rate(@dither.amount, 'dither') }
        exempt :upstream, 'its input'
        exempt :seed, 'a new seed is a new take'

        # Sample rate (does not affect behavior of this node).
        attr_reader :sample_rate

        # Quantization increment (e.g. 0.1 to quantize to steps of 0.1).
        attr_reader :increment

        # The Dither, or nil.
        attr_reader :dither

        # Creates a quantization graph node with the given +:upstream+ node and
        # quantization +:increment+ which may be a Number or another GraphNode.
        # The sample rate for this node will be taken from the upstream node.
        #
        # An +:increment+ of zero, NaN, or Infinity means no quantization.  The
        # sign (positive or negative) of the +:increment+ does not matter.
        #
        # +:dither+ (0..1, a number or a node) is the noise's peak in steps
        # and +:seed+ its random seed (see Dither).
        def initialize(upstream:, increment:, dither: 0, seed: nil)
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

          check_rate(dither, 'dither') if dither.is_a?(GraphNode)
          Dither.check(dither, 'Quantizer')
          @dither = Dither.build(@increment == 0 ? 0 : dither, seed, 'Quantizer')
          @buf = nil
        end

        # Returns a Hash with the upstream and increment sources, and the
        # dither's amount if there is one.
        def sources
          s = {
            input: @upstream,
            increment: @increment,
          }
          s[:dither] = @dither.amount if @dither
          s
        end

        # The declared range of setting +name+ (Dither::PARAM).
        def param_range(name)
          name == :dither ? Dither::PARAM.range : nil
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

          if @dither
            amount = @dither.read(data.length)
            return nil if amount.nil?

            n = [data, inc, amount].grep(Numo::NArray).map(&:length).min
            data, inc, amount = [data, inc, amount].map { |v| v.is_a?(Numo::NArray) && v.length > n ? v[0...n] : v }
            Dither.check_real(data)
            @buf = Numo::SFloat.zeros(n) if @buf.nil? || @buf.length != n
            return Kernels.crush(@buf, data, nil, inc, amount, nil, nil, @dither.state, @dither.rng, @sample_rate, 0.0, 0)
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

        # NodeTraits: with dither, the noise's gate remembers when the input
        # was last loud, and a voice that slept skips the noise it missed.
        def node_traits
          @dither ? NodeTraits.variant(self.class, memory: :short, random: :catch_up_draws, carry: :snapshot) : self.class.node_traits
        end

        # NodeTraits' catch-up for +frames+ silent samples.
        def catch_up_draws(frames)
          @dither&.skip(frames)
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
          return 'dither' if @dither

          nil
        end

        def plan_describe(p)
          x = p[@upstream]
          return x if @increment == 0

          step = @increment.is_a?(Knob::Reader) ? p[@increment] : @increment
          p.unary(:round, p.div(x, step)) * step
        end

        def plan_snapshot
          @dither&.snapshot
        end

        def plan_restore(snapshot)
          @dither&.restore(snapshot)
        end
      end
    end
  end
end
