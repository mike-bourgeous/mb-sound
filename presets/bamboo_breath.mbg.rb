# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 37,
  name: "bamboo_breath",
  kind: :synth,
  saved: "2026-12-22T07:36:21Z",
  mb_sound: "0.12.0.usegit (e903e3d)",
  from: "bin/synths/ambient_voices.rb",
  description: "An end-blown bamboo flute, more breath than tone: the note is found from below through a rush of air, settles, and shakes slowly if you hold it; connected notes slide.  Harder notes speak brighter and airier; the mod wheel and aftertouch deepen the shake.",
  tags: [:lead, :flute, :breath, :wood],
  meta: { origin: "From bin/synths/ambient_voices.rb, library-pack-1, 2026-12-21." },
  options: { patch: :bamboo_breath }
inputs midi: :notes
param :breath, (0.0..1.0).at(0.5), description: "Air in the sound"
param :scoop, (0.0..4.0).at(0.8), description: "Semitones below the note it starts from"
param :vibrato, (0.0..1.0).at(0.2), description: "Depth of the shake in semitones, once a note has been held"
param :attack, (0.005..2.0).at(0.09), description: "Attack in seconds"
param :release, (0.02..4.0).at(0.35), description: "Release in seconds"
param :glide, (0.0..1.0).at(0.09), description: "Slide between connected notes in seconds"

synth(midi, voices: 1) { |v|
  sig = v.hz.glide(glide, legato: true).transpose(v.env(0, 0.13, 0, 0.05, gm: false).no_velocity.legato * scoop * -1).vibrato(4.3, depth: (vibrato + (v.mod + v.aftertouch).aclip(0, 1) * 0.7) * v.env(1.1, 0, 1, 0.2, gm: false, curve: :swell).no_velocity)
  sig2 = sig.freq
  sig3 = 0.35 + 0.65 * v.velocity
  sig4 = drift(11, range: 0..0.3)
  sig5 = sig.sine.free(true) * v.env(attack, 0.5, 0.8, release, gm: false).no_velocity.legato * sig3
  osc = noise
  osc2 = noise
  ((sig5.chebyshev(h1: 1, h3: 0.34, h5: 0.1) + sig5 * sig5 * 0.25).filter(:highpass, cutoff: 40, quality: 0.7) * (1 - sig4 * breath) * 0.7 + (osc.bandpass_series(sig2, count: 7, quality: [30, 26, 22, 18, 14, 11, 9], gain: [0.8, 0.7, 1.0, 0.6, 0.7, 0.4, 0.4], normalize: true) * 1.6 + osc2.filter(:bandpass, cutoff: (sig2 * 2.5).aclip(200, 7000), quality: 0.8) * 0.1) * v.env(0.02, 0.3, 0.28, release, gm: false).no_velocity * breath * sig3 ** 1.6 * 1.2) * 0.789
}
