# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 37,
  name: "harpsichord",
  kind: :synth,
  saved: "2026-12-22T21:32:11Z",
  mb_sound: "0.12.0.usegit (2928c27)",
  from: "bin/synths/studio_voices.rb",
  description: "Harpsichord: quills on two sets of strings a hair apart, partials fanned across the stereo field, an octave stop on a knob and the mod wheel, the wooden drop of the jacks as keys lift, and a soundboard under them; every key has a quill of its own and no two plucks are quite alike",
  tags: [:keys, :plucked, :bright, :baroque],
  meta: { origin: "From bin/synths/studio_voices.rb, library-pack-1 (pack E), 2026-12-21." },
  options: { patch: :harpsichord }
inputs midi: :notes
param :bright, (0.0..1.0).at(0.88), description: "Quill: 0 soft leather, 1 hard and glittering"
param :octave, (0.0..1.0).at(0.3), description: "Level of the set of strings an octave up"
param :decay, (0.3..15.0).at(6.0), description: "Seconds the strings ring at C4"
param :release, (0.02..3.0).at(0.09), description: "Damper time in seconds"
param :jack, (0.0..1.0).at(0.4), description: "Level of the jacks' drop as keys lift"
param :vary, (0.0..1.0).at(0.7), description: "How much the quills differ: from key to key, and a little from pluck to pluck (0: all alike)"
param :board, (0.0..1.0).at(0.5), description: "Soundboard: how much of the strings goes through the wooden body"
param :width, (0.0..1.0).at(0.5), description: "Stereo spread of the partials"

