# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 25,
  name: "chorus_autopan",
  kind: :effect,
  saved: "2026-12-13T03:26:21Z",
  mb_sound: "0.12.0.usegit (72b85eb)",
  from: "bin/synths/song_voices.rb",
  description: "A Juno chorus (mode II) and an autopan swinging every dotted quarter; built for the low fifth pad.",
  meta: { origin: "From bin/synths/song_voices.rb (library-additions-1, 2026-12-12). Fitted by ear and measurement to a recording of a hardware synth pad in one of the maintainer's old songs (2026-11)." }
inputs input: :audio
param :mix, (0.0..1.0).at(0.66), description: "Chorus mix"
param :rate, (0.05..8.0).at(0.64), description: "Chorus rate in Hz"
param :depth, (-1.0..1.0).at(-0.648), description: "Autopan depth (the sign sets the side it starts toward)"

input.chorus(:juno2, mix: mix, rate: rate).balance(1.n4.dotted.hz.lfo.with_phase(0.0141) * depth, law: :constant_power)
