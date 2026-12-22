# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 37,
  name: "bamboo_flute",
  kind: :synth,
  saved: "2026-12-22T20:51:45Z",
  mb_sound: "0.12.0.usegit (80ec699)",
  from: "bin/synths/ambient_voices.rb",
  description: "A bamboo flute from clear to windy on one knob: a round, nearly pure pipe at one end, more breath than tone at the other, with a slow shake.  The note is found softly from below, settles, and shakes if you hold it; connected notes slide.  Harder notes speak brighter and airier; the mod wheel and aftertouch deepen the shake.",
  tags: [:lead, :flute, :breath, :wood],
  meta: { origin: "From bin/synths/ambient_voices.rb, library-pack-1, 2026-12-21." },
  options: { patch: :bamboo_flute }
inputs midi: :notes
param :blend, (0.0..1.0).at(0.6), description: "From a clear pipe (0) to a windy one (1), at one loudness"
param :breath, (0.0..1.0).at(0.5), description: "Air in the sound"
param :cutoff, (400.0..16000.0).at(6000.0), description: "Brightness of the breath: a lowpass on the air in Hz"
param :scoop, (0.0..4.0).at(0.8), description: "Semitones below the note it starts from"
param :vibrato, (0.0..1.0).at(0.2), description: "Depth of the shake in semitones, once a note has been held"
param :attack, (0.005..2.0).at(0.09), description: "Attack in seconds"
param :release, (0.02..4.0).at(0.35), description: "Release in seconds"
param :glide, (0.0..1.0).at(0.09), description: "Slide between connected notes in seconds"

synth(midi, voices: 1) { |v|
  sig = v.hz.glide(glide, legato: true).transpose(v.env(0, 0.13, 0, 0.05, gm: false).no_velocity.legato * scoop * -1).vibrato(4.6 - blend * 0.3, depth: (vibrato + (v.mod + v.aftertouch).aclip(0, 1) * 0.7) * v.env(1.1, 0, 1, 0.2, gm: false, curve: :swell).no_velocity)
  sig2 = sig.freq
  env = v.env(attack, 0.5, 0.8, release, gm: false).no_velocity.legato
  sig3 = v.velocity
  sig4 = 0.35 + 0.65 * sig3
  sig5 = drift(11, range: 0..0.3)
  sig6 = sig.sine.free(true) * env * sig4
  sig7 = sig3 * 0.5
  osc = noise
  fx = osc.filter(:lowpass, cutoff: cutoff * 2 ** (blend - 1), quality: 0.6)
  (((sig6 + (sig.transpose(12).sine.free(true) * (sig7 * 0.35 + 0.1) + sig.transpose(19).sine.free(true) * (sig7 * 0.25 + 0.06)) * env * sig4) * 0.56 * (1 - blend) + (sig6.chebyshev(h1: 1, h3: 0.34, h5: 0.1) + sig6 * sig6 * 0.25).filter(:highpass, cutoff: 40, quality: 0.7) * blend) * (1 - sig5 * breath * blend) * 0.7 + (fx.bandpass_series(sig2, count: 7, quality: [30, 26, 22, 18, 14, 11, 9], gain: [0.8, 0.7, 1.0, 0.6, 0.7, 0.4, 0.4], normalize: true) * 1.6 + fx.filter(:bandpass, cutoff: (sig2 * 2.5).aclip(200, 7000), quality: 0.8) * 0.1 * blend) * v.env(0.02, 0.3, 0.28, release, gm: false).no_velocity * breath * (blend * 0.6 + 0.4) * sig4 ** 1.6 * 1.2) * 0.97
}
