# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 53,
  name: "warm_sub",
  kind: :synth,
  saved: "2026-12-22T07:07:09Z",
  mb_sound: "0.12.0.usegit (edb0b78)",
  from: "bin/synths/drop_voices.rb",
  description: "A warm sub: one clean sine whose second to fifth harmonics bloom after the note starts, so it speaks on small speakers while the low end stays pure; it keeps its power as it warms, harder notes are warmer, and the mod wheel or aftertouch turns it into a hum.",
  tags: [:bass, :sub, :mono, :warm, :clean],
  meta: { origin: "From bin/synths/drop_voices.rb (library-pack-1, 2026-12-21)." },
  options: { patch: :warm_sub }
inputs midi: :notes
param :warmth, (0.0..1.0).at(0.5), description: "Level of the harmonics (0: a pure sine)"
param :bloom, (0.005..1.5).at(0.12), description: "Seconds the harmonics take to rise after a note starts"
param :glide, (0.0..0.5).at(0.05), description: "Glide in seconds into a note that overlaps or touches the last one"
param :attack, (0.002..0.5).at(0.006), description: "Attack in seconds"
param :release, (0.01..2.0).at(0.08), description: "Release in seconds"

synth(midi, voices: 1, legato: :touching) { |v|
  f = v.hz.glide(glide, legato: true)
  amp = v.amp_env(attack, 0.4, 0.9, release, gm: false).legato(:touching)
  rise = v.env(bloom, 0.9, 0.6, release, gm: false).no_velocity
  lean = (v.mod + v.aftertouch).aclip(0, 1)
  hum = (warmth * (v.velocity * 0.8 + 0.4) + lean * 0.6) * rise
  upper = f.transpose(12).sine.free(true) * 0.8 + f.transpose(19.019550008653873).sine.free(true) * 0.6 + (f.transpose(24).sine.free(true) * 0.6 + f.transpose(27.863137138648348).sine.free(true) * 0.45) * hum
  (f.sine.free(true) + upper * hum) * (hum * hum + 1) ** (-0.5) * amp
}.at(-2.6.db)
