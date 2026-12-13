# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 25,
  name: "membrane_thud",
  kind: :synth,
  saved: "2026-12-13T02:45:09Z",
  mb_sound: "0.12.0.usegit (f98349c)",
  from: "bin/synths/song_voices.rb",
  description: "A membrane thud: a drum head gliding down onto 46 Hz, softclipped, like a fist on a roof, with an optional burst of dark noise; the note's pitch is ignored.",
  tags: [:drum, :thud, :low, :ambient],
  meta: { origin: "From bin/synths/song_voices.rb (library-additions-1, 2026-12-12). First made by Kaede Rowntree, a fictional ambient composer, for her piece in the persona panel's second round (2026-10-18)." },
  options: { patch: :membrane_thud }
inputs midi: :notes
param :tune, (20.0..200.0).at(46.0), description: "Drum head frequency in Hz (after the glide)"
param :burst, (0.0..4.0).at(0.0), description: "Level of a 90 ms burst of dark noise under the head (0: none, as in the song)"
param :decay, (0.1..8.0).at(1.4), description: "Drum head decay in seconds"

sig = midi.trigger
(noise(:brown).filter(:lowpass, cutoff: 140, quality: 0.7) * adsr(0.002, 0.09, 0, 0.05, trigger: sig, curve: 30) * burst + sig.resonate(:membrane, tune, glide: 5, glide_time: 0.18, decay: decay, normalize: true) * 0.5).softclip(0.6, 0.98).pan(0).at(10.6.db)
