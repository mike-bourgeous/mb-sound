# mb-sound set document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 37, name: "m5", kind: :set, saved: "2026-12-22T03:40:44Z", mb_sound: "0.12.0.usegit (dd1b609)"

bpm 120
key :c, :major
riff = seq(A3, C4, E4, key: :c).n8.loop.named(:riff)
track(:x, riff) { |c|
  synth(c, voices: 2, seed: drawn_seed(4064269471072392264)) { |v|
    (v.hz.saw.lp4(1200) * v.amp_env(0.01, 0.2, 0.5, 0.2)).flanger(:jet, depth: 0.8)
  }
}
turn :"x/mix[1]/variable.level", 2.hz.lfo.at(0.1..0.3)
playing :x
