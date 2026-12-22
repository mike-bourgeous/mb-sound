# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 37,
  name: "brass_section",
  kind: :synth,
  saved: "2026-12-22T07:00:11Z",
  mb_sound: "0.12.0.usegit (b812a9c)",
  from: "bin/synths/studio_voices.rb",
  description: "Brass section: three horns a note, scooping into pitch and brightening as they blow; soft notes are mellow, hard ones blare, and the mod wheel or aftertouch swells a held chord",
  tags: [:orchestral, :film, :swell, :expressive],
  meta: { origin: "From bin/synths/studio_voices.rb, library-pack-1 (pack E), 2026-12-21." },
  options: { patch: :brass_section }
inputs midi: :notes
param :attack, (0.005..3.0).at(0.07), description: "Attack in seconds (long: a slow swell)"
param :blare, (0.0..1.0).at(0.4), description: "Brightness of the full tone: 0 muted, 1 blazing"
param :scoop, (0.0..2.0).at(0.4), description: "How far under the note each one starts, in semitones"
param :detune, (0.0..0.5).at(0.1), description: "Tuning spread between the players in semitones"
param :width, (0.0..1.0).at(0.5), description: "Stereo spread of the players"
param :release, (0.03..4.0).at(0.22), description: "Release in seconds"

(synth(Notes.new(midi), voices: 6, retrigger: :reuse) { |v|
  env = v.env(attack, 0.45, 0.75, release, gm: false).no_velocity
  fx = (v.velocity * 0.8 + v.mod * 0.8 + v.aftertouch * 0.6).aclip(0, 1.4)
  sig = v.hz.transpose(v.env(0, 0.09, 0, 0.05, gm: false).no_velocity * (scoop * -1)).vibrato(4.8, depth: v.env(0.7, 0, 1, 0.3, gm: false).no_velocity * 0.07).unison(3, detune: detune, spread: width, detune_mode: :interp)
  fx2 = sig.saw.lp4((300 * 2 ** (v.keytrack * 0.5 + env * (blare * 2.4 + fx * 3.4 + 0.3))).aclip(60, 14000), resonance: 0.12)
  fx2 * (env * (fx * 0.7 + 0.25))
}.filter(:highpass, cutoff: 60, quality: 0.7).peq(480.hz => [3.db, 1.2], 1250.hz => [4.db, 1.2], 2600.hz => [3.db, 1.2]).softclip(0.6, 0.97) * 0.5).at(-1.1.db)
