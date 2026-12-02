# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 17,
  name: "funk_kit",
  kind: :synth,
  saved: "2026-12-02T07:17:41Z",
  mb_sound: "0.12.0.usegit (0254da3)",
  from: "bin/synths/funk.rb",
  description: "Funk beat: mouth drums: a short, dry TR-808 kit (kick, snare, hats; GM notes) half through a formant mouth.",
  meta: { origin: "From bin/synths/funk.rb, first made by Tiko Marvell, a fictional funk / neo-soul live looper, for the set \"Loop Church\" (bin/songs/loop_church.rb) in the persona panel experiment of 2026-10-13 (research branch research-persona-looper)." },
  options: { patch: :beat, dub: nil, keep: nil, bite: nil, body: nil, cutoff: nil, glide: nil, echo: nil, attack: nil, decay: nil, release: nil }
inputs midi: :notes

sig = tr808(midi, only: [:kick, :snare, :closed_hat, :open_hat], velocity_curve: :midi, kick: { tune: 56, decay: 0.32, tone: 0.25 }, snare: { tune: 210, decay: 0.16, tone: 0.55, snappy: 0.75 }, closed_hat: { decay: 0.035, tone: 0.5 }, open_hat: { decay: 0.22 }, seed: drawn_seed(900450186894289455))
((sig * 0.55 + sig.formant(:o, :u, morph: 0.4, width: 1.6) * 0.7).softclip(0.7, 0.95) * 2.0).at(1.5.db)
