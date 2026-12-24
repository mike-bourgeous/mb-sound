# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 44,
  name: "overtone_dance",
  kind: :synth,
  saved: "2026-12-24T11:03:22Z",
  mb_sound: "0.12.0.usegit (9013b63)",
  from: "bin/synths/ambient_voices.rb",
  description: "A drone whose overtones dance: up to five of them whistle over the same two old oscillators, each stepping in its own time, resting on octaves, fifths, and thirds, then straying to sevenths, ninths, and notes between the keys and coming home.  The tension knob is how far they stray at the top of each arc, and the mod wheel and aftertouch push them there; velocity is how loud they sing.  Or play them: hold a low key and the ones above it sing its overtones.",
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
param :play, (0.0..1.0).at(0.0), description: "A switch: 0 the overtones dance by themselves, 1 your keys pick them: the lowest one held is the drone, each one struck above it sings the drone's overtone nearest its note"

notes = Notes.new(midi)
voice = synth(notes, voices: 1, priority: :low) { |v|
  v.number
}
synth(notes, voices: 6, protect: :lowest) { |v|
  fx = play.aquantize(1)
  sig = v.number
  sig2 = v.trigger
  sig3 = sig.sample_hold(sig2)
  sig4 = voice.sample_hold(sig2)
  fx2 = (((sig3 - sig4 - 0.5) * 1000).aclip(0, 1) * fx.sample_hold(sig2)).smooth(0.015)
  sig5 = v.freq
  sig6 = ((sig4 + sig - sig3).freq - sig5) * fx2 + sig5
  fx3 = ((sig3 - sig4) / 12.0).aclip(0, 5)
  sig7 = (fx3 + 0.0001).floor
  sig8 = fx3 - sig7
  fx4 = ((sig8 - 0.08496250072115608) * 10000).aclip(0, 1)
  fx5 = ((sig8 - 0.24592654816483717) * 10000).aclip(0, 1)
  fx6 = ((sig8 - 0.39067985676232975) * 10000).aclip(0, 1)
  fx7 = ((sig8 - 0.5221970596792267) * 10000).aclip(0, 1)
  fx8 = ((sig8 - 0.6427011094311241) * 10000).aclip(0, 1)
  fx9 = ((sig8 - 0.7538973200993482) * 10000).aclip(0, 1)
  fx10 = ((sig8 - 0.8571227588330614) * 10000).aclip(0, 1)
  fx11 = ((sig8 - 0.9534452978042594) * 10000).aclip(0, 1)
  sig9 = drift(0.07, range: -0.2..0.2, smooth: :smoothstep, from: 0.0)
  sig10 = drift(0.05, range: -0.2..0.2, smooth: :smoothstep, from: 0.0)
  sig11 = (sig6 + sig9).tone.saw + (sig6 + 0.43 + sig10).tone.saw
  fx12 = (tension * v.lfo(arc ** (-1), shape: :triangle, skew: 0.67, phase: 0.665, unipolar: true) + (v.mod + v.aftertouch).aclip(0, 1) * 0.8).aclip(0, 1)
  sig12 = fx12 * 0.6923076923076923 + 0.3076923076923077
  sig13 = drift(pace / dancers, range: 0..1, smooth: :step, jitter: 0.6)
  fx13 = (sig13.aabs ** (1 - fx12 * 0.5) * sig12 * 13 - 0.5).aclip(0, 12).aquantize(1)
  sig14 = (fx13 - 0).aclip(0, 1) * 2 + (fx13 - 1).aclip(0, 1) * 2 + (fx13 - 2).aclip(0, 1) * -3 + (fx13 - 3).aclip(0, 1) * 5 + (fx13 - 4).aclip(0, 1) * 2 + (fx13 - 5).aclip(0, 1) * -3 + (fx13 - 6).aclip(0, 1) * -2 + (fx13 - 7).aclip(0, 1) * 8 + (fx13 - 8).aclip(0, 1) * -1 + (fx13 - 9).aclip(0, 1) * -3 + (fx13 - 10).aclip(0, 1) * 2 + (fx13 - 11).aclip(0, 1) * 4 + 4
  fx14 = ((2 ** (fx4 * 0.16992500144231215 + fx5 * 0.15200309344505003 + fx6 * 0.13750352374993513 + fx7 * 0.12553088208385876 + fx8 * 0.1154772174199361 + fx9 * 0.10691520391651199 + fx10 * 0.09953567355091453 + fx11 * 0.0931094043914813 + 0.0 + sig7 + (fx4 * 3 + fx5 * -1 + fx6 * 1 + fx7 * -2 + fx8 * 2 + fx9 * -1 + fx10 * 1 + fx11 * -3 + 0 - sig7).aclip(0, 5)) - sig14) * fx2 + sig14).smooth(0.09, keep_up: false)
  sig15 = sig11.filter(:bandpass, cutoff: (sig6 * fx14).aclip(30, 12000), quality: 45) * fx14 ** 0.6 * ((dancers - 0).aclip(0, 1) * (1 - fx.smooth(0.05)) + fx2 * dancers ** 0.4)
  sig16 = drift(pace / dancers, range: 0..1, smooth: :step, jitter: 0.6)
  fx15 = (sig16.aabs ** (1 - fx12 * 0.5) * sig12 * 13 - 0.5).aclip(0, 12).aquantize(1)
  fx16 = ((fx15 - 0).aclip(0, 1) * 2 + (fx15 - 1).aclip(0, 1) * 2 + (fx15 - 2).aclip(0, 1) * -3 + (fx15 - 3).aclip(0, 1) * 5 + (fx15 - 4).aclip(0, 1) * 2 + (fx15 - 5).aclip(0, 1) * -3 + (fx15 - 6).aclip(0, 1) * -2 + (fx15 - 7).aclip(0, 1) * 8 + (fx15 - 8).aclip(0, 1) * -1 + (fx15 - 9).aclip(0, 1) * -3 + (fx15 - 10).aclip(0, 1) * 2 + (fx15 - 11).aclip(0, 1) * 4 + 4).smooth(0.09, keep_up: false)
  sig17 = sig11.filter(:bandpass, cutoff: (sig6 * fx16).aclip(30, 12000), quality: 45) * fx16 ** 0.6 * ((dancers - 1).aclip(0, 1) * (1 - fx.smooth(0.05)))
  sig18 = drift(pace / dancers, range: 0..1, smooth: :step, jitter: 0.6)
  fx17 = (sig18.aabs ** (1 - fx12 * 0.5) * sig12 * 13 - 0.5).aclip(0, 12).aquantize(1)
  fx18 = ((fx17 - 0).aclip(0, 1) * 2 + (fx17 - 1).aclip(0, 1) * 2 + (fx17 - 2).aclip(0, 1) * -3 + (fx17 - 3).aclip(0, 1) * 5 + (fx17 - 4).aclip(0, 1) * 2 + (fx17 - 5).aclip(0, 1) * -3 + (fx17 - 6).aclip(0, 1) * -2 + (fx17 - 7).aclip(0, 1) * 8 + (fx17 - 8).aclip(0, 1) * -1 + (fx17 - 9).aclip(0, 1) * -3 + (fx17 - 10).aclip(0, 1) * 2 + (fx17 - 11).aclip(0, 1) * 4 + 4).smooth(0.09, keep_up: false)
  sig19 = sig11.filter(:bandpass, cutoff: (sig6 * fx18).aclip(30, 12000), quality: 45) * fx18 ** 0.6 * ((dancers - 2).aclip(0, 1) * (1 - fx.smooth(0.05)))
  sig20 = drift(pace / dancers, range: 0..1, smooth: :step, jitter: 0.6)
  fx19 = (sig20.aabs ** (1 - fx12 * 0.5) * sig12 * 13 - 0.5).aclip(0, 12).aquantize(1)
  fx20 = ((fx19 - 0).aclip(0, 1) * 2 + (fx19 - 1).aclip(0, 1) * 2 + (fx19 - 2).aclip(0, 1) * -3 + (fx19 - 3).aclip(0, 1) * 5 + (fx19 - 4).aclip(0, 1) * 2 + (fx19 - 5).aclip(0, 1) * -3 + (fx19 - 6).aclip(0, 1) * -2 + (fx19 - 7).aclip(0, 1) * 8 + (fx19 - 8).aclip(0, 1) * -1 + (fx19 - 9).aclip(0, 1) * -3 + (fx19 - 10).aclip(0, 1) * 2 + (fx19 - 11).aclip(0, 1) * 4 + 4).smooth(0.09, keep_up: false)
  sig21 = sig11.filter(:bandpass, cutoff: (sig6 * fx20).aclip(30, 12000), quality: 45) * fx20 ** 0.6 * ((dancers - 3).aclip(0, 1) * (1 - fx.smooth(0.05)))
  sig22 = drift(pace / dancers, range: 0..1, smooth: :step, jitter: 0.6)
  fx21 = (sig22.aabs ** (1 - fx12 * 0.5) * sig12 * 13 - 0.5).aclip(0, 12).aquantize(1)
  fx22 = ((fx21 - 0).aclip(0, 1) * 2 + (fx21 - 1).aclip(0, 1) * 2 + (fx21 - 2).aclip(0, 1) * -3 + (fx21 - 3).aclip(0, 1) * 5 + (fx21 - 4).aclip(0, 1) * 2 + (fx21 - 5).aclip(0, 1) * -3 + (fx21 - 6).aclip(0, 1) * -2 + (fx21 - 7).aclip(0, 1) * 8 + (fx21 - 8).aclip(0, 1) * -1 + (fx21 - 9).aclip(0, 1) * -3 + (fx21 - 10).aclip(0, 1) * 2 + (fx21 - 11).aclip(0, 1) * 4 + 4).smooth(0.09, keep_up: false)
  sig23 = sig11.filter(:bandpass, cutoff: (sig6 * fx22).aclip(30, 12000), quality: 45) * fx22 ** 0.6 * ((dancers - 4).aclip(0, 1) * (1 - fx.smooth(0.05)))
  sig24 = v.velocity
  sig25 = focus * 1.4 * (0.4 + 0.6 * sig24) * dancers ** (-0.4)
  sig26 = sig11.lp4((cutoff * 2 ** ((sig - 48) / 24.0)).aclip(40, 12000), resonance: 0.08) * 0.5 * (1 - fx2)
  stereo(sig26 + (sig15 + sig19 + sig23 * 0.7 + sig17 * 0.35 + sig21 * 0.35) * sig25, sig26 + (sig17 + sig21 + sig23 * 0.7 + sig15 * 0.35 + sig19 * 0.35 + sig15 * fx2 * 0.65) * sig25) * v.env(fx * -1.65 + 1.8, 0, 1, release, gm: false, curve: :gentle).no_velocity * (0.5 + 0.5 * sig24) * 0.4253
}
