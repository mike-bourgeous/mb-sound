# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 53,
  name: "clean_reese",
  kind: :synth,
  saved: "2026-12-13T05:04:40Z",
  mb_sound: "0.12.0.usegit (0ee1d7f)",
  from: "bin/synths/song_voices.rb",
  description: "A clean Reese: six detuned saws in one gliding voice with no drive, a 2-pole lowpass the mod wheel sweeps from 83 Hz to 3.9 kHz, nearly mono; dry (bass_echo_bus is the bus it played through).",
  tags: [:bass, :mono, :dnb],
  meta: { origin: "From bin/synths/song_voices.rb (library-additions-1, 2026-12-12). A part of one of the maintainer's old songs, rebuilt from library pieces when the song's project was converted into mb-sound and matched to his own render by ear (2026-11)." },
  options: { patch: :clean_reese }
inputs midi: :notes
param :cutoff, (20.0..2000.0).at(83.0), description: "Lowpass cutoff in Hz with the mod wheel (CC 1) down"
param :sweep, (0.0..8.0).at(5.554), description: "Octaves the mod wheel opens the cutoff (5.55: 83 Hz to 3.9 kHz)"
param :glide, (0.001..1.0).at(0.035), description: "Glide time in seconds into a note that overlaps or touches the last one"

notes = Notes.new(midi)
synth(notes, voices: 1, seed: 7, legato: :touching) { |v|
  v.hz.glide(glide, legato: true).unison(6, detune: 0.32, spread: 0.5) { |p, _i|
    p.saw
  } * v.env(0.004, 0.25, 0.85, 0.06, gm: false).legato(:touching)
}.filter(:lowpass, cutoff: cutoff * 2 ** (sweep * notes.cc(1, default: 64, name: "Reese cutoff")), quality: 0.71).filter(:highpass, cutoff: 34.3, quality: 0.7).width(0.1).at(-3.7.db)
