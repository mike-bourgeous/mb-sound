#!/usr/bin/env -S RUBY_THREAD_TIMESLICE=10 MB_SOUND_YJIT=1 ruby
# Drop voices: instruments for basses and drops in fast, heavy dance music
# (library-pack-1, 2026-12-21; the maintainer: "build out the library
# instruments ... to play with across instrument categories").  Each patch
# is also a library preset (bin/save_presets.rb saves it with its knobs as
# params), so `L.inst.foghorn`, `track :bass, :foghorn`, and `preset
# :foghorn, midi: clip, drive: 8` all play it, and on a track every knob is
# a track knob (:"bass/drive").
#
# How the basses are built (so another one can follow):
#   - the sub is its own free-running sine: clean, mono, never through the
#     drive or the filter, and with no phase jump at a new note;
#   - the mid is highpassed before or after its drive, so the drive makes
#     harmonics instead of flattening the sub;
#   - width is a side signal only (the difference of two detuned copies,
#     highpassed: .drop_sides), so both channels sum to exactly the mid;
#   - harder notes are brighter, and the mod wheel and aftertouch do what a
#     player would want in the middle of a note (the end of each
#     description).
#
# Patches (-p):
#   foghorn      a deep horn swelling open over a clean sub; lean on it and it rasps
#   growl_bass   FM and vowels that open and close once a note; lean on it to hold it open
#   wobble_bass  a filter wobble in time; the wheel shifts it to x2, x3, x4
#   donk         a hollow woody FM knock for offbeats; hit it harder, it bites
#   warm_sub     a clean sine that blooms harmonics; lean on it and it hums
#   color_stab   a growl ringing tuned resonators; play chords, turn color
#   anthem_lead  a centered saw in a wide wall, scooping into each note
#   drop_pluck   a snappy wide saw pluck; the wheel holds the filter open
#   chord_riser  hold the chord you will land on: it climbs there in 2 bars
#   dub_siren    hold one note, ride the wheel: a sound-system siren with echoes
#
# Usage:
#     bin/synths/drop_voices.rb -p foghorn                      # live MIDI
#     bin/synths/drop_voices.rb -p foghorn song.mid out.flac
#
# Snippets (bin/sound.rb):
#     bpm 140
#     track :bass, seq(F1.n2, Ab1.n4, F1.n4).loop, :foghorn; turn :"bass/drive", 12, over: 4.bars
#     track :bass, seq(F1.n2, F1.n4, Ab1.n4).loop, L.inst.wobble_bass.with(rate: 3)
#     track :donk, seq(R, F2, R, F2, R, Ab2, C3, F2).n8.loop, :donk
#     play L.inst.color_stab.(seq([F3, Ab3, C4, Eb4], R, [Db3, F3, Ab3, C4], R).n4)
#     play L.inst.chord_riser.(seq([F3, Ab3, C4]).n1.stretch(2))

require 'bundler/setup'
require 'mb-sound'

