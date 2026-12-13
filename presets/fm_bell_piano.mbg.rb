# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 25,
  name: "fm_bell_piano",
  kind: :synth,
  saved: "2026-12-13T02:45:09Z",
  mb_sound: "0.12.0.usegit (f98349c)",
  from: "bin/synths/song_voices.rb",
  description: "An FM bell piano: two-operator FM with a modulator two octaves up whose bright strike falls away in a third of a second, a quiet sine an octave up, a decay of about a second and a half.",
  tags: [:keys, :fm, :bright],
  meta: { origin: "From bin/synths/song_voices.rb (library-additions-1, 2026-12-12). First made by Nev Ashdown, a fictional 90s jungle producer, for his long jungle piece in the persona panel's third round (2026-11)." },
  options: { patch: :fm_bell_piano }
inputs midi: :notes
param :index, (0.0..4000.0).at(900.0), description: "FM depth at the strike in Hz"
param :octave, (0.0..1.0).at(0.15), description: "Level of the sine an octave up"
param :decay, (0.05..8.0).at(1.4), description: "Amplitude decay in seconds"
param :release, (0.01..8.0).at(0.9), description: "Amplitude release in seconds"

synth(midi, voices: 6) { |v|
  strike = v.env(0.001, 0.35, 0.05, 0.4)
  sig = v.hz
  (sig.fm(sig.transpose(24).sine * strike * index).sine + sig.transpose(12).sine.at(octave)) * v.amp_env(0.002, decay, 0.0, release)
}.at(-4.8.db)
