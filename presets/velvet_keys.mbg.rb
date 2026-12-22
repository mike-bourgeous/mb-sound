# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 37,
  name: "velvet_keys",
  kind: :synth,
  saved: "2026-12-22T07:08:26Z",
  mb_sound: "0.12.0.usegit (41bd139)",
  from: "bin/synths/jungle_voices.rb",
  description: "A mellow electric piano with a halo: a soft FM body that barks when played hard, and a quiet string voice an octave up that swells in behind held notes, so chords bloom into a pad; the mod wheel deepens a slow side-to-side tremolo.",
  tags: [:keys, :electric_piano, :warm, :fm, :soft],
  meta: { origin: "From bin/synths/jungle_voices.rb, library-pack-1, 2026-12-21." },
  options: { patch: :velvet_keys }
inputs midi: :notes
param :bark, (0.0..5.0).at(1.6), description: "FM index at the strike (velocity squared scales it)"
param :halo, (0.0..1.0).at(0.35), description: "Level of the strings behind held notes"
param :swell, (0.05..6.0).at(1.6), description: "Seconds the strings take to swell in"
param :cutoff, (80.0..8000.0).at(1050.0), description: "The strings' lowpass cutoff in Hz at C4"
param :decay, (0.1..12.0).at(3.5), description: "The piano's decay in seconds at C4 (shorter up the keys)"
param :release, (0.02..6.0).at(0.45), description: "Release in seconds (the strings take twice as long)"

notes = Notes.new(midi)
fx = synth(notes, voices: 8) { |v|
  sig = v.velocity
  sig2 = v.keytrack
  sig3 = 2 ** (sig2 * -0.5)
  sig4 = v.hz
  sig5 = sig4.transpose(12).unison(3, detune: 0.12, detune_mode: :interp)
  fx2 = sig5.saw.lp4(v.aftertouch.around((sig - 0.75).around(sig2.around(cutoff, 0.5.oct), 0.5.oct), 1.5.oct), resonance: 0.05)
  (sig4.sine.pm((sig4.sine * (bark * (sig * sig * 1.3 + 0.15) * v.env(0.001, 0.6, 0.18, release, gm: false).no_velocity * sig3)).radians) + sig4.transpose(24).sine * v.env(0.001, 0.22, 0, 0.1, gm: false).no_velocity * sig * 0.22) * v.env(0.003, decay * sig3, 0, release, gm: false) + fx2 * v.env(swell, 0, 1, release * 2 + 0.2, gm: false) * halo * 0.5
}.filter(:highpass, cutoff: 20, quality: 0.7071)
sig = 4.3.hz.lfo * (notes.mod * 0.45 + 0.06)
stereo(fx * (1 - sig), fx * (sig + 1)) * 0.3366
