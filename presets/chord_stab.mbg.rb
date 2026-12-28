# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 54,
  name: "chord_stab",
  kind: :synth,
  saved: "2026-12-22T07:03:05Z",
  mb_sound: "0.12.0.usegit (01d1e5a)",
  from: "bin/synths/club_voices.rb",
  description: "A one-finger chord stab: each key plays a minor seventh (third and top pick other chords) as saws over a pulse root, a resonant lowpass snapping shut, softly clipped, a little wide; harder is brighter.",
  tags: [:chord, :house, :garage, :techno],
  meta: { origin: "From bin/synths/club_voices.rb, library-pack-1, 2026-12-22." },
  options: { patch: :chord_stab }
inputs midi: :notes
param :cutoff, (150.0..8000.0).at(900.0), curve: :exp, unit: "Hz", description: "Lowpass in Hz at A3 before the strike opens it"
param :reso, (0.0..0.9).at(0.3), description: "Resonance"
param :third, (2.0..5.0).at(3.0), description: "The chord's third in semitones, rounded: 2 sus2, 3 minor, 4 major, 5 sus4"
param :top, (9.0..14.0).at(10.0), description: "The chord's top note in semitones, rounded: 9 sixth, 10 seventh, 11 major seventh, 12 octave, 14 ninth"
param :decay, (0.08..6.0).at(0.8), curve: :exp, unit: "s", description: "Seconds the stab rings"
param :width, (0.0..1.0).at(0.6), description: "Stereo width"

synth(midi, voices: 3) { |v|
  f = v.hz
  root = f.pwm(0.38).square * 0.8 + f.transpose(-12).square * 0.35
  third2 = f.transpose(third.aquantize(1)).saw
  fifth = f.transpose(7.03).saw
  top2 = f.transpose(top.aquantize(1) + 0.05).saw
  snap = v.env(0.001, decay * 0.55, 0, 0.12, gm: false).sensitivity(0.3..2.7)
  cut = (cutoff * 2 ** ((v.number - 57) / 30.0 + snap + v.velocity - 0.8 + (v.cc(1) + v.aftertouch).aclip(0, 1) * 1.5)).aclip(60, 16000)
  amp = v.env(0.002, decay, 0, 0.14, gm: false).sensitivity(0.4..1) * 0.62
  left = root + third2 * 1.15 + fifth * 0.38 + top2 * 0.6
  right = root + third2 * 0.45 + fifth * 0.93 + top2 * 0.95
  channels(left.lp4(cut, resonance: reso), right.lp4(cut, resonance: reso)) * amp
}.softclip(0.4, 0.9).width(width).filter(:highpass, cutoff: 90, quality: 0.7).at(-1.6.db)
