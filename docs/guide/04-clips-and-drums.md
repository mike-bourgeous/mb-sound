# 4. Clips, sequences, and drums

Clips are notes in time: melodies, bass lines, chords, and drum patterns.
Write them, loop them, change them, and play them on a synth or a drum
machine.

## Writing notes

`seq` lists notes in order.  The length after it applies to every note
that doesn't have its own:

- `.n1` whole notes, `.n2` halves, `.n4` quarters, `.n8` eighths,
  `.n16` sixteenths; `1.n8.dotted` and `.triplet` lengths work too.
- `A3.n4` is one note a quarter long; `rest` (or `R`) is a gap.
- Long notes: `T` (a tie) holds the note before it one more step, and
  `.len` gives one note any length: `F1.len(5.n16)` is a single note
  five sixteenths long (`F1.n16 * 5` would be five short notes).
- Square brackets make a chord: `seq([A3, C4, E4], [F3, A3, C4]).n2`.
  One chord with its own length among other notes is a seq of its own:
  `seq(G4.n8, seq([C5, Eb5]).n2, A4.n4)`.
- A length after a whole phrase (`seq(...).n8`) only fills in steps
  that have none: notes with their own length keep it.  A `T` at the end
  of a clip holds its note to the clip's end.

<!-- check: bars=1 -->
```ruby
riff = seq(A3, C4, E4, rest, G4.n4, E4, C4).n8
play riff, gain: -14.db
```

<!-- check: bars=1 -->
```ruby
held = seq(F2, T, T, rest, Ab2, T, C3.len(2.n16), rest.n2).n16
play held, gain: -14.db
```

A clip plays once; `.loop` repeats it forever and `.repeat(4)` four times.
`riff.show` prints it as a grid, `riff.show(:roll)` as a piano roll.

<!-- check: quiet -->
```ruby
puts riff.show
```

## Changing clips

Clips never change in place: every change gives you a new clip, so you
can keep the original.

- `riff.transpose(5)` up five semitones (`transpose(-12)` an octave down).
- `riff.swing(0.6)` swung eighths; `riff.humanize` a little looser.
- `riff.reverse`, `riff.rotate(1.n8)` (shift around the loop).
- `riff.halftime`, `riff.doubletime`.
- `riff.chance(0.7)` plays each note 70% of the time.
- `seq(riff, other)` plays one clip after the other, `riff * 2` twice,
  and `riff & other` both together.

<!-- check: bars=2 -->
```ruby
play seq(riff, riff.transpose(5)).swing(0.6), gain: -14.db
```

## Chords

`chord(:min7, root: :d)` is a chord by name; put chords in a `seq` like
notes.  Arpeggiate them with `arp`:

<!-- check: bars=2 -->
```ruby
chords = seq(chord(:min7, root: :d), chord(:dom7, root: :g)).n1.loop
bg :keys, chords.synth(voices: 6) { |v| v.hz.triangle * v.amp_env(0.01, 0.3, 0.6, 0.8) }.at(-18.db)
```

<!-- check: bars=2 -->
```ruby
bg :keys, chords.arp(:up, 16).synth(voices: 4) { |v| v.hz.saw.lp4(1500) * v.amp_env(0.005, 0.15, 0.2, 0.1) }.at(-20.db)
```

## Playing a clip on a sound

There are two ways to turn notes into sound:

- One voice, the classic monophonic synth: `clip.tone` is the pitch
  of the current note, `clip.amp_env` an envelope that opens on each note.
  `bass.tone.saw.lp4(600) * bass.amp_env` is a bass synth.
- Many voices, for chords and overlapping notes: `clip.synth(voices: 6)
  { |v| ... }` builds one voice per note from the block, where `v.hz` is
  the pitch and `v.amp_env(attack, decay, sustain, release)` the
  envelope.

Inside a voice, `v.velocity` is how hard the note was played (0 to 1),
handy for brightness: `.lp4(400 + v.velocity * 3000)`.

<!-- check: quiet bars=1 -->
```ruby
stop :keys, fade: 0
```

## Drums

`grid` writes drum patterns, one row per drum.  Each character is one
step (a sixteenth by default):

- `x` a hit, `X` an accent, `.` nothing, `?` a hit half the time, `f` a
  flam.
- `1` to `9` set the loudness: `1` the softest, `5` about as loud as
  `x`, `9` as loud as `X` (velocity is the square root of the digit / 9).
  Kits answer velocity in their own way: on the acoustic kits a `3` is
  about 5 dB under `x`, a `2` about 8 dB, a `1` about 20 dB.
- Row names: `kick`, `snare`, `clap`, `rim`, `hat`, `open_hat`,
  `low_tom`, `mid_tom`, `high_tom`, `crash`, `ride`, `cowbell`, and more
  (`bd`, `sd`, `oh` short names work too).

`tr808` and `tr909` are drum machines that play a grid:

