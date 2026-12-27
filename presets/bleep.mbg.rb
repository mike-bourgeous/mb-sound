# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 53,
  name: "bleep",
  kind: :synth,
  saved: "2026-12-22T21:24:36Z",
  mb_sound: "0.12.0.usegit (2928c27)",
  from: "bin/synths/club_voices.rb",
  description: "A bleep: a pure tone dropping onto each note, from a sine to a square on one knob, with its own echo; one voice, gliding between touching notes; the wheel and aftertouch bring vibrato.",
  tags: [:lead, :techno, :house, :pure, :echo],
  meta: { origin: "From bin/synths/club_voices.rb, library-pack-1, 2026-12-22." },
  options: { patch: :bleep }
inputs midi: :notes
param :tone, (0.0..1.0).at(0.35), description: "Wave: 0 a sine, 0.5 hollow, 1 a square (velocity adds to it)"
param :blip, (0.0..36.0).at(4.0), description: "Semitones the pitch falls onto each note: 0 none, 12 a chirp"
param :decay, (0.05..5.0).at(0.7), curve: :exp, unit: "s", description: "Seconds the level takes to fall to its held share"
param :hold, (0.0..1.0).at(0.4), description: "Level kept while the key is held: 0 a pluck, 1 steady"
param :glide, (0.0..0.5).at(0.04), description: "Glide between touching notes in seconds"
param :echo, (0.0..0.9).at(0.25), description: "Level and length of the echo (0: dry)"

synth(midi, voices: 1, legato: :touching) { |v|
  f = v.hz.glide(glide, legato: true).vibrato(5.6, depth: (v.cc(1) + v.aftertouch).aclip(0, 1) * 0.6)
  drop = v.env(0.0, 0.05, 0, 0.01, gm: false).no_velocity.legato(:touching)
  shape = (tone * v.env(0.001, 1.5, 0.6, 0.1, gm: false).sensitivity(0.4..1.2).legato(:touching)).aclip(0, 1)
  amp = v.env(0.002, decay, hold, 0.06, gm: false).sensitivity(0.4..1).legato(:touching)
  f.transpose(drop * blip).wavetable(wavetable_of(:sine, [1, 0.06, 0.3, 0, 0.12, 0, 0.05], [1, 0.12, 0.45, 0, 0.28, 0, 0.2, 0, 0.15, 0, 0.12, 0, 0.1], normalize: nil), scan: shape).free(true) * amp * 0.8
}.ping_pong(3.n16, feedback: echo * 0.7, wet: echo * 0.8, spread: 0.7, low_cut: 300, high_cut: 4500).at(-0.6.db)
