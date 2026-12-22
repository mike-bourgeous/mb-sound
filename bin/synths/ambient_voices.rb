#!/usr/bin/env -S RUBY_THREAD_TIMESLICE=10 MB_SOUND_YJIT=1 ruby
# Ambient voices: slow instruments for quiet music (library-pack-1,
# 2026-12-21), each also a library preset (bin/save_presets.rb saves it with
# its knobs as params, its tags, and its description).  On a track every
# knob is a track knob (:"bowl/bow").  The mod wheel and aftertouch both
# lean on the sound: each voice's description says what they do.
#
# Patches (-p):
#   rimmed_bowl    a singing bowl rubbed around its rim, waking slowly
#   felt_piano     an old upright through felt, on worn tape
#   overtone_drone a drone whose overtones you play, like a mouth harp
#   tidal_pad      plain tones beating at one rate from bottom to top
#   pump_organ     a small reed organ with tired bellows
#   bamboo_flute   a bamboo flute, from a clear pipe to more breath than tone (mono)
#   tongue_drum    tuned steel tongues under soft mallets, or wooden ones
#   rain_chord     rain falling on the chord you hold
#   wind_harp      a harp the wind plays, its harmonics coming and going
#   bowl_cloud     long grains from inside a struck bowl's ring
#
# They are dry, so several can share one room: a bus with the
# :spin reverb suits all of them (snippets below).
#
# Usage:
#     bin/synths/ambient_voices.rb -p rimmed_bowl                  # live MIDI
#     bin/synths/ambient_voices.rb -p wind_harp --wind 0.8 song.mid harp.flac
#
# Snippets (bin/sound.rb):
#     bpm 60
#     bus(:room) { |s| s.reverb(:spin, dry: 0, wet: 1) }
#     track :bowl, seq(D3.n1, A2.n1, R.n1).loop, :rimmed_bowl, send: { room: -18.db }
#     track :rain, seq([D3, A3, E4]).len(2.n1).loop, :rain_chord, send: { room: -16.db }
#     bg :bowl; bg :rain
#     turn :"bowl/bow", 0 => 0.1, 4.bars => 0.9            # press harder as it circles

require 'bundler/setup'
require 'mb-sound'
require_relative 'ambient' # (ambient_tape, ambient_drift; guarded by main_script?)

