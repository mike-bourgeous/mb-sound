# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 37,
  name: "overtone_dance",
  kind: :synth,
  saved: "2026-12-24T04:15:29Z",
  mb_sound: "0.12.0.usegit (b073f17)",
  from: "bin/synths/ambient_voices.rb",
  description: "A drone whose overtones dance: up to five of them whistle over the same two old oscillators, each stepping in its own time, resting on octaves, fifths, and thirds, then straying to sevenths, ninths, and notes between the keys and coming home.  The tension knob is how far they stray at the top of each arc, and the mod wheel and aftertouch push them there; velocity is how loud they sing.",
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
param :play, (0.0..1.0).at(0.0), description: "Who picks the overtones: 0 they dance by themselves, 1 your keys do: the lowest one held is the drone, each one above it sings the drone's overtone nearest its note"

notes = Notes.new(midi)
voice = synth(notes, voices: 1, priority: :low) { |v|
  v.number
}
synth(notes, voices: 5) { |v|
  sig = v.number
  sig2 = ((sig - voice - 0.5) * 1000).aclip(0, 1) * play
  sig3 = v.freq
  sig4 = (voice.freq - sig3) * sig2 + sig3
  fx = ((sig - voice) / 12.0).aclip(0, 5)
  sig5 = (fx + 0.0001).floor
  sig6 = fx - sig5
  fx2 = ((sig6 - 0.08496250072115608) * 10000).aclip(0, 1)
  fx3 = ((sig6 - 0.24592654816483717) * 10000).aclip(0, 1)
  fx4 = ((sig6 - 0.39067985676232975) * 10000).aclip(0, 1)
  fx5 = ((sig6 - 0.5221970596792267) * 10000).aclip(0, 1)
  fx6 = ((sig6 - 0.6427011094311241) * 10000).aclip(0, 1)
  fx7 = ((sig6 - 0.7538973200993482) * 10000).aclip(0, 1)
  fx8 = ((sig6 - 0.8571227588330614) * 10000).aclip(0, 1)
  fx9 = ((sig6 - 0.9534452978042594) * 10000).aclip(0, 1)
  sig7 = drift(0.07, range: -0.2..0.2, smooth: :smoothstep, from: 0.0)
  sig8 = drift(0.05, range: -0.2..0.2, smooth: :smoothstep, from: 0.0)
  sig9 = (sig4 + sig7).tone.saw + (sig4 + 0.43 + sig8).tone.saw
  fx10 = (tension * v.lfo(arc ** (-1), shape: :triangle, skew: 0.67, phase: 0.665, unipolar: true) + (v.mod + v.aftertouch).aclip(0, 1) * 0.8).aclip(0, 1)
  sig10 = fx10 * 0.6923076923076923 + 0.3076923076923077
  sig11 = drift(pace / dancers, range: 0..1, smooth: :step, jitter: 0.6)
  fx11 = (sig11 ** (1 - fx10 * 0.5) * sig10 * 13 - 0.5).aclip(0, 12).aquantize(1)
  sig12 = (fx11 - 0).aclip(0, 1) * 2 + (fx11 - 1).aclip(0, 1) * 2 + (fx11 - 2).aclip(0, 1) * -3 + (fx11 - 3).aclip(0, 1) * 5 + (fx11 - 4).aclip(0, 1) * 2 + (fx11 - 5).aclip(0, 1) * -3 + (fx11 - 6).aclip(0, 1) * -2 + (fx11 - 7).aclip(0, 1) * 8 + (fx11 - 8).aclip(0, 1) * -1 + (fx11 - 9).aclip(0, 1) * -3 + (fx11 - 10).aclip(0, 1) * 2 + (fx11 - 11).aclip(0, 1) * 4 + 4
  fx12 = ((2 ** (fx2 * 0.16992500144231215 + fx3 * 0.15200309344505003 + fx4 * 0.13750352374993513 + fx5 * 0.12553088208385876 + fx6 * 0.1154772174199361 + fx7 * 0.10691520391651199 + fx8 * 0.09953567355091453 + fx9 * 0.0931094043914813 + 0.0 + sig5 + (fx2 * 3 + fx3 * -1 + fx4 * 1 + fx5 * -2 + fx6 * 2 + fx7 * -1 + fx8 * 1 + fx9 * -3 + 0 - sig5).aclip(0, 5)) - sig12) * sig2 + sig12).smooth(0.09, keep_up: false)
  sig13 = sig9.filter(:bandpass, cutoff: (sig4 * fx12).aclip(30, 12000), quality: 45) * fx12 ** 0.6 * ((dancers - 0).aclip(0, 1) * (1 - play) + sig2 * dancers ** 0.4)
  sig14 = drift(pace / dancers, range: 0..1, smooth: :step, jitter: 0.6)
  fx13 = (sig14 ** (1 - fx10 * 0.5) * sig10 * 13 - 0.5).aclip(0, 12).aquantize(1)
  fx14 = ((fx13 - 0).aclip(0, 1) * 2 + (fx13 - 1).aclip(0, 1) * 2 + (fx13 - 2).aclip(0, 1) * -3 + (fx13 - 3).aclip(0, 1) * 5 + (fx13 - 4).aclip(0, 1) * 2 + (fx13 - 5).aclip(0, 1) * -3 + (fx13 - 6).aclip(0, 1) * -2 + (fx13 - 7).aclip(0, 1) * 8 + (fx13 - 8).aclip(0, 1) * -1 + (fx13 - 9).aclip(0, 1) * -3 + (fx13 - 10).aclip(0, 1) * 2 + (fx13 - 11).aclip(0, 1) * 4 + 4).smooth(0.09, keep_up: false)
  sig15 = sig9.filter(:bandpass, cutoff: (sig4 * fx14).aclip(30, 12000), quality: 45) * fx14 ** 0.6 * ((dancers - 1).aclip(0, 1) * (1 - play))
  sig16 = drift(pace / dancers, range: 0..1, smooth: :step, jitter: 0.6)
  fx15 = (sig16 ** (1 - fx10 * 0.5) * sig10 * 13 - 0.5).aclip(0, 12).aquantize(1)
  fx16 = ((fx15 - 0).aclip(0, 1) * 2 + (fx15 - 1).aclip(0, 1) * 2 + (fx15 - 2).aclip(0, 1) * -3 + (fx15 - 3).aclip(0, 1) * 5 + (fx15 - 4).aclip(0, 1) * 2 + (fx15 - 5).aclip(0, 1) * -3 + (fx15 - 6).aclip(0, 1) * -2 + (fx15 - 7).aclip(0, 1) * 8 + (fx15 - 8).aclip(0, 1) * -1 + (fx15 - 9).aclip(0, 1) * -3 + (fx15 - 10).aclip(0, 1) * 2 + (fx15 - 11).aclip(0, 1) * 4 + 4).smooth(0.09, keep_up: false)
  sig17 = sig9.filter(:bandpass, cutoff: (sig4 * fx16).aclip(30, 12000), quality: 45) * fx16 ** 0.6 * ((dancers - 2).aclip(0, 1) * (1 - play))
  sig18 = drift(pace / dancers, range: 0..1, smooth: :step, jitter: 0.6)
  fx17 = (sig18 ** (1 - fx10 * 0.5) * sig10 * 13 - 0.5).aclip(0, 12).aquantize(1)
  fx18 = ((fx17 - 0).aclip(0, 1) * 2 + (fx17 - 1).aclip(0, 1) * 2 + (fx17 - 2).aclip(0, 1) * -3 + (fx17 - 3).aclip(0, 1) * 5 + (fx17 - 4).aclip(0, 1) * 2 + (fx17 - 5).aclip(0, 1) * -3 + (fx17 - 6).aclip(0, 1) * -2 + (fx17 - 7).aclip(0, 1) * 8 + (fx17 - 8).aclip(0, 1) * -1 + (fx17 - 9).aclip(0, 1) * -3 + (fx17 - 10).aclip(0, 1) * 2 + (fx17 - 11).aclip(0, 1) * 4 + 4).smooth(0.09, keep_up: false)
  sig19 = sig9.filter(:bandpass, cutoff: (sig4 * fx18).aclip(30, 12000), quality: 45) * fx18 ** 0.6 * ((dancers - 3).aclip(0, 1) * (1 - play))
  sig20 = drift(pace / dancers, range: 0..1, smooth: :step, jitter: 0.6)
  fx19 = (sig20 ** (1 - fx10 * 0.5) * sig10 * 13 - 0.5).aclip(0, 12).aquantize(1)
  fx20 = ((fx19 - 0).aclip(0, 1) * 2 + (fx19 - 1).aclip(0, 1) * 2 + (fx19 - 2).aclip(0, 1) * -3 + (fx19 - 3).aclip(0, 1) * 5 + (fx19 - 4).aclip(0, 1) * 2 + (fx19 - 5).aclip(0, 1) * -3 + (fx19 - 6).aclip(0, 1) * -2 + (fx19 - 7).aclip(0, 1) * 8 + (fx19 - 8).aclip(0, 1) * -1 + (fx19 - 9).aclip(0, 1) * -3 + (fx19 - 10).aclip(0, 1) * 2 + (fx19 - 11).aclip(0, 1) * 4 + 4).smooth(0.09, keep_up: false)
  sig21 = sig9.filter(:bandpass, cutoff: (sig4 * fx20).aclip(30, 12000), quality: 45) * fx20 ** 0.6 * ((dancers - 4).aclip(0, 1) * (1 - play))
  sig22 = v.velocity
  sig23 = focus * 1.4 * (0.4 + 0.6 * sig22) * dancers ** (-0.4)
  sig24 = sig9.lp4((cutoff * 2 ** ((sig - 48) / 24.0)).aclip(40, 12000), resonance: 0.08) * 0.5 * (1 - sig2)
  stereo(sig24 + (sig13 + sig17 + sig21 * 0.7 + sig15 * 0.35 + sig19 * 0.35) * sig23, sig24 + (sig15 + sig19 + sig21 * 0.7 + sig13 * 0.35 + sig17 * 0.35 + sig13 * sig2 * 0.65) * sig23) * v.env(play * -1.65 + 1.8, 0, 1, release, gm: false, curve: :gentle).no_velocity * (0.5 + 0.5 * sig22) * 0.4253
}
