# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 37,
  name: "neon_poly",
  kind: :synth,
  saved: "2026-12-22T07:00:13Z",
  mb_sound: "0.12.0.usegit (b812a9c)",
  from: "bin/synths/studio_voices.rb",
  description: "Neon poly: an eighties analog poly for stabs and wide chords, a saw and a drifting pulse with a sine under them, the filter snapping open and settling; harder notes open it further, the mod wheel holds it open",
  tags: [:analog, :chords, :retro, :synthwave],
  meta: { origin: "From bin/synths/studio_voices.rb, library-pack-1 (pack E), 2026-12-21." },
  options: { patch: :neon_poly }
inputs midi: :notes
param :cutoff, (60.0..10000.0).at(700.0), description: "Lowpass cutoff in Hz at C4 before the envelope"
param :reso, (0.0..0.9).at(0.2), description: "Resonance 0..1"
param :fenv, (0.0..5.0).at(2.6), description: "Filter envelope depth in octaves"
param :decay, (0.05..5.0).at(0.7), description: "Filter envelope decay in seconds"
param :attack, (0.001..2.0).at(0.006), description: "Attack in seconds"
param :release, (0.02..5.0).at(0.4), description: "Release in seconds"
param :chorus, (0.0..1.0).at(0.4), description: "Chorus mix"

(synth(Notes.new(midi), voices: 8, retrigger: :reuse) { |v|
  sig = drift(0.4, range: -0.03..0.03)
  sig2 = v.lfo(0.55, shape: :triangle, sync: :random, depth: 0.28)
  sig3 = v.hz
  ((sig3.transpose(sig).saw + sig3.transpose(sig * -1 + 0.08).pwm(sig2 + 0.5).square * 0.8 + sig3.transpose(-12).sine * 0.35) * 0.35).lp4((cutoff * 2 ** (v.keytrack * 0.5 + v.env(attack, decay, 0.3, release, gm: false).no_velocity * fenv * (v.velocity * 1.1 + 0.2) + v.mod * 2 + v.aftertouch)).aclip(40, 16000), resonance: reso) * v.env(attack, 1.2, 0.75, release, gm: false)
}.filter(:highpass, cutoff: 40, quality: 0.7).chorus(:juno1, mix: chorus) * 0.6).at(4.9.db)
