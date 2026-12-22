# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 37,
  name: "chant_lead",
  kind: :synth,
  saved: "2026-12-22T21:25:26Z",
  mb_sound: "0.12.0.usegit (2928c27)",
  from: "bin/synths/studio_voices.rb",
  description: "Chant lead: a sung syllable on every note, opening from oo toward the vowel on the mouth knob (wah, weh, wee), scooping up into pitch; size makes the singer smaller or larger, harder notes open wider",
  tags: [:lead, :vocal, :formant, :syllable],
  meta: { origin: "From bin/synths/studio_voices.rb, library-pack-1 (pack E), 2026-12-21." },
  options: { patch: :chant_lead }
inputs midi: :notes
param :mouth, (0.0..1.0).at(0.5), description: "Vowel each note opens to: 0 oo, 0.25 oh, 0.5 ah, 0.75 eh, 1 ee"
param :speed, (0.02..1.5).at(0.09), description: "Seconds the mouth takes to open"
param :size, (-7.0..7.0).at(0.0), description: "Formants up or down in semitones: down a larger singer, up a smaller one"
param :scoop, (0.0..7.0).at(1.5), description: "How far under the note each one starts, in semitones"
param :breath, (0.0..1.0).at(0.25), description: "Air in the voice: a puff on the front of each note, then through all of it, to a whisper at 1"
param :release, (0.02..2.0).at(0.12), description: "Release in seconds"

(synth(Notes.new(midi), voices: 4, retrigger: :reuse) { |v|
  sig = v.hz.transpose(v.env(0, 0.11, 0, 0.05, gm: false).no_velocity * (scoop * -1)).vibrato(5.5, depth: v.env(0.6, 0, 1, 0.1, gm: false).no_velocity * 0.12 + v.mod * 0.4)
  sig2 = v.velocity
  ((sig.saw * 0.6 + sig.pulse(0.14) * 0.5) * (1 - breath ** 2 * 0.92) + noise.filter(:bandpass, cutoff: 3000, quality: 0.5) * (v.env(0.002, 0.09, 0.2, 0.05, gm: false).no_velocity * breath + breath ** 2 * 0.9)).formant(:u, :o, :a, :e, :i, voice: :alto, morph: (mouth * (v.env(speed, 0.6, 0.8, release, gm: false).no_velocity * (sig2 * 0.5 + 0.55))).aclip(0, 1), shift: size + v.keytrack * 2) * v.env(0.012, 0.35, 0.8, release, gm: false) * (sig2 * 0.6 + 0.4)
}.filter(:highpass, cutoff: 130, quality: 0.7).compress(threshold: -14.db, ratio: 3, attack: 0.008, release: 0.12, makeup: 0.db) * 0.4).at(7.1.db)
