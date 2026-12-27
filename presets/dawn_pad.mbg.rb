# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 53,
  name: "dawn_pad",
  kind: :synth,
  saved: "2026-12-22T07:08:26Z",
  mb_sound: "0.12.0.usegit (41bd139)",
  from: "bin/synths/jungle_voices.rb",
  description: "A warm pad that opens while it is held: three detuned saws a note spread in stereo through a gentle four-pole, each note's filter climbing for a few seconds and settling half way; highpassed at 140 Hz to leave room for a sub, brighter with velocity, the mod wheel, and aftertouch.",
  tags: [:pad, :warm, :saw, :slow, :jungle],
  meta: { origin: "From bin/synths/jungle_voices.rb, library-pack-1, 2026-12-21." },
  options: { patch: :dawn_pad }
inputs midi: :notes
param :cutoff, (100.0..8000.0).at(700.0), description: "Lowpass cutoff in Hz at C4 when a note starts"
param :bloom, (0.0..4.0).at(2.2), unit: "oct", description: "Octaves the filter climbs while a note is held"
param :rise, (0.1..10.0).at(3.0), description: "Seconds the climb takes (then it settles half way over twice as long)"
param :detune, (0.0..0.5).at(0.14), description: "Detune of the outer saws in semitones"
param :width, (0.0..1.0).at(0.8), description: "Stereo spread of the saws"
param :attack, (0.005..5.0).at(0.5), description: "Attack in seconds"
param :release, (0.05..8.0).at(1.6), description: "Release in seconds"

synth(Notes.new(midi), voices: 8) { |v|
  v.hz.unison(3, detune: detune, spread: width, detune_mode: :interp) { |p, _i|
    p.saw
  }.lp4(v.env(rise, rise * 2, 0.55, release, gm: false).no_velocity.around(v.aftertouch.around(v.mod.around((v.velocity - 0.75).around(v.keytrack.around(cutoff, 0.4000000000000001.oct), 2.0.oct), 2.0.oct), 1.5.oct), bloom), resonance: 0.08) * v.env(attack, 2.0, 0.85, release, gm: false)
}.filter(:highpass, cutoff: 140, quality: 0.7071) * 0.3376
