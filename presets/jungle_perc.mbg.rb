# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 17,
  name: "jungle_perc",
  kind: :synth,
  saved: "2026-12-02T07:17:13Z",
  mb_sound: "0.12.0.usegit (0254da3)",
  from: "bin/synths/jungle.rb",
  description: "90s jungle perc: a ride, shaker, and crash kit (GM notes).",
  meta: { origin: "From bin/synths/jungle.rb, first made by Nev Ashdown (Skylark Junction), a fictional 90s atmospheric jungle producer, for the song \"Memory Card\" (bin/songs/memory_card.rb) in the persona panel experiment of 2026-10-13 (research branch research-persona-jungle)." },
  options: { patch: :perc, cutoff: nil, grit: nil, glide: nil, attack: nil, decay: nil, release: nil, echo: nil }
inputs midi: :notes

tr808(midi, cymbal: { decay: 0.9, tone: 0.7, level: 0.4 }, maracas: { decay: 0.05, level: 0.3 }, rimshot: { level: 0.2 }, accent: 6.db, seed: drawn_seed(900450186894289455)).filter(:highpass, cutoff: 300, quality: 0.7).at(15.3.db)
