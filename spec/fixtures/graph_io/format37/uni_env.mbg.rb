# mb-sound set document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 37, name: "m5", kind: :set, saved: "2026-12-22T03:36:31Z", mb_sound: "0.12.0.usegit (dd1b609)"
knob :"x/lp4[2]/cutoff/env/attack", (0.0001.seconds..10000.ms).at(0.08319516639810806.seconds), clamp: false, description: "Attack time", written: 0.02
knob :"x/lp4[2]/cutoff/env/decay", (0.0001.seconds..30000.ms).at(0.15140225675537305.seconds), clamp: false, description: "Decay time", written: 0.1
knob :"x/lp4[2]/cutoff/env/sustain", (0.0..1.0).at(0.6069325524471134), description: "Sustain level (of the peak)", written: 0.4
knob :"x/lp4[2]/cutoff/env/release", (0.0001.seconds..30000.ms).at(0.5994990131707819.seconds), clamp: false, description: "Release time", written: 0.2
knob :"x/lp4[1]/cutoff/env/attack", (0.0001.seconds..10000.ms).at(0.017677833322721742.seconds), clamp: false, description: "Attack time", written: 0.02
knob :"x/lp4[1]/cutoff/env/decay", (0.0001.seconds..30000.ms).at(0.0066849179096282315.seconds), clamp: false, description: "Decay time", written: 0.1
knob :"x/lp4[1]/cutoff/env/sustain", (0.0..1.0).at(0.39585617584488997), description: "Sustain level (of the peak)", written: 0.4
knob :"x/lp4[1]/cutoff/env/release", (0.0001.seconds..30000.ms).at(0.013439142206302683.seconds), clamp: false, description: "Release time", written: 0.2
knob :"x/lp4/cutoff/env/attack", (0.0001.seconds..10000.ms).at(0.016873283117047746.seconds), clamp: false, description: "Attack time", written: 0.02
knob :"x/lp4/cutoff/env/decay", (0.0001.seconds..30000.ms).at(0.2620668556209841.seconds), clamp: false, description: "Decay time", written: 0.1
knob :"x/lp4/cutoff/env/sustain", (0.0..1.0).at(0.3240384679465399), description: "Sustain level (of the peak)", written: 0.4
knob :"x/lp4/cutoff/env/release", (0.0001.seconds..30000.ms).at(0.04250660080990119.seconds), clamp: false, description: "Release time", written: 0.2
knob :"x/lp4[2]/cutoff", (20.hz..20000.hz).at(1502.5697062183053.hz), description: "Cutoff frequency", written: 300.0
knob :"x/lp4[2]/cutoff/env.amount", (-19980.0..19980.0).at(-3768.4138213422684), written: 1500.0
knob :"x/lp4[2]/resonance", (0.0..1.0).at(0.3253603927893474), description: "Resonance (1 at the edge of self-oscillation)", written: 0.0
knob :"x/lp4[2]/drive", (0.0..16.0).at(6.349489102437984), description: "Saturation at about the same level (0 linear)", written: 0.0
knob :"x/lp4[2]/input/saw.level", (0.0..2.0).at(0.6680563694001724), written: 1.0
knob :"x/lp4[1]/cutoff", (20.hz..20000.hz).at(1480.3449213243528.hz), description: "Cutoff frequency", written: 300.0
knob :"x/lp4[1]/cutoff/env.amount", (-19980.0..19980.0).at(-5270.722791000895), written: 1500.0
knob :"x/lp4[1]/resonance", (0.0..1.0).at(0.3781378502249755), description: "Resonance (1 at the edge of self-oscillation)", written: 0.0
knob :"x/lp4[1]/drive", (0.0..16.0).at(10.013708873970305), description: "Saturation at about the same level (0 linear)", written: 0.0
knob :"x/lp4[1]/input/saw.level", (0.0..2.0).at(1.2482284233459966), written: 1.0
knob :"x/lp4/cutoff", (20.hz..20000.hz).at(809.6151932424983.hz), description: "Cutoff frequency", written: 300.0
knob :"x/lp4/cutoff/env.amount", (-19980.0..19980.0).at(6629.11369243751), written: 1500.0
knob :"x/lp4/resonance", (0.0..1.0).at(0.32392865470185384), description: "Resonance (1 at the edge of self-oscillation)", written: 0.0
knob :"x/lp4/drive", (0.0..16.0).at(10.975978497730127), description: "Saturation at about the same level (0 linear)", written: 0.0
knob :"x/lp4/input/saw.level", (0.0..2.0).at(1.0567801734846447), written: 1.0
knob :"x/amp_env/attack", (0.0001.seconds..10000.ms).at(0.012736093097993858.seconds), clamp: false, description: "Attack time", written: 0.01
knob :"x/amp_env/decay", (0.0001.seconds..30000.ms).at(0.2832257590585022.seconds), clamp: false, description: "Decay time", written: 0.2
knob :"x/amp_env/sustain", (0.0..1.0).at(0.5637669121413285), description: "Sustain level (of the peak)", written: 0.5
knob :"x/amp_env/release", (0.0001.seconds..30000.ms).at(0.6373992988764773.seconds), clamp: false, description: "Release time", written: 0.2

bpm 120
key :c, :major
riff = seq(A3, C4, E4, key: :c).n8.loop.named(:riff)
track(:x, riff) { |c|
  synth(c, voices: 2, seed: drawn_seed(4064269471072392264)) { |v|
    v.hz.unison(3, detune: 0.2) { |p|
      p.saw.lp4(v.env(0.02, 0.1, 0.4, 0.2) * 1500 + 300)
    }.mono * v.amp_env(0.01, 0.2, 0.5, 0.2)
  }
}
playing :x
