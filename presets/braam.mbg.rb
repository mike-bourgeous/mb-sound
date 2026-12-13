# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 26,
  name: "braam",
  kind: :synth,
  saved: "2026-12-13T05:04:40Z",
  mb_sound: "0.12.0.usegit (0ee1d7f)",
  from: "bin/synths/song_voices.rb",
  description: "A braam: five detuned saws and a sine an octave down through a resonant lowpass opening over each note, softclipped, slow to swell and to fade; dry (it played in the stadium reverb at mix 0.35).",
  tags: [:film, :brass, :saw, :swell],
  meta: { origin: "From bin/synths/song_voices.rb (library-additions-1, 2026-12-12). First made by Odile Farrant, a fictional film, trailer, and game sound designer, for her trailer sketch in the persona panel's second round (2026-10-18)." },
  options: { patch: :braam }
inputs midi: :notes
param :cutoff, (40.0..2000.0).at(180.0), description: "Lowpass cutoff in Hz before the filter envelope"
param :sweep, (0.0..6.0).at(3.5), description: "Octaves the filter envelope opens the cutoff"
param :resonance, (0.0..1.0).at(0.35), description: "lp4 resonance 0..1"
param :detune, (0.0..1.0).at(0.25), description: "Unison detune of the five saws (0..1)"
param :saw, (0.0..4.0).at(1.6), description: "Level of the filtered saws into the softclipper"
param :sub, (0.0..2.0).at(0.6), description: "Level of the sine an octave down into the softclipper"
param :drive, (0.25..8.0).at(1.0), description: "Gain of the saws and the sine into the softclipper"
param :fattack, (0.001..10.0).at(0.08), description: "Filter envelope attack in seconds"
param :fdecay, (0.01..10.0).at(1.2), description: "Filter envelope decay in seconds"
param :fsustain, (0.0..1.0).at(0.35), description: "Filter envelope sustain level 0..1"
param :frelease, (0.01..10.0).at(1.5), description: "Filter envelope release in seconds"
param :attack, (0.001..10.0).at(0.03), description: "Amplitude attack in seconds"
param :decay, (0.01..10.0).at(2.0), description: "Amplitude decay in seconds"
param :sustain, (0.0..1.0).at(0.6), description: "Amplitude sustain level 0..1"
param :release, (0.01..10.0).at(1.8), description: "Amplitude release in seconds"

(synth(midi, voices: 2) { |v|
  fenv = v.env(fattack, fdecay, fsustain, frelease, gm: false)
  sig = v.hz
  saws = sig.unison(5, detune: detune, spread: 0.0) { |p, _i|
    p.saw
  }
  low = sig.transpose(-12).sine
  amp = v.env(attack, decay, sustain, release, gm: false)
  ((saws.lp4(2 ** (fenv * sweep) * cutoff, resonance: resonance) * saw + low * sub) * drive).softclip(0.5, 0.95) * amp
} * 0.5).at(-3.2.db)
