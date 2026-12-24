# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 37,
  name: "rimmed_bowl",
  kind: :synth,
  saved: "2026-12-22T09:52:22Z",
  mb_sound: "0.12.0.usegit (5ae96ae)",
  from: "bin/synths/ambient_voices.rb",
  description: "A singing bowl rubbed around its rim: the note wakes slowly under the stick, sings louder and wider as it circles, and rings on by itself when the key lets go; each turn of the stick swells four times, moving across the stereo field.  Harder notes tap the rim and wake it sooner; the mod wheel and aftertouch press harder (brighter, then chattering).",
  tags: [:pad, :bowed, :metal, :ringing, :slow],
  meta: { origin: "From bin/synths/ambient_voices.rb, library-pack-1, 2026-12-21." },
  options: { patch: :rimmed_bowl }
inputs midi: :notes
param :bow, (0.0..1.0).at(0.45), description: "How hard the stick presses: 0 a pure hum, 1 bright, with the stick chattering on the rim"
param :speed, (0.02..2.0).at(0.3), description: "Turns of the stick per second (each turn swells four times)"
param :attack, (0.05..12.0).at(1.8), description: "Seconds the bowl takes to sing"
param :decay, (0.5..40.0).at(14.0), description: "Seconds the bowl rings to -60 dB after the stick lifts"
param :strike, (0.0..1.0).at(0.2), description: "A tap on the rim as the note starts (velocity is its force)"
param :beat, (0.0..6.0).at(0.7), description: "Beats per second between the bowl's two halves (never quite one note)"

synth(midi, voices: 4) { |v|
  sig = v.velocity
  sig2 = v.env(attack * (1.75 - sig), 0, 1, decay, gm: false, curve: [-14, 60, 60]).no_velocity * (0.55 + 0.45 * sig)
  env = v.env(0.25, 0, 1, 0.6, gm: false).no_velocity
  fx = (bow + (v.mod + v.aftertouch).aclip(0, 1) * 0.6).aclip(0, 1.2)
  sig3 = v.freq * (1 - 0.0025 * fx * env)
  sig4 = (sig3.tone.sine * 0.68 + (sig3 + beat).tone.sine * 0.32) * (sig2 * (0.45 + 0.55 * fx))
  fx2 = (sig4.chebyshev(h1: 1, h3: 0.16, h5: 0.05) + sig4 * sig4 * 0.45).filter(:highpass, cutoff: 25, quality: 0.7)
  sig5 = 0.25 * env
  osc = noise
  sig6 = dust(90, range: 0.2..1.0)
  sig7 = osc.filter(:bandpass, cutoff: sig3 * 3, quality: 0.5) * env * sig2 * fx * 0.008 + sig6 * env * sig2 * (fx - 0.45).aclip(0, 1) ** 2 * 0.5 + v.trigger.ringdown.filter(:lowpass, cutoff: 1800, quality: 0.6) * strike * 1.4
  sig8 = sig7.resonate(:bowl, sig3, decay: decay, beat: 0)
  sig9 = sig7.resonate(:bowl, sig3 + beat, decay: decay, beat: 0)
  stereo(fx2 * (1 - sig5 + sig5 * (speed * 4 * env).tone.sine.lfo) + sig8 + sig9 * 0.4, fx2 * (1 - sig5 + sig5 * (speed * 4 * env).tone.sine.lfo.with_phase(0.25)) + sig9 + sig8 * 0.4) * 2 ** ((fx - 0.45).aclip(0, 1) * -1.3) * v.env(0, 0, 1, decay, gm: false, curve: [12, 60, -30]).no_velocity * 0.627
}
