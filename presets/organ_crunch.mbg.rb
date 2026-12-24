# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 44,
  name: "organ_crunch",
  kind: :effect,
  saved: "2026-12-24T09:16:02Z",
  mb_sound: "0.12.0.usegit (aadcab1)",
  from: "bin/synths/house_organ.rb",
  description: "An amp just breaking up, for organs and electric pianos: chords crunch, single notes are rounder",
  tags: [:amp, :crunch, :organ],
  meta: { origin: "From bin/synths/house_organ.rb, house-organ-1, 2026-12-23." }
inputs input: :audio
param :drive, (0.25..4.0).at(1.0), curve: :exp, description: "Drive into the amp: 1 as named, less is cleaner, more is rougher (it gives back most of the level)"

(input.hp1(90) * 3.2 * drive).softclip(0.05, 0.6).peq({ 1200 => 4.db }).filter(:lowpass, cutoff: 5000, quality: 0.8) / drive ** 0.5 * -3.0.db
