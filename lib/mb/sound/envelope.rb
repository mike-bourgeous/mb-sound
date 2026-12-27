module MB
  module Sound
    # An attack-decay-sustain-release envelope generator with curved segments,
    # run by a state machine in C (MB::Sound::FastEnvelope, with an exact
    # Ruby mirror in .process_ruby).  Usually made by the presets in
    # EnvelopeMethods (MB::Sound.adsr, env, amp_env, fm_env, filter_env) or
    # GraphNode#adsr.
    #
    # Stages: idle, attack (to the peak), decay (to the sustain level, a
    # fraction of the peak), sustain, release (to 0), and choke (a 3 ms
    # release); a one-shot that has finished is ended.  Every time, the
    # sustain level, and the curves may be a number (seconds for times), any
    # length (`250.ms`, `96.samples`, or a Duration like `1.n8`, which follows
    # the tempo), or a graph node read every sample.  When a value changes
    # during a segment, the rest of the segment is re-planned from the
    # current level, so the output stays continuous.
    #
    # Curves are signed dB (see Envelope::Curves): positive values move fast first (an
    # analog-style attack, a ringing decay), 0 is linear, and negative values
    # move slowly first (a swell).  The curve of a segment with curve d is
    # p(x) = (1 - e^(cx)) / (1 - e^c) with c = -d ln(10) / 20 (SuperCollider's
    # curvature), so +60 decays like a 60 dB exponential that lands exactly
    # on its target: every segment ends exactly at its time, with no endless
    # tail.  Equivalences: +60 is the analog "r = 0.001" of EarLevel's
    # envelope (and the old ADSREnvelope#db(60)); +30 the old `.db(30)` for
    # decays and releases (its attack was about -30); an analog attack with
    # r = 0.3 is about +12.7; r = 0.1 about +21.
    #
    # Shapes (+:shape+, or #shape): each segment is :exp (the curve above;
    # the default) or :s, an S-curve: a smoothstep of the same curve, so
    # it starts and ends with zero slope and joins its neighbors without a
    # corner (the old smoothstep ADSREnvelope's shape, at 0 dB).  The curve
    # skews the S: negative dB swells, positive moves fast first.  When
    # something changes mid-segment (a release, a retrigger, a time,
    # level, or curve node), an S segment keeps its phase, re-plans the
    # rest from the current level, and carries the old slope for up to 2
    # ms (moving at most 1% of the step) so neither the level nor its
    # slope jumps.  Presets :smooth and :pad set S on every segment.
    #
    # Inputs (graph nodes or numbers, all optional):
    # - +:gate+: a rising edge (0 to nonzero) starts the attack from the
    #   current level; a falling edge starts the release.
    # - +:trigger+: a rising edge (a sample > 0 after one <= 0; negative
    #   values are ignored, reserved for bipolar triggers) (re)starts the
    #   attack.  Without a gate, a triggered note releases +:hold+ seconds
    #   after it starts.
    # - +:velocity+: read on the sample of each note start (0..1), scaled to
    #   the note's peak by +:sensitivity+ and +:velocity_scale+.
    # - +:choke+: a nonzero sample releases to 0 over CHOKE_TIME.
    # - +:lift+: release velocity (0..1), read on the sample each release
    #   starts, scaling the release time by 2 ** ((0.5 - lift) * 2): 0.5
    #   (MIDI 64, the usual default) leaves it alone, a slow lift (0)
    #   doubles it, a fast lift (1) halves it.  Exponential so equal steps of
    #   lift are equal ratios of time, like the octave steps of a pitch.
    #   Without +:lift+ the release time is unchanged.
    #
    # Retriggers (+:retrigger+, or #retrigger): a note that starts while the
    # envelope is still sounding attacks to its own velocity's peak, even if
    # that is lower than the current level (a ringing note struck softly
    # drops to the softer note's peak).  The number says how far down it
    # starts: 0 from the current level, 1 from zero (like the SQ-80's ENV
    # restart mode), 0.5 half way.  An envelope of a mono voice's notes
    # (Notes#env) falls there first, along the choke (3 ms to zero), so it
    # doesn't click; and unless it is given, the attack decides: at 10 ms or
    # less from where it is, the slower it is the lower, near zero at 200 ms,
    # so a slow attack is heard on every struck note (NoteEnvelope#
    # strike_depth).  An envelope with a trigger of its own takes 0 or 1, and
    # drops at once.
    #
    # With :add a note attacks to the energy
    # sum sqrt(level² + peak²) (strikes adding with unrelated phases), but
    # no higher than sqrt(2) × its own peak (ADD_LIMIT, +3 dB) or the
    # loudest velocity's peak, and never lower than the current level; the
    # decay continues from there.  So soft re-strikes of a ringing note lift
    # it a little and never drop it, and however many strikes come (a roll,
    # a trill, a file hammering one key) the level stays within +3 dB of
    # one strike: a roll of equal strikes levels off at the second strike,
    # as a struck string or bar can't ring much harder than one blow of
    # the same force drives it.  From silence all are the same.  (Synth voices reused for a repeated
    # note also reset key-synced oscillators' phases; ringing patches that
    # use :add usually want `.free` oscillators.)
    #
    # With no gate and no trigger, the envelope is a one-shot: it starts on
    # its first sample, releases +:hold+ seconds later (from wherever it is,
    # so a hold shorter than the attack and decay cuts them short), and
    # then #sample returns nil once the release ends.  Gated and triggered envelopes never end;
    # #idle? tells when they are silent.
    #
    # Holding the last level (+hold_last: true+, or #hold_last): when the
    # last segment lands (or a choke does), the envelope stays at that level
    # instead of returning to 0, until the next note starts from it.  For
    # pitch and cutoff envelopes whose release goes somewhere other than 0
    # (a pitch dive that stays down while the sound rings on).  The held
    # level is frozen where the segment landed, even if its level is a node
    # that keeps moving.  #idle? is still true once the envelope has
    # finished (so voices are reused as before); a one-shot that holds
    # reaches :ended (#ended?) but #sample keeps returning its last level
    # instead of nil, so it never ends a graph by itself.  Off by default.
    #
    #     dive = v.env([[0, 0], [0, 0.01], [knob(:dive), 0.25]], release_at: 2, hold_last: true)
    #     v.hz.transpose(dive * 24).saw * v.amp_env(0.005, 2, 0, 1.5)
    #
    # Multi-segment envelopes: every constructor (adsr, env, amp_env,
    # fm_env, filter_env, and the Notes versions) also takes a segment list
    # of [level, time, curve, shape] (curve and shape optional), named :t1,
    # :t2, ...: each segment moves from wherever the envelope is to its
    # level (relative to the velocity peak; negative levels are fine) over
    # its time.  +release_at:+ is the index (or name) of the first release
    # segment (default: the last); the level of the segment before it is
    # the sustain level.  +loop:+ (an index, a name, or true for 0) makes
    # the segment before the release jump back to that segment instead of
    # sustaining, until the release; a loop at the release index runs
    # straight into the release (the SQ-80's CYC mode, with a trigger and
    # no gate).  Curves and shapes not given per segment come from the
    # preset by role: the first segment is the attack, the others before
    # the release decays, the rest releases (curve Hashes may name roles
    # or segments).  ADSR is the list [[1, a], [s, d], [0, r]], sample for
    # sample.  See also EnvelopeMethods#sq80_env and MB::Sound::SQ80.
    #
    #     play 220.hz.saw * env([[1, 0.01], [0.3, 0.2], [0.8, 1.5], [0, 0.5]], release_at: 3, hold: 3)
    #     wobble = env([[1, 0.005], [0, 0.1, 0], [1, 0.1, 0], [0, 0.2]], release_at: 3, loop: 1, gate: g)
    #
    # Example:
    #     play 220.hz.saw * adsr(0.01, 0.3, 0.5, 1, curve: :snappy)
    #     play 110.hz.saw.filter(:lowpass, cutoff: 200.constant * filter_env(0.01, 0.4, depth: 4), quality: 4)
    #     play 200.hz.fm(400.hz.at(800) * fm_env(0, 1)) * amp_env(0.001, 1, 0, 0.5)
    #     play 110.hz.saw * adsr(1, 0.5, 0.6, 1, curve: :smooth, hold: 2)
    #
    # See bin/plot_envelope.rb to plot envelopes and curves.
    class Envelope
      include GraphNode
      include GraphNode::SampleRateHelper
      node_traits memory: :short, idle_check: :sleep_ready?

      # Declared parameters (live knobs M1a and M5; GraphNode::Declared): in
      # a container each is a cell the envelope reads.  An ADSR envelope's
      # attack, decay, and release times and sustain level, as given (a
      # NoteEnvelope's times before GM2 scaling: cells are nodes of
      # seconds, read through the scaling a NoteEnvelope applies); a segment
      # list's times and levels as a family, :"segment[2]/time",
      # :"segment[2]/level"; and every envelope's curves (dB) and shapes,
      # :"segment[0]/curve", :"segment[0]/shape".
      #
      # Either form answers to the other's names (#declared_aliases):
      # `attack` is `segment[0]/time`, `sustain` the level of the segment
      # before the release, `release` the time of the first release
      # segment, and `decay` `segment[1]/time` when that comes before the
      # release (an attack-release list has no decay; the maintainer's K62).
      include GraphNode::Declared
      include Unsaid
      # The place of a setting whose call says it in words of its own
      # (`sensitivity: 0..1`, `.legato`): it prints as a `turn` line.
      NO_PLACE = { nil => nil }.freeze
      # Where each call takes a setting: the env words at index +i+, acid_env
      # by keyword +name+ (it has no sustain).
      def self.env_place(i, name = nil)
        { env: i, amp_env: i, fm_env: i, filter_env: i, adsr: i, acid_env: name, nil => nil }
      end
      private_class_method :env_place

      param :attack, -> { (0.0001.seconds..10.0.seconds).at(0.01.seconds) }, role: :time, clamp: false, place: env_place(0, :attack),
        description: 'Attack time', read: -> { multi? ? nil : declared_time(0) }, write: ->(n) { set_time(@names[0], n) }
      param :decay, -> { (0.0001.seconds..30.0.seconds).at(0.3.seconds) }, role: :time, clamp: false, place: env_place(1, :decay),
        description: 'Decay time', read: -> { multi? ? nil : declared_time(1) }, write: ->(n) { set_time(@names[1], n) }
      param :sustain, -> { (0.0..1.0).at(0.7) }, role: :level, place: env_place(2), description: 'Sustain level (of the peak)',
        read: -> { multi? ? nil : @levels[@names[@release_node - 1]] }, write: ->(n) { set_level(@names[@release_node - 1], n) }
      param :release, -> { (0.0001.seconds..30.0.seconds).at(0.3.seconds) }, role: :time, clamp: false, place: env_place(3, :release),
        description: 'Release time', read: -> { multi? ? nil : declared_time(@release_node) }, write: ->(n) { set_time(@names[@release_node], n) }

      param :time, -> { (0.0001.seconds..30.0.seconds).at(0.3.seconds) }, per: :segment, count: -> { multi? ? @names.length : 0 },
        role: :time, clamp: false, place: ->(i) { [0, i, 1] }, description: 'Time to reach its level',
        read: ->(i) { declared_time(i) }, write: ->(n, i) { set_time(@names[i], n) }
      param :level, -> { (0.0..1.0).at(0.7) }, per: :segment, count: -> { multi? ? @names.length : 0 },
        role: :level, place: ->(i) { [0, i, 0] }, description: 'The level it goes to (of the peak)',
        read: ->(i) { @levels[@names[i]] }, write: ->(n, i) { set_level(@names[i], n) }
      param :curve, -> { (-60.0..120.0).at(0.0) }, per: :segment, count: -> { @names.length },
        role: :shape, place: ->(i) { [0, i, 2] }, description: 'Its bend in dB (positive fast first, 0 straight)',
        read: ->(i) { @curves[@names[i]] }, write: ->(n, i) { curve(@names[i] => n) }
      option :shape, %i[exp s], per: :segment, count: -> { @names.length },
        role: :shape, place: ->(i) { [0, i, 3] }, description: 'Its shape: a curve, or an S with no corners',
        read: ->(i) { @shapes[@names[i]] }, write: ->(shape, i) { switch_shape(i, shape) }

      # (One nobody said is unsaid again where its knob comes back to the value
      # it was made at: Unsaid.)
      #
      # How notes play it: read as one starts (a note that sounds goes on as
      # it is).  A segment's place in the list, and which one ends the note
      # or loops, are its structure.
      param :velocity_low, ->(e) { e.velocity_bounds.at(e.velocity_peak_of(:low)) }, role: :level, tier: :note, place: NO_PLACE, deliver: true, description: 'Peak of the softest note',
        read: -> { @velocity.nil? ? nil : velocity_peak_of(:low) }, write: ->(v) { take_setting { @velocity_low = v.to_f } }
      param :velocity_high, ->(e) { e.velocity_bounds.at(e.velocity_peak_of(:high)) }, role: :level, tier: :note, place: NO_PLACE, deliver: true, description: 'Peak of the hardest note',
        read: -> { @velocity.nil? ? nil : velocity_peak_of(:high) }, write: ->(v) { take_setting { @velocity_high = v.to_f } }
      option :velocity_scale, %i[linear db], role: :level, tier: :note, place: NO_PLACE, description: 'How velocity runs between them',
        read: -> { @velocity.nil? ? nil : @velocity_scale }, write: ->(s) { take_setting { @velocity_scale = s } }
      param :octaves, -> { (0.0..8.0).at(2.0) }, role: :mod, deliver: true, description: 'How far it opens a filter, in octaves',
        read: -> { @octaves.is_a?(Numeric) || @octaves.respond_to?(:sample) ? @octaves : nil }, write: ->(v) { take_setting { @octaves = v.is_a?(Numeric) ? v.to_f : v.get_sampler } }
      param :hold, -> { (0.001.seconds..30.0.seconds).at(0.3.seconds) }, role: :time, clamp: false, description: 'Time from the strike to the release, without a gate',
        read: -> { fixed_hold }, write: ->(n) { self.hold = n }
      param :retrigger, -> { (0.0..1.0).at(0.0) }, role: :shape, tier: :note, place: NO_PLACE, deliver: true,
        description: 'How far down a note struck while the last still sounds starts: 0 from where it is, 1 from zero',
        read: -> { @trigger.nil? ? nil : unsaid(:retrigger, @retrigger, shown_retrigger) }, write: ->(v) { take_setting { @retrigger = said(:retrigger, v.to_f) } }
      option :legato, [false, true], role: :shape, tier: :note, place: NO_PLACE, description: 'A legato note (one that touches or overlaps the last, or is slid to) goes on from it; false: it strikes',
        read: -> { @trigger.nil? || @gate.nil? ? nil : unsaid(:legato, @legato, shown_legato) }, write: ->(v) { take_setting { @legato = said(:legato, v) } }
      option :hold_last, [false, true], role: :shape, tier: :note, place: NO_PLACE, description: 'It stays at its last level', write: ->(v) { take_setting { @hold_last = v } }
      option :loop, [false, true], role: :shape, tier: :swap, place: NO_PLACE, description: 'Its first segments repeat while the note is held', read: -> { !@loop_node.nil? }
      option :release_at, -> { (1...MAX_SEGMENTS).to_a }, role: :shape, tier: :swap, place: NO_PLACE, description: 'The segment that ends the note', read: -> { @release_node }
      exempt :gate, :trigger, :velocity, :choke, :lift, "a note's signals"
      exempt :sensitivity, :velocity_range, 'velocity_low..velocity_high, by the name the call gives them'

      # The peaks of the softest and hardest notes (gains).
      attr_reader :velocity_low, :velocity_high

      # How far a hand moves them: to 12 dB (four times), in dB where velocity
      # does, and as far as the code wrote (a range that stopped at 2 refused
      # `.sensitivity(0.3..2.7)`).
      def velocity_bounds
        ends = %i[low high].filter_map { |e| velocity_peak_of(e)&.to_f }
        return [0.0, *ends].min..[4.0, *ends].max unless @velocity_scale == :db

        ends = ends.map { |v| 20 * Math.log10(v) }
        # (rounded outward: a number in dB reads back rounded)
        [-60.0, *ends].min.floor(6).db..[12.0, *ends].max.ceil(6).db
      end

      # The peak of the softest (:low) or hardest (:high) note as it plays: in
      # dB, a peak of 0 or less is the floor (#velocity_ends), so
      # `.sensitivity(0..1)` has a knob, at -60 dB.
      def velocity_peak_of(which)
        v = which == :low ? @velocity_low : @velocity_high
        v.is_a?(Numeric) && @velocity_scale == :db ? MB::M.max(v, VELOCITY_FLOOR) : v
      end

      # { other name => name } of this envelope's parameters (see the
      # declarations above).
      def declared_aliases
        r = @release_node
        if multi?
          { attack: :'segment[0]/time', sustain: :"segment[#{r - 1}]/level", release: :"segment[#{r}]/time" }
            .merge(r >= 2 ? { decay: :'segment[1]/time' } : {})
        else
          { 'segment[0]/time': :attack, 'segment[1]/time': :decay, 'segment[1]/level': :sustain, 'segment[2]/time': :release }
        end
      end

      # The declared parameter that input +port+ (#sources) feeds: a
      # segment list's by its segment, any curve by its own.
      def port_parameter(port)
        return port if %i[attack decay sustain release].include?(port) && !multi?
        return port if port == :hold || port == :octaves
        @names.each_with_index do |n, i|
          return :"segment[#{i}]/curve" if port == :"#{n}_curve"
          return :"segment[#{i}]/time" if port == n
          return :"segment[#{i}]/level" if port == level_key(n)
        end
        nil
      end

      # Parameters as panels list them: the curves only where the code or a
      # hand moves them (a signal bends one, or its cell was turned), since
      # every envelope has as many as it has segments (#declared has all).
      def param_info
        super.reject { |name, _| name.end_with?('_curve') && (k = cell_of(port_parameter(name) || name)) && k.cell&.literal? && !k.edited? }.freeze
      end

      # Call +c+ (`v.env(...)`, `.curve(...)`, `.shape(...)`) with the curves
      # and shapes of an ADSR envelope that turned (+values+: { parameter
      # name => dB, or a shape }) in its arguments, for printing
      # (Session::Container#to_ruby); nil if the call doesn't take them.  (A
      # segment list holds its own.)
      def print_setting_call(c, values)
        return nil if multi?

        curves = values.select { |n, _| n.end_with?('/curve') }
        shapes = values.select { |n, _| n.end_with?('/shape') }
        all = ->(own, h, suffix) { @names.each_with_index.map { |s, i| h.fetch(:"segment[#{i}]/#{suffix}") { own[s] } } }
        # (a curve a signal bends has no number to write)
        return nil unless all.(@curves, curves, :curve).all?(Numeric)

        c = c.dup
        config = GraphNode::Recipe.config_of(self).map(&:name)
        case c.name
        when :curve then curves.empty? ? (return nil) : (c.args = [all.(@curves, curves, :curve)])
        when :shape then shapes.empty? ? (return nil) : (c.args = [all.(@shapes, shapes, :shape)])
        else
          c.kwargs = c.kwargs.dup
          # (a preset's name may set the shapes too: written out beside its curves)
          c.kwargs[:curve] = all.(@curves, curves, :curve) unless curves.empty? || config.include?(:curve)
          if (shapes.any? || (c.kwargs[:curve].is_a?(Array) && all.(@shapes, shapes, :shape).include?(:s))) && !config.include?(:shape)
            c.kwargs[:shape] = all.(@shapes, shapes, :shape)
          end
        end
        c
      end

      # Seconds a choke takes to release to 0 (linearly).
      CHOKE_TIME = 0.003

      # Multiplies a curve in dB to give the curvature c (see the class
      # description).  Passed to the C kernel so both kernels use this exact
      # value.
      CURVE_SCALE = -Math.log(10) / 20.0

      # The segment names, in order.  The sustain level is the decay's
      # target, and the release starts at the RELEASE_NODE segment.
      SEGMENTS = [:attack, :decay, :release].freeze
      RELEASE_NODE = 2

      # Keys for the last values of curve nodes (see #fit).
      CURVE_KEYS = SEGMENTS.map { |s| [s, :"#{s}_curve"] }.to_h.freeze

      # Curve presets (the :env_curve family; `env.curve(:snappy)`,
      # `adsr(..., curve: :pad)`): +curves+ in dB, [attack, decay, release],
      # and +shape+ (:exp, or :s for the presets that set S-curves: :smooth
      # is plain smoothstep S-curves (the old smoothstep ADSREnvelope,
      # without its corners), :pad S-curves whose decay and release move a
      # little faster first; see SHAPES).  Library files add more with
      # `env_curve :name, curves: [a, d, r], shape: :exp` lines.
      module Curves
        extend MB::Sound::Presettable
        preset_family :env_curve, kind: :envelope, label: 'curve preset', keys: %i[curves shape],
          about: 'Envelope curve presets: adsr(0.01, 0.2, 0.7, 0.3).curve(:snappy)',
          code: ->(e) { "env.curve(#{e.name.inspect})" }

        preset :linear, curves: [0, 0, 0].freeze, shape: :exp, tags: %i[straight], about: 'Straight lines'
        preset :analog, curves: [12, 60, 60].freeze, shape: :exp, tags: %i[warm], about: 'The default: a gently curved attack, exponential decay and release'
        preset :snappy, curves: [24, 90, 60].freeze, shape: :exp, tags: %i[punchy], about: 'A fast-curving attack and a steep decay'
        preset :gentle, curves: [6, 21, 21].freeze, shape: :exp, tags: %i[soft], about: 'Slight curves'
        preset :swell, curves: [-24, 21, 21].freeze, shape: :exp, tags: %i[slow], about: 'An attack that swells (slow first)'
        preset :dx, curves: [-30, 30, 30].freeze, shape: :exp, tags: %i[fm], about: 'DX7-style: a swelling attack, even decay and release'
        preset :smooth, curves: [0, 0, 0].freeze, shape: :s, tags: %i[scurve], about: 'Plain smoothstep S-curves'
        preset :pad, curves: [0, 12, 12].freeze, shape: :s, tags: %i[scurve slow], about: 'S-curves whose decay and release move a little faster first'

        # The [attack, decay, release] curves of preset +name+.
        def self.values(name, note: true)
          (note ? preset_entry(name) : Library.index.lookup(:env_curve, name, note: false) || preset_entry(name)).settings[:curves]
        rescue ArgumentError => e
          hint = e.message.start_with?('Unknown curve preset') && tween_hint(name)
          raise unless hint
          first, rest = e.message.split("\n", 2)
          raise ArgumentError, "#{first}: #{hint}#{"\n#{rest}" if rest}"
        end

        # What to write instead of a tweening Curve's name (MB::Sound::Curve:
        # :quad_in, :sine_out, :ease_in_out) given as an envelope curve, or
        # nil for other names (fixes-20, a song writer's `adsr(curve:
        # :quad_in)`): the preset bending the same way, dB curves, and
        # #ease, which bends the whole envelope's level through the Curve.
        def self.tween_hint(name)
          return nil unless name.is_a?(Symbol)
          curve = (MB::Sound::Curve[name] rescue nil) or return nil

          mid = curve.call(0.5)
          like = if (mid - 0.5).abs < 0.02
                   curve.call(0.25) < 0.24 ? ':smooth (S-curves)' : ':linear'
                 elsif mid < 0.5
                   ':swell (an attack that swells, slow first) or curve: [-24, 21, 21] (dB: negative bends slow first)'
                 else
                   ':snappy (fast first) or curve: [24, 90, 60] (dB: positive bends fast first)'
                 end
          "#{name.inspect} is a tweening curve (tween, ease); envelope segments bend by dB, so try #{like}, " \
            "or bend the whole envelope's level through it: adsr(...).ease(#{name.inspect})"
        end

        # The segment shape of +spec+ (a preset name; anything else is
        # :exp).
        def self.shape(spec)
          e = (spec.is_a?(Symbol) || spec.is_a?(String)) && Library.index.lookup(:env_curve, spec, note: false)
          e ? e.settings[:shape] || :exp : :exp
        end
      end

      # Segment shapes (the C enum env_shape), see #shape:
      # - :exp (alias :exponential): the curve in dB (see Curves); the
      #   default.
      # - :s (alias :scurve): a smoothstep of the same curve, starting and
      #   ending with zero slope, so joints between S segments have no
      #   corner.  The curve in dB skews the S: 0 is plain smoothstep,
      #   negative values swell (slow first), positive values move fast
      #   first.  Changes mid-segment keep the slope at a 2 ms scale (see
      #   S_SLOPE_TIME).
      SHAPES = { exp: 0, s: 1 }.freeze
      SHAPE_ALIASES = { exponential: :exp, scurve: :s }.freeze
      SHAPE_EXP = 0
      SHAPE_S = 1

      # The longest time (seconds) an S segment carries the old slope after
      # a change mid-segment (a release, a retrigger, or a parameter node
      # moving), fading it out so the level and its slope stay continuous
      # (see the C kernel's description).
      S_SLOPE_TIME = 0.002

      # The largest bump that slope correction may add, relative to the
      # segment's step (the correction gets shorter to stay within it).
      S_OVERSHOOT = 0.01

      # The smallest step the overshoot bound uses (the C ENV_MIN_STEP).
      MIN_STEP = 1e-3

      # Default times and sustain level (see the presets below for per-preset changes).
      DEFAULT_ATTACK = 0.005
      DEFAULT_DECAY = 0.2
      DEFAULT_SUSTAIN = 0.7
      DEFAULT_RELEASE = 0.3

      # The shortest default hold time (see #hold).
      MIN_HOLD = 0.1

      # Settings for the constructors in EnvelopeMethods (the :envelope
      # family; see .from_preset).
      extend MB::Sound::Presettable
      preset_family :envelope, kind: :envelope, label: 'envelope preset',
        keys: %i[curve sensitivity velocity_scale sustain octaves attack decay release hold],
        about: 'Envelope constructors: adsr, env, amp_env, fm_env, filter_env',
        code: ->(e) { "#{e.name}(0.01, 0.2, 0.7, 0.3)" }

      preset :adsr, curve: :analog, sensitivity: 0..1, tags: %i[general], about: 'adsr: velocity scales the level 0..1'
      preset :env, curve: :analog, sensitivity: 0.5..1, tags: %i[general], about: 'env: velocity scales the level 0.5..1'
      preset :amp_env, curve: [12, 60, 40].freeze, sensitivity: -18.db..0.db, velocity_scale: :db, tags: %i[amp velocity],
        about: 'amp_env: an amplitude envelope, velocity -18..0 dB'
      preset :fm_env, curve: :dx, sustain: 0, sensitivity: -12.db..0.db, velocity_scale: :db, tags: %i[fm],
        about: 'fm_env: an FM index envelope (DX curves, no sustain), velocity -12..0 dB'
      preset :filter_env, curve: :analog, sustain: 0, sensitivity: 0.5..1, octaves: 2, tags: %i[filter],
        about: 'filter_env: a filter envelope in octaves (2 by default), no sustain'

      # Kernel stages (the C enum env_stage).
      STAGE_IDLE = 0
      STAGE_SEGMENT = 1
      STAGE_SUSTAIN = 2
      STAGE_ENDED = 3
      STAGE_CHOKE = 4
      STAGE_PENDING = 5

      # Indices into the kernel state (the C enum env_state_index).
      STATE_STAGE = 0
      STATE_SEGMENT = 1
      STATE_POSITION = 2
      STATE_LEVEL = 3
      STATE_PEAK = 4
      STATE_GATE = 5
      STATE_PLANNED = 6
      STATE_PLAN_LENGTH = 7
      STATE_PLAN_CURVE = 8
      STATE_PLAN_TARGET = 9
      STATE_ANCHOR_POSITION = 10
      STATE_ANCHOR_LEVEL = 11
      STATE_SCALE = 12
      STATE_W = 13
      STATE_G = 14
      STATE_LINEAR = 15
      STATE_TRIGGER = 16
      STATE_NOTE_POSITION = 17
      STATE_RELEASE_SCALE = 18
      STATE_PREV_LEVEL = 19
      STATE_PLAN_SHAPE = 20
      STATE_PHASE = 21
      STATE_RATE = 22
      STATE_S_ANCHOR = 23
      STATE_WARP_INV = 24
      STATE_WARP_LINEAR = 25
      STATE_CORR_SLOPE = 26
      STATE_CORR_TIME = 27
      STATE_CORR_POSITION = 28
      STATE_SIZE = 29

      # Kernel flags.
      FLAG_GATE = 1
      FLAG_TRIGGER = 2
      FLAG_ONE_SHOT = 4
      FLAG_LEGATO = 8
      FLAG_OCTAVES = 16
      FLAG_LIFT = 32
      FLAG_ADD = 64
      FLAG_ZERO = 128
      FLAG_HOLD_LAST = 256

      # How far an :add retrigger may rise above its own velocity peak
      # (sqrt(2): two equal strikes summed in energy, +3 dB; the C
      # ENV_ADD_LIMIT).
      ADD_LIMIT = 1.4142135623730951

      # The most segments an envelope may have (the C ENV_MAX_SEGMENTS).
      MAX_SEGMENTS = 16

      # The most loop jumps on one sample (the C ENV_MAX_LOOP_JUMPS): a loop
      # of zero-length segments sustains instead of spinning forever.
      MAX_LOOP_JUMPS = MAX_SEGMENTS

      # Remaining curvature below which a segment is planned as a line (the
      # C ENV_LINEAR_LIMIT).
      LINEAR_LIMIT = 1e-9

      # Creates an envelope from the preset +name+ (:adsr, :env,
      # :amp_env, :fm_env, or :filter_env), with optional positional times
      # and sustain level, and any #initialize options (which override the
      # preset).  +:depth+ is an alias for +:octaves+.
      #
      # A segment list (an Array; see .segments) in place of +attack+ makes a
      # multi-segment envelope with the preset's curves (by segment role),
      # velocity settings, and octaves; +decay+, +sustain+, and +release+
      # must then be left out.
      #
      #     Envelope.from_preset(:amp_env, [[1, 0.01], [0.5, 0.4], [0.8, 1], [0, 0.5]], release_at: 3)
      def self.from_preset(name, attack = nil, decay = nil, sustain = nil, release = nil, **options)
        settings = preset_settings(name)

        if attack.is_a?(Array)
          raise ArgumentError, 'Give a segment list or ADSR times, not both' unless [decay, sustain, release].all?(&:nil?)
          raise ArgumentError, 'Give the segment list once' if options.key?(:segments)
          options[:segments] = attack
          attack = nil
        end

        if options.key?(:segments)
          settings = settings.except(:sustain)
          settings = settings.merge(curve: SEGMENTS.zip(settings[:curve]).to_h) if settings[:curve].is_a?(Array)
        end

        if options.key?(:auto_release) || options.key?(:log)
          raise ArgumentError, 'Envelopes take hold: (seconds from the start to the release) instead of auto_release:, and curve: (dB) instead of log:'
        end

        if options.key?(:depth)
          raise ArgumentError, 'Give depth: or octaves:, not both' if options.key?(:octaves)
          options[:octaves] = options.delete(:depth)
        end

        positional = { attack: attack, decay: decay, sustain: sustain, release: release }.compact
        both = positional.keys & options.keys
        raise ArgumentError, "#{both.join(', ')} given twice" unless both.empty?

        env = new(**settings, **positional, **options)
        env.instance_variable_set(:@preset_name, name)
        env
      end

      # The preset this envelope was made from (e.g. :amp_env, so a track
      # with `lead: :attack` can find a patch's amplitude envelope), or nil.
      attr_reader :preset_name

      # Returns a Hash of curves for each segment (see SEGMENTS) from any
      # curve specification: a preset Symbol (see Curves), a number or graph
      # node for every segment, an Array of one value per segment ([attack,
      # decay, release] for ADSR), or a Hash of some segments (the rest come
      # from +current+).
      #
      # For multi-segment envelopes (see .segments), +:names+ lists the
      # segment names and +:release_node+ the first release segment; preset
      # curves then apply by role (the first segment takes the preset's
      # attack curve, the others before the release its decay curve, the
      # release segments its release curve; see .segment_role), Hash keys
      # may be segment names or roles (:attack, :decay, :release), and a
      # three-value Array applies by role when there aren't three segments.
      def self.curve_values(curve, current = nil, names: SEGMENTS, release_node: RELEASE_NODE)
        current ||= role_values(Curves.values(:analog, note: false), names, release_node)
        values = case curve
                 when Symbol
                   role_values(Curves.values(curve), names, release_node)

                 when Array
                   by_position(curve, names, release_node, 'Curve')

                 when Hash
                   by_key(curve, current, names, release_node, 'curve')

                 else
                   names.map { |s| [s, curve] }.to_h
                 end

        values.transform_values { |v|
          case v
          when Decibels then v.db_value
          when Numeric then v.to_f
          else
            raise ArgumentError, "Curves must be numbers (dB) or graph nodes (got #{v.inspect})" unless v.respond_to?(:sample)
            v
          end
        }
      end

      # Returns a Hash of shapes (:exp or :s) for each segment (see SEGMENTS)
      # from any shape specification: a Symbol for every segment (see
      # SHAPES), an Array of one per segment ([attack, decay, release] for
      # ADSR), or a Hash of some segments (the rest come from +current+).
      # +:names+ and +:release_node+ are as for .curve_values.
      def self.shape_values(shape, current = nil, names: SEGMENTS, release_node: RELEASE_NODE)
        current ||= names.map { |s| [s, :exp] }.to_h
        values = case shape
                 when Array
                   by_position(shape, names, release_node, 'Shape')

                 when Hash
                   by_key(shape, current, names, release_node, 'shape')

                 else
                   names.map { |s| [s, shape] }.to_h
                 end

        values.transform_values { |v|
          v = SHAPE_ALIASES.fetch(v, v)
          unless SHAPES.key?(v)
            raise ArgumentError, "Unknown segment shape #{v.inspect} (#{(SHAPES.keys + SHAPE_ALIASES.keys).join(', ')})"
          end
          v
        }
      end

      # The role of segment +index+ for presets and GM time scaling: the
      # first segment is the :attack, the others before +release_node+ are
      # :decay, and the rest are :release.
      def self.segment_role(index, release_node)
        return :attack if index == 0
        index < release_node ? :decay : :release
      end

      # A Hash of segment name to the value for its role from an [attack,
      # decay, release] triple (see .segment_role).
      def self.role_values(triple, names, release_node)
        roles = SEGMENTS.zip(triple).to_h
        names.each_with_index.map { |n, i| [n, roles[segment_role(i, release_node)]] }.to_h
      end

      # Values by position (one per segment, or an [attack, decay, release]
      # triple by role for multi-segment envelopes).
      def self.by_position(list, names, release_node, what)
        return names.zip(list).to_h if list.length == names.length
        return role_values(list, names, release_node) if list.length == SEGMENTS.length

        raise ArgumentError, "#{what} arrays need #{names.length} values (#{names.join(', ')})"
      end

      # Values from a Hash of segment names or roles merged over +current+
      # (roles first, so a segment name wins over its role).
      def self.by_key(hash, current, names, release_node, what)
        roles = names.each_with_index.map { |n, i| [n, segment_role(i, release_node)] }.to_h
        extra = hash.keys - names - SEGMENTS
        raise ArgumentError, "Unknown #{what} segments #{extra.inspect} (#{(names | SEGMENTS).join(', ')})" unless extra.empty?

        values = current.dup
        if names != SEGMENTS
          hash.each { |k, v| names.each { |n| values[n] = v if roles[n] == k } if SEGMENTS.include?(k) && !names.include?(k) }
        end
        hash.each { |k, v| values[k] = v if names.include?(k) }
        values
      end

      private_class_method :role_values, :by_position, :by_key

      # Velocity gains for velocity 0 and 1 (see #initialize).
      attr_reader :velocity_low, :velocity_high

      # :linear or :db (see #initialize).
      attr_reader :velocity_scale

      # The output's exponent scale for a cutoff multiplier (2 ** (level *
      # octaves)), or nil for plain output (see EnvelopeMethods#filter_env).
      attr_reader :octaves

      # The input nodes (or numbers), or nil.
      attr_reader :gate, :trigger, :velocity, :choke, :lift

      # Creates an envelope (usually through EnvelopeMethods or .preset).
      #
      # +:attack+, +:decay+, +:release+ - Times: seconds, a Length (e.g.
      #                                    `250.ms`, `96.samples`, `1.n8`),
      #                                    or a graph node (seconds).
      # +:sustain+ - The sustain level relative to the peak (number or node).
      # +:curve+ - Curves in dB (see .curve_values and Curves).  A preset
      #           name also sets the shapes (see Curves.shape).
      # +:shape+ - Segment shapes: :exp or :s for every segment, or per
      #           segment (see .shape_values, SHAPES, and #shape); applied
      #           after +:curve+.
      # +:hold+ - Seconds (or a length) from the start of a one-shot or a
      #           gateless trigger to its release (like the old
      #           auto_release); false holds forever.  Defaults to twice the
      #           attack plus decay time, at least MIN_HOLD (like the old
      #           smoothstep ADSREnvelope's default auto release).
      # +:gate+, +:trigger+, +:velocity+, +:choke+, +:lift+ - Inputs (see
      #                                                       the class
      #                                                       description).
      # +:sensitivity+ (alias +:velocity_range+) - A Range of peak levels for
      #                                            velocity 0..1, or 0 or nil
      #                                            to ignore velocity.
      # +:velocity_scale+ - :linear interpolates the sensitivity range in
      #                     amplitude, :db in decibels (give the range as
      #                     gains, e.g. -18.db..0.db).
      # +:legato+ - Whether legato notes keep the current stage instead of
      #             striking (see #legato).
      # +:retrigger+ - How far down a struck note starts, 0 to 1, or :add
      #                (see the class description and #retrigger).
      # +:hold_last+ - If true, the envelope holds its last level after the
      #                last segment (or a choke) lands, instead of returning
      #                to 0 (see the class description and #hold_last).
      # +:octaves+ - If not nil, the output is 2 ** (level * octaves), a
      #              cutoff multiplier (1 all through at 0 octaves; a number of octaves, anything with
      #              #to_octaves such as an Interval, or a graph node read
      #              every sample, e.g. the mod wheel).
      #
      # Multi-segment envelopes (see .segments) take +:segments+ (a list of
      # [level, time, curve, shape] entries, curve and shape optional), with
      # +:release_at+ (the index or name of the first release segment;
      # default the last segment) and +:loop+ (nil, or the index or name of
      # the segment to jump back to from the segment before the release, or
      # true for 0), instead of +:attack+, +:decay+, +:sustain+, and
      # +:release+.  Per-segment curves and shapes in the list override
      # +:curve+ and +:shape+.
      def initialize(
        attack: nil, decay: nil, sustain: nil, release: nil,
        segments: nil, release_at: nil, loop: nil,
        curve: :analog, shape: nil, hold: nil,
        gate: nil, trigger: nil, velocity: nil, choke: nil, lift: nil,
        sensitivity: 0..1, velocity_range: nil, velocity_scale: :linear, legato: nil, octaves: nil,
        retrigger: nil, hold_last: false, sample_rate: 48000
      )
        @sample_rate = sample_rate.to_f
        raise ArgumentError, "Sample rate must be positive (got #{sample_rate.inspect})" unless @sample_rate > 0

        # Set below or later, in varying orders (here so every envelope has
        # one instance variable layout; see GraphNode::IvarPreset)
        @names = nil
        @release_node = nil
        @loop_node = nil
        @default_hold = nil
        @hold = nil
        @retrigger = nil
        @velocity_low = nil
        @velocity_high = nil
        @velocity_scale = nil
        @octaves = nil
        @args = nil
        @idle_buf = nil
        @preset_name = nil
        @plan_ended = nil

        @times = {}
        @levels = {}
        if segments.nil?
          raise ArgumentError, 'release_at: and loop: need a segment list (segments:)' unless release_at.nil? && (loop.nil? || loop == false)

          @names = SEGMENTS
          @release_node = RELEASE_NODE
          @loop_node = nil
          @levels[:attack] = 1.0
          @levels[:release] = 0.0
          self.attack = attack.nil? ? DEFAULT_ATTACK : attack
          self.decay = decay.nil? ? DEFAULT_DECAY : decay
          self.release = release.nil? ? DEFAULT_RELEASE : release
          self.sustain = sustain.nil? ? DEFAULT_SUSTAIN : sustain
          list = nil
        else
          unless [attack, decay, sustain, release].all?(&:nil?)
            raise ArgumentError, 'Give segments: or attack:/decay:/sustain:/release:, not both'
          end
          list = setup_segments(segments, release_at, loop)
        end
        self.hold = hold

        @curves = nil
        @shapes = nil
        self.curve(curve)
        self.shape(shape) unless shape.nil?
        apply_segment_styles(list) if list

        if velocity.is_a?(Range)
          raise ArgumentError, "velocity: is the velocity input (a node or number); give the velocity range as sensitivity: #{velocity.inspect}"
        end

        @gate = input(gate, :gate)
        @trigger = input(trigger, :trigger)
        @velocity = input(velocity, :velocity)
        @choke = input(choke, :choke)
        @lift = input(lift, :lift)

        unless velocity_range.nil?
          raise ArgumentError, 'Give sensitivity: or velocity_range:, not both' unless sensitivity == (0..1)
          sensitivity = velocity_range
        end
        set_sensitivity(sensitivity, velocity_scale)

        self.legato = legato
        @hold_last = !!hold_last
        self.retrigger = retrigger
        self.octaves = octaves

        @last = {}
        @fitted = {}
        @quiet = {}
        @buf = nil
        @state = Numo::DFloat.zeros(STATE_SIZE)
        reset
      end

      # The segment names in order: [:attack, :decay, :release] for ADSR
      # envelopes, :t1, :t2, ... for multi-segment envelopes (see
      # .segments).
      attr_reader :names
      alias segment_names names

      # The index of the first release segment (see .segments).
      attr_reader :release_node

      # The index of the segment that the segment before the release jumps
      # back to (see .segments), or nil.
      attr_reader :loop_node

      # True for a multi-segment envelope (see .segments).
      def multi?
        !@names.equal?(SEGMENTS)
      end

      # The segments as an Array of Hashes with :name, :level (relative to
      # the peak), :time (as given), :curve (dB), and :shape.
      def segments
        @names.map { |n| { name: n, level: @levels[n], time: @times[n].length, curve: @curves[n], shape: @shapes[n] } }
      end

      # Times as given (seconds, lengths, or graph nodes): the first
      # segment's, the second's, and the first release segment's.
      def attack
        @times[@names[0]].length
      end

      def decay
        @times[@names[1]].length
      end

      def release
        @times[@names[@release_node]].length
      end

      # Times in seconds (lengths converted at the current tempo), or nil for
      # times from graph nodes.
      def attack_time
        segment_seconds(@times[@names[0]])
      end

      def decay_time
        segment_seconds(@times[@names[1]])
      end

      def release_time
        segment_seconds(@times[@names[@release_node]])
      end

      # The time of segment +name+ (a name or index) as given.
      def time(name)
        @times[segment_name(name)].length
      end

      # The level of segment +name+ (a name or index; a number or node).
      def level_of(name)
        @levels[segment_name(name)]
      end

      # The sustain level (a number or graph node), relative to the peak:
      # the level of the segment before the release.
      def sustain
        @levels[@names[@release_node - 1]]
      end
      alias sustain_level sustain

      # Changes the attack time (seconds, a length, or a graph node).
      def attack=(time)
        set_time(@names[0], time)
      end
      alias attack_time= attack=

      # Changes the decay time (seconds, a length, or a graph node).
      def decay=(time)
        set_time(@names[1], time)
      end
      alias decay_time= decay=

      # Changes the release time (seconds, a length, or a graph node).
      def release=(time)
        set_time(@names[@release_node], time)
      end
      alias release_time= release=

      # Changes the time of segment +name+ (a name or index; seconds, a
      # length, or a graph node).
      def set_time(name, time)
        name = segment_name(name)
        @times[name] = Length::Source.new(time)
        @default_hold = nil if @names.index(name) < @release_node
        changed!
        self
      end

      # Changes the level of segment +name+ (a name or index; a number or
      # graph node, relative to the peak).
      def set_level(name, level)
        name = segment_name(name)
        @levels[name] = param(level, name == @names[@release_node - 1] ? 'Sustain' : 'Level')
        changed!
        self
      end

      # Changes the sustain level (a number or graph node, relative to the
      # peak): the level of the segment before the release.
      def sustain=(level)
        set_level(@names[@release_node - 1], level)
      end
      alias sustain_level= sustain=

      # The hold time as given, the default (see #initialize), or false to
      # hold forever.
      def hold
        return false if @hold == false
        @hold ? @hold.length : default_hold.length
      end

      # Changes the time from the start of a one-shot or gateless trigger to
      # its release (seconds, a length, a graph node, nil for the default, or
      # false or infinity for forever).
      def hold=(time)
        time = false if time.is_a?(Numeric) && time.infinite?
        @hold = time.nil? || time == false ? time : Length::Source.new(time)
        changed!
      end

      # Sets curves for any segments (see .curve_values) and returns self, or
      # returns the curves (a Hash of segment => dB or node) without
      # arguments.  Accepts the same arguments as +:curve+ in #initialize, or
      # three values for attack, decay, and release.  A preset name (see
      # Curves) also sets every segment's shape (:exp, or the preset's
      # Curves shape).
      #
      # Example:
      #     adsr(0.01, 0.5, 0.3, 1).curve(:snappy)
      #     adsr(0.01, 0.5, 0.3, 1).curve(release: 30)
      #     adsr(0.01, 0.5, 0.3, 1).curve(0, 60, 60)
      #     adsr(1, 0.5, 0.6, 1).curve(:smooth)   # S-curves (see #shape)
      def curve(*args)
        return @curves.dup if args.empty?

        spec = args.length == 1 ? args.first : args
        values = self.class.curve_values(spec, @curves, names: @names, release_node: @release_node)
        @curves = values.transform_values { |v| v.is_a?(Numeric) ? v : v.get_sampler }
        @shapes = self.class.shape_values(Curves.shape(spec), names: @names, release_node: @release_node) if spec.is_a?(Symbol) || @shapes.nil?
        changed!
        self
      end
      alias curves curve

      # Sets segment shapes (see SHAPES and .shape_values) and returns self,
      # or returns the shapes (a Hash of segment => :exp or :s) without
      # arguments.  Accepts a shape for every segment, a Hash of some
      # segments, an Array, or three values for attack, decay, and release.
      # The curves in dB (see #curve) keep their meaning: for :s segments
      # they skew the S (0 is plain smoothstep, negative swells, positive
      # moves fast first).
      #
      # Example:
      #     adsr(1, 0.5, 0.6, 1).shape(:s)          # the old smoothstep feel
      #     amp_env(2, 1, 0.5, 2).shape(attack: :s).curve(attack: -6)
      #     adsr(1, 0.5, 0.6, 1).shape(:s).curve(attack: 12.hz.lfo.at(12))
      def shape(*args)
        return @shapes.dup if args.empty?

        spec = args.length == 1 ? args.first : args
        @shapes = self.class.shape_values(spec, @shapes, names: @names, release_node: @release_node)
        changed!
        self
      end
      alias shapes shape

      # Sets segment shapes (see #shape).
      def shape=(spec)
        shape(spec)
      end

      # What a legato note does: one that touches or overlaps the last, or is
      # slid to (`~`; MIDI::Touching), in a mono voice.  With true it goes on
      # from where the envelope is, one gesture; with false it strikes, as a
      # note after a gap always does (#retrigger says from how far down).
      # Unless it is said, it goes on, but for an envelope that decays to
      # zero (a sustain of 0): that one strikes, or a joined line would die
      # away, and goes on only through slides and notes that a hand plays
      # so.  The same word as `v.hz.glide(t, legato:)` and a wave's.  Returns
      # self.
      #
      # An envelope with a +gate:+ and +trigger:+ of its own (not made from
      # Notes) strikes at every trigger, or with true at none while the gate
      # is held.
      #
      # Example:
      #     v.amp_env(0.003, 0.4, 0.8, 0.05).legato(false)     # every note strikes, joined or not
      #     v.amp_env(0.003, 0.4, 0, 0.05).legato              # joined notes are one, dying away
      def legato(legato = true)
        self.legato = legato
        changed!
        self
      end

      # True if legato notes go on (see #legato).
      def legato?
        !!shown_legato
      end

      # What #legato was set to (true or false), or nil where it wasn't.
      def legato_mode
        @legato
      end

      # Makes the envelope hold its last level once its last segment (or a
      # choke) lands, instead of returning to 0 (or return to 0 again if
      # +enabled+ is false; see the class description).  Returns self.
      #
      # Example:
      #     v.env([[0, 0], [0, 0.01], [-1, 0.25]], release_at: 2).hold_last
      def hold_last(enabled = true)
        @hold_last = !!enabled
        changed!
        self
      end

      # True if the envelope holds its last level after it ends (see
      # #hold_last).
      def hold_last?
        @hold_last
      end

      # Sets how a note struck while the envelope still sounds starts (0..1,
      # how far down; :add; nil for the default: see the class description),
      # and returns self; without an argument, from zero.
      #
      # Example:
      #     v.amp_env(0.001, 6, 0, 5).retrigger(:add)
      #     v.amp_env(0.05, 0.4, 0.8, 0.05).retrigger(0.5)
      def retrigger(from = 1)
        self.retrigger = from
        self
      end

      # What #retrigger was set to, for the library's checks while
      # sampling (not recorded by graph recipes, unlike #retrigger).
      def retrigger_mode
        @retrigger
      end

      # See #retrigger.
      def retrigger=(from)
        unless from.nil? || from == :add || (from.is_a?(Numeric) && from.real? && from.between?(0, 1))
          old = { zero: 1, restart: 0 }[from]
          raise ArgumentError, "Envelope retrigger: is how far down a struck note starts, 0 (from where it is) to 1 (from zero), or :add (got #{from.inspect}#{"; that is #{old} now" if old})"
        end
        @retrigger = from.is_a?(Numeric) ? from.to_f : from
        changed!
      end

      # The peak level a note with +velocity+ (0..1) reaches, starting from
      # silence: the velocity mapped through #sensitivity.  See
      # #retrigger_peak for a note that starts while sounding.
      def velocity_peak(velocity)
        self.class.velocity_peak(velocity.to_f, *velocity_ends, @velocity_scale == :db)
      end

      # The peak level a note with +velocity+ would attack to if it started
      # now (from the current #level), following the #retrigger mode.
      def retrigger_peak(velocity)
        peak = velocity_peak(velocity)
        @retrigger == :add ? self.class.add_peak(level, peak, *velocity_ends) : peak
      end

      # Sets the velocity +range+ of peak levels (a Range, or 0 or nil for
      # none) and +:scale+ (:linear or :db).
      def set_sensitivity(range, scale = @velocity_scale)
        raise ArgumentError, "Velocity scale must be :linear or :db (got #{scale.inspect})" unless [:linear, :db].include?(scale)

        case range
        when nil, false, 0
          low = high = 1.0

        when Range
          raise ArgumentError, "Sensitivity range needs both ends (got #{range.inspect})" if range.begin.nil? || range.end.nil?
          low = range.begin.to_f
          high = range.end.to_f

        else
          raise ArgumentError, "Sensitivity must be a Range of levels, 0, or nil (got #{range.inspect})"
        end

        if scale == :db && (low < 0 || high < 0)
          raise ArgumentError, "dB velocity scaling needs positive gains (e.g. -18.db..0.db; got #{range.inspect})"
        end

        @velocity_low = low
        @velocity_high = high
        @velocity_scale = scale
        changed!
        self
      end

      # Without arguments, the velocity range (see #set_sensitivity; nil if
      # velocity is ignored).  With a +range+, sets it and returns self, so it
      # chains (also on Notes envelopes before they play): a Range of peak
      # levels for velocity 0..1, or nil, false, or 0 to ignore velocity
      # (every note peaks at full level; see #no_velocity).  +:scale+ is
      # :linear or :db (default: unchanged).
      #
      # Example:
      #     v.env(0.01, 0.3, 0.5, 0.2).sensitivity(0.8..1)
      #     v.env([[0, 0], [0, 0.01], [-1, 0.25]], release_at: 2).sensitivity(nil)   # a pitch dive of exactly -1
      def sensitivity(*range, scale: nil)
        if range.empty?
          raise ArgumentError, 'Give a velocity range to set the scale' if scale
          return @velocity_low == @velocity_high && @velocity_low == 1.0 ? nil : @velocity_low..@velocity_high
        end
        raise ArgumentError, "Give one velocity range (got #{range.length} arguments)" if range.length > 1

        set_sensitivity(range[0] == false ? nil : range[0], scale || @velocity_scale)
      end
      alias velocity_range sensitivity

      # Ignores velocity: every note peaks at the full level (the same as
      # #sensitivity(nil)).  Returns self.  For pitch envelopes whose levels
      # are intervals, not loudness.
      #
      # Example:
      #     v.env([[0, 0], [0, 0.01], [-1, 0.25]], release_at: 2).no_velocity
      def no_velocity
        set_sensitivity(nil, @velocity_scale)
      end

      # Sets the octaves of a cutoff multiplier envelope (see #initialize).
      def octaves=(depth)
        depth = depth.to_octaves if depth.respond_to?(:to_octaves)
        @octaves = depth.respond_to?(:sample) ? depth.get_sampler : depth&.to_f
        changed!
      end

      # The current stage: :idle, :attack, :decay, :sustain, :release, :choke,
      # or :ended (or :pending for a one-shot that hasn't started).
      def stage
        case @state[STATE_STAGE].to_i
        when STAGE_IDLE then :idle
        when STAGE_SEGMENT then @names[@state[STATE_SEGMENT].to_i]
        when STAGE_SUSTAIN then :sustain
        when STAGE_ENDED then :ended
        when STAGE_CHOKE then :choke
        when STAGE_PENDING then :pending
        end
      end

      # The most recent output level (before the octaves transform).
      def level
        @state[STATE_LEVEL]
      end

      # True when the envelope is idle at exactly 0 (e.g. for voice
      # allocation), or idle at any level with #hold_last (it has finished
      # and won't move until the next note).
      def idle?
        @state[STATE_STAGE] == STAGE_IDLE && (@hold_last || @state[STATE_LEVEL] == 0)
      end

      # NodeTraits' idle check (may a sleeper holding this envelope sleep
      # now?): true when the envelope's output stays where it is until its
      # next input event: #idle?, ended, or sustaining at a level of exactly
      # 0 (a triggered drum envelope with no sustain, which stays there
      # until the next hit).  Asked only where a sleeper could fall asleep.
      def sleep_ready?
        stage = @state[STATE_STAGE]
        idle? || stage == STAGE_ENDED || (stage == STAGE_SUSTAIN && @state[STATE_LEVEL] == 0)
      end

      # True if this envelope can't become #idle? or #sleep_ready? within
      # the next +frames+ samples unless an input event (a gate edge, a
      # trigger, a choke) comes first: it is in a segment whose time is a
      # fixed length (not a node) and more than +frames+ samples of that
      # segment remain (a segment stays a segment until it lands, and only
      # landing can make it idle).  Synth lanes ask it before splitting a
      # block at a grid point where they might fall asleep, so a lane
      # waiting out a long release (SoundFont kits release one-shots over
      # 100 s) isn't split at every grid point (sf2-cost-1).  Never true
      # when unsure (a time node of unknown range), so a lane that may sleep
      # is still split.
      def busy_through?(frames)
        return false unless @state[STATE_STAGE] == STAGE_SEGMENT && @names

        seg = @state[STATE_SEGMENT].to_i
        name = @names[seg] or return false
        t = min_segment_samples(name) or return false
        t *= @state[STATE_RELEASE_SCALE] if @release_node && seg >= @release_node
        # (a margin for single-precision time products)
        Envelope.length_samples(t) * 0.999 - @state[STATE_POSITION] > frames + 2
      end

      # The shortest the segment named +name+ can be, in samples, or nil if
      # unknown (see #busy_through?): its fixed length.
      def min_segment_samples(name)
        time = @times[name] or return nil
        return time.constant_samples(@sample_rate) unless time.node?

        held = resting_time(name)
        held && held * @sample_rate
      end

      # The seconds segment +name+'s time cell holds while it rests (its
      # number can't move within the block), or nil: any other node.
      def resting_time(name)
        return nil if @declared_cells.nil?
        c = cell_of(port_parameter(name))
        c && !c.awake? && c.spec.param.type != :duration && c.latest_value.is_a?(Numeric) ? c.latest_value : nil
      end

      # True when a one-shot has finished (see the class description).
      def ended?
        @state[STATE_STAGE] == STAGE_ENDED
      end

      # Ends the note it plays (idle at 0, as #reset leaves it), where its
      # output can't be heard: Notes#end_voice! ends a modulation envelope
      # this way once the voice's volume envelope has finished.
      def end_note!
        reset
      end

      # True if this envelope runs once by itself (no gate or trigger).
      def one_shot?
        @gate.nil? && @trigger.nil?
      end

      # Returns the envelope to its starting state (idle, or a one-shot that
      # starts on the next sample).  Will click if used on audio.
      def reset
        @state.fill(0)
        @state[STATE_STAGE] = one_shot? ? STAGE_PENDING : STAGE_IDLE
        @state[STATE_PEAK] = 1
        @state[STATE_W] = 1
        @state[STATE_G] = 1
        @state[STATE_RELEASE_SCALE] = 1
        self
      end

      # Returns +count+ samples of the envelope (an SFloat reused between
      # calls), or nil after a one-shot has ended (unless it holds its last
      # level; see #hold_last).
      def sample(count)
        run(count.round)
      end

      def sources
        s = {}
        @times.each { |name, src| s[name] = src.node if src.node? }
        s[:hold] = @hold.node if @hold && @hold.node?
        @levels.each { |name, l| s[level_key(name)] = l if l.respond_to?(:sample) }
        @curves.each { |name, c| s[curve_key(name)] = c if c.respond_to?(:sample) }
        s[:gate] = @gate if @gate.respond_to?(:sample)
        s[:trigger] = @trigger if @trigger.respond_to?(:sample)
        s[:velocity] = @velocity if @velocity.respond_to?(:sample)
        s[:choke] = @choke if @choke.respond_to?(:sample)
        s[:lift] = @lift if @lift.respond_to?(:sample)
        s[:octaves] = @octaves if @octaves.respond_to?(:sample)
        s
      end

      # Changes the sample rate (times in seconds keep their length in
      # seconds; the current segment is re-planned).
      def sample_rate=(new_rate)
        old_rate = @sample_rate
        super
        rescale_state(old_rate) if @sample_rate != old_rate
        changed!
        self
      end
      alias at_rate sample_rate=

      def to_s
        return "#{super} -- #{multi_to_s}" if multi?

        times = [@times[:attack], @times[:decay], sustain, @times[:release]].map { |t|
          t.is_a?(Numeric) ? MB::M.sigfigs(t, 4) : t.to_s
        }
        preset_shapes = ->(k) { self.class.shape_values(Curves.shape(k)) }
        names = Curves.presets.select { |_, e| e.settings[:curves] == @curves.values }.keys
        preset = names.find { |k| preset_shapes.(k) == @shapes } || names.first
        curves = preset || @curves.values.map { |c| c.is_a?(Numeric) ? MB::M.sigfigs(c, 4) : c.to_s }.join('/')
        shapes = " shape #{@shapes.values.join('/')}" unless preset_shapes.(preset) == @shapes
        "#{super} -- adsr(#{times.join(', ')}) curve #{curves}#{shapes}#{' retrigger add' if @retrigger == :add}#{' hold_last' if @hold_last}"
      end

      # The config Array for the kernels (see FastEnvelope.process).
      def kernel_config
        flags = 0
        flags |= FLAG_GATE if @gate
        flags |= FLAG_TRIGGER if @trigger
        flags |= FLAG_ONE_SHOT if one_shot?
        flags |= FLAG_LEGATO if held_by_gate?
        flags |= FLAG_OCTAVES if @octaves
        flags |= FLAG_LIFT if @lift
        flags |= FLAG_ADD if @retrigger == :add
        flags |= FLAG_ZERO if from_zero?
        flags |= FLAG_HOLD_LAST if @hold_last

        [
          flags,
          @release_node,
          *velocity_ends,
          @velocity_scale == :db ? 1 : 0,
          CHOKE_TIME * @sample_rate,
          CURVE_SCALE,
          S_SLOPE_TIME * @sample_rate,
          S_OVERSHOOT,
          *(@loop_node ? [@loop_node] : []),
        ]
      end

      # The Ruby mirror of MB::Sound::FastEnvelope.process (see
      # ext/mb/sound/fast_envelope/fast_envelope.c for the arguments and
      # algorithm).  Uses exactly the same operations, so the output and
      # state are identical.
      def self.process_ruby(out, state, times, curves, levels, hold, inputs, config, shapes)
        n = out.length
        nseg = times.length
        raise ArgumentError, 'Config must have 9 or 10 values' unless config.length == 9 || config.length == 10
        flags, release_node, velocity_low, velocity_high, velocity_db, choke_samples, curve_scale, slope_samples, overshoot, loop_node = config
        flags = Integer(flags)
        release_node = Integer(release_node)
        velocity_low = velocity_low.to_f
        velocity_high = velocity_high.to_f
        velocity_db = velocity_db.to_i != 0
        choke_samples = length_samples(choke_samples.to_f)
        curve_scale = curve_scale.to_f
        slope_samples = slope_samples.to_f
        overshoot = overshoot.to_f
        seg_shapes = shapes.map { |v| Integer(v) }
        raise ArgumentError, 'Times, curves, levels, and shapes must have the same number of segments' unless seg_shapes.length == nseg
        raise ArgumentError, "Unknown segment shape in #{shapes}" unless seg_shapes.all? { |v| v == SHAPE_EXP || v == SHAPE_S }

        raise ArgumentError, 'Release node out of range' unless release_node >= 1 && release_node < nseg
        loop_node = loop_node.nil? ? -1 : Integer(loop_node)
        raise ArgumentError, 'Loop node out of range' unless loop_node >= -1 && loop_node <= release_node

        has_gate = flags & FLAG_GATE != 0
        has_trigger = flags & FLAG_TRIGGER != 0
        one_shot = flags & FLAG_ONE_SHOT != 0
        legato = flags & FLAG_LEGATO != 0
        use_octaves = flags & FLAG_OCTAVES != 0
        has_lift = flags & FLAG_LIFT != 0
        add = flags & FLAG_ADD != 0
        zero = flags & FLAG_ZERO != 0
        hold_last = flags & FLAG_HOLD_LAST != 0

        seg_times = times.map { |v| signal(v, n, 0.0) }
        seg_curves = curves.map { |v| signal(v, n, 0.0) }
        seg_levels = levels.map { |v| signal(v, n, 0.0) }
        hold_sig = signal(hold, n, 0.0)
        raise ArgumentError, 'Inputs must be [gate, trigger, velocity, choke, lift, octaves]' unless inputs.length == 6
        gate_sig, trigger_sig, velocity_sig, choke_sig, lift_sig, octaves_sig = inputs.each_with_index.map { |v, idx|
          signal(v, n, [0.0, 0.0, 1.0, 0.0, 0.5, 0.0][idx])
        }

        st = state.to_a
        stage = st[STATE_STAGE].to_i
        seg = st[STATE_SEGMENT].to_i
        # (as the C kernel refuses; Envelope#restore_state keeps carried
        # states in range)
        raise ArgumentError, "Segment index #{seg} out of range in envelope state" unless seg >= 0 && seg < nseg
        e = st[STATE_POSITION]
        y = st[STATE_LEVEL]
        peak = st[STATE_PEAK]
        gate_prev = st[STATE_GATE] != 0
        planned = st[STATE_PLANNED] != 0
        plan_length = st[STATE_PLAN_LENGTH]
        plan_curve = st[STATE_PLAN_CURVE]
        plan_target = st[STATE_PLAN_TARGET]
        e0 = st[STATE_ANCHOR_POSITION]
        y0 = st[STATE_ANCHOR_LEVEL]
        scale = st[STATE_SCALE]
        w = st[STATE_W]
        g = st[STATE_G]
        linear = st[STATE_LINEAR] != 0
        trigger_prev = st[STATE_TRIGGER] != 0
        note_position = st[STATE_NOTE_POSITION]
        release_scale = st[STATE_RELEASE_SCALE]
        y_prev = st[STATE_PREV_LEVEL]
        plan_shape = st[STATE_PLAN_SHAPE].to_i
        # (a bad level, scaled or held, would stay for good where notes
        # connect: on from 0, with a new plan; see Finite)
        unless [y, y_prev, peak, y0, scale, w, g].all?(&:finite?)
          y = Finite.value(y)
          y_prev = Finite.value(y_prev)
          peak = Finite.value(peak)
          planned = false
        end
        u = st[STATE_PHASE]
        rate = st[STATE_RATE]
        s_anchor = st[STATE_S_ANCHOR]
        warp_inv = st[STATE_WARP_INV]
        warp_linear = st[STATE_WARP_LINEAR] != 0
        corr_slope = st[STATE_CORR_SLOPE]
        corr_time = st[STATE_CORR_TIME]
        corr_position = st[STATE_CORR_POSITION]
        # The S planner's own anchor, scale, and warp recursion (the C struct
        # env_s_plan), saved instead of the exp planner's while it plans
        s_e0, s_y0, s_scale, s_w, s_g = e0, y0, scale, w, g

        result = Array.new(n)

        n.times do |i|
          gate_now = has_gate && at(gate_sig, i) != 0
          start = stage == STAGE_PENDING
          landed = false
          loop_jumps = 0
          y_last = y

          if at(choke_sig, i) != 0 && (stage == STAGE_SEGMENT || stage == STAGE_SUSTAIN)
            stage = STAGE_CHOKE
            e = 0.0
            planned = false
          end

          if has_gate
            if gate_now && !gate_prev
              start = true
            elsif !gate_now && gate_prev && ((stage == STAGE_SEGMENT && seg < release_node) || stage == STAGE_SUSTAIN)
              stage = STAGE_SEGMENT
              seg = release_node
              e = 0.0
              planned = false
              release_scale = has_lift ? lift_scale(at(lift_sig, i)) : 1.0
            end
          end

          trigger_now = has_trigger && at(trigger_sig, i) > 0
          if trigger_now && !trigger_prev && !(legato && gate_prev && gate_now)
            start = true
          end
          trigger_prev = trigger_now

          if start
            peak = velocity_peak(at(velocity_sig, i), velocity_low, velocity_high, velocity_db)
            peak = add_peak(y, peak, velocity_low, velocity_high) if add
            if zero
              y = 0.0
              y_prev = 0.0
              y_last = 0.0
            end
            stage = STAGE_SEGMENT
            seg = 0
            e = 0.0
            planned = false
            note_position = 0.0
            release_scale = 1.0
          end

          gate_prev = gate_now

          loop do
            if !has_gate && ((stage == STAGE_SEGMENT && seg < release_node) || stage == STAGE_SUSTAIN) &&
                note_position >= length_samples(at(hold_sig, i))
              stage = STAGE_SEGMENT
              seg = release_node
              e = 0.0
              planned = false
              release_scale = has_lift ? lift_scale(at(lift_sig, i)) : 1.0
              next
            end

            if stage == STAGE_SEGMENT || stage == STAGE_CHOKE
              if stage == STAGE_CHOKE
                length = choke_samples
                curve = 0.0
                target = 0.0
              else
                t = at(seg_times[seg], i)
                length = length_samples(seg >= release_node ? t * release_scale : t)
                curve = at(seg_curves[seg], i)
                target = at(seg_levels[seg], i) * peak
              end
              curve = 0.0 unless curve.finite?

              if e >= length
                y = target
                e = 0.0
                planned = false
                landed = true

                if stage == STAGE_CHOKE || seg == nseg - 1
                  stage = one_shot ? STAGE_ENDED : STAGE_IDLE
                elsif seg == release_node - 1
                  if loop_node >= 0 && loop_jumps < MAX_LOOP_JUMPS
                    seg = loop_node
                    loop_jumps += 1
                  else
                    stage = STAGE_SUSTAIN
                  end
                else
                  seg += 1
                end

                next
              end

              shape = stage == STAGE_CHOKE ? SHAPE_EXP : seg_shapes[seg]

              if shape == SHAPE_S
                if !planned || length != plan_length || curve != plan_curve || target != plan_target || plan_shape != SHAPE_S
                  full = !planned || e == 0 || plan_shape != SHAPE_S || curve != plan_curve
                  timing = full || length != plan_length
                  c = curve * curve_scale

                  s_e0 = e > 0 ? e - 1 : 0.0
                  s_y0 = y
                  if e == 0
                    u = 0.0
                  elsif plan_shape != SHAPE_S
                    u = s_e0 / length
                  end

                  if full
                    warp_linear = c.abs < LINEAR_LIMIT
                    unless warp_linear
                      warp_inv = 1.0 / (1.0 - Math.exp(c))
                      s_w = Math.exp(c * u)
                    end
                  end
                  if timing
                    rate = (1.0 - u) / (length - s_e0)
                    s_g = Math.exp(c * rate) unless warp_linear
                  end

                  p = warp_linear ? u : (1.0 - s_w) * warp_inv
                  s_anchor = p * p * (3.0 - 2.0 * p)
                  span = 1.0 - s_anchor
                  s_scale = span > 0 ? (target - s_y0) / span : 0.0

                  corr_position = 0.0
                  corr_time = 0.0
                  corr_slope = 0.0
                  unless landed
                    dp = warp_linear ? 1.0 : -c * s_w * warp_inv
                    corr_slope = (y - y_prev) - s_scale * (6.0 * p * (1.0 - p)) * dp * rate
                    if corr_slope != 0
                      step = (target - s_y0).abs
                      step = MIN_STEP if step < MIN_STEP
                      limit = 27.0 * overshoot * step / (4.0 * corr_slope.abs)
                      corr_time = length - s_e0
                      corr_time = slope_samples if slope_samples < corr_time
                      corr_time = limit if limit < corr_time
                      corr_time = 1.0 if corr_time < 1
                    end
                  end

                  planned = true
                  plan_length = length
                  plan_curve = curve
                  plan_target = target
                  plan_shape = SHAPE_S
                end

                if e > s_e0
                  u += rate
                  s_w *= s_g unless warp_linear
                end
                corr_position += 1

                p = warp_linear ? u : (1.0 - s_w) * warp_inv
                y = s_y0 + s_scale * (p * p * (3.0 - 2.0 * p) - s_anchor)
                if corr_position < corr_time
                  x = corr_position / corr_time
                  h = 1.0 - x
                  y += corr_slope * corr_time * (x * h * h)
                end

                e += 1
                break
              end

              if !planned || length != plan_length || curve != plan_curve || target != plan_target || plan_shape != SHAPE_EXP
                planned = true
                plan_length = length
                plan_curve = curve
                plan_target = target
                plan_shape = SHAPE_EXP
                e0 = e > 0 ? e - 1 : 0.0
                y0 = y

                rem = length - e0
                if length.infinite?
                  linear = true
                  scale = 0.0
                else
                  k = curve * curve_scale / length
                  if (k * rem).abs < LINEAR_LIMIT
                    linear = true
                    scale = (target - y0) / rem
                  else
                    linear = false
                    scale = (target - y0) / (1.0 - Math.exp(k * rem))
                    w = 1.0
                    g = Math.exp(k)
                  end
                end
              end

              if linear
                y = y0 + scale * (e - e0)
              else
                w *= g if e > e0
                y = y0 + scale * (1.0 - w)
              end

              e += 1
              break
            end

            if stage == STAGE_SUSTAIN
              if has_gate && !gate_now
                stage = STAGE_SEGMENT
                seg = release_node
                e = 0.0
                planned = false
                release_scale = has_lift ? lift_scale(at(lift_sig, i)) : 1.0
                next
              end

              y = at(seg_levels[release_node - 1], i) * peak
              e += 1
              break
            end

            # Idle or ended: 0, or the last level with FLAG_HOLD_LAST
            y = 0.0 unless hold_last
            break
          end

          y_prev = y_last
          note_position += 1
          result[i] = use_octaves ? 2.0 ** (y * at(octaves_sig, i)) : y
        end

        out[0..] = result unless n == 0

        e0, y0, scale, w, g = s_e0, s_y0, s_scale, s_w, s_g if plan_shape == SHAPE_S

        state[0..] = [
          stage, seg, e, y, peak, gate_prev ? 1 : 0, planned ? 1 : 0, plan_length, plan_curve, plan_target,
          e0, y0, scale, w, g, linear ? 1 : 0, trigger_prev ? 1 : 0, note_position, release_scale,
          y_prev, plan_shape, u, rate, s_anchor, warp_inv, warp_linear ? 1 : 0, corr_slope, corr_time, corr_position
        ]

        out
      end

      # Mirror of the C env_length: whole samples, 0 for negative or NaN.
      def self.length_samples(t)
        return 0.0 unless t > 0
        return t if t.infinite?
        t.round.to_f
      end

      # Mirror of the C env_lift_scale: the release time multiplier for
      # release velocity +lift+ (see #initialize).
      def self.lift_scale(lift)
        lift = 0.0 unless lift >= 0
        lift = 1.0 if lift > 1
        2.0 ** ((0.5 - lift) * 2.0)
      end

      # Mirror of the C env_peak.
      def self.velocity_peak(v, low, high, db)
        v = 0.0 unless v >= 0
        v = 1.0 if v > 1
        Param::Scale.value(v, low, high, db ? :exp : :linear) # (the one range mapping; C env_peak computes the same)
      end

      # Mirror of the C env_add_peak: the peak of a note that starts at
      # level +y+ with velocity peak +p+ in :add retrigger mode (see the
      # class description).
      def self.add_peak(y, p, low, high)
        a = y.abs
        sum = Math.sqrt(a * a + p * p)
        vmax = low.abs > high.abs ? low.abs : high.abs
        cap = p * ADD_LIMIT
        cap = vmax if cap > vmax
        cap = a if a > cap
        sum > cap ? cap : sum
      end

      # A kernel signal for .process_ruby: a Float or an Array of Floats.
      def self.signal(v, n, nil_value)
        case v
        when nil then nil_value
        when Numo::NArray
          raise ArgumentError, 'Signals must be 1D' unless v.ndim == 1
          raise ArgumentError, "Signal length #{v.length} does not match the output length #{n}" unless v.length == n
          v = Numo::DFloat.cast(v) unless v.is_a?(Numo::SFloat) || v.is_a?(Numo::DFloat)
          v.to_a
        else
          Float(v)
        end
      end

      def self.at(signal, i)
        signal.is_a?(Array) ? signal[i] : signal
      end

      private_class_method :signal, :at

      private

      # Runs the kernel (Kernels.envelope: C, or the Ruby mirror) for
      # +count+ samples.
      def run(count)
        return nil if ended? && !@hold_last

        @buf = Numo::SFloat.zeros(count) if @buf.nil? || @buf.length != count

        # Constant arguments are computed once (see #changed!); nodes are
        # read into the same Arrays every buffer.
        args = @args ||= kernel_args
        times, curves, levels, inputs, config, _hold, shapes = args
        @names.each_with_index do |s, i|
          times[i] = read_length(s, @times[s], count) if @times[s].node?
          curves[i] = read_param(curve_key(s), @curves[s], count, held: true) unless @curves[s].is_a?(Numeric)
          levels[i] = read_param(level_key(s), @levels[s], count, held: true) unless @levels[s].is_a?(Numeric)
        end
        hold = args[5]
        hold = read_length(:hold, @hold || default_hold, count) if hold.nil?
        inputs[0] = read_input(:gate, @gate, count, 0.0) if @gate.respond_to?(:sample)
        inputs[1] = read_input(:trigger, @trigger, count, 0.0) if @trigger.respond_to?(:sample)
        inputs[2] = read_input(:velocity, @velocity, count, nil) if @velocity.respond_to?(:sample)
        inputs[3] = read_input(:choke, @choke, count, 0.0) if @choke.respond_to?(:sample)
        inputs[4] = read_input(:lift, @lift, count, nil) if @lift.respond_to?(:sample)
        inputs[5] = read_param(:octaves, @octaves, count) if @octaves.respond_to?(:sample)

        return idle_buffer(count) if quiet_idle?(inputs, config)

        Kernels.envelope(@buf, @state, times, curves, levels, hold, inputs, config, shapes)

        @buf
      end

      # True if the envelope is idle and stays idle for this buffer: no gate
      # was high at the end of the last buffer, and the gate and trigger
      # inputs are absent, zero, or frozen buffers already found quiet (see
      # #quiet?).  Updates the state as the kernel would (the level stays
      # 0, the trigger edge detector resets, and the note position
      # advances), so #run can skip the kernel.  Not with octaves (the
      # output would be 2 ** (0 * octaves)), nor while #hold_last holds a
      # level other than 0.
      def quiet_idle?(inputs, config)
        return false unless @state[STATE_STAGE] == STAGE_IDLE && @state[STATE_GATE] == 0
        return false if @hold_last && @state[STATE_LEVEL] != 0
        return false if config[0] & FLAG_OCTAVES != 0
        return false unless quiet?(:gate, inputs[0]) && quiet?(:trigger, inputs[1])

        @state[STATE_LEVEL] = 0
        @state[STATE_PREV_LEVEL] = 0
        @state[STATE_TRIGGER] = 0
        @state[STATE_NOTE_POSITION] += @buf.length
        true
      end

      # True if a gate (+key+ :gate; every sample 0) or trigger (:trigger;
      # no sample above 0) input can't start a note: nil, a number, or a
      # frozen buffer (remembered with its generation; see
      # GraphNode::FrozenView).
      def quiet?(key, value)
        return true if value.nil?
        return key == :gate ? value == 0 : value <= 0 if value.is_a?(Numeric)

        k = (@quiet[key] ||= GraphNode::FrozenView::Key.new)
        return true if k.match?(value)
        return false unless value.frozen?

        quiet = key == :gate ? value.max == 0 && value.min == 0 : value.max <= 0
        k.set(value) if quiet
        quiet
      end

      # A frozen buffer of zeros for an idle envelope (see #quiet_idle?).
      def idle_buffer(count)
        @idle_buf = Numo::SFloat.zeros(count).freeze if @idle_buf.nil? || @idle_buf.length != count
        @idle_buf
      end

      # Sets #legato (without its #changed!).
      def legato=(on)
        @legato = MIDI::Touching.legato(on, 'Envelope')
      end

      # Whether triggers while the gate is held keep the stage (the kernel's
      # FLAG_LEGATO).
      def held_by_gate?
        !!@legato
      end

      # Whether the kernel drops to zero at every strike (its FLAG_ZERO).
      def from_zero? = @retrigger == 1

      # #retrigger and #legato as they play, for their knobs (:add starts from
      # where it is, as 0 does; its knob turned away and back is :add again).
      def shown_retrigger = @retrigger == :add ? 0.0 : @retrigger.to_f
      def shown_legato = !!@legato

      # Forgets the cached kernel arguments after a parameter change.
      def changed!
        @args = nil
        Plan.changed(self) # plans read constants when they compile
      end

      # Segment +index+'s shape becomes +shape+ while it plays: a segment
      # in progress goes on from its level (the kernel re-plans it; see
      # #shape), with no compile.
      def switch_shape(index, shape)
        @shapes = @shapes.merge(@names[index] => shape)
        @args = nil
      end

      # Kernel arguments with constants filled in (nil for nodes): [times,
      # curves, levels, inputs, config, hold, shapes].
      def kernel_args
        times = @names.map { |s| @times[s].node? ? nil : @times[s].constant_samples(@sample_rate) }
        curves = @names.map { |s| @curves[s].is_a?(Numeric) ? @curves[s] : nil }
        levels = @names.map { |s| @levels[s].is_a?(Numeric) ? @levels[s] : nil }
        inputs = [@gate, @trigger, @velocity, @choke, @lift, @octaves].map { |v| v.respond_to?(:sample) ? nil : v }

        hold_source = @hold == false ? nil : (@hold || default_hold)
        hold = hold_source.nil? ? Float::INFINITY : (hold_source.node? ? nil : hold_source.constant_samples(@sample_rate))

        shapes = @names.map { |s| SHAPES.fetch(@shapes[s]) }

        [times, curves, levels, inputs, kernel_config, hold, shapes]
      end

      # Reads a length source in samples (a number or NArray).  Lengths from
      # nodes that ended keep their last value.
      #
      # A knob that held one number for the whole buffer gives that number
      # in samples as a number length gives it (Length::Source#
      # constant_samples: the double, snapped), so a cell plays bit for bit
      # as the time it replaced (GraphNode::Held.exact_value; plans read it
      # alike, Plan::Op::LengthSamples).
      def read_length(key, source, count)
        data = source.samples(count, @sample_rate)
        out = fit(key, data, count)
        return out unless source.node? && data.respond_to?(:length) && data.length >= count

        held = GraphNode::Held.exact_value(source.node)
        return out if held.nil?

        Length.snap(source.unit == :seconds ? held * @sample_rate : held.to_f)
      end

      # Reads a parameter (a number or a node's buffer).  Nodes that ended
      # keep their last value.  With +held+ (curves and levels), a knob
      # that held one number for the whole buffer gives that number (see
      # #read_length).
      def read_param(key, value, count, held: false)
        return value unless value.respond_to?(:sample)

        data = value.sample(count)
        out = fit(key, data, count)
        if held && data.respond_to?(:length) && data.length >= count && (h = GraphNode::Held.exact_value(value))
          return h
        end
        out
      end

      # Reads an input (nil, a number, or a node's buffer).  Inputs that end
      # read as +ended_value+ (0 for gates, triggers, and chokes; the last
      # velocity for velocity).
      def read_input(key, value, count, ended_value)
        return value unless value.respond_to?(:sample)

        data = value.sample(count)
        if data.nil?
          return ended_value.nil? ? @last.fetch(key, key == :lift ? 0.5 : 1.0) : ended_value
        end

        fit(key, data, count, pad: ended_value)
      end

      # Returns +data+ fitted to +count+ samples (padded with +:pad+, or the
      # last value if +:pad+ is nil), remembering its last value for when its
      # node ends.  Numbers are returned unchanged; nil gives the last value.
      #
      # A frozen buffer of +count+ samples seen last time for +key+ with the
      # same generation (e.g. a Notes node's constant buffer; see
      # GraphNode::FrozenView) is returned at once: it holds the same
      # values, so its last value is already remembered.
      def fit(key, data, count, pad: nil)
        return @last.fetch(key, 0.0) if data.nil?
        return data if data.is_a?(Numeric)

        k = (@fitted[key] ||= GraphNode::FrozenView::Key.new)
        return data if data.length == count && k.match?(data)

        if data.is_a?(Numo::SFloat) || data.is_a?(Numo::DFloat)
          k.set(data)
        else
          k.clear
        end

        data = data.real if data.is_a?(Numo::SComplex) || data.is_a?(Numo::DComplex)
        @last[key] = data[-1] unless data.empty?

        if data.length > count
          data = data[0...count]
        elsif data.length < count
          padded = Numo::SFloat.new(count).fill(pad || @last.fetch(key, 0.0))
          padded[0...data.length] = data
          data = padded
        end

        data
      end

      # The default hold (see #initialize) as a length source.
      def default_hold
        @default_hold ||= Length::Source.new([2.0 * @names[0...@release_node].map { |n| fixed_seconds(@times[n]) }.inject(:+), MIN_HOLD].max)
      end

      # The key for the last values of segment +name+'s curve node (see
      # #fit).
      def curve_key(name)
        CURVE_KEYS[name] || :"#{name}_curve"
      end

      # The key for segment +name+'s level node in #sources and #fit
      # (:sustain for ADSR envelopes, as before multi-segment envelopes).
      def level_key(name)
        multi? ? :"#{name}_level" : :sustain
      end

      # The segment name for a name or 0-based index.
      def segment_name(name)
        return @names.fetch(name) { raise ArgumentError, "No segment #{name} (#{@names.length} segments)" } if name.is_a?(Integer)
        raise ArgumentError, "Unknown segment #{name.inspect} (#{@names.join(', ')})" unless @names.include?(name)
        name
      end

      # Sets up the segments of a multi-segment envelope from +list+ (see
      # #initialize) and returns the normalized list of [level, time, curve,
      # shape].
      def setup_segments(list, release_at, loop)
        raise ArgumentError, "A segment list must be an Array (got #{list.inspect})" unless list.is_a?(Array)
        unless list.length.between?(2, MAX_SEGMENTS)
          raise ArgumentError, "Envelopes need 2 to #{MAX_SEGMENTS} segments (got #{list.length})"
        end

        list = list.map { |seg| normalize_segment(seg) }
        @names = list.length.times.map { |i| :"t#{i + 1}" }.freeze
        @release_node = segment_index(release_at.nil? ? list.length - 1 : release_at, 'release_at')
        raise ArgumentError, "release_at: must be from 1 to #{list.length - 1} (got #{release_at.inspect})" unless @release_node.between?(1, list.length - 1)

        @loop_node = case loop
                     when nil, false then nil
                     when true then 0
                     else segment_index(loop, 'loop')
                     end
        if @loop_node && !@loop_node.between?(0, @release_node)
          raise ArgumentError, "loop: must be a segment from 0 to the release segment #{@release_node} (got #{loop.inspect})"
        end

        list.each_with_index do |(level, time, _, _), i|
          set_level(@names[i], level)
          set_time(@names[i], time)
        end

        list
      end

      # A segment as [level, time, curve, shape] from an Array or a Hash with
      # :level, :time, :curve, :shape.
      def normalize_segment(seg)
        case seg
        when Array
          raise ArgumentError, "Segments are [level, time, curve, shape] (got #{seg.inspect})" unless seg.length.between?(2, 4)
          seg.values_at(0, 1, 2, 3)
        when Hash
          extra = seg.keys - [:level, :time, :curve, :shape]
          raise ArgumentError, "Unknown segment keys #{extra.inspect}" unless extra.empty?
          raise ArgumentError, "Segments need a level and a time (got #{seg.inspect})" unless seg.key?(:level) && seg.key?(:time)
          seg.values_at(:level, :time, :curve, :shape)
        else
          raise ArgumentError, "Segments are [level, time, curve, shape] Arrays or Hashes (got #{seg.inspect})"
        end
      end

      # The 0-based index for a segment index or name (:t1 is 0).
      def segment_index(value, what)
        case value
        when Integer then value
        when Symbol
          idx = @names.index(value)
          raise ArgumentError, "Unknown segment #{value.inspect} for #{what}: (#{@names.join(', ')})" unless idx
          idx
        else
          raise ArgumentError, "#{what}: must be a segment index or name (got #{value.inspect})"
        end
      end

      # Applies the curves and shapes given in a segment list.
      def apply_segment_styles(list)
        curves = @names.zip(list).filter_map { |n, seg| [n, seg[2]] unless seg[2].nil? }.to_h
        shapes = @names.zip(list).filter_map { |n, seg| [n, seg[3]] unless seg[3].nil? }.to_h
        curve(curves) unless curves.empty?
        shape(shapes) unless shapes.empty?
      end

      # #to_s for multi-segment envelopes.
      def multi_to_s
        num = ->(v) { v.is_a?(Numeric) ? MB::M.sigfigs(v, 4) : v.to_s }
        segs = @names.each_with_index.map { |n, i|
          mark = i == @release_node ? '| ' : ''
          mark += '@' if i == @loop_node
          "#{mark}#{num.(@levels[n])}/#{num.(@times[n].length)}"
        }
        "env(#{segs.join(', ')}) curve #{@curves.values.map(&num).join('/')}#{' retrigger add' if @retrigger == :add}#{' hold_last' if @hold_last}"
      end

      # A time in seconds for defaults (0 for graph nodes).
      def fixed_seconds(source)
        segment_seconds(source) || 0.0
      end

      # A length source in seconds (Durations at the current tempo), or nil
      # if it comes from a graph node.
      def segment_seconds(source)
        return nil if source.node? && source.tempo_node.nil?
        Length.seconds(source.length, sample_rate: @sample_rate).to_f
      end

      # Takes a setting between notes' ends: no plan compiles
      # (Plan::Op::Envelope#live_settings), and a note that sounds keeps its
      # state.
      def take_setting
        yield
        @args = nil
      end

      # The least peak dB scaling runs from (-60 dB), where the setting is 0
      # or less: there is no curve in dB from silence.
      VELOCITY_FLOOR = 1e-3

      # The peaks of the softest and the hardest note as velocity runs
      # between them.  (Here, not where they are set: any scale plays with
      # any peaks, whichever was turned first.)
      def velocity_ends
        return [@velocity_low, @velocity_high] unless @velocity_scale == :db
        [MB::M.max(@velocity_low, VELOCITY_FLOOR), MB::M.max(@velocity_high, VELOCITY_FLOOR)]
      end

      # The hold given in seconds where nothing gates the envelope, its node,
      # or nil.
      def fixed_hold
        return nil unless @gate.nil? && @hold
        return @hold.node if @hold.node? && @hold.tempo_node.nil?
        t = @hold.length
        Length.seconds(t, sample_rate: @sample_rate).to_f if t.is_a?(Numeric) || ((t.is_a?(Length::Seconds) || t.is_a?(Length::Samples)) && t.fixed?)
      end

      # Segment +index+'s time as given for the declared parameters (a
      # NoteEnvelope's before GM2 scaling; see #preview_time_source): a
      # number of seconds, a tempo length (a Sequence::Duration: in a
      # container its cell holds the length and the envelope reads it in
      # seconds at the current tempo, GraphNode::Declared#attach_cell), or
      # a node, else nil (a gateless one-shot).
      def declared_time(index)
        # (without a gate or a hold of its own, it releases at one worked out
        # from its fixed times: a cell there would hold it only MIN_HOLD)
        return nil if @gate.nil? && @hold.nil?
        name = @names[index]
        t = respond_to?(:base_times, true) && @base_times&.key?(name) ? @base_times[name] : @times[name].length
        return t.to_f if t.is_a?(Numeric)
        return t if t.is_a?(MB::Sound::Sequence::Duration)
        return t if t.respond_to?(:sample) && !t.is_a?(MB::Sound::Length)
        if (t.is_a?(MB::Sound::Length::Seconds) || t.is_a?(MB::Sound::Length::Samples)) && t.fixed?
          return MB::Sound::Length.seconds(t, sample_rate: @sample_rate).to_f
        end
        nil
      end

      # Checks a level parameter: a number or graph node (a sampler branch).
      def param(value, name)
        return value.to_f if value.is_a?(Numeric)
        raise ArgumentError, "#{name} must be a number or graph node (got #{value.inspect})" unless value.respond_to?(:sample)
        value.get_sampler
      end

      # Checks an input: nil, a number, or a graph node (a sampler branch).
      def input(value, name)
        return nil if value.nil?
        return value.to_f if value.is_a?(Numeric)
        raise ArgumentError, "#{name} must be a graph node or number (got #{value.inspect})" unless value.respond_to?(:sample)
        value.get_sampler
      end

      Kernels.register :envelope, c: FastEnvelope.method(:process), ruby: Envelope.method(:process_ruby)
    end
  end
end

require_relative 'envelope_plan'
require_relative 'envelope_preview'