voice = synth(Notes.new(midi), voices: 8, retrigger: :string) { |v|
  sig = v.number
  sig2 = sig * 0.618034
  sig3 = v.trigger
  sig4 = noise.sample_hold(sig3)
  sig5 = sig * 0.754878
  sig6 = v.velocity
  sig7 = sig * 0.56984
  sig8 = sig3.filter(:lowpass, cutoff: 600 * 2 ** (bright * 3.66 + sig6 * 1.4 + (((sig2 - sig2.floor) * 2 - 1) * 0.7 + sig4 * 0.6) * vary - 0.35), quality: 0.6).filter(:peak, cutoff: 1900 * 2 ** (((sig7 - sig7.floor) * 2 - 1) * vary), quality: 1.1, gain: 2 ** ((((sig5 - sig5.floor) * 2 - 1) * 0.7 + sig4 * -0.6) * vary * 1.6)) * (0.3 / (sig6 + 0.3) + 0.35)
  sig9 = decay * 2 ** (v.keytrack * -0.45)
  sig10 = v.freq
  env = v.env(0.004, 0, 1, release, gm: false).no_velocity
  sig8.resonate([[1.0, 0.42578, 1.0, 1], [2.00012, 0.71891, 0.732, 1], [3.00048, 0.86781, 0.61, 1], [4.0012, 0.85513, 0.5359, 1], [5.0024, 0.68875, 0.4847, 1], [6.0042, 0.40273, 0.4465, 1], [7.00672, 0.05169, 0.4166, 1], [8.01007, -0.29901, 0.3923, 1], [9.01439, -0.58517, 0.372, 1], [10.01978, -0.75545, 0.3548, 1], [11.02637, -0.78059, 0.3399, nil], [12.03427, -0.65856, 0.3269, nil], [13.04361, -0.4146, 0.3153, nil], [14.05449, -0.09626, 0.305, nil], [15.06705, 0.23571, 0.2956, nil], [16.08139, 0.51879, 0.2872, nil], [17.09764, 0.70038, 0.2794, nil], [18.1159, 0.74751, 0.2723, nil], [19.13631, 0.6528, 0.2658, nil], [20.15896, 0.43563, 0.2597, nil], [21.18399, 0.1382, 0.2541, nil], [22.21149, -0.18256, 0.2488, nil], [23.2416, -0.46586, 0.2439, nil], [24.27442, -0.65848, 0.2393, nil], [25.31006, -0.72478, 0.2349, nil], [26.34865, -0.65323, 0.2308, nil], [27.39028, -0.45845, 0.2269, nil], [28.43508, -0.17821, 0.2232, nil], [29.48316, 0.13381, 0.2197, nil], [30.53461, 0.41832, 0.2164, nil], [31.58957, 0.62161, 0.2132, nil], [32.64813, 0.70571, 0.2102, nil], [33.7104, 0.65543, 0.2073, nil], [34.7765, 0.48112, 0.2046, nil], [35.84653, 0.21656, 0.2019, nil], [36.92059, -0.08759, 0.1994, nil]], sig10, decay: sig9, beat: 0.45, spread: width, normalize: false) * env + (sig8.resonate([[1.0, 0.50904, 1.0, nil], [2.00015, 0.76287, 0.732, nil], [3.0006, 0.80235, 0.61, nil], [4.0015, 0.63988, 0.5359, nil], [5.003, 0.32904, 0.4847, nil], [6.00525, -0.04388, 0.4465, nil], [7.00839, -0.38087, 0.4166, nil], [8.01259, -0.59696, 0.3923, nil], [9.01798, -0.64153, 0.372, nil], [10.02472, -0.51046, 0.3548, nil], [11.03295, -0.24585, 0.3399, nil], [12.04282, 0.07625, 0.3269, nil], [13.05448, 0.36695, 0.3153, nil], [14.06808, 0.54847, 0.305, nil], [15.08376, 0.57465, 0.2956, nil], [16.10167, 0.44254, 0.2872, nil], [17.12196, 0.19221, 0.2794, nil], [18.14476, -0.10512, 0.2723, nil]], sig10 * 1.9985, decay: sig9 * 0.7, normalize: false) * ((octave + v.mod).aclip(0, 1) * 1.3) * env + (v.gate * -1).derivative(per: :sample).aclip(0, 1).resonate([[1, 0.8, 1], [2.7, 0.5, 0.6], [6.1, 0.2, 0.4]], 175, decay: 0.09, normalize: false) * jack)
}
sig = voice.left + voice.right
((voice * (1 - board * 0.3) + stereo(sig.resonate([[0.95, 0.0011838235294117645, 0.34], [1.119, -0.0018141613924050634, 0.316], [1.6019999999999999, 0.0018126394052044611, 0.269], [1.7990000000000002, -0.002119607843137255, 0.255], [2.7910000000000004, 0.002635645933014354, 0.209], [3.193, -0.002390482233502538, 0.197], [4.563, 0.0034226190476190476, 0.168], [5.281000000000001, -0.002442834394904459, 0.157], [8.184, 0.004296899224806201, 0.129], [9.087, -0.0024495934959349592, 0.123], [13.033, 0.004704047619047619, 0.105], [15.52, -0.0025311855670103094, 0.097], [23.912, 0.0051175, 0.08], [25.858, -0.0029944805194805197, 0.077]], 100, decay: 1.0, normalize: false), sig.resonate([[1.183, 0.0011630681818181818, 0.308], [1.4680000000000002, -0.0008666071428571427, 0.28], [2.2030000000000003, 0.001209227467811159, 0.233], [2.3080000000000003, -0.0012987938596491228, 0.228], [3.4339999999999997, 0.0012403141361256545, 0.191], [4.276, -0.0021770231213872836, 0.173], [6.327000000000001, 0.0016179310344827588, 0.145], [6.642, -0.0032718309859154937, 0.142], [10.024, 0.00234385593220339, 0.118], [12.389000000000001, -0.005008411214953271, 0.107], [18.086, 0.00391, 0.09], [19.221, -0.006507954545454546, 0.088], [29.373, 0.00602568493150685, 0.073], [35.696999999999996, -0.008555303030303031, 0.066]], 100, decay: 1.0, normalize: false)) * (board * 1.6)).filter(:highpass, cutoff: 70, quality: 0.7).peq(420.hz => [2.db, 1.2], 3000.hz => [3.db, 0.8]) * 0.16).at(-2.7.db)
