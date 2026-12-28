#!/usr/bin/env -S RUBY_THREAD_TIMESLICE=10 MB_SOUND_YJIT=1 ruby
# Jungle voices: finished instruments for jungle, liquid drum & bass, and late-90s game music: pads, bells, keys, a stab, leads, a bass (library-pack-1, 2026-12-21).
#
# Each is also a library preset (bin/save_presets.rb saves it with its knobs
# as params, its tags, and its description): `L.inst.NAME`, `track :pad,
# :NAME`, `preset :NAME, midi: clip, cutoff: 900`.  On a track every knob is
# a track knob (:"pad/cutoff").
#
# Patches (-p):
#   dawn_pad        a warm pad whose filter opens slowly while the chord is held
#   string_machine  a divide-down string machine through a three-phase ensemble
#   crystal_pad     a digital pad with a glassy strike over a soft swelling body
#   glass_bell      a clear FM bell on whole-number ratios
#   velvet_keys     an electric piano whose held notes bloom into strings
#   steel_pan       a steel pan, the mod wheel rolling the mallets
#   rave_stab       one key plays a whole rave chord, through an old sampler's output
#   hoover          the rave hoover: swirling pulses diving onto the note
#   fretless_bass   a round fretless bass that says mwah
#
# They are dry: a chorus or an ensemble is part of the sound, an echo or a
# reverb is yours to add (`fx :pad, L.fx.hall`).  All use library nodes
# only.  Velocity and the mod wheel do something on each, and aftertouch on
# all but the glass bell and the steel pan (design/notes/library.md); the louder of its role's two Bench phrases plays
# at the library level, -12 LUFS before the master.
#
# Usage:
#     bin/synths/jungle_voices.rb -p dawn_pad                    # live MIDI
#     bin/synths/jungle_voices.rb -p dawn_pad --attack 1 song.mid out.flac
#
# Snippets (bin/sound.rb):
#     bpm 168
#     play L.inst.dawn_pad.(seq([D3, F3, A3, C4, E4], [Bb2, D3, F3, A3, C4]).n1.legato(0.98))
#     play L.inst.rave_stab.(seq(D3, R, D3, R, R, F3, R, C3).n8, decay: 0.5)     # one key, a whole chord
#     play L.inst.fretless_bass.(seq(D2.n4.d, A2.n8, C3.n4, (~A2).n4), mwah: 0.8)

require 'bundler/setup'
require 'mb-sound'

