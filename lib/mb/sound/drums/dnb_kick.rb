module MB
  module Sound
    module Drums
      # A model of the drum-and-bass kick family: one kit voice whose
      # defaults are the family's center, whose macro knobs (drop, sustain,
      # bite, dust, lofi; -1..1, 0 the center) move it along the directions
      # the family varies while it stays a DnB kick, and whose raw knobs
      # (RAW) reach the rest.  Its numbers are statistics of kicks that were
      # measured and fitted locally and never ship (drums.md, Genre family
      # models).  A library kit entry (`L.kit.dnb_kick`) and a design kit
      # blocks borrow (`kit(src) { borrow :dnb_kick }`; Builder#borrow),
      # with a few kicks picked by ear beside it (PRESETS).
      #
      #     play L.kit.dnb_kick                                         # a beat (the kick's row)
      #     bg :kick, L.kit.dnb_kick.(grid(16, kick: 'X.........X.....').loop, kick: { drop: 0.5 })
      #     bg :kick, L.kit.dnb_kick.(grid(4, kick: 'XXXX').loop, kick: { sustain: tween([-1.0, 1.0], 4.bars, curve: :linear) })
      #     bg :beat, kit(grid(16, kick: 'X.........X.....', snare: '....X.......X...').loop) { borrow :dnb_kick; tr909 :snare }
      #
      # The layers, in signal order (.layers):
      # - body: a sine ping at +tune+ Hz whose pitch falls +glide+ semitones
      #   (fast over +glide_time+, a +tail+ share of it over 4 x that),
      #   swelling in over +swell+, ringing +decay+; +jump+ moves its start
      #   from a zero crossing (0) to its peak (1), a DC jump attack;
      # - knock: the struck membrane's upper modes, gliding with the body;
      # - both under the amp envelope (+env1+ ... +env3_curve+: a transient
      #   falling onto a body, then a cut) into a soft clip (+drive+,
      #   +bias+), so the loud attack distorts and the fading body cleans
      #   up, then a gate after +length+;
      # - beater (+attack+ ...), tick (+tick+ ...), and snap (+snap+ ...):
      #   a late band-passed click, a noise band, and a highpassed burst on
      #   the attack, under the same envelope;
      # - a transient shaper (+shape_attack+, +shape_sustain+), a short room
      #   (+room+ ...), a compressor (+comp_threshold+ ...), a low shelf
      #   (+weight+), and the sampler's lo-fi (+bits+, +rate+).
      #
      # Every setting may be a live knob (a node): nothing here does Ruby
      # arithmetic on a setting to decide what to build.  A setting past
      # its range plays at the range's end.
      module DnbKick
        # The raw knobs: name => [range, center, description].  The ranges
        # span the family; the centers are its weighted mean, but +attack+
        # (the beater): the family's center has no click.
        RAW = {
          tune: [35.0..130.0, 69.27, 'Hz the body settles at'],
          glide: [0.0..32.0, 18.39, 'semitones the body starts above tune'],
          glide_time: [0.03..0.5, 0.07765, 'seconds of the glide\'s fast part (60 dB curve)'],
          tail: [0.0..0.6, 0.1426, 'share of the glide in a slow drop over 4 x glide_time'],
          swell: [0.0005..0.03, 0.00368, 'seconds the body swells in over'],
          body_level: [0.01..1.0, 0.9259, 'level of the body against the knock (low: a quiet fundamental under a loud upper mode)'],
          jump: [0.0..1.0, 0.2401, 'the DC jump attack: 0 the body starts at a zero crossing, 1 at its peak'],
          decay: [0.08..2.0, 0.4214, 'seconds the body falls 60 dB over'],
          length: [0.03..0.5, 0.09462, 'seconds until the gate has closed (held to 7/8, then faded)'],
          drive: [0.0..2.5, 0.9597, 'soft clip drive (gain 2^(2 drive))'],
          bias: [-0.5..0.5, 0.0548, 'offset into the soft clip: even harmonics (the DC is filtered out after)'],
          knock: [0.0..1.0, 0.5236, 'level of the membrane modes'],
          knock_tune: [0.7..2.6, 0.8946, 'the modes\' base as a multiple of the body\'s frequency'],
          knock_decay: [0.02..1.0, 0.2845, 'seconds the modes ring'],
          attack: [0.0..1.0, 0.0, 'beater click level: a short burst of band-passed noise'],
          attack_tone: [0.0..1.0, 0.3574, 'beater click center, 1-8 kHz'],
          attack_decay: [0.0005..0.05, 0.00215, 'seconds the beater click falls 60 dB over'],
          attack_delay: [0.0..0.008, 0.00086, 'seconds from the hit to the beater click'],
          tick: [0.0..3.0, 0.6183, 'noise band level'],
          tick_tone: [0.0..1.0, 0.4746, 'noise band center, 400 Hz-9.6 kHz'],
          tick_decay: [0.01..0.4, 0.1691, 'seconds the noise falls 60 dB over'],
          snap: [0.0..3.0, 0.2417, 'level of the snap: a highpassed noise burst on the attack (the punch above 1.7 kHz)'],
          snap_tone: [1000.0..8000.0, 2276.0, 'Hz of the snap\'s highpass'],
          snap_decay: [0.002..0.05, 0.01413, 'seconds the snap falls 60 dB over'],
          bits: [4.0..16.0, 11.69, 'bit depth of the lo-fi quantizer (16 clean)'],
          rate: [4000.0..48000.0, 22860.0, 'Hz of the lo-fi sample-rate reduction (48000 clean)'],
          weight: [-24.0..6.0, 0.9169, 'dB of the 180 Hz low shelf'],
          env1: [0.0..1.0, 0.6129, 'level the amp envelope\'s first segment falls to (of the peak): the transient'],
          env1_time: [0.001..0.1, 0.00646, 'seconds of the amp envelope\'s first segment'],
          env1_curve: [-60.0..60.0, -1.439, 'dB curve of the first segment (+ moves fast first, - slow first, 0 a line)'],
          env2: [0.0..1.0, 0.588, 'level at the end of the amp envelope\'s second segment: the body'],
          env2_time: [0.005..0.5, 0.1485, 'seconds of the amp envelope\'s second segment'],
          env2_curve: [-60.0..60.0, 9.299, 'dB curve of the second segment'],
          env3_time: [0.005..0.5, 0.1223, 'seconds of the amp envelope\'s last segment, down to silence'],
          env3_curve: [-60.0..60.0, 0.7355, 'dB curve of the last segment'],
          room: [0.0..1.0, 0.2405, 'level of the room reverb (before the compressor)'],
          room_size: [0.0..1.0, 0.4847, 'size of the room: 0 a booth, 1 a small room (a crossfade of two rooms)'],
          room_decay: [0.05..1.0, 0.2819, 'seconds the room\'s tail falls 60 dB over'],
          room_tone: [20.0..2000.0, 20.0, 'Hz of the highpass on the room (20 leaves it whole; higher, a higher-pitched room tone over the body)'],
          shape_attack: [-12.0..12.0, 0.0, 'dB the transient shaper turns the attacks of the combined layers up or down'],
          shape_sustain: [-12.0..12.0, 0.0, 'dB the transient shaper turns the tails of the combined layers up or down'],
          comp_threshold: [-40.0..0.0, -14.13, 'dB the compressor starts at (the hit peaks near 0 dB)'],
          comp_ratio: [1.0..20.0, 4.414, 'compressor ratio (1 off)'],
          comp_attack: [0.0001..0.03, 0.00525, 'seconds of the compressor\'s attack'],
          comp_release: [0.01..0.5, 0.08848, 'seconds of the compressor\'s release'],
        }.freeze

        # The raw knobs' units (the rest are plain amounts).
        UNITS = {
          'Hz' => %i[tune snap_tone rate room_tone],
          'semitones' => %i[glide],
          's' => %i[glide_time swell decay length knock_decay attack_decay attack_delay tick_decay snap_decay env1_time env2_time env3_time
                    room_decay comp_attack comp_release],
          'dB' => %i[weight shape_attack shape_sustain comp_threshold],
        }.flat_map { |unit, names| names.map { |n| [n, unit] } }.to_h.freeze

        # Settings that move by ratio, under a macro and as knobs (the rest
        # move linearly).
        LOG = %i[tune glide_time swell body_level decay length knock_tune knock_decay attack_decay tick_decay rate snap_tone snap_decay
                 env1_time env2_time env3_time room_decay room_tone comp_ratio comp_attack comp_release].freeze

        # The room's two networks (+room_size+ crossfades them): a booth and
        # a small room (the reverb's room sizes), each decaying 60 dB over
        # ROOM_NETWORK_DECAY seconds.  A decay envelope on each wet gain
        # shortens the tails to +room_decay+, so the decay is a live knob
        # (a network's own size and decay lay out its delays when built).
        # The next hit opens that gain again over what is left in the
        # network, so the network decays hardly longer than the longest
        # +room_decay+ (1 s).
        ROOM_SIZES = [0.05, 0.5].freeze
        ROOM_NETWORK_DECAY = 1.05

        # Seconds the last hit's body takes to fade when a hit lands on it
        # (see .body), and seconds the room's gain takes to open again (see
        # .roomed): a jump in one sample clicks.
        BODY_FADE = 0.0015
        ROOM_ATTACK = 0.005

        # The macro knobs: name => { low:, high:, loadings: { raw => unit
        # steps per unit of score }, about: }.  Position -1..1 maps to the
        # family's furthest score below (low) and above (high) the center; a
        # unit step is a linear knob's whole range, or a LOG knob's range
        # ratio.  drop and bite are the first two principal directions of
        # the family's fitted points; sustain and dust are its main
        # directions inside a few knobs, so each moves only what its name
        # says, with the room's decay following sustain.  lofi is set by
        # hand: the family's own spread there (16-37 kHz, 10.7-13 bits) was
        # too small to hear.  Only drop moves a
        # tuning knob, and no macro moves drive or bias (a macro shouldn't
        # end in clipping).
        MACROS = {
          drop: {
            low: -0.5684, high: 0.6949, about: 'knock to drop: -1 a short knock (90 Hz after a 10-semitone fall, 20 dB down by 70 ms), +1 a long classic drop (51 Hz after a 28-semitone fall, 20 dB down by 130 ms, more compressed, a small room)',
            loadings: { tune: -0.3463, glide: 0.4401, glide_time: 0.342, tail: -0.1342, swell: -0.1585, body_level: 0.0829, jump: -0.0336,
                        decay: 0.0642, length: 0.194, knock: -0.1993, knock_tune: 0.3079, knock_decay: -0.2097, attack: -0.1069, attack_tone: 0.2528,
                        attack_decay: -0.0463, attack_delay: 0.0482, tick: 0.1213, tick_tone: 0.0199, tick_decay: 0.1079, snap: -0.0935,
                        snap_tone: 0.2839, snap_decay: -0.1833, bits: -0.073, rate: 0.0279, weight: 0.0497, env1: 0.111, env1_time: 0.0978,
                        env1_curve: -0.1485, env2: 0.0109, env2_time: 0.0446, env2_curve: 0.0007, env3_time: 0.0317, env3_curve: -0.1788,
                        room: 0.2905, room_size: -0.2183, room_decay: -0.5321, room_tone: 0.0995, comp_threshold: -0.1086, comp_ratio: 0.2408,
                        comp_attack: -0.1935, comp_release: 0.0087 },
          },
          sustain: {
            low: -0.2852, high: 0.4489, about: 'short to sustained, at the same pitch: -1 a short gate and a short room (31 dB under the peak by 50 ms), +1 the body held and the room ringing on under it (17 dB under the peak at 100 ms, 33 at 200, where the center is 35 and 51 under)',
            loadings: { decay: -0.1317, length: 0.9238, env2: 0.2573, env2_time: -0.3229, env2_curve: -0.3284, env3_time: 0.1459, env3_curve: 0.3811,
                        room_decay: 0.4 },
          },
          bite: {
            low: -0.5599, high: 0.3003, about: 'soft to bite, at the same pitch: -1 a soft 31 ms transient, a darker noise tick, no snap or room; +1 a snap on the attack, cleaner, a small room, a quicker compressor release',
            loadings: { swell: -0.3424, body_level: 0.0535, jump: -0.5564, decay: 0.114, length: -0.0951, knock: -0.0063, knock_decay: 0.5025,
                        attack: 0.1774, attack_tone: 0.1226, attack_decay: -0.1519, attack_delay: 0.2446, tick: -0.1903, tick_tone: 0.4315,
                        tick_decay: 0.1753, snap: 0.2839, snap_tone: -0.0384, snap_decay: -0.4467, bits: 0.36342, rate: 0.07233, weight: -0.0014,
                        env1: 0.053, env1_time: -0.604, env1_curve: 0.1036, env2: -0.1016, env2_time: -0.1197, env2_curve: -0.0517,
                        env3_time: 0.0031, env3_curve: 0.2323, room: 0.5582, room_size: -0.1029, room_decay: 0.0863, room_tone: 0.2538,
                        comp_threshold: 0.0518, comp_ratio: -0.1659, comp_attack: 0.0682, comp_release: -0.6012 },
          },
          dust: {
            low: -0.179, high: 0.0769, about: 'clean to a noisy tail: the noise tick louder, brighter and longer against the body (+1 puts the tail 7-14 dB noisier than the center, -1 3-5 dB cleaner); the body and its pitch stay',
            loadings: { tick: 0.849, tick_tone: 1.3838, tick_decay: 2.6655, snap: 0.3083, snap_decay: -1.6777 },
          },
          lofi: {
            low: -1.0, high: 1.0, about: 'clean to an old sampler: -1 clean and open (48 kHz, 16 bits, a brighter tick), +1 crushed (6 kHz, 5.7 bits, a darker tick); the pitch and the envelope stay',
            loadings: { tick_tone: -0.3, bits: -0.5, rate: -0.54 },
          },
        }.freeze

        # Kicks of the family picked by ear, each a kit entry and a design of
        # its own (`L.kit.x`, `borrow :x`): name => { kick: its raw knobs,
        # level: what puts an accented hit at the center's loudness, about:,
        # tags: }.  Their macros start at 0 and add what they add to the
        # center, which from another start may not do what it does there: a
        # few run backwards (drums.md).  This table is the only place a name
        # is written.
        PRESETS = {
          dnb_kick_deep: {
            about: 'Deep and long: a 51 Hz body, driven, held for 100 ms under a small room',
            tags: %i[long], level: 0.93,
            kick: {
              tune: 51.4, glide: 27.83425, glide_time: 0.10295, tail: 0.0, swell: 0.00069, body_level: 1.0, jump: 0.0, decay: 0.28724,
              length: 0.5, drive: 1.95692, bias: 0.05082, knock: 0.24023, knock_tune: 0.7, knock_decay: 0.53153, attack: 0.05,
              attack_tone: 0.31644, attack_decay: 0.0027, attack_delay: 0.0047, tick: 0.8, tick_tone: 0.80618, tick_decay: 0.04841, snap: 1.0,
              snap_tone: 1807.91511, snap_decay: 0.01782, bits: 11.63149, rate: 23446.98451, weight: 5.67823, env1: 0.72423, env1_time: 0.00133,
              env1_curve: -21.97035, env2: 0.8, env2_time: 0.33971, env2_curve: -6.69848, env3_time: 0.29156, env3_curve: 25.43979, room: 0.9148,
              room_size: 0.11047, room_decay: 0.06431, room_tone: 104.93051, shape_attack: 0.0, shape_sustain: 0.0, comp_threshold: -14.67972,
              comp_ratio: 4.21197, comp_attack: 0.00353, comp_release: 0.03579
            },
          },
          dnb_kick_dusty: {
            about: 'High, short, and noisy: 107 Hz with no fall in pitch, over in 75 ms',
            tags: %i[noisy short], level: 0.85,
            kick: {
              tune: 107.457638, glide: 0.0, glide_time: 0.08757, tail: 0.49033, swell: 0.01808, body_level: 1.0, jump: 0.15319, decay: 0.52035,
              length: 0.03019, drive: 0.97388, bias: 0.43267, knock: 0.15321, knock_tune: 2.503978, knock_decay: 0.04218, attack: 0.0,
              attack_tone: 0.3924, attack_decay: 0.002, attack_delay: 0.0, tick: 0.899164, tick_tone: 0.58185, tick_decay: 0.200142,
              snap: 0.45553, snap_tone: 5268.501296, snap_decay: 0.03863, bits: 15.57166, rate: 16268.28033, weight: -1.80873, env1: 0.51446,
              env1_time: 0.04381, env1_curve: -58.99943, env2: 0.98093, env2_time: 0.16456, env2_curve: -48.90118, env3_time: 0.48575,
              env3_curve: -45.18271, room: 0.34167, room_size: 0.23172, room_decay: 0.23045, room_tone: 20.0, shape_attack: 0.0,
              shape_sustain: 0.0, comp_threshold: -27.52663, comp_ratio: 1.01686, comp_attack: 0.01139, comp_release: 0.31741
            },
          },
          dnb_kick_click: {
            about: 'A sharp beater click over a soft, low thump, in a small room',
            tags: %i[beater roomy], level: 1.6,
            kick: {
              tune: 35.0, glide: 12.89811, glide_time: 0.04544, tail: 0.38076, swell: 0.00387, body_level: 0.01702, jump: 0.42189, decay: 0.2252,
              length: 0.04352, drive: 2.12399, bias: -0.2013, knock: 0.44813, knock_tune: 1.16971, knock_decay: 0.29654, attack: 0.94611,
              attack_tone: 0.63144, attack_decay: 0.00113, attack_delay: 0.00659, tick: 0.99834, tick_tone: 0.17876, tick_decay: 0.18917,
              snap: 0.12518, snap_tone: 1033.76036, snap_decay: 0.01005, bits: 16.0, rate: 35834.44349, weight: 5.31146, env1: 0.18925,
              env1_time: 0.00245, env1_curve: 12.20959, env2: 0.20056, env2_time: 0.13324, env2_curve: 59.62349, env3_time: 0.09245,
              env3_curve: -33.36582, room: 0.63964, room_size: 0.78042, room_decay: 0.30164, room_tone: 22.31504, shape_attack: 0.0,
              shape_sustain: 0.0, comp_threshold: -6.14112, comp_ratio: 2.41298, comp_attack: 0.00031, comp_release: 0.01888
            },
          },
          dnb_kick_punch: {
            about: 'A hard, short punch: 79 Hz under a snap, gone by 70 ms, with a thin, bright room',
            tags: %i[hard short], level: 0.72,
            kick: {
              tune: 79.375576, glide: 11.89202, glide_time: 0.03131, tail: 0.26511, swell: 0.00117, body_level: 0.73225, jump: 0.16652,
              decay: 0.51851, length: 0.06374, drive: 0.00599, bias: 0.33489, knock: 0.66066, knock_tune: 0.71519, knock_decay: 0.64929,
              attack: 0.01926, attack_tone: 0.10901, attack_decay: 0.00322, attack_delay: 0.0006, tick: 0.71901, tick_tone: 0.70354,
              tick_decay: 0.16669, snap: 0.70679, snap_tone: 1507.53586, snap_decay: 0.05, bits: 13.6706, rate: 17114.00998, weight: 4.67742,
              env1: 0.6159, env1_time: 0.00153, env1_curve: 14.07206, env2: 0.68428, env2_time: 0.45531, env2_curve: 54.85244, env3_time: 0.32818,
              env3_curve: 1.49944, room: 0.35, room_size: 0.71347, room_decay: 0.33947, room_tone: 350.0, shape_attack: 0.0, shape_sustain: 0.0,
              comp_threshold: -12.57496, comp_ratio: 3.20478, comp_attack: 0.03, comp_release: 0.09189
            },
          },
          dnb_kick_round: {
            about: 'Round and clean: a soft start and a slow fall to 67 Hz, hardly any noise, over by 150 ms',
            tags: %i[soft clean], level: 0.88,
            kick: {
              tune: 67.2918, glide: 16.76042, glide_time: 0.19134, tail: 0.11161, swell: 0.02019, body_level: 1.0, jump: 0.61971, decay: 0.5883,
              length: 0.3247, drive: 0.68142, bias: -0.07632, knock: 0.12475, knock_tune: 0.7, knock_decay: 0.02, attack: 0.08167,
              attack_tone: 0.94712, attack_decay: 0.0013, attack_delay: 0.00321, tick: 0.16304, tick_tone: 0.93041, tick_decay: 0.3093,
              snap: 0.01587, snap_tone: 1207.09891, snap_decay: 0.0053, bits: 16.0, rate: 36551.66785, weight: 3.65588, env1: 0.64974,
              env1_time: 0.03326, env1_curve: 25.72658, env2: 0.1285, env2_time: 0.04264, env2_curve: -52.28021, env3_time: 0.31862,
              env3_curve: 8.44144, room: 0.26277, room_size: 0.5719, room_decay: 0.2473, room_tone: 40.62801, shape_attack: 0.0,
              shape_sustain: 0.0, comp_threshold: -21.04246, comp_ratio: 1.90642, comp_attack: 0.00853, comp_release: 0.17166
            },
          },
        }.freeze

        # What a macro's description says on a preset, whose start isn't the
        # center's.
        PRESET_NOTE = 'as on the family\'s center; from this kick it may go elsewhere'

        # The beater's level at +attack+ 1: a band of noise is quieter than
        # the body's peak, and at 1 the click should reach it.
        BEATER_GAIN = 8.0

        # The voice's output level: the center plays as loud as the tr909's
        # kick (-16.7 LUFS, one accented hit), so a kit balances without
        # moving its other drums.  The compressor lets the first
        # milliseconds through, so an accented hit peaks at 1.3 (up to 1.9
        # at a macro's end); the master's gain leaves room for that.
        OUTPUT_GAIN = 1.875

        # The knock's modes ([ratio, level, decay]): a struck membrane's,
        # without its fundamental (the body).
        KNOCK_MODES = [[1.594, 0.7, 0.7], [2.136, 0.5, 0.55], [2.296, 0.45, 0.5], [2.653, 0.35, 0.45],
                       [2.918, 0.3, 0.4], [3.156, 0.25, 0.35], [3.501, 0.2, 0.3]].freeze

        module_function

        @designs = {}

        # The kit design +name+ (:dnb_kick, the center, or one of PRESETS): a
        # one-voice Drums::Machine, as the fitted 909 kick.  The macros come
        # first, so a track's knobs and a surface's first page start with
        # them.
        def dnb_kick(name = :dnb_kick)
          @designs[name] ||= begin
            preset = name == :dnb_kick ? { kick: {}, level: 1.0 } : PRESETS.fetch(name)
            knobs = MACROS.to_h { |k, spec|
              # (the numbers in a macro's description are the center's)
              about = name == :dnb_kick ? spec[:about] : "#{spec[:about][/\A[^:]+/]}, #{PRESET_NOTE}"
              [k, Param.new(name: k, default: 0.0, range: -1.0..1.0, description: about)]
            }
            RAW.each { |k, (range, center, about)|
              knobs[k] = Param.new(name: k, default: preset[:kick].fetch(k, center), range: range, curve: LOG.include?(k) ? :exp : :linear, unit: UNITS[k],
                                   description: about)
            }
            Drums.machine(name) do
              voice :kick, **knobs, level: preset[:level], gm: TR909::GM_MAP[:kick], as: [:bd, :bass_drum] do |h|
                DnbKick.layers(h, DnbKick.settings(h))
              end
            end
          end
        end

        # The designs of this family by name (Drums.designs).
        DESIGNS = [:dnb_kick, *PRESETS.keys].to_h { |name| [name, -> { DnbKick.dnb_kick(name) }] }.freeze

        # The raw settings a hit plays ({ name => number or node }): each
        # raw knob moved by the macros in its own scale and held to its
        # range.
        def settings(h)
          scores = MACROS.to_h { |m, spec| [m, score(h[m], spec)] }.reject { |_, s| s == 0 }
          RAW.to_h do |name, (range, _, _)|
            v = plain(name, h[name])
            moves = scores.filter_map { |m, s| (l = MACROS[m][:loadings][name]) && s * l }
            unless moves.empty?
              step = moves.reduce(:+)
              v = LOG.include?(name) ? v * Drums.exp2(step * Math.log2(range.end / range.begin)) : v + step * (range.end - range.begin)
            end
            [name, v.is_a?(Numeric) ? v.clamp(range.begin, range.end) : v.aclip(range.begin, range.end)]
          end
        end

        # Raw setting +name+'s value +v+ as a number or a node in the
        # setting's unit: a Pitch in Hz, a Length or Duration in seconds
        # (Durations and nodes in note lengths follow the tempo; samples
        # count at 48 kHz), an Interval in semitones, and a Decibels as its
        # dB for the settings in dB (a node gives them plain dB).
        def plain(name, v)
          case v
          when Interval then v.semitones.to_f
          when Pitch then Drums.hz(v)
          when Decibels then UNITS[name] == 'dB' ? v.db_value : v.to_f
          when Length::Seconds then v.fixed? ? v.to_seconds : v.node
          when Length::Samples then v.fixed? ? v.to_seconds : v.node * (1.0 / 48000)
          else
            v = Sequence::TempoNode.seconds_source(v) if UNITS[name] == 's'
            return v if v.is_a?(Numeric) || v.respond_to?(:aclip)
            raise ArgumentError, "The DnB kick's #{name} is #{UNITS[name] ? "in #{UNITS[name]}" : 'a plain amount'}: a number, or a value or a node in that unit (got #{v.inspect})"
          end
        end

        # A macro's score at position +pos+ (a number or node, held to
        # -1..1): 0 at the center, its +high+ at 1, its +low+ at -1.
        def score(pos, spec)
          return pos.clamp(-1, 1).then { |p| p >= 0 ? p * spec[:high] : -p * spec[:low] } if pos.is_a?(Numeric)
          pos.aclip(0, 1) * spec[:high] + (pos * -1).aclip(0, 1) * spec[:low]
        end

        # The voice's layers for settings +k+ (see .settings) on Hit +h+.
        def layers(h, k)
          fast = Drums.exp2(k[:glide] * (1 - k[:tail]) / 12.0) - 1
          slow = Drums.exp2(k[:glide] * k[:tail] / 12.0) - 1
          bend = h.sweep(fast, k[:glide_time]) * h.sweep(slow, k[:glide_time] * 4, curve: 30)
          tune = h.pitched(k[:tune])
          # (built in this order: each noise takes the kit's next seed)
          noises = [snap(h, k), tick(h, k), beater(h, k)]
          env = amp_env(h, k)
          drive = Drums.exp2(k[:drive] * 2)
          tone = (body(h, k, bend * tune, env) + knock(h, k, bend * (tune * k[:knock_tune])) * env) * drive + k[:bias]
          shaped = tone.softclip(0.25, 1.0).filter(:highpass1p, cutoff: 12) * (1.25 / (drive * 0.25 + 1))
          gate = (h.env(k[:length], curve: 0, velocity: false) * 8).aclip(0, 1)
          out = Drums.mix(shaped * gate, Drums.mix(noises.reverse) * env)
          out = compressed(roomed(h, reshaped(out, k), k), k)
          out = out.filter(:lowshelf, cutoff: 180, quality: 0.7, gain: db(k[:weight]))
          lofi(h, k, out * OUTPUT_GAIN)
        end

        # The linear gain of +decibels+ (a number or a node).
        def db(decibels)
          Drums.exp2(decibels / (20 * Math.log10(2)))
        end

        # The body: a sine ping at +freq+ (a node, Hz) under the amp
        # envelope (+env+).  A sine start and a cosine start mix by +jump+,
        # which makes it a live knob (a Resonator's phase: is read when
        # built).  Every hit swells in from nothing: the swell is back at 0
        # once the gate has closed.  A hit before that fades the last body
        # out over BODY_FADE as it swells in, from the level the envelope
        # had left it: the swell and the envelope fall as one, since the
        # envelope is back at its peak in one sample.  (So no envelope
        # takes the body down faster than that.)
        def body(h, k, freq, env)
          ring = h.t.ping(freq, decay: k[:decay]) * (1 - k[:jump]) + h.t.ping(freq, decay: k[:decay], phase: 0.25) * k[:jump]
          open = (h.env(k[:length], curve: 0, velocity: false) * 1000).aclip(0, 1)
          swell = h.env(30, attack: k[:swell], velocity: false).retrigger(:zero) * open * env
          ring * swell.clip_rate(1e9, -1 / BODY_FADE) * k[:body_level]
        end

        # The knock: the membrane's upper modes (KNOCK_MODES) over +freq+.
        def knock(h, k, freq)
          h.t.resonate(KNOCK_MODES, freq, decay: k[:knock_decay]) * (k[:knock] * 4)
        end

        # The noise tick: a band centered 400 Hz-9.6 kHz by +tick_tone+.
        def tick(h, k)
          h.noise(decay: k[:tick_decay], bandpass: Drums.exp2(k[:tick_tone] * Math.log2(24)) * 400, quality: 0.8) * k[:tick]
        end

        # The snap: a highpassed noise burst on the attack.
        def snap(h, k)
          h.noise(decay: k[:snap_decay], highpass: k[:snap_tone], quality: 0.7) * k[:snap]
        end

        # The beater click: noise through a 1-8 kHz bandpass (+attack_tone+)
        # under a +attack_decay+ envelope, +attack_delay+ after the hit,
        # built at level 1 and scaled, so its settings are live knobs even
        # while a level knob is at 0.  A level that is the number 0 builds
        # none.
        def beater(h, k)
          return 0 if k[:attack] == 0
          burst = h.noise(decay: k[:attack_decay], attack: 0.0001, bandpass: Drums.exp2(k[:attack_tone] * 3) * 1000, quality: 0.6)
          burst.delay(k[:attack_delay], max_delay: 0.01, smooth: false) * (k[:attack] * BEATER_GAIN)
        end

        # The amp envelope on every hit (velocity is the layers'): at its
        # peak from the hit's first sample (so a jump attack stays), then to
        # +env1+, to +env2+, and to silence, each segment along its dB curve
        # (Envelope's curves: + fast first, - slow first, 0 a line).
        def amp_env(h, k)
          points = [[1, 0, 0], [k[:env1], k[:env1_time], k[:env1_curve]], [k[:env2], k[:env2_time], k[:env2_curve]],
                    [0, k[:env3_time], k[:env3_curve]], [0, 0.001]]
          MB::Sound.env(points, release_at: points.length - 1, trigger: h.t, velocity: nil, sensitivity: 0, hold: false)
        end

        # A transient shaper on the combined layers: attacks and tails up or
        # down in dB (0 and 0 leave the sound alone).
        def reshaped(x, k)
          x.transients(attack: db(k[:shape_attack]), sustain: db(k[:shape_sustain]))
        end

        # +x+ plus its room: two networks (ROOM_SIZES) crossfaded by
        # +room_size+, highpassed at +room_tone+, their tails shortened to
        # +room_decay+ by a decay envelope on each wet gain (decays add as
        # rates: 1 / room_decay = 1 / network + 1 / envelope).  The gain
        # stays within 0..1 and opens as far for a soft hit as for a loud
        # one (the input has the velocity already): scaling the input up for
        # soft hits would store what still rings of a loud one far too loud
        # for the next.  +x+ alone when the room is the number 0.
        def roomed(h, x, k)
          return x if k[:room] == 0
          d = k[:room_decay]
          tail = h.env(d * ROOM_NETWORK_DECAY / (d * -1 + ROOM_NETWORK_DECAY), attack: ROOM_ATTACK, velocity: false) * k[:room]
          wets = [tail * (k[:room_size] * -1 + 1), tail * k[:room_size]]
          rooms = ROOM_SIZES.zip(wets).map { |size, wet| x.reverb(room_size: size, decay: ROOM_NETWORK_DECAY, damping: 0.6, wet: wet, dry: 0) }
          x + (rooms[0] + rooms[1]).filter(:highpass, cutoff: k[:room_tone], quality: 0.7)
        end

        # The sampler's lo-fi: +bits+ and +rate+.  The quantizer's steps
        # follow the hit's velocity, as a sample recorded at full level and
        # turned down does: a soft hit is as clean as a loud one, instead of
        # losing its tail under one fixed step.
        def lofi(h, k, x)
          x.aquantize(h.velocity * Drums.exp2(1 - k[:bits])).decimate(k[:rate], interpolation: :linear)
        end

        # The compressor after the room, without makeup gain.
        def compressed(x, k)
          x.compress(threshold: db(k[:comp_threshold]), ratio: k[:comp_ratio], attack: k[:comp_attack], release: k[:comp_release])
        end
      end

      # The DnB kick and its presets in the library (family :machine, beside
      # the fitted 909 kick).  Each builds through `kit(source) { borrow
      # :dnb_kick }`, so graphs record and save it as written.
      center = { tags: [], about: 'A drum-and-bass kick with macro knobs that keep it one: drop, sustain, bite, dust, lofi' }
      { dnb_kick: center }.merge(DnbKick::PRESETS).each do |name, preset|
        lend = proc { borrow name }
        lend.define_singleton_method(:graph_io_source) { "{ borrow #{name.inspect} }" } # (its text, with the name in it)
        Library.index.register(Library::Entry.new(
          name: name, kind: :kit, family: :machine, tags: %i[dnb drum_and_bass jungle kick] + preset[:tags], about: preset[:about],
          location: "lib/mb/sound/drums/dnb_kick.rb:#{DnbKick.method(:dnb_kick).source_location[1]}",
          settings: { voices: %i[kick] },
          # (the macros first, then the raw knobs, as :"kick/drop": a track's
          # knobs; Drums::KitSettings)
          params: -> { KitSettings.params(name) },
          builder: ->(source = nil, **kw) { MB::Sound.kit(source, name: name, **kw, &lend) }
        ))
      end
    end
  end
end
