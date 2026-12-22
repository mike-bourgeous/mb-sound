# mb-sound set document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 37, name: "m5", kind: :set, saved: "2026-12-22T03:36:31Z", mb_sound: "0.12.0.usegit (dd1b609)"
knob :"x/amp_env/attack", (0.0001.seconds..10000.ms).at(0.004710330460579411.seconds), clamp: false, description: "Attack time", written: 0.01
knob :"x/amp_env/decay", (0.0001.seconds..30000.ms).at(0.007714624537979733.seconds), clamp: false, description: "Decay time", written: 0.2
knob :"x/amp_env/sustain", (0.0..1.0).at(0.4004980446762191), description: "Sustain level (of the peak)", written: 0.5
knob :"x/amp_env/release", (0.0001.seconds..30000.ms).at(0.5716360367121771.seconds), clamp: false, description: "Release time", written: 0.2
knob :"x/lp4/cutoff", (20.hz..20000.hz).at(910.2260466726563.hz), description: "Cutoff frequency", written: 1200.0
knob :"x/lp4/resonance", (0.0..1.0).at(0.6266640810461448), description: "Resonance (1 at the edge of self-oscillation)", written: 0.0
knob :"x/lp4/drive", (0.0..16.0).at(8.422924774993641), description: "Saturation at about the same level (0 linear)", written: 0.0
knob :"x/lp4/input/saw.level", (0.0..2.0).at(1.1082849644655144), written: 1.0
knob :"x/mix[1]/lp4.level", (0.0..2.0).at(1.2495219129443287), written: 1.0
knob :"x/mix[1]/variable.level", (0.0..2.0).at(1.3413460921950995), written: 0.85
knob :"x/mix/sample_wrapper.level", (0.0..2.0).at(1.3301014109630267), written: 1.0
knob :"x/mix/tone.level", (0.0..2.0).at(1.2598485763508203), written: 0.1

bpm 120
key :c, :major
riff = seq(A3, C4, E4, key: :c).n8.loop.named(:riff)
track(:x, riff) { |c|
  synth(c, voices: 2, seed: drawn_seed(4064269471072392264)) { |v|
    (v.hz.saw.lp4(1200) * v.amp_env(0.01, 0.2, 0.5, 0.2)).flanger(:jet, depth: 0.8)
  }
}
playing :x
