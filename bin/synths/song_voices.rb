#!/usr/bin/env -S RUBY_THREAD_TIMESLICE=10 MB_SOUND_YJIT=1 ruby
# Instruments that first played in songs (a clean Reese, a square pluck, plain strings, a braam, a pulse bass, a membrane thud, an FM bell piano, a sine sub, a low fifth pad), dry, playable from MIDI, and the effects they played through.
#
# Where they came from (library-additions-1, 2026-12-12; the maintainer:
# the synth sounds that came out of converting his old song projects,
# "plus any persona song instruments that aren't in the library yet",
# added as starting points before he tunes presets by hand):
#   - clean_reese, square_pluck, plain_strings: parts of the maintainer's
#     old songs, rebuilt from library pieces when the projects were
#     converted into mb-sound, and matched to his own renders by ear
#     (2026-11).  The Reese is the one he called "a basically 100%
#     correct recreation of the original".
#   - low_fifth_pad: fitted by ear and measurement to a recording of a
#     hardware synth pad in one of those songs (2026-11).
#   - braam: Odile Farrant's trailer sketch in the persona panel's second
#     round (2026-10-18); pulse_bass: Charlie
#     "Munro" Munro's house track there; membrane_thud: Kaede Rowntree's
#     ambient piece there; sine_sub: the subs of four songs there, as one
#     voice; fm_bell_piano: Nev Ashdown's long jungle piece in the third
#     round (2026-11).
# The instruments are dry (the maintainer, 2026-12-12: "Dry instruments
# unless they become useless without the effects"): the effects their
# songs played them through are effect presets of their own
# (bass_echo_bus, dotted_ping_pong, chorus_autopan) or library reverbs.
# An instrument and its effects in the song's order play as the song did
# (the patch's defaults are the song's settings;
# spec/bin/synths/song_voices_spec.rb plays the song's code beside it),
# and every number is a knob.
#
# Patches (-p):
#   clean_reese    six detuned saws, one voice with glide, no drive: a clean
#                  2-pole lowpass that the mod wheel (CC 1) sweeps from 83
#                  Hz to 3.9 kHz (cutoff, sweep), nearly mono (its song:
#                  through bass_echo_bus)
#   square_pluck   the init voice as two square waves, a quick decay to
#                  nothing (its song: through dotted_ping_pong)
#   plain_strings  the init voice as two detuned saws with a slow attack,
#                  a gentle filter envelope, and a long release
#   braam          five detuned saws and a sine an octave down through a
#                  lowpass opening over each note, softclipped (its song:
#                  L.fx.stadium at mix 0.35)
#   pulse_bass     a pulse wave through a four-pole lowpass with a short
#                  filter envelope and a dotted-eighth decay, mono
#   membrane_thud  a drum head gliding down onto 46 Hz under a burst of
#                  brown noise, softclipped: a deep kick or an 808-like
#                  boom (it ignores the pitch)
#   fm_bell_piano  two-operator FM (a modulator two octaves up whose index
#                  falls fast) plus a quiet sine an octave up
#   sine_sub       a sine under an ADSR, an optional dark saw, and the dnb
#                  sub's 2nd and 3rd harmonics (h2, h3; off by default)
#   low_fifth_pad  a saw and a saw a fifth below through a resonant
#                  four-pole, slow in and out (its song: chorus_autopan)
#
# Every patch is a method taking a MIDI source (Notes, Clip, MIDI file, or
# Stream) and its knobs as keywords (clean_reese(midi, cutoff: 200)), and a
# preset (presets/<name>.mbg.rb): `preset :clean_reese, midi: clip`,
# `L.inst.clean_reese`, `track :bass, :clean_reese`.  Every effect is a
# method taking the signal (bass_echo_bus(sig, echo: 2)) and a preset:
# `L.fx.bass_echo_bus`, `fx :bass, L.fx.bass_echo_bus`.
#
# Usage:
#     bin/synths/song_voices.rb -p clean_reese                 # live MIDI: the mod wheel opens it
#     bin/synths/song_voices.rb -p braam --cutoff 240 song.mid braam.flac
#
# Snippets (bin/sound.rb):
#     bpm 174
#     track :bass, seq(F1.n2, T, Ab1.n4, Bb1.n4, C2.n1).loop, :clean_reese
#     fx :bass, L.fx.bass_echo_bus                          # the bus it played through
#     turn :"bass/cutoff", 0 => 83, 8.bars => 400            # (or learn the knob to a controller)
#     bpm 120
#     bg :kick, preset(:membrane_thud, midi: seq(C2.n4, R.n4, R.n8, C2.n8, R.n4).loop)
#     bg :sub, preset(:sine_sub, midi: seq(A1.n4, R.n4, A1.n8, C2.n8, R.n4).loop, h2: 0.2, h3: 0.1)
#     bg :keys, preset(:fm_bell_piano, midi: seq([C5, Eb5, G5].n2, [Bb4, D5, F5].n2).loop)

