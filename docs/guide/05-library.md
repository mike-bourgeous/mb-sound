# 5. Instruments and the library

mb-sound comes with instruments, effects, drum machines, and pattern
generators, all in one library you can search, audition, and play your
own notes on.  Your own sounds go in the same library when you save them.

## Looking around

The library has a head for each kind of thing.  Type one to list what is
there:

- `L.inst` instruments, `L.fx` effects, `L.kit` drum machines,
- `L.gen` pattern generators, `L.flow` song forms that write themselves,
- `L.master` mastering chains, `L.all` everything.

Each word after a head narrows it down: `L.fx.reverb` lists the reverbs,
`L.fx.reverb.hall` is one of them.  In the console, Tab completes the
names.

<!-- check: quiet -->
```ruby
L.fx.reverb
```

`find` searches names, descriptions, and tags, best matches first:

<!-- check: quiet -->
```ruby
find 'warm bass'
```

<!-- check: quiet -->
```ruby
help L.inst.house_bass
```

describes one entry: what it is, its settings, and lines that use it
(type it as it is, with or without brackets).

## Listening

- `audition L.inst.house_bass` plays an instrument's demo phrase in time
  with whatever is playing (in your headphones if you have a cue output,
  chapter 7); `audition off` stops it.
- `play L.inst.tine_piano` plays the demo phrase and waits for it.
- `play L.fx.hall` plays a short mix of drums, bass, and keys through an
  effect.

<!-- check: quiet bars=2 -->
```ruby
audition L.inst.house_bass
```

<!-- check: quiet -->
```ruby
audition off
```

## Playing your notes on an instrument

An instrument takes a clip (or a live keyboard, chapter 7) and plays it:

<!-- check: bars=2 -->
```ruby
riff = seq(A1, rest, A1, C2, rest, E2, D2, rest).n8.loop
bg :bass, L.inst.house_bass.(riff).at(-14.db)
```

Library instruments play at full level, so give them a level (`.at`) to
mix them with the rest.  Their settings go after the clip:

<!-- check: bars=2 -->
```ruby
bg :bass, L.inst.house_bass.(riff, cutoff: 500, env: 4).at(-14.db)
```

Chords work the same way on a polyphonic instrument:

<!-- check: bars=2 -->
```ruby
chords = seq(chord(:min7, root: :a), chord(:maj7, root: :f)).n1.loop
bg :keys, L.inst.tine_piano.(chords).at(-22.db)
```

On a track (chapter 7) an instrument's settings become knobs you can
turn while it plays.

## Effects from the library

An effect goes after a sound.  `then` hands the sound to it:

<!-- check: bars=2 -->
```ruby
bg :keys, L.inst.tine_piano.(chords).at(-25.db).then(&L.fx.hall)
```

The same effects are also plain commands with their presets as names:
`.reverb(:hall)`, `.chorus`, `.tape_echo(:dub)`.  Chapter 6 is about
effects.

## Struck things and booms

Every resonator in the library (bars, bells, bowls, marimbas, glass) is
an instrument too: notes strike it.  (The first line fades out the bass
and keys, to hear it alone.)

<!-- check: bars=2 -->
```ruby
stop :bass, :keys
bg :bells, L.inst.marimba.(seq(C5, E5, G5, C6).n8.loop).at(-16.db)
```

`boom(G1)` is one cinematic boom; `L.inst.boom` lists the kinds.

## Pattern generators

`L.gen` holds patterns that play differently every bar, steered by a few
settings, and the same way every time for the same seed:

<!-- check: bars=2 -->
```ruby
stop :bells, fade: 0
bg :drums, tr909(L.gen.beat.techno(seed: 3, energy: 0.4)).at(-18.db)
```

`L.gen.beat.techno(seed: 4)` is another take of it.  On a track, `energy`
and the other settings become knobs (chapter 7).

## Samples

A Sample is a sound in memory: a file, a bounce of anything you can play,
or a recording.

- `Sample['loop.wav']` reads a file (any format ffmpeg reads).  Loops
  with a tempo in their name or metadata know it (`.bpm`), and
  `.follow` plays them in time at any tempo.
- `bounce(2.bars) { ... }` renders any sound into a Sample.
- `breakbeat(:jungle)` is a synthesized break that comes with mb-sound.

