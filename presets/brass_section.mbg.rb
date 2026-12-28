# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 54,
  name: "brass_section",
  kind: :synth,
  saved: "2026-12-24T04:14:42Z",
  mb_sound: "0.12.0.usegit (b073f17)",
  from: "bin/synths/studio_voices.rb",
  description: "Brass section: three horns a note, scooping into pitch and brightening as they blow; mellow and clean at rest; hard notes, the mod wheel, and aftertouch make them blare",
  tags: [:orchestral, :film, :swell, :expressive],
  meta: { origin: "From bin/synths/studio_voices.rb, library-pack-1 (pack E), 2026-12-21." },
  options: { patch: :brass_section }
inputs midi: :notes
param :attack, (0.005..3.0).at(0.07), description: "Attack in seconds (long: a slow swell)"
param :blare, (0.0..1.0).at(0.4), description: "How far hard notes, the wheel, and aftertouch open the tone: 0 stays mellow, 1 blazing"
param :scoop, (0.0..2.0).at(0.4), description: "How far under the note each one starts, in semitones"
param :detune, (0.0..0.5).at(0.1), description: "Tuning spread between the players in semitones"
param :width, (0.0..1.0).at(0.5), description: "Stereo spread of the players"
param :release, (0.03..4.0).at(0.22), description: "Release in seconds"

(synth(Notes.new(midi), voices: 6, retrigger: :reuse) { |v|
  env = v.env(attack, 0.45, 0.75, release, gm: false).no_velocity
  fx = (v.mod + v.aftertouch).aclip(0, 1).smooth(0.12)
  sig = v.velocity
  sig2 = v.hz.transpose(v.env(0, 0.09, 0, 0.05, gm: false).no_velocity * (scoop * -1)).vibrato(4.8, depth: v.env(0.7, 0, 1, 0.3, gm: false).no_velocity * 0.07).unison(3, detune: detune, spread: width, detune_mode: :interp)
  fx2 = sig2.saw.lp4((300 * 2 ** (v.keytrack * 0.5 + env * (sig * 2 + ((sig - 0.75).aclip(0, 1) * 3 + fx * (fx * 0.7 + 0.3)).aclip(0, 1.3) * blare * 4.5 + 0.8))).aclip(60, 14000), resonance: 0.05)
  fx2 * (env * ((sig * 0.8 + (sig - 0.75).aclip(0, 1) * 1.5 + fx * 0.9) * 0.7 + 0.25))
}.filter(:highpass, cutoff: 60, quality: 0.7).peq(480.hz => [3.db, 1.2], 1250.hz => [4.db, 1.2], 2600.hz => [3.db, 1.2]).softclip(3.2, 5.0) * 0.5).at(-2.0.db)
