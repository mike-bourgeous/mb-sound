# mb-sound rack document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 17,
  name: "dub_echo",
  kind: :effect,
  rack: :arack,
  saved: "2026-12-02T07:18:54Z",
  mb_sound: "0.12.0.usegit (0254da3)",
  from: "bin/songs/rack_demo.rb",
  description: "Rack :dub_echo: dub echoes of the input, knob :space (echo level and feedback) and :tone (the echoes' lowpass, swinging slowly around the knob)",
  meta: { origin: "From bin/songs/rack_demo.rb (racks-r2, 2026-10-17)." }
inputs sig: :audio
outputs :audio
knob :space, 0.35, description: "Echo level and feedback 0..1"
knob :tone, (600.hz..8000.hz).at(2400.hz), description: "Echo lowpass"

sig + sig.delay(3.n16, feedback: space * 0.7, wet: space, dry: 0).filter(:lowpass, cutoff: 0.13.hz.lfo.around(tone, 0.56.oct).aclip(600, 8000))
