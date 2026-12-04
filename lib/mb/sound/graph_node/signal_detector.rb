module MB
  module Sound
    module GraphNode
      # Signal events as signals: one analysis node that finds moments in
      # the shape of a waveform (SignalEvents::Detector: zero crossings,
      # half-cycle peaks, turning points, the fastest point of each swing,
      # level crossings, excursions past a limit, onsets) and turns them
      # into named outputs the rest of mb-sound can play: impulses and
      # triggers (height = velocity, like #dust), gates, a flip-flop,
      # counters and dividers, period and frequency, a phase ramp locked to
      # the input, sync pulses, notes, and the input itself, delayed to
      # match.  Every output runs on one clock: an event at input sample i
      # appears at output sample i + #latency, and #delayed is the input
      # delayed by as much.
      #
      # Make one with GraphNode#detect (see SignalEventMethods) and take
      # its outputs by name; each name gives the same output node every
      # time (consumers branch it through a Tee as usual):
      #
      #     ev = bass.detect(hysteresis: -40.db)
      #     ev.up                  # an impulse at every upward zero crossing
      #     ev.peak                # one impulse per positive half-cycle, at its peak, height = the peak
      #     ev.flip                # a +-1 square at half the input's frequency (an octave divider)
      #     ev.onset(0.2)          # one impulse per hit (drums)
      #     ev.delayed             # the input, delayed by ev.latency samples (alias #dry)
      #
      # Latency and late events: +lookahead+ (50 ms by default, enough for
      # the peak of a 20 Hz half-cycle) is the latency of every output; an
      # event known more than that after its sample is placed on the
      # sample where it became known instead and counted in #late_events
      # (with a lookahead of 0, zero crossings without hysteresis are
      # exact, turning points a sample late, and half-cycle peaks a
      # quarter cycle late).  Band-limited impulses (+impulse:
      # :bandlimited+) add BANDLIMIT_HALF_WIDTH + 1 samples for the left
      # half of their windowed sinc.
      #
      # Stereo: a bundle (or any multichannel input) gets one detector per
      # channel and every event output is a Channels bundle; give a mono
      # +detect:+ signal (e.g. `detect: sig.mono`) to link the channels.
      class SignalDetector
        include MultiOutput
        include SampleRateHelper
        # (detector state, pending impulses, and delay lines)
        node_traits memory: :short, fresh: 'detector state and pending events start fresh on a rebuild, like a new listen to the input'

        # Half the width of the windowed sinc of a band-limited impulse,
        # in samples (the sinc spans 2 * BANDLIMIT_HALF_WIDTH + 1 samples).
        BANDLIMIT_HALF_WIDTH = 8

        # The band-limited impulse's cutoff as a fraction of the Nyquist
        # frequency (a little below it, so the windowed sinc's transition
        # band stays mostly below Nyquist).
        BANDLIMIT_CUTOFF = 0.9

        # Impulse styles (see #initialize).
        IMPULSES = %i[sample bandlimited].freeze

        # Event heights (see #initialize): :values (each kind's own, see
        # #initialize), :unit, or an attribute (SignalEvents::ATTRIBUTES,
        # scaled so a full-scale 100 Hz sine gives 1).
        HEIGHTS = %i[values unit amplitude slope accel swing].freeze

        # The input channels (sampler branches).
        attr_reader :inputs

        # The detection channels (sampler branches; the inputs unless
        # +detect:+ was given).
        attr_reader :detects

        # The latency of every output, in samples (an Integer).
        attr_reader :latency

        # The lookahead in samples (the latency without the sinc).
        attr_reader :lookahead_samples

        # The settings, as given to #initialize.
        attr_reader :hysteresis, :holdoff, :lookahead, :impulse, :heights

        # The number of events placed later than their exact time (see the
        # class comment), per detection channel.
        attr_reader :late_events

        # The name of the node (see #named).
        attr_reader :graph_node_name

        # Creates an event detector for +inputs+ (an Array of one node per
        # channel).  Options, as for SignalEventMethods#detect:
        #
        # +:lookahead+ - Latency added to every output so that late-known
        #                events (half-cycle peaks, turns, crossings
        #                confirmed by hysteresis) land on their exact sample
        #                (a length; default 50 ms).
        # +:hysteresis+ - How far past a level the detection signal must go
        #                 before a crossing counts (a linear amount or
        #                 Decibels; default -60.db).  Also the size of the
        #                 wiggles that turning points ignore.
        # +:holdoff+ - The shortest time between two events of one kind (a
        #              length; default 0; the state follows the signal
        #              inside it).
        # +:detect+ - The detection signal (a node, or a bundle with one
        #             channel per input channel; default: the inputs).
        # +:impulse+ - :sample (one-sample impulses on each event's sample;
        #              the default) or :bandlimited (a windowed sinc
        #              centered on the event's fractional time, so dense
        #              fast trains stay clean).
        # +:heights+ - :values (default: crossings and level crossings 1,
        #              peaks and troughs their magnitude, turns and
        #              mid-travel half the travel, limits and onsets the
        #              largest magnitude), :unit (every impulse 1), or
        #              an attribute (:amplitude, :slope, :accel, :swing).
        def initialize(inputs, detect: nil, hysteresis: SignalEvents::Detector::HYSTERESIS, holdoff: 0, lookahead: SignalEvents::LOOKAHEAD,
                       impulse: :sample, heights: :values, source: nil)
          inputs = Array(inputs).flat_map { |i| i.respond_to?(:outputs) ? i.outputs : [i] }
          raise ArgumentError, 'Signal events need an input' if inputs.empty?
          inputs.each do |i|
            raise ArgumentError, "Signal event inputs must be graph nodes (got #{i.inspect})" unless i.respond_to?(:sample)
          end
          raise ArgumentError, "Unknown impulse style #{impulse.inspect} (use #{IMPULSES.map(&:inspect).join(' or ')})" unless IMPULSES.include?(impulse)
          unless HEIGHTS.include?(heights)
            raise ArgumentError, "Unknown heights #{heights.inspect} (use #{HEIGHTS.map(&:inspect).join(', ')})"
          end

          @graph_node_name = nil
          @named = false
          @sample_rate = inputs[0].sample_rate.to_f
          @input_nodes = inputs.freeze
          @inputs = inputs.map(&:get_sampler).freeze

          if detect
            detects = detect.respond_to?(:outputs) ? detect.outputs : [detect]
            detects.each do |d|
              raise ArgumentError, "detect: must be a graph node or bundle (got #{d.inspect})" unless d.respond_to?(:sample)
            end
            unless detects.length == 1 || detects.length == @inputs.length
              raise ArgumentError, "detect: has #{detects.length} channels for #{@inputs.length} input channels (give 1 or #{@inputs.length})"
            end
            @detect_nodes = detects.freeze
            @detects = detects.map(&:get_sampler).freeze
            @detect_given = true
          else
            @detect_nodes = @input_nodes
            @detects = @inputs
            @detect_given = false
          end

          @hysteresis = hysteresis
          @holdoff = holdoff
          @lookahead = lookahead
          @impulse = impulse
          @heights = heights

          @hyst = MB::Sound::Decibels.gain_of(GraphNode.build_setting(hysteresis), 'hysteresis', zero: true, above_one: true).to_f
          @holdoff_samples = MB::Sound::Length.samples(holdoff, sample_rate: @sample_rate).to_f
          raise ArgumentError, "holdoff must not be negative (got #{holdoff.inspect})" if @holdoff_samples < 0
          la = MB::Sound::Length.samples(lookahead, sample_rate: @sample_rate).to_f
          raise ArgumentError, "lookahead must not be negative (got #{lookahead.inspect})" if la < 0
          @lookahead_samples = la.ceil
          @latency = @lookahead_samples + (impulse == :bandlimited ? BANDLIMIT_HALF_WIDTH + 1 : 0)
          @height_attr, @height_scale = HEIGHTS.first(2).include?(heights) ? [nil, 1.0] : SignalEvents.attribute(heights, nil, 'heights')
          @unit_heights = heights == :unit

          @channels = @detects.length
          @sinks = Array.new(@channels) { |ch| ChannelSink.new(self, ch) }
          @detectors = Array.new(@channels) { |ch|
            SignalEvents::Detector.new(
              @sinks[ch], hysteresis: @hyst, holdoff: @holdoff_samples,
              window: @lookahead_samples > 2 ? @lookahead_samples - 2 : nil, sample_rate: @sample_rate,
            )
          }
          @late_events = Array.new(@channels, 0)
          @current_detector = nil

          # Outputs by key ([name, *args]), each an Output or a Channels of
          # per-channel Outputs; @all_outputs lists every Output in creation
          # order (the order #outputs gives)
          @output_map = {}
          @all_outputs = []
          @event_outputs = []
          @delayed_outputs = []

          # The frame clock (absolute sample indices of the output timeline)
          @frame_start = 0
          @frame_end = 0
          @frame_length = 0
          @started = false
          @ended = false
          @tail_left = nil
          @input_end = nil
          @subscriptions = nil
          @pad = nil
        end

        # Sets the name shown for the detector in graphs.
        def named(name)
          @graph_node_name = name&.to_s
          @named = true
          self
        end

        # True if a name was given with #named.
        def named?
          @named
        end

        # MultiOutput: the outputs made so far, in the order they were first
        # asked for (outputs are made on demand by name).
        def outputs
          @all_outputs.dup
        end

        # The number of detection channels.
        def detection_channels
          @channels
        end

        # The upstream nodes (Traversable).
        def sources
          s = {}
          @inputs.each_with_index { |i, idx| s[@inputs.length == 1 ? :input : :"input_#{idx + 1}"] = i }
          if @detect_given
            @detects.each_with_index { |d, idx| s[@detects.length == 1 ? :detect : :"detect_#{idx + 1}"] = d }
          end
          s
        end

        def to_s
          @graph_node_name || "Signal detector (#{@latency} samples latency)"
        end

        # --- Outputs (each name returns the same node every time) ---

        # Impulses at upward zero crossings.
        def up = impulse_output(:up, [:up])

        # Impulses at downward zero crossings.
        def down = impulse_output(:down, [:down])

        # Impulses at every zero crossing.
        def both = impulse_output(:both, [:up, :down])
        alias crossings both

        # One impulse per positive half-cycle, at its largest sample
        # (height: the peak value).
        def peak = impulse_output(:peak, [:peak])

        # One impulse per negative half-cycle, at its smallest sample
        # (height: the trough's magnitude).
        def trough = impulse_output(:trough, [:trough])

        # Peaks and troughs together.
        def extremes = impulse_output(:extremes, [:peak, :trough])

        # Impulses at local maxima: every turn from rising to falling by more
        # than the hysteresis (height: half the travel since the last turn).
        def local_peak = impulse_output(:local_peak, [:local_peak])

        # Impulses at local minima (height: half the travel).
        def local_trough = impulse_output(:local_trough, [:local_trough])

        # Every change of direction (local peaks and troughs).
        def turns = impulse_output(:turns, [:local_peak, :local_trough])

        # Impulses at the fastest point of every rising and falling swing
        # between turns (the midpoint of travel; height: half the travel).
        def mid = impulse_output(:mid, [:mid_up, :mid_down])

        # Impulses at the fastest point of rising swings only.
        def mid_up = impulse_output(:mid_up, [:mid_up])

        # Impulses at the fastest point of falling swings only.
        def mid_down = impulse_output(:mid_down, [:mid_down])

        # Impulses where the detection signal crosses +level+ (a number or
        # Decibels) going +direction+ (:up, :down, or :both), with the
        # detector's hysteresis around the level.  Levels must be asked for
        # before the graph starts.
        def level(level, direction = :up)
          lv = level_value(level, 'level')
          keys = add_level(lv)
          kinds = { up: [keys.up_key], down: [keys.down_key], both: [keys.up_key, keys.down_key] }.fetch(direction) {
            raise ArgumentError, "Level crossing direction must be :up, :down, or :both (got #{direction.inspect})"
          }
          impulse_output([:level, lv, direction], kinds)
        end

        # A gate: 1 from each upward crossing of +level+ to the next downward
        # one, else 0.
        def above(level)
          lv = level_value(level, 'level')
          keys = add_level(lv)
          make_output([:above, lv]) { |ch| StepOutput.new(self, ch, :gate, [keys.up_key, keys.down_key], on: keys.up_key) }
        end

        # Impulses where the signal goes past +level+ (+side+ :above),
        # -+level+ (:below), or either (:both, the default), each excursion
        # once (height: the largest magnitude, within the lookahead): the
        # cone bottoming out, clipping.  Limits must be asked for before the
        # graph starts.
        def limit(level, side = :both)
          l = add_limit(level_value(level, 'limit'))
          kinds = { above: [l.above_key], below: [l.below_key], both: [l.above_key, l.below_key] }.fetch(side) {
            raise ArgumentError, "A limit's side must be :above, :below, or :both (got #{side.inspect})"
          }
          impulse_output([:limit, l.level, side], kinds)
        end

        # A gate: 1 while the signal is past +level+ (+side+ :above), past
        # -+level+ (:below), or past either (:both), until it comes back by
        # the hysteresis.
        def past(level, side = :both)
          l = add_limit(level_value(level, 'limit'))
          kinds = { above: [l.above_key, l.above_end_key], below: [l.below_key, l.below_end_key],
                    both: [l.above_key, l.above_end_key, l.below_key, l.below_end_key] }.fetch(side) {
            raise ArgumentError, "A limit's side must be :above, :below, or :both (got #{side.inspect})"
          }
          make_output([:past, l.level, side]) { |ch| StepOutput.new(self, ch, :excursion, kinds) }
        end

        # One impulse per hit: the signal's magnitude crossing +level+ (a
        # number or Decibels) while armed, re-armed once it has stayed under
        # the level for +hold+ (a length; the hit is over) or when a
        # half-cycle jumps +jump+ (a ratio or Decibels) above the quietest
        # since the hit began to decay (a new hit over the last one's ring).
        # Height: the hit's peak magnitude.  For drums: one event per kick,
        # where a level crossing with a holdoff retriggers on a long kick's
        # body.  Onsets must be asked for before the graph starts.
        #
        #     ev = brk.detect(detect: brk.lp(110))
        #     play ev.dry + ev.onset(0.15).ping(50, decay: 0.4)
        def onset(level = 0.1, jump: SignalEvents::ONSET_JUMP, hold: SignalEvents::ONSET_HOLD)
          lv = level_value(level, 'onset level')
          j = SignalEvents.ratio(jump, 'An onset jump')
          h = MB::Sound::Length.samples(hold, sample_rate: @sample_rate).round
          o = add_onset(lv, j, h)
          impulse_output([:onset, lv], [o.key])
        end
        alias onsets onset

        # A gate: 1 during positive half-cycles (from each upward zero
        # crossing to the next downward one), else 0.
        def gate
          make_output([:gate]) { |ch| StepOutput.new(self, ch, :gate, [:up, :down], on: :up) }
        end

        # A flip-flop: 0 until the first upward crossing, then +1 and -1 in
        # turn at each one: a square at half the input's frequency (the
        # octave divider of a Boss OC-2).
        def flip = divide(2)

        # A square (+1/-1, 0 before the first upward crossing) at 1/+n+ of
        # the input's frequency: high for the first half of every +n+
        # upward crossings.
        def divide(n)
          n = Integer(n)
          raise ArgumentError, "divide needs a count of 2 or more (got #{n})" if n < 2
          make_output([:divide, n]) { |ch| StepOutput.new(self, ch, [:divide, n], [:up]) }
        end

        # The number of upward crossings so far, or that count modulo +n+
        # (a staircase for round robins and sequencing).
        def count(n = nil)
          n = Integer(n) unless n.nil?
          raise ArgumentError, "count needs a modulus of 1 or more (got #{n})" if n && n < 1
          make_output([:count, n]) { |ch| StepOutput.new(self, ch, [:count, n], [:up]) }
        end

        # The time between the last two upward crossings, in seconds (0
        # until there have been two).
        def period
          make_output([:period]) { |ch| StepOutput.new(self, ch, :period, [:up]) }
        end

        # The frequency of the last cycle in Hz (1 / #period; 0 until there
        # have been two upward crossings): a crossing-rate follower, for
        # clean signals or a lowpassed +detect:+ copy (see #pitch for
        # voices and other signals with harmonics).
        def hz
          make_output([:hz]) { |ch| StepOutput.new(self, ch, :hz, [:up]) }
        end
        alias frequency hz

        # A pitch follower in Hz, measured over several crossings (see
        # SignalEvents::PitchFollower): the period back to the last upward
        # crossing that looks like this one (slope and trough), the median
        # of the last three; 0 until one matched.  It follows voices and
        # signals rich in harmonics, where #hz jumps by octaves.
        #
        #     ev = voice.detect(hysteresis: 0.01)
        #     play ev.dry + (ev.pitch.smooth(20.ms) * 2).tone.sine * 0.3     # a sine an octave up
        def pitch
          make_output([:pitch]) { |ch| StepOutput.new(self, ch, :pitch, [:up]) }
        end

        # The magnitude of the last half-cycle's peak or trough (0 before
        # the first).
        def amplitude
          make_output([:amplitude]) { |ch| StepOutput.new(self, ch, :amplitude, [:peak, :trough]) }
        end

        # A phase ramp from 0 to 1 that restarts at every upward crossing
        # (at its fractional time) and rises at the rate of the last
        # measured cycle, wrapping if the next crossing is late: a phasor
        # locked to the input (#phase_table, #wavetable).
        def phase
          make_output([:phase]) { |ch| PhaseOutput.new(self, ch) }
        end

        # Sync pulses at upward crossings in Tone#sync's form: a value v on a
        # sample means the crossing was 1 - v samples before it, so a synced
        # oscillator restarts at the exact fractional time
        # (`(ev.hz * 2).tone.ramp.sync(ev.sync)`).
        def sync
          make_output([:sync]) { |ch| SyncOutput.new(self, ch, [:up]) }
        end

        # The input, delayed by #latency samples (aligned with every event
        # output).  One channel per input channel.
        def delayed
          key = [:delayed]
          return @output_map[key] if @output_map.key?(key)
          outs = @inputs.each_index.map { |idx| DelayedOutput.new(self, idx, :input) }
          register(key, outs)
        end
        alias dry delayed

        # The detection signal, delayed by #latency samples.
        def detected
          key = [:detected]
          return @output_map[key] if @output_map.key?(key)
          outs = @detects.each_index.map { |idx| DelayedOutput.new(self, idx, :detect) }
          register(key, outs)
        end

        # The events of +kinds+ (SignalEvents::KINDS) as notes: a
        # SignalEvents::EventStream (a MIDI::Stream: play it on a kit, a
        # sampler, a synth, transform it, capture it with #clip), on this
        # detector's clock (its #dry is #delayed).  It reads the detection
        # signal through its own Detector with this one's settings (the
        # mix of the detection channels, for several).
        #
        # Options:
        # - +level+: the level of level kinds (:level, :above, :below,
        #   :limit, :onset; a number or Decibels), with +jump+ and +hold+
        #   for onsets (see #onset).
        # - +notes+: a Hash of kind (or group) => note (`peak: C2, mid:
        #   D2`), or +note+: one note for every kind; :pitch plays each
        #   event at the detected frequency (fractional notes; measured
        #   over several crossings, see #pitch).  General MIDI drums by default
        #   (SignalEvents::NOTES: kicks on onsets and peaks).
        # - +velocity+: the attribute velocity comes from (:amplitude,
        #   :slope, :accel, :swing, :value, :hz, or a fixed number) and
        #   +scale+ the attribute value that gives velocity 1 (clamped);
        #   +pressure+/+pressure_scale+ the same for a poly pressure event
        #   sent with each note (`v.poly_pressure(smooth: false)`).
        # - +length+: note length (30 ms by default; :next holds each note
        #   until the next of its kind); +channel+ (from 1).
        #
        #     ev = bass.detect
        #     play ev.dry + kit(:acoustic).(ev.notes(:peak))           # a kick on every peak
        #     riff = ev.notes(:extremes).clip(2)                       # two bars of peaks and troughs as a clip
        def notes(*kinds, level: 0.5, jump: SignalEvents::ONSET_JUMP, hold: SignalEvents::ONSET_HOLD, **options)
          base = SignalEvents.kinds_of(kinds)
          signal = @detect_nodes.length == 1 ? @detect_nodes[0] : Channels.new(@detect_nodes.map(&:get_sampler)).mono
          detector = { hysteresis: @hyst, holdoff: @holdoff, level: level, jump: jump, hold: hold }
          source = SignalEvents::NoteSource.new(signal, base, latency: @latency, detector: detector, **options)
          SignalEvents::EventStream.new(source, delayed)
        end

        # --- Internals (outputs and detectors call these) ---

        # The frame protocol: the first output to read a new frame advances
        # every output by +count+ samples; the others read the frame already
        # made.  Returns +output+'s buffer for the frame, or nil once the
        # detector has ended.
        def sample_for(output, count)
          if output.read_pos == @frame_end
            return nil if @ended && @frame_start == @frame_end
            advance(count)
            return nil if @frame_length == 0
          elsif output.read_pos != @frame_start
            # (an output that skipped frames: it rejoins at this one)
            output.read_pos = @frame_start
          end

          if count != @frame_length && !(@tail_left && count > @frame_length)
            raise ArgumentError, "Signal event outputs must be read with the same count in one frame (got #{count} after #{@frame_length})"
          end

          output.read_pos = @frame_end
          output.buffer
        end

        # Places an event found by channel +ch+'s detector (see
        # SignalEvents::Detector for the arguments).  Called by the
        # channel's sink.
        def event(ch, kind, n, idx, t, value, amplitude, slope, accel)
          outs = @subscriptions[ch][kind]
          return if outs.nil?

          height = if @unit_heights
            1.0
          elsif @height_attr
            v = case @height_attr
                when :amplitude then amplitude
                when :slope then slope
                when :accel then accel
                when :swing then @detectors[ch].last_swing
                end
            v.abs / @height_scale
          else
            default_height(kind, value, amplitude)
          end

          late = false
          outs.each { |o| late = true if o.add_event(kind, n, idx, t, height, amplitude, slope) }
          @late_events[ch] += 1 if late
        end

        # Forwards one detection channel's events to its owner (see
        # SignalEvents::Detector).
        class ChannelSink
          def initialize(owner, ch)
            @owner = owner
            @ch = ch
          end

          def signal_event(kind, n, idx, t, value, amplitude, slope, accel)
            @owner.event(@ch, kind, n, idx, t, value, amplitude, slope, accel)
          end
        end

        private

        # The impulse height of each kind with heights: :values.
        def default_height(kind, value, amplitude)
          case SignalEvents.base_kind(kind)
          when :up, :down, :level_up, :level_down then 1.0
          when :peak, :trough then value.abs
          else amplitude
          end
        end

        def level_value(level, what)
          # (a param or knob is read once, while the graph builds)
          level = GraphNode.build_setting(level)
          if level.is_a?(MB::Sound::Decibels)
            level.to_f
          elsif level.is_a?(Numeric) && level.real?
            level.to_f
          else
            raise ArgumentError, "A #{what} must be a number or Decibels (got #{level.inspect})"
          end
        end

        def add_level(lv)
          unless @detectors[0].level?(lv)
            raise ArgumentError, "Add level outputs before the graph starts (level #{lv})" if @started
          end
          @detectors.map { |d| d.add_level(lv) }[0]
        end

        def add_limit(lv)
          raise ArgumentError, "A limit must be above 0 (got #{lv})" unless lv > 0
          if @started && @output_map.keys.none? { |k| (k[0] == :limit || k[0] == :past) && k[1] == lv }
            raise ArgumentError, "Add limit outputs before the graph starts (limit #{lv})"
          end
          @detectors.map { |d| d.add_limit(lv) }[0]
        end

        def add_onset(lv, jump, hold)
          if @started && !@output_map.key?([:onset, lv])
            raise ArgumentError, "Add onset outputs before the graph starts (onset #{lv})"
          end
          @detectors.map { |d| d.add_onset(lv, jump: jump, hold: hold) }[0]
        end

        def impulse_output(key, kinds)
          key = Array(key)
          make_output(key) { |ch| ImpulseOutput.new(self, ch, kinds) }
        end

        # One output per detection channel, made by the block, memoized by
        # +key+; a Channels bundle for several channels.
        def make_output(key)
          return @output_map[key] if @output_map.key?(key)
          outs = Array.new(@channels) { |ch| yield ch }
          register(key, outs)
        end

        def register(key, outs)
          outs.each do |o|
            o.read_pos = @frame_end
            @all_outputs << o
            if o.is_a?(DelayedOutput)
              @delayed_outputs << o
            else
              @event_outputs << o
            end
          end
          @subscriptions = nil
          @output_map[key] = outs.length == 1 ? outs[0] : Channels.new(outs)
        end

        # Event kind => outputs, per channel; turning points tracked only
        # when an output listens to them.
        def build_subscriptions
          @subscriptions = Array.new(@channels) { {} }
          @event_outputs.each do |o|
            o.kinds.each { |k| (@subscriptions[o.channel][k] ||= []) << o }
          end
          @detectors.each_with_index do |d, ch|
            d.turns = @subscriptions[ch].keys.any? { |k| SignalEvents::TURN_KINDS.include?(k) }
          end
        end

        # Reads +count+ samples of input, runs the detectors, and renders
        # every output's buffer for the frame.
        def advance(count)
          @started = true
          build_subscriptions if @subscriptions.nil?

          start = @frame_end
          length = count
          xs = nil
          ds = nil

          if @tail_left.nil?
            xs = @inputs.map { |i| i.sample(count) }
            ds = @detect_given ? @detects.map { |d| d.sample(count) } : xs
            got = count
            xs.each { |b| got = [got, b ? b.length : 0].min }
            ds.each { |b| got = [got, b ? b.length : 0].min } if @detect_given
            if got < count
              # The input ended: ring out the latency (and the last sinc
              # tails), then end
              @tail_left = @latency + (@impulse == :bandlimited ? BANDLIMIT_HALF_WIDTH : 0)
              @input_end = start + got
            end
          end

          if @tail_left
            valid = [@input_end - start, 0].max
            length = [count, valid + @tail_left].min
            @tail_left -= length - valid
            if length <= 0
              @ended = true
              @frame_start = @frame_end
              @frame_length = 0
              return
            end
            xs = (xs || Array.new(@inputs.length)).map { |b| padded(b, valid, length) }
            ds = @detect_given ? (ds || Array.new(@detects.length)).map { |b| padded(b, valid, length) } : xs
            @ended = true if @tail_left <= 0
          end

          @frame_start = start
          @frame_end = start + length
          @frame_length = length

          detect_length = @input_end ? [@input_end - start, 0].max : length
          detect_length = length if detect_length > length
          ds.each_with_index do |d, ch|
            det = @detectors[ch]
            det.run(d, detect_length) if detect_length > 0
            det.finish if @input_end && start + length >= @input_end
          end

          @event_outputs.each { |o| o.render(start, length) }
          @delayed_outputs.each { |o| o.render_delayed(o.source == :input ? xs[o.channel] : ds[o.channel], length) }
        end

        # +buf+'s first +valid+ samples, then zeros to +length+.
        def padded(buf, valid, length)
          out = Numo::SFloat.zeros(length)
          out[0...valid] = buf[0...valid] if valid > 0 && buf
          out
        end

        # Shared by every output: the owner, channel, frame position, and
        # buffer.
        class Output
          include GraphNode
          include NodeOutput
          node_traits memory: :none

          # The detection channel this output follows.
          attr_reader :channel

          # The event kinds this output listens to.
          attr_reader :kinds

          # The output position the reader has reached (for the owner's
          # frame protocol).
          attr_accessor :read_pos

          # The output buffer of the current frame.
          attr_reader :buffer

          # +index+ is the detection channel (from 0) this output follows.
          def initialize(owner, index, kinds)
            @owner = owner
            @channel = index
            @kinds = kinds.freeze
            @read_pos = 0
            @buffer = nil
            @latency = owner.latency
            @graph_node_name = nil
          end

          def sample(count)
            @owner.sample_for(self, count)
          end

          def sample_rate
            @owner.sample_rate
          end

          def sample_rate=(rate)
            @owner.sample_rate = rate
            self
          end
          alias at_rate sample_rate=

          def sources
            { detector: @owner }
          end

          private

          def frame_buffer(length)
            @buffer = Numo::SFloat.zeros(length) if @buffer.nil? || @buffer.length != length
            @buffer
          end

          def kind_name(k)
            k.is_a?(Array) ? "#{k[0]} #{k[1]}" : k.to_s
          end
        end

        # Impulses (one sample or band-limited) at the events of its kinds,
        # accumulated in a ring of absolute output positions.
        class ImpulseOutput < Output
          def initialize(owner, index, kinds)
            super
            @bandlimited = owner.impulse == :bandlimited
            @ring = Numo::DFloat.zeros(256)
            @mask = 255
            @base = 0     # (the next output position to render)
            @last = -1    # (the last position holding anything)
          end

          def to_s
            "Events #{@kinds.map { |k| kind_name(k) }.join('+')}"
          end

          # Adds an event (see SignalDetector#event); true if it was late.
          def add_event(_kind, n, idx, t, height, _amplitude, _slope)
            if @bandlimited
              w = BANDLIMIT_HALF_WIDTH
              c = t + @latency
              late = c - w < n
              c = (n + w).to_f if late
              add_sinc(c, height)
            else
              pos = idx + @latency
              late = pos < n
              pos = n if late
              add_at(pos, height)
            end
            late
          end

          def render(_start, length)
            buf = frame_buffer(length)
            if @last < @base
              BufferHelper.zero(buf)
            else
              ensure_room(length)
              cap = @ring.length
              pos = @base & @mask
              if pos + length <= cap
                buf[0...length] = @ring[pos...(pos + length)]
                BufferHelper.fill(@ring, 0, pos, pos + length)
              else
                first = cap - pos
                buf[0...first] = @ring[pos...cap]
                BufferHelper.fill(@ring, 0, pos, cap)
                buf[first...length] = @ring[0...(length - first)]
                BufferHelper.fill(@ring, 0, 0, length - first)
              end
            end
            @base += length
            buf
          end

          private

          # Grows the ring to hold positions @base...(@base + need).
          def ensure_room(need)
            cap = @ring.length
            return if need <= cap
            new_cap = cap
            new_cap <<= 1 while new_cap < need
            grown = Numo::DFloat.zeros(new_cap)
            cap.times do |i|
              p = @base + i
              grown[p & (new_cap - 1)] = @ring[p & @mask]
            end
            @ring = grown
            @mask = new_cap - 1
          end

          def add_at(pos, height)
            ensure_room(pos - @base + 1)
            k = pos & @mask
            @ring[k] = @ring[k] + height
            @last = pos if pos > @last
          end

          # A Blackman-windowed sinc centered at +c+ (absolute output
          # position), normalized so its samples sum to +height+.
          def add_sinc(c, height)
            w = BANDLIMIT_HALF_WIDTH
            fc = BANDLIMIT_CUTOFF
            first = (c - w).ceil
            last = (c + w).floor
            ensure_room(last - @base + 1)
            # (two passes: the sum, then the scaled taps; no Array)
            sum = 0.0
            k = first
            while k <= last
              sum += tap(k - c, w, fc)
              k += 1
            end
            scale = height / sum
            k = first
            while k <= last
              m = k & @mask
              @ring[m] = @ring[m] + tap(k - c, w, fc) * scale
              k += 1
            end
            @last = last if last > @last
          end

          def tap(x, w, fc)
            s = x == 0 ? fc : Math.sin(Math::PI * fc * x) / (Math::PI * x)
            u = (x + w) / (2.0 * w)
            s * (0.42 - 0.5 * Math.cos(2 * Math::PI * u) + 0.08 * Math.cos(4 * Math::PI * u))
          end
        end

        # Sync pulses for Tone#sync (see SignalDetector#sync).
        class SyncOutput < ImpulseOutput
          def to_s
            'Events sync'
          end

          def add_event(_kind, n, _idx, t, _height, _amplitude, _slope)
            q = t + @latency
            late = q.ceil < n
            q = n.to_f if late
            k = q.ceil
            add_at(k, 1.0 - (k - q))
            late
          end
        end

        # Values that step at events (gates, flip-flops, counters, period,
        # frequency, amplitude).
        class StepOutput < Output
          # +mode+ what the value is; +on+ the kind that opens a gate.
          def initialize(owner, index, mode, kinds, on: nil)
            super(owner, index, kinds)
            @mode = mode
            @on = on
            @value = 0.0
            @count = 0
            @last_t = nil
            @follower = mode == :pitch ? SignalEvents::PitchFollower.new(owner.sample_rate) : nil
            # Changes to come: positions and values, read from @head
            @positions = []
            @values = []
            @head = 0
          end

          def to_s
            m = @mode.is_a?(Array) ? @mode.compact.join(' ') : @mode
            "Events #{m}"
          end

          def add_event(kind, n, idx, t, height, amplitude, slope)
            pos = idx + @latency
            late = pos < n
            pos = n if late
            value = next_value(kind, t, height, amplitude, slope)
            return late if value.nil?
            # (positions stay in order: a change sooner than the last one
            # moves to it, and the later change wins)
            pos = @positions[-1] if @head < @positions.length && pos < @positions[-1]
            @positions << pos
            @values << value
            late
          end

          def render(start, length)
            buf = frame_buffer(length)
            stop = start + length
            from = start
            while @head < @positions.length && @positions[@head] < stop
              pos = @positions[@head]
              value = @values[@head]
              @head += 1
              pos = start if pos < start
              BufferHelper.fill(buf, @value, from - start, pos - start) if pos > from
              from = pos if pos > from
              @value = value
            end
            BufferHelper.fill(buf, @value, from - start, length) if from < stop
            if @head == @positions.length && @head > 0
              @positions.clear
              @values.clear
              @head = 0
            end
            buf
          end

          private

          def next_value(kind, t, height, amplitude, slope)
            case @mode
            when :gate
              kind == @on ? 1.0 : 0.0
            when :excursion
              base = SignalEvents.base_kind(kind)
              base == :above || base == :below ? 1.0 : 0.0
            when :amplitude
              height
            when :period, :hz
              last = @last_t
              @last_t = t
              return nil if last.nil? || t <= last
              s = (t - last) / sample_rate
              @mode == :period ? s : 1.0 / s
            when :pitch
              p = @follower.push(t, slope, amplitude)
              p && sample_rate / p
            else
              mode, n = @mode
              case mode
              when :divide
                @count += 1
                ((@count - 1) % n) < n / 2.0 ? 1.0 : -1.0
              else
                @count += 1
                (n ? @count % n : @count).to_f
              end
            end
          end
        end

        # A phase ramp locked to upward crossings (see SignalDetector#phase).
        class PhaseOutput < Output
          def initialize(owner, index)
            super(owner, index, [:up])
            # Resets to come: positions (fractional) and periods (samples,
            # or nil), read from @head
            @reset_pos = []
            @reset_period = []
            @head = 0
            @last_t = nil
            @pos = nil
            @period = nil
          end

          def to_s
            'Events phase'
          end

          def add_event(_kind, n, _idx, t, _height, _amplitude, _slope)
            q = t + @latency
            late = q.ceil < n
            q = n.to_f if late
            period = @last_t && t > @last_t ? t - @last_t : nil
            @last_t = t
            @reset_pos << q
            @reset_period << period
            late
          end

          def render(start, length)
            buf = frame_buffer(length)
            i = 0
            while i < length
              o = start + i
              while @head < @reset_pos.length && @reset_pos[@head] <= o
                @pos = @reset_pos[@head]
                p = @reset_period[@head]
                @period = p if p
                @head += 1
              end
              buf[i] = @pos && @period ? ((o - @pos) / @period) % 1.0 : 0.0
              i += 1
            end
            if @head == @reset_pos.length && @head > 0
              @reset_pos.clear
              @reset_period.clear
              @head = 0
            end
            buf
          end
        end

        # The input or detection signal delayed by the latency.
        class DelayedOutput < Output
          # :input or :detect.
          attr_reader :source

          def initialize(owner, index, source)
            super(owner, index, [])
            @source = source
            @hist = Numo::SFloat.zeros(@latency)
          end

          def to_s
            @source == :input ? 'Events delayed' : 'Events detected'
          end

          # (DelayedOutputs render from the input, not from events)
          def render_delayed(buf, length)
            out = frame_buffer(length)
            l = @latency
            if l == 0
              out[0...length] = buf[0...length]
            elsif length >= l
              out[0...l] = @hist
              out[l...length] = buf[0...(length - l)] if length > l
              @hist[0...l] = buf[(length - l)...length]
            else
              out[0...length] = @hist[0...length]
              @hist[0...(l - length)] = @hist[length...l].dup
              @hist[(l - length)...l] = buf[0...length]
            end
            out
          end
        end
      end
    end
  end
end
