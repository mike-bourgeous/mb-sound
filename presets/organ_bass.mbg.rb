# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 37,
  name: "organ_bass",
  kind: :synth,
  saved: "2026-12-22T09:52:21Z",
  mb_sound: "0.12.0.usegit (5ae96ae)",
  from: "bin/synths/club_voices.rb",
  description: "An organ bass: drawbars through a lowpass, the twelfth pinging at the strike, a key click, a soft clip; four voices, so it plays bass lines low down and organ stabs higher up.",
  tags: [:bass, :organ, :house, :garage],
  meta: { origin: "From bin/synths/club_voices.rb, library-pack-1, 2026-12-22." },
  options: { patch: :organ_bass }
inputs midi: :notes
param :cutoff, (150.0..9000.0).at(1500.0), curve: :exp, unit: "Hz", description: "Lowpass at C2 before the strike opens it (follows the keys by half)"
param :perc, (0.0..1.5).at(0.7), description: "Percussion: the twelfth pinging at the strike"
param :click, (0.0..1.0).at(0.35), description: "Key click"
param :decay, (0.1..5.0).at(0.9), curve: :exp, unit: "s", description: "Seconds the level takes to fall to its held share"
param :hold, (0.0..1.0).at(0.3), description: "Level kept while the key is held: 0 a pluck, 1 an organ"
param :drive, (0.5..6.0).at(1.5), curve: :exp, description: "Gain into the soft clipper"

synth(midi, voices: 4) { |v|
  vel = v.velocity
  hand = (v.cc(1) + v.aftertouch).aclip(0, 1)
  sig = v.hz
  perc2 = sig.wavetable(wavetable_of([0, 0, 1.0, 0, 0, 0.6, 0, 0, 0.3, 0, 0, 0.35])) * v.env(0.001, 0.3, 0, 0.05, gm: false).sensitivity(0.3..1) * perc
  click2 = noise.filter(:bandpass, cutoff: 2400, quality: 0.8) * v.env(0.0005, 0.03, 0, 0.01, gm: false).sensitivity(0..1) * click
  strike = v.env(0.001, 0.25, 0, 0.05, gm: false).sensitivity(0..1)
  cut = cutoff * 2 ** ((v.number - 36) / 24.0 + strike * 1.6 + vel * 1.2 - 0.9 + hand * 2)
  amp = v.env(0.002, decay, hold, 0.07, gm: false).sensitivity(0.35..1)
  tone = (sig.wavetable(wavetable_of([1.0, 0.85, 0.25, 0.5, 0, 0.28, 0, 0.32, 0, 0.12, 0, 0.14, 0, 0.04, 0, 0.12, 0, 0, 0, 0.05, 0, 0, 0, 0.06])) + perc2) * 1.1 + click2
  (tone.lp4(cut.aclip(40, 16000), resonance: 0.1) * amp * drive * (hand + 1)).softclip(0.45, 0.95) * (drive * 0.6666666666666666) ** (-0.5)
}.softclip(0.95, 1.6).at(-3.8.db)