<!-- check: bars=2 -->
```ruby
beat = grid(16,
  kick:  'x...x...x...x...',
  snare: '....x.......x...',
  hat:   'x.x.x.x.x.x.x.x.',
  oh:    '..............x.').loop
bg :drums, tr808(beat).at(-14.db)
```

Change the pattern and run `bg` again; it takes over on the next bar:

<!-- check: bars=2 -->
```ruby
beat = grid(16,
  kick:  'X..x..x...x..x..',
  clap:  '....X.......X...',
  hat:   'x.xxx.xxx.xxx.xx',
  oh:    '..x...x...x...x.').loop
bg :drums, tr909(beat, shuffle: 2).at(-16.db)
```

`shuffle:` (0 to 6) swings the machine; grids take the clip changes
above too (`beat.swing(0.6)`, `beat.humanize`, `beat.reverse`).

`euclid(5, 16)` spreads five hits as evenly as possible over sixteen
steps, a source of rhythms from all over the world:

<!-- check: bars=2 -->
```ruby
bg :perc, tr808(grid(16, cowbell: euclid(5, 16), rim: euclid(3, 8)).loop).at(-24.db)
```

A rhythm can open a filter or chop a pad as well (chapter 11).

## Your own drum kit

`kit` builds drums from pieces: a body that falls in pitch, clicks,
noise, metal, and FM, or borrows voices from the machines.

<!-- check: bars=2 -->
```ruby
stop :perc, fade: 0
bg :drums, kit(grid(16, kick: 'X..x..x...x..x..', snare: '....X.......X...', hat: 'x.x.x.x.x.x.x.x.').loop) {
  voice(:kick, tune: 45) { |h| h.body(h.tune, decay: 0.4, sweep: 4).softclip(0.6) + h.click(0.3) }
  voice(:snare) { |h| h.noise(decay: 0.15, highpass: 2000) * 0.5 + h.body(190, decay: 0.08) * 0.4 }
  tr909 :closed_hat
}.at(-14.db)
```

Finished drums can be borrowed into a kit as well.  `:dnb_kick` is a
drum-and-bass kick with five knobs from -1 to 1 that keep it one:
`drop`, `sustain`, `bite`, `dust`, and `lofi`:

<!-- check: bars=2 -->
```ruby
bg :drums, kit(grid(16, kick: 'X.........X.....', snare: '....X.......X...', hat: 'x.x.x.x.x.x.x.x.').loop) {
  borrow :dnb_kick, kick: { drop: 0.2, lofi: 0.6 }
  tr909 :snare, :closed_hat
}.at(-15.db)
```

`L.kit.dnb` lists more kicks of its kind.  They have the same five
knobs, which may take each of them somewhere else.

`L.kit.modeled` is a whole kit of drums that sound struck, built from
measured tones and noise instead of samples.  Its hats have a knob,
`full`, from thin and clicky (-1) to soft and full (1), and a little past
both; `tune` and `wash` set a snare's pitch and how noisy it is, and
`vary` (0 to 1) how much its hits differ from each other.  Digits in
the snare row play the quiet ghost notes of a breakbeat.  The drums peak
high, as real ones do; `softclip` rounds the peaks off:

<!-- check: bars=2 -->
```ruby
bg :drums, L.kit.modeled.(grid(16,
  kick:  'x.x...x...x..x..',
  snare: '....x..3.3..x..3',
  hat:   'x.3.x.3.x.33x.3.',
  oh:    '..............x.').loop, closed_hat: { full: 0.5 }).softclip(0.4).at(-14.db)
```

## Patterns that write themselves

When you want variation without writing every bar:

- `melody(scale(:minor_pentatonic, :a).weights, 8, range: A3..A5)` makes
  an eight-note tune from a scale that comes out the same every time (the
  seed decides; `seed 3` before it gives another).
- `beats(16) { ... }` is a drum pattern that changes a little every bar.
- `chops(groove)` re-chops a drum pattern (or a break's slices) a bar at
  a time, jungle style, with a snare roll every eight bars.

<!-- check: bars=2 -->
```ruby
tune = melody(scale(:minor_pentatonic, :a).weights, 8, range: A3..A5).loop
bg :lead, tune.synth(voices: 2) { |v| v.hz.triangle * v.amp_env(0.005, 0.2, 0.3, 0.2) }.at(-18.db)
```

<!-- check: bars=2 -->
```ruby
groove = beats(16, hold: 2) do
  kick [1, 0, 0, 0] * 4, keep: [0, 4, 8, 12]
  clap [0, 0, 0, 0, 1, 0, 0, 0] * 2, keep: [4, 12]
  hat euclid(10, 16), mutate: 0.5, level: 0.7
end
bg :drums, tr909(groove).at(-20.db)
```

`help :generative` has much more: keys that change, phrases that come
back, rhythms steered by a knob.

## More

- `help :sequences`, `help :drums`, `help :generative`
- MIDI files become clips too: `midi_clip 'song.mid', track: 'Bass'`
  (`help :midi_files`).

Next: [instruments and the library](05-library.md).
