# mb-sound set document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 42, kind: :set, saved: "2026-12-24T05:44:38Z", mb_sound: "0.12.0.usegit (d1a9bc6)"
knob :"x/variant", (0.0..1.0).at(0.0), description: "Version: 0 the first (v1), 1 the second (v2); in between fades every setting that differs"
knob :"x/density", (1.0..1000.0).at(160.0), curve: :exp, description: "Drops per second"
knob :"x/sample_wrapper/cutoff", (20.hz..20000.hz).at(780.6677169434818.hz), description: "Cutoff or center frequency", written: 400.0
knob :"x/sample_wrapper/quality", (0.1..50.0).at(4.859100034526716), curve: :exp, description: "Quality (higher is narrower, or more resonant)", written: 0.7071067811865476
knob :"x/sample_wrapper[2]/quality", (0.1..50.0).at(2.328193278854368), curve: :exp, description: "Quality (higher is narrower, or more resonant)", written: 0.7071067811865476
knob :"x/sample_wrapper[1]/cutoff", (20.hz..20000.hz).at(3223.5507616515506.hz), description: "Cutoff or center frequency", written: 400.0
knob :"x/sample_wrapper[1]/quality", (0.1..50.0).at(9.800199083546069), curve: :exp, description: "Quality (higher is narrower, or more resonant)", written: 0.7071067811865476
knob :"x/mix/sample_wrapper.level", (0.0..2.0).at(0.5507023725566035), written: 1.0
knob :m, (0.0..1.0).at(0.37454284334776666)

bpm 120
key :c, :major
master_gain 0.3
x = seq(A2, C3, E3, key: :c).n8.loop
track :x, x, L.inst.window_rain.with(sample_wrapper: { cutoff: 400.0, quality: 0.7071067811865476 }, "sample_wrapper[2]": { cutoff: 2400.0, quality: 0.7071067811865476 }, "sample_wrapper[1]": { cutoff: 400.0, quality: 0.7071067811865476 }, mix: { "sample_wrapper.level": 1.0 })
wire :"x/sample_wrapper/cutoff", 2.hz.lfo, 0.5.oct
link :m, "x/sample_wrapper[2]/cutoff" => 20.hz..20000.hz
assign :"x/mix/sample_wrapper.level", cc: 20
scene :a, "x/mix/sample_wrapper.level": 1.0
playing :x
