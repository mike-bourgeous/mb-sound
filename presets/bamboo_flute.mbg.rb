# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 37,
  name: "bamboo_flute",
  kind: :synth,
  saved: "2026-12-22T07:08:27Z",
  mb_sound: "0.12.0.usegit (41bd139)",
  from: "bin/synths/jungle_voices.rb",
  description: "A breathy bamboo flute: a near-sine with breath tuned to its own harmonics, a chiff and a scoop up to the note at each strike (deeper when played hard), vibrato that arrives late; hard notes and aftertouch overblow toward the octave and twelfth, the mod wheel deepens the vibrato; one voice with glide.",
  tags: [:flute, :lead, :breath, :wood, :mono],
  meta: { origin: "From bin/synths/jungle_voices.rb, library-pack-1, 2026-12-21." },
  options: { patch: :bamboo_flute }
inputs midi: :notes
param :breath, (0.0..1.0).at(0.3), description: "Level of the breath"
param :chiff, (0.0..1.0).at(0.6), description: "How much more breath starts a note"
param :scoop, (0.0..7.0).at(1.2), description: "Semitones below the note a full-velocity strike starts"
param :vibrato, (0.0..1.0).at(0.2), description: "Vibrato depth in semitones (it fades in over 0.7 s)"
param :cutoff, (300.0..12000.0).at(3600.0), description: "Lowpass cutoff in Hz at C4, over the pipe and its breath"
param :attack, (0.002..2.0).at(0.045), description: "Attack in seconds"
param :release, (0.01..3.0).at(0.18), description: "Release in seconds"

synth(Notes.new(midi), voices: 1) { |v|
  sig = v.velocity
  sig2 = v.hz.glide(0.05, legato: true).transpose(v.env(0, 0.12, 0, 0.05, gm: false).no_velocity * scoop * sig * -1).vibrato(4.9, depth: vibrato + v.mod * 0.6, delay: 0.7)
  sig3 = v.aftertouch
  fx = (sig * 0.5 + sig3 * 0.7).aclip(0, 1)
  sig4 = v.keytrack
  ((sig2.sine.free(true) + sig2.transpose(12).sine.free(true) * (fx * 0.35 + 0.1) + sig2.transpose(19).sine.free(true) * (fx * 0.25 + 0.06)) * v.env(attack, 0.4, 0.8, release, gm: false).legato * 0.7 + noise.bandpass_series(sig2.freq, count: 4, quality: [30, 20, 12, 7], normalize: true) * breath * ((v.env(0.03, 0.4, 0.45, release, gm: false) + v.env(0.004, 0.09, 0, 0.05, gm: false) * chiff * 4) * 2 ** (sig4 * -0.5)) * 2.2).filter(:lowpass, cutoff: sig3.around((sig - 0.75).around(sig4.around(cutoff, 0.4000000000000001.oct), 2.0.oct), 1.5.oct).aclip(20, 18000), quality: 0.6)
} * 0.4928
