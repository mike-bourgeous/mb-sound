# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 54,
  name: "coil_tine",
  kind: :synth,
  saved: "2026-12-24T05:59:47Z",
  mb_sound: "0.12.0.usegit (7fd8fe2)",
  from: "bin/synths/studio_voices.rb",
  description: "Electric tine piano: a tine swinging across a magnet, its coil hearing how fast the field changes; round and bell-like when soft, glassy and barking when hard; the mod wheel sways it from side to side",
  tags: [:keys, :piano, :electric, :tine],
  meta: { origin: "From bin/synths/studio_voices.rb, library-pack-1 (pack E), 2026-12-21." },
  options: { patch: :coil_tine }
inputs midi: :notes
param :gap, (0.3..2.0).at(0.9), description: "Width of the pickup's field, in swings of a hard C4: narrow barks early, wide stays clean"
param :offset, (0.05..1.5).at(0.5), description: "How far to the side of the pickup it rests: near 0 hollow and an octave up, further cleaner until a hard note reaches it"
param :clang, (0.0..1.0).at(0.125), description: "Level of the metal's own upper tones at the strike, which are out of tune with the note"
param :tone, (200.0..8000.0).at(1800.0), description: "Hammer hardness: the strike's lowpass in Hz at C4 and medium velocity"
param :decay, (0.2..12.0).at(9.0), description: "Seconds it rings at C4"
param :release, (0.02..4.0).at(0.25), description: "Damper time in seconds"
param :tremolo, (0.0..1.0).at(0.0), description: "Tremolo depth (the mod wheel adds to it)"

notes = Notes.new(midi)
(synth(notes, voices: 8, retrigger: :string) { |v|
  sig = v.keytrack
  sig2 = v.velocity
  sig3 = v.trigger.filter(:lowpass, cutoff: (tone * 2 ** (sig * 0.5 + sig2 * 3 - 1.8)).aclip(100, 18000), quality: 0.6) * (sig2 * 1.1 * 2 ** (sig * -0.35))
  sig4 = decay * 2 ** (sig * -0.5)
  sig5 = v.freq
  sig6 = (sig3.resonate([[1, 1, 1], [2.0, 0.05, 0.5]], sig5, decay: sig4, normalize: false) + sig3.resonate([[7.1, 0.07, 0.1], [15.8, 0.03, 0.04]], sig5, decay: sig4, normalize: false) * clang) * v.env(0.003, 0, 1, release, gm: false).no_velocity
  sig7 = offset / gap
  sig8 = 1 / (sig7 * sig7 + 1)
  (sig6 * (sig6 + offset * 2) * (1 / (((sig6 + offset) / gap) ** 2 + 1)) * sig8 * 1.5 / (gap * (sig7 * sig8 * sig8 * 2 + 0.5))).derivative(per: :sample) * 7639.437268410977 / sig5
}.filter(:highpass, cutoff: 45, quality: 0.7).stereo.balance(4.8.hz.lfo * ((tremolo + notes.cc(1)).aclip(0, 1) * 0.8)) * 0.4).at(-0.7.db)
