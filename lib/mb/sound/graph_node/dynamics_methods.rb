module MB
  module Sound
    module GraphNode
      # DSL methods for dynamics: compressors, expanders, gates, ducking,
      # companders, the brickwall limiter, multiband splitting, and a
      # multiband upward/downward compressor (#squeeze).  See
      # design/notes/dynamics.md and GraphNode::Dynamics.
      #
      # Every method takes a single node or a bundle (stereo channels are
      # linked: one detector follows the louder channel, keeping the image)
      # and returns a node for one channel or a bundle for several.  They
      # handle channels themselves (ChannelDispatch::EXCLUDED).
      #
      # Units: every level and gain in dB is written with #db: levels
      # (+threshold+, +upward_threshold+, +ceiling+, +amount+, +range+),
      # gains (+makeup+, +min_gain+/+max_gain+, squeeze's +gain+), and
      # compander points (`compand(-60.db => -80.db, 0.db => -12.db)`).  A
      # Decibels value (`-12.db`) is read as exactly that many dB.  Bare
      # numbers are linear gains, as everywhere else (`threshold: 0.25` is
      # about -12 dB, `makeup: 2` +6 dB).  A negative bare number is a
      # mistake (it raises in scripts and specs; live mode reads it as dB
      # with a warning), and so is a bare 0 where -inf dB means nothing
      # (thresholds, ceilings, makeup, +max_gain+, compander points;
      # MB::Sound.live_error, live mode reads it as 0 dB).  See
      # Decibels.gain_of and .db_of.  A linear level
      # above 1 (louder than full scale, e.g. `threshold: 6`, +15.6 dB)
      # warns once per call site.  Until 2026-10-14 bare numbers at 0 and
      # below meant dB here; graph documents older than format 3 load with
      # that meaning (see .from_old_document).  Knee widths, compand's
      # +over+ and +step+, and compand blocks are plain dB numbers (widths
      # and positions on the dB axis, not levels).
      # Times are seconds, Lengths (5.ms), Durations (1.n8, following the
      # tempo), or nodes.
      #
      # Examples (bin/sound.rb):
      #     drums.compress(threshold: -18.db, ratio: 4, attack: 10.ms, release: 120.ms, makeup: :auto)
      #     bass.duck(kick)                                  # tech house pumping (-18 dB, 1/16 release)
      #     drums.compress(threshold: -30.db, ratio: 8, attack: 3.ms, release: 80.ms, makeup: :auto, mix: 0.4)  # parallel ("New York")
      #     mix.limit(ceiling: -1.db, lookahead: 1.5.ms)        # true-peak brickwall
      #     master { |mix| mix.softclip(0.7, 1).limit(ceiling: -1.db, release: 60.ms) }  # hot mixes: softclip into the limiter
      #     pad.compand(-60.db => -80.db, -40.db => -40.db, 0.db => -12.db)    # expander + 3.3:1 compressor
      #     mix.bands(120.hz, 2000.hz) { |lo, mid, hi| [lo.compress(ratio: 3), mid, hi.at(-2.db)] }
      #     mix.squeeze(:eleven).limit
      module DynamicsMethods
        # A level as a linear gain: a Decibels value (-6.db) is its gain, a
        # bare number a linear gain (Decibels.gain_of; see the Units note
        # above).  +zero+ allows a bare 0 (-inf dB: a full cut, for +range+
        # and +amount+).
        def self.level(value, name, zero: false)
          Decibels.gain_of(value, name, zero: zero, above_one: true)
        end

        # A level in dB: a Decibels value (-6.db) is its exact dB value, a
        # bare number a linear gain (Decibels.db_of).
        def self.level_db(value, name, zero: false)
          Decibels.db_of(value, name, zero: zero, above_one: true)
        end

        # A gain or compander point in dB (+makeup+, +min_gain+/+max_gain+,
        # squeeze +gain+): a Decibels value is its exact dB value, a bare
        # number a linear gain (`makeup: 2` is +6 dB), without the warning
        # above full scale (gains above 1 are what makeup is for).
        def self.gain_db(value, name, zero: false)
          Decibels.db_of(value, name, zero: zero)
        end

        # Transfer curve points as given to #compand (and GraphNode#shape_db):
        # +points+ (a Hash of input => output, an Array of [input, output] or
        # [input, output, shape] rows, or nil) followed by +more+ (points
        # given as keywords), as rows of dB numbers (gain_db: `-60.db`
        # exactly, bare numbers as linear gains) for Dynamics::Transfer.points.
        # A pair of outputs (`-34.db => [-38.db, -12.db]`) is a vertical step
        # (two points at one input, for curves that take steps; Hash keys
        # can't repeat).  +what+ names the method in errors.
        def self.point_rows(points, more, what, interpolation: nil)
          if points.is_a?(MB::Sound::Curve)
            raise ArgumentError, "Give #{what} a curve or points, not both" unless more.empty?
            raise ArgumentError, "#{what}'s interpolation: is for points; a curve says itself how it goes between its own: Curve[..., curve: :through]" unless interpolation.nil? || interpolation == :linear
            return MB::Sound::Curve::Reading.levels(points, what)
          end
          rows = points.is_a?(Hash) ? points.to_a : points.to_a
          rows += more.to_a
          rows.flat_map { |p|
            next [p] unless p.is_a?(Array) && (2..3).cover?(p.length)
            outs = p[1].is_a?(Array) && p[1].length == 2 ? p[1] : [p[1]]
            outs.map { |o| [gain_db(p[0], "#{what} point input"), gain_db(o, "#{what} point output"), *p[2..]] }
          }
        end

        # A dB number for the classes under the DSL (Dynamics, Transfer),
        # which take dB: a Decibels value as its dB value, numbers as they
        # are.
        def self.db_param(value)
          value.is_a?(Decibels) ? value.db_value : value
        end

        # The reference level of `auto_makeup: true` (dB of detector
        # level; room-smash-1, 2026-11-29): the automatic makeup gives back
        # the whole gain change at this level, so a steady signal there
        # keeps its level as the threshold and ratio move.  -18 dBFS is the
        # usual digital alignment level (0 VU in EBU R68), between the
        # typical RMS and peaks of a track or bus: the full gain change at
        # 0 dBFS (another common choice) turns a -50 dB threshold into
        # +37.5 dB of makeup at 4:1, where -18 dBFS gives +24 dB.
        AUTO_MAKEUP_REFERENCE = -18.0

        # +value+ of an +auto_makeup:+ option as Dynamics takes it: nil
        # (off) for nil or false, AUTO_MAKEUP_REFERENCE for true, else a
        # reference level (`-12.db` exactly; a bare number is a linear
        # level, as for thresholds).
        def self.auto_reference(value)
          case value
          when nil, false then nil
          when true then AUTO_MAKEUP_REFERENCE
          else level_db(value, 'auto_makeup')
          end
        end

        # The methods taking levels and their level keywords.
        LEVEL_METHODS = %i[
          compress compressor expand expander noise_gate duck sidechain_duck limit limiter brickwall
        ].freeze
        LEVEL_KEYWORDS = %i[threshold upward_threshold ceiling amount range].freeze

        # Keywords holding dB gains, by method (compand's points too).
        GAIN_KEYWORDS = {
          compress: %i[makeup max_gain], compressor: %i[makeup max_gain],
          expand: %i[makeup], expander: %i[makeup], noise_gate: %i[makeup],
          compand: %i[makeup min_gain max_gain], compander: %i[makeup min_gain max_gain],
          squeeze: %i[gain max_gain],
        }.freeze

        # Arguments for dynamics method +name+ from a graph document older
        # than format 3 (see GraphIO::FORMAT), which wrote dB levels as bare
        # numbers at 0 and below and dB gains and compander points as bare
        # numbers: returns [args, kwargs, changed], those numbers turned
        # into the Decibels they meant (an unlimited -Float::INFINITY or
        # Float::INFINITY +min_gain+/+max_gain+ is left out, the default).
        def self.from_old_document(name, args, kwargs)
          changed = false
          old_db = ->(v) { changed = true; Decibels.new(v) }
          bare = ->(v) { v.is_a?(Numeric) && !v.is_a?(Decibels) && v.real? }
          kwargs = kwargs.dup
          if LEVEL_METHODS.include?(name)
            LEVEL_KEYWORDS.each do |k|
              kwargs[k] = old_db.(kwargs[k]) if bare.(kwargs[k]) && kwargs[k] <= 0
            end
          end
          GAIN_KEYWORDS.fetch(name, []).each do |k|
            next unless bare.(kwargs[k])
            if kwargs[k].infinite? && %i[min_gain max_gain].include?(k)
              kwargs.delete(k)
              changed = true
            else
              kwargs[k] = old_db.(kwargs[k])
            end
          end
          if name == :compand || name == :compander
            point = ->(p) { p.is_a?(Array) && (2..3).cover?(p.length) ? [*p[0, 2].map { |v| bare.(v) ? old_db.(v) : v }, *p[2..]] : p }
            args = args.dup
            if args[0].is_a?(Hash)
              args[0] = args[0].to_h { |a, b| point.([a, b]) }
            elsif args[0].is_a?(Array)
              args[0] = args[0].map(&point)
            end
            kwargs = kwargs.to_h { |k, v| k.is_a?(Symbol) ? [k, v] : point.([k, v]) }
          end
          [args, kwargs, changed]
        end

        # Live threshold and ratio (delays-2, 2026-10-31): a node threshold
        # or ratio moves the compander's curve every sample (Dynamics'
        # +shift:+ and +scale:+) instead of fixing it when the node builds.
        # The curve is built at +ref_threshold+ (dB) for a node threshold,
        # and at +ref_slope+ for a node ratio.  Returns [threshold dB,
        # slope, shift, scale]: numbers for numbers (shift 0, scale 1:
        # the curve as before, the same samples), else nodes.  A threshold
        # node gives linear levels (a knob of `-20.db` reads 0.1); a ratio
        # node gives ratios (+:compress+: 1/ratio, scaled from a flat top;
        # +:expand+: the ratio below the threshold, scaled from 2:1).
        def self.live_curve(threshold, ratio, kind)
          t, slope = curve_corner(threshold, ratio, kind)
          shift = threshold.respond_to?(:sample) ? threshold.aclip(Dynamics::FLOOR_LIN, Float::INFINITY).log10 * 20 : 0
          scale = if !ratio.respond_to?(:sample) then 1
                  elsif kind == :compress then 1 - 1 / ratio.aclip(1, Float::INFINITY)
                  else ratio.aclip(1, Float::INFINITY) - 1
                  end
          [t, slope, shift, scale]
        end

        # .live_curve's [threshold dB, slope]: what the curve is built at, a
        # number's own and a node's reference, so either turns beside a node
        # for the other.
        def self.curve_corner(threshold, ratio, kind)
          live_r = ratio.respond_to?(:sample)
          t = threshold.respond_to?(:sample) ? 0.0 : level_db(threshold, 'threshold')
          case kind
          when :compress then [t, live_r ? 0.0 : ratio_slope(ratio)]
          when :expand
            unless live_r || (ratio.is_a?(Numeric) && ratio >= 1 && ratio.finite?)
              raise ArgumentError, "Expander ratio must be at least 1 (got #{ratio.inspect})"
            end
            [t, live_r ? 2.0 : ratio.to_f]
          else [t, nil]
          end
        end

        # A compressor ratio as a slope above the threshold (1/ratio).
        def self.ratio_slope(ratio, name = 'ratio')
          raise ArgumentError, "#{name} must be a number of at least 1 (got #{ratio.inspect})" unless ratio.is_a?(Numeric) && ratio >= 1
          ratio.to_f.infinite? ? 0.0 : 1.0 / ratio
        end

        # A feed-forward compressor: above +threshold+ the level rises 1 dB per
        # +ratio+.  Float::INFINITY gives a limiter-like flat top; a +knee+ dB
        # wide soft knee rounds the corner.  +attack+ and +release+ are the
        # gain's fall and rise times (one-pole time constants), +hold+ keeps the
        # reduction that long before releasing.  +makeup+ is a gain (`6.db`) or
        # :auto (half the gain change at 0 dBFS back).
        #
        # +auto_makeup: true+ (off by default) gives back the whole gain
        # change at a reference level, -18 dBFS of detector level (the
        # usual alignment level; DynamicsMethods::AUTO_MAKEUP_REFERENCE), or
        # at the level given (`auto_makeup: -12.db`): a steady signal there
        # keeps its level as +threshold+ and +ratio+ move (knobs too), so
        # lowering the threshold smashes harder without getting quieter.
        # A +makeup+ in dB is added on top.
        #
        # +sidechain+ (any node or bundle, or a bus or track name such as
        # :drums; see BusMethods#bus) drives the detector instead of the
        # input; +detector+ is :peak (default) or :rms (+rms+ window);
        # +link+ (default true) uses one detector for every channel;
        # +lookahead+ delays the audio so the gain moves before peaks.
        #
        # Upward compression: +upward_threshold+ (dB) and +upward_ratio+ lift
        # levels below that threshold toward it (2 = half as far below), at
        # most +max_gain+ (default 24.db).  When the level rises, the gain
        # falls over +upward_attack+ (default 1 ms) while it is above 0 dB,
        # then over +attack+, so hits after quiet stretches don't burst
        # through boosted.
        #
        # +mix+ (0..1, default 1) blends the compressed signal with the
        # plain one (parallel or "New York" compression), phase-aligned.
        #
        # +threshold+, +ratio+, and +mix+ may be nodes (knobs; delays-2):
        # read every sample, so a bound knob turns them without a rebuild
        # (a threshold node gives linear levels, as a knob of `-20.db` does;
        # not with upward compression).  +makeup: :auto+ follows them.
        #
        # Examples (bin/sound.rb):
        #     play file_input('drums.flac').compress(threshold: -20.db, ratio: 4, attack: 10.ms, release: 100.ms, makeup: :auto)
        #     play voice.compress(threshold: -30.db, ratio: 3, upward_threshold: -50.db, upward_ratio: 2)
        #     play drums.compress(threshold: -40.db, attack: 50.ms, auto_makeup: true)   # threshold moves keep the level
        def compress(threshold: -20.db, ratio: 4, knee: 6, attack: 0.005, release: 0.1, hold: 0, makeup: 0.db,
                     sidechain: nil, detector: :peak, rms: 0.01, link: true, lookahead: 0,
                     upward_threshold: nil, upward_ratio: 2, upward_attack: 0.001, max_gain: 24.db, mix: 1,
                     auto_makeup: false)
          live = threshold.respond_to?(:sample) || ratio.respond_to?(:sample)
          if live && upward_threshold
            raise ArgumentError, 'compress: a threshold or ratio node (a knob) works without upward compression (give upward_threshold: nil, or numbers)'
          end
          cells = EffectSection.new(DynamicsSettings::Compress, :compress, self)
          curve = DynamicsMethods.live_curve(threshold, ratio, :compress)
          fixed = {
            down: cells.live_time(:attack, attack), up: cells.live_time(:release, release), hold: cells.live_time(:hold, hold), hold_up: true,
            rms: cells.live_time(:rms, rms), link: link, sidechain: DynamicsSettings.side(cells, sidechain), lookahead: lookahead,
            boost: upward_threshold ? cells.live_time(:upward_attack, upward_attack) : upward_attack, mix: cells.live(:mix, mix), shift: curve[2], scale: curve[3],
          }
          values = { threshold: threshold, ratio: ratio, knee: knee, makeup: makeup, auto_makeup: auto_makeup, detector: detector }
          if upward_threshold
            # (in a track it stops under the threshold, as one turned there
            # does: the code printed of such a turn loads)
            unless cells.live? || DynamicsMethods.level_db(upward_threshold, 'upward_threshold') < curve[0]
              raise ArgumentError, 'upward_threshold must be below threshold'
            end
            values.merge!(upward_threshold: upward_threshold, upward_ratio: upward_ratio, max_gain: max_gain)
          else
            %i[upward_threshold upward_ratio upward_attack max_gain].each { |n| cells.off(n, 'without upward_threshold: it only turns down') }
          end

          DynamicsSettings.compander(self, cells, fixed, values) do |v|
            t, slope = DynamicsMethods.curve_corner(v[:threshold], v[:ratio], :compress)
            corners = [[t, 1.0, slope]]
            desc = "#{threshold.respond_to?(:sample) ? 'live' : "#{dyn_fmt_db(t)} dB"} #{ratio.respond_to?(:sample) ? 'live ratio' : dyn_fmt_ratio(v[:ratio])}"
            if upward_threshold
              # (one turned past the other stops there)
              tu = MB::M.min(DynamicsMethods.level_db(v[:upward_threshold], 'upward_threshold'), t - 0.1)
              corners.unshift([tu, DynamicsMethods.ratio_slope(v[:upward_ratio], 'upward_ratio'), 1.0])
              desc += ", up #{dyn_fmt_db(tu)} dB #{dyn_fmt_ratio(v[:upward_ratio])}"
            end
            {
              transfer: Dynamics::Transfer.corners(corners[0][0], corners, knee: v[:knee], description: desc), detector: v[:detector],
              makeup: dyn_makeup(v[:makeup]), max_gain: upward_threshold ? DynamicsMethods.gain_db(v[:max_gain], 'max_gain') : 0.0,
              auto_makeup: DynamicsMethods.auto_reference(v[:auto_makeup]),
            }
          end
        end
        alias compressor compress

        # A downward expander: below +threshold+ the level falls +ratio+ dB per
        # dB.  It falls by at most +range+ (default -40.db).  +attack+ is how
        # fast it opens, +release+ how fast it closes, +hold+ how long it stays
        # open after the level falls.
        #
        # Example (bin/sound.rb):
        #     play noisy.expand(threshold: -45.db, ratio: 3, range: -30.db)
        def expand(threshold: -40.db, ratio: 2, knee: 6, range: -40.db, attack: 0.001, release: 0.1, hold: 0, makeup: 0.db,
                   sidechain: nil, detector: :peak, rms: 0.01, link: true, lookahead: 0, mix: 1)
          dyn_expand(
            EffectSection.new(DynamicsSettings::Expand, :expand, self), threshold: threshold, ratio: ratio, knee: knee, range: range, attack: attack,
            release: release, hold: hold, makeup: makeup, sidechain: sidechain, detector: detector, rms: rms, link: link, lookahead: lookahead, mix: mix
          )
        end
        alias expander expand

        # A noise gate: a steep expander (+ratio+ 20, +range+ -80.db by
        # default).  It opens in +attack+, stays open +hold+ after the level
        # falls, then closes over +release+.
        #
        # Example (bin/sound.rb):
        #     play snare.noise_gate(threshold: -30.db, hold: 30.ms, release: 50.ms)
        def noise_gate(threshold: -50.db, range: -80.db, ratio: 20, knee: 0, attack: 0.0005, hold: 0.02, release: 0.05, makeup: 0.db,
                       sidechain: nil, detector: :peak, rms: 0.01, link: true, lookahead: 0, mix: 1)
          dyn_expand(
            EffectSection.new(DynamicsSettings::NoiseGate, :noise_gate, self), threshold: threshold, ratio: ratio, knee: knee, range: range, attack: attack,
            release: release, hold: hold, makeup: makeup, sidechain: sidechain, detector: detector, rms: rms, link: link, lookahead: lookahead, mix: mix
          )
        end

        # Sidechain ducking: turns this signal down while +sidechain+ is loud.
        # It turns down by up to +amount+ (e.g. -18.db; 18.db is the same, since
        # ducking never boosts; a bare number is a linear gain at most 1, see
        # Decibels.reduction_db) while +sidechain+ (e.g. a kick) is above
        # +threshold+, the reduction growing 1 dB per dB above it (an
        # infinite-ratio compressor with a range) so loud hits duck fully;
        # recovering over +release+ (a one-pole time constant: seconds, a
        # Length, or a Duration that follows the tempo) after +hold+.  The
        # classic tech house pump, also usable in a master chain
        # (`master { |mix| mix.duck(kick) }`).
        #
        # Defaults (2026-10-11, the maintainer's listening pick, "deep pump
        # -18 dB ... I like the deeper cut", with the faster release they
        # suggested): -18 dB, 1 ms attack, 20 ms hold, 1/16 release.  Behind
        # an 808 kick at 124 BPM the gain is -7 dB at the offbeat and -1 dB
        # by the next kick (a 1/8 release: -11 and -4, never recovering).
        # Lighter: `amount: -8.db`; snappier: `release: 1.n32`; longer:
        # `release: 1.n8`; flat-topped: `hold: 1.n16, release: 1.n32`.
        #
        # Example (bin/sound.rb):
        #     kick = grid('x...x...x...x...').loop.trigger.ping(50, decay: 0.3)
        #     bass = seq(A1, A1, C2, A1).n8.loop.tone.saw.lp4(400)
        #     bg [kick, bass.duck(kick)].sum
        #     bg [kick, bass.duck(kick, amount: -10.db, release: 1.n32)].sum   # lighter and snappier
        #
        # +sidechain+ may also name a bus or track (see BusMethods#bus and
        # design/notes/buses.md): `duck(:drums)` follows what :drums plays,
        # and `duck(:drums, only: :kick)` its kick voice (a drum voice, or a
        # node given `.named(:kick)`, inside :drums' graph), read in the same
        # buffer on the exact sample.
        def duck(sidechain, amount: -18.db, threshold: -30.db, knee: 6, attack: 0.001, release: 1.n16, hold: 0.02,
                 detector: :peak, rms: 0.01, link: true, lookahead: 0, only: nil)
          raise ArgumentError, 'duck needs a sidechain node (e.g. the kick)' if sidechain.nil?
          raise ArgumentError, 'only: picks a node inside a bus or track named by a Symbol (duck(:drums, only: :kick))' if only && !sidechain.is_a?(Symbol)
          SidechainMethods.check_impulse_duck(sidechain, attack) if sidechain.is_a?(Symbol) && only.nil?
          sidechain = BusTap.from(sidechain, only: only) if sidechain.is_a?(Symbol)
          dyn_sidechained(:duck, DynamicsSettings::Duck, amount: amount, threshold: threshold, knee: knee, attack: attack, release: release, hold: hold,
                          detector: detector, rms: rms, link: link, sidechain: sidechain, lookahead: lookahead)
        end
        alias sidechain_duck duck

        # #duck mirrored: turns this up while +sidechain+ is loud.
        #
        # A gain follower ("anti-duck").  It turns up by up to +amount+
        # (e.g. 12.db; -12.db is the same, since a swell never cuts; a bare
        # number is a linear gain of at least 1, see Decibels.boost_db)
        # while +sidechain+ is above +threshold+, the boost growing 1 dB per
        # dB above it, rising over +attack+ and falling back over +release+
        # (one-pole time constants: seconds, Lengths, or Durations that
        # follow the tempo) after +hold+.  The same detector, curve, and
        # smoother as #duck with every gain negated: with the same settings
        # and sidechain, `swell` boosts by exactly the dB `duck` cuts.
        #
        # Uses: a pad that breathes up with the drums, a reverb or delay
        # return that opens while a part plays, a bass that swells with the
        # kick instead of ducking under it, a texture that follows a voice.
        #
        # Example (bin/sound.rb):
        #     kick = grid('x...x...x...x...').loop.trigger.ping(50, decay: 0.3)
        #     pad = 110.hz.saw.at(-24.db).lp4(800)
        #     bg [kick, pad.swell(kick, amount: 9.db, release: 1.n8)].sum
        #     bg pad.swell(:drums, only: :kick)                    # a track's kick voice
        #
        # +sidechain+ may name a bus or track, as for #duck.
        def swell(sidechain, amount: 12.db, threshold: -30.db, knee: 6, attack: 0.001, release: 1.n16, hold: 0.02,
                  detector: :peak, rms: 0.01, link: true, lookahead: 0, only: nil)
          raise ArgumentError, 'swell needs a sidechain node (e.g. the kick)' if sidechain.nil?
          raise ArgumentError, 'only: picks a node inside a bus or track named by a Symbol (swell(:drums, only: :kick))' if only && !sidechain.is_a?(Symbol)
          sidechain = BusTap.from(sidechain, only: only) if sidechain.is_a?(Symbol)
          # (mirrored times: the gain rises over the attack and falls over
          # the release, also above 0 dB (the boost time defaults to the
          # fall), the hold delaying the fall)
          dyn_sidechained(:swell, DynamicsSettings::Swell, amount: amount, threshold: threshold, knee: knee, attack: attack, release: release, hold: hold,
                          detector: detector, rms: rms, link: link, sidechain: sidechain, lookahead: lookahead)
        end
        alias anti_duck swell

        # A compander with any transfer curve (input dB to output dB).  The
        # curve is points, a block, or a Dynamics::Transfer.
        #
        # Points are levels (`-60.db`) in a Hash (`compand(-60.db => -80.db,
        # -40.db => -40.db, 0.db => -12.db)`) or an Array of [input, output]
        # or [input, output, shape] (shape for the segment to the next
        # point: :linear, :cubic, or a Curve name such as :smooth, a Curve,
        # or a Proc on 0..1).  Or a drawn curve with levels both ways
        # (`Curve[-60.db => -60.db, -20.db => -16.db, 0.db => -10.db, curve:
        # :through]`), with its own shapes.  +interpolation+ is
        # :linear (default) or :cubic (monotone cubics through every point:
        # smooth knees, never overshooting).  Outputs must not decrease.
        # Outside the points the curve continues its end slopes.
        #
        # A block maps input dB to output dB (plain numbers), sampled every +step+ dB over
        # +over+ (default -100..12) and joined by monotone cubics.
        #
        # Times: +attack+ is how fast the gain falls, +release+ how fast it
        # rises, +upward_attack+ (default +attack+) how fast it falls while
        # above 0 dB (a boost).  The gain is limited to
        # +min_gain+..+max_gain+ (gains like -40.db and 12.db; unlimited by
        # default).  The other options are as for #compress (+auto_makeup:+
        # too: the whole gain change at -18 dBFS, or a level given, back).
        #
        # Examples (bin/sound.rb):
        #     play drums.compand(-60.db => -70.db, -30.db => -30.db, 0.db => -10.db, interpolation: :cubic)   # glue with a soft floor
        #     play pad.compand([[-60.db, -80.db], [-40.db, -40.db, :smooth], [0.db, -12.db]])
        #     play noisy.compand { |db| db < -50 ? db * 2 + 50 : db }                      # 1:2 expander below -50
        def compand(points = nil, interpolation: :linear, over: -100..12, step: 1, attack: 0.005, release: 0.1, hold: 0,
                    makeup: 0.db, sidechain: nil, detector: :peak, rms: 0.01, link: true, lookahead: 0,
                    min_gain: nil, max_gain: nil, upward_attack: nil, mix: 1, auto_makeup: false, **more_points, &block)
          bad = more_points.keys.reject { |k| k.is_a?(Numeric) }
          raise ArgumentError, "Unknown compand options: #{bad.map(&:inspect).join(', ')}" unless bad.empty?

          curve = if points.is_a?(Dynamics::Transfer)
            raise ArgumentError, 'Give compand a transfer curve, points, or a block, not several' if block || !more_points.empty?
            points
          elsif block
            raise ArgumentError, 'Give compand points or a block, not both' if points || !more_points.empty?
            Dynamics::Transfer.from_block(over, step: step, &block)
          end
          rows = curve ? nil : DynamicsMethods.point_rows(points, more_points, 'compand', interpolation: interpolation)

          cells = EffectSection.new(DynamicsSettings::Compand, :compand, self)
          fixed = {
            down: cells.live_time(:attack, attack), up: cells.live_time(:release, release), hold: cells.live_time(:hold, hold), hold_up: true,
            rms: cells.live_time(:rms, rms), link: link, sidechain: DynamicsSettings.side(cells, sidechain), lookahead: lookahead,
            boost: upward_attack.nil? ? nil : cells.live_time(:upward_attack, upward_attack), mix: cells.live(:mix, mix),
          }
          cells.off(:upward_attack, 'without upward_attack: gain above 1 falls at the attack') if upward_attack.nil?
          values = { makeup: makeup, auto_makeup: auto_makeup, detector: detector, min_gain: min_gain, max_gain: max_gain }
          %i[min_gain max_gain].each { |n| cells.off(n, "without #{n}: the curve alone says how far it goes") if values[n].nil? }
          if points.is_a?(MB::Sound::Curve) then cells.off(:interpolation, 'the curve says how it goes between its points')
          elsif rows then values[:interpolation] = interpolation
          else cells.off(:interpolation, 'the curve is made of a block or given whole')
          end

          DynamicsSettings.compander(self, cells, fixed, values) do |v|
            most = v[:max_gain].nil? ? Float::INFINITY : DynamicsMethods.gain_db(v[:max_gain], 'max_gain')
            least = v[:min_gain].nil? ? -Float::INFINITY : DynamicsMethods.gain_db(v[:min_gain], 'min_gain', zero: true)
            {
              transfer: curve || Dynamics::Transfer.points(rows, interpolation: v[:interpolation] || :linear), detector: v[:detector], makeup: dyn_makeup(v[:makeup]),
              # (in a track the lower stops at the higher, as one turned there does)
              min_gain: cells.live? ? MB::M.min(least, most) : least, max_gain: most,
              auto_makeup: DynamicsMethods.auto_reference(v[:auto_makeup]),
            }
          end
        end
        alias compander compand

        # A lookahead brickwall limiter (Dynamics::Limiter): output stays under
        # +ceiling+.  The output stays at or under +ceiling+ (-1 dB by default;
        # with +true_peak+, its inter-sample peaks too, within about 0.1 dB),
        # the gain ramping down over +lookahead+ before each peak and recovering
        # over +release+.  Adds +lookahead+ of latency (plus 6 samples with
        # +true_peak+).
        #
        # Example (bin/sound.rb):
        #     master { |mix| mix.limit(ceiling: -1.db, release: 80.ms) }
        #     # Hot mixes: a softclip in front takes the peaks the limiter
        #     # would pump on (the maintainer's pick on the dynamics bench)
        #     master { |mix| mix.softclip(0.7, 1).limit(ceiling: -1.db, release: 60.ms) }
        def limit(ceiling: -1.db, lookahead: 0.0015, release: 0.1, true_peak: true, link: true)
          cells = EffectSection.new(DynamicsSettings::Limit, :limit, self)
          node = Dynamics::Limiter.new(outputs, ceiling: ceiling, lookahead: lookahead, release: release, true_peak: true_peak, link: link)
          DynamicsSettings.turning(node, cells, { ceiling: ceiling, release: release })
        end
        alias limiter limit
        alias brickwall limit

        # A transient shaper: attack and sustain levels.
        #
        # See Dynamics::TransientShaper.
        #
        # Envelope followers of different speeds tell an attack (a fast
        # follower running ahead of a slow-attack one) from a decaying tail
        # (a slow-release follower staying above the fast one), whatever the
        # level, so +attack+ (`6.db` punchier, `-6.db` softer) moves every
        # onset by up to that much and +sustain+ (`6.db` longer, `-9.db`
        # tighter, drier) every tail.  +attack_time+ (default 10 ms) is how
        # long an onset counts as attack, +sustain_time+ (300 ms) how long
        # a tail is followed, +release+ (50 ms) how fast the fast followers
        # fall.  +attack+ and +sustain+ may be nodes (knobs; linear gains,
        # read as dB every sample).  Linked across channels (+link+).  No
        # latency.
        #
        # For one band only, split first: `drums.bands(200.hz) { |lo, hi|
        # [lo, hi.transients(attack: 6.db)] }`.
        #
        # Examples (bin/sound.rb):
        #     play drums.transients(attack: 6.db)                  # punchier hits
        #     play drums.transients(attack: -6.db, sustain: 6.db)  # softer hits, longer tails
        #     play room_mic.transients(sustain: -12.db)            # less room
        def transients(attack: 0.db, sustain: 0.db, attack_time: 0.01, sustain_time: 0.3, release: 0.05, link: true)
          cells = EffectSection.new(DynamicsSettings::Transients, :transients, self)
          values = { attack: attack, sustain: sustain, attack_time: attack_time, sustain_time: sustain_time, release: release }
          DynamicsSettings.turning(Dynamics::TransientShaper.new(outputs, **values, link: link), cells, values)
        end
        alias transient_shaper transients

        # This sound's level (envelope follower).
        #
        # How loud the sound is at each moment, as a signal that moves
        # anything.  See Dynamics::EnvelopeFollower.
        #
        # The level is linear, 0 in silence and about 1 for a full-scale sine,
        # so `noise * keys.envelope` is noise as loud as the keys.  It rises
        # over +attack+ (default 5 ms) and falls over +release+ (100 ms);
        # both follow knobs, LFOs, and the tempo (`release: 1.n8`).  Where
        # `env` and `adsr` make an envelope from a note, this makes one from
        # a sound.
        #
        # +detector+ says what is measured: :peak (default), the waveform's
        # peaks; :rms, its power over +rms+ (10 ms; a sine reads 0.71),
        # nearer to loudness, and the steadiest on low notes with a fast
        # +release+; or :hilbert, the magnitude of the analytic signal
        # (#hilbert_iir), which holds still on a sine but follows the beats
        # of a rich sound's harmonics, and may go above 1 (a full-scale
        # saw reads up to 1.7).
        #
        # Stereo gives one level for both sides, the louder's (+link+);
        # `link: false` gives each side its own.  `db: true` gives the level
        # in dB, -200 in silence.  No latency.
        #
        # Examples (bin/sound.rb):
        #     play keys + noise.hp1(3000) * keys.envelope(release: 0.3) * 0.2   # hiss that breathes with the keys
        #     play pad.lp4(300 + drums.envelope(release: 0.2) * 4000)           # each hit opens the filter
        #     play noise * bass.envelope(detector: :rms, release: 20.ms)        # fast, with less buzz from the bass's own cycles
        def envelope(attack: 0.005, release: 0.1, detector: :peak, rms: 0.01, link: true, db: false)
          cells = EffectSection.new(DynamicsSettings::Follower, :envelope, self)
          node = Dynamics::EnvelopeFollower.new(
            outputs, attack: cells.live_time(:attack, attack), release: cells.live_time(:release, release), rms: cells.live_time(:rms, rms),
            detector: detector, link: link, db: db
          )
          cells.hand(:detector, detector) { |d| node.detector = d }
          cells.built(node.channel_count == 1 ? node.outputs[0] : node)
        end

        # Splits this signal into Linkwitz-Riley bands for the block to process.
        # The bands split at +frequencies+ (Hz numbers or Pitches, increasing)
        # with crossovers of +order+ 2, 4 (default), or 8; the block gets one
        # node per band (a bundle per band for multichannel input), low to high,
        # and the result is the sum of what it returns (an Array of nodes or
        # bundles, one-channel results used for every channel).  Untouched bands
        # sum back to the input through an allpass (flat).  Without a block,
        # returns the bands as an Array.
        #
        # Examples (bin/sound.rb):
        #     play drums.bands(150.hz, 3000.hz) { |lo, mid, hi| [lo.compress(ratio: 4), mid, hi.at(-3.db)] }
        #     play mix.bands(300) { |lo, hi| [lo.mono, hi] }   # mono bass
        def bands(*frequencies, order: 4)
          frequencies = frequencies.flatten
          chans = outputs
          cells = EffectSection.new(DynamicsSettings::Bands, :bands, self)
          wanted = frequencies.map { |f| Dynamics::Crossover.hz(f) }
          # (in a track they may cross, as edges turned past each other do:
          # the code printed of that loads)
          crossed = cells.live? && wanted.all? { |f| f.is_a?(Numeric) && f > 0 } && wanted.each_cons(2).any? { |a, b| a >= b }
          splits = chans.map { |c|
            next Dynamics::Crossover.new(c, wanted, order: order) unless crossed
            Dynamics::Crossover.new(c, wanted.each_index.map { |i| i + 1.0 }, order: order).tap { |s| s.retune(wanted) }
          }
          band_nodes = Array.new(frequencies.length + 1) { |b|
            nodes = splits.map { |s| s.outputs[b] }
            nodes.length == 1 ? nodes[0] : Channels.new(nodes)
          }
          # (the section is on the bands, not on their sum: what the block
          # makes of them keeps its own names)
          if cells.live?
            cells.members(:edge, :frequency, frequencies.length) { |i| i }.each_with_index do |key, i|
              cells.hand(key, wanted[i]) { |hz|
                wanted[i] = hz
                splits.each { |s| s.retune(wanted) }
              }
            end
            cells.built(Channels.new(splits.flat_map(&:outputs)))
          end
          return band_nodes unless block_given?

          results = yield(*band_nodes)
          results = [results] unless results.is_a?(Array)
          raise ArgumentError, 'The bands block must return at least one node' if results.empty?
          summed = Array.new(chans.length) { |c|
            parts = results.map { |r|
              raise ArgumentError, "The bands block must return graph nodes or bundles (got #{r.class})" unless r.is_a?(GraphNode) || r.is_a?(MultiOutput)
              outs = r.outputs
              if outs.length == 1
                outs[0]
              elsif outs.length == chans.length
                outs[c]
              else
                raise ArgumentError, "A band result has #{outs.length} channels; expected 1 or #{chans.length}"
              end
            }
            parts.length == 1 ? parts[0] : Mixer.new(parts)
          }
          summed.length == 1 ? summed[0] : Channels.new(summed)
        end
        alias multiband bands

        # Makes everything below +frequency+ (Hz or a Pitch) mono.  A stereo
        # pair keeps its mid (L + R) / 2 untouched and highpasses its side
        # (L - R) / 2 with the high half of a Linkwitz-Riley crossover
        # (+order+ 2, 4, 8 as for #bands), so a mix whose lows are already
        # mono passes sample for sample (decks-1, 2026-10-22: the crossover
        # this used to split every channel with put the whole mix through
        # its allpass, which turned kick + sub into taller peaks; Nev's N16
        # measured 2.3 LU lost at a -1 dBTP ceiling on a mix with its side
        # 77 dB under the mid).  Three or more channels still split each
        # channel with #bands and average the low bands.  A mastering option
        # for club systems and vinyl, not something headphone or ambient
        # mixes usually want.  One-channel nodes come back unchanged.
        #
        # Example (bin/sound.rb):
        #     master { |mix| mix.mono_below(120).limit(ceiling: -1.db) }
        def mono_below(frequency, order: 4)
          chans = outputs
          return self if chans.length < 2
          return bands(frequency, order: order) { |lo, hi| [lo.mono, hi] } if chans.length > 2

          dampings = Dynamics::Crossover::ORDERS.fetch(order) {
            raise ArgumentError, "order: is #{Dynamics::Crossover::ORDERS.keys.join(', ')} (got #{order.inspect})"
          }
          # LR2 is one critically damped section (a first-order Butterworth
          # squared), LR4 and LR8 each Butterworth section twice
          dampings = order == 2 ? dampings : dampings + dampings
          cells = EffectSection.new(DynamicsSettings::MonoBelow, :mono_below, self)
          frequency = cells.live(:frequency, frequency)
          mid, side = Channels.new(chans).mid_side.outputs
          dampings.each { |k| side = side.filter(:highpass, cutoff: frequency, quality: 1.0 / k) }
          cells.built(Channels.new([mid, side]).from_mid_side)
        end

        # Presets for #squeeze: crossovers (Hz), depth (the parallel mix),
        # the upward boost's fall time, and per band (low, mid, high) the
        # downward threshold (dB) and ratio, upward threshold (dB) and
        # ratio, attack and release (seconds, scaled by +time+).  Values
        # chosen by ear and measurement.
        # - :default - gentle glue: 3:1 down, 1.5:1 up, half depth
        # - :eleven - over the top: 66:1 down, 4:1 up, full depth, loud and
        #   crunchy (follow it with #limit)
        module Squeeze
          extend MB::Sound::Presettable
          preset_family :squeeze, kind: :effect, keys: %i[split depth upward_attack bands],
            about: 'Three-band upward + downward compression: sig.squeeze(:eleven)',
            apply: ->(name, input, **options) { input.squeeze(name, **options) },
            code: ->(e) { "sig.squeeze(#{e.name.inspect})" }

          preset :default, tags: %i[glue gentle], about: 'Gentle glue: 3:1 down, 1.5:1 up, half depth',
            split: [120, 2500].freeze, depth: 0.5, upward_attack: 0.002,
            bands: [
              { down: -24.db, down_ratio: 3, up: -42.db, up_ratio: 1.5, attack: 0.005, release: 0.2 }.freeze,
              { down: -26.db, down_ratio: 3, up: -44.db, up_ratio: 1.5, attack: 0.0025, release: 0.15 }.freeze,
              { down: -28.db, down_ratio: 3, up: -46.db, up_ratio: 1.5, attack: 0.00125, release: 0.1 }.freeze,
            ].freeze
          preset :eleven, tags: %i[extreme loud crunchy], about: 'Over the top: 66:1 down, 4:1 up, full depth (follow it with #limit)',
            split: [88.3, 2500].freeze, depth: 1.0, upward_attack: 0.0005,
            bands: [
              { down: -28.db, down_ratio: 66, up: -46.db, up_ratio: 4, attack: 0.003, release: 0.15 }.freeze,
              { down: -30.db, down_ratio: 66, up: -48.db, up_ratio: 4, attack: 0.0015, release: 0.1 }.freeze,
              { down: -32.db, down_ratio: 66, up: -50.db, up_ratio: 4, attack: 0.00075, release: 0.06 }.freeze,
            ].freeze
        end

        # Multiband upward + downward compression ("squeeze it to eleven").
        # Three LR4 bands, each compressed downward above a
        # threshold and upward below a lower one (at most +max_gain+ of lift,
        # default 24.db), with :auto makeup per band.  +preset+ is :default
        # (gentle glue) or :eleven (the extreme setting; see
        # Squeeze.presets).  +downward+ and +upward+ (0..1) scale the ratios
        # toward 1:1; +time+ scales attack and release; +depth+ (0..1, default
        # from the preset) mixes each compressed band with the plain band
        # (phase-aligned); +split+ overrides the crossovers; +gain+ is an output
        # gain (`3.db`).  Every band looks +lookahead+ ahead (default 2 ms, the
        # node's latency) so the fast attacks catch transients.  Master-chain
        # friendly (about 0.7% of realtime per stereo 800-sample buffer).
        # +auto_makeup:+ (off by default) replaces each band's :auto makeup
        # (half the gain change at 0 dBFS back) with #compress's
        # reference-level one (true: -18 dBFS of band level, or a level).
        #
        # Examples (bin/sound.rb):
        #     play drums.squeeze                     # gentle
        #     play drums.squeeze(:eleven).limit       # crunchy, loud
        #     master { |mix| mix.squeeze(depth: 0.3, time: 0.5) }
        def squeeze(preset = :default, depth: nil, time: 1.0, upward: 1.0, downward: 1.0, split: nil, gain: 0.db, max_gain: 24.db, lookahead: 0.002,
                    auto_makeup: false)
          settings = Squeeze.preset_settings(preset)
          depth, time, upward, downward = [depth, time, upward, downward].map { |v| GraphNode.build_setting(v) }
          depth ||= settings[:depth]
          split ||= settings[:split]
          raise ArgumentError, "Squeeze depth must be 0..1 (got #{depth.inspect})" unless depth.is_a?(Numeric) && (0..1).cover?(depth)
          raise ArgumentError, 'Squeeze splits three bands: give two crossover frequencies' unless split.length == 2
          raise ArgumentError, "Squeeze time must be above 0 (got #{time.inspect})" unless time.is_a?(Numeric) && time > 0
          [upward, downward].each { |v| raise ArgumentError, "Squeeze upward/downward must be 0..1 (got #{v.inspect})" unless v.is_a?(Numeric) && (0..1).cover?(v) }

          cells = EffectSection.new(DynamicsSettings::Squeeze, :squeeze, self)
          depth = cells.live(:depth, depth)
          time = cells.live(:time, time)
          ratio = ->(amount, full) { 1.0 / (1.0 - amount * (1.0 - 1.0 / full)) }
          squeezed = []
          edges = nil
          out = bands(*split) { |*bs|
            edges = bs[0].outputs[0].builder_section
            bs.each_with_index.map { |b, i|
              s = settings[:bands][i]
              b.compress(
                threshold: s[:down], ratio: ratio.(downward, s[:down_ratio]), knee: 6,
                attack: cells.derive(time) { |t| s[:attack] * t }, release: cells.derive(time) { |t| s[:release] * t },
                upward_threshold: s[:up], upward_ratio: ratio.(upward, s[:up_ratio]), upward_attack: cells.derive(time) { |t| settings[:upward_attack] * t },
                max_gain: max_gain, mix: depth, lookahead: lookahead,
                **(auto_makeup ? { auto_makeup: auto_makeup } : { makeup: :auto }),
              ).tap { |c| squeezed << c.outputs[0].builder_section }
            }
          }
          cells.members(:split, :frequency, 2) { |i| [:split, i] }.each_with_index do |key, i|
            cells.hand(key, Dynamics::Crossover.hz(split[i])) { |hz| edges.give(:"edge[#{i}]/frequency", hz) }
          end
          bands_of = settings[:bands]
          cells.hand(:upward, upward) { |v| squeezed.each_with_index { |sec, i| sec.give(:upward_ratio, ratio.(v, bands_of[i][:up_ratio])) } }
          cells.hand(:downward, downward) { |v| squeezed.each_with_index { |sec, i| sec.give(:ratio, ratio.(v, bands_of[i][:down_ratio])) } }
          cells.hand(:max_gain, max_gain) { |v| squeezed.each { |sec| sec.give(:max_gain, v) } }

          gain = 10.0 ** (DynamicsMethods.gain_db(gain, 'gain') / 20.0)
          return out if gain == 1 && !cells.live?
          cells.built(out * cells.live(:gain, gain))
        end

        # Drum smash: wet room, deep compressor, softclip.
        #
        # A drum room smash (GraphNode::RoomSmash): this signal through a
        # fully wet small room, a compressor with a very low threshold whose
        # makeup follows the threshold, and a softclip on the attacks,
        # blended against the dry signal.  Knobs (numbers or nodes):
        #
        # +:room+ - the room's level against the dry sound (linear gain, or
        #   dB like -6.db; default 1)
        # +:smash+ - 0..1, how hard: the threshold from -10 dB (0) to -60 dB
        #   (1; default 0.8, -50 dB), the makeup moving with it
        # +:punch+ - the attack (seconds, 5.ms, or a node; default 5 ms):
        #   longer lets more of each hit through, and clip
        # +:drive+ - gain into the clipper (dB like 6.db, or a linear gain;
        #   default 6.db)
        # +:blend+ - 0..1, smashed against dry, a linear crossfade (0.5 is
        #   "New York" parallel compression; default 1, smashed alone)
        # +:clip+ - the clipper curve: :firm (default, softclip(0.5, 0.75)),
        #   :soft (softclip(0.7, 1)), :hard, or :crush (attacks capped lower)
        #   (see RoomSmash::CLIPS)
        #
        # +preset+ is :room_smash (the defaults), :slow_smash (the
        # 2026-11-21 live chain: 250 ms attack, 6 dB of drive), or a :smash
        # preset from a library shelf (`L.fx.room_smash`).  Stereo in, stereo out (the
        # room's lows mono below 120 Hz); mono in, mono out.
        #
        # Examples (bin/sound.rb):
        #     track :drums, kit(:acoustic); bg :drums, L.gen.beat.rock
        #     fx :drums, :room_smash                                      # a track insert
        #     master { it.room_smash(smash: 0.6, blend: 0.5).master }     # parallel, on the mix
        #     fx :drums, ->(s) { s.room_smash(smash: knob(:smash, 0.8), clip: :hard) }
        def room_smash(preset = nil, **options)
          RoomSmash.build(self, preset, **options)
        end

        private

        # #expand's and #noise_gate's node, with +cells+ for its settings.
        def dyn_expand(cells, threshold:, ratio:, knee:, range:, attack:, release:, hold:, makeup:, sidechain:, detector:, rms:, link:, lookahead:, mix:)
          curve = DynamicsMethods.live_curve(threshold, ratio, :expand)
          fixed = {
            down: cells.live_time(:release, release), up: cells.live_time(:attack, attack), hold: cells.live_time(:hold, hold), hold_up: false,
            rms: cells.live_time(:rms, rms), link: link, sidechain: DynamicsSettings.side(cells, sidechain), lookahead: lookahead,
            mix: cells.live(:mix, mix), shift: curve[2], scale: curve[3],
          }
          values = { threshold: threshold, ratio: ratio, knee: knee, range: range, makeup: makeup, detector: detector }
          DynamicsSettings.compander(self, cells, fixed, values) do |v|
            t, slope = DynamicsMethods.curve_corner(v[:threshold], v[:ratio], :expand)
            r = DynamicsMethods.level_db(v[:range], 'range', zero: true)
            raise ArgumentError, 'range must be at most 0 dB' if r > 0
            desc = "expand #{threshold.respond_to?(:sample) ? 'live' : "#{dyn_fmt_db(t)} dB"} #{ratio.respond_to?(:sample) ? 'live ratio' : "1:#{dyn_fmt_ratio(v[:ratio], false)}"}, range #{dyn_fmt_db(r)} dB"
            {
              transfer: Dynamics::Transfer.corners(t, [[t, slope, 1.0]], knee: v[:knee], description: desc), detector: v[:detector],
              makeup: dyn_makeup(v[:makeup]), min_gain: r, max_gain: 0.0,
            }
          end
        end

        # #duck's (+word+ :duck) or #swell's node.
        def dyn_sidechained(word, settings, amount:, threshold:, knee:, attack:, release:, hold:, detector:, rms:, link:, sidechain:, lookahead:)
          cells = EffectSection.new(settings, word, self)
          duck = word == :duck
          curve = DynamicsMethods.live_curve(threshold, nil, word)
          att = cells.live_time(:attack, attack)
          rel = cells.live_time(:release, release)
          fixed = {
            down: duck ? att : rel, up: duck ? rel : att, hold: cells.live_time(:hold, hold), hold_up: duck,
            rms: cells.live_time(:rms, rms), link: link, sidechain: DynamicsSettings.side(cells, sidechain), lookahead: lookahead, shift: curve[2],
          }
          values = { amount: cells.signed(:amount, amount), threshold: threshold, knee: knee, detector: detector }
          DynamicsSettings.compander(self, cells, fixed, values) do |v|
            a = duck ? -Decibels.reduction_db(v[:amount], 'amount') : Decibels.boost_db(v[:amount], 'amount')
            t, = DynamicsMethods.curve_corner(v[:threshold], nil, word)
            desc = "#{word} #{dyn_fmt_db(a)} dB above #{threshold.respond_to?(:sample) ? 'a live threshold' : "#{dyn_fmt_db(t)} dB"}"
            {
              transfer: Dynamics::Transfer.corners(t, [[t, 1.0, duck ? 0.0 : 2.0]], knee: v[:knee], description: desc), detector: v[:detector],
              min_gain: duck ? a : 0.0, max_gain: duck ? 0.0 : a,
            }
          end
        end

        # +makeup+ for Dynamics: :auto, or dB from a Decibels value or a
        # linear gain (see the Units note above).
        def dyn_makeup(makeup)
          makeup == :auto ? :auto : DynamicsMethods.gain_db(makeup, 'makeup')
        end

        # Returns +node+'s single output for one channel, else the bundle.
        def finish_dynamics(node)
          node.channel_count == 1 ? node.outputs[0] : node
        end

        def dyn_fmt_db(v)
          v.finite? ? MB::M.sigfigs(v, 3).to_s.sub(/\.0\z/, '') : v.to_s
        end

        def dyn_fmt_ratio(r, colon_one = true)
          s = r.to_f.infinite? ? 'inf' : MB::M.sigfigs(r.to_f, 3).to_s.sub(/\.0\z/, '')
          colon_one ? "#{s}:1" : s
        end
      end
    end
  end
end
