# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 53,
  name: "hoover",
  kind: :synth,
  saved: "2026-12-24T05:59:45Z",
  mb_sound: "0.12.0.usegit (7fd8fe2)",
  from: "bin/synths/jungle_voices.rb",
  description: "A rave hoover: two pulses an octave apart whose widths swirl on fast LFOs, a saw, and a square two octaves down, diving onto each note and sliding between held ones, through a wide chorus; one voice, brighter with velocity, the mod wheel spinning the swirl faster.",
  tags: [:lead, :rave, :pwm, :mono, :chorus],
  meta: { origin: "From bin/synths/jungle_voices.rb, library-pack-1, 2026-12-21." },
  options: { patch: :hoover }
inputs midi: :notes
param :dive, (-24.0..24.0).at(3.0), description: "Semitones above the note each strike starts (below 0: it climbs up to the note)"
param :fall, (0.01..2.0).at(0.06), description: "Seconds the pitch takes to land, in a straight line"
param :dark, (0.0..1.0).at(0.0), description: "How far the filter closes for the dive, open again half way down (0: open, a brighter front)"
param :swirl, (0.0..1.0).at(0.6), description: "How far the LFOs move the pulse widths"
param :cutoff, (200.0..16000.0).at(5000.0), description: "Lowpass cutoff in Hz at C4"
param :glide, (0.0..1.0).at(0.07), description: "Glide between overlapping notes in seconds"
param :attack, (0.001..2.0).at(0.012), description: "Attack in seconds"
param :release, (0.01..4.0).at(0.25), description: "Release in seconds"

synth(Notes.new(midi), voices: 1) { |v|
  sig = v.hz.glide(glide, legato: true).transpose(v.env(0, fall, 0, 0.05, gm: false, curve: :linear).no_velocity * dive)
  sig2 = v.mod.around(3.7.hz, 1.5.oct)
  sig3 = swirl * 0.42
  (((sig.square.pwm(sig2.tone.sine.lfo * sig3 + 0.5).free(true) + sig.transpose(-11.93).square.pwm((sig2 * 0.77).tone.sine.lfo.with_phase(0.35) * sig3 + 0.5).free(true)) * 0.8 + sig.transpose(0.11).saw.free(true) * 0.7 + sig.transpose(-24.05).square.free(true) * 0.35) * 0.35).lp4((v.env(0, fall * 0.53, 0, 0.05, gm: false, curve: :linear).no_velocity * dark * -2.5).around(v.aftertouch.around((v.velocity - 0.75).around(v.keytrack.around(cutoff, 0.3.oct), 2.0.oct), 1.5.oct), 1.oct), resonance: 0.12) * v.env(attack, 0.4, 0.85, release, gm: false).legato(:touching)
}.filter(:highpass, cutoff: 90, quality: 0.7071).chorus(:juno2) * 0.5254
