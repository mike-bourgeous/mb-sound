module MB
  module Sound
    module GraphNode
      # A waveshaper node: soft clip, hard clip, absolute value, or quantize,
      # with antiderivative antialiasing (see MB::Sound::Shaper) unless
      # +antialias+ is false.  Created by GraphNode#softclip, #clip, #abs,
      # #quantize and their naive a* versions.
      #
      # Antialiased shapers delay the signal by half a sample.  Complex input
      # uses the plain shaper (softclip shapes the magnitude and keeps the
      # phase; abs gives the magnitude).
      class Shaper
        include GraphNode
        include SampleRateHelper
        node_traits memory: :short

        # :softclip, :clip, :abs, or :quantize.
        attr_reader :mode

        # Shaper parameters (see MB::Sound::FastClip.shape).
        attr_reader :p1, :p2

        # Whether ADAA is used.
        attr_reader :antialias

        # The quantizer's Dither, or nil.
        attr_reader :dither

        # Creates a shaper for +source+.  For :softclip, +p1+ is the
        # threshold and +p2+ the limit (see MB::Sound::SoftestClip); for
        # :clip, the min and max (nil for none); for :quantize, the step.
        # A param or knob (a graph document's `param`, a track's knob) is
        # read once while the graph builds (GraphNode.build_value; on a
        # track, turning it rebuilds the track): hand-tune-1, so a fitted
        # voice's clip threshold can be a knob of its patch.
        #
        # +dither+ (0..1, a number or a node) and +seed+ are for :quantize
        # with antialiasing (see Dither; the plain quantizer is
        # GraphNode::Quantize).
        def initialize(source, mode:, p1: 0.0, p2: 0.0, antialias: true, dither: 0, seed: nil)
          raise ArgumentError, "Unknown shaper #{mode.inspect}" unless MB::Sound::Shaper::MODES.include?(mode)

          @dither = Dither.build(dither, seed, 'Quantizer')
          raise ArgumentError, "Dither is for the antialiased quantizer (got #{mode.inspect}, antialias: #{antialias.inspect})" if @dither && !(mode == :quantize && antialias)

          p1 = GraphNode.build_value(p1) if p1.is_a?(GraphNode)
          p2 = GraphNode.build_value(p2) if p2.is_a?(GraphNode)
          @source = source.get_sampler
          @sample_rate = @source.sample_rate
          @mode = mode
          @p1 = mode == :clip ? (p1 || -Float::INFINITY).to_f : p1.to_f
          @p2 = mode == :clip ? (p2 || Float::INFINITY).to_f : p2.to_f
          @antialias = !!antialias
          MB::Sound::Shaper.params(@mode, @p1, @p2) # checks the parameters
          @state = [0.0, 0.0, 0.0, 0]
          @buf = nil
          @node_type_name = "#{antialias ? '' : 'a'}#{mode}"
        end

        # Settings for the transfer curve preview (Plot::Panels).
        def preview_data
          { mode: @mode, p1: @p1, p2: @p2, label: @node_type_name }
        end

        def sources
          @dither&.node? ? { input: @source, dither: @dither.amount } : { input: @source }
        end

        # The declared range of setting +name+ (Dither::PARAM).
        def param_range(name)
          name == :dither ? Dither::PARAM.range : nil
        end

        def sample(count)
          data = @source.sample(count)
          return nil if data.nil?
          return dithered(data) if @dither
          return complex_shape(data) if data.is_a?(Numo::SComplex) || data.is_a?(Numo::DComplex)

          @buf = Numo::SFloat.zeros(data.length) if @buf.nil? || @buf.length != data.length
          @buf[0..] = data unless MB::Sound::Kernels.copy(@buf, data) # no allocation for SFloat input
          Kernels.shape(@buf.inplace!, @mode, @p1, @p2, @antialias, @state).not_inplace!
        end

        # Plan layer (see MB::Sound::Plan): one shaper op on this node's
        # state (real inputs; complex inputs stay unfused).
        include Plan::Describable

        def plan_describe(p)
          p.shape(self, p[@source])
        end

        def plan_unsupported_reason
          @dither ? 'dither' : nil
        end

        # NodeTraits: with dither, a voice that slept skips the noise it
        # missed (#catch_up_draws).
        def node_traits
          @dither ? NodeTraits.variant(self.class, random: :catch_up_draws) : self.class.node_traits
        end

        # NodeTraits' catch-up for +frames+ silent samples.
        def catch_up_draws(frames)
          @dither&.skip(frames)
        end

        # The state Array the kernels update (see FastClip.shape).
        def plan_state
          @state
        end

        # (the dither's part follows the kernel's four numbers, so a rebuild
        # that adds or removes dither carries the rest)
        def plan_snapshot
          @dither ? [*@state, @dither.snapshot] : @state.dup
        end

        def plan_restore(snapshot)
          @state.replace(snapshot[0, 4])
          @dither&.restore(snapshot[4])
        end

        def to_s
          args = case @mode
                 when :softclip then "#{@p1}, #{@p2}"
                 when :clip then "#{@p1}..#{@p2}"
                 when :quantize then @dither ? "#{@p1}, #{@dither}" : @p1.to_s
                 else ''
                 end
          "#{super} -- #{@node_type_name}(#{args})"
        end

        private

        # The antialiased quantizer with dither.
        def dithered(data)
          amount = @dither.read(data.length)
          return nil if amount.nil?

          data = data[0...amount.length] if amount.is_a?(Numo::NArray) && amount.length < data.length
          Dither.check_real(data)
          @buf = Numo::SFloat.zeros(data.length) if @buf.nil? || @buf.length != data.length
          @buf[0..] = data unless MB::Sound::Kernels.copy(@buf, data)
          Kernels.shape_dither(@buf.inplace!, @p1, amount, @state, @dither.state, @dither.rng, @sample_rate).not_inplace!
        end

        def complex_shape(data)
          case @mode
          when :softclip
            MB::Sound::SoftestClip.new(threshold: @p1, limit: @p2).process(data.dup)
          when :abs
            data.abs
          when :quantize
            (data / @p1).round * @p1
          else
            raise ArgumentError, "#{@mode} can't process complex data"
          end
        end
      end
    end
  end
end
