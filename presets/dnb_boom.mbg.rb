# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 54,
  name: "dnb_boom",
  kind: :synth,
  saved: "2026-12-02T07:16:45Z",
  mb_sound: "0.12.0.usegit (0254da3)",
  from: "bin/synths/dnb.rb",
  description: "Drum & bass boom: the impact: a sine falling two octaves onto the note, into a hall.",
  meta: { origin: "From bin/synths/dnb.rb, first made by Kez Volta, a fictional modern EDM / UK drum & bass producer-DJ, for the song \"Tunnel Vision\" (bin/songs/tunnel_vision.rb) in the persona panel experiment of 2026-10-13 (research branch research-persona-edm)." },
  options: { patch: :boom, cutoff: nil, lfo_depth: nil, lfo_bars: nil, resonance: nil, slope: nil, low_cut: nil, drive: nil, glide: nil, attack: nil, release: nil, grit: nil, echo: nil }
inputs midi: :notes
param :decay, (0.01..8.0).at(1.2), description: "Amplitude decay in seconds (neuro 0.12: its filter envelope too; pluck 0.35, boom 1.2)"
param :drop, (0.0..4.0).at(2.0), description: "Boom pitch dive in octaves onto the note (2)"

(synth(midi, voices: 1, legato: false) { |n|
  dive = n.env(0, 0.25, 0, 0.1, curve: :linear, gm: false)
  ((n.freq * 2 ** (dive * drop)).tone * n.env(0.001, decay, 0, 0.3, gm: false) * 1.4).softclip(0.5, 0.95)
}.reverb(:hall, mix: 0.2, highpass: 200, level: -20.6735.db, output_channels: 2) * 0.4).at(3.5.db)
