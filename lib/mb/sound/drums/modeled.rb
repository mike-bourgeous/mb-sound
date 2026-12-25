require_relative 'modeled/tables'

module MB
  module Sound
    module Drums
      # Modeled acoustic drums: two snares, a pair of hats, and a crash built
      # from the modes, spectra, and envelopes of real ones (modeled/
      # tables.rb says whose; numbers only, no samples), with the fitted 909
      # kick tuned down to an acoustic one's depth and 909 voices for the
      # drums that aren't modeled yet.
      #
      #     play L.kit.modeled
      #     bg :beat, L.kit.modeled.(grid(16, kick: 'X.x.......X.....', snare: '....X..3.3..X..3', hat: 'x.3.x.3.x.33x.3.').loop)
      #     bg :beat, L.kit.modeled.(grid(16, snare: '....X.......X...', hat: 'xxxxxxxxxxxxxxxx').loop, closed_hat: { full: -1 })
      #     bg :beat, kit(grid(16, kick: 'X...X...X...X...', snare: '....X.......X...').loop) { borrow :modeled, :snare; tr909 :kick }
      #
      # Each drum is struck modes (a decaying sine for every way the metal or
      # the heads ring) under shaped noise split into octaves, each octave
      # with its own envelope: a snare's wires snap at 4 kHz and rattle on at
      # 2, a hat's body outlasts its chick.
      #
      # Voices (SETTINGS has what each setting does):
      # - snare: a deep rock snare, resynthesized from one recorded hit;
      # - steel_snare (GM's electric snare, note 40): a higher, shorter
      #   steel snare, a design with more to turn;
      #   Both snares' +wash+ turns everything but the heads and the stick
      #   up or down, and +vary+ goes from steady hits to a looser player's;
      # - closed_hat, half_open_hat, open_hat, pedal_hat: one pair of
      #   cymbals, whose +full+ goes from a thin, clicky hat (-1) through a
      #   soft chick with a body behind it (0) to more body (1), and further
      #   both ways: half as long (-2, a closed hat's a tick), noise that
      #   swells in (3);
      # - crash: a noisy strike, then a hundred modes in a wash of noise;
      # - kick (Fits.fit909_kick at KICK), and the tr909's rimshot, clap,
      #   toms, and ride.
      #
      # Every setting may be a live knob (a node).
      module Modeled
        # The rate the coloring filters are made at (kits are built at it; a
        # Convolver resamples them when the kit plays at another).
        RATE = 48_000.0

        # Taps of the noise's coloring filters (short enough to count as
        # filters and let a voice sleep: Convolver#brief?; the crash's
        # lower spectrum rings longer), and of the stick clicks'.
        COLOR_TAPS = 512
        CRASH_TAPS = 384
        CLICK_TAPS = 256

        # Added to a table's phase (a cosine's, in cycles) for a Resonator,
        # which starts as a sine, one sample after the hit.
        PING_PHASE = 0.2291

        # The wires' rattle: noise under RATTLE_HZ moving their level around
        # 1 (RATTLE_RMS is that noise's level, so the setting is the
        # movement's RMS).  Plain noise is smoother than snare wires, which
        # move 2.5-3.7 dB in half a millisecond; 0.3 matches them.
        RATTLE_HZ = 1000.0
        RATTLE_RMS = 0.1039
        RATTLE = 0.3

        # The noise under 1 kHz starts each hit the same (this seed's), so a
        # hit is as loud as its velocity says: a band 40 Hz wide holds one
        # level for 25 ms, most of a hit, and with new noise each time equal
        # hits came out 6 to 8 dB apart.  A share of its power is new at every
        # hit: BODY_FRESH's first at +vary+ 0 (within 2.4 to 3 dB), its second
        # at 1 (about twice that, a looser player).  The seeds
        # are ones whose hit has the average of many (level, octaves, and
        # fall), all over the tune's range, and that ride evenly over the
        # hit before in a roll.
        BODY_SEEDS = { snare: 314, steel_snare: 726 }.freeze
        BODY_SAMPLES = 3600
        BODY_FADE = 1600
        BODY_FRESH = [0.05, 0.25].freeze

        # A slower flutter on the steel snare's wires, and how much more than
        # the heads they answer a harder hit (velocity ** this).
        FLUTTER = 3.5
        FLUTTER_HZ = 120.0
        WIRE_VELOCITY = 0.8

        # What closing the hats does: the metal's decay, the noise's, the
        # level, and a brighter tilt (dB an octave).
        HAT_CLOSED = { metal: 0.8, noise: 0.24, level: 0.7, tilt: 1.0 }.freeze

        # The hats' body: seconds open and closed, dB under each octave's
        # first stage, and the seconds it swells in over.
        HAT_BODY = { open: 2.0, closed: 0.35, level: -4.0, attack: 0.004 }.freeze

        # The stroke that rings the hats' metal: 3 ms of noise, so the modes
        # start scattered as under a stick, not all at once (a click).
        HAT_STROKE = 0.003

        # The kick: the fitted 909 kick at the depth and length of an
        # acoustic kit's (within 5 dB of Black Pearl's under 60 Hz for its
        # first 150 ms).
        KICK = { tune: 43.0, decay: 0.3 }.freeze

        # What the hats' +full+ adds past 0, all by powers of two at 1: a
        # longer stroke, and a body that swells in later and falls slower.
        HAT_FULLER = { stroke: 1.0, attack: 1.5, body: 0.8 }.freeze

        # dB each end of +full+ turns the hats down, so the knob changes how
        # a hat sounds and not how loud it plays.
        HAT_TRIM = { thin: -2.5, full: -3.5 }.freeze

        # How far apart (Hz) the crash's doubled modes are: this times 1-3.
        CRASH_BEAT = 1.1

        # The crash's layers against each other.
        CRASH_LEVELS = { metal: 0.04833, shimmer: 2.2, wash: 0.54, blast: 1.0 }.freeze

        # Modes in one of the crash's resonators (a double and its bloom make
        # up to four of one, and a resonator holds 128).
        BANK = 30

        # dB of a doubling.
        DOUBLE = 20 * Math.log10(2)

        @filters = {}
        @bursts = {}
        @lock = Mutex.new

        module_function

        # Each voice's settings: name => [range, default, unit, description].
        # The hats share one table; HATS has what differs.
        SETTINGS = {
          snare: {
            tune: [90.0..350.0, POWER_HZ, 'Hz', 'Pitch of its main mode; the rest follow'],
            decay: [0.1..2.0, POWER_DECAY, 's', 'How long the heads ring'],
            wash: [0.0..2.0, 1.0, nil, 'Level of all its noise (the wires and the shell) against the heads'],
            wires: [0.0..2.0, 1.0, nil, 'Level of the noise over 1 kHz'],
            shell: [0.0..2.0, 1.0, nil, 'Level of the noise under 1 kHz, around the heads\' tones'],
            tick: [0.0..3.0, 1.0, nil, 'Level of the stick\'s click'],
            rattle: [0.0..0.8, RATTLE, nil, 'How grainy the wires are: 0 is smooth noise'],
            vary: [0.0..1.0, 0.0, nil, 'How much equal hits differ: steady (0), or a looser player (1)'],
          },
          steel_snare: {
            tune: [120.0..500.0, 231.8, 'Hz', 'Pitch of the top head; the rest follow'],
            wash: [0.0..2.0, 1.0, nil, 'Level of all its noise (the wires, their snap, and the shell) against the heads'],
            decay: [0.05..1.0, 0.2, 's', 'How long the top head rings'],
            wires: [0.0..2.0, 0.8, nil, 'Level of the wires rattling on'],
            snap: [0.0..2.0, 0.9, nil, 'Level of the wires\' first milliseconds'],
            buzz: [0.2..2.0, 1.1, 'x', 'How long the wires rattle on'],
            tone: [-6.0..6.0, 1.5, 'dB', 'Tilt of the wires, an octave: up is brighter'],
            shell: [0.0..2.0, 0.35, nil, 'Level of the noise under 1 kHz, around the heads\' tones'],
            tick: [0.0..3.0, 0.6, nil, 'Level of the stick\'s click'],
            bend: [0.0..3.0, 0.5, 'semitones', 'How sharp the heads start'],
            low_head: [0.0..2.0, 0.6, nil, 'Level of the lower, longer of the top head\'s two tones'],
            reso: [0.0..2.0, 1.0, nil, 'Level of the bottom head'],
            reso_tune: [-6.0..8.0, 0.0, 'semitones', 'Pitch of the bottom head against the top'],
            rattle: [0.0..0.8, RATTLE, nil, 'How grainy the wires are: 0 is smooth noise'],
            vary: [0.0..1.0, 0.0, nil, 'How much equal hits differ: steady (0), or a looser player (1)'],
          },
          hat: {
            full: [-2.0..3.0, 0.0, nil, 'Half as long (-2), thin (-1), a soft chick with a body (0), more body (1), a swell (3)'],
            tune: [-12.0..12.0, 0.0, 'semitones', 'Pitch of the metal, heard most in a thin hat (full under 0)'],
            decay: [0.2..4.0, 1.0, 'x', 'Length, as a multiple'],
            open: [0.0..1.0, 0.0, nil, 'How far the pedal is up'],
            wash: [0.0..2.0, 1.0, nil, 'Level of the noise against the metal'],
          },
          crash: {
            tune: [-12.0..12.0, 0.0, 'semitones', 'Pitch of the metal'],
            decay: [0.3..8.0, 2.4, 's', 'How long it rings'],
            blast: [0.0..2.0, 1.0, nil, 'Level of the strike\'s noise'],
            wash: [0.0..2.0, 1.0, nil, 'Level of the noise in and under the ringing metal'],
            bloom: [0.0..2.0, 0.6, nil, 'How slowly the wash swells in'],
            top: [1500.0..16_000.0, 6500.0, 'Hz', 'A lowpass over it all'],
          },
        }.freeze

        # The settings that move by ratio besides tunes and decays.
        BY_RATIO = %i[buzz top].freeze

        # Each hat: its settings' defaults, the levels of the chick (of the
        # one measured) and of the body, how much longer it rings at +full+
        # -1, where no body sustains it, and its GM notes and aliases.
        HATS = {
          closed_hat: { settings: { open: 0.0, wash: 0.8 }, chick: 0.4, body: 1.0, thin_decay: 1, gm: [42, 54, 69, 70], as: %i[hat hh ch] },
          half_open_hat: { settings: { open: 0.62 }, chick: 0.6, body: 1.0, thin_decay: 1, gm: [100, 101], as: [:hoh] },
          open_hat: { settings: { open: 1.0, wash: 0.8, decay: 1.5 }, chick: 0.6, body: 1.0, thin_decay: 2.2 / 1.5, gm: [46], as: [:oh] },
          pedal_hat: { settings: { open: 0.15, wash: 1.3, decay: 0.6 }, chick: 0.8, body: 0.6, thin_decay: 1, gm: [44], as: [:ph] },
        }.freeze

        # The hats' level in the kit: 4 dB over their first 0.5 (the
        # maintainer's pick on the Bench, 2026-12-24).
        HAT_LEVEL = 0.79

        # The GM notes the closed hat plays that are no hat (tambourine,
        # cabasa, maracas or shaker): they stay at 0.5.
        HAT_SHAKERS = [54, 69, 70].freeze

        # The steel snare's compressor in the kit, his pick on the same set
        # (2:1, over none and 4:1), and the makeup that gives a hard hit's
        # body its level back: the attack stands less far over it.
        STEEL_COMPRESS = { threshold: -18.db, ratio: 2, attack: 0.1.ms, release: 60.ms }.freeze
        STEEL_MAKEUP = 2.8.db

        # The kit design (a Drums::Machine).
        def modeled
          @modeled ||= Drums.machine(:modeled) do
            borrow :fit909_kick, kick: KICK
            voice(:snare, **Modeled.params(:snare), gm: 38, as: [:sd], level: 0.7) { |h| Modeled.power_snare(h, Modeled.settings(h, :snare)) }
            voice(:steel_snare, **Modeled.params(:steel_snare), gm: 40, level: 1.2) { |h|
              Modeled.steel_snare(h, Modeled.settings(h, :steel_snare)).compress(**STEEL_COMPRESS).at(STEEL_MAKEUP)
            }
            HATS.each do |name, hat|
              voice name, **Modeled.params(:hat, hat[:settings]), gm: hat[:gm], as: hat[:as], level: HAT_LEVEL do |h|
                Modeled.hat(h, Modeled.settings(h, :hat), **hat.slice(:chick, :body, :thin_decay))
              end
            end
            voice(:crash, **Modeled.params(:crash), gm: TR909::GM_MAP[:crash], as: %i[cr cy cymbal], level: 0.9) { |h| Modeled.crash(h, Modeled.settings(h, :crash)) }
            tr909 :rimshot, :clap, :low_tom, :mid_tom, :high_tom, :ride, ride: { level: 0.25 }
            choke :open_hat, :half_open_hat, by: %i[closed_hat pedal_hat]
            @machine.level_notes(:closed_hat, HAT_SHAKERS, 0.5 / HAT_LEVEL)
          end
        end

        # Table +name+ of SETTINGS as Params (what `voice` declares), with
        # +defaults+ in place of its own.
        def params(name, defaults = {})
          SETTINGS.fetch(name).to_h { |k, (range, default, unit, about)|
            [k, Param.new(name: k, default: defaults.fetch(k, default), range: range, unit: unit, curve: BY_RATIO.include?(k) ? :exp : :linear, description: about)]
          }
        end

        # What Hit +h+ plays table +name+'s settings at, each a number or a
        # node in the setting's unit (Drums.plain).  A number past its range
        # plays at the range's end, as does a node for the snares' tunes and
        # +vary+ and the hats' +full+ (far out, those get 20 dB too loud); track knobs
        # stay in range by themselves.
        def settings(h, name)
          SETTINGS.fetch(name).to_h { |k, (range, _, unit, _)|
            v = Drums.plain(h[k], unit, name: "#{name} #{k}".tr('_', ' '))
            v = v.clamp(range.begin, range.end) if v.is_a?(Numeric)
            v = v.aclip(range.begin, range.end) if !v.is_a?(Numeric) && (%i[full vary].include?(k) || k == :tune && unit == 'Hz')
            [k, v]
          }
        end

        # The designs by name (Drums.designs).
        DESIGNS = { modeled: -> { Modeled.modeled } }.freeze

        # The deep snare on Hit +h+ at settings +k+ (see .settings): the
        # recording's modes, its noise in octaves, and its stick.
        def power_snare(h, k)
          freq = h.pitched(k[:tune])
          time = k[:decay] / POWER_DECAY
          split, single = POWER_MODES.partition { |m| m[3] }
          longest = single.map { |m| m[2] }.max
          rest = h.t.resonate(single.map { |hz, amp, t| [hz / POWER_HZ, amp, t / longest] }, freq, decay: time * longest, normalize: false)
          pairs = split.map { |hz, amp, t, phase| h.t.ping(freq * (hz / POWER_HZ), decay: time * t, phase: phase + PING_PHASE) * amp }
          body = Drums.layer(Drums.scale(k[:wash], k[:shell])) { body_noise(h, POWER_BODY, freq / POWER_HZ, burst(:snare), vary: k[:vary]) }
          wires = Drums.layer(Drums.scale(k[:wash], k[:wires])) { octaves(shaped_noise(:POWER_COLOR), SNARE_WIRE_STAGES.map { |s| stages(h, *s) }) * rattle(k[:rattle]) }
          h.mix(rest, *pairs, body, wires, click(h, :POWER_CLICK) * (k[:tick] * POWER_CLICK_GAIN))
        end

        # The steel snare on Hit +h+, with its top head's modes from the rows
        # +heads+ (as STEEL_HEADS).
        def steel_snare(h, k, heads: STEEL_HEADS)
          freq = h.pitched(k[:tune])
          body = Drums.layer(Drums.scale(k[:wash], k[:shell])) { body_noise(h, STEEL_BODY, freq, burst(:steel_snare), vary: k[:vary], buzz: k[:buzz]) }
          wires = Drums.layer(k[:wash]) {
            envs = SNARE_WIRE_STAGES.each_with_index.map { |(fast, fast_time, slow, slow_time, attack), i|
              tilt = tilted(k[:tone], i - 1)
              h.env(fast_time) * (k[:snap] * tilt * db(fast)) + h.env(k[:buzz] * slow_time, attack: attack) * (k[:wires] * tilt * db(slow))
            }
            flutter = MB::Sound.noise.filter(:lowpass, cutoff: FLUTTER_HZ, quality: 0.5) * FLUTTER + 1
            octaves(shaped_noise(:STEEL_COLOR), envs) * rattle(k[:rattle]) * (flutter * h.velocity**WIRE_VELOCITY)
          }
          stick = click(h, :STEEL_CLICK) * (h.velocity**0.5 * (k[:tick] * STEEL_CLICK_GAIN))
          h.mix(steel_heads(h, k, freq, heads), body, wires, stick)
        end

        # The steel snare's heads at +freq+ (Hz): the top one's modes,
        # starting +bend+ sharp, and the bottom one's.
        def steel_heads(h, k, freq, heads)
          bend = h.sweep(Drums.exp2(k[:bend] / 12.0) - 1, 0.05)
          split, single = heads.partition { |m| m[3] }
          pairs = split.map { |ratio, amp, share, phase|
            Drums.layer(ratio < 1 ? k[:low_head] : 1) {
              h.t.ping(bend * (freq * ratio), decay: k[:decay] * share, phase: phase + PING_PHASE) * amp
            }
          }
          rest = h.t.resonate(single, bend * freq, decay: k[:decay], normalize: false)
          longest = STEEL_RESO.map(&:last).max
          reso = Drums.layer(k[:reso]) {
            h.t.resonate(STEEL_RESO.map { |ratio, amp, t| [ratio, amp, t / longest] }, freq * Drums.exp2(k[:reso_tune] / 12.0), decay: longest, normalize: false)
          }
          h.mix(*pairs, rest, reso)
        end

        # A hat on Hit +h+.  From -1 up, its +full+ moves four things
        # together: the stroke from one impulse and a tick of noise to a soft
        # burst, the first stage (the chick, +chick+ of its measured level at
        # 0) down, and the +body+ behind it up from nothing, later and longer
        # past 0.  Under -1, with no body left to take away, it halves the
        # hat's length.  +thin_decay+ is how much longer the voice rings at
        # -1, where no body sustains it.
        def hat(h, k, chick:, body:, thin_decay:)
          full = k[:full]
          thin = unit(full * -1)
          more = above0(full)
          short = above0(full * -1 - 1)
          time = k[:decay] * h.velocity**0.5 # (soft hits are shorter)
          time *= Drums.exp2(thin * Math.log2(thin_decay)) if thin_decay != 1
          time *= Drums.exp2(short * -1) if short != 0
          shut = ->(amount) { Drums.exp2((1 - k[:open]) * Math.log2(amount)) }

          wash = Drums.layer(k[:wash]) { hat_wash(h, k, chick: chick, body: body, time: time, shut: shut) }
          burst = MB::Sound.noise * h.env(Drums.exp2(more * HAT_FULLER[:stroke]) * HAT_STROKE) *
                  (Drums.exp2(more * (HAT_FULLER[:stroke] * -0.5)) * (1 - thin) * 0.1)
          low = HAT_MODES.map(&:first).min
          longest = HAT_MODES.map(&:last).max
          metal = h.mix(Drums.scale(h.t, thin), burst).resonate(
            HAT_MODES.map { |hz, amp, t| [hz / low, amp, t / longest] }, h.pitched(Drums.exp2(k[:tune] / 12.0) * low),
            decay: time * longest * shut.(HAT_CLOSED[:metal]), normalize: false, beat: 0
          )
          tick = Drums.layer(thin * 0.12) { h.noise(decay: 0.006, highpass: 4000) }
          trim = Drums.exp2((thin * thin * HAT_TRIM[:thin] + more * HAT_TRIM[:full]) / DOUBLE)
          h.mix(metal, wash, tick) * (shut.(HAT_CLOSED[:level]) * trim)
        end

        # The hats' noise: each octave's measured stages at the chick's
        # level, and the body.  +time+ scales every length, and +shut+ gives
        # a number's share at the pedal's position (all of it closed).
        def hat_wash(h, k, chick:, body:, time:, shut:)
          tilt = (1 - k[:open]) * HAT_CLOSED[:tilt] - (1 - h.velocity) * 3.0
          noise_time = time * shut.(HAT_CLOSED[:noise])
          rest = above0(k[:full] + 1)
          chick_level = Drums.exp2(rest * Math.log2(chick))
          more = above0(k[:full])
          swell = h.env(time * shut.(HAT_BODY[:closed] / HAT_BODY[:open]) * (Drums.exp2(more * HAT_FULLER[:body]) * HAT_BODY[:open]),
                        attack: Drums.exp2(more * HAT_FULLER[:attack]) * HAT_BODY[:attack])
          sustain = swell * (rest * (body * db(HAT_BODY[:level])))
          envs = HAT_STAGES.each_with_index.map { |(fast, fast_time, slow, slow_time), i|
            env = (h.env(noise_time * fast_time, attack: 0.002) * chick_level + sustain) * (tilted(tilt, i - 2) * db(fast))
            slow ? env + h.env(noise_time * slow_time, attack: 0.002) * db(slow) : env
          }
          octaves(shaped_noise(:HAT_COLOR, above: 100.0), envs, HAT_CROSSOVERS)
        end

        # The crash on Hit +h+: a noisy blast at the strike, then the
        # +metal+'s modes (rows as CRASH_METAL's), narrow bands of noise
        # between them, and a wash of it under them.
        def crash(h, k, metal: CRASH_METAL)
          low = h.pitched(Drums.exp2(k[:tune] / 12.0) * CRASH_HZ)
          ring = Drums.layer(metal.empty? ? 0 : CRASH_LEVELS[:metal]) {
            burst = MB::Sound.noise * h.env(0.005, attack: 0.0005) * 0.25
            h.mix(*metal.each_slice(BANK).map { |rows|
              burst.resonate(rows.map { |hz, *row| [hz / CRASH_HZ, *row] }, low, decay: k[:decay], beat: CRASH_BEAT, normalize: false)
            })
          }
          shimmer = Drums.layer(k[:wash] * CRASH_LEVELS[:shimmer]) {
            hiss = MB::Sound.noise
            h.mix(*CRASH_SHIMMER.map { |share, rise, freqs, amps|
              hiss.filter_bank(freqs.map { |hz| low * (hz / CRASH_HZ) }, width: 20.cents, gain: amps) *
                h.env(k[:decay] * share, attack: Drums.scale(k[:bloom], rise) + 0.002, curve: 50)
            })
          }
          wash = Drums.layer(k[:wash] * CRASH_LEVELS[:wash]) {
            envs = CRASH_WASH.map { |level, rise, share| h.env(k[:decay] * share, attack: k[:bloom] * rise + 0.003) * level }
            octaves(shaped_noise(:CRASH_COLOR, above: 100.0, taps: CRASH_TAPS), envs, HAT_CROSSOVERS)
          }
          blast = Drums.layer(k[:blast] * CRASH_LEVELS[:blast]) {
            h.noise(decay: 0.25, attack: 0.001, highpass: 1200, lowpass: 14_000) + h.noise(decay: 0.03, attack: 0.0005, highpass: 4000) * 0.6
          }
          h.mix(ring, shimmer, wash, blast)
           .filter(:lowpass, cutoff: k[:top], quality: 0.6)
        end

        # A snare's noise under 1 kHz: each octave of +table+ as noise
        # through narrow bands at the heads' own modes (times +scale+, a
        # number or node), under its two stages, the slow one's length times
        # +buzz+.  The fast one, the hit, is +burst+'s noise with a little
        # new, more by +vary+ (BODY_FRESH); the slow one is new noise.
        def body_noise(h, table, scale, burst, vary: 0, buzz: 1)
          share = vary * (BODY_FRESH[1] - BODY_FRESH[0]) + BODY_FRESH[0]
          same = burst.play(trigger: h.t, number: 60, interpolation: :none, mips: false) * (1 - share)**0.5
          h.mix(*table.zip(SNARE_BODY_STAGES).map { |(freqs, amps, level), (fast, fast_time, slow, slow_time, attack)|
            fresh = MB::Sound.noise
            hit, rest = [same + fresh * share**0.5, fresh].map { |noise|
              noise.filter_bank(freqs.map { |f| scale * f }, width: 40.hz, gain: amps)
            }
            hit * (h.env(fast_time) * db(fast + level)) + rest * (h.env(buzz * slow_time, attack: attack) * db(slow + level))
          })
        end

        # The noise voice +name+'s hits start with (a one-sample
        # instrument).  Made once per process.
        def burst(name)
          @lock.synchronize {
            @bursts[name] ||= begin
              dice = Random.new(BODY_SEEDS.fetch(name))
              noise = Numo::SFloat.cast(Array.new(BODY_SAMPLES) { dice.rand * 2 - 1 })
              # (over before the next sixteenth at 180 BPM, which would
              # start on a band still full of this one, at another level)
              noise[-BODY_FADE..] *= Numo::NMath.cos((Numo::SFloat.new(BODY_FADE).seq + 1) * (Math::PI / 2 / BODY_FADE))
              MB::Sound::Sample.new([noise], sample_rate: RATE, name: "#{name} noise").to_instrument(keytrack: 0)
            end
          }
        end

        # Two decays from one hit: +fast+ dB over +fast_time+ seconds, and
        # +slow+ dB over +slow_time+, swelling in over +attack+.
        def stages(h, fast, fast_time, slow, slow_time, attack)
          h.env(fast_time) * db(fast) + h.env(slow_time, attack: attack) * db(slow)
        end

        # +noise+ split at +crossovers+, each octave times its envelope.
        def octaves(noise, envs, crossovers = CROSSOVERS)
          noise.bands(*crossovers) { |*bands| bands.zip(envs).map { |b, e| b * e } }
        end

        # The gain of a +slope+ (dB an octave) +octaves+ from its middle.
        def tilted(slope, octaves)
          octaves == 0 ? 1 : Drums.exp2(slope * (octaves / DOUBLE))
        end

        # The movement of a snare's wires around 1, by +depth+.
        def rattle(depth)
          grain = MB::Sound.noise.filter(:lowpass, cutoff: RATTLE_HZ, quality: 0.5)
          (grain * (depth / RATTLE_RMS) + 1).aclip(0, nil)
        end

        # White noise through table +name+'s spectrum, from +above+ Hz up.
        def shaped_noise(name, above: 1000.0, taps: COLOR_TAPS)
          MB::Sound.noise.convolve(filter(name, taps, above), wet: 1, dry: 0, normalize: false)
        end

        # The hit through table +name+'s spectrum: a stick's click.
        def click(h, name)
          h.t.convolve(filter(name, CLICK_TAPS), wet: 1, dry: 0, normalize: false)
        end

        # Table +name+ (dB at COLOR_POINTS) as a minimum-phase filter of
        # +taps+, faded out over its last fifth; with +above+, falling away
        # under that frequency as a crossover's high side does.  Made once
        # per process.
        def filter(name, taps, above = nil)
          @lock.synchronize { @filters[[name, taps, above]] ||= make_filter(const_get(name), taps, above) }
        end

        def make_filter(table, taps, above)
          size = 1024
          gains = Array.new(size / 2 + 1) { |k|
            next 0.0 if k == 0
            f = k * RATE / size
            at = (Math.log2(f / COLOR_POINTS[0]) * 12).clamp(0, table.length - 1)
            i = [at.floor, table.length - 2].min
            gain = db(table[i] + (table[i + 1] - table[i]) * (at - i))
            gain *= 1 - 1 / (1 + (f / above)**4) if above
            k.even? ? gain : -gain # (centers the linear-phase filter)
          }
          fir = BandLimit.minimum_phase(Numo::Pocketfft.irfft(Numo::DComplex.cast(gains)))[0...taps].dup
          fade = taps / 5
          fir[(taps - fade)..] *= (Numo::NMath.cos((Numo::DFloat.new(fade).seq + 1) * (Math::PI / fade)) + 1) * 0.5
          fir.freeze
        end

        # The linear gain of +decibels+ (a number).
        def db(decibels)
          10.0**(decibels / 20.0)
        end

        # +x+ (a number or node) held to 0..1.
        def unit(x)
          x.is_a?(Numeric) ? x.clamp(0, 1) : x.aclip(0, 1)
        end

        # +x+ (a number or node), or 0 where it is under 0.
        def above0(x)
          x.is_a?(Numeric) ? [x, 0].max : x.aclip(0, nil)
        end
      end

      # The modeled kit in the library (family :machine).  It builds through
      # `kit(source) { borrow :modeled }`, so graphs record and save it as
      # written.
      Library.index.register(Library::Entry.new(
        name: :modeled, kind: :kit, family: :machine, tags: %i[realistic snare hats crash breakbeat jungle],
        about: 'Acoustic snares, hats, and a crash modeled from real ones (CC0, measured only), with a deep fitted 909 kick and 909 toms, clap, rim, and ride',
        location: "lib/mb/sound/drums/modeled.rb:#{Modeled.method(:modeled).source_location[1]}",
        params: -> { KitSettings.params(:modeled) },
        builder: ->(source = nil, **kw) { MB::Sound.kit(source, name: :modeled, **kw) { borrow :modeled } }
      ))
    end
  end
end
