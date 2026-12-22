# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 37,
  name: "overtone_dance",
  kind: :synth,
  saved: "2026-12-22T21:50:21Z",
  mb_sound: "0.12.0.usegit (2928c27)",
  from: "bin/synths/ambient_voices.rb",
  description: "A drone whose overtones dance: up to five of them whistle over the same two old oscillators, stepping in turn, resting on octaves, fifths, and thirds, then straying to sevenths, ninths, and notes between the keys and coming home.  The tension knob is how far they stray at the top of each arc, and the mod wheel and aftertouch push them there; velocity is how loud they sing.",
  tags: [:pad, :drone, :harmonics, :evolving, :generative],
  meta: { origin: "From bin/synths/ambient_voices.rb, library-pack-1, 2026-12-21." },
  options: { patch: :overtone_dance }
inputs midi: :notes
param :tension, (0.0..1.0).at(0.6), description: "How far from consonant the overtones stray before they come home: 0 never"
param :arc, (2.0..90.0).at(16.0), curve: :exp, unit: "s", description: "Seconds from home, away, and back"
param :dancers, (1.0..5.0).at(2.0), description: "How many overtones dance (between whole numbers the next one fades in)"
param :pace, (0.1..12.0).at(1.4), curve: :exp, description: "Steps per second, all the dancers together"
param :focus, (0.0..1.0).at(0.6), description: "How far the overtones stand out of the drone"
param :cutoff, (80.0..6000.0).at(400.0), curve: :exp, unit: "Hz", description: "Lowpass on the drone under them in Hz, at C3"
param :release, (0.05..15.0).at(3.5), curve: :exp, unit: "s", description: "Release in seconds"

