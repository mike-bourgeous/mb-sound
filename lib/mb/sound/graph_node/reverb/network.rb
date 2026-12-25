module MB
  module Sound
    module GraphNode
      class Reverb
        # The diffusion stages and feedback delay network of a Reverb, run
        # one sample at a time in C (MB::Sound::FastReverb::Network; exact
        # Ruby mirror RubyKernel: the :reverb_network kernel, see
        # MB::Sound::Kernels, chosen when the network is built).  Built from a Layout (delays, polarities, shuffles,
        # gains) and live parameters (numbers or GraphNodes, sampled once per
        # block and read per sample by the kernel).
        class Network
          # LFO shapes for the modulation (see the kernel's enum rev_shape).
          SHAPES = {
            sine: 0,
            triangle: 1,
            random: 2,
            smooth: 3,
            smooth_random: 3,
            wander: 3,
          }.freeze

          # Saturation shapes for +drive:+ (see enum rev_drive).
          DRIVE_MODES = {
            soft: 0,
            tanh: 0,
            hard: 1,
            clip: 1,
            fold: 2,
          }.freeze

          # Live parameters in kernel order: [name, unit], where :seconds
          # values are converted to samples at the running rate.
          PARAMS = [
            [:diffusion_depth, :seconds],
            [:diffusion_rate, :hz],
            [:depth, :seconds],
            [:rate, :hz],
            [:lowpass, :hz],
            [:highpass, :hz],
            [:drive, :plain],
            [:shimmer, :plain],
            [:shimmer_ratio, :plain],
            [:freeze, :plain],
            [:stretch, :plain],
            [:crush, :plain],
            [:duck, :plain],
            [:gate, :plain],
            [:threshold, :plain],
            [:decay_power, :plain], # (see #decay_power=)
          ].freeze
          DECAY_POWER = PARAMS.index { |n, _| n == :decay_power }

          # The delays, gains, and mixing of a reverb network, all in
          # seconds or plain numbers so a new sample rate rebuilds the same
          # network.
          #
          # +:diffusion+ - an Array of stages, each a Hash with :delays
          #                (seconds per line), :polarity (+1/-1 per line),
          #                :order (the shuffle: stage output k is matrix
          #                output order[k]).
          # +:taps+ - FDN output tap delays (seconds per line), or nil for no
          #           feedback network.
          # +:loop_extra+ - seconds added to each loop beyond its tap.
          # +:gains+ - loop gain per line.
          # +:normal+ - unit normal of the Householder reflection.
          # +:order+ - FDN shuffle (line i's input is reflection output
          #            order[i]).
          # +:input_gains+ - gain per line for the inputs.
          # +:damping+ - per-line one-pole lowpass coefficients (from
          #              Reverb#damping_coefficients) or nil.
          # +:damping_jot+ - true if they are Jot's design.
          Layout = Struct.new(:lines, :diffusion, :taps, :loop_extra, :gains, :normal, :order, :input_gains, :damping, :damping_jot, keyword_init: true)

          # Modulation settings for one stage group: +:shape+ (a SHAPES
          # key), per-line rate multipliers and start phases.
          Modulation = Struct.new(:shape, :rate_scales, :phases, :max_depth, keyword_init: true)

          # Frequency shifter settings (Reverb#initialize's +:shift:+ and
          # +:diffusion_shift:+): the +amounts+ (Hz: numbers or GraphNodes,
          # read per sample like PARAMS), the index of the amount each line
          # reads (+from+), and signed per-line multipliers (+scales+), for
          # the feedback lines (+:scales:+) and the diffusion lines
          # (+:diffusion_scales:+, stage by stage), the DC drain's cutoff
          # in Hz (+:drain:+, 0 for none), and the bass cut in Hz
          # (+:low_cut:+, 0 or nil for none: everything shifts).
          # +:low_always+ true runs the cut in every pass, shifting or not
          # (Reverb#initialize's +:low_cut:+).
          Shift = Struct.new(:amounts, :from, :scales, :diffusion_amounts, :diffusion_from, :diffusion_scales,
                             :drain, :low_cut, :low_always, keyword_init: true)

          # The shifters' top drain (fast_reverb.c's shift_top): a cookbook
          # lowpass at SHIFT_TOP Hz (at most SHIFT_TOP_RATIO of the sample
          # rate), quality SHIFT_TOP_Q, in every feedback line while a shift
          # runs: flat to -0.05 dB at 18 kHz, -3 dB at 22 kHz, -12 dB at
          # 23 kHz (48 kHz), where the Hilbert network's sidebands overlap.
          SHIFT_TOP = 22000.0
          SHIFT_TOP_RATIO = 22000.0 / 48000
          SHIFT_TOP_Q = Math.sqrt(0.5)

          # The time constant (seconds) of the shifters' power guard
          # (fast_reverb.c's shift_guard).
          SHIFT_GUARD = 0.02

          # The shifters' fade in and out (seconds; see fast_reverb.c's
          # struct rev_fade): a nonzero shift fades the shifted reads in over
          # SHIFT_FADE; a shift back at 0 for SHIFT_HOLD fades them out.
          SHIFT_FADE = 0.01
          SHIFT_HOLD = 0.05

          # The bass cut's highpass quality (fast_reverb.c's shift_low: a
          # cookbook highpass at the Shift's +:low_cut:+, 12 dB/octave,
          # faded in with the shift).
          SHIFT_LOW_CUT_Q = Math.sqrt(0.5)

          # Frozen shifted loops hold their level (fast_reverb.c's frozen
          # hold): SHIFT_HOLD_WAIT seconds after freeze reaches 1 with a
          # shift running, the loop's level is the reference; the makeup
          # gain then closes the gap over about SHIFT_HOLD_TIME (its
          # exponent per pass from the mean loop length, at most
          # SHIFT_HOLD_RATE_MAX), at most SHIFT_HOLD_BOOST either way, and a
          # soft limiter keeps every line under SHIFT_HOLD_LIMIT (unchanged
          # up to half of it).
          SHIFT_HOLD_WAIT = 0.06
          SHIFT_HOLD_TIME = 0.5
          SHIFT_HOLD_RATE_MAX = 0.1
          SHIFT_HOLD_BOOST = 10.0 ** (1.0 / 20)
          SHIFT_HOLD_LIMIT = 1.0

          attr_reader :layout, :sample_rate

          # +layout+ - a Layout.
          # +params+ - a Hash of PARAMS names to numbers or GraphNodes.
          # +diffusion_mod+, +feedback_mod+ - Modulation settings or nil.
          # +drive_mode+ - a DRIVE_MODES key.
          # +shimmer_window+ - the shimmer's grain length in seconds.
          # +max_stretch+ - the largest +:stretch+ the lines are sized for.
          # +seed+ - seeds the random LFO targets.
          # +dynamics+ - true to run the ducking and gate stage (+:duck:+,
          #              +:gate:+, +:threshold:+).
          # +shift+ - a Shift (frequency shift amounts, which line reads
          #           which, per-line scales, the DC drain) or nil for no
          #           shift.
          def initialize(layout:, params:, sample_rate:, diffusion_mod: nil, feedback_mod: nil, drive_mode: :soft, shimmer_window: 0.05, max_stretch: 1, seed: 0, dynamics: false, shift: nil)
            @layout = layout
            @diffusion_mod = diffusion_mod
            @feedback_mod = feedback_mod
            @drive_mode = DRIVE_MODES.fetch(drive_mode) { raise ArgumentError, "Unknown drive mode #{drive_mode.inspect} (#{DRIVE_MODES.keys.join(', ')})" }
            @shimmer_window = shimmer_window
            @max_stretch = max_stretch.to_f
            @seed = seed
            @dynamics = dynamics
            sn = layout.lines * layout.diffusion.length
            @shift = shift || Shift.new(
              amounts: [0.0], from: Array.new(layout.lines, 0), scales: Array.new(layout.lines, 1.0),
              diffusion_amounts: [0.0], diffusion_from: Array.new(sn, 0), diffusion_scales: Array.new(sn, 1.0),
              drain: FrequencyShifter::DC_CUTOFF
            )

            # (the shift amounts follow PARAMS, as the kernel takes them)
            @param_names = PARAMS.map(&:first) + amount_names(:shift, @shift.amounts) + amount_names(:diffusion_shift, @shift.diffusion_amounts)
            params = { decay_power: 1.0 }.merge(params)
            @params = PARAMS.map { |name, _| params[name] } + @shift.amounts + @shift.diffusion_amounts
            @samplers = @params.map { |p| p.is_a?(GraphNode) ? p.get_sampler : p }
            @param_values = Array.new(@samplers.length) # (reused by #process)
            @outputs = []
            @held_decay = nil # (see #hold_decay)

            self.sample_rate = sample_rate
          end

          # Another ducking amount (dB of reduction) from the next block on.
          def duck=(db)
            @samplers[PARAMS.index { |n, _| n == :duck }] = db
          end

          # Has every line decay +power+ (a number or a node) times as fast as
          # built, its gain raised to it: 2 halves the reverb time, 1 plays the
          # gains as built.  With per-line damping the high end keeps its share.
          def decay_power=(power)
            @samplers[DECAY_POWER] = power.is_a?(GraphNode) ? power.get_sampler : power
          end

          # Keeps the lines decaying as in the last block, whatever #decay_power=
          # gives, until #release_decay.
          def hold_decay
            v = @param_values[DECAY_POWER]
            @held_decay = v.is_a?(Numeric) || v.nil? ? v : v[-1]
          end

          def release_decay = @held_decay = nil

          # Live parameters that are GraphNodes, for graph traversal.
          def sources
            @param_names.each_with_index.map { |name, idx| [name, @samplers[idx]] }.select { |_, v| v.is_a?(GraphNode) }.to_h
          end

          # Rebuilds the kernel at +rate+ (the network starts silent).
          def sample_rate=(rate)
            @sample_rate = rate.to_f
            @samplers.each do |s|
              s.sample_rate = @sample_rate if s.respond_to?(:sample_rate=) && s.respond_to?(:sample_rate) && s.sample_rate != @sample_rate
            end
            @kernel_config = kernel_config
            @kernel = Kernels.reverb_network.new(@kernel_config)
          end

          # The kernel's config Hash (see fast_reverb.c).
          def kernel_config
            rate = @sample_rate
            n = @layout.lines
            stages = @layout.diffusion
            dmod = @diffusion_mod
            fmod = @feedback_mod
            dmax = dmod ? dmod.max_depth * rate : 0
            fmax = fmod ? fmod.max_depth * rate : 0
            taps = @layout.taps ? @layout.taps.map { |s| (s * rate).round } : Array.new(n, 0)
            extra = (@layout.loop_extra * rate).round
            loops = taps.map { |t| t + extra }
            window = (@shimmer_window * rate).round.clamp(4, nil)

            {
              lines: n,
              stages: stages.length,
              sample_rate: rate,
              feedback: !@layout.taps.nil?,
              seed: @seed & 0xFFFF_FFFF_FFFF_FFFF,
              diff_scale: 1.0 / Math.sqrt(n),
              diff_mod: !dmod.nil?,
              fdn_mod: !fmod.nil?,
              diff_shape: dmod ? SHAPES.fetch(dmod.shape) : 0,
              fdn_shape: fmod ? SHAPES.fetch(fmod.shape) : 0,
              drive_mode: @drive_mode,
              shimmer_window: window,
              in_gain: @layout.input_gains,
              diff_delay: stages.flat_map { |st| st[:delays].map { |s| (s * rate).round.to_f } },
              diff_polarity: stages.flat_map { |st| st[:polarity].map(&:to_f) },
              diff_order: stages.flat_map { |st| st[:order] },
              diff_capacity: stages.flat_map { |st| st[:delays].map { |s| (s * rate).round + 2 * dmax + 8 } },
              tap: taps.map(&:to_f),
              loop: loops.map(&:to_f),
              gain: @layout.gains.map(&:to_f),
              normal: @layout.normal.map(&:to_f),
              order: @layout.order,
              fdn_capacity: loops.zip(taps).map { |l, t| [l, t].max * @max_stretch + fmax + window + 8 },
              damp_coeffs: @layout.damping&.map(&:to_f),
              damp_jot: !!@layout.damping_jot,
              diff_rate_scale: dmod ? dmod.rate_scales : Array.new(n * stages.length, 1.0),
              diff_phase: dmod ? dmod.phases : Array.new(n * stages.length, 0.0),
              fdn_rate_scale: fmod ? fmod.rate_scales : Array.new(n, 1.0),
              fdn_phase: fmod ? fmod.phases : Array.new(n, 0.0),
              shimmer_phase: Array.new(n) { |i| i.to_f / n },
              dynamics: @dynamics,
              shift_coeffs: Filter::HilbertIIR.new(sample_rate: rate).allpass_coefficients.to_a,
              shift_amounts: @shift.amounts.length,
              diff_shift_amounts: @shift.diffusion_amounts.length,
              shift_from: @shift.from,
              diff_shift_from: @shift.diffusion_from,
              shift_scale: @shift.scales.map(&:to_f),
              diff_shift_scale: @shift.diffusion_scales.map(&:to_f),
              shift_drain: @shift.drain.to_f,
              shift_top: shift_top(rate),
              shift_low: shift_low(rate),
              low_hz: @shift.low_cut.to_f,
              low_always: !!@shift.low_always,
              shift_hold_boost: SHIFT_HOLD_BOOST,
              shift_hold_limit: SHIFT_HOLD_LIMIT,
              shift_hold_rate: [0.5 * loops.sum / loops.length / rate / SHIFT_HOLD_TIME, SHIFT_HOLD_RATE_MAX].min,
              shift_hold_wait: (SHIFT_HOLD_WAIT * rate).round.clamp(1, nil),
              shift_guard: SHIFT_GUARD,
              shift_fade: (SHIFT_FADE * rate).round.clamp(1, nil),
              shift_hold: (SHIFT_HOLD * rate).round,
            }
          end

          # Source names for shift +amounts+: +name+, or +name+_1, _2, ... for
          # an Array's.
          def amount_names(name, amounts)
            return [name] if amounts.length == 1

            amounts.each_index.map { |i| :"#{name}_#{i + 1}" }
          end

          # The top drain's coefficients at +rate+ (see SHIFT_TOP).
          def shift_top(rate)
            f = Filter::Cookbook.new(:lowpass, rate, [SHIFT_TOP, SHIFT_TOP_RATIO * rate].min, quality: SHIFT_TOP_Q)
            [f.b0, f.b1, f.b2, f.a1, f.a2].map(&:to_f)
          end

          # The bass cut's highpass coefficients at +rate+ (see
          # SHIFT_LOW_CUT_Q), or none.
          def shift_low(rate)
            hz = @shift.low_cut.to_f
            return [] unless hz > 0

            f = Filter::Cookbook.new(:highpass, rate, [hz, 0.45 * rate].min, quality: SHIFT_LOW_CUT_Q)
            [f.b0, f.b1, f.b2, f.a1, f.a2].map(&:to_f)
          end

          # Runs +count+ samples of +inputs+ (one signal per line: a
          # Numeric or an NArray) through the network.  Returns one reused
          # SFloat buffer per line, or nil if a parameter node ended.
          def process(inputs, count)
            # (a reused Array, no Enumerator: this runs every buffer)
            params = @param_values
            idx = 0
            while idx < @samplers.length
              s = @samplers[idx]
              if s.is_a?(GraphNode)
                v = s.sample(count)
                return nil if v.nil?

                # (a knob or Constant at rest plays as the number it holds:
                # Held; one in seconds becomes samples below)
                if v.length >= count && (held = Held.exact_value(s))
                  params[idx] = held.to_f
                  idx += 1
                  next
                end

                v = MB::M.zpad(v, count) if v.length < count
                params[idx] = idx < PARAMS.length && PARAMS[idx][1] == :seconds ? v * @sample_rate : v
              else
                params[idx] = s
              end
              idx += 1
            end
            idx = -1
            while (idx += 1) < PARAMS.length # (no each_with_index: an imemo a call)
              params[idx] = params[idx] * @sample_rate if PARAMS[idx][1] == :seconds && params[idx].is_a?(Numeric)
            end

            params[DECAY_POWER] = @held_decay if @held_decay

            if @outputs.empty? || @outputs[0].length != count
              @outputs = Array.new(@layout.lines) { Numo::SFloat.zeros(count) }
            end

            @kernel.process(inputs, @outputs, params, count)
          end

          # Samples processed since the kernel was built.
          def position
            @kernel.position
          end

          # Swaps kernels (every line, modulation phase, and smoother of the
          # network) with network +other+, built from the same kernel
          # config: Reverb#carry_adopt.
          def swap_kernel(other)
            raise ArgumentError, 'Reverb networks swap kernels only with the same kernel config' unless other.config == @kernel_config

            NodeTraits.swap_ivars(self, other, KERNEL_IVARS)
            self
          end

          KERNEL_IVARS = %i[@kernel].freeze

          # The kernel's config (see #kernel_config) as built.
          def config
            @kernel_config
          end

          # The kernel's LFO values ([diffusion, feedback]).
          def lfo_values
            @kernel.lfo_values
          end
        end
      end
    end
  end
end
