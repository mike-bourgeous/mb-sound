# mb-sound set document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 42, kind: :set, saved: "2026-12-24T05:44:48Z", mb_sound: "0.12.0.usegit (d1a9bc6)"
knob :"x/tune", (-24.0..24.0).at(0.0), unit: "semitones", description: "Pitch of every drum in semitones (which drum each key plays stays)"
knob :"x/kick/tune", (20.0..2000.0).at(50.0), curve: :exp, unit: "Hz"
knob :"x/kick/decay", (0.0001..30.0).at(0.55), curve: :exp, unit: "s"
knob :"x/kick/attack", (0.0..1.0).at(0.8)
knob :"x/kick/punch", (0.0..1.0).at(0.9)
knob :"x/kick/drive", (0.0..1.0).at(0.8)
knob :"x/kick/level", (0.0..2.0).at(1.0)
knob :"x/rimshot/tune", (20.0..2000.0).at(480.0), curve: :exp, unit: "Hz"
knob :"x/rimshot/decay", (0.0001..30.0).at(0.035), curve: :exp, unit: "s"
knob :"x/rimshot/level", (0.0..2.0).at(0.9)
knob :"x/snare/tune", (20.0..2000.0).at(185.0), curve: :exp, unit: "Hz"
knob :"x/snare/tone", (0.0..1.0).at(0.5)
knob :"x/snare/snappy", (0.0..1.0).at(0.6)
knob :"x/snare/decay", (0.0001..30.0).at(0.2), curve: :exp, unit: "s"
knob :"x/snare/level", (0.0..2.0).at(0.95)
knob :"x/clap/tone", (0.0..1.0).at(0.5)
knob :"x/clap/decay", (0.0001..30.0).at(0.28), curve: :exp, unit: "s"
knob :"x/clap/level", (0.0..2.0).at(0.75)
knob :"x/low_tom/tune", (20.0..2000.0).at(95.0), curve: :exp, unit: "Hz"
knob :"x/low_tom/decay", (0.0001..30.0).at(0.55), curve: :exp, unit: "s"
knob :"x/low_tom/level", (0.0..2.0).at(0.75)
knob :"x/mid_tom/tune", (20.0..2000.0).at(135.0), curve: :exp, unit: "Hz"
knob :"x/mid_tom/decay", (0.0001..30.0).at(0.5), curve: :exp, unit: "s"
knob :"x/mid_tom/level", (0.0..2.0).at(0.75)
knob :"x/high_tom/tune", (20.0..2000.0).at(190.0), curve: :exp, unit: "Hz"
knob :"x/high_tom/decay", (0.0001..30.0).at(0.45), curve: :exp, unit: "s"
knob :"x/high_tom/level", (0.0..2.0).at(0.75)
knob :"x/closed_hat/decay", (0.0001..30.0).at(0.06), curve: :exp, unit: "s"
knob :"x/closed_hat/tune", (-24.0..24.0).at(-3.0), unit: "semitones"
knob :"x/closed_hat/level", (0.0..2.0).at(0.45)
knob :"x/open_hat/decay", (0.0001..30.0).at(0.3), curve: :exp, unit: "s"
knob :"x/open_hat/tune", (-24.0..24.0).at(-3.0), unit: "semitones"
knob :"x/open_hat/level", (0.0..2.0).at(0.45)
knob :"x/crash/tune", (-24.0..24.0).at(0.0), unit: "semitones"
knob :"x/crash/level", (0.0..2.0).at(0.4)
knob :"x/ride/tune", (-24.0..24.0).at(0.0), unit: "semitones"
knob :"x/ride/level", (0.0..2.0).at(0.45)
knob :"x/snare/sample_wrapper[1]/cutoff", (20.hz..20000.hz).at(780.6677169434818.hz), description: "Cutoff or center frequency", written: 1000.0
knob :"x/snare/sample_wrapper[1]/quality", (0.1..50.0).at(4.859100034526716), curve: :exp, description: "Quality (higher is narrower, or more resonant)", written: 0.7
knob :"x/kick/sample_wrapper[2]/quality", (0.1..50.0).at(2.328193278854368), curve: :exp, description: "Quality (higher is narrower, or more resonant)", written: 0.7
knob :"x/snare/sample_wrapper/cutoff", (0.hz..20000.hz).at(14715.363452171854.hz), description: "Cutoff or center frequency", written: 0.0
knob :"x/snare/sample_wrapper/cutoff/around.amount", (-19980.0..19980.0).at(9501.523100268114), written: 3500.0
knob :"x/snare/sample_wrapper/quality", (0.1..50.0).at(0.5535598620449235), curve: :exp, description: "Quality (higher is narrower, or more resonant)", written: 0.7
knob :"x/kick/sample_wrapper[1]/cutoff", (20.hz..20000.hz).at(187.96075304635283.hz), description: "Cutoff or center frequency", written: 7000.0
knob :m, (0.0..1.0).at(0.37454284334776666)

bpm 120
key :c, :major
master_gain 0.3
x = grid(16, kick: "x...", snare: "..x.", closed_hat: "x.x.").loop
track :x, x, L.kit.tr909.with(snare: { "sample_wrapper[1]": { cutoff: 1000.0, quality: 0.7 }, sample_wrapper: { cutoff: { "around.amount": 3500.0 }, quality: 0.7 } }, kick: { "sample_wrapper[2]": { cutoff: 1500.0, quality: 0.7 }, "sample_wrapper[1]": { cutoff: 7000.0 } })
wire :"x/snare/sample_wrapper[1]/cutoff", 2.hz.lfo, 0.5.oct
link :m, "x/kick/sample_wrapper[2]/cutoff" => 20.hz..20000.hz
assign :"x/kick/sample_wrapper/cutoff", cc: 20
scene :a, "x/kick/sample_wrapper/quality": 0.7
playing :x
