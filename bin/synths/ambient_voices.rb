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
#   overtone_dance a drone whose overtones dance away from home and back
#   tidal_pad      plain tones beating at one rate from bottom to top
#   pump_organ     a small reed organ with tired bellows
#   bamboo_flute   a bamboo flute, from a clear pipe to a windy one (mono)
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

  # +node+ (0..1) choosing among +values+ (numbers, in order), a step for
  # each, as a node.
  def self.ambient_choose(node, values)
    last = values.length - 1
    slot = (node * values.length - 0.5).aclip(0, last).aquantize(1)
    steps = values.each_cons(2).each_with_index.map { |(a, b), i| (slot - i).aclip(0, 1) * (b - a) }
    steps.reduce(:+) + values.first
  end

  # The overtone of a drone that a key +octaves+ (a node) above it means: the
  # one nearest in pitch class among 1, 9, 5, 11, 3, 13, 7, and 15, in the
  # octave nearest the key where the drone has it (the 9th is three octaves
  # up at the lowest).
  def self.ambient_overtone(octaves)
    up = octaves.aclip(0, 5)
    whole = (up + 0.0001).floor
    part = up - whole
    kinds = [[1, 0], [9, 3], [5, 2], [11, 3], [3, 1], [13, 3], [7, 2], [15, 3], [2, -1]] # [overtone, the octave it is in]
    places = kinds.map { |n, o| [Math.log2(n) - (n == 2 ? 0 : o), o] }
    steps = places.each_cons(2).map { |(a, _), (b, _)| ((part - (a + b) / 2) * 10_000).aclip(0, 1) }
    choose = ->(values) { steps.zip(values.each_cons(2)).map { |s, (a, b)| s * (b - a) }.reduce(:+) + values.first }
    place = choose.(places.map(&:first))
    lowest = choose.(places.map { |_, o| [o, 0].max })
    2 ** (place + whole + (lowest - whole).aclip(0, 5))
  end

  # A drone's overtones from settled to restless: octaves, fifths, and
  # thirds over the drone, then the seventh and ninth, then the ones between
  # the keys.
  DRONE_TENSION = [4, 6, 8, 5, 10, 12, 9, 7, 15, 14, 11, 13, 17].freeze

  # Notes over a held one that sit in most chords and scales, as ratios: its
  # fourth, fifth, and ninth in two octaves.
  TIDAL_TONES = [2.0, 2.25, 8 / 3.0, 3.0, 4.0, 4.5, 16 / 3.0, 6.0].freeze

  # A piano's strings in five parts of the keyboard (library-pack-2; the
  # maintainer on the first felt_piano: "pretty synthy and has the wrong
  # timbre and attack shape on the higher notes"), for .ambient_piano:
  # [lowest key, highest, middle, inharmonicity, partials, partials that
  # ring on, how steeply the partials fall].  A mode bank's ratios are fixed,
  # and a real string's stiffness, partials, and ring all change up the
  # keyboard, so each part has its own banks and a note strikes one.  The
  # numbers are rounded from measurements of recorded grands (stiffness
  # about 2.6 times as much an octave) and set here by comparing pictures.
  PIANO_ZONES = [
    [0, 43, 36, 0.8e-4, 46, 16, 0.1], [44, 56, 50, 1.2e-4, 30, 12, 0.25], [57, 68, 62, 3.6e-4, 22, 9, 0.5],
    [69, 80, 75, 1.1e-3, 13, 4, 0.9], [81, 127, 88, 2.6e-3, 8, 1, 2.1],
  ].freeze

  # Each zone's two banks of modes [ratio, amplitude, decay share]: the
  # quick first sound and the slow one after it.  The hammer strikes about an
  # eighth along the string (a tenth up high), so partials near a multiple
  # of 8 are missing; every partial is a few dB off the curve (seeded), as
  # no two are alike on a real string, and up or down first, so they don't
  # all start in one spike.
  PIANO_STRINGS = PIANO_ZONES.each_with_index.map { |(_lo, _hi, middle, stiff, count, ringing, fall), zone|
    dice = Random.new(41 + zone)
    f0 = 440 * 2**((middle - 69) / 12.0)
    point = zone < 3 ? 0.122 : 0.095
    low = [0.26, 0.3, 0.42, 0.45, 0.56][zone]
    loud = [1, 1, 1.4, 1.9, 2.4][zone] # (fewer partials: about as loud as the zone below)
    [[count, 3.0, 0.08], [ringing, 4.0, 0.12]].map { |partials, spread, shortest|
      (1..partials).map { |n|
        [(n * Math.sqrt((1 + stiff * n * n) / (1 + stiff))).round(5),
         # (the fundamentals set by hand and both up: by chance they were
         # stronger in one part than the next, or canceled, so a melody jumped)
         ((Math.sin(n * Math::PI * point).abs + 0.03) * 10**(dice.rand(-spread..spread) / 20.0) / n**fall * loud * (dice.rand < 0.5 ? -1 : 1)).then { |a| n == 1 ? low : a }.round(4),
         [(1 + (n - 1) * f0 / 4000.0)**-1.2, shortest].max.round(3)]
      }.freeze
    }.freeze
  }.freeze

  # A soundboard's modes for the left and right ears, [Hz, amplitude, seconds
  # to -60 dB]: sixty from 58 Hz to 4.2 kHz, unevenly spaced, short, falling
  # off above 400 Hz.
  PIANO_BOARD = begin
    dice = Random.new(7)
    modes = Array.new(60) { |i|
      f = 58 * (4200 / 58.0)**(i / 59.0) * (1 + dice.rand(-0.03..0.03))
      [f, 10**(dice.rand(-4.0..4.0) / 20) / (1 + (90 / f)**4) / (1 + f / 420.0)**0.8 * (i.odd? ? -1 : 1), 0.26 * (100 / f)**0.25, dice.rand(-0.8..0.8)]
    }
    [-1, 1].map { |ear| modes.map { |f, a, t, side| [f.round(2), (a * (1 + ear * side)).round(4), t.round(3)] }.freeze }.freeze
  end

  # The strings that ring along when the dampers are up: C2 to B6.
  PIANO_OPEN_STRINGS = (36..95).map { |n| [(440 * 2**((n - 69) / 12.0)).round(3), (0.5 + (n * 0.618) % 1).round(3), (2 ** ((60 - n) / 30.0)).round(3)] }.freeze

  # A piano's voice for +v+, three channels: left, right, and what drives
  # the soundboard (.ambient_piano_board).  +hammer+ (Hz) is the felt: the
  # force's bandwidth at C4 and medium velocity, wider up the keyboard and
  # for harder notes, as the hammer is on the string for about 4 ms in the
  # bass and under 1 ms at the top, less when it is played hard.  +decay+
  # seconds the after-sound rings at C4; the first sound is quicker, much
  # quicker up high.  +beat+ Hz between the two sounds' strings; +action+
  # the knock and the dampers' landing; +body+ the soundboard.
  def self.ambient_piano(v, hammer:, decay:, beat:, action:, body:)
    key = v.keytrack
    high = key.aclip(0, 5)
    up = v.gate
    lifted = (ambient_lean(v) * 6 + 0.16) * 2 ** (key * -0.5)
    cut = (hammer * 2 ** (key * 0.62 + v.velocity * 2.2 - 1.5)).aclip(60, 15000)
    force = v.trigger.ringdown.filter(:lowpass, cutoff: cut, quality: 0.55).filter(:lowpass, cutoff: cut * 1.7, quality: 0.6)
    first = decay / (high * 3.7 + 1.4) * up + lifted * (1 - up)
    after = decay / (high * 0.4 + 1) * up + lifted * (1 - up)
    number = v.number
    pairs = PIANO_ZONES.zip(PIANO_STRINGS).map { |(low, top, *), (quick, slow)|
      here = force * ((number - low + 0.5) * 1000).aclip(0, 1) * (1 - ((number - top - 0.5) * 1000).aclip(0, 1))
      [here.resonate(quick, v.freq, decay: first, beat: 0, normalize: false), here.resonate(slow, v.freq + beat, decay: after, beat: 0, normalize: false)]
    }
    one = pairs.map(&:first).reduce(:+)
    two = pairs.map(&:last).reduce(:+) * (2 ** (key.aclip(-2, 4) * -0.2 - (key - 2).aclip(0, 3) * 1.2) * 0.32)
    knock = noise.filter(:bandpass, cutoff: (key * 300 + 900).aclip(300, 2500), quality: 0.35) * v.env(0.0005, 0.03, 0, 0.02, gm: false) * 0.1
    last = ambient_last(v, lifted * 1.3)
    side = (key * 0.13).aclip(-0.3, 0.3)
    hit = action * 2 ** (high * 0.75)
    even = 2 ** ((key + 0.4).aclip(0, 3) * 0.37) * last
    channels(
      (one + two * 0.6 + knock * hit) * (1 - side) * even,
      (one * 0.8 + two + knock * hit) * (side + 1) * even,
      ((one + two) * body * 0.0007 + force * hit * 0.045) * even
    )
  end

  # The strings of .ambient_piano and the soundboard they share: +piano+'s
  # third channel rings PIANO_BOARD's modes and, as far as +open+ (0..1, the
  # dampers up), every string that isn't being played.
  def self.ambient_piano_board(piano, open:)
    strings = piano.matrix([[1, 0, 0], [0, 1, 0]])
    bridge = piano.matrix([[0, 0, 1]])
    along = (bridge * open).resonate(PIANO_OPEN_STRINGS, 1.0, decay: 5.0, beat: 0, normalize: false) * 0.12
    strings + stereo(*PIANO_BOARD.map { |modes| bridge.resonate(modes, 1.0, decay: 1.0, beat: 0, normalize: false) + along })
  end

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
      about: 'An old upright played softly through felt, close up, on worn tape: the hammers\' soft knock, strings that ring quick and ' \
             'then slow, longer in the bass and short up high, and a wooden soundboard around them.  Harder notes open ' \
             'the felt; the mod wheel lifts the dampers so notes ring on and the other strings ring along, as the pedal does',
      tags: %i[keys piano felt tape soft warm],
      voices: 8,
      retrigger: :string,
      knobs: {
        felt: [0.6, 0.0..1.0, 'Thickness of the felt: 0 bare hammers, 1 a blanket'],
        decay: [9.0, 0.5..30.0, 'Seconds a held C4 rings (high notes shorter)'],
        beat: [0.35, 0.0..3.0, 'How far each note\'s strings are out of tune, in beats per second'],
        action: [0.8, 0.0..2.0, 'The knock of the keys and hammers'],
        body: [1.0, 0.0..3.0, 'The soundboard: how much wood is around the strings'],
        wear: [0.3, 0.0..1.0, 'Tape wear: wow, hiss, and a darker top'],
      },
      level: 0.485,
      tape: true,
      build: ->(v, k) { ambient_piano(v, hammer: 2 ** (k[:felt] * -3) * 1700, decay: k[:decay], beat: k[:beat], action: k[:action], body: k[:body]) * 2 ** (k[:felt] * 0.8 - 0.48) }, # (a thick felt is quieter: half made up)
      out: ->(sig, _k, notes) { ambient_piano_board(sig, open: (notes.cc(1) + notes.cc(64)).aclip(0, 1)) },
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

    overtone_dance: {
      about: 'A drone whose overtones dance: up to five of them whistle over the same two old oscillators, each stepping in its own time, ' \
             'resting on octaves, fifths, and thirds, then straying to sevenths, ninths, and notes between the keys and coming ' \
             'home.  The tension knob is how far they stray at the top of each arc, and the mod wheel and aftertouch push them ' \
             'there; velocity is how loud they sing.  Or play them: hold a low key and the ones above it sing its overtones',
      tags: %i[pad drone harmonics evolving generative],
      voices: 6,
      lowest: true, # (a node of the lowest key held, and that key's voice is never stolen)
      knobs: {
        tension: [0.6, 0.0..1.0, 'How far from consonant the overtones stray before they come home: 0 never'],
        arc: [16.0, 2.0..90.0, 'Seconds from home, away, and back', { curve: :exp, unit: 's' }],
        dancers: [2.0, 1.0..5.0, 'How many overtones dance (between whole numbers the next one fades in)'],
        pace: [1.4, 0.1..12.0, 'Steps per second, all the dancers together', { curve: :exp }],
        focus: [0.6, 0.0..1.0, 'How far the overtones stand out of the drone'],
        cutoff: [400.0, 80.0..6000.0, 'Lowpass on the drone under them in Hz, at C3', { curve: :exp, unit: 'Hz' }],
        release: [3.5, 0.05..15.0, 'Release in seconds', { curve: :exp, unit: 's' }],
        play: [0.0, 0.0..1.0, 'A switch: 0 the overtones dance by themselves, 1 your keys pick them: the lowest one held is the drone, each one struck above it sings the drone\'s overtone nearest its note'],
      },
      level: 0.4253,
      build: ->(v, k) {
        # Played, a key above the lowest one held sings over the same drone.
        # A voice settles which it is as it's struck and stays so: asked all
        # the time, the last keys of a chord let go turned into drones.
        play = k[:play].aquantize(1)
        struck = v.number.sample_hold(v.trigger)
        drone = k[:lowest].sample_hold(v.trigger)
        sings = (((struck - drone - 0.5) * 1000).aclip(0, 1) * play.sample_hold(v.trigger)).smooth(0.015)
        f = ((drone + v.number - struck).freq - v.freq) * sings + v.freq
        asked = ambient_overtone((struck - drone) / 12.0)
        old = (f + ambient_drift(0.07, -0.2, 0.2)).tone.saw + (f + 0.43 + ambient_drift(0.05, -0.2, 0.2)).tone.saw
        bed = old.lp4((k[:cutoff] * 2 ** ((v.number - 48) / 24.0)).aclip(40, 12000), resonance: 0.08) * 0.5
        # (away in two thirds of the arc, home in the last: a slow lean, then a release)
        away = v.lfo(k[:arc] ** -1, shape: :triangle, skew: 0.67, phase: 0.665, unipolar: true)
        stray = (k[:tension] * away + ambient_lean(v) * 0.8).aclip(0, 1)
        reach = stray * (1 - 4.0 / DRONE_TENSION.length) + 4.0 / DRONE_TENSION.length
        singers = 5.times.map { |i|
          here = (k[:dancers] - i).aclip(0, 1) * (1 - play.smooth(0.05))
          here += sings * k[:dancers] ** 0.4 if i.zero? # (choir evens the dancers' number out)
          pick = drift(k[:pace] / k[:dancers], range: 0..1, smooth: :step, jitter: 0.6)
          # (the more restless, the more a pick leans to the far end of what it may reach)
          which = ambient_choose((pick.aabs ** (1 - stray * 0.5)) * reach, DRONE_TENSION)
          which = (asked - which) * sings + which if i.zero?
          which = which.smooth(0.09, keep_up: false)
          old.filter(:bandpass, cutoff: (f * which).aclip(30, 12000), quality: 45) * which ** 0.6 * here
        }
        choir = k[:focus] * 1.4 * (0.4 + 0.6 * v.velocity) * k[:dancers] ** -0.4
        left = singers[0] + singers[2] + singers[4] * 0.7 + singers[1] * 0.35 + singers[3] * 0.35
        right = singers[1] + singers[3] + singers[4] * 0.7 + singers[0] * 0.35 + singers[2] * 0.35
        amp = v.env(play * -1.65 + 1.8, 0, 1, k[:release], gm: false, curve: :gentle).no_velocity
        bed *= 1 - sings # (one drone, the lowest key's)
        middle = singers[0] * sings * 0.65 # (a played one in both ears)
        stereo(bed + left * choir, bed + (right + middle) * choir) * amp * (0.5 + 0.5 * v.velocity)
      },
    },

    tidal_pad: {
      about: 'A pad of plain tones that beat instead of chorusing: every note is the same few beats a second wide from bottom ' \
             'to top, as a tuner would set it, and its root, middle, and air rise and fall on tides of their own that never ' \
             'line up.  Velocity and the mod wheel or aftertouch bring up the air; the evolve knob lets other notes drift through each one',
      tags: %i[pad slow evolving soft warm],
      voices: 6,
      knobs: {
        beat: [0.8, 0.0..6.0, 'Beats per second between left and right (the same at every pitch)'],
        tide: [1.0, 0.0..8.0, 'Speed of the tides (1: twenty to thirty seconds each)'],
        air: [0.4, 0.0..1.0, 'Level of the high partials'],
        evolve: [0.0, 0.0..1.0, 'How much other notes come and go inside each held one: its fourth, fifth, and ninth, every ten to twenty seconds (the tide brings them: none at tide 0)'],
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
        # Two soft voices, each choosing a new note while it is silent
        wander = [[13.7, 0.0], [9.1, 0.5]].map { |period, start|
          breath = v.lfo(k[:tide] / period, shape: :sine, phase: (start + 0.75) % 1).at(0..1)
          turn = v.lfo(k[:tide] / period, shape: :sine, phase: start) # (rises through 0 where the breath is 0)
          tone = ambient_choose(noise.abs.sample_hold(turn + v.trigger * 8), TIDAL_TONES) # (the strike chooses the first)
          (f * tone).tone.triangle * breath ** 2 * k[:evolve] * 0.55
        }
        still = 1 - k[:evolve] * 0.6
        side = ->(s) {
          low = (f + b * 0.5 * s).tone.triangle * root
          mid = still * ((f * 2 - b * 0.5 * s).tone.sine * 0.3 + (f * 3 + b * 0.35 * s).tone.sine * 0.22) * middle
          high = ((f * 4 + b * 0.8 * s).tone.sine * 0.8 + (f * 6 - b * 0.6 * s).tone.sine * 0.6) * top * air
          low * 0.32 + mid + high
        }
        ninth = (f * 9).tone.sine * 0.35 * top * air
        # (the middle string in both ears: the pad keeps its body in mono)
        middle_string = f.tone.triangle * root * 0.7
        stereo(side.(1) + middle_string + ninth + wander[0] + wander[1] * 0.4, side.(-1) + middle_string + ninth + wander[0] * 0.4 + wander[1]) * v.env(k[:attack], 0, 1, k[:release], gm: false, curve: :gentle)
      },
    },

    pump_organ: {
      about: 'A small reed organ with tired bellows: two ranks of reeds a slow beat apart and one an octave up, the pitch ' \
             'and the light sagging whenever the wind does.  Harder notes speak sooner and brighter; the mod wheel and aftertouch ' \
             'open the swell box',
      tags: %i[keys organ reed warm],
      voices: 8,
      knobs: {
        beat: [0.7, 0.0..8.0, 'Beats per second between the two ranks of reeds, at the note itself (its overtones beat faster)'],
        octave: [0.25, 0.0..1.0, 'Level of the reeds an octave up'],
        bellows: [0.4, 0.0..1.0, 'How unsteady the wind is'],
        cutoff: [1100.0, 200.0..8000.0, 'Brightness: the case\'s lowpass in Hz'],
        attack: [0.09, 0.005..4.0, 'Seconds a reed takes to speak'],
        release: [0.35, 0.02..6.0, 'Release in seconds'],
      },
      level: 0.297,
      build: ->(v, k) {
        speak = v.env(k[:attack] * (1.6 - v.velocity), 0, 1, k[:release], gm: false).no_velocity
        wind = speak * (1 - k[:bellows] * (0.23.hz.lfo.sine.at(0..0.22) + drift(1.7, range: 0..0.16)))
        f = v.freq * (0.992 + 0.008 * wind)
        one = f.tone.square.pwm(0.24)
        # (the second rank is a round one: beating grows with each harmonic, and
        # at 1.3 Hz the tenth ones fluttered at 13 as the cutoff opened)
        two = (f + k[:beat]).tone.square.pwm(0.3).filter(:lowpass, cutoff: f * 1.5, quality: 0.6) * 1.2
        four = (f * 2 + 0.12).tone.square.pwm(0.2) * k[:octave] * 0.6
        reeds = stereo(one * 0.6 + two * 0.35 + four, one * 0.35 + two * 0.6 + four)
        light = k[:cutoff] * (0.35 + 0.65 * wind) * 2 ** ((v.number - 60) / 30.0 + ambient_lean(v) * 1.8 + v.velocity * 1.2 - 0.9)
        boxed = reeds.filter(:lowpass, cutoff: light.aclip(60, 14000), quality: 0.7).filter(:highpass, cutoff: 70, quality: 0.6)
        leak = noise(:pink).filter(:bandpass, cutoff: 1400, quality: 0.7) * speak * k[:bellows] * 0.012
        (boxed * wind + leak.pan(0)) * (0.65 + 0.35 * v.velocity)
      },
    },

    bamboo_flute: {
      about: 'A bamboo flute from clear to windy on one knob: a round, nearly pure pipe at one end, a windy, airy one at the ' \
             'other, with a slow shake.  The note is found softly from below, settles, and shakes if you hold it; connected notes slide.  Harder notes ' \
             'speak brighter and airier; the mod wheel and aftertouch deepen the shake',
      tags: %i[lead flute breath wood],
      voices: 1,
      knobs: {
        blend: [0.6, 0.0..1.0, 'From a clear pipe (0) to a windy one (1), at one loudness'],
        breath: [0.5, 0.0..1.0, 'Air in the sound'],
        scoop: [0.8, 0.0..4.0, 'Semitones below the note it starts from'],
        vibrato: [0.2, 0.0..1.0, 'Depth of the shake in semitones, once a note has been held'],
        attack: [0.09, 0.005..2.0, 'Attack in seconds'],
        release: [0.35, 0.02..4.0, 'Release in seconds'],
        # (as long as the air takes to settle on the new note: a flute's keys
        # move in 10 to 16 ms, the pitch follows them within 2, and a new
        # standing wave takes about four periods; Almeida, Chow, Smith, and
        # Wolfe, JASA 126 (2009), 1521)
        glide: [0.02, 0.0..1.0, 'Slide between connected notes in seconds'],
      },
      level: 0.95,
      build: ->(v, k) {
        shake = (k[:vibrato] + ambient_lean(v) * 0.7) * v.env(1.1, 0, 1, 0.2, gm: false, curve: :swell).no_velocity
        find = v.env(0, 0.13, 0, 0.05, gm: false).no_velocity
        pitch = v.hz.glide(k[:glide]).transpose(find * k[:scoop] * -1).vibrato(4.6 - k[:blend] * 0.3, depth: shake)
        f = pitch.freq
        blow = v.env(k[:attack], 0.5, 0.8, k[:release], gm: false).no_velocity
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
        # (a small swing keeps less of its fundamental there: made up)
        edge = (swing.chebyshev(h1: 1, h3: 0.34, h5: 0.1) + swing * swing * 0.25).filter(:highpass, cutoff: 40, quality: 0.7) * (1.5 - hard * 0.5)
        tube = (clear * 0.56 * (1 - windy) + edge * windy) * flutter # (the edge is quieter: evened out)
        rush = v.env(0.02, 0.3, 0.28, k[:release], gm: false).no_velocity
        wind = noise.filter(:lowpass, cutoff: 3000 * 2 ** windy, quality: 0.6)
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
        rate: [2.2, 0.1..400.0, 'Drops per second on each held key: a drip, a shower, then a sizzle', { curve: :exp }],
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
          # (hundreds of short drops a second, all of them upward, add up to DC:
          # the highpass)
          drops.filter(:lowpass, cutoff: cut, quality: 0.6).filter(:highpass, cutoff: 25, quality: 0.7).resonate([[1.0, 1.0, 1.0], [3.93, 0.3, 0.35], [9.2, 0.1, 0.18]], v.freq * ratio, decay: k[:decay] * ring, normalize: false).pan(where)
        }
        first = ambient_mallet(v, cut).resonate(:marimba, v.freq, decay: k[:decay], normalize: false).pan(0) * 0.6
        h = k[:height]
        (first + (roof.(1, 1 - h * 0.6, -0.25, 1.0) + roof.(2, 0.15 + h * 0.5, 0.45, 0.8) + roof.(3, h * 0.45, -0.6, 0.65) + roof.(4, h * 0.3, 0.7, 0.55)) * (0.4 + 0.6 * v.velocity) * (k[:rate] * storm / 2.2) ** -0.25 * (k[:rate] * storm / 60 + 1) ** -0.25) * (k[:decay] / 1.6) ** -0.3 * ambient_last(v, k[:release] + k[:decay])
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

    k = s[:knobs].to_h { |name, (default, *)|
      value = knobs[name].nil? ? default : knobs[name]
      [name, value.is_a?(Numeric) ? value.to_f.constant.named(name.to_s) : value]
    }
    k = k.merge(s[:prepare].call) if s[:prepare]
    # (one Notes for the voices and what follows them, when something does, so
    # a saved document reads the wheel from any MIDI source it is given)
    notes = s[:out] || s[:lowest] ? Notes.new(midi) : midi
    k = k.merge(lowest: synth(notes, voices: 1, priority: :low) { |v| v.number }) if s[:lowest]
    out = synth(notes, voices: voices || s[:voices], **s.slice(:retrigger), **(s[:lowest] ? { protect: :lowest } : {})) { |v| s[:build].call(v, k) * s[:level] }
    out = s[:out].call(out, k, notes) if s[:out]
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
