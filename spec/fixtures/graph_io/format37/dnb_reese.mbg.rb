# mb-sound set document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 37, name: "m5", kind: :set, saved: "2026-12-22T03:47:57Z", mb_sound: "0.12.0.usegit (dd1b609)"
knob :"x/cutoff", (20.0..10000.0).at(1942.009692039363), curve: :exp, description: "Lowpass cutoff in Hz (reese 2400 around its LFO, sub 110, neuro 600 and pluck 500 under their envelopes, pad 2600)"
knob :"x/lfo_depth", (0.0..1.0).at(0.7600000000000001), description: "Reese cutoff LFO depth in octaves either side of the cutoff (0.8; 0 for no LFO)"
knob :"x/lfo_bars", (0.25..16.0).at(3.54), description: "Reese cutoff LFO cycle length in bars, locked to the timeline while steady (2)"
knob :"x/resonance", (0.0..1.0).at(0.32), description: "Reese lowpass resonance 0..1 (0.25; lp4's knob at both slopes)"
knob :"x/low_cut", (0.0..500.0).at(180.0), description: "Reese low cut in Hz: two highpasses under the sub (150; 0 lets the fundamental through)"
knob :"x/drive", (0.5..8.0).at(2.7600000000000002), description: "Reese drive into the softclipper (2.2)"
knob :"x/glide", (0.0..0.5).at(0.13040000000000002), description: "Reese legato glide in seconds (0.035)"
knob :"x/lp4/drive", (0.0..16.0).at(1.92), description: "Saturation at about the same level (0 linear)", written: 0.0
knob :"x/lp4/input/unison.level", (0.0..2.0).at(1.04), written: 1.0
knob :"x/env/attack", (0.0001.seconds..10000.ms).at(0.007614615754863516.seconds), clamp: false, description: "Attack time", written: 0.004
knob :"x/env/decay", (0.0001.seconds..30000.ms).at(0.23746879992959813.seconds), clamp: false, description: "Decay time", written: 0.25
knob :"x/env/sustain", (0.0..1.0).at(0.8), description: "Sustain level (of the peak)", written: 0.85
knob :"x/env/release", (0.0001.seconds..30000.ms).at(0.07581856334040994.seconds), clamp: false, description: "Release time", written: 0.06

bpm 120
key :c, :major
riff = seq(A3, C4, E4, key: :c).n8.loop.named(:riff)
track :x, riff, L.inst.dnb_reese.with(lp4: { drive: 0.0, input: { "unison.level": 1.0 } }, env: { attack: 0.004, decay: 0.25, sustain: 0.85, release: 0.06 })
playing :x
