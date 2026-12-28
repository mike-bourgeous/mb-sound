# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 54,
  name: "glass_bell",
  kind: :synth,
  saved: "2026-12-22T07:08:26Z",
  mb_sound: "0.12.0.usegit (41bd139)",
  from: "bin/synths/jungle_voices.rb",
  description: "A clear glass bell: a sine phase-modulated at three times its pitch, so the strike is hollow and glassy but in tune, falling to a pure tone, with a short tick on top and a shimmer two octaves up beating slowly across the stereo field; harder notes and the mod wheel are brighter.",
  tags: [:keys, :fm, :bright, :clear],
  meta: { origin: "From bin/synths/jungle_voices.rb, library-pack-1, 2026-12-21." },
  options: { patch: :glass_bell }
inputs midi: :notes
param :bright, (0.0..5.0).at(1.4), description: "Modulation index in radians at the strike (velocity scales it)"
param :tick, (0.0..1.0).at(0.35), description: "Level of the tick, a 50 ms sine near seven times the pitch"
param :shimmer, (0.0..1.0).at(0.3), description: "Level of the two sines two octaves up"
param :width, (0.0..1.0).at(0.7), description: "How far apart the shimmer's two sines sit"
param :decay, (0.1..12.0).at(3.2), description: "Decay in seconds at C4 (shorter up the keys)"
param :release, (0.02..8.0).at(1.2), description: "Release in seconds"

synth(Notes.new(midi), voices: 8) { |v|
  sig = 2 ** (v.keytrack * -0.5)
  sig2 = v.velocity
  sig3 = v.hz
  sig4 = v.freq
  sig5 = v.env(0.002, decay * 0.5, 0, release, gm: false) * shimmer * 0.5
  sig6 = sig3.transpose(23.97).sine * sig5
  sig7 = sig3.transpose(24.03).sine * sig5
  sig8 = 1 - width
  sig9 = sig3.sine.pm(((sig4 * 3).tone.sine * (bright * (sig2 + 0.25) * v.env(0, 0.55, 0.06, release, gm: false).no_velocity * sig * (v.mod * 2 + 1))).radians) * v.env(0.002, decay * sig, 0, release, gm: false) + (sig4 * 7.03).tone.sine * v.env(0.001, 0.05, 0, 0.03, gm: false).no_velocity * sig2 * tick * 0.7
  stereo(sig9 + sig6 + sig7 * sig8, sig9 + sig7 + sig6 * sig8)
} * 0.2923
