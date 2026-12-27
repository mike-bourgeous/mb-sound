# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 53,
  name: "foghorn",
  kind: :synth,
  saved: "2026-12-22T21:11:08Z",
  mb_sound: "0.12.0.usegit (d724d61)",
  from: "bin/synths/drop_voices.rb",
  description: "A foghorn bass: two detuned horns (a sine bent by its octave and a saw) that dip in pitch and swell open on each note, driven into two fixed resonances like the bell of a horn, wide above a clean mono sub.  Long low notes suit it; the mod wheel or aftertouch opens it and adds a rasp.",
  tags: [:bass, :dnb, :horn, :dark, :mono],
  meta: { origin: "From bin/synths/drop_voices.rb (library-pack-1, 2026-12-21)." },
  options: { patch: :foghorn }
inputs midi: :notes
param :cutoff, (60.0..2500.0).at(380.0), description: "Lowpass cutoff in Hz at C2 before the swell opens it (about three octaves)"
param :reso, (0.0..0.9).at(0.3), description: "lp4 resonance 0..1"
param :swell, (0.002..1.0).at(0.09), description: "Seconds each note takes to open"
param :bend, (0.0..12.0).at(2.0), description: "Semitones each new note starts below its pitch"
param :drive, (1.0..16.0).at(4.0), description: "Gain into the softclipper (before the horn's resonances)"
param :bands, (0.0..1.0).at(0.5), description: "Multiband drive: the mids pushed hard and their top bitten again, over clean lows (0: one drive for all)"
param :width, (0.0..1.0).at(0.5), description: "Stereo width of the horns above 250 Hz (0: mono)"
param :release, (0.02..2.0).at(0.18), description: "Release in seconds"

synth(midi, voices: 1, legato: :touching) { |v|
  dip = v.env(0.0, 0.18, 0, 0.05, gm: false).legato(:touching).no_velocity
  f = v.hz.glide(0.06, legato: true).transpose(dip * bend * -1)
  amp = v.amp_env(0.008, 0.6, 0.85, release, gm: false).legato(:touching)
  swell2 = v.env(swell, 1.4, 0.5, 0.2, gm: false)
  lean = (v.mod + v.aftertouch).aclip(0, 1)
  sig = f.transpose(0.06)
  l = sig.sine.free(true).pm((sig.transpose(12).sine.free(true) * 0.6 + sig.saw.free(true) * 1.1).radians) + sig.saw.free(true) * 0.6
  sig2 = f.transpose(-0.06)
  r = sig2.sine.free(true).pm((sig2.transpose(12).sine.free(true) * 0.6 + sig2.saw.free(true) * 1.1).radians) + sig2.saw.free(true) * 0.6
  cut = (swell2 * 3.2 + lean * 1.5 + (v.number - 36) / 30).around(cutoff, 1.oct).aclip(20, 16000)
  body = ((l + r) * 0.45).filter(:highpass, cutoff: 150, quality: 0.7).lp4(cut, resonance: reso).named("filter")
  bell = body.bands(220) { |low, high|
    [((low + high) * drive).softclip(0.2, 0.8).peq(420.hz => 7.db, 1300.hz => 6.db) * (1 - bands) + (low * 1.4 + (high * drive * 3.5).softclip(0.12, 0.7).peq(420.hz => 5.db, 1300.hz => 7.db) * 0.62 + ((high * drive * 3.5).softclip(0.12, 0.7).peq(420.hz => 5.db, 1300.hz => 7.db).filter(:highpass, cutoff: 2500, quality: 0.7) * 6).softclip(0.1, 0.5) * 0.6) * (drive * 0.25) ** 0.18 * bands]
  }.filter(:highpass, cutoff: 110, quality: 0.7)
  rasp = 1 - v.lfo(27, shape: :triangle, unipolar: true, sync: :free) * lean * 0.7
  mid = bell * rasp * 1.3 * amp + f.sine.free(true) * 0.45 * amp
  fx = (((l - r) * 0.45).lp4(cut, resonance: reso) * width * amp * 1.6).filter(:highpass, cutoff: 250, quality: 0.7)
  stereo(mid + fx, mid - fx)
}.at(1.3.db)
