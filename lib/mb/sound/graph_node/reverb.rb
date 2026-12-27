require 'set'

module MB
  module Sound
    module GraphNode
      # An artificial reverberation algorithm based on a presentation by
      # Geraint Luff at ADC21.  The basic algorithm is a number of
      # delay-and-mix diffusion steps followed by a feedback delay network.
      #
      # The network runs one sample at a time in C (Reverb::Network over
      # MB::Sound::FastReverb), so its feedback loops are exactly the line
      # delays at every buffer size, and it can modulate its delays and
      # process the sound inside the feedback loop (damping, highpass,
      # saturation, bit crushing, shimmer, freeze; see #initialize).
      #
      # Gains are energy-normalized for any channel and stage count: the
      # inputs are spread over the lines at 1/sqrt(lines per input), the
      # diffusion stages' Hadamard matrices are orthogonal (1/sqrt(N)), the
      # feedback matrix is a Householder reflection, and each output's
      # group of lines is scaled by sqrt(N / group size), so with stereo in
      # and out a +:wet:+ of 1 gives each output about its input's energy
      # before the feedback network's decay adds its own.  Other input and
      # output counts follow Reverb.channel_trim (mono in or out +3 dB
      # each, as before 2026-10-10).
      #
      # A long decay is loud and a short one quiet, so #reverb takes the
      # network's own level off again (Makeup): there, +:wet:+ 1 is as loud
      # as the dry sound from every preset.
      #
      # See MB::Sound::GraphNode#reverb for a starting point for parameters,
      # as it's easy to make something that sounds bad.
      #
      # Reference video: https://www.youtube.com/watch?v=6ZK2Goiyotk
      #
      # Excellent reference on artificial reverb I only found after
      # implementing all of this:
      # https://ccrma.stanford.edu/~jos/pasp/Artificial_Reverberation.html
      #
      # Example (bin/sound.rb):
      #     play file_input('sounds/drums.flac').reverb
      #     play file_input('sounds/drums.flac').reverb(room_size: 0.7, decay: 3, damping: 0.4)
      class Reverb
        include GraphNode
        include GraphNode::SampleRateHelper
        include MultiOutput
        # (its network's kernel, input position, and predelays move to a
        # rebuilt reverb of the same design: #carry_adopt)
        node_traits memory: :long, carry: :adopt

        # The extra loop time (samples at FEEDBACK_BLOCK_RATE) of the
        # classic presets: until 2026-10-10 the feedback network read its
        # feedback this much later than its output taps (1024 samples, the
        # block size the presets were tuned at in 2026-01; see the git
        # history), so each loop was its line delay plus 21.3 ms.  The
        # presets keep that loop timing (+:loop_extra:+ CLASSIC_LOOP_EXTRA)
        # by reading each line at two points, so they sound as they did.
        FEEDBACK_BLOCK = 1024

        # The sample rate FEEDBACK_BLOCK is counted at.
        FEEDBACK_BLOCK_RATE = 48000

        # The classic presets' extra loop time in seconds (see
        # FEEDBACK_BLOCK).
        CLASSIC_LOOP_EXTRA = FEEDBACK_BLOCK.to_r / FEEDBACK_BLOCK_RATE

        # Feedback-stage modulation presets (see #initialize's
        # +:modulation:+).  Depths in seconds, rates in Hz, +:spread:+ the
        # per-line rate spread (rates 1 - spread to 1 + spread times
        # +:rate:+).  From common practice (design/notes/reverbs.md): ValhallaRoom
        # ~0.5 Hz to smooth, >1 Hz to chorus; Dattorro's plate tank
        # ~0.17-0.27 ms at ~1 Hz; Lexicon "wander" is random.  How far a
        # held note's pitch swings goes with depth times rate: about 12 cents
        # with :chorus, 70 with :seasick (the maintainer swapped the two
        # swings by ear, 2026-12-23; until then :chorus was 2 ms at 1.5 Hz
        # and :seasick 6 ms at 0.3 Hz, about 65 and 12 cents).  In a small
        # room :seasick is deeper than the shortest lines are long: those
        # stop at zero delay for part of each swing.
        MODULATION = {
          subtle: { depth: 0.00025, rate: 0.5, shape: :smooth, spread: 0.3 },
          lush: { depth: 0.0008, rate: 0.8, shape: :smooth, spread: 0.3 },
          chorus: { depth: 0.0004, rate: 1.5, shape: :sine, spread: 0.2 },
          seasick: { depth: 0.015, rate: 0.6, shape: :smooth, spread: 0.5 },
        }.freeze

        # The MODULATION presets deep enough to sweep the room's low modes
        # across held bass notes, which swell: a reverb with one of them
        # cuts the bass at LOW_CUT unless told otherwise (#initialize's
        # +:low_cut:+; the maintainer picked the cut on every item he
        # judged, 2026-12-21).
        CUT_MODULATION = %i[lush chorus seasick].freeze

        # Diffusion-stage modulation presets (see +:diffusion_modulation:+):
        # much shallower, since modulating short diffusers soon sounds like
        # "water sloshing around in a metal pan" (Sean Costello).
        DIFFUSION_MODULATION = {
          subtle: { depth: 0.00005, rate: 0.7, shape: :sine, spread: 0.3 },
          lush: { depth: 0.0002, rate: 0.5, shape: :smooth, spread: 0.3 },
          chorus: { depth: 0.0005, rate: 1.2, shape: :sine, spread: 0.3 },
          seasick: { depth: 0.002, rate: 0.4, shape: :smooth, spread: 0.5 },
        }.freeze

        # How far a plain number's frequency shifts spread around it (see
        # #initialize's +:shift:+: lines in +/- pairs from 0.7 to 1.3 times
        # the number), as the modulation rates' default.
        SHIFT_SPREAD = 0.3

        # A bass cut for the frequency shifts when one is asked for without
        # a frequency (+shift_low_cut: true+; see #initialize's
        # +:shift_low_cut:+).  Off unless asked for (the maintainer,
        # 2026-12-14: "Bass cut useful, should be an option"; he picked 100
        # Hz for the ringing room).
        SHIFT_LOW_CUT = 100.0

        # The bass cut of +low_cut: true+ (the maintainer's pick with :lush,
        # 2026-12-19).
        LOW_CUT = 80.0

        # The input's bass cut of +input_low_cut: true+ (the maintainer's pick
        # for drums, 2026-12-23), and its Q.
        INPUT_LOW_CUT = 150.0
        INPUT_LOW_CUT_QUALITY = 0.7

        # How +:shimmer:+ makes its octaves (see #initialize).
        SHIMMER_MODES = %i[grains spectral].freeze

        # The :shimmer preset's sound until 2026-12-24, which documents saved
        # before then keep (GraphIO::FORMATS :spectral_shimmer).
        OLD_SHIMMER = { shimmer: 0.5, shimmer_mode: :grains }.freeze

        # When the :spectral shimmer's first and second shifts reach the
        # reverb, in seconds after the input (the shifter's latency
        # included), and the shifter's window: the timing the maintainer
        # picked by ear, 2026-12-23.
        SHIMMER_ARRIVALS = [0.32, 0.67].freeze
        SHIMMER_SPECTRAL_WINDOW = 0.17

        # The largest modulation depth (seconds) the lines are sized for
        # when a depth is a node (or the modulation preset's own depth if
        # deeper; pass +max_depth:+ in the modulation Hash for more).
        DEFAULT_MAX_DEPTH = 0.01

        # Defaults of the room-size layout (see #reverb's factory form).
        ROOM_DEFAULTS = {
          room_size: 0.5,
          decay: 2.0,
          damping: 0.6,
          channels: 8,
          stages: 4,
          modulation: :subtle,
          predelay: 0,
          dry: 1,
          wet: 1,
          seed: 0,
        }.freeze

        # What the presets and the room-size form (nil) had for +:wet:+ and
        # +:level:+ until 2026-12-25, when each network played at its own
        # level, as sets, library files, and takes from before then still do
        # (Reverb.old_levels, OldLevels; GraphIO::FORMATS :even_reverbs).  OLD_LEVELS_OF names the presets
        # there were.
        OLD_LEVELS = Hash.new({ wet: -6.db }.freeze).update(
          room: { wet: -10.db, lines: [8, 4] },
          hall: { wet: -20.db, lines: [8, 4] },
          stadium: { wet: -6.db, lines: [4, 3] },
          space: { wet: -4.5.db, lines: [16, 4] },
          default: { wet: 1, lines: [8, 4] },
        ).freeze

        OLD_LEVELS_OF = %i[room hall stadium space plate shimmer grit lofi gated drone spin rise fall default].freeze

        # Diffusion delay range (seconds) of the room-size layout at
        # room_size 1 (scaled by 0.3 + 0.7 * room_size).
        ROOM_DIFFUSION_RANGE = 0.001..0.015

        # Feedback delay range (seconds) of the room-size layout at
        # room_size 1.
        ROOM_FEEDBACK_RANGE = 0.015..0.120

        # The gain of the pre-2026-10-10 (unnormalized) network with +n+
        # lines and +stages+ diffusion stages relative to the normalized one
        # for stereo in and out (old: every input on each of its lines at
        # gain 1, Hadamard matrices of +/-1, wet scaled by 1 / (stages *
        # n**2), or 1 / n without stages; new: see the class comment).
        # The classic presets had it as their +:level:+ (OLD_LEVELS).
        def self.classic_level(n, stages)
          old = stages == 0 ? 1.0 / n : 1.0 / (stages * n * n)
          Math.sqrt(n / 2.0) * n**(stages / 2.0) * old / Math.sqrt(2)
        end

        # The wet level for +inputs+ input and +outputs+ output channels
        # relative to stereo in and out: 2 / sqrt(inputs * outputs), so the
        # reverb answers the inputs' mean power and spreads one total wet
        # energy over its outputs (user's decision, 2026-10-10: mono inputs
        # and mono outputs got 3 dB quieter each with the energy-normalized
        # gains; this restores the pre-2026-10-10 levels for every channel
        # count, so a mono source and the same source on both stereo
        # channels sound equally wet, a mono output carries the energy of a
        # stereo pair, and surround or per-voice bundles follow the same
        # rule: 6 outputs -4.8 dB each, 8 voice inputs -6 dB each).  Stereo
        # in and out (and the classic presets' calibration) are unchanged.
        def self.channel_trim(inputs, outputs)
          2.0 / Math.sqrt(inputs * outputs)
        end

        # The law +:mix:+ follows on the wet and dry levels (wet x mix, dry x
        # (1 - mix): BlendMethods.gains' :linear), for knobs that stand for
        # it (Arrangement::TrackKnobs::INSERT_MIX; reverb-mix-1).
        MIX_LAW = :linear

        # +params+ (a shipped preset's settings, or the room-size form's where
        # +preset+ is nil) with the levels they had before the make-up gain.
        def self.old_levels(preset, params)
          old = OLD_LEVELS[preset]
          params.except(:level).merge(wet: old[:wet], makeup: OldLevels::OWN, **(old[:lines] ? { level: classic_level(*old[:lines]) } : {}))
        end

        # Whether a reverb whose call and preset don't say (OldLevels) gets
        # the make-up gain: true, but false inside .with_makeup(false) (an
        # older document loading), while a take from before it replays
        # (Session#reverb_makeup), and in what that take defined
        # (Session::Container#reverb_makeup).
        def self.default_makeup
          given = Thread.current[:mb_sound_reverb_makeup]
          return given unless given.nil?
          return true unless defined?(MB::Sound::Session)
          return false if MB::Sound::Session::Container.current&.reverb_makeup == false
          !old_session?
        end

        # True while a take from before the make-up gain replays in the
        # running Session.
        def self.old_session?
          session = MB::Sound::Session.context&.session
          session.respond_to?(:reverb_makeup) && session.reverb_makeup == false
        end

        # Gives reverbs made in the block that don't say the make-up gain
        # (+on+ true) or their networks' own level (false).  Returns the block's value.
        def self.with_makeup(on, &) = MB::Sound::Internal.with_local(:mb_sound_reverb_makeup, on, &)

        # +entry+, or a shipped reverb preset's as it was before the make-up
        # gain where .default_makeup is false (OldLevels; alone or with methods, a Library::Composed).
        def self.entry_as_of(entry)
          return entry if default_makeup
          return entry.with(entry: entry_as_of(entry.entry)) if entry.is_a?(MB::Sound::Library::Composed)
          return entry unless entry.is_a?(MB::Sound::Library::Entry) && entry.family == :reverb && entry.kind == :effect && entry.shelf&.shipped? && OLD_LEVELS_OF.include?(entry.name)
          entry.settings.key?(:makeup) ? entry : entry.with(makeup: OldLevels::OWN)
        end

        # [dry, wet] linear levels a preset's +settings+ play (a Hash as
        # Reverb.preset_settings gives; the room-size form's defaults where
        # it sets none, else #initialize's 1 and 1), before +:mix:+ and
        # +:level:+, for the mix knob's start (BlendMethods.mix_of).
        def self.preset_levels(settings)
          s = settings.key?(:room_size) ? ROOM_DEFAULTS.merge(settings) : settings
          [(s[:dry] || 1).to_f, (s[:wet] || 1).to_f]
        end

        # [dry, wet] for a knob at +mix+ on a preset whose own balance +dry+
        # and +wet+ sits at +start+: only the dry sound at 0, that balance at
        # +start+, only the reverb, as loud, at 1, and straight lines between.
        def self.balance(mix, start, dry, wet)
          m = mix.to_f.clamp(0.0, 1.0)
          return [1.0 + (dry - 1.0) * m / start, wet * m / start] if m < start
          u = start < 1 ? (m - start) / (1.0 - start) : 0.0
          [dry * (1.0 - u), wet + (1.0 - wet) * u]
        end

        # True if a reverb with feedback +modulation+ (the +:modulation:+
        # setting) and +shift_low_cut+ that gives no +:low_cut:+ cuts the
        # bass (see CUT_MODULATION; a reverb runs one cut or the other).
        def self.cut_by_default?(modulation, shift_low_cut = nil)
          hz = shift_low_cut.is_a?(MB::Sound::Pitch) ? shift_low_cut.frequency : shift_low_cut
          return false if hz && hz != 0

          CUT_MODULATION.include?(modulation.is_a?(Hash) ? modulation[:preset] : modulation)
        end

        # The size in Hz of a +:shift:+ or +:diffusion_shift:+ Range or Array
        # (the middle of a Range to one side of 0; the largest amount of a
        # Range across 0 or an Array), for a knob that turns it
        # (TrackKnobs::INSERT_SHAPE); nil for 0, for anything else, and with
        # amounts that aren't numbers or steady Pitches.
        def self.shift_size(v)
          list = shift_numbers(v)
          return nil if list.nil? || list.empty? || list.any?(&:nil?)

          size = v.is_a?(Range) && list[0] * list[1] > 0 ? (list.sum / 2).abs : list.map(&:abs).max
          size == 0 ? nil : size
        end

        # Shift Range or Array +v+ scaled so its .shift_size is +size+.
        def self.shift_at(v, size)
          k = size.to_f / shift_size(v)
          list = shift_numbers(v).map { |x| x * k }
          v.is_a?(Range) ? list[0]..list[1] : list
        end

        # The ends of shift Range +v+ or the elements of shift Array +v+ in
        # Hz (nil for each that moves or isn't an amount), or nil for
        # anything else.
        def self.shift_numbers(v)
          list = v.is_a?(Range) ? [v.begin, v.end] : (v if v.is_a?(Array))
          list&.map { |x| steady_hz(x) }
        end

        # Shift amount +x+ in Hz if it is a finite number or a Pitch that
        # doesn't move (a note, 2.hz), else nil.
        def self.steady_hz(x)
          x = x.frequency if x.is_a?(MB::Sound::Note) || (x.is_a?(MB::Sound::Pitch) && x.constant?)
          x.to_f if x.is_a?(Numeric) && x.real? && x.finite?
        end

        # Keyword arguments of #reverb and Reverb.reverb besides +preset+
        # and +input+ (all nil by default, meaning the preset's value).
        OPTIONS = %i[
          extra_time channels stages diffusion_range feedback_range feedback_gain feedback_enabled
          predelay wet dry mix level seed loop_extra tuned_loop_extra decay room_size damping damping_design lowpass highpass drive drive_mode
          crush shimmer shimmer_mode shimmer_pitch shimmer_window freeze stretch max_stretch modulation diffusion_modulation duck gate threshold
          diffusion_delays feedback_delays shift diffusion_shift shift_dc_block shift_low_cut low_cut input_low_cut
        ].freeze

        # The reverb's presets (Presettable: `sig.reverb(:hall)`,
        # Reverb.preset_settings(:hall); library files add more with
        # `reverb :name, room_size: ..., decay: ...` lines): known-reasonable
        # parameters for the reverb algorithm (plus an
        # extra_time value for roughly how long it takes for the reverb to ring
        # out).  Used plainly (`reverb(:hall)`) each plays the dry sound and a
        # reverb as loud (+dry: 1+, +wet: 1+; the maintainer's pick on :hall,
        # :plate, and :shimmer, 2026-12-26).  Until then each had a balance of
        # its own (OLD_LEVELS).  Presets with a +:level:+ have what the gain can't work out, measured
        # (saturation, a gate, shifts: design/notes/reverbs.md, Levels).
        # The classic presets (:room, :hall, :stadium, :space,
        # :default) keep their 2026-01 structure; since 2026-10-10 (user's
        # pick by ear), :hall has
        # compact loops (+loop_extra: 0+, the same decay per second).
        # Presets with +:room_size:+ use the room-size layout; their
        # +:damping:+ values were retuned on 2026-10-10 for
        # +damping_design: :exact+ (the new default) so they sound as with
        # Jot's design (the same RT60 at every frequency within 2%).
        extend MB::Sound::Presettable
        preset_family :reverb, kind: :effect, keys: OPTIONS,
          about: 'Reverb settings: sig.reverb(:hall), [l, r].reverb(:plate, mix: 0.3)',
          apply: ->(name, input, **options) { input.reverb(name, **options) },
          code: ->(e) { "sig.reverb(#{e.name.inspect})" }

        param :room_size, 0.5, range: 0.0..1.0, description: 'Room size (room-size layout)'
        param :decay, 2.0, range: 0.1..60.0, curve: :exp, unit: 's', description: 'Decay time (RT60) in seconds'
        param :damping, 0.6, range: 0.0..1.0, description: 'High-frequency damping'
        param :mix, 0.5, description: 'Dry/wet mix'
        param :shift, 0.0, range: 0.0..100.0, unit: 'Hz', description: 'Frequency shift in the feedback lines (Hz, lines in +/- pairs; 0 off)'
        param :diffusion_shift, 0.0, range: 0.0..100.0, unit: 'Hz', description: 'Frequency shift in the diffusion lines (Hz, lines in +/- pairs; 0 off)'

        preset :room, about: 'A small room', tags: %i[small subtle],
          channels: 8,
          stages: 4,
          diffusion_range: 0.01,
          feedback_range: 0.003..0.016,
          feedback_gain: 0.45,
          feedback_enabled: true,
          loop_extra: CLASSIC_LOOP_EXTRA,
          tuned_loop_extra: CLASSIC_LOOP_EXTRA,
          predelay: 0,
          dry: 1,
          seed: 0,
          extra_time: 1

        preset :hall, about: 'Something like a symphony hall', tags: %i[big classic],
          channels: 8,
          stages: 4,
          diffusion_range: 0.05,
          feedback_range: 0.03..0.14,
          feedback_gain: 0.9,
          feedback_enabled: true,
          # Compact loops since 2026-10-10 (user's pick by ear): the line
          # delays alone, gains retuned to the classic decay per second
          loop_extra: 0,
          tuned_loop_extra: CLASSIC_LOOP_EXTRA,
          predelay: 0,
          dry: 1,
          seed: 5,
          extra_time: 6

        preset :stadium, about: 'Stadium PA echo', tags: %i[echo huge],
          # TODO: it would be cool if the echoes panned around more
          channels: 4,
          stages: 3,
          diffusion_range: 0.05,
          feedback_range: 0.3..0.45,
          feedback_gain: -4.db,
          feedback_enabled: true,
          loop_extra: CLASSIC_LOOP_EXTRA,
          tuned_loop_extra: CLASSIC_LOOP_EXTRA,
          predelay: 0,
          dry: 1,
          seed: 13,
          extra_time: 8

        preset :space, about: 'Outer space, dreaming', tags: %i[huge dreamy],
          channels: 16,
          stages: 4,
          diffusion_range: 0.06,
          feedback_range: 0.2,
          feedback_gain: 0.97,
          feedback_enabled: true,
          loop_extra: CLASSIC_LOOP_EXTRA,
          tuned_loop_extra: CLASSIC_LOOP_EXTRA,
          predelay: 0.01,
          dry: 1,
          level: 1.5.db,
          seed: 0,
          extra_time: 36

        preset :plate, about: 'Dense and bright, a short plate (room-size layout)', tags: %i[bright dense short],
          room_size: 0.35,
          decay: 2.2,
          damping: 0.34,
          modulation: :subtle,
          diffusion_modulation: :subtle,
          seed: 2

        preset :shimmer, about: 'A big space whose tail climbs in octaves', tags: %i[big octaves dreamy],
          room_size: 0.8,
          decay: 6,
          level: -1.4.db,
          damping: 0.6,
          highpass: 150,
          # (his pick by ear, 2026-12-24; until then 0.5 of the :grains)
          shimmer: 0.7,
          shimmer_mode: :spectral,
          modulation: :lush,
          seed: 3

        preset :grit, about: 'A tail that saturates and crumbles as it decays', tags: %i[dirty saturated],
          room_size: 0.6,
          level: 3.0.db,
          decay: 4,
          damping: 0.22,
          highpass: 80,
          drive: 3,
          crush: 9,
          modulation: :subtle,
          seed: 4

        preset :lofi, about: 'Wobbly, dark, and bit crushed', tags: %i[dark wobbly crushed],
          room_size: 0.5,
          decay: 3,
          level: 1.0.db,
          lowpass: 3000,
          highpass: 200,
          crush: 8,
          # (:chorus as it was when this preset was made, 65 cents of swing:
          # the wobble is the point here)
          modulation: { preset: :chorus, depth: 0.002 },
          seed: 5

        preset :gated, about: '1980s gated reverb: a big room cut off 0.25 s after the hit', tags: %i[eighties short],
          room_size: 0.7,
          decay: 2.5,
          level: -1.0.db,
          damping: 0.34,
          gate: 0.25,
          threshold: -30.db,
          modulation: false,
          seed: 7

        preset :drone, about: 'Endless ambient wash (30 s decay)', tags: %i[endless ambient],
          room_size: 1.0,
          level: 3.0.db,
          decay: 30,
          damping: 0.72,
          highpass: 60,
          modulation: :lush,
          diffusion_modulation: :subtle,
          seed: 6

        preset :spin, about: 'A warm hall whose modes never settle: a subtle frequency shift breaks up ringing', tags: %i[big smooth shift],
          room_size: 0.7,
          decay: 4,
          damping: 0.5,
          shift: 0.7,
          modulation: false,
          seed: 8

        preset :rise, about: 'An endless tail that climbs: every pass is shifted up 14 to 26 Hz', tags: %i[endless shift dreamy],
          room_size: 0.8,
          decay: 8,
          damping: 0.6,
          highpass: 60,
          shift: 14..26,
          modulation: :subtle,
          seed: 9

        preset :fall, about: 'An endless tail that sinks: every pass is shifted down 14 to 26 Hz', tags: %i[endless shift dark],
          room_size: 0.8,
          decay: 8,
          damping: 0.35,
          level: 3.0.db,
          highpass: 80,
          shift: -26..-14,
          modulation: :subtle,
          seed: 10

        preset :default, tags: %i[classic],
          channels: 8,
          stages: 4,
          diffusion_range: 0.0005..0.01,
          feedback_range: 0.1,
          feedback_gain: -6.db,
          feedback_enabled: true,
          loop_extra: CLASSIC_LOOP_EXTRA,
          tuned_loop_extra: CLASSIC_LOOP_EXTRA,
          predelay: 0,
          dry: 1,
          seed: 0,
          extra_time: 2

        # For internal use by Reverb.  Represents a single output on a stereo
        # or multi-channel reverb.
        # TODO: consolidate supporting code for multi-output graph nodes.
        class ReverbOutput
          extend Forwardable
          include GraphNode
          include NodeOutput
          node_traits memory: :none

          def_delegators :@reverb, :sample_rate, :sample_rate=, :at_rate

          # The output channel index (0-based).  The Reverb itself is @reverb
          # (no reader: +reverb+ is the DSL method that adds another reverb).
          attr_reader :index

          # Creates an output handle for channel +:index+ (0-based) on the
          # given +:reverb+.
          def initialize(reverb:, index:)
            @owner = reverb
            @reverb = reverb
            @index = index
          end

          # Returns the next +count+ samples for this output channel.  Call
          # each channel only once per graph iteration.  GraphNode#get_sampler
          # helps here.
          def sample(count)
            @reverb.sample_internal(count, index: @index)
          end

          def sources
            { reverb: @reverb }
          end

          def to_s
            "Reverb output #{@index} of #{@reverb.output_channels}"
          end
        end

        # For internal use by Reverb.  One input of a reverb with several
        # inputs: passes its source through, and once the source ends, plays
        # silence while any other input of its group still plays (as
        # Dynamics does), ending (nil) only when every input has ended.  A
        # short buffer is the source's last, padded with zeros to the
        # requested length; #end_position tells the Reverb where the source
        # ended, so its output ends where the last input did.  (Before
        # 2026-10-12, an input ending early, e.g.
        # `stereo(saw * one_shot_env, saw).reverb`, cut the network's block
        # short against the full dry buffers: a ShapeError.)
        class PaddedInput
          include GraphNode
          include SampleRateHelper
          # (a position, moved by its Reverb's #carry_adopt)
          node_traits memory: :short, carry: :none

          # One PaddedInput per source, sharing their ended flags.
          def self.group(sources)
            ended = Array.new(sources.length, false)
            sources.map.with_index { |s, idx| new(s, ended: ended, index: idx) }
          end

          # The position (samples from the start) where the source ended,
          # or nil while it plays.  Positions count every sample returned,
          # so they stay right when a Tee reads ahead.
          attr_reader :end_position

          # The ended flags shared by the group (see .group).
          attr_reader :ended

          def initialize(source, ended:, index:)
            @source = source.get_sampler
            @ended = ended
            @index = index
            @position = 0
            @end_position = nil
            @sample_rate = @source.sample_rate.to_f
            @node_type_name = "Reverb input #{index + 1}"
          end

          def sources
            { input: @source }
          end

          # Swaps positions with padded input +old+ (Reverb#carry_adopt
          # swaps the group's ended flags).
          def carry_adopt(old)
            NodeTraits.swap_ivars(self, old, ADOPT_IVARS)
          end

          ADOPT_IVARS = %i[@position @end_position].freeze

          # The source's next +count+ samples, or silence after it ends
          # while another input plays, else nil.
          def sample(count)
            unless @ended[@index]
              buf = @source.sample(count)
              if buf.nil? || buf.empty?
                @ended[@index] = true
                @end_position = @position
              elsif buf.length >= count
                @position += buf.length
                return buf
              else
                @ended[@index] = true
                @end_position = @position + buf.length
                @position += count

                @pad = buf.class.zeros(count) unless @pad.class == buf.class && @pad.length == count
                BufferHelper.zero(@pad)
                @pad[0...buf.length] = buf
                return @pad
              end
            end

            return nil if @ended.all?

            @position += count
            @silence = Numo::SFloat.zeros(count).freeze unless @silence&.length == count
            @silence
          end
        end

        # A Hash with the parameters of this Reverb.
        attr_reader :parameters

        attr_reader :output_channels, :outputs

        # The loop gain of each feedback line (see #initialize's
        # +:feedback_gain:+ and +:decay:+).
        attr_reader :gains

        # The network's delays and gains (Reverb::Network::Layout).
        attr_reader :layout

        # The wet and dry gains (after +:mix:+ for numbers): numbers or
        # sampler branches of graph nodes, read every sample.  A number
        # jumps at the next buffer; a node (a knob, a smoothed control)
        # moves the gain smoothly.
        attr_reader :wet, :dry

        # The overall wet level (a number or a node), and the +:mix:+ when it
        # is a node or the wet or dry gain is (else nil: folded into them).
        attr_reader :level, :mix

        # Sets the wet gain (a number or a graph node; see #wet).
        def wet=(gain)
          @wet = gain_input(gain, 'wet')
          update_live
        end

        # Sets the dry gain (a number or a graph node; see #dry).
        def dry=(gain)
          @dry = gain_input(gain, 'dry')
          update_live
        end

        # The network (Reverb::Network).
        attr_reader :network

        # The preset `reverb(preset, **options)` takes: :default where it names
        # none, nil for the room form.
        def self.preset_of(preset, options)
          preset || ((options.keys & %i[room_size decay damping]).empty? ? :default : nil)
        end

        # See GraphNode#reverb -- this method just allows passing an input
        # array or node.  A nil +preset+ means the room-size layout if any
        # of +:room_size:+, +:decay:+, or +:damping:+ is given, else
        # :default.
        def self.reverb(preset = nil, input:, output_channels: 1, **options)
          unless input.is_a?(GraphNode) || input.is_a?(MultiOutput) || (input.is_a?(Array) && input.all?(GraphNode))
            raise 'Input must be a GraphNode, a multi-output node, or an Array of GraphNodes'
          end

          options[:modulation] = options.delete(:mod) if options.key?(:mod)
          options[:diffusion_modulation] = options.delete(:diffusion_mod) if options.key?(:diffusion_mod)
          own = options.delete(:makeup) if [OldLevels::OWN, OldLevels::EVEN].any? { |o| o.equal?(options[:makeup]) }
          unknown = options.keys - OPTIONS
          raise ArgumentError, "Unknown reverb options: #{unknown.join(', ')}" unless unknown.empty?

          options = options.compact
          preset = preset_of(preset, options)

          if preset
            entry = Reverb.preset_entry(preset)
            params = entry.settings
            shipped = entry.shelf&.shipped?
          else
            params = { room_size: ROOM_DEFAULTS[:room_size], wet: ROOM_DEFAULTS[:wet] }
            shipped = true
          end
          # (a library file's own preset says it in its file: Library::FORMAT 10)
          own = params[:makeup] if own.nil? || !shipped
          makeup = own ? !own.equal?(OldLevels::OWN) : !shipped || default_makeup
          if !makeup
            params = old_levels(preset, params) if shipped && !params.key?(:makeup)
            params = { wet: OLD_LEVELS[nil][:wet] }.merge(params) if params.key?(:room_size) # (an older library preset that gives none)
          elsif options.key?(:mix)
            # (the preset's own balance is for plain use)
            params = params.merge(wet: 1, dry: 1)
          end
          params = params.except(:makeup).merge(options)
          # (the grains' own setting asks for them)
          params[:shimmer_mode] = :grains if options.key?(:shimmer_window) && !options.key?(:shimmer_mode)
          params.delete(:feedback_gain) if options.key?(:decay) && !options.key?(:feedback_gain)

          rate = (input.is_a?(Array) ? input : input.outputs)[0].sample_rate
          params = room_params(params, sample_rate: rate) if params.key?(:room_size)
          params[:extra_time] ||= 2

          # Pad inputs with extra silence for ringdown
          #
          # Normally polymorphism is a better way to override behavior, but in
          # this specific case, the code is easier to maintain when all the logic
          # for these node DSL helper methods is in one place.
          #
          # TODO: find a way to tidy up the flow graph with these multichannel
          # inputs and outputs.
          inputs = input.is_a?(Array) ? input : input.outputs
          extra_time = MB::Sound::Length.seconds(params.delete(:extra_time), sample_rate: rate)
          if extra_time > 0
            # A separate silence node for each input so each gets the full
            # time (single nodes too since 2026-10-10: before, a reverb fed
            # by one node ended with its input, cutting the tail)
            upstream = inputs.map { |i| i.and_then(MB::Sound.silence(extra_time)) }
            upstream = upstream[0] unless input.is_a?(Array) || inputs.length > 1
          else
            upstream = input
          end

          cells = EffectSection.new(ReverbSettings, :reverb, input.is_a?(Array) ? input[0] : input)
          inputs.each { |i| cells.beside(i) } if input.is_a?(Array)
          params[:makeup] = makeup_settings(params) if makeup
          params = live_settings(cells, params) if cells.live?

          node = MB::Sound::GraphNode::Reverb.new(
            upstream: upstream,
            output_channels: output_channels,
            sample_rate: rate,
            **params
          )
            .tap { |n| n.named((preset || :reverb).to_s) }
          node.dry_unsaid = (options.keys & %i[mix wet dry]).empty? && !params.key?(:mix) && !(!shipped && params.key?(:dry)) &&
                            !old_session? && !(defined?(MB::Sound::Arrangement::TrackKnobs) && MB::Sound::Arrangement::TrackKnobs.loading?)
          if cells.live?
            live_decay(cells, node, params[:decay])
            (Makeup::TURNS - [:decay]).each { |n| node.follow_makeup(n, cells.derive(params[n]) { |s| s }) if params[n].is_a?(GraphNode) }
          end
          cells.hand(:duck, cells.signed(:duck, params[:duck])) { |v| node.network.duck = node.duck_db(v) } unless params[:duck].nil?
          cells.built(output_channels > 1 ? Channels.new(node.outputs) : node)
        end

        # For internal use.  +params+ (#initialize's) with what the network
        # reads as it plays live in +cells+ (EffectSection).
        def self.live_settings(cells, params)
          p = params.dup
          if p[:mix].nil?
            cells.off(:mix, 'without mix: the levels are dry: and wet:')
            p[:wet] = cells.live(:wet, p.fetch(:wet, 1))
            p[:dry] = cells.live(:dry, p.fetch(:dry, 1))
          else
            %i[wet dry].each { |n| cells.off(n, 'mix: sets the balance: turn that') }
            raise ArgumentError, 'Mix must be a number from 0 to 1' if p[:mix].is_a?(Numeric) && !p[:mix].between?(0, 1)
            p[:mix] = cells.live(:mix, p[:mix])
          end
          p[:level] = cells.live(:level, p.fetch(:level, 1))
          p[:freeze] = 1 if p[:freeze] == true
          loops = p[:feedback_enabled] != false
          none = 'without feedback there are no loops for it'
          { drive: 0, crush: 0, shimmer: 0 }.each { |n, d| loops ? p[n] = cells.live(n, p[n] || d) : cells.off(n, none) }
          { freeze: 0, threshold: -30.db }.each { |n, d| p[n] = cells.live(n, p[n] || d) }

          at_zero = ->(v) { v.nil? || v == false || (v.is_a?(Numeric) ? v == 0 : v.is_a?(Length) && v.fixed? && v.zero?) }
          %i[lowpass highpass].each { |n| !loops ? cells.off(n, none) : at_zero.(p[n]) ? cells.off(n, "without #{n}: the loops have none") : p[n] = cells.live(n, p[n]) }
          at_zero.(p[:predelay]) ? cells.off(:predelay, 'without predelay: there is no line for it') : p[:predelay] = cells.live_time(:predelay, p[:predelay])
          if at_zero.(p[:gate]) then cells.off(:gate, 'without gate: it has none')
          elsif p[:gate].is_a?(Sequence::Duration) then cells.off(:gate, 'it is a musical length: write seconds to turn it')
          else p[:gate] = cells.live_time(:gate, p[:gate])
          end
          if !loops then cells.off(:stretch, none)
          elsif p[:stretch].is_a?(Numeric) && !p.key?(:max_stretch) then cells.off(:stretch, 'its lines are as long as the number written needs: give max_stretch: to turn it')
          elsif p[:stretch].nil? then cells.off(:stretch, 'without stretch: its lines keep their lengths')
          else p[:stretch] = cells.live(:stretch, p[:stretch])
          end
          cells.off(:duck, 'without duck: it has none') if p[:duck].nil?
          live_shifts(cells, p)
          %i[modulation diffusion_modulation].each { |n| cells.off(n, 'its LFOs are built with the network, so another one is a new reverb') }
          p
        end

        # For internal use.  The decay time as a setting that turns: the loop
        # gains +node+ was built with, raised to the written time over the one
        # turned to, so it moves without a rebuild and at rest they are the
        # built ones.  +written+ is what the call or the preset says; one tuned
        # by its +:feedback_gain:+ starts from the time its loops have.
        def self.live_decay(cells, node, written)
          t0 = node.decay_time
          return cells.off(:decay, 'without feedback there is nothing that decays') if t0.nil?
          cells.unplaced(:decay) if written.nil?
          t = cells.live_time(:decay, written.nil? ? t0 : written)
          return unless t.is_a?(GraphNode)
          node.network.decay_power = cells.derive(t) { |s| t0 / s }
          node.follow_makeup(:decay, cells.derive(t) { |s| s })
        end

        # For internal use.  What of +params+ (#reverb's, before they turn) the
        # make-up gain is worked out from (Makeup.gain): the loop's filters in
        # Hz.  A signal in one of them counts as none.
        def self.makeup_settings(params)
          hz = ->(v) {
            v = v.constant? ? v.frequency : nil if v.is_a?(MB::Sound::Pitch)
            v.is_a?(Numeric) ? v.to_f : 0.0
          }
          cut = params[:low_cut]
          cut = cut_by_default?(params[:modulation], params[:shift_low_cut]) if cut.nil?
          { highpass: hz.(params[:highpass]), lowpass: hz.(params[:lowpass]), low_cut: cut == true ? LOW_CUT : hz.(cut) }
        end
        private_class_method :makeup_settings

        # For internal use.  .live_settings for the frequency shifts in +p+: a
        # number turns, from 0 too (the kernel fades the shifters in, and at 0
        # skips them); the cuts are coefficients of the network.
        def self.live_shifts(cells, p)
          idle = { shift: (p[:feedback_enabled] == false && 'without feedback there are no loops for it'), diffusion_shift: (p[:stages] == 0 && 'without diffusion stages there is nothing to shift') }
          idle.each do |n, why|
            v = p[n]
            if why then cells.off(n, why)
            elsif v.is_a?(Range) || v.is_a?(Array)
              cells.off(n, "each line has its own shift in the code (#{v.is_a?(Range) ? 'a Range' : 'an Array'}): write one number to turn it, or knobs in an Array")
            else p[n] = cells.live(n, v || 0)
            end
          end
          %i[low_cut shift_low_cut].each { |n| cells.off(n, "#{n}: is built into the loops, so another one is a new reverb; highpass: cuts the loops' bass as it plays") }
          cells.off(:input_low_cut, 'input_low_cut: is built with the reverb, so another one is a new reverb')
          cells.off(:shift_dc_block, 'the drain is built into the loops, so another one is a new reverb')
        end
        private_class_method :live_shifts

        # For internal use.  Fills in the room-size layout from
        # +:room_size:+ (0..1), +:decay:+, and +:damping:+ (see
        # ROOM_DEFAULTS): log-spaced random delays (stratified, rejecting
        # sets with near-integer ratios, as FdnReverb did) scaled by
        # 0.3 + 0.7 * room_size, explicit delays for #initialize.
        def self.room_params(params, sample_rate:)
          p = ROOM_DEFAULTS.merge(params)
          p.delete(:damping) if params.key?(:lowpass) && !params.key?(:damping)
          # (room size, decay, and damping lay out the network: params and
          # knobs are read once while building, GraphNode.build_setting)
          room_size = GraphNode.build_setting(p.delete(:room_size)).to_f
          raise ArgumentError, 'Room size must be between 0.0 and 1.0' unless room_size.between?(0, 1)

          decay = MB::Sound::Length.seconds(p[:decay], sample_rate: sample_rate)
          raise ArgumentError, 'Decay must be positive' unless decay > 0

          p[:extra_time] ||= [decay * 1.2 + 0.5, 60].min
          channels = Integer(p[:channels])
          stages = Integer(p[:stages])
          rng = Random.new(p[:seed] || 0)
          scale = 0.3 + 0.7 * room_size

          diff_min = ROOM_DIFFUSION_RANGE.begin
          diff_max = ROOM_DIFFUSION_RANGE.end
          p[:diffusion_delays] ||= Array.new(stages) { |step|
            step_max = diff_min + (diff_max - diff_min) * (step + 1).to_f / stages
            log_random_delays(channels, diff_min..step_max, scale, rng)
          }
          p[:feedback_delays] ||= log_random_delays(channels, ROOM_FEEDBACK_RANGE, scale, rng)
          p[:loop_extra] ||= 0
          p.delete(:feedback_gain)
          p
        end

        # Generates +n+ random delay times (in seconds) using stratified
        # log-spacing within +range+, scaled by +scale+: one random value
        # from each of +n+ equal parts of the log range.  Sets where any
        # pair has a ratio within +tolerance+ of 2, 3, or 4 are drawn again
        # (up to +max_attempts+ times) to avoid comb-filter reinforcement
        # (flutter echo).  From the removed FdnReverb.
        def self.log_random_delays(n, range, scale, rng, tolerance: 0.08, max_attempts: 50)
          log_min = Math.log(range.begin)
          log_max = Math.log(range.end)
          step = (log_max - log_min) / n.to_f

          delays = nil
          max_attempts.times do
            delays = Array.new(n) { |i|
              lo = log_min + i * step
              Math.exp(rng.rand(lo..(lo + step))) * scale
            }
            break if delays_non_harmonic?(delays, tolerance)
          end

          delays
        end

        # True if no pair of +delays+ has a ratio within +tolerance+ of 2,
        # 3, or 4.
        def self.delays_non_harmonic?(delays, tolerance)
          delays.combination(2).all? { |a, b|
            ratio = a > b ? a / b : b / a
            (2..4).none? { |int| (ratio - int).abs < tolerance }
          }
        end

        # Initializes a reverb node with the given parameters.  See
        # Reverb.presets for some example defaults.  Generally one would use
        # GraphNode#reverb to create a reverb.
        #
        # If +:upstream+ is a MultiOutput node, then it will split out all of
        # the outputs from that node as a multichannel input.
        #
        # Layout:
        # +:upstream+ - The source node to which to apply reverb, or an Array
        #               of source nodes.
        # +:channels+ - The number of parallel paths for diffusion and
        #               feedback.  Higher means more diffusion but more CPU
        #               usage.  Must be a power of two; try 4 to 16.
        # +:output_channels+ - The number of output channels to create.
        # +:stages+ - The number of diffusion stages.  4 is a good default.
        # +:diffusion_range+ - The diffusion delay range in seconds.  May be a
        #                      Range or a Numeric upper bound.  0.01 (10ms) is
        #                      a good starting point for experimentation.
        #                      Larger values blur the sound more but cause more
        #                      predelay.
        # +:feedback_range+ - The feedback delay range in seconds.  This should
        #                     usually be high enough that feedback doesn't amplify
        #                     audible frequencies, so at least 0.1s, but
        #                     smaller values can effectively simulate small
        #                     reverberant rooms.
        # +:diffusion_delays+, +:feedback_delays+ - explicit delays (seconds;
        #                     an Array per stage, and one per line) instead
        #                     of random draws from the ranges.
        # +:loop_extra+ - Seconds added to every feedback loop after its
        #                 output tap (0 by default; CLASSIC_LOOP_EXTRA for
        #                 the classic presets).
        # +:feedback_gain+ - The linear loop gain of every feedback line.
        #                    Must be less than 1.0 to avoid overload.
        # +:tuned_loop_extra+ - The +:loop_extra:+ the feedback gain was
        #                       chosen for (default: +:loop_extra:+); with
        #                       another loop_extra each line's gain changes
        #                       to keep its decay per second, so the classic
        #                       presets (tuned at CLASSIC_LOOP_EXTRA) keep
        #                       their RT60 with +loop_extra: 0+.
        # +:decay+ - The reverb time (RT60; seconds or any Length) instead
        #            of +:feedback_gain+: each line's gain is
        #            10 ** (-3 * loop / decay).
        # +:feedback_enabled+ - If true, feedback is included after diffusion.
        #                       If false, the feedback network is bypassed.
        # +:predelay+ - The wet signal is delayed by this amount (any length,
        #               or a node: the read position glides).  Default 0.
        # +:wet+ - The reverberated signal output level.  Usually 1.0.
        # +:dry+ - The original signal output level.  Usually 1.0.
        # +:mix+ - If given, dry * (1 - mix) and wet * mix (0..1).
        #          +:wet+, +:dry+, +:mix+, and +:level+ are numbers or nodes
        #          (knobs) read every sample after the network (delays-2).
        # +:seed+ - Random seed Integer for reproducibility of random delays
        #           and modulation.  Try different seeds if you get unwanted
        #           ringing or echo.
        #
        # Modulation (feedback stage +:modulation:+ / alias +:mod:+ in
        # #reverb; diffusion stages +:diffusion_modulation:+): nil/false
        # off, true or a MODULATION (DIFFUSION_MODULATION) key, a Length or
        # number (depth in seconds, the :subtle rest), a node (depth), or a
        # Hash of +:depth:+ (seconds, Length, or node), +:rate:+ (Hz, Pitch
        # (tempo pitches follow the tempo), or node), +:shape:+ (:sine,
        # :triangle, :random, :smooth), +:spread:+ (per-line rate spread
        # 0..1), +:max_depth:+ (line sizing for node depths), +:preset:+.
        # Feedback lines move around their delay (+/- depth), diffusion
        # lines between their delay and delay + 2 * depth.
        #
        # Inside the feedback loop (numbers or nodes unless noted):
        # +:damping:+ - 0..1 (a number): high frequencies decay faster, the
        #               reverb time at Nyquist (1 - damping) times the low
        #               reverb time (first-order absorption filters in every line).
        # +:damping_design:+ - :exact (default since 2026-10-10; see
        #               #damping_coefficients) or :jot (Jot's approximate
        #               pole, the default before: it damps more than asked,
        #               e.g. Jot 0.5 = exact 0.6, and kills the longer lines
        #               above about 0.7).
        # +:lowpass:+ - a one-pole lowpass cutoff (Hz or Pitch) in every
        #               line (instead of +:damping:+).
        # +:highpass:+ - a one-pole highpass cutoff (Hz) in every line.
        # +:drive:+ - saturation of the recirculated sound (level, 0 off;
        #             unity small-signal gain); +:drive_mode:+ :soft
        #             (default), :hard, or :fold (see Network::DRIVE_MODES).
        # +:crush:+ - bit depth to quantize the recirculated sound to (0
        #             off; fractional bits work, and between 0 and 1 it goes
        #             from clean to one bit, so a knob leaves 0 without a hole).
        # +:shimmer:+ - 0..1, how much of the feedback is pitch shifted by
        #               +:shimmer_pitch:+ (an Interval or semitones, default
        #               12) through two-grain shifters of
        #               +:shimmer_window:+ (default 50 ms).
        # +:shimmer_mode:+ - :grains (default, but for the :shimmer preset
        #               without a +:shimmer_window:+), those shifters in the loop:
        #               every pass shifts again, and their grains buzz.
        #               :spectral shifts outside the loop instead: the
        #               input goes in with copies of itself one and two
        #               +:shimmer_pitch:+ up, each made once by #pitch_shift
        #               (mode: :spectral), arriving late (SHIMMER_ARRIVALS)
        #               at +:shimmer:+ and +:shimmer:+ squared (0.7 is a
        #               full shimmer).  No buzz, nothing folds over, and
        #               it can't build up; it costs about twice as
        #               much.  The pitch goes to 24 semitones either way,
        #               and past 12 there is only the first copy.  The
        #               late copies count as input: +:gate:+ and
        #               +:duck:+ hold 0.67 s longer, and a freeze leaves
        #               out the copies still on their way.
        # +:freeze:+ - 0..1: 1 mutes the input and holds the tail (loop gain
        #              1, damping and highpass bypassed).
        # After the network (on the wet sound, keyed by the input's peak):
        # +:duck:+ - how far the wet sound ducks while the input is above
        #            +:threshold:+ (-12.db or 12.db both duck by 12 dB; a
        #            bare number is a linear gain at most 1, see
        #            Decibels.reduction_db; a node gives dB of reduction,
        #            12 for 12 dB), falling in 10 ms and
        #            recovering over 300 ms, so the reverb blooms in the
        #            gaps.
        # +:gate:+ - seconds (or a Length) the wet sound stays open after
        #            the input falls below +:threshold:+, then closes over
        #            20 ms: the classic gated reverb (big room or plate,
        #            gate 0.2-0.4 s, on drums).
        # +:threshold:+ - the input peak level for both (default -30 dB).
        #
        # +:stretch:+ - scales the feedback delays live (1 = as built; the
        #               lines are sized for +:max_stretch:+, default 2 for a
        #               node, else the number).
        #
        # Frequency shifters (reverb-shift-1):
        # +:shift:+ - Hz by which each feedback line's loop is shifted per
        #             pass: under a few Hz the modes never settle (a small
        #             shift, 2, is the cure for a metallic small room), tens
        #             of Hz make the tail climb or sink endlessly.
        #             - A number, Pitch, or node (read every sample) goes
        #               both ways: lines in +/- pairs from 0.7 to 1.3 times
        #               the amount (SHIFT_SPREAD, shuffled from the seed),
        #               summing to 0 so the sound doesn't drift.
        #             - A Range of numbers or Pitches spreads the lines
        #               evenly across it, ends included (shuffled from the
        #               seed): 15..25 every line up, -25..-15 every line
        #               down, -2..2 both ways.  -2..2 isn't 2: some of its
        #               lines sit near 0 Hz, where they still ring.
        #             - An Array gives the feedback lines (not the output
        #               channels) their signed amounts in order, repeating
        #               when it is shorter: [2, -2] alternates, [20] moves
        #               every line up exactly 20.  Its elements are numbers,
        #               Pitches, or nodes, at most one per line.
        #             0 (every amount at 0) is off: no shifter runs and the
        #             samples are those without shifters; leaving 0 fades
        #             the shifters in over 10 ms, and 50 ms back at 0 fades
        #             them out.
        # +:diffusion_shift:+ - the same for the diffusion lines, stage by
        #             stage (an Array starts over in each stage): a spread
        #             of shifted copies of the input, beating, tremolo-like
        #             smears at small values.
        # +:shift_dc_block:+ - true (default; 5 Hz), a cutoff in Hz, or
        #             false: the DC drain in every feedback line while a
        #             shift runs (energy shifted down otherwise collects
        #             below the shift's Hz).  A lowpass near Nyquist and a
        #             power guard also run with a shift, so loops (frozen
        #             ones too) can't grow (see fast_reverb.c); frozen, a
        #             makeup gain and a soft limiter hold the loop's level
        #             (frozen shifted tails sustain).
        # +:shift_low_cut:+ - Hz, true (SHIFT_LOW_CUT, 100 Hz), or false
        #             (default): while a shift runs, the feedback lines are
        #             cut below it (a 12 dB/octave highpass before the
        #             shifters, faded in with them), so a kick's tail
        #             doesn't beat and cancel against itself and energy
        #             shifted down leaves the loop there instead of folding
        #             into rumble at 0-30 Hz.
        # +:low_cut:+ - Hz, true (LOW_CUT, 80 Hz), or false: the same 12
        #             dB/octave cut in every feedback line in every pass,
        #             shifting or not (kept in freeze, like +:highpass:+).
        #             On by default with +:modulation:+ :lush, :chorus, and
        #             :seasick (also at a depth of 0; false leaves them uncut; a
        #             +:shift_low_cut:+ takes its place), off otherwise:
        #             those sweep the low modes across sustained bass (an
        #             808 kick, a pad's root), and they swell; the cut stops
        #             them ringing.  Steeper than +:highpass:+ (6
        #             dB/octave), so the low mids keep their decay.
        # +:input_low_cut:+ - Hz, true (INPUT_LOW_CUT, 150 Hz), or false
        #             (default): what goes into the reverb is cut below it
        #             (12 dB/octave), the dry sound untouched.  For drums: a
        #             kick's first trip through the lines comes out before
        #             any cut inside the loop.  With a +:shift:+ use it with
        #             +:low_cut:+, since the loop turns the little that gets
        #             in into rumble under 45 Hz.  It thins pads and drones.
        #             Fixed when built, as the other two cuts are.
        # +:makeup:+ - the make-up gain on the wet sound: nil or false for
        #             none (the network's own level: louder the longer it
        #             decays), or what Makeup.gain takes besides the layout
        #             (a Hash; .reverb gives it, its
        #             default).
        def initialize(upstream:, channels:, output_channels:, stages:, sample_rate:, diffusion_range: nil, feedback_range: nil, feedback_gain: nil, feedback_enabled: true, predelay: 0, wet: 1, dry: 1, level: 1, seed: 0,
                       diffusion_delays: nil, feedback_delays: nil, loop_extra: 0, tuned_loop_extra: nil, decay: nil, mix: nil, damping: nil, damping_design: :exact, lowpass: nil, highpass: nil, drive: nil, drive_mode: :soft, crush: nil,
                       shimmer: nil, shimmer_mode: :grains, shimmer_pitch: 12, shimmer_window: 0.05, freeze: nil, stretch: nil, max_stretch: nil, modulation: nil, diffusion_modulation: nil,
                       duck: nil, gate: nil, threshold: -30.db,
                       shift: nil, diffusion_shift: nil, shift_dc_block: true,
                       shift_low_cut: false, low_cut: nil, input_low_cut: false, makeup: nil)
          @random = Random.new(seed)
          @seed = seed

          # Set in only some configurations, or later (here so every Reverb
          # has one instance variable layout; see GraphNode::IvarPreset)
          @padded_inputs = nil
          @predelays = nil
          @input_cuts = nil
          @shimmer_nodes = nil
          @shimmer_amount = nil
          @line_samplers = nil
          @network = nil
          @feedback_mod = nil
          @diffusion_mod = nil
          @feedback_delays = nil
          @output_groups = nil
          @dry_groups = nil
          @output_bufs = nil
          @dry_bufs = nil
          @partitions = {} # (reused groups for #update; see #partition_reused)
          @dry_scaled = []
          # (reused by #render_block and #network_wet every buffer; dropouts-2)
          @block_dry = []
          @block_pair = [nil, nil]
          @line_bufs = {}
          @line_input_bufs = []

          @sample_rate = sample_rate.to_f

          @upstreams = upstream
          @upstreams = @upstreams.outputs if @upstreams.respond_to?(:outputs)
          @upstreams = [@upstreams] unless @upstreams.is_a?(Array)

          @upstreams.each_with_index do |u, idx|
            check_rate(@upstreams, "upstream #{idx}")
          end

          @channels = Integer(channels)
          @output_channels = Integer(output_channels)
          @stages = Integer(stages)

          raise 'Channels must be positive' unless @channels >= 1
          raise 'Channels must be a power of two' unless @channels == (2 ** Math.log2(@channels).floor).round
          raise 'Stages must be non-negative' unless @stages >= 0
          raise 'Output channels must be positive' unless @output_channels >= 1

          diffusion_range = 0..diffusion_range.to_f if diffusion_range.is_a?(Numeric)
          @diffusion_range = diffusion_range

          feedback_range = 0..feedback_range.to_f if feedback_range.is_a?(Numeric)
          @feedback_range = feedback_range
          @feedback_enabled = !!feedback_enabled

          # Output gains (delays-2, 2026-10-31: the maintainer's "Mix should
          # just be a gain control that can be adjusted with a knob, no
          # rebuild needed"): numbers or nodes read every sample after the
          # network.  Numbers fold +:mix:+ into the wet and dry gains here,
          # as always (the same samples as before); a node anywhere makes
          # the gains per-sample buffers (see #live_gains).
          @level = gain_input(level, 'level')
          @wet = gain_input(wet, 'wet')
          @dry = gain_input(dry, 'dry')
          @mix = nil
          @live_held = {} # (each gain node's last value, held if it ends, and its steady-buffer cache)
          @live_range = [0.0, 0.0] # (reused by #gain_values)
          @live_wet = nil
          @live_dry = nil
          @makeup_follow = nil # (see #follow_makeup)
          @makeup_at = nil
          @makeup_law = nil
          @makeup_now = nil
          @makeup_held = nil
          unless mix.nil?
            mix = gain_input(mix, 'mix')
            raise ArgumentError, 'Mix must be a number from 0 to 1' if mix.is_a?(Float) && !mix.between?(0, 1)
            if [@level, @wet, @dry, mix].all?(Float)
              @wet *= mix
              @dry *= 1 - mix
            else
              @mix = mix
            end
          end
          update_live

          @predelay = predelay # seconds or any length
          @loop_extra = MB::Sound::Length.seconds(loop_extra || 0, sample_rate: @sample_rate).to_f
          @tuned_loop_extra = tuned_loop_extra.nil? ? @loop_extra : MB::Sound::Length.seconds(tuned_loop_extra, sample_rate: @sample_rate).to_f
          @decay = decay.nil? ? nil : MB::Sound::Length.seconds(decay, sample_rate: @sample_rate).to_f
          raise ArgumentError, 'Decay must be positive' if @decay && !(@decay > 0)
          raise ArgumentError, 'Give either damping or a lowpass' if damping && lowpass
          raise ArgumentError, 'A feedback gain or decay is required' if @feedback_enabled && !@decay && feedback_gain.nil?

          @feedback_gain = @decay ? nil : feedback_gain&.to_f

          if @output_channels > 1
            @outputs = Array.new(@output_channels) do |idx|
              ReverbOutput.new(reverb: self, index: idx)
            end.freeze
          else
            @outputs = [self].freeze
          end

          # TODO: realtime/MIDI parameter control of wet/dry
          # TODO: downmix matrix for multichannel outputs?
          # TODO: could do more complex designs for multichannel input with
          # independent or semi-independent diffusion stages, as the current
          # diffusion stage pretty fully mixes all input channels

          # Assign inputs to dry output channels.
          #
          # TODO: maybe just put N dry inputs on the first N output channels
          # without downmixing for the extra channels.  This would allow the
          # reverb to be used as a stereo-to-surround upmixing reverb.
          #
          # Example: bin/reverb.rb -p hall --input-channels 2 --output-channels 5
          # With several inputs, an input that ends plays silence until they
          # all end (see PaddedInput).
          @padded_inputs = PaddedInput.group(@upstreams) if @upstreams.length > 1
          @input_position = 0
          inputs = @padded_inputs || @upstreams

          @upstream_dry_groups = partition_outputs(inputs, @output_channels)
          @upstream_samplers = @upstream_dry_groups.map.with_index { |u, idx|
            u = u.length > 1 ? u.sum : u[0]
            u.get_sampler
          }

          # Apply predelay to input signal after dry/wet split but before
          # internal splitting/grouping
          predelayed = inputs.map.with_index { |u, idx|
            # (a node predelay moves live: #delay's smoothed read position
            # glides to each new time at its slew limit)
            !@predelay.respond_to?(:sample) && MB::Sound::Length.seconds(@predelay, sample_rate: @sample_rate) == 0 ? u : DelayMethods.build(u, @predelay, ring_out: false).named("Predelay #{idx}")
          }
          @predelays = predelayed.reject.with_index { |u, idx| u.equal?(inputs[idx]) }.freeze # (see #carry_adopt)

          input_low_cut = cut_hz(input_low_cut, 'input_low_cut', INPUT_LOW_CUT)
          @input_cuts = []
          if input_low_cut > 0
            predelayed = predelayed.map.with_index { |u, idx|
              u.filter(:highpass, cutoff: [input_low_cut, 0.45 * @sample_rate].min, quality: INPUT_LOW_CUT_QUALITY).named("Input low cut #{idx}")
            }
            @input_cuts = predelayed
          end
          @input_cuts.freeze # (see #carry_adopt)

          raise ArgumentError, "Unknown shimmer mode #{shimmer_mode.inspect} (#{SHIMMER_MODES.join(', ')})" unless SHIMMER_MODES.include?(shimmer_mode)
          shimmer_pitch = shimmer_pitch.to_semitones if shimmer_pitch.respond_to?(:to_semitones)
          @shimmer_nodes = []
          if shimmer_mode == :spectral && shimmer && shimmer != 0
            predelayed = spectral_shimmer(predelayed, shimmer, shimmer_pitch)
            shimmer = 0
          end
          @shimmer_nodes.freeze # (see #carry_adopt)

          # Assign inputs to pipeline channels, at 1/sqrt(lines per input)
          # so the inputs' energy is kept
          groups = partition_outputs(predelayed, @channels)
          appearances = Hash.new(0)
          groups.flatten.each { |u| appearances[u.object_id] += 1 }
          @input_gains = groups.map { |g| 1.0 / Math.sqrt(appearances[g[0].object_id]) }
          @line_inputs = groups.map { |u| u.length > 1 ? u.sum : u[0] }

          @layout = plan_layout(diffusion_delays: diffusion_delays, feedback_delays: feedback_delays)
          @gains = @layout.gains
          @layout.damping = damping_coefficients(damping, design: damping_design) if damping && @feedback_enabled
          @layout.damping_jot = damping_design == :jot

          # Each output's group of lines, scaled to the energy of all lines,
          # then by the channel-count trim (see Reverb.channel_trim)
          # and the make-up gain (Makeup)
          @channel_trim = self.class.channel_trim(@upstreams.length, @output_channels)
          @makeup_settings = makeup || nil
          @makeup = @makeup_settings ? Makeup.gain(@layout, rate: @sample_rate, **@makeup_settings) : 1.0
          @output_scales = partition_outputs(Array.new(@channels) { |i| i }, @output_channels).map { |g|
            Math.sqrt(@channels.to_f / g.length) * @channel_trim * @makeup
          }

          @line_samplers = @line_inputs.uniq(&:object_id).map { |n| [n.object_id, n.get_sampler] }.to_h

          if stretch.is_a?(GraphNode)
            max_stretch ||= 2
          else
            stretch = (stretch || 1).to_f
            max_stretch ||= [stretch, 1].max
          end

          @network = Network.new(
            layout: @layout,
            sample_rate: @sample_rate,
            params: {
              lowpass: hz(lowpass),
              highpass: hz(highpass),
              drive: drive || 0,
              shimmer: shimmer || 0,
              shimmer_ratio: 2.0 ** (shimmer_pitch.to_f / 12),
              freeze: freeze == true ? 1 : (freeze || 0),
              stretch: stretch,
              crush: crush || 0,
              duck: duck_db(duck),
              gate: gate.is_a?(GraphNode) ? gate : MB::Sound::Length.seconds(gate || 0, sample_rate: @sample_rate).to_f,
              threshold: threshold,
              **modulation_params(modulation, MODULATION, ''),
              **modulation_params(diffusion_modulation, DIFFUSION_MODULATION, 'diffusion_'),
            },
            diffusion_mod: @diffusion_mod,
            feedback_mod: @feedback_enabled ? @feedback_mod : nil,
            drive_mode: drive_mode,
            shimmer_window: MB::Sound::Length.seconds(shimmer_window, sample_rate: @sample_rate).to_f,
            max_stretch: max_stretch,
            seed: (seed || 0) * 1_000_003 + 0x5EED,
            # (a duck: of 0 dB too, which changes no sample: its knob turns)
            dynamics: !duck.nil? || gate.is_a?(GraphNode) || !(gate.nil? || gate == false || gate == 0),
            shift: shift_settings(shift, diffusion_shift, shift_dc_block, shift_low_cut, low_cut.nil? ? self.class.cut_by_default?(modulation, shift_low_cut) : low_cut),
          )

          @parameters = {
            channels: @channels,
            output_channels: @output_channels,
            stages: @stages,
            diffusion_range: @diffusion_range,
            feedback_range: @feedback_range,
            feedback_gain: @feedback_gain&.to_db,
            decay: @decay,
            loop_extra: @loop_extra,
            wet: @wet.is_a?(Float) ? @wet.to_db : @wet.to_s,
            dry: @dry.is_a?(Float) ? @dry.to_db : @dry.to_s,
            seed: seed,
            modulation: @feedback_mod&.to_h,
            diffusion_modulation: @diffusion_mod&.to_h,
          }.compact.freeze

          @sampled_set = Set.new(0...@output_channels)
          @dry_output = nil
          @pipeline_output = nil
        end

        # The reverb time (RT60 in seconds) of the loops: the +:decay:+ given,
        # else what their gains and lengths come to together (to 3 digits); nil
        # without feedback, or with loops that never decay.
        def decay_time
          return nil unless @feedback_enabled
          return @decay if @decay

          lost = @gains.sum { |g| g == 0 ? -Float::INFINITY : Math.log10(g.abs) }
          return nil unless lost < 0 && lost.finite?
          MB::M.sigfigs(-3.0 * feedback_delays.sum / @sample_rate / lost, 3)
        end

        # The reverb time (RT60 in seconds) that feedback line +idx+'s loop
        # gain gives on its own.
        def line_decay(idx)
          loop = (@layout.taps[idx] * @sample_rate).round + (@loop_extra * @sample_rate).round
          -3 * loop / @sample_rate / Math.log10(@gains[idx])
        end

        # Its tail rings out under another reverb of the same sound, whose
        # decay time the knob they share has from here (Session::Tails): it
        # keeps its own, until #release_tail where an undo brings it back.
        def hold_tail
          @makeup_held = @makeup_now
          @network.hold_decay
        end

        def release_tail
          @makeup_held = nil
          @network.release_decay
        end

        # The make-up gain on the wet sound (Makeup; 1 without one).
        attr_reader :makeup, :makeup_law

        # True where neither the call nor its preset said how much of the dry
        # sound goes on (`reverb(:hall)`: all of it), so a send may not have
        # meant it (#dry_on?); false once that was said (Session::Buses
        # #say_dry_send), and in a loading document or an old take.
        attr_accessor :dry_unsaid

        # The nodes between a bus's input and its reverb that leave the sound
        # what it is (with a bus's gain nodes and its settings' knobs).
        PLAIN_NODES = %w[Channel Tee Branch NodeSequence Silence Multiplier MapNode Strip SampleWrapper FourPole FilterBank
                         Constant FromHeld Setting Live Knob Reader].freeze

        # True if this reverb plays its input's own dry sound beside it without
        # being asked to, with nothing before it but filters and gains (after a
        # delay its dry sound is the echoes).
        def dry_on?
          !!@dry_unsaid && @upstreams.all? { |u|
            u.graph.all? { |n|
              n.is_a?(Numeric) || (PLAIN_NODES.include?(n.class.name.to_s.split('::').last) && !n.instance_variable_get(:@base_filter).is_a?(MB::Sound::Filter::Delay))
            }
          }
        end

        # Whether it has one.
        def makeup? = !@makeup_settings.nil?

        # Has the make-up gain go with what +node+ gives for setting +name+
        # (one of Makeup::TURNS; the decay in seconds, a filter in Hz):
        # Makeup::Follow.  Not with a filter that was a signal when built,
        # which the gain doesn't count.
        def follow_makeup(name, node)
          return if @makeup_settings.nil? || @layout.taps.nil?
          i = Makeup::TURNS.index(name)
          return unless name == :decay || @makeup_settings[name] > 0
          @makeup_law ||= makeup_law_from([decay_time || Makeup::LONGEST, *@makeup_settings.values_at(*Makeup::TURNS.drop(1))])
          (@makeup_follow ||= Array.new(Makeup::TURNS.length))[i] = node.get_sampler
          update_live
        end

        # The Makeup::Follow of this network +built+ with these numbers
        # (Makeup::TURNS).
        def makeup_law_from(built)
          @makeup_at = built.dup # (each one's latest, one Array for all blocks)
          Makeup::Follow.new(built, feedback_delays.sum / feedback_delays.length / @sample_rate, @sample_rate) { |t, highpass, lowpass|
            Makeup.energy(@layout, rate: @sample_rate, power: t > 0 ? built[0] / t : Float::INFINITY, **@makeup_settings, highpass: highpass, lowpass: lowpass)
          }
        end
        private :makeup_law_from

        # Session::Carry's adoption (NodeTraits' +carry+ :adopt): true if
        # reverb +old+'s network runs the same kernel design (lines, delays,
        # gains, modulation, seed) with as many inputs and predelays, so its
        # state continues in this one.  Another room size or decay doesn't
        # fit.
        def carry_fits?(old)
          return false unless old.class == self.class
          a = old.network
          b = @network
          ip = old.instance_variable_get(:@padded_inputs)
          a.config == b.config && old.input_cuts.length == @input_cuts.length && ip&.length == @padded_inputs&.length &&
            old.predelays.length == @predelays.length && old.predelays.zip(@predelays).all? { |x, y| y.carry_fits?(x) } &&
            # (a shimmer added to a reverb without one starts its shifters
            # fresh and keeps the tail)
            (old.shimmer_nodes.empty? || (old.shimmer_nodes.length == @shimmer_nodes.length &&
              old.shimmer_nodes.zip(@shimmer_nodes).all? { |x, y| y.carry_fits?(x) }))
        end

        # Takes over reverb +old+'s network state (its kernel object: lines,
        # modulation phases, smoothers), input position, padded inputs, and
        # predelay lines; the old one gets this one's fresh state.  On the
        # swap frame; O(1).
        def carry_adopt(old)
          @network.swap_kernel(old.network)
          NodeTraits.swap_ivars(self, old, ADOPT_IVARS)
          @makeup_law.go_on_from(old.makeup_law) if @makeup_law && old.makeup_law
          op = old.instance_variable_get(:@padded_inputs)
          if @padded_inputs
            @padded_inputs.zip(op).each { |a, b| a.carry_adopt(b) }
            NodeTraits.swap_contents(@padded_inputs[0].ended, op[0].ended)
          end
          @predelays.zip(old.predelays).each { |a, b| a.carry_adopt(b) }
          @shimmer_nodes.zip(old.shimmer_nodes).each { |a, b| a.carry_adopt(b) } unless old.shimmer_nodes.empty?
          # (the filters hold only their state: the cutoff is each wrapper's input)
          @input_cuts.zip(old.input_cuts).each { |a, b| NodeTraits.swap_ivars(a, b, CUT_ADOPT_IVARS) }
        end

        # The reverb's own running state #carry_adopt swaps.
        ADOPT_IVARS = %i[@input_position].freeze

        # What #carry_adopt swaps of each input's bass cut.
        CUT_ADOPT_IVARS = %i[@base_filter].freeze

        # The predelay nodes (an Array, empty without a predelay), and the
        # inputs' bass cuts (empty without +:input_low_cut:+).
        attr_reader :predelays, :input_cuts

        # The :spectral shimmer's shifters and delays (empty without one).
        attr_reader :shimmer_nodes

        # Returns the input sources and the network's live parameter nodes.
        # The kernel's duck amount (dB of reduction, 0 for none) for
        # +duck+: nil or a node (dB of reduction) as is, else
        # Decibels.reduction_db (-12.db and 12.db both duck by 12 dB).
        def duck_db(duck)
          return 0 if duck.nil?
          return duck if duck.is_a?(GraphNode)

          d = Decibels.reduction_db(duck, 'duck')
          d == 0 ? 0 : d
        end

        def sources
          {
            **@upstreams.map.with_index { |u, idx|
              ["input_#{idx + 1}", u]
            }.to_h,
            **@network.sources,
            **{ wet: @wet, dry: @dry, level: @level, mix: @mix, makeup: @makeup_follow&.at(0), makeup_highpass: @makeup_follow&.at(1), makeup_lowpass: @makeup_follow&.at(2), predelay: @predelay, shimmer: @shimmer_amount }.select { |_, v| v.respond_to?(:sample) },
          }
        end

        # The loop delay of each feedback channel in samples at the current
        # rate: its tap plus +:loop_extra:+.
        def feedback_delays
          @feedback_delays ||= @layout.taps.map { |s| (s * @sample_rate).round + (@loop_extra * @sample_rate).round }.freeze
        end

        # Sets the sample rate of the upstream source and internal
        # components.  The network restarts silent.
        def sample_rate=(rate)
          @sample_rate = rate.to_f
          @feedback_delays = nil

          @network.sample_rate = @sample_rate
          @line_samplers.each_value do |c|
            c.sample_rate = @sample_rate unless c.sample_rate == @sample_rate
          end
          # (the gains' nodes too: a knob or an LFO there counts its frames)
          [@wet, @dry, @level, @mix, *@makeup_follow].each { |g| g.sample_rate = @sample_rate if g.respond_to?(:sample_rate=) && g.sample_rate != @sample_rate }
          self
        end

        # For internal use.  Generates the next +count+ samples without
        # downmixing.
        def update(count)
          dry, wet = render_block(count)

          if dry.nil? || wet.any?(&:nil?)
            @pipeline_output = wet
            @dry_output = nil
            return
          end

          @pipeline_output = wet

          live_gains(dry[0].length) if @live

          @output_groups = partition_reused(:wet, @pipeline_output, @output_channels)

          # (scales the dry input in place unless it's a frozen, shared
          # buffer, which is scaled into a reused buffer per channel)
          @dry_scaled.clear
          idx = -1
          @dry_scaled << scale_dry(dry[idx], idx) while (idx += 1) < dry.length # (no each_with_index: an imemo a call)
          @dry_output = @dry_scaled
          @dry_groups = partition_reused(:dry, @dry_output, @output_channels)
        end

        # Output +index+'s wet group sum times the wet gain plus its dry group
        # sum, as #sample_internal's Numo expression (Array#sum adds to 0 in
        # order), in reused buffers without allocating (Kernels.mix
        # and .wet_dry), or nil to use Numo.
        def mix_output(index)
          wet = @output_groups[index]
          dry = @dry_groups[index]
          return nil if wet.empty? || dry.empty?
          length = wet[0].length

          bufs = ((@output_bufs ||= [])[index] ||= [nil, nil, [], []])
          bufs[0] = Numo::SFloat.zeros(length) unless bufs[0]&.length == length
          bufs[1] = Numo::SFloat.zeros(length) unless bufs[1]&.length == length
          wet_pairs = unity_pairs(bufs[2], wet)
          dry_pairs = unity_pairs(bufs[3], dry)

          return nil unless MB::Sound::Kernels.mix(bufs[0], 0, wet_pairs) && MB::Sound::Kernels.mix(bufs[1], 0, dry_pairs)
          gain = wet_gain(index)
          return MB::Sound::Kernels.wet_dry(bufs[0], bufs[0], gain, bufs[1], 1) if gain.is_a?(Numeric)

          # (live gains: the same products, rounded to float, then the sum)
          bufs[0].inplace * gain
          (bufs[0].inplace + bufs[1]).not_inplace!
        end

        # Output +index+'s wet gain: a number, or with live gains (see
        # #live_gains) a per-sample SFloat buffer.
        def wet_gain(index)
          return @wet * @level * @output_scales[index] unless @live

          g = @live_wet * @output_scales[index]
          g.is_a?(Numeric) ? g : Numo::SFloat.cast(g)
        end

        # The output gains as numbers or graph nodes' sampler branches
        # (#initialize's +:wet:+, +:dry:+, +:level:+, +:mix:+).
        def gain_input(value, name)
          if value.respond_to?(:sample)
            value = value.get_sampler
            check_rate(value, name)
            value
          elsif value.is_a?(Numeric) && value.real?
            value.to_f
          else
            raise ArgumentError, "Reverb #{name} must be a real number or a graph node (got #{value.inspect})"
          end
        end

        # Whether any output gain is a node (read every sample).
        def update_live
          @live = [@wet, @dry, @level, @mix, *@makeup_follow].any? { |v| v.respond_to?(:sample) }
        end

        # Computes the wet gain (+:wet:+ x +:mix:+ x +:level:+, before each
        # output's scale) and the dry gain (+:dry:+ x (1 - +:mix:+)) for
        # the next +n+ samples, each a number or a DFloat buffer, in the
        # order the numbers fold (the same gains at a node's constant
        # value; a node's float32 values may differ from a Ruby literal's).
        # A +:mix:+ node is clamped to 0..1.
        def live_gains(n)
          w = gain_values(@wet, n)
          d = gain_values(@dry, n)
          l = gain_values(@level, n)
          m = @mix.nil? ? nil : gain_values(@mix, n)
          m = m.is_a?(Numeric) ? m.clamp(0.0, 1.0) : m.clip(0.0, 1.0) unless m.nil?
          @live_wet = m.nil? ? w * l : w * m * l
          if @makeup_follow
            i = -1
            while (i += 1) < @makeup_follow.length
              next unless (node = @makeup_follow[i])
              v = gain_values(node, n)
              @makeup_at[i] = v.is_a?(Numeric) ? v : v[-1]
            end
            g = @makeup_held || @makeup_law.gain(@makeup_at, n)
            @makeup_now = g.is_a?(Numeric) ? g : g[-1]
            @live_wet *= g
          end
          @live_dry = m.nil? ? d : d * (1 - m)
        end

        # +n+ values of gain +src+: the number, or the node's next samples as
        # a DFloat (a short or ended node holds its last value).  A node
        # buffer whose samples are all one value (a knob at rest) gives that
        # number, so steady knobs mix through the numeric path: the same
        # samples, at a number's cost (a frozen buffer seen before is
        # recognized by its GraphNode::FrozenView::Key without a scan).
        def gain_values(src, n)
          return src unless src.respond_to?(:sample)

          held = @live_held[src.object_id]
          buf = src.sample(n)
          # (a knob at rest as the number it holds: Held)
          h = Held.exact_value(src) if buf && buf.length >= n
          return h if h
          return held&.[](0) || 0.0 if buf.nil? || buf.empty?

          buf = buf.real if buf.is_a?(Numo::SComplex) || buf.is_a?(Numo::DComplex)
          held ||= (@live_held[src.object_id] = [0.0, FrozenView::Key.new, nil])
          if buf.length >= n && held[1].match?(buf)
            v = held[2]
          else
            held[1].set(buf)
            r = @live_range
            unless MB::Sound::Kernels.min_max(buf, r)
              r[0] = buf.min.to_f
              r[1] = buf.max.to_f
            end
            v = r[0] == r[1] ? r[0] : nil
            held[2] = v
          end
          if v
            held[0] = v
            return v
          end

          v = Numo::DFloat.cast(buf.length > n ? buf[0...n] : buf)
          if v.length < n
            full = Numo::DFloat.new(n).fill(v[-1])
            full[0...v.length] = v
            v = full
          end
          held[0] = v[-1]
          v
        end

        # Fills reused [buffer, 1] pairs in +pairs+ for each of +bufs+.
        def unity_pairs(pairs, bufs)
          pairs.pop while pairs.length > bufs.length
          i = -1
          while (i += 1) < bufs.length # (no each_with_index: an imemo a call)
            pair = (pairs[i] ||= [nil, 1])
            pair[0] = bufs[i]
          end
          pairs
        end

        # Returns dry channel +c+ (input +idx+) times the dry gain: in place,
        # or for a frozen buffer into a reused one, with
        # Kernels.wet_dry for SFloat buffers and Numeric gains (the
        # same product as Numo's, (float)dry * x), else with Numo.
        def scale_dry(c, idx)
          target = c
          if c.frozen?
            bufs = (@dry_bufs ||= [])
            target = bufs[idx]
            target = bufs[idx] = c.class.zeros(c.length) unless target && target.class == c.class && target.length == c.length
          end
          gain = @live ? @live_dry : @dry
          unless gain.is_a?(Numeric)
            # (live gains: the gain rounded to float times each sample)
            g = Numo::SFloat.cast(gain)
            return c * g if c.frozen?
            return (c.inplace * g).not_inplace!
          end
          return target if MB::Sound::Kernels.wet_dry(target, c, gain, c, nil)

          ((c.frozen? ? c.dup : c).inplace * gain).not_inplace!
        end

        # For internal use.  Samples the dry inputs and the wet network for
        # +count+ samples.  Returns [dry, wet] (Arrays of channel buffers).
        def render_block(count)
          # (reused Arrays, no Hash or Enumerator: this runs every buffer;
          # dropouts-2)
          dry = @block_dry
          dry.clear
          ups = @upstream_samplers
          i = 0
          while i < ups.length
            dry << ups[i].sample(count)
            i += 1
          end
          wet = network_wet(count)

          # After every input's source has ended (the ended ones padded with
          # silence; see PaddedInput), the output ends where the last of
          # them did
          # (any?(&:nil?), not include?(nil): NArray#== casts nil to an
          # NArray, ~9000 objects a second)
          unless dry.any?(&:nil?) || wet.any?(&:nil?)
            n = nil
            dry.each { |b| n = b.length if n.nil? || b.length < n }
            wet.each { |b| n = b.length if n.nil? || b.length < n }
            if @padded_inputs && @padded_inputs.all?(&:end_position)
              n = MB::M.min(n, @padded_inputs.map(&:end_position).max - @input_position)
              return [dry, [nil]] if n <= 0
            end
            @input_position += n

            if dry.any? { |b| b.length != n } || wet.any? { |b| b.length != n }
              cut = ->(b) { b.length > n ? (b.frozen? ? b[0...n].dup.freeze : b[0...n]) : b }
              dry = dry.map(&cut)
              wet = wet.map(&cut)
            end
          end

          @block_pair[0] = dry
          @block_pair[1] = wet
          @block_pair
        end

        # #partition_outputs of +list+ into Arrays reused from buffer to
        # buffer (one set per +key+): the grouping depends only on the
        # lengths, so it is planned once as indices (alloc-2).
        def partition_reused(key, list, count)
          plan, groups = @partitions[key]
          if plan.nil? || plan[0] != list.length || plan[1] != count
            idx = partition_outputs((0...list.length).to_a, count)
            groups = idx.map { |g| Array.new(g.length) }
            @partitions[key] = [[list.length, count, idx], groups]
            plan = @partitions[key][0]
          end
          gi = -1
          while (gi += 1) < plan[2].length # (no each_with_index: imemos every buffer)
            g = plan[2][gi]
            out = groups[gi]
            j = -1
            out[j] = list[g[j]] while (j += 1) < g.length
          end
          groups
        end

        # For internal use.  Runs the network for +count+ samples,
        # returning the wet channels (with nil if an input or a parameter
        # node ended).
        def network_wet(count)
          bufs = @line_bufs
          ended = false
          n = nil
          @line_samplers.each_pair do |id, sampler|
            b = sampler.sample(count)
            bufs[id] = b
            if b.nil?
              ended = true
            elsif n.nil? || b.length < n
              n = b.length
            end
          end
          return [nil] if ended

          inputs = @line_input_bufs
          i = -1
          while (i += 1) < @line_inputs.length # (no each_with_index: an imemo a call)
            b = bufs[@line_inputs[i].object_id]
            inputs[i] = b.length > n ? b[0...n] : b
          end
          @network.process(inputs, n) || [nil]
        end

        # For internal use by ReverbOutput#sample.
        def sample_internal(count, index:)
          if @sampled_set.include?(index)
            if @sampled_set.length != @output_channels
              # (once per call site, not every buffer, saying which reverb and
              # why: a persona's per-channel bounce printed 42 of these and
              # then filtered every later render's output; fixes-21)
              name = respond_to?(:graph_node_name) && graph_node_name ? " #{graph_node_name}" : ''
              MB::Sound::Internal.warn_once_per_site(
                :reverb_output_order,
                "the reverb#{name} with #{@output_channels} outputs had output #{index} read again before the others: " \
                "something reads its outputs one at a time (play, bounce, or mix the whole bundle)"
              )
            end
            @sampled_set.clear
            update(count)
          end

          @sampled_set << index

          return nil if @dry_output.nil? || @pipeline_output.any?(&:nil?)

          mix_output(index) || begin
            wet = @output_groups[index].sum * wet_gain(index)
            (wet.inplace + @dry_groups[index].sum).not_inplace!
          end
        end

        # Generates and returns +count+ samples of the mixed dry and
        # reverberated signal.
        def sample(count)
          raise 'This is a multi-output Reverb.  Call #sample on one of the output objects.' if @output_channels != 1

          update(count)

          # TODO: automatic ringdown time?
          return nil if @dry_output.nil? || @pipeline_output.any?(&:nil?)

          @output_groups = [@pipeline_output]
          @dry_groups = [@dry_output]
          mix_output(0) || begin
            wet = @pipeline_output.sum * wet_gain(0)
            (wet.inplace + @dry_output.sum).not_inplace!
          end
        end

        private

        # The reverb's inputs +nodes+ (one per channel) each with its two
        # shifted, late copies added (see #initialize's +:shimmer_mode:+),
        # at levels +amount+ (a number or node) and its square.
        def spectral_shimmer(nodes, amount, semitones)
          semitones = GraphNode.build_setting(semitones).to_f
          if semitones.abs > PitchShifter::LIMIT
            raise ArgumentError, "Reverb shimmer_pitch: goes to #{PitchShifter::LIMIT.round} semitones either way with shimmer_mode: :spectral (got #{semitones})"
          end
          if amount.respond_to?(:sample)
            @shimmer_amount = amount.get_sampler
            check_rate(@shimmer_amount, 'shimmer')
            amount = @shimmer_amount.aclip(0, 1)
          else
            amount = amount.to_f.clamp(0.0, 1.0)
          end

          sums = nodes.map { |n| [n] }
          SHIMMER_ARRIVALS.each_with_index do |time, i|
            shift = semitones * (i + 1)
            next if shift.abs > PitchShifter::LIMIT

            up = PitchShifter.linked(nodes, shift, window: SHIMMER_SPECTRAL_WINDOW, mode: :spectral)
            late = up.map { |u| u.delay(time - u.latency / @sample_rate, ring_out: false) }
            @shimmer_nodes.concat(up, late)
            level = i == 0 ? amount : amount * amount
            sums.each_with_index { |s, c| s << late[c] * level }
          end
          # (ending with the input: the shifters ring on past it, and the
          # reverb ends where its dry sound does)
          sums.map { |s| s.length > 1 ? s.sum.ring(:first) : s[0] }
        end

        # A cutoff (Hz number, Pitch, or node) for the kernel, 0 if nil.
        def hz(v)
          case v
          when nil then 0
          when MB::Sound::Pitch then v.constant? ? v.frequency : v.freq
          else v
          end
        end

        # Parses a modulation setting (see #initialize) into kernel
        # parameters (+prefix+ 'diffusion_' or ''), setting @feedback_mod or
        # @diffusion_mod to a Network::Modulation (or nil).
        def modulation_params(setting, presets, prefix)
          ivar = prefix.empty? ? :@feedback_mod : :@diffusion_mod
          instance_variable_set(ivar, nil)
          settings = case setting
          when nil, false, 0
            return { :"#{prefix}depth" => 0, :"#{prefix}rate" => 0 }
          when true
            presets[:subtle]
          when Symbol
            presets.fetch(setting) { raise ArgumentError, "Unknown modulation preset #{setting.inspect} (#{presets.keys.join(', ')})" }
          when Hash
            base = presets.fetch(setting[:preset] || :subtle)
            preset_depth = base[:depth]
            unknown = setting.keys - [:depth, :rate, :shape, :spread, :max_depth, :preset]
            raise ArgumentError, "Unknown modulation settings: #{unknown.join(', ')}" unless unknown.empty?
            base.merge(setting.reject { |k, _| k == :preset })
          when Numeric, MB::Sound::Length::Seconds, MB::Sound::Length::Samples, MB::Sound::Sequence::Duration, GraphNode
            presets[:subtle].merge(depth: setting)
          else
            raise ArgumentError, "Invalid modulation setting #{setting.inspect}"
          end

          depth = settings[:depth]
          depth = MB::Sound::Length.seconds(depth, sample_rate: @sample_rate).to_f unless depth.is_a?(GraphNode)
          rate = settings[:rate]
          rate = hz(rate) if rate.is_a?(MB::Sound::Pitch)
          spread = settings[:spread].to_f
          shape = settings[:shape]
          raise ArgumentError, "Unknown modulation shape #{shape.inspect} (#{Network::SHAPES.keys.join(', ')})" unless Network::SHAPES.key?(shape)

          max_depth = settings[:max_depth] || (depth.is_a?(GraphNode) ? [DEFAULT_MAX_DEPTH, preset_depth || 0].max : depth)
          max_depth = MB::Sound::Length.seconds(max_depth, sample_rate: @sample_rate).to_f

          # Per-line rates spread evenly (shuffled) over 1 +/- spread, start
          # phases evenly spread (shuffled), from the reverb's seed
          rng = Random.new((@seed || 0) * 7919 + (prefix.empty? ? 101 : 202))
          count = prefix.empty? ? @channels : @channels * @stages
          scales = Array.new(count) { |i| 1.0 + spread * (count == 1 ? 0 : (2.0 * i / (count - 1) - 1)) }.shuffle(random: rng)
          phases = Array.new(count) { |i| i.to_f / count }.shuffle(random: rng)

          instance_variable_set(ivar, Network::Modulation.new(shape: shape, rate_scales: scales, phases: phases, max_depth: max_depth))

          { :"#{prefix}depth" => depth, :"#{prefix}rate" => rate }
        end

        # A frequency shift amount (Hz number, Pitch, or node) for the kernel,
        # 0 if nil or false.
        def shift_hz(v, name)
          v = 0 if v.nil? || v == false
          v = hz(v)
          v = GraphNode.build_setting(v) unless v.respond_to?(:sample)
          return v.to_f if v.is_a?(Numeric) && v.real? && v.finite?
          return v if v.respond_to?(:sample)

          raise ArgumentError, "Reverb #{name}: is a frequency shift in Hz, a Pitch, a node, a Range, or an Array of amounts (got #{v.inspect})"
        end

        # The ends of frequency shift Range +range+ in Hz, the end nearer 0
        # first (so a range means the same written either way round, and
        # -26..-14 is 14..26 mirrored line for line).
        def shift_ends(range, name)
          ends = self.class.shift_numbers(range)
          if ends.any?(&:nil?)
            raise ArgumentError, "Reverb #{name}: a Range needs a number (Hz) or a steady Pitch at both ends (got #{range.inspect}; " \
              "for amounts that move give an Array: #{name}: [0.1.hz.lfo.at(1..3), -2])"
          end
          ends.sort_by { |v| [v.abs, v] }
        end

        # The frequency shifts of +stages+ groups of @channels lines from
        # setting +v+ (see #initialize's +:shift:+): the amounts, the index
        # of the amount each line reads, and each line's scale of it.  Drawn
        # from +rng+ (the order of its shuffles is part of a seed's sound).
        def shift_lines(v, name, stages, rng)
          n = @channels
          count = n * stages
          case v
          when Range
            a, b = shift_ends(v, name)
            mid = (a + b) / 2
            half = (b - a) / 2
            # (around the middle as a plain number's pairs are, 1 +/- a
            # share of it)
            spot = mid == 0 ? ->(x) { half * x } : ->(x) { mid * (1.0 + half / mid * x) }
            amounts = Array.new(stages) {
              Array.new(n) { |i| spot.(n == 1 ? 0 : 2.0 * i / (n - 1) - 1) }.shuffle(random: rng)
            }.flatten
            [amounts.empty? ? [0.0] : amounts, Array.new(count) { |i| i }, Array.new(count, 1.0)]

          when Array
            raise ArgumentError, "Reverb #{name}: an Array needs at least one amount" if v.empty?
            if v.length > n
              lines = name == 'shift' ? "#{n} feedback lines" : "#{n} lines in each diffusion stage"
              raise ArgumentError, "Reverb #{name}: has #{v.length} amounts for #{lines} (at most one per line; fewer repeat)"
            end
            amounts = stages == 0 ? [0.0] : v.map { |x| shift_hz(x, name) }
            [amounts, Array.new(count) { |i| i % n % v.length }, Array.new(count, 1.0)]

          else
            scales = Array.new(stages) {
              half = n / 2
              mags = Array.new(half) { |i| 1.0 + SHIFT_SPREAD * (half == 1 ? 0 : (2.0 * i / (half - 1) - 1)) }
              list = mags.flat_map { |m| [m, -m] }
              list << 1.0 if n.odd?
              list.shuffle(random: rng)
            }.flatten
            [[shift_hz(v, name)], Array.new(count, 0), scales]
          end
        end

        # A bass cut's Hz (0 for none) from setting +v+, true meaning
        # +default+.
        def cut_hz(v, name, default)
          v = 0 if v.nil? || v == false
          v = default if v == true
          v = hz(v)
          return v if v.is_a?(Numeric) && v.real? && v.finite? && v >= 0

          raise ArgumentError, "Reverb #{name}: is Hz (a number or Pitch), true (#{default.round} Hz), or false (got #{v.inspect})"
        end

        # The frequency shifters' Network::Shift (see #initialize's +:shift:+
        # and what follows it).
        def shift_settings(shift, diffusion_shift, dc_block, shift_low_cut, low_cut)
          shift_low_cut = cut_hz(shift_low_cut, 'shift_low_cut', SHIFT_LOW_CUT)
          low_cut = cut_hz(low_cut, 'low_cut', LOW_CUT)
          if shift_low_cut > 0 && low_cut > 0
            raise ArgumentError, 'Reverb low_cut: already cuts while shifting too; give it or shift_low_cut:, not both'
          end

          rng = Random.new((@seed || 0) * 7919 + 303)
          amounts, from, scales = shift_lines(shift, 'shift', 1, rng)
          diffusion_amounts, diffusion_from, diffusion_scales = shift_lines(diffusion_shift, 'diffusion_shift', @stages, rng)

          Network::Shift.new(
            amounts: amounts,
            from: from,
            scales: scales,
            diffusion_amounts: diffusion_amounts,
            diffusion_from: diffusion_from,
            diffusion_scales: diffusion_scales,
            drain: FrequencyShifter.dc_cutoff(dc_block) || 0,
            low_cut: (low_cut > 0 ? low_cut : shift_low_cut).to_f,
            low_always: low_cut > 0
          )
        end

        # Draws the network's delays, polarities, shuffles, and Householder
        # normal (the same random values in the same order as before
        # 2026-10-10, so seeds keep their sound), or takes explicit delays.
        def plan_layout(diffusion_delays:, feedback_delays:)
          if diffusion_delays
            raise ArgumentError, "Need #{@stages} stages of diffusion delays" unless diffusion_delays.length == @stages

            stage_delays = diffusion_delays.map { |d|
              raise ArgumentError, "Need #{@channels} diffusion delays per stage" unless d.length == @channels
              d.map(&:to_f)
            }
          else
            delay_span = @diffusion_range.end - @diffusion_range.begin
            spans = delay_series(count: @stages, max: delay_span)
          end

          diffusion = Array.new(@stages) do |idx|
            if stage_delays
              delay_times = stage_delays[idx]
            else
              range = @diffusion_range.begin..(spans[idx] + delay_span)
              span = (range.end - range.begin).to_f
              delays = [0, *delay_series(count: @channels - 1, max: span)].shuffle(random: @random)
              delay_times = Array.new(@channels) { |c| delays[c] + range.begin }
            end
            polarity = Array.new(@channels) { @random.rand > 0.5 ? 1 : -1 }
            order = (0...@channels).to_a.shuffle(random: @random)
            { delays: delay_times, polarity: polarity, order: order }
          end

          # Normal for reflection plane for Householder matrix, making sure
          # each dimension is nonzero
          # TODO: experiment with other operations with longer repeat periods
          # like relatively prime rotations
          normal = Vector[*Array.new(@channels) { |c|
            @random.rand((c * 0.5 / @channels)..1) * (@random.rand > 0.5 ? 1 : -1)
          }].normalize.to_a

          if @feedback_enabled
            if feedback_delays
              raise ArgumentError, "Need #{@channels} feedback delays" unless feedback_delays.length == @channels
              taps = feedback_delays.map(&:to_f)
              order = (0...@channels).to_a.shuffle(random: @random)
            else
              span = @feedback_range.end - @feedback_range.begin
              delays = delay_series(count: @channels, max: span).shuffle(random: @random)
              order = (0...@channels).to_a.shuffle(random: @random)
              taps = Array.new(@channels) { |idx| (delays[idx] + @feedback_range.begin).to_f }
            end
          end

          Network::Layout.new(
            lines: @channels,
            diffusion: diffusion,
            taps: taps,
            loop_extra: @loop_extra,
            gains: taps ? loop_gains(taps) : Array.new(@channels, 0.0),
            normal: normal,
            order: order || (0...@channels).to_a,
            input_gains: @input_gains,
            damping: nil,
          )
        end

        # Each line's loop gain: from +:decay:+ (RT60 over the whole loop,
        # tap + loop_extra), or the feedback gain.
        def loop_gains(taps)
          taps.map { |t|
            loop = (t * @sample_rate).round + (@loop_extra * @sample_rate).round
            if @decay
              10.0 ** (-3.0 * loop / (@decay * @sample_rate))
            elsif @tuned_loop_extra == @loop_extra
              @feedback_gain
            else
              # The same decay per second as with loops of tap +
              # tuned_loop_extra
              tuned = (t * @sample_rate).round + (@tuned_loop_extra * @sample_rate).round
              @feedback_gain.abs ** (loop.to_f / tuned) * (@feedback_gain < 0 ? -1 : 1)
            end
          }
        end

        # First-order absorption filters for +damping+.  +design+ :exact
        # (default since 2026-10-10) solves for each line's pole exactly
        # (below); :jot is Jot's design (JOS, PASP, "First-Order
        # Delay-Filter Design"): for each line's loop gain g at DC, the pole
        # p = ln(10) / 4 * log10(g) * (1 - 1 / alpha**2), alpha the reverb
        # time at Nyquist over the reverb time at DC (1 - +damping+, at
        # least 0.05), so high frequencies decay faster by the same factor
        # in every line.  Returns the kernel's one-pole coefficients 1 - p.
        #
        # Jot's pole is a small-pole approximation: it overshoots the
        # damping already at 0.5 (Nyquist RT60 0.4x instead of 0.5x) and,
        # for damping above about 0.7, reaches the 0.999 clamp on the longer
        # lines, whose cutoffs then fall to ~8 Hz, so those lines die within
        # tens of ms at every frequency (2026-10-10, "0.85 barely has any
        # tail").  +design+ :exact instead solves for the pole that gives
        # exactly alpha at Nyquist: g (1 - p) / (1 + p) = g ** (1 / alpha),
        # i.e. r = g ** (1 / alpha - 1), p = (1 - r) / (1 + r) (the
        # filter's DC gain is 1, so DC keeps the line's decay).
        def damping_coefficients(damping, design: :exact)
          damping = GraphNode.build_setting(damping).to_f
          raise ArgumentError, 'Damping must be between 0.0 and 1.0' unless damping.between?(0, 1)

          alpha = [1.0 - damping, 0.05].max
          case design
          when :jot
            @gains.map { |g|
              p = Math.log(10) / 4 * Math.log10(g.clamp(1e-9, 1.0)) * (1 - 1 / alpha**2)
              1.0 - p.clamp(0.0, 0.999)
            }
          when :exact
            @gains.map { |g|
              r = g.clamp(1e-9, 1.0) ** (1 / alpha - 1)
              p = (1 - r) / (1 + r)
              1.0 - p.clamp(0.0, 0.999)
            }
          else
            raise ArgumentError, "Unknown damping design #{design.inspect} (:jot or :exact)"
          end
        end

        # Returns a series of randomly spaced delay times, ensuring a
        # relatively even spread.
        def delay_series(count:, max:)
          chunk_min = 0
          chunk_size = max.to_f / count
          chunk_max = chunk_size

          Array.new(count) do |i|
            @random.rand(chunk_min..chunk_max).tap { |v|
              chunk_min = v
              chunk_max += chunk_size
            }
          end
        end

        # Partitions the +list+ of objects into +count+ groups of equal size,
        # with leftovers shared across all list members.
        #
        # If +count+ is greater than the list length, then the operation is
        # basically inverted.  The list will be repeated until +count+ - 1
        # elements are reached, with the last group taking the remainder of the
        # list.  This ensures that all list elements appear the same number of
        # times.
        #
        # TODO: more complex / spatial aware mixing matrices?
        #
        # Example:
        #     partition_outputs([1, 2, 3, 4, 5], 2)
        #     # => [[1, 3, 5], [2, 4, 5]]
        #
        #     partition_outputs([1, 2], 3)
        #     # => [[1], [2], [1, 2]]
        #
        #     partition_outputs([1, 2, 3], 5)
        #     # => [[1], [2], [3], [1], [2, 3]]
        def partition_outputs(list, count)
          if count > list.length
            return Array.new(count) { |idx|
              if idx == count - 1
                # Take the remaining list elements to make sure every list
                # element occurs the same number of times
                list[(idx % list.length)..]
              else
                [list[idx % list.length]]
              end
            }
          end

          sliced = list.each_slice(count).to_a

          if sliced.last.length != count
            leftovers = sliced.pop
          end

          groups = sliced.transpose
          leftovers&.each do |l|
            groups.each do |g|
              g << l
            end
          end

          groups
        end
      end
    end
  end
end

require_relative 'reverb/network'
require_relative 'reverb/makeup'
require_relative 'reverb/old_levels'
require_relative 'reverb/ruby_kernel'
