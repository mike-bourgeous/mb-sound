# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 37,
  name: "hypno_pluck",
  kind: :synth,
  saved: "2026-12-22T09:52:22Z",
  mb_sound: "0.12.0.usegit (5ae96ae)",
  from: "bin/synths/club_voices.rb",
  description: "A hypnotic pluck: an FM tone whose brightness swings every five sixteenths and whose length and place swing every seven, in time with the tempo, so a plain repeated pattern keeps changing; a soft octave below.",
  tags: [:pluck, :techno, :fm, :sequence, :polymeter],
  meta: { origin: "From bin/synths/club_voices.rb, library-pack-1, 2026-12-22." },
  options: { patch: :hypno_pluck }
inputs midi: :notes
param :bright, (0.0..6.0).at(2.2), description: "Modulation at the strike: soft to glassy"
param :ratio, (1.0..9.0).at(3.0), description: "Modulator over the note, rounded to halves: whole numbers hollow or glassy, halves clangy"
param :cycle, (0.0..1.0).at(0.6), description: "How far brightness and length swing around the bar (0: every note alike)"
param :decay, (0.06..4.0).at(0.5), curve: :exp, unit: "s", description: "Seconds a note rings"
param :width, (0.0..1.0).at(0.5), description: "How far the notes wander left and right"
param :drive, (0.5..6.0).at(1.4), curve: :exp, description: "Gain into the soft clipper"

lfo = 5.n16.hz.lfo.sine
lfo2 = 7.n16.hz.lfo.sine
synth(midi, voices: 4) { |v|
  hand = (v.cc(1) + v.aftertouch).aclip(0, 1)
  length = decay * 2 ** (lfo2 * cycle * 0.8 + hand * 1.5)
  index = bright * 2 ** (lfo * cycle * 1.3 + hand + (60 - v.number) / 36.0)
  strike = v.env(0.0005, length * 0.9, 0, 0.05, gm: false).sensitivity(0.2..1)
  modulator = (v.freq * ratio.aquantize(0.5)).tone.sine * index * strike
  amp = v.env(0.001, length, 0, 0.08, gm: false).sensitivity(0.4..1) * drive
  sig = v.hz
  high = (sig.sine.pm(modulator.radians) * amp * 0.6).softclip(0.5, 0.95).pan(lfo2 * width * 0.7)
  low = (sig.transpose(-12).triangle * amp * 0.2).softclip(0.5, 0.95)
  (high + channels(low, low)) * (drive * 0.7142857142857143) ** (-0.5)
}.softclip(0.8, 1.5).at(1.8.db)
