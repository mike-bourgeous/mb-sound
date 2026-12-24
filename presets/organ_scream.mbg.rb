# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 37,
  name: "organ_scream",
  kind: :effect,
  saved: "2026-12-24T06:37:37Z",
  mb_sound: "0.12.0.usegit (0cb6a66)",
  from: "bin/synths/house_organ.rb",
  description: "An amp turned all the way up for organs: the mids pushed into two stages of clipping, and a loud peak at 2.6 kHz",
  tags: [:amp, :screaming, :distorted, :bright, :organ],
  meta: { origin: "From bin/synths/house_organ.rb, house-organ-1, 2026-12-23." }
inputs input: :audio
param :drive, (0.25..4.0).at(1.0), curve: :exp, description: "Drive into the amp: 1 as named, less is cleaner, more is rougher (it gives back most of the level)"

((input.hp1(160).peq({ 1000 => 9.db }) * 9.3 * drive).softclip(0.05, 0.7).hp1(250) * 8 * drive).clip(-0.6, 0.6).peq({ 2600 => 9.db }).filter(:lowpass, cutoff: 9000, quality: 0.8) / drive ** 0.3 * -11.0.db
