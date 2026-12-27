module MB
  module Sound
    module GraphNode
      # A feed-forward dynamics processor: compressor, upward compressor,
      # expander, gate, ducker, or any compander, depending on its transfer
      # curve (Dynamics::Transfer).  One kernel, several faces: the DSL
      # methods in DynamicsMethods (#compress, #expand, #noise_gate, #duck,
      # #compand) build this node with different curves and times.  See
      # design/notes/dynamics.md.
      #
      # Each sample:
      # 1. The detector reads the sidechain (the input itself by default):
      #    :peak (|x|) or :rms (a one-pole mean square over +rms+), in dB
      #    (floor -200 dB).  Linked (default): one detector for every
      #    channel, following the loudest channel; unlinked: one per channel.
      # 2. The transfer curve gives the output level; the gain is output
      #    minus input level, clamped to +min_gain+..+max_gain+ (dB).
      # 3. The gain (dB) is smoothed by a one-pole: +down+ time while it
      #    falls, +up+ while it rises; while it is above 0 dB (an upward
      #    boost) it falls over +boost+ instead (default +down+), so a
      #    transient after a quiet stretch isn't let through boosted.
      #    +hold+ delays the rising direction (+hold_up: true+, compressors
      #    and ducks) or the falling one (gates), restarting whenever the
      #    gain moves the other way.
      # 4. The output is the input (delayed by +lookahead+ samples) times
      #    the gain plus +makeup+ (dB), mixed with the plain input by +mix+
      #    (parallel compression: gain = mix * gain + 1 - mix).
      #
      # Everything is per sample with state carried across buffers, so the
      # output is the same at any buffer size.  Times (+down+, +up+, +hold+,
      # +rms+) may be numbers (seconds), Lengths, Durations (following the
      # tempo), or nodes.  The kernel is MB::Sound::FastDynamics.compand;
      # .process_ruby is its exact Ruby mirror.
      #
      # It is a Channels bundle (one output per input channel); sample every
      # output once per buffer, as a Session does.
      class Dynamics < Channels
        node_traits memory: :short

        # One output channel of a dynamics node.
        class Output
          include GraphNode
          include GraphNode::NodeOutput
          node_traits memory: :short, slept: :slept

          # The index of this output.
          attr_reader :index

          def initialize(owner:, index:, input:)
            @owner = owner
            @index = index
            @input = input
            @node_type_name = owner.class.name.rpartition('::').last
          end

          def sample(count)
            @owner.sample_internal(count, @index)
          end

          # (NodeTraits' +slept+: a turn made meanwhile is there from the next
          # sample, with no ramp from what played before)
          def slept(_frames)
            @owner.forget_played if @owner.respond_to?(:forget_played)
          end

          def sample_rate
            @owner.sample_rate
          end

          def sample_rate=(rate)
            @owner.sample_rate = rate
            self
          end

          def sources
            s = { input: @input }
            @owner.sidechain_inputs&.each_with_index { |n, i| s[:"sidechain_#{i + 1}"] = n }
            s.merge(@owner.time_sources)
          end

          def to_s
            n = @owner.channel_count
            n == 1 ? @owner.to_s : "#{@owner} output #{@index + 1} of #{n}"
          end

          # Plan layer (see MB::Sound::Plan): a one-channel compander
          # (compress, expand, noise_gate, duck, compand) is a plan op
          # (Plan::Op::Dynamics); the owner says why others aren't (see
          # Dynamics#plan_unsupported_output).
          include Plan::Describable

          def plan_describe(p)
            @owner.plan_describe_output(p, self)
          end

          def plan_unsupported_reason
            @owner.plan_unsupported_output(self)
          end

          # A multichannel Dynamics computes every channel in a region of
          # its own (see Dynamics as a Plan::MultiDescribable): the region
          # finder reaches it through its outputs.
          def plan_sources
            planned_owner? ? { owner: @owner } : sources
          end

          # The multichannel Dynamics computing this output in its region
          # (see Plan::MultiDescribable), or nil for one channel.
          def plan_owner
            planned_owner? ? @owner : nil
          end

          # True if the owner plans every channel at once (a multichannel
          # GraphNode::Dynamics, not a Limiter).
          def planned_owner?
            @owner.is_a?(Plan::MultiDescribable) && @owner.channel_count > 1
          end

          # Sidechains are always boundary inputs (another player's kick:
          # they may end, or come short, independently).
          def plan_boundary_inputs
            @owner.sidechain_inputs || []
          end

          # (owners that carry by adoption instead, the Limiter and the
          # TransientShaper, give no snapshot: until effects-2 a track with
          # a limiter failed its rebuild with a NoMethodError here)
          def plan_snapshot
            @owner.respond_to?(:plan_snapshot) ? @owner.plan_snapshot : nil
          end

          def plan_restore(snapshot)
            @owner.plan_restore(snapshot) if @owner.respond_to?(:plan_restore)
          end

          # For Session::Carry, as the owner's.
          def carry_fits?(old)
            return false unless old.class == self.class
            @owner.respond_to?(:carry_fits?) ? @owner.carry_fits?(old.instance_variable_get(:@owner)) : @owner.class == old.instance_variable_get(:@owner).class
          end

          # Short sidechain and time inputs are padded by the node (see
          # Dynamics#fit), so a block with one runs unfused (Region#gather).
          def plan_pads_inputs?
            true
          end

          # A sidechain or time input that ended reads as 0 from then on:
          # this block runs unfused, and the node stays unfused afterwards.
          def plan_input_ended(_source)
            region = @plan_region || @plan_member
            region&.installation&.exclude(self, 'a sidechain or time input ended')
            :replay
          end

          # True while the node holds delayed samples to flush after its
          # input ends (lookahead; see Plan::Region#prepare).
          def plan_tail?
            @owner.latency > 0
          end
        end

        # Shared buffer handling for multichannel dynamics nodes: samples
        # every input when an output starts a new frame (like
        # LoudnessMeter), and flushes +latency+ samples after the inputs end.
        module Framed
          # The sample rate.
          attr_reader :sample_rate

          # Called by the outputs: processes a new frame when output +index+
          # comes back for one, and returns its buffer (nil once ended).
          def sample_internal(count, index)
            if @sampled[index] || @frame.nil?
              if @sampled.any? && !@sampled.all?
                warn "#{self.class.name} output #{index} sampled again before the other outputs"
              end
              @sampled.fill(false)
              @frame = frame_for(count)
            end

            @sampled[index] = true
            @frame == :ended ? nil : @frame[index]
          end

          private

          # +n+ samples of Length::Source +s+ for a kernel, in samples: a knob
          # or Constant that held one number for the whole buffer is that
          # number, a time in samples snapped, as the number written in its
          # place, and as plans read it (GraphNode::Held).
          def time_signal(s, n)
            held_time(s, fit(s.samples(n, @sample_rate) || 0, n), n)
          end

          # Time +data+ read from Length::Source +s+, or the number its node
          # held for the whole buffer in samples (see #time_signal).
          def held_time(s, data, n)
            return data unless s.node? && data.is_a?(Numo::NArray) && data.length >= n && (h = Held.exact_value(s.node))

            Length.snap(s.unit == :seconds ? h * @sample_rate : h.to_f)
          end

          # +v+ as a kernel signal of +n+ samples: numbers and nil pass, long
          # buffers are cut, short ones padded with zeros.
          def fit(v, n)
            return v unless v.is_a?(Numo::NArray)
            return nil if v.empty?
            return v if v.length == n
            return v[0...n] if v.length > n
            out = v.class.zeros(n)
            out[0...v.length] = v
            out
          end

          # How many buffers a frame has.
          def frame_channels
            @inputs.length
          end

          # The next frame (see #next_frame; GraphNode::Dynamics computes it
          # through its plan region while one plans it, see #plan_frame).
          def frame_for(count)
            next_frame(count)
          end

          # Reads the inputs (ended channels as silence while others play),
          # then the flush of +latency+ samples of silence, then :ended.
          def next_frame(count)
            return :ended if @ended

            data = nil
            unless @flushing
              data = @frame_data
              i = 0
              while i < @inputs.length
                data[i] = @inputs[i].sample(count)
                i += 1
              end
            end
            # (the shortest live input, without compact/reject/map Arrays)
            n = nil
            data&.each { |d| n = d.length if d && !d.empty? && (n.nil? || d.length < n) }
            if n.nil?
              @flushing = true
              remaining = latency - @flushed
              if remaining <= 0
                @ended = true
                return :ended
              end
              n = [count, remaining].min
              @flushed += n
              data = Array.new(@inputs.length, nil)
            else
              data.map! { |d| d.nil? || d.empty? ? nil : (d.length > n ? d[0...n] : d) }
            end

            outs = Framed.next_buffers(self, frame_channels, n)
            process(outs, data, n)
            outs
          end
        end

        include Framed

        # Output buffers alternate between two sets, so a Tee still sharing
        # one output's buffer from the last frame (its other branches not yet
        # read) never sees it change when another output starts the next
        # frame (as Plan::Region#swap_out! does for lane groups).
        def Framed.next_buffers(owner, count, n)
          sets = owner.instance_variable_get(:@buffer_sets) || owner.instance_variable_set(:@buffer_sets, [nil, nil])
          idx = owner.instance_variable_get(:@buffer_index) == 0 ? 1 : 0
          owner.instance_variable_set(:@buffer_index, idx)
          set = sets[idx]
          set = sets[idx] = Array.new(count) { Numo::SFloat.zeros(n) } if set.nil? || set[0].length != n
          set
        end

        # Detector modes.
        DETECTORS = [:peak, :rms].freeze

        # Detector level floor (dB) and the linear values below which it
        # applies, as in the kernel.
        FLOOR_DB = -200.0
        FLOOR_LIN = 1e-10
        FLOOR_SQ = 1e-20

        # Smoothed gains this close to their target land on it.
        SNAP = 1e-12

        # The transfer curve (Dynamics::Transfer).
        attr_reader :transfer

        # The sidechain nodes (sampler branches), or nil.
        attr_reader :sidechain_inputs

        # Settings.
        attr_reader :detector, :link, :lookahead, :makeup, :min_gain, :max_gain, :hold_up

        # The live controls (numbers, or sampler branches of nodes read every
        # sample; delays-2): the parallel mix (0..1), how far the curve moves
        # up in dB (+:shift:+: a threshold change), and the factor on its
        # gain change (+:scale:+: a ratio change).  See #initialize.
        attr_reader :mix, :shift, :scale

        # The latest smoothed gain of each detector, in dB (without makeup).
        def gain_db
          Array.new(@detectors) { |d| @state[d * 3 + 1] }
        end

        # The current gain change of the first detector (dB, negative for
        # reduction), without makeup: a meter reading.
        def reduction
          @state[1]
        end

        # Creates a dynamics node for +inputs+ (a node or bundle, or an Array
        # of them; one output per channel).  See the class comment and
        # DynamicsMethods for the parameters.  +makeup+ is dB or :auto (half
        # the curve's gain at 0 dBFS back).
        #
        # Live controls (numbers or nodes, read every sample; delays-2,
        # 2026-10-31): +mix+ (0..1; a node is clamped to it), +shift+ (dB:
        # the curve moves up by it, so the gain at level L is the curve's at
        # L - shift; a threshold knob) and +scale+ (the curve's gain change
        # times this; a ratio knob for a curve built at another ratio).
        # Numbers 0 and 1 give the curve's own gains exactly.  With
        # +makeup: :auto+ and a node shift or scale, the makeup follows
        # them.
        #
        # +auto_makeup+ (nil, or a detector level in dB) gives back the
        # whole gain change at that reference level (see
        # DynamicsMethods::AUTO_MAKEUP_REFERENCE), so a steady signal at
        # it keeps its level as the curve moves; +makeup+ (dB) is then
        # added on top.  It follows node shifts and scales too.
        def initialize(inputs, transfer:, down:, up:, hold: 0, hold_up: true, detector: :peak, rms: 0.01,
                       link: true, sidechain: nil, lookahead: 0, makeup: 0, min_gain: -Float::INFINITY,
                       max_gain: Float::INFINITY, boost: nil, mix: 1, shift: 0, scale: 1, auto_makeup: nil, description: nil)
          inputs = Array(inputs).flat_map { |n| GraphNode.dynamics_channels(n, 'Dynamics inputs') }
          raise ArgumentError, 'A dynamics node needs at least one channel' if inputs.empty?
          raise ArgumentError, "Detector must be one of #{DETECTORS.map(&:inspect).join(', ')} (got #{detector.inspect})" unless DETECTORS.include?(detector)
          raise ArgumentError, "Transfer must be a Dynamics::Transfer (got #{transfer.class})" unless transfer.is_a?(Transfer)

          @inputs = inputs.map(&:get_sampler)
          @sample_rate = @inputs[0].sample_rate.to_f
          @transfer = transfer
          @detector = detector
          @link = !!link
          @hold_up = !!hold_up
          @min_gain = DynamicsMethods.db_param(min_gain).to_f
          @max_gain = DynamicsMethods.db_param(max_gain).to_f
          raise ArgumentError, 'min_gain must not be above max_gain' if @min_gain > @max_gain

          # A Symbol names a bus or track to read (see BusTap)
          @sidechain_inputs = nil
          sidechain = BusTap.from(sidechain) if sidechain.is_a?(Symbol)
          if sidechain
            sc = Array(sidechain).flat_map { |n| GraphNode.dynamics_channels(n, 'Sidechains') }
            raise ArgumentError, 'Sidechain needs at least one channel' if sc.empty?
            if !@link && sc.length != 1 && sc.length != @inputs.length
              raise ArgumentError, "An unlinked sidechain needs 1 or #{@inputs.length} channels (got #{sc.length})"
            end
            @sidechain_inputs = sc.map(&:get_sampler)
          end

          @times = {
            rms: Length::Source.new(rms),
            down: Length::Source.new(down),
            up: Length::Source.new(up),
            boost: Length::Source.new(boost.nil? ? down : boost),
            hold: Length::Source.new(hold),
          }

          la = Length.samples(lookahead, sample_rate: @sample_rate)
          raise ArgumentError, "Lookahead must be a fixed length (got #{lookahead.inspect})" unless la.is_a?(Numeric)
          @lookahead_length = lookahead
          @lookahead = Length.snap(la).round
          raise ArgumentError, "Lookahead must not be negative (got #{lookahead.inspect})" if @lookahead < 0

          @mix = control(mix, 'Mix')
          raise ArgumentError, "Mix must be a number from 0 to 1 or a node (got #{mix.inspect})" if @mix.is_a?(Float) && !(0..1).cover?(@mix)
          @shift = control(shift, 'Shift')
          @scale = control(scale, 'Scale')
          @controls = { shift: @shift, scale: @scale, mix: @mix }
          init_makeup(makeup, auto_makeup)
          @held = {} # (live controls' last values, held if a node ends)
          @detectors = @link ? 1 : @inputs.length
          @description = description || @transfer.to_s
          @sampled = Array.new(@inputs.length, false)
          @frame = nil
          @ended = false
          @flushing = false
          @flushed = 0
          @turns = 0
          @plan_curve = nil # (set later; see GraphNode::IvarPreset)
          @params = nil
          @times_list = nil # (reused by #process)
          @frame_data = Array.new(@inputs.length) # (reused by #next_frame; dropouts-2)
          @buffer_sets = nil # (Framed.next_buffers; set here, since Channels
          @buffer_index = nil # subclasses get no IvarPreset)

          # Set by the plan layer (see MB::Sound::Plan::MultiDescribable),
          # nil here so instances keep one object shape
          @plan_bypass = nil
          @plan_installations = nil
          @plan_member = nil
          @plan_region = nil
          @plan_observed = nil
          @plan_kept = nil
          @plan_restart = nil
          @plan_excluded = nil
          reset_state

          super(@inputs.each_with_index.map { |input, idx| Output.new(owner: self, index: idx, input: input) })
        end

        # The audio delay in samples (the lookahead).
        def latency
          @lookahead
        end

        # Sets the sample rate of every input (the lookahead stays the same
        # number of samples).
        def sample_rate=(rate)
          @inputs.each { |i| i.sample_rate = rate }
          @sidechain_inputs&.each { |i| i.sample_rate = rate }
          # (the times' and controls' nodes too: a knob or an LFO there
          # counts the frames it gives)
          time_sources.each_value { |s| s.sample_rate = rate if s.respond_to?(:sample_rate=) && s.sample_rate != rate }
          @sample_rate = rate.to_f
        end
        alias at_rate sample_rate=

        # Clears the detector, gain, and lookahead delay.
        def reset_state
          # (each detector's three, the delay position, the makeup played last
          # and the turns it was at)
          @state = Numo::DFloat.zeros(@detectors * 3 + 3)
          @state[@detectors * 3 + 1] = Float::NAN
          @delay = @lookahead > 0 ? Numo::DFloat.zeros(@inputs.length * @lookahead) : nil
          self
        end

        # Graph nodes giving times and live controls, for graph traversal.
        def time_sources
          @times.select { |_, s| s.node? }.transform_values(&:node).merge(@controls.select { |_, c| c.respond_to?(:sample) })
        end

        def to_s
          "#{self.class.name.rpartition('::').last} #{@description}"
        end

        # Plan layer: the reason output +output+ can't be a plan op, or nil
        # (see Output#plan_unsupported_reason).
        def plan_unsupported_output(output)
          return "an output of a #{channel_count}-channel #{self.class.name.rpartition('::').last} (computed in its region)" if channel_count != 1
          return 'flushing its delayed tail after its input ended' if @flushing || @ended

          nil
        end

        # Plan layer for several channels (fuse-more-1; see
        # Plan::MultiDescribable): a multichannel compander runs every
        # channel in one Plan::Op::Dynamics (one kernel call, as unplanned:
        # linked channels share one detector), in a region of its own with
        # the nodes only it reads; its Output nodes stay outside, read by
        # other regions as boundary inputs.  One channel is planned through
        # its Output (#plan_describe_output).
        include Plan::MultiDescribable

        # The inputs, sidechains, and time nodes (for the region finder).
        def plan_sources
          s = {}
          @inputs.each_with_index { |n, i| s[:"input_#{i + 1}"] = n }
          @sidechain_inputs&.each_with_index { |n, i| s[:"sidechain_#{i + 1}"] = n }
          s.merge(time_sources)
        end

        def plan_inputs
          plan_sources.values
        end

        # Sidechains are always boundary inputs (as for one channel).
        def plan_boundary_inputs
          @sidechain_inputs || []
        end

        def plan_unsupported_reason
          return 'one channel (planned through its output)' if channel_count == 1
          return 'flushing its delayed tail after its input ended' if @flushing || @ended

          nil
        end

        # One Value per channel (see #plan_describe_output).
        def plan_describe(p)
          channels = @inputs.map { |i| p[i] }
          sides = if @sidechain_inputs
            sc = @sidechain_inputs.map { |s| p.boundary(s, optional: true) }
            !@link && sc.length == 1 ? sc * channels.length : sc
          else
            channels
          end
          times = plan_signals(p)
          plan_params
          plan_curve
          p.dynamics_channels(self, channels, sides, times)
        end

        # Short sidechain and time inputs are padded (see #fit), and
        # channels that end play on as silence until every channel ended
        # (see Framed#next_frame), so blocks with a short input run unfused.
        def plan_pads_inputs?
          true
        end

        # As for one channel (see Output#plan_input_ended).
        def plan_input_ended(_source)
          @plan_region&.installation&.exclude(self, 'a sidechain or time input ended')
          :replay
        end

        # A channel that ends plays on as silence while the others play,
        # and a lookahead flushes its delayed samples after the inputs end:
        # the block where an input ends runs unfused, and the node stays
        # unfused afterwards (see Plan::Region#prepare).
        def plan_tail?
          true
        end

        # One frame of every channel (an Array of buffers, or nil once the
        # node ended): from the plan region rooted here while it plans,
        # else (unplanned, or the region running unfused) from the node's
        # own code.
        def plan_frame(count)
          unless @plan_bypass
            return Plan.take_kept(self, count) { |n| plan_frame(n) } if !@plan_region && @plan_kept&.left?

            region = @plan_region
            return region.sample_outputs(count) if region && !region.unfused
          end

          f = next_frame(count)
          f == :ended ? nil : f
        end

        private

        def frame_for(count)
          plan_frame(count) || :ended
        end

        public

        # Plan layer: one Plan::Op::Dynamics for +output+ (one channel): its
        # input, the detector signals (the input, or the sidechain channels
        # as optional boundary inputs), and the five times in samples.
        def plan_describe_output(p, output)
          x = p[output.sources[:input]]
          sides = @sidechain_inputs ? @sidechain_inputs.map { |s| p.boundary(s, optional: true) } : [x]
          times = plan_signals(p)
          plan_params
          plan_curve
          p.dynamics(self, x, sides, times)
        end

        # The kernel's signals for the plan layer: the five times in samples
        # and the three live controls (Values for nodes, numbers).
        def plan_signals(p)
          times = @times.values.map { |src|
            if src.node?
              v = p.optional(src.node)
              src.unit == :seconds ? p.seconds_to_samples(v, @sample_rate) : v
            else
              src.constant_samples(@sample_rate)
            end
          }
          times + @controls.values.map { |c| c.respond_to?(:sample) ? p.optional(c) : c }
        end

        # The transfer curve's segments as the kernel reads them (for the
        # plan executor, which reads @plan_curve).
        def plan_curve
          @plan_curve ||= @transfer.table
        end

        # #params, kept (the kernel and the plan executor read @params).
        def plan_params
          @params ||= kernel_params
        end

        # The detector state, lookahead delay, and flush position (check
        # mode).
        def plan_snapshot
          [@state.to_a, @delay&.to_a, @flushing, @flushed, @ended]
        end

        # For Session::Carry: true if compander +old+ has as many detectors, and
        # looks as far ahead over as many channels.
        def carry_fits?(old)
          old.class == self.class && %i[@state @delay].all? { |iv| old.instance_variable_get(iv)&.shape == instance_variable_get(iv)&.shape }
        end

        def plan_restore(snapshot)
          state, delay, @flushing, @flushed, @ended = snapshot
          @state[true] = state
          @delay[true] = delay if delay
        end

        # The makeup settings (see #initialize): the fixed makeup in dB,
        # and the automatic one's share of the gain change given back (0
        # off, 0.5 for :auto, 1 for +auto_makeup+), its reference level,
        # and the trim added to it.
        def init_makeup(makeup, auto_makeup)
          if auto_makeup
            raise ArgumentError, 'makeup: :auto and auto_makeup: are two automatic makeups: give one (auto_makeup: with makeup: in dB adds that on top)' if makeup == :auto
            unless auto_makeup.is_a?(Numeric) && auto_makeup.real? && auto_makeup.finite?
              raise ArgumentError, "auto_makeup must be a reference level in dB (got #{auto_makeup.inspect})"
            end
            @auto_share = 1.0
            @auto_reference = auto_makeup.to_f
            @auto_trim = DynamicsMethods.db_param(makeup).to_f
          elsif makeup == :auto
            @auto_share = 0.5
            @auto_reference = 0.0
            @auto_trim = 0.0
          else
            @auto_share = 0.0
            @auto_reference = 0.0
            @auto_trim = 0.0
          end

          if @auto_share != 0
            shift = @shift.is_a?(Numeric) ? @shift : 0.0
            scale = @scale.is_a?(Numeric) ? @scale : 1.0
            x0 = @auto_reference - shift
            g0 = ((@transfer.gain(x0)) * scale).clamp(@min_gain, @max_gain)
            @makeup = @auto_trim - @auto_share * g0
          else
            @makeup = DynamicsMethods.db_param(makeup).to_f
          end
          raise ArgumentError, "Makeup must be dB or :auto (got #{makeup.inspect})" unless @makeup.finite?

          @auto_makeup = @auto_share != 0 && [@shift, @scale].any? { |c| c.respond_to?(:sample) }
        end
        private :init_makeup

        # Another curve, makeup, gain limits, or detector from the next block
        # on (the compander builders' live settings: DynamicsSettings), its
        # gain going on from where it is.  In plans too, which read the node's
        # curve and parameters every block.
        def turn(transfer:, makeup: 0, auto_makeup: nil, min_gain: -Float::INFINITY, max_gain: Float::INFINITY, detector: @detector, description: nil, **)
          lo = DynamicsMethods.db_param(min_gain).to_f
          hi = DynamicsMethods.db_param(max_gain).to_f
          raise ArgumentError, 'min_gain must not be above max_gain' if lo > hi
          @transfer = transfer
          @min_gain = lo
          @max_gain = hi
          @detector = detector
          @description = description || transfer.to_s
          init_makeup(makeup, auto_makeup)
          @plan_curve = transfer.table
          @turns += 1 # (the next block ramps to the new makeup)
          @params = kernel_params
        end

        # See Output#slept.
        def forget_played
          @state[@detectors * 3 + 1] = Float::NAN
        end

        # Settings as the kernel reads them.
        def kernel_params
          Numo::DFloat[
            @detector == :rms ? 1 : 0, @min_gain, @max_gain, @makeup,
            @hold_up ? 1 : 0, @link ? 1 : 0, @lookahead, @auto_makeup ? @auto_share : 0,
            @auto_reference, @auto_trim, @turns
          ]
        end

        private

        def process(outs, data, n)
          sides = if @sidechain_inputs
            sc = @flushing ? [] : @sidechain_inputs.map { |s| fit(s.sample(n), n) }
            sc = [nil] if sc.empty?
            !@link && sc.length == 1 ? sc * @inputs.length : sc
          else
            data
          end

          times = (@times_list ||= [])
          times.clear
          @times.each_value { |s| times << time_signal(s, n) }
          @controls.each_value { |c| times << (c.respond_to?(:sample) ? held_control(c, hold_control(c, n), n) : c) }
          @params ||= kernel_params
          Kernels.compand(outs, data, sides, @transfer.table, @params, times, @state, @delay)
        end

        # Control +data+ read from +c+, or the number +c+ held for the whole
        # buffer (see #process).
        def held_control(c, data, n)
          return data unless data.is_a?(Numo::NArray) && data.length >= n

          Held.exact_value(c) || data
        end

        # +n+ samples of live control +c+ (a sampler) for the kernel: an
        # ended or short node holds its last value.
        def hold_control(c, n)
          v = c.sample(n)
          held = @held[c.object_id]
          return held || 0.0 if v.nil? || v.empty?
          v = v[0...n] if v.length > n
          if v.length < n
            full = v.class.new(n).fill(v[-1])
            full[0...v.length] = v
            v = full
          end
          @held[c.object_id] = v[-1]
          v
        end

        # A live control: a number (Float) or a node's sampler branch.
        def control(value, name)
          if value.respond_to?(:sample)
            value.get_sampler
          elsif value.is_a?(Numeric) && value.real?
            value.to_f
          else
            raise ArgumentError, "#{name} must be a number or a graph node (got #{value.inspect})"
          end
        end

        public

        # The exact Ruby mirror of FastDynamics.compand (same arguments).
        def self.process_ruby(outs, ins, sides, curve, params, times, state, delay)
          n = outs[0].length
          nch = outs.length
          rms = params[0] != 0
          min_gain = params[1]
          max_gain = params[2]
          makeup = params[3]
          hold_up = params[4] != 0
          link = params[5] != 0
          la = params[6].to_i
          auto_share = params[7]
          auto_makeup = auto_share != 0
          auto_ref = params[8]
          auto_trim = params[9]
          ndet = link ? 1 : nch
          nside = sides.length

          table = curve.to_a
          segments = table.each_slice(5).to_a
          x_in = ins.map { |v| signal_values(v, n) }
          s_in = sides.map { |v| signal_values(v, n) }
          t_in = times.map { |v| signal_values(v, n) }

          Finite.state!(state)
          pos = state[ndet * 3].to_i
          pos = 0 if la > 0 && (pos < 0 || pos >= la)

          last_t = [nil, nil, nil, nil, nil]
          coef = [0.0, 0.0, 0.0, 0.0, 0.0]
          last_gdb = nil
          last_mix = nil
          last_glin = 1.0
          last_shift = nil
          last_scale = nil
          played = ndet * 3 + 1 # (the makeup, then the turns)
          ramp = 0.0
          gain = Array.new(ndet, 1.0)
          at = ->(sig, i) { sig.is_a?(Array) ? sig[i] : sig }

          n.times do |i|
            4.times do |t|
              v = at.(t_in[t], i)
              if v != last_t[t]
                last_t[t] = v
                coef[t] = v > 0 ? Math.exp(-1.0 / v) : 0.0
              end
            end
            hold = at.(t_in[4], i)
            shift = at.(t_in[5], i)
            scale = at.(t_in[6], i)
            mix = at.(t_in[7], i)
            mix = !(mix >= 0.0) ? 0.0 : (mix > 1.0 ? 1.0 : mix)
            if auto_makeup && (shift != last_shift || scale != last_scale)
              x0 = auto_ref - shift
              g0 = (Transfer.evaluate(segments, x0) - x0) * scale
              g0 = min_gain if g0 < min_gain
              g0 = max_gain if g0 > max_gain
              makeup = auto_trim - auto_share * g0
            end
            last_shift = shift
            last_scale = scale
            if i == 0 && state[played + 1] != params[10]
              state[played + 1] = params[10]
              ramp = state[played].nan? ? 0.0 : state[played] - makeup
            end

            ndet.times do |d|
              base = d * 3
              m = 0.0
              (link ? (0...nside) : (d..d)).each do |c|
                v = at.(s_in[c], i)
                v = rms ? v * v : v.abs
                m = v if v > m
              end

              if rms
                state[base] = state[base] * coef[0] + (1.0 - coef[0]) * m
                level = state[base] > FLOOR_SQ ? 10.0 * Math.log10(state[base]) : FLOOR_DB
              else
                level = m > FLOOR_LIN ? 20.0 * Math.log10(m) : FLOOR_DB
              end

              x = level - shift
              g = (Transfer.evaluate(segments, x) - x) * scale
              g = min_gain if g < min_gain
              g = max_gain if g > max_gain

              gs = state[base + 1]
              held = hold_up ? g > gs : g < gs
              if held && state[base + 2] > 0
                state[base + 2] -= 1.0
              else
                if g < gs && gs > 0
                  gs = g + (gs - g) * coef[3]
                elsif g != gs
                  gs = g + (gs - g) * (g < gs ? coef[1] : coef[2])
                end
                state[base + 2] = hold unless held
              end
              gs = g if (gs - g).abs < SNAP
              state[base + 1] = gs

              gdb = gs + makeup
              gdb += ramp * ((n - 1 - i).to_f / n) if ramp != 0
              if gdb != last_gdb || mix != last_mix
                last_gdb = gdb
                last_mix = mix
                last_glin = mix * 10.0 ** (gdb / 20.0) + (1.0 - mix)
              end
              gain[d] = last_glin
            end

            nch.times do |c|
              x = at.(x_in[c], i)
              if la > 0
                idx = c * la + pos
                y = delay[idx]
                delay[idx] = x
                x = y
              end
              outs[c][i] = x * gain[link ? 0 : c]
            end
            pos = pos + 1 == la ? 0 : pos + 1 if la > 0
          end

          state[ndet * 3] = pos.to_f
          state[played] = makeup if n > 0
          outs
        end

        # A signal input as the kernels read it: a Float, or an Array of
        # float32 values (real parts of complex inputs).
        def self.signal_values(value, n)
          case value
          when nil then 0.0
          when Numeric then value.to_f
          when Numo::NArray
            raise ArgumentError, 'array length does not match sample buffer length' unless value.length == n
            v = value.is_a?(Numo::SComplex) || value.is_a?(Numo::DComplex) ? value.real : value
            Numo::SFloat.cast(v).to_a
          else
            raise ArgumentError, "Expected a number or NArray (got #{value.class})"
          end
        end
      end

      # The channels of +node+ (a node or bundle) for dynamics nodes,
      # raising for anything else.
      def self.dynamics_channels(node, what)
        unless node.is_a?(GraphNode) || node.is_a?(MultiOutput)
          raise ArgumentError, "#{what} must be graph nodes or bundles (got #{node.class})"
        end
        node.outputs
      end

      Kernels.register :compand, c: FastDynamics.method(:compand), ruby: Dynamics.method(:process_ruby)
    end
  end
end

require_relative 'dynamics/transfer'
require_relative 'dynamics/limiter'
require_relative 'dynamics/crossover'
require_relative 'dynamics/transient_shaper'
require_relative 'dynamics/envelope_follower'
