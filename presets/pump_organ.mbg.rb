# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 37,
  name: "pump_organ",
  kind: :synth,
  saved: "2026-12-22T21:50:22Z",
  mb_sound: "0.12.0.usegit (2928c27)",
  from: "bin/synths/ambient_voices.rb",
  description: "A small reed organ with tired bellows: two ranks of reeds a slow beat apart and one an octave up, the pitch and the light sagging whenever the wind does.  Harder notes speak sooner and brighter; the mod wheel and aftertouch open the swell box.",
  tags: [:keys, :organ, :reed, :warm],
  meta: { origin: "From bin/synths/ambient_voices.rb, library-pack-1, 2026-12-21." },
  options: { patch: :pump_organ }
inputs midi: :notes
param :beat, (0.0..8.0).at(0.7), description: "Beats per second between the two ranks of reeds, at the note itself (its overtones beat faster)"
param :octave, (0.0..1.0).at(0.25), description: "Level of the reeds an octave up"
param :bellows, (0.0..1.0).at(0.4), description: "How unsteady the wind is"
param :cutoff, (200.0..8000.0).at(1100.0), description: "Brightness: the case's lowpass in Hz"
param :attack, (0.005..4.0).at(0.09), description: "Seconds a reed takes to speak"
param :release, (0.02..6.0).at(0.35), description: "Release in seconds"

synth(Notes.new(midi), voices: 8, retrigger: :reuse) { |v|
  sig = v.velocity
  env = v.env(attack * (1.6 - sig), 0, 1, release, gm: false).no_velocity
  sig2 = drift(1.7, range: 0..0.16)
  sig3 = env * (1 - bellows * (0.23.hz.lfo.sine.at(0..0.22) + sig2))
  sig4 = v.freq * (0.992 + 0.008 * sig3)
  osc = sig4.tone.square.pwm(0.24)
  sig5 = (sig4 + beat).tone.square.pwm(0.3).filter(:lowpass, cutoff: sig4 * 1.5, quality: 0.6) * 1.2
  sig6 = (sig4 * 2 + 0.12).tone.square.pwm(0.2) * octave * 0.6
  sig7 = noise(:pink)
  (stereo(osc * 0.6 + sig5 * 0.35 + sig6, osc * 0.35 + sig5 * 0.6 + sig6).filter(:lowpass, cutoff: (cutoff * (0.35 + 0.65 * sig3) * 2 ** ((v.number - 60) / 30.0 + (v.mod + v.aftertouch).aclip(0, 1) * 1.8 + sig * 1.2 - 0.9)).aclip(60, 14000), quality: 0.7).filter(:highpass, cutoff: 70, quality: 0.6) * sig3 + (sig7.filter(:bandpass, cutoff: 1400, quality: 0.7) * env * bellows * 0.012).pan(0)) * (0.65 + 0.35 * sig) * 0.297
}
