#!/usr/bin/env -S RUBY_THREAD_TIMESLICE=10 MB_SOUND_YJIT=1 ruby
# Versions of the studio voices for the maintainer to choose between by ear
# (library-pack-2, 2026-12-22), not in the library: when he has picked, the
# pick moves into studio_voices.rb and this file goes.
#
#   plate_reed   an electric piano's reed swinging through a slot in a charged
#                plate: clean while it stays on one side, barking once it
#                passes through and out the other
#   coil_tine    a tine swinging across a magnet's field, the coil hearing how
#                fast the field changes: rounder, with a glassier bark
#   clav_sweep   string_clav whose resonance falls as each note's wah opens
#   chip_even    chip_lead with its peaks evened out (the same spectrum, its
#                phases spread)
#
# In the console:
#     require './bin/synths/studio_picks'
#     track(:keys, seq([D3, A3, C4, F4], R).n2.loop) { |c| studio_pick(c, :plate_reed) }; bg :keys

require 'bundler/setup'
require 'mb-sound'
require_relative 'studio_voices'

module MB::Sound
  # What a pickup hears of +x+, a reed or tine swinging about a point
  # +offset+ to the side of the pickup's center: the field there, 1 / (1 +
  # u^2) at u gaps from the center, less its value at rest, scaled so small
  # swings pass at their own level.  A swing shorter than +offset+ stays on
  # one slope of the field (nearly straight: clean); a longer one goes over
  # the top and down the other side, folding its peaks into octaves.
  #
  # (the difference from rest as a product, so no swing is no output: as one
  # level less the other, a source that ended left the resting level alone
  # for a moment, a step the coil heard as a click 30 dB over the notes)
  def self.studio_pickup(x, gap:, offset:)
    rest = offset / gap
    field = 1 / (((x + offset) / gap) ** 2 + 1)
    home = 1 / (rest * rest + 1)
    x * (x + offset * 2) * field * home / (gap * (rest * home * home * 2 + 0.12))
  end

  # The reed's and tine's voice: +modes+ of the bar, +coil+ true to hear
  # how fast the field changes.
  STUDIO_ELECTRIC_BAR = ->(modes, coil:) {
    ->(v, k) {
      key = v.keytrack
      hit = v.trigger.filter(:lowpass, cutoff: (k[:tone] * 2 ** (key * 0.5 + v.velocity * 3 - 1.8)).aclip(100, 18000), quality: 0.6)
      # (a trigger is as high as its velocity; harder keys swing further
      # than in proportion, and low bars further than high ones.  The strike
      # is scaled, not the swing: a bar struck again while it rings would
      # jump, and so would one taken over by another key without the 3 ms
      # rise)
      force = v.velocity * 1.1 * 2 ** (key * -0.35)
      swing = (hit * force).resonate(modes, v.freq, decay: k[:decay] * 2 ** (key * -0.5), normalize: false) * v.env(0.003, 0, 1, k[:release], gm: false).no_velocity
      heard = studio_pickup(swing, gap: k[:gap], offset: k[:offset])
      coil ? heard.derivative(per: :sample) * (48_000 / (2 * Math::PI)) / v.freq : heard
    }
  }

  STUDIO_ELECTRIC_KNOBS = ->(gap:, offset:, decay:, release:) {
    {
      gap: [gap, 0.3..2.0, 'Width of the pickup\'s field, in swings of a hard C4: narrow barks early, wide stays clean'],
      offset: [offset, 0.05..1.5, 'How far to the side of the pickup it rests: near 0 hollow and an octave up, further cleaner until a hard note reaches it'],
      tone: [1800.0, 200.0..8000.0, 'Hammer hardness: the strike\'s lowpass in Hz at C4 and medium velocity'],
      decay: [decay, 0.2..12.0, 'Seconds it rings at C4'],
      release: [release, 0.02..4.0, 'Damper time in seconds'],
      tremolo: [0.0, 0.0..1.0, 'Tremolo depth (the mod wheel adds to it)'],
    }
  }

  STUDIO_PICKS = {
    plate_reed: {
      voices: 8, retrigger: :string, level: 0.4,
      knobs: STUDIO_ELECTRIC_KNOBS.(gap: 0.9, offset: 0.35, decay: 5.0, release: 0.12),
      build: STUDIO_ELECTRIC_BAR.([[1, 1, 1], [6.27, 0.16, 0.12], [17.5, 0.06, 0.04]], coil: false),
      out: ->(sig, k, notes) {
        sig.filter(:highpass, cutoff: 60, quality: 0.7).peq(900.hz => [3.db, 0.9]) * (1 - (k[:tremolo] + notes.cc(1)).aclip(0, 1) * (5.6.hz.lfo + 1) * 0.35)
      },
    },
    coil_tine: {
      voices: 8, retrigger: :string, level: 0.4,
      knobs: STUDIO_ELECTRIC_KNOBS.(gap: 0.9, offset: 0.5, decay: 9.0, release: 0.25),
      build: STUDIO_ELECTRIC_BAR.([[1, 1, 1], [2.0, 0.05, 0.5], [7.1, 0.07, 0.1], [15.8, 0.03, 0.04]], coil: true),
      out: ->(sig, k, notes) {
        sig.filter(:highpass, cutoff: 45, quality: 0.7).stereo.balance(4.8.hz.lfo * ((k[:tremolo] + notes.cc(1)).aclip(0, 1) * 0.8))
      },
    },
    clav_sweep: STUDIO_VOICES[:string_clav].merge(
      # (at wah 0 it is string_clav exactly)
      knobs: STUDIO_VOICES[:string_clav][:knobs].merge(wah: [0.6, *STUDIO_VOICES[:string_clav][:knobs][:wah].drop(1)]),
      build: ->(v, k) {
        key = v.keytrack
        hit = v.trigger.filter(:lowpass, cutoff: 1800 * 2 ** (v.velocity * 3.2 + key * 0.3), quality: 0.7)
        d = k[:decay] * 2 ** (key * -0.45)
        neck = hit.resonate(studio_string(30, point: 0.27, slope: 0.15, stiff: 0.00012, fade: 0.55), v.freq, decay: d, normalize: false)
        bridge = hit.resonate(studio_string(30, point: 0.075, slope: -0.1, stiff: 0.00012, fade: 0.55), v.freq, decay: d, normalize: false)
        body = (neck * (1 - k[:pickup]) - bridge * k[:pickup]) * v.env(0, 0, 1, 0.045, gm: false).no_velocity
        lift = studio_key_up(v).resonate([[1, 0.5, 1], [1.73, 0.4, 0.7], [2.9, 0.25, 0.5]], 640, decay: 0.03, normalize: false) * k[:click]
        open = v.env(0.004, 0.32, 0.12, 0.06, gm: false)
        wah = (k[:wah] + v.mod).aclip(0, 1)
        cut = k[:cutoff] * 2 ** (wah * (open * 3.4 - 3.6))
        ((body + lift) * (k[:drive] * 0.16)).softclip(0.35, 0.95).lp4(cut.aclip(80, 18000), resonance: wah * (1 - open * 0.85) * 0.62) * (k[:drive] ** -0.5)
      }
    ),
    chip_even: STUDIO_VOICES[:chip_lead].merge(
      build: ->(v, k) {
        front = (v.env(0, 0.034, 0, 0.001, gm: false, curve: :linear).no_velocity * 100).aclip(0, 1)
        depth = k[:vibrato] * v.env(0.35, 0, 1, 0.1, gm: false).no_velocity + v.mod * 0.5
        f = v.hz.glide(k[:glide], legato: true).transpose(front * k[:flick]).vibrato(6.5, depth: depth)
        steps = v.env(0.001, k[:decay], 0.35, 0.05, gm: false).aquantize(1.0 / 15).smooth(0.001)
        pulse = f.pwm(k[:duty] - (v.velocity - 0.75) * 0.1).square.free
        [1.5, 4, 10].reduce(pulse) { |x, n| x.filter(:allpass, cutoff: (v.freq * n).aclip(20, 20000), quality: 0.5) } * steps
      }
    ),
  }.freeze

  # Version +name+ (a STUDIO_PICKS name) playing +midi+.
  def self.studio_pick(midi, name, **knobs)
    studio_voice(midi, name, from: STUDIO_PICKS, **knobs)
  end
end
