# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 54,
  name: "sync_lead",
  kind: :synth,
  saved: "2026-12-02T07:18:51Z",
  mb_sound: "0.12.0.usegit (0254da3)",
  from: "bin/synths/library_voices.rb",
  description: "Hard-sync lead: a saw restarted by the note's cycle, its own pitch swept down from above by an envelope that starts again on every note that isn't joined to the last, through a gentle lowpass, with glide between joined notes and vibrato (hard sync)",
  tags: [:sync, :saw, :lead],
  meta: { origin: "From bin/synths/library_voices.rb, library-voices-1, 2026-11-13." },
  options: { patch: :sync_lead }
inputs midi: :notes
param :sync, (1.0..8.0).at(1.5), description: "The synced saw's pitch over the note's once the sweep has fallen (1: no sync sound)"
param :sweep, (0.0..8.0).at(3.0), description: "How far above that the sweep starts (in the same ratio units)"
param :sweep_decay, (0.01..5.0).at(0.35), description: "Seconds the sweep takes to fall"
param :cutoff, (200.0..18000.0).at(5000.0), description: "Lowpass cutoff in Hz"
param :glide, (0.0..1.0).at(0.04), description: "Glide between legato notes in seconds"

synth(midi, voices: 1) { |v|
  v.hz.glide(glide).vibrato(5.2, depth: 0.15).saw.sync(nil, ratio: sync + sweep * v.env(0.0, sweep_decay, 0, 0.1, gm: false).no_velocity).lp4(cutoff, resonance: 0.1) * v.env(0.004, 0.3, 0.85, 0.12, gm: false) * 0.55
}.filter(:highpass, cutoff: 20, quality: 0.7071).at(-1.1.db)
