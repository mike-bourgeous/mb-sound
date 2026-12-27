# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 53,
  name: "tension_pulse",
  kind: :synth,
  saved: "2026-12-22T20:51:45Z",
  mb_sound: "0.12.0.usegit (80ec699)",
  from: "bin/synths/studio_voices.rb",
  description: "Tension pulse: hold a note and it throbs in sixteenths with the tempo, leaning on each beat, two saws and a low square through a resonant filter that drifts over four bars; the mod wheel opens it",
  tags: [:bass, :film, :rhythmic, :tempo],
  meta: { origin: "From bin/synths/studio_voices.rb, library-pack-1 (pack E), 2026-12-21." },
  options: { patch: :tension_pulse }
inputs midi: :notes
param :cutoff, (40.0..6000.0).at(480.0), description: "Lowpass cutoff in Hz at C4 between the pulses"
param :reso, (0.0..0.9).at(0.12), description: "Resonance 0..1"
param :decay, (0.1..1.0).at(0.6), description: "Length of each pulse as a share of a sixteenth"
param :curve, (-1.0..1.0).at(0.0), description: "Shape of each pulse's fall: -1 quick at first, 0 a straight line, 1 fat, holding on to the end"
param :accent, (0.0..1.0).at(0.5), description: "How much each beat stands out from the sixteenths after it"
param :drive, (0.5..8.0).at(2.0), description: "Drive into the filter and clipper"
param :width, (0.0..1.0).at(0.4), description: "How far the pulses alternate between the sides (the lows stay in the middle)"

fx = (synth(Notes.new(midi), voices: 4, retrigger: :reuse) { |v|
  sig = 1 - v.lfo(1.n4, shape: :saw, sync: :free, unipolar: true, phase: 0.5)
  fx2 = ((1 - v.lfo(1.n16, shape: :saw, sync: :free, unipolar: true, phase: 0.5) / decay).aclip(0, 1) ** 2 ** (curve * -1) * (1 - accent + sig * sig * accent)).smooth(0.003)
  sig2 = v.hz
  sig3 = v.keytrack
  ((sig2.saw.free(true) + sig2.transpose(0.09).saw.free(true) + sig2.transpose(-12).square.free(true) * 0.8) * (drive * 0.3)).lp4((cutoff * 2 ** (sig3 * 0.4 + fx2 * (v.velocity * 2.4 + 0.6) + v.lfo(4.n1, shape: :sine, sync: :free) * 0.6 + v.mod * 2.5)).aclip(30, 14000), resonance: reso).softclip(0.4, 0.95) * drive ** (-0.4) * 2 ** (sig3 * -0.5) * fx2 * v.env(0.01, 0, 1, 0.12, gm: false)
} * 2).filter(:highpass, cutoff: 35, quality: 0.7).softclip(0.5, 0.95)
sig = fx.filter(:highpass, cutoff: 200, quality: 0.7) * (1.n8.hz.lfo.square * width * 0.6).smooth(0.004)
(stereo(fx + sig, fx - sig) * 0.8).at(1.6.db)
