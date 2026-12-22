# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 37,
  name: "harpsichord",
  kind: :synth,
  saved: "2026-12-22T11:06:53Z",
  mb_sound: "0.12.0.usegit (1d88df6)",
  from: "bin/synths/studio_voices.rb",
  description: "Harpsichord: quills on two sets of strings a hair apart, partials fanned across the stereo field, an octave stop on a knob and the mod wheel, and the wooden drop of the jacks as keys lift; velocity shades it gently, as the plectrum hardly does",
  tags: [:keys, :plucked, :bright, :baroque],
  meta: { origin: "From bin/synths/studio_voices.rb, library-pack-1 (pack E), 2026-12-21." },
  options: { patch: :harpsichord }
inputs midi: :notes
param :bright, (0.0..1.0).at(0.88), description: "Quill: 0 soft leather, 1 hard and glittering"
param :octave, (0.0..1.0).at(0.3), description: "Level of the set of strings an octave up"
param :decay, (0.3..15.0).at(6.0), description: "Seconds the strings ring at C4"
param :release, (0.02..3.0).at(0.09), description: "Damper time in seconds"
param :jack, (0.0..1.0).at(0.4), description: "Level of the jacks' drop as keys lift"
param :width, (0.0..1.0).at(0.5), description: "Stereo spread of the partials"

(synth(Notes.new(midi), voices: 8, retrigger: :string) { |v|
  sig = v.velocity
  fx = v.trigger.filter(:lowpass, cutoff: 600 * 2 ** (bright * 3.66 + sig * 1.4), quality: 0.6)
  sig2 = decay * 2 ** (v.keytrack * -0.45)
  sig3 = v.freq
  sig4 = v.env(0, 0, 1, release, gm: false).no_velocity * (0.3 / (sig + 0.3) + 0.35)
  fx.resonate([[1.0, 0.42578, 1.0, 1], [2.00012, 0.71891, 0.732, 1], [3.00048, 0.86781, 0.61, 1], [4.0012, 0.85513, 0.5359, 1], [5.0024, 0.68875, 0.4847, 1], [6.0042, 0.40273, 0.4465, 1], [7.00672, 0.05169, 0.4166, 1], [8.01007, -0.29901, 0.3923, 1], [9.01439, -0.58517, 0.372, 1], [10.01978, -0.75545, 0.3548, 1], [11.02637, -0.78059, 0.3399, nil], [12.03427, -0.65856, 0.3269, nil], [13.04361, -0.4146, 0.3153, nil], [14.05449, -0.09626, 0.305, nil], [15.06705, 0.23571, 0.2956, nil], [16.08139, 0.51879, 0.2872, nil], [17.09764, 0.70038, 0.2794, nil], [18.1159, 0.74751, 0.2723, nil], [19.13631, 0.6528, 0.2658, nil], [20.15896, 0.43563, 0.2597, nil], [21.18399, 0.1382, 0.2541, nil], [22.21149, -0.18256, 0.2488, nil], [23.2416, -0.46586, 0.2439, nil], [24.27442, -0.65848, 0.2393, nil], [25.31006, -0.72478, 0.2349, nil], [26.34865, -0.65323, 0.2308, nil], [27.39028, -0.45845, 0.2269, nil], [28.43508, -0.17821, 0.2232, nil], [29.48316, 0.13381, 0.2197, nil], [30.53461, 0.41832, 0.2164, nil], [31.58957, 0.62161, 0.2132, nil], [32.64813, 0.70571, 0.2102, nil], [33.7104, 0.65543, 0.2073, nil], [34.7765, 0.48112, 0.2046, nil], [35.84653, 0.21656, 0.2019, nil], [36.92059, -0.08759, 0.1994, nil]], sig3, decay: sig2, beat: 0.45, spread: width, normalize: false) * sig4 + (fx.resonate([[1.0, 0.50904, 1.0, nil], [2.00015, 0.76287, 0.732, nil], [3.0006, 0.80235, 0.61, nil], [4.0015, 0.63988, 0.5359, nil], [5.003, 0.32904, 0.4847, nil], [6.00525, -0.04388, 0.4465, nil], [7.00839, -0.38087, 0.4166, nil], [8.01259, -0.59696, 0.3923, nil], [9.01798, -0.64153, 0.372, nil], [10.02472, -0.51046, 0.3548, nil], [11.03295, -0.24585, 0.3399, nil], [12.04282, 0.07625, 0.3269, nil], [13.05448, 0.36695, 0.3153, nil], [14.06808, 0.54847, 0.305, nil], [15.08376, 0.57465, 0.2956, nil], [16.10167, 0.44254, 0.2872, nil], [17.12196, 0.19221, 0.2794, nil], [18.14476, -0.10512, 0.2723, nil]], sig3 * 1.9985, decay: sig2 * 0.7, normalize: false) * ((octave + v.mod).aclip(0, 1) * 1.3) * sig4 + (v.gate * -1).derivative(per: :sample).aclip(0, 1).resonate([[1, 0.8, 1], [2.7, 0.5, 0.6], [6.1, 0.2, 0.4]], 175, decay: 0.09, normalize: false) * jack)
}.filter(:highpass, cutoff: 70, quality: 0.7).peq(420.hz => [2.db, 1.2], 3000.hz => [3.db, 0.8]) * 0.16).at(-2.8.db)
