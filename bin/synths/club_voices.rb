#!/usr/bin/env -S RUBY_THREAD_TIMESLICE=10 MB_SOUND_YJIT=1 ruby
# Club voices: finished, playable instruments for house, techno, and garage,
# from library nodes only.  Each patch is also a library preset
# (bin/save_presets.rb saves it with its knobs as params), so
# `track :bass, :organ_bass`, `L.inst.organ_bass`, and
# `preset :organ_bass, midi: clip, perc: 1` all play it, and on a track every
# knob is a track knob (:"bass/perc").
#
# Every patch follows velocity in level and brightness, and the mod wheel
# (CC 1) and aftertouch do the same thing, whichever the keyboard sends:
# they open the sound further (on the bleep they bring in vibrato).  Decays
# are to -60 dB, so a note seems about a third as long as its decay knob
# says.  The one-voice patches glide between touching notes, without
# restarting their oscillators.
#
# Patches (-p):
#   organ_bass   drawbars through a lowpass, a twelfth pinging at the strike
#                and a key click; low for bass lines, higher for stabs
#   garage_bass  a hollow FM warp over a clean sine sub, one voice with
#                glide: short 2-step lines, and long bending ones
#   log_drum     a wooden knock falling onto a clipped low sine: a bass line
#                played on a drum
#   rumble       one held low note rolls in sixteenths and gets out of the
#                way of a kick on every beat, in time with the tempo
#   house_piano  a bright, hard, squeezed piano for chords that push
#   chord_stab   one key plays a four-note chord (minor seventh; two knobs
#                pick others), a filtered stab to move in parallel
#   dub_chord    a chord through a wandering band into its own dark echoes
#   hypno_pluck  an FM pluck whose brightness and length swing in 5 and 7
#                sixteenths: one repeated note keeps changing
#   bleep        a pure tone that drops onto each note, sine to square, with
#                an echo: one voice
#   clang        tuned metal percussion: every key another hit, soft ones
#                short and dull, hard ones long and bright
#
# Usage:
#     bin/synths/club_voices.rb -p organ_bass                       # live MIDI
#     bin/synths/club_voices.rb -p organ_bass --perc 1 song.mid bass.flac
#
# Snippets (bin/sound.rb):
#     bpm 126
#     track :bass, seq(C2, R, C2, Eb2, R, C2, R, Bb1).n16.loop, :organ_bass; bg :bass
#     turn :"bass/cutoff", 300 => 5000, 8.bars

require 'bundler/setup'
require 'mb-sound'