module MB::Sound
  # The octaves in JUNGLE_VOICES' knobs that a filter's envelope moves its
  # cutoff by, so its cable moves it in pitch (GraphNode#around).
  JUNGLE_VOICE_UNITS = { bloom: 'oct', fenv: 'oct' }.freeze

  # The crystal pad's waves, from round to glassy (harmonic levels).
  CRYSTAL_FRAMES = [
    :sine,
    [1, 0.5, 0.12, 0.2, 0.03, 0.08],
    [0.9, 0.25, 0.5, 0.1, 0.35, 0.05, 0.2, 0.02, 0.12],
    [0.7, 0.5, 0.35, 0.45, 0.3, 0.35, 0.2, 0.25, 0.15, 0.18, 0.1, 0.12, 0.08, 0.1],
  ].freeze

  # A filter cutoff that opens with the playing: +base+ Hz at C4 and a
  # velocity of 0.75 (the default), plus octaves: +keys+ for each octave up
  # the keyboard, +velocity+ from the softest note to the hardest, +wheel+
  # with the mod wheel up, and +touch+ at full aftertouch.
  def self.played_cutoff(v, base, keys: 0.5, velocity: 2.0, wheel: 2.0, touch: 1.5)
    cut = (v.velocity - 0.75).around(v.keytrack.around(base, keys.oct), velocity.oct)
    cut = v.mod.around(cut, wheel.oct) unless wheel == 0
    v.aftertouch.around(cut, touch.oct)
  end

  # The ensemble of the 1970s string machines: +sig+ through three delays
  # around 8 ms, each swept by a slow sine and a fast one at a tenth of its
  # depth, as left, middle, and right.  The fast three are a third of a cycle
  # apart; the slow ones each have a speed of their own, because three alike
  # pulsed the level at a multiple of it, near 4 Hz.  +depth+ scales the
  # sweeps (0: the same delay three times, mono).
  def self.string_ensemble(sig, depth: 1.0)
    left, middle, right = [0.31, 0.43, 0.55].each_with_index.map { |slow, i|
      sweep = slow.hz.lfo.with_phase(i / 3.0) * 2.4 + 6.1.hz.lfo.with_phase(i / 3.0) * 0.24
      sig.delay((sweep * depth + 8.0) * 0.001)
    }
    stereo(left + middle * 0.7, right + middle * 0.7) * 0.6
  end

  # The patches: +:about+ (the preset's description), +:tags+, +:voices+,
  # +:level+ (the output gain), +:knobs+ ({ name => [default, range,
  # description] }: the preset's params), +:build+ (a voice from its Notes
  # lane and the knobs), and +:after+ (what the voices' sum goes through,
  # given the Notes and the knobs too), if any.
  JUNGLE_VOICES = {
    dawn_pad: {
      about: 'A warm pad that opens while it is held: three detuned saws a note spread in stereo through a gentle ' \
             'four-pole, each note\'s filter climbing for a few seconds and settling half way; highpassed at 140 Hz ' \
             'to leave room for a sub, brighter with velocity, the mod wheel, and aftertouch',
      tags: %i[pad warm saw slow jungle],
      voices: 8,
      level: 0.3376,
      knobs: {
        cutoff: [700.0, 100.0..8000.0, 'Lowpass cutoff in Hz at C4 when a note starts'],
        bloom: [2.2, 0.0..4.0, 'Octaves the filter climbs while a note is held'],
        rise: [3.0, 0.1..10.0, 'Seconds the climb takes (then it settles half way over twice as long)'],
        detune: [0.14, 0.0..0.5, 'Detune of the outer saws in semitones'],
        width: [0.8, 0.0..1.0, 'Stereo spread of the saws'],
        attack: [0.5, 0.005..5.0, 'Attack in seconds'],
        release: [1.6, 0.05..8.0, 'Release in seconds'],
      },
      build: ->(v, k) {
        saws = v.hz.unison(3, detune: k[:detune], spread: k[:width], detune_mode: :interp) { |p, _i| p.saw }
        bloom = v.env(k[:rise], k[:rise] * 2, 0.55, k[:release], gm: false).no_velocity
        cut = bloom.around(played_cutoff(v, k[:cutoff], keys: 0.4), k[:bloom])
        saws.lp4(cut, resonance: 0.08) * v.env(k[:attack], 2.0, 0.85, k[:release], gm: false)
      },
      after: ->(out, _notes, _k) { out.filter(:highpass, cutoff: 140, quality: 0.7071) },
    },

    string_machine: {
      about: 'A string machine: a saw and its octave a note, like the divide-down string synths of the 1970s, through an ' \
             'ensemble (three short delays, each swept slowly at its own speed and fast in step) that turns ' \
             'them into a wide section; brighter with velocity, the mod wheel, and aftertouch',
      tags: %i[strings pad ensemble saw analog],
      voices: 8,
      level: 0.4097,
      knobs: {
        octave: [0.5, 0.0..1.0, 'The upper octave\'s level (the lower one falls to half as it rises)'],
        ensemble: [1.0, 0.0..1.5, 'Depth of the ensemble\'s sweeps (0: one plain, mono voice)'],
        cutoff: [4500.0, 300.0..14000.0, 'Lowpass cutoff in Hz at C4'],
        attack: [0.12, 0.002..4.0, 'Attack in seconds'],
        release: [0.7, 0.02..8.0, 'Release in seconds'],
      },
      build: ->(v, k) {
        # (free: one bank of dividers runs all the time, so notes never restart a phase)
        saws = v.hz.saw.free * (1 - k[:octave] * 0.5) + v.hz.transpose(12).saw.free * k[:octave]
        cut = played_cutoff(v, k[:cutoff], keys: 0.3, wheel: 1.5, touch: 1.0)
        saws.lp4(cut, resonance: 0.0) * v.env(k[:attack], 0, 1, k[:release], gm: false)
      },
      after: ->(out, _notes, k) { string_ensemble(out.filter(:highpass, cutoff: 190, quality: 0.6), depth: k[:ensemble]) },
    },

    crystal_pad: {
      about: 'A late-90s digital pad in two halves: a glassy FM chime and a puff of tuned air at the strike, and a soft ' \
             'wavetable body that swells in under them, wide in stereo; harder notes chime more, and the mod wheel and ' \
             'aftertouch move the body from round to glassy',
      tags: %i[pad digital glassy wavetable soft],
      voices: 8,
      level: 0.4132,
      knobs: {
        chime: [0.5, 0.0..1.0, 'Level of the chime at the strike'],
        air: [0.25, 0.0..1.0, 'Level of the breath around the strike (noise tuned a twelfth up)'],
        color: [0.3, 0.0..1.0, 'The body\'s wave: 0 round, 1 glassy'],
        width: [0.6, 0.0..1.0, 'Stereo width of the body'],
        attack: [0.3, 0.005..5.0, 'Seconds the body takes to swell in (the chime is always quick)'],
        release: [1.8, 0.05..8.0, 'Release in seconds'],
      },
      build: ->(v, k) {
        table = wavetable_of(*CRYSTAL_FRAMES, normalize: :loudness)
        scan = (k[:color] + (v.velocity - 0.75) * 0.3 + v.mod * 0.5 + v.aftertouch * 0.4).aclip(0, 1)
        low, high = [-0.06, 0.06].map { |st| v.hz.transpose(st).wavetable(table, scan: scan) }
        # (the glass goes first and leaves the chime's own sine, which fades
        # into the body; the air is gone sooner still)
        strike = v.env(0.002, 0.77, 0, 0.38, gm: false)
        glass = v.env(0.002, 0.54, 0, 0.26, gm: false)
        puff = v.env(0.002, 0.51, 0, 0.26, gm: false)
        chime = v.hz.transpose(12).sine.pm((v.hz.transpose(31).sine * glass * 1.48).radians) * k[:chime] * 0.4
        air = noise.filter(:bandpass, cutoff: (v.freq * 3).aclip(20, 9000), quality: 5) * k[:air] * 4
        body = v.env(k[:attack], 1.5, 0.85, k[:release], gm: false)
        middle = (low + high) * body * 0.32 + chime * strike + air * puff
        side = (low - high) * body * k[:width] * 0.32
        stereo(middle + side, middle - side)
      },
      after: ->(out, _notes, _k) { out.filter(:highpass, cutoff: 110, quality: 0.7071) },
    },

    glass_bell: {
      about: 'A clear glass bell: a sine phase-modulated at three times its pitch, so the strike is hollow and glassy but ' \
             'in tune, falling to a pure tone, with a short tick on top and a shimmer two octaves up beating slowly ' \
             'across the stereo field; harder notes and the mod wheel are brighter',
      tags: %i[keys fm bright clear],
      voices: 8,
      level: 0.2923,
      knobs: {
        bright: [1.4, 0.0..5.0, 'Modulation index in radians at the strike (velocity scales it)'],
        tick: [0.35, 0.0..1.0, 'Level of the tick, a 50 ms sine near seven times the pitch'],
        shimmer: [0.3, 0.0..1.0, 'Level of the two sines two octaves up'],
        width: [0.7, 0.0..1.0, 'How far apart the shimmer\'s two sines sit'],
        decay: [3.2, 0.1..12.0, 'Decay in seconds at C4 (shorter up the keys)'],
        release: [1.2, 0.02..8.0, 'Release in seconds'],
      },
      build: ->(v, k) {
        keyed = 2**(v.keytrack * -0.5)
        fade = v.env(0, 0.55, 0.06, k[:release], gm: false).no_velocity
        index = k[:bright] * (v.velocity + 0.25) * fade * keyed * (v.mod * 2 + 1)
        body = v.hz.sine.pm(((v.freq * 3).tone.sine * index).radians) * v.env(0.002, k[:decay] * keyed, 0, k[:release], gm: false)
        tick = (v.freq * 7.03).tone.sine * v.env(0.001, 0.05, 0, 0.03, gm: false).no_velocity * v.velocity * k[:tick] * 0.7
        ring = v.env(0.002, k[:decay] * 0.5, 0, k[:release], gm: false) * k[:shimmer] * 0.5
        a, b = [23.97, 24.03].map { |st| v.hz.transpose(st).sine * ring }
        near = 1 - k[:width]
        middle = body + tick
        stereo(middle + a + b * near, middle + b + a * near)
      },
    },

    velvet_keys: {
      about: 'A mellow electric piano with a halo: a soft FM body that barks when played hard, and a quiet string voice an ' \
             'octave up that swells in behind held notes, so chords bloom into a pad; the mod wheel deepens a slow ' \
             'side-to-side tremolo',
      tags: %i[keys electric_piano warm fm soft],
      voices: 8,
      level: 0.3366,
      knobs: {
        bark: [1.6, 0.0..5.0, 'FM index at the strike (velocity squared scales it)'],
        halo: [0.35, 0.0..3.0, 'Level of the strings behind held notes'],
        swell: [1.6, 0.05..6.0, 'Seconds the strings take to swell in'],
        cutoff: [1050.0, 80.0..8000.0, 'The strings\' lowpass cutoff in Hz at C4'],
        decay: [3.5, 0.1..12.0, 'The piano\'s decay in seconds at C4 (shorter up the keys)'],
        release: [0.45, 0.02..6.0, 'Release in seconds (the strings take twice as long)'],
      },
      build: ->(v, k) {
        vel = v.velocity
        keyed = 2**(v.keytrack * -0.5)
        fade = v.env(0.001, 0.6, 0.18, k[:release], gm: false).no_velocity
        body = v.hz.sine.pm((v.hz.sine * (k[:bark] * (vel * vel * 1.3 + 0.15) * fade * keyed)).radians)
        tine = v.hz.transpose(24).sine * v.env(0.001, 0.22, 0, 0.1, gm: false).no_velocity * vel * 0.22
        saws = v.hz.transpose(12).unison(3, detune: 0.12, detune_mode: :interp).saw
        strings = saws.lp4(played_cutoff(v, k[:cutoff], velocity: 0.5, wheel: 0), resonance: 0.05)
        halo = strings * v.env(k[:swell], 0, 1, k[:release] * 2 + 0.2, gm: false) * k[:halo] * 0.5
        (body + tine) * v.env(0.003, k[:decay] * keyed, 0, k[:release], gm: false) + halo
      },
      after: ->(out, notes, _k) {
        # (a sine modulating itself has a DC offset)
        keys = out.filter(:highpass, cutoff: 20, quality: 0.7071)
        sway = 4.3.hz.lfo * (notes.mod * 0.45 + 0.06)
        stereo(keys * (1 - sway), keys * (sway + 1))
      },
    },

    steel_pan: {
      about: 'A steel pan: the note, its octave, and its twelfth, the upper two blooming a moment after the strike as the ' \
             'metal passes its energy up, with a soft tap of tone on a knob, notes placed across the stereo field by key; ' \
             'harder notes ring brighter, and the mod wheel (or roll) keeps the mallets rolling and the note sounding',
      tags: %i[keys percussion sunny metal],
      voices: 8,
      level: 0.3875,
      knobs: {
        bright: [0.6, 0.0..1.0, 'Level of the octave and the partials above it (velocity scales it)'],
        thunk: [0.0, 0.0..1.0, 'Level of the mallet\'s tap, a short tone with no noise in it'],
        roll: [0.0, 0.0..1.0, 'Depth of a mallet roll, 13 strokes a second (the mod wheel adds to it)'],
        width: [0.5, 0.0..1.0, 'How far the keys spread from left (low) to right (high)'],
        decay: [1.6, 0.05..6.0, 'Decay in seconds at C4 (shorter up the keys)'],
        release: [0.5, 0.02..4.0, 'Release in seconds'],
      },
      build: ->(v, k) {
        ring = k[:decay] * 2**(v.keytrack * -0.4)
        push = k[:bright] * (v.velocity * 0.9 + 0.3)
        roll = (k[:roll] + v.mod).aclip(0, 1)
        held = roll * 0.6 # (a rolled note keeps sounding)
        octave = v.env(0.018, ring * 0.75, held, k[:release], gm: false) * push * 1.2
        above = v.env(0.03, ring * 0.55, held, k[:release], gm: false) * push
        pan = v.hz.sine * v.env(0.001, ring, held, k[:release], gm: false) +
          v.hz.transpose(12.05).sine * octave +
          v.hz.transpose(19.06).sine * above * 0.8 +
          v.hz.transpose(24.1).sine * above * 0.7
        knock = v.hz.transpose(17.5).sine * v.env(0.003, 0.035, 0, 0.02, gm: false) * 2.5
        (pan + knock * k[:thunk]).pan((v.keytrack * k[:width] * 0.6).aclip(-1, 1))
      },
      # (every note under the same two hands)
      after: ->(out, notes, k) { out * (1 - (k[:roll] + notes.mod).aclip(0, 1) * 13.hz.ramp.lfo.at(0..0.6)) },
    },

    rave_stab: {
      about: 'A rave stab: every key plays a whole chord, moved in parallel like a sampled one, from a bare fifth through ' \
             'minor and minor seventh to minor ninth on a knob, its saws snapping shut through a resonant four-pole and ' \
             'then an old sampler\'s 16 kHz output; velocity, the mod wheel, and aftertouch open it',
      tags: %i[hook rave chord saw],
      voices: 4,
      level: 1.4565,
      knobs: {
        chord: [0.66, 0.0..1.0, 'The chord: 0 a fifth, 0.33 minor, 0.66 minor seventh, 1 minor ninth (notes fade in between)'],
        cutoff: [1100.0, 80.0..8000.0, 'Lowpass cutoff in Hz at C4 once the envelope has fallen'],
        reso: [0.2, 0.0..0.8, 'Resonance 0..1'],
        fenv: [2.0, 0.0..5.0, 'Octaves the envelope opens the filter at the strike'],
        decay: [0.35, 0.02..4.0, 'Seconds the filter takes to close (the level falls to half over twice as long)'],
        release: [0.12, 0.01..3.0, 'Release in seconds'],
        grit: [0.35, 0.0..1.0, 'How much of the sound plays at 16 kHz, aliasing like an old sampler'],
      },
      build: ->(v, k) {
        third, seventh, ninth = 3.times.map { |i| (k[:chord] * 3 - i).aclip(0, 1) }
        # (hundredths of a semitone off, as a chord played on a real synth was)
        saws = [[0, 1.0], [0.1, 0.8], [7.03, 0.8], [2.97, third * 0.8], [10.04, seventh * 0.75], [13.95, ninth * 0.7]]
          .map { |st, level| v.hz.transpose(st).saw * level }.sum
        snap = v.env(0.001, k[:decay], 0, k[:release], gm: false).no_velocity
        cut = snap.around(played_cutoff(v, k[:cutoff]), k[:fenv])
        ((saws + v.hz.transpose(12).square * 0.4) * 0.3).lp4(cut, resonance: k[:reso]) *
          v.env(0.001, k[:decay] * 2, 0.45, k[:release], gm: false)
      },
      after: ->(out, _notes, k) { out.filter(:highpass, cutoff: 130, quality: 0.7071).decimate(16_000, mix: k[:grit]) },
    },

    hoover: {
      about: 'A rave hoover: two pulses an octave apart whose widths swirl on fast LFOs, a saw, and a square two octaves ' \
             'down, diving onto each note and sliding between held ones, through a wide chorus; one voice, brighter ' \
             'with velocity, the mod wheel spinning the swirl faster',
      tags: %i[lead rave pwm mono chorus],
      voices: 1,
      level: 0.5254,
      knobs: {
        dive: [3.0, -24.0..24.0, 'Semitones above the note each strike starts (below 0: it climbs up to the note)'],
        fall: [0.06, 0.01..2.0, 'Seconds the pitch takes to land, in a straight line'],
        dark: [0.0, 0.0..1.0, 'How far the filter closes for the dive, open again half way down (0: open, a brighter front)'],
        swirl: [0.6, 0.0..1.0, 'How far the LFOs move the pulse widths'],
        cutoff: [5000.0, 200.0..16000.0, 'Lowpass cutoff in Hz at C4'],
        glide: [0.07, 0.0..1.0, 'Glide between overlapping notes in seconds'],
        attack: [0.012, 0.001..2.0, 'Attack in seconds'],
        release: [0.25, 0.01..4.0, 'Release in seconds'],
      },
      build: ->(v, k) {
        # (straight: a curved fall spent most of its semitones in 20 ms, a chirp)
        dive = v.env(0, k[:fall], 0, 0.05, gm: false, curve: :linear).no_velocity * k[:dive]
        f = v.hz.glide(k[:glide]).transpose(dive)
        rate = v.mod.around(3.7.hz, 1.5.oct)
        depth = k[:swirl] * 0.42
        upper = f.square.pwm(rate.tone.sine.lfo * depth + 0.5).free
        lower = f.transpose(-11.93).square.pwm((rate * 0.77).tone.sine.lfo.with_phase(0.35) * depth + 0.5).free
        oscs = (upper + lower) * 0.8 + f.transpose(0.11).saw.free * 0.7 + f.transpose(-24.05).square.free * 0.35
        shut = v.env(0, k[:fall] * 0.53, 0, 0.05, gm: false, curve: :linear).no_velocity * k[:dark] * -2.5
        (oscs * 0.35).lp4(shut.around(played_cutoff(v, k[:cutoff], keys: 0.3, wheel: 0), 1.oct), resonance: 0.12) *
          v.env(k[:attack], 0.4, 0.85, k[:release], gm: false)
      },
      after: ->(out, _notes, _k) { out.filter(:highpass, cutoff: 90, quality: 0.7071).chorus(:juno2) },
    },

    fretless_bass: {
      about: 'A round fretless bass: a saw and a triangle through a four-pole that opens with the pluck and closes ' \
             'slowly (the mwah of a fretless), over a clean sine at the note that keeps the low end ' \
             'steady; one mono voice that slides between overlapping notes (hammer: fingers instead), the mod wheel a slow finger vibrato',
      tags: %i[bass mono round fretless warm],
      voices: 1,
      level: 0.3737, # (3 dB down since every note of a plain line plucks)
      knobs: {
        cutoff: [600.0, 60.0..5000.0, 'Lowpass cutoff in Hz at C4 before the pluck and the mwah'],
        mwah: [0.6, 0.0..1.0, 'How far it opens for the slow close (0: a plain plucked bass)'],
        sub: [0.5, 0.0..1.0, 'Level of the sine at the note, which the filter leaves alone'],
        glide: [0.06, 0.0..0.6, 'Slide between overlapping notes in seconds'],
        decay: [2.5, 0.05..10.0, 'Seconds a held note takes to settle to half'],
        release: [0.12, 0.01..2.0, 'Release in seconds'],
        hammer: [0.0, 0.0..1.0, 'Joined notes: 0 slides to them, 1 puts a finger down on the way up and pulls it off on the way down'],
      },
      build: ->(v, k) {
        # A joined note's finger (hammer: at 1; estimates by ear where no source
        # is named).  Its pitch is there in 3 ms: a hammered or pulled note's
        # jumps within 10 ms, with hardly a change in level, where a pluck
        # stops the string for 20 to 50 (Reboursière et al., NIME 2012).
        # (step: how many semitones each sample is from the last)
        step = v.number.derivative(per: :sample)
        joined = 0 ** v.trigger(legato: true) # (0 on the sample of a strike, else 1)
        down = (step / 128).ceil * joined # an impulse where a finger comes down on a held string
        off = (step / -128).ceil * joined # ... and where one comes off
        f = v.hz.glide(k[:glide] * (1 - k[:hammer]) + k[:hammer] * 0.003).vibrato(4.6, depth: v.mod * 0.35)
        # down: a soft knock on the board, and a duller note until the next
        knock = down.ping(140, decay: 0.09) * 0.25 + down.ping(720, decay: 0.02) * 0.12
        dull = down.sample_hold(0 ** (joined * 0 ** (step * step)))
        # off: the finger plucks the lower note lightly, half as wide as a strike
        pull = off.integral(per: :sample, leak: 0.05) # (1, falling to a third in 50 ms)
        pluck = v.env(0.001, 0.08, 0, 0.05, gm: false).no_velocity
        mwah = v.env(0.02, 0.7, 0.1, k[:release], gm: false, curve: [-24, 24, 24]).no_velocity
        cut = (pull * 1.25 - dull * 0.5).around(played_cutoff(v, k[:cutoff], keys: 0.5, wheel: 0), k[:hammer], curve: :pitch)
        cut = mwah.around(pluck.around(cut, 2.5.oct), k[:mwah] * 2.4, curve: :pitch)
        # (free: a note taking over a sounding one keeps the phase, no click)
        strings = (f.saw.free * 0.6 + f.triangle.free * 0.5).lp4(cut, resonance: k[:mwah] * 0.15)
        body = strings * (k[:mwah] * 0.25 + 1) + f.sine.free * k[:sub] + knock * k[:hammer]
        body * (pull * k[:hammer] * 0.3 + 1) * v.env(0.004, k[:decay], 0.5, k[:release], gm: false)
      },
    },
  }.freeze

  # Patch +patch+ (a JUNGLE_VOICES name) playing +midi+ (Notes, a Clip, a
  # MIDI file, or a Stream), its knobs from +knobs+ (numbers or nodes;
  # numbers become Constants named after the knob, so a saved document has
  # them as params).  +voices+ overrides the patch's polyphony.
  def self.jungle_voice(midi, patch = :dawn_pad, voices: nil, **knobs)
    s = JUNGLE_VOICES.fetch(patch) { raise ArgumentError, "Unknown jungle voice #{patch.inspect} (#{JUNGLE_VOICES.keys.join(', ')})" }
    extra = knobs.keys - s[:knobs].keys
    raise ArgumentError, "Jungle voice #{patch} has no knob #{extra.map(&:inspect).join(', ')} (#{s[:knobs].keys.join(', ')})" unless extra.empty?

    k = s[:knobs].to_h { |name, (default, _range, _description)|
      value = knobs[name].nil? ? default : knobs[name]
      [name, value.is_a?(Numeric) ? value.to_f.constant(unit: JUNGLE_VOICE_UNITS[name]).named(name.to_s) : value]
    }
    # (one Notes for the voices and the wheel after them, so a saved
    # document reads the wheel from any MIDI source it is given)
    notes = Notes.new(midi)
    out = synth(notes, voices: voices || s[:voices]) { |v| s[:build].call(v, k) }
    out = s[:after].call(out, notes, k) if s[:after]
    out * s[:level]
  end

  # The description of +patch+ (the preset's).
  def self.jungle_voices_description(patch)
    "#{JUNGLE_VOICES.fetch(patch)[:about]}."
  end

  # Where the voices came from, for the documents' metadata (`meta: {
  # origin: }`; library listings and help leave it out).
  def self.jungle_voices_origin(_patch = nil)
    'From bin/synths/jungle_voices.rb, library-pack-1, 2026-12-21.'
  end

  if main_script?(__FILE__)
    knob_names = JUNGLE_VOICES.values.flat_map { |s| s[:knobs].keys }.uniq
    synth_script(
      description: ->(p) { jungle_voices_description(p.patch) },
      origin: method(:jungle_voices_origin),
      patch: [:dawn_pad, Symbol, '-p', 'Patch to play', JUNGLE_VOICES.keys],
      voices: [nil, Integer, 'Voices (default: the patch\'s)', 1..16],
      **knob_names.to_h { |n|
        users = JUNGLE_VOICES.select { |_, s| s[:knobs].key?(n) }.transform_values { |s| s[:knobs][n] }
        lo = users.values.map { |k| k[1].begin }.min
        hi = users.values.map { |k| k[1].end }.max
        [n, [nil, Float, "#{users.values.first[2]} (#{users.map { |name, k| "#{name} #{k[0]}" }.join(', ')})", lo..hi]]
      },
    ) { |midi, p|
      s = JUNGLE_VOICES.fetch(p.patch)
      bad = knob_names.reject { |n| p[n].nil? || s[:knobs].key?(n) }
      raise ScriptRunner::InputError, "#{p.patch} has no #{bad.map { |n| "--#{n.to_s.tr('_', '-')}" }.join(', ')} (its knobs: #{s[:knobs].keys.join(', ')})" unless bad.empty?

      jungle_voice(midi, p.patch, voices: p.voices, **s[:knobs].keys.to_h { |n| [n, p[n]] })
    }
  end
end
