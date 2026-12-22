# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 37,
  name: "rumble",
  kind: :synth,
  saved: "2026-12-22T12:27:46Z",
  mb_sound: "0.12.0.usegit (ccd1507)",
  from: "bin/synths/club_voices.rb",
  description: "A techno rumble: hold one low note and it rolls in sixteenths, ducking on every beat to leave room for the kick; a sine and rough noise around the note, driven, then darkened, mono below 130 Hz; one voice.",
  tags: [:bass, :sub, :techno, :rolling],
  meta: { origin: "From bin/synths/club_voices.rb, library-pack-1, 2026-12-22." },
  options: { patch: :rumble }
inputs midi: :notes
param :cutoff, (60.0..2000.0).at(260.0), curve: :exp, unit: "Hz", description: "Lowpass in Hz (velocity and the wheel open it)"
param :roll, (0.0..1.0).at(0.6), description: "Depth of the sixteenths (0: steady)"
param :hole, (0.0..1.0).at(0.6), description: "How far it ducks on every beat (0: no ducking, 1: silent under the kick)"
param :noise, (0.0..1.0).at(0.55), description: "Rough noise around the note against the clean sine"
param :drive, (0.5..8.0).at(2.0), curve: :exp, description: "Gain into the soft clipper"
param :release, (0.02..2.0).at(0.12), curve: :exp, unit: "s", description: "Release in seconds"

lfo = 1.n4.hz.lfo.drumramp.at(0..1)
lfo2 = 1.n16.hz.lfo.drumramp.at(0..1)
sig = 1 - hole * (1 - (lfo * 3.6).aclip(0, 1) * ((1 - lfo) * 25).aclip(0, 1))
sig2 = 1 - roll * (1 - (lfo2 * 7).aclip(0, 1) * (1 - lfo2) ** 0.7)
sig3 = synth(midi, voices: 1, legato: :touching) { |v|
  f = v.hz.glide(0.04, legato: true)
  amp = v.env(0.012, 0.3, 0.9, release, gm: false).sensitivity(0.6..1).legato
  cut = (cutoff * 2 ** ((v.cc(1) + v.aftertouch).aclip(0, 1) * 2.5 + v.velocity - 0.8)).aclip(40, 6000)
  sub = f.sine.reset(v.trigger(legato: true), to: nil, keep_feedback: nil) * (1 - noise * 0.4) * 0.8
  osc = noise()
  sig4 = osc * noise
  sig5 = f.freq
  osc2 = noise()
  sig6 = osc2 * noise
  channels(((sub + (sig4.filter(:bandpass, cutoff: sig5, quality: 9) * 5 + sig4.filter(:bandpass, cutoff: sig5 * 2, quality: 7) * 4.5 + sig4.filter(:bandpass, cutoff: sig5 * 3, quality: 6) * 3.5)) * drive).softclip(0.3, 0.9).lp4(cut, resonance: 0.1) * (amp * sig * sig2 * (drive * 0.5) ** (-0.5)), ((sub + (sig6.filter(:bandpass, cutoff: sig5, quality: 9) * 5 + sig6.filter(:bandpass, cutoff: sig5 * 2, quality: 7) * 4.5 + sig6.filter(:bandpass, cutoff: sig5 * 3, quality: 6) * 3.5)) * drive).softclip(0.3, 0.9).lp4(cut, resonance: 0.1) * (amp * sig * sig2 * (drive * 0.5) ** (-0.5)))
}.mid_side
channels(sig3[0], sig3[1].filter(:highpass, cutoff: 130, quality: 0.7071067811865476).filter(:highpass, cutoff: 130, quality: 0.7071067811865476)).from_mid_side.at(2.0.db)
