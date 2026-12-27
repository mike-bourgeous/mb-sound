# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 53,
  name: "crystal_pad",
  kind: :synth,
  saved: "2026-12-24T05:59:46Z",
  mb_sound: "0.12.0.usegit (7fd8fe2)",
  from: "bin/synths/jungle_voices.rb",
  description: "A late-90s digital pad in two halves: a glassy FM chime and a puff of tuned air at the strike, and a soft wavetable body that swells in under them, wide in stereo; harder notes chime more, and the mod wheel and aftertouch move the body from round to glassy.",
  tags: [:pad, :digital, :glassy, :wavetable, :soft],
  meta: { origin: "From bin/synths/jungle_voices.rb, library-pack-1, 2026-12-21." },
  options: { patch: :crystal_pad }
inputs midi: :notes
param :chime, (0.0..1.0).at(0.5), description: "Level of the chime at the strike"
param :air, (0.0..1.0).at(0.25), description: "Level of the breath around the strike (noise tuned a twelfth up)"
param :color, (0.0..1.0).at(0.3), description: "The body's wave: 0 round, 1 glassy"
param :width, (0.0..1.0).at(0.6), description: "Stereo width of the body"
param :attack, (0.005..5.0).at(0.3), description: "Seconds the body takes to swell in (the chime is always quick)"
param :release, (0.05..8.0).at(1.8), description: "Release in seconds"

synth(Notes.new(midi), voices: 8) { |v|
  fx = (color + (v.velocity - 0.75) * 0.3 + v.mod * 0.5 + v.aftertouch * 0.4).aclip(0, 1)
  sig = v.hz
  osc = sig.transpose(-0.06).wavetable(wavetable_of(:sine, [1, 0.5, 0.12, 0.2, 0.03, 0.08], [0.9, 0.25, 0.5, 0.1, 0.35, 0.05, 0.2, 0.02, 0.12], [0.7, 0.5, 0.35, 0.45, 0.3, 0.35, 0.2, 0.25, 0.15, 0.18, 0.1, 0.12, 0.08, 0.1], normalize: :loudness), scan: fx)
  osc2 = sig.transpose(0.06).wavetable(wavetable_of(:sine, [1, 0.5, 0.12, 0.2, 0.03, 0.08], [0.9, 0.25, 0.5, 0.1, 0.35, 0.05, 0.2, 0.02, 0.12], [0.7, 0.5, 0.35, 0.45, 0.3, 0.35, 0.2, 0.25, 0.15, 0.18, 0.1, 0.12, 0.08, 0.1], normalize: :loudness), scan: fx)
  env = v.env(attack, 1.5, 0.85, release, gm: false)
  sig2 = (osc + osc2) * env * 0.32 + sig.transpose(12).sine.pm((sig.transpose(31).sine * v.env(0.002, 0.54, 0, 0.26, gm: false) * 1.48).radians) * chime * 0.4 * v.env(0.002, 0.77, 0, 0.38, gm: false) + noise.filter(:bandpass, cutoff: (v.freq * 3).aclip(20, 9000), quality: 5) * air * 4 * v.env(0.002, 0.51, 0, 0.26, gm: false)
  sig3 = (osc - osc2) * env * width * 0.32
  stereo(sig2 + sig3, sig2 - sig3)
}.filter(:highpass, cutoff: 110, quality: 0.7071) * 0.4132
