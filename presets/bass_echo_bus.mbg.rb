# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 25,
  name: "bass_echo_bus",
  kind: :effect,
  saved: "2026-12-13T03:23:56Z",
  mb_sound: "0.12.0.usegit (72b85eb)",
  from: "bin/synths/song_voices.rb",
  description: "A bass bus: a fast compressor, two tempo echoes of the mono signal panned apart (a quarter left, 15/16 of a quarter right), the side highpassed at 500 Hz; built for the clean Reese.",
  meta: { origin: "From bin/synths/song_voices.rb (library-additions-1, 2026-12-12). A part of one of the maintainer's old songs, rebuilt from library pieces when the song's project was converted into mb-sound and matched to his own render by ear (2026-11)." }
inputs input: :audio
param :drive, (0.0..4.0).at(1.0), description: "Gain into the compressor: how hard it works (the song's volume curve drove it)"
param :echo, (0.0..4.0).at(1.0), description: "Echo level (1: both taps about -14 dB)"

sig = (input * drive * -10.0.db).compress(threshold: -25.0.db, ratio: 4.1, attack: 0.00035, release: 0.035, makeup: 0.0.db)
sig2 = sig.mono
sig3 = (sig2.filter(:lowpass, cutoff: 20000.0, quality: 0.7071).filter(:highpass, cutoff: 107.0, quality: 0.7071).delay(1.n4, feedback: 0.62, dry: 0, wet: echo * 0.196, max_delay: 8.0) { |fb|
  fb.filter(:lowpass, cutoff: 20000.0, quality: 0.7071).filter(:highpass, cutoff: 107.0, quality: 0.7071)
}.pan(-0.8) + sig2.filter(:lowpass, cutoff: 20000.0, quality: 0.7071).filter(:highpass, cutoff: 107.0, quality: 0.7071).delay(15.n64, feedback: 0.68, dry: 0, wet: echo * 0.1988, max_delay: 8.0) { |fb|
  fb.filter(:lowpass, cutoff: 20000.0, quality: 0.7071).filter(:highpass, cutoff: 107.0, quality: 0.7071)
}.pan(0.8) + sig * 1.0).mid_side
channels(sig3[0], sig3[1].filter(:highpass, cutoff: 500.0, quality: 0.7071)).from_mid_side * 20.2.db
