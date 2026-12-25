# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 44,
  name: "organ_glow",
  kind: :effect,
  saved: "2026-12-24T09:16:02Z",
  mb_sound: "0.12.0.usegit (aadcab1)",
  from: "bin/synths/house_organ.rb",
  description: "A gentle tube amp for organs and electric pianos: rounded peaks with a little second harmonic, and a speaker that rolls off above 4.5 kHz",
  tags: [:amp, :tube, :warm, :gentle, :organ],
  meta: { origin: "From bin/synths/house_organ.rb, house-organ-1, 2026-12-23." }
inputs input: :audio
param :drive, (0.25..4.0).at(1.0), curve: :exp, description: "Drive into the amp: 1 as named, less is cleaner, more is rougher (it gives back most of the level)"

(input.hp1(70) * 2.1 * drive).softclip(0.15, 0.8).chebyshev(h1: 1, h2: 0.12, h3: 0.06).filter(:lowpass, cutoff: 4500, quality: 0.7) / drive ** 0.65 * -2.0.db
