# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 54,
  name: "organ_grit",
  kind: :effect,
  saved: "2026-12-24T09:16:01Z",
  mb_sound: "0.12.0.usegit (aadcab1)",
  from: "bin/synths/house_organ.rb",
  description: "Grit for organs: a burst at every zero crossing, quiet under the clean sound; heard most on low notes",
  tags: [:edge, :distorted, :organ],
  meta: { origin: "From bin/synths/house_organ.rb, house-organ-1, 2026-12-23." }
inputs input: :audio
param :amount, (0.0..0.4).at(0.1), description: "How much of the grit is mixed in"

(input * -17.5.db).blend(amount) { |s|
  s.shape_db({ -84.db => -84.db, -60.db => -20.db, -50.db => -50.db, 0.db => 0.db })
} * 17.5.db
