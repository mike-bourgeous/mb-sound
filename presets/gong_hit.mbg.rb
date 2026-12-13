# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 25,
  name: "gong_hit",
  kind: :synth,
  saved: "2026-12-13T02:45:09Z",
  mb_sound: "0.12.0.usegit (f98349c)",
  from: "bin/synths/song_voices.rb",
  description: "A gong hit: a sub diving three octaves onto 30 Hz, a struck gong mode at 70 Hz, a noise crack, and a hall; the note's pitch is ignored.",
  tags: [:film, :hit, :sub],
  meta: { origin: "From bin/synths/song_voices.rb (library-additions-1, 2026-12-12). First made by Odile Farrant, a fictional film, trailer, and game sound designer, for her trailer sketch and game cue in the persona panel's second round (2026-10-18)." },
  options: { patch: :gong_hit }
inputs midi: :notes
param :dive, (0.0..5.0).at(3.0), description: "Octaves the sub dives onto 30 Hz"
param :decay, (0.1..6.0).at(1.8), description: "Sub decay in seconds"
param :ring, (30.0..400.0).at(70.0), description: "Gong mode frequency in Hz"
param :crack, (0.0..2.0).at(0.5), description: "Noise crack level"
param :space, (0.0..1.0).at(0.25), description: "Hall reverb mix"

(synth(midi, voices: 2) { |v|
  fall = v.env(0.0005, 0.7, 0, 0.3, gm: false)
  sub = (2 ** (fall * dive) * 30).tone.sine * v.env(0.001, decay, 0, 0.6, gm: false)
  metal = v.trigger.resonate(:gong, ring, decay: 4) * 0.4
  snap = noise.filter(:lowpass, cutoff: 4000, quality: 0.7) * v.env(0.0005, 0.09, 0, 0.05, gm: false) * crack
  sub + metal + snap
} * 0.8).reverb(:hall, mix: space).at(-0.7.db)
