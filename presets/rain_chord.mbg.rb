# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 37,
  name: "rain_chord",
  kind: :synth,
  saved: "2026-12-23T00:10:51Z",
  mb_sound: "0.12.0.usegit (a154b2f)",
  from: "bin/synths/ambient_voices.rb",
  description: "Rain that falls on whatever chord you hold: each key is a small roof, drops landing on its note, its octave, and its twelfth by chance, some left, some right; let go and the last ones ring out.  Velocity is the size of the drops; the mod wheel and aftertouch bring the downpour.",
  tags: [:pad, :pluck, :drops, :weather, :generative],
  meta: { origin: "From bin/synths/ambient_voices.rb, library-pack-1, 2026-12-21." },
  options: { patch: :rain_chord }
inputs midi: :notes
param :rate, (0.1..400.0).at(2.2), curve: :exp, description: "Drops per second on each held key: a drip, a shower, then a sizzle"
param :height, (0.0..1.0).at(0.5), description: "How many land high: 0 all on the note, 1 mostly above it"
param :tone, (0.0..1.0).at(0.45), description: "Hardness of the drops: 0 moss, 1 tin"
param :decay, (0.05..12.0).at(1.6), description: "Seconds each drop rings"
param :attack, (0.005..10.0).at(0.4), description: "Seconds the rain takes to arrive"
param :release, (0.01..12.0).at(1.2), description: "Seconds it takes to pass"

synth(midi, voices: 6) { |v|
  env = v.env(attack, 0, 1, release, gm: false).no_velocity
  sig = 1 + (v.mod + v.aftertouch).aclip(0, 1) * 7
  sig2 = rate * sig * (env * 0.7 + 0.3)
  sig3 = v.velocity
  sig4 = 500 * 2 ** (tone * 4 + sig3 - 0.5)
  sig5 = v.freq
  sig6 = dust(sig2 * (1 - height * 0.6), range: 0.12..1.0)
  sig7 = dust(sig2 * (0.15 + height * 0.5), range: 0.12..1.0)
  sig8 = dust(sig2 * (height * 0.45), range: 0.12..1.0)
  sig9 = dust(sig2 * (height * 0.3), range: 0.12..1.0)
  (v.trigger.ringdown.filter(:lowpass, cutoff: sig4, quality: 0.6).resonate(:marimba, sig5, decay: decay, normalize: false).pan(0) * 0.6 + ((sig6 * env).filter(:lowpass, cutoff: sig4, quality: 0.6).filter(:highpass, cutoff: 25, quality: 0.7).resonate([[1.0, 1.0, 1.0], [3.93, 0.3, 0.35], [9.2, 0.1, 0.18]], sig5 * 1, decay: decay * 1.0, normalize: false).pan(-0.25) + (sig7 * env).filter(:lowpass, cutoff: sig4, quality: 0.6).filter(:highpass, cutoff: 25, quality: 0.7).resonate([[1.0, 1.0, 1.0], [3.93, 0.3, 0.35], [9.2, 0.1, 0.18]], sig5 * 2, decay: decay * 0.8, normalize: false).pan(0.45) + (sig8 * env).filter(:lowpass, cutoff: sig4, quality: 0.6).filter(:highpass, cutoff: 25, quality: 0.7).resonate([[1.0, 1.0, 1.0], [3.93, 0.3, 0.35], [9.2, 0.1, 0.18]], sig5 * 3, decay: decay * 0.65, normalize: false).pan(-0.6) + (sig9 * env).filter(:lowpass, cutoff: sig4, quality: 0.6).filter(:highpass, cutoff: 25, quality: 0.7).resonate([[1.0, 1.0, 1.0], [3.93, 0.3, 0.35], [9.2, 0.1, 0.18]], sig5 * 4, decay: decay * 0.55, normalize: false).pan(0.7)) * (0.4 + 0.6 * sig3) * (rate * sig / 2.2) ** (-0.25) * (rate * sig / 60 + 1) ** (-0.25)) * (decay / 1.6) ** (-0.3) * v.env(0, 0, 1, release + decay, gm: false, curve: [12, 60, -30]).no_velocity * 0.615
}
