# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 53,
  name: "anthem_lead",
  kind: :synth,
  saved: "2026-12-22T07:07:09Z",
  mb_sound: "0.12.0.usegit (edb0b78)",
  from: "bin/synths/drop_voices.rb",
  description: "A big mono lead for hooks: a centered saw and square with a wide wall of six detuned saws and an octave around them, scooping up into every note and gliding between touching ones; harder notes are brighter, the mod wheel adds vibrato, and aftertouch opens the filter.",
  tags: [:lead, :unison, :saw, :wide, :bright, :glide],
  meta: { origin: "From bin/synths/drop_voices.rb (library-pack-1, 2026-12-21)." },
  options: { patch: :anthem_lead }
inputs midi: :notes
param :cutoff, (600.0..18000.0).at(6500.0), description: "Lowpass cutoff in Hz (velocity moves it about an octave)"
param :detune, (0.0..1.0).at(0.22), description: "Detune of the outer saws in semitones"
param :width, (0.0..2.0).at(0.8), description: "Level of the wide saws around the centered ones (0: mono)"
param :scoop, (0.0..12.0).at(3.0), description: "Semitones each note scoops up from"
param :glide, (0.0..0.6).at(0.05), description: "Glide in seconds into a note that overlaps or touches the last one"
param :attack, (0.001..1.0).at(0.006), description: "Attack in seconds"
param :release, (0.01..3.0).at(0.2), description: "Release in seconds"

synth(midi, voices: 1, legato: :touching) { |v|
  scoop2 = v.env(0.0, 0.07, 0, 0.05, gm: false).no_velocity
  vibrato = (v.mod * 0.35 + 0.04) * v.env(0.5, 0, 1, 0.1, gm: false).no_velocity
  f = v.hz.glide(glide, legato: true).vibrato(5.6, depth: vibrato).transpose(scoop2 * scoop * -1)
  core = f.saw + f.square * 0.4 + f.transpose(-12).square * 0.3
  sig = f.unison(6, detune: detune, spread: 1, detune_mode: :interp) { |p|
    p.saw
  }
  sig2 = f.transpose(12).unison(2, detune: 0.12, spread: 1, detune_mode: :interp) { |p|
    p.saw
  }
  wall = sig + sig2 * 0.35
  cut = (cutoff * 2 ** (v.velocity * 1.2 - 0.9 + v.aftertouch)).aclip(20, 18000)
  sum = wall.filter(:highpass, cutoff: 320, quality: 0.7) * width + core * 0.45
  sum.lp4(cut, resonance: 0.12) * v.amp_env(attack, 0.5, 0.8, release, gm: false) * 0.5
}.at(2.9.db)
