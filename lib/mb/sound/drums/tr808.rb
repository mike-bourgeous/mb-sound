module MB
  module Sound
    module Drums
      # TR-808-flavored drum voices, after the classic-synths study (branch
      # research-classic-synths): resonator pings for the bridged-T voices
      # (kick, snare heads, toms, congas, rimshot, claves), six naive square
      # oscillators for the hats, cymbal and cowbell, noise for the snare,
      # clap and maracas.  Playable and inspired by the 808, not an exact
      # emulation.
      #
      # Knobs (numbers or graph nodes, so they can move):
      # - tune: the voice's main frequency in Hz (a number, node, or
      #   Pitch/Note such as E1); for the hats and cymbal the lowest of the
      #   six metal oscillators (205.3 Hz), for the cowbell the lower of its
      #   two squares (540 Hz)
      # - decay: seconds to fall silent (-60 dB), or any Length
      # - tone: 0..1, brightness or balance (see VOICES for each voice)
      # - snappy: 0..1, the snare's noise (the toms' noise breath)
      # - level: output gain (e.g. 0.5 or -6.db)
      # - sigh (kick): how far the pitch sweeps up at the strike (0.45 is
      #   45% above +tune+, falling over 30 ms)
      #
      # Every voice also takes +accent:+ (dB louder for a grid X than an x,
      # or for MIDI velocity 127 than 64; see Drums.accented) and
      # +velocity_curve:+ (:grid or :midi, or :source, the default, by what
      # plays).
      #
      # Examples:
      #     TR808.kick(grid(16, 'X..x..x...x.x...').loop, tune: 48, decay: 1.5)
      #     TR808.cowbell(midi, level: 2)          # any MIDI source plays every hit
      #     TR808.kit(grid(16, kick: 'x...x...', snare: '....x...').loop)
      module TR808
        # The six square oscillators of the hats and cymbal, in Hz (Werner
        # et al., ICMC/SMC 2014: 205.3, 304.4, 369.6, 522.7 nominal; the
        # last two trimmed, typically 540 and 800 Hz, also the cowbell's).
        METAL = [205.3, 304.4, 369.6, 522.7, 540.0, 800.0].freeze

        # Default knobs per voice, in mix order.  +level+ sets the kit
        # balance (the kick peaks near 1 at full velocity).
        VOICES = {
          kick: { tune: 52.0, decay: 2.4, tone: 0.5, sigh: 0.45, level: 1.0 }.freeze,
          snare: { tune: 180.0, decay: 0.25, tone: 0.5, snappy: 0.3, level: 0.9 }.freeze,
          rimshot: { tune: 455.0, decay: 0.07, tone: 0.5, level: 0.5 }.freeze,
          clap: { decay: 0.2, tone: 0.5, level: 0.6 }.freeze,
          closed_hat: { tune: METAL[0], decay: 0.06, tone: 0.5, level: 0.35 }.freeze,
          open_hat: { tune: METAL[0], decay: 0.45, tone: 0.5, level: 0.35 }.freeze,
          cymbal: { tune: METAL[0], decay: 1.6, tone: 0.5, level: 0.3 }.freeze,
          cowbell: { tune: 540.0, decay: 0.42, tone: 0.5, level: 0.45 }.freeze,
          low_tom: { tune: 95.0, decay: 1.7, tone: 0.5, snappy: 0.15, level: 0.7 }.freeze,
          mid_tom: { tune: 140.0, decay: 1.5, tone: 0.5, snappy: 0.15, level: 0.65 }.freeze,
          high_tom: { tune: 190.0, decay: 1.3, tone: 0.5, snappy: 0.15, level: 0.6 }.freeze,
          low_conga: { tune: 220.0, decay: 0.9, tone: 0.3, level: 0.55 }.freeze,
          mid_conga: { tune: 330.0, decay: 0.8, tone: 0.3, level: 0.5 }.freeze,
          high_conga: { tune: 440.0, decay: 0.7, tone: 0.3, level: 0.45 }.freeze,
          claves: { tune: 2500.0, decay: 0.15, tone: 0.5, level: 0.35 }.freeze,
          maracas: { decay: 0.06, tone: 0.5, level: 0.3 }.freeze,
        }.freeze

        # Kit output modes (see .kit).
        OUTPUTS = [:mix, :separate, :individual].freeze

        # dB of `more_cowbell: true` (see .more_cowbell).
        MORE_COWBELL = 6.0

        # dB of more cowbell that doubles its decay (see .more_cowbell).
        MORE_COWBELL_DOUBLING = 12.0

        # Other names for voices (grid rows and keyword arguments).
        ALIASES = {
          bass_drum: :kick, bd: :kick, sd: :snare, rim: :rimshot, side_stick: :rimshot, cp: :clap,
          hat: :closed_hat, hh: :closed_hat, ch: :closed_hat, oh: :open_hat, cy: :cymbal, crash: :cymbal,
          ride: :cymbal, cb: :cowbell, bell: :cowbell, lt: :low_tom, mt: :mid_tom, ht: :high_tom,
          tom: :mid_tom, conga: :mid_conga, lc: :low_conga, mc: :mid_conga, hc: :high_conga,
          cl: :claves, clave: :claves, ma: :maracas, maraca: :maracas, shaker: :maracas,
        }.freeze

        # General MIDI drum notes for each voice (a MIDI pad or drum track
        # plays the kit through these; grid rows named after GM drums land
        # on the same voices).  The 808 has fewer voices than GM, so similar
        # sounds share one (e.g. every cymbal plays the cymbal).
        GM_MAP = Roles.extend_gm_map({
          kick: [35, 36],
          rimshot: [37],
          snare: [38, 40],
          clap: [39],
          closed_hat: [42, 44],
          open_hat: [46],
          low_tom: [41, 43, 45],
          mid_tom: [47, 48],
          high_tom: [50],
          cymbal: [49, 51, 52, 53, 55, 57, 59],
          cowbell: [56],
          high_conga: [62, 60],
          mid_conga: [63, 61],
          low_conga: [64],
          maracas: [69, 70],
          claves: [75, 76, 77],
        })

        # The voices whose +tune+ follows each hit's pitch mark when the
        # kit's source carries them (chop-gen-2; Drums.pitched?): the
        # pinged ones.  The hats and cymbal share a metal bank and the clap
        # and maracas are noise, so they keep their pitch.
        PITCHED = %i[kick snare rimshot cowbell low_tom mid_tom high_tom low_conga mid_conga high_conga claves].freeze

        # Voice names by GM note (from GM_MAP).
        GM_NOTES = GM_MAP.flat_map { |v, notes| notes.map { |n| [n, v] } }.to_h.freeze

        module_function

        # The voice name for +name+ (a voice, an alias, or a GM drum name
        # or note number), or nil.
        def voice_name(name)
          case name
          when Symbol
            return name if VOICES.key?(name)
            return ALIASES[name] if ALIASES.key?(name)
            gm = Sequence::Grid::GM_DRUMS[name]
            gm && GM_NOTES[gm]
          when Numeric
            GM_NOTES[name]
          end
        end

        # Builds the voice +name+ (see VOICES) played by +source+ (see
        # Drums.notes_for; an Array of sources all play it) with +knobs+,
        # returning a Drums::Voice.
        # +:accent+ is in dB (see Drums.accented); +:choke+ (open hat) is a
        # source (or sources) whose hits cut the voice off (the closed hat's,
        # in a kit); +:metal+ is a shared metal oscillator bank (see
        # .metal), as in a kit; +:skip_idle+ as for Voice.
        # +:velocity_curve+ is :grid or :midi (see Drums.accented), by
        # default chosen from the sources (Drums.velocity_curve: clips and
        # grids :grid, MIDI files and live MIDI :midi).
        #
        # +pitched+ (chop-gen-2; TR808.kit passes Drums.pitched? of its
        # source) tunes PITCHED voices by each hit's pitch mark; +reversed+
        # (Drums.reversed?) plays reverse-marked hits as a swell
        # (MIDI::Transform::Swell: the 808 has nothing to play backwards).
        def voice(name, source, **)
          own = Voice::Own.new
          Voice.new(own: own, **own.building { voice_parts(name, source, **) })
        end

        # What #voice gives its Voice.
        private def voice_parts(name, source, accent: DEFAULT_ACCENT, velocity_curve: nil, choke: nil, metal: nil, skip_idle: true, pitched: false, reversed: false, accents: nil, **knobs)
          key = voice_name(name) || raise(ArgumentError, "Unknown TR-808 voice #{name.inspect} (voices: #{VOICES.keys.join(', ')})")
          k = Drums.knobs(key, VOICES[key], knobs)

          notes = []
          trigger_source = ->(src, swell = false) {
            list = src.is_a?(Array) ? src : [src]
            raise ArgumentError, "No source for the #{key}" if list.empty?
            Drums.mix(list.map { |s|
              n = Drums.notes_for(s)
              n = Drums.swelled(n) if n && swell
              notes << n if n
              # Flam-marked notes play as flams (Seq::Step#flam)
              n ? Drums.hits(n, Drums.flams?(s) ? Machine::DEFAULT_FLAM : nil, early: s.is_a?(Sequence::Clip)) : s
            })
          }

          velocity_curve ||= Drums.velocity_curve(source.is_a?(Array) ? source : [source])
          tap = Voice::Tap.new('trigger')
          inputs = [[trigger_source.(source, reversed), tap]]
          trigger = Drums.accented(tap, accent, curve: velocity_curve, shared: accents)
          # (a hit's pitch mark tunes the voice, through a Tap the voice
          # fills like the trigger: one Notes source only)
          tuned = k
          if pitched && PITCHED.include?(key) && notes.length == 1
            pitch_tap = Voice::Tap.new('pitch')
            inputs << [notes[0].pitch_mark, pitch_tap, :held]
            tuned = k.merge(tune: Drums.hz(k[:tune]) * Drums.exp2(pitch_tap * (1 / 12.0)))
          end

          extra = {}
          if key == :open_hat && choke
            choke_tap = Voice::Tap.new('choke')
            inputs << [trigger_source.(choke), choke_tap]
            extra[:choke] = choke_tap
          end
          metal = metal.call if metal.is_a?(Proc)
          extra[:metal] = metal if metal && [:closed_hat, :open_hat, :cymbal].include?(key)

          {
            graph: Build.public_send(key, trigger, **tuned, **extra), name: key, machine: :tr808, inputs: inputs, notes: notes,
            knobs: k.merge(accent: accent, velocity_curve: velocity_curve), skip_idle: skip_idle
          }
        end

        VOICES.each_key do |v|
          define_method(v) do |source, **knobs|
            voice(v, source, **knobs)
          end
        end

        # Builds a Drums::Kit of 808 voices played by +source+:
        # - a grid Kit (`grid(16, kick: 'x...', snare: '....x...')`): each
        #   row plays the voice it names (a voice, an alias such as :hat or
        #   :bd, or a GM drum name; see .voice_name), keeping each row's own
        #   loop (polymeter);
        # - anything else MIDI (a Clip or Seq, a Notes such as the
        #   console's `midi`, a MIDI file or Stream): notes are routed to
        #   voices by GM_MAP (36 kick, 38 snare, 42 closed hat, ...; +:map+
        #   adds or replaces voice => notes entries), every voice of the
        #   map unless +:only+ lists some (for a clip, only the voices its
        #   notes play; every voice for a performed clip, see
        #   Sequence::Clip#performed?).
        #
        # Voice knobs are Hashes by voice name (aliases work), e.g. `kick: {
        # tune: 48, decay: 1.2 }`; +:accent+ (a gain like 6.db, see Drums.accented) applies
        # to every voice unless a voice's Hash sets its own, and so does
        # +:velocity_curve+ (:grid or :midi, by default from the source:
        # :grid for grids and clips, :midi for MIDI files and live MIDI;
        # see Drums.accented).  +:more_cowbell+
        # raises the cowbell and lengthens its decay: true for +6 dB, or a
        # gain like 3.db (see .more_cowbell).
        #
        # The open hat is choked by the closed hat, and the hats and cymbal
        # share one metal oscillator bank when their tunes are the same
        # numbers, as on the 808.  Idle voices are skipped unless
        # +skip_idle: false+ (see Voice).
        #
        # +outputs:+ :mix (default) returns the Kit, the voices mixed to one
        # channel; :separate (alias :individual) returns a GraphNode::Channels
        # bundle with one channel per voice instead, like a drum machine's
        # individual outputs: the voices the kit builds, in VOICES order
        # (kick, snare, rimshot, clap, closed_hat, open_hat, cymbal,
        # cowbell, toms, congas, claves, maracas), named by voice, so
        # `outs[:snare]` is the snare and `outs.names` lists them.  Chokes
        # and the shared metal bank work as in the mix; sample every channel
        # each buffer (as a Session does).  The channels add up to the mix
        # exactly (summed in channel order in float32).
        #
        # +seed:+ - the kit's random seed (default: a sub-seed of
        # MB::Sound.seed).  Each voice's noise derives from it (voice i is
        # built in MB::Sound.with_seed(seed + 1 + i), i in VOICES order;
        # 2026-10-10), so one seed repeats the whole kit.
        #
        # +tune:+ is the whole kit's tune in semitones (kit-tune-1; a number,
        # an Interval, or a param or knob read while the kit builds; see
        # Drums.kit_tune): every voice's tune (all in Hz) moves by 2 **
        # (semitones / 12), the hats and cymbal still sharing a bank.  At 0
        # (the default) the voices build exactly as before.
        def kit(source, accent: DEFAULT_ACCENT, velocity_curve: nil, only: nil, map: {}, more_cowbell: nil, skip_idle: true, outputs: :mix, seed: nil, tune: 0,
                **settings)
          unless OUTPUTS.include?(outputs)
            raise ArgumentError, "Unknown outputs: #{outputs.inspect} (outputs: #{OUTPUTS.map(&:inspect).join(', ')})"
          end

          settings = settings.to_h { |name, k|
            key = voice_name(name) || raise(ArgumentError, "Unknown TR-808 voice #{name.inspect} (voices: #{VOICES.keys.join(', ')})")
            raise ArgumentError, "Knobs for the #{key} must be a Hash (got #{k.inspect})" unless k.is_a?(Hash)
            [key, k]
          }
          settings[:cowbell] = TR808.more_cowbell(settings[:cowbell] || {}, more_cowbell) if more_cowbell
          ratio = Drums.tune_ratio(Drums.kit_tune(tune))
          unless ratio == 1
            settings = VOICES.to_h { |v, defaults|
              k = settings.fetch(v, {})
              next [v, k] unless defaults.key?(:tune)
              t = Drums.hz(k.fetch(:tune, defaults[:tune]))
              [v, k.merge(tune: t * ratio)]
            }.reject { |_, k| k.empty? }
          end

          sources = voice_sources(source, only: only, map: map, early_flam: Drums.flams?(source) ? Machine::DEFAULT_FLAM : nil, velocity_curve: velocity_curve)
          raise SourceMismatch, "Nothing in #{source} plays a TR-808 voice" if sources.empty?

          # Shared metal bank for voices with the same (numeric) tune
          banks = {}
          metal_tune = ->(v) { settings.fetch(v, {}).fetch(:tune, VOICES[v][:tune]) }
          # (the bank that two or three of them share, built or not, is the
          # kit's: named alike in every scene, #kit_part, and the others keep it
          # when one's tune becomes a knob; a bank for one is that voice's)
          shared_tune, sharing = %i[closed_hat open_hat cymbal].map(&metal_tune).grep(Numeric).tally.max_by(&:last)
          # (the drums there for the keys alone have a bank of their own: a bank
          # with one reader rests between its hits, one with more runs on, so a
          # lone hat would sound other than in a kit of the drums its clip plays)
          keys_only = Session::Hands.building&.for_keys.to_a.dup
          metal_for = ->(voice_key) {
            tune = metal_tune.(voice_key)
            tune.is_a?(Numeric) ? (banks[[tune.to_f, keys_only.include?(voice_key)]] ||= metal(tune).tap { |m| m.kit_part = KIT_PARTS[0] if sharing > 1 && tune == shared_tune }) : nil
          }

          # The open hat's choke reads the closed hat's notes through its own
          # Notes (each voice reads its sources itself)
          choke_sources = ->(src) {
            Array(src).map { |s| s.is_a?(MB::Sound::Notes) ? MB::Sound::Notes.new(s.stream, sustain: false) : s }
          }

          seed = seed.nil? ? MB::Sound.next_seed : Integer(seed)
          pitched = Drums.pitched?(source)
          reversed = Drums.reversed?(source)
          velocity_curve = nil if velocity_curve == :source
          accents = AccentCurve.for(accent, velocity_curve, Drums.velocity_curve(source))
          voices = {}
          VOICES.each_key.with_index do |v, idx|
            next unless sources.key?(v)

            knobs = settings.fetch(v, {})
            opts = { accent: accent, velocity_curve: velocity_curve, skip_idle: skip_idle, pitched: pitched, reversed: reversed, accents: accents }.merge(knobs)
            # (made as the first of them is, for that voice: it rests with a hat that
            # has it alone)
            opts[:metal] = -> { metal_for.(v) } if [:closed_hat, :open_hat, :cymbal].include?(v)
            opts[:choke] = choke_sources.(sources[:closed_hat]) if v == :open_hat && sources[:closed_hat]
            voices[v] = MB::Sound.with_seed(seed + 1 + idx) { voice(v, sources[v], **opts) }
          end

          for_keys = Drums.take_for_keys!(voices)
          if outputs == :mix
            # What a clip swapped in later must look like for this kit to
            # play it as if built for it (see Kit#plays_clip?)
            clip_notes = Drums.clip_notes(source, voices.keys, ->(v) { gm_notes(v, map) })
            Kit.new(voices, machine: :tr808, clip_notes: clip_notes, velocity_curve: velocity_curve.nil? && !source.is_a?(Sequence::Kit) ? Drums.velocity_curve(source) : nil, flams: Drums.flams?(source),
                            pitched: pitched, reversed: reversed, design_voices: machine.names, tune: tune, accent_curve: accents, for_keys: for_keys)
          else
            GraphNode::Channels.new(voices.values, names: voices.keys).named('tr808 outputs')
          end
        end

        # Returns cowbell +knobs+ with more cowbell: +amount+ is true (+6
        # dB) or a gain (`6.db`, or a bare linear gain; Decibels.db_of).
        # The level rises by +amount+ and the decay (given or
        # default) grows with it, doubling every MORE_COWBELL_DOUBLING dB:
        # decay × 2 ** (dB / 12), so +6 dB rings about 1.41x as long (0.71
        # s by default) and +12 dB twice as long (1 s).  Negative amounts
        # give less (and shorter) cowbell.
        def more_cowbell(knobs, amount)
          db = amount == true ? MORE_COWBELL : Decibels.db_of(amount, 'more_cowbell')
          knobs.merge(
            level: knobs.fetch(:level, VOICES[:cowbell][:level]) * 10 ** (db / 20.0),
            decay: knobs.fetch(:decay, VOICES[:cowbell][:decay]) * 2 ** (db / MORE_COWBELL_DOUBLING),
          )
        end

        # The notes that play voice +v+ in a kit with +map+ (see .kit).
        def gm_notes(v, map)
          map.each { |k, notes| return Array(notes) if voice_name(k) == v }
          GM_MAP.fetch(v)
        end

        # Sources by voice name for .kit (see there).
        # +early_flam+: see Drums::Machine#voice_sources.
        def voice_sources(source, only:, map:, early_flam: nil, velocity_curve: nil)
          only = only && Array(only).map { |v| voice_name(v) || raise(ArgumentError, "Unknown TR-808 voice #{v.inspect}") }

          if source.is_a?(Sequence::Kit)
            groups = Drums.row_groups(source, only: only, label: 'TR-808', voices: VOICES.keys, names: VOICES.keys + ALIASES.keys) { |r| voice_name(r) }
            return Drums.rows_for_keys(groups, only || GM_MAP.keys, ->(v) { gm_notes(v, map) }, velocity_curve)
          end

          gm = GM_MAP.merge(map.to_h { |v, notes|
            [voice_name(v) || raise(ArgumentError, "Unknown TR-808 voice #{v.inspect} in map:"), Array(notes)]
          })
          voices = only || gm.keys
          if source.is_a?(Sequence::Clip) && !source.performed?
            # A clip's notes are known: only the voices it plays (a
            # performed clip may be a recording's placeholder, or be
            # swapped for the next take: every voice of the map)
            values = source.values
            own = voices.select { |v| gm.fetch(v).any? { |n| values.include?(n) } }
            # (a track's keys play every drum)
            if !(b = Session::Hands.building) || own.empty? then voices = own
            else b.for_keys.concat(voices - own)
            end
          end
          Drums.clip_for_keys(source, velocity_curve)
          stream = MB::Sound::MIDI::Stream.for(source)
          stream.source.play_flams_early(early_flam) if early_flam && source.is_a?(Sequence::Clip) && stream.source.is_a?(MIDI::ClipSource)
          voices.to_h { |v| [v, MB::Sound::Notes.new(stream.keys(*gm.fetch(v)), sustain: false)] }
        end

        # The 808's voices as a Drums::Machine (kit builder design), for
        # mixing them into kits of your own (Drums::Builder#tr808): the same
        # Build graphs, knobs, GM notes, and aliases, the open hat choked by
        # the closed hat; each hat and cymbal has its own metal bank.  (.kit
        # remains the 808 itself: shared metal banks, more_cowbell, and its
        # own voice seeds.)
        def machine
          @machine ||= Drums.machine(:tr808) do |b|
            VOICES.each do |name, defaults|
              aliases = ALIASES.select { |_, v| v == name }.keys
              b.voice(name, **defaults, gm: GM_MAP[name], as: aliases) do |h|
                # (the whole kit's tune moves every voice with a tune, the
                # hits' pitch marks only the pinged ones; Hit#retuned)
                knobs = if PITCHED.include?(name) then h.knobs.merge(tune: h.pitched(h.knobs[:tune]))
                        elsif h.knobs.key?(:tune) && h.kit_tune != 0 then h.knobs.merge(tune: h.retuned(h.knobs[:tune]))
                        else h.knobs
                        end
                Build.public_send(name, h.trigger, **knobs, level: 1.0)
              end
            end
            b.choke :open_hat, by: :closed_hat
          end
        end

        # The six metal oscillators (naive squares, like the circuit) mixed
        # at 1/6 each, with the lowest at +tune+ Hz (number or node) and the
        # others at their 808 ratios.
        def metal(tune = METAL[0], freqs: METAL)
          tune = Drums.hz(tune)
          ratios = freqs.map { |f| f / freqs[0] }
          Drums.mix(ratios.map { |r|
            f = tune * r
            (f.is_a?(Numeric) ? f.hz : f.tone).asquare.at(1.0 / ratios.length)
          }).named('808 metal')
        end

        # The graph builders for each voice, from the (accented) trigger
        # signal and the knobs.  Each returns the voice's graph at about
        # +level+ peak for full velocity.
        module Build
          S = MB::Sound

          # Snare noise: seconds of decay per unit of snappy (plus 0.1 s),
          # and gain per unit of snappy.
          SNARE_NOISE_TIME = 0.25
          SNARE_NOISE_GAIN = 1.4

          # Seconds the kick's pitch sigh takes to fall away.
          KICK_SWEEP = 0.03

          module_function

          # Bridged-T resonator pinged by the trigger, its pitch sweeping up
          # by +sigh+ at the strike (the trigger pulse leaking into the
          # resonator), plus a lowpassed click whose brightness is +tone+.
          def kick(t, tune:, decay:, tone:, sigh:, level:)
            body = kick_body(t, Drums.hz(tune), decay: decay, sigh: sigh)
            (Drums.mix(body * 0.8, kick_click(t, tone)).softclip(0.8, 1.0) * level).named('808 kick')
          end

          # The kick's body: a resonator pinged by +t+ at +freq+ (Hz, a
          # number or node), its pitch starting +sigh+ above +freq+ (0.45:
          # 45% higher) at each strike and falling onto it over +sweep+
          # seconds, ringing out over +decay+ (seconds or a node).  Shared
          # with the melodic 808 (MB::Sound::Bass808), which plays it on
          # notes.
          def kick_body(t, freq, decay:, sigh:, sweep: KICK_SWEEP)
            sweep = Drums.decay_env(t, sweep, velocity: false) * sigh + 1
            t.ping(sweep * freq, decay: decay)
          end

          # The kick's click: the trigger through a lowpass whose cutoff
          # (400 Hz × 16 ** +tone+) and height rise with +tone+, times
          # +amount+ (a number or node; 1 is the kick's).  +cells+ (a
          # GraphNode::BuilderSection) works its numbers out where they are
          # settings of a builder's.
          def kick_click(t, tone, amount = 1, cells: nil)
            work = ->(*v, &b) { cells ? cells.derive(*v, &b) : b.(*v) }
            height = work.(tone, amount) { |x, a|
              h = 0.35 + 0.5 * x
              a.is_a?(Numeric) && a == 1 ? h : h * a
            }
            (t * height).filter(:lowpass, cutoff: work.(tone) { |x| Drums.exp2(x * 4) * 400 }, quality: 0.7)
          end

          # Two pinged heads (+tune+ and 1.86 × +tune+; +tone+ shifts the
          # balance to the upper one) plus band-limited noise whose level
          # and length are +snappy+.
          def snare(t, tune:, decay:, tone:, snappy:, level:)
            f = Drums.hz(tune)
            low = t.ping(f, decay: decay) * (1.0 - 0.5 * tone)
            high = t.ping(f * 1.86, decay: decay * 0.67) * (0.5 + 0.5 * tone)
            noise = S.noise
              .filter(:highpass, cutoff: 1800, quality: 0.7)
              .filter(:lowpass, cutoff: Drums.exp2(tone - 0.5) * 9000, quality: 0.7)
            noise_env = Drums.decay_env(t, snappy * SNARE_NOISE_TIME + 0.1)
            (Drums.mix(Drums.mix(low, high) * 0.33, noise * noise_env * (snappy * SNARE_NOISE_GAIN)) * level).named('808 snare')
          end

          # Two short pings (455 Hz and 3.66 × that; +tone+ favors the upper
          # one) through a highpass and a hard-ish clip for the knock.
          def rimshot(t, tune:, decay:, tone:, level:)
            f = Drums.hz(tune)
            pings = Drums.mix(t.ping(f, decay: decay) * (1.2 - 0.6 * tone), t.ping(f * 3.66, decay: decay * 0.6) * (0.4 + 0.8 * tone))
            ((pings.filter(:highpass, cutoff: 400, quality: 0.7) * 0.9).softclip(0.8, 1.0) * level).named('808 rimshot')
          end

          # Bandpassed noise (about 1.1 kHz, +tone+ moves it) with three
          # quick bursts about 10.5 ms apart, then a tail of +decay+.
          def clap(t, decay:, tone:, level:)
            spacing = 0.0105
            bursts = Drums.mix(t, t.delay(spacing), t.delay(spacing * 2))
            burst_env = S.adsr(0.0002, spacing * 0.9, 0.0, 0.001, trigger: bursts, velocity: bursts, curve: [0, 20, 20], hold: false)
            tail = t.delay(spacing * 3)
            tail_env = Drums.decay_env(tail, decay)
            noise = S.noise.filter(:bandpass, cutoff: Drums.exp2(tone - 0.5) * 1100, quality: 1.6)
            (noise * (burst_env + tail_env * 0.5) * (4.6 * level)).named('808 clap')
          end

          # The metal oscillators through the upper (~7.1 kHz) band and a
          # highpass (+tone+ moves it ±1/2 octave).
          def hats(metal, tone)
            hp = Drums.exp2(tone - 0.5) * 6000
            metal.filter(:bandpass, cutoff: 7100, quality: 1.2).filter(:highpass, cutoff: hp, quality: 0.7)
          end

          def closed_hat(t, tune:, decay:, tone:, level:, metal: nil)
            band = hats(metal || TR808.metal(tune), tone)
            (band * Drums.decay_env(t, decay) * (7.8 * level)).named('808 closed hat')
          end

          # The open hat: the closed hat's sound with a longer decay, cut off
          # by +choke+ (the closed hat's trigger in a kit).
          def open_hat(t, tune:, decay:, tone:, level:, metal: nil, choke: nil)
            band = hats(metal || TR808.metal(tune), tone)
            env = S.adsr(0.0005, decay, 0.0, 0.001, trigger: t, velocity: t, choke: choke, curve: [0, 60, 60], hold: false)
            (band * env * (5.7 * level)).named('808 open hat')
          end

          # Both metal bands (~3.44 and ~7.1 kHz): +tone+ trades the long
          # lower band for the shorter upper one.
          def cymbal(t, tune:, decay:, tone:, level:, metal: nil)
            m = metal || TR808.metal(tune)
            low = m.filter(:bandpass, cutoff: 3440, quality: 1.5) * Drums.decay_env(t, decay) * (1.0 - 0.7 * tone)
            high = m.filter(:bandpass, cutoff: 7100, quality: 1.2) * Drums.decay_env(t, decay * 0.5) * (0.4 + tone)
            (Drums.mix(low, high) * (2.5 * level)).named('808 cymbal')
          end

          # Two squares (540 and 800 Hz) through a bandpass (+tone+ moves it
          # around 2.64 kHz), with a fast drop into a +decay+ tail.
          def cowbell(t, tune:, decay:, tone:, level:)
            f = Drums.hz(tune)
            squares = TR808.metal(f, freqs: [540.0, 800.0])
            env = Drums.mix(Drums.decay_env(t, 0.02) * 0.6, Drums.decay_env(t, decay) * 0.4)
            band = squares.filter(:bandpass, cutoff: Drums.exp2(tone - 0.5) * (f * (2640 / 540.0)), quality: 1.5)
            (band * env * (2.2 * level)).named('808 cowbell')
          end

          # A tuned ping whose pitch drops (+tone+: 0 none, 1 50%) over 50
          # ms, plus a breath of bandpassed noise (+snappy+).
          def tom(t, tune:, decay:, tone:, snappy:, level:, name: 'tom')
            f = Drums.hz(tune)
            drop = Drums.decay_env(t, 0.05, velocity: false) * (0.5 * tone) + 1
            body = t.ping(drop * f, decay: decay)
            parts = [body]
            if !snappy.is_a?(Numeric) || snappy > 0
              parts << S.noise.filter(:bandpass, cutoff: f * 6, quality: 1.0) * Drums.decay_env(t, decay * 0.08) * snappy
            end
            (Drums.mix(*parts) * level).named("808 #{name}")
          end

          def low_tom(t, **k) = tom(t, **k, name: 'low tom')
          def mid_tom(t, **k) = tom(t, **k, name: 'mid tom')
          def high_tom(t, **k) = tom(t, **k, name: 'high tom')

          # Congas: toms without the noise.
          def conga(t, tune:, decay:, tone:, level:, name: 'conga')
            tom(t, tune: tune, decay: decay, tone: tone, snappy: 0, level: level, name: name)
          end

          def low_conga(t, **k) = conga(t, **k, name: 'low conga')
          def mid_conga(t, **k) = conga(t, **k, name: 'mid conga')
          def high_conga(t, **k) = conga(t, **k, name: 'high conga')

          # A high, short ping (+tone+ adds a slight pitch drop).
          def claves(t, tune:, decay:, tone:, level:)
            drop = Drums.decay_env(t, 0.01, velocity: false) * (0.1 * tone) + 1
            (t.ping(drop * Drums.hz(tune), decay: decay) * level).named('808 claves')
          end

          # A short burst of highpassed noise (+tone+ moves the highpass).
          def maracas(t, decay:, tone:, level:)
            noise = S.noise.filter(:highpass, cutoff: Drums.exp2(tone - 0.5) * 5000, quality: 0.7)
            env = S.adsr(0.002, decay, 0.0, 0.001, trigger: t, velocity: t, curve: [0, 40, 40], hold: false)
            (noise * env * (1.05 * level)).named('808 maracas')
          end
        end
      end
    end
  end
end
