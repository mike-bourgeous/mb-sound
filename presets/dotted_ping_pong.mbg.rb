# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 25,
  name: "dotted_ping_pong",
  kind: :effect,
  saved: "2026-12-13T03:23:56Z",
  mb_sound: "0.12.0.usegit (72b85eb)",
  from: "bin/synths/song_voices.rb",
  description: "A ping-pong echo of three eighths a hop, the first repeat on the right; built for the square pluck.",
  meta: { origin: "From bin/synths/song_voices.rb (library-additions-1, 2026-12-12). A part of one of the maintainer's old songs, rebuilt from library pieces when the song's project was converted into mb-sound and matched to his own render by ear (2026-11)." }
inputs input: :audio
param :wet, (0.0..1.0).at(0.7943), description: "Echo level over the dry signal"
param :feedback, (0.0..0.95).at(0.66), description: "Echo feedback"

input.ping_pong(3.n8, feedback: feedback, wet: wet).swap
