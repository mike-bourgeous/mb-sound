# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 53,
  name: "wobble_bass",
  kind: :synth,
  saved: "2026-12-24T04:14:42Z",
  mb_sound: "0.12.0.usegit (b073f17)",
  from: "bin/synths/drop_voices.rb",
  description: "A wobble bass: detuned saws and squares driven through a resonant four-pole that opens and closes in time, starting again with each note, over a clean mono sub; harder notes open further, the mod wheel shifts the wobble up through two, three, and four times its rate, and aftertouch opens the filter.",
  tags: [:bass, :dubstep, :wobble, :mono, :tempo],
  meta: { origin: "From bin/synths/drop_voices.rb (library-pack-1, 2026-12-21)." },
  options: { patch: :wobble_bass }
inputs midi: :notes
param :rate, (0.25..16.0).at(2.0), description: "Wobbles per beat (2: eighths, 3: triplets, 4: sixteenths, 16: a growl; the mod wheel multiplies it by 1 to 4)"
param :depth, (0.0..6.0).at(3.5), unit: "oct", description: "Octaves each wobble opens the filter"
param :cutoff, (40.0..2000.0).at(160.0), description: "Lowpass cutoff in Hz with the wobble closed"
param :reso, (0.0..0.95).at(0.35), description: "lp4 resonance 0..1"
param :drive, (0.5..12.0).at(2.5), description: "Gain into the filter and the softclipper after it"
param :width, (0.0..1.0).at(0.4), description: "Stereo width of the saws above 250 Hz (0: mono)"
param :sub, (0.0..1.0).at(0.5), description: "Level of the clean sine under it"

synth(midi, voices: 1, legato: :touching) { |v|
  f = v.hz.glide(0.04, legato: true)
  amp = v.amp_env(0.004, 0.3, 0.9, 0.06, gm: false).legato(:touching)
  speed = (v.mod * 3).round + 1
  wobble = v.lfo((0.25 / (rate * speed)).bars, shape: :sine, unipolar: true, sync: :key, phase: 0)
  l = f.transpose(0.07).saw.free(true) + f.transpose(0.05).square.free(true) * 0.5
  r = f.transpose(-0.07).saw.free(true) + f.transpose(-0.05).square.free(true) * 0.5
  cut = (wobble * (v.velocity * 0.5 + 0.6) + v.aftertouch * 0.4).around(cutoff, depth).aclip(20, 16000)
  body = ((l + r) * 0.35 * drive).lp4(cut, resonance: reso).named("filter").softclip(0.4, 0.9)
  mid = body.filter(:highpass, cutoff: 110, quality: 0.7) * amp * 1.3 + f.sine.free(true) * amp * sub
  fx = (((l - r) * 0.5).lp4(cut, resonance: reso) * width * amp).filter(:highpass, cutoff: 250, quality: 0.7)
  stereo(mid + fx, mid - fx)
}.at(-0.8.db)
