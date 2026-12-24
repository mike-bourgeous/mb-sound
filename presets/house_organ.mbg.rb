# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 37,
  name: "house_organ",
  kind: :synth,
  saved: "2026-12-24T06:37:37Z",
  mb_sound: "0.12.0.usegit (0cb6a66)",
  from: "bin/synths/house_organ.rb",
  description: "A drawbar house organ for basslines and chords: a hollow deep tone, a full one, or a thin bright one on one knob, a short percussive overtone as each key goes down, and a key click",
  tags: [:organ, :house, :keys, :drawbar],
  meta: { origin: "From bin/synths/house_organ.rb, house-organ-1, 2026-12-23." },
  options: { patch: :house_organ }
inputs midi: :notes
param :bars, (0.0..2.0).at(1.0), description: "Drawbars: 0 deep and hollow, 1 full, 2 thin and bright (jazz), fading between them"
param :perc, (0.0..2.0).at(1.0), description: "Level of the percussive overtone (harmonics 6 and 12) as a key goes down"
param :perc_decay, (0.02..0.6).at(0.12), description: "Seconds the percussive overtone takes to fall (0.4: a long ping)"
param :click, (0.0..1.7).at(0.8), description: "Key click"

synth(midi, voices: 8) { |v|
  o = v.hz.sine
  deep = o.chebyshev(h1: 1, h2: 0.06, h3: 0.28, h6: 0.23, h9: 0.02) * (1 - bars).aclip(0, 1)
  full = o.chebyshev(h1: 0.7, h2: 0.5, h3: 0.35, h6: 0.08, h9: 0.01) * (1 - (bars - 1).aabs).aclip(0, 1)
  jazz = o.chebyshev(h1: 0, h2: 0.5, h3: 0.4, h4: 0.18, h6: 0.35, h8: 0.01, h12: 0.12) * (bars - 1).aclip(0, 1)
  ping = o.chebyshev(h1: 0, h6: 0.7, h12: 0.4) * v.env(0, perc_decay, 0, 0.01) * perc
  snap = v.env(0, 0.002, 0, 0.002) * 0.5 + noise.hp1(1000).lp4(3000) * v.env(0, 0.012, 0, 0.005) * click
  ((deep + full + jazz + ping) * v.amp_env(0.001, 0.01, 1, 0.012) + snap * click) * -7.db
}.at(-2.5.db)
