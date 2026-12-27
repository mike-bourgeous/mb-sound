# 6. Effects and buses

Echoes, reverbs, chorus, drive, and dynamics go after a sound like any
other step in the chain.  Buses share one effect among many parts, and the
master shapes the whole mix.

## An effect after a sound

Effects are words you add to the end of a sound.  Start with a little
pluck line:

<!-- check: bars=2 -->
```ruby
blip = seq(E5, rest, rest, B4, rest, rest, G4, rest).n8.loop
pluck = blip.tone.triangle.at(-14.db) * blip.amp_env
bg :pluck, pluck
```

A dotted-eighth echo, repeats fading by half:

<!-- check: bars=2 -->
```ruby
bg :pluck, pluck.delay(1.n8.dotted, feedback: 0.5)
```

The note plays, then its echoes; `dry: 0` leaves only the echoes, and
`wet: 0.4` makes them quieter.  (Without `feedback:` there is no echo:
`delay(20.ms)` is the sound itself, 20 ms late.)  Delay times are note
lengths, so they follow the tempo.  A tape echo with
its wobble and darkening repeats, a plate reverb, a chorus:

<!-- check: bars=2 -->
```ruby
bg :pluck, pluck.tape_echo(:dub)
```

<!-- check: bars=2 -->
```ruby
bg :pluck, pluck.reverb(:plate, mix: 0.3)
```

<!-- check: bars=2 -->
```ruby
bg :pluck, pluck.chorus.reverb(:hall, mix: 0.25)
```

Chain as many as you like, in any order: each effect hears what came
before it.

## Some of what there is

- Echoes: `delay`, `ping_pong` (bouncing left and right), `dual_delay`,
  `tape_echo(:reel)` (also `:slapback`, `:dub`), `haas` (a widener).
- Space: `reverb(:hall)` (also `:room`, `:plate`, ...; `L.fx.reverb`
  lists them).  By itself it plays your sound and a reverb as loud, so you
  hear a lot of it; `mix:` says how much you want, from 0 (only your
  sound) to 1 (only the reverb): `reverb(:hall, mix: 0.2)`.
  `convolve('space.wav')` is for a recorded space.  A small room that
  rings like metal: add `shift: 2` to its reverb, the cure.
- Movement: `chorus`, `phaser(:swirl)`, `flanger(:jet)`, `rotary(:whirl)`
  (a spinning speaker), `tremolo`.
- Pitch: `pitch_shift(-5)` (everything stays in tune), `freq_shift(30)`
  (nothing does: metal and bells).
- Color: `softclip` (warm drive), `clip`, `shape_db(:fuzz)`,
  `chebyshev(h2: 0.5)`, `decimate(8000)` and `quantize(6.bits)` for lo-fi.
- Dynamics: `compress`, `limit`, `duck`, `transients(attack: 6.db)`,
  `noise_gate`, `squeeze` (multiband, loud).

`help :effects` and `help :dynamics` have examples of each to try.

## How much effect

Most effects take `mix:` (0 is dry, 1 all effect).  For any effect, or a
chain of them, `blend` mixes it in:

<!-- check: bars=2 -->
```ruby
bg :pluck, pluck.blend(0.3) { |s| s.tape_echo(:dub).reverb(:hall, mix: 1) }
```

## A higher or lower copy

`pitch_shift(7)` plays any sound seven semitones (a fifth) higher, at the
same speed.  Add it to the sound for a second voice that follows along:

<!-- check: bars=2 -->
```ruby
bg :pluck, pluck + pluck.pitch_shift(7).at(-3.db)
```

It takes a whole mix as well as a note, so drums can be tuned:

<!-- check: bars=2 -->
```ruby
bg :drums, tr808(grid(16, kick: 'x...x...x...x...', snare: '....x.......x...').loop).at(-16.db).pitch_shift(-5)
```

Give it something that moves and the pitch moves too: `pitch_shift(-12)` is
an octave down, `pitch_shift(5.hz.lfo.at(-0.3..0.3))` a vibrato for a sound
that has none.

<!-- check: bars=2 -->
```ruby
stop :drums, fade: 0
bg :pluck, pluck.pitch_shift(5.hz.lfo.at(-0.3..0.3))
```

