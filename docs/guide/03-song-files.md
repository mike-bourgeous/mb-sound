# 3. A song as a script

The console is for trying things; a file is for keeping them.  The same
commands work in a Ruby file, which plays from the command line, renders
to a sound file, and takes options like a little program.

## A song file

Save this as `song.rb`:

<!-- check: program -->
```ruby
require 'mb/sound/dsl'

bpm 124
bass = seq(A1, rest, A1, C2, rest, E2, D2, rest).n8.repeat(2)
bg :bass, bass.tone.saw.lp4(900, resonance: 0.4).at(-14.db) * bass.amp_env
bg :hat, tr909(grid(16, hat: 'x.x.x.x.x.x.x.xx').loop).at(-12.db).until(2.bars)
```

and play it:

```sh
ruby song.rb
```

(Working inside the mb-sound folder itself?  Use `bundle exec ruby
song.rb`.)

The first line gives the file every console command and note name.  The
program ends when everything has finished playing: `.repeat(2)` plays the
bass line twice, and `.until(2.bars)` stops the hats after two bars.  A
`.loop` without an end plays until Ctrl-C (the program warns you).

When something goes wrong, Ruby prints the error with the lines that led
to it; the line of your file is among them.  `MB_SOUND_SHORT_ERRORS=1
ruby song.rb` prints one line instead, your file's line first
(`song.rb:5: ArgumentError: ...`).

## A song with a length

`song_script` wraps a song so it knows how long it is, and it gets a set
of command line options for free: render to a file, play part of it,
change the tempo.  Save this as `song.rb`:

<!-- check: script -->
```ruby
require 'mb/sound/dsl'

song_script(bars: 16) do
  bpm 118

  beat = grid(16, kick: 'x...x...x...x...', snare: '....x.......x...', hat: 'x.x.x.x.x.x.x.x.').loop
  bass = seq(A1, rest, A1, C2, rest, E2, D2, rest).n8.loop
  chords = (seq(A3, F3, C4, G3).n1 & seq(C4, A3, E4, B3).n1 & seq(E4, C4, G4, D4).n1).loop

  bg :pad, chords.synth(voices: 6) { |v| v.hz.saw.unison(3, detune: 0.15).lp4(1400) * v.amp_env(0.3, 0.5, 0.7, 1.5) }.at(-24.db)
  bg :drums, tr808(beat).at(-10.db), at: bar(5)
  bg :bass, bass.tone.saw.lp4(700, resonance: 0.4).at(-12.db) * bass.amp_env, at: bar(9)
  outro fade: 2, at: bar(15)
end
```

Some new words here:

- `chords` stacks three clips with `&`, one note of each chord per clip,
  a chord every bar (`.n1`, a whole note).
- `synth(voices: 6)` plays a clip with chords on a polyphonic synth: the
  block builds one voice, where `v.hz` is the note's pitch and
  `v.amp_env(attack, decay, sustain, release)` its envelope.
- `at: bar(5)` at the end of a line says when it is heard: the drums come
  in at bar 5, the bass at 9, and everything fades out from bar 15.  The
  lines without one are bar 1: the song starts once they are all built, so
  they start together, however long one takes.

A value can move over the whole song too.  `tween` takes the bar numbers
where it should be somewhere, and is on its way in between:

<!-- check: script -->
```ruby
require 'mb/sound/dsl'

song_script(bars: 8) do
  cutoff = tween(bar(1) => 300.hz, bar(5) => 3000.hz, bar(8) => 500.hz)
  bg :pad, seq(A2, A2, G2, F2).n1.loop.tone.saw.lp4(cutoff).at(-14.db)
  outro fade: 1, at: bar(8)
end
```

With `bar`, starting or seeking anywhere finds the value of that bar.
In bars a tween follows the song, also when you seek; in seconds
(`tween([300.hz, 3000.hz], 20.seconds)`) it runs by the time played.
Without `bar`, the times count from where the sound starts: `tween(0 =>
300.hz, 4 => 3000.hz)` opens over its first four bars.  Either way it goes
with the song: when the tempo changes on the way, it still arrives on its
bar.

