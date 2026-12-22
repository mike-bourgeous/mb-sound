# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 37,
  name: "dub_siren",
  kind: :synth,
  saved: "2026-12-22T07:07:09Z",
  mb_sound: "0.12.0.usegit (edb0b78)",
  from: "bin/synths/drop_voices.rb",
  description: "A sound-system siren: a hollow tone swinging up and down around the note, from a wail to a two-tone alarm, with dark ping-pong echoes; the mod wheel speeds the swing up to eight times, and aftertouch opens the filter.  Hold one note and ride the wheel.",
  tags: [:lead, :dub, :echo, :alarm, :mono],
  meta: { origin: "From bin/synths/drop_voices.rb (library-pack-1, 2026-12-21)." },
  options: { patch: :dub_siren }
inputs midi: :notes
param :rate, (0.1..20.0).at(3.0), description: "Swings per second with the mod wheel down (up: eight times)"
param :depth, (0.0..24.0).at(5.0), description: "Semitones it swings either side of the note"
param :shape, (0.0..1.0).at(0.0), description: "The swing: 0 a wail (triangle), 1 two tones (square)"
param :cutoff, (400.0..12000.0).at(2500.0), description: "Lowpass cutoff in Hz (velocity moves it about an octave)"
param :echo, (0.0..0.9).at(0.35), description: "Level and feedback of the dotted-eighth echoes (0: dry)"
param :release, (0.01..3.0).at(0.15), description: "Release in seconds"

voice = synth(midi, voices: 1) { |v|
  swing = v.lfo(rate * 2 ** (v.mod * 3), shape: :triangle, sync: :key)
  turn = swing * (1 - shape) + (swing * 20).aclip(-1, 1) * shape
  f = v.hz.glide(0.08).transpose(turn * depth)
  cut = (cutoff * 2 ** (v.velocity * 1.5 - 1.1 + v.aftertouch * 2)).aclip(20, 18000)
  (f.square.free(true) * 0.5 + f.triangle.free(true) * 0.6).lp4(cut, resonance: 0.3).named("filter") * v.amp_env(0.004, 0.2, 0.9, release, gm: false)
}
(voice + voice.ping_pong(3.n16, feedback: echo, wet: 1, dry: 0).filter(:lowpass, cutoff: 2600).filter(:highpass, cutoff: 350) * echo).at(-3.9.db)
