#!/usr/bin/env -S RUBY_THREAD_TIMESLICE=10 MB_SOUND_YJIT=1 ruby
# A house organ from drawbar harmonics, and four amps to play it through, gentle to screaming (-a).
#
# The organ is one sine through Chebyshev polynomials (each harmonic exact,
# nothing between them below about C7), a short percussive overtone, and a key click.  It
# is the library's house_organ; the amps are the effects organ_glow,
# organ_crunch, organ_growl, and organ_scream (bin/save_presets.rb saves
# them all), each rougher and brighter than the one before, meant to go
# before a rotary speaker (organ_whirl, a deep one).  organ_grit adds a
# little edge at every zero crossing instead.
#
# Usage:
#     bin/synths/house_organ.rb                                 # live MIDI
#     bin/synths/house_organ.rb -a growl --drive 1.5            # through an amp and a fast rotary
#     bin/synths/house_organ.rb -a glow --bars 0 song.mid organ.flac
#
# Snippets (bin/sound.rb):
#     bpm 124
#     track :organ, seq([A2, C3, E3], rest, [G2, B2, D3], rest, [F2, A2, C3], rest, [G2, B2, D3], [A2, C3, E3]).n4.loop, L.inst.house_organ
#     bg :organ
#     fx :organ, [L.fx.organ_glow, L.fx.organ_whirl]
#     turn :"organ/bars", 0                             # the deep, hollow end
#     turn :"organ/perc_decay", 0.4                     # a longer ping on every key
#     turn :"organ/fx/drive", 2                         # more drive into the amp
#     turn :"organ/fx/drive", 1; fx :organ, [L.fx.organ_scream, L.fx.organ_whirl]   # (the knob keeps its place)

require 'bundler/setup'
require 'mb-sound'