For a jump on the way, say where it arrives just before a place and what it
goes on from there: `tween(0 => 200.hz, 4.bars.before => 5000.hz, 4.bars =>
200.hz, 8.bars => 900.hz)` climbs for four bars and drops on the downbeat.
`loop: 10.bars` after them takes two more to come back to 200, and starts
over.

Now from the command line:

```sh
ruby song.rb                    # plays all 16 bars
ruby song.rb -o song.flac       # renders it to a file (as fast as it can)
ruby song.rb -o song.wav --stems stems/   # also one file per part
ruby song.rb --bars 4           # only the first four bars
ruby song.rb --bpm 100          # slower
ruby song.rb --help             # every option
```

A render sounds the same as playing; it just doesn't wait for real time,
and it needs no sound card.  `.flac`, `.wav`, `.mp3`, and anything else
ffmpeg knows work as file names.  Like playing, a render keeps the master
10 dB down (chapter 2), so a part at full scale peaks near -10 dB in the
file and in `--report`; `master_gain 0.db` at the top of the song turns
that off.  `--master` adds a mastering preset; leaving it out means no
preset, not unity gain.

## Your own words

A part you want twice, or a sound with settings of its own, can be a word
you make, with Ruby's `def`:

<!-- check: program -->
```ruby
require 'mb/sound/dsl'

def buzz(clip, cutoff) = clip.tone.saw.lp4(cutoff, resonance: 0.4).at(-12.db) * clip.amp_env

bg :low, buzz(seq(A1, rest, A1, C2).n8.repeat(4), 500)
bg :high, buzz(seq(A3, C4, E4, C4).n8.repeat(4), 2000)
```

Name it what you like.  If mb-sound has that word already (`tune`, `play`,
`key`), yours wins in your song from the `def` on, and a line says so when
the song starts; mb-sound's is still there as `MB::Sound.tune`.

## Your own options

Give `song_script` settings of your own and they become options too.
Each one is a default value, a description, and optionally a short flag:

<!-- check: script -->
```ruby
require 'mb/sound/dsl'

song_script(bars: 8, cutoff: [700, 'Bass filter cutoff in Hz', '-c'], shift: [0, 'Semitones to move the bass up or down', '-t']) do |p|
  bass = seq(A1, rest, A1, C2, rest, E2).n8.loop.transpose(p.shift)
  bg :bass, bass.tone.saw.lp4(p.cutoff, resonance: 0.4).at(-12.db) * bass.amp_env
  outro fade: 2, at: bar(7)
end
```

```sh
ruby song.rb -c 1500            # a brighter bass
ruby song.rb --shift 5 -o up.flac
```

`p.cutoff` and `p.shift` read the settings inside the song, and
`ruby song.rb --help` lists them with the rest.

## Things happening over time

Most commands take a time, in a song and at the console alike:

- `at: bar(9)` is the start of bar 9, and `at: bar(8, beat: 4)` its last
  beat before that: `bg :fill, roll, at: bar(8, beat: 4)`.
- `in: 2.bars` is that long from now, and `on: :beat` the next beat.
- Without one, a new part starts at the next bar.

```ruby
bg :low, A1.saw.lp4(300).at(-14.db)
stop :low, at: bar(3)
master_gain(-12.db, at: bar(5))
```

Blocks are for several changes at one bar, repeats, and code that looks at
that moment:

- `at_bar(9) { ... }` runs the commands inside at the start of bar 9.
- `after(2) { ... }` two bars from now; `after(in: 1.beat) { ... }` a beat.
- `every(4) { ... }` every four bars.  It prints how to stop it (`cancel 2`),
  and `undo` right after it takes it back.
- `tempo 140, over: 8.bars` speeds up gradually.

```ruby
every(1) { bg :ping, A5.sine.adsr(0.002, 0.5, 0, 0.3).at(-14.db) }
```

For songs with verses and choruses, chapter 7 has tracks, scenes, and
song forms that play through themselves; they work in a song file just
the same.

Next: [clips, sequences, and drums](04-clips-and-drums.md).
