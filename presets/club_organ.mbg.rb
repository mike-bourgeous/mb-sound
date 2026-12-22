# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 37,
  name: "club_organ",
  kind: :synth,
  saved: "2026-12-22T21:11:09Z",
  mb_sound: "0.12.0.usegit (d724d61)",
  from: "bin/synths/club_voices.rb",
  description: "A plain organ bass: a round triangle with one thin, bright wave a few harmonics above it, and nothing else; it speaks at once and settles, short lines low down or stabs higher up.",
  tags: [:bass, :organ, :house, :garage, :simple],
  meta: { origin: "From bin/synths/club_voices.rb, library-pack-1, 2026-12-22." },
  options: { patch: :club_organ }
inputs midi: :notes
param :upper, (2.0..8.0).at(4.0), description: "Which harmonic the bright wave plays, rounded: 4 two octaves up, 6 a fifth above that, 8 three octaves"
param :mix, (0.0..1.0).at(0.35), description: "Level of the bright wave against the round one"
param :cutoff, (150.0..9000.0).at(1800.0), curve: :exp, unit: "Hz", description: "Lowpass at C2 (follows the keys by half; the strike opens it a little)"
param :decay, (0.1..6.0).at(1.9), curve: :exp, unit: "s", description: "Seconds the level takes to fall to its held share"
param :hold, (0.0..1.0).at(0.4), description: "Level kept while the key is held: 0 a pluck, 1 an organ"
param :release, (0.02..2.0).at(0.2), curve: :exp, unit: "s", description: "Release in seconds"

synth(midi, voices: 4) { |v|
  low = v.hz.triangle
  above = v.freq * upper.aquantize(1)
  high = above.tone.pulse(0.2) * ((20000 - above) / 4000).aclip(0, 1)
  strike = v.env(0.002, 0.3, 0, 0.1, gm: false).no_velocity
  cut = cutoff * 2 ** ((v.number - 36) / 24.0 + strike * 0.8 + v.velocity * 1.2 - 0.9 + (v.cc(1) + v.aftertouch).aclip(0, 1) * 2)
  (low + high * mix * 0.8).filter(:lowpass, cutoff: cut.aclip(40, 16000), quality: 0.7) * v.env(0.002, decay, hold, release, gm: false).sensitivity(0.35..1)
}.softclip(0.95, 1.6).at(-3.1.db)
