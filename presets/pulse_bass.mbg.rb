# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 54,
  name: "pulse_bass",
  kind: :synth,
  saved: "2026-12-13T02:45:09Z",
  mb_sound: "0.12.0.usegit (f98349c)",
  from: "bin/synths/song_voices.rb",
  description: "A pulse bass: a narrow pulse through a resonant four-pole with a short filter envelope and a dotted-eighth decay, one line, no sub.",
  tags: [:bass, :house, :mono, :pulse],
  meta: { origin: "From bin/synths/song_voices.rb (library-additions-1, 2026-12-12). First made by Charlie \"Munro\" Munro, a fictional Detroit house and techno producer, for his track in the persona panel's second round (2026-10-18)." },
  options: { patch: :pulse_bass }
inputs midi: :notes
param :cutoff, (30.0..4000.0).at(160.0), description: "lp4 cutoff in Hz under the filter envelope"
param :fenv, (0.0..8000.0).at(1400.0), description: "Filter envelope depth in Hz"
param :reso, (0.0..1.0).at(0.3), description: "lp4 resonance 0..1"

synth(midi, voices: 1, legato: false) { |v|
  osc = v.hz.square.pwm(0.3).retrigger.legato.filter(:highpass, cutoff: 60, quality: 0.7)
  env = v.amp_env(0.002, 1.n8.dotted, 0.1, 0.04)
  filter_env = v.filter_env(0.002, 0.12, 0.0, 0.05)
  osc.lp4(filter_env * fenv + cutoff, resonance: reso) * env * 0.5
}.at(11.5.db)
