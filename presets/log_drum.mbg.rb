# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 37,
  name: "log_drum",
  kind: :synth,
  saved: "2026-12-22T09:52:21Z",
  mb_sound: "0.12.0.usegit (5ae96ae)",
  from: "bin/synths/club_voices.rb",
  description: "A log drum: a hollow wooden knock falling onto a low, softly clipped tone that rings like a drum; a bass line and its percussion in one, one voice, gliding between touching notes.",
  tags: [:bass, :house, :pitched, :wooden],
  meta: { origin: "From bin/synths/club_voices.rb, library-pack-1, 2026-12-22." },
  options: { patch: :log_drum }
inputs midi: :notes
param :drop, (0.0..36.0).at(14.0), description: "Semitones the pitch falls onto the note"
param :knock, (0.0..1.5).at(0.6), description: "Wooden knock at the strike"
param :decay, (0.15..5.0).at(1.2), curve: :exp, unit: "s", description: "Seconds a note rings"
param :drive, (0.5..10.0).at(2.6), curve: :exp, description: "Gain into the soft clipper: the hollow buzz"
param :cutoff, (150.0..9000.0).at(2600.0), curve: :exp, unit: "Hz", description: "Lowpass in Hz before the clipper: the knock and the ring, not the buzz"
param :glide, (0.0..0.5).at(0.07), description: "Glide between touching notes in seconds"

synth(midi, voices: 1, legato: :touching) { |v|
  hand = (v.cc(1) + v.aftertouch).aclip(0, 1)
  start = v.trigger(legato: true)
  f = v.hz.glide(glide, legato: true)
  falling = f.transpose(v.env(0.0, 0.11, 0, 0.02, gm: false, curve: 40).sensitivity(0.5..1) * drop)
  index = v.env(0.002, 0.3, 0.06, 0.05, gm: false).sensitivity(0..1) * 1.6 + hand * 1.5
  drum = falling.sine.reset(start, to: nil, keep_feedback: nil).pm((falling.transpose(19.02).sine.reset(start, to: nil, keep_feedback: nil) * index).radians)
  knock2 = f.transpose(31).sine.reset(start, to: nil, keep_feedback: nil) * v.env(0.001, 0.07, 0, 0.01, gm: false).sensitivity(0..1) * knock
  amp = v.env(0.0015, decay, 0, 0.09, gm: false).sensitivity(0.25..1)
  ((drum + knock2).lp4(cutoff * 2 ** hand, resonance: 0.15) * amp * drive).softclip(0.35, 0.9) * (drive * 0.3846153846153846) ** (-0.5)
}.at(-4.5.db)
