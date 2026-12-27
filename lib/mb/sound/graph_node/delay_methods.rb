module MB
  module Sound
    module GraphNode
      # Methods that append delays and reverbs to a graph.  Included in
      # GraphNode.
      module DelayMethods
        # What GraphNode#delay builds on one channel (+input+), for it and for
        # the library's own effects, whose delays are theirs and take no
        # settings of their own.  +cells+ is the section of the call, or nil.
        def self.build(input, time = nil, smooth: true, max_delay: 1.0, feedback: false, dry: nil, wet: 1, mix: nil, interpolation: MB::Sound::DelayLine::DEFAULT_INTERPOLATION, ring_out: true, cells: nil, compensate: nil, settings: false, &insert)
          dry, wet = mix_levels(dry.nil? ? (mix.nil? ? 0 : 1) : dry, wet, mix, cells: cells)
          options = { smooth: smooth, max_delay: max_delay, dry: dry, wet: wet, interpolation: interpolation }

          if insert
            raise ArgumentError, "ring_out: false isn't supported with an insert block (the feedback loop rings out)" unless ring_out

            return echo(input, time, feedback: feedback, cells: cells, compensate: compensate, **options, &insert)
          end

          if feedback?(feedback)
            # The feedback-loop engine (fast_loop), with nothing in the loop
            # but the gain: the samples Filter::Delay's own feedback kernel
            # gave, about 40% cheaper (smoothing-1)
            raise ArgumentError, "ring_out: false isn't supported with feedback: (the feedback loop rings out)" unless ring_out

            return echo(input, time, feedback: feedback, cells: cells, compensate: compensate, **options) { |d| d }
          end

          f = delay_filter(time, ring_out: ring_out, **options)
          f.no_settings! unless settings
          input.filter(f)
        end

        # The calls that are echoes when they have +:feedback+ (.unsaid_dry?).
        ECHO_CALLS = %i[delay feedback_delay].freeze

        # True for the options of a #delay that is an echo (its +feedback+
        # given, a number that may be 0 or a node) and doesn't say how much
        # of the dry sound it plays: .echo_dry then.  (A +mix+ says.)
        def self.echo?(feedback: nil, dry: nil, mix: nil, **)
          dry.nil? && mix.nil? && !feedback.nil? && feedback != false
        end

        # True if call +name+ with keywords +kwargs+ takes .echo_dry.
        def self.unsaid_dry?(name, kwargs) = ECHO_CALLS.include?(name) && echo?(**kwargs)

        # The dry level of an echo that doesn't say: 1 (0 until set format
        # 51), but 0 inside .with_echo_dry(0), while a take from before
        # replays (Session#echo_dry), and in what that take defined
        # (Session::Container#echo_dry).  Documents from before say it
        # themselves once loaded (GraphIO::Loader#old_delay_arguments).
        def self.echo_dry
          given = Thread.current[:mb_sound_echo_dry]
          return given if given
          return 1 unless defined?(MB::Sound::Session)
          MB::Sound::Session::Container.current&.echo_dry || MB::Sound::Session.context&.session.then { |s| s.echo_dry if s.respond_to?(:echo_dry) } || 1
        end

        # Gives echoes made in the block without a +:dry+ the level +dry+.
        # Returns the block's value.
        def self.with_echo_dry(dry, &) = MB::Sound::Internal.with_local(:mb_sound_echo_dry, dry, &)

        # Seconds of buffer for delays of +times+ (numbers, lengths; a node's
        # isn't known), at least +least+.
        def self.room(times, least)
          known = times.filter_map { |t|
            next Sequence::TempoNode.max_seconds(t) if t.is_a?(Sequence::Duration)
            t.is_a?(Length::Samples) ? nil : delay_seconds(t, 48000)
          }
          [least, *known.map { |t| t * 1.1 }].max
        end

        # +input+ delayed by +samples+, to line up with an effect's latency.
        def self.latency(input, samples)
          return build(input, samples.samples) unless input.is_a?(Channels)
          Channels.new(input.outputs.map { |o| build(o, samples.samples) }, names: input.names)
        end

        # [dry, wet] levels for #delay, #ping_pong, and #tape_echo: +dry+ and
        # +wet+ (numbers or nodes) as given without a +mix+, else times the
        # equal-power crossfade of +mix+ (0..1, a number or node, clamped):
        # dry * sqrt(1 - mix), wet * sqrt(mix) (BlendMethods.gains'
        # :power law; until delays-2, 2026-10-31, the chorus's linear
        # dry * (1 - mix), wet * mix: the maintainer's "Equal power").
        # +law+ picks another BlendMethods::CURVES law (#dual_delay's
        # +:mix_law+, e.g. :balance for the dB-T mix knob).
        # With +cells+ (the call's BuilderSection) a mix that is a live
        # setting works them out exactly while it rests (BuilderSection#derive).
        def self.mix_levels(dry, wet, mix, law: :power, cells: nil)
          return [dry, wet] if mix.nil?
          if cells && mix.is_a?(BuilderSection::Setting)
            return [dry, wet].each_with_index.map { |level, i| cells.derive(mix) { |m| StereoDelayMethods.level_product(level, BlendMethods.gains(m, law)[i]) } }
          end

          if mix.is_a?(Numeric)
            raise ArgumentError, "A delay's mix: is 0..1 (0 dry, 1 wet; got #{mix.inspect})" unless mix.real?
            mix = mix.to_f.clamp(0.0, 1.0)
          end
          dg, wg = BlendMethods.gains(mix, law)
          [StereoDelayMethods.level_product(dry, dg), StereoDelayMethods.level_product(wet, wg)]
        end

        # Delay times below this many seconds make #delay's insert loops
        # audio-rate combs (tuned combs, Karplus-Strong-like strings, a
        # flanger): they compensate their latency at the pitch 1 / time.
        # Longer ones are echoes (see DelayMethods.compensation).
        PITCH_COMPENSATION_BELOW = 0.02

        # The latency compensation #delay's insert loops use for +time+ (the
        # maintainer, 2026-10-31: "Pick by delay time"): :pitch below
        # PITCH_COMPENSATION_BELOW (20 ms, 50 Hz: the loop is a pitched
        # comb, and :pitch keeps its tuning exact through low cuts under the
        # pitch, where :echo detuned a 200 Hz comb with a 20 Hz DC blocker
        # by 38 cents), else :echo (low cuts count as wires, so echoes land
        # on k * time; :pitch put them up to half an echo off).  A Duration
        # is read at the build's tempo, a knob or constant node at its
        # value; other nodes (LFOs) count as echoes (:echo and :pitch give
        # the same samples unless the insert has a low cut or bandpass).
        # Fixed when the loop builds.
        def self.compensation(time, sample_rate)
          seconds = delay_seconds(time, sample_rate)
          seconds && seconds < PITCH_COMPENSATION_BELOW ? :pitch : :echo
        end

        # +time+ (a #delay time) in seconds at build time, or nil when it
        # moves (a node other than a knob or constant).
        def self.delay_seconds(time, sample_rate)
          time = time.declared_value if time.is_a?(BuilderSection::Setting)
          case time
          when nil then nil
          when Numeric then time.to_f
          when Length::Samples, Length::Seconds
            return Length.seconds(time, sample_rate: sample_rate).to_f if time.fixed?
            v = Traversable.describe_param(time.node).value
            v.is_a?(Numeric) ? (time.is_a?(Length::Samples) ? v.to_f / sample_rate : v.to_f) : nil
          when Length then Length.seconds(time, sample_rate: sample_rate).to_f
          else
            v = time.respond_to?(:sample) ? Traversable.describe_param(time).value : nil
            v.is_a?(Numeric) ? v.to_f : nil
          end
        rescue ArgumentError
          nil
        end

        # True if +v+ is a plain real level (a number, Decibels included).
        def self.level?(v)
          v.is_a?(Numeric) && v.real?
        end

        # True if +feedback+ (#delay's feedback: gain) makes a feedback loop:
        # a node, or a nonzero real number (complex gains raise: feedback
        # loops are real; false, nil, and 0 are a plain delay).
        def self.feedback?(feedback)
          return false if feedback.nil? || feedback == false
          if feedback.is_a?(Numeric)
            raise ArgumentError, "Delay feedback gains must be real (got #{feedback.inspect}); feedback loops are real (a complex signal's parts loop separately)" unless feedback.real?

            return feedback != 0
          end
          raise ArgumentError, "Delay feedback is a number or a graph node (got #{feedback.inspect})" unless feedback.respond_to?(:sample)

          true
        end

        # #delay with a feedback insert block (see #delay).
        def feedback_delay(time = nil, seconds: nil, smooth: nil, smoothing: nil, max_delay: 1.0, feedback: false, dry: nil, wet: 1, interpolation: MB::Sound::DelayLine::DEFAULT_INTERPOLATION, &insert)
          dry = DelayMethods.echo?(feedback: feedback) ? DelayMethods.echo_dry : 0 if dry.nil?
          DelayMethods.echo(
            self, DelayMethods.seconds_keyword(time, seconds), smooth: DelayMethods.smooth_keyword(smooth, smoothing, true),
            max_delay: max_delay, feedback: feedback, dry: dry, wet: wet, interpolation: interpolation, &insert
          )
        end

        # The feedback loop of #delay on one channel (see .build).
        def self.echo(input, time, smooth:, max_delay:, feedback:, dry:, wet:, interpolation:, cells: nil, compensate: nil, &insert)
          if feedback.nil? || feedback == false
            raise ArgumentError, 'A delay with a feedback insert block needs a feedback: gain (a number or a node)'
          end

          line = ->(x) {
            f = delay_filter(time, smooth: smooth, max_delay: max_delay, interpolation: interpolation)
            x.filter(f.no_settings!).tap { |d| cells&.line(d) }
          }
          pipeline = nil

          # (echo loops: no sustain shelf, whose pitch would be 1 / time;
          # compensation by the delay time, see DelayMethods.compensation)
          bare = false
          loop = input.feedback(sustain: false, compensate: compensate || compensation(time, input.sample_rate)) do |fb, x|
            delayed = line.(x + fb * feedback)
            pipeline = InsertPipeline.new(delayed)
            out = pipeline.call(insert)
            raise ArgumentError, "The delay's insert block must return a graph node (got #{out.inspect})" unless out.respond_to?(:sample)

            bare = out.equal?(delayed)
            out
          end
          # Nothing but the gain and the sum around the delay: no latency to
          # compensate (the same samples, measured over constant, negative,
          # and sign-changing gains and moving times), so the loop skips the
          # per-block pitch tracking (smoothing-1)
          loop.skip_compensation! if bare
          cells&.block(pipeline.fb_insert || loop.body) unless bare

          echoes = loop
          if pipeline.pipeline? && pipeline.fb_insert
            # The loop outputs the processed repeats; the echoes on their
            # way out are the delay line's own output (first echo clean),
            # rebuilt outside the loop from the same input and repeats
            echoes = line.(ring_sum(input, loop * feedback))
          end
          if pipeline.pipeline?
            cells&.mark(echoes)
            echoes = pipeline.apply_wet(echoes)
            cells&.block(pipeline.wet_insert) if pipeline.wet_insert
          end

          # Levels on the loop itself: mixed in C after each block
          # (FeedbackLoop#output_mix), without a Tee and a Mixer
          if echoes.equal?(loop) && [wet, dry].all? { |v| level?(v) || v.is_a?(BuilderSection::Setting) || v.is_a?(FromHeld) } && loop.output_mix(wet, dry)
            return loop
          end

          out = wet.is_a?(Numeric) && wet == 1 ? echoes : echoes * wet
          out = ring_sum(out, input * dry) unless dry.is_a?(Numeric) && dry == 0
          out
        end

        # The Range each of the +gains+ of a loop's taps turns in (nil for a
        # node or 0): they share the room up to 1 together, as the levels on
        # a feedback loop do, so no hand makes the loop grow.
        def self.gain_room(gains)
          turning = gains.map { |g| g if g.is_a?(Numeric) && g.real? && g != 0 }
          room = MB::M.max(1.0 - turning.compact.sum(&:abs), 0.0) / MB::M.max(turning.compact.length, 1)
          turning.map { |g| next if g.nil?; g < 0 ? (g - room)..0.0 : 0.0..(g + room) }
        end

        # The feedback gains of #multitap's +count+ taps for +feedback+ (see
        # #multitap): an Array as given, one gain shared evenly.
        def self.tap_gains(feedback, count)
          if feedback.is_a?(Array)
            raise ArgumentError, "multitap feedback: needs one gain per tap (#{count}; got #{feedback.length})" unless feedback.length == count
            return feedback
          end
          if feedback.is_a?(Numeric)
            raise ArgumentError, "multitap feedback: must be real (got #{feedback.inspect})" unless feedback.real?
            return Array.new(count, feedback.to_f / count)
          end
          raise ArgumentError, "multitap feedback: is a number, a node, or an Array of them (got #{feedback.inspect})" unless feedback.respond_to?(:sample)

          g = count == 1 ? feedback : feedback * (1.0 / count)
          Array.new(count, g)
        end

        # The sum of +a+ and +b+ that plays on until both end (a Mixer with
        # stop_early: false), so a delay's echoes ring out after its input
        # (and the dry signal) ends.
        def self.ring_sum(a, b)
          Mixer.new([a, b], sample_rate: a.sample_rate, stop_early: false)
        end

        # .ring_sum of two bundles or nodes, channel by channel.
        def self.ring_mix(a, b)
          as = a.outputs
          bs = b.outputs
          n = MB::M.max(as.length, bs.length)
          outs = Array.new(n) { |i| ring_sum(as[as.length == 1 ? 0 : i], bs[bs.length == 1 ? 0 : i]) }
          n == 1 && !a.is_a?(Channels) && !b.is_a?(Channels) ? outs[0] : Channels.new(outs)
        end

        # The argument of #delay's insert block: the delayed signal (a graph
        # node, for tape-style inserts that return the processed signal),
        # with two pipeline builders while the block runs:
        #
        # - `d.fb { |fb| ... }` processes only the recirculated signal (the
        #   repeats from the second on are processed, the first echo is
        #   clean); it runs in the loop, one sample at a time.
        # - `d.wet { |wet| ... }` processes every echo on its way to the
        #   output and isn't fed back (a feed-forward chain outside the
        #   loop, run a block at a time).
        #
        # A block that calls either builder is a pipeline (its return value
        # is ignored); any other block returns the tape-style insert.
        class InsertPipeline
          attr_reader :fb_insert, :wet_insert

          def initialize(delayed)
            @delayed = delayed
            @pipeline = false
            @fb_insert = nil
            @wet_insert = nil
          end

          # True if the block called d.fb or d.wet.
          def pipeline?
            @pipeline
          end

          # Calls the user's insert block with the delayed signal and the
          # builders attached, and returns the loop's output node.
          def call(block)
            pipe = self
            d = @delayed
            d.define_singleton_method(:fb) do |&b|
              raise ArgumentError, 'd.fb takes a block that processes the recirculated signal' unless b

              pipe.send(:set_fb, b)
            end
            d.define_singleton_method(:wet) do |&b|
              raise ArgumentError, 'd.wet takes a block that processes the echoes on their way out' unless b

              pipe.send(:set_wet, b)
            end

            begin
              ret = block.call(d)
            ensure
              d.singleton_class.send(:remove_method, :fb)
              d.singleton_class.send(:remove_method, :wet)
            end

            return ret unless @pipeline

            @fb_insert || d
          end

          # Runs the wet block on +echoes+ (outside the loop).
          def apply_wet(echoes)
            return echoes unless @wet_block

            out = @wet_block.call(echoes)
            raise ArgumentError, "d.wet's block must return a graph node (got #{out.inspect})" unless out.respond_to?(:sample)

            @wet_insert = out
          end

          private

          def set_fb(b)
            raise ArgumentError, 'd.fb may only be given once' if @fb_insert

            @pipeline = true
            out = b.call(@delayed)
            raise ArgumentError, "d.fb's block must return a graph node (got #{out.inspect})" unless out.respond_to?(:sample)

            @fb_insert = out
            self
          end

          def set_wet(b)
            raise ArgumentError, 'd.wet may only be given once' if @wet_block

            @pipeline = true
            @wet_block = b
            self
          end
        end

        # The delay time from #delay's +time+ and its deprecated +:seconds+
        # keyword (maintainer decision 2026-10-13; research-api-surface
        # R2): +seconds+ warns once per call site (the first caller outside
        # this library), except inside .quiet_seconds (graph documents keep
        # loading `seconds:` silently).
        def self.seconds_keyword(time, seconds)
          return time if seconds.nil?
          raise ArgumentError, 'Pass a delay time or seconds:, not more than one' if time
          return seconds if Thread.current[:mb_sound_quiet_seconds]

          Internal.warn_once_per_site(:delay_seconds, 'delay(seconds: t) is deprecated; write delay(t) (seconds, or any length like 250.ms)')
          seconds
        end

        # Plain numbers longer than this are probably meant as samples or
        # milliseconds (see .check_plain_time).
        LONG_PLAIN_SECONDS = 10

        # Warns once per calling line for a plain-number delay time over
        # LONG_PLAIN_SECONDS (ux-fix-1, maintainer decision 2026-10-18:
        # plain numbers stay seconds, but `delay(96)` was a 96-second delay
        # line, silently).
        def self.check_plain_time(time)
          return unless [Integer, Float, Rational].include?(time.class) && time > LONG_PLAIN_SECONDS

          Internal.warn_once_per_site(:delay_long, "delay(#{time}) is #{time} seconds (plain numbers are seconds); for samples write delay(#{time}.samples), for milliseconds delay(#{time}.ms)")
        end

        # Runs the block without .seconds_keyword's deprecation warning
        # (for graph document loading).
        def self.quiet_seconds(&block)
          Internal.with_local(:mb_sound_quiet_seconds, true, &block)
        end

        # The delay smoothing from +:smooth+ and its older spelling
        # +:smoothing+ (research-api-surface R3), or +default+.  A param or
        # knob is its number, read once (GraphNode.build_setting; before,
        # the default rate played in its place), so 0 and 1 are rates, not off
        # and on.
        def self.smooth_keyword(smooth, smoothing, default)
          raise ArgumentError, 'Pass smooth: or smoothing: (the same option), not both' unless smooth.nil? || smoothing.nil?
          given = smooth.nil? ? smoothing : smooth
          given.nil? ? default : GraphNode.build_setting(given)
        end

        # Builds the MB::Sound::Filter::Delay for #delay and
        # Sequence::Duration#delay (see #delay for parameters; feedback is
        # #delay's, a FeedbackLoop around the delay).
        def self.delay_filter(time = nil, seconds: nil, smooth: nil, smoothing: nil, max_delay: 1.0, dry: 0, wet: 1, interpolation: MB::Sound::DelayLine::DEFAULT_INTERPOLATION, ring_out: true)
          time = seconds_keyword(time, seconds) || 0
          smoothing = smooth_keyword(smooth, smoothing, true)

          MB::Sound::Filter::Delay.new(
            delay: time, smoothing: smoothing,
            delay_buffer_size: MB::Sound::Length.samples(max_delay, sample_rate: 48000).ceil,
            dry: dry, wet: wet, interpolation: interpolation, ring_out: ring_out
          )
        end

        # A multi-tap delay: one output per delay time, as a channel bundle.
        # E.g. `l, r = sig.multitap(...)`.  Also available as #multitap_delay.
        # The +delays+ may be any delay time accepted by #delay: seconds,
        # lengths (`96.samples`, `250.ms`), musical lengths that follow the
        # tempo (`1.n8.dotted`), or graph nodes.
        #
        # Delay changes jump unless +:smooth+ is given (true, a rate in
        # seconds per second, or a Filter, as for #delay; +:smoothing+ is
        # accepted too), which glides each
        # tap's delay like a tape delay.  +:initial_buffer+ (any length) sizes
        # the starting buffer (it grows as needed).
        #
        # +:interpolation+ is as for #delay.
        #
        # +:feedback+ makes the taps regenerate (a GraphNode::DelayNetwork
        # with one line, run per sample in C): an Array of one gain per tap
        # (numbers or nodes; 0 or nil for a tap that isn't fed back), or one
        # gain (a number or node) for the loop as a whole, shared evenly by
        # the taps (each tap feeds back gain / taps, so any gain below 1
        # decays however many taps there are).  The line gets the input plus
        # every gain times its tap, so the echoes multiply like a tape echo
        # with several playback heads.  Without +:feedback+ the taps are a
        # plain MultitapDelay, as before.
        #
        # Example (bin/sound.rb):
        #     l, r = sig.multitap(1.n8.dotted, 1.n4)
        #     a, b, c = sig.multitap(1.n8, 3.n16, 1.n4, feedback: [0.3, 0, 0.25])   # regenerating heads
        #     sig.multitap(150.ms, 400.ms, feedback: 0.6).to_a.sum                # one intensity knob
        def multitap(*delays, name: nil, initial_buffer: 1, interpolation: MB::Sound::DelayLine::DEFAULT_INTERPOLATION, smooth: nil, smoothing: nil, feedback: nil)
          smoothing = DelayMethods.smooth_keyword(smooth, smoothing, false)
          loops = !(feedback.nil? || feedback == false)
          raise ArgumentError, 'No delay taps were provided; give delay times (seconds, lengths, Durations, or graph nodes)' if delays.empty?

          cells = EffectSection.new(MultitapSettings, :multitap, self)
          room = [MB::Sound::Length.seconds(initial_buffer, sample_rate: sample_rate).to_f, DelayMethods.room(delays, 0)].max if cells.live?
          keys = cells.members(:tap, :time, delays.length) { |i| i }
          delays = delays.zip(keys).map { |d, k| cells.live_time(k, d) } if cells.live?
          if loops
            DelayMethods.tap_gains(feedback, delays.length) # (checks it)
            gains = if !cells.live? then DelayMethods.tap_gains(feedback, delays.length)
                    elsif feedback.is_a?(Array)
                      cells.off(:feedback, 'each tap has its own')
                      # (a tap at 0 or nil isn't fed back: it has no gain to turn)
                      most = DelayMethods.gain_room(feedback)
              names = cells.members(:tap, :gain, delays.length, param: ->(d, i) { most[i] ? d.with(range: most[i], default: feedback[i].to_f) : d }) { |i| [:feedback, i] }
                      feedback.zip(names).map { |g, k| g.nil? || g == 0 ? (cells.off(k, 'at 0 the tap is not fed back'); g) : cells.live(k, g) }
                    else
                      cells.off(:gain, 'feedback: is one number for all the taps')
                      g = cells.live(:feedback, feedback)
                      Array.new(delays.length, cells.derive(g) { |v| v.is_a?(Numeric) ? v.to_f / delays.length : v * (1.0 / delays.length) })
                    end
            taps = MB::Sound::GraphNode::DelayNetwork.new(
              inputs: [self],
              taps: delays.map { |d| [0, d] },
              gains: [gains],
              initial_buffer: room || initial_buffer, interpolation: interpolation, smoothing: smoothing
            ).named(name)
          else
            %i[feedback gain].each { |n| cells.off(n, 'without feedback: the taps are played once') }
            taps = MB::Sound::GraphNode::MultitapDelay.new(
              self,
              *delays,
              initial_buffer: room || initial_buffer,
              interpolation: interpolation,
              smoothing: smoothing
            ).named(name)
          end
          cells.hand(:interpolation, interpolation) { |m| taps.interpolation = m }
          cells.built(Channels.new(taps.taps))
        end
        alias multitap_delay multitap

        # Adds a reverb beside the dry sound, as loud; mix: 1 is only the reverb.
        # (See GraphNode::Reverb.)  <tt>mix: 0.2</tt> is
        # less of it; <tt>mix: 1</tt> (or <tt>dry: 0</tt>) is only the reverb, what a
        # send wants: <tt>bus(:verb) { |s| s.reverb(:hall, mix: 1) }</tt>, or the bus
        # plays the dry sound a second time.  Named presets
        # change default parameters, but you can override any of the preset's
        # parameters.
        #
        # If this is a multi-output node (e.g. a splittable input object), then
        # the outputs are broken out as a multichannel input to the Reverb.
        #
        # Presets: :room, :hall, :stadium, :space, :default (the classic
        # presets), plus the room-size presets
        # :plate, :shimmer, :grit, :lofi, :gated, :drone, and with frequency
        # shifts :spin, :rise, :fall.  See Reverb.presets.
        #
        # The friendly form: without a preset, +:room_size:+ (0..1),
        # +:decay:+ (the reverb time, RT60, in seconds or any Length), and
        # +:damping:+ (0..1: the reverb time at Nyquist is 1 - damping times
        # the reverb time; default 0.6) build a reverb
        # from a room-size layout (see Reverb::ROOM_DEFAULTS), with subtle
        # delay modulation on.  +:predelay:+, +:mix:+ (0..1) or +:wet:+ and
        # +:dry:+, and every option below work with it too.
        #
        # Options (see MB::Sound::GraphNode::Reverb#initialize for details):
        # - layout: +:channels:+, +:stages:+, +:diffusion_range:+,
        #   +:feedback_range:+, +:feedback_gain:+ or +:decay:+, +:seed:+,
        #   +:loop_extra:+, +:feedback_enabled:+, +:predelay:+
        # - mix: +:mix:+ (0 dry to 1 all reverb), or +:wet:+ and +:dry:+.
        #   A wet level of 1 is as loud as the dry sound, from every preset
        #   and at every decay time (Reverb::Makeup), so on a bus (mix: 1) a
        #   send says how loud the reverb is.  Without them both are 1.
        #   (Sets and takes from before 2026-12-25 keep the levels they
        #   had.)  +:extra_time:+ is
        #   silence added to inputs so the tail rings out
        # - modulation: +:modulation:+ (alias +:mod:+; feedback lines) and
        #   +:diffusion_modulation:+ (alias +:diffusion_mod:+): true, a
        #   preset name (:subtle, :lush, :chorus, :seasick), a depth, or a
        #   Hash of +:depth:+, +:rate:+, +:shape:+, +:spread:+
        # - in the feedback loop: +:damping:+ (+:damping_design:+) or
        #   +:lowpass:+, +:highpass:+, +:drive:+ (+:drive_mode:+), +:crush:+,
        #   +:shimmer:+ (+:shimmer_pitch:+; +shimmer_mode: :spectral+ makes
        #   its octaves once, before the loop: no buzz, and the :shimmer
        #   preset's way), +:freeze:+, +:stretch:+,
        #   +:low_cut:+ (a steep bass cut in every pass: true is 80 Hz, on
        #   by default with the :lush, :chorus, and :seasick modulations)
        # - frequency shifts: +:shift:+ (Hz per pass of the feedback lines;
        #   2 cures a metallic small room) and +:diffusion_shift:+, each a
        #   number (lines both ways), a Range (15..25: spread evenly, all
        #   up), or an Array (one amount per line, repeating: [2, -2]);
        #   +:shift_low_cut:+ (a bass cut while shifting: true is 100 Hz),
        #   +:shift_dc_block:+
        # - before the network: +:input_low_cut:+ (a bass cut on what goes
        #   in, the dry sound untouched: true is 150 Hz; for drums, with
        #   +low_cut: true+ if it shifts)
        # - after the network: +:duck:+, +:gate:+, +:threshold:+
        #
        # Live parameters (numbers or nodes, read every sample, so a bound
        # knob turns them without a rebuild): +:mix:+, +:wet:+, +:dry:+,
        # +:level:+ (gains after the network; delays-2), +:predelay:+ (a
        # node glides the read position at #delay's slew limit),
        # +:lowpass:+, +:highpass:+, +:drive:+, +:crush:+, +:shimmer:+,
        # +:freeze:+, +:stretch:+, +:duck:+, +:gate:+, +:threshold:+,
        # +:shift:+ and +:diffusion_shift:+ (a number's place or an Array's
        # elements), and the modulation depths and rates.  Fixed when built:
        # +:room_size:+, +:decay:+, +:damping:+, +:shimmer_pitch:+, the bass
        # cuts, and the layout.
        #
        # If +:output_channels+ is greater than one, then this method returns a
        # channel bundle (GraphNode::Channels).  Otherwise it returns a single
        # output node.  Channel bundles have their own #reverb, which takes
        # every channel as a reverb input.
        #
        # Example (bin/sound.rb):
        #     play file_input('sounds/drums.flac').reverb
        #     play file_input('sounds/piano0.flac').reverb(:space)
        #     play file_input('sounds/piano0.flac').reverb(room_size: 0.8, decay: 4, damping: 0.6, output_channels: 2)
        #     play file_input('sounds/piano0.flac').reverb(:hall, mod: :lush, shimmer: 0.4, output_channels: 2)
        #     play file_input('sounds/drums.flac').reverb(room_size: 0.1, decay: 2.5, damping: 0.05, mod: false, shift: 2)
        #     play tr808(grid(16, kick: 'x...x...', snare: '....x...').loop).reverb(room_size: 0.1, decay: 2.5, damping: 0.05, mod: false, shift: 2, low_cut: true, input_low_cut: true, mix: 0.5)
        def reverb(preset = nil, output_channels: 1, **options)
          MB::Sound::GraphNode::Reverb.reverb(preset, input: self, output_channels: output_channels, **options)
        end
      end
    end
  end
end
