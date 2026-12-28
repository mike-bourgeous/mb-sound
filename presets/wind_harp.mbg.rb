# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 54,
  name: "wind_harp",
  kind: :synth,
  saved: "2026-12-22T09:52:22Z",
  mb_sound: "0.12.0.usegit (5ae96ae)",
  from: "bin/synths/ambient_voices.rb",
  description: "A harp the wind plays: one string per key, no fingers, its harmonics waking and fading as the gusts rise and drop. Velocity and the mod wheel or aftertouch are the strength of the wind: calm stays on the low harmonics, a gale whistles up high.",
  tags: [:pad, :strings, :weather, :airy, :evolving],
  meta: { origin: "From bin/synths/ambient_voices.rb, library-pack-1, 2026-12-21." },
  options: { patch: :wind_harp }
inputs midi: :notes
param :wind, (0.0..1.0).at(0.3), description: "Strength of the wind: 0 a breath on the lowest harmonics, 1 a gale on the high ones"
param :gusts, (0.0..1.0).at(0.5), description: "How much the wind comes and goes"
param :decay, (0.1..15.0).at(2.5), description: "Seconds the string rings: short is airy, long is glassy"
param :attack, (0.01..10.0).at(1.2), description: "Attack in seconds"
param :release, (0.05..15.0).at(2.5), description: "Release in seconds"

synth(midi, voices: 6) { |v|
  sig = drift(0.3, range: -1..1, jitter: 0.4)
  sig2 = drift(1.3, range: -0.35..0.35)
  fx = (wind * (0.5 + 0.6 * v.velocity) + (v.mod + v.aftertouch).aclip(0, 1) * 0.6 + (sig + sig2) * gusts * 0.45).aclip(0.02, 1.2)
  osc = noise
  sig3 = v.freq
  sig4 = osc.resonate([[1.0000299995500135, 1.0, 1.0, 0.5], [2.000239985601728, 1.0, 0.841, 0.7071067811865476], [3.0008098906795144, 1.0, 0.76, 0.8660254037844386], [4.001919539421052, 1.0, 0.707, 1.0], [5.0037485948036995, 1.0, 0.669, 1.118033988749895], [6.006476504574042, 1.0, 0.639, 1.224744871391589], [7.010282447947444, 1.0, 0.615, 1.3228756555322954], [8.015345282643787, 1.0, 0.595, 1.4142135623730951], [9.021843492324615, 1.0, 0.577, 1.5], [10.029955134495868, 1.0, 0.562, 1.5811388300841898], [11.03985778893913, 1.0, 0.549, 1.6583123951777], [12.051728506732967, 1.0, 0.537, 1.7320508075688772], [13.065743759924269, 1.0, 0.527, 1.8027756377319946], [14.082079391908001, 1.0, 0.517, 1.8708286933869707], [15.100910568571686, 1.0, 0.508, 1.9364916731037085], [16.122411730259216, 1.0, 0.5, 2.0]], sig3, decay: decay, beat: 0.4, normalize: false, spread: 0.7) * (decay ** (-0.5) * 0.012)
  (sig4.filter(:bandpass, cutoff: (sig3 * (1 + fx * 7)).aclip(40, 14000), quality: 1.4) + sig4.filter(:lowpass, cutoff: sig3 * 1.2, quality: 0.8) * 0.8) * (0.55 + fx * 0.3) * v.env(attack, 0, 1, release, gm: false, curve: :gentle).no_velocity * 0.32
}
