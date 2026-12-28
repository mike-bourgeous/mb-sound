# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 37,
  name: "fretless_bass",
  kind: :synth,
  saved: "2026-12-24T04:15:28Z",
  mb_sound: "0.12.0.usegit (b073f17)",
  from: "bin/synths/jungle_voices.rb",
  description: "A round fretless bass: a saw and a triangle through a four-pole that opens with the pluck and closes slowly (the mwah of a fretless), over a clean sine at the note that keeps the low end steady; one mono voice that slides between overlapping notes (hammer: fingers instead), the mod wheel a slow finger vibrato.",
  tags: [:bass, :mono, :round, :fretless, :warm],
  meta: { origin: "From bin/synths/jungle_voices.rb, library-pack-1, 2026-12-21." },
  options: { patch: :fretless_bass }
inputs midi: :notes
param :cutoff, (60.0..5000.0).at(600.0), description: "Lowpass cutoff in Hz at C4 before the pluck and the mwah"
param :mwah, (0.0..1.0).at(0.6), description: "How far it opens for the slow close (0: a plain plucked bass)"
param :sub, (0.0..1.0).at(0.5), description: "Level of the sine at the note, which the filter leaves alone"
param :glide, (0.0..0.6).at(0.06), description: "Slide between overlapping notes in seconds"
param :decay, (0.05..10.0).at(2.5), description: "Seconds a held note takes to settle to half"
param :release, (0.01..2.0).at(0.12), description: "Release in seconds"
param :hammer, (0.0..1.0).at(0.0), description: "Joined notes: 0 slides to them, 1 puts a finger down on the way up and pulls it off on the way down"

synth(Notes.new(midi), voices: 1) { |v|
  sig = v.number
  sig2 = sig - sig.delay(1.samples, smooth: false)
  fx = v.gate.delay(1.samples, smooth: false)
  sig3 = sig2.aclip(0, 1) * fx
  sig4 = v.hz.glide(glide * (1 - hammer) + hammer * 0.003).vibrato(4.6, depth: v.mod * 0.35)
  env = adsr(0.002, 0.12, 0, 0.05, trigger: (sig2 * -1).aclip(0, 1) * fx)
  ((sig4.saw.free(true) * 0.6 + sig4.triangle.free(true) * 0.5).lp4((env * 1.25 - sig3.sample_hold(((v.trigger + sig2 * sig2) * 120.db).aclip(0, 1)).smooth(5.ms) * 0.5).around(v.env(0.02, 0.7, 0.1, release, gm: false, curve: [-24, 24, 24]).no_velocity.around(v.env(0.001, 0.08, 0, 0.05, gm: false).no_velocity.around(v.aftertouch.around((v.velocity - 0.75).around(v.keytrack.around(cutoff, 0.5.oct), 2.0.oct), 1.5.oct), 2.5.oct), mwah * 2.4, curve: :pitch), hammer, curve: :pitch), resonance: mwah * 0.15) * (mwah * 0.25 + 1) + sig4.sine.free(true) * sub + (sig3.ping(140, decay: 0.09) * 0.25 + sig3.ping(720, decay: 0.02) * 0.12) * hammer) * (env * hammer * 0.3 + 1) * v.env(0.004, decay, 0.5, release, gm: false)
} * 0.3737
