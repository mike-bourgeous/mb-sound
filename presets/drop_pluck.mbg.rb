# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 37,
  name: "drop_pluck",
  kind: :synth,
  saved: "2026-12-22T21:25:25Z",
  mb_sound: "0.12.0.usegit (2928c27)",
  from: "bin/synths/drop_voices.rb",
  description: "A drop pluck: four detuned saws and a square snapping shut through a resonant four-pole, with a tiny pitch blip and a tick of tuned noise inside the filter, wide and quick; higher notes are shorter, harder ones brighter, and the mod wheel holds the filter open.",
  tags: [:chord, :pluck, :saw, :wide, :bright, :short],
  meta: { origin: "From bin/synths/drop_voices.rb (library-pack-1, 2026-12-21)." },
  options: { patch: :drop_pluck }
inputs midi: :notes
param :cutoff, (80.0..8000.0).at(800.0), description: "Lowpass cutoff in Hz at C4 once the pluck has closed"
param :reso, (0.0..0.9).at(0.25), description: "lp4 resonance 0..1"
param :decay, (0.03..3.0).at(0.35), description: "Seconds the filter takes to close at C4 (the level a little longer; higher notes shorter)"
param :snap, (0.0..1.0).at(0.4), description: "The blip of pitch and the tick of noise at the strike"
param :detune, (0.0..1.0).at(0.16), description: "Detune of the outer saws in semitones"
param :width, (0.0..1.0).at(0.9), description: "Stereo width of the saws (0: mono)"
param :release, (0.01..3.0).at(0.3), description: "Release in seconds"

synth(midi, voices: 6) { |v|
  sig = v.keytrack
  key = 2 ** (sig * -0.5)
  sig2 = v.hz
  l = sig2.transpose(detune).saw + sig2.transpose(detune * -0.37).saw.with_phase(0.1)
  r = sig2.transpose(detune * -1).saw.with_phase(0.05) + sig2.transpose(detune * 0.43).saw.with_phase(0.15)
  blip = sig2.transpose(v.env(0.0, 0.012, 0, 0.01, gm: false).no_velocity * snap * 8).square
  pick = v.env(0.001, decay * 0.6 * key, 0, release, gm: false).no_velocity * (v.velocity * 0.9 + 0.3)
  cut = (pick + v.mod * 0.4).around(sig.around(cutoff, 0.6.oct), 4.oct).aclip(20, 18000)
  tick = noise.filter(:bandpass, cutoff: (v.freq * 3).aclip(100, 6000), quality: 1.5) * v.env(0.001, 0.03 * key, 0, 0.01, gm: false) * snap
  ((stereo(l, r).width(width) + blip + tick * 3) * 0.5).lp4(cut, resonance: reso) * v.amp_env(0.001, decay * 1.6 * key, 0, release, gm: false)
}.softclip(0.8, 1.5).at(0.5.db)
