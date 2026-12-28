# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 54,
  name: "string_clav",
  kind: :synth,
  saved: "2026-12-22T23:19:31Z",
  mb_sound: "0.12.0.usegit (990a47e)",
  from: "bin/synths/studio_voices.rb",
  description: "String clav: short struck strings under two pickups, damped the moment the key lifts with a small click; a wah that velocity opens on a knob and the mod wheel",
  tags: [:keys, :electric, :percussive, :bright],
  meta: { origin: "From bin/synths/studio_voices.rb, library-pack-1 (pack E), 2026-12-21." },
  options: { patch: :string_clav }
inputs midi: :notes
param :pickup, (0.0..1.0).at(0.6), description: "Pickup: 0 the neck (round, hollow), 1 the bridge (thin, nasal)"
param :cutoff, (1000.0..16000.0).at(6500.0), description: "Lowpass cutoff in Hz"
param :wah, (0.0..1.0).at(0.0), description: "Envelope wah: 0 off, a little vocal and resonant, 1 deep and smooth (harder notes open it more)"
param :decay, (0.1..10.0).at(4.0), description: "Seconds the strings ring at C4 (short: the mute slider)"
param :drive, (0.5..8.0).at(1.5), description: "Preamp drive"
param :click, (0.0..1.0).at(0.5), description: "Level of the click as a key lifts"

(synth(Notes.new(midi), voices: 8, retrigger: :string) { |v|
  sig = v.keytrack
  fx = v.trigger.filter(:lowpass, cutoff: 1800 * 2 ** (v.velocity * 3.2 + sig * 0.3), quality: 0.7)
  sig2 = decay * 2 ** (sig * -0.45)
  sig3 = v.freq
  fx2 = (wah + v.mod).aclip(0, 1)
  (((fx.resonate([[1.0, 0.75011, 1.0, nil], [2.00036, 0.89414, 0.683, nil], [3.00144, 0.47669, 0.5465, nil], [4.0036, -0.202, 0.4665, nil], [5.00719, -0.6999, 0.4126, nil], [6.01259, -0.71065, 0.3733, nil], [7.02013, -0.25299, 0.3429, nil], [8.03018, 0.35266, 0.3186, nil], [9.04309, 0.7019, 0.2987, nil], [10.05922, 0.57274, 0.2818, nil], [11.07891, 0.06568, 0.2674, nil], [12.10251, -0.47155, 0.2549, nil], [13.13037, -0.68029, 0.244, nil], [14.16283, -0.42905, 0.2342, nil], [15.20024, 0.10421, 0.2255, nil], [16.24293, 0.55705, 0.2176, nil], [17.29123, 0.62782, 0.2105, nil], [18.34548, 0.27599, 0.204, nil], [19.40601, -0.25535, 0.198, nil], [20.47315, -0.60681, 0.1925, nil], [21.5472, -0.54518, 0.1874, nil], [22.62851, -0.11786, 0.1827, nil], [23.71737, 0.38294, 0.1783, nil], [24.81409, 0.6196, 0.1741, nil], [25.919, 0.43631, 0.1703, nil], [27.03238, -0.03852, 0.1666, nil], [28.15453, -0.48196, 0.1632, nil], [29.28576, -0.59589, 0.16, nil], [30.42635, -0.30718, 0.1569, nil], [31.57658, 0.18553, 0.154, nil]], sig3, decay: sig2, normalize: false) * (1 - pickup) - fx.resonate([[1.0, 0.23345, 1.0, nil], [2.00036, 0.48657, 0.683, nil], [3.00144, 0.72486, 0.5465, nil], [4.0036, 0.92932, 0.4665, nil], [5.00719, 1.08521, 0.4126, nil], [6.01259, 1.1815, 0.3733, nil], [7.02013, 1.21107, 0.3429, nil], [8.03018, 1.17089, 0.3186, nil], [9.04309, 1.06216, 0.2987, nil], [10.05922, 0.89019, 0.2818, nil], [11.07891, 0.66409, 0.2674, nil], [12.10251, 0.39619, 0.2549, nil], [13.13037, 0.1014, 0.244, nil], [14.16283, -0.20368, 0.2342, nil], [15.20024, -0.50171, 0.2255, nil], [16.24293, -0.77559, 0.2176, nil], [17.29123, -1.00946, 0.2105, nil], [18.34548, -1.18962, 0.204, nil], [19.40601, -1.30529, 0.198, nil], [20.47315, -1.34928, 0.1925, nil], [21.5472, -1.31842, 0.1874, nil], [22.62851, -1.21373, 0.1827, nil], [23.71737, -1.04044, 0.1783, nil], [24.81409, -0.80768, 0.1741, nil], [25.919, -0.528, 0.1703, nil], [27.03238, -0.21669, 0.1666, nil], [28.15453, 0.10909, 0.1632, nil], [29.28576, 0.43122, 0.16, nil], [30.42635, 0.73169, 0.1569, nil], [31.57658, 0.99357, 0.154, nil]], sig3, decay: sig2, normalize: false) * pickup) * v.env(0, 0, 1, 0.045, gm: false).no_velocity + (v.gate * -1).derivative(per: :sample).aclip(0, 1).resonate([[1, 0.5, 1], [1.73, 0.4, 0.7], [2.9, 0.25, 0.5]], 640, decay: 0.03, normalize: false) * click) * (drive * 0.16)).softclip(0.35, 0.95).lp4((cutoff * 2 ** (fx2 * (v.env(0.004, 0.32, 0.12, 0.06, gm: false) * 3.4 - 3.6))).aclip(80, 18000), resonance: (fx2 * 4).aclip(0, 1) * (1 - fx2 * 0.75) * 0.62) * drive ** (-0.5) * 2 ** (fx2 * fx2 * 1.3)
}.filter(:highpass, cutoff: 110, quality: 0.7).peq(900.hz => [2.5.db, 1.0]) * 0.8).at(-0.3.db)
