# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 37,
  name: "string_machine",
  kind: :synth,
  saved: "2026-12-22T07:08:26Z",
  mb_sound: "0.12.0.usegit (41bd139)",
  from: "bin/synths/jungle_voices.rb",
  description: "A string machine: a saw and its octave a note, like the divide-down string synths of the 1970s, through a three-phase ensemble (three short delays swept slowly and fast, a third of a cycle apart) that turns them into a wide section; brighter with velocity, the mod wheel, and aftertouch.",
  tags: [:strings, :pad, :ensemble, :saw, :analog],
  meta: { origin: "From bin/synths/jungle_voices.rb, library-pack-1, 2026-12-21." },
  options: { patch: :string_machine }
inputs midi: :notes
param :octave, (0.0..1.0).at(0.5), description: "The upper octave's level (the lower one falls to half as it rises)"
param :ensemble, (0.0..1.5).at(1.0), description: "Depth of the ensemble's sweeps (0: one plain, mono voice)"
param :cutoff, (300.0..14000.0).at(4500.0), description: "Lowpass cutoff in Hz at C4"
param :attack, (0.002..4.0).at(0.12), description: "Attack in seconds"
param :release, (0.02..8.0).at(0.7), description: "Release in seconds"

fx = synth(Notes.new(midi), voices: 8) { |v|
  sig = v.hz
  (sig.saw.free(true) * (1 - octave * 0.5) + sig.transpose(12).saw.free(true) * octave).filter(:lowpass, cutoff: v.aftertouch.around(v.mod.around((v.velocity - 0.75).around(v.keytrack.around(cutoff, 0.3.oct), 2.0.oct), 1.5.oct), 1.0.oct).aclip(20, 18000), quality: 0.6) * v.env(attack, 0, 1, release, gm: false)
}.filter(:highpass, cutoff: 190, quality: 0.6).multitap(((0.62.hz.lfo.with_phase(0.0) * 2.4 + 6.1.hz.lfo.with_phase(0.0) * 0.24) * ensemble + 8.0) * 0.001, ((0.62.hz.lfo.with_phase(0.3333333333333333) * 2.4 + 6.1.hz.lfo.with_phase(0.3333333333333333) * 0.24) * ensemble + 8.0) * 0.001, ((0.62.hz.lfo.with_phase(0.6666666666666666) * 2.4 + 6.1.hz.lfo.with_phase(0.6666666666666666) * 0.24) * ensemble + 8.0) * 0.001)
sig = fx[1]
stereo(fx[0] + sig * 0.7, fx[2] + sig * 0.7) * 0.6 * 0.3972
