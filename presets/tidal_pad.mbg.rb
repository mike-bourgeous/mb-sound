# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 37,
  name: "tidal_pad",
  kind: :synth,
  saved: "2026-12-22T07:21:52Z",
  mb_sound: "0.12.0.usegit (41bd139)",
  from: "bin/synths/ambient_voices.rb",
  description: "A pad of plain tones that beat instead of chorusing: every note is the same few beats a second wide from bottom to top, as a tuner would set it, and its root, middle, and air rise and fall on tides of their own that never line up.  Velocity and the mod wheel or aftertouch bring up the air.",
  tags: [:pad, :slow, :evolving, :soft, :warm],
  meta: { origin: "From bin/synths/ambient_voices.rb, library-pack-1, 2026-12-21." },
  options: { patch: :tidal_pad }
inputs midi: :notes
param :beat, (0.0..6.0).at(0.8), description: "Beats per second between left and right (the same at every pitch)"
param :tide, (0.0..8.0).at(1.0), description: "Speed of the tides (1: twenty to thirty seconds each)"
param :air, (0.0..1.0).at(0.4), description: "Level of the high partials"
param :attack, (0.01..12.0).at(1.6), description: "Attack in seconds"
param :release, (0.05..20.0).at(4.0), description: "Release in seconds"

synth(midi, voices: 6) { |v|
  sig = v.freq
  sig2 = v.lfo(tide / 29.9, shape: :sine, sync: :random)
  sig3 = sig2.at(0.65..1.0)
  sig4 = v.lfo(tide / 23.5, shape: :sine, sync: :random)
  sig5 = sig4.at(0.15..1.0)
  sig6 = v.lfo(tide / 19.7, shape: :sine, sync: :random)
  sig7 = sig6.at(0.0..1.0)
  sig8 = (air * (0.15 + 1.1 * v.velocity ** 1.5) + (v.mod + v.aftertouch).aclip(0, 1) * 0.8) * 0.5
  sig9 = (sig * 9).tone.sine * 0.35 * sig7 * sig8
  sig10 = sig.tone.triangle * sig3 * 0.7
  stereo((sig + beat * 0.5 * 1).tone.triangle * sig3 * 0.32 + ((sig * 2 - beat * 0.5 * 1).tone.sine * 0.3 + (sig * 3 + beat * 0.35 * 1).tone.sine * 0.22) * sig5 + ((sig * 4 + beat * 0.8 * 1).tone.sine * 0.8 + (sig * 6 - beat * 0.6 * 1).tone.sine * 0.6) * sig7 * sig8 + sig10 + sig9, (sig + beat * 0.5 * -1).tone.triangle * sig3 * 0.32 + ((sig * 2 - beat * 0.5 * -1).tone.sine * 0.3 + (sig * 3 + beat * 0.35 * -1).tone.sine * 0.22) * sig5 + ((sig * 4 + beat * 0.8 * -1).tone.sine * 0.8 + (sig * 6 - beat * 0.6 * -1).tone.sine * 0.6) * sig7 * sig8 + sig10 + sig9) * v.env(attack, 0, 1, release, gm: false, curve: :gentle) * 0.344
}
