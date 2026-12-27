# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 53,
  name: "electric_grand",
  kind: :synth,
  saved: "2026-12-24T04:14:42Z",
  mb_sound: "0.12.0.usegit (b073f17)",
  from: "bin/synths/studio_voices.rb",
  description: "Electric grand: hammered strings with a pickup on each and no soundboard, a hard bright front over a long two-stage ring, clean until it is struck hard, with a stereo tremolo on a knob and the mod wheel",
  tags: [:keys, :piano, :electric, :bright],
  meta: { origin: "From bin/synths/studio_voices.rb, library-pack-1 (pack E), 2026-12-21." },
  options: { patch: :electric_grand }
inputs midi: :notes
param :tone, (200.0..8000.0).at(1500.0), description: "Hammer hardness: the strike's lowpass in Hz at C4 and medium velocity (harder notes open it)"
param :bark, (0.0..1.0).at(0.5), description: "Growl on hard notes (velocity over 0.7): octaves of the lowest partials, growing with the string's swing"
param :decay, (0.3..20.0).at(9.0), description: "Seconds the strings ring at C4 (longer below, shorter above)"
param :release, (0.02..4.0).at(0.18), description: "Damper time in seconds"
param :tremolo, (0.0..1.0).at(0.0), description: "Stereo tremolo depth"

notes = Notes.new(midi)
((synth(notes, voices: 10, retrigger: :string) { |v|
  sig = v.keytrack
  sig2 = v.velocity
  fx = v.trigger.filter(:lowpass, cutoff: (tone * 2 ** (sig * 0.5 + sig2 * 3.2 - 1.6)).aclip(100, 18000), quality: 0.6)
  sig3 = v.freq
  sig4 = (fx.resonate([[1.0, 0.42578, 1.0, nil], [1.0004, 0.12773, 3.0, nil], [2.0015, 0.58394, 0.6156, nil], [2.0023, 0.17518, 1.8467, nil], [3.00599, 0.62415, 0.4635, nil], [3.00719, 0.18724, 1.3904, nil], [4.01496, 0.56418, 0.3789, nil], [4.01657, 0.16925, 1.1368, nil], [5.0299, 0.42498, 0.3241, nil], [5.03191, 0.12749, 0.9724, nil], [6.05225, 0.23527, 0.2853, nil], [6.05467, 0.07058, 0.8559, nil], [7.08346, 0.02883, 0.2561, nil], [7.08629, 0.00865, 0.7683, nil], [8.12496, -0.16024, 0.2333, nil], [8.12821, -0.04807, 0.6998, nil], [9.17815, -0.3027, 0.2148, nil], [9.18182, -0.09081, 0.6444, nil], [10.24439, -0.37862, 0.1995, nil], [10.24849, -0.11359, 0.5986, nil], [11.32503, -0.38019, 0.1866, nil], [11.32956, -0.11406, 0.5599, nil], [12.42139, -0.31249, 0.1756, nil], [12.42636, -0.09375, 0.5269, nil], [13.53473, -0.19206, 0.1661, nil], [13.54014, -0.05762, 0.4982, nil], [14.6663, -0.04361, 0.1577, nil], [14.67217, -0.01308, 0.473, nil], [15.81731, 0.1046, 0.1502, nil], [15.82364, 0.03138, 0.4507, nil], [16.98893, 0.22582, 0.1436, nil], [16.99572, 0.06774, 0.4308, nil], [18.18228, 0.29936, 0.1376, nil], [18.18955, 0.08981, 0.4129, nil], [19.39845, 0.31407, 0.1322, nil], [19.40621, 0.09422, 0.3967, nil], [20.6385, 0.26987, 0.1273, nil], [20.64675, 0.08096, 0.3819, nil], [21.90343, 0.17734, 0.1228, nil], [21.91219, 0.0532, 0.3685, nil]], sig3, decay: decay * 2 ** (sig * -0.45), normalize: false) + fx.resonate([[1, 0.22, 1], [2.31, 0.13, 0.6], [4.7, 0.07, 0.4]], 118, decay: 0.14, normalize: false)) * v.env(0.003, 0, 1, release, gm: false).no_velocity
  fx2 = sig4.filter(:lowpass, cutoff: sig3 * 2, quality: 0.7)
  sig4 + fx2 * fx2 * ((bark + (bark - 0.5).aclip(0, 1) ** 2 * 4) * ((sig2 - 0.7) * 3.4).aclip(0, 1) * 2.5)
} * 0.3).filter(:highpass, cutoff: 45, quality: 0.7).peq(260.hz => [-3.db, 0.9], 1300.hz => [3.5.db, 0.8], 3600.hz => [2.db, 1.0]).softclip(3.0, 3.8).stereo.balance(5.1.hz.lfo * ((tremolo + notes.cc(1)).aclip(0, 1) * 0.8)) * 0.5).at(0.4.db)
