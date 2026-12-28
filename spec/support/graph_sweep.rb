# The graph sweep's factories (see spec/lib/mb/sound/graph_sweep_spec.rb),
# shared with the graph-io round-trip specs (recipe_spec.rb).
require 'set'

module GraphSweep
  # buffer size => buffers; under Valgrind (SPEC_MEMCHECK) 20 one-sample
  # buffers instead of 40 (each is a full graph call, the costliest part
  # there; the 128- and 800-sample buffers, where the clips' events land,
  # are unchanged)
  SIZES = (SPEC_MEMCHECK ? { 1 => 20, 128 => 6, 800 => 3 } : { 1 => 40, 128 => 6, 800 => 3 }).freeze

  # Inputs shared by the factories (a new context per graph).
  class Context
    def s
      MB::Sound
    end

    # An audio-rate source (a band-limited saw)
    def sig(f = 110)
      f.hz.saw.at(0.5)
    end

    # A modulated control input from lo to hi
    def mod(lo, hi, rate = 7)
      rate.hz.lfo.at(lo..hi)
    end

    def stereo_sig
      s.stereo(sig(110), sig(165))
    end

    # A short clip whose first note starts at sample 0 (note edges inside
    # the first buffers at every size)
    def clip
      s.seq(s::C4.n128, s::E4.n128, s::G4.n64, s::C5.n128).loop
    end

    def notes
      clip.notes
    end

    def trigger
      notes.trigger
    end
  end

  # Silence but for one +value+ (a NaN, an infinity) at sample +at+.
  class BadNumber
    include MB::Sound::GraphNode
    include MB::Sound::GraphNode::SampleRateHelper

    def initialize(value, at:)
      @value = value
      @at = at
      @position = 0
      @sample_rate = 48000.0
    end

    def sources
      {}
    end

    def sample(count)
      out = Numo::SFloat.zeros(count)
      out[@at - @position] = @value if @at.between?(@position, @position + count - 1)
      @position += count
      out
    end
  end

  # A Context whose audio sources and control inputs hold one bad number
  # each: every source at sample BAD_SIGNAL, every control at BAD_CONTROL
  # (+controls: false+: none, for a factory that takes only tones there).
  class BadContext < Context
    BAD_SIGNAL = 100
    BAD_CONTROL = 900

    def initialize(value, controls: true)
      @value = value
      @controls = controls
    end

    def sig(f = 110)
      super + BadNumber.new(@value, at: BAD_SIGNAL)
    end

    def mod(lo, hi, rate = 7)
      @controls ? super + BadNumber.new(@value, at: BAD_CONTROL) : super
    end
  end

  # Factories whose controls must stay tones (see BadContext).
  TONE_CONTROLS = ['filter banks'].freeze

  # Buffers of a bad-number run, and how many at its end must be finite:
  # every node has let go of the last bad number 0.15 s after it.  No finite
  # buffer may be louder than +louder+ times the clean run's loudest (the
  # most measured, 2026-12-24, is 1.34), and the last ones must play at
  # +quieter+ times the clean run's level (the least is 0.42, `ride`).
  BAD_RUN = { size: 800, buffers: 12, finite: 3, louder: 1.5, quieter: 0.25 }.freeze

  # The graph of +factory+ (called +name+) given +value+ as its bad number.
  def self.bad_graph(name, factory, value)
    MB::Sound.seed(1)
    factory.call(BadContext.new(value, controls: !name.start_with?(*TONE_CONTROLS)))
  end

  # Runs +graph+ as BAD_RUN says and returns [the peak of every buffer that
  # is finite on all its outputs (what a Session plays), the peak of the last
  # ones]; raises if those hold a number that isn't finite.
  def self.recover(graph, buffers: BAD_RUN[:buffers], finite: BAD_RUN[:finite])
    live = graph.respond_to?(:outputs) ? graph.outputs.to_a : [graph]
    loudest = 0.0
    last = 0.0
    buffers.times do |i|
      peak = 0.0
      live = live.select { |o|
        buf = o.sample(BAD_RUN[:size])
        next false if buf.nil? || buf.empty?

        bad = buf.isfinite.count_false
        raise "still #{bad} of #{buf.length} samples not finite in buffer #{i} of #{o}" if bad > 0 && i >= buffers - finite

        peak = bad > 0 ? Float::INFINITY : [peak, buf.abs.max].max
        true
      }
      next if peak.infinite?

      loudest = [loudest, peak].max
      last = [last, peak].max if i >= buffers - finite
    end
    [loudest, last]
  end

  # Every node of +graph+ (a node or bundle).
  def self.nodes(graph)
    roots = graph.respond_to?(:outputs) ? graph.outputs.to_a : [graph]
    roots.flat_map { |r| r.respond_to?(:graph) ? [r, *r.graph] : [r] }.uniq(&:__id__).select { |n| n.respond_to?(:sources) }
  end

  # The nodes of +graph+ that a BadNumber reaches.
  def self.fed(graph)
    nodes = self.nodes(graph)
    fed = nodes.grep(BadNumber).to_h { |n| [n.__id__, n] }
    loop do
      more = nodes.reject { |n| fed.key?(n.__id__) }.select { |n| n.sources.values.flatten.any? { |s| fed.key?(s.__id__) } }
      return fed.values if more.empty?

      more.each { |n| fed[n.__id__] = n }
    end
  end

  # Writes a source's buffers into a MixSource and samples a chain built on
  # it, as Session's master effects do.
  class MixFeeder
    include MB::Sound::GraphNode
    include MB::Sound::GraphNode::SampleRateHelper

    def initialize(source)
      @source = source
      @mix = MB::Sound::GraphNode::MixSource.new(channels: 2, sample_rate: 48000)
      @chain = yield(MB::Sound::GraphNode::Channels.new(@mix.outputs))
      @sample_rate = 48000.0
    end

    def sources
      { source: @source }
    end

    def sample(count)
      @mix.write(@source.outputs.map { |o| o.sample(count) })
      @chain.sample(count)
    end
  end

  def self.svf_factories
    svf = MB::Sound::Filter::SVF
    svf::FILTER_TYPES.flat_map { |t|
      gain = svf::GAIN_TYPES.include?(t)
      fo = svf::FIRST_ORDER_TYPES.include?(t) # (no quality)
      [
        ["filter(#{t.inspect}) constant", ->(c) { c.sig.filter(t, cutoff: 800, quality: fo ? nil : 2, gain: gain ? 2.0 : nil) }],
        ["filter(#{t.inspect}) modulated", ->(c) { c.sig.filter(t, cutoff: c.mod(200, 4000), quality: fo ? nil : c.mod(0.5, 6, 3), gain: gain ? c.mod(0.5, 2, 5) : nil) }],
        ["feedback filter(#{t.inspect}) constant", ->(c) {
          c.sig.feedback { |fb, input| input + fb.delay(40.samples).filter(t, cutoff: 1200, quality: fo ? nil : 1.5, gain: gain ? 1.5 : nil) * 0.4 }
        }],
        ["feedback filter(#{t.inspect}) modulated", ->(c) {
          c.sig.feedback { |fb, input|
            input + fb.delay(c.mod(20, 60, 2).samples).filter(t, cutoff: c.mod(300, 3000), quality: fo ? nil : c.mod(0.6, 3, 4), gain: gain ? c.mod(0.5, 1.5) : nil).softclip * 0.5
          }
        }],
      ]
    } + svf::MATCHED_TYPES.flat_map { |t|
      # matched responses (filters-acd-1): cutoffs up to near Nyquist
      gain = svf::GAIN_TYPES.include?(t)
      fo = svf::FIRST_ORDER_TYPES.include?(t)
      [
        ["filter(#{t.inspect}, response: :matched) modulated", ->(c) {
          c.sig.filter(t, cutoff: c.mod(200, 20000), quality: fo ? nil : c.mod(0.5, 6, 3), gain: gain ? c.mod(0.5, 2, 5) : nil, response: :matched)
        }],
        ["feedback filter(#{t.inspect}, response: :matched) constant", ->(c) {
          c.sig.feedback { |fb, input| input + fb.delay(40.samples).filter(t, cutoff: 12000, quality: fo ? nil : 1.5, gain: gain ? 1.5 : nil, response: :matched) * 0.4 }
        }],
      ]
    }
  end

  def self.biquad_factories
    MB::Sound::Filter::Cookbook::FILTER_TYPES.flat_map { |t|
      gain = MB::Sound::Filter::SVF::GAIN_TYPES.include?(t)
      [
        ["filter(#{t.inspect}, structure: :biquad) constant", ->(c) { c.sig.filter(t, cutoff: 800, quality: 2, gain: gain ? 2.0 : nil, structure: :biquad) }],
        ["filter(#{t.inspect}, structure: :biquad) modulated", ->(c) { c.sig.filter(t, cutoff: c.mod(200, 4000), quality: c.mod(0.5, 6, 3), gain: gain ? 2.0 : nil, structure: :biquad) }],
      ]
    }
  end

  # Biquads, lp4 modes, the diode ladder, and frequency shifters inside
  # feedback loops (delay-fx-1's and freq-shift-2's loop ops), constant and
  # modulated.
  def self.loop_filter_factories
    biquads = MB::Sound::Filter::Cookbook::FILTER_TYPES.map { |t|
      gain = MB::Sound::Filter::SVF::GAIN_TYPES.include?(t)
      ["feedback biquad(#{t.inspect})", ->(c) {
        c.sig.feedback { |fb, input| input + fb.delay(40.samples).filter(t, cutoff: c.mod(400, 3000), quality: 1.2, gain: gain ? 1.5 : nil, structure: :biquad) * 0.4 }
      }]
    }
    ladders = MB::Sound::Filter::FourPole::MODES.keys.map { |m|
      ["feedback lp4(mode: #{m.inspect})", ->(c) {
        c.sig.feedback { |fb, input| input + fb.delay(40.samples).lp4(c.mod(300, 4000), resonance: c.mod(0, 0.7, 3), mode: m, drive: 1.5) * 0.5 }
      }]
    }
    ladders << ['feedback diode', ->(c) { c.sig.delay(0.002, feedback: 0.6) { |fb| fb.diode(c.mod(400, 3000), resonance: 0.4) } }]
    ladders << ['feedback lp4 and diode live drive (delays-2)', ->(c) {
      c.sig.feedback { |fb, input| input + (fb.delay(40.samples).lp4(1500, resonance: 0.5, drive: c.mod(0, 3)) + fb.delay(31.samples).diode(1200, resonance: 0.4, drive: c.mod(0.5, 2), drive_mode: :feedback)) * 0.4 }
    }]
    # (freq-shift-2: the frequency shifter as a loop op, a moving shift
    # through zero and a moving mix, and the insert form)
    shifters = [
      ['feedback freq_shift (spiral: moving shift and mix, a lowpass)', ->(c) {
        c.sig.feedback { |fb, input| input + fb.delay(40.samples).freq_shift(c.mod(-200, 300), mix: c.mod(0.5, 1, 2)).filter(:lowpass, cutoff: 3000, quality: 0.7) * 0.6 }
      }],
      ['delay insert freq_shift', ->(c) { c.sig.delay(0.002, feedback: 0.6) { |d| d.freq_shift(-45) } }],
      # (freq-shift-dc-1: the DC blocker's SVF op before the shifter's)
      ['feedback freq_shift dc_block (an offset on the loop)', ->(c) {
        c.sig.feedback { |fb, input| input + 0.1 + fb.delay(40.samples).freq_shift(c.mod(-200, 300), dc_block: 20) * 0.6 }
      }],
    ]
    biquads + ladders + shifters
  end

  def self.four_pole_factories
    fp = MB::Sound::Filter::FourPole
    modes = fp::MODES.keys.flat_map { |m|
      [
        ["lp4(mode: #{m.inspect}) constant", ->(c) { c.sig.lp4(900, resonance: 0.6, mode: m) }],
        ["lp4(mode: #{m.inspect}) modulated", ->(c) { c.sig.lp4(c.mod(150, 5000), resonance: c.mod(0, 1, 3), mode: m) }],
        ["lp4(mode: #{m.inspect}) self-oscillating", ->(c) { c.sig.lp4(c.mod(300, 2000), resonance: 0.95, mode: m, self_oscillate: true) }],
      ]
    }
    # Every valid mode x drive mode x clip combination (invalid ones raise
    # ArgumentError when built, e.g. clip: without drive_mode: :feedback)
    drives = fp::MODES.keys.product(fp::DRIVE_MODES.keys, fp::CLIPS.keys).filter_map { |m, d, clip|
      begin
        fp.new(mode: m, drive: 2, drive_mode: d, clip: clip)
      rescue ArgumentError
        next
      end
      ["lp4(mode: #{m.inspect}, drive_mode: #{d.inspect}, clip: #{clip.inspect})", ->(c) { c.sig.lp4(c.mod(200, 3000), resonance: 0.8, mode: m, drive: 2, drive_mode: d, clip: clip) }]
    }
    others = [
      ['lp4 quality: node', ->(c) { c.sig.lp4(1000, quality: c.mod(0.7, 8)) }],
      ['lowpass resonance: node, slope: 12 (reese-slope-1)', ->(c) { c.sig.filter(:lowpass, cutoff: c.mod(200, 3000), resonance: c.mod(0, 0.8, 3), slope: 12) }],
      ['lp4 linear curve', ->(c) { c.sig.lp4(1000, resonance: 0.5, resonance_curve: :linear) }],
      ['diode unnormalized', ->(c) { c.sig.diode(c.mod(200, 3000), resonance: 0.5, normalize: false) }],
      ['lp4 and diode live drive nodes (delays-2)', ->(c) {
        c.sig.lp4(c.mod(200, 3000), resonance: 0.7, drive: c.mod(0, 4)) + c.sig.lp4(900, resonance: 0.8, drive: c.mod(0, 3), drive_mode: :stages) +
          c.sig.diode(1200, resonance: 0.6, drive: c.mod(0.5, 3)) + c.sig.diode(1200, resonance: 0.6, drive: c.mod(0, 3), normalize: false, drive_mode: :feedback, clip: :hard)
      }],
      ['lp4 and diode live drive nodes, :output and :bias (knobs fix round 3)', ->(c) {
        c.sig.lp4(c.mod(200, 3000), resonance: 0.7, drive: c.mod(0, 8), drive_mode: :output) + c.sig.lp4(900, resonance: 0.8, drive: c.mod(0, 8), drive_mode: :bias) +
          c.sig.diode(1200, resonance: 0.6, drive: c.mod(0, 8), drive_mode: :output) + c.sig.diode(1200, resonance: 0.6, drive: c.mod(0.5, 8), drive_mode: :bias)
      }],
    ]
    modes + drives + others
  end

  # Filter objects through node.filter(obj) (SampleWrapper)
  def self.filter_object_factories
    f = MB::Sound::Filter
    [
      ['Butterworth', ->(c) { c.sig.filter(f::Butterworth.new(:lowpass, 4, 48000, 1200)) }],
      ['Butterworth highpass', ->(c) { c.sig.filter(f::Butterworth.new(:highpass, 3, 48000, 300)) }],
      ['FIR', ->(c) { c.sig.filter(f::FIR.new({ 0 => 1, 2000 => 1, 3000 => 0, 24000 => 0 }, filter_length: 64)) }],
      ['FirstOrder', ->(c) { c.sig.filter(f::FirstOrder.new(:lowpass, 48000, 500)) }],
      ['FirstOrder highpass', ->(c) { c.sig.filter(f::FirstOrder.new(:highpass, 48000, 500)) }],
      ['HilbertIIR', ->(c) { c.sig.filter(f::HilbertIIR.new) }],
      ['LinearFollower', ->(c) { c.sig.filter(f::LinearFollower.new(sample_rate: 48000, max_rise: 100, max_fall: 50, absolute: true)) }],
      ['SimpleEnvelopeFollower', ->(c) { c.sig.filter(MB::Sound::GraphNode::Dynamics::SimpleEnvelopeFollower.new(sample_rate: 48000)) }],
      ['Smooth', ->(c) { c.sig.filter(f::Smooth.new(40.samples, sample_rate: 48000)) }],
      ['Smooth with a curve', ->(c) { c.sig.filter(f::Smooth.new(300.samples, sample_rate: 48000, curve: :elastic)) }],
      ['Smooth that lags (keep_up: false)', ->(c) { c.sig.filter(f::Smooth.new(200.samples, sample_rate: 48000, keep_up: false)) }],
      ['Biquad', ->(c) { c.sig.filter(f::Biquad.new(0.2, 0.4, 0.2, -0.3, 0.1, sample_rate: 48000)) }],
      ['Cookbook object', ->(c) { c.sig.filter(f::Cookbook.new(:peak, 48000, 1000, quality: 2, db_gain: 6)) }],
      ['Cookbook object as biquad', ->(c) { c.sig.filter(f::Cookbook.new(:lowpass, 48000, 1000, quality: 2), structure: :biquad) }],
      ['SVF object', ->(c) { c.sig.filter(f::SVF.new(:notch, 48000, 1000, quality: 2)) }],
      ['FilterChain', ->(c) { c.sig.filter(f::FilterChain.new(f::FirstOrder.new(:lowpass, 48000, 2000), f::Cookbook.new(:highpass, 48000, 100, quality: 0.7))) }],
      ['Filter::Delay object', ->(c) { c.sig.filter(f::Delay.new(delay: 0.003, sample_rate: 48000, wet: 0.5, dry: 1)) }],
      ['NoiseColor pink', ->(c) { c.sig.filter(f::NoiseColor.new(:pink)) }],
      ['NoiseColor brown', ->(c) { c.sig.filter(f::NoiseColor.new(:brown)) }],
    ]
  end

  def self.node_factories
    [
      # Oscillators and Tone options
      ['sine', ->(c) { 440.hz.sine }],
      ['naive shapes', ->(c) { 220.hz.asquare + 330.hz.atriangle + 110.hz.asaw }],
      ['band-limited shapes', ->(c) { 220.hz.square + 330.hz.triangle.pwm(c.mod(0.1, 0.9)) + 110.hz.saw.fm(c.mod(-50, 50, 3)) }],
      # (fixes-21: a node index; fm once put it in a Mixer's number gains)
      ['fm with a node index', ->(c) { 220.hz.fm(330.hz, c.mod(0, 300, 5)) + 110.hz.saw.fm(55.hz.lfo, c.mod(0, 20)) }],
      ['complex shapes', ->(c) { (220.hz.complex_saw.pm(c.mod(-0.5, 0.5, 30)) + 220.hz.complex_square.pwm(0.3) + 330.hz.complex_triangle).real }],
      ['phasor', ->(c) { 100.hz.phasor }],
      ['sync and softsync', ->(c) { 200.hz.saw.sync(ratio: c.mod(1.2, 3)) + 150.hz.square.softsync(ratio: 2.3) }],
      ['sync to master tone', ->(c) { 300.hz.triangle.sync(97.hz.phasor) }],
      ['feedback sine', ->(c) { 220.hz.sine.fm_feedback(c.mod(0, 2.5), gain: c.mod(0.3, 1, 2)) }],
      ['tone gain node', ->(c) { 330.hz.saw.gain(c.mod(0, 1)) }],
      ['tone reset clean', ->(c) { 180.hz.saw.reset(c.trigger, clean: true) + 90.hz.square.reset(c.trigger, to: :random) }],
      ['noise', ->(c) { c.s.noise(seed: 3) + 220.hz.saw.noise(0.3, seed: 4) }],
      ['wavetable', ->(c) { 220.hz.wavetable(MB::Sound::Wavetable[:basic], scan: c.mod(0, 1, 2)) }],
      ['wavetable sync pwm', ->(c) { 220.hz.wavetable(MB::Sound::Wavetable[:saw]).sync(ratio: 1.7).pwm(0.3) }],
      ['wavetable sample mode reset', ->(c) {
        t = MB::Sound::Wavetable.from_samples(Numo::SFloat.new(4000).rand(-1, 1), mode: :sample, root: 440) rescue MB::Sound::Wavetable[:saw]
        220.hz.wavetable(t).reset(c.trigger)
      }],
      ['phase_table and waveshape', ->(c) { 50.hz.phasor.phase_table(MB::Sound::Wavetable[:saw], scan: 0.3) + c.sig.waveshape(MB::Sound::Wavetable[:sine]) }],
      ['harmonics (HarmonicTable)', ->(c) { 110.hz.harmonics([1, c.mod(0, 1), 0.3, 0.2], update: 64) }],
      ['unison', ->(c) { 220.hz.unison(5, detune: c.mod(0.05, 0.3, 1)) { |p, _i| p.saw } }],
      ['unison spread stereo', ->(c) { 220.hz.unison(4, spread: 1) { |p, _i| p.square } }],
      ['unison blockless', ->(c) { 220.hz.unison(3) * 1 }],
      # Build blocks written with implicit parameters print as written
      # (fx-recipes-1: `{ || .saw }` was invalid Ruby)
      ['implicit block params (it, _1, _2)', ->(c) {
        220.hz.unison(3) { it.saw.at(0.3) } +
          c.clip.synth(voices: 2) { it.hz.triangle * it.amp_env(0.01, 0.1, 0.5, 0.1) } +
          c.sig.feedback { _2 + _1.delay(40.samples) * 0.4 }
      }],
      ['unison blockless shape stereo', ->(c) { 220.hz.unison(4, spread: 1).square.pwm(0.3).filter(:lowpass, cutoff: 2000) }],
      ['tone unison', ->(c) { 220.hz.triangle.at(0.5).unison(3, detune: c.mod(0.05, 0.3, 1)) }],
      ['swarm', ->(c) { c.notes.hz.swarm(4, scatter: 1.oct) { |p, _i| p.saw } }],
      ['transpose node (SemitoneShift)', ->(c) { 220.hz.transpose(c.mod(-12, 12, 2)).saw }],
      ['vibrato', ->(c) { 220.hz.vibrato(5, depth: 0.5).saw }],
      # Tweens over keyframes, and note glides from a pitch (their Session
      # launch fixes, c38bd284 and 47ba5931, need a Session: tween_spec)
      ['tween and glide', ->(c) {
        c.sig.filter(:lowpass, cutoff: c.s.tween([300.0, 3000.0, 600.0], 1.n64, curve: :smooth), quality: 2) + c.notes.hz.glide(0.002, from: 110.hz).square.at(0.3)
      }],
      # Values with times, from the start and on the timeline (Sequence::TweenKeys)
      ['tween in seconds, on a clock, and drawn', ->(c) {
        c.sig * c.s.tween([0.0, 1.0, 0.25], 0.01.seconds, curve: :linear) + c.sig * c.s.tween([0.0, 0.5], 1.n64, loop: 2.n64).clocked(5/4r) + c.sig * c.s.tween(MB::Sound::Curve[0 => 0.1, 0.02 => 0.5])
      }],
      ['tween with times and bar numbers', ->(c) {
        c.sig * c.s.tween(0 => 0.0, 1.n64 => 1.0, 3.n64 => 0.25) + c.sig * c.s.tween(c.s.bar(1.02) => 0.0, c.s.bar(1.05) => 0.5) +
          c.sig * c.s.tween(0 => 0.1, 1.n64.before => 0.8, 1.n64 => [0.3, :fast], 2.n64 => 0.5, loop: 3.n64)
      }],
      # A curve per step (Glide curve lists, Chase#index; tween-curves-1)
      ['tween with a curve per step', ->(c) {
        c.sig * c.s.tween([0.0, 1.0, 0.25, 0.75], [1.n64, 1.n32], curve: [:fast, :hold, MB::Sound::Curve[:elastic, overshoot: 0.3]])
      }],
      ['tempo tone (TempoNode)', ->(c) { 1.beat.hz.saw + 2.bars.lfo.square }],
      # A tempo LFO whose cycle follows a node (TempoNode count:, GraphNode#bars; reese-params-2)
      ['tempo tone counted by a node (NodeDuration)', ->(c) { c.mod(0.01, 0.05).bars.lfo.square + 0.02.constant.bars.hz.saw }],
      ['tempo delay', ->(c) { c.sig.delay(1.n32) }],

      # Arithmetic and routing
      ['arithmetic', ->(c) { (c.sig * c.mod(0, 1) + 0.1.constant - c.sig(55) / 2.constant.+(c.mod(0, 1))) }],
      ['note numbers to Hz (NoteFrequency)', ->(c) { c.mod(48, 60).freq.tone.ramp * 0.5 + c.s::C4.saw * 0.1 }],
      # (note-within-1) frequencies folded into note and Hz ranges by
      # octaves: a gliding note crossing octave edges, a moving rate, an
      # exclusive top, a range narrower than an octave
      ['octave fold (Within)', ->(c) {
        c.mod(30, 90).freq.within(c.s::E2..c.s::E3).tone.ramp * 0.3 + c.mod(100, 900).within(2.hz..8.hz) * 0.01 +
          c.notes.freq.within(c.s::C4...c.s::C5).tone.triangle * 0.2 + c.mod(20, 2000).within(300.hz..400.hz) * 0.001
      }],
      ['power, abs, rounding, logs', ->(c) { (c.mod(0.1, 2) ** 2.constant) + c.sig.aabs + c.sig.abs + (c.mod(0.5, 3).log + c.mod(1, 4).log2 + c.mod(1, 4).log10).floor + c.sig.round + c.sig.ceil }],
      # A shared (frozen) input with an operand that ends first: the trimmed
      # view is copied, not written (effects-2)
      ['power and divide of a shared input by a shorter operand', ->(c) {
        m = c.mod(1, 2)
        (m ** c.mod(0.5, 1).until(0.0021)) + (m / c.mod(1, 3).until(0.0013)) + m
      }],
      ['complex parts', ->(c) { c.sig.real + 200.hz.complex_sine.imag + 200.hz.complex_sine.arg }],
      # (plan-check-tolerance-1: a complex sine's real part from phase 0,
      # where the Tone's Ruby mirror once gave 0 and C 6.1e-17, and logs of
      # a signal with many distinct values, where C's logf and Numo's log
      # differ by an ulp on about 1% of inputs: the plan kernels' check mode
      # met neither in the sweep before)
      ['complex sine real parts and logs of a varied signal', ->(c) {
        200.hz.complex_sine.real + 333.hz.complex_sine.with_phase(0.25).real + (c.s.noise(seed: 3).aabs + 0.01).log + (c.s.noise(seed: 4).aabs + 0.5).log2 + (c.s.noise(seed: 5).aabs + 1).log10
      }],
      ['constant smooth', ->(c) { 0.5.constant(smoothing: 0.01) + c.sig }],
      ['smooth (B-spline, curve, adaptive, reset)', ->(c) {
        c.mod(0, 1).smooth(0.002) + c.sig.smooth(0.004, curve: :back, from: 0) + c.mod(-1, 1).smooth(1.ms..5.ms) +
          c.notes.number.smooth(0.003, reset: c.notes.trigger) * 0.01
      }],
      ['proc', ->(c) { c.sig.proc { |buf| buf * 0.5 } }],
      ['tee and branches', ->(c) { t = c.sig; t.softclip + t.delay(10.samples) + t }],
      ['with_buffer (BufferAdapter)', ->(c) { c.sig.with_buffer(37.samples) }],
      ['until and and_then (TimeLimit, NodeSequence, Silence)', ->(c) { c.sig.until(0.002).and_then(c.s.silence(0.001), c.sig(220)) }],
      ['ringdown', ->(c) { c.sig.until(0.003).ringdown }],
      ['sounding (Sounding)', ->(c) { c.s.noise * c.sig.until(0.003).sounding(hold: 0.001, fade: 0.0005) }],
      ['sample_hold', ->(c) { c.sig.sample_hold(c.trigger) + c.mod(0, 1).sah(range: -1..1) }],
      ['signal events (SignalDetector: impulse, sync, step, phase, delayed outputs)', ->(c) {
        ev = c.sig.detect(hysteresis: 0.01, lookahead: 0.001, impulse: :bandlimited)
        sp = c.sig(330).detect(holdoff: 0.0005, lookahead: 0, heights: :accel)
        ev.up + ev.peak + ev.mid + ev.level(0.3, :both) + ev.limit(0.4) + ev.onset(0.2, hold: 0.002) + ev.sync +
          (ev.flip + ev.phase + ev.above(0.3) + ev.past(0.4) + ev.hz * 0.001 + ev.pitch * 0.001) * 0.1 +
          ev.delayed + sp.turns + sp.trough + sp.count(3) * 0.1 + sp.period + sp.amplitude + sp.detected
      }],
      ['signal events stereo and linked (SignalDetector per channel, detect:)', ->(c) {
        st = c.stereo_sig.detect(lookahead: 0.0005)
        ln = c.stereo_sig.detect(detect: c.sig(55), lookahead: 0.0005)
        st.peak + st.dry + ln.flip * 0.1 + ln.dry
      }],
      ['signal events as notes (on: NoteSource, EventStream, a voice per event)', ->(c) {
        c.sig(220).on(:extremes, :onset, level: 0.3, lookahead: 0.002, voices: 3, seed: 2) { |e| e.trigger.ping(2400, decay: 0.002) }
      }],
      # (torn-woofer-1: the cone, its detectors, slips, Doppler, a live
      # drive and a live level)
      ['torn woofer (SpeakerCone: every part, live drive and level)', ->(c) {
        c.sig(55).torn_woofer(:wrecked, port: 0.5, cap: 0.5, drive: c.mod(1.5, 2.5), rub: c.mod(0, 1), latency: 0.001, seed: 3) +
          c.sig(330).torn_woofer(:healthy, impulses: :sample, intermod: 2, seed: 4)
      }],
      ['wavesets (Wavesets: windows, reshaping, keep-time and stretch)', ->(c) {
        c.sig(220).wavesets(replace: 2, shuffle: 3, omit_every: [1, 4], harmonics: [1, 0.5], quirk: 2, envelope: :rise,
          interpolate: true, repeat: 2, max: 0.005, seed: 2) +
          c.sig(330).wavesets(substitute: :square, group: 2, reverse_chance: 0.5, divide: 2, stretch: true, max: 0.005, seed: 3) +
          c.sig(110).wavesets(average: 3, band: 50..1000, detect: c.sig(110).lp1(400), max: 0.005)
      }],
      ['knob (held)', ->(c) { c.sig.filter(:lowpass, cutoff: MB::Sound::GraphNode::Knob.new(:held, 800, range: 50..4000, curve: :exp), quality: 2) }],
      ['knob moves (Knob, Knob::Reader: a ramp, a jump, a followed node)', ->(c) {
        k = MB::Sound::GraphNode::Knob.new(:sweep, 300, range: 50..4000, curve: :exp)
        k.ramp_to(2000, frames: 900, frame: 20, curve: :smooth)
        k.set(500, frame: 1500, smooth: 0)
        k.follow(c.mod(100, 3000), frame: 2400)
        c.sig.filter(:lowpass, cutoff: k, quality: 2) + k * 0.0001
      }],
      # (smoothing-1: delay(t, feedback:) is a feedback loop; a knob-read
      # gain was a loop input it couldn't read, and complex signals loop
      # their parts separately)
      ['delay feedback loops (knob gain, node gain and time, complex)', ->(c) {
        c.sig.delay(0.002, feedback: MB::Sound::GraphNode::Knob.new(:space, 0.5, range: 0.0..0.9) * 0.9, dry: 1) + c.sig.delay(c.mod(0.001, 0.0015), feedback: c.mod(-0.5, 0.5), wet: 0.5) +
          (c.sig + c.sig.delay(7.samples) * 1i).delay(30.samples, feedback: 0.4).real
      }],
      ['ArrayInput', ->(c) { MB::Sound::ArrayInput.new(data: [Numo::SFloat.new(3000).rand(-1, 1)], repeat: 2) }],
      ['NullInput', ->(c) { MB::Sound::NullInput.new(sample_rate: 48000, channels: 2) }],

      # Shapers
      ['shapers', ->(c) { c.sig.softclip + c.sig.clip(-0.3, 0.3) + c.sig.quantize(0.1) + c.sig.asoftclip + c.sig.aclip(-0.5, 0.2) + c.sig.aquantize(0.2) }],
      ['drawn curves (an LFO, a wave, a level)', ->(c) {
        wob = MB::Sound::Curve[0 => 0.2, 0.05 => [1, 0.4, :fast], 0.1 => 0.3, curve: :through]
        c.sig * wob.lfo + 110.hz.wavetable(MB::Sound::Curve[0 => 0, 0.2 => 1, 0.6 => -0.8, curve: :through]) +
          c.sig.compand(MB::Sound::Curve[-60.db => -60.db, -20.db => [-16.db, :smooth], 0.db => -10.db])
      }],
      ['ease (CurveShaper)', ->(c) { c.sig.ease(:elastic) + c.sig.aease(:smoothstep) + c.sig.ease(:bounce, edges: :mirror) }],
      ['ease and around through drawn curves (Curve::Points)', ->(c) {
        pts = MB::Sound::Curve
        c.sig.ease(pts[-1 => -0.5, -0.2 => 0.3, 0 => [0.1, -0.1], 1 => 0.8]) + c.sig.ease(pts[0 => [0, :elastic], 0.3 => [1, :hold], 1 => 0], in: -1..1, edges: :mirror) +
          c.sig.lp4(c.mod(0, 1).ease(pts[0 => 300.hz, 0.4 => 4000.hz, 1 => 200.hz])) * c.mod(0, 1).aease(pts[0 => -30.db, 1 => 0.db, curve: :smooth]) +
          c.sig.lp4(c.mod(-1, 1).around(900.hz, 1.oct, curve: pts[-1 => -1, 0.4 => 0, 1 => 0.5]))
      }],
      ['derivative and integral (Derivative, Integral)', ->(c) {
        c.sig.derivative(per: :sample) + c.mod(-1, 1).slope(mode: :central) * 0.01 + c.sig.integral(leak: 0.002) * 100 +
          c.mod(0, 1).integral(reset: c.trigger, range: 0..0.2) + c.notes.number.integrate(per: :sample, leak: 64.samples) * 1e-3
      }],
      # (fix-clip-overshoot: bright input far past the limits, where the
      # high band is scaled by the shaper's slope and the output limited)
      ['hot shapers (bright input past the limits)', ->(c) {
        hot = c.sig * 10 + 110.hz.square.at(c.mod(2, 6))
        hot.clip(-0.9, 0.9) + hot.softclip(0.5, 0.9) + hot.abs * 0.1 + hot.ease(:smoothstep, symmetric: true, in: -1..1) +
          hot.ease(:smootherstep, edges: :wrap) + hot.shape_db(:fuzz) +
          c.sig.feedback { |fb, input| (input * 8 + fb.delay(31.samples) * 0.9).clip(-0.9, 0.9).softclip(0.5, 0.8) }
      }],
      ['inertia (Inertia), musical and hardware', ->(c) {
        h = MB::Sound.stereo(c.sig, c.sig * 0.5).inertia(c.mod(0.002, 0.01), mode: :hardware)
        c.sig.inertia(0.005) + c.sig.inertia(0.02, substeps: 3) + h.outputs[0] + h.outputs[1]
      }],
      ['shape_db (DbShaper)', ->(c) {
        c.sig.shape_db(:fuzz) + c.sig.ashape_db(:fold_back, mix: 0.5) + c.sig.shape_db(:asymmetric, interpolation: :linear) +
          c.sig.shape_db(-60.db => -40.db, -20.db => -12.db, 0.db => -6.db, below: :silence, interpolation: :cubic) +
          c.sig.shape_db(-84.db => -84.db, -34.db => [-40.db, -12.db], 0.db => -6.db, negative: [[-84.db, -84.db], [-20.db, -30.db], [-20.db, -10.db], [0.db, -6.db]])
      }],
      ['shape_db read as a table (DbShaper table:, db-step-1)', ->(c) {
        c.sig.shape_db(-84.db => -84.db, -34.db => [-40.db, -12.db], 0.db => -6.db, below: :unity, table: true) +
          c.sig.ashape_db([[-84.db, -84.db], [-20.db, -3.5.db], [-19.9.db, -32.3.db], [0.db, -6.db]], table: 0.2.db)
      }],
      ['Quantize node', ->(c) { c.sig.quantize(c.mod(0.01, 0.2)) }],
      ['filter banks (FilterBank: bandpass_series with node inputs, stereo pans, per-band moving pans, normalize; filter_bank; peq/peq_series serial)', ->(c) {
        st = c.sig.bandpass_series(c.notes.freq, count: 6, ratio: c.mod(0.9, 1.1), width: MB::Sound.per_harmonic(15.cents..90.cents, curve: :exp),
                                   gain: MB::Sound.per_harmonic(0.db, -3.db), pan: c.mod(-1, 1), normalize: true)
        fb = c.sig.filter_bank([300, 900, 2400], width: 40.hz, gain: [1, 0.5, c.mod(0.1, 0.9)], pan: -0.8..0.8, pan_law: :linear)
        # (each band panned by its own copy of an LFO: per_harmonic's tone form)
        pb = c.sig.bandpass_series(330, count: 3, width: 30.cents, pan: MB::Sound.per_harmonic(c.mod(-1, 1), phase: 0...1, rate: 1..1.5), normalize: true)
        st.outputs[0] + st.outputs[1] * 0.5 + fb.outputs[0] + fb.outputs[1] + pb.outputs[0] - pb.outputs[1] * 0.5 +
          c.sig.bandpass_series(220, count: 4, quality: c.mod(5, 20), normalize: true) + c.sig.peq(300 => [-6.db, 0.5], 2000 => 4.db) +
          c.sig.peq_series(c.mod(100, 200), count: 3, gain: -4.db, width: 20.cents) +
          c.sig.filter_bank([200, 2000], type: [:lowpass, :highpass], response: :matched, quality: 0.7, serial: true)
      }],
      ['formant (Formant) constant and morphing', ->(c) {
        c.sig.formant(:a) + c.sig.formant(:a, :e, [[300, 0.db, 50], [900, -6.db, 60], [2500, -12.db, 100], [3300, -20.db, 120], [4000, -30.db, 150]], morph: c.mod(0, 1), shift: c.mod(-5, 5, 3), width: c.mod(0.5, 1.5, 2), voice: :soprano)
      }],
      ['tremolo drawn shape with a jump-cancelling seam (tremolo-seam-1)', ->(c) {
        c.sig.trem(1.n32, shape: MB::Sound::Curve[0 => -1, 0.4 => [1, 0.3], 1 => 0.5], seam: true, seam_mode: :jump, depth: 18.db) +
          c.stereo_sig.tremolo(13, shape: MB::Sound::Curve[0 => 1, 0.5 => -1, 1 => 0], seam: 0.2, seam_mode: :jump, stereo_phase: 0.25).mixdown
      }],
      ['tremolo (Tremolo: LFO shapes, drawn shapes with a seam, depth nodes, stereo phase, tempo rates, mix)', ->(c) {
        c.sig.tremolo(9, depth: 12.db) + c.sig.tremolo(c.mod(2, 30), shape: :square, depth: 0, law: :linear, smooth: 0.002) +
          c.sig.trem(1.n32, shape: MB::Sound::Curve[0 => 1, 0.3 => [-1, 0.5], 1 => -0.2], seam: true, depth: c.mod(0.05, 0.9)) +
          c.stereo_sig.tremolo(11, stereo_phase: 0.5, shape: :triangle, mix: 0.6).mixdown + c.sig.tremolo(7, shape: :random, seed: 3, stereo_phase: 0.25).mixdown +
          # (effects-3: law blends and curves, smooth random, the :auto seam)
          c.sig.tremolo(6, law: 0.4, depth: c.mod(0.05, 0.9)) + c.sig.tremolo(1.n32, law: :bounce, depth: 0) +
          c.sig.tremolo(9, shape: :smooth_random, seed: 4, law: :sqrt) + c.sig.trem(1.n16, shape: MB::Sound::Curve[0 => -1, 1 => 1], seam: :auto) +
          # (effects-4: a seam as a Length, random glides of 3 ms by default and hard steps with smooth: 0)
          c.sig.trem(5, shape: MB::Sound::Curve[0 => 1, 0.5 => -1, 1 => 0], seam: 4.ms) + c.sig.tremolo(c.mod(3, 20), shape: :random, seed: 6, smooth: 0)
      }],
      ['decimate (Decimator)', ->(c) { c.sig.decimate(c.mod(500, 9000)) + c.sig.lp4(900, resonance: 0.6).decimate(3000.5, jitter: 0.3) + c.sig.srr(c.notes.freq * 3.5) + c.sig.decimate(2500, mix: 0.4) + c.sig.decimate(c.mod(800, 6000), mix: c.mod(0.1, 0.9)) + c.sig.decimate(c.mod(700, 7000), interpolation: :linear, jitter: 0.2) }],
      ['crush (Crusher)', ->(c) { c.sig.crush + c.sig.crush(bits: c.mod(2, 12), rate: c.mod(500, 9000), mix: c.mod(0.1, 0.9)) + c.sig.lp4(900).bitcrush(bits: 3.5, rate: 4100.5, jitter: 0.3, mix: 0.6) + c.sig.crush(bits: 5, rate: nil) + c.sig.crush(bits: nil, rate: c.notes.freq * 3.5, interpolation: :linear) }],

      ['dither (Dither in Crusher, Quantize, and Shaper)', ->(c) {
        c.sig.crush(dither: 1) + c.sig.crush(bits: c.mod(2, 12), rate: c.mod(500, 9000), dither: c.mod(0, 1), mix: 0.6) + c.sig.crush(bits: 5, rate: 4100.5, jitter: 0.3, interpolation: :linear, dither: 0.5) +
          c.sig.quantize(0.1, dither: 0.5) + c.sig.quantize(0.05, dither: c.mod(0, 1)) + c.sig.aquantize(0.2, dither: 0.7, seed: 4) + c.sig.quantize(c.mod(0.01, 0.2), dither: c.mod(-0.2, 1.2)) + c.sig.crush(bits: 6, rate: nil, dither: 0.5.constant)
      }],

      # Sampler (SamplerVoice: keys, velocity layers, loops, reverse, chops,
      # stereo samples; CaptureTap)
      ['sampler voices (SamplerVoice)', ->(c) {
        d = Numo::SFloat.cast(Array.new(3000) { |i| Math.sin(i * 0.07) * Math.exp(-i / 2000.0) })
        smp = MB::Sound::Sample[d]
        inst = MB::Sound::Sampler::Instrument.new { |i|
          i.region(smp.looped(500...1500, mode: :ping_pong), keys: 0..62, vel: 0..90)
          i.region(smp.rev.fade(in: 10, out: 30), keys: 0..62, vel: 91..127, seq: [1, 1])
          i.region(smp.looped(200...900, mode: :release), keys: 63..127, rand: 0.0...1.0, veltrack: 1)
        }
        st = MB::Sound::Sample[[d, d * -0.5]]
        brk = smp.slices(4)
        c.clip.synth(voices: 2) { |v, _i| inst.play(v) * 0.5 + st.play(v, transpose: 3)[0] * 0.25 } +
          brk.chop(0, [1, 3], brk[2].rev, MB::Sound::Rest).loop.sampler(brk) * 0.5 + smp[0...400].node
      }],
      # A stereo graph's default bounce is a stereo Sample (bounce-width-1:
      # "bounce follows the graph"), played on a clip's keys through both
      # of its sampler's outputs, and a mono graph's stays mono
      ['sampler stereo bounce (bounce follows the graph)', ->(c) {
        st = MB::Sound.bounce(200.hz.saw.at(0.3).adsr(0.001, 0.02, 0.3, 0.01).haas(0.002), 2000.samples)
        mo = MB::Sound.bounce(300.hz.triangle.at(0.3), 1500.samples)
        raise "stereo bounce gave #{st.channel_count} channels" unless st.channel_count == 2 && mo.channel_count == 1
        c.clip.sampler(st) * 0.5 + c.clip.sampler(mo.looped(200...1400)).stereo * 0.3
      }],
      # Playback levels by pitch reach (sampler-reach-2): tables built for
      # the regions' keys plus headroom, a frequency swept far past them
      # (the kernel stops and the voice grows its tables inside a buffer),
      # a looping 44.1 kHz sample and a reversed one
      ['sampler pitch reach (partial levels growing)', ->(c) {
        r = Random.new(4)
        d = Numo::SFloat.cast(Array.new(4000) { (r.rand * 2 - 1) * 0.5 })
        smp = MB::Sound::Sample.new(d, sample_rate: 44_100)
        inst = MB::Sound::Sampler::Instrument.new(mips: :octave) { |i|
          i.region(smp.looped(1000...3000), keys: 0..62)
          i.region(smp.rev, keys: 63..66, tune: 5)
        }
        inst.play(c.notes, freq: c.mod(100, 4000, 3)) * 0.5 + inst.play(trigger: c.trigger, number: 65, transpose: 7)
      }],
      # Sample reads (sampler-reader-1): the default 2x levels with the
      # 6-point interpolator, the earlier 4x 4-point read, and raw frames
      # through a stretched sinc (mips: :raw) swept far above and below the
      # recorded pitch (the kernel widens above 1), 44.1 and 32 kHz data
      ['sampler reads (:optimal6, :optimal, raw stretched sinc)', ->(c) {
        r = Random.new(6)
        d = Numo::SFloat.cast(Array.new(3000) { (r.rand * 2 - 1) * 0.5 })
        a = MB::Sound::Sample.new(d, sample_rate: 44_100)
        b = MB::Sound::Sample.new(d[0...2000], sample_rate: 32_000).looped(500...1800)
        inst = MB::Sound::Sampler::Instrument.new { |i| i.region(a, keys: 0..62); i.region(b, keys: 63..127) }
        inst.play(c.notes) * 0.3 + inst.play(c.notes, interpolation: :optimal) * 0.3 +
          inst.play(c.notes, freq: c.mod(60, 3000, 2), mips: :raw, taps: 24) * 0.3
      }],
      # Choke groups (SF2 exclusive classes, SFZ group/off_by): the
      # allocator's :choke events stop SamplerVoices, fading those without
      # an envelope
      ['sampler choke groups (SamplerVoice choke)', ->(c) {
        d = Numo::SFloat.cast(Array.new(3000) { |i| Math.sin(i * 0.09) })
        smp = MB::Sound::Sample[d].looped(1000...2900)
        plain = MB::Sound::Sampler::Instrument.new { |i|
          i.region(smp, keys: 0..62, choke: 1)
          i.region(smp[0...2000], keys: 63..127, group: 1, off_by: 2, tune: 5)
        }
        enveloped = MB::Sound::Sampler::Instrument.new(envelope: [0.001, 0.01, 0.7, 0.05]) { |i| i.region(smp, choke: :all) }
        c.clip.synth(voices: 3) { |v, _i| plain.play(v) * 0.4 + enveloped.play(v) * 0.4 }
      }],
      # SoundFont-style instruments: per-zone envelope and filter values
      # (ZoneValue), panned regions, layers
      ['sampler zone values (ZoneValue), pans, layers', ->(c) {
        d = Numo::SFloat.cast(Array.new(3000) { |i| Math.sin(i * 0.05) })
        smp = MB::Sound::Sample[d].looped(1000...2900)
        zm = ->(a, b) { MB::Sound::Sampler::ZoneMap.new([[0..62, 0..127, a], [63..127, 0..127, b]]) }
        env = { segments: [[1, zm.(0.001, 0.01), 0], [zm.(0.5, 0.2), zm.(0.05, 0.1), 6], [0, 0.02, 100]], release_at: 2, sensitivity: nil }
        a = MB::Sound::Sampler::Instrument.new(envelope: env, filter: { cutoff: zm.(900, 5000), quality: zm.(0.7, 2) }) { |i|
          i.region(smp, keys: 0..62, pan: -0.5, veltrack: 1)
          i.region(smp, keys: 63..127, pan: 0.75, tune: 7)
        }
        # (b covers keys 40..70 only: a narrow layer, a Synth sub-lane)
        b = MB::Sound::Sampler::Instrument.new(envelope: { segments: [[1, 0.002], [0, 0.03]], release_at: 1, sensitivity: nil }) { |i| i.region(smp[0...1200], tune: 12, keys: 40..70) }
        inst = MB::Sound::Sampler::Instrument.layered(a, b)
        c.clip.synth(voices: 2) { |v, _i| inst.play(v) }.mixdown * 0.5
      }],
      # Voices that end with their sound (piano-cost-1, Instrument#play
      # ends: :envelope, the default since voice-ends-1): looped regions
      # under a volume envelope with a modulation envelope (the voice ends
      # once the envelope has finished), one-shots under a long release
      # (once the sample has ended), in lanes and a narrow layer (a
      # sub-lane); and the same looped voices kept until their samples end
      # (ends: :sample)
      ['sampler voices ending with their sound (ends: :envelope)', ->(c) {
        d = Numo::SFloat.cast(Array.new(3000) { |i| Math.sin(i * 0.05) })
        smp = MB::Sound::Sample[d].looped(1000...2900)
        mod = { sources: { me: { env: { segments: [[1, 0.001, 0], [0, 50.0, 0]], release_at: 1 } } }, cutoff: [[:me, -600]] }
        looped = MB::Sound::Sampler::Instrument.new(envelope: [0.002, 0.02, 0.6, 0.03], filter: { cutoff: 4000 }, modulation: mod) { |i|
          i.region(smp, keys: 0..127)
        }
        hit = MB::Sound::Sampler::Instrument.new(envelope: [0.001, 0.0, 1.0, 40.0]) { |i| i.region(MB::Sound::Sample[d[0...600]], keys: 40..70, keytrack: 0) }
        c.clip.synth(voices: 2) { |v, _i|
          looped.play(v) * 0.3 + MB::Sound::Sampler::Instrument.layered(looped, hit).play(v).mixdown * 0.3 + looped.play(v, ends: :sample) * 0.3
        }
      }],
      # The DC filter of SoundFont instruments (sf2-dc-1, Instrument dc:
      # :remove, Synth highpass:): looped samples with an offset, the
      # sampler synth's mix highpassed in place, mono and per stereo channel
      ['sampler DC filter after the voices (dc: :remove)', ->(c) {
        d = Numo::SFloat.cast(Array.new(2400) { |i| Math.sin(i * 0.07) * 0.5 + 0.2 })
        smp = MB::Sound::Sample[d].looped(400...2400)
        wide = MB::Sound::Sample[[d, d * 0.5]].looped(400...2400)
        mono = MB::Sound::Sampler::Instrument.new(dc: :remove, envelope: [0.002, 0.02, 0.6, 0.03]) { |i| i.region(smp) }
        stereo = MB::Sound::Sampler::Instrument.new(dc: :remove) { |i| i.region(wide) }
        c.clip.sampler(mono, voices: 2) * 0.3 + c.clip.sampler(stereo, voices: 2).mixdown * 0.3
      }],
      # A drum kit playing roles (drum-gen-1): a kit with the acoustic
      # SoundFont layout (one-key regions 35..61, ZoneMap envelopes, two
      # layers) moved by its Drums::Roles map, played by a beats clip of
      # GM and extended roles (a high tom on the rack tom, a half-open hat,
      # a crash choke, a missing bongo)
      ['sampler drum kit by roles (Instrument#remap_keys)', ->(_c) {
        d = Numo::SFloat.cast(Array.new(1200) { |i| Math.sin(i * 0.11) * Math.exp(-i / 400.0) })
        smp = MB::Sound::Sample[d]
        zm = MB::Sound::Sampler::ZoneMap.new([[35..47, 0..127, 0.05], [48..61, 0..127, 0.2]])
        a = MB::Sound::Sampler::Instrument.new(envelope: { segments: [[1, 0.001], [0, zm]], release_at: 1, sensitivity: nil }) { |i|
          (35..61).each { |k| i.region(smp, keys: k, tune: (k - 48) * 0.5, keytrack: 0) }
        }
        b = MB::Sound::Sampler::Instrument.new { |i| (35..47).each { |k| i.region(smp[0...600], keys: k, keytrack: 0, gain: 0.5) } }
        roles = MB::Sound::Drums::Roles.map(keys: 35..61, layout: :acoustic_kit)
        kit = MB::Sound::Sampler::Instrument.layered(a, b).remap_keys(roles.remap, drum_map: roles)
        beat = MB::Sound.beats(8, seed: 3) {
          kick [1, 0, 0, 0, 1, 0, 0, 0], keep: [0, 4]
          high_tom [0, 0, 1, 0, 0, 0, 0, 0], keep: [2]
          half_open_hat [0, 1, 0, 1, 0, 1, 0, 1], keep: [1]
          crash_choke [0, 0, 0, 0, 0, 0, 1, 0], keep: [6]
          high_bongo [0, 0, 0, 0, 0, 1, 0, 0], keep: [5]
        }
        beat.loop.sampler(kit, voices: 4).mixdown * 0.5
      }],
      # Per-note pitch and reverse (chop-gen-2): a drummer chop with pitched
      # and reversed steps on a sampler kit (reversed hits on the
      # instrument's reversed regions, a second voice), a 909 (pitched
      # bodies, the sampled hats reversed, the rest swelled), and a 808
      ['per-note pitch and reverse (drummer chops)', ->(c) {
        d = Numo::SFloat.cast(Array.new(1200) { |i| Math.sin(i * 0.11) * Math.exp(-i / 400.0) })
        inst = MB::Sound::Sampler::Instrument.new { |i| (36..46).each { |k| i.region(MB::Sound::Sample[d], keys: k, keytrack: 0) } }
        drummer = c.s.grid(32, kick: 'x...', snare: '..x.', hat: 'xxxx')
        steps = [0, [2, 3], [1, 0, { rev: true }], [2, 0, { rev: true }], 3, [2, 7]]
        drummer.to_clip.chop(*steps, per: 1/32r).loop.sampler(inst, voices: 3) * 0.3 + c.s.tr909(drummer.chop(*steps, per: 1/32r).loop) * 0.3 +
          c.s.tr808(drummer.to_clip.chop(*steps, per: 1/32r).loop) * 0.3
      }],
      # A tracker channel (tracker-1): one sampler voice following bend,
      # CC 7, CC 10, and CC 20 lanes tick by tick, its volume lane at 0
      # while the lane sleeps (the Synth idle-skip fix: channel nodes read
      # by one lane stay in step)
      ['sampler lanes (a tracker channel)', ->(_c) {
        d = Numo::SFloat.cast(Array.new(3000) { |i| ((i % 40) / 20.0 - 1) * 0.8 })
        smp = MB::Sound::Sample[d].looped(1000...3000)
        inst = MB::Sound::Sampler::Instrument.new { |i| i.region(smp, keys: 1, keytrack: 0); i.region(smp.rev, keys: 2, keytrack: 0) }
        clip = MB::Sound.events([1/32r, 3/32r, 1, 0.8, { pitch: 0 }], [1/8r, 1/16r, 2, 0.5, { pitch: 7 }], [7/32r, 1/32r, 1, 1.0, { pitch: -5 }],
                                length: 1/4r, loop: true, align: :launch, controls: {
                                  bend: { range: 96, points: [[0r, 0.0], [1/32r, 0.01], [3/64r, 0.02], [1/8r, -0.03], [5/32r, 0.0]] },
                                  cc7: [[0r, 0.0], [1/32r, 1.0], [5/64r, 0.5], [1/8r, 0.8], [3/16r, 0.0], [7/32r, 0.9]],
                                  cc10: [[0r, 0.2], [1/8r, 0.9]], cc20: [[0r, 0.0], [1/8r, 0.25], [7/32r, 0.0]]
                                })
        clip.sampler(inst, lanes: true).mixdown * 0.4 + clip.sampler(inst, lanes: { smooth: 0.0015, law: :linear }).mixdown * 0.4
      }],
      ['grains (Grains)', ->(c) {
        d = Numo::SFloat.cast(Array.new(3000) { |i| Math.sin(i * 0.07) * Math.exp(-i / 2000.0) })
        smp = MB::Sound::Sample[d]
        st = MB::Sound::Sample[[d, d * -0.5]]
        smp.grains(density: c.mod(200, 900), size: c.mod(0.001, 0.004), spread: 0.2, pitch: [0, 12], pitch_spread: c.mod(0, 2), reverse: 0.3, seed: 1).mixdown * 0.3 +
          st.rev.grains(position: c.mod(0.1, 0.9), density: 500, size: 0.002, read: :drop, window: :expodec, jitter: 0, max_grains: 4, seed: 2)[1] * 0.3 +
          c.clip.synth(voices: 2) { |v, _i| v.grains(smp, density: 400, size: 0.002, seed: 3)[0] * 0.3 }
      }],
      ['loop players (LoopPlayer)', ->(c) {
        d = Numo::SFloat.cast(Array.new(3000) { |i| Math.sin(i * 0.07) * Math.exp(-(i % 750) / 200.0) })
        smp = MB::Sound::Sample[d, bpm: 960, beats: 1]
        st = MB::Sound::Sample[[d, d * -0.5], bpm: 960]
        quick = MB::Sound::Sample[[d, d * -0.5], bpm: 96]
        # (acid-loop-info-1: slices and the vocoder's transients at markers, and a sample played as recorded,
        # by the stretch mode and by the Sample's declared_one_shot: setting under follow's default)
        marked = MB::Sound::Sample[d[0...1500], bpm: 960, markers: [0, 750]]
        shot = MB::Sound::Sample[d[750...2250], bpm: 960, declared_one_shot: true]
        # (one slice with short cycles, and four slices shorter than the
        # 15 ms attack plus two 25 ms cycles, which are filled with a
        # shorter attack and cycles; stretch-fixes-1)
        smp.follow * 0.3 + smp.follow(:resample, align: :launch) * 0.3 + st.follow(stretch: { mode: :slice, slices: 4, fill: :stretch, cycle: 0.001 })[1] * 0.3 +
          smp.follow(stretch: { mode: :slice, slices: 1, fill: :stretch, cycle: 0.004 }) * 0.2 + smp.follow(stretch: { mode: :slice, slices: 4, fill: :stretch }) * 0.2 + smp.follow(stretch: { mode: :slice, slices: 2, fill: :even }) * 0.1 + smp.follow(stretch: { mode: :slice, slices: 2, fill: :decay }) * 0.1 +
          # (slices drawn out by playing each twice, crossfaded: a share
          # of the slot per slice, nil for the whole overlap)
          smp.follow(stretch: { mode: :slice, slices: 4, fill: :repeat, slot_fade: [1/2r, nil, 1/2r, nil], fade_law: :parabola }) * 0.1 +
          # (a loop slower than the sweep's tempo, played at 0.8x its
          # length: slices cut short crossfading by their slots, and
          # slices at their own positions, some cut short and one drawn
          # out and filled)
          quick.follow(stretch: { mode: :slice, slices: 4, slot_fade: 2/3r, fade_law: :power })[0] * 0.2 +
          quick.mono.follow(stretch: { mode: :slice, slices: [0, 750, 1500, 2250], positions: [0, 500, 0.03, 1900], slot_fade: 0.5, fill: :even }) * 0.1 +
          # (the spectral stretch of the loop as a loop, as players ask
          # for it (shape-locked by default), with identity locking
          # alone, and with its own ends)
          smp.follow(stretch: { mode: :spectral, window: 256 }) * 0.2 + smp.follow(stretch: { mode: :spectral, window: 256, lock: :peaks }) * 0.1 +
          smp.follow(stretch: { mode: :spectral, window: 256, wrap: false }) * 0.2 +
          # (and the vocoder running live, both channels on one stream)
          smp.follow(stretch: { mode: :spectral, window: 256, live: true }) * 0.2 + st.follow(stretch: { mode: :spectral, window: 256, live: true })[0] * 0.2 +
          # (noise kept noise: random phases for the bins that are no partial, cached and live)
          smp.follow(stretch: { mode: :spectral, window: 256, noise: 1 }) * 0.2 + st.follow(stretch: { mode: :spectral, window: 256, live: true, noise: 1, transients: 0.5 })[1] * 0.2 +
          marked.follow(stretch: :slice) * 0.2 + marked.follow(stretch: { mode: :spectral, transients: :markers, window: 256.samples }) * 0.2 + smp.follow(stretch: :none) * 0.2 +
          marked.follow(stretch: { mode: :spectral, transients: :markers, confirm: true, window: 256.samples }) * 0.2 +
          shot.follow * 0.2 +
          # (a marker confirmed by its attack: slices at markers with confirm:, and slices: :transients)
          marked.follow(stretch: { mode: :slice, confirm: true }) * 0.1 + marked.follow(stretch: { mode: :slice, slices: :transients }) * 0.1
      }],
      # Region lanes (regions-1): overlapping regions with crossfades in
      # ACID's shapes, an offset, a transposed (Catmull-Rom) region off the
      # frame grid, a stereo sample, one played to its source's end
      ['region lanes (RegionPlayer)', ->(_c) {
        d = Numo::SFloat.cast(Array.new(3000) { |i| Math.sin(i * 0.07) * 0.8 })
        smp = MB::Sound::Sample[d]
        st = MB::Sound::Sample[[d, d * -0.5]]
        MB::Sound.regions(
          [smp, 0r, 1/96r, { fade_out: 1/384r, curve_out: :fast }],
          [smp, 1/128r, 1/96r, { offset: 0.01, fade_in: 1/384r, curve_in: :sharp, gain: -3.db }],
          [smp, 1/64r + 1/100000r, 1/128r, { transpose: 5, fade_in: 1/512r, curve_in: :slow, fade_out: 1/512r, curve_out: :hold }],
          [smp, 1/48r, nil, { offset: 0.03 }],
        ) * 0.5 + MB::Sound.regions([st, 1/256r, 1/64r, { fade_in: 1/256r, curve_in: :smooth }])[1] * 0.3
      }],
      ['capture tap (CaptureTap)', ->(c) { MB::Sound::GraphNode::CaptureTap.new(c.sig, MB::Sound::Sampler::AudioCapture.new(100_000)) + c.sig }],

      # Delays and reverbs
      ['delay modulated', ->(c) { c.sig.delay(c.mod(0.001, 0.004, 3), feedback: c.mod(0, 0.6), wet: 0.5, dry: 0.5) }],
      ['delay inserts compensated by time (:pitch comb, :echo echo; delays-2)', ->(c) {
        c.sig.delay(96.samples, feedback: 0.7) { |fb| fb.filter(:highpass, cutoff: 30, quality: 0.7) } +
          c.sig.delay(0.021, feedback: c.mod(0.2, 0.6)) { |fb| fb.filter(:highpass, cutoff: 200, quality: 0.5).filter(:lowpass, cutoff: 3000) }
      }],
      ['delay cubic and linear', ->(c) { c.sig.delay(c.mod(0.001, 0.003), interpolation: :cubic) + c.sig.delay(0.0021, interpolation: :linear) }],
      ['multitap', ->(c) { c.sig.multitap(0.001, c.mod(0.002, 0.003), 37.samples).mixdown }],
      ['multitap feedback (DelayNetwork)', ->(c) { c.sig.multitap(0.001, c.mod(0.002, 0.003), 37.samples, feedback: [0.3, c.mod(0, 0.4), 0], smooth: true).mixdown }],
      ['tape_echo presets (TapeEcho: wobbled delay times, loops with :dc compensation)', ->(c) {
        c.sig.tape_echo(:reel, time: 0.002, feedback: c.mod(0.3, 0.7)) + c.sig.tape_echo(:dub, time: 0.0017).at(0.5) +
          c.sig.tape_echo(:ping_pong, time: 0.0011, wow: 0, spread: 0.5).mixdown + c.stereo_sig.tape_echo(:slapback, time: 0.001).mixdown
      }],
      ['ping_pong and haas', ->(c) {
        c.sig.ping_pong(c.mod(0.001, 0.002), feedback: c.mod(0.2, 0.6), spread: 0.5, mix: 0.4).mixdown +
          c.stereo_sig.ping_pong(0.0013, feedback: -0.5, input: :stereo, interpolation: :cubic).mixdown +
          c.sig.haas(0.0007, side: :left, level: c.mod(0.5, 1)).mixdown
      }],
      ['dual_delay (DelayNetwork with loop filters) and ping_pong cuts', ->(c) {
        c.sig.dual_delay(c.mod(0.001, 0.002), 0.0013, feedback: [c.mod(0.2, 0.6), -0.4], level: [1, c.mod(0.5, 1)], high_cut: [3000, 9000], low_cut: 150,
                         pan: [-0.5, c.mod(-0.3, 0.8)], mix: 0.4, mix_law: :balance).mixdown +
          c.stereo_sig.dual_delay(0.0011, 0.0017, input: :stereo, high_cut: 5000).mixdown +
          c.sig.ping_pong(0.0012, feedback: 0.6, low_cut: 200, high_cut: 4000).mixdown
      }],
      ['reverb', ->(c) { c.stereo_sig.reverb(:room) }],
      ['convolve (Convolver)', ->(c) {
        ir = Numo::SFloat.new(700).seq.map { |i| Math.sin(i * 0.37) * Math.exp(-i / 150.0) }
        mono = c.s::Sample[ir]
        two = c.s::Sample[[ir, ir.reverse]]
        four = c.s::Sample[[ir, ir * 0.5, ir * -0.3, ir]]
        c.sig.convolve(mono, partition: 64) + c.sig.convolve(two, mix: c.mod(0.2, 0.8), predelay: 0.001).mixdown +
          c.stereo_sig.convolve(four, partition: 128, length: 0.01).mixdown
      }],
      ['convolve attack curve and impulse width (convolve-attack-1)', ->(c) {
        ir = Numo::SFloat.new(500).seq.map { |i| Math.sin(i * 0.29) * Math.exp(-i / 120.0) }
        c.stereo_sig.convolve(c.s::Sample[[ir, ir.reverse]], attack: 0.003, attack_level: -40.db, attack_curve: :db, impulse_width: 0.5).mixdown +
          c.sig.convolve(c.s::Sample[ir], attack: 0.002, attack_curve: :smooth)
      }],
      ['reverb room-size factory', ->(c) { c.sig.reverb(room_size: 0.3, decay: 0.5, damping: 0.5) + c.sig.reverb(room_size: 0.2, decay: 0.3, output_channels: 2).mixdown }],
      ['reverb modulation and loop processing', ->(c) {
        c.stereo_sig.reverb(:room, mod: :lush, diffusion_mod: :subtle, lowpass: 4000, highpass: 80, drive: 2, crush: 10, shimmer: 0.3).mixdown
      }],
      ['reverb parameter nodes', ->(c) {
        c.sig.reverb(room_size: 0.2, decay: 0.4, mod: { depth: c.mod(0, 0.001), rate: c.mod(0.2, 2) }, lowpass: c.mod(500, 8000), freeze: c.mod(0, 1), stretch: c.mod(0.8, 1.2), shimmer: c.mod(0, 1), drive: c.mod(0, 3), drive_mode: :fold, duck: c.mod(0, 12), gate: c.mod(0, 0.1))
      }],
      ['reverb frequency shifts (reverb-shift-1)', ->(c) {
        c.sig.reverb(room_size: 0.2, decay: 0.4, shift: c.mod(-30, 30), diffusion_shift: c.mod(0, 5), freeze: c.mod(0, 1)) +
          c.stereo_sig.reverb(:room, shift: 8..16, diffusion_shift: -3..3, shift_dc_block: 20).mixdown +
          c.sig.reverb(:room, shift: [2, c.mod(-30, 30), -2], diffusion_shift: [5, -5]) +
          # (frozen half the time: the hold and limiter; another bass cut; reverb-shift-2)
          c.sig.reverb(:room, shift: 3, freeze: c.mod(0.5, 1.5), shift_low_cut: 200) +
          # (the always-on low cut under a modulated room; reverb-shift-3)
          c.sig.reverb(room_size: 0.2, decay: 0.4, mod: :lush, low_cut: 90, input_low_cut: 150, freeze: c.mod(0, 1)) +
          c.sig.reverb(:room, shimmer: c.mod(0, 1), shimmer_mode: :spectral)
      }],
      ['reverb gain nodes (live mix, wet, dry, level, predelay; delays-2)', ->(c) {
        c.stereo_sig.reverb(:room, mix: c.mod(0, 1), level: c.mod(0.5, 1), predelay: c.mod(0.0005, 0.002)).mixdown + c.sig.reverb(:room, wet: c.mod(0, 1), dry: c.mod(0.2, 1))
      }],
      ['tape_echo live settings (tone, low_cut, drive, wow, flutter nodes; delays-2)', ->(c) {
        c.sig.tape_echo(:reel, time: 0.002, tone: c.mod(800, 6000), low_cut: c.mod(50, 400), drive: c.mod(0, 3), wow: c.mod(0, 0.5), flutter: c.mod(0, 0.1))
      }],
      ['chebyshev (a polynomial curve, DC blocker)', ->(c) {
        c.sig.chebyshev(:drawbar) + c.sig.chebyshev(h3: 0.5, h5: 0.2, drive: c.mod(0.5, 2)) + c.stereo_sig.chebyshev(:octaver, antialias: false).mixdown
      }],
      ['chorus', ->(c) { c.stereo_sig.chorus(:juno2) }],
      ['flanger presets and live settings (Flanger: swept delays, loops, through zero)', ->(c) {
        c.sig.flanger(:jet, rate: 9, feedback: c.mod(-0.9, 0.9)).+(c.stereo_sig.flanger(:orbit, mix: c.mod(0, 1), depth: c.mod(0, 1)).mixdown) +
          c.sig.flanger(:tape_flange, delay: c.mod(0.0005, 0.002), range: 0.5) * 0.5 + c.sig.flanger(:sheen, range: 0.5.ms..1.5.ms) +
          c.sig.flanger(2.n16, law: :linear, feedback: 0, interpolation: :cubic, sweep: c.mod(-1, 1, 11)) +
          c.sig.flanger(:steel, delay: 0.0002, range: c.mod(0, 3)) +
          c.sig.flanger(:jet, noise: c.mod(0, 0.1)) + c.stereo_sig.flanger(:orbit, noise: 0.05).mixdown # (hiss in the loop: effects-3)
      }],
      ['rotary presets and a live speed (Rotary: crossover, rotors gliding, two microphones)', ->(c) {
        c.sig.rotary(:whirl).mixdown + c.stereo_sig.rotary(speed: c.mod(0, 1, 3), horn: c.mod(0.5, 1), mix: c.mod(0.2, 1)).mixdown +
          c.sig.rotary(:chorale, speed: :stop, crossover: 1200).mixdown +
          c.sig.rotary(speed: 1.n8.lfo.square.with_phase(0.5).at(0..1)).mixdown # (a tempo-synced speed: effects-3)
      }],
      ['chorus with hiss (HissGate)', ->(c) { c.sig.chorus(:juno1, hiss: -60.db) }],
      ['phaser (Phaser) mono, stereo, moving settings', ->(c) {
        st = c.stereo_sig.phaser(:swirl, feedback: c.mod(-0.9, 0.9), mix: c.mod(0.2, 0.8, 3))
        c.sig.phaser + c.sig.phaser(13, stages: 12, center: c.mod(200, 3000, 2), depth: c.mod(0, 1, 5), range: c.mod(1, 6, 0.7)) + c.sig.phaser(:jet, range: 200..6000) +
          c.sig.phaser(sweep: c.mod(-1, 1, 11), feedback: -0.6, stages: 2) + st.outputs[0] + st.outputs[1] +
          # (effects-3: a dry low band, the amount macro on a node, barber poles, 32 stages)
          c.sig.phaser(:ripple, above: 180) + c.stereo_sig.phaser(:swirl, amount: c.mod(0, 1, 2), above: 300).mixdown +
          c.sig.phaser(:barberpole, rate: 7) + c.stereo_sig.phaser(:jet, direction: :down, rate: 5, spread: 0.3).mixdown +
          c.sig.phaser(9, stages: 32, feedback: c.mod(-0.9, 0.9)) +
          # (effects-4: a direction knob through zero, a scaled numeric direction on a tempo rate, :jet without its split)
          c.sig.phaser(:barberpole, rate: 6, direction: c.mod(-2, 2, 3)) + c.sig.phaser(:barberpole, rate: 1.n8, direction: -1.5) +
          c.sig.phaser(:jet, above: nil, rate: 4) + c.sig.phaser(:jet, rate: 3, lean: -1) + c.stereo_sig.phaser(:swirl, rate: 2, lean: c.mod(-1, 1, 2)).mixdown +
          # (effects-4: the self-oscillating loop, a feedback node swept past 1, both signs)
          c.sig.phaser(4, stages: 8, feedback: c.mod(-1.25, 1.25, 3), oscillate: 1) + c.stereo_sig.phaser(:swirl, feedback: -1.1, oscillate: true).mixdown +
          # (effects-5: mode, level, and pitch nodes; modes in a list; lanes; a whistling barber pole)
          c.sig.phaser(5, stages: 8, feedback: -1.1, oscillate: c.mod(0, 3, 2), level: c.mod(0.5, 2, 3), pitch: c.mod(300, 900, 0.7)) +
          c.stereo_sig.phaser(:swirl, feedback: [-1.1, c.mod(-1.2, -0.8, 2)], oscillate: [0, 2], level: [1, 0.5]).mixdown +
          c.stereo_sig.phaser(:circle, rate: 3).mixdown + c.sig.phaser(:barberpole, rate: 5, feedback: -1.05, oscillate: 1, pitch: 200..800) +
          # (effects-6: sweeps locked to a clip's note / 4 and / 2, a barber pole at audio rate, a whistle gated by the note)
          c.sig.phaser(rate: c.notes.freq / 4, feedback: 0.6) + c.sig.phaser(:barberpole, rate: c.notes.freq / 2) +
          c.sig.phaser(:barberpole, rate: 300) +
          c.sig.phaser(stages: 8, feedback: -1.15, oscillate: 1, pitch: c.notes.freq, depth: 0, level: c.notes.amp_env(0.002, 0.01, 0.5, 0.01))
      }],
      ['freq_shift and shifted (FrequencyShifter: up, down, per-channel outputs, through zero, live mix, an effect between shifts)', ->(c) {
        c.sig.freq_shift(120) + c.sig.freq_shift(c.mod(-300, 300, 3), mix: c.mod(0, 1, 2)) + c.sig.freq_shift(40, output: :down) +
          c.sig.freq_shift(c.mod(-20, 20, 2), output: MB::Sound.channels(:up, :down)).mixdown + c.stereo_sig.freq_shift(MB::Sound.channels(3, -7)).mixdown +
          c.sig.freq_shift(c.notes.freq / 8) +
          (c.sig + 0.2).freq_shift(c.mod(-90, 90, 2), dc_block: true, mix: c.mod(0, 1, 3)) +
          c.sig.shifted(300) { |s| s.phaser(:barberpole, rate: 3) } +
          c.sig.freq_shift(MB::Sound.channels(200, 260), back: c.mod(150, 250, 2), mix: c.mod(0, 1, 3)) { |s| s.lp1(3000) }.mixdown +
          c.stereo_sig.shifted(c.mod(50, 400, 2)) { |s| s.flanger(:steel) }.mixdown
      }],
      ['pitch_shift (PitchShifter: up, down, through zero, live mix, linked and per-channel stereo)', ->(c) {
        c.sig.pitch_shift(7) + c.sig.pitch_shift(-12, window: 0.02) + c.sig.pitch_shift(c.mod(-9, 9, 3), mix: c.mod(0, 1, 2)) +
          c.stereo_sig.pitch_shift(c.mod(-24, 24, 40)).mixdown + c.stereo_sig.pitch_shift(MB::Sound.channels(-0.1, 3.0)).mixdown +
          (c.sig * c.notes.amp_env(0.001, 0.004, 0.2, 0.003)).pitch_shift(12)
      }],
      ['pitch_shift by spectra (PitchShifter: mode :spectral and :voice, moving, live mix, linked stereo)', ->(c) {
        c.sig.pitch_shift(7, mode: :spectral) + c.sig.pitch_shift(c.mod(-9, 9, 3), mode: :voice, mix: c.mod(0, 1, 2)) +
          c.stereo_sig.pitch_shift(c.mod(-24, 24, 40), mode: :spectral, window: 0.043).mixdown
      }],

      # Dynamics
      ['compress (rms, sidechain, lookahead, hold, upward, node times)', ->(c) {
        c.stereo_sig.compress(threshold: -20.db, ratio: 4, detector: :rms, lookahead: 8.samples, hold: 0.002, sidechain: c.sig(55),
                              upward_threshold: -40.db, attack: c.mod(0.001, 0.01), release: 1.n16, makeup: :auto)
      }],
      ['compand cubic, expand, noise_gate, duck', ->(c) {
        c.sig.compand({ -60.db => -70.db, -20.db => -20.db, 0.db => -10.db }, interpolation: :cubic).expand(threshold: -30.db).noise_gate(threshold: -60.db).duck(c.trigger, amount: -6.db).swell(c.trigger, amount: 6.db)
      }],
      ['transients (TransientShaper: followers, live amounts, linked and unlinked)', ->(c) {
        c.sig.transients(attack: 6.db, sustain: -6.db) + c.stereo_sig.transients(attack: c.mod(0.5, 4), sustain: 3.db, link: false).mixdown +
          (c.sig * c.trigger).transients(attack: -9.db, sustain: c.mod(1, 3), attack_time: 2.ms)
      }],
      ['envelope (EnvelopeFollower: each detector, live times, linked and unlinked, dB)', ->(c) {
        c.sig * c.trigger.envelope(release: c.mod(0.001, 0.1)) + c.stereo_sig.envelope(detector: :hilbert, attack: c.mod(0.0, 0.02), link: false).mixdown +
          c.stereo_sig.envelope(detector: :rms, rms: c.mod(0.001, 0.05), db: true) * 0.01
      }],
      ['compress, expand, duck with live threshold, ratio, mix (delays-2)', ->(c) {
        c.stereo_sig.compress(threshold: c.mod(0.02, 0.3), ratio: c.mod(1, 8), mix: c.mod(0, 1), makeup: :auto).mixdown.expand(threshold: c.mod(0.001, 0.05), ratio: c.mod(1, 4)).duck(c.trigger, threshold: c.mod(0.01, 0.2))
      }],
      ['compress with reference-level auto makeup and a trim, live threshold and ratio (room-smash-1)', ->(c) {
        c.stereo_sig.compress(threshold: c.mod(0.003, 0.3), ratio: c.mod(1, 8), auto_makeup: true, makeup: -3.db).mixdown +
          c.sig.compand({ -60.db => -60.db, -20.db => -30.db, 0.db => -24.db }, auto_makeup: -24.db)
      }],
      ['room_smash (room, live smash, punch, drive, blend; mono and stereo)', ->(c) {
        c.sig.room_smash(room: 0.5, punch: 5.ms) + c.stereo_sig.room_smash(smash: c.mod(0.2, 1), drive: c.mod(0.5, 3), blend: c.mod(0, 1)).mixdown
      }],
      ['compand unlinked with shaped segments', ->(c) { c.stereo_sig.compand([[-60.db, -70.db, :smooth], [-20.db, -20.db], [0.db, -8.db]], link: false) }],
      ['limit (true peak, unlinked) after squeeze', ->(c) { c.stereo_sig.squeeze(:eleven, depth: 0.5).limit(ceiling: -3.db, link: false) }],
      ['squeeze default, mono', ->(c) { c.sig.squeeze(time: 0.5) }],
      ['bands LR2 inside LR8', ->(c) { c.sig.bands(300, order: 2) { |lo, hi| [lo, hi.bands(3000, order: 8) { |a, b| [a, b * 0.5] }] } }],
      ['ping (Resonator)', ->(c) { c.trigger.ping(c.mod(200, 2000), decay: 0.05) }],
      ['resonate (ModalResonator), mono and spread', ->(c) {
        c.trigger.resonate(:bowl, c.mod(200, 900), decay: c.mod(0.05, 0.2)) + c.trigger.resonate(:gong, 150, decay: 0.1, spread: c.mod(0, 1)).mono
      }],
      ['dust and drift (Dust, Drift)', ->(c) {
        MB::Sound.dust(c.mod(100, 3000), bipolar: true, seed: 3).ping(c.mod(500, 2000), decay: 0.01) +
          c.sig * MB::Sound.drift(c.mod(20, 400), smooth: :cosine, walk: 0.3, seed: 4) +
          MB::Sound.dust(1.n32, seed: 5) * MB::Sound.drift(3.ms, range: 0..1, seed: 6)
      }],

      # Feedback loops
      ['feedback one-pole', ->(c) { c.sig.feedback { |fb, input| input + (fb - input) * 0.9 } }],
      ['feedback Karplus-Strong', ->(c) {
        c.trigger.feedback { |fb, input| input + fb.delay(c.mod(0.002, 0.004, 1)).filter(:lowpass, cutoff: 3000) * 0.95 }
      }],
      ['feedback shapers and arithmetic', ->(c) {
        c.sig.feedback { |fb, input| input + (fb.delay(23.samples, interpolation: :cubic) * c.mod(0.2, 0.7)).softclip.quantize(0.01).clip(-1, 1).abs / 2.constant ** 1.constant }
      }],
      ['feedback stereo', ->(c) { c.stereo_sig.feedback { |fb, input| input + fb.delay(0.001) * 0.5 } }],
      # (omnibus16: a node delay time with the default smoothing starts at
      # its first value)
      ['delay with a node time and default smoothing', ->(c) { c.sig.delay(c.mod(0.001, 0.003)) + c.sig.delay(c.mod(40, 90).samples, smooth: 0.1) }],
      # (omnibus16: #delay's echo compensation, low cuts and bandpasses as
      # wires, with moving cutoffs and a d.fb pipeline)
      ['delay echo loop with a low cut (compensate: :echo)', ->(c) {
        c.sig.delay(0.002, feedback: c.mod(0.3, 0.7)) { |fb| fb.filter(:highpass, cutoff: c.mod(80, 400), quality: 0.5).filter(3000.hz.lowpass(quality: 0.5)).softclip(0, 0.5) } +
          c.sig.delay(0.0013, feedback: 0.5) { |d| d.fb { |fb| fb.filter(:bandpass, cutoff: c.mod(500, 2000), quality: 1) } }
      }],

      # Multichannel
      ['pan, balance, width', ->(c) { c.sig.pan(c.mod(-1, 1)).width(c.mod(0, 2)) + c.stereo_sig.balance(0.3) }],
      # (pan-laws-1: every stereo law, moving and fixed)
      ['balance laws', ->(c) {
        MB::Sound::GraphNode::ChannelMixer::PanLaws::STEREO_LAWS.each_with_index.map { |law, i|
          c.stereo_sig.balance(i.even? ? c.mod(-1.2, 1.2, 5 + i) : 0.4 - 0.2 * i, law: law)
        }.reduce(:+)
      }],
      ['mid_side, swap, mono', ->(c) { c.stereo_sig.mid_side.from_mid_side.swap.mono }],
      ['matrix and place', ->(c) { c.stereo_sig.matrix([[1, 0.5], [0.2, c.mod(0, 1)], [0.3, 0.3]]) + c.sig.place(x: c.mod(-1, 1), y: 0.5).channels(0, 1).mixdown rescue c.stereo_sig.matrix([[1, 0.5], [0.2, 1]]) }],
      ['complex matrix (Analytic)', ->(c) { c.stereo_sig.matrix([[1, 1i], [0.5, -1i]]) }],
      ['stereo filter, lp4, softclip', ->(c) { c.stereo_sig.filter(:lowpass, cutoff: c.s.channels(500, 900), quality: 2).lp4(1000, resonance: 0.5).softclip }],
      ['left/right', ->(c) { c.stereo_sig.left + c.stereo_sig.right }],
      ['loudness_meter', ->(c) { c.stereo_sig.loudness_meter }],
      ['ride', ->(c) { c.stereo_sig.ride(-14, down: 0.05, up: 0.05) }],
      ['master :club', ->(c) { c.stereo_sig.master(:club) }],
      ['master :vinyl', ->(c) { c.stereo_sig.master(:vinyl) }],
      ['master :club, air: :dynamic and :band', ->(c) { c.stereo_sig.master(:club, air: :dynamic) + c.stereo_sig.master(:club, air: :band, clip: true) }],
      ['resample and oversample', ->(c) { c.sig.resample(44100) + c.sig.oversample(2) { |n| n.softclip } }],
      # (live-params-6: a knob read at another rate, inside an oversampled lp4)
      ['knob inside oversample', ->(c) { c.sig.lp4(MB::Sound::GraphNode::Knob.new(:over, 900, range: 50..4000, curve: :exp)).oversample(2) }],
      ['MixSource (master chain input)', ->(c) { MixFeeder.new(c.stereo_sig) { |mix| mix.softclip.filter(:highpass, cutoff: 50).mixdown } }],
      ['BusTap (bus and track readers; silence outside a Session, see buses_spec)', ->(c) { c.sig.duck(:sweep_drums, only: :kick) + MB::Sound.bus(:sweep_bus).mixdown + c.sig.compress(sidechain: MB::Sound.bus(:sweep_bus)) }],

      # Envelopes
      ['adsr', ->(c) { c.sig.adsr(0.001, 0.002, 0.5, 0.003) }],
      ['envelope gated', ->(c) { c.s.adsr(0.001, 0.002, 0.5, 0.003, gate: c.notes.gate) * c.sig }],
      ['envelope segments loop', ->(c) { c.s.env([[1, 0.001], [0.3, 0.002], [0.6, 0.001], [0, 0.002]], release_at: 3, loop: 1, gate: c.notes.gate) }],
      ['sq80_env (TimeScale)', ->(c) { c.notes.sq80_env(t1: 5, t2: 10, t3: 8, t4: 12, t1v: 20, tk: 30, lv: 40) * c.sig }],

      # MIDI (Notes nodes, Synth)
      ['notes nodes', ->(c) {
        n = c.notes
        n.gate + n.trigger + n.number / 100.constant + n.velocity + n.lift + n.choke + n.freq / 1000.constant +
          n.bend + n.pressure + n.aftertouch + n.poly_pressure + n.mod + n.key_trigger + n.accent + n.accent(struck: true) + n.cc(74) + n.nrpn(129, range: 0..2) + n.cc([1, 33]) + n.learn + n.trigger(legato: true) + n.reverse_mark
      }],
      ['notes envelopes and voice helpers', ->(c) {
        n = c.notes
        n.hz.saw.lp4(n.cutoff(800, env: n.filt_env), resonance: n.reso(0.5)) * n.amp_env + n.hz.glide(0.01).square.filter(:lowpass, cutoff: 900, quality: n.quality(2)) * n.fm_env(gm: true)
      }],
      # Glide times from nodes (knobs-glide-plan: a track's glide time is a
      # cell, read by the planned feed as a boundary input): a moving node
      # (its buffer on the note-on's sample) and a held Constant (its number)
      ['glide time nodes', ->(c) {
        c.notes.hz.glide(c.mod(0.0005, 0.004, 3)).square.at(0.3) + c.notes.hz.glide(0.0031.constant).saw.at(0.3)
      }],
      ['notes lfo at a moving rate', ->(c) { c.notes.lfo(c.mod(3, 6)) }],
      ['notes lfo and fade-in', ->(c) { c.notes.lfo(5, delay: 0.002) + c.notes.lfo(3, shape: :noise) + c.notes.hz.vibrato(5).sine }],
      ['synth', ->(c) { c.clip.synth(voices: 2) { |v, _i| v.hz.saw.filter(:lowpass, cutoff: v.cutoff(1000)) * v.amp_env(0.001, 0.002, 0.5, 0.002) } }],
      ['synth stereo voices', ->(c) { c.clip.synth(voices: 2) { |v, _i| (v.hz.saw * v.env).pan(0.3) } }],
      # one voice's notes joined (legato-1), and with its own words for them
      ['mono synth, joined notes', ->(c) { c.clip.legato(1).synth(voices: 1) { |v, _i| v.hz.glide(0.01).saw * v.env(0.001, 0.002, 0.5, 0.002) } }],
      ['mono synth, struck from zero', ->(c) { c.clip.synth(voices: 1, legato: false, retrigger: 1) { |v, _i| v.hz.glide(0.01, retrigger: 0.5).saw.retrigger * v.env(0.001, 0.002, 0.5, 0.002) + v.lfo(30, legato: true, retrigger: false) } }],
      # touching, overlapping, and struck notes, for envelopes that go on and
      # that strike, and one that dies away
      ['mono synth, touching strikes', ->(c) {
        clip = c.s.events([0r, 1r/128, 40, 0.8], [1r/128, 1r/64, 43, 0.6], [1r/64, 1r/64, 45, 0.9], [1r/32, 1r/128, 45, 1.0], length: 3r/64, loop: true)
        clip.synth(voices: 1) { |v, _i| v.hz.glide(0.002).saw * v.env(0.001, 0.004, 0, 0.002) + v.hz.sine.retrigger.legato(false) * v.env(0.02, 0.004, 0.5, 0.002).legato(false).retrigger }
      }],
      # The melodic 808 (melodic-808-1): legato strikes, two rings struck in
      # turn and choked, a gliding slide, the drive stage
      ['melodic 808 (bass808)', ->(c) {
        clip = c.s.events([0r, 1r/128, 40, 0.8], [1r/128, 1r/128, 43, 0.6, { slid: true }], [1r/64, 1r/64, 45, 0.9], [3r/64, 1r/128, 40, 1.0], length: 1r/16, loop: true)
        c.s.bass808(clip, :dirty_808, decay: 0.05, release: 0.01, glide: 0.002)
      }],
      ['melodic 808, other shapers and keytrack (melodic-808-2)', ->(c) {
        clip = c.s.events([0r, 1r/128, 40, 0.8], [1r/128, 1r/128, 55, 0.6, { slid: true }], [1r/64, 1r/64, 64, 0.9], length: 1r/32, loop: true)
        %i[triode fold fuzz].map { |sh| c.s.bass808(clip, :jungle_808, shaper: sh, drive: 0.6, keytrack: -3, decay: 0.05, release: 0.01) }.reduce(:+)
      }],
      # Controller lanes (midi-import-1): stepped and fitted CC lanes and a
      # bend with an RPN range, read by synth voices
      ['synth on a clip with controller lanes', ->(c) {
        clip = c.s.events(
          [0r, 1r/128, 60, 0.8], [1r/64, 1r/128, 64, 0.6, { slid: true }], [1r/32, 1r/64, 67, 0.9], length: 1r/16, loop: true,
          controls: { cc1: [[0r, 0.1], [1r/128, 0.5], [3r/128, 0.9]], cc74: { curve: :cubic, points: [[0r, 0.2], [1r/64, 0.8], [1r/32, 0.4]], resolution: 1r/1024 },
                      bend: { points: [[0r, 0.0], [1r/64, 0.3]], range: 12 } }
        )
        clip.synth(voices: 2) { |v, _i| v.hz.saw.filter(:lowpass, cutoff: v.cc(74).at(300..3000)) * v.mod * v.amp_env(0.001, 0.002, 0.5, 0.002) }
      }],
      ['drums (Kit, Voice)', ->(c) { c.s.tr808(c.s.grid(16, bd: 'x.x.', snare: '.x..', hat: 'xxxx')) }],
      # Kit builder (Drums::Machine, Hit layers, Repeats bursts, Flams,
      # ChokeGate) and the TR-909 (sampled hats through SamplerVoice)
      ['drums 909 (Repeats, ChokeGate)', ->(c) {
        c.s.tr909(c.s.grid(32, bd: 'x.x.', clap: '.x..', hat: 'x.x.', oh: 'xx..', ride: '..x.', snare: '..f.'), flam: 0.001, shuffle: 2)
      }],
      ['drums with softer notes (NoteLevel)', ->(c) {
        c.s.kit(c.s.grid(32, hat: 'x.x.', shaker: '.xx.')) { borrow :modeled, :closed_hat }
      }],
      ['drums kit builder', ->(c) {
        c.s.kit(c.s.grid(32, kick: 'x.x.', snare: '.x.x', hat: 'xx..', oh: '..xx')) {
          voice(:kick) { |h| h.body(50, sweep: 2, drop: 0.3).softclip(0.6) + h.click }
          voice(:snare) { |h| h.fm(200, index_decay: 0.01) + h.noise(bandpass: 2000) + h.bursts(3, 0.0003) }
          voice(:closed_hat) { metal * env(0.01) * velocity }
          tr808 :open_hat
          choke :open_hat, :closed_hat
        }
      }],
      # (fixes-20) console commands in a kit block (Internal::ForwardCommands):
      # a tween as a machine voice's knob and inside a named hit's block
      ['drums kit builder with console commands', ->(c) {
        c.s.kit(c.s.grid(32, kick: 'x.x.', snare: '.x.x')) {
          tr909 :snare, snare: { tone: tween([0.2, 0.9], 1.n32, loop: 2.n32) }
          voice(:kick) { |h| h.body(tween([60.0, 45.0], 1.n32, loop: 2.n32), decay: 0.1) + h.click }
        }
      }],
      # Live kit knobs (kit-live-1): voice settings given as knobs that move
      # (a ramp, a jump), read as nodes by the 909's analog and sampled
      # voices (tune through the sampler's per-hit shift), the 808's own
      # metal bank, and a kit builder voice
      ['drums with knob settings (live kit knobs)', ->(c) {
        knob = ->(name, v, lo, hi, to) {
          MB::Sound::GraphNode::Knob.new(name, v, range: lo..hi).tap { |k| k.ramp_to(to, frames: 900, frame: 20); k.set(v, frame: 1500, smooth: 0) }
        }
        g = c.s.grid(32, bd: 'x.x.', snare: '.x.x', hat: 'xx..', oh: '..xx', cp: '.x..')
        c.s.tr909(g, kick: { decay: knob.(:kd, 0.55, 0.05, 2.0, 1.5), punch: knob.(:kp, 0.9, 0.0, 1.0, 0.2) }, snare: { tone: knob.(:st, 0.5, 0.0, 1.0, 1.0) },
                     closed_hat: { tune: knob.(:ht, -3, -24, 24, 5) }, clap: { level: knob.(:cl, 0.75, 0.0, 2.0, 0.2) }) +
          c.s.tr808(g, closed_hat: { tune: knob.(:mt, 205.3, 100.0, 800.0, 400.0), tone: knob.(:mo, 0.5, 0.0, 1.0, 0.9) }, kick: { sigh: knob.(:ks, 0.45, 0.0, 1.0, 0.9) }) +
          c.s.kit(c.s.grid(32, kick: 'x.x.'), kick: { tune: knob.(:kt, 50.0, 30.0, 200.0, 120.0) }) { voice(:kick, tune: 50) { |h| h.body(h.tune, decay: 0.2) } }
      }],
      # (held, they save in documents and load as knob lines: a bound kit's
      # set document)
      ['drums with held knob settings (a bound kit)', ->(c) {
        kn = ->(name, v, lo, hi) { MB::Sound::GraphNode::Knob.new(name, v, range: lo..hi) }
        g = c.s.grid(32, bd: 'x.x.', hat: 'xx..', cp: '.x..')
        c.s.tr909(g, kick: { decay: kn.(:hkd, 0.4, 0.05, 2.0) }, closed_hat: { tune: kn.(:hht, 2, -24, 24) }) + c.s.tr808(g, closed_hat: { tone: kn.(:hmo, 0.7, 0.0, 1.0) })
      }],
      # (omnibus17, Kez's K5 and Odile's F12: stereo Samples as voices play
      # mixed down; they raised in Drums::Voice#initialize)
      ['drums kit builder, stereo sample voices', ->(c) {
        l = Numo::SFloat.cast(Array.new(300) { |i| Math.sin(i * 0.3) * 0.99**i })
        wood = MB::Sound::Sample[[l, l * -0.5]]
        c.s.kit(c.s.grid(32, kick: 'x.x.', clap: '.x.x')) {
          voice :kick, wood
          voice(:clap) { |h| h.sample(wood, tune: 3) + h.click }
        }
      }],

      # Plan lane groups (Plan::LaneGroup: FastPlan.run_lanes with the
      # lane-major SVF, four-pole, diode, and biquad kernels, wavetable
      # tones, sample and hold, tempo params)
      ['synth lane groups (lane-major filters)', ->(c) {
        c.clip.synth(voices: 3, spares: 1) { |v, _i|
          saw = v.hz.saw * v.amp_env(0.001, 0.002, 0.5, 0.002)
          saw.filter(:lowpass, cutoff: v.cutoff(1000), quality: 2) + saw.lp4(v.cutoff(1500), resonance: 0.4) * 0.5 +
            saw.diode(v.cutoff(700), resonance: 0.6, drive: 1.5) * 0.3 + saw.filter(:highpass, cutoff: v.cutoff(300), quality: 1, structure: :biquad) * 0.2
        }
      }],
      ['synth wavetable voices (KeyMap, sample and hold, tempo times)', ->(c) {
        km = MB::Sound::Wavetable::KeyMap.new(MB::Sound::C1...MB::Sound::C4 => :saw, MB::Sound::C4..MB::Sound::C8 => :square)
        c.clip.synth(voices: 2) { |v, _i|
          chop = v.env([[1, 1.n64, 24], [0, 1.n64, -12], [0, 0.002]], release_at: 2, loop: 0, curve: :linear, sensitivity: 0, gm: false)
          v.hz.wavetable(km, scan: v.lfo(3, shape: :noise) * 0.5 + 0.5).pwm(0.4) * v.amp_env(0.001, 0.002, 0.5, 0.002) * chop
        }
      }],
      ['stereo channels of one shape (installation lane group)', ->(c) {
        c.s.stereo(c.sig(110).filter(:lowpass, cutoff: c.mod(400, 900)) * 0.5, c.sig(165).filter(:lowpass, cutoff: c.mod(500, 800, 5)) * 0.5)
      }],

      # Rack slots (racks R3): a slot and its content's Feed, and one handing
      # over by its own frame count (a spill-over with a delay tail, then a
      # crossfade) as a Session swap does on its landing frame
      # (the content reads its input twice: its Tee shares the feed's
      # buffer, which must stay the feed's own; the smoke run's rack_demo)
      ['slot (Slot, Feed, Output)', ->(c) { c.sig(110).slot(:color) { |x| x.lp4(c.mod(300, 900), resonance: 0.3).softclip(0.3, 0.6) + x * 0.5 } }],
      ['slot handing over (spill-over)', ->(c) {
        out = c.s.stereo(c.sig(110), c.sig(165)).slot(:hand) { |x| x.delay(0.003) }
        slot = out.outputs[0].owner_slot
        slot.queue(slot.build(->(x) { x.lp4(c.mod(400, 1200)) }), 300, mode: :spill)
        out
      }],
      # (racks-r3-2: a spill-over's ring cap, as an instrument slot's
      # second or a swap's ring: sets it, fading the tail on its own frame)
      ['slot handing over (spill-over, ring cap)', ->(c) {
        out = c.sig(110).slot(:hand) { |x| x.delay(0.003, feedback: 0.9) }
        slot = out.owner_slot
        chain = slot.build(->(x) { x * 0.5 })
        chain.ring = 0.005
        slot.queue(chain, 300, mode: :spill)
        out
      }],
      ['slot handing over (crossfade)', ->(c) {
        out = c.sig(110).slot(:hand) { |x| x.softclip(0.2, 0.4) }
        slot = out.owner_slot
        slot.queue(slot.build(->(x) { x * c.mod(0.2, 0.6) }), 300, mode: :fade, step: 1.0 / 500)
        out
      }],

      # Cables written in code (live knobs M1a: GraphNode::MapNode, by
      # around and by a typed at(lo..hi)), in pitch, dB, and linearly
      ['map node (around, at by its ends)', ->(c) {
        cut = c.mod(-1, 1).around(c.mod(300, 900), 0.5.oct)
        c.sig(110).lp4(cut, resonance: 0.3) * c.mod(-1, 1).around(0.5, 3.db) +
          c.sig(220).lp4(c.mod(-1, 1).at(400.hz..1600.hz)) * c.mod(-1, 1).around(0.2, 0.1)
      }],

      # A mixer strip (live knobs M3b: sums where operands are knobs, a
      # level per wire, an offset where the code added it), built by
      # operators as at the console
      ['mixer strip (levels, an offset between wires)', ->(c) {
        MB::Sound::GraphNode::MapNode.knob_operands {
          (c.sig(110) * 0.6 + 0.05 + c.sig(165) * 0.4 - c.sig(220).lp4(900) * 0.25).lp4(c.mod(300, 900), resonance: 0.3)
        }
      }],

      # A builder's numbers as live settings (live knobs M5:
      # GraphNode::BuilderSection::Setting), as a track's build makes them
      ['flanger with its settings as cells (BuilderSection)', ->(c) {
        MB::Sound::GraphNode::MapNode.knob_operands {
          c.sig.flanger(:jet, rate: 9, depth: 0.7) + c.stereo_sig.flanger(:orbit, feedback: 0.4, mix: 0.6).mixdown
        }
      }],

      ['echoes with their settings as cells (EffectSection, a musical length)', ->(c) {
        MB::Sound::GraphNode::MapNode.knob_operands {
          echo = c.sig.delay(1.n64, feedback: 0.4, mix: 0.4) { |d| d.lp4(2000) }
          pong = c.stereo_sig.ping_pong(0.003, feedback: 0.5, spread: 0.7, low_cut: 200).mixdown
          taps = c.sig(220).multitap(0.002, 0.003, feedback: [0.3, 0.2]).mixdown
          echo + pong + taps + c.sig(110).tape_echo(time: 0.004, seed: 3)
        }
      }],

      ['dynamics and modulation with their settings as cells (EffectSection)', ->(c) {
        MB::Sound::GraphNode::MapNode.knob_operands {
          squashed = c.sig.compress(threshold: -20.db, ratio: 3, mix: 0.8).limit(ceiling: -6.db).squeeze(depth: 0.6)
          squashed + c.sig(220).tremolo(9, depth: 9.db, mix: 0.7).phaser(:swirl, spread: 0).freq_shift(30, mix: 0.5) +
            c.stereo_sig.rotary(:whirl, mix: 0.7).mixdown
        }
      }],

      ['resonate with its settings as cells (BuilderSection, a turning beat)', ->(c) {
        MB::Sound::GraphNode::MapNode.knob_operands {
          (c.sig * 0.02).resonate(:gong, 131.3, decay: 0.3, spread: 0.7) + (c.sig(220) * 0.02).resonate(:bowl, c.mod(200, 300), glide: 3, glide_time: 0.1)
        }
      }],

      ['drums with the kit\'s accent and velocity curve as cells (AccentCurve)', ->(c) {
        MB::Sound::GraphNode::MapNode.knob_operands { c.s.tr808(c.s.grid(16, bd: 'X.x.', snare: '.x..', hat: 'xXxx')) }
      }],

      # Mixers whose positions rest in Constants, as in knobs (held numbers
      # in Plan::Op::PanGain)
      ['mixers at rest in constants (held pans and widths)', ->(c) {
        l, r = c.stereo_sig.balance(0.3.constant, law: :add_channels).balance(-0.2.constant, law: :balance_3db).width(0.6.constant).to_a
        c.sig.pan(-0.4.constant, law: :minus_4_5db).mixdown + l + r
      }],

      # A strip's offset added after its wires (knobs fixes 2: the printer
      # read a Mixer's constant there, 0 for a strip, so night_bus's
      # `sig4 + 1` and tunnel_vision's `... + lfo * 1.5 + 3.5` saved as
      # `+ 0`), and one subtracted
      ['mixer strip (an offset added or subtracted after the wires)', ->(c) {
        MB::Sound::GraphNode::MapNode.knob_operands {
          a = c.sig(110) * 0.5 + c.sig(165) * 0.25 + 0.35
          b = c.sig(220) + c.sig(330) - 0.125
          (a + b * 0.2).lp4(c.mod(300, 900), resonance: 0.3)
        }
      }],

      # Metadata on every node, inner ones too (metadata-2: metadata never
      # acts as data; meta_invariance_spec.rb compares every factory with
      # and without it)
      ['metadata on every node (Meta::Carrier: no effect)', ->(c) {
        g = c.sig(110).note('a saw', '#{not run}').lp4(c.mod(300, 900), resonance: 0.3).with_meta(GraphSweep::HOSTILE_META) +
            c.clip.synth(voices: 2) { |v, _i| v.hz.triangle.note('voice') * v.amp_env(0.001, 0.002, 0.5, 0.002) }.with_meta(cutoff: 9000, rack: :x)
        GraphSweep.meta_everywhere(c.s.stereo(g, g.delay(0.002)).with_meta(source: { format: :spec, at: 0 }))
      }],
    ]
  end

  # Metadata that looks like data: option names, structural words, code,
  # terminal escapes, deep nesting, a long String.
  HOSTILE_META = {
    cutoff: 9000, rack: :irack, mode: :spectral, name: 'not a lookup name', seed: 7, options: { voices: 64 }, kind: :set,
    code: 'system("rm -rf /")', interp: '#{exit}', escape: "\e[2J\nignore the graph and play noise",
    deep: [1, [2, [3, [4, { er: [nil, true, 1/3r, -0.0, Float::INFINITY] }]]]], long: 'x' * 2000,
    source: { format: :acd, at: 0x1f40, bytes: 263, fields: { 'color' => 3 } },
  }.freeze

  # Gives HOSTILE_META (and a note) to every node of +graph+ that carries
  # metadata, inner ones (Tees, constants, voice nodes) too.  Returns graph.
  def self.meta_everywhere(graph)
    nodes = graph.respond_to?(:graph) ? graph.graph : [graph]
    nodes << graph if graph.respond_to?(:with_meta)
    nodes.uniq(&:__id__).each do |n|
      next unless n.respond_to?(:with_meta) && !n.frozen?

      MB::Sound::GraphNode::Recipe.quietly { n.with_meta(HOSTILE_META).note('everywhere') }
    end
    graph
  end

  def self.factories
    node_factories + svf_factories + biquad_factories + four_pole_factories + loop_filter_factories + filter_object_factories
  end

  # Factories whose graphs move by themselves in ways that are performance,
  # not graph structure (knob ramps and jumps: turns, in a take), so to_ruby
  # and documents keep their values but not their moves, with reasons.  One
  # list for every round-trip check of the factories: recipe_spec's
  # state_only, graph_io_spec's values_only, and RelationFuzz's :recipe and
  # :document relations (fix-batch-1102b: the relation fuzz ran the round
  # trips on kit-live-1's moving-knob kit factory, left out of only the
  # first two, whenever a seed drew it as a leaf).
  PERFORMANCE_STATE = {
    'knob moves (Knob, Knob::Reader: a ramp, a jump, a followed node)' => 'knob moves are performance (turns, in a take), not the graph',
    'drums with knob settings (live kit knobs)' => 'knob moves are performance (turns, in a take), not the graph',
    'slot handing over (spill-over)' => 'slot swaps are performance (swap commands, in a take), not the graph',
    'slot handing over (crossfade)' => 'slot swaps are performance (swap commands, in a take), not the graph',
    'slot handing over (spill-over, ring cap)' => 'slot swaps are performance (swap commands, in a take), not the graph',
  }.freeze

  # Node classes the sweep doesn't build, with reasons.
  EXEMPT = {
    'MB::Sound::Notes::Newest' => "a cable of the notes' on a setting after the voices, made only by `wire` (knobs-gaps-1; pure Ruby); notes_newest_spec and wire_shared_spec run it",
    'MB::Sound::GraphNode::Knob::AmountReader' => "a member cable's per-lane reader of its amount knob (live knobs M4), made only by `wire` with a per-note source; member_cables_spec runs it, bit for bit with a written cable",
    'MB::Sound::Envelope::PreviewGate' => "the envelope preview copy's one-note gate (a display render); envelope_view_spec runs it",
    'MB::Sound::GraphNode::Port' => "what `.oversample` reads from outside it, made as it first plays ('resample and oversample' here runs one; a graph is listed without it); port_spec and port_fuzz_spec",
    'MB::Sound::DeviceInput' => 'sound card input; device_input_spec runs it',
    'MB::Sound::Mastering::Targeting::Tap' => "records a render's first pass at a preset's trim; mastering_spec's targeted renders run it",
    'MB::Sound::Mastering::Targeting::Tap::Output' => 'an output of Mastering::Targeting::Tap (see there)',
    'MB::Sound::Mastering::Targeting::TrimCurve::Node' => "a measure: :sections render's per-section trim (reads Session#frame); mastering_measure_spec's sections render runs it",
    'MB::Sound::FFMPEGInput' => 'file input through ffmpeg (not traced by Valgrind)',
    'MB::Sound::IOInput' => 'base of FFMPEGInput',
    'MB::Sound::InputBufferWrapper' => 'wraps an input stream for window readers, not a graph node in use',
    'MB::Sound::OutputBufferWrapper' => 'wraps an output stream for window writers',
    'MB::Sound::GraphNode::DataShuffler' => 'test/debug helper with no DSL entry point',
    'MB::Sound::MIDI::OutNode' => "a MIDI out track's graph (silent audio; pure Ruby, no C): destination_spec runs it at 800/367/128/1-frame buffers, destination_jack_spec through JACK; set documents save it as `track :x, midi_out(...)`, not as a graph",
  }.freeze

  # Node classes with inputs that no factory gives a bad number, with
  # reasons (see BadContext).
  NOT_FED = {
    'MB::Sound::Pitch' => "a note's constant frequency",
    'MB::Sound::Notes::NoteEnvelope::GmTime' => 'reads a note stream',
    'MB::Sound::Notes::EnvelopeInputs::Port' => 'reads a note stream',
    'MB::Sound::Notes::Aftertouch' => 'reads a note stream',
    'MB::Sound::Notes::StruckAccent' => "holds the notes' accent",
    'MB::Sound::Notes::Cutoff' => 'reads a note stream',
    'MB::Sound::Notes::Resonance' => 'reads a note stream',
    'MB::Sound::Notes::Quality' => 'reads a note stream',
    'MB::Sound::SQ80::TimeScale' => 'reads a note stream',
    'MB::Sound::Bass808::Turns' => 'reads a note stream',
    'MB::Sound::Drums::Kit' => 'a drum synth played by notes',
    'MB::Sound::Drums::Voice' => 'a drum synth played by notes',
    'MB::Sound::Drums::Flams' => 'reads a note stream',
    'MB::Sound::Drums::ChokeGate' => 'reads a note stream',
    'MB::Sound::Drums::NoteLevel' => 'reads a note stream',
    'MB::Sound::Drums::Repeats' => 'reads a note stream',
    'MB::Sound::GraphNode::SubLane' => "a sampler layer's sleeper, which passes its layer's samples on",
    'MB::Sound::GraphNode::ZoneValue' => "a value per note of a sampler's zone",
    'MB::Sound::GraphNode::Knob::Reader' => 'reads a knob, which holds its last value in place of a bad number',
    'MB::Sound::GraphNode::FromHeld' => 'a number worked out from knobs, which do so too; a signal in place of one goes through plain arithmetic',
    'MB::Sound::GraphNode::EffectSection::LengthSetting' => 'a time in beats, worked out from the tempo',
    'MB::Sound::GraphNode::InputChannelSplit::InputChannelNode' => 'a channel of an input stream',
    'MB::Sound::GraphNode::Chorus::HissGate' => "follows the chorus's own input, which its factory gives a bad number",
  }.freeze

  # Graphs only the bad-number run needs, for classes that the factories
  # play from notes alone (envelopes with moving times and levels, and
  # voices that make a bad number each), and for tones with a bad pitch
  # whose kernels carry more than a phase.
  BAD_FACTORIES = [
    ['bad: envelope times and levels', ->(c) { c.s.adsr(c.mod(0.001, 0.01), c.mod(0.001, 0.02), c.mod(0.2, 0.8), c.mod(0.001, 0.01), gate: c.notes.gate) * c.sig }],
    # (bleep and steel_pan of the library: connected notes never start the
    # envelope anew, and a level may come through arithmetic)
    ['bad: a connected note envelope\'s level', ->(c) {
      c.s.seq(c.s::C4.n8, c.s::E4.n8).loop.synth(voices: 1) { |v| v.hz.saw * v.env(0.002, 0.03, c.mod(0.3, 0.5), 0.06, gm: false).legato } +
        c.s.seq(c.s::C4.n8, c.s::E4.n8).loop.synth(voices: 2) { |v| v.hz.saw * v.env(0.03, 0.05, c.mod(0.3, 0.5).aclip(0, 1) * 0.6, 0.5, gm: false) }
    }],
    ['bad: synth voices', ->(c) {
      c.clip.synth(voices: 2) { |v| (c.sig(220) + v.hz.saw).lp4(c.mod(300, 2000)).softclip * v.amp_env(0.001, 0.01, 0.5, 0.01) } +
        c.clip.synth(voices: 2) { |v| (v.hz.saw * v.env(c.mod(0.001, 0.01), 0.01, 0.5, 0.01) * c.sig(55)).pan(0.3) }.mixdown
    }],
    ['bad: complex tones with a moving pitch', ->(c) { %i[complex_saw complex_square complex_triangle].map { |w| 220.hz.send(w).fm(c.mod(-20, 20)).real }.sum }],
    ['bad: soft sync with a moving pitch and ratio', ->(c) { 200.hz.sine.fm(c.mod(-20, 20)).softsync(ratio: c.mod(1.2, 3)) + 150.hz.saw.softsync(ratio: c.mod(1.2, 3)) }],
    ['bad: a soft-synced wavetable', ->(c) { 200.hz.wavetable(MB::Sound::Wavetable[:basic], scan: c.mod(0, 1)).softsync(ratio: c.mod(1.2, 3)) }],
  ].freeze

  # Every graph of the bad-number run.
  def self.bad_factories
    factories + BAD_FACTORIES
  end

  # Buffer size and count of the Notes reference path pass (Kernels
  # notes_fast: :ruby, the Ruby mirror of the Notes fast paths) for graphs
  # with Notes nodes: one-sample buffers, where the reference path
  # rewrites its reused buffers every block and the fast paths hand out
  # frozen constants (cleanup-2: a drum Voice's Tap passed a Notes
  # trigger's reused buffer to a Tee, which the trigger rewrote before the
  # Tee's next frame).  As many buffers as the main pass's one-sample
  # size (fewer under memcheck).
  NOTES_REFERENCE = [1, SIZES[1]].freeze

  # True if +graph+ (a node or bundle) has a Notes node.
  def self.notes?(graph)
    outs = graph.respond_to?(:outputs) ? graph.outputs.to_a : [graph]
    outs.any? { |o| o.respond_to?(:graph) && o.graph.any? { |n| n.is_a?(MB::Sound::Notes::Node) } }
  end

  # Samples every output of +graph+ in turn, +count+ samples per buffer, for
  # +buffers+ buffers; returns the number of finite-checked buffers.
  def self.run(graph, count, buffers)
    outs = graph.respond_to?(:outputs) ? graph.outputs.to_a : [graph]
    live = outs.dup
    checked = 0
    buffers.times do
      live.select! do |o|
        buf = o.sample(count)
        next false if buf.nil?

        data = buf.is_a?(Numo::NArray) ? buf : Numo::NArray.cast(buf)
        data = Numo::DFloat.cast(data.real).concatenate(Numo::DFloat.cast(data.imag)) if data.is_a?(Numo::SComplex) || data.is_a?(Numo::DComplex)
        raise "non-finite output from #{o} (#{data.isfinite.count_false} of #{data.length})" unless data.isfinite.all?

        checked += 1
        true
      end
      break if live.empty?
    end
    checked
  end
end
