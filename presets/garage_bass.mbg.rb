# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 37,
  name: "garage_bass",
  kind: :synth,
  saved: "2026-12-22T07:03:05Z",
  mb_sound: "0.12.0.usegit (01d1e5a)",
  from: "bin/synths/club_voices.rb",
  description: "A two-step garage bass: sines bent by the octave above them, hollow at first and snarling as the warp goes up, falling after each strike, spread a little above a clean mono sine; one voice, gliding between touching notes.",
  tags: [:bass, :garage, :two_step, :fm],
  meta: { origin: "From bin/synths/club_voices.rb, library-pack-1, 2026-12-22." },
  options: { patch: :garage_bass }
inputs midi: :notes
param :warp, (0.0..7.0).at(3.6), description: "How far the octave above bends the tone at the strike: round, hollow, snarling"
param :sweep, (0.05..3.0).at(0.5), curve: :exp, unit: "s", description: "Seconds the warp takes to fall"
param :hold, (0.0..1.0).at(0.35), description: "Warp kept while the note holds, as a share of the strike's"
param :sub, (0.0..1.2).at(0.8), description: "Level of the clean sine under it"
param :width, (0.0..1.0).at(0.4), description: "Stereo width above 150 Hz (the sine stays in the middle)"
param :glide, (0.0..0.4).at(0.05), description: "Glide between touching notes in seconds"

synth(midi, voices: 1, legato: :touching) { |v|
  f = v.hz.glide(glide, legato: true)
  start = v.trigger(legato: true)
  fall = v.env(0.003, sweep, 0, 0.08, gm: false).sensitivity(0.3..1)
  index = warp * (hold + (1 - hold) * fall) + (v.cc(1) + v.aftertouch).aclip(0, 1) * 3
  amp = v.env(0.004, 0.5, 0.8, 0.06, gm: false).sensitivity(0.6..1).legato
  mids = channels(f.sine.reset(start, to: nil, keep_feedback: nil).pm((f.transpose(12.0).sine.reset(start, to: nil, keep_feedback: nil) * index).radians) + f.transpose(12).sine.reset(start, to: nil, keep_feedback: nil).pm((f.transpose(24.0).sine.reset(start, to: nil, keep_feedback: nil) * index * 0.5).radians) * 0.5, f.sine.reset(start, to: nil, keep_feedback: nil).pm((f.transpose(12.07).sine.reset(start, to: nil, keep_feedback: nil) * index).radians) + f.transpose(12).sine.reset(start, to: nil, keep_feedback: nil).pm((f.transpose(23.93).sine.reset(start, to: nil, keep_feedback: nil) * index * 0.5).radians) * 0.5).width(width).filter(:highpass, cutoff: 150, quality: 0.7).filter(:lowpass, cutoff: 5200, quality: 0.6)
  sub2 = f.sine.reset(start, to: nil, keep_feedback: nil) * sub * amp * 0.75
  (mids * amp * 1.1).softclip(0.35, 0.8) * 0.7 + channels(sub2, sub2)
}.at(-1.7.db)
