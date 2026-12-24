# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 37,
  name: "clang",
  kind: :synth,
  saved: "2026-12-22T07:03:05Z",
  mb_sound: "0.12.0.usegit (01d1e5a)",
  from: "bin/synths/club_voices.rb",
  description: "A metallic percussion voice: two FM tones at an odd interval, multiplied, with a noise tick; every key is another pitch, soft hits short and dull, hard ones longer and brighter, so a pattern plays itself.",
  tags: [:metallic, :percussion, :techno, :fm],
  meta: { origin: "From bin/synths/club_voices.rb, library-pack-1, 2026-12-22." },
  options: { patch: :clang }
inputs midi: :notes
param :metal, (1.0..3.0).at(1.42), description: "Second tone over the note: 1 a tom, 1.42 a bell, 2.7 a pipe"
param :bright, (0.0..10.0).at(3.0), description: "Clang at the strike (velocity scales it)"
param :decay, (0.05..4.0).at(0.5), curve: :exp, unit: "s", description: "Seconds a full hit rings (soft ones are shorter; the wheel lengthens them)"
param :noise, (0.0..1.5).at(0.4), description: "Noise tick at the strike"
param :tone, (60.0..3000.0).at(350.0), curve: :exp, unit: "Hz", description: "Highpass in Hz: thins it out"
param :width, (0.0..1.0).at(0.5), description: "Stereo width"

synth(midi, voices: 6) { |v|
  length = decay * (v.velocity * 0.8 + 0.2) * 2 ** ((v.cc(1) + v.aftertouch).aclip(0, 1) * 2.5)
  index = bright * v.env(0.0, length * 0.8, 0, 0.05, gm: false).sensitivity(0..1)
  sig = v.freq
  second = sig * metal
  low = v.hz.transpose(12).sine.pm(((second * 2).tone.sine * index).radians)
  high = (second * 3.86).tone.sine.pm(((sig * 5.52).tone.sine * index * 0.7).radians) * v.env(0.0, length * 0.6, 0, 0.05, gm: false).no_velocity
  ring = low * high * 0.8
  tick = noise().filter(:bandpass, cutoff: 6500, quality: 0.8) * v.env(0.0, 0.02, 0, 0.01, gm: false).no_velocity * noise
  amp = v.env(0.0005, length, 0, 0.05, gm: false).sensitivity(0..1)
  channels((low * 0.7 + ring + tick) * amp, (high * 0.5 + ring + low * 0.35 + tick) * amp)
}.softclip(0.4, 0.95).width(width).filter(:highpass, cutoff: tone, quality: 0.7).at(2.7.db)
