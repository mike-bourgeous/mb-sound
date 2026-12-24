module MB
  module Sound
    class Filter
      # A 4-pole resonant lowpass in the style of the CEM3379 (the SQ-80's
      # voice chip) and CEM3320: four one-pole OTA-C stages in a cascade with
      # resonance feedback around them, simulated with zero-delay feedback
      # (trapezoidal integrators, the loop solved in closed form).  The kernel
      # is MB::Sound::FastFilter.four_pole (the fast_filter extension), with
      # an exact Ruby mirror in .process_ruby.
      #
      # Most code uses GraphNode#lp4 (alias #four_pole), which takes nodes
      # for the cutoff and resonance; this object filters buffers directly
      # and holds the state.
      #
      # Behavior (measured; see the specs):
      # - 24 dB/octave.  +tuning: :musical+ (default since 2026-10-17; see
      #   Tuning): -6 dB at the cutoff without resonance, and the resonant
      #   peak at the cutoff once it stands 6 dB over the passband
      #   (resonance 0.29 up on the :db curve), for every +mode+.
      #   +tuning: :hardware+: the stages' frequency is the cutoff, so -12 dB
      #   there without resonance and the peak below it (782 Hz at
      #   resonance 0.3 for a 1 kHz cutoff, 917 at 0.5, 990 at 0.9).  The
      #   descriptions below give the hardware tuning's frequencies.
      # - +resonance+ 0..1 sets the loop gain k = curve(resonance) × #k_max.
      #   By default #k_max is MAX_K (3.9, just below the oscillation edge
      #   at 4), so like the SQ-80 the filter rings but never self-oscillates
      #   (peak about +37 dB over the passband at full resonance).
      # - +resonance_curve: :db+ (default) makes the gain at the cutoff rise
      #   linearly in dB, -12 dB at 0 to +33.8 dB at 1 (.resonance_curve; the
      #   resonant peak about +2.7, +14.5, +27.8, +37 dB at 0.2, 0.5, 0.8,
      #   1); :linear is k = resonance × #k_max (+7.5 dB at 0.5, +16.8 at
      #   0.8).  .db_resonance converts a :linear value to the :db value
      #   with the same sound (0.5 -> 0.33, 0.75 -> 0.51, 0.9 -> 0.68).
      #   .quality_to_resonance maps a 2-pole Q to the resonance with
      #   the same gain at the cutoff (GraphNode#lp4's +quality:+).
      # - Passband compensation (+compensation:+, default 0.375 like the
      #   CEM3379): full resonance loses about 6 dB of bass instead of 12.
      #   0 gives a classic Moog-style bass loss.
      # - +self_oscillate: true+ gives the resonance its own curve, the same
      #   for both resonance curves (.self_oscillate_gain), so the knob
      #   behaves like a classic synth's emphasis knob: the bottom 90%
      #   (SELF_OSCILLATE_ONSET) is the chosen resonance curve, compressed so
      #   it reaches the oscillation edge k = 4 at 0.9 (ringing grows to a
      #   long, singing tone near the top of that range); above 0.9 the
      #   filter oscillates, and the rest of the knob is "how much": k rises
      #   from 4 to #k_max = SELF_OSCILLATE_K (5) as the square of the
      #   distance above the onset, so the oscillation's amplitude (about
      #   proportional to sqrt(k - 4)) grows roughly linearly from nothing
      #   at 0.9 to about 0.22 peak at 1 (with drive 1; louder with lower
      #   drive), and it starts faster and pushes the input harder as the
      #   knob rises.  It also turns on the drive (1.0 unless given), whose
      #   saturation sets the amplitude.  (Until 2026-10-07 it raised k_max
      #   to 4.3 on the normal curves: oscillation from 0.74 on the dB
      #   curve, 0.93 linear, and only -20 dB at the top.)
      # - +drive:+ (nil or 0 for linear) is the saturation amount: more
      #   drive adds saturation at about the same level.  The saturator is
      #   tanh(drive × v) / drive (unity gain for small signals, saturating
      #   above about 1 / drive), and except with :feedback drive the
      #   output gets a makeup gain (.drive_makeup: 1 up to drive 1, then
      #   rising to +13.7 dB at 16), so a saw at -6 dBFS keeps its level
      #   within about 1 dB from drive 0 to 16 (2026-12-20; before, the
      #   level fell as 1 / drive: -13.6 dB at 16).  A quieter or denser
      #   input still comes out about as loud as that saw once it is
      #   saturated (a chord at the same peak up to +3.9 dB at 16).
      #   +drive_makeup: false+ is the falling level (the SQ-80 voice keeps
      #   it).  +drive_mode:+ says where: :output (default since
      #   2026-12-23, DEFAULT_DRIVE_MODE) on the filter's output, the
      #   ladder linear, so the resonance survives and the new harmonics
      #   sit above the cutoff; it is antialiased (.tanh_mean), so high
      #   notes stay clean at high drive; a self-oscillating loop
      #   saturates at drive 1 as :input's does, so it keeps its level.
      #   :input (the default before) on the cascade's input, which squares
      #   off a loud saw and collapses the resonant peak, and aliases on
      #   high notes; :stages in every OTA stage (and the input), as
      #   each stage's drive current saturates; :feedback only on the
      #   resonance feedback (y4 - c x; +clip: :soft+ tanh or :hard, a clamp
      #   with a short knee), so the passband stays clean while the
      #   resonance clips and buzzes (the Korg MS-20's diode-clipper idea on
      #   this 4-pole; not an MS-20 filter emulation).  :stages and
      #   :feedback default to drive 1.  :bias (a prototype, 2026-12-20) is
      #   :input with the saturator's zero moved by DRIVE_BIAS (asymmetric,
      #   so a clipped saw keeps its even harmonics), the rectified DC
      #   blocked at 5 Hz on the output.  :output and :bias keep a sixth
      #   state element (the last output, the DC).  Measurements and renders:
      #   `README.md` in the private Bench set four_pole (round 2).
      # - +mode:+ picks an output tap mix (Oberheim Xpander style): :lp4
      #   (default), :lp2, :bp2, :bp4, :hp2, :hp4.  Compensation only
      #   applies to the lowpass modes.
      # - +mode: :diode+ is a TB-303-style diode ladder instead of the OTA
      #   cascade (MB::Sound::FastFilter.diode_ladder; mirror
      #   .diode_process_ruby): four stages that load their neighbors, so
      #   the poles spread, oscillating at loop gain 18.39 (DIODE_EDGE_K)
      #   instead of 4.  The same knobs: the resonance 0..1 sits the same
      #   distance from oscillation as lp4's (curves scaled by DIODE_SCALE;
      #   the :db curve makes the gain at the peak frequency rise from
      #   -25.3 dB at 0 to +32.3 dB at 1, linear in dB), +self_oscillate:+
      #   has the same onset and rise, and compensation and drive work
      #   alike (:input or :feedback).
      # - With the musical tuning the diode ladder's cutoff means what lp4's
      #   does (its own response: -6 dB without resonance, the peak on the
      #   cutoff from resonance 0.41 up), and +normalize: true+ matches its
      #   bass (.diode_compensation) and saturation (.diode_headroom) to
      #   lp4's.  With the hardware tuning:
      # - +normalize: true+ (default; diode only, user decision 2026-10-09:
      #   easy switching over hardware fidelity) matches the diode ladder to
      #   lp4 at the same settings.  Cutoff: the stages' frequency is raised
      #   by .diode_cutoff_scale (2.86 without resonance, 2.14 at resonance
      #   0.2, 1.65 at 0.3, 1.06 at 0.6, 1 at the oscillation edge), so
      #   without resonance the response falls 12 dB below DC at lp4's
      #   frequency (-12 dB at the cutoff, -3 dB at 0.28 × the cutoff
      #   against lp4's 0.43; slopes about 8, 11, 16, 21 dB/octave over the
      #   first four octaves, against 16, 21, 24), and from resonance 0.3 up
      #   the resonant peak is at lp4's frequency, reaching the cutoff as
      #   the resonance rises (self-oscillation exactly at it).  Bass: the
      #   compensation is replaced by .diode_compensation, so the DC gain
      #   is lp4's at every resonance.  Level: the :input drive's saturator
      #   gets .diode_headroom
      #   (up to DIODE_SCALE near the edge), since the ladder passes 1 /
      #   18.39 of the loop's input at the resonant frequency where lp4
      #   passes 1 / 4, so self-oscillation and saturated ringing reach
      #   lp4's levels (:feedback drive already does).  It costs nothing
      #   per sample for constant parameters and ~10-20% more per changing
      #   resonance value.  +normalize: false+ is the round-1 ladder: the
      #   resonant peak at the cutoff at every resonance (-25 dB there
      #   without resonance, about 1.5-2 octaves darker than lp4) and
      #   self-oscillation 13 dB below lp4's.
      class FourPole < Filter
        node_traits memory: :short

        # Loop gain at full resonance by default (no self-oscillation).
        MAX_K = 3.9

        # Loop gain at full resonance with +self_oscillate: true+ (see
        # .self_oscillate_gain).
        SELF_OSCILLATE_K = 5.0

        # The resonance where a +self_oscillate: true+ filter starts
        # oscillating, and the loop gain there (the oscillation edge).
        SELF_OSCILLATE_ONSET = 0.9
        SELF_OSCILLATE_EDGE = 4.0

        # The CEM3379's passband compensation (6 dB bass loss at k = 4).
        COMPENSATION = 0.375

        # The level whose saturation the drive's makeup undoes (see
        # .drive_makeup; fast_filter's FP_DRIVE_MAKEUP_LEVEL), fitted so a
        # 110 Hz saw at -6 dBFS through lp4(1200) keeps its level.
        DRIVE_MAKEUP_LEVEL = 0.31

        # Lowest cutoff in Hz, and highest as a fraction of the sample rate
        # (the kernel clamps to these).
        MIN_CUTOFF = 1.0

        # The least drive a live drive node gives where the filter needs
        # saturation (self-oscillation, drive_mode :stages or :feedback,
        # whose number 0 means drive 1): -24 dB, the bottom of the drive
        # knobs' range (Param's names table; delays-2).
        MIN_LIVE_DRIVE = 10.0**(-24 / 20.0)
        MAX_CUTOFF_RATIO = 0.49

        # With +self_oscillate: true+, the first integrator starts (and
        # resets) this far from rest, like the noise that starts a real
        # filter oscillating; silence would otherwise stay silent.
        SELF_OSCILLATE_SEED = 1e-4

        # States smaller than this are flushed to zero after each buffer.
        FLUSH = 1e-30

        # Output gains for the cascade input and the four stage outputs.
        MODES = {
          lp4: [0.0, 0.0, 0.0, 0.0, 1.0],
          lp2: [0.0, 0.0, 1.0, 0.0, 0.0],
          bp2: [0.0, 2.0, -2.0, 0.0, 0.0],
          bp4: [0.0, 0.0, 4.0, -8.0, 4.0],
          hp2: [1.0, -2.0, 1.0, 0.0, 0.0],
          hp4: [1.0, -4.0, 6.0, -4.0, 1.0],
          diode: [0.0, 0.0, 0.0, 0.0, 1.0], # the diode ladder's fourth stage
        }.freeze

        # Modes that use passband compensation by default.
        LOWPASS_MODES = [:lp4, :lp2, :diode].freeze

        # The diode ladder (+mode: :diode+; see fast_filter.c): its
        # oscillation frequency in units of the stages' angular frequency is
        # sqrt(10/7) (DIODE_INV_W180 is the inverse), where the loop
        # oscillates at k = 901/49 (DIODE_EDGE_K); its curves are lp4's
        # scaled by DIODE_SCALE (DIODE_EDGE_K / 4).
        DIODE_INV_W180 = 0.8366600265340756
        DIODE_EDGE_K = 18.387755102040817
        DIODE_INV_EDGE_K = 0.05438401775804661
        DIODE_SCALE = 4.596938775510204

        # The diode ladder's dB curve: its top loop gain (0.975 ×
        # DIODE_EDGE_K) and log2(40 + 39 × DIODE_EDGE_K), the gain ratio at
        # the cutoff between r = 1 and 0 (.diode_resonance_curve).
        DIODE_CURVE_K = 17.928061224489795
        DIODE_CURVE_LOG2_RATIO = 9.564382835097447

        # The diode ladder's cutoff normalization (.diode_cutoff_scale): m0 -
        # 1, where m0 = sqrt(10/7) / w12 and |D(j w12)| = 4 (the ladder
        # alone is -12 dB there, like lp4 at its cutoff), and the fitted
        # rational's coefficients (round 3, 2026-10-09: fitted to put the
        # resonant peak at lp4's frequency from resonance 0.3 up; round 2's
        # 14.4 and 4.85 matched the -12 dB point, darker at 0.1-0.4).
        DIODE_NORM_M0 = 1.8585129771571043
        DIODE_NORM_B = 2.1
        DIODE_NORM_C = 10.6

        # Resonance curves (the kernel's +curve+ argument): :db (default)
        # makes the gain at the cutoff rise linearly in dB; :linear is the
        # loop gain k = resonance × #k_max (round 1).
        RESONANCE_CURVES = { linear: 0, db: 1 }.freeze

        # The kernel's +curve+ argument with +self_oscillate: true+ (see
        # .self_oscillate_gain), by resonance curve.
        SELF_OSCILLATE_CURVES = { linear: 2, db: 3 }.freeze

        # Drive modes (the kernel's +drive_mode+): where the saturation is.
        DRIVE_MODES = { input: 0, stages: 1, feedback: 2, output: 3, bias: 4 }.freeze

        # Where a drive saturates when nothing says (the maintainer,
        # 2026-12-22: "I think I want the positive drive arrangement for
        # both diode and lp4 (the output instead of input)"; it was :input
        # before; see .default_drive_mode).
        DEFAULT_DRIVE_MODE = :output

        # Drive modes whose filter needs saturation, so they default to
        # drive 1 (and a live drive keeps at least MIN_LIVE_DRIVE).
        SATURATING_DRIVE_MODES = [:stages, :feedback].freeze

        # drive_mode :bias's bias (in signal units, before the drive) and
        # its DC blocker's angular frequency (5 Hz; mb_four_pole.h's
        # FP_DRIVE_BIAS_AMOUNT and FP_DC_BLOCK_W).
        DRIVE_BIAS = 0.1
        DC_BLOCK_W = 2.0 * Math::PI * 5.0

        # Cutoff tunings (see FourPole::Tuning): :musical (default) keeps the
        # cutoff at the -6 dB edge without resonance and on the resonant
        # peak with it; :hardware is the frequency the filter would
        # oscillate at (the behavior until 2026-10-17).
        TUNINGS = [:musical, :hardware].freeze

        # Clipper shapes for +drive_mode: :feedback+.
        CLIPS = { soft: 0, hard: 1 }.freeze

        # The dB curve's top loop gain, and log2(4 (1 + k) / (4 - k)) there
        # (log2(196): the gain ratio at the cutoff between r = 1 and 0).
        CURVE_K = 3.9
        CURVE_LOG2_RATIO = 7.6147098441152083
        LN2 = 0.69314718055994529

        # 1 / i! for i = 0..13: the kernel's Taylor series for 2^y.
        EXP_TAYLOR = [
          1.0, 1.0, 0.5, 0.16666666666666666, 0.041666666666666664, 0.0083333333333333332,
          0.0013888888888888889, 0.00019841269841269841, 2.4801587301587302e-05,
          2.7557319223985893e-06, 2.7557319223985888e-07, 2.505210838544172e-08,
          2.08767569878681e-09, 1.6059043836821613e-10,
        ].freeze

        attr_reader :sample_rate, :cutoff, :resonance, :mode, :drive, :compensation, :k_max,
          :resonance_curve, :drive_mode, :clip, :tuning

        # Whether :input and :stages drive gets its output makeup (about the
        # same level at every drive; see .drive_makeup).  False: the level
        # falls as 1 / drive (the SQ-80 voice).
        def drive_makeup? = @drive_makeup

        # Creates a filter at +cutoff+ Hz with +resonance+ 0..1 (see the
        # class description for the options).
        def initialize(
          cutoff: 1000.0, resonance: 0.0, mode: :lp4, drive: nil, self_oscillate: false, compensation: nil,
          resonance_curve: :db, drive_mode: nil, clip: :soft, normalize: true, tuning: :musical, drive_makeup: true,
          sample_rate: 48000
        )
          raise ArgumentError, "Unknown four-pole mode #{mode.inspect} (use one of #{MODES.keys.join(', ')})" unless MODES.include?(mode)
          raise ArgumentError, "Unknown resonance curve #{resonance_curve.inspect} (use :db or :linear)" unless RESONANCE_CURVES.include?(resonance_curve)
          drive_mode = self.class.drive_mode_value(drive_mode || self.class.default_drive_mode)
          raise ArgumentError, "Unknown clip #{clip.inspect} (use :soft or :hard)" unless CLIPS.include?(clip)
          raise ArgumentError, 'clip: only applies to drive_mode: :feedback' if clip != :soft && drive_mode != :feedback
          raise ArgumentError, 'The diode ladder takes drive_mode: :input, :feedback, :output, or :bias' if mode == :diode && drive_mode == :stages
          raise ArgumentError, "Unknown tuning #{tuning.inspect} (use :musical or :hardware)" unless TUNINGS.include?(tuning)

          @mode = mode
          @normalize = !!normalize
          @tuning = tuning
          @tuning_number = Tuning.number(mode, tuning)
          @resonance_curve = resonance_curve
          @drive_mode = drive_mode
          @drive_makeup = !!drive_makeup
          @clip = clip
          @self_oscillate = !!self_oscillate
          @k_max = @self_oscillate ? SELF_OSCILLATE_K : MAX_K

          drive = 1.0 if self.class.needs_saturation?(drive_mode, @self_oscillate) && (drive.nil? || drive == 0)
          @drive = drive.nil? || drive == false ? 0.0 : Float(drive)
          raise ArgumentError, "Drive must be a positive number or nil (got #{drive.inspect})" unless @drive >= 0 && @drive.finite?
          @least_drive = @drive > 0 && @drive < 1 ? @drive : 1.0 # (#drive_floor)

          @given_compensation = compensation && Float(compensation)
          @compensation = Float(compensation || self.class.own_compensation(mode))
          @mix = MODES.fetch(mode)

          @sample_rate = sample_rate.to_f
          raise ArgumentError, 'Sample rate must be positive' unless @sample_rate > 0

          self.cutoff = cutoff
          self.resonance = resonance

          @state = [0.0, 0.0, 0.0, 0.0]
          reset(0)
        end

        # True for the diode ladder (+mode: :diode+).
        def diode?
          @mode == :diode
        end

        # True if the diode ladder's cutoff and saturation are matched to
        # lp4's (+normalize: true+, the default; see the class description).
        def normalize?
          @normalize
        end

        # The modes #mode= switches between: lp4's ladder with other mixes of
        # its stages (the diode ladder is another circuit).
        LADDER_MODES = (MODES.keys - [:diode]).freeze

        # Switches to another mix of the same ladder (LADDER_MODES) while
        # it plays: the stages keep their state, and only what is taken
        # from them changes, on one sample, as a synth's filter switch does.
        def mode=(mode)
          raise ArgumentError, "Unknown four-pole mode #{mode.inspect} to switch to (#{LADDER_MODES.map(&:inspect).join(', ')})" unless LADDER_MODES.include?(mode)
          raise ArgumentError, 'The diode ladder has one mode' if diode?

          @mode = mode
          @mix = MODES.fetch(mode)
          @compensation = @given_compensation || self.class.own_compensation(mode)
          @tuning_number = Tuning.number(mode, @tuning)
        end

        # The filter's other settings, each from the next block on, keeping its
        # state (GraphNode::FourPole declares them).
        def drive_mode=(drive_mode)
          raise ArgumentError, "Unknown drive mode #{drive_mode.inspect}" unless DRIVE_MODES.include?(drive_mode)
          raise ArgumentError, 'The diode ladder takes drive_mode: :input, :feedback, :output, or :bias' if diode? && drive_mode == :stages
          @drive_mode = drive_mode
        end

        def clip=(clip)
          raise ArgumentError, "Unknown clip #{clip.inspect} (use :soft or :hard)" unless CLIPS.include?(clip)
          @clip = clip
        end

        def resonance_curve=(curve)
          raise ArgumentError, "Unknown resonance curve #{curve.inspect} (use :db or :linear)" unless RESONANCE_CURVES.include?(curve)
          @resonance_curve = curve
        end

        def tuning=(tuning)
          raise ArgumentError, "Unknown tuning #{tuning.inspect} (use :musical or :hardware)" unless TUNINGS.include?(tuning)
          @tuning = tuning
          @tuning_number = Tuning.number(@mode, tuning)
        end

        def self_oscillate=(on)
          @self_oscillate = !!on
          @k_max = @self_oscillate ? SELF_OSCILLATE_K : MAX_K
        end

        # (nil for the mode's own)
        def compensation=(share)
          @given_compensation = share && Float(share)
          @compensation = @given_compensation || self.class.own_compensation(@mode)
        end

        # The compensation of a filter of +mode+ whose call gives none.
        def self.own_compensation(mode) = LOWPASS_MODES.include?(mode) ? COMPENSATION : 0.0

        attr_writer :normalize, :drive_makeup

        # A drive that turns, as this filter plays it now: where it needs
        # saturation a 0 is the 1 a number 0 means, and nothing is below
        # MIN_LIVE_DRIVE.  Where it self-oscillates nothing is below 1 (or
        # what the code gave, if that is less): the note it sings rises as
        # the saturation leaves it, to 27 dB up, and 0 would drop it back.
        # +d+ is a number or a block.
        def drive_floor(d)
          return d unless self.class.needs_saturation?(@drive_mode, @self_oscillate)
          least = @self_oscillate ? @least_drive : MIN_LIVE_DRIVE
          return d == 0 && !@self_oscillate ? 1.0 : MB::M.max(d, least) if d.is_a?(Numeric)
          d.clip(least, nil)
        end

        # Whether the resonance may reach self-oscillation.
        def self_oscillate?
          @self_oscillate
        end

        # Sets the drive (a number at least 0; 0 linear).
        def drive=(d)
          d = Float(d)
          raise ArgumentError, "Drive must be a positive number or nil (got #{d.inspect})" unless d >= 0 && d.finite?
          @drive = d
        end

        # Sets the cutoff used by #process (Hz).
        def cutoff=(hz)
          @cutoff = Float(hz)
        end

        # Sets the resonance used by #process (0..1).
        def resonance=(r)
          @resonance = Float(r)
        end

        # Changes the sample rate (the state is kept).
        def sample_rate=(rate)
          raise ArgumentError, 'Sample rate must be positive' unless rate.to_f > 0
          @sample_rate = rate.to_f
        end

        # Filters +samples+ (an NArray) with the current #cutoff and
        # #resonance, returning a new SFloat (or +samples+ itself, filtered in
        # place, if it is an inplace SFloat).
        def process(samples)
          dynamic_process(samples, cutoff: @cutoff, resonance: @resonance)
        end

        # Filters +samples+ with +cutoff+ and +resonance+ given as numbers or
        # NArrays of the same length (read per sample).  +drive+ (default
        # the filter's #drive) may be an NArray too: a live drive read per
        # sample (GraphNode::FourPole's drive node; delays-2).
        def dynamic_process(samples, cutoff:, resonance:, drive: @drive)
          samples = samples.real if samples.is_a?(Numo::SComplex) || samples.is_a?(Numo::DComplex)
          drive = drive.real if drive.is_a?(Numo::SComplex) || drive.is_a?(Numo::DComplex)
          out = if diode?
                  Kernels.diode_ladder(samples, cutoff, resonance, @state, @sample_rate, @k_max, @compensation, drive, *kernel_options, diode_normalize, @tuning_number, drive_falls)
                else
                  Kernels.four_pole(samples, cutoff, resonance, @state, @sample_rate, @k_max, @compensation, drive, @mix, *kernel_options, @tuning_number, drive_falls)
                end
          remember(cutoff, resonance)
          out
        end

        # Sets the state as if +value+ had been the input for a long time
        # (the steady state of the linear filter at the last resonance).
        def reset(value = 0)
          value = value.to_f
          k = loop_gain
          # Every stage holds the lowpass level, whatever the output mix
          dc = value * (1.0 + passband_compensation(k) * k) / (1.0 + k)
          @state = [dc, dc, dc, dc]
          @state[0] += SELF_OSCILLATE_SEED if @self_oscillate
          # (:bias's DC blocker settles on the steady output, :output's
          # last output is it, after the flush grid count)
          @state.push(0.0, dc * @mix.sum) if %i[output bias].include?(@drive_mode)
          self
        end

        # A copy of the integrator states (for specs and debugging).
        def state
          @state.dup
        end

        # The linear complex response at +omega+ (radians per sample; a
        # number or NArray) for the current cutoff and resonance (no drive).
        def response(omega)
          fc = @cutoff.clamp(MIN_CUTOFF, @sample_rate * MAX_CUTOFF_RATIO)
          g = Math.tan(Math::PI * fc / @sample_rate)
          k = loop_gain
          z1 = omega.is_a?(Numo::NArray) ? Numo::NMath.exp(Numo::DComplex.cast(omega) * -1i) : CMath.exp(-1i * omega)

          if diode?
            # The bilinear transform of (1 + c k) / (D(s) + k), D(s) = s^4 +
            # 7 s^3 + 15 s^2 + 10 s + 1, with s in units of the stages'
            # angular frequency (g = tan(pi fc / rate) / sqrt(10/7))
            scale = if @tuning_number != 0
                      Tuning.scale(@tuning_number, k * DIODE_INV_EDGE_K) * DIODE_INV_W180
                    elsif @normalize
                      self.class.diode_cutoff_scale(k) * DIODE_INV_W180
                    else
                      DIODE_INV_W180
                    end
            s = (1 - z1) / ((1 + z1) * (g * scale))
            return (1 + passband_compensation(k) * k) / ((((s + 7) * s + 15) * s + 10) * s + 1 + k)
          end

          g *= Tuning.scale(@tuning_number, k * 0.25)

          # One TPT stage: g (1 + z^-1) / ((1 + g) - (1 - g) z^-1)
          h = g * (z1 + 1) / ((1 + g) - (1 - g) * z1)
          u = (1 + @compensation * k) / (1 + k * h**4)
          m = @mix
          u * (m[0] + m[1] * h + m[2] * h**2 + m[3] * h**3 + m[4] * h**4)
        end

        # The linear response (#response) as polynomials in z^-1: writes
        # the numerator's five coefficients into +b+ and the denominator's
        # into +a+ (Arrays, lowest power first), H(z) = B(z^-1) / A(z^-1),
        # allocating nothing (the sound-design screen's live filter curve
        # evaluates them through Plot::Response every frame; ui-wave-perf-1).
        # Returns +b+.
        def z_polynomials(b, a)
          fc = @cutoff.clamp(MIN_CUTOFF, @sample_rate * MAX_CUTOFF_RATIO)
          g = Math.tan(Math::PI * fc / @sample_rate)
          k = loop_gain
          i = 0
          while i < 5
            b[i] = 0.0
            a[i] = 0.0
            i += 1
          end

          if diode?
            scale = if @tuning_number != 0
                      Tuning.scale(@tuning_number, k * DIODE_INV_EDGE_K) * DIODE_INV_W180
                    elsif @normalize
                      self.class.diode_cutoff_scale(k) * DIODE_INV_W180
                    else
                      DIODE_INV_W180
                    end
            # s = (1 - z^-1) / (c (1 + z^-1)), c = g scale: times (c (1 + z^-1))^4
            c = g * scale
            Polynomial.add_pq(a, 1.0, 1.0, -1.0, 4, c, c, 0)
            Polynomial.add_pq(a, 7.0, 1.0, -1.0, 3, c, c, 1)
            Polynomial.add_pq(a, 15.0, 1.0, -1.0, 2, c, c, 2)
            Polynomial.add_pq(a, 10.0, 1.0, -1.0, 1, c, c, 3)
            Polynomial.add_pq(a, 1.0 + k, 1.0, -1.0, 0, c, c, 4)
            Polynomial.add_pq(b, 1 + passband_compensation(k) * k, 1.0, -1.0, 0, c, c, 4)
            return b
          end

          g *= Tuning.scale(@tuning_number, k * 0.25)
          # h = q / p, q = g (1 + z^-1), p = (1 + g) - (1 - g) z^-1: times p^4
          p0 = 1 + g
          p1 = g - 1
          Polynomial.add_pq(a, 1.0, p0, p1, 4, g, g, 0)
          Polynomial.add_pq(a, k, p0, p1, 0, g, g, 4)
          u = 1 + @compensation * k
          m = @mix
          Polynomial.add_pq(b, u * m[0], p0, p1, 4, g, g, 0)
          Polynomial.add_pq(b, u * m[1], p0, p1, 3, g, g, 1)
          Polynomial.add_pq(b, u * m[2], p0, p1, 2, g, g, 2)
          Polynomial.add_pq(b, u * m[3], p0, p1, 1, g, g, 3)
          Polynomial.add_pq(b, u * m[4], p0, p1, 0, g, g, 4)
          b
        end

        # Products of first-order polynomials in z^-1, added into
        # coefficient Arrays without allocating (FourPole#z_polynomials).
        module Polynomial
          BINOMIAL = [[1], [1, 1], [1, 2, 1], [1, 3, 3, 1], [1, 4, 6, 4, 1]].freeze

          # Adds +scale+ (p0 + p1 x)^m (q0 + q1 x)^n into +out+ (index =
          # power of x; m + n <= 4).
          def self.add_pq(out, scale, p0, p1, m, q0, q1, n)
            return out if scale == 0
            bm = BINOMIAL[m]
            bn = BINOMIAL[n]
            i = 0
            while i <= m
              pc = bm[i] * p0**(m - i) * p1**i
              j = 0
              while j <= n
                out[i + j] += scale * pc * bn[j] * q0**(n - j) * q1**j
                j += 1
              end
              i += 1
            end
            out
          end
        end

        # The loop gain k for +resonance+ (default: the current #resonance),
        # through the #resonance_curve (or the self-oscillation curve, see
        # .self_oscillate_gain): 0 to #k_max.
        def loop_gain(resonance = @resonance)
          r = resonance.to_f.clamp(0.0, 1.0)
          return self.class.diode_loop_gain(r, resonance_curve_code, @k_max) if diode?

          return self.class.self_oscillate_gain(r, @resonance_curve == :db, @k_max) if @self_oscillate

          r = self.class.resonance_curve(r) if @resonance_curve == :db
          r * @k_max
        end

        # Filters +source+ with this filter in a GraphNode::FourPole at the
        # current cutoff and resonance (used by GraphNode#filter).
        def wrap(source, in_place: false)
          MB::Sound::GraphNode::FourPole.new(source, self, cutoff: @cutoff, resonance: @resonance)
        end

        def to_s
          drive = @drive > 0 ? ", drive #{@drive}#{@drive_mode == DEFAULT_DRIVE_MODE ? '' : " #{@drive_mode}"}#{@clip == :hard ? ' hard' : ''}#{@drive_makeup ? '' : ' falling'}" : ''
          "#{@mode}(#{@cutoff.round(2)} Hz, r=#{@resonance.round(3)}#{@resonance_curve == :linear ? ' linear' : ''}#{drive}#{@self_oscillate ? ', self-osc' : ''}#{@tuning == :musical ? '' : ", #{@tuning} tuning"})"
        end

        # The Ruby mirror of MB::Sound::FastFilter.four_pole: the same
        # arguments, the same operations in the same order, and the same
        # samples (specs check every sample).  Returns a new SFloat (the C
        # version filters an inplace SFloat in place).
        def self.process_ruby(buffer, cutoff, resonance, state, sample_rate, k_max, comp, drive, mix, curve = 0, drive_mode = 0, clip = 0, tuning = 0, drive_falls = 0)
          rate = sample_rate.to_f
          raise ArgumentError, 'Sample rate must be positive and finite' unless rate > 0 && rate.finite?
          k_max = k_max.to_f
          comp = comp.to_f
          drive_arr = drive.is_a?(Numo::NArray) ? drive : nil # (a live drive, read per sample; delays-2)
          drive = drive_arr ? 0.0 : drive.to_f
          raise ArgumentError, 'Filter parameters must be finite (and drive not negative)' unless k_max.finite? && comp.finite? && drive >= 0 && drive.finite?
          raise ArgumentError, 'Resonance curve must be 0 (linear), 1 (dB), 2 (self-oscillating linear), or 3 (self-oscillating dB)' unless [0, 1, 2, 3].include?(curve)
          raise ArgumentError, 'Drive mode must be 0 (input), 1 (stages), 2 (feedback), 3 (output), or 4 (bias)' unless (0..4).include?(drive_mode)
          raise ArgumentError, 'Clip must be 0 (soft) or 1 (hard)' unless [0, 1].include?(clip)
          raise ArgumentError, 'Drive falls must be 0 (makeup) or 1 (falling level)' unless [0, 1].include?(drive_falls)
          raise ArgumentError, 'Four-pole tuning must be 0 (hardware) or 1..6 (musical, by output tap)' unless (0..6).include?(tuning)
          raise ArgumentError, 'Four-pole state must have four elements' unless state.is_a?(Array) && (4..6).cover?(state.length)
          raise ArgumentError, 'Four-pole mix must have five elements' unless mix.is_a?(Array) && mix.length == 5

          m0, m1, m2, m3, m4 = mix.map(&:to_f)
          s0, s1, s2, s3 = state.first(4).map { |v| v = v.to_f; v.finite? ? v : 0.0 }
          fk = SVF.flush_count(state, 4) # (the flush grid; see SVF::FLUSH)
          sdc = dc_state(state, drive_mode)

          data = Numo::SFloat.cast(buffer)
          raise ArgumentError, "Only 1D NArrays may be processed (got #{data.ndim} dimensions)" unless data.ndim == 1
          length = data.length
          out = Numo::SFloat.zeros(length)

          fc_arr = signal_input(cutoff, length, 'Cutoff')
          res_arr = signal_input(resonance, length, 'Resonance')
          fc_scalar = fc_arr ? nil : (cutoff.nil? ? 0.0 : cutoff.to_f)
          res_scalar = res_arr ? nil : (resonance.nil? ? 0.0 : resonance.to_f)
          drive_arr = signal_input(drive_arr, length, 'Drive') if drive_arr

          pi_over_rate = Math::PI / rate
          fc_max = rate * MAX_CUTOFF_RATIO
          inv_drive = drive > 0 ? 1.0 / drive : 0.0
          makeup = kernel_makeup(drive, drive_mode, drive_falls)
          driven = drive > 0
          self_osc = curve >= 2

          last_fc = Float::NAN
          last_res = Float::NAN
          t = 0.0
          scale = 1.0
          g = 0.0
          g_ = 0.0
          g4 = 0.0
          one = 1.0
          k = 0.0
          inv = 1.0
          in_gain = 1.0

          length.times do |i|
            fc = fc_arr ? fc_arr[i] : fc_scalar
            res = res_arr ? res_arr[i] : res_scalar
            if drive_arr
              d = live_drive(drive_arr[i])
              if d != drive
                drive = d
                inv_drive = d > 0 ? 1.0 / d : 0.0
                makeup = kernel_makeup(d, drive_mode, drive_falls)
                driven = d > 0
              end
            end

            if fc != last_fc || res != last_res
              # (NaN != NaN, like C, so NaN inputs recompute every sample)
              new_g = false
              if res != last_res
                last_res = res
                if !(res >= 0.0)
                  res = 0.0
                elsif res > 1.0
                  res = 1.0
                end
                k = lp4_loop_gain(res, curve, k_max)
                in_gain = 1.0 + comp * k
                if tuning != 0
                  scale = Tuning.scale(tuning, k * 0.25)
                  new_g = true
                end
              end

              if fc != last_fc
                last_fc = fc
                if !(fc >= MIN_CUTOFF)
                  fc = MIN_CUTOFF
                elsif fc > fc_max
                  fc = fc_max
                end
                t = tan(fc * pi_over_rate)
                new_g = true
              end

              if new_g
                g = t * scale
                g_ = g / (1.0 + g)
                one = 1.0 - g_
                g2 = g_ * g_
                g4 = g2 * g2
              end

              inv = 1.0 / (1.0 + k * g4)
            end

            x = data[i]
            sum = ((s0 * one * g_ + s1 * one) * g_ + s2 * one) * g_ + s3 * one
            u = (x * in_gain - k * sum) * inv

            ga_ = gb_ = gc_ = gd_ = g_

            if drive_mode == 3
              if self_osc
                # (a self-oscillating loop saturates as :input at drive 1)
                u = tanh(u)
              end
            elsif driven
              if drive_mode == 0
                u = tanh(u * drive) * inv_drive
              elsif drive_mode == 4
                u = (tanh((u + DRIVE_BIAS) * drive) - tanh(DRIVE_BIAS * drive)) * inv_drive
              elsif drive_mode == 2
                r = g4 * u + sum - comp * x
                sec = secant(r * drive, clip)
                kt = k * sec
                u = (x * (1.0 + comp * kt) - kt * sum) / (1.0 + kt * g4)
              else
                p1 = g_ * (u - s0) + s0
                p2 = g_ * (p1 - s1) + s1
                p3 = g_ * (p2 - s2) + s2
                p4 = g_ * (p3 - s3) + s3
                ga = g * secant((u - p1) * drive, 0)
                gb = g * secant((p1 - p2) * drive, 0)
                gc = g * secant((p2 - p3) * drive, 0)
                gd = g * secant((p3 - p4) * drive, 0)
                ga_ = ga / (1.0 + ga)
                gb_ = gb / (1.0 + gb)
                gc_ = gc / (1.0 + gc)
                gd_ = gd / (1.0 + gd)
                sum2 = ((s0 * (1.0 - ga_) * gb_ + s1 * (1.0 - gb_)) * gc_ + s2 * (1.0 - gc_)) * gd_ + s3 * (1.0 - gd_)
                u = (x * in_gain - k * sum2) / (1.0 + k * (ga_ * gb_ * gc_ * gd_))
                u = tanh(u * drive) * inv_drive
              end
            end

            v = ga_ * (u - s0)
            y1 = v + s0
            s0 = y1 + v
            v = gb_ * (y1 - s1)
            y2 = v + s1
            s1 = y2 + v
            v = gc_ * (y2 - s2)
            y3 = v + s2
            s2 = y3 + v
            v = gd_ * (y3 - s3)
            y4 = v + s3
            s3 = y4 + v

            y = m0 * u + m1 * y1 + m2 * y2 + m3 * y3 + m4 * y4
            if drive_mode == 3
              last = sdc
              sdc = y
              y = saturate_output(last, y, drive, inv_drive) if driven
            elsif drive_mode == 4
              sdc += DC_BLOCK_W / rate * (y - sdc)
              y -= sdc
            end
            out[i] = y * makeup

            if (fk += 1) >= SVF::FLUSH_GRID
              fk = 0
              s0 = SVF.flush_value(s0)
              s1 = SVF.flush_value(s1)
              s2 = SVF.flush_value(s2)
              s3 = SVF.flush_value(s3)
              sdc = SVF.flush_value(sdc)
            end
          end

          [s0, s1, s2, s3].each_with_index { |s, j| state[j] = s }
          state[4] = fk.to_f
          state[5] = sdc if drive_mode >= 3

          Kernels.inplace_result(buffer, out)
        end

        # The Ruby mirror of MB::Sound::FastFilter.diode_ladder (the diode
        # ladder, +mode: :diode+): four_pole's arguments without the mix,
        # the same operations in the same order (see fast_filter.c for the
        # model).  Returns a new SFloat.
        def self.diode_process_ruby(buffer, cutoff, resonance, state, sample_rate, k_max, comp, drive, curve = 0, drive_mode = 0, clip = 0, normalize = 1, tuning = 0, drive_falls = 0)
          rate = sample_rate.to_f
          raise ArgumentError, 'Sample rate must be positive and finite' unless rate > 0 && rate.finite?
          k_max = k_max.to_f
          comp = comp.to_f
          drive_arr = drive.is_a?(Numo::NArray) ? drive : nil # (a live drive, read per sample; delays-2)
          drive = drive_arr ? 0.0 : drive.to_f
          raise ArgumentError, 'Filter parameters must be finite (and drive not negative)' unless k_max.finite? && comp.finite? && drive >= 0 && drive.finite?
          raise ArgumentError, 'Resonance curve must be 0 (linear), 1 (dB), 2 (self-oscillating linear), or 3 (self-oscillating dB)' unless [0, 1, 2, 3].include?(curve)
          raise ArgumentError, 'Diode ladder drive mode must be 0 (input), 2 (feedback), 3 (output), or 4 (bias)' unless [0, 2, 3, 4].include?(drive_mode)
          raise ArgumentError, 'Clip must be 0 (soft) or 1 (hard)' unless [0, 1].include?(clip)
          raise ArgumentError, 'Normalize must be 0 (off) or 1 (on)' unless [0, 1].include?(normalize)
          raise ArgumentError, 'Drive falls must be 0 (makeup) or 1 (falling level)' unless [0, 1].include?(drive_falls)
          raise ArgumentError, 'Diode ladder tuning must be 0 (hardware) or 7 (musical)' unless [0, Tuning.number(:diode, :musical)].include?(tuning)
          raise ArgumentError, 'Diode ladder state must have four elements' unless state.is_a?(Array) && (4..6).cover?(state.length)

          s0, s1, s2, s3 = state.first(4).map { |v| v = v.to_f; v.finite? ? v : 0.0 }
          fk = SVF.flush_count(state, 4) # (the flush grid; see SVF::FLUSH)
          sdc = dc_state(state, drive_mode)
          self_osc = curve >= 2

          data = Numo::SFloat.cast(buffer)
          raise ArgumentError, "Only 1D NArrays may be processed (got #{data.ndim} dimensions)" unless data.ndim == 1
          length = data.length
          out = Numo::SFloat.zeros(length)

          fc_arr = signal_input(cutoff, length, 'Cutoff')
          res_arr = signal_input(resonance, length, 'Resonance')
          fc_scalar = fc_arr ? nil : (cutoff.nil? ? 0.0 : cutoff.to_f)
          res_scalar = res_arr ? nil : (resonance.nil? ? 0.0 : resonance.to_f)
          drive_arr = signal_input(drive_arr, length, 'Drive') if drive_arr

          pi_over_rate = Math::PI / rate
          fc_max = rate * MAX_CUTOFF_RATIO
          inv_drive = drive > 0 ? 1.0 / drive : 0.0
          driven = drive > 0

          last_fc = Float::NAN
          last_res = Float::NAN
          t = 0.0
          scale = DIODE_INV_W180
          sat_drive = drive
          sat_inv = inv_drive
          headroom = 1.0
          makeup = kernel_makeup(drive, drive_mode, drive_falls)
          g = 0.0
          r1 = r2 = r3 = r4 = 1.0
          a1 = a2 = a3 = 0.0
          q1 = q2 = q3 = q4 = 0.0
          k = 0.0
          inv = 1.0
          in_gain = 1.0
          dcomp = comp

          length.times do |i|
            fc = fc_arr ? fc_arr[i] : fc_scalar
            res = res_arr ? res_arr[i] : res_scalar
            if drive_arr
              d = live_drive(drive_arr[i])
              if d != drive
                # (mb_dl_drive_update: the saturator with the last headroom)
                drive = d
                inv_drive = d > 0 ? 1.0 / d : 0.0
                driven = d > 0
                if normalize == 1
                  sat_drive = drive / headroom
                  sat_inv = headroom * inv_drive
                else
                  sat_drive = drive
                  sat_inv = inv_drive
                end
                makeup = kernel_makeup(sat_drive, drive_mode, drive_falls)
              end
            end

            if fc != last_fc || res != last_res
              if res != last_res
                last_res = res
                if !(res >= 0.0)
                  res = 0.0
                elsif res > 1.0
                  res = 1.0
                end
                k = diode_loop_gain(res, curve, k_max)
                if normalize == 1
                  dcomp = diode_compensation(k, lp4_loop_gain(res, curve, k_max), comp)
                end
                in_gain = 1.0 + dcomp * k
                if tuning != 0
                  scale = Tuning.scale(tuning, k * DIODE_INV_EDGE_K) * DIODE_INV_W180
                elsif normalize == 1
                  scale = diode_cutoff_scale(k) * DIODE_INV_W180
                end
                if normalize == 1
                  headroom = diode_headroom(k)
                  sat_drive = drive / headroom
                  sat_inv = headroom * inv_drive
                  makeup = kernel_makeup(sat_drive, drive_mode, drive_falls)
                end
              end

              if fc != last_fc
                last_fc = fc
                if !(fc >= MIN_CUTOFF)
                  fc = MIN_CUTOFF
                elsif fc > fc_max
                  fc = fc_max
                end
                t = tan(fc * pi_over_rate)
              end

              g = t * scale
              d = 1.0 + 2.0 * g
              r1 = 1.0 / d
              a1 = g * r1
              r2 = 1.0 / (d - g * a1)
              a2 = g * r2
              r3 = 1.0 / (d - g * a2)
              a3 = g * r3
              r4 = 1.0 / ((1.0 + g) - g * a3)
              q1 = g * r1
              q2 = g * q1 * r2
              q3 = g * q2 * r3
              q4 = g * q3 * r4

              inv = 1.0 / (1.0 + k * q4)
            end

            x = data[i]

            p1 = s0 * r1
            p2 = (s1 + g * p1) * r2
            p3 = (s2 + g * p2) * r3
            p4 = (s3 + g * p3) * r4

            u = (x * in_gain - k * p4) * inv
            if drive_mode == 3
              if self_osc
                # (a self-oscillating loop saturates as :input at drive 1)
                u = tanh(u / headroom) * headroom
              end
            elsif driven
              if drive_mode == 0
                u = tanh(u * sat_drive) * sat_inv
              elsif drive_mode == 4
                u = (tanh((u + DRIVE_BIAS) * sat_drive) - tanh(DRIVE_BIAS * sat_drive)) * sat_inv
              else
                fb = p4 + q4 * u - dcomp * x
                sec = secant(fb * drive, clip) # (not t: that is the prewarped cutoff)
                kt = k * sec
                u = (x * (1.0 + dcomp * kt) - kt * p4) / (1.0 + kt * q4)
              end
            end

            y4 = p4 + q4 * u
            y3 = p3 + q3 * u + a3 * y4
            y2 = p2 + q2 * u + a2 * y3
            y1 = p1 + q1 * u + a1 * y2

            s0 = 2.0 * y1 - s0
            s1 = 2.0 * y2 - s1
            s2 = 2.0 * y3 - s2
            s3 = 2.0 * y4 - s3

            if drive_mode == 3
              last = sdc
              sdc = y4
              y4 = saturate_output(last, y4, sat_drive, sat_inv) if driven
            elsif drive_mode == 4
              sdc += DC_BLOCK_W / rate * (y4 - sdc)
              y4 -= sdc
            end
            out[i] = y4 * makeup

            if (fk += 1) >= SVF::FLUSH_GRID
              fk = 0
              s0 = SVF.flush_value(s0)
              s1 = SVF.flush_value(s1)
              s2 = SVF.flush_value(s2)
              s3 = SVF.flush_value(s3)
              sdc = SVF.flush_value(sdc)
            end
          end

          [s0, s1, s2, s3].each_with_index { |s, j| state[j] = s }
          state[4] = fk.to_f
          state[5] = sdc if drive_mode >= 3

          Kernels.inplace_result(buffer, out)
        end

        # The drive mode of filters made on this thread without a
        # +drive_mode:+: the innermost .with_drive_mode block's, else the
        # building track's (Session::Container#drive_mode: a library sound
        # on a track of a set saved before format 46), else the Session's
        # (Session#drive_mode: a take recorded before), else
        # DEFAULT_DRIVE_MODE.
        def self.default_drive_mode
          mode = given_drive_mode and return mode
          return DEFAULT_DRIVE_MODE unless defined?(MB::Sound::Session)
          (mode = MB::Sound::Session::Container.current&.drive_mode) and return mode
          session = MB::Sound::Session.context&.session
          (session.respond_to?(:drive_mode) && session.drive_mode) || DEFAULT_DRIVE_MODE
        end

        # The innermost .with_drive_mode block's mode on this thread, or nil.
        def self.given_drive_mode = Thread.current[:mb_sound_drive_mode]

        # Gives filters made in the block without a +drive_mode:+ +mode+
        # (:input for what was saved while that was the default).  Returns
        # the block's value.
        def self.with_drive_mode(mode)
          MB::Sound::Internal.with_local(:mb_sound_drive_mode, drive_mode_value(mode)) { yield }
        end

        # +mode+ if it is one of DRIVE_MODES; raises otherwise.
        def self.drive_mode_value(mode)
          return mode if DRIVE_MODES.include?(mode)
          raise ArgumentError, "Unknown drive mode #{mode.inspect} (use :input, :stages, :feedback, :output, or :bias)"
        end

        # Whether a filter with +drive_mode+ (and +self_oscillate+) needs
        # saturation, so a missing drive means 1 (see MIN_LIVE_DRIVE).
        # :output's self-oscillating loop saturates at drive 1 by itself,
        # but a live drive keeps the floor there too (harmless: the floor is
        # near linear).
        def self.needs_saturation?(drive_mode, self_oscillate)
          !!self_oscillate || SATURATING_DRIVE_MODES.include?(drive_mode)
        end

        # A live drive sample as the kernels read it (mb_fp_drive_update):
        # negative, NaN, or infinite values read as 0 (linear).
        def self.live_drive(d)
          !(d >= 0.0) || !d.finite? ? 0.0 : d
        end
        private_class_method :live_drive

        # :output's last output before its saturator, or the :bias DC
        # blocker's state, from a kernel state Array (its sixth element; 0
        # in the other drive modes, which never write it).
        def self.dc_state(state, drive_mode)
          return 0.0 unless drive_mode >= 3 && state.length > 5

          v = state[5].to_f
          v.finite? ? v : 0.0
        end
        private_class_method :dc_state

        # The drive's output makeup (fast_filter's fp_drive_makeup; see the
        # class description's +drive:+): 1 up to drive 1, then
        # (d L / tanh(d L)) (tanh(L) / L) with L = DRIVE_MAKEUP_LEVEL and the
        # kernel's saturator (.tanh), so the level a saw at -6 dBFS loses to
        # the saturator's 1 / drive cap comes back.  Continuous at drive 1
        # (no step where it starts): +0.7 dB at 2, +2.9 at 4, +7.7 at 8,
        # +13.7 at 16.
        def self.drive_makeup(d)
          return 1.0 unless d > 1.0

          dl = d * DRIVE_MAKEUP_LEVEL
          (dl / tanh(dl)) * (tanh(DRIVE_MAKEUP_LEVEL) / DRIVE_MAKEUP_LEVEL)
        end

        # The kernels' makeup for drive +d+ (mb_fp_makeup): 1 for :feedback
        # drive (mode 2) and with +drive_falls+ 1.
        def self.kernel_makeup(d, drive_mode, drive_falls)
          drive_falls == 1 || drive_mode == 2 ? 1.0 : drive_makeup(d)
        end
        private_class_method :kernel_makeup

        # The diode ladder's dB resonance curve: k / DIODE_CURVE_K for
        # resonance +r+ (0..1).  Like .resonance_curve, the gain at the
        # cutoff relative to DC, (1 + k) / (K - k) with K = DIODE_EDGE_K,
        # rises linearly in dB: G = 2^(r log2(757.12)) / K, from -25.3 dB
        # to +32.3 dB, and k = (K G - 1) / (1 + G).
        def self.diode_resonance_curve(r)
          return 0.0 unless r > 0.0
          return 1.0 if r >= 1.0
          e = exp2(r * DIODE_CURVE_LOG2_RATIO)
          (e - 1.0) / ((1.0 + e * DIODE_INV_EDGE_K) * DIODE_CURVE_K)
        end

        # The diode ladder's loop gain for resonance +r+ on kernel curve
        # +curve+ (0..3) with lp4's +k_max+: lp4's curves (the dB curve
        # replaced by .diode_resonance_curve) times DIODE_SCALE.
        def self.diode_loop_gain(r, curve, k_max)
          case curve
          when 1 then diode_resonance_curve(r) * k_max * DIODE_SCALE
          when 2 then self_oscillate_gain(r, false, k_max) * DIODE_SCALE
          when 3
            if r <= SELF_OSCILLATE_ONSET
              diode_resonance_curve(r / SELF_OSCILLATE_ONSET) * SELF_OSCILLATE_EDGE * DIODE_SCALE
            else
              self_oscillate_gain(r, true, k_max) * DIODE_SCALE
            end
          else r * k_max * DIODE_SCALE
          end
        end

        # The diode ladder's cutoff normalization (+normalize: true+): the
        # factor m by which the stages' frequency is raised above the round-1
        # mapping (resonant peak at the cutoff) for loop gain +k+: without
        # resonance the response falls 12 dB below DC at the cutoff like
        # lp4's, and from resonance 0.3 up (on the :db curve) the resonant
        # peak is at lp4's frequency within 30 cents.  m = 1 + (m0 - 1) (1 -
        # x) / (1 + b x + c x²), x = k / DIODE_EDGE_K clamped to 0..1: 2.86
        # (m0, where the ladder is -12 dB at the cutoff) at x = 0, 1.65 at x
        # 0.25 (resonance 0.3), 1.06 at 0.73 (0.6), and 1 at the
        # oscillation edge, so self-oscillation is at the cutoff.
        def self.diode_cutoff_scale(k)
          x = k * DIODE_INV_EDGE_K
          x = 0.0 unless x > 0.0
          return 1.0 if x >= 1.0
          1.0 + DIODE_NORM_M0 * (1.0 - x) / (1.0 + x * (DIODE_NORM_B + x * DIODE_NORM_C))
        end

        # lp4's loop gain for resonance +r+ (0..1) on kernel curve +curve+
        # (0..3) with top loop gain +k_max+.
        def self.lp4_loop_gain(r, curve, k_max)
          case curve
          when 1 then resonance_curve(r) * k_max
          when 2 then self_oscillate_gain(r, false, k_max)
          when 3 then self_oscillate_gain(r, true, k_max)
          else r * k_max
          end
        end

        # The diode ladder's passband compensation (+normalize: true+) for
        # loop gain +k+, where lp4 has loop gain +k4+ at the same knob
        # (.lp4_loop_gain) and compensation +comp+: the c' for which the
        # ladder's DC gain (1 + c' k) / (1 + k) equals lp4's (1 + comp k4) /
        # (1 + k4), so bass and level match lp4's at every resonance (with
        # the plain compensation the diode was 1-2 dB quieter from resonance
        # 0.1 up: its loop gain runs higher for the same distance from
        # oscillation).  +comp+ itself for k = 0.
        def self.diode_compensation(k, k4, comp)
          return comp unless k > 0.0
          in_gain = (1.0 + k) * (1.0 + comp * k4) / (1.0 + k4)
          (in_gain - 1.0) / k
        end

        # The diode ladder's saturation headroom for +drive_mode: :input+
        # (+normalize: true+): the input saturator works at DIODE_SCALE
        # times the level near the oscillation edge (the ladder passes 1 /
        # DIODE_EDGE_K of the loop's input at the resonant frequency, lp4's
        # cascade 1 / 4), so ringing and self-oscillation reach lp4's levels;
        # 1 + (DIODE_SCALE - 1) x², x = k / DIODE_EDGE_K clamped to 0..1,
        # so low resonance saturates like lp4 (x² over x or x³: the closest
        # saturated saw peaks to lp4's at resonance 0.6-0.9).
        def self.diode_headroom(k)
          x = k * DIODE_INV_EDGE_K
          x = 0.0 unless x > 0.0
          x = 1.0 if x > 1.0
          1.0 + (DIODE_SCALE - 1.0) * (x * x)
        end

        # The kernel's dB resonance curve: k / k_max for resonance +r+
        # (0..1; see the class description).  G = 2^(r log2(196)) / 4 is the
        # gain at the cutoff relative to DC, from 1/4 (-12 dB) to 49 (+33.8
        # dB), and k = (4 G - 1) / (1 + G), scaled to 1 at k = CURVE_K.
        def self.resonance_curve(r)
          return 0.0 unless r > 0.0
          return 1.0 if r >= 1.0
          e = exp2(r * CURVE_LOG2_RATIO)
          (e - 1.0) / ((1.0 + 0.25 * e) * CURVE_K)
        end

        # The loop gain k of a +self_oscillate: true+ filter for resonance
        # +r+ (0..1), the kernel's curves 2 (+db+ false) and 3 (+db+ true):
        # up to SELF_OSCILLATE_ONSET (0.9) the :linear or :db curve of r /
        # 0.9, times SELF_OSCILLATE_EDGE (k = 4, where oscillation starts);
        # above it 4 + (+k_max+ - 4) x², x = (r - 0.9) / 0.1.  0.5 -> 3.20
        # (dB) or 2.22 (linear), 0.8 -> 3.92 or 3.56, 0.9 -> 4, 0.95 ->
        # 4.25, 1 -> 5 (see the class description).
        def self.self_oscillate_gain(r, db, k_max = SELF_OSCILLATE_K)
          if r <= SELF_OSCILLATE_ONSET
            x = r / SELF_OSCILLATE_ONSET
            return (db ? resonance_curve(x) : x) * SELF_OSCILLATE_EDGE
          end
          x = (r - SELF_OSCILLATE_ONSET) / (1.0 - SELF_OSCILLATE_ONSET)
          SELF_OSCILLATE_EDGE + (k_max - SELF_OSCILLATE_EDGE) * (x * x)
        end

        # The resonance on the :db curve that gives the same loop gain as
        # +linear+ on the :linear curve (round 1's mapping), to retune
        # patches written for it: log(4 (1 + K) / (4 - K)) / log(196) with
        # K = 3.9 × linear.  0.3 -> 0.21, 0.5 -> 0.33, 0.6 -> 0.40, 0.7 ->
        # 0.47, 0.75 -> 0.51, 0.8 -> 0.55, 0.9 -> 0.68, 0.95 -> 0.79, 1 -> 1.
        # The inverse is .linear_resonance.
        def self.db_resonance(linear)
          linear = linear.to_f
          return 0.0 unless linear > 0
          return 1.0 if linear >= 1
          k = CURVE_K * linear
          (Math.log(4 * (1 + k) / (4 - k)) / Math.log(196)).clamp(0.0, 1.0)
        end

        # The resonance on the :linear curve that gives the same loop gain as
        # +db+ on the :db curve (.resonance_curve; the inverse of
        # .db_resonance).
        def self.linear_resonance(db)
          resonance_curve(db.to_f)
        end

        # The resonance (0..1) that gives this filter the gain at the cutoff
        # (relative to DC) of a 2-pole filter of quality +q+, which is q
        # (the cookbook filters' and Filter::SVF's gain at their cutoff), on
        # the :db curve or (same loop gain) the :linear curve.  +q+ may be a
        # number or an NArray.
        #
        # With +tuning: :musical+ (default) the cutoff is the filter's -6 dB
        # edge without resonance and its peak with it (see Tuning), so q
        # 0.5 or less gives 0 (no resonance; the gain at the cutoff is 1/2
        # there), and from about q 2 up the peak stands q over DC at the
        # cutoff (lp4: q 0.707 gives 0.18, 1 gives 0.21, 2 gives 0.29, 4
        # gives 0.44, 10 gives 0.63, 70 or more gives 1; the diode ladder:
        # 0.31, 0.34, 0.41, 0.54, 0.69, 1 from 73); +diode: true+ uses the
        # diode ladder's own response (normalized or not).  Computed from a table of the
        # analog response (.musical_quality_table).
        #
        # With +tuning: :hardware+: log(4 q) / log(196) (q 0.25 or less
        # gives 0, 0.707 gives 0.19, 4 gives 0.39, 10 gives 0.70, 49 or more
        # gives 1); +diode: true+ maps to the unnormalized diode ladder's
        # curves (log(18.39 q) / log(757.12) on the :db curve).
        def self.quality_to_resonance(q, curve: :db, diode: false, tuning: :musical)
          return musical_quality_to_resonance(q, curve, diode) if tuning == :musical
          raise ArgumentError, "Unknown tuning #{tuning.inspect} (use :musical or :hardware)" unless tuning == :hardware

          # Gain ratio at the cutoff from r = 0 to 1 and the gain at r = 0
          log_ratio = Math.log(diode ? 40 + 39 * DIODE_EDGE_K : 196)
          edge = diode ? DIODE_EDGE_K : 4.0
          to_linear = ->(v) { diode ? diode_resonance_curve(v) : resonance_curve(v) }

          if q.is_a?(Numo::NArray)
            r = (Numo::NMath.log(Numo::DFloat.cast(q).clip(1.0 / edge, nil) * edge) * (1.0 / log_ratio)).clip(0.0, 1.0)
            r = r.map { |v| to_linear.(v) } if curve == :linear
            return Numo::SFloat.cast(r)
          end

          q = q.to_f
          r = q > 1.0 / edge ? (Math.log(edge * q) / log_ratio).clamp(0.0, 1.0) : 0.0
          curve == :linear ? to_linear.(r) : r
        end

        # The quality of a 2-pole filter (Filter::SVF and the cookbook
        # filters, whose gain at the cutoff is their q) that has this
        # filter's gain at the cutoff (relative to DC) at resonance +r+ (0..1
        # on the :db curve): the inverse of .quality_to_resonance, so that
        # `lp4(quality: resonance_to_quality(r))` is `lp4(resonance: r)` and
        # `filter(:lowpass, resonance: r)` (a 2-pole taking lp4's knob;
        # reese-slope-1, 2026-11-07) means a comparable peak.  +r+ may be a
        # number or an NArray (an SFloat comes back).
        #
        # With +tuning: :musical+ (default), lp4: r up to about 0.1 gives
        # 0.50 (-6 dB at the cutoff, no peak: lp4 is 6 dB down at its cutoff
        # there too), 0.15 gives 0.58, 0.2 gives 0.89, 0.25 gives 1.57, 0.3
        # gives 2.06, 0.5 gives 5.3, 0.7 gives 14.6, 1 gives 69.7 (linear
        # interpolation of .musical_cutoff_gains in log gain).  With
        # +tuning: :hardware+: 196^r / 4 (0.25 to 49).  +diode: true+ uses
        # the diode ladder's responses, as in .quality_to_resonance.
        def self.resonance_to_quality(r, diode: false, tuning: :musical)
          if tuning == :hardware
            log_ratio = Math.log(diode ? 40 + 39 * DIODE_EDGE_K : 196)
            edge = diode ? DIODE_EDGE_K : 4.0
            if r.is_a?(Numo::NArray)
              r = r.real if r.is_a?(Numo::SComplex) || r.is_a?(Numo::DComplex)
              return Numo::SFloat.cast(Numo::NMath.exp(Numo::DFloat.cast(r).clip(0.0, 1.0) * log_ratio) * (1.0 / edge))
            end
            return Math.exp(r.to_f.clamp(0.0, 1.0) * log_ratio) / edge
          end
          raise ArgumentError, "Unknown tuning #{tuning.inspect} (use :musical or :hardware)" unless tuning == :musical

          gains = musical_cutoff_gains(diode)
          steps = gains.length - 1

          if r.is_a?(Numo::NArray)
            r = r.real if r.is_a?(Numo::SComplex) || r.is_a?(Numo::DComplex)
            p = Finite.clean(Numo::DFloat.cast(r).clip(0.0, 1.0) * steps) # (a NaN is no table index)
            i = p.floor.clip(0, steps - 1)
            f = p - i
            i = Numo::Int64.cast(i)
            table = Numo::DFloat.cast(gains)
            return Numo::SFloat.cast(Numo::NMath.exp(table[i] * (1.0 - f) + table[i + 1] * f))
          end

          p = r.to_f.clamp(0.0, 1.0) * steps
          i = [p.floor, steps - 1].min
          f = p - i
          Math.exp(gains[i] * (1.0 - f) + gains[i + 1] * f)
        end

        # Steps of resonance in .musical_cutoff_gains (uniform in r).
        MUSICAL_GAIN_STEPS = 4000

        # The natural log of the gain at the cutoff relative to DC with the
        # musical tuning, for lp4 (+diode+ false) or the diode ladder, at
        # resonances 0, 1 / MUSICAL_GAIN_STEPS, ..., 1 on the :db curve, from
        # the analog response (kept rising where it is flat, below resonance
        # 0.1, for the searches).  Shared by .musical_quality_table and
        # .resonance_to_quality.  Memoized.
        def self.musical_cutoff_gains(diode)
          @musical_cutoff_gains ||= {}
          @musical_cutoff_gains[!!diode] ||= begin
            steps = MUSICAL_GAIN_STEPS
            gains = (0..steps).map do |i|
              r = i.to_f / steps
              if diode
                k = diode_loop_gain(r, 1, MAX_K)
                w = 1.0 / (Tuning.scale(Tuning.number(:diode, :musical), k * DIODE_INV_EDGE_K) * DIODE_INV_W180)
                s = Complex(0, w)
                d = (((s + 7) * s + 15) * s + 10) * s + 1
              else
                k = lp4_loop_gain(r, 1, MAX_K)
                s = Complex(0, 1.0 / Tuning.scale(Tuning.number(:lp4, :musical), k * 0.25))
                d = (1 + s)**4
              end
              Math.log(((1 + k) / (d + k)).abs)
            end
            # (strictly rising, for the search)
            gains.each_index { |i| gains[i] = [gains[i], gains[i - 1] + 1e-12].max if i > 0 }
            gains.freeze
          end
        end
        private_class_method :musical_cutoff_gains

        # Points in .musical_quality_table (uniform in log q).
        MUSICAL_QUALITY_POINTS = 1024

        # The musical tuning's quality table for lp4 (+diode+ false) or the
        # diode ladder: [log q at the first point, log q step, resonances on
        # the :db curve (an Array of MUSICAL_QUALITY_POINTS)] for q from 1/2
        # (resonance 0) to the gain at the cutoff at full
        # resonance, from the analog response with the musical tuning (the
        # gain at the cutoff relative to DC; kept rising where it is flat,
        # below resonance 0.1).  Memoized.
        def self.musical_quality_table(diode)
          @musical_quality_tables ||= {}
          @musical_quality_tables[!!diode] ||= begin
            gains = musical_cutoff_gains(diode)
            steps = gains.length - 1

            lo = gains[0] # (1 / 2: -6 dB at the cutoff without resonance)
            hi = gains.last
            step = (hi - lo) / (MUSICAL_QUALITY_POINTS - 1)
            rs = (0...MUSICAL_QUALITY_POINTS).map do |j|
              lq = lo + j * step
              i = gains.bsearch_index { |g| g >= lq } || steps
              next 0.0 if i == 0 || j == 0 # (no resonance at the edge level)
              (i - 1 + (lq - gains[i - 1]) / (gains[i] - gains[i - 1])) / steps
            end
            [lo, step, rs.freeze].freeze
          end
        end

        # .quality_to_resonance for the musical tuning (linear interpolation in
        # .musical_quality_table).
        def self.musical_quality_to_resonance(q, curve, diode)
          lo, step, rs = musical_quality_table(diode)
          last = rs.length - 1
          to_linear = ->(v) { diode ? diode_resonance_curve(v) : resonance_curve(v) }

          if q.is_a?(Numo::NArray)
            q = Numo::DFloat.cast(q.is_a?(Numo::SComplex) || q.is_a?(Numo::DComplex) ? q.real : q)
            p = Finite.clean(((Numo::NMath.log(q.clip(1e-30, nil)) - lo) * (1.0 / step)).clip(0.0, last)) # (a NaN is no table index)
            i = p.floor.clip(0, last - 1)
            f = p - i
            table = Numo::DFloat.cast(rs)
            i = Numo::Int64.cast(i)
            r = table[i] * (1.0 - f) + table[i + 1] * f
            r = r.map { |v| to_linear.(v) } if curve == :linear
            return Numo::SFloat.cast(r)
          end

          q = q.to_f
          return 0.0 unless q > 0
          p = ((Math.log(q) - lo) / step).clamp(0.0, last.to_f)
          i = [p.floor, last - 1].min
          f = p - i
          r = rs[i] * (1.0 - f) + rs[i + 1] * f
          curve == :linear ? to_linear.(r) : r
        end
        private_class_method :musical_quality_to_resonance

        # The kernel's 2^y for y >= 0 (a Taylor series for the fraction).
        def self.exp2(y)
          n = y.floor
          x = (y - n) * LN2
          p = EXP_TAYLOR[13]
          12.downto(0) { |i| p = p * x + EXP_TAYLOR[i] }
          Math.ldexp(p, n)
        end

        # The kernel's secant gains (saturator(x) / x): +clip+ 0 for the
        # soft saturator (.tanh), 1 for the hard clipper (linear to 0.8, a
        # quadratic knee to 1 at 1.2).
        def self.secant(x, clip)
          a = x.abs
          if clip == 1
            return 1.0 if a <= 0.8
            if a < 1.2
              d = a - 0.8
              return (a - d * d * 1.25) / a
            end
            return 1.0 / a
          end
          return 1.0 / a if a > 3.0
          x2 = x * x
          (27.0 + x2) / (27.0 + 9.0 * x2)
        end

        # The kernel's tan approximation (see fast_filter.c): a [5/4] Pade
        # approximation of tan(w / 2) and the double-angle formula.
        def self.tan(w)
          y = w * 0.5
          y2 = y * y
          t = y * (945.0 - 105.0 * y2 + y2 * y2) / (945.0 - 420.0 * y2 + 15.0 * y2 * y2)
          2.0 * t / (1.0 - t * t)
        end

        # The kernel's saturator: x (27 + x^2) / (27 + 9 x^2), +-1 beyond 3.
        def self.tanh(x)
          return 1.0 if x > 3.0
          return -1.0 if x < -3.0
          x2 = x * x
          x * (27.0 + x2) / (27.0 + 9.0 * x2)
        end

        # The mean of .tanh between +a+ and +b+ (fast_filter's
        # fp_tanh_mean): the :output saturator's antialiasing.
        def self.tanh_mean(a, b)
          d = b - a
          return tanh(0.5 * (a + b)) if d.abs < 1e-4
          aa = a.abs
          ab = b.abs
          ca = aa > 3.0 ? 3.0 : aa
          cb = ab > 3.0 ? 3.0 : ab
          a2 = ca * ca
          b2 = cb * cb
          f = (ab - cb) - (aa - ca)
          f += (b2 - a2) / 18.0 + 4.0 / 3.0 * Math.log((3.0 + b2) / (3.0 + a2)) if a2 != b2
          f / d
        end

        # A ladder's output +y+ (+last+ the one before) through the :output
        # saturator at drive +d+ (+inv+ its inverse): mb_fp_post.
        def self.saturate_output(last, y, d, inv)
          mean = tanh_mean(last * d, y * d) * inv
          return mean unless d < 1.0
          plain = tanh(y * d) * inv
          plain + d * (mean - plain)
        end

        # Reads a signal input like mb_read_signal_input: an NArray (real
        # parts as float32 Floats) or nil for a Numeric.
        def self.signal_input(value, length, name)
          return nil unless value.is_a?(Numo::NArray)
          raise ArgumentError, "#{name} array length does not match sample buffer length" if value.length != length
          value = value.real if value.is_a?(Numo::SComplex) || value.is_a?(Numo::DComplex)
          Numo::SFloat.cast(value).to_a
        end
        private_class_method :signal_input

        private

        # The kernels' drive_falls argument: 0 with the drive's makeup, 1 for
        # the falling level (+drive_makeup: false+).
        def drive_falls = @drive_makeup ? 0 : 1

        # The kernel's curve, drive mode, and clip arguments.
        def kernel_options
          [resonance_curve_code, DRIVE_MODES.fetch(@drive_mode), CLIPS.fetch(@clip)]
        end

        # The kernels' resonance curve number (kernel_options[0], without
        # building the Array).
        def resonance_curve_code
          (@self_oscillate ? SELF_OSCILLATE_CURVES : RESONANCE_CURVES).fetch(@resonance_curve)
        end

        # The compensation the kernel uses at loop gain +k+ (the current
        # resonance's): .diode_compensation for the normalized diode ladder.
        def passband_compensation(k)
          return @compensation unless diode? && @normalize
          r = @resonance.to_f.clamp(0.0, 1.0)
          self.class.diode_compensation(k, self.class.lp4_loop_gain(r, resonance_curve_code, @k_max), @compensation)
        end

        # The kernels' coefficients for cutoff +fc+ and resonance +res+
        # (numbers): [g, the stages' prewarped gain; k, the loop gain; the
        # input gain], computed as mb_fp_coef_update / mb_dl_coef_update do
        # (the same operations; feedback loops' latency compensation reads
        # them: Plan::Loop::Program#four_pole_point, loop_pitch.c).
        def kernel_coefficients(fc, res)
          rate = @sample_rate
          res = 0.0 unless res >= 0.0
          res = 1.0 if res > 1.0
          curve = kernel_options[0]
          if diode?
            k = self.class.diode_loop_gain(res, curve, @k_max)
            comp = @normalize ? self.class.diode_compensation(k, self.class.lp4_loop_gain(res, curve, @k_max), @compensation) : @compensation
            in_gain = 1.0 + comp * k
            scale = if @tuning_number != 0
                      Tuning.scale(@tuning_number, k * DIODE_INV_EDGE_K) * DIODE_INV_W180
                    elsif @normalize
                      self.class.diode_cutoff_scale(k) * DIODE_INV_W180
                    else
                      DIODE_INV_W180
                    end
          else
            k = self.class.lp4_loop_gain(res, curve, @k_max)
            in_gain = 1.0 + @compensation * k
            scale = @tuning_number != 0 ? Tuning.scale(@tuning_number, k * 0.25) : 1.0
          end
          fc_max = rate * MAX_CUTOFF_RATIO
          fc = MIN_CUTOFF unless fc >= MIN_CUTOFF
          fc = fc_max if fc > fc_max
          t = self.class.tan(fc * (Math::PI / rate))
          [t * scale, k, in_gain]
        end
        public :kernel_coefficients

        # The diode kernel's +normalize+ argument.
        def diode_normalize
          @normalize ? 1 : 0
        end

        # Keeps the last cutoff and resonance (for #reset, #response, #to_s).
        def remember(cutoff, resonance)
          @cutoff = last_value(cutoff, @cutoff)
          @resonance = last_value(resonance, @resonance)
        end

        def last_value(v, previous)
          return previous if v.nil? || (v.is_a?(Numo::NArray) && v.empty?)
          (v.is_a?(Numo::NArray) ? v[-1].real : v).to_f
        end
      end

      # The kernels and the curve helpers they share with Ruby (the helpers
      # are exposed for specs; lib/ calls the Ruby versions at build time).
      Kernels.register :four_pole, c: FastFilter.method(:four_pole), ruby: FourPole.method(:process_ruby)
      Kernels.register :diode_ladder, c: FastFilter.method(:diode_ladder), ruby: FourPole.method(:diode_process_ruby)
      Kernels.register :filter_tan, c: FastFilter.method(:tan), ruby: FourPole.method(:tan)
      Kernels.register :filter_tanh, c: FastFilter.method(:tanh), ruby: FourPole.method(:tanh)
      Kernels.register :filter_secant, c: FastFilter.method(:secant), ruby: FourPole.method(:secant)
      Kernels.register :resonance_curve, c: FastFilter.method(:resonance_curve), ruby: FourPole.method(:resonance_curve)
      Kernels.register :self_osc_gain, c: FastFilter.method(:self_osc_gain), ruby: FourPole.method(:self_oscillate_gain)
      Kernels.register :diode_compensation, c: FastFilter.method(:diode_compensation), ruby: FourPole.method(:diode_compensation)
      Kernels.register :diode_cutoff_scale, c: FastFilter.method(:diode_cutoff_scale), ruby: FourPole.method(:diode_cutoff_scale)
      Kernels.register :diode_headroom, c: FastFilter.method(:diode_headroom), ruby: FourPole.method(:diode_headroom)
      Kernels.register :diode_loop_gain, c: FastFilter.method(:diode_loop_gain), ruby: FourPole.method(:diode_loop_gain)
      Kernels.register :diode_resonance_curve, c: FastFilter.method(:diode_resonance_curve), ruby: FourPole.method(:diode_resonance_curve)
    end
  end
end