synth(Notes.new(midi), voices: 3, retrigger: :reuse) { |v|
  sig = v.freq
  sig2 = drift(0.07, range: -0.2..0.2, smooth: :smoothstep, from: 0.0)
  sig3 = drift(0.05, range: -0.2..0.2, smooth: :smoothstep, from: 0.0)
  sig4 = (sig + sig2).tone.saw + (sig + 0.43 + sig3).tone.saw
  sig5 = sig4.lp4((cutoff * 2 ** ((v.number - 48) / 24.0)).aclip(40, 12000), resonance: 0.08) * 0.5
  fx = (tension * v.lfo(arc ** (-1), shape: :triangle, skew: 0.67, phase: 0.665, unipolar: true) + (v.mod + v.aftertouch).aclip(0, 1) * 0.8).aclip(0, 1)
  sig6 = fx * 0.6923076923076923 + 0.3076923076923077
  sig7 = drift(pace / dancers, range: 0..1, smooth: :step, jitter: 0.6)
  fx2 = (sig7 ** (1 - fx * 0.5) * sig6 * 13 - 0.5).aclip(0, 12).aquantize(1)
  fx3 = ((fx2 - 0).aclip(0, 1) * 2 + (fx2 - 1).aclip(0, 1) * 2 + (fx2 - 2).aclip(0, 1) * -3 + (fx2 - 3).aclip(0, 1) * 5 + (fx2 - 4).aclip(0, 1) * 2 + (fx2 - 5).aclip(0, 1) * -3 + (fx2 - 6).aclip(0, 1) * -2 + (fx2 - 7).aclip(0, 1) * 8 + (fx2 - 8).aclip(0, 1) * -1 + (fx2 - 9).aclip(0, 1) * -3 + (fx2 - 10).aclip(0, 1) * 2 + (fx2 - 11).aclip(0, 1) * 4 + 4).smooth(0.09, keep_up: false)
  sig8 = sig4.filter(:bandpass, cutoff: (sig * fx3).aclip(30, 12000), quality: 45) * fx3 ** 0.6 * (dancers - 0).aclip(0, 1)
  sig9 = drift(pace / dancers, range: 0..1, smooth: :step, jitter: 0.6)
  fx4 = (sig9 ** (1 - fx * 0.5) * sig6 * 13 - 0.5).aclip(0, 12).aquantize(1)
  fx5 = ((fx4 - 0).aclip(0, 1) * 2 + (fx4 - 1).aclip(0, 1) * 2 + (fx4 - 2).aclip(0, 1) * -3 + (fx4 - 3).aclip(0, 1) * 5 + (fx4 - 4).aclip(0, 1) * 2 + (fx4 - 5).aclip(0, 1) * -3 + (fx4 - 6).aclip(0, 1) * -2 + (fx4 - 7).aclip(0, 1) * 8 + (fx4 - 8).aclip(0, 1) * -1 + (fx4 - 9).aclip(0, 1) * -3 + (fx4 - 10).aclip(0, 1) * 2 + (fx4 - 11).aclip(0, 1) * 4 + 4).smooth(0.09, keep_up: false)
  sig10 = sig4.filter(:bandpass, cutoff: (sig * fx5).aclip(30, 12000), quality: 45) * fx5 ** 0.6 * (dancers - 1).aclip(0, 1)
  sig11 = drift(pace / dancers, range: 0..1, smooth: :step, jitter: 0.6)
  fx6 = (sig11 ** (1 - fx * 0.5) * sig6 * 13 - 0.5).aclip(0, 12).aquantize(1)
  fx7 = ((fx6 - 0).aclip(0, 1) * 2 + (fx6 - 1).aclip(0, 1) * 2 + (fx6 - 2).aclip(0, 1) * -3 + (fx6 - 3).aclip(0, 1) * 5 + (fx6 - 4).aclip(0, 1) * 2 + (fx6 - 5).aclip(0, 1) * -3 + (fx6 - 6).aclip(0, 1) * -2 + (fx6 - 7).aclip(0, 1) * 8 + (fx6 - 8).aclip(0, 1) * -1 + (fx6 - 9).aclip(0, 1) * -3 + (fx6 - 10).aclip(0, 1) * 2 + (fx6 - 11).aclip(0, 1) * 4 + 4).smooth(0.09, keep_up: false)
  sig12 = sig4.filter(:bandpass, cutoff: (sig * fx7).aclip(30, 12000), quality: 45) * fx7 ** 0.6 * (dancers - 2).aclip(0, 1)
  sig13 = drift(pace / dancers, range: 0..1, smooth: :step, jitter: 0.6)
  fx8 = (sig13 ** (1 - fx * 0.5) * sig6 * 13 - 0.5).aclip(0, 12).aquantize(1)
  fx9 = ((fx8 - 0).aclip(0, 1) * 2 + (fx8 - 1).aclip(0, 1) * 2 + (fx8 - 2).aclip(0, 1) * -3 + (fx8 - 3).aclip(0, 1) * 5 + (fx8 - 4).aclip(0, 1) * 2 + (fx8 - 5).aclip(0, 1) * -3 + (fx8 - 6).aclip(0, 1) * -2 + (fx8 - 7).aclip(0, 1) * 8 + (fx8 - 8).aclip(0, 1) * -1 + (fx8 - 9).aclip(0, 1) * -3 + (fx8 - 10).aclip(0, 1) * 2 + (fx8 - 11).aclip(0, 1) * 4 + 4).smooth(0.09, keep_up: false)
  sig14 = sig4.filter(:bandpass, cutoff: (sig * fx9).aclip(30, 12000), quality: 45) * fx9 ** 0.6 * (dancers - 3).aclip(0, 1)
  sig15 = drift(pace / dancers, range: 0..1, smooth: :step, jitter: 0.6)
  fx10 = (sig15 ** (1 - fx * 0.5) * sig6 * 13 - 0.5).aclip(0, 12).aquantize(1)
  fx11 = ((fx10 - 0).aclip(0, 1) * 2 + (fx10 - 1).aclip(0, 1) * 2 + (fx10 - 2).aclip(0, 1) * -3 + (fx10 - 3).aclip(0, 1) * 5 + (fx10 - 4).aclip(0, 1) * 2 + (fx10 - 5).aclip(0, 1) * -3 + (fx10 - 6).aclip(0, 1) * -2 + (fx10 - 7).aclip(0, 1) * 8 + (fx10 - 8).aclip(0, 1) * -1 + (fx10 - 9).aclip(0, 1) * -3 + (fx10 - 10).aclip(0, 1) * 2 + (fx10 - 11).aclip(0, 1) * 4 + 4).smooth(0.09, keep_up: false)
  sig16 = sig4.filter(:bandpass, cutoff: (sig * fx11).aclip(30, 12000), quality: 45) * fx11 ** 0.6 * (dancers - 4).aclip(0, 1)
  sig17 = v.velocity
  sig18 = focus * 1.4 * (0.4 + 0.6 * sig17) * dancers ** (-0.4)
  stereo(sig5 + (sig8 + sig12 + sig16 * 0.7 + sig10 * 0.35 + sig14 * 0.35) * sig18, sig5 + (sig10 + sig14 + sig16 * 0.7 + sig8 * 0.35 + sig12 * 0.35) * sig18) * v.env(1.8, 0, 1, release, gm: false, curve: :gentle).no_velocity * (0.5 + 0.5 * sig17) * 0.461
}