module MB::Sound
  # How far +v+'s player leans on the sound, 0..1: the mod wheel plus
  # aftertouch (of either kind), so a keyboard with only one of them has it.
  def self.ambient_lean(v)
    (v.mod + v.aftertouch).aclip(0, 1)
  end

  # Seconds to -60 dB for a ringing thing: +decay+ at C4, +per_octave+
  # times as long an octave up (long low notes, short high ones), and
  # +damp+ seconds once the key is up (nil: it rings on).
  def self.ambient_ring(v, decay, per_octave: 0.7, damp: nil)
    keyed = decay * per_octave ** ((v.number - 60) / 12.0)
    damp ? keyed * v.gate + damp * (1 - v.gate) : keyed
  end

  # An envelope that lets a ringing voice ring and says when it is over: 1
  # while the key is down, then falling over +ring+ seconds, late (so what is
  # left of the ringing falls by itself first).
  def self.ambient_last(v, ring)
    v.env(0, 0, 1, ring, gm: false, curve: [12, 60, -30]).no_velocity
  end

  # The strike of voice +v+'s note (its trigger, the velocity its height)
  # through a lowpass at +cutoff+ Hz: a soft mallet.  It never ends by
  # itself (Ringdown), so resonators of different lengths sharing the note
  # keep in step after a clip's last note; .ambient_last ends the voice.
  def self.ambient_mallet(v, cutoff)
    v.trigger.ringdown.filter(:lowpass, cutoff: cutoff, quality: 0.6)
  end

  # Partials of a felted piano string: [ratio, amplitude, decay share, beat
  # multiple] for ModalResonator.  Stiffness stretches them (n sqrt(1 + B
  # n^2)) and the hammer strikes an eighth along (no 8th partial).  The
  # voice rings two such strings a hair apart, so partial n beats n times
  # as fast as the fundamental, as a tuner hears it.
  FELT_PIANO_MODES = (1..14).map { |n|
    [(n * Math.sqrt(1 + 0.0004 * n * n)).round(5), (Math.sin(n * Math::PI / 8).abs / n**0.6 + 0.004).round(4), (1.0 / (1 + 0.22 * (n - 1))).round(3)]
  }.freeze

  # A tongue drum's partials (steel tongues are tuned to the octave and the
  # twelfth), and a hollow wooden tongue's (a clamped bar, short).
  TONGUE_STEEL_MODES = [[1.0, 1.0, 1.0], [2.0, 0.5, 0.6], [3.0, 0.4, 0.42], [5.42, 0.3, 0.2], [8.2, 0.25, 0.12]].freeze
  TONGUE_WOOD_MODES = [[1.0, 1.0, 1.0], [2.71, 0.3, 0.5], [6.27, 0.14, 0.25]].freeze

  # A wind harp's string: harmonics 1..16, all ringing about alike (the wind
  # chooses among them).
  WIND_HARP_MODES = (1..16).map { |n| [n * Math.sqrt(1 + 0.00006 * n * n), 1.0, (1.0 / n**0.25).round(3), 0.5 * n**0.5] }.freeze

  AMBIENT_VOICES = {
    rimmed_bowl: {
      about: 'A singing bowl rubbed around its rim: the note wakes slowly under the stick, sings louder and wider as it ' \
             'circles, and rings on by itself when the key lets go; each turn of the stick swells four times, moving ' \
             'across the stereo field.  Harder notes tap the rim and wake it sooner; the mod wheel and aftertouch press harder ' \
             '(brighter, then chattering)',
      tags: %i[pad bowed metal ringing slow],
      voices: 4,
      knobs: {
        bow: [0.45, 0.0..1.0, 'How hard the stick presses: 0 a pure hum, 1 bright, with the stick chattering on the rim'],
        speed: [0.3, 0.02..2.0, 'Turns of the stick per second (each turn swells four times)'],
        attack: [1.8, 0.05..12.0, 'Seconds the bowl takes to sing'],
        decay: [14.0, 0.5..40.0, 'Seconds the bowl rings to -60 dB after the stick lifts'],
        strike: [0.2, 0.0..1.0, 'A tap on the rim as the note starts (velocity is its force)'],
        beat: [0.7, 0.0..6.0, 'Beats per second between the bowl\'s two halves (never quite one note)'],
      },
      level: 0.627,
      build: ->(v, k) {
        rub = v.env(k[:attack] * (1.75 - v.velocity), 0, 1, k[:decay], gm: false, curve: [-14, 60, 60]).no_velocity * (0.55 + 0.45 * v.velocity)
        hand = v.env(0.25, 0, 1, 0.6, gm: false).no_velocity
        press = (k[:bow] + ambient_lean(v) * 0.6).aclip(0, 1.2)
        # The stick drags the pitch down a hair; it rises as the stick lifts
        f = v.freq * (1 - 0.0025 * press * hand)
        drive = rub * (0.45 + 0.55 * press)
        pair = f.tone.sine * 0.68 + (f + k[:beat]).tone.sine * 0.32
        # Harmonics of the stick's grip and slip, growing with the swing (the
        # square's offset grows with it too, and the highpass takes it out)
        swing = pair * drive
        sung = (swing.chebyshev(h1: 1, h3: 0.16, h5: 0.05) + swing * swing * 0.45).filter(:highpass, cutoff: 25, quality: 0.7)
        # The pattern of four nodes follows the stick around; it stops where the stick lifts
        turn = (k[:speed] * 4 * hand).tone.sine.lfo
        other = (k[:speed] * 4 * hand).tone.sine.lfo.with_phase(0.25)
        depth = 0.25 * hand
        rough = noise.filter(:bandpass, cutoff: f * 3, quality: 0.5) * hand * rub * press * 0.008
        chatter = dust(90, range: 0.2..1.0) * hand * rub * (press - 0.45).aclip(0, 1) ** 2 * 0.5
        tap = ambient_mallet(v, 1800) * k[:strike] * 1.4
        rubbed = rough + chatter + tap
        metal = ->(half) { rubbed.resonate(:bowl, half, decay: k[:decay], beat: 0) }
        near = metal.(f)
        far = metal.(f + k[:beat])
        stereo(sung * (1 - depth + depth * turn) + near + far * 0.4, sung * (1 - depth + depth * other) + far + near * 0.4) * 2 ** ((press - 0.45).aclip(0, 1) * -1.3) * ambient_last(v, k[:decay]) # (pressing hard is brighter more than louder)
      },
    },

    felt_piano: {
      about: 'An old upright played softly through felt, close up, on worn tape: every string a pair that beats a little, ' \
             'the action knocking under the notes.  Harder notes open the felt; the mod wheel lifts the dampers so notes ring on',
      tags: %i[keys piano felt tape soft warm],
      voices: 8,
      knobs: {
        felt: [0.7, 0.0..1.0, 'Thickness of the felt: 0 bare hammers, 1 a blanket'],
        decay: [14.0, 0.5..30.0, 'Seconds a held C4 rings (low notes longer, high ones shorter)'],
        beat: [0.3, 0.0..3.0, 'How far each pair of strings is out of tune, in beats per second'],
        action: [0.4, 0.0..1.0, 'The knock of the keys and hammers'],
        wear: [0.4, 0.0..1.0, 'Tape wear: wow, hiss, and a darker top'],
      },
      level: 0.125,
      tape: true,
      build: ->(v, k) {
        soft = v.velocity
        cut = (v.freq * 1.5 + 300) * 2 ** ((1 - k[:felt]) * 4 + soft * 2 - 2.6)
        damp = 0.22 + ambient_lean(v) * 6
        hammer = ambient_mallet(v, cut.aclip(80, 16000))
        string = ->(freq) { hammer.resonate(FELT_PIANO_MODES, freq, decay: ambient_ring(v, k[:decay], damp: damp), beat: 0, normalize: false) }
        one = string.(v.freq)
        two = string.(v.freq + k[:beat]) * 0.45
        strings = stereo(one + two * 0.5, one * 0.8 + two)
        knock = noise(:brown).filter(:bandpass, cutoff: 190, quality: 0.8) * v.env(0.002, 0.07, 0, 0.05, gm: false) * k[:action] * 150
        (strings * 3 + knock.pan(0)) * ambient_last(v, damp * 1.2)
      },
    },

    overtone_drone: {
      about: 'A drone you play like a mouth harp: two old oscillators beating on the note, and one of its overtones ringing ' \
             'out above them like a whistle in the chest.  The overtone knob picks it, wander lets it find its own tune, and ' \
             'the mod wheel and aftertouch climb the series; velocity is how loud it sings',
      tags: %i[pad drone harmonics slow evolving],
      voices: 4,
      knobs: {
        overtone: [6.0, 1.0..16.0, 'Which overtone sings (whole numbers; 4 two octaves up, 5 a third, 6 a fifth, 7 a flat seventh)'],
        focus: [0.6, 0.0..1.0, 'How far the overtone stands out of the drone'],
        wander: [0.35, 0.0..1.0, 'How far the overtone strays by itself, a step every few seconds'],
        cutoff: [500.0, 80.0..6000.0, 'Lowpass on the drone under it in Hz, at C3'],
        attack: [1.8, 0.01..10.0, 'Attack in seconds'],
        release: [3.5, 0.05..15.0, 'Release in seconds'],
      },
      level: 0.393,
      build: ->(v, k) {
        f = v.freq
        old = (f + ambient_drift(0.07, -0.2, 0.2)).tone.saw + (f + 0.43 + ambient_drift(0.05, -0.2, 0.2)).tone.saw
        stray = drift(0.35, range: -1..1, smooth: :step, jitter: 0.5) * k[:wander] * 4
        which = (k[:overtone] + stray + ambient_lean(v) * 8).aclip(1, 18).aquantize(1).smooth(0.14, keep_up: false)
        bed = old.lp4((k[:cutoff] * 2 ** ((v.number - 48) / 24.0)).aclip(40, 12000), resonance: 0.08) * 0.5
        whistle = old.filter(:bandpass, cutoff: (f * which).aclip(30, 12000), quality: 45) * which ** 0.6 * k[:focus] * 1.6 * (0.4 + 0.6 * v.velocity)
        amp = v.env(k[:attack], 0, 1, k[:release], gm: false, curve: :gentle).no_velocity
        stereo(bed + whistle * 0.8, bed + whistle.delay(0.011) * 0.8) * amp * (0.5 + 0.5 * v.velocity)
      },
    },

    tidal_pad: {
      about: 'A pad of plain tones that beat instead of chorusing: every note is the same few beats a second wide from bottom ' \
             'to top, as a tuner would set it, and its root, middle, and air rise and fall on tides of their own that never ' \
             'line up.  Velocity and the mod wheel or aftertouch bring up the air',
      tags: %i[pad slow evolving soft warm],
      voices: 6,
      knobs: {
        beat: [0.8, 0.0..6.0, 'Beats per second between left and right (the same at every pitch)'],
        tide: [1.0, 0.0..8.0, 'Speed of the tides (1: twenty to thirty seconds each)'],
        air: [0.4, 0.0..1.0, 'Level of the high partials'],
        attack: [1.6, 0.01..12.0, 'Attack in seconds'],
        release: [4.0, 0.05..20.0, 'Release in seconds'],
      },
      level: 0.344,
      build: ->(v, k) {
        f = v.freq
        b = k[:beat]
        swell = ->(period, range) { v.lfo(k[:tide] / period, shape: :sine, sync: :random).at(range) }
        root = swell.(29.9, 0.65..1.0)
        middle = swell.(23.5, 0.15..1.0)
        top = swell.(19.7, 0.0..1.0)
        air = (k[:air] * (0.15 + 1.1 * v.velocity ** 1.5) + ambient_lean(v) * 0.8) * 0.5
        side = ->(s) {
          low = (f + b * 0.5 * s).tone.triangle * root
          mid = ((f * 2 - b * 0.5 * s).tone.sine * 0.3 + (f * 3 + b * 0.35 * s).tone.sine * 0.22) * middle
          high = ((f * 4 + b * 0.8 * s).tone.sine * 0.8 + (f * 6 - b * 0.6 * s).tone.sine * 0.6) * top * air
          low * 0.32 + mid + high
        }
        ninth = (f * 9).tone.sine * 0.35 * top * air
        # (the middle string in both ears: the pad keeps its body in mono)
        middle_string = f.tone.triangle * root * 0.7
        stereo(side.(1) + middle_string + ninth, side.(-1) + middle_string + ninth) * v.env(k[:attack], 0, 1, k[:release], gm: false, curve: :gentle)
      },
    },

    pump_organ: {
      about: 'A small reed organ with tired bellows: two ranks of reeds a slow beat apart and one an octave up, the pitch ' \
             'and the light sagging whenever the wind does.  Harder notes speak sooner and brighter; the mod wheel and aftertouch ' \
             'open the swell box',
      tags: %i[keys organ reed warm],
      voices: 8,
      knobs: {
        beat: [1.3, 0.0..8.0, 'Beats per second between the two ranks of reeds'],
        octave: [0.25, 0.0..1.0, 'Level of the reeds an octave up'],
        bellows: [0.4, 0.0..1.0, 'How unsteady the wind is'],
        cutoff: [1100.0, 200.0..8000.0, 'Brightness: the case\'s lowpass in Hz'],
        attack: [0.09, 0.005..4.0, 'Seconds a reed takes to speak'],
        release: [0.35, 0.02..6.0, 'Release in seconds'],
      },
      level: 0.318,
      build: ->(v, k) {
        speak = v.env(k[:attack] * (1.6 - v.velocity), 0, 1, k[:release], gm: false).no_velocity
        wind = speak * (1 - k[:bellows] * (0.23.hz.lfo.sine.at(0..0.22) + drift(1.7, range: 0..0.16)))
        f = v.freq * (0.992 + 0.008 * wind)
        one = f.tone.square.pwm(0.24)
        two = (f + k[:beat]).tone.square.pwm(0.3)
        four = (f * 2 + 0.4).tone.square.pwm(0.2) * k[:octave] * 0.6
        reeds = stereo(one * 0.6 + two * 0.35 + four, one * 0.35 + two * 0.6 + four)
        light = k[:cutoff] * (0.35 + 0.65 * wind) * 2 ** ((v.number - 60) / 30.0 + ambient_lean(v) * 1.8 + v.velocity * 1.2 - 0.9)
        boxed = reeds.filter(:lowpass, cutoff: light.aclip(60, 14000), quality: 0.7).filter(:highpass, cutoff: 70, quality: 0.6)
        leak = noise(:pink).filter(:bandpass, cutoff: 1400, quality: 0.7) * speak * k[:bellows] * 0.012
        (boxed * wind + leak.pan(0)) * (0.65 + 0.35 * v.velocity)
      },
    },

    bamboo_flute: {
      about: 'A bamboo flute from clear to windy on one knob: a round, nearly pure pipe at one end, more breath than tone at the ' \
             'other, with a slow shake.  The note is found softly from below, settles, and shakes if you hold it; connected notes slide.  Harder notes ' \
             'speak brighter and airier; the mod wheel and aftertouch deepen the shake',
      tags: %i[lead flute breath wood],
      voices: 1,
      knobs: {
        blend: [0.6, 0.0..1.0, 'From a clear pipe (0) to a windy one (1), at one loudness'],
        breath: [0.5, 0.0..1.0, 'Air in the sound'],
        cutoff: [6000.0, 400.0..16000.0, 'Brightness of the breath: a lowpass on the air in Hz'],
        scoop: [0.8, 0.0..4.0, 'Semitones below the note it starts from'],
        vibrato: [0.2, 0.0..1.0, 'Depth of the shake in semitones, once a note has been held'],
        attack: [0.09, 0.005..2.0, 'Attack in seconds'],
        release: [0.35, 0.02..4.0, 'Release in seconds'],
        glide: [0.09, 0.0..1.0, 'Slide between connected notes in seconds'],
      },
      level: 0.97,
      build: ->(v, k) {
        shake = (k[:vibrato] + ambient_lean(v) * 0.7) * v.env(1.1, 0, 1, 0.2, gm: false, curve: :swell).no_velocity
        find = v.env(0, 0.13, 0, 0.05, gm: false).no_velocity.legato
        pitch = v.hz.glide(k[:glide], legato: true).transpose(find * k[:scoop] * -1).vibrato(4.6 - k[:blend] * 0.3, depth: shake)
        f = pitch.freq
        blow = v.env(k[:attack], 0.5, 0.8, k[:release], gm: false).no_velocity.legato
        hard = 0.35 + 0.65 * v.velocity
        windy = k[:blend]
        flutter = 1 - drift(11, range: 0..0.3) * k[:breath] * windy
        # (free: a connected note that restarted the phase clicked)
        swing = pitch.sine.free * blow * hard
        # The clear pipe adds a little octave and twelfth, more when blown
        # hard; the windy one the odd harmonics of an end-blown edge.  Their
        # fundamentals are the same wave, so the blend never doubles it.
        over = v.velocity * 0.5
        clear = swing + (pitch.transpose(12).sine.free * (over * 0.35 + 0.1) + pitch.transpose(19).sine.free * (over * 0.25 + 0.06)) * blow * hard
        edge = (swing.chebyshev(h1: 1, h3: 0.34, h5: 0.1) + swing * swing * 0.25).filter(:highpass, cutoff: 40, quality: 0.7)
        tube = (clear * 0.56 * (1 - windy) + edge * windy) * flutter # (the edge is quieter: evened out)
        rush = v.env(0.02, 0.3, 0.28, k[:release], gm: false).no_velocity
        wind = noise.filter(:lowpass, cutoff: k[:cutoff] * 2 ** (windy - 1), quality: 0.6)
        air = wind.bandpass_series(f, count: 7, quality: [30, 26, 22, 18, 14, 11, 9], gain: [0.8, 0.7, 1.0, 0.6, 0.7, 0.4, 0.4], normalize: true) * 1.6
        mouth = wind.filter(:bandpass, cutoff: (f * 2.5).aclip(200, 7000), quality: 0.8) * 0.10 * windy
        tube * 0.7 + (air + mouth) * rush * k[:breath] * (windy * 0.6 + 0.4) * hard ** 1.6 * 1.2
      },
    },

    tongue_drum: {
      about: 'A drum of tuned tongues played with soft mallets: from round steel that hums on (its octave and twelfth in tune, ' \
             'each a slow shimmer) to a short, dry wooden one.  Harder strokes are brighter; the mod wheel and aftertouch set ' \
             'the hum pulsing',
      tags: %i[keys mallet pluck metal wood soft],
      voices: 8,
      knobs: {
        mallet: [0.35, 0.0..1.0, 'Hardness of the mallet: 0 wool, 1 a stick'],
        wood: [0.15, 0.0..1.0, 'From steel (0) to a hollow wooden tongue (1)'],
        decay: [5.0, 0.2..20.0, 'Seconds a C4 steel tongue rings (low ones longer)'],
        beat: [0.5, 0.0..5.0, 'Shimmer: beats per second in each tongue'],
      },
      level: 0.089,
      build: ->(v, k) {
        cut = (v.freq + 150) * 2 ** (k[:mallet] * 3 + v.velocity * 2.5 - 1)
        hit = ambient_mallet(v, cut.aclip(80, 16000))
        half = ->(freq) { hit.resonate(TONGUE_STEEL_MODES, freq, decay: ambient_ring(v, k[:decay], per_octave: 0.6), beat: 0, normalize: false) * 0.6 }
        one = half.(v.freq)
        two = half.(v.freq + k[:beat]) * 0.45
        steel = stereo(one + two * 0.5, one * 0.8 + two)
        wood = hit.resonate(TONGUE_WOOD_MODES, v.freq, decay: ambient_ring(v, 0.55), normalize: false)
        body = hit.ping(105, decay: 0.12) * 0.35
        pulse = 1 - ambient_lean(v) * 4.4.hz.lfo.sine.at(0..0.75)
        (steel * (1 - k[:wood]) * pulse + (wood * k[:wood] * 1.4 + body).pan(0)) * ambient_last(v, k[:decay]) * 4
      },
    },

    rain_chord: {
      about: 'Rain that falls on whatever chord you hold: each key is a small roof, drops landing on its note, its octave, and ' \
             'its twelfth by chance, some left, some right; let go and the last ones ring out.  Velocity is the size of the ' \
             'drops; the mod wheel and aftertouch bring the downpour',
      tags: %i[pad pluck drops weather generative],
      voices: 6,
      knobs: {
        rate: [2.2, 0.1..30.0, 'Drops per second on each held key'],
        height: [0.5, 0.0..1.0, 'How many land high: 0 all on the note, 1 mostly above it'],
        tone: [0.45, 0.0..1.0, 'Hardness of the drops: 0 moss, 1 tin'],
        decay: [1.6, 0.05..12.0, 'Seconds each drop rings'],
        attack: [0.4, 0.005..10.0, 'Seconds the rain takes to arrive'],
        release: [1.2, 0.01..12.0, 'Seconds it takes to pass'],
      },
      level: 0.615,
      build: ->(v, k) {
        fall = v.env(k[:attack], 0, 1, k[:release], gm: false).no_velocity
        storm = 1 + ambient_lean(v) * 7
        rate = k[:rate] * storm * (fall * 0.7 + 0.3)
        cut = 500 * 2 ** (k[:tone] * 4 + v.velocity - 0.5)
        roof = ->(ratio, share, where, ring) {
          drops = dust(rate * share, range: 0.12..1.0) * fall
          drops.filter(:lowpass, cutoff: cut, quality: 0.6).resonate([[1.0, 1.0, 1.0], [3.93, 0.3, 0.35], [9.2, 0.1, 0.18]], v.freq * ratio, decay: k[:decay] * ring, normalize: false).pan(where)
        }
        first = ambient_mallet(v, cut).resonate(:marimba, v.freq, decay: k[:decay], normalize: false).pan(0) * 0.6
        h = k[:height]
        (first + (roof.(1, 1 - h * 0.6, -0.25, 1.0) + roof.(2, 0.15 + h * 0.5, 0.45, 0.8) + roof.(3, h * 0.45, -0.6, 0.65) + roof.(4, h * 0.3, 0.7, 0.55)) * (0.4 + 0.6 * v.velocity) * (k[:rate] * storm / 2.2) ** -0.25) * (k[:decay] / 1.6) ** -0.3 * ambient_last(v, k[:release] + k[:decay])
      },
    },

    wind_harp: {
      about: 'A harp the wind plays: one string per key, no fingers, its harmonics waking and fading as the gusts rise and drop. ' \
             'Velocity and the mod wheel or aftertouch are the strength of the wind: calm stays on the low harmonics, a gale ' \
             'whistles up high',
      tags: %i[pad strings weather airy evolving],
      voices: 6,
      knobs: {
        wind: [0.3, 0.0..1.0, 'Strength of the wind: 0 a breath on the lowest harmonics, 1 a gale on the high ones'],
        gusts: [0.5, 0.0..1.0, 'How much the wind comes and goes'],
        decay: [2.5, 0.1..15.0, 'Seconds the string rings: short is airy, long is glassy'],
        attack: [1.2, 0.01..10.0, 'Attack in seconds'],
        release: [2.5, 0.05..15.0, 'Release in seconds'],
      },
      level: 0.32,
      build: ->(v, k) {
        gust = drift(0.3, range: -1..1, jitter: 0.4) + drift(1.3, range: -0.35..0.35)
        w = (k[:wind] * (0.5 + 0.6 * v.velocity) + ambient_lean(v) * 0.6 + gust * k[:gusts] * 0.45).aclip(0.02, 1.2)
        string = noise.resonate(WIND_HARP_MODES, v.freq, decay: k[:decay], beat: 0.4, normalize: false, spread: 0.7) * (k[:decay] ** -0.5 * 0.012)
        chosen = string.filter(:bandpass, cutoff: (v.freq * (1 + w * 7)).aclip(40, 14000), quality: 1.4)
        # (the string's own note under whichever harmonics the wind picks)
        root = string.filter(:lowpass, cutoff: v.freq * 1.2, quality: 0.8) * 0.8
        # (a gale lets more of the string through already)
        (chosen + root) * (0.55 + w * 0.3) * v.env(k[:attack], 0, 1, k[:release], gm: false, curve: :gentle).no_velocity
      },
    },

    bowl_cloud: {
      about: 'A struck bowl held still: long grains from inside its ring, hanging over each other and tuned to the key, some ' \
             'of them an octave up.  The mod wheel and aftertouch move through the bowl, from its afterglow back toward ' \
             'the strike; harder notes are louder and brighter',
      tags: %i[pad granular grains cloud metal slow],
      voices: 5,
      knobs: {
        position: [0.6, 0.0..0.9, 'Where in the bowl\'s ring the grains come from: 0 the strike, 0.9 the last of it'],
        size: [0.45, 0.02..2.0, 'Grain length in seconds'],
        density: [18.0, 1.0..40.0, 'Grains per second'],
        above: [0.25, 0.0..1.0, 'Share of the grains an octave up'],
        attack: [1.4, 0.005..10.0, 'Attack in seconds'],
        release: [3.5, 0.02..15.0, 'Release in seconds'],
      },
      level: 0.066,
      # (bounced once per build, so the voices share one Sample; a saved
      # document keeps it as a FLAC asset in its bundle)
      prepare: -> {
        { source: bounce(4.seconds, root: A3, name: 'bowl_source') {
          impulse(4).filter(:lowpass, cutoff: 2500, quality: 0.6).resonate(:bowl, 220, decay: 40, beat: 1.1, normalize: false) * 4
        } }
      },
      build: ->(v, k) {
        where = (k[:position] - ambient_lean(v) * 0.55).aclip(0.02, 0.9)
        # (each grain flips a coin as it starts: up an octave or not)
        up = ((k[:above] - drift(200, range: 0..1, smooth: :step)) * 1e6).aclip(0, 12)
        cloud = v.grains(k[:source], density: k[:density], size: k[:size], position: where, spread: 0.08, pitch: up, pitch_spread: 0.05, pan_spread: 0.8)
        light = (v.freq * 2 ** (1 + v.velocity * 3)).aclip(100, 14000)
        cloud.filter(:lowpass, cutoff: light, quality: 0.6) * v.env(k[:attack], 0, 1, k[:release], gm: false, curve: :gentle)
      },
    },
  }.freeze

  # Ambient voice +patch+ (an AMBIENT_VOICES name) playing +midi+ (Notes, a
  # Clip, a MIDI file, or a Stream), its knobs from +knobs+ (numbers become
  # Constants named after the knob, so a saved document has them as params;
  # nodes such as a console knob are used as they are).  +voices+ overrides
  # its polyphony.
  def self.ambient_voice(midi, patch = :rimmed_bowl, voices: nil, **knobs)
    s = AMBIENT_VOICES.fetch(patch) { raise ArgumentError, "Unknown ambient voice #{patch.inspect} (#{AMBIENT_VOICES.keys.join(', ')})" }
    extra = knobs.keys - s[:knobs].keys
    raise ArgumentError, "Ambient voice #{patch} has no knob #{extra.map(&:inspect).join(', ')} (#{s[:knobs].keys.join(', ')})" unless extra.empty?

    k = s[:knobs].to_h { |name, (default, _range, _description)|
      value = knobs[name].nil? ? default : knobs[name]
      [name, value.is_a?(Numeric) ? value.to_f.constant.named(name.to_s) : value]
    }
    k = k.merge(s[:prepare].call) if s[:prepare]
    out = synth(midi, voices: voices || s[:voices]) { |v| s[:build].call(v, k) * s[:level] }
    s[:tape] ? ambient_tape(out.stereo, wear: k[:wear]) : out
  end

  # The description of +patch+ (the preset's).
  def self.ambient_voices_description(patch)
    "#{AMBIENT_VOICES.fetch(patch)[:about]}."
  end

  # Where the voices came from, for the documents' metadata (`meta: {
  # origin: }`; library listings and help leave it out).
  def self.ambient_voices_origin(_patch = nil)
    'From bin/synths/ambient_voices.rb, library-pack-1, 2026-12-21.'
  end

  if main_script?(__FILE__)
    knob_names = AMBIENT_VOICES.values.flat_map { |s| s[:knobs].keys }.uniq
    synth_script(
      description: ->(p) { ambient_voices_description(p.patch) },
      origin: method(:ambient_voices_origin),
      patch: [:rimmed_bowl, Symbol, '-p', 'Patch to play', AMBIENT_VOICES.keys],
      voices: [nil, Integer, 'Voices (default: the patch\'s)', 1..16],
      **knob_names.to_h { |n|
        users = AMBIENT_VOICES.select { |_, s| s[:knobs].key?(n) }
        lo = users.values.map { |s| s[:knobs][n][1].begin }.min
        hi = users.values.map { |s| s[:knobs][n][1].end }.max
        [n, [nil, Float, "#{users.values.first[:knobs][n][2]} (#{users.map { |name, s| "#{name} #{s[:knobs][n][0]}" }.join(', ')})", lo..hi]]
      },
    ) { |midi, p|
      s = AMBIENT_VOICES.fetch(p.patch)
      bad = knob_names.reject { |n| p[n].nil? || s[:knobs].key?(n) }
      raise ScriptRunner::InputError, "#{p.patch} has no #{bad.map { |n| "--#{n.to_s.tr('_', '-')}" }.join(', ')} (its knobs: #{s[:knobs].keys.join(', ')})" unless bad.empty?
      ambient_voice(midi, p.patch, voices: p.voices, **s[:knobs].keys.to_h { |n| [n, p[n]] })
    }
  end
end