require 'bundler/setup'
require 'mb-sound'
require_relative 'init_voice'
require_relative 'dnb' # (the sub's harmonics: MB::Sound.sub_harmonics)

module MB::Sound
  # The clean Reese's seed (its six saws' phases): the converted song used
  # another one, so its beating differs, not its sound.
  CLEAN_REESE_SEED = 7

  # The clean Reese (see the header): six saws (detune 0.32, the unison's
  # spread 0.5), one voice: a legato note (one that touches or overlaps the
  # last, or is slid to; the
  # maintainer: "Still need the legato on the descending notes") glides
  # from it over +glide+ seconds (35 ms in its song) without restarting the
  # envelope; a 2-pole lowpass (Q 0.71) at +cutoff+ Hz times 2 ** (+sweep+
  # times the mod wheel, 0..1; the wheel starts in the middle until CC 1
  # moves it); a highpass at 34.3 Hz; width 0.1 (nearly mono).  Dry: its
  # song played it through #bass_echo_bus.
  def self.clean_reese(midi, cutoff: 83.0, sweep: 5.554, glide: 0.035, seed: CLEAN_REESE_SEED)
    # (one Notes for the voice and the wheel, so a saved document reads the
    # wheel from any MIDI source it is given)
    notes = Notes.new(midi)
    syn = synth(notes, voices: 1, seed: seed) { |v|
      (v.hz.glide(glide).unison(6, detune: 0.32, spread: 0.5) { |p, _i| p.saw }) * v.env(0.004, 0.25, 0.85, 0.06, gm: false)
    }
    wheel = notes.cc(1, default: 64, name: 'Reese cutoff')
    cut = cutoff * 2 ** (sweep * wheel)
    syn.filter(:lowpass, cutoff: cut, quality: 0.71).filter(:highpass, cutoff: 34.3, quality: 0.7).width(0.1)
  end

  # The bass bus the clean Reese played through (an effect; stereo in):
  # +drive+ times -13.7 dB (less +trim+ dB, the instrument's library level,
  # so a leveled instrument meets the compressor as its song did) into a
  # fast compressor at -25 dB, 4.1:1; two echoes of the mono signal (a
  # quarter, panned left, feedback 0.62, and 15/16 of a quarter, panned
  # right, feedback 0.68; 107 Hz highpasses in and around each loop) at
  # +echo+ times 0.196 and 0.1988; the side highpassed at 500 Hz; +20.2 dB.
  def self.bass_echo_bus(sig, drive: 1.0, echo: 1.0, trim: 0.0)
    taps = ->(m, time, feedback, wet) {
      hp = ->(x) { x.filter(:lowpass, cutoff: 20000.0, quality: 0.7071).filter(:highpass, cutoff: 107.0, quality: 0.7071) }
      hp.(m).delay(time, feedback: feedback, dry: 0, wet: wet, max_delay: 8.0) { |fb| hp.(fb) }
    }
    chain = (sig * drive * (-13.7 - trim).db).compress(threshold: -25.0.db, ratio: 4.1, attack: 0.00035, release: 0.035, makeup: 0.0.db).then { |s|
      m = s.mono
      taps.(m, 1r.n4, 0.62, echo * 0.196).pan(-0.8) + taps.(m, (15/16r).n4, 0.68, echo * 0.1988).pan(0.8) + s * 1.0
    }
    ms = chain.mid_side
    channels(ms.left, ms.right.filter(:highpass, cutoff: 500.0, quality: 0.7071)).from_mid_side * 20.2.db
  end

  # The square pluck's init voice settings (INIT_KNOBS names).
  SQUARE_PLUCK_INIT = {
    wave1: 0.67, wave2: 0.67, tune2: 0.07, level1: 0.5, level2: 0.5, fm: 0.0, am: 0.0, sync: 0, cutoff: 2000.0, reso: 0.1, fenv: 1.0,
    fdecay: 0.4, attack: 0.005, decay: 1.5, sustain: 0.0, release: 0.015, glide: 0.0,
  }.freeze

  # The plain strings' init voice settings.
  PLAIN_STRINGS_INIT = {
    wave1: 1.0, wave2: 1.0, tune2: 0.09, level1: 0.5, level2: 0.5, fm: 0.0, am: 0.0, sync: 0, cutoff: 1500.0, reso: 0.05, fenv: 0.6,
    fdecay: 2.0, attack: 0.35, decay: 1.0, sustain: 0.85, release: 0.9, glide: 0.0,
  }.freeze

  # The square pluck: the init voice (+init+, INIT_KNOBS values) at -10
  # dB.  Dry: its song played it through #dotted_ping_pong.
  def self.square_pluck(midi, **init)
    init_voice(midi, **SQUARE_PLUCK_INIT, **init) * -10.0.db
  end

  # A ping-pong echo of three eighths a hop (an effect): +feedback+, +wet+
  # its level over the dry signal, the first repeat on the right.
  def self.dotted_ping_pong(sig, wet: 0.7943, feedback: 0.66)
    sig.ping_pong(3.n8, feedback: feedback, wet: wet).swap
  end

  # Plain strings: the init voice (+init+, INIT_KNOBS values) at -18 dB.
  def self.plain_strings(midi, **init)
    init_voice(midi, **PLAIN_STRINGS_INIT, **init) * -18.0.db
  end

  # A braam: per note (two voices) +detune+d unison saws (five, mono) at
  # +saw+ and a sine an octave down at +sub+,
  # the saws through lp4 (+resonance+) opening from +cutoff+ Hz by up to
  # +sweep+ octaves along a filter envelope (+fattack+, +fdecay+,
  # +fsustain+, +frelease+), the sum times +drive+ into a softclipper,
  # under an amplitude envelope (+attack+, +decay+, +sustain+,
  # +release+).  Dry: its song played it through the stadium reverb at mix
  # 0.35 (as it was then: `L.fx.stadium.(braam, dry: 0.65, wet: -26.3.db)`).
  def self.braam(midi, cutoff: 180.0, sweep: 3.5, resonance: 0.35, detune: 0.25, saw: 1.6, sub: 0.6, drive: 1.0,
                 fattack: 0.08, fdecay: 1.2, fsustain: 0.35, frelease: 1.5, attack: 0.03, decay: 2.0, sustain: 0.6, release: 1.8)
    synth(midi, voices: 2) { |v|
      fenv = v.env(fattack, fdecay, fsustain, frelease, gm: false)
      saws = v.hz.unison(5, detune: detune, spread: 0.0) { |p, _i| p.saw }
      low = v.hz.transpose(-12).sine
      amp = v.env(attack, decay, sustain, release, gm: false)
      (((saws.lp4((2 ** (fenv * sweep)) * cutoff, resonance: resonance) * saw + low * sub) * drive).softclip(0.5, 0.95) * amp)
    } * 0.5
  end

  # A pulse bass: a pulse wave (pwm 0.3) highpassed at 60 Hz through lp4
  # (+reso+) at +cutoff+ Hz plus a short filter envelope of +fenv+ Hz, a
  # quick attack and a dotted-eighth decay to 0.1, mono; every note
  # strikes, joined to the last or not (legato: false, one knob for both
  # envelopes: `synth/legato`).
  def self.pulse_bass(midi, cutoff: 160.0, fenv: 1400.0, reso: 0.3)
    synth(midi, voices: 1, legato: false) { |v|
      # (its wave starts over at a struck note, and not at a joined one)
      osc = v.hz.square.pwm(0.3).retrigger.legato.filter(:highpass, cutoff: 60, quality: 0.7)
      env = v.amp_env(0.002, 1.n8.dotted, 0.1, 0.04)
      filter_env = v.filter_env(0.002, 0.12, 0.0, 0.05)
      osc.lp4(filter_env * fenv + cutoff, resonance: reso) * env * 0.5
    }
  end

  # A membrane thud: each note's trigger strikes a membrane resonator
  # gliding five times down onto +tune+ Hz in 0.18 s (+decay+ seconds),
  # with a 90 ms burst of brown noise lowpassed at 140 Hz under it
  # (+burst+, its level: 1.4, the maintainer's pick of 2026-12-12; 0 is
  # the song's thud, whose burst's envelope multiplied the trigger's
  # impulses, so it never sounded), softclipped, centered in stereo.  The
  # note's pitch is ignored.
  def self.membrane_thud(midi, tune: 46.0, burst: 1.4, decay: 1.4)
    trig = song_voice_notes(midi).trigger
    noise_burst = noise(:brown).filter(:lowpass, cutoff: 140, quality: 0.7) * adsr(0.002, 0.09, 0, 0.05, trigger: trig, curve: 30)
    head = trig.resonate(:membrane, tune, glide: 5, glide_time: 0.18, decay: decay, normalize: true)
    (noise_burst * burst + head * 0.5).softclip(0.6, 0.98).pan(0)
  end

  # An FM bell piano: per note (six voices) a sine carrier whose frequency
  # a sine two octaves up modulates by up to +index+ Hz, the index falling
  # over 0.35 s to 5%; a sine an octave up at +octave+; the level decaying
  # over +decay+ seconds, +release+ after the key.
  def self.fm_bell_piano(midi, index: 900.0, octave: 0.15, decay: 1.4, release: 0.9)
    synth(midi, voices: 6) { |v|
      strike = v.env(0.001, 0.35, 0.05, 0.4)
      (v.hz.fm(v.hz.transpose(24).sine * strike * index).sine + v.hz.transpose(12).sine.at(octave)) * v.amp_env(0.002, decay, 0.0, release)
    }
  end

  # A sine sub: one voice, a sine under an amplitude ADSR (+attack+,
  # +decay+, +sustain+, +release+), plus +saw+ of a saw through a dark lp4
  # (300 Hz) and the dnb sub's harmonics (+h2+ and +h3+, the 2nd and 3rd
  # harmonic levels, off by default; MB::Sound.sub_harmonics, its RMS kept
  # by sub_harmonics_gain) so it carries on small speakers.  The
  # oscillators run free (Tone#free): a note that takes over a sounding one
  # (touching notes in one voice) keeps their phase, where restarting it
  # jumped to zero, a click (library-tune-1; the maintainer: "there's a
  # click on note-on that's annoying when the oscillator phase jumps").
  def self.sine_sub(midi, attack: 0.004, decay: 0.2, sustain: 0.9, release: 0.08, saw: 0.0, h2: 0.0, h3: 0.0)
    synth(midi, voices: 1) { |v|
      pitch = v.hz
      tone = pitch.sine.free + pitch.saw.free.lp4(300, resonance: 0.1) * saw
      (tone + sub_harmonics(pitch, h2, h3, free: true)) * sub_harmonics_gain(h2, h3) * v.amp_env(attack, decay, sustain, release)
    }
  end

  # A low fifth pad: per note (eight voices) a saw and a saw a little under a
  # fifth below (+fifth+ semitones, +fifth_level+), each starting at a
  # random phase, through lp4 (+resonance+) at +cutoff+ Hz at C4,
  # keytracked by +keytrack+ (1: an octave per octave), under a slow ADSR
  # whose level follows the velocity by +vel_sens+.  The values were fitted
  # by ear and measurement to a recording of a hardware synth pad.  Dry: the
  # recording's chorus and autopan are #chorus_autopan.
  def self.low_fifth_pad(midi, cutoff: 669.4, fifth: -6.9932, fifth_level: 0.9448, keytrack: 0.8095, resonance: 0.3036,
                     attack: 1.2774, decay: 5.3205, sustain: 0.8794, release: 5.6244, vel_sens: 0.8455)
    synth(midi, voices: 8) { |v|
      f = v.hz
      a = f.saw.rnd
      b = f.transpose(fifth).saw.rnd * fifth_level
      cut = cutoff * 2 ** ((v.number - 60) / 12.0 * keytrack)
      amp = v.env(attack, decay, sustain, release, gm: false).no_velocity * (v.velocity * vel_sens + (1 - vel_sens))
      (a + b).lp4(cut, resonance: resonance) * amp * 0.5
    }
  end

  # A Juno chorus (mode II, +mix+, +rate+ Hz) and an autopan swinging
  # +depth+ (-1..1: the sign sets which side it starts toward) every dotted
  # quarter (an effect; the low fifth pad's).
  def self.chorus_autopan(sig, mix: 0.66, rate: 0.64, depth: -0.648)
    sig.chorus(:juno2, mix: mix, rate: rate).balance(1.n4.dotted.lfo.with_phase(0.0141) * depth, law: :constant_power)
  end

  # +midi+ as one Notes line (a Notes as is, a Clip's #notes, else a new
  # Notes), for the patches that play their notes without a synth.
  def self.song_voice_notes(midi)
    return midi if midi.is_a?(Notes)

    midi.is_a?(Sequence::Clip) ? midi.notes : Notes.new(midi)
  end

  # The init voice's knobs as patch knobs at +values+ (the square pluck's
  # or the strings' settings).
  def self.song_voice_init_knobs(values)
    INIT_KNOBS.to_h { |name, (_default, range, description)| [name, [values.fetch(name), range, description]] }
  end

  # The patches: +:about+ (the preset's description), +:tags+, +:knobs+ ({
  # name => [default, range, description] }: the preset's params),
  # +:origin+ (a key of SONG_VOICE_ORIGINS), +:init+ (the knobs are the
  # init voice's, which names its own Constants), and +:build+, a Proc of
  # the MIDI source and the knobs (named Constants or numbers).
  SONG_VOICES = {
    clean_reese: {
      about: 'A clean Reese: six detuned saws in one gliding voice with no drive, a 2-pole lowpass the mod wheel sweeps ' \
             'from 83 Hz to 3.9 kHz, nearly mono; dry (bass_echo_bus is the bus it played through)',
      tags: %i[bass mono dnb],
      origin: :converted,
      knobs: {
        cutoff: [83.0, 20.0..2000.0, 'Lowpass cutoff in Hz with the mod wheel (CC 1) down'],
        sweep: [5.554, 0.0..8.0, 'Octaves the mod wheel opens the cutoff (5.55: 83 Hz to 3.9 kHz)'],
        glide: [0.035, 0.001..1.0, 'Glide time in seconds into a note that overlaps or touches the last one'],
      },
      build: ->(midi, k) { clean_reese(midi, cutoff: k[:cutoff], sweep: k[:sweep], glide: k[:glide]) },
    },
    square_pluck: {
      about: 'A square pluck: two square waves 7 cents apart decaying to nothing in about a second and a half through ' \
             'a gentle four-pole; dry (dotted_ping_pong is the echo it played through)',
      tags: %i[pluck lead square],
      origin: :converted,
      init: true,
      knobs: song_voice_init_knobs(SQUARE_PLUCK_INIT),
      build: ->(midi, k) { square_pluck(midi, **k.slice(*INIT_KNOBS.keys)) },
    },
    plain_strings: {
      about: 'Plain strings: two saws 9 cents apart, a slow attack, a gentle filter envelope, and a long release, with ' \
             'no chorus or reverb of their own',
      tags: %i[strings pad saw],
      origin: :converted,
      init: true,
      knobs: song_voice_init_knobs(PLAIN_STRINGS_INIT),
      build: ->(midi, k) { plain_strings(midi, **k.slice(*INIT_KNOBS.keys)) },
    },
    braam: {
      about: 'A braam: five detuned saws and a sine an octave down through a resonant lowpass opening over each note, ' \
             'softclipped, slow to swell and to fade; dry (it played in the stadium reverb at mix 0.35)',
      tags: %i[film brass saw swell],
      origin: :odile,
      knobs: {
        cutoff: [180.0, 40.0..2000.0, 'Lowpass cutoff in Hz before the filter envelope'],
        sweep: [3.5, 0.0..6.0, 'Octaves the filter envelope opens the cutoff'],
        resonance: [0.35, 0.0..1.0, 'lp4 resonance 0..1'],
        detune: [0.25, 0.0..1.0, 'Unison detune of the five saws (0..1)'],
        saw: [1.6, 0.0..4.0, 'Level of the filtered saws into the softclipper'],
        sub: [0.6, 0.0..2.0, 'Level of the sine an octave down into the softclipper'],
        drive: [1.0, 0.25..8.0, 'Gain of the saws and the sine into the softclipper'],
        fattack: [0.08, 0.001..10.0, 'Filter envelope attack in seconds'],
        fdecay: [1.2, 0.01..10.0, 'Filter envelope decay in seconds'],
        fsustain: [0.35, 0.0..1.0, 'Filter envelope sustain level 0..1'],
        frelease: [1.5, 0.01..10.0, 'Filter envelope release in seconds'],
        attack: [0.03, 0.001..10.0, 'Amplitude attack in seconds'],
        decay: [2.0, 0.01..10.0, 'Amplitude decay in seconds'],
        sustain: [0.6, 0.0..1.0, 'Amplitude sustain level 0..1'],
        release: [1.8, 0.01..10.0, 'Amplitude release in seconds'],
      },
      build: ->(midi, k) { braam(midi, **k) },
    },
    pulse_bass: {
      about: 'A pulse bass: a narrow pulse through a resonant four-pole with a short filter envelope and a dotted-eighth ' \
             'decay, one line, no sub',
      tags: %i[bass house mono pulse],
      origin: :munro,
      knobs: {
        cutoff: [160.0, 30.0..4000.0, 'lp4 cutoff in Hz under the filter envelope'],
        fenv: [1400.0, 0.0..8000.0, 'Filter envelope depth in Hz'],
        reso: [0.3, 0.0..1.0, 'lp4 resonance 0..1'],
      },
      build: ->(midi, k) { pulse_bass(midi, cutoff: k[:cutoff], fenv: k[:fenv], reso: k[:reso]) },
    },
    membrane_thud: {
      about: 'A membrane thud: a drum head gliding down onto 46 Hz under a burst of dark noise, softclipped: a deep ' \
             'kick or an 808-like boom; the note\'s pitch is ignored',
      tags: %i[drum kick thud low],
      origin: :kaede,
      knobs: {
        tune: [46.0, 20.0..200.0, 'Drum head frequency in Hz (after the glide)'],
        burst: [1.4, 0.0..4.0, 'Level of a 90 ms burst of dark noise under the head (0: the plain head)'],
        decay: [1.4, 0.1..8.0, 'Drum head decay in seconds'],
      },
      build: ->(midi, k) { membrane_thud(midi, tune: k[:tune], burst: k[:burst], decay: k[:decay]) },
    },
    fm_bell_piano: {
      about: 'An FM bell piano: two-operator FM with a modulator two octaves up whose bright strike falls away in a third ' \
             'of a second, a quiet sine an octave up, a decay of about a second and a half',
      tags: %i[keys fm bright],
      origin: :nev,
      knobs: {
        index: [900.0, 0.0..4000.0, 'FM depth at the strike in Hz'],
        octave: [0.15, 0.0..1.0, 'Level of the sine an octave up'],
        decay: [1.4, 0.05..8.0, 'Amplitude decay in seconds'],
        release: [0.9, 0.01..8.0, 'Amplitude release in seconds'],
      },
      build: ->(midi, k) { fm_bell_piano(midi, index: k[:index], octave: k[:octave], decay: k[:decay], release: k[:release]) },
    },
    sine_sub: {
      about: 'A sine sub: one voice, a sine under an amplitude envelope, with a dark saw and 2nd and 3rd harmonics to ' \
             'add (off by default) so it carries on small speakers',
      tags: %i[bass sub mono sine],
      origin: :subs,
      knobs: {
        attack: [0.004, 0.001..2.0, 'Attack in seconds'],
        decay: [0.2, 0.01..4.0, 'Decay in seconds'],
        sustain: [0.9, 0.0..1.0, 'Sustain level 0..1'],
        release: [0.08, 0.005..4.0, 'Release in seconds'],
        saw: [0.0, 0.0..1.0, 'Level of a saw through a 300 Hz four-pole under the sine'],
        h2: [0.0, 0.0..1.0, '2nd harmonic level (the dnb sub uses 0.2)'],
        h3: [0.0, 0.0..1.0, '3rd harmonic level (the dnb sub uses 0.1)'],
      },
      build: ->(midi, k) { sine_sub(midi, **k) },
    },
    low_fifth_pad: {
      about: 'A low fifth pad: a saw and a saw a fifth below through a resonant four-pole, keytracked, swelling in over a ' \
             'second and releasing over five, velocity-shaded; dry (it was played through chorus_autopan)',
      tags: %i[pad saw soft],
      origin: :fitted,
      knobs: {
        cutoff: [669.4, 40.0..8000.0, 'lp4 cutoff in Hz at C4'],
        fifth: [-6.9932, -7.15..-6.85, 'Second saw in semitones (a hair under a fifth below)'],
        fifth_level: [0.9448, 0.0..1.5, 'Second saw level'],
        keytrack: [0.8095, 0.0..1.0, 'Cutoff keytracking (1: an octave per octave)'],
        resonance: [0.3036, 0.0..0.9, 'lp4 resonance 0..1'],
        attack: [1.2774, 0.01..4.0, 'Attack in seconds'],
        decay: [5.3205, 0.05..8.0, 'Decay in seconds'],
        sustain: [0.8794, 0.0..1.0, 'Sustain level 0..1'],
        release: [5.6244, 0.2..10.0, 'Release in seconds'],
        vel_sens: [0.8455, 0.0..1.0, 'How much the level follows velocity'],
      },
      build: ->(midi, k) { low_fifth_pad(midi, **k) },
    },
  }.freeze

  # The effects the song voices played through, as library effect presets
  # (bin/save_presets.rb's LIBRARY_PRESET_EFFECTS): +:about+, +:origin+,
  # +:channels+ (of the input a saved document is built on), +:params+ ({
  # name => [default, range, description] }), +:build+ (the input and the
  # params; bin/save_presets.rb adds the instrument's library trim where
  # +:trim+ names the instrument).  The braam played through a library
  # reverb (L.fx.stadium at mix 0.35), so it needs none of its own.
  SONG_VOICE_EFFECTS = {
    bass_echo_bus: {
      about: 'A bass bus: a fast compressor, two tempo echoes of the mono signal panned apart (a quarter left, 15/16 of ' \
             'a quarter right), the side highpassed at 500 Hz; built for the clean Reese',
      origin: :converted,
      channels: 2,
      trim: :clean_reese,
      params: {
        drive: [1.0, 0.0..4.0, 'Gain into the compressor: how hard it works (the song\'s volume curve drove it)'],
        echo: [1.0, 0.0..4.0, 'Echo level (1: both taps about -14 dB)'],
      },
      build: ->(sig, k, trim: 0.0) { bass_echo_bus(sig, drive: k[:drive], echo: k[:echo], trim: trim) },
    },
    dotted_ping_pong: {
      about: 'A ping-pong echo of three eighths a hop, the first repeat on the right; built for the square pluck',
      origin: :converted,
      channels: 1,
      params: {
        wet: [0.7943, 0.0..1.0, 'Echo level over the dry signal'],
        feedback: [0.66, 0.0..0.95, 'Echo feedback'],
      },
      build: ->(sig, k, trim: 0.0) { dotted_ping_pong(sig, wet: k[:wet], feedback: k[:feedback]) },
    },
    chorus_autopan: {
      about: 'A Juno chorus (mode II) and an autopan swinging every dotted quarter; built for the low fifth pad',
      origin: :fitted,
      channels: 1,
      params: {
        mix: [0.66, 0.0..1.0, 'Chorus mix'],
        rate: [0.64, 0.05..8.0, 'Chorus rate in Hz'],
        depth: [-0.648, -1.0..1.0, 'Autopan depth (the sign sets the side it starts toward)'],
      },
      build: ->(sig, k, trim: 0.0) { chorus_autopan(sig, mix: k[:mix], rate: k[:rate], depth: k[:depth]) },
    },
  }.freeze

  # Effect +name+ (a SONG_VOICE_EFFECTS name) on +sig+, its params from
  # +params+ (numbers become Constants named after the param), less the
  # instrument's library level +trim+ (dB) where the effect takes one.
  def self.song_voice_effect(sig, name, trim: 0.0, **params)
    e = SONG_VOICE_EFFECTS.fetch(name) { raise ArgumentError, "Unknown song voice effect #{name.inspect} (#{SONG_VOICE_EFFECTS.keys.join(', ')})" }
    extra = params.keys - e[:params].keys
    raise ArgumentError, "Song voice effect #{name} has no param #{extra.map(&:inspect).join(', ')} (#{e[:params].keys.join(', ')})" unless extra.empty?

    k = e[:params].to_h { |n, (default, _range, _description)|
      value = params[n].nil? ? default : params[n]
      [n, value.is_a?(Numeric) ? value.to_f.constant.named(n.to_s) : value]
    }
    e[:build].call(sig, k, trim: trim)
  end

  # Where each group of patches came from, for the documents' metadata.
  SONG_VOICE_ORIGINS = {
    converted: 'A part of one of the maintainer\'s old songs, rebuilt from library pieces when the song\'s project was ' \
               'converted into mb-sound and matched to his own render by ear (2026-11)',
    odile: 'First made by Odile Farrant, a fictional film, trailer, and game sound designer, for her trailer sketch in ' \
           'the persona panel\'s second round (2026-10-18)',
    munro: 'First made by Charlie "Munro" Munro, a fictional Detroit house and techno producer, for his track in the ' \
           'persona panel\'s second round (2026-10-18)',
    kaede: 'First made by Kaede Rowntree, a fictional ambient composer, for her piece in the persona panel\'s second ' \
           'round (2026-10-18)',
    subs: 'The sine subs of the persona panel\'s songs (Kez Volta, Munro, Nev Ashdown, and Odile Farrant, second ' \
          'round, 2026-10-18), as one voice whose knobs reach each; the harmonics are the dnb sub\'s (bin/synths/dnb.rb)',
    fitted: 'Fitted by ear and measurement to a recording of a hardware synth pad in one of the maintainer\'s old ' \
            'songs (2026-11)',
    nev: 'First made by Nev Ashdown, a fictional 90s jungle producer, for his long jungle piece in the persona panel\'s ' \
         'third round (2026-11)',
  }.freeze

  # Patch +patch+ (a SONG_VOICES name) playing +midi+, its knobs from
  # +knobs+ (numbers or nodes; numbers become Constants named after the
  # knob, so a saved document has them as params; the init voice's knobs
  # stay numbers: it names its own Constants).
  def self.song_voice(midi, patch = :clean_reese, **knobs)
    s = SONG_VOICES.fetch(patch) { raise ArgumentError, "Unknown song voice #{patch.inspect} (#{SONG_VOICES.keys.join(', ')})" }
    extra = knobs.keys - s[:knobs].keys
    raise ArgumentError, "Song voice #{patch} has no knob #{extra.map(&:inspect).join(', ')} (#{s[:knobs].keys.join(', ')})" unless extra.empty?

    k = s[:knobs].to_h { |name, (default, _range, _description)|
      value = knobs[name].nil? ? default : knobs[name]
      named = !(s[:init] && INIT_KNOBS.key?(name)) && value.is_a?(Numeric)
      [name, named ? value.to_f.constant.named(name.to_s) : value]
    }
    s[:build].call(midi, k)
  end

  # The description of +patch+ (the preset's).
  def self.song_voices_description(patch)
    "#{(SONG_VOICES[patch.to_sym] || SONG_VOICE_EFFECTS.fetch(patch.to_sym))[:about]}."
  end

  # Where +patch+ came from, for the documents' metadata (`meta: { origin:
  # }`; library listings and help leave it out).
  def self.song_voices_origin(patch = nil)
    s = patch && (SONG_VOICES[patch.to_sym] || SONG_VOICE_EFFECTS[patch.to_sym])
    where = s ? " #{SONG_VOICE_ORIGINS.fetch(s[:origin])}." : ''
    "From bin/synths/song_voices.rb (library-additions-1, 2026-12-12).#{where}"
  end

  if main_script?(__FILE__)
    knob_names = SONG_VOICES.values.flat_map { |s| s[:knobs].keys }.uniq
    synth_script(
      description: ->(p) { song_voices_description(p.patch) },
      origin: ->(p) { song_voices_origin(p.patch) },
      patch: [:clean_reese, Symbol, '-p', 'Patch to play', SONG_VOICES.keys],
      **knob_names.to_h { |n|
        users = SONG_VOICES.keys.select { |name| SONG_VOICES[name][:knobs].key?(n) }
        specs = users.map { |name| SONG_VOICES[name][:knobs][n] }
        lo = specs.map { |s| s[1].begin }.min
        hi = specs.map { |s| s[1].end }.max
        [n, [nil, Float, "#{specs.first[2]} (#{users.map { |name| "#{name} #{SONG_VOICES[name][:knobs][n][0]}" }.join(', ')})", lo..hi]]
      },
    ) { |midi, p|
      s = SONG_VOICES.fetch(p.patch)
      bad = knob_names.reject { |n| p[n].nil? || s[:knobs].key?(n) }
      raise ScriptRunner::InputError, "#{p.patch} has no #{bad.map { |n| "--#{n.to_s.tr('_', '-')}" }.join(', ')} (its knobs: #{s[:knobs].keys.join(', ')})" unless bad.empty?
      song_voice(midi, p.patch, **s[:knobs].keys.to_h { |n| [n, p[n]] })
    }
  end
end
