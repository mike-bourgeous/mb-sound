module MB
  module Sound
    # The melodic 808 (melodic-808-1, 2026-11-29; the maintainer: "I do
    # want a melodic 808 bass in the next persona track, probably"): the
    # TR-808 kick's body played on notes as a bass, as trap, hip-hop, and
    # jungle producers tune and hold an 808 kick.  Each note strikes the
    # kick's resonator (Drums::TR808::Build.kick_body: its pitch starts
    # +punch+ above the note and falls onto it over +sweep+) at the note's
    # pitch, so it lands in tune; the ring falls 60 dB over +decay+ while
    # the note is held and over +release+ after it.  Mono: a note that
    # starts while another is held (a slide, `~A1`, or any overlap) glides
    # there over +glide+ without a new strike (+retrigger: :legato+, the
    # default; :always strikes every note, gliding still).  The kick's
    # click (+click+, brighter and taller with +tone+), then a drive stage
    # (the kick's soft clipper, driven up to +30 dB by +drive+) for the
    # harmonics that carry an 808 on small speakers.
    #
    # A strike plays on one of two rings in turn and chokes the other over
    # CHOKE seconds, so a note struck while the last one rings starts
    # clean, without the click of a resonator restarted mid-cycle or the
    # level a ping adds to a ringing one (as a sampler fades a stolen
    # voice; the 808 kick itself adds, which a drum never minds).
    #
    # Presets are settings of one voice (every setting a Param, the
    # settings a track turns into knobs in KNOB_PARAMS):
    #
    #     play bass808(seq(E1.n4, E1.n8, (~G1).n8, A1.n2))   # a slide into A1
    #     play bass808(E1, :dirty_808)                       # one note
    #     track :bass, seq(E1.n2, (~A1).n4, G1.n4).loop, L.inst.trap_808
    #     turn :"bass/drive", 0.8
    module Bass808
      extend Presettable

      # The settings a voice reads (all Params, below).
      VOICE_KEYS = %i[decay release glide punch sweep settle settle_time settle_curve drive drive_track shaper cutoff tone click keytrack retrigger].freeze

      # Retrigger modes: :legato (notes overlapping a held one glide on
      # without a strike) or :always (every note strikes; overlaps still
      # glide).
      RETRIGGERS = %i[legato always].freeze

      # Drive stages (+shaper+): :soft (the 808 kick's soft clipper: odd
      # harmonics, flattening as it's driven), :triode (Chebyshev
      # waveshaping, the :triode preset: a strong second harmonic and a
      # little third, held flat past full scale), :fold (a triangle
      # wavefolder: the wave folds back from full scale, brighter the
      # harder it's driven), :fuzz (the dB-curve shaper's :fuzz preset:
      # quiet parts raised a lot, loud ones a little, dense odd harmonics).
      SHAPERS = %i[soft triode fold fuzz].freeze

      preset_family :bass808, kind: :instrument, label: 'melodic 808 preset', keys: VOICE_KEYS + %i[level],
        about: 'Melodic 808 bass: the TR-808 kick on notes, gliding: bass808(clip, :trap_808), L.inst.trap_808.(clip)',
        apply: ->(name, source = nil, **o) { MB::Sound.bass808(source, name, **o) },
        code: ->(e) { "bass808(midi, #{e.name.inspect})" }

      param :decay, 3.0, range: 0.05..30.0, curve: :exp, unit: 's', role: :time, description: 'Seconds the ring takes to fall 60 dB while the note is held (30: about a held tone)'
      param :release, 0.3, range: 0.005..10.0, curve: :exp, unit: 's', role: :time, description: 'Seconds the ring takes to fall 60 dB after the note ends'
      param :glide, 0.08, range: 0.0..1.0, unit: 's', role: :time, description: 'Seconds a slide (or any note that starts while another is held) takes to glide to its pitch (0 jumps)'
      param :punch, 0.6, range: 0.0..24.0, role: :pitch, description: 'How far above the note each strike starts, as a share of its frequency (0.45: the 808 kick\'s pitch sigh; 1: an octave up; 20: a zap from over four octaves up), or an Interval (12.st, 50.cents, 1.oct)'
      param :sweep, 0.04, range: 0.005..0.5, curve: :exp, unit: 's', role: :time, description: 'Seconds the strike\'s pitch takes to fall onto the note'
      param :settle, 0.0, range: -100.0..300.0, unit: 'cents', role: :pitch, description: 'Cents the pitch rings sharp after the strike\'s fall, settling onto the note over settle_time (as some 808 samples ring 30-150 cents sharp, then settle)'
      param :settle_time, 0.6, range: 0.05..3.0, curve: :exp, unit: 's', role: :time, description: 'Seconds the settle takes to land on the note'
      param :settle_curve, 30.0, range: 0.0..90.0, unit: 'dB', role: :shape, description: 'Shape of the settle in dB (0: an even fall in cents; 30: eases in fast, then creeps onto the note; 60 and up: most of it at once)'
      param :drive, 0.5, range: 0.0..1.0, role: :tone, description: 'Drive into the shaper (0: none, 1: 30 dB harder; for :fuzz, how hard it compresses the ring): the harmonics small speakers play'
      param :drive_track, 0.0, range: -24.0..12.0, unit: 'dB', role: :tone, description: 'dB per octave the drive\'s gain gets above E2 (and loses below it): negative drives high notes less'
      param :shaper, :fuzz, range: SHAPERS, role: :shape, tier: :swap, description: 'The drive stage: :soft (the 808 kick\'s clipper), :triode (a Chebyshev tube curve: second harmonic), :fold (a wavefolder), :fuzz (a dB-curve fuzz) (read when built)'
      param :cutoff, 700.0, range: 0.0..20000.0, unit: 'Hz', role: :tone, description: 'A gentle lowpass after the drive stage (12 dB per octave) in Hz; 20 kHz for open (the number 0 in code leaves it out)'
      param :tone, 0.5, range: 0.0..1.0, role: :tone, description: 'Brightness of the click (its lowpass, 400 Hz to 6.4 kHz), as the 808 kick\'s tone'
      param :click, 0.5, range: 0.0..4.0, role: :level, description: 'Level of the click on each strike (1: the 808 kick\'s; 0 none)'
      param :keytrack, 0.0, range: -12.0..12.0, unit: 'dB', role: :level, description: 'dB per octave each strike gets above E2 (and loses below it): -3 evens out a line spanning octaves, whose high notes sound louder than its low ones'
      param :retrigger, :legato, range: RETRIGGERS, role: :shape, tier: :swap, description: 'Which notes strike: :legato (a note that starts while another is held glides there without a strike) or :always (read when built)'
      param :level, 0.543, range: 0.0..4.0, role: :level, description: 'Output gain (the presets: the library\'s instrument level, about -12 LUFS on a bass phrase before the master)'

      # Seconds a ring takes to fall 60 dB once the other ring is struck.
      CHOKE = 0.004

      # The body's gain into the drive stage (the 808 kick's).
      BODY = 0.8

      # The drive stage's clip threshold and limit (the 808 kick's).
      CLIP = [0.8, 1.0].freeze

      # Octaves of gain into the clipper at drive 1 (2 ** (5 × drive): up
      # to 30 dB, so a hard-driven ring stays gritty some 30 dB into its
      # fall).
      DRIVE_OCTAVES = 5

      # The note #keytrack counts octaves from (E2).
      KEYTRACK_NOTE = 40

      # #keytrack's dB per octave as log10 gain per semitone (12 semitones
      # an octave, 20 dB a decade of amplitude).
      KEYTRACK_SCALE = 1.0 / (12 * 20)

      # Octaves per cent (#settled).
      CENTS = 1.0 / 1200


      # The lowpass after the drive stage: 12 dB per octave, Butterworth.
      CUTOFF_QUALITY = Math.sqrt(0.5)

      # Settings a track turns into knobs (Arrangement::TrackKnobs): the
      # ones the voice reads as signals.  retrigger and shaper are
      # build-time and level is the track's fader.
      KNOB_PARAMS = %i[decay release glide punch sweep settle settle_time settle_curve drive drive_track cutoff tone click keytrack].freeze

      preset :trap_808, about: 'A trap 808: a long ring that falls onto each note, slides gliding between notes, some fuzz under a gentle lowpass',
        tags: %i[808 bass sub trap hip_hop long]

      preset :dirty_808, about: 'A distorted 808: driven hard into a fuzz under a gentle lowpass, a bigger punch and a brighter click, for small speakers',
        tags: %i[808 bass distorted dirty drill trap],
        decay: 2.5, punch: 0.8, sweep: 0.05, drive: 0.9, shaper: :fuzz, cutoff: 1800.0, tone: 0.7, click: 1.0, glide: 0.1, level: 0.448

      # (:jungle_808 and :clean_808 open the lowpass at 20 kHz, not 0: a track
      # makes the setting a knob, and a knob at 0 is a filter at 0 Hz)
      preset :jungle_808, about: 'A melodic jungle 808: a short fall onto each note, then a near-sustained ring for as long as the note, a touch of drive, quick slides across octaves',
        tags: %i[808 bass sub jungle dnb melodic held],
        decay: 10.0, release: 0.15, glide: 0.06, punch: 0.3, sweep: 0.03, drive: 0.15, shaper: :soft, cutoff: 20000.0, tone: 0.6, click: 0.6, keytrack: -3.0, level: 0.463

      preset :clean_808, about: 'A clean held 808: a gentle fall onto the note, then a near-sustained sine for as long as the note',
        tags: %i[808 bass sub clean held],
        decay: 12.0, release: 0.2, glide: 0.06, punch: 0.25, sweep: 0.03, drive: 0.0, shaper: :soft, cutoff: 20000.0, click: 0.3, level: 0.85

      module_function

      # The settings of preset +name+ with the declared defaults for what
      # it leaves out, then +overrides+ (nil values ignored).
      def settings(name, **overrides)
        declared = preset_params.transform_values(&:default)
        declared.merge(preset_settings(name)).merge(overrides.compact)
      end

      # The melodic 808 (see Bass808Methods#bass808): a mono Synth playing
      # #voice on +source+'s notes, times the preset's level.  +seed+ seeds
      # the Synth (drawn when nil).
      def build(source, name, seed: nil, **overrides)
        s = settings(name, **overrides)
        out = MB::Sound.synth(source, voices: 1, seed: seed) { |v| voice(v, s) }
        level = s[:level]
        level.is_a?(Numeric) && level == 1 ? out : out * level
      end

      # One melodic 808 voice on +notes+ (a Notes: a Synth lane), with
      # settings +s+ (a Hash of VOICE_KEYS: numbers or nodes; retrigger a
      # Symbol).
      def voice(notes, s)
        s = preset_params.transform_values(&:default).merge(s)
        retrigger = s[:retrigger].to_sym
        raise ArgumentError, "Unknown bass808 retrigger #{retrigger.inspect} (#{RETRIGGERS.map(&:inspect).join(', ')})" unless RETRIGGERS.include?(retrigger)

        s[:punch] = punch_share(s[:punch])
        t = notes.trigger(legato: retrigger == :legato)
        cells = GraphNode::BuilderSection.new(self, :bass808, t)
        s = live_settings(cells, s)
        t = keytracked(t, notes, s[:keytrack], cells) if amount?(s[:keytrack])
        freq = notes.hz.glide(s[:glide], legato: :overlap).freq
        freq = settled(freq, t, s[:settle], s[:settle_time], s[:settle_curve], cells) if amount?(s[:settle])
        held = s[:release] + notes.gate * cells.derive(s[:decay], s[:release]) { |d, r| d - r }

        # (two rings struck in turn, the one not struck last choked)
        a, b = turns(t)
        build = Drums::TR808::Build
        ring_a = build.kick_body(t * a, freq, decay: choked(held, a), sigh: s[:punch], sweep: s[:sweep])
        ring_b = build.kick_body(t * b, freq, decay: choked(held, b), sigh: s[:punch], sweep: s[:sweep])
        body = (ring_a + ring_b) * BODY

        mix = amount?(s[:click]) ? Drums.mix(body, build.kick_click(t, s[:tone], s[:click], cells: cells)) : body
        gain = 1
        gain = cells.derive(s[:drive]) { |d| 2**(d * DRIVE_OCTAVES) } if amount?(s[:drive])
        gain = keytracked(gain, notes, s[:drive_track], cells) if amount?(s[:drive_track]) # (at no drive too, as with a knob at 0)
        out = shape(gain == 1 ? mix : mix * gain, s[:shaper])
        out = out.filter(:lowpass, cutoff: s[:cutoff], quality: CUTOFF_QUALITY) if amount?(s[:cutoff])
        cells.built(out.named('808 bass'))
      end

      # The settings of a part that a 0 leaves out, and what goes with it:
      # { setting => the others only it reads }.
      PARTS = { keytrack: [], settle: %i[settle_time settle_curve], click: %i[tone], drive: [], drive_track: [], cutoff: [] }.freeze

      # +s+ with each number a cell of section +cells+ where settings are
      # live (GraphNode::BuilderSection#live).
      def live_settings(cells, s)
        out = s.dup
        (KNOB_PARAMS - PARTS.flat_map { |k, rest| [k, *rest] }).each { |n| out[n] = cells.live(n, s[n]) }
        PARTS.each do |part, rest|
          if amount?(s[part])
            [part, *rest].each { |n| out[n] = cells.live(n, s[n]) }
          else
            [part, *rest].each { |n| cells.off(n, "#{part}: 0 leaves it out") }
          end
        end
        cells.off(:level, "it is applied after the voices: the track's level turns it")
        out
      end

      # +freq+ starting +cents+ sharp at each strike of +t+ and settling
      # onto the note over +time+ seconds along +curve+ dB (on top of the
      # strike's fast pitch fall; a slide doesn't settle again).
      def settled(freq, t, cents, time, curve, cells)
        env = Drums.decay_env(t, time, attack: 0, curve: curve, velocity: false)
        freq * 2**(env * cells.derive(cents) { |c| c * CENTS })
      end

      # +sig+ (already times the drive's gain) through drive stage +shaper+
      # (see SHAPERS).
      def shape(sig, shaper)
        case shaper.to_sym
        when :soft then sig.softclip(*CLIP)
        when :triode then sig.chebyshev(:triode)
        when :fold then sig.ease(:linear, in: -1..1, out: -1..1, edges: :mirror)
        when :fuzz then sig.shape_db(:fuzz)
        else raise ArgumentError, "Unknown bass808 shaper #{shaper.inspect} (#{SHAPERS.map(&:inspect).join(', ')})"
        end
      end

      # The turns of strikes +t+ between two rings: two nodes, 1 while the
      # first (or second) ring has the latest strike, else 0, changing on
      # the strike's sample (see Turns).
      def turns(t)
        a = Turns.new(t)
        [a, 1 - a]
      end

      # +t+ (strikes, or the drive's gain) louder by +db_per_octave+ for
      # each octave the struck note is above KEYTRACK_NOTE (quieter below
      # it; for strikes, a slide keeps the level it was struck at).
      def keytracked(t, notes, db_per_octave, cells)
        per = cells.derive(db_per_octave) { |db| db * KEYTRACK_SCALE }
        t * 10**((notes.number - KEYTRACK_NOTE) * per)
      end

      # +punch+ as the share of the note's frequency the strike starts
      # above it: plain numbers and nodes as they are, an Interval (12.st,
      # 50.cents, 1.oct) as its frequency ratio less 1 (12.st is 1, an
      # octave up).
      def punch_share(punch)
        punch.is_a?(Interval) ? punch.ratio - 1 : punch
      end

      # A ring's decay: +held+ while +turn+ is 1, CHOKE otherwise.
      def choked(held, turn)
        (held - CHOKE) * turn + CHOKE
      end

      # A one-note clip of +pitch+ (a Note or MIDI number), a half note.
      def note_clip(pitch)
        MB::Sound.seq(pitch.is_a?(Numeric) ? Note.new(pitch) : pitch, key: nil).n2
      end

      # Two bars of an 808 line in E (slides into A1 and back to E1), for
      # auditions (`play L.inst.trap_808`).
      def phrase
        e1, g1, a1, b1, d2 = %i[E1 G1 A1 B1 D2].map { |n| Note.new(n) }
        MB::Sound.seq(e1.n4, e1.n8, (~g1).n8, a1.n4, R.n8, e1.n8, e1.n4.d, (~d2).n8, (~b1).n4, e1.n4, key: nil)
      end

      # True unless +x+ is a number 0 (nodes count: a knob may move).
      def amount?(x)
        !(x.is_a?(Numeric) && x == 0)
      end

      # Whose turn it is to ring (see Bass808.turns): 0 until the first
      # strike of +trigger+ (any sample above 0), then 1 and 0 in turn, each
      # strike flipping it on its own sample.  Plumbing: the inspector hides
      # it with the note wiring.  (A count of strikes through ceil, an
      # integral, and floor gave the same samples, but put three
      # unexplained math rows in the inspector.)
      class Turns
        include GraphNode
        include GraphNode::SampleRateHelper
        node_traits memory: :short, fresh: 'which of the two 808 rings has the latest strike: a rebuilt voice starts on the first'

        def initialize(trigger)
          @trigger = trigger.get_sampler
          @sample_rate = trigger.sample_rate.to_f
          @turn = 0.0
          @buf = nil
          @node_type_name = '808 turns'
        end

        def sources
          { trigger: @trigger }
        end

        # The turn for each sample of the next +count+ of the trigger (nil
        # once it has ended).  Buffers without a strike fill with the turn;
        # buffers with one step through their samples.
        def sample(count)
          t = @trigger.sample(count)
          return nil if t.nil?

          n = t.length
          @buf = Numo::SFloat.zeros(n) if @buf.nil? || @buf.length != n
          if n == 0 || t.max <= 0
            BufferHelper.fill(@buf, @turn)
            return @buf
          end

          from = 0
          i = 0
          while i < n
            if t[i] > 0
              BufferHelper.fill(@buf, @turn, from, i) if i > from
              @turn = 1.0 - @turn
              from = i
            end
            i += 1
          end
          BufferHelper.fill(@buf, @turn, from, n)
          @buf
        end
      end
    end
  end
end