Chords are harder: many notes sound at once, and the usual way of shifting
makes them stutter like short echoes.  `mode: :spectral` moves every partial
on its own.  It is 51 ms late, which a pad hides:

<!-- check: bars=2 -->
```ruby
stop :pluck, fade: 0
pad = (A2.saw + E3.saw + C4.saw).at(-26.db).lp4(1500)
bg :pad, pad.pitch_shift(12, mode: :spectral, mix: 0.4)
```

For a voice, `mode: :voice` does the same and leaves the vowel where it was,
so the singer reaches another note instead of turning into a smaller singer.

## Fewer bits: tones or hiss

`crush` plays a sound with fewer bits, at a lower sample rate.  As a note
fades, the rounding turns into buzzy tones that follow it.  `dither` adds
a little noise first: at 1 the buzz is all hiss, and at 0.5 some of it stays:

<!-- check: bars=2 -->
```ruby
bg :pluck, pluck.crush(bits: 6, dither: 0.5)
```

The hiss stops when the sound does.  `dither` can move too: give it a
knob, or a slow wave like `4.bars.lfo.at(0..1)`.

## Drive and a moving filter

A filter after drive, opened and closed by a slow wave (an LFO) locked to
the tempo, is the classic acid move:

<!-- check: bars=2 -->
```ruby
stop :pad, fade: 0
acid = seq(A1, A1, A2, A1, C2, A1, G1, A1).n16.loop
wobble = 2.bars.lfo.at(300..2500)
bg :acid, (acid.tone.saw * acid.amp_env).softclip.lp4(wobble, resonance: 0.7).at(-16.db)
```

`2.bars.lfo` is a wave that goes around once every two bars;
`.at(300..2500)` sweeps it between those two values.  Chapter 7's knobs
let you move things like this by hand instead.

## Stereo

A sound starts in the middle.  `pan(-0.5)` moves it left (and makes it
stereo), `stereo(left, right)` gives each side its own sound, and
`width(0.6)` narrows a stereo sound.

<!-- check: bars=2 -->
```ruby
stop :acid, fade: 0
bg :pluck, pluck.pan(-0.5).reverb(:room, mix: 0.2)
bg :pad, stereo(220.hz.saw, 220.6.hz.saw).lp4(900).at(-30.db).width(0.8)
```

## Buses: one effect for many parts

A bus is a named place to send sound.  Put one reverb on a bus and send
every part to it at its own level, as on a mixing desk:

<!-- check: bars=2 -->
```ruby
stop :pad, fade: 0
bus(:verb) { |sig| sig.reverb(:hall, mix: 1) }
bg :pluck, pluck, send: { verb: -6.db }
```

The part is still heard by itself; its send sets how much reaches the
reverb.  So the bus plays only the reverb: `mix: 1` (`dry: 0` does the
same).  A plain `reverb(:hall)` passes the dry sound too, and you would
hear the part twice.  That is what you want where a part goes *through* an
effect, or a whole group does (`to:`, chapter 7), not on a send.  Every reverb is as loud as what goes in,
so at -6 dB the hall is about 6 dB under the part, and `:plate` in its place
would be too.  `feed :pluck, :verb, -12.db` changes a
send later, `unfeed :pluck, :verb` takes it out, and `buses` lists them.
`unbus :verb` takes the bus out with everything that feeds it; `undo`
brings it back.

An echo on a bus is the same: `bus(:echo) { |s| s.delay(1.n8.dotted,
feedback: 0.5, dry: 0) }`.  The part you send is already heard by itself, so
without `dry: 0` it would play twice.

Every number in the bus's effects is a knob, named by the bus, the effect,
and the number.  Make the hall ring longer while it plays:

<!-- check: bars=1 -->
```ruby
turn :"verb/reverb/decay", 12
```

`knobs :verb, :all` lists them, `undo` takes the turn back, and the
master's work the same way (`turn :"master/compress/threshold", -20.db`).

## Ducking

Ducking turns a sound down while another plays, the pumping pad under a
kick drum:

<!-- check: bars=2 -->
```ruby
bg :drums, tr808(grid(16, kick: 'x...x...x...x...', hat: '..x...x...x...x.').loop).at(-16.db)
bg :pad, (A2.saw + E3.saw).lp4(900).at(-28.db).duck(:drums, only: :kick, amount: -10.db)
```

