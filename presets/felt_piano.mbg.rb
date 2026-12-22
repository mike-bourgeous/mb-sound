# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 37,
  name: "felt_piano",
  kind: :synth,
  saved: "2026-12-22T07:21:52Z",
  mb_sound: "0.12.0.usegit (41bd139)",
  from: "bin/synths/ambient_voices.rb",
  description: "An old upright played softly through felt, close up, on worn tape: every string a pair that beats a little, the action knocking under the notes.  Harder notes open the felt; the mod wheel lifts the dampers so notes ring on.",
  tags: [:keys, :piano, :felt, :tape, :soft, :warm],
  meta: { origin: "From bin/synths/ambient_voices.rb, library-pack-1, 2026-12-21." },
  options: { patch: :felt_piano }
inputs midi: :notes
param :felt, (0.0..1.0).at(0.55), description: "Thickness of the felt: 0 bare hammers, 1 a blanket"
param :decay, (0.5..30.0).at(14.0), description: "Seconds a held C4 rings (low notes longer, high ones shorter)"
param :beat, (0.0..3.0).at(0.3), description: "How far each pair of strings is out of tune, in beats per second"
param :action, (0.0..1.0).at(0.4), description: "The knock of the keys and hammers"
param :wear, (0.0..1.0).at(0.4), description: "Tape wear: wow, hiss, and a darker top"

voice = synth(midi, voices: 8) { |v|
  sig = v.freq
  sig2 = 0.22 + (v.mod + v.aftertouch).aclip(0, 1) * 6
  fx = v.trigger.ringdown.filter(:lowpass, cutoff: ((sig * 1.5 + 300) * 2 ** ((1 - felt) * 2.5 + v.velocity * 2 - 0.8)).aclip(80, 16000), quality: 0.6)
  sig3 = v.number
  sig4 = v.gate
  sig5 = fx.resonate([[1.0002, 0.3867, 1.0], [2.0016, 0.4705, 0.82], [3.0054, 0.4819, 0.694], [4.01278, 0.4393, 0.602], [5.02494, 0.3557, 0.532], [6.04305, 0.2453, 0.476], [7.06827, 0.1231, 0.431], [8.10175, 0.004, 0.394], [9.14464, 0.1064, 0.362], [10.19804, 0.1816, 0.336], [11.26305, 0.2232, 0.313], [12.34076, 0.2292, 0.292], [13.43222, 0.2023, 0.275], [14.53845, 0.1491, 0.259]], sig, decay: decay * 0.7 ** ((sig3 - 60) / 12.0) * sig4 + sig2 * (1 - sig4), beat: 0, normalize: false)
  sig6 = fx.resonate([[1.0002, 0.3867, 1.0], [2.0016, 0.4705, 0.82], [3.0054, 0.4819, 0.694], [4.01278, 0.4393, 0.602], [5.02494, 0.3557, 0.532], [6.04305, 0.2453, 0.476], [7.06827, 0.1231, 0.431], [8.10175, 0.004, 0.394], [9.14464, 0.1064, 0.362], [10.19804, 0.1816, 0.336], [11.26305, 0.2232, 0.313], [12.34076, 0.2292, 0.292], [13.43222, 0.2023, 0.275], [14.53845, 0.1491, 0.259]], sig + beat, decay: decay * 0.7 ** ((sig3 - 60) / 12.0) * sig4 + sig2 * (1 - sig4), beat: 0, normalize: false) * 0.45
  (stereo(sig5 + sig6 * 0.5, sig5 * 0.8 + sig6) * 3 + (noise(:brown).filter(:bandpass, cutoff: 190, quality: 0.8) * v.env(0.002, 0.07, 0, 0.05, gm: false) * action * 150).pan(0)) * v.env(0, 0, 1, sig2 * 1.2, gm: false, curve: [12, 60, -30]).no_velocity * 0.084
}
sig = voice.stereo
sig2 = drift(1.3, range: -0.0007..0.0007, smooth: :smoothstep, from: 0.0)
fx = wear.aease(->(t) { (2**((5 * t + 25 * t * t) / 6.0) - 1) / 31.0 }, out: 0.00048828125..0.015625)
sig3 = sig.sounding(hold: 1, fade: 0.3)
osc = noise.at(fx * 0.5)
osc2 = noise.at(fx * 0.5)
osc3 = noise.at(fx * 0.5)
osc4 = noise.at(fx * 0.5)
(sig.delay(0.37.hz.lfo.sine.at(0.006..0.009) + sig2) + channels((osc + osc2) * sig3, (osc3 + osc4) * sig3)).ring(:first).quantize(fx).filter(:lowpass, cutoff: 9000 - wear * 7800, quality: 0.6)
