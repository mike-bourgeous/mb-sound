# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 53,
  name: "chord_riser",
  kind: :synth,
  saved: "2026-12-22T07:07:09Z",
  mb_sound: "0.12.0.usegit (edb0b78)",
  from: "bin/synths/drop_voices.rb",
  description: "A riser you play as a chord: hold the notes the drop lands on and they climb up to them over a few bars, opening, getting louder, and pulsing faster and faster; let go on the drop.  Harder notes are louder, and the mod wheel opens it early.",
  tags: [:build, :tempo, :wide, :saw, :transition],
  meta: { origin: "From bin/synths/drop_voices.rb (library-pack-1, 2026-12-21)." },
  options: { patch: :chord_riser }
inputs midi: :notes
param :bars, (0.25..8.0).at(2.0), description: "Bars the climb takes to land on the played notes"
param :climb, (0.0..36.0).at(12.0), description: "Semitones it starts below them"
param :pulse, (0.0..1.0).at(0.6), description: "How deep it pulses (eighths at first, then faster up to 32nds)"
param :cutoff, (80.0..4000.0).at(350.0), description: "Lowpass cutoff in Hz at the start, at C4 (it opens five octaves)"
param :width, (0.0..1.0).at(0.8), description: "Stereo width (0: mono)"
param :release, (0.01..4.0).at(0.4), description: "Release in seconds"

synth(midi, voices: 5, spares: 1) { |v|
  rise = bars.bars.hz.freq.integral(reset: v.trigger, range: 0..1)
  f = v.hz.transpose((rise - 1) * climb)
  center = f.transpose(0.02).saw
  saws = stereo(f.transpose(0.12).saw.with_phase(0.1) + center, f.transpose(-0.12).saw.with_phase(0.85) + center).width(width) * 0.5
  air = noise.filter(:bandpass, cutoff: (f.freq * 4).aclip(100, 9000), quality: 2.5) * rise * 0.6
  beat = v.lfo((0.125 * 2 ** ((rise * 3).aclip(0, 2.99).floor * -1)).bars, shape: :triangle, unipolar: true, sync: :key)
  chop = 1 - beat * pulse * (rise * 0.5 + 0.5)
  cut = (rise + v.mod * 0.3).around(v.keytrack.around(cutoff, 0.6999999999999998.oct), 5.oct).aclip(20, 17000)
  (saws + air).lp4(cut, resonance: 0.25) * chop * v.amp_env(0.05, 0, 1, release, gm: false) * (rise * 0.7 + 0.3)
}.filter(:highpass, cutoff: 150, quality: 0.7).at(1.0.db)
