# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 53,
  name: "ambient_room",
  kind: :effect,
  saved: "2026-12-02T07:18:54Z",
  mb_sound: "0.12.0.usegit (0254da3)",
  from: "bin/synths/ambient.rb",
  description: "Ambient room: the dry sound plus a soft room, scaled by space.",
  meta: { origin: "From bin/synths/ambient.rb, first made by Kaede Rowntree, a fictional piano tuner turned field recordist, for the soundscape \"Tin Roof, Slow River\" (bin/songs/tin_roof.rb) in the persona panel experiment of 2026-10-13 (research branch research-persona-zen)." }
inputs input: :audio
param :space, (0.0..1.0).at(0.5), description: "Room level 0..1"

input.and_then(silence(16)) + input.reverb(room_size: 0.9, decay: 8, damping: 0.55, predelay: 0.03, dry: 0, wet: 1, level: 13.149.db) * space
