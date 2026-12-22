# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 37,
  name: "hammered_dulcimer",
  kind: :synth,
  saved: "2026-12-22T11:43:57Z",
  mb_sound: "0.12.0.usegit (61e6545)",
  from: "bin/synths/studio_voices.rb",
  description: "Hammered dulcimer: light wooden hammers on courses of two strings that beat against each other and ring on after the key; the bounce knob or the mod wheel lets the hammer rebound, for rolls from single notes",
  tags: [:hammered, :folk, :film, :ringing],
  meta: { origin: "From bin/synths/studio_voices.rb, library-pack-1 (pack E), 2026-12-21." },
  options: { patch: :hammered_dulcimer }
inputs midi: :notes
param :tone, (300.0..12000.0).at(3500.0), description: "Hammer hardness: the strike's lowpass in Hz (felt below 800, bare wood above; harder notes open it)"
param :bounce, (0.0..0.9).at(0.0), description: "Hammer rebounds: 0 one stroke, up a quick fading roll"
param :beat, (0.0..4.0).at(0.9), description: "Beating between a course's two strings in Hz"
param :decay, (0.5..20.0).at(7.0), description: "Seconds the strings ring at C4"
param :release, (0.05..10.0).at(2.5), description: "Ring after the key lifts, in seconds (short: a hand on the strings)"
param :width, (0.0..1.0).at(0.6), description: "Stereo spread of the two strings"

(synth(Notes.new(midi), voices: 10, retrigger: :ring) { |v|
  sig = v.keytrack
  fx = (bounce + v.mod).aclip(0, 0.9)
  fx2 = v.trigger.ringdown.filter(:lowpass, cutoff: (tone * 2 ** (v.velocity * 3 - 1.9 + sig * 0.3)).aclip(100, 18000), quality: 0.6).delay(0.088, feedback: fx * 0.8, dry: 1, wet: fx, smooth: false)
  sig2 = decay * 2 ** (sig * -0.4)
  sig3 = v.freq
  sig4 = fx2.resonate([[1.0, 0.39715, 1.0, nil], [2.0003, 0.55245, 0.6373, nil], [3.0012, 0.6063, 0.4896, nil], [4.003, 0.57322, 0.4061, nil], [5.006, 0.46805, 0.3513, nil], [6.01049, 0.31129, 0.312, nil], [7.01678, 0.1281, 0.2823, nil], [8.02516, -0.05455, 0.2588, nil], [9.03592, -0.21138, 0.2397, nil], [10.04937, -0.32208, 0.2239, nil], [11.0658, -0.37399, 0.2104, nil], [12.08549, -0.36355, 0.1989, nil], [13.10873, -0.29646, 0.1888, nil], [14.13583, -0.18645, 0.1799, nil], [15.16705, -0.05295, 0.172, nil]], sig3, decay: sig2, normalize: false)
  sig5 = fx2.resonate([[1.0, 0.39715, 1.0, nil], [2.0003, 0.55245, 0.6373, nil], [3.0012, 0.6063, 0.4896, nil], [4.003, 0.57322, 0.4061, nil], [5.006, 0.46805, 0.3513, nil], [6.01049, 0.31129, 0.312, nil], [7.01678, 0.1281, 0.2823, nil], [8.02516, -0.05455, 0.2588, nil], [9.03592, -0.21138, 0.2397, nil], [10.04937, -0.32208, 0.2239, nil], [11.0658, -0.37399, 0.2104, nil], [12.08549, -0.36355, 0.1989, nil], [13.10873, -0.29646, 0.1888, nil], [14.13583, -0.18645, 0.1799, nil], [15.16705, -0.05295, 0.172, nil]], sig3 + beat, decay: sig2, normalize: false)
  env = v.env(0, 0, 1, release, gm: false).no_velocity
  sig6 = ((sig4 + sig5) * 0.5 + fx2.resonate([[1, 0.3, 1], [1.62, 0.22, 0.8], [2.45, 0.18, 0.6], [4.1, 0.12, 0.4]], 210, decay: 0.09, normalize: false)) * env
  sig7 = (sig4 - sig5) * (width * 0.5) * env
  stereo(sig6 + sig7, sig6 - sig7)
}.filter(:highpass, cutoff: 80, quality: 0.7).peq(330.hz => [2.db, 1.0], 2800.hz => [2.5.db, 0.8]) * 0.2).at(0.4.db)
