module MB
  module Sound
    module GraphNode
      # Methods that append clipping and quantization to a graph.  Included in
      # GraphNode.
      #
      # The shapers here are antialiased (antiderivative antialiasing; see
      # MB::Sound::Shaper), with half a sample of delay; the a* versions
      # (#aclip, #asoftclip, #aquantize) are the plain shapers, which alias
      # but are exact, for control signals (delay times, envelopes) and
      # deliberate grit.
      module DistortionMethods
        # Hard-clips this node between +min+ and +max+ (nil for no limit),
        # antialiased.  See #aclip for exact clipping of control signals.
        def clip(min, max)
          Shaper.new(self, mode: :clip, p1: min, p2: max).named("clip #{min}..#{max}")
        end

        # Hard-clips like #clip without antialiasing: exact, for control
        # signals.  No added delay, for delay times and envelopes.
        def aclip(min, max)
          Shaper.new(self, mode: :clip, p1: min, p2: max, antialias: false).named("aclip #{min}..#{max}")
        end

        # Adds a soft-clipper to the graph.  Values greater than +threshold+ will
        # be smoothly compressed downward, with a value of infinity producing an
        # output of +limit+.  Linear below the threshold (see
        # MB::Sound::SoftestClip), antialiased (see MB::Sound::Shaper); see
        # #asoftclip for the plain version.
        def softclip(threshold = 0.25, limit = 1.0)
          Shaper.new(self, mode: :softclip, p1: threshold, p2: limit)
        end

        # The plain (aliased) version of #softclip.
        def asoftclip(threshold = 0.25, limit = 1.0)
          Shaper.new(self, mode: :softclip, p1: threshold, p2: limit, antialias: false)
        end

        # Shapes this signal through a tweening curve (MB::Sound::Curve: a
        # name such as :smoothstep (default), :sine, :elastic, :bounce,
        # :steps, :back, a Curve, a Proc, ...; +overshoot:+ and +cycles:+ go
        # to a named curve).  +in:+ (default 0..1) is the input range mapped
        # onto the curve's 0..1, and +out:+ (default 0..1) the output range
        # its 0..1 maps onto (+range:+ sets both; a number n means 0..n).
        # +edges:+ handles inputs outside the input range: :clamp (default),
        # :extend, :wrap, :mirror, or :none; +symmetric: true+ shapes the
        # magnitude and restores the sign (an odd waveshaper for audio).
        # See GraphNode::CurveShaper.
        #
        # A curve drawn by its points reads this signal as its x and gives its
        # values, as typed (Curve::Points; +in:+ stretches it over another
        # range); values in Hz come out in Hz.  A drawn LFO is a phasor
        # through one with #aease: antialiasing smears the phasor's own jump
        # back over the whole curve.
        #
        # Antialiased like #softclip (half a sample of delay); #aease is the
        # exact plain version for control signals (LFO gates, stepped
        # automation).
        #
        # Named "ease" because #curve and #shape are Envelope settings and
        # #shaper / Shaper are the clip family.
        #
        #     play 110.hz.ease(:bounce, range: -1..1, edges: :mirror) * 0.3       # a bouncing waveshaper
        #     play 220.hz.ease(:elastic, symmetric: true) * 0.2                      # odd elastic shaping
        #     amp = 1.bar.hz.phasor.aease(:steps, cycles: 4)                        # a 4-step gate ramp each bar
        #     wah = 2.beats.lfo.aease(:bounce, in: -1..1, out: 300..3000)           # a bouncing filter LFO
        #     wob = 1.bar.hz.phasor.aease(Curve[0 => 200.hz, 0.2 => 3000.hz, 0.6 => 500.hz, 1 => 200.hz])   # a drawn LFO, in Hz
        #     sweep = knob(:scrub).aease(Curve[0.bars => 200.hz, 8.bars => 6000.hz].fit)      # a sweep of the song's, by hand
        #     play 110.hz.ease(Curve[-1 => -0.3, -0.2 => 0.3, 0.2 => -0.3, 1 => 0.3])   # a drawn wavefolder
        def ease(curve = :smoothstep, range: nil, edges: :clamp, symmetric: false, overshoot: nil, cycles: nil, antialias: true, **io)
          extra = io.keys - [:in, :out]
          if extra.any?(Numeric)
            raise ArgumentError, "A curve drawn by its points is #{'a' unless antialias}ease(Curve[#{MB::Sound::RubyValue.kwargs(io.select { |k, _| k.is_a?(Numeric) }) rescue '0 => 0, 1 => 1'}])"
          end
          raise ArgumentError, "Unknown ease options #{extra.inspect} (in:, out:, range:, edges:, symmetric:, overshoot:, cycles:)" unless extra.empty?

          given = { overshoot: overshoot, cycles: cycles }.compact
          c = curve.is_a?(MB::Sound::Curve) && given.empty? ? curve : MB::Sound::Curve.from(curve, **given)
          CurveShaper.new(
            self, curve: c, input: io.fetch(:in, range), output: io.fetch(:out, range),
            edges: edges, symmetric: symmetric, antialias: antialias, written: [curve, given]
          )
        end
        alias shape_curve ease

        # The plain (exact) version of #ease, for control signals.  It aliases.
        def aease(curve = :smoothstep, **options)
          ease(curve, **options, antialias: false)
        end
        alias ashape_curve aease

        # Waveshaping by harmonic amounts (Chebyshev polynomials).
        #
        # See GraphNode::Chebyshev.  T_n turns a full-scale sine into its nth
        # harmonic, so the amounts are the harmonics a full-scale sine gets
        # (quieter sounds get fewer of the high ones, brightening as they're
        # driven).  Give a preset (:triode, the default; :pentode, :octaver,
        # :drawbar, :reed; `L.fx.chebyshev`), amounts from the fundamental
        # up (`chebyshev(1, 0.5, 0.25)`), or +h1:+ ... +h15:+ (`chebyshev(h2:
        # 0.5, h3: 0.2)`, over a preset's: `chebyshev(:reed, h2: 0.2)`).
        # +drive+ scales the input first (a number, `6.db`, or a node);
        # inputs past full scale hold the curve's ends.  Silence stays
        # silent; even harmonics get a DC blocker (5 Hz).  Antialiased like
        # #softclip (half a sample of delay); `antialias: false` is exact.
        #
        #     play 220.hz.sine.at(0.9).chebyshev(:drawbar)
        #     play 110.hz.triangle.chebyshev(h1: 1, h3: 0.4, drive: 2)
        #     play keys.chebyshev(:triode, drive: 0.5.hz.lfo.at(0.5..2))
        def chebyshev(*amounts, **options)
          Chebyshev.build(self, amounts, **options)
        end

        # Shapes every sample through a transfer curve drawn in dB (DbShaper).
        # Input level to output level, the sign kept: points as for #compand
        # (`-60.db => -30.db`, a Hash or [input, output(, shape)] rows; bare
        # numbers are linear gains; or a drawn curve with levels both ways,
        # `Curve[-60.db => -30.db, 0.db => -6.db]`), joined by straight lines in dB
        # (+interpolation+ :linear, the default) or monotone cubics
        # (:cubic).  Unlike #compand the curve works on each sample, not a
        # smoothed level: it distorts.  Outputs may fall as inputs rise
        # (fold-back).  Two outputs at one input are a vertical step
        # (`-34.db => [-40.db, -12.db]`, or two rows with that input): the
        # curve jumps there, taking the second output at the step and
        # above.  A Symbol is a preset (`shape_db(:fuzz)`; DbShaper
        # presets :soft_knee (the default), :fuzz, :fold_back, :gate,
        # :asymmetric; `L.fx.shape_db`), with the other options over it.
        #
        # +negative+ is :mirror (default: negative samples mirror the
        # positive curve) or points of their own.  +below+ says what happens
        # under the first point: :line (continue its line, as #compand does),
        # :unity (slope 1 from the first point), or :silence.  +above+ says
        # what happens over the last point: :line (the last line continues,
        # also for inputs over full scale) or :unity (slope 1 from the last
        # point).  +mix+ (0..1) is the shaped
        # share, phase-aligned.
        #
        # +table+ reads the curve as a table plug-ins build: an entry every
        # 0.1 dB of input (+true+) or every +table+ dB (e.g. 0.25.db), and
        # straight lines in amplitude between entries, so a vertical step
        # plays as a short amplitude ramp over the entry below it and a
        # very steep segment as that ramp too; gentle lines are unchanged
        # (within 0.01 dB; DbShaper.tabulate).
        #
        # Antialiased like #softclip (half a sample of delay; closed-form
        # ADAA of the power laws that dB lines are); #ashape_db is the exact
        # version for control signals.
        #
        #     play 110.hz.saw.at(-6.db).shape_db(-84.db => -60.db, -48.db => -18.db, 0.db => -6.db)   # a dense fuzz
        #     play 110.hz.saw.shape_db(:fold_back, mix: 0.5)
        #     play 220.hz.triangle.shape_db(-40.db => -40.db, 0.db => -10.db, negative: { -40.db => -40.db, -10.db => -10.db, 0.db => -10.db })
        #     play 110.hz.saw.shape_db({ -84.db => -84.db, -30.db => [-60.db, -18.db], 0.db => -6.db }, below: :unity, table: true)   # a step read as a 0.1 dB table
        def shape_db(points = nil, negative: nil, interpolation: nil, below: nil, above: nil, mix: nil, antialias: true, table: nil, **more_points)
          DbShaper.build(self, points, more_points, negative: negative, interpolation: interpolation, below: below, above: above, mix: mix,
                         antialias: antialias, table: table)
        end

        # The plain (exact, aliasing) version of #shape_db, for control
        # signals.
        def ashape_db(points = nil, **options)
          shape_db(points, **options, antialias: false)
        end

        # Adds a quantizer to the node graph.  Values will be rounded to the
        # nearest multiple of +increment+.  To quantize to a given number of
        # bits, use e.g. `5.bits`.  An +increment+ of zero means no quantization.
        #
        # A numeric +increment+ is antialiased (see MB::Sound::Shaper; #aquantize
        # is the plain bitcrusher).  The +increment+ may be another GraphNode to
        # apply a time-varying quantization amount (not antialiased).  A knob
        # or Constant (a setting: a track's knob, a param) is read as its
        # number while the graph builds, antialiased like the number it
        # holds (live-params-2: a knob in a number's place plays the same;
        # on a track, turning it rebuilds the track).
        #
        # +dither+ is noise before the rounding (GraphNode::Dither):
        # triangular, its peak +dither+ steps either way.  0 (the default)
        # leaves an error that follows the sound as aliased tones; 1, a full
        # step, is the least that turns all of it into hiss; 0.5 leaves some
        # of the aliasing.  A number or a node, so it can be a knob; it
        # repeats from +seed+ and stops with the sound.  (Not inside a
        # feedback loop or a delay's insert.)
        #
        #     play 110.hz.sine.at(-30.db).quantize(8.bits, dither: 1)
        #     play 110.hz.sine.at(-30.db).quantize(8.bits, dither: 0.1.hz.lfo.at(0..1))
        def quantize(increment, dither: 0, seed: nil)
          setting = increment.is_a?(Constant) || increment.is_a?(Knob) || increment.is_a?(Knob::Reader)
          increment = GraphNode.build_value(increment) if setting
          if increment.is_a?(Numeric) && increment != 0 && increment.to_f.finite?
            Shaper.new(self, mode: :quantize, p1: increment.abs, dither: dither, seed: seed)
          else
            aquantize(increment, dither: dither, seed: seed)
          end
        end

        # The plain (aliased) version of #quantize, the classic bitcrusher.
        # +dither+ and +seed+ are #quantize's.
        def aquantize(increment, dither: 0, seed: nil)
          MB::Sound::GraphNode::Quantize.new(upstream: self, increment: increment, dither: dither, seed: seed)
        end

        # Samples and holds this node at each rising edge of +trigger+
        # (SampleHold).  Quantizing in time, as #quantize does in level.
        # Without a trigger, this node is the trigger and the held values are
        # random (+range+, default -1..1; +seed+), e.g.
        # `8.hz.lfo.square.sample_hold` is a stepped random LFO at 8 steps per
        # second.  Alias #sah.
        def sample_hold(trigger = nil, range: -1.0..1.0, seed: nil)
          return SampleHold.new(nil, self, range: range, seed: seed, sample_rate: sample_rate) if trigger.nil?
          SampleHold.new(self, trigger, sample_rate: sample_rate)
        end
        alias sah sample_hold

        # Sample-rate reduction to +rate+ Hz, aliasing on purpose
        # (GraphNode::Decimator).  A zero-order hold with no filtering: the
        # lo-fi sampler crunch, and with a resonant filter before it, moving
        # vocal-like peaks.  +rate+ is a number, a Pitch, or a node of Hz that
        # may move every sample (e.g. `v.freq * 6` tracks the note, so every
        # note folds the same way); +jitter+ (0..0.95) loosens the hold clock at
        # random (+seed+).  +mix+ is the crushed share (1, the default, all
        # crushed; a number or a node; to be consolidated with a universal
        # wet/dry mix for nodes and subgraphs when one exists).  Bit crushing is
        # #aquantize.  Aliases #crush_rate, #srr (sample-rate reduction).
        #
        #     play 110.hz.saw.lp4(1500, resonance: 0.8).decimate(2900)
        #     play 220.hz.square.decimate(0.2.hz.lfo.at(500..6000), jitter: 0.2)
        #     play 110.hz.saw.lp4(1500, resonance: 0.8).decimate(2900, mix: 0.4)   # 40% crushed
        #     play 220.hz.triangle.decimate(4000, interpolation: :linear)            # grit, less ringing
        #
        # +interpolation+ :linear joins the held samples with straight lines
        # (a first-order hold, one hold period late) instead of steps:
        # the same folding with much weaker high images.
        def decimate(rate, jitter: 0, seed: nil, mix: 1, interpolation: :hold)
          Decimator.new(self, rate: rate, jitter: jitter, seed: seed, mix: mix, interpolation: interpolation, sample_rate: sample_rate)
        end
        alias crush_rate decimate
        alias srr decimate

        # A bitcrusher: fewer bits and a lower sample rate (GraphNode::Crusher).
        # The classic 8 bits at 8000 Hz by default.
        # +bits+ is a bit depth (a number, fractional ones in between, or a
        # node; nil keeps every bit), +rate+ the hold rate in Hz (a number,
        # a Pitch, or a node; nil keeps the sample rate), +mix+ the crushed
        # share (0..1, a number or a node); +jitter+, +seed+, and
        # +interpolation+ are #decimate's.  Plain like #decimate and
        # #aquantize: it aliases on purpose.  Alias #bitcrush.
        #
        # +dither+ is noise before the rounding (GraphNode::Dither):
        # triangular, its peak +dither+ steps either way.  0 (the default)
        # leaves an error that follows the sound; 1, a full step, is the
        # least that turns all of it into even hiss; 0.5 leaves some of the
        # aliasing.  A number or a node; it repeats from +seed+ and stops
        # with the sound.
        #
        #     play 110.hz.saw.at(-12.db).crush
        #     play drums.crush(bits: 4, rate: 6000, mix: 0.5)
        #     play 220.hz.square.at(-12.db).crush(bits: 0.5.hz.lfo.at(3..10), rate: 11025)
        #     fx :drums, L.fx.room_smash.crush(bits: 6)
        #     play drums.crush(bits: 8, dither: 0.5)
        def crush(bits: 8, rate: 8000, jitter: 0, seed: nil, mix: 1, interpolation: :hold, dither: 0)
          Crusher.new(self, bits: bits, rate: rate, jitter: jitter, seed: seed, mix: mix, interpolation: interpolation, dither: dither, sample_rate: sample_rate)
        end
        alias bitcrush crush
      end
    end
  end
end
