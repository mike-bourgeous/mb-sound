# mb-sound set document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 37, name: "m5", kind: :set, saved: "2026-12-22T03:36:30Z", mb_sound: "0.12.0.usegit (dd1b609)"
knob :"x/env/attack", (0.0001.seconds..10000.ms).at(0.021304435838487245.seconds), clamp: false, description: "Attack time", written: 0.01
knob :"x/env/decay", (0.0001.seconds..30000.ms).at(0.01957954762697002.seconds), clamp: false, description: "Decay time", written: 0.2
knob :"x/env/sustain", (0.0..1.0).at(0.5515151635517933), description: "Sustain level (of the peak)", written: 0.3
knob :"x/env/release", (0.0001.seconds..30000.ms).at(0.08193570110246076.seconds), clamp: false, description: "Release time", written: 0.2
knob :"x/amp_env/attack", (0.0001.seconds..10000.ms).at(0.05010238423594051.seconds), clamp: false, description: "Attack time", written: 0.01
knob :"x/amp_env/decay", (0.0001.seconds..30000.ms).at(0.01680760340529449.seconds), clamp: false, description: "Decay time", written: 0.2
knob :"x/amp_env/sustain", (0.0..1.0).at(0.4138743522565455), description: "Sustain level (of the peak)", written: 0.5
knob :"x/amp_env/release", (0.0001.seconds..30000.ms).at(0.01580191484632217.seconds), clamp: false, description: "Release time", written: 0.2

bpm 120
key :c, :major
riff = seq(A3, C4, E4, key: :c).n8.loop.named(:riff)
track(:x, riff) { |c|
  synth(c, voices: 2) { |v|
    v.hz.saw.filter_bank([v.env(0.01, 0.2, 0.3, 0.2) * 900 + 300, 1500], width: 2.0) * v.amp_env(0.01, 0.2, 0.5, 0.2)
  }
}
playing :x
