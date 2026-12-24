module MB
  module Sound
    module GraphNode
      # A feedback loop (GraphNode#feedback, alias #fb; #delay with a block):
      # the graph built by a block from the loop variable (+fb+ in the
      # examples) and the input (+input+) is the loop's body, and +fb+ is the
      # loop's own output, so the body
      # can feed its output back into itself through any of the nodes that
      # have loop ops: arithmetic (Mixer, Multiplier, Constant, / and **),
      # shapers (softclip, clip, abs, quantize, antialiased or not), delays
      # (`fb.delay(t)`, any interpolation; constant, moving, or tempo-synced
      # times), SVF filters (`filter(:lowpass, cutoff:, quality:)`, any
      # type; cutoff, quality, and gain may move), biquads, lp4/diode
      # ladders, and frequency shifters (`freq_shift(hz)`, each repeat
      # shifted once more).  Nodes that don't depend
      # on +fb+ (the input, LFOs, envelopes, MIDI controls, delay times,
      # cutoffs) can be anything: the graph computes them a block at a time
      # and the loop reads them per sample.
      #
      # The body runs one sample at a time in C (MB::Sound::FastLoop; exact
      # Ruby mirror with MB::Sound.kernels = :ruby, or MB_SOUND_KERNELS=
      # fast_loop=ruby; see MB::Sound::Kernels), so the
      # output is the same whatever the block size (the point of per-sample
      # loops) and short loops (Karplus-Strong strings, flangers, filters
      # built from nodes) work.  See Plan::Loop for the details.
      #
      # == What the loop variable is
      #
      # When every path from +fb+ to the output goes through a delay, +fb+
      # is the current output, and the delays give the loop its length:
      # `sig.feedback { |fb, input| input + fb.delay(t) * 0.5 }` is a comb
      # filter whose echoes are exactly +t+ apart.  Otherwise (a path without
      # a delay) +fb+ is the output one sample earlier:
      # `sig.feedback { |fb, input| input + (fb - input) * 0.99 }` is a
      # one-pole lowpass.
      #
      # == Latency compensation (on by default)
      #
      # The longest delay on the loop reads earlier by the latency of the
      # rest of the loop (the one-sample history, an antialiased shaper's
      # half sample, a lowpass SVF's group delay, other delays), so the
      # loop's period is exactly that delay's time:
      # `exc.feedback { |fb, input| input + (fb.delay(t) ...).softclip }`
      # repeats every +t+.  #latency gives the compensation of the last
      # block; `compensate: false` turns it off.
      #
      # By default (`compensate: true` or `:pitch`, user decision
      # 2026-10-09) the latency is the rest of the loop's phase delay at
      # the loop's fundamental 1 / t, so a string with a loop lowpass plays
      # exactly at 1 / t (its higher partials keep the filter's
      # dispersion); it's evaluated every 16 samples of the stream and
      # ramps between those points while anything moves (Plan::Loop's
      # Program#pitch_latency).  `compensate: :dc` uses the group delay at
      # DC instead (exact for echo centers of mass, a few cents flat for
      # strings with a lowpass near the pitch; per sample when inputs move).
      # `compensate: :echo` (#delay's insert loops; omnibus16) is :pitch
      # with highpasses and bandpasses counted as wires: at an echo's 1 / t,
      # a few Hz, their phase leads by up to 180 degrees, which put repeats
      # up to half an echo off; their echoes land as with :dc (within about
      # 15 samples a pass, measured over low cuts, bands, and bandpasses),
      # while a short comb through a lowpass stays tuned as with :pitch (a
      # comb through a DC blocker detunes: tune those with :pitch).
      #
      # == Sustain (on by default)
      #
      # A lowpass in a string's loop takes loop gain from its fundamental
      # every period (at 2x the pitch, 0.26 dB: T60 0.47 s instead of 4.7 s
      # at 440 Hz).  With `sustain: true` (or :pitch; user's request
      # 2026-10-09, the default chosen by playability) a loop with SVF
      # filters gets a hidden shelf on its pitch delay's input that makes
      # the loop's gain at the pitch (1 / the delay's time) what it would be
      # without the filters, so the ring time follows the loop's gains while
      # the filters change the tone (T60 within 2% from 8x the pitch down
      # to 2x, 5% at 1x, at 110-1760 Hz).  It is a high shelf (DC keeps its
      # loop gain: a flat boost would make the loop's DC mode grow), capped
      # at a boost of 2 (+6 dB; below about 0.6x the pitch the ring shortens
      # again), and only boosts for gentle lowpasses (every SVF a lowpass
      # with a quality up to 1 / sqrt(2), paths that join filtered alike):
      # other filters can have more gain at the harmonics than at the
      # pitch.  Where the filters have gain above 1 at the pitch (a
      # resonant lowpass there) it cuts flat instead.  Loops without SVFs
      # and `sustain: false` are unchanged; #delay echo loops have none
      # (their pitch would be 1 / the echo time).  It follows moving
      # cutoffs and delay times with Plan::Loop's pitch tracking (every 16
      # samples, ramped; the same at any block size; held while nothing
      # moves); #sustain_ratio gives the shelf's gain at the pitch.  Cost:
      # one more SVF and multiply-add per sample (constant parameters, KS
      # at 440 Hz: 0.62% of realtime instead of 0.52 at 512-sample blocks),
      # about twice the pitch tracking's Ruby while parameters move (cutoff
      # LFO: 7.0% instead of 3.8%).  Not in the fallback.
      #
      # Delays shorter than the sinc kernel's reach (about 13 samples) can't
      # read the samples newer than the read position (they aren't computed
      # yet), so inside loops sinc reads blend into cubic reads from about
      # 13 down to 9 samples (constant whole-sample delays always read the
      # sample directly).
      #
      # == Fallback
      #
      # A body with a node that has no loop op on the loop (an oscillator
      # modulated by +fb+, a four-pole filter, a reverb, a Ruby proc) can't
      # run per sample.  That's an error in scripts and specs; in live mode
      # (MB::Sound.live_error) it warns and runs the body as a graph in
      # small blocks instead: +fb+ is the output one block earlier and the
      # longest delay reads that much earlier (op latencies are not
      # compensated).  Short delays then cost a lot of CPU (a block of 1 for
      # loops without a delay).
      #
      # Examples (bin/sound.rb):
      #     # Comb filter / echo with exact 3/16 note repeats
      #     play file_input('sounds/drums.flac').feedback { |fb, input| input + fb.delay(3.n16) * 0.5 }
      #     # Karplus-Strong pluck (see bin/synths/pluck.rb): one period of noise
      #     # into the delay line, the string is the loop's output (and_then
      #     # keeps the input going, or the loop ends with it)
      #     exc = (noise.at(0.5) * adsr(0, 0, 1, 0, hold: 220.hz.period)).and_then(0.constant)
      #     play exc.feedback { |fb, input| d = (fb + input).delay(220.hz.period, smooth: false); (d + d.delay(1.samples)) * 0.498 }
      #     # Tape echo with saturation and tone in the loop
      #     play input.delay(0.3, feedback: 0.7) { |fb| fb.filter(:lowpass, cutoff: 3000).softclip(0.5, 1) }
      class FeedbackLoop
        include GraphNode
        include GraphNode::SampleRateHelper
        # (it may sleep once its delays hold only silence: #sleep_ready?; its
        # delay lines are its delay nodes', which Session::Carry adopts on
        # their own, and the loop adopts its history, pitch tracking, and
        # ring-out: #carry_adopt)
        node_traits memory: :long, idle_check: :sleep_ready?, carry: :adopt

        # The loop variable (+fb+ in the examples): the loop's output (see the
        # class description).  Its #sample is only used by the fallback.
        class Variable
          include GraphNode
          # (what it holds is the loop's: carried by FeedbackLoop#carry_adopt)
          node_traits memory: :short, carry: :none

          def initialize(loop)
            @loop = loop
            @data = nil
            @node_type_name = 'Feedback (y)'
          end

          # For the fallback: the buffer the next read returns.
          attr_writer :data

          def sample(count)
            raise "#{self} is computed by its feedback loop (#{@loop}), not sampled on its own" unless @data

            d = @data
            d.length == count ? d : d[0...count]
          end

          def sources
            {}
          end

          # The loop it reads, as a feedback edge (drawings route it under
          # the boxes; #port_info lists it with role :feedback).
          def feedback_sources
            @feedback_sources ||= { loop: @loop }.freeze
          end

          def sample_rate
            @loop.sample_rate
          end

          def sample_rate=(rate)
            self
          end
          alias at_rate sample_rate=
        end

        # The loop variable node.
        attr_reader :variable

        # The node computed by the block (the body's output).
        attr_reader :body

        # The compiled Plan::Loop::Program (nil while running the fallback).
        attr_reader :program

        # Why the loop runs as a block graph (nil when it runs per sample).
        attr_reader :fallback_reason

        # The loop's latency compensation in samples for the last block (a
        # Float, the mean for a block where it moved), or nil before the
        # first block, without a delay to compensate, or in the fallback.
        attr_reader :latency

        # True if the delay on the loop absorbs the loop's latency (see the
        # class description).
        attr_reader :compensate

        # :pitch if the loop's gain at the pitch is normalized for its
        # filters, false if not (see the class description).
        attr_reader :sustain

        # The sustain shelf's gain at the pitch for the last block (1.0
        # without sustain, before the first block, or for a loop without
        # SVF filters): the factor that makes up for the filters' loss.
        def sustain_ratio
          @program&.sustain ? @program.sustain_ratio : 1.0
        end

        # Builds a loop on +input+ (a node or nil) by calling +block+ with
        # the loop variable (and +input+).  See GraphNode#feedback.
        def initialize(input = nil, compensate: true, sustain: true, sample_rate: nil, &block)
          raise ArgumentError, 'A feedback loop needs a block that builds its body from the loop variable' unless block

          @input = input
          @sample_rate = (sample_rate || input&.sample_rate || 48000).to_f
          @compensate = case compensate
                        when true, :pitch then :pitch
                        when :dc then :dc
                        when :echo then :echo
                        when false, nil then false
                        else raise ArgumentError, "compensate: must be true (:pitch), :echo, :dc, or false (got #{compensate.inspect})"
                        end
          @sustain = case sustain
                     when true, :pitch then :pitch
                     when false, nil then false
                     else raise ArgumentError, "sustain: must be true (:pitch) or false (got #{sustain.inspect})"
                     end
          @variable = Variable.new(self)
          @node_type_name = 'FeedbackLoop'

          body = block.arity == 1 || block.arity == -1 && !input ? block.call(@variable) : block.call(@variable, input)
          body = MB::Sound::GraphNode::Constant.new(body, sample_rate: @sample_rate) if body.is_a?(Numeric)
          unless body.respond_to?(:sample)
            raise ArgumentError, "The feedback block must return a graph node (got #{body.inspect})"
          end
          if body.respond_to?(:channel_count) && body.channel_count != 1
            raise ArgumentError, 'A feedback loop body must have one channel (call #feedback on each channel of a bundle)'
          end

          @body = body
          @body_handle = body.get_sampler
          @fallback = nil
          @latency = nil
          @on_loop = nil # (see #on_loop?)
          @settings_seen = nil # (Plan.settings_generation the program holds)
          @out = nil
          @out_views = {}
          # (reused every block; dropouts-2)
          @delay_casts = []
          @comp_buf = nil
          @sustain_bufs = {}
          @cutoff_buf = nil
          @range = [0.0, 0.0]
          # Complex inputs (see #run_complex): the imaginary part's loop
          # state, and which inputs gave complex buffers this block
          @imag_state = nil
          @complex_parts = nil
          @complex_seen = nil
          @complex_out = nil
          @mix = nil
          @mix_levels = nil
          # The ring-out after an input ends (see #sample_program)
          @ring = nil
          @ended_inputs = nil
          @ring_zeros = nil

          compile
        end

        # Reads the loop's numbers again as its nodes have them now: a track's
        # container gave them cells (Session::Container#adopt_keyed), which a
        # program compiled at the numbers wouldn't follow.  Before the loop
        # plays (it starts at rest).
        def cells_attached!
          compile unless @fallback
        end

        # True if +node+ is on the loop: its output comes around again, so a
        # level on it is loop gain.
        # (found from the graph: a loop that runs as a block graph has no
        # program)
        def on_loop?(node)
          @on_loop ||= {}.compare_by_identity
          return true if node.equal?(@variable)
          return @on_loop[node] if @on_loop.key?(node)

          @on_loop[node] = false
          @on_loop[node] = node.respond_to?(:sources) && node.sources.each_value.any? { |x| !x.is_a?(Numeric) && x.respond_to?(:sample) && on_loop?(Plan.origin(x)) }
        end

        # Turns latency compensation off after building, for loops with
        # nothing to compensate (#delay's plain feedback loops: a delay, a
        # gain, and a sum), saving the per-block pitch tracking.
        def skip_compensation!
          @compensate = false unless @program&.sustain
          self
        end

        # Makes the loop's node output +wet+ times the loop plus +dry+ times
        # its input (numbers), mixed in C after each block (FastArithmetic
        # .wet_dry, the kernel Filter::Delay mixes with) instead of through a
        # Multiplier, a Tee, and a Mixer: #delay's echo loops (smoothing-1;
        # at 128-sample blocks the nodes cost more than the loop).  Either may
        # be a node (a builder's live setting, BuilderSection), read once a
        # block as the number it holds, or as samples while it moves.  Returns
        # false (and changes nothing) for a loop that couldn't compile or
        # doesn't read its input.
        def output_mix(wet, dry)
          return false if @fallback || @input.nil?
          return true if wet.is_a?(Numeric) && dry.is_a?(Numeric) && wet == 1 && dry == 0

          i = @input_ops.index { |op| op.source.equal?(@input) }
          return false unless i

          @mix = [wet, dry].map { |v| v.respond_to?(:sample) ? v.get_sampler : v.to_f } << i
          @mix_levels = [@mix[0], @mix[1]]
          true
        end

        # [wet, dry] of #output_mix, or nil: what the loop's node puts out is
        # the loop's own output times wet plus its input times dry.
        def output_mix_gains = @mix&.first(2)

        # Returns +count+ samples of the loop's output (a reused buffer), or
        # nil once an input (or a delay time) ends.
        def sample(count)
          return @fallback.sample(count) if @fallback

          sample_program(count)
        end

        def sources
          src = {}
          src[:input] = @input if @input.respond_to?(:sample)
          src[:body] = @body
          src[:wet] = @mix[0] if @mix && !@mix[0].is_a?(Numeric)
          src[:dry] = @mix[1] if @mix && !@mix[1].is_a?(Numeric)
          src
        end

        # NodeTraits' idle check: true when every delay of the loop holds
        # only silence (below -90 dB) within its longest delay
        # (Filter::Delay#sleep_ready?), so what the loop feeds back has died
        # away; a loop holding a sound (a looper, feedback near 1) never is.
        # A loop running as a block graph (live fallback) keeps sleepers
        # awake.
        def sleep_ready?
          return false if @fallback
          return true if @program.nil?

          @program.rings.all? { |g| g.delay.sleep_ready? }
        end

        # Session::Carry's adoption (NodeTraits' +carry+ :adopt): true if
        # loop +old+ runs a program of the same shape (the same ops and
        # delays; neither running as a block graph).
        def carry_fits?(old)
          return false unless old.class == self.class && @program && !@fallback
          op = old.instance_variable_get(:@program)
          return false unless op && !old.instance_variable_get(:@fallback)

          op.rings.length == @program.rings.length && op.ops.map(&:class) == @program.ops.map(&:class) &&
            op.histories.length == @program.histories.length && op.sustain.nil? == @program.sustain.nil?
        end

        # Takes over loop +old+'s one-sample history, pitch tracking,
        # sustain shelf, and ring-out (its delay lines move with its delay
        # nodes, adopted as their own pairs, and its filters' states with
        # their filter nodes).  On the swap frame; O(1).
        def carry_adopt(old)
          op = old.instance_variable_get(:@program)
          @program.histories.zip(op.histories).each { |a, b| NodeTraits.swap_contents(a.state, b.state) }
          # (the shelf's lowpass is the loop's own, not a node a carry pairs:
          # without its state the rebuilt loop's ring took a fresh shelf, a
          # -85 dB difference one period after the swap in nylon_pluck,
          # fix-batch36-1114)
          if (mine = @program.sustain) && (theirs = op.sustain)
            NodeTraits.swap_contents(mine[:filter].instance_variable_get(:@state), theirs[:filter].instance_variable_get(:@state))
          end
          @program.swap_carry_state(op)
          NodeTraits.swap_ivars(self, old, ADOPT_IVARS)
        end

        # The loop's own running state #carry_adopt swaps.
        ADOPT_IVARS = %i[@ring @ended_inputs @latency @imag_state @complex_seen].freeze

        # The inputs the plan layer may fuse upstream (Plan::Installation):
        # the loop's boundary inputs, not the body (which only runs here).
        def plan_sources
          return { body: @body_handle } if @fallback

          src = @input_ops.each_with_index.to_h { |op, i| [:"input_#{i}", op.handles[0]] }
          @program.rings.each_with_index do |g, i|
            t = g.delay.sources[:delay]
            src[:"delay_time_#{i}"] = t if t
          end
          src
        end

        def sample_rate=(rate)
          return self if rate.to_f == @sample_rate

          super
          @body.sample_rate = rate if @body.respond_to?(:sample_rate=)
          compile unless @fallback
          self
        end
        alias at_rate sample_rate=

        # A listing of the loop program (or why it runs as a block graph).
        def explain
          return "#{self}: runs as a block graph (#{@fallback_reason})" if @fallback

          @program.to_s
        end

        def to_s
          "#{node_type_name}#{@fallback ? ' (fallback)' : ''}"
        end

        # True if a param of the loop reads +node+ as the exact number it holds:
        # a knob's reader, or a builder's live setting or what it works out
        # from one.
        def self.exact?(node) = node.is_a?(Knob::Reader) || node.is_a?(FromHeld) || node.is_a?(BuilderSection::Setting)

        # What runs inside a feedback loop, for messages.
        LOOP_OPS = 'delays, arithmetic, shapers, SVF and biquad filters, frequency shifters, and lp4/diode ladders run inside loops'

        # The message for a loop that can't run one sample at a time
        # because of +e+ (a Plan::Unsupported): names the DSL method and
        # what to use instead where there is a known alternative (ux-fix-1
        # item 19: `fb.lp4(2000)` said "no loop lowering for
        # MB::Sound::Plan::Op::FourPole").  Returns [message, whether to
        # prefix the node's label].
        def self.unsupported_message(e)
          node = e.node
          live = 'in live mode it runs as a block graph instead (slower; op latencies aren\'t compensated)'
          ["this feedback loop can't run one sample at a time (#{e.message.sub(/\A#{Regexp.escape(Plan.node_label(node))}: /, '')}; #{LOOP_OPS}); #{live}", true]
        end

        private

        # Finds the loop's nodes, describes them as a Plan::Loop::Program,
        # and picks the compensated delay.  On an unsupported node, raises in
        # scripts and specs, or warns and builds the fallback in live mode
        # (MB::Sound.live_error).
        def compile
          @program = Compiler.new(self, @variable, @body, compensate: @compensate, sustain: @sustain).program
          @sustain_ops = @program.params.grep(Plan::Loop::Op::SustainParam)
          @input_ops = @program.inputs
          @param_ops = @program.params
          @inputs = Array.new(@input_ops.length)
          @params = Array.new(@param_ops.length)
          @values = {}.compare_by_identity
          @bound_op = @input && (@input_ops + @param_ops).find { |op| op.respond_to?(:source) && op.source.equal?(@input) || op.respond_to?(:constant) && op.constant.equal?(@input) }
          @delays = Array.new(@program.rings.length)
          @settings_seen = Plan.settings_generation

        rescue Plan::Unsupported => e
          message, label = FeedbackLoop.unsupported_message(e)
          MB::Sound.live_error(Plan::Unsupported.new(e.node, message, label: label))

          @fallback_reason = e.message
          @program = nil
          @fallback = Fallback.new(self, @variable, @body_handle, compensate: @compensate, input: @input)
        end

        # The loop's work for a block (see the class description).
        def sample_program(count)
          n = count

          return nil if @ring&.done?

          ringing = !@ring.nil?

          # Boundary inputs (every handle, keeping their Tees in step); an
          # input that has ended reads as silence while the loop rings out
          ring_start = nil
          @input_ops.each_with_index do |op, i|
            if @ended_inputs&.[](i)
              buf = (@ring_zeros ||= {})[count] ||= Numo::SFloat.zeros(count)
              @inputs[i] = buf
              @values[op.dst] = buf
              next
            end

            hs = op.handles
            buf = hs[0].sample(count)
            j = 1
            while j < hs.length
              hs[j].sample(count)
              j += 1
            end
            if buf.nil? || buf.length < count
              (@ended_inputs ||= [])[i] = true
              @ring ||= MB::Sound::QuietRun.new(0) # (the ring-out form: QuietRun#advance)
              len = buf ? buf.length : 0
              ring_start = len if ring_start.nil? || len < ring_start
              padded = (buf ? buf.class : Numo::SFloat).zeros(count)
              padded[0...len] = buf if len > 0
              buf = padded
            end

            unless buf.is_a?(Numo::SFloat)
              if buf.is_a?(Numo::SComplex) || buf.is_a?(Numo::DComplex)
                # The real part now, the imaginary part in #run_complex
                (@complex_parts ||= [])[i] = Numo::SFloat.cast(buf.imag)
                (@complex_seen ||= [])[i] = true
                buf = buf.real
              end
              buf = Numo::SFloat.cast(buf)
            end
            buf = buf.dup unless buf.contiguous?
            n = buf.length if buf.length < n
            @inputs[i] = buf
            @values[op.dst] = buf
          end

          # An input that was complex before and isn't now (or has ended)
          # gives an imaginary part of 0
          @complex_seen&.each_with_index do |seen, i|
            next unless seen && @complex_parts[i].nil?

            @complex_parts[i] = (@ring_zeros ||= {})[count] ||= Numo::SFloat.zeros(count)
          end

          unless @settings_seen == Plan.settings_generation
            @settings_seen = Plan.settings_generation
            @program.refresh_settings
          end

          @param_ops.each_with_index do |op, i|
            next if op.is_a?(Plan::Loop::Op::SustainParam) # (set below)

            v = op.constant.plan_param(count)
            # (a steady value as the float a node's sample holds, as the
            # constant reads when it's a boundary input (shared through a
            # Tee) or a param's node: fix-batch-1106, a biquad allpass's
            # quality 1.2 and 1.2.constant differed by -50 dB, the loop's
            # pitch latency unwrapping to another period at the double)
            # (a knob's as its exact number, as one written in its place,
            # where a number isn't made a Constant)
            v = Kernels::Arithmetic.f32(v) unless v.is_a?(Numo::NArray) || (FeedbackLoop.exact?(op.constant) && !op.as_samples)
            @params[i] = v
            @values[op.dst] = v
          end

          if n < count
            @inputs.map! { |b| b.length > n ? b[0...n].dup : b }
            @params.map! { |v| v.is_a?(Numo::NArray) && v.length > n ? v[0...n].dup : v }
          end

          # Delay times (each delay node's own time handling), with room in
          # each delay line
          rings = @program.rings
          rings.each_with_index do |g, i|
            d = g.delays(n)
            return nil if d.nil?

            d = d[0...n] if d.is_a?(Numo::NArray) && d.length > n
            max = if d.is_a?(Numo::NArray)
                    MB::Sound::Kernels.min_max(d, @range) ? @range[1] : d.max.to_f
                  else
                    d.to_f
                  end
            max = 0.0 unless max.finite?
            g.line.prepare(n, max + 2, Numo::SFloat)
            g.last_delay = d.is_a?(Numo::NArray) ? delay_cast(i, d) : d.to_f
            @delays[i] = d
          end

          # The latency and the sustain shelf at the pitch
          track = pitch_track(n) if @compensate == :pitch || @compensate == :echo || @program.sustain
          set_sustain(track, n) if @program.sustain

          if (comp = @program.compensated)
            idx = rings.index { |g| g.equal?(comp) }
            if @compensate
              l = @compensate == :dc ? @program.latency(@values) : track[0]
              d = comp.last_delay
              @delays[idx] = d.is_a?(Numo::NArray) || l.is_a?(Numo::NArray) ? compensated(d, l) : d - l
              @latency = l.is_a?(Numo::NArray) ? l.mean : l
            end
          end

          @program.bound_input(@values[@bound_op.dst]) if @bound_op

          return nil if @mix && !read_mix(n)
          return run_complex(n, ringing ? 0 : (ring_start || 0)) if @complex_parts || @imag_state

          out = run(n)
          out = ring_out(out, ringing ? 0 : (ring_start || 0)) if @ring
          @mix ? mix_output(out, @inputs[@mix[2]]) : out
        end

        # Reads #output_mix's levels for a block of +n+ samples; nil once one
        # that is a node has ended.
        def read_mix(n)
          @mix_levels[0] = Held.read(@mix[0], n) or return nil
          @mix_levels[1] = Held.read(@mix[1], n)
        end

        # Applies #output_mix to +out+ (in place) with the input +data+.
        def mix_output(out, data)
          wet, dry = @mix_levels
          data = data[0...out.length] if data.length > out.length
          if wet.is_a?(Numeric) && dry.is_a?(Numeric)
            return out if MB::Sound::Kernels.wet_dry(out, out, wet, data, dry == 0 ? nil : dry)
          else
            # (levels that move: wet * out + dry * data in +out+)
            n = out.length
            wet = wet[0...n] if wet.is_a?(Numo::NArray) && wet.length > n
            dry = dry[0...n] if dry.is_a?(Numo::NArray) && dry.length > n
            if n > 0 && MB::Sound::Kernels.scale(out, wet)
              out.inplace + data * dry unless MB::Sound::Kernels.accumulate(out, 0, data, 0, n, dry, 0, nil, 0)
              return out.not_inplace!
            end
          end

          out[true] = out * wet + data * dry
          out
        end

        # A block with complex inputs (smoothing-1: `delay(t, feedback:)` on
        # a complex signal): the loop is real, so it runs twice, on the real
        # parts and then on the imaginary parts with a second loop state
        # (delay lines, histories, SVF states), and the output is their
        # complex sum.  Real inputs (gains, delay times, cutoffs) are read
        # as they are in both runs, so a real signal summed into a complex
        # loop would count in both parts.  That is the complex loop exactly
        # for loops of delays, real gains, sums, and filters (linear with
        # real coefficients) on complex signals; antialiased shapers,
        # biquads, four-poles, and frequency shifters raise.  Once an input has been complex the
        # loop stays complex (an imaginary tail rings on; a real input then
        # gives an imaginary part of 0).
        def run_complex(n, ring_start)
          unless @imag_state
            bad = @program.ops.find { |op| op.is_a?(Plan::Op::Shape) || op.is_a?(Plan::Loop::Op::Biquad) || op.is_a?(Plan::Op::FourPole) || op.is_a?(Plan::Loop::Op::FreqShift) }
            raise ArgumentError, "Feedback loops take complex signals only through delays, gains, sums, and SVF filters (not #{Plan.node_label(bad.node)})" if bad

            @imag_state = initial_imag_state
          end

          re = run(n).dup
          real_inputs = @inputs.dup
          mix_in = @mix && @inputs[@mix[2]]
          @input_ops.each_index do |i|
            part = @complex_parts&.[](i)
            @inputs[i] = part.length > n ? part[0...n].dup : part if part
          end

          swap_imag_state
          begin
            @program.rings.each_with_index do |g, i|
              d = @delays[i]
              max = d.is_a?(Numo::NArray) ? d.max.to_f : d.to_f
              max = 0.0 unless max.finite?
              g.line.prepare(n, max + 2, Numo::SFloat)
            end
            im = run(n).dup
            mix_im = @mix && @inputs[@mix[2]]
          ensure
            swap_imag_state
            @inputs.replace(real_inputs)
            @complex_parts&.clear
          end

          keep = n
          keep = ring_out(Numo::SFloat.maximum(re.abs, im.abs), ring_start).length if @ring
          if @mix
            mix_output(re, mix_in)
            mix_output(im, mix_im)
          end

          @complex_out = Numo::SComplex.zeros(n) if @complex_out.nil? || @complex_out.length != n
          out = @complex_out
          out[true] = re + im * 1i
          keep < n ? out[0...keep] : out
        end

        # The imaginary part's starting loop state: silent delay lines of
        # the same sizes, zero histories and filter states (see
        # #run_complex).
        def initial_imag_state
          rings = @program.rings.map { |g|
            line = g.line
            buf = line.instance_variable_get(:@buffer)
            [Numo::SFloat.zeros(buf.length), line.instance_variable_get(:@write_offset), line.instance_variable_get(:@block_start), g.read_state.dup]
          }
          states = complex_state_arrays.map { |a| a.is_a?(Numo::NArray) ? a.class.zeros(*a.shape) : a.map { 0.0 } }
          [rings, states]
        end

        # The state Arrays (or NArrays) of the ops #run_complex keeps twice.
        def complex_state_arrays
          @program.ops.filter_map { |op|
            case op
            when Plan::Loop::Op::Svf then op.filter.instance_variable_get(:@state)
            when Plan::Loop::Op::LoopHistory then op.state
            end
          }
        end

        # Exchanges the loop's state with @imag_state.
        def swap_imag_state
          rings, states = @imag_state
          @program.rings.each_with_index do |g, i|
            line = g.line
            buf, w, bs, rs = rings[i]
            rings[i] = [line.instance_variable_get(:@buffer), line.instance_variable_get(:@write_offset), line.instance_variable_get(:@block_start), g.read_state.dup]
            line.instance_variable_set(:@buffer, buf)
            line.instance_variable_set(:@write_offset, w)
            line.instance_variable_set(:@block_start, bs)
            g.read_state.replace(rs)
          end
          complex_state_arrays.each_with_index do |a, k|
            other = states[k]
            states[k] = a.dup
            a.is_a?(Array) ? a.replace(other.to_a) : a[true] = other
          end
        end

        # Delay times +d+ for ring +i+ as a DFloat: +d+ itself if it is one
        # (as Numo::DFloat.cast returns it), else cast into a reused one.
        def delay_cast(i, d)
          return d if d.is_a?(Numo::DFloat)

          buf = @delay_casts[i]
          buf = @delay_casts[i] = Numo::DFloat.zeros(d.length) if buf.nil? || buf.length != d.length
          buf[0..] = d unless MB::Sound::Kernels.cast_copy(buf, d)
          buf
        end

        # Numo::DFloat.cast(d - l) (delay times less the latency, either a
        # DFloat or a Float) in a reused DFloat: the same differences.
        def compensated(d, l)
          n = d.is_a?(Numo::NArray) ? d.length : l.length
          buf = @comp_buf
          buf = @comp_buf = Numo::DFloat.zeros(n) if buf.nil? || buf.length != n
          if d.is_a?(Numo::NArray)
            buf[0..] = d unless MB::Sound::Kernels.copy(buf, d)
            buf.inplace - l
          else
            # (d - l as -l + d: the same rounding)
            buf[0..] = l unless MB::Sound::Kernels.copy(buf, l)
            buf.inplace * -1.0
            buf.inplace + d
          end
          buf
        end

        # Numo::SFloat.cast(v) for sustain param +index+ in a reused SFloat.
        def sustain_cast(index, v)
          buf = @sustain_bufs[index]
          buf = @sustain_bufs[index] = Numo::SFloat.zeros(v.length) if buf.nil? || buf.length != v.length
          buf[0..] = v unless MB::Sound::Kernels.cast_copy(buf, v)
          buf
        end

        # After an input ends, the loop rings out until its output (what it
        # feeds back) has stayed below -90 dB for its longest delay plus the
        # interpolation reach (see MB::Sound::QuietRun#advance), ending on that exact
        # sample.  The quiet run counts from +start+ in the block +out+.
        def ring_out(out, start)
          longest = @program.rings.map { |g|
            d = g.last_delay
            d = d.max.to_f if d.is_a?(Numo::NArray)
            d.finite? ? d : 0.0
          }.max || 0.0
          window = longest.ceil + MB::Sound::DelayLine::MARGIN

          tail = start > 0 ? out[start..] : out
          keep = @ring.advance(tail, tail.length, window)
          return out unless keep

          out[0...(start + keep)]
        end

        # Program#pitch_track for a block of +n+ samples (the :loop_pitch
        # kernel: C, or the exact Ruby mirror; see MB::Sound::Kernels).
        def pitch_track(n)
          @program.pitch_track(@values, n)
        end

        # Sets the sustain shelf's params for a block of +n+ samples from
        # Program#pitch_track's [latency, gain, rest] (cutoff from the pitch
        # delay's time, per sample when it moves).
        def set_sustain(track, n)
          @sustain_ops.each do |op|
            v = case op.role
                when :gain then track[1]
                when :rest then track[2]
                when :cutoff
                  t = @program.pitch_ring.last_delay
                  if t.is_a?(Numo::DFloat)
                    @cutoff_buf = Numo::DFloat.zeros(t.length) if @cutoff_buf.nil? || @cutoff_buf.length != t.length
                    @program.sustain_cutoff_into(t, @cutoff_buf)
                  else
                    @program.sustain_cutoff(t)
                  end
                end
            v = sustain_cast(op.index, v.length > n ? v[0...n] : v) if v.is_a?(Numo::NArray)
            @params[op.index] = v
          end
        end

        def run(n)
          run_program(n, out_view(n))
        end

        # One block of the loop program in C (FastLoop.run) into +out+;
        # #run_program is the :loop kernel (C, or #run_program_ruby, its
        # exact mirror; see MB::Sound::Kernels).
        def run_program_c(n, out)
          @program.run_c(n, @inputs, @params, @delays, out)
        end

        # The exact Ruby mirror of #run_program_c.
        def run_program_ruby(n, out)
          out[true] = @program.run_ruby(n, @inputs, @params, @delays)
          out
        end

        # The loop's state (delay lines, shaper/SVF states, histories) as
        # plain values, for the :loop kernel's check mode (compared by value:
        # a zero's sign may differ, as the C decoder drops x + 0 where the
        # mirror gives +0; accepted by the user 2026-10-10).
        def snapshot
          rings = @program.rings.map { |g|
            line = g.line
            [line.instance_variable_get(:@buffer).dup, line.instance_variable_get(:@write_offset),
             line.instance_variable_get(:@block_start), g.read_state.dup]
          }
          states = @program.ops.filter_map { |op|
            case op
            when Plan::Op::Shape then op.shaper.plan_state.dup
            when Plan::Loop::Op::Biquad then op.loop_snapshot
            when Plan::Op::FourPole then [op.filter.instance_variable_get(:@state).dup, op.filter.instance_variable_get(:@cutoff), op.filter.instance_variable_get(:@resonance)]
            when Plan::Loop::Op::FreqShift then op.shifter.loop_kernel_args[2].dup
            when Plan::Loop::Op::Svf then op.filter.instance_variable_get(:@state).dup
            when Plan::Loop::Op::LoopHistory then op.state.dup
            end
          }
          [rings, states]
        end

        def restore(snap)
          rings, states = snap
          @program.rings.each_with_index do |g, i|
            saved, w, bs, rs = rings[i]
            line = g.line
            buf = line.instance_variable_get(:@buffer)
            buf[true] = saved
            line.instance_variable_set(:@write_offset, w)
            line.instance_variable_set(:@block_start, bs)
            g.read_state.replace(rs)
          end
          k = 0
          @program.ops.each do |op|
            case op
            when Plan::Loop::Op::Biquad
              op.loop_restore(states[k])
              k += 1
              next
            when Plan::Op::FourPole
              st, fc, res = states[k]
              op.filter.instance_variable_get(:@state).replace(st)
              op.filter.instance_variable_set(:@cutoff, fc)
              op.filter.instance_variable_set(:@resonance, res)
              k += 1
              next
            when Plan::Loop::Op::FreqShift
              op.shifter.loop_kernel_args[2][true] = states[k]
              k += 1
              next
            end
            arr = case op
                  when Plan::Op::Shape then op.shaper.plan_state
                  when Plan::Loop::Op::Svf then op.filter.instance_variable_get(:@state)
                  when Plan::Loop::Op::LoopHistory then op.state
                  end
            next unless arr

            arr.replace(states[k])
            k += 1
          end
        end

        # The output buffer's first +n+ samples (a view reused while +n+
        # stays the same).
        def out_view(n)
          if @out.nil? || @out.length < n
            @out = Numo::SFloat.zeros(n)
            @out_views.clear
          end
          @out_views[n] ||= @out[0...n]
        end

        # Finds the loop's nodes and describes them (see FeedbackLoop#compile).
        class Compiler
          # The compiled Plan::Loop::Program.
          attr_reader :program

          def initialize(loop, variable, body, compensate:, sustain: false)
            @loop = loop
            @y = variable
            @body = body
            @compensate = compensate
            @sustain = sustain

            traverse
            check_nested
            check_readers
            describe
          end

          private

          def origin(handle)
            Plan.origin(handle)
          end

          def handles_of(node)
            return [] unless node.respond_to?(:sources)

            s = node.sources
            return [] unless s.respond_to?(:each_value)

            s.each_value.select { |v| !v.is_a?(Numeric) && v.respond_to?(:sample) }
          end

          # Marks the nodes that depend on the loop variable (the loop's
          # nodes), and whether a path from the variable to the output avoids
          # every delay (then the variable is the output one sample earlier).
          def traverse
            @cycle = {}.compare_by_identity
            @readers = Hash.new { |h, k| h[k] = [] }.compare_by_identity
            visiting = {}.compare_by_identity
            dep = {}.compare_by_identity

            visit = lambda do |node|
              return true if node.equal?(@y)
              return dep[node] if dep.key?(node)
              raise ArgumentError, "A feedback loop body can't contain a cycle of its own (#{Plan.node_label(node)})" if visiting[node]

              visiting[node] = true
              d = false
              handles_of(node).each do |h|
                o = origin(h)
                @readers[o] << [node, h]
                d = true if visit.call(o)
              end
              visiting.delete(node)
              dep[node] = d
            end

            body = origin(@body)
            unless visit.call(body)
              raise ArgumentError, "The feedback block's result doesn't use the loop variable (#{Plan.node_label(body)})"
            end
            dep.each { |n, d| @cycle[n] = true if d }
            @output_node = body

            # A path from the variable to the output with no delay?
            seen = {}.compare_by_identity
            direct = lambda do |node|
              return true if node.equal?(@y)
              return false if seen[node] || !@cycle[node]

              seen[node] = true
              return false if delay_node?(node) # its input is behind the delay

              handles_of(node).any? { |h| direct.call(origin(h)) }
            end
            @history = direct.call(body)
          end

          # A loop on the loop (a delay with feedback: of its own inside
          # another loop, which #delay builds as a FeedbackLoop) isn't
          # supported yet.
          def check_nested
            inner = @cycle.each_key.find { |n| n.is_a?(FeedbackLoop) }
            return unless inner

            raise Plan::Unsupported.new(inner, 'a feedback loop inside a feedback loop (a delay with feedback: of its own takes no feedback: inside a loop; build the feedback into the outer loop)')
          end

          # Nodes on the loop must be read only by other nodes on the loop
          # (and the output by the loop itself): an outside reader would run
          # the node's own #sample, outside the loop.
          def check_readers
            @cycle.each_key do |node|
              tee = node.instance_variable_get(:@internal_tee)
              next unless tee

              known = @readers[node].map { |_, h| h }
              tee.branches.each do |b|
                next if known.any? { |h| h.equal?(b) }
                next if node.equal?(origin(@body)) && origin(b).equal?(node) && b.equal?(@loop.instance_variable_get(:@body_handle))

                raise ArgumentError, "#{Plan.node_label(node)} is inside the feedback loop but also read outside it; use the loop's output (or a node computed from it) instead"
              end
            end
          end

          def delay_node?(node)
            node.respond_to?(:base_filter) && node.base_filter.is_a?(MB::Sound::Filter::Delay)
          end

          def describe
            b = Plan::Loop::Builder.new(method(:resolve), method(:defer))
            @b = b
            @described = {}.compare_by_identity
            @boundaries = {}.compare_by_identity
            @params = {}.compare_by_identity
            @pending = []
            @y_value = nil
            @output = nil
            @history_state = [0.0]

            @output = describe_node(b, @output_node)
            # The output must be a computed register (the variable alone, or
            # a boundary input passed through, are copied)
            @output = b.copy(@output) if @output.op.is_a?(Plan::Op::Input) || @output.op.is_a?(Plan::Op::Param)

            # Delay inputs are described after the output: they may read the
            # loop variable as the current output
            until @pending.empty?
              ring, handle = @pending.shift
              b.node_stack.push(ring.node)
              begin
                ring.input = b[handle]
              ensure
                b.node_stack.pop
              end
              ring.input = b.copy(ring.input) unless ring.input.is_a?(Plan::Value)
            end

            rings = b.rings
            sustain = nil
            unless rings.empty?
              # The longest delay sets the pitch and absorbs the latency
              # (node times count as longest; the first of equals)
              best = rings.max_by.with_index { |g, i| [g.constant_samples || Float::INFINITY, -i] }
              best.compensated = true if @compensate
              best.pitched = true if @compensate || @sustain

              # The sustain shelf on its input, for loops with SVF filters
              sustain = sustain_shelf(b, best) if @sustain && b.ops.any? { |op| op.is_a?(Plan::Loop::Op::Svf) }
            end

            @program = Plan::Loop::Program.new(
              ops: b.ops, inputs: b.inputs, params: b.params, rings: rings, histories: b.histories,
              output: @output, history: @history, title: Plan.node_label(@loop), sustain: sustain,
              echo: @compensate == :echo
            )
            @program.lower
          end

          # Builds the sustain shelf (Plan::Loop::Program#pitch_track) on
          # +ring+'s input: gain * x + rest * lowpass(x).
          def sustain_shelf(b, ring)
            b.node_stack.push(@loop)
            x = ring.input
            gain = b.sustain_param(:gain)
            rest = b.sustain_param(:rest)
            cutoff = b.sustain_param(:cutoff)
            filter = MB::Sound::Filter::SVF.new(:lowpass, @loop.sample_rate, 1000, quality: Plan::Loop::Program::SUSTAIN_SHELF_Q)
            lp = b.svf(filter, x, cutoff: cutoff, quality: Plan::Loop::Program::SUSTAIN_SHELF_Q, gain: 1.0)
            y = b.add(b.mul(x, gain), b.mul(lp, rest))
            ring.input = y
            { input: x, output: y, filter: filter, gain: gain, rest: rest, cutoff: cutoff, svf: lp.op }
          ensure
            b.node_stack.pop
          end

          def describe_node(b, node)
            v = @described[node]
            return v if v

            v = b.describe(node)
            @described[node] = v
          end

          # The Builder resolver (see Plan::Region#resolve).
          def resolve(b, handle, consumer, force_boundary, optional = false)
            node = origin(handle)

            if node.equal?(@y)
              return @y_value ||= @history ? b.history(@history_state) : current_output(b)
            end

            if @cycle[node]
              raise Plan::Unsupported.new(consumer, "it reads #{Plan.node_label(node)} as a block input, which depends on the loop") if force_boundary

              return describe_node(b, node)
            end

            if node.is_a?(GraphNode::Constant) && !handle.is_a?(GraphNode::Tee::Branch)
              return @params[node] ||= b.param(node)
            end

            # A knob read (a reader per consumer, no Tee), e.g. a feedback
            # gain `knob(:space) * 0.6`: a param read every block, as plans
            # read knobs (smoothing-1: such gains failed in loops)
            if node.is_a?(GraphNode::Knob::Reader) && !handle.is_a?(GraphNode::Tee::Branch)
              return @params[node] ||= b.param(node, complex: false)
            end

            op = @boundaries[node]
            if op
              op.handles << handle unless op.handles.any? { |h| h.equal?(handle) }
              return op.dst
            end

            unless handle.is_a?(GraphNode::Tee::Branch)
              raise Plan::Unsupported.new(consumer, "an input that isn't a Tee branch (#{Plan.node_label(node)})")
            end

            v = b.input(:real, source: node, handles: [handle], reason: 'computed outside the loop')
            @boundaries[node] = v.op
            v
          end

          # The loop variable as the current output (every path from it to
          # the output has a delay, so it is only read by delays' inputs,
          # after the output is computed).
          def current_output(b)
            raise Plan::Unsupported.new(@loop, 'the loop variable was read before the output was known') unless @output

            b.loop_output(@output)
          end

          public

          # For nodes' #loop_describe: queues +ring+'s input +handle+ (see
          # #describe).
          def defer(ring, handle)
            @pending << [ring, handle]
          end
        end

        # Runs the body as a graph in small blocks when it can't run per
        # sample (see the class description): the loop variable is the
        # output +block+ samples earlier, and the longest delay reads that
        # much earlier.
        class Fallback
          # The block size (1 when a path without a delay needs the output of
          # the previous sample).
          attr_reader :block

          def initialize(loop, variable, body_handle, compensate:, input: nil)
            @loop = loop
            @y = variable
            @body = body_handle

            delays = loop.body.graph.select { |n| n.respond_to?(:base_filter) && n.base_filter.is_a?(MB::Sound::Filter::Delay) && depends?(n) }
            history = direct_path?
            longest = delays.max_by { |n| n.base_filter.delay_samples.is_a?(Numeric) ? n.base_filter.delay_samples : Float::INFINITY }
            if history || longest.nil?
              @block = 1
              offset = 0
            else
              ds = longest.base_filter.delay_samples
              @block = ds.is_a?(Numeric) ? ds.floor.clamp(1, 256) : 32
              offset = @block
            end
            longest&.base_filter&.loop_offset = offset if compensate && offset > 0

            @hist = Numo::SFloat.zeros(@block)
            @out = nil
            @input = input.get_sampler if input.respond_to?(:get_sampler) # (for the bound)
            @bound = Plan::Loop::BOUND
          end

          def sample(count)
            @out = Numo::SFloat.zeros(count) if @out.nil? || @out.length != count
            pos = 0
            while pos < count
              b = [@block, count - pos].min
              @y.data = @hist[0...b]
              buf = @body.sample(b)
              return (pos == 0 ? nil : @out[0...pos]) if buf.nil? || buf.empty?

              buf = Numo::SFloat.cast(buf)
              got = buf.length
              @out[pos...(pos + got)] = buf
              @bound = Plan::Loop.bound_for(@bound, @input.sample(b)) if @input
              buf = Plan::Loop.bound(buf, @bound)
              @hist = @block > got ? @hist[got..].concatenate(buf) : buf[(got - @block)..].dup
              pos += got
              return @out[0...pos] if got < b
            end
            @out
          end

          private

          def depends?(node)
            node.graph.any? { |n| n.equal?(@y) }
          end

          def direct_path?
            seen = {}.compare_by_identity
            walk = lambda do |node|
              return true if node.equal?(@y)
              return false if seen[node]

              seen[node] = true
              return false if node.respond_to?(:base_filter) && node.base_filter.is_a?(MB::Sound::Filter::Delay)

              node.sources.each_value.any? { |h| h.respond_to?(:sample) && walk.call(Plan.origin(h)) }
            end
            walk.call(@loop.body)
          end
        end
      end

      Kernels.register :loop, on: FeedbackLoop, as: :run_program, c: :run_program_c, ruby: :run_program_ruby, state: %i[snapshot restore],
        covers: %w[FastLoop.run], about: "a feedback loop's per-sample program (Plan::Loop::Program)"
    end
  end
end
