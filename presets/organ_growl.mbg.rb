# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 37,
  name: "organ_growl",
  kind: :effect,
  saved: "2026-12-24T06:37:37Z",
  mb_sound: "0.12.0.usegit (0cb6a66)",
  from: "bin/synths/house_organ.rb",
  description: "A driven amp for organs: two stages of rough mids, less low end, a bump at 1.8 kHz",
  tags: [:amp, :rough, :dirty, :organ],
  meta: { origin: "From bin/synths/house_organ.rb, house-organ-1, 2026-12-23." }
inputs input: :audio
param :drive, (0.25..4.0).at(1.0), curve: :exp, description: "Drive into the amp: 1 as named, less is cleaner, more is rougher (it gives back most of the level)"

((input.hp1(120) * 5.3 * drive).softclip(0.1, 0.7).hp1(200) * 4 * drive).softclip(0.05, 0.6).peq({ 1800 => 7.db }).filter(:lowpass, cutoff: 6000, quality: 0.8) / drive ** 0.4 * -6.0.db
