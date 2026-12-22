# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 37,
  name: "fretless_bass",
  kind: :synth,
  saved: "2026-12-22T07:08:27Z",
  mb_sound: "0.12.0.usegit (41bd139)",
  from: "bin/synths/jungle_voices.rb",
  description: "A round fretless bass: a saw and a triangle through a resonant four-pole that plucks, closes, and then opens again a moment later (the mwah of a fretless), over a clean sine at the note that keeps the low end steady; one mono voice that slides between overlapping notes, the mod wheel a slow finger vibrato.",
  tags: [:bass, :mono, :round, :fretless, :warm],
  meta: { origin: "From bin/synths/jungle_voices.rb, library-pack-1, 2026-12-21." },
  options: { patch: :fretless_bass }
inputs midi: :notes
param :cutoff, (60.0..5000.0).at(600.0), description: "Lowpass cutoff in Hz at C4 before the pluck and the mwah"
param :mwah, (0.0..1.0).at(0.6), description: "The second opening: how far, and how resonant (0: a plain plucked bass)"
param :sub, (0.0..1.0).at(0.5), description: "Level of the sine at the note, which the filter leaves alone"
param :glide, (0.0..0.6).at(0.06), description: "Slide between overlapping notes in seconds"
param :decay, (0.05..10.0).at(2.5), description: "Seconds a held note takes to settle to half"
param :release, (0.01..2.0).at(0.12), description: "Release in seconds"

synth(Notes.new(midi), voices: 1) { |v|
  sig = v.hz.glide(glide, legato: true).vibrato(4.6, depth: v.mod * 0.35)
  ((sig.saw.free(true) * 0.6 + sig.triangle.free(true) * 0.5).lp4(v.env(0.17, 0.55, 0.1, release, gm: false, curve: [-24, 24, 24]).no_velocity.around(v.env(0.001, 0.08, 0, 0.05, gm: false).no_velocity.around(v.aftertouch.around((v.velocity - 0.75).around(v.keytrack.around(cutoff, 0.5.oct), 2.0.oct), 1.5.oct), 2.5.oct), mwah * 2.4, curve: :pitch), resonance: mwah * 0.6) * (mwah * 0.5 + 1) + sig.sine.free(true) * sub) * v.env(0.004, decay, 0.5, release, gm: false).legato
} * 0.5655
