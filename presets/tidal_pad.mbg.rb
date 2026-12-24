# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 37,
  name: "tidal_pad",
  kind: :synth,
  saved: "2026-12-22T23:19:33Z",
  mb_sound: "0.12.0.usegit (990a47e)",
  from: "bin/synths/ambient_voices.rb",
  description: "A pad of plain tones that beat instead of chorusing: every note is the same few beats a second wide from bottom to top, as a tuner would set it, and its root, middle, and air rise and fall on tides of their own that never line up.  Velocity and the mod wheel or aftertouch bring up the air; the evolve knob lets other notes drift through each one.",
  tags: [:pad, :slow, :evolving, :soft, :warm],
  meta: { origin: "From bin/synths/ambient_voices.rb, library-pack-1, 2026-12-21." },
  options: { patch: :tidal_pad }
inputs midi: :notes
param :beat, (0.0..6.0).at(0.8), description: "Beats per second between left and right (the same at every pitch)"
param :tide, (0.0..8.0).at(1.0), description: "Speed of the tides (1: twenty to thirty seconds each)"
param :air, (0.0..1.0).at(0.4), description: "Level of the high partials"
param :evolve, (0.0..1.0).at(0.0), description: "How much other notes come and go inside each held one: its fourth, fifth, and ninth, every ten to twenty seconds (the tide brings them: none at tide 0)"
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
  osc = noise
  sig9 = v.trigger
  fx = (osc.abs.sample_hold(v.lfo(tide / 13.7, shape: :sine, phase: 0.0) + sig9 * 8) * 8 - 0.5).aclip(0, 7).aquantize(1)
  sig10 = (sig * ((fx - 0).aclip(0, 1) * 0.25 + (fx - 1).aclip(0, 1) * 0.4166666666666665 + (fx - 2).aclip(0, 1) * 0.3333333333333335 + (fx - 3).aclip(0, 1) * 1.0 + (fx - 4).aclip(0, 1) * 0.5 + (fx - 5).aclip(0, 1) * 0.833333333333333 + (fx - 6).aclip(0, 1) * 0.666666666666667 + 2.0)).tone.triangle * v.lfo(tide / 13.7, shape: :sine, phase: 0.75).at(0..1) ** 2 * evolve * 0.55
  osc2 = noise
  fx2 = (osc2.abs.sample_hold(v.lfo(tide / 9.1, shape: :sine, phase: 0.5) + sig9 * 8) * 8 - 0.5).aclip(0, 7).aquantize(1)
  sig11 = (sig * ((fx2 - 0).aclip(0, 1) * 0.25 + (fx2 - 1).aclip(0, 1) * 0.4166666666666665 + (fx2 - 2).aclip(0, 1) * 0.3333333333333335 + (fx2 - 3).aclip(0, 1) * 1.0 + (fx2 - 4).aclip(0, 1) * 0.5 + (fx2 - 5).aclip(0, 1) * 0.833333333333333 + (fx2 - 6).aclip(0, 1) * 0.666666666666667 + 2.0)).tone.triangle * v.lfo(tide / 9.1, shape: :sine, phase: 0.25).at(0..1) ** 2 * evolve * 0.55
  sig12 = 1 - evolve * 0.6
  sig13 = (sig * 9).tone.sine * 0.35 * sig7 * sig8
  sig14 = sig.tone.triangle * sig3 * 0.7
  stereo((sig + beat * 0.5 * 1).tone.triangle * sig3 * 0.32 + sig12 * ((sig * 2 - beat * 0.5 * 1).tone.sine * 0.3 + (sig * 3 + beat * 0.35 * 1).tone.sine * 0.22) * sig5 + ((sig * 4 + beat * 0.8 * 1).tone.sine * 0.8 + (sig * 6 - beat * 0.6 * 1).tone.sine * 0.6) * sig7 * sig8 + sig14 + sig13 + sig10 + sig11 * 0.4, (sig + beat * 0.5 * -1).tone.triangle * sig3 * 0.32 + sig12 * ((sig * 2 - beat * 0.5 * -1).tone.sine * 0.3 + (sig * 3 + beat * 0.35 * -1).tone.sine * 0.22) * sig5 + ((sig * 4 + beat * 0.8 * -1).tone.sine * 0.8 + (sig * 6 - beat * 0.6 * -1).tone.sine * 0.6) * sig7 * sig8 + sig14 + sig13 + sig10 * 0.4 + sig11) * v.env(attack, 0, 1, release, gm: false, curve: :gentle) * 0.344
}
