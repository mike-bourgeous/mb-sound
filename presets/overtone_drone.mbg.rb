# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 37,
  name: "overtone_drone",
  kind: :synth,
  saved: "2026-12-22T08:02:43Z",
  mb_sound: "0.12.0.usegit (90ac120)",
  from: "bin/synths/ambient_voices.rb",
  description: "A drone you play like a mouth harp: two old oscillators beating on the note, and one of its overtones ringing out above them like a whistle in the chest.  The overtone knob picks it, wander lets it find its own tune, and the mod wheel and aftertouch climb the series; velocity is how loud it sings.",
  tags: [:pad, :drone, :harmonics, :slow, :evolving],
  meta: { origin: "From bin/synths/ambient_voices.rb, library-pack-1, 2026-12-21." },
  options: { patch: :overtone_drone }
inputs midi: :notes
param :overtone, (1.0..16.0).at(6.0), description: "Which overtone sings (whole numbers; 4 two octaves up, 5 a third, 6 a fifth, 7 a flat seventh)"
param :focus, (0.0..1.0).at(0.6), description: "How far the overtone stands out of the drone"
param :wander, (0.0..1.0).at(0.35), description: "How far the overtone strays by itself, a step every few seconds"
param :cutoff, (80.0..6000.0).at(500.0), description: "Lowpass on the drone under it in Hz, at C3"
param :attack, (0.01..10.0).at(1.8), description: "Attack in seconds"
param :release, (0.05..15.0).at(3.5), description: "Release in seconds"

synth(midi, voices: 4) { |v|
  sig = v.freq
  sig2 = drift(0.07, range: -0.2..0.2, smooth: :smoothstep, from: 0.0)
  sig3 = drift(0.05, range: -0.2..0.2, smooth: :smoothstep, from: 0.0)
  sig4 = (sig + sig2).tone.saw + (sig + 0.43 + sig3).tone.saw
  sig5 = drift(0.35, range: -1..1, smooth: :step, jitter: 0.5)
  fx = (overtone + sig5 * wander * 4 + (v.mod + v.aftertouch).aclip(0, 1) * 8).aclip(1, 18).aquantize(1).smooth(0.14, keep_up: false)
  sig6 = sig4.lp4((cutoff * 2 ** ((v.number - 48) / 24.0)).aclip(40, 12000), resonance: 0.08) * 0.5
  sig7 = v.velocity
  sig8 = sig4.filter(:bandpass, cutoff: (sig * fx).aclip(30, 12000), quality: 45) * fx ** 0.6 * focus * 1.6 * (0.4 + 0.6 * sig7)
  stereo(sig6 + sig8 * 0.8, sig6 + sig8.delay(0.011) * 0.8) * v.env(attack, 0, 1, release, gm: false, curve: :gentle).no_velocity * (0.5 + 0.5 * sig7) * 0.393
}
