# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 54,
  name: "tongue_drum",
  kind: :synth,
  saved: "2026-12-22T07:21:53Z",
  mb_sound: "0.12.0.usegit (41bd139)",
  from: "bin/synths/ambient_voices.rb",
  description: "A drum of tuned tongues played with soft mallets: from round steel that hums on (its octave and twelfth in tune, each a slow shimmer) to a short, dry wooden one.  Harder strokes are brighter; the mod wheel and aftertouch set the hum pulsing.",
  tags: [:keys, :mallet, :pluck, :metal, :wood, :soft],
  meta: { origin: "From bin/synths/ambient_voices.rb, library-pack-1, 2026-12-21." },
  options: { patch: :tongue_drum }
inputs midi: :notes
param :mallet, (0.0..1.0).at(0.35), description: "Hardness of the mallet: 0 wool, 1 a stick"
param :wood, (0.0..1.0).at(0.15), description: "From steel (0) to a hollow wooden tongue (1)"
param :decay, (0.2..20.0).at(5.0), description: "Seconds a C4 steel tongue rings (low ones longer)"
param :beat, (0.0..5.0).at(0.5), description: "Shimmer: beats per second in each tongue"

synth(midi, voices: 8) { |v|
  sig = v.freq
  fx = v.trigger.ringdown.filter(:lowpass, cutoff: ((sig + 150) * 2 ** (mallet * 3 + v.velocity * 2.5 - 1)).aclip(80, 16000), quality: 0.6)
  sig2 = v.number
  sig3 = fx.resonate([[1.0, 1.0, 1.0], [2.0, 0.5, 0.6], [3.0, 0.4, 0.42], [5.42, 0.3, 0.2], [8.2, 0.25, 0.12]], sig, decay: decay * 0.6 ** ((sig2 - 60) / 12.0), beat: 0, normalize: false) * 0.6
  sig4 = fx.resonate([[1.0, 1.0, 1.0], [2.0, 0.5, 0.6], [3.0, 0.4, 0.42], [5.42, 0.3, 0.2], [8.2, 0.25, 0.12]], sig + beat, decay: decay * 0.6 ** ((sig2 - 60) / 12.0), beat: 0, normalize: false) * 0.6 * 0.45
  (stereo(sig3 + sig4 * 0.5, sig3 * 0.8 + sig4) * (1 - wood) * (1 - (v.mod + v.aftertouch).aclip(0, 1) * 4.4.hz.lfo.sine.at(0..0.75)) + (fx.resonate([[1.0, 1.0, 1.0], [2.71, 0.3, 0.5], [6.27, 0.14, 0.25]], sig, decay: 0.55 * 0.7 ** ((sig2 - 60) / 12.0), normalize: false) * wood * 1.4 + fx.ping(105, decay: 0.12) * 0.35).pan(0)) * v.env(0, 0, 1, decay, gm: false, curve: [12, 60, -30]).no_velocity * 4 * 0.089
}
