# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 53,
  name: "chip_lead",
  kind: :synth,
  saved: "2026-12-24T04:32:37Z",
  mb_sound: "0.12.0.usegit (0eeef05)",
  from: "bin/synths/studio_voices.rb",
  description: "Chip lead: a game console's pulse channel, its volume falling in fifteen steps, an octave flick on the front of each note, late vibrato (more on the mod wheel), and a second channel echoing it three sixteenths behind",
  tags: [:lead, :game, :retro, :mono, :pulse],
  meta: { origin: "From bin/synths/studio_voices.rb, library-pack-1 (pack E), 2026-12-21." },
  options: { patch: :chip_lead }
inputs midi: :notes
param :duty, (0.06..0.5).at(0.25), description: "Pulse width: 0.5 hollow, 0.25 bright, 0.06 thin"
param :flick, (-12.0..24.0).at(12.0), description: "Semitones off the note for its first 30 ms (0 none, 12 an octave above)"
param :vibrato, (0.0..1.0).at(0.25), description: "Vibrato depth in semitones (it arrives after a third of a second)"
param :decay, (0.03..5.0).at(0.9), description: "Seconds the volume steps take to fall"
param :echo, (0.0..0.8).at(0.35), description: "Level of the echoing channel"
param :glide, (0.0..0.5).at(0.0), description: "Slide between overlapping notes in seconds"
param :even, (0.0..1.0).at(1.0), description: "The pulse's shape at the same tone and loudness, a switch: 1 its peaks evened out, kinder to clippers and mastering, 0 the plain lopsided pulse"

(synth(Notes.new(midi), voices: 1, retrigger: :reuse) { |v|
  osc = v.hz.glide(glide, legato: true).transpose((v.env(0, 0.034, 0, 0.001, gm: false, curve: :linear).no_velocity * 100).aclip(0, 1) * flick).vibrato(6.5, depth: vibrato * v.env(0.35, 0, 1, 0.1, gm: false).no_velocity + v.mod * 0.5).pwm(duty - (v.velocity - 0.75) * 0.1).square.free(true)
  sig = v.freq
  fx = even.aquantize(1).smooth(0.01)
  (osc * (1 - fx) + osc.filter(:allpass, cutoff: (sig * 1.5).aclip(20, 20000), quality: 0.5).filter(:allpass, cutoff: (sig * 4).aclip(20, 20000), quality: 0.5).filter(:allpass, cutoff: (sig * 10).aclip(20, 20000), quality: 0.5) * fx) * v.env(0.001, decay, 0.35, 0.05, gm: false).aquantize(0.06666666666666667).smooth(0.001)
}.filter(:highpass, cutoff: 120, quality: 0.7).lp1(10000).delay(3.n16, feedback: echo * 0.6, dry: 1, wet: echo) * 0.5).at(-3.3.db)
