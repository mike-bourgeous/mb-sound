# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 37,
  name: "bowl_cloud",
  kind: :synth,
  saved: "2026-12-22T11:06:55Z",
  mb_sound: "0.12.0.usegit (1d88df6)",
  from: "bin/synths/ambient_voices.rb",
  description: "A struck bowl held still: long grains from inside its ring, hanging over each other and tuned to the key, some of them an octave up.  The mod wheel and aftertouch move through the bowl, from its afterglow back toward the strike; harder notes are louder and brighter.",
  tags: [:pad, :granular, :grains, :cloud, :metal, :slow],
  meta: { origin: "From bin/synths/ambient_voices.rb, library-pack-1, 2026-12-21." },
  options: { patch: :bowl_cloud }
inputs midi: :notes
param :position, (0.0..0.9).at(0.6), description: "Where in the bowl's ring the grains come from: 0 the strike, 0.9 the last of it"
param :size, (0.02..2.0).at(0.45), description: "Grain length in seconds"
param :density, (1.0..40.0).at(18.0), description: "Grains per second"
param :above, (0.0..1.0).at(0.25), description: "Share of the grains an octave up"
param :attack, (0.005..10.0).at(1.4), description: "Attack in seconds"
param :release, (0.02..15.0).at(3.5), description: "Release in seconds"
asset "assets/bowl_source.flac", sha256: "e27b83a39184b8d4dc937486b47011a75f5b5ad1ca1eaa7a8f00ff2c136ade89"

synth(midi, voices: 5) { |v|
  sig = drift(200, range: 0..1, smooth: :step)
  sig2 = v.freq
  sig3 = Sample["assets/bowl_source.flac"].grains(freq: sig2, trigger: v.trigger, max_grains: 16, density: density, size: size, position: (position - (v.mod + v.aftertouch).aclip(0, 1) * 0.55).aclip(0.02, 0.9), spread: 0.08, pitch: ((above - sig) * 120.db).aclip(0, 12), pitch_spread: 0.05, pan_spread: 0.8)
  sig3.filter(:lowpass, cutoff: (sig2 * 2 ** (1 + v.velocity * 3)).aclip(100, 14000), quality: 0.6) * v.env(attack, 0, 1, release, gm: false, curve: :gentle) * 0.066
}
