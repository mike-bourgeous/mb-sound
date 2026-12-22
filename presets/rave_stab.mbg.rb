# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 37,
  name: "rave_stab",
  kind: :synth,
  saved: "2026-12-22T07:13:07Z",
  mb_sound: "0.12.0.usegit (a19189b)",
  from: "bin/synths/jungle_voices.rb",
  description: "A rave stab: every key plays a whole chord, moved in parallel like a sampled one, from a bare fifth through minor and minor seventh to minor ninth on a knob, its saws snapping shut through a resonant four-pole and then an old sampler's 16 kHz output; velocity, the mod wheel, and aftertouch open it.",
  tags: [:hook, :rave, :chord, :saw],
  meta: { origin: "From bin/synths/jungle_voices.rb, library-pack-1, 2026-12-21." },
  options: { patch: :rave_stab }
inputs midi: :notes
param :chord, (0.0..1.0).at(0.66), description: "The chord: 0 a fifth, 0.33 minor, 0.66 minor seventh, 1 minor ninth (notes fade in between)"
param :cutoff, (80.0..8000.0).at(1100.0), description: "Lowpass cutoff in Hz at C4 once the envelope has fallen"
param :reso, (0.0..0.95).at(0.2), description: "Resonance 0..1"
param :fenv, (0.0..5.0).at(2.0), unit: "oct", description: "Octaves the envelope opens the filter at the strike"
param :decay, (0.02..4.0).at(0.35), description: "Seconds the filter takes to close (the level falls to half over twice as long)"
param :release, (0.01..3.0).at(0.12), description: "Release in seconds"
param :grit, (0.0..1.0).at(0.35), description: "How much of the sound plays at 16 kHz, aliasing like an old sampler"

synth(Notes.new(midi), voices: 4) { |v|
  sig = v.hz
  ((0 + sig.transpose(0).saw * 1.0 + sig.transpose(0.1).saw * 0.8 + sig.transpose(7.03).saw * 0.8 + sig.transpose(2.97).saw * ((chord * 3 - 0).aclip(0, 1) * 0.8) + sig.transpose(10.04).saw * ((chord * 3 - 1).aclip(0, 1) * 0.75) + sig.transpose(13.95).saw * ((chord * 3 - 2).aclip(0, 1) * 0.7) + sig.transpose(12).square * 0.4) * 0.3).lp4(v.env(0.001, decay, 0, release, gm: false).no_velocity.around(v.aftertouch.around(v.mod.around((v.velocity - 0.75).around(v.keytrack.around(cutoff, 0.5.oct), 2.0.oct), 2.0.oct), 1.5.oct), fenv), resonance: reso) * v.env(0.001, decay * 2, 0.45, release, gm: false)
}.filter(:highpass, cutoff: 130, quality: 0.7071).decimate(16000, mix: grit) * 1.4565