module MB::Sound
  # Knob options for times and frequencies: a turn moves them by ratio.
  CLUB_HZ = { curve: :exp, unit: 'Hz' }.freeze
  CLUB_SECONDS = { curve: :exp, unit: 's' }.freeze
  CLUB_RATIO = { curve: :exp }.freeze

  # The hand on the sound: the mod wheel plus aftertouch of either kind,
  # 0..1, for the voice +v+ (a Notes).
  def self.club_hand(v)
    (v.cc(1) + v.aftertouch).aclip(0, 1)
  end

  # The level that keeps a clipper's +drive+ from being a volume knob: 1 at
  # the patch's +home+ drive, about half the drive's dB taken back off it.
  def self.club_makeup(drive, home)
    (drive * (1.0 / home)) ** -0.5
  end

  # organ_bass's drawbars (harmonics of the note) and its percussion.
  CLUB_ORGAN_BARS = [1.0, 0.85, 0.25, 0.5, 0, 0.28, 0, 0.32, 0, 0.12, 0, 0.14, 0, 0.04, 0, 0.12, 0, 0, 0, 0.05, 0, 0, 0, 0.06].freeze
  CLUB_ORGAN_PING = [0, 0, 1.0, 0, 0, 0.6, 0, 0, 0.3, 0, 0, 0.35].freeze

  # house_piano's frames, from the late, mellow string to a hard strike: a
  # hammer about an eighth of the way along the string (so every eighth
  # harmonic is weak), the upper harmonics dying first.  The signs scatter
  # the harmonics' phases, so a chord isn't one tall spike.
  CLUB_PIANO_FRAMES = [4.0, 2.2, 1.2, 0.55, 0.15].map { |age|
    (1..36).map { |n|
      sign = (n * (n - 1) / 2 % 5) < 2 ? -1 : 1
      (sign * (Math.sin(Math::PI * n / 7.7).abs + 0.04) * (n == 1 ? 1.1 : 1.5) * Math.exp(-age * (n - 1) * 0.16) / n**0.45).round(4)
    }.freeze
  }.freeze

  # The patches: +:about+ (the preset's description), +:tags+, +:knobs+ ({
  # name => [default, range, description, options] }: the preset's params;
  # the options are a Param's, such as its curve), and +:build+, a Proc of
  # the MIDI source and the knobs (named Constants or nodes).
  CLUB_VOICES = {
    organ_bass: {
      about: 'An organ bass: drawbars through a lowpass, the twelfth pinging at the strike, a key click, a soft clip; ' \
             'four voices, so it plays bass lines low down and organ stabs higher up',
      tags: %i[bass organ house garage],
      knobs: {
        cutoff: [1500.0, 150.0..9000.0, 'Lowpass at C2 before the strike opens it (follows the keys by half)', CLUB_HZ],
        perc: [0.7, 0.0..1.5, 'Percussion: the twelfth pinging at the strike'],
        click: [0.35, 0.0..1.0, 'Key click'],
        decay: [0.9, 0.1..5.0, 'Seconds the level takes to fall to its held share', CLUB_SECONDS],
        hold: [0.3, 0.0..1.0, 'Level kept while the key is held: 0 a pluck, 1 an organ'],
        drive: [1.5, 0.5..6.0, 'Gain into the soft clipper', CLUB_RATIO],
      },
      build: ->(midi, k) {
        bars = wavetable_of(CLUB_ORGAN_BARS)
        ping = wavetable_of(CLUB_ORGAN_PING)
        synth(midi, voices: 4) { |v|
          vel = v.velocity
          hand = club_hand(v)
          perc = v.hz.wavetable(ping) * v.env(0.001, 0.3, 0, 0.05, gm: false).sensitivity(0.3..1) * k[:perc]
          click = noise.filter(:bandpass, cutoff: 2400, quality: 0.8) * v.env(0.0005, 0.03, 0, 0.01, gm: false).sensitivity(0..1) * k[:click]
          strike = v.env(0.001, 0.25, 0, 0.05, gm: false).sensitivity(0..1)
          cut = k[:cutoff] * 2 ** ((v.number - 36) / 24.0 + strike * 1.6 + vel * 1.2 - 0.9 + hand * 2)
          amp = v.env(0.002, k[:decay], k[:hold], 0.07, gm: false).sensitivity(0.35..1)
          tone = (v.hz.wavetable(bars) + perc) * 1.1 + click
          (tone.lp4(cut.aclip(40, 16000), resonance: 0.1) * amp * k[:drive] * (hand + 1)).softclip(0.45, 0.95) * club_makeup(k[:drive], 1.5)
        }.softclip(0.95, 1.6) # (a chord's strikes line up: their peaks rounded)
      },
    },

    garage_bass: {
      about: 'A two-step garage bass: sines bent by the octave above them, hollow at first and snarling as the warp ' \
             'goes up, falling after each strike, spread a little above a clean mono sine; one voice, gliding between touching notes',
      tags: %i[bass garage two_step fm],
      knobs: {
        warp: [3.6, 0.0..7.0, 'How far the octave above bends the tone at the strike: round, hollow, snarling'],
        sweep: [0.5, 0.05..3.0, 'Seconds the warp takes to fall', CLUB_SECONDS],
        hold: [0.35, 0.0..1.0, 'Warp kept while the note holds, as a share of the strike\'s'],
        sub: [0.8, 0.0..1.2, 'Level of the clean sine under it'],
        width: [0.4, 0.0..1.0, 'Stereo width above 150 Hz (the sine stays in the middle)'],
        glide: [0.05, 0.0..0.4, 'Glide between touching notes in seconds'],
      },
      build: ->(midi, k) {
        synth(midi, voices: 1, legato: :touching) { |v|
          f = v.hz.glide(k[:glide], legato: true)
          # (free: a note during the last one's release would click with a new phase)
          fall = v.env(0.003, k[:sweep], 0, 0.08, gm: false).sensitivity(0.3..1)
          index = k[:warp] * (k[:hold] + (1 - k[:hold]) * fall) + club_hand(v) * 3
          amp = v.env(0.004, 0.5, 0.8, 0.06, gm: false).sensitivity(0.6..1).legato
          warped = ->(bend) {
            low = f.sine.free.pm((f.transpose(12 + bend).sine.free * index).radians)
            high = f.transpose(12).sine.free.pm((f.transpose(24 - bend).sine.free * index * 0.5).radians)
            low + high * 0.5
          }
          mids = channels(warped.(0.0), warped.(0.07)).width(k[:width]).filter(:highpass, cutoff: 150, quality: 0.7).filter(:lowpass, cutoff: 5200, quality: 0.6)
          sub = f.sine.free * k[:sub] * amp * 0.75
          (mids * amp * 1.1).softclip(0.35, 0.8) * 0.7 + channels(sub, sub)
        }
      },
    },

    log_drum: {
      about: 'A log drum: a hollow wooden knock falling onto a low, softly clipped tone that rings like a drum; ' \
             'a bass line and its percussion in one, one voice, gliding between touching notes',
      tags: %i[bass house pitched wooden],
      knobs: {
        drop: [14.0, 0.0..36.0, 'Semitones the pitch falls onto the note'],
        knock: [0.6, 0.0..1.5, 'Wooden knock at the strike'],
        decay: [1.2, 0.15..5.0, 'Seconds a note rings', CLUB_SECONDS],
        drive: [2.6, 0.5..10.0, 'Gain into the soft clipper: the hollow buzz', CLUB_RATIO],
        cutoff: [2600.0, 150.0..9000.0, 'Lowpass in Hz before the clipper: the knock and the ring, not the buzz', CLUB_HZ],
        glide: [0.07, 0.0..0.5, 'Glide between touching notes in seconds'],
      },
      build: ->(midi, k) {
        synth(midi, voices: 1, legato: :touching) { |v|
          hand = club_hand(v)
          start = v.trigger(legato: true)
          f = v.hz.glide(k[:glide], legato: true)
          falling = f.transpose(v.env(0.0, 0.11, 0, 0.02, gm: false, curve: 40).sensitivity(0.5..1) * k[:drop])
          index = v.env(0.002, 0.3, 0.06, 0.05, gm: false).sensitivity(0..1) * 1.6 + hand * 1.5
          drum = falling.sine.reset(start).pm((falling.transpose(19.02).sine.reset(start) * index).radians)
          knock = f.transpose(31).sine.reset(start) * v.env(0.001, 0.07, 0, 0.01, gm: false).sensitivity(0..1) * k[:knock]
          amp = v.env(0.0015, k[:decay], 0, 0.09, gm: false).sensitivity(0.25..1)
          ((drum + knock).lp4(k[:cutoff] * 2 ** hand, resonance: 0.15) * amp * k[:drive]).softclip(0.35, 0.9) * club_makeup(k[:drive], 2.6)
        }
      },
    },

    rumble: {
      about: 'A techno rumble: hold one low note and it rolls in sixteenths, ducking on every beat to leave room for ' \
             'the kick; a sine and rough noise around the note, driven, then darkened, mono below 130 Hz; one voice',
      tags: %i[bass sub techno rolling],
      knobs: {
        cutoff: [260.0, 60.0..2000.0, 'Lowpass in Hz (velocity and the wheel open it)', CLUB_HZ],
        roll: [0.6, 0.0..1.0, 'Depth of the sixteenths (0: steady)'],
        hole: [0.6, 0.0..1.0, 'How far it ducks on every beat (0: no ducking, 1: silent under the kick)'],
        noise: [0.55, 0.0..1.0, 'Rough noise around the note against the clean sine'],
        drive: [2.0, 0.5..8.0, 'Gain into the soft clipper', CLUB_RATIO],
        release: [0.12, 0.02..2.0, 'Release in seconds', CLUB_SECONDS],
      },
      build: ->(midi, k) {
        # (each rises and falls inside its own step, so nothing jumps)
        beat = 1.n4.lfo.drumramp.at(0..1)
        step = 1.n16.lfo.drumramp.at(0..1)
        duck = 1 - k[:hole] * (1 - (beat * 3.6).aclip(0, 1) * ((1 - beat) * 25).aclip(0, 1))
        roll = 1 - k[:roll] * (1 - (step * 7).aclip(0, 1) * (1 - step) ** 0.7)
        wide = synth(midi, voices: 1, legato: :touching) { |v|
          f = v.hz.glide(0.04, legato: true)
          amp = v.env(0.012, 0.3, 0.9, k[:release], gm: false).sensitivity(0.6..1).legato
          cut = (k[:cutoff] * 2 ** (club_hand(v) * 2.5 + v.velocity - 0.8)).aclip(40, 6000)
          sub = f.sine.reset(v.trigger(legato: true)) * (1 - k[:noise] * 0.4) * 0.8
          side = -> {
            air = noise * k[:noise]
            rough = air.filter(:bandpass, cutoff: f.freq, quality: 9) * 5 + air.filter(:bandpass, cutoff: f.freq * 2, quality: 7) * 4.5 +
                    air.filter(:bandpass, cutoff: f.freq * 3, quality: 6) * 3.5
            ((sub + rough) * k[:drive]).softclip(0.3, 0.9).lp4(cut, resonance: 0.1) * (amp * duck * roll * club_makeup(k[:drive], 2.0))
          }
          channels(side.(), side.())
        }.mid_side
        # (mono_below(130), written out: its one number would show as two
        # settings in the inspector, the call's and the filters')
        side = 2.times.reduce(wide.right) { |x, _| x.filter(:highpass, cutoff: 130, quality: Math.sqrt(0.5)) }
        channels(wide.left, side).from_mid_side
      },
    },

    house_piano: {
      about: 'A house piano: two bright strings a hair apart, a hammer knock, the brightness dying before the note does, ' \
             'squeezed so chords push; harder notes are much brighter; stereo',
      tags: %i[keys piano house bright],
      knobs: {
        bright: [0.55, 0.0..1.0, 'How bright the strike is (velocity and the wheel add more)'],
        hammer: [0.5, 0.0..1.5, 'Hammer knock at the strike'],
        decay: [7.0, 0.5..15.0, 'Seconds the tail takes at C4 (shorter up the keys)', CLUB_SECONDS],
        detune: [0.035, 0.0..0.3, 'Semitones between the left and right strings (0.15 and up: honky)'],
        width: [0.7, 0.0..1.0, 'Stereo width'],
        release: [0.25, 0.03..3.0, 'Seconds the dampers take after the key is let go', CLUB_SECONDS],
      },
      build: ->(midi, k) {
        strings = wavetable_of(*CLUB_PIANO_FRAMES, normalize: nil)
        piano = synth(midi, voices: 8) { |v|
          length = k[:decay] * 2 ** ((60 - v.number) / 24.0)
          drop = v.env(0.0015, length * 0.3, 0, k[:release], gm: false).sensitivity(0.12..1)
          tail = v.env(0.0015, length, 0, k[:release], gm: false).sensitivity(0.12..1)
          amp = drop * 0.6 + tail * 0.4
          age = v.env(0.0005, length * 0.6, 0, k[:release], gm: false).no_velocity
          frame = ((k[:bright] + club_hand(v) * 0.4) * (v.velocity * 0.75 + 0.25) * (age * 0.75 + 0.3) * 1.25).aclip(0, 1)
          knock = noise.filter(:bandpass, cutoff: 1300, quality: 0.6) * v.env(0.0005, 0.05, 0, 0.01, gm: false).sensitivity(0..1) * k[:hammer] * 1.3
          left = v.hz.transpose(k[:detune] * 0.5).wavetable(strings, scan: frame)
          right = v.hz.transpose(k[:detune] * -0.5).wavetable(strings, scan: frame)
          channels(left * amp + knock, right * amp + knock) * 0.3
        }
        piano.filter(:highpass, cutoff: 80, quality: 0.7)
          .compress(threshold: -20.db, ratio: 2.5, attack: 0.002, release: 0.15, makeup: 8.db).softclip(0.6, 1.0).width(k[:width])
      },
    },

    chord_stab: {
      about: 'A one-finger chord stab: each key plays a minor seventh (third and top pick other chords) as saws over a ' \
             'pulse root, a resonant lowpass snapping shut, softly clipped, a little wide; harder is brighter',
      tags: %i[chord house garage techno],
      knobs: {
        cutoff: [900.0, 150.0..8000.0, 'Lowpass in Hz at A3 before the strike opens it', CLUB_HZ],
        reso: [0.3, 0.0..0.9, 'Resonance'],
        third: [3.0, 2.0..5.0, 'The chord\'s third in semitones, rounded: 2 sus2, 3 minor, 4 major, 5 sus4'],
        top: [10.0, 9.0..14.0, 'The chord\'s top note in semitones, rounded: 9 sixth, 10 seventh, 11 major seventh, 12 octave, 14 ninth'],
        decay: [0.8, 0.08..6.0, 'Seconds the stab rings', CLUB_SECONDS],
        width: [0.6, 0.0..1.0, 'Stereo width'],
      },
      build: ->(midi, k) {
        synth(midi, voices: 3) { |v|
          f = v.hz
          root = f.pwm(0.38).square * 0.8 + f.transpose(-12).square * 0.35
          third = f.transpose(k[:third].aquantize(1)).saw
          fifth = f.transpose(7.03).saw
          top = f.transpose(k[:top].aquantize(1) + 0.05).saw
          snap = v.env(0.001, k[:decay] * 0.55, 0, 0.12, gm: false).sensitivity(0.3..2.7)
          cut = (k[:cutoff] * 2 ** ((v.number - 57) / 30.0 + snap + v.velocity - 0.8 + club_hand(v) * 1.5)).aclip(60, 16000)
          amp = v.env(0.002, k[:decay], 0, 0.14, gm: false).sensitivity(0.4..1) * 0.62
          left = root + third * 1.15 + fifth * 0.38 + top * 0.6
          right = root + third * 0.45 + fifth * 0.93 + top * 0.95
          channels(left.lp4(cut, resonance: k[:reso]), right.lp4(cut, resonance: k[:reso])) * amp
        }.softclip(0.4, 0.9).width(k[:width]).filter(:highpass, cutoff: 90, quality: 0.7)
      },
    },

    dub_chord: {
      about: 'A dub techno chord: detuned saws, an octave square, and hiss through a band that opens at the strike and ' \
             'wanders from hit to hit, into its own dark dotted echoes, left and right; play minor chords short',
      tags: %i[chord dub techno echo],
      knobs: {
        cutoff: [650.0, 150.0..5000.0, 'Center of the band in Hz at C4 before the strike opens it', CLUB_HZ],
        reso: [0.45, 0.0..1.0, 'How narrow the band is'],
        decay: [0.8, 0.08..5.0, 'Seconds each hit rings', CLUB_SECONDS],
        drift: [0.5, 0.0..1.0, 'How far the band wanders from hit to hit'],
        echo: [0.5, 0.0..1.0, 'Level and length of the echoes (0: dry)'],
        hiss: [0.25, 0.0..1.0, 'Noise in the band with the chord'],
      },
      build: ->(midi, k) {
        dry = synth(midi, voices: 6) { |v|
          osc = v.hz.saw + v.hz.transpose(-0.08).saw + v.hz.transpose(-12).square * 0.5
          opening = v.env(0.002, k[:decay] * 0.7, 0, 0.2, gm: false).sensitivity(0..1.8)
          wander = drift(0.7) * k[:drift] * 1.2
          band = (k[:cutoff] * 2 ** ((v.number - 60) / 36.0 + opening + wander + club_hand(v) * 1.8)).aclip(80, 12000)
          amp = v.env(0.003, k[:decay], 0, 0.2, gm: false).sensitivity(0.15..1)
          (osc * 0.3 + noise * k[:hiss] * 0.35).filter(:bandpass, cutoff: band, quality: k[:reso] * 3.5 + 0.5) * amp
        }
        # (narrower and higher bands pass less of the chord: evened out)
        even = (k[:cutoff] * (1.0 / 650)) ** 0.5 * (k[:reso] * 1.2 + 0.6) * 3.6
        (dry * even).filter(:highpass, cutoff: 110, quality: 0.7).softclip(0.35, 0.9)
          .ping_pong(3.n16, feedback: k[:echo] * 0.75, wet: k[:echo] * 0.9, spread: 0.85, low_cut: 220, high_cut: 2400)
      },
    },

    hypno_pluck: {
      about: 'A hypnotic pluck: an FM tone whose brightness swings every five sixteenths and whose length and place ' \
             'swing every seven, in time with the tempo, so a plain repeated pattern keeps changing; a soft octave below',
      tags: %i[pluck techno fm sequence polymeter],
      knobs: {
        bright: [2.2, 0.0..6.0, 'Modulation at the strike: soft to glassy'],
        ratio: [3.0, 1.0..9.0, 'Modulator over the note, rounded to halves: whole numbers hollow or glassy, halves clangy'],
        cycle: [0.6, 0.0..1.0, 'How far brightness and length swing around the bar (0: every note alike)'],
        decay: [0.5, 0.06..4.0, 'Seconds a note rings', CLUB_SECONDS],
        width: [0.5, 0.0..1.0, 'How far the notes wander left and right'],
        drive: [1.4, 0.5..6.0, 'Gain into the soft clipper', CLUB_RATIO],
      },
      build: ->(midi, k) {
        five = 5.n16.lfo.sine
        seven = 7.n16.lfo.sine
        synth(midi, voices: 4) { |v|
          hand = club_hand(v)
          length = k[:decay] * 2 ** (seven * k[:cycle] * 0.8 + hand * 1.5)
          index = k[:bright] * 2 ** (five * k[:cycle] * 1.3 + hand + (60 - v.number) / 36.0)
          strike = v.env(0.0005, length * 0.9, 0, 0.05, gm: false).sensitivity(0.2..1)
          modulator = (v.freq * k[:ratio].aquantize(0.5)).tone.sine * index * strike
          amp = v.env(0.001, length, 0, 0.08, gm: false).sensitivity(0.4..1) * k[:drive]
          high = (v.hz.sine.pm(modulator.radians) * amp * 0.6).softclip(0.5, 0.95).pan(seven * k[:width] * 0.7)
          low = (v.hz.transpose(-12).triangle * amp * 0.2).softclip(0.5, 0.95)
          (high + channels(low, low)) * club_makeup(k[:drive], 1.4)
        }.softclip(0.8, 1.5) # (a chord's strikes line up: their peaks rounded)
      },
    },

    bleep: {
      about: 'A bleep: a pure tone dropping onto each note, from a sine to a square on one knob, with its own echo; ' \
             'one voice, gliding between touching notes; the wheel and aftertouch bring vibrato',
      tags: %i[lead techno house pure echo],
      knobs: {
        tone: [0.35, 0.0..1.0, 'Wave: 0 a sine, 0.5 hollow, 1 a square (velocity adds to it)'],
        blip: [12.0, 0.0..36.0, 'Semitones the pitch falls onto each note'],
        decay: [0.7, 0.05..5.0, 'Seconds the level takes to fall to its held share', CLUB_SECONDS],
        hold: [0.4, 0.0..1.0, 'Level kept while the key is held: 0 a pluck, 1 steady'],
        glide: [0.04, 0.0..0.5, 'Glide between touching notes in seconds'],
        echo: [0.25, 0.0..0.9, 'Level and length of the echo (0: dry)'],
      },
      build: ->(midi, k) {
        waves = wavetable_of(:sine, [1, 0.06, 0.3, 0, 0.12, 0, 0.05], [1, 0.12, 0.45, 0, 0.28, 0, 0.2, 0, 0.15, 0, 0.12, 0, 0.1], normalize: nil)
        synth(midi, voices: 1, legato: :touching) { |v|
          f = v.hz.glide(k[:glide], legato: true).vibrato(5.6, depth: club_hand(v) * 0.6)
          drop = v.env(0.0, 0.05, 0, 0.01, gm: false).no_velocity.legato
          shape = (k[:tone] * v.env(0.001, 1.5, 0.6, 0.1, gm: false).sensitivity(0.4..1.2).legato).aclip(0, 1)
          amp = v.env(0.002, k[:decay], k[:hold], 0.06, gm: false).sensitivity(0.4..1).legato
          f.transpose(drop * k[:blip]).wavetable(waves, scan: shape).free * amp * 0.8
        }.ping_pong(3.n16, feedback: k[:echo] * 0.7, wet: k[:echo] * 0.8, spread: 0.7, low_cut: 300, high_cut: 4500)
      },
    },

    clang: {
      about: 'A metallic percussion voice: two FM tones at an odd interval, multiplied, with a noise tick; every key is ' \
             'another pitch, soft hits short and dull, hard ones longer and brighter, so a pattern plays itself',
      tags: %i[metallic percussion techno fm],
      knobs: {
        metal: [1.42, 1.0..3.0, 'Second tone over the note: 1 a tom, 1.42 a bell, 2.7 a pipe'],
        bright: [3.0, 0.0..10.0, 'Clang at the strike (velocity scales it)'],
        decay: [0.5, 0.05..4.0, 'Seconds a full hit rings (soft ones are shorter; the wheel lengthens them)', CLUB_SECONDS],
        noise: [0.4, 0.0..1.5, 'Noise tick at the strike'],
        tone: [350.0, 60.0..3000.0, 'Highpass in Hz: thins it out', CLUB_HZ],
        width: [0.5, 0.0..1.0, 'Stereo width'],
      },
      build: ->(midi, k) {
        synth(midi, voices: 6) { |v|
          length = k[:decay] * (v.velocity * 0.8 + 0.2) * 2 ** (club_hand(v) * 2.5)
          index = k[:bright] * v.env(0.0, length * 0.8, 0, 0.05, gm: false).sensitivity(0..1)
          second = v.freq * k[:metal]
          low = v.hz.transpose(12).sine.pm(((second * 2).tone.sine * index).radians)
          high = (second * 3.86).tone.sine.pm(((v.freq * 5.52).tone.sine * index * 0.7).radians) * v.env(0.0, length * 0.6, 0, 0.05, gm: false).no_velocity
          ring = low * high * 0.8
          tick = noise.filter(:bandpass, cutoff: 6500, quality: 0.8) * v.env(0.0, 0.02, 0, 0.01, gm: false).no_velocity * k[:noise]
          amp = v.env(0.0005, length, 0, 0.05, gm: false).sensitivity(0..1)
          channels((low * 0.7 + ring + tick) * amp, (high * 0.5 + ring + low * 0.35 + tick) * amp)
        }.softclip(0.4, 0.95).width(k[:width]).filter(:highpass, cutoff: k[:tone], quality: 0.7)
      },
    },
  }.freeze

  # Patch +patch+ (a CLUB_VOICES name) playing +midi+ (Notes, a Clip, a MIDI
  # file, or a Stream), its knobs from +knobs+ (numbers or nodes; numbers
  # become Constants named after the knob, so a saved document has them as
  # params).
  def self.club_voice(midi, patch = :organ_bass, **knobs)
    s = CLUB_VOICES.fetch(patch) { raise ArgumentError, "Unknown club voice #{patch.inspect} (#{CLUB_VOICES.keys.join(', ')})" }
    extra = knobs.keys - s[:knobs].keys
    raise ArgumentError, "Club voice #{patch} has no knob #{extra.map(&:inspect).join(', ')} (#{s[:knobs].keys.join(', ')})" unless extra.empty?

    k = s[:knobs].to_h { |name, (default, _range, _description)|
      value = knobs[name].nil? ? default : knobs[name]
      [name, value.is_a?(Numeric) ? value.to_f.constant.named(name.to_s) : value]
    }
    s[:build].call(midi, k)
  end

  # The description of +patch+ (the preset's).
  def self.club_voices_description(patch)
    "#{CLUB_VOICES.fetch(patch)[:about]}."
  end

  # Where the voices came from, for the documents' metadata (`meta: {
  # origin: }`; library listings and help leave it out).
  def self.club_voices_origin(_patch = nil)
    'From bin/synths/club_voices.rb, library-pack-1, 2026-12-22.'
  end

  if main_script?(__FILE__)
    knob_names = CLUB_VOICES.values.flat_map { |s| s[:knobs].keys }.uniq
    synth_script(
      description: ->(p) { club_voices_description(p.patch) },
      origin: method(:club_voices_origin),
      patch: [:organ_bass, Symbol, '-p', 'Patch to play', CLUB_VOICES.keys],
      **knob_names.to_h { |n|
        users = CLUB_VOICES.select { |_, s| s[:knobs].key?(n) }
        specs = users.values.map { |s| s[:knobs][n] }
        lo = specs.map { |s| s[1].begin }.min
        hi = specs.map { |s| s[1].end }.max
        [n, [nil, Float, "#{specs.first[2]} (#{users.map { |name, s| "#{name} #{s[:knobs][n][0]}" }.join(', ')})", lo..hi]]
      },
    ) { |midi, p|
      s = CLUB_VOICES.fetch(p.patch)
      bad = knob_names.reject { |n| p[n].nil? || s[:knobs].key?(n) }
      raise ScriptRunner::InputError, "#{p.patch} has no #{bad.map { |n| "--#{n.to_s.tr('_', '-')}" }.join(', ')} (its knobs: #{s[:knobs].keys.join(', ')})" unless bad.empty?
      club_voice(midi, p.patch, **s[:knobs].keys.to_h { |n| [n, p[n]] })
    }
  end
end