module MB::Sound
  # The organ, as a table bin/save_presets.rb saves (LIBRARY_PATCH_TABLES):
  # +:about+ (the preset's description), +:tags+, and +:knobs+ ({ name =>
  # [default, range, description] }: the preset's params).
  HOUSE_ORGANS = {
    house_organ: {
      about: 'A drawbar house organ for basslines and chords: a hollow deep tone, a full one, or a thin bright one on ' \
             'one knob, a short percussive overtone as each key goes down, and a key click',
      tags: %i[organ house keys drawbar],
      knobs: {
        bars: [1.0, 0.0..2.0, 'Drawbars: 0 deep and hollow, 1 full, 2 thin and bright (jazz), fading between them'],
        perc: [1.0, 0.0..2.0, 'Level of the percussive overtone (the sixth harmonic) as a key goes down'],
        perc_decay: [0.15, 0.02..0.8, 'Seconds until the percussive overtone is gone (0.4: a long ping)'],
        click: [0.8, 0.0..1.7, 'Key click'],
      },
    },
  }.freeze

  # The organ playing +midi+ (Notes, a Clip, a MIDI file, or a Stream), its
  # knobs as numbers or nodes (HOUSE_ORGANS).  +patch+ is the table's name
  # for it.
  def self.house_organ(midi, patch = :house_organ, **knobs)
    specs = HOUSE_ORGANS.fetch(patch)[:knobs]
    extra = knobs.keys - specs.keys
    raise ArgumentError, "The house organ has no knob #{extra.map(&:inspect).join(', ')} (#{specs.keys.join(', ')})" unless extra.empty?
    bars, perc, perc_decay, click = specs.map { |name, (default, _range, _about)|
      value = knobs[name].nil? ? default : knobs[name]
      value.is_a?(Numeric) ? value.to_f.constant.named(name.to_s) : value
    }

    synth(midi, voices: 8) { |v|
      o = v.hz.sine
      deep = o.chebyshev(h1: 1, h2: 0.06, h3: 0.28, h6: 0.23, h9: 0.02) * (1 - bars).aclip(0, 1)
      full = o.chebyshev(h1: 0.7, h2: 0.5, h3: 0.35, h6: 0.08, h9: 0.01) * (1 - (bars - 1).aabs).aclip(0, 1)
      jazz = o.chebyshev(h1: 0, h2: 0.5, h3: 0.4, h4: 0.18, h6: 0.35, h8: 0.01, h12: 0.12) * (bars - 1).aclip(0, 1)
      # (the overtone is harmonic 6 and, 22 dB under it, 18, both falling in
      # a straight line to nothing; no 18 where it would pass 24 kHz)
      eighteen = v.hz.transpose(12 * Math.log2(18)).sine * ((88 - v.number) * 0.056).aclip(0, 0.056)
      ping = (o.chebyshev(h6: 0.7) + eighteen) * v.env(0, perc_decay, 0, 0.01, curve: :linear) * perc
      # (the click is a step 2 ms long, with more and more noise as it goes up)
      snap = v.env(0, 0.002, 0, 0.002) * 0.5 + (noise * click).hp1(1000).lp4(3000) * v.env(0, 0.012, 0, 0.005)
      ((deep + full + jazz + ping) * v.amp_env(0.001, 0.01, 1, 0.012) + snap * click) * -7.db
    }
  end

  # The amps, gentle to screaming, each clearly rougher and brighter than
  # the one before.  Of the sound that comes out for a three-note chord,
  # 9%, 22%, 41%, and 58% is distortion (the power no filter of the clean
  # organ explains, A-weighted), and the part over 2 kHz is 26, 22, 15, and
  # 7 dB under the whole.  +:drive+ is the knob's range; +:build+ gets the
  # input and the drive.  The division at the end takes back much of the
  # level a turn of the drive adds (it is no volume knob), and is exactly 1
  # at drive 1.
  ORGAN_AMP_DRIVE = [1.0, 0.25..4.0, 'Drive into the amp: 1 as named, less is cleaner, more is rougher (it gives back most of the level)', { curve: :exp }].freeze
  ORGAN_AMPS = {
    organ_glow: {
      about: 'A gentle tube amp for organs and electric pianos: rounded peaks with a little second harmonic, and a ' \
             'speaker that rolls off above 4.5 kHz',
      tags: %i[amp tube warm gentle organ],
      build: ->(s, drive) {
        (s.hp1(70) * 2.1 * drive).softclip(0.15, 0.8).chebyshev(h1: 1, h2: 0.12, h3: 0.06)
          .filter(:lowpass, cutoff: 4500, quality: 0.7) / drive**0.65
      },
    },
    organ_crunch: {
      about: 'An amp just breaking up, for organs and electric pianos: chords crunch, single notes are rounder',
      tags: %i[amp crunch organ],
      build: ->(s, drive) {
        (s.hp1(90) * 3.2 * drive).softclip(0.05, 0.6).peq({ 1200 => 4.db })
          .filter(:lowpass, cutoff: 5000, quality: 0.8) / drive**0.5
      },
    },
    organ_growl: {
      about: 'A driven amp for organs: two stages of rough mids, less low end, a bump at 1.8 kHz',
      tags: %i[amp rough dirty organ],
      build: ->(s, drive) {
        ((s.hp1(120) * 5.3 * drive).softclip(0.1, 0.7).hp1(200) * 4 * drive).softclip(0.05, 0.6).peq({ 1800 => 7.db })
          .filter(:lowpass, cutoff: 6000, quality: 0.8) / drive**0.4
      },
    },
    organ_scream: {
      about: 'An amp turned all the way up for organs: the mids pushed into two stages of clipping, and a loud peak at 2.6 kHz',
      tags: %i[amp screaming distorted bright organ],
      build: ->(s, drive) {
        ((s.hp1(160).peq({ 1000 => 9.db }) * 9.3 * drive).softclip(0.05, 0.7).hp1(250) * 8 * drive).clip(-0.6, 0.6).peq({ 2600 => 9.db })
          .filter(:lowpass, cutoff: 9000, quality: 0.8) / drive**0.3
      },
    },
  }.freeze

  # dB after each amp, so an organ or piano at the library's level comes out
  # about as loud as it went in.
  ORGAN_AMP_LEVELS = { organ_glow: -2.0, organ_crunch: -3.0, organ_growl: -6.0, organ_scream: -11.0 }.freeze

  # +input+ through amp +name+ (ORGAN_AMPS), +drive+ a number or a node.
  def self.organ_amp(input, name, drive: 1.0)
    amp = ORGAN_AMPS.fetch(name) { raise ArgumentError, "Unknown organ amp #{name.inspect} (#{ORGAN_AMPS.keys.join(', ')})" }
    drive = drive.to_f.constant.named('drive') if drive.is_a?(Numeric)
    amp[:build].call(input, drive) * ORGAN_AMP_LEVELS.fetch(name).db
  end

  # The grit effect: +:amount+ is its knob, +:about+ and +:tags+ as the amps'.
  ORGAN_GRIT = {
    about: 'Grit for organs: a burst at every zero crossing, quiet under the clean sound; heard most on low notes',
    tags: %i[edge distorted organ],
    amount: [0.1, 0.0..0.4, 'How much of the grit is mixed in'],
  }.freeze

  # The grit's transfer curve: a bump that lifts what is near -60 dB to -20,
  # so only the moments around each zero crossing change.
  ORGAN_GRIT_CURVE = { -84.db => -84.db, -60.db => -20.db, -50.db => -50.db, 0.db => 0.db }.freeze

  # dB off the input before the curve (and back after it): at an organ's own
  # level a crossing passes the bump in about a sample.
  ORGAN_GRIT_TRIM = 17.5

  # +input+ with +amount+ (a number or a node) of the grit mixed in.
  def self.organ_grit(input, amount: 0.1)
    amount = amount.to_f.constant.named('amount') if amount.is_a?(Numeric)
    (input * (-ORGAN_GRIT_TRIM).db).blend(amount) { |s| s.shape_db(ORGAN_GRIT_CURVE) } * ORGAN_GRIT_TRIM.db
  end

  # The description of +patch+ (the organ's or an effect's).
  def self.house_organ_description(patch = :house_organ)
    (patch == :organ_grit ? ORGAN_GRIT : HOUSE_ORGANS[patch] || ORGAN_AMPS.fetch(patch))[:about]
  end

  # Where the sounds came from, for the documents' metadata.
  def self.house_organ_origin(_patch = nil)
    'From bin/synths/house_organ.rb, house-organ-1, 2026-12-23.'
  end

  if main_script?(__FILE__)
    synth_script(
      description: house_organ_description,
      origin: house_organ_origin,
      amp: [nil, Symbol, '-a', 'Play through an amp, then a fast rotary speaker', ORGAN_AMPS.keys.map { |k| k.to_s.delete_prefix('organ_').to_sym }],
      drive: [ORGAN_AMP_DRIVE[0], Float, ORGAN_AMP_DRIVE[2], ORGAN_AMP_DRIVE[1]],
      **HOUSE_ORGANS[:house_organ][:knobs].to_h { |n, (default, range, about)| [n, [default, Float, about, range]] },
    ) { |midi, p|
      organ = house_organ(midi, **HOUSE_ORGANS[:house_organ][:knobs].keys.to_h { |n| [n, p[n]] })
      p.amp ? organ_amp(organ, :"organ_#{p.amp}", drive: p.drive).rotary(:organ_whirl) : organ
    }
  end
end
