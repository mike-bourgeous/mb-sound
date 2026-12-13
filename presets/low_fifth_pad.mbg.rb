# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 25,
  name: "low_fifth_pad",
  kind: :synth,
  saved: "2026-12-13T03:26:21Z",
  mb_sound: "0.12.0.usegit (72b85eb)",
  from: "bin/synths/song_voices.rb",
  description: "A low fifth pad: a saw and a saw a fifth below through a resonant four-pole, keytracked, swelling in over a second and releasing over five, velocity-shaded; dry (chorus_autopan is its chorus and autopan).",
  tags: [:pad, :saw, :soft],
  meta: { origin: "From bin/synths/song_voices.rb (library-additions-1, 2026-12-12). Fitted by ear and measurement to a recording of a hardware synth pad in one of the maintainer's old songs (2026-11)." },
  options: { patch: :low_fifth_pad }
inputs midi: :notes
param :cutoff, (40.0..8000.0).at(669.4), description: "lp4 cutoff in Hz at C4"
param :fifth, (-7.15..-6.85).at(-6.9932), description: "Second saw in semitones (a hair under a fifth below)"
param :fifth_level, (0.0..1.5).at(0.9448), description: "Second saw level"
param :keytrack, (0.0..1.0).at(0.8095), description: "Cutoff keytracking (1: an octave per octave)"
param :resonance, (0.0..0.9).at(0.3036), description: "lp4 resonance 0..1"
param :attack, (0.01..4.0).at(1.2774), description: "Attack in seconds"
param :decay, (0.05..8.0).at(5.3205), description: "Decay in seconds"
param :sustain, (0.0..1.0).at(0.8794), description: "Sustain level 0..1"
param :release, (0.2..10.0).at(5.6244), description: "Release in seconds"
param :vel_sens, (0.0..1.0).at(0.8455), description: "How much the level follows velocity"

synth(midi, voices: 8) { |v|
  f = v.hz
  a = f.saw.random_phase
  osc = f.transpose(fifth).saw.random_phase
  b = osc * fifth_level
  cut = cutoff * 2 ** ((v.number - 60) / 12.0 * keytrack)
  amp = v.env(attack, decay, sustain, release, gm: false).no_velocity * (v.velocity * vel_sens + (1 - vel_sens))
  (a + b).lp4(cut, resonance: resonance) * amp * 0.5
}.at(-4.3.db)
