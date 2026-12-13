# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 25,
  name: "braam",
  kind: :synth,
  saved: "2026-12-13T02:45:09Z",
  mb_sound: "0.12.0.usegit (f98349c)",
  from: "bin/synths/song_voices.rb",
  description: "A braam: five detuned saws and a sine an octave down through a resonant lowpass opening over each note, softclipped, slow to swell and to fade, in a stadium reverb.",
  tags: [:film, :brass, :saw, :swell],
  meta: { origin: "From bin/synths/song_voices.rb (library-additions-1, 2026-12-12). First made by Odile Farrant, a fictional film, trailer, and game sound designer, for her trailer sketch and game cue in the persona panel's second round (2026-10-18)." },
  options: { patch: :braam }
inputs midi: :notes
param :cutoff, (40.0..2000.0).at(180.0), description: "Lowpass cutoff in Hz before the filter envelope"
param :sweep, (0.0..6.0).at(3.5), description: "Octaves the filter envelope opens the cutoff"
param :space, (0.0..1.0).at(0.35), description: "Stadium reverb mix"

(synth(midi, voices: 2) { |v|
  fenv = v.env(0.08, 1.2, 0.35, 1.5, gm: false)
  sig = v.hz
  saws = sig.unison(5, detune: 0.25, spread: 0.0) { |p, _i|
    p.saw
  }
  low = sig.transpose(-12).sine
  amp = v.env(0.03, 2.0, 0.6, 1.8, gm: false)
  (saws.lp4(2 ** (fenv * sweep) * cutoff, resonance: 0.35) * 1.6 + low * 0.6).softclip(0.5, 0.95) * amp
} * 0.5).reverb(:stadium, mix: space).at(0.5.db)
