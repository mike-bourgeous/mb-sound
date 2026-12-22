# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 37,
  name: "short_strings",
  kind: :synth,
  saved: "2026-12-22T23:19:31Z",
  mb_sound: "0.12.0.usegit (990a47e)",
  from: "bin/synths/studio_voices.rb",
  description: "Short strings: a section's quick bow strokes for driving patterns, a bite of rosin on the front and a woody body after it; harder notes start quicker and brighter, the length knob goes from ticks to long strokes",
  tags: [:chord, :strings, :film, :orchestral, :percussive],
  meta: { origin: "From bin/synths/studio_voices.rb, library-pack-1 (pack E), 2026-12-21." },
  options: { patch: :short_strings }
inputs midi: :notes
param :attack, (0.002..0.6).at(0.012), description: "Attack in seconds at medium velocity"
param :touch, (0.0..1.0).at(0.7), description: "How much velocity plays the attack: soft notes slower, hard ones quicker (0: all alike)"
param :length, (0.05..3.0).at(0.8), description: "Seconds each stroke takes to fade"
param :bite, (0.0..1.0).at(0.5), description: "Attack: extra brightness and rosin in the first 50 ms"
param :tone, (200.0..12000.0).at(3000.0), description: "Lowpass cutoff in Hz at C4 and medium velocity (the mod wheel opens it)"
param :detune, (0.0..0.5).at(0.12), description: "Tuning spread between the players in semitones"
param :width, (0.0..1.0).at(0.6), description: "Stereo spread of the players"
param :release, (0.02..1.0).at(0.1), description: "Release in seconds"

(synth(Notes.new(midi), voices: 8, retrigger: :reuse) { |v|
  sig = v.hz.unison(4, detune: detune, spread: width, detune_mode: :interp)
  sig2 = v.velocity
  fx = (attack * 2 ** ((0.7 - sig2) * touch * 6)).aclip(0.001, 0.8)
  env = v.env((fx * 0.35).aclip(0.001, 0.2), 0.06, 0, 0.03, gm: false).no_velocity
  sig3 = v.keytrack
  osc = noise
  fx2 = sig.saw.filter(:lowpass, cutoff: (tone * 2 ** (sig3 * 0.4 + sig2 * 3 - 2.1 + v.mod * 1.5 + env * (bite * 1.8))).aclip(80, 15000), quality: 0.65)
  (fx2 + osc.filter(:bandpass, cutoff: 2400, quality: 0.7) * env * bite * (sig2 * 0.5)) * v.env(fx, length * 2 ** (sig3 * -0.25), 0, release, gm: false, curve: [-6, 12, 30])
}.filter(:highpass, cutoff: 60, quality: 0.7).peq(230.hz => [2.db, 2.0], 480.hz => [3.db, 2.0], 1400.hz => [-3.db, 1.2], 2800.hz => [4.db, 1.0]).softclip(0.5, 0.97) * 0.5).at(-1.6.db)
