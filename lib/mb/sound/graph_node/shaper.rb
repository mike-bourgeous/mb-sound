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

        # Declared parameters (live knobs M5; GraphNode::Declared), once a
        # block: the words of the mode it was made for (softclip's threshold
        # and limit, clip's min and max where it has them, quantize's step),
        # and the antialiasing, `softclip` or `asoftclip`.
        include Declared
        param :threshold, -> { (0.0..1.0).at(0.25) }, role: :level, deliver: true, place: [0], description: 'Where the curve starts to bend',
          read: -> { setting_of(:softclip, 0) }, write: ->(v) { set_param(0, v) }
        param :limit, -> { (0.01..4.0).at(1.0) }, role: :level, deliver: true, place: [1], description: 'The level it never passes',
          read: -> { setting_of(:softclip, 1) }, write: ->(v) { set_param(1, v) }
        param :min, ->(node) { node.clip_span }, role: :level, deliver: true, place: [0], description: 'The lowest value that passes',
          read: -> { setting_of(:clip, 0) }, write: ->(v) { set_param(0, v) }
        param :max, ->(node) { node.clip_span }, role: :level, deliver: true, place: [1], description: 'The highest value that passes',
          read: -> { setting_of(:clip, 1) }, write: ->(v) { set_param(1, v) }
        param :increment, -> { (0.0001..1.0).at(0.1) }, role: :tone, curve: :exp, deliver: true, place: [0], description: 'The size of a step',
          read: -> { setting_of(:quantize, 0) }, write: ->(v) { set_param(0, v) }
        option :antialias, [true, false], role: :tone, place: { nil => nil }, description: 'Antialiased (half a sample late), or plain',
          write: ->(v) { @antialias = v }
        # (where the code gives one: at 0 it draws no noise, and stays planned)
        param :dither, -> { Dither::PARAM }, role: :tone, description: Dither::PARAM.description,
          read: -> { @dither&.amount }, write: ->(n) { @dither.amount = n }
        exempt :seed, 'a new seed is a new take'
        exempt :mode, 'another word makes another shaper: softclip, clip, abs, quantize'
        exempt :p1, :p2, "the settings by their mode's words"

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

          # (a knob given for one is that knob: read here, no cell of its own)
          @given = [p1, p2].map { |v| v.to_f unless v.nil? || v.is_a?(GraphNode) }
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

        # Setting +i+ (0 or 1) as the code gave it to a shaper of +mode+, or
        # nil.
        def setting_of(mode, i)
          @given[i] if @mode == mode && @given[i]&.finite?
        end

        # The range of a clip's ends: past the larger one, either way.  A
        # clip whose lowest is 0 or above keeps its ends there: what reads it
        # may count on that (dub_chord's gain is the root of a clip from 250
        # to 5000, which has none below 0).
        def clip_span
          m = [@p1, @p2].select(&:finite?).map(&:abs).append(1.0).max
          @p1 >= 0 ? (0.0..m).at(0.0) : (-m..m).at(0.0)
        end

        # Another setting from the next block on.  A limit is never below
        # its threshold, nor a max below its min.
        def set_param(i, v)
          @given[i] = v.to_f
          @p1 = @given[0] if @given[0]
          @p2 = @given[1] if @given[1]
          @p2 = @p1 if (@mode == :softclip || @mode == :clip) && @p2 < @p1
        end

        # Call +c+ with +values+ for printing (Session::Container):
        # `softclip(0.25, 0.8)`.  (Antialiasing is another word, and with it
        # another path: it prints as a `turn` line.)
        def print_setting_call(c, values)
          return nil unless [@mode, :"a#{@mode}"].include?(c.name)
          names = CALL_SETTINGS[@mode] or return nil
          was = names.each_index.map { |i| c.args[i].is_a?(Numeric) || c.args[i].is_a?(Decibels) ? c.args[i].to_f : (DEFAULT_SOFTCLIP[i] if @mode == :softclip) }
          fit_pair(values, *names, *was) { |lo, hi| lo.nil? || hi.nil? || lo <= hi } if names.length == 2
          args = c.args.dup
          names.each_with_index { |n, i|
            v = turned_value(values, n) or next
            args[0] = DEFAULT_SOFTCLIP[0] if i == 1 && args.empty?
            args[i] = args[i].is_a?(Decibels) && v > 0 ? v.to_db.db : v
          }
          c.dup.tap { |d| d.args = args }
        end
        CALL_SETTINGS = { softclip: %i[threshold limit], clip: %i[min max], quantize: %i[increment] }.freeze
        DEFAULT_SOFTCLIP = [0.25, 1.0].freeze
        private_constant :CALL_SETTINGS, :DEFAULT_SOFTCLIP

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

        # Keeps the range of the input from now on, or stops (UI::WaveView,
        # while a preview shows how hard this shaper is driven): a fifth
        # element in the state Array, [lowest, highest], which the kernels
        # widen where it is (mb_clip_watch).  Off, a kernel compares one
        # length a block.  Any thread: this adds or removes that element in
        # one call, and what the render thread reads and writes is inside it.
        def watch_drive(on)
          if on
            @state[4] = [0.0, 0.0] unless @state[4]
          elsif @state[4]
            @state.pop
          end
        end

        # The lowest (+i+ 0, at most 0) or highest (+i+ 1, at least 0) input
        # since the last call for it, or NaN when not watched.  The render
        # thread's (Tap#publish, after each buffer): it starts over from 0.
        # Allocates nothing.
        def take_drive(i)
          drive = @state[4] or return Float::NAN
          v = drive[i]
          drive[i] = 0.0
          v
        end

        # (the dither's part follows the kernel's four numbers, so a rebuild
        # that adds or removes dither carries the rest)
        def plan_snapshot
          @dither ? [*@state.first(4), @dither.snapshot] : @state.first(4)
        end

        def plan_restore(snapshot)
          @state[0, 4] = snapshot[0, 4]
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

        # The quantizer with dither, antialiased unless that is turned off.
        def dithered(data)
          amount = @dither.read(data.length)
          return nil if amount.nil?

          data = data[0...amount.length] if amount.is_a?(Numo::NArray) && amount.length < data.length
          Dither.check_real(data)
          @buf = Numo::SFloat.zeros(data.length) if @buf.nil? || @buf.length != data.length
          @buf[0..] = data unless MB::Sound::Kernels.copy(@buf, data)
          unless @antialias
            watch_input(data)
            return Kernels.crush(@buf, data, nil, @p1, amount, nil, nil, @dither.state, @dither.rng, @sample_rate, 0.0, 0)
          end

          Kernels.shape_dither(@buf.inplace!, @p1, amount, @state, @dither.state, @dither.rng, @sample_rate).not_inplace!
        end

        # The part of mb_clip_watch for the paths without its kernels.
        def watch_input(data)
          drive = @state[4]
          return if drive.nil? || data.empty?
          data = data.abs if data.is_a?(Numo::SComplex) || data.is_a?(Numo::DComplex)
          drive[0, 2] = [*drive, data.min, data.max].minmax
        end

        def complex_shape(data)
          watch_input(data)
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
