# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 37,
  name: "steel_pan",
  kind: :synth,
  saved: "2026-12-24T04:14:41Z",
  mb_sound: "0.12.0.usegit (b073f17)",
  from: "bin/synths/jungle_voices.rb",
  description: "A steel pan: the note, its octave, and its twelfth, the upper two blooming a moment after the strike as the metal passes its energy up, with a soft tap of tone on a knob, notes placed across the stereo field by key; harder notes ring brighter, and the mod wheel (or roll) keeps the mallets rolling and the note sounding.",
  tags: [:keys, :percussion, :sunny, :metal],
  meta: { origin: "From bin/synths/jungle_voices.rb, library-pack-1, 2026-12-21." },
  options: { patch: :steel_pan }
inputs midi: :notes
param :bright, (0.0..1.0).at(0.6), description: "Level of the octave and the partials above it (velocity scales it)"
param :thunk, (0.0..1.0).at(0.0), description: "Level of the mallet's tap, a short tone with no noise in it"
param :roll, (0.0..1.0).at(0.0), description: "Depth of a mallet roll, 13 strokes a second (the mod wheel adds to it)"
param :width, (0.0..1.0).at(0.5), description: "How far the keys spread from left (low) to right (high)"
param :decay, (0.05..6.0).at(1.6), description: "Decay in seconds at C4 (shorter up the keys)"
param :release, (0.02..4.0).at(0.5), description: "Release in seconds"

notes = Notes.new(midi)
synth(notes, voices: 8) { |v|
  sig = v.keytrack
  sig2 = decay * 2 ** (sig * -0.4)
  sig3 = bright * (v.velocity * 0.9 + 0.3)
  sig4 = (roll + v.mod).aclip(0, 1) * 0.6
  sig5 = v.env(0.03, sig2 * 0.55, sig4, release, gm: false) * sig3
  sig6 = v.hz
  (sig6.sine * v.env(0.001, sig2, sig4, release, gm: false) + sig6.transpose(12.05).sine * (v.env(0.018, sig2 * 0.75, sig4, release, gm: false) * sig3 * 1.2) + sig6.transpose(19.06).sine * sig5 * 0.8 + sig6.transpose(24.1).sine * sig5 * 0.7 + sig6.transpose(17.5).sine * v.env(0.003, 0.035, 0, 0.02, gm: false) * 2.5 * thunk).pan((sig * width * 0.6).aclip(-1, 1))
} * (1 - (roll + notes.mod).aclip(0, 1) * 13.hz.saw.lfo.at(0..0.6)) * 0.3875
