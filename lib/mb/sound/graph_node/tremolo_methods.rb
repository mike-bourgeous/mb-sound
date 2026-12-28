module MB
  module Sound
    module GraphNode
      # Amplitude modulation: #tremolo (aliases #trem, #amplitude_modulation),
      # a Tremolo node driven by a library LFO (a Tone made with Tone#lfo, a
      # tempo-synced Duration#lfo, or a Tone reading a drawn Wavetable), with
      # dry/wet through BlendMethods#blend.  Handles channels itself (each
      # channel's LFO is offset by +stereo_phase:+), so it isn't run per
      # channel (ChannelDispatch::EXCLUDED).  Included in GraphNode and
      # Channels.
      module TremoloMethods
        # Named LFO shapes (Notes::LFO_SHAPES, the per-voice LFO's names:
        # :sine, :triangle, :saw (rising), :square, :random (sample and
        # hold), with their aliases), plus SMOOTH_RANDOM's.
        def self.shapes
          # (built on first use: Notes loads after GraphNode)
          @shapes ||= MB::Sound::Notes::LFO_SHAPES.merge(SMOOTH_RANDOM).freeze
        end

        # Tremolo's own shape names: a random value each cycle, glided to
        # over the whole cycle (an S-curve; effects-3: the maintainer heard
        # :random's held steps as "not smoothing").
        SMOOTH_RANDOM = { smooth_random: :smooth_noise, wander: :smooth_noise }.freeze

        # Samples per cycle of a drawn shape's wavetable (a multiple of 1000,
        # so points at thousandths of a cycle, Sony Amplitude Modulation's
        # resolution, and the default seam's ends land on table samples).
        DRAWN_SIZE = 16000

        # The seam (fraction of a cycle) that `seam: true` gives: the width
        # of Sony Amplitude Modulation's "blend graph edges" (5% before the
        # end of the cycle to 5% after its start).  Its blend is the :jump
        # seam mode (measured, the .acd study 2026-11-11); the :line mode
        # matches it only for a sawtooth (straight through the wrap).
        DEFAULT_SEAM = 0.1

        # `seam: :auto` (effects-3, the maintainer: "Like 3ms-ish ... a
        # default of 3ms if .1 is longer, or .1 if .1 is shorter than 3ms,
        # maybe with a smooth knee"): the seam in cycles is the smaller of
        # DEFAULT_SEAM and AUTO_SEAM_TIME seconds at the LFO's rate, joined
        # by a p-norm knee of AUTO_SEAM_KNEE ((a^-p + b^-p)^(-1/p): at the
        # crossing, about 33 Hz, 0.84 of either), rounded to an even number
        # of table samples (at least 2).
        AUTO_SEAM_TIME = 0.003
        AUTO_SEAM_KNEE = 4.0

        # Seconds over which shape: :random glides to each new level unless
        # +:smooth+ is given (effects-4; the maintainer wanted "3ms smooth"
        # on the held steps; `smooth: 0` keeps the hard steps).
        RANDOM_SMOOTH = 0.003

        # Ways #tremolo's +:seam+ blends the wrap (+:seam_mode+): :line
        # draws a straight line across the seam whatever the shape does
        # there, :jump takes out only the jump between the shape's end and
        # start, spread over the seam, keeping the shape's own lines.
        SEAM_MODES = %i[line jump].freeze

        # Wavetables of drawn shapes, by [curve, seam] (see .drawn_table).
        @drawn = {}
        @drawn_lock = Mutex.new

        # Most drawn tables kept (the oldest goes first).
        DRAWN_KEPT = 64

        # Tremolo: swings this signal's level down by +depth:+ along an LFO.
        # The level moves between unity and the trough +rate+ times a second,
        # along +shape+ (amplitude modulation).
        #
        # +rate+ - Hz (a number, a Pitch like `5.hz`, or a node of Hz), or
        #          a musical length (`1.n8`, `2.bars`, `lfo_bars.bars`): one
        #          cycle per length, following the tempo and locked to the
        #          timeline (Duration#lfo), or a Length per cycle
        #          (`0.25.seconds`); read by ModulationLfo.rate_tone, as the
        #          phaser's, flanger's, and rotary's rates are.
        # +:depth+ - How far down the trough goes, read like a ducking
        #            amount: -12.db or 12.db is 12 dB down, a bare number
        #            the trough's linear gain (0.25 = 12 dB down, 0 = a full
        #            cut), `(-Float::INFINITY).db` a full cut too; or a node of the
        #            trough's linear gain.  Default 12 dB.
        # +:shape+ - :sine (default), :triangle (:tri), :saw (rising;
        #            :ramp), :square (:sqr), :random (:noise, :sh; a value
        #            held each cycle: steps, each glided to over 3 ms; see
        #            +:smooth+), :smooth_random (:wander; a
        #            random value each cycle, glided to along an S-curve
        #            over the whole cycle, so no steps; needs a fixed rate:
        #            Hz, a Pitch, a musical length, or a Length), or a
        #            drawn shape, a curve by its points (`Curve[0 => 1, 0.25
        #            => [1, -1], 1 => -1]`, Curve::Points): x the position in
        #            the cycle (0..1; a pair makes a jump) and the level
        #            there (-1 the trough, 1 unity), joined by straight lines
        #            (in dB with `law: :db`) or the curve's own shapes, from
        #            the last point to the first too (see .drawn_table).
        # +:phase+ - Starting phase in cycles (or a Phase); a tempo LFO keeps
        #            that offset from the timeline.  Every shape is at its
        #            middle rising at phase 0, as in Notes#lfo, except drawn
        #            shapes, which start at x = 0.
        # +:stereo_phase+ - The right channel's LFO leads the left's by this
        #            many cycles (0.5: one side up while the other is down,
        #            an auto-panner).  A mono input becomes a stereo bundle
        #            when it is nonzero; with more channels, channel k of N
        #            leads by k / (N - 1) of it.
        # +:seam+ - Drawn shapes only: blends the end of the cycle into its
        #            start, so a jump at the wrap doesn't click; how is
        #            +:seam_mode+.  true or :auto (effects-4) takes about 3
        #            ms, or 0.1 of a cycle where that is shorter (above about
        #            33 Hz), with a smooth knee between (.auto_seam; from the
        #            rate when built, so a node rate gets 0.1); a Length
        #            (`3.ms`, `1.n64`) takes that long (at most a cycle; needs
        #            a fixed rate); a number is a fraction of a cycle (0.1 is
        #            Sony Amplitude Modulation's "blend graph edges").
        # +:seam_mode+ - :line (default): a straight line across the seam,
        #            from the shape's value seam / 2 before the end to its
        #            value seam / 2 after the start, whatever it does in
        #            between (a trough at the wrap is cut off).  :jump: only
        #            the jump between the shape's last and first values is
        #            taken out, half of it ramped in over each side of the
        #            seam, so the shape keeps its own lines and a shape whose
        #            ends meet plays as drawn.  :jump is what Sony Amplitude
        #            Modulation's "blend graph edges" does; the two agree only
        #            for a sawtooth (straight through the wrap).
        # +:law+ - :db (default; the gain moves evenly in dB, stopping at
        #            +:floor+, -80 dB, for deeper troughs) or :linear (evenly
        #            in amplitude, the classic tremolo); a number from 0
        #            (:linear) to 1 (:db) blends the two; a Curve or curve
        #            name (:sqrt, :sine_out, :bounce, `Curve[:back,
        #            overshoot: 0.3]`) maps the LFO from its bottom to its top
        #            onto the gain from the trough to unity.  See Tremolo.
        # +:smooth+ - Smooths the LFO over this length (GraphNode#smooth;
        #            e.g. `5.ms` to soften a square's clicks); nil (default)
        #            keeps exact edges, except for shape: :random, whose
        #            steps glide over RANDOM_SMOOTH (3 ms) unless +:smooth+
        #            says otherwise (0 for the hard steps).
        # +:mix+ - 1 (default) all tremolo, 0 dry, between them a linear
        #            crossfade through #blend (a number, knob name, or node).
        # +:seed+ - For the random shapes (default: drawn from MB::Sound.seed).
        #
        # Returns the Tremolo node (a Channels bundle for several channels).
        #
        # Examples (bin/sound.rb):
        #     play 220.hz.saw.at(-12.db).tremolo(5, depth: 12.db)
        #     play 220.hz.saw.at(-12.db).tremolo(1.n8, shape: :square, depth: 0, law: :linear, smooth: 3.ms)
        #     play 110.hz.saw.at(-12.db).trem(1.n16, shape: Curve[0 => 1, 0.25 => -1, 1 => -1])   # a gate on each 16th
        #     play 110.hz.saw.at(-12.db).trem(1.n8, shape: Curve[0 => -1, 0.5 => 1, 1 => 0], seam: true, seam_mode: :jump)   # the jump at the wrap smoothed out
        #     play keys.tremolo(1.bar, stereo_phase: 0.5, depth: 24.db, shape: :triangle)   # auto-pan
        #     play pad.tremolo(1.n4, depth: 0, law: 0.3)        # a full cut, 30% of the way from linear to dB
        #     play pad.tremolo(1.n4, depth: 0, law: :bounce)    # the gain bounces up off the trough
        def tremolo(rate = 5.0, depth: 12.db, shape: :sine, phase: 0, stereo_phase: 0, seam: nil, seam_mode: :line, law: :db,
                    floor: Tremolo::DEFAULT_FLOOR.db, smooth: nil, mix: 1, seed: nil)
          cells = EffectSection.new(TremoloSettings, :tremolo, self)
          amount = mix == 1 && !cells.live? ? nil : cells.live(:mix, BlendMethods.amount(mix))
          # (build-time settings: a graph document's params become their numbers)
          phase = GraphNode.build_setting(phase)
          stereo_phase = GraphNode.build_setting(stereo_phase)
          seam = TremoloMethods.seam_cycles(GraphNode.build_setting(seam), rate)
          shape = TremoloMethods.old_shape(shape) if shape.is_a?(Array)
          drawn = TremoloMethods.drawn?(shape)
          wave = drawn ? nil : TremoloMethods.shapes.fetch(shape) {
            raise ArgumentError, "tremolo shape: is one of #{TremoloMethods.shapes.keys.map(&:inspect).join(', ')} or a curve drawn by its points, Curve[0 => 1, 0.25 => -1, 1 => -1] (got #{shape.inspect})"
          }
          raise ArgumentError, 'tremolo seam: is for drawn shapes (Curve[0 => 1, 0.25 => -1, 1 => -1])' if seam && !drawn
          unless SEAM_MODES.include?(seam_mode)
            raise ArgumentError, "tremolo seam_mode: is #{SEAM_MODES.map(&:inspect).join(' or ')} (got #{seam_mode.inspect})"
          end
          table = drawn ? TremoloMethods.drawn_table(shape, seam: seam, mode: seam_mode) : nil
          phase = Phase.cycles(phase)
          raise ArgumentError, "tremolo phase: must be a number of cycles or a Phase (got #{phase.inspect})" unless phase.is_a?(Numeric)
          stereo_phase = Phase.cycles(stereo_phase)
          raise ArgumentError, "tremolo stereo_phase: must be a number of cycles or a Phase (got #{stereo_phase.inspect})" unless stereo_phase.is_a?(Numeric)
          TremoloMethods.check_rate(rate)
          law = Tremolo.check_law(law)
          seed = MB::Sound.next_seed if (wave == :noise || wave == :smooth_noise) && seed.nil?
          smooth = GraphNode.build_setting(smooth) unless smooth.nil? || smooth.respond_to?(:sample)
          if wave == :smooth_noise
            # (one cycle: each new value is reached as the next arrives)
            smooth ||= TremoloMethods.period(rate)
            wave = :noise
          elsif wave == :noise
            # (effects-4, the maintainer: "I was looking for 3ms smooth")
            smooth = RANDOM_SMOOTH if smooth.nil?
          end
          smooth = nil if smooth.is_a?(Numeric) && smooth == 0

          %i[stereo_phase phase].each { |n| cells.off(n, 'the LFO starts there: it is read once') }
          if wave == :noise && smooth && !smooth.respond_to?(:sample) && smooth != RANDOM_SMOOTH then cells.off(:rate, 'it glides over one cycle of the rate written')
          else rate = cells.live(:rate, rate)
          end
          written = depth.respond_to?(:sample) ? nil : Decibels.reduction_db(depth, 'depth')
          depth = cells.live(:depth, 10.0 ** (-written / 20.0)) if written && cells.live?
          written = nil unless cells.live?
          nodes = []

          build = lambda do |src|
            inputs = src.outputs
            inputs = [inputs[0], inputs[0]] if inputs.length == 1 && stereo_phase != 0
            count = inputs.length
            # (one LFO per distinct phase, shared by channels through Tees)
            lfos = {}
            outs = inputs.each_with_index.map do |input, k|
              offset = count == 1 ? 0 : stereo_phase * k / (count - 1).to_f
              mod = (lfos[offset] ||= TremoloMethods.lfo(rate, wave, table, phase + offset, smooth, seed, input.sample_rate))
              Tremolo.new(input, mod, depth: depth, law: law, floor: floor, written: written).tap { |t| nodes << t }
            end
            outs.length == 1 ? outs[0] : Channels.new(outs)
          end

          out = build.(self)
          cells.hand(:law, law) { |v| nodes.each { |t| t.law = v } } if Tremolo::LAWS.include?(law)
          cells.off(:law, 'it is a curve or a blend of the two') unless Tremolo::LAWS.include?(law)
          cells.hand(:floor, cells.signed(:floor, floor)) { |v| nodes.each { |t| t.floor = v } }
          return cells.built(out) if amount.nil?

          dry = cells.derive(amount) { |m| BlendMethods.gains(m, :linear)[0] }
          cells.built(self * dry + out * amount)
        end
        alias trem tremolo
        alias amplitude_modulation tremolo

        # The seam in cycles that `seam: :auto` gives at +rate+ (a #tremolo
        # rate): about AUTO_SEAM_TIME seconds, at most about DEFAULT_SEAM of
        # a cycle, with a knee (see AUTO_SEAM_TIME); a tempo rate is read at
        # the current tempo, and a node rate (no fixed cycle) gets
        # DEFAULT_SEAM.
        def self.auto_seam(rate)
          hz = fixed_hz(rate)
          return DEFAULT_SEAM if hz.nil? || !(hz > 0) || !hz.finite?

          a = DEFAULT_SEAM
          b = AUTO_SEAM_TIME * hz
          p = AUTO_SEAM_KNEE
          table_steps((a**-p + b**-p)**(-1.0 / p))
        end

        # The seam in cycles (or nil) for #tremolo's +:seam+ setting +seam+
        # at +rate+: nil, false, or 0 for none; true or :auto for
        # .auto_seam; a Length for that long at the rate (at most a cycle;
        # raises for a node rate); a number for itself (checked by
        # .drawn_table).  Lengths and :auto round to an even number of
        # table samples (at least 2).
        def self.seam_cycles(seam, rate)
          case seam
          when nil, false then nil
          when true, :auto then auto_seam(rate)
          when Length
            hz = fixed_hz(rate)
            raise ArgumentError, "tremolo seam: #{seam} needs a fixed rate (Hz, a Pitch, a musical length, or a Length; got a node)" if hz.nil?
            secs = seam.to_seconds(sample_rate: 48000)
            raise ArgumentError, "tremolo seam: is a length above 0 (got #{seam})" unless secs.is_a?(Numeric) && secs >= 0 && secs.finite?
            return nil if secs == 0 || hz == 0
            table_steps(MB::M.min(secs * hz, 1.0))
          when Symbol
            raise ArgumentError, "tremolo seam: is true or :auto (about 3 ms), a Length, a fraction of a cycle, or nil (got #{seam.inspect})"
          else
            seam
          end
        end

        # +cycles+ rounded to an even number of drawn-table samples, at
        # least 2, at most the whole table.
        def self.table_steps(cycles)
          steps = ((cycles * DRAWN_SIZE / 2.0).round * 2).clamp(2, DRAWN_SIZE)
          steps / DRAWN_SIZE.to_f
        end

        # The fixed rate in Hz of +rate+ (a #tremolo rate; a tempo rate at
        # the current tempo), or nil for a node rate.
        def self.fixed_hz(rate)
          rate = GraphNode.build_setting(rate) unless rate.respond_to?(:sample)
          case rate
          when Sequence::Duration, Length then 1.0 / rate.to_seconds(sample_rate: 48000)
          when Pitch then rate.constant? ? rate.frequency.to_f : nil
          when Numeric then rate.to_f
          end
        end

        # True if +shape+ is a drawn shape (a curve by its points).
        def self.drawn?(shape)
          shape.is_a?(MB::Sound::Curve) && !shape.points.nil?
        end

        # +shape+, an Array of [x, y] points, as the curve it is: how drawn
        # shapes were written before GraphIO::FORMATS :point_curves.  It plays,
        # since old takes have it, saves and prints as the curve
        # (Recipe.note_drawn_shape), and warns once per calling line with the
        # curve to write; loaders translate it before it gets here.
        def self.old_shape(shape)
          curve = curve_of_rows(shape)
          unless Session.context&.replaying?
            Internal.warn_once_per_site(:tremolo_points, "a drawn tremolo shape is a curve by its points now: shape: #{curve.inspect}")
          end
          curve
        end

        # The curve through +rows+ of [x, y] points (two rows at one x are a
        # jump).
        def self.curve_of_rows(rows)
          if rows.any? && rows.all? { |r| r.is_a?(Array) && r.length == 2 }
            # (a level in dB there was its gain, a number like the others)
            rows = rows.map { |r| r.map { |v| v.is_a?(Decibels) ? v.to_f : v } }
            return MB::Sound::Curve[MB::Sound::Curve::Points.from_rows(rows)]
          end
          raise ArgumentError, "A drawn tremolo shape is a curve by its points, shape: Curve[0 => 1, 0.25 => -1, 1 => -1] (got #{rows.inspect})"
        end

        # Raises unless +rate+ is a rate #tremolo takes.
        def self.check_rate(rate)
          ok = case rate
               when Numeric then rate.real? && rate.finite? && rate >= 0
               when Sequence::Duration, Sequence::NodeDuration, Pitch then true
               when Length then rate.to_seconds > 0 # (a period, as for every modulation effect: ModulationLfo)
               else rate.respond_to?(:sample)
               end
          raise ArgumentError, "tremolo rate is Hz (a number, Pitch, or node), a musical length like 1.n8, or a Length per cycle (got #{rate.inspect})" unless ok
        end

        # One cycle of +rate+ (a #tremolo rate) as a length for #smooth: the
        # musical length itself, a Length, or seconds; raises for a node
        # rate (no fixed cycle).
        def self.period(rate)
          rate = GraphNode.build_setting(rate) unless rate.respond_to?(:sample)
          case rate
          when Sequence::Duration, Length then rate
          when Pitch then 1.0 / rate.oscillator_frequency
          when Numeric
            raise ArgumentError, 'tremolo shape: :smooth_random needs a rate above 0 Hz' unless rate > 0
            1.0 / rate
          else
            raise ArgumentError, 'tremolo shape: :smooth_random glides over one cycle, so it needs a fixed rate (Hz, a Pitch, a musical ' \
              'length, or a Length); for a node rate use shape: :random with smooth: a length'
          end
        end

        # The LFO for #tremolo: a Tone in -1..1 at +rate+ playing +wave+ (a
        # Tone waveform, :noise for sample and hold) or +table+ (a drawn
        # Wavetable), starting at +phase+ cycles, smoothed over +smooth+.
        def self.lfo(rate, wave, table, phase, smooth, seed, sample_rate)
          # (the rate read as every modulation effect reads it)
          tone = ModulationLfo.rate_tone(rate, sample_rate: sample_rate, what: 'tremolo')
          tone = if table
                   tone.wavetable(table)
                 else
                   case wave
                   when :sine then tone
                   when :noise then tone.asquare
                   else tone.public_send(wave)
                   end
                 end
          tone.with_phase(phase % 1) unless phase == 0
          mod = wave == :noise ? tone.sample_hold(range: -1.0..1.0, seed: seed) : tone
          smooth ? mod.smooth(smooth) : mod
        end

        # The value of drawn shape +curve+ (see #tremolo's +:shape+) at
        # +x+ cycles (any number; the shape repeats every cycle): the
        # curve's, and from its last point to its first a cycle later a
        # straight line.  At a jump, +side+ :right (default) gives the value
        # after it, :left the one before.  Exactly at a cycle's start a shape
        # whose first and last values differ jumps too (x = 0 and x = 1 are
        # one place).
        def self.drawn_value(curve, x, side: :right)
          x -= x.floor
          return curve.value(x, side: side) if curve.wraps?
          first = curve.rows[0]
          last = curve.rows[-1]
          return curve.value(x, side: side) if x >= first[0] && (x < last[0] || (x == last[0] && side == :left))
          wrapping(first, last, x)
        end

        # The line from point +last+ to point +first+ a cycle later, at +x+
        # after the one or before the other.
        def self.wrapping(first, last, x)
          before = x < first[0]
          from = before ? last[0] - 1 : last[0]
          width = (before ? first[0] : first[0] + 1) - from
          width == 0 ? last[2] : last[2] + (first[1] - last[2]) * (x - from) / width
        end

        # The value of drawn shape +curve+ at +x+ with the seam blended
        # over +seam+ cycles (see #tremolo's +:seam+ and +:seam_mode+):
        # within seam / 2 of the cycle's start, with +mode+ :line the
        # straight line from the shape's value at 1 - seam / 2 to its value
        # at seam / 2; with :jump the shape's value plus a ramp taking out
        # the jump J between its last value (just before x = 1) and its
        # first (at x = 0): -J (x - (1 - h)) / seam before the wrap and
        # J (h - x) / seam after it (h = seam / 2), within -1..1.
        def self.seamed_value(curve, x, seam, side: :right, mode: :line)
          return drawn_value(curve, x, side: side) if seam.nil? || seam == 0

          h = seam / 2.0
          x -= x.floor
          return drawn_value(curve, x, side: side) if x >= h && x <= 1 - h

          if mode == :jump
            jump = end_value(curve) - drawn_value(curve, 0.0, side: :right)
            ramp = x < h ? jump * (h - x) / seam : -jump * (x - (1 - h)) / seam
            return (drawn_value(curve, x, side: side) + ramp).clamp(-1.0, 1.0)
          end

          a = drawn_value(curve, 1 - h, side: :left)
          b = drawn_value(curve, h, side: :right)
          t = x < h ? x + h : x - (1 - h)
          a + (b - a) * t / seam
        end

        # The value of drawn shape +curve+ just before the end of the cycle
        # (x = 1 approached from below).
        def self.end_value(curve)
          return curve.ends[1] if curve.wraps?
          first = curve.rows[0]
          last = curve.rows[-1]
          last[0] == 1 ? last[1] : wrapping(first, last, 1.0)
        end

        # Drawn shape +curve+ as one cycle of plain numbers (a stretched one:
        # Curve::Points#fit).
        def self.drawn_cycle(curve)
          whole = curve.fit? || curve.x_unit || curve.unit || curve.domain.begin < 0 || curve.domain.end > 1
          return MB::Sound::Curve::Reading.cycle(curve, call: :tremolo, at: :shape, values: -1.0..1.0) if whole
          curve.shaped? ? curve.cycle : curve # (a straight way back is .drawn_value's)
        end

        # Checks drawn shape +curve+.
        def self.check_points(curve)
          curve.rows.each do |x, *y|
            raise ArgumentError, "Drawn tremolo points have x from 0 to 1 (a position in the cycle; got #{x})" unless x >= 0 && x <= 1
            y.each { |v| raise ArgumentError, "Drawn tremolo points have y from -1 (the trough) to 1 (unity; got #{v})" unless v >= -1 && v <= 1 }
          end
          curve
        end

        # The cycle Wavetable of drawn shape +curve+ (see #tremolo's
        # +:shape+ and +:seam+): DRAWN_SIZE samples of the shape (the value
        # after any jump), unfiltered (no levels) and read with linear
        # interpolation, so the lines stay straight and a jump takes one
        # table step (1/16000 of a cycle).  Kept per shape, seam, and seam
        # +mode+ (SEAM_MODES).
        def self.drawn_table(curve, seam: nil, mode: :line)
          curve = check_points(drawn_cycle(curve))
          seam = nil if seam == false || seam == 0
          unless seam.nil? || (seam.is_a?(Numeric) && seam.real? && seam > 0 && seam <= 1)
            raise ArgumentError, "tremolo seam: is a fraction of a cycle (0..1), true or :auto (about 3 ms), a Length, or nil (got #{seam.inspect})"
          end
          seam = seam&.to_f
          raise ArgumentError, "tremolo seam_mode: is #{SEAM_MODES.map(&:inspect).join(' or ')} (got #{mode.inspect})" unless SEAM_MODES.include?(mode)
          mode = :line if seam.nil? # (no seam, one table)
          key = [curve, seam, mode].freeze
          @drawn_lock.synchronize do
            if (t = @drawn.delete(key))
              return @drawn[key] = t
            end
          end

          n = DRAWN_SIZE
          data = Numo::SFloat.cast(Array.new(n) { |i| seamed_value(curve, i / n.to_f, seam, mode: mode) })
          table = MB::Sound::Wavetable.from_samples(data, mips: false, interpolation: :linear, align: false, name: 'tremolo shape')

          @drawn_lock.synchronize do
            @drawn.delete(@drawn.keys.first) while @drawn.length >= DRAWN_KEPT
            @drawn[key] = table
          end
        end
      end
    end
  end
end