Samples cut into slices and play back as clips (`help :sampler` has the
whole story, `lesson :chop` walks through it):

<!-- check: bars=2 -->
```ruby
stop :drums, fade: 0
brk = breakbeat(:jungle).slices(16)
bg :break, brk.chop(0, 1, 4, 2, 8, 9, 4, 6).loop.sampler(brk).at(-14.db)
```

`chop` takes slice numbers in the order to play them, one per
sixteenth.

SoundFont files (`.sf2`) are instruments too: `sf2('font.sf2', 0)` is
its first program (a GM piano in most fonts), played like any
instrument.  `soundfonts` lists the ones installed on your computer, and
`sf2` takes the name it shows (`help :soundfonts`).

## Saving your own

`save` keeps any sound under a name; it shows up in the library like the
built-in ones.

<!-- check: quiet -->
```ruby
save :fat_bass, 55.hz.saw.unison(3, detune: 0.2).lp4(700, resonance: 0.4).at(-17.db)
```

<!-- check: bars=2 -->
```ruby
stop :break
bg :mine, preset(:fat_bass).until(2.bars)
```

- `save` never overwrites; `save!` replaces, `save :fat_bass, g, bump:
  true` saves `:fat_bass_v2`.
- `save :fat_bass, g, tags: %i[bass dark], about: 'a thick saw bass'`
  helps `find`.
- A track playing a library instrument saves as you tuned it (many do;
  the console says when one can't): `save :warm_reese, :bass` keeps its
  front knobs as the new preset's values (the track plays it from then on), and `save! :clean_reese, :bass` saves
  over the one it plays, on your shelf (the built-in one stays).
- Saves go to your own shelf of presets, which keeps every version (it is
  a git repository).  When you work in a song folder with its own
  `presets/` folder, they go there instead.

## Build your own from one

`ruby` prints a library sound as code that plays by itself:

<!-- check: quiet -->
```ruby
ruby L.inst.house_bass
```

It is a track named `:mine`: a clip, a level, the sound's settings as
`param` lines (they become the track's knobs, `turn :"mine/cutoff", 900`),
and the voice, written out.  Paste it, change two numbers, and run it
again; here the filter starts higher and falls more slowly, and a second
saw joins in:

<!-- check: bars=2 -->
```ruby
track :mine, seq(A1, A1, R, A2, R, A1, C2, R).n16.loop, level: -14.db do |midi|
  cutoff = param :cutoff, (40.0..2000.0).at(350.0), unit: 'Hz'
  fall = param :fall, (0.01..2.0).at(0.3), unit: 's'

  synth(midi, voices: 1) { |v|
    opening = v.env(0.001, fall, 0.08, 0.04, gm: false)
    saws = v.hz.saw + v.hz.transpose(0.1).saw
    saws.lp4(2 ** (opening * 2.5) * cutoff, resonance: 0.3) * v.amp_env(0.002, 0.3, 0.25, 0.04)
  }.softclip(0.7, 0.97)
end
bg :mine
```

When you like it, keep it:

<!-- check: quiet -->
```ruby
save :my_bass, :mine
```

and `track :bass, L.inst.my_bass` plays it anywhere.  Effects print as the
`fx` of that track (`ruby L.fx.hall`), and drum kits with every drum's
settings (`ruby L.kit.tr909`).  A comment says what can't be written out:
a recording, or a voice that is one word.

A preset that plays on a track already can turn into your own code where it
is.  `expand: true` prints the track with its instrument written out: your
clip, effects, and level on its line, the values you turned in its code:

<!-- check: bars=2 -->
```ruby
track :pad, seq([A3, C4, E4], [F3, A3, C4]).n1.loop, L.inst.bamboo_flute, level: -12.db
bg :pad
turn :"pad/breath", 0.8
ruby :pad, expand: true
```

Paste what it prints while the track plays: a held note goes on, and the
knobs and cables stay.  Change a number in the middle, paste it again, and
`undo` steps back, to the preset in the end.

<!-- check: quiet -->
```ruby
stop :pad, fade: 0
```

`help :library` and `help :presets` have the details: shelves, library
files, and saving whole sets.

Next: [effects and buses](06-effects.md).
