# mb-sound set document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 37, name: "m5", kind: :set, saved: "2026-12-22T03:40:43Z", mb_sound: "0.12.0.usegit (dd1b609)"

bpm 120
key :c, :major
riff = seq(A3, C4, E4, key: :c).n8.loop.named(:riff)
track(:x, riff) { |c|
  synth(c, voices: 2, seed: drawn_seed(4064269471072392264)) { |v|
    v.hz.unison(3, detune: 0.2) { |p|
      p.saw.lp4(700, resonance: 0.3)
    }.mono * v.amp_env(0.01, 0.2, 0.5, 0.2)
  }
}
section :a, 2, "x/lp4[1]/cutoff": 3000
playing :x
