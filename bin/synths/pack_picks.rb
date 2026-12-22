#!/usr/bin/env -S RUBY_THREAD_TIMESLICE=10 MB_SOUND_YJIT=1 ruby
# Versions of library-pack sounds for the maintainer to choose between by
# ear (library-pack-1b, 2026-12-22), not in the library: when he has picked,
# the pick moves into its sound's table and this file goes.
#
#   fretless_steady    fretless_bass with less resonance, the same all note long
#   fretless_bump      fretless_bass whose resonance comes and goes with the mwah
#   hoover_glide       hoover with a dive that falls in a straight line, over half as long again
#   hoover_dark        hoover whose filter opens as the dive lands
#   hoover_both        hoover with both
#
# In the console:
#     require './bin/synths/pack_picks'
#     track(:lead, seq(D4.n2, F4.n4, D4.n4).loop) { |c| pack_pick(c, :hoover_dark) }; bg :lead

require 'bundler/setup'
require 'mb-sound'
require_relative 'jungle_voices'

module MB::Sound
  # fretless_bass's voice with +reso+ (a Proc of the mwah's envelope and the
  # knob, giving lp4's resonance).
  PACK_FRETLESS = ->(reso) {
    ->(v, k) {
      f = v.hz.glide(k[:glide], legato: true).vibrato(4.6, depth: v.mod * 0.35)
      pluck = v.env(0.001, 0.08, 0, 0.05, gm: false).no_velocity
      mwah = v.env(0.17, 0.55, 0.1, k[:release], gm: false, curve: [-24, 24, 24]).no_velocity
      cut = mwah.around(pluck.around(played_cutoff(v, k[:cutoff], keys: 0.5, wheel: 0), 2.5.oct), k[:mwah] * 2.4, curve: :pitch)
      strings = (f.saw.free * 0.6 + f.triangle.free * 0.5).lp4(cut, resonance: reso.(v, k))
      (strings * (k[:mwah] * 0.25 + 1) + f.sine.free * k[:sub]) * v.env(0.004, k[:decay], 0.5, k[:release], gm: false).legato
    }
  }

  # hoover's voice: +line+ a straight fall 1.5 times as long, +dark+ a
  # filter that starts two and a half octaves down and opens as the pitch
  # lands.
  PACK_HOOVER = ->(line:, dark:) {
    ->(v, k) {
      dive = line ? v.env(0, k[:fall] * 1.5, 0, 0.05, gm: false, curve: :linear).no_velocity : v.env(0, k[:fall], 0, 0.05, gm: false).no_velocity
      f = v.hz.glide(k[:glide], legato: true).transpose(dive * k[:dive])
      rate = v.mod.around(3.7.hz, 1.5.oct)
      depth = k[:swirl] * 0.42
      upper = f.square.pwm(rate.tone.sine.lfo * depth + 0.5).free
      lower = f.transpose(-11.93).square.pwm((rate * 0.77).tone.sine.lfo.with_phase(0.35) * depth + 0.5).free
      oscs = (upper + lower) * 0.8 + f.transpose(0.11).saw.free * 0.7 + f.transpose(-24.05).square.free * 0.35
      cut = played_cutoff(v, k[:cutoff], keys: 0.3, wheel: 0)
      # (falling, as the dive does: an envelope that rises to 1 stays there
      # when the next note touches it, and only the first note was dark)
      cut = v.env(0, k[:fall] * 0.8, 0, 0.05, gm: false, curve: :linear).no_velocity.around(cut, -2.5.oct) if dark
      (oscs * 0.35).lp4(cut, resonance: 0.12) * v.env(k[:attack], 0.4, 0.85, k[:release], gm: false).legato
    }
  }

  # The versions: [the sound they change, its build].
  PACK_PICKS = {
    fretless_steady: [:fretless_bass, PACK_FRETLESS.(->(_v, k) { k[:mwah] * 0.15 })],
    fretless_bump: [:fretless_bass, PACK_FRETLESS.(->(v, k) { v.env(0.17, 0.22, 0, 0.1, gm: false, curve: [-24, 24, 24]).no_velocity * k[:mwah] * 0.5 })],
    hoover_glide: [:hoover, PACK_HOOVER.(line: true, dark: false)],
    hoover_dark: [:hoover, PACK_HOOVER.(line: false, dark: true)],
    hoover_both: [:hoover, PACK_HOOVER.(line: true, dark: true)],
  }.freeze

  # Version +name+ (a PACK_PICKS name) playing +midi+, with the knobs of
  # the sound it changes.
  def self.pack_pick(midi, name, **knobs)
    sound, build = PACK_PICKS.fetch(name) { raise ArgumentError, "Unknown pick #{name.inspect} (#{PACK_PICKS.keys.join(', ')})" }
    jungle_voice(midi, sound, build: build, **knobs)
  end
end
