# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 53,
  name: "dub_chord",
  kind: :synth,
  saved: "2026-12-22T23:19:32Z",
  mb_sound: "0.12.0.usegit (990a47e)",
  from: "bin/synths/club_voices.rb",
  description: "A dub techno chord: detuned saws, an octave square, and hiss through a band that opens at the strike and wanders from hit to hit, into its own dark dotted echoes, left and right; play minor chords short.",
  tags: [:chord, :dub, :techno, :echo],
  meta: { origin: "From bin/synths/club_voices.rb, library-pack-1, 2026-12-22." },
  options: { patch: :dub_chord }
inputs midi: :notes
param :cutoff, (50.0..5000.0).at(350.0), curve: :exp, unit: "Hz", description: "Center of the band in Hz at C4 before the strike opens it"
param :reso, (0.0..1.0).at(0.45), description: "How narrow the band is"
param :decay, (0.08..5.0).at(0.8), curve: :exp, unit: "s", description: "Seconds each hit rings"
param :drift, (0.0..1.0).at(0.5), description: "How far the band wanders from hit to hit"
param :echo, (0.0..1.0).at(0.5), description: "Level and length of the echoes (0: dry)"
param :hiss, (0.0..1.0).at(0.1), description: "Noise in the band with the chord"

(synth(midi, voices: 6) { |v|
  sig = v.hz
  osc = sig.saw + sig.transpose(-0.08).saw + sig.transpose(-12).square * 0.5
  opening = v.env(0.002, decay * 0.7, 0, 0.2, gm: false).sensitivity(0..1.8)
  sig2 = drift(0.7)
  wander = sig2 * drift * 1.2
  band = (cutoff * 2 ** ((v.number - 60) / 36.0 + opening + wander + (v.cc(1) + v.aftertouch).aclip(0, 1) * 1.8)).aclip(40, 12000)
  amp = v.env(0.003, decay, 0, 0.2, gm: false).sensitivity(0.15..1)
  osc2 = noise
  (osc * 0.3 + osc2 * hiss * 0.35).filter(:bandpass, cutoff: band, quality: reso * 3.5 + 0.5) * amp
} * ((cutoff.aclip(250, 5000) * 0.0015384615384615385) ** 0.5 * (reso * 1.2 + 0.6) * 3.6)).filter(:highpass, cutoff: (cutoff * 0.4).aclip(40, 110), quality: 0.7).softclip(0.35, 0.9).filter(:lowpass, cutoff: (cutoff * 5).aclip(300, 12000), quality: 0.6).ping_pong(3.n16, feedback: echo * 0.75, wet: echo * 0.9, spread: 0.85, low_cut: 220, high_cut: 2400).at(1.4.db)
