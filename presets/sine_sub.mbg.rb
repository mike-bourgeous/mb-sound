# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 26,
  name: "sine_sub",
  kind: :synth,
  saved: "2026-12-13T05:04:40Z",
  mb_sound: "0.12.0.usegit (0ee1d7f)",
  from: "bin/synths/song_voices.rb",
  description: "A sine sub: one voice, a sine under an amplitude envelope, with a dark saw and 2nd and 3rd harmonics to add (off by default) so it carries on small speakers.",
  tags: [:bass, :sub, :mono, :sine],
  meta: { origin: "From bin/synths/song_voices.rb (library-additions-1, 2026-12-12). The sine subs of the persona panel's songs (Kez Volta, Munro, Nev Ashdown, and Odile Farrant, second round, 2026-10-18), as one voice whose knobs reach each; the harmonics are the dnb sub's (bin/synths/dnb.rb)." },
  options: { patch: :sine_sub }
inputs midi: :notes
param :attack, (0.001..2.0).at(0.004), description: "Attack in seconds"
param :decay, (0.01..4.0).at(0.2), description: "Decay in seconds"
param :sustain, (0.0..1.0).at(0.9), description: "Sustain level 0..1"
param :release, (0.005..4.0).at(0.08), description: "Release in seconds"
param :saw, (0.0..1.0).at(0.0), description: "Level of a saw through a 300 Hz four-pole under the sine"
param :h2, (0.0..1.0).at(0.0), description: "2nd harmonic level (the dnb sub uses 0.2)"
param :h3, (0.0..1.0).at(0.0), description: "3rd harmonic level (the dnb sub uses 0.1)"

synth(midi, voices: 1) { |v|
  pitch = v.hz
  tone = pitch.sine.free(true) + pitch.saw.free(true).lp4(300, resonance: 0.1) * saw
  (tone + (pitch.transpose(12).sine.free(true) * h2 + pitch.transpose(19.019550008653873).sine.free(true) * h3)) * (h2 * h2 + h3 * h3 + 1) ** (-0.5) * v.amp_env(attack, decay, sustain, release)
}.at(-2.1.db)
