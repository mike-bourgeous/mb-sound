# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 37,
  name: "color_stab",
  kind: :synth,
  saved: "2026-12-22T09:52:21Z",
  mb_sound: "0.12.0.usegit (5ae96ae)",
  from: "bin/synths/drop_voices.rb",
  description: "A color stab for chords: a short FM growl and a puff of noise ring harmonic resonators tuned to every note, alternating left and right, then the whole chord goes through one softclipper; the mod wheel growls harder and brighter.",
  tags: [:chord, :bright, :resonator, :dubstep, :stereo],
  meta: { origin: "From bin/synths/drop_voices.rb (library-pack-1, 2026-12-21)." },
  options: { patch: :color_stab }
inputs midi: :notes
param :color, (0.0..1.0).at(0.65), description: "The ringing resonators against the raw growl (0: only the growl, 1: only the ring)"
param :decay, (0.05..4.0).at(0.7), description: "Decay in seconds (the resonators ring a little longer, high ones shorter)"
param :growl, (0.0..8.0).at(3.0), description: "FM index of the growl at the strike, in radians"
param :cutoff, (300.0..16000.0).at(6000.0), description: "Lowpass cutoff in Hz (velocity moves it about three octaves, the mod wheel up)"
param :drive, (0.5..8.0).at(1.5), description: "Gain of the whole chord into the softclipper (partly made up after it)"
param :width, (0.0..1.0).at(0.7), description: "Stereo spread of the resonators (0: mono)"
param :release, (0.01..3.0).at(0.25), description: "Release in seconds"

((synth(midi, voices: 6) { |v|
  sig = v.mod
  index = growl * (1 + sig * 1.5) * v.env(0.003, 0.14, 0.25, 0.1, gm: false)
  cut = (cutoff * 2 ** (v.velocity * 3 - 2.25 + sig * 1.5)).aclip(20, 18000)
  sig2 = v.hz
  growl2 = (sig2.sine.pm((sig2.transpose(0.04).saw * index).radians) + sig2.transpose(0.08).saw * 0.5).lp4(cut, resonance: 0.05)
  raw = growl2 * v.amp_env(0.003, decay, 0, release, gm: false)
  puff = noise.filter(:lowpass, cutoff: cut, quality: 0.7) * v.env(0.001, 0.09, 0.0, 0.05, gm: false)
  ring = (raw * 0.004 + puff * 0.02).resonate([[1, 0.3, 1.0], [2, 0.5, 0.7579], [3, 0.8, 0.6444], [4, 1.0, 0.5743], [5, 1.0, 0.5253], [6, 1.0, 0.4884], [8, 1.0, 0.4353], [10, 1.0, 0.3981], [12, 1.0, 0.3701], [16, 1.0, 0.3299], [20, 1.0, 0.3017], [28, 1.0, 0.2637]], v.freq, decay: decay * 1.6, spread: width)
  ring * v.env(0.001, decay * 2, 0, release, gm: false) * color * 6 * (decay * 1.4285714285714286) ** (-0.4) + raw * (1 - color) * 0.4
} * drive).softclip(0.3, 0.9).filter(:highpass, cutoff: 200, quality: 0.7) * drive ** (-0.5) * 2).at(-1.4.db)
