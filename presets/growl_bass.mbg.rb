# mb-sound graph document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 53,
  name: "growl_bass",
  kind: :synth,
  saved: "2026-12-22T07:07:08Z",
  mb_sound: "0.12.0.usegit (edb0b78)",
  from: "bin/synths/drop_voices.rb",
  description: "A growling, talking bass: an FM pair an octave up whose index opens and closes once per note, driven and spoken through vowels that move with it, over a clean mono sub; harder notes growl more, and the mod wheel or aftertouch holds the mouth open.",
  tags: [:bass, :dubstep, :fm, :formant, :vocal, :mono],
  meta: { origin: "From bin/synths/drop_voices.rb (library-pack-1, 2026-12-21)." },
  options: { patch: :growl_bass }
inputs midi: :notes
param :growl, (0.0..12.0).at(5.0), description: "FM index at each note's peak, in radians (0: only a tone)"
param :talk, (0.03..2.0).at(0.28), description: "Seconds a note's mouth takes to close (it opens in 0.4 of that)"
param :vowel, (0.0..1.0).at(0.35), description: "Vowel the mouth moves around: 0 oo, 0.25 oh, 0.5 ah, 0.75 eh, 1 ee"
param :cutoff, (300.0..16000.0).at(5000.0), description: "Lowpass cutoff in Hz (after the drive and the vowels)"
param :drive, (0.5..12.0).at(3.0), description: "Gain into the softclipper (before the vowels)"
param :width, (0.0..1.0).at(0.4), description: "Stereo width of the FM pair above 250 Hz (0: mono)"
param :sub, (0.0..1.0).at(0.5), description: "Level of the clean sine under it"

synth(midi, voices: 1, legato: :touching) { |v|
  f = v.hz.glide(0.04, legato: true)
  amp = v.amp_env(0.004, 0.3, 0.85, 0.07, gm: false).legato(:touching)
  move = v.env(talk * 0.4, talk, 0.35, 0.1, gm: false)
  lean = (v.mod + v.aftertouch).aclip(0, 1)
  index = growl * (move + lean * 0.7)
  sig = f.transpose(0.06)
  l = sig.transpose(12).sine.free(true).pm((sig.sine.free(true).pm((sig.transpose(19.019550008653873).sine.free(true) * index * 0.6).radians) * index).radians)
  sig2 = f.transpose(-0.06)
  r = sig2.transpose(12).sine.free(true).pm((sig2.sine.free(true).pm((sig2.transpose(19.019550008653873).sine.free(true) * index * 0.6).radians) * index).radians)
  raw = ((l + r) * drive * 0.5).softclip(0.25, 0.85)
  vowel2 = (vowel + move * 0.5 + lean * 0.2 - 0.15).aclip(0, 1)
  mouth = raw.formant(:u, :o, :a, :e, :i, voice: :bass, morph: vowel2, shift: (v.number - 36) * 0.25, width: 1.6)
  mid = (mouth * 2.0 + raw * 0.5).softclip(0.7, 1.0).lp4(cutoff, resonance: 0.1).named("filter").filter(:highpass, cutoff: 110, quality: 0.7) * amp
  sig3 = mid + f.sine.free(true) * amp * sub
  fx = ((l - r) * width * 0.6 * amp).lp4(cutoff, resonance: 0.1).filter(:highpass, cutoff: 250, quality: 0.7)
  stereo(sig3 + fx, sig3 - fx)
}.at(-3.2.db)
