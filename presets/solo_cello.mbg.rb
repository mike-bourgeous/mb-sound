# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 37,
  name: "solo_cello",
  kind: :synth,
  saved: "2026-12-22T07:00:11Z",
  mb_sound: "0.12.0.usegit (b812a9c)",
  from: "bin/synths/studio_voices.rb",
  description: "Solo cello: one bowed string through a wooden body, gliding between overlapping notes, its vibrato arriving late; velocity is bow weight, aftertouch digs in, and the mod wheel adds vibrato",
  tags: [:lead, :strings, :bowed, :mono, :expressive],
  meta: { origin: "From bin/synths/studio_voices.rb, library-pack-1 (pack E), 2026-12-21." },
  options: { patch: :solo_cello }
inputs midi: :notes
param :attack, (0.01..2.0).at(0.08), description: "Bow attack in seconds"
param :bow, (0.0..1.0).at(0.45), description: "Bow weight: 0 a dark flautando, 1 bright and gritty"
param :vibrato, (0.0..0.8).at(0.22), description: "Vibrato depth in semitones (it arrives over the first second of a note)"
param :air, (0.0..1.0).at(0.35), description: "Rosin: noise as the string slips, strongest at the start of a stroke"
param :glide, (0.0..0.6).at(0.07), description: "Slide between overlapping notes in seconds"
param :release, (0.03..3.0).at(0.2), description: "Release in seconds"

(synth(Notes.new(midi), voices: 1, retrigger: :reuse) { |v|
  sig = drift(1.3, range: -0.03..0.03)
  sig2 = v.velocity
  osc = v.hz.glide(glide, legato: true).transpose(sig).vibrato(5.4, depth: vibrato * v.env(0.9, 0, 1, 0.3, gm: false).no_velocity + v.mod * 0.3).saw.free(true)
  osc2 = noise
  (osc.filter(:lowpass, cutoff: (620 * 2 ** (v.keytrack * 0.5 + (bow * 2.4 + sig2 * 2.2 + v.aftertouch * 1.6 - 0.8) * v.env(attack * 1.4, 0.7, 0.75, 0.3, gm: false).no_velocity.legato)).aclip(80, 14000), quality: 0.65) + osc2.filter(:bandpass, cutoff: 2600, quality: 0.6) * (osc * 0.5 + 0.5) ** 6 * air * (v.env(0.002, 0.11, 0.14, 0.08, gm: false).no_velocity * 2.2)) * v.env(attack, 0.5, 0.88, release, gm: false).no_velocity.legato * (sig2 * 0.6 + 0.4)
}.filter(:highpass, cutoff: 65, quality: 0.8).peq(105.hz => [3.db, 2.5], 220.hz => [4.db, 3.0], 410.hz => [3.db, 3.0], 700.hz => [3.db, 2.0], 1300.hz => [-5.db, 1.2], 2600.hz => [6.db, 1.0]) * 0.33).at(-3.5.db)
