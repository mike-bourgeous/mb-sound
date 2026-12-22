# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 37,
  name: "donk",
  kind: :synth,
  saved: "2026-12-22T09:52:20Z",
  mb_sound: "0.12.0.usegit (5ae96ae)",
  from: "bin/synths/drop_voices.rb",
  description: "A donk: a hollow, woody FM pipe with a knock of pitch at the front and a quick decay, for bouncing offbeat bass lines and short chords; harder notes bite more, and the mod wheel doubles the bite.  C2 to C4 suits it.",
  tags: [:bass, :fm, :bounce, :wood, :percussive, :short],
  meta: { origin: "From bin/synths/drop_voices.rb (library-pack-1, 2026-12-21)." },
  options: { patch: :donk }
inputs midi: :notes
param :bite, (0.0..8.0).at(4.0), description: "FM index at the strike, in radians (0: a round thump)"
param :knock, (0.0..24.0).at(7.0), description: "Semitones the pitch falls onto the note in its first 30 ms"
param :decay, (0.04..2.0).at(0.32), description: "Decay in seconds"
param :body, (0.0..1.0).at(0.35), description: "Level of the sine an octave down"
param :drive, (0.5..8.0).at(1.5), description: "Gain into the softclipper (partly made up after it)"
param :release, (0.01..1.0).at(0.07), description: "Release in seconds"

synth(midi, voices: 4) { |v|
  f = v.hz.transpose(v.env(0.0, 0.03, 0, 0.02, gm: false).no_velocity * knock)
  bite2 = bite * (v.velocity * 0.7 + 0.35) * (1 + v.mod)
  pipe = f.transpose(12).sine * v.env(0.0, decay * 0.7, 0.1, 0.05, gm: false).no_velocity * bite2
  tick = f.transpose(33.68825906469125).sine * v.env(0.0, 0.025, 0, 0.02, gm: false).no_velocity * bite2 * 0.35
  op = f.sine.pm((pipe + tick).radians)
  amp = v.amp_env(0.001, decay, 0.0, release, gm: false)
  ((op + f.transpose(-12).sine * body) * amp * drive).softclip(0.5, 0.95) * drive ** (-0.6)
}.softclip(0.8, 1.5).at(3.3.db)