module MB::Sound
  # A mono +mid+ made stereo by +side+ (the difference of two detuned
  # copies): left is mid + side, right mid - side, with the side highpassed
  # at +above+ Hz, so the low end stays mono and the two channels sum to
  # exactly the mid.
  def self.drop_sides(mid, side, above: 250)
    side = side.filter(:highpass, cutoff: above, quality: 0.7)
    stereo(mid + side, mid - side)
  end

  # Exactly three times a pitch, in semitones.
  DROP_THREE = 12 * Math.log2(3)

  # Exactly five times a pitch, in semitones.
  DROP_FIVE = 12 * Math.log2(5)

  # Exactly seven times a pitch, in semitones.
  DROP_SEVEN = 12 * Math.log2(7)

  # color_stab's resonators: harmonics of the note only, so a chord rings in
  # tune (no metallic partials), the lowest three turned down to leave
  # room for the bass, higher ones shorter: [ratio, level, decay].
  DROP_COLOR_MODES = [1, 2, 3, 4, 5, 6, 8, 10, 12, 16, 20, 28].map { |n|
    [n, { 1 => 0.3, 2 => 0.5, 3 => 0.8 }.fetch(n, 1.0), (n**-0.4).round(4)]
  }.freeze

  # The patches: +:about+ (the preset's description), +:tags+, +:knobs+ ({
  # name => [default, range, description, options] }: the preset's params;
  # the options are a Param's, such as the unit 'oct' a cable reads), and +:build+, a Proc of the
  # MIDI source and the knobs (named Constants or nodes).
  DROP_VOICES = {
    foghorn: {
      about: 'A foghorn bass: two detuned horns (a sine bent by its octave and a saw) that dip in pitch and swell open on each ' \
             'note, driven into two fixed resonances like the bell of a horn, wide above a clean mono sub.  Long low notes suit ' \
             'it; the mod wheel or aftertouch opens it and adds a rasp',
      tags: %i[bass dnb horn dark mono],
      knobs: {
        cutoff: [380.0, 60.0..2500.0, 'Lowpass cutoff in Hz at C2 before the swell opens it (about three octaves)'],
        reso: [0.3, 0.0..0.9, 'lp4 resonance 0..1'],
        swell: [0.09, 0.002..1.0, 'Seconds each note takes to open'],
        bend: [2.0, 0.0..12.0, 'Semitones each new note starts below its pitch'],
        drive: [4.0, 1.0..16.0, 'Gain into the softclipper (before the horn\'s resonances)'],
        width: [0.5, 0.0..1.0, 'Stereo width of the horns above 250 Hz (0: mono)'],
        release: [0.18, 0.02..2.0, 'Release in seconds'],
      },
      build: ->(midi, k) {
        synth(midi, voices: 1, legato: :touching) { |v|
          dip = v.env(0.0, 0.18, 0, 0.05, gm: false).legato.no_velocity
          f = v.hz.glide(0.06, legato: true).transpose(dip * k[:bend] * -1)
          amp = v.amp_env(0.008, 0.6, 0.85, k[:release], gm: false).legato
          swell = v.env(k[:swell], 1.4, 0.5, 0.2, gm: false)
          lean = (v.mod + v.aftertouch).aclip(0, 1)
          horn = ->(p) { p.sine.free.pm((p.transpose(12).sine.free * 0.6 + p.saw.free * 1.1).radians) + p.saw.free * 0.6 }
          l = horn.(f.transpose(0.06))
          r = horn.(f.transpose(-0.06))
          cut = (swell * 3.2 + lean * 1.5 + (v.number - 36) / 30).around(k[:cutoff], 1.oct).aclip(20, 16000)
          # (the horns' own lows off before the drive, or the clipper would
          # only square the sub)
          body = ((l + r) * 0.45).filter(:highpass, cutoff: 150, quality: 0.7).lp4(cut, resonance: k[:reso]).named('filter')
          bell = (body * k[:drive]).softclip(0.2, 0.8).peq(420.hz => 7.db, 1300.hz => 6.db).filter(:highpass, cutoff: 110, quality: 0.7)
          rasp = 1 - v.lfo(27, shape: :triangle, unipolar: true, sync: :free) * lean * 0.7
          mid = bell * rasp * 1.3 * amp + f.sine.free * 0.45 * amp
          drop_sides(mid, ((l - r) * 0.45).lp4(cut, resonance: k[:reso]) * k[:width] * amp * 1.6)
        }
      },
    },

    growl_bass: {
      about: 'A growling, talking bass: an FM pair an octave up whose index opens and closes once per note, driven and spoken ' \
             'through vowels that move with it, over a clean mono sub; harder notes growl more, and the mod wheel or ' \
             'aftertouch holds the mouth open',
      tags: %i[bass dubstep fm formant vocal mono],
      knobs: {
        growl: [5.0, 0.0..12.0, 'FM index at each note\'s peak, in radians (0: only a tone)'],
        talk: [0.28, 0.03..2.0, 'Seconds a note\'s mouth takes to close (it opens in 0.4 of that)'],
        vowel: [0.35, 0.0..1.0, 'Vowel the mouth moves around: 0 oo, 0.25 oh, 0.5 ah, 0.75 eh, 1 ee'],
        cutoff: [5000.0, 300.0..16000.0, 'Lowpass cutoff in Hz (after the drive and the vowels)'],
        drive: [3.0, 0.5..12.0, 'Gain into the softclipper (before the vowels)'],
        width: [0.4, 0.0..1.0, 'Stereo width of the FM pair above 250 Hz (0: mono)'],
        sub: [0.5, 0.0..1.0, 'Level of the clean sine under it'],
      },
      build: ->(midi, k) {
        synth(midi, voices: 1, legato: :touching) { |v|
          f = v.hz.glide(0.04, legato: true)
          amp = v.amp_env(0.004, 0.3, 0.85, 0.07, gm: false).legato
          move = v.env(k[:talk] * 0.4, k[:talk], 0.35, 0.1, gm: false)
          lean = (v.mod + v.aftertouch).aclip(0, 1)
          index = k[:growl] * (move + lean * 0.7)
          pair = ->(p) {
            throat = p.transpose(DROP_THREE).sine.free * index * 0.6
            p.transpose(12).sine.free.pm((p.sine.free.pm(throat.radians) * index).radians)
          }
          l = pair.(f.transpose(0.06))
          r = pair.(f.transpose(-0.06))
          raw = ((l + r) * k[:drive] * 0.5).softclip(0.25, 0.85)
          vowel = (k[:vowel] + move * 0.5 + lean * 0.2 - 0.15).aclip(0, 1)
          mouth = raw.formant(:u, :o, :a, :e, :i, voice: :bass, morph: vowel, shift: (v.number - 36) * 0.25, width: 1.6)
          mid = (mouth * 2.0 + raw * 0.5).softclip(0.7, 1.0).lp4(k[:cutoff], resonance: 0.1).named('filter').filter(:highpass, cutoff: 110, quality: 0.7) * amp
          drop_sides(mid + f.sine.free * amp * k[:sub], ((l - r) * k[:width] * 0.6 * amp).lp4(k[:cutoff], resonance: 0.1))
        }
      },
    },

    wobble_bass: {
      about: 'A wobble bass: detuned saws and squares driven through a resonant four-pole that opens and closes in time, ' \
             'starting again with each note, over a clean mono sub; harder notes open further, the mod wheel shifts the ' \
             'wobble up through two, three, and four times its rate, and aftertouch opens the filter',
      tags: %i[bass dubstep wobble mono tempo],
      knobs: {
        rate: [2.0, 0.25..8.0, 'Wobbles per beat (2: eighths, 3: triplets, 4: sixteenths; the mod wheel multiplies it by 1 to 4)'],
        depth: [3.5, 0.0..6.0, 'Octaves each wobble opens the filter', { unit: 'oct' }],
        cutoff: [160.0, 40.0..2000.0, 'Lowpass cutoff in Hz with the wobble closed'],
        reso: [0.35, 0.0..0.95, 'lp4 resonance 0..1'],
        drive: [2.5, 0.5..12.0, 'Gain into the filter and the softclipper after it'],
        width: [0.4, 0.0..1.0, 'Stereo width of the saws above 250 Hz (0: mono)'],
        sub: [0.5, 0.0..1.0, 'Level of the clean sine under it'],
      },
      build: ->(midi, k) {
        synth(midi, voices: 1, legato: :touching) { |v|
          f = v.hz.glide(0.04, legato: true)
          amp = v.amp_env(0.004, 0.3, 0.9, 0.06, gm: false).legato
          speed = (v.mod * 3).round + 1
          wobble = v.lfo((0.25 / (k[:rate] * speed)).bars, shape: :sine, unipolar: true, sync: :key, phase: 0)
          l = f.transpose(0.07).saw.free + f.transpose(0.05).square.free * 0.5
          r = f.transpose(-0.07).saw.free + f.transpose(-0.05).square.free * 0.5
          cut = (wobble * (v.velocity * 0.5 + 0.6) + v.aftertouch * 0.4).around(k[:cutoff], k[:depth]).aclip(20, 16000)
          body = ((l + r) * 0.35 * k[:drive]).lp4(cut, resonance: k[:reso]).named('filter').softclip(0.4, 0.9)
          mid = body.filter(:highpass, cutoff: 110, quality: 0.7) * amp * 1.3 + f.sine.free * amp * k[:sub]
          drop_sides(mid, ((l - r) * 0.5).lp4(cut, resonance: k[:reso]) * k[:width] * amp)
        }
      },
    },

    donk: {
      about: 'A donk: a hollow, woody FM pipe with a knock of pitch at the front and a quick decay, for bouncing offbeat bass ' \
             'lines and short chords; harder notes bite more, and the mod wheel doubles the bite.  C2 to C4 suits it',
      tags: %i[bass fm bounce wood percussive short],
      knobs: {
        bite: [4.0, 0.0..8.0, 'FM index at the strike, in radians (0: a round thump)'],
        knock: [7.0, 0.0..24.0, 'Semitones the pitch falls onto the note in its first 30 ms'],
        decay: [0.32, 0.04..2.0, 'Decay in seconds'],
        body: [0.35, 0.0..1.0, 'Level of the sine an octave down'],
        drive: [1.5, 0.5..8.0, 'Gain into the softclipper (partly made up after it)'],
        release: [0.07, 0.01..1.0, 'Release in seconds'],
      },
      build: ->(midi, k) {
        synth(midi, voices: 4) { |v|
          f = v.hz.transpose(v.env(0.0, 0.03, 0, 0.02, gm: false).no_velocity * k[:knock])
          bite = k[:bite] * (v.velocity * 0.7 + 0.35) * (1 + v.mod)
          pipe = f.transpose(12).sine * v.env(0.0, k[:decay] * 0.7, 0.1, 0.05, gm: false).no_velocity * bite
          tick = f.transpose(DROP_SEVEN).sine * v.env(0.0, 0.025, 0, 0.02, gm: false).no_velocity * bite * 0.35
          op = f.sine.pm((pipe + tick).radians)
          amp = v.amp_env(0.001, k[:decay], 0.0, k[:release], gm: false)
          ((op + f.transpose(-12).sine * k[:body]) * amp * k[:drive]).softclip(0.5, 0.95) * k[:drive] ** -0.6
        }.softclip(0.8, 1.5) # (a chord's strikes line up: their peaks rounded, a single note untouched)
      },
    },

    warm_sub: {
      about: 'A warm sub: one clean sine whose second to fifth harmonics bloom after the note starts, so it speaks on small ' \
             'speakers while the low end stays pure; it keeps its power as it warms, harder notes are warmer, and the mod ' \
             'wheel or aftertouch turns it into a hum',
      tags: %i[bass sub mono warm clean],
      knobs: {
        warmth: [0.5, 0.0..1.0, 'Level of the harmonics (0: a pure sine)'],
        bloom: [0.12, 0.005..1.5, 'Seconds the harmonics take to rise after a note starts'],
        glide: [0.05, 0.0..0.5, 'Glide in seconds into a note that overlaps or touches the last one'],
        attack: [0.006, 0.002..0.5, 'Attack in seconds'],
        release: [0.08, 0.01..2.0, 'Release in seconds'],
      },
      build: ->(midi, k) {
        synth(midi, voices: 1, legato: :touching) { |v|
          f = v.hz.glide(k[:glide], legato: true)
          amp = v.amp_env(k[:attack], 0.4, 0.9, k[:release], gm: false).legato
          rise = v.env(k[:bloom], 0.9, 0.6, k[:release], gm: false).no_velocity
          lean = (v.mod + v.aftertouch).aclip(0, 1)
          hum = (k[:warmth] * (v.velocity * 0.8 + 0.4) + lean * 0.6) * rise
          upper = f.transpose(12).sine.free * 0.8 + f.transpose(DROP_THREE).sine.free * 0.6 +
                  (f.transpose(24).sine.free * 0.6 + f.transpose(DROP_FIVE).sine.free * 0.45) * hum
          (f.sine.free + upper * hum) * (hum * hum + 1) ** -0.5 * amp
        }
      },
    },

    color_stab: {
      about: 'A color stab for chords: a short FM growl and a puff of noise ring harmonic resonators tuned to every note, ' \
             'alternating left and right, then the whole chord goes through one softclipper; the mod wheel growls harder and brighter',
      tags: %i[chord bright resonator dubstep stereo],
      knobs: {
        color: [0.65, 0.0..1.0, 'The ringing resonators against the raw growl (0: only the growl, 1: only the ring)'],
        decay: [0.7, 0.05..4.0, 'Decay in seconds (the resonators ring a little longer, high ones shorter)'],
        growl: [3.0, 0.0..8.0, 'FM index of the growl at the strike, in radians'],
        cutoff: [6000.0, 300.0..16000.0, 'Lowpass cutoff in Hz (velocity moves it about three octaves, the mod wheel up)'],
        drive: [1.5, 0.5..8.0, 'Gain of the whole chord into the softclipper (partly made up after it)'],
        width: [0.7, 0.0..1.0, 'Stereo spread of the resonators (0: mono)'],
        release: [0.25, 0.01..3.0, 'Release in seconds'],
      },
      build: ->(midi, k) {
        chord = synth(midi, voices: 6) { |v|
          index = k[:growl] * (1 + v.mod * 1.5) * v.env(0.003, 0.14, 0.25, 0.1, gm: false)
          cut = (k[:cutoff] * 2 ** (v.velocity * 3 - 2.25 + v.mod * 1.5)).aclip(20, 18000)
          growl = (v.hz.sine.pm((v.hz.transpose(0.04).saw * index).radians) + v.hz.transpose(0.08).saw * 0.5).lp4(cut, resonance: 0.05)
          raw = growl * v.amp_env(0.003, k[:decay], 0, k[:release], gm: false)
          # (the resonators ring only what excites them, so the filter comes
          # before them, on the growl and the puff)
          puff = noise.filter(:lowpass, cutoff: cut, quality: 0.7) * v.env(0.001, 0.09, 0.0, 0.05, gm: false)
          ring = (raw * 0.004 + puff * 0.02).resonate(DROP_COLOR_MODES, v.freq, decay: k[:decay] * 1.6, spread: k[:width])
          # (a longer ring gathers more: evened out, so decay isn't a volume knob)
          ring * v.env(0.001, k[:decay] * 2, 0, k[:release], gm: false) * k[:color] * 6 * (k[:decay] * (1 / 0.7)) ** -0.4 + raw * (1 - k[:color]) * 0.4
        }
        (chord * k[:drive]).softclip(0.3, 0.9).filter(:highpass, cutoff: 200, quality: 0.7) * k[:drive] ** -0.5 * 2
      },
    },

    anthem_lead: {
      about: 'A big mono lead for hooks: a centered saw and square with a wide wall of six detuned saws and an octave around ' \
             'them, scooping up into every note and gliding between touching ones; harder notes are brighter, the mod ' \
             'wheel adds vibrato, and aftertouch opens the filter',
      tags: %i[lead unison saw wide bright glide],
      knobs: {
        cutoff: [6500.0, 600.0..18000.0, 'Lowpass cutoff in Hz (velocity moves it about an octave)'],
        detune: [0.22, 0.0..1.0, 'Detune of the outer saws in semitones'],
        width: [0.8, 0.0..2.0, 'Level of the wide saws around the centered ones (0: mono)'],
        scoop: [3.0, 0.0..12.0, 'Semitones each note scoops up from'],
        glide: [0.05, 0.0..0.6, 'Glide in seconds into a note that overlaps or touches the last one'],
        attack: [0.006, 0.001..1.0, 'Attack in seconds'],
        release: [0.2, 0.01..3.0, 'Release in seconds'],
      },
      build: ->(midi, k) {
        synth(midi, voices: 1, legato: :touching) { |v|
          scoop = v.env(0.0, 0.07, 0, 0.05, gm: false).no_velocity
          vibrato = (v.mod * 0.35 + 0.04) * v.env(0.5, 0, 1, 0.1, gm: false).no_velocity
          f = v.hz.glide(k[:glide], legato: true).vibrato(5.6, depth: vibrato).transpose(scoop * k[:scoop] * -1)
          core = f.saw + f.square * 0.4 + f.transpose(-12).square * 0.3
          wall = f.unison(6, detune: k[:detune], spread: 1, detune_mode: :interp) { |p| p.saw } +
                 f.transpose(12).unison(2, detune: 0.12, spread: 1, detune_mode: :interp) { |p| p.saw } * 0.35
          cut = (k[:cutoff] * 2 ** (v.velocity * 1.2 - 0.9 + v.aftertouch)).aclip(20, 18000)
          sum = wall.filter(:highpass, cutoff: 320, quality: 0.7) * k[:width] + core * 0.45
          sum.lp4(cut, resonance: 0.12) * v.amp_env(k[:attack], 0.5, 0.8, k[:release], gm: false) * 0.5
        }
      },
    },

    drop_pluck: {
      about: 'A drop pluck: four detuned saws and a square snapping shut through a resonant four-pole, with a tiny pitch blip ' \
             'and a tick of noise at the front, wide and quick; higher notes are shorter, harder ones brighter, and the mod ' \
             'wheel holds the filter open',
      tags: %i[chord pluck saw wide bright short],
      knobs: {
        cutoff: [800.0, 80.0..8000.0, 'Lowpass cutoff in Hz at C4 once the pluck has closed'],
        reso: [0.25, 0.0..0.9, 'lp4 resonance 0..1'],
        decay: [0.35, 0.03..3.0, 'Seconds the filter takes to close at C4 (the level a little longer; higher notes shorter)'],
        snap: [0.4, 0.0..1.0, 'The blip of pitch and the tick of noise at the strike'],
        detune: [0.16, 0.0..1.0, 'Detune of the outer saws in semitones'],
        width: [0.9, 0.0..1.0, 'Stereo width of the saws (0: mono)'],
        release: [0.3, 0.01..3.0, 'Release in seconds'],
      },
      build: ->(midi, k) {
        synth(midi, voices: 6) { |v|
          key = 2 ** (v.keytrack * -0.5)
          l = v.hz.transpose(k[:detune]).saw + v.hz.transpose(k[:detune] * -0.37).saw.with_phase(0.1)
          r = v.hz.transpose(k[:detune] * -1).saw.with_phase(0.05) + v.hz.transpose(k[:detune] * 0.43).saw.with_phase(0.15)
          blip = v.hz.transpose(v.env(0.0, 0.012, 0, 0.01, gm: false).no_velocity * k[:snap] * 24).square
          pick = v.env(0.001, k[:decay] * 0.6 * key, 0, k[:release], gm: false).no_velocity * (v.velocity * 0.9 + 0.3)
          cut = (pick + v.mod * 0.4).around(v.keytrack.around(k[:cutoff], 0.6.oct), 4.oct).aclip(20, 18000)
          tick = noise.filter(:highpass, cutoff: 2500, quality: 0.7) * v.env(0.0003, 0.009, 0, 0.005, gm: false) * k[:snap]
          ((stereo(l, r).width(k[:width]) + blip) * 0.5).lp4(cut, resonance: k[:reso]) *
            v.amp_env(0.001, k[:decay] * 1.6 * key, 0, k[:release], gm: false) + tick * 0.5
        }.softclip(0.8, 1.5) # (a chord's strikes line up: their peaks rounded, the body untouched)
      },
    },

    chord_riser: {
      about: 'A riser you play as a chord: hold the notes the drop lands on and they climb up to them over a few bars, opening, ' \
             'getting louder, and pulsing faster and faster; let go on the drop.  Harder notes are louder, and the mod wheel opens it early',
      tags: %i[build tempo wide saw transition],
      knobs: {
        bars: [2.0, 0.25..8.0, 'Bars the climb takes to land on the played notes'],
        climb: [12.0, 0.0..36.0, 'Semitones it starts below them'],
        pulse: [0.6, 0.0..1.0, 'How deep it pulses (eighths at first, then faster up to 32nds)'],
        cutoff: [350.0, 80.0..4000.0, 'Lowpass cutoff in Hz at the start, at C4 (it opens five octaves)'],
        width: [0.8, 0.0..1.0, 'Stereo width (0: mono)'],
        release: [0.4, 0.01..4.0, 'Release in seconds'],
      },
      build: ->(midi, k) {
        synth(midi, voices: 5, spares: 1) { |v|
          rise = k[:bars].bars.hz.freq.integral(reset: v.trigger, range: 0..1)
          f = v.hz.transpose((rise - 1) * k[:climb])
          center = f.transpose(0.02).saw
          saws = stereo(f.transpose(0.12).saw.with_phase(0.1) + center, f.transpose(-0.12).saw.with_phase(0.85) + center).width(k[:width]) * 0.5
          air = noise.filter(:bandpass, cutoff: (f.freq * 4).aclip(100, 9000), quality: 2.5) * rise * 0.6
          beat = v.lfo((0.125 * 2 ** ((rise * 3).aclip(0, 2.99).floor * -1)).bars, shape: :triangle, unipolar: true, sync: :key)
          chop = 1 - beat * k[:pulse] * (rise * 0.5 + 0.5)
          cut = (rise + v.mod * 0.3).around(v.keytrack.around(k[:cutoff], 0.7.oct), 5.oct).aclip(20, 17000)
          (saws + air).lp4(cut, resonance: 0.25) * chop * v.amp_env(0.05, 0, 1, k[:release], gm: false) * (rise * 0.7 + 0.3)
        }.filter(:highpass, cutoff: 150, quality: 0.7)
      },
    },

    dub_siren: {
      about: 'A sound-system siren: a hollow tone swinging up and down around the note, from a wail to a two-tone alarm, with ' \
             'ping-pong echoes that darken as they fade; the mod wheel speeds the swing up to eight times, and aftertouch opens the filter.  Hold ' \
             'one note and ride the wheel',
      tags: %i[lead dub echo alarm mono],
      knobs: {
        rate: [3.0, 0.1..20.0, 'Swings per second with the mod wheel down (up: eight times)'],
        depth: [5.0, 0.0..24.0, 'Semitones it swings either side of the note'],
        shape: [0.0, 0.0..1.0, 'The swing: 0 a wail (triangle), 1 two tones (square)'],
        cutoff: [2500.0, 400.0..12000.0, 'Lowpass cutoff in Hz (velocity moves it about an octave)'],
        echo: [0.35, 0.0..0.9, 'Level and feedback of the dotted-eighth echoes (0: dry)'],
        release: [0.15, 0.01..3.0, 'Release in seconds'],
      },
      build: ->(midi, k) {
        synth(midi, voices: 1) { |v|
          swing = v.lfo(k[:rate] * 2 ** (v.mod * 3), shape: :triangle, sync: :key)
          turn = swing * (1 - k[:shape]) + (swing * 20).aclip(-1, 1) * k[:shape]
          f = v.hz.glide(0.08).transpose(turn * k[:depth])
          cut = (k[:cutoff] * 2 ** (v.velocity * 1.5 - 1.1 + v.aftertouch * 2)).aclip(20, 18000)
          (f.square.free * 0.5 + f.triangle.free * 0.6).lp4(cut, resonance: 0.3).named('filter') * v.amp_env(0.004, 0.2, 0.9, k[:release], gm: false)
        }.ping_pong(3.n16, feedback: k[:echo], wet: k[:echo], low_cut: 350, high_cut: 2600)
      },
    },
  }.freeze

  # Drop voice +patch+ (a DROP_VOICES name) playing +midi+ (Notes, a Clip,
  # a MIDI file, or a Stream), its knobs from +knobs+ (numbers or nodes;
  # numbers become Constants named after the knob, so a saved document has
  # them as params).
  def self.drop_voice(midi, patch = :foghorn, **knobs)
    s = DROP_VOICES.fetch(patch) { raise ArgumentError, "Unknown drop voice #{patch.inspect} (#{DROP_VOICES.keys.join(', ')})" }
    extra = knobs.keys - s[:knobs].keys
    raise ArgumentError, "Drop voice #{patch} has no knob #{extra.map(&:inspect).join(', ')} (#{s[:knobs].keys.join(', ')})" unless extra.empty?

    k = s[:knobs].to_h { |name, (default, _range, _description, options)|
      value = knobs[name].nil? ? default : knobs[name]
      [name, value.is_a?(Numeric) ? value.to_f.constant(unit: options&.fetch(:unit)).named(name.to_s) : value]
    }
    s[:build].call(midi, k)
  end

  # The description of +patch+ (the preset's).
  def self.drop_voices_description(patch)
    "#{DROP_VOICES.fetch(patch.to_sym)[:about]}."
  end

  # Where the voices came from, for the documents' metadata (`meta: {
  # origin: }`; library listings and help leave it out).
  def self.drop_voices_origin(_patch = nil)
    'From bin/synths/drop_voices.rb (library-pack-1, 2026-12-21).'
  end

  if main_script?(__FILE__)
    knob_names = DROP_VOICES.values.flat_map { |s| s[:knobs].keys }.uniq
    synth_script(
      description: ->(p) { drop_voices_description(p.patch) },
      origin: method(:drop_voices_origin),
      patch: [:foghorn, Symbol, '-p', 'Patch to play', DROP_VOICES.keys],
      **knob_names.to_h { |n|
        users = DROP_VOICES.select { |_, s| s[:knobs].key?(n) }
        specs = users.values.map { |s| s[:knobs][n] }
        lo = specs.map { |s| s[1].begin }.min
        hi = specs.map { |s| s[1].end }.max
        [n, [nil, Float, "#{specs.first[2]} (#{users.map { |name, s| "#{name} #{s[:knobs][n][0]}" }.join(', ')})", lo..hi]]
      },
    ) { |midi, p|
      s = DROP_VOICES.fetch(p.patch)
      bad = knob_names.reject { |n| p[n].nil? || s[:knobs].key?(n) }
      raise ScriptRunner::InputError, "#{p.patch} has no #{bad.map { |n| "--#{n.to_s.tr('_', '-')}" }.join(', ')} (its knobs: #{s[:knobs].keys.join(', ')})" unless bad.empty?

      drop_voice(midi, p.patch, **s[:knobs].keys.to_h { |n| [n, p[n]] })
    }
  end
end
