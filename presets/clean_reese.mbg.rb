# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 25,
  name: "clean_reese",
  kind: :synth,
  saved: "2026-12-13T02:47:01Z",
  mb_sound: "0.12.0.usegit (f98349c)",
  from: "bin/synths/song_voices.rb",
  description: "A clean Reese: six detuned saws in one gliding voice with no drive, a 2-pole lowpass the mod wheel sweeps from 83 Hz to 3.9 kHz, a fast compressor, two tempo echoes panned apart, mono below 500 Hz.",
  tags: [:bass, :mono, :dnb, :echo],
  meta: { origin: "From bin/synths/song_voices.rb (library-additions-1, 2026-12-12). A part of one of the maintainer's old songs, rebuilt from library pieces when the song's project was converted into mb-sound and matched to his own render by ear (2026-11)." },
  options: { patch: :clean_reese }
inputs midi: :notes
param :cutoff, (20.0..2000.0).at(83.0), description: "Lowpass cutoff in Hz with the mod wheel (CC 1) down"
param :sweep, (0.0..8.0).at(5.554), description: "Octaves the mod wheel opens the cutoff (5.55: 83 Hz to 3.9 kHz)"
param :volume, (0.0..4.0).at(1.0), description: "Gain into the compressor (how hard it works)"
param :echo, (0.0..4.0).at(1.0), description: "Echo level (1: both taps about -14 dB)"

notes = Notes.new(midi)
sig = (synth(notes, voices: 1, seed: 7) { |v|
  v.hz.glide(0.035, legato: true).unison(6, detune: 0.32, spread: 0.5) { |p, _i|
    p.saw
  } * v.env(0.004, 0.25, 0.85, 0.06, gm: false).legato
}.filter(:lowpass, cutoff: cutoff * 2 ** (sweep * notes.cc(1, default: 64, name: "Reese cutoff")), quality: 0.71).filter(:highpass, cutoff: 34.3, quality: 0.7) * volume * -13.7.db).width(0.1).compress(threshold: -25.0.db, ratio: 4.1, attack: 0.00035, release: 0.035, makeup: 0.0.db)
sig2 = sig.mono
sig3 = (sig2.filter(:lowpass, cutoff: 20000.0, quality: 0.7071).filter(:highpass, cutoff: 107.0, quality: 0.7071).delay(1.n4, feedback: 0.62, dry: 0, wet: echo * 0.196, max_delay: 8.0) { |fb|
  fb.filter(:lowpass, cutoff: 20000.0, quality: 0.7071).filter(:highpass, cutoff: 107.0, quality: 0.7071)
}.pan(-0.8) + sig2.filter(:lowpass, cutoff: 20000.0, quality: 0.7071).filter(:highpass, cutoff: 107.0, quality: 0.7071).delay(15.n64, feedback: 0.68, dry: 0, wet: echo * 0.1988, max_delay: 8.0) { |fb|
  fb.filter(:lowpass, cutoff: 20000.0, quality: 0.7071).filter(:highpass, cutoff: 107.0, quality: 0.7071)
}.pan(0.8) + sig * 1.0).mid_side
(channels(sig3[0], sig3[1].filter(:highpass, cutoff: 500.0, quality: 0.7071)).from_mid_side * 20.2.db).at(-4.2.db)