`duck(:drums, only: :kick)` listens to the kick of the part named
`:drums`, wherever it plays.

## Sounds that follow a sound's level

`envelope` measures how loud a sound is and gives that as a signal, for
anything to follow.  Here it is the level of some hiss, so the hiss
breathes with the chords:

<!-- check: bars=2 -->
```ruby
stop :pad, fade: 0
stop :drums, fade: 0
clip = seq([C4, Eb4, G4], rest, [Ab3, C4, F4], rest).n4.loop
keys = (clip.tone.triangle * clip.amp_env(0.003, 0.5, 0.2, 0.4)).at(-16.db)
bg :keys, keys + noise.hp1(3000) * keys.envelope(release: 0.3) * 0.3
```

`release:` is how long the level takes to fall: 0.05 follows every note
closely, 1 leaves the hiss hanging in the gaps.  `attack:` is how long it
takes to rise.  The level goes from 0 (silence) to about 1 (as loud as
it gets), so multiply it by what you need.  Here each drum hit opens a
filter, from 150 Hz up:

<!-- check: bars=2 -->
```ruby
stop :keys, fade: 0
beat = tr808(grid(16, kick: 'x...x...x...x...', snare: '....x.......x...').loop).at(-17.db)
bg :beat, beat + (55.hz.saw + 110.hz.saw).at(-22.db).lp4(150 + beat.envelope(release: 0.15) * 10_000)
```

## Sounds that follow a sound's shape

`detect` finds moments in a sound's shape (where it crosses zero, each
peak, each drum hit) and gives each as something to play.  A flip-flop
on a bass's crossings is a square an octave below it, the trick of an
octave pedal:

<!-- check: bars=2 -->
```ruby
stop :beat, fade: 0
bass = seq(E2, E2, G2, E2, A2, E2, D3, B2).n8.loop.then { |c| c.tone.saw.lp4(1400) * c.amp_env * 0.7 }
ev = bass.detect(detect: bass.filter(:lowpass, cutoff: 160, quality: 0.6), hysteresis: 0.02)
bg :bass, (ev.dry + ev.flip.lp4(700) * ev.dry.abs.lp1(25) * 1.3).at(-16.db)
```

Everything `detect` gives comes 50 ms late, so `ev.dry` is the bass
delayed to match.  `ev.peak` strikes a sound on every peak,
`ev.onset(0.2)` gives one hit per drum hit, and `sig.on(:onset) { |e|
kick.play(e) }` plays a sample on each (`help :signal_events`).

The same moments drive a damaged speaker.  `torn_woofer` models a
cone's swing, and its turnarounds, speed, and travel make torn flaps
slap, holes wheeze, a voice coil scrape, and the surround pop on every
big swing.  `wavesets` treats each cycle of a sound as a unit to
repeat, reshape, or rearrange.  Together, a broken speaker:

<!-- check: bars=2 -->
```ruby
stop :bass, fade: 0
sub = seq(A1, R, A1, C2, R, A1, G1, R).n8.loop.then { |c| c.tone.saw.lp4(400) * c.amp_env * 0.5 }
bg :sub, sub.wavesets(average: 4).torn_woofer(:torn_cone, rub: 0.6, misalign: 0.5).at(-12.db)
```

Every part's level is live (`rub: knob(:rub, 0.5)`), `only: :pops`
plays one part alone, and `help :torn_woofer` lists the presets and the
waveset operations.

## The master

Everything ends in the master.  `master { |mix| ... }` puts effects on
the whole mix, and the mastering presets finish a song for a purpose:

- `master { |mix| mix.compress(ratio: 2).limit(ceiling: -1.db) }` glue
  and a limiter of your own.
- `master :club`, `:streaming`, `:vinyl`, `:quiet`: low end in mono,
  glue, a limiter, and a loudness that suits the place (renders reach it;
  live it is a guide).
- `master nil` takes the master effects off.

<!-- check: bars=2 -->
```ruby
master { |mix| mix.compress(ratio: 2).limit(ceiling: -1.db) }
```

<!-- check: quiet -->
```ruby
master nil
outro
```

`help :mastering` has the presets' loudness targets and how to master
like a reference track you love.

Next: [a live set](07-live-set.md): tracks, scenes, song forms, and
knobs.
