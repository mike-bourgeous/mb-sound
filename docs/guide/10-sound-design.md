# 10. Sound design

Build a synth voice from oscillators, filters, and envelopes, put its
numbers on knobs, open it on the sound-design screen to shape it by ear,
and keep it in your library as an instrument.  `lesson :design` is a
guided tour of the screen.

## A voice in code

A synth voice is a sound built for one note.  `v.hz` is the note's
pitch, `v.amp_env` its loudness over time, `v.velocity` how hard it was
played.  Layer oscillators, filter them, and shape them:

<!-- check: bars=2 -->
```ruby
riff = seq(A3, C4, E4, G4, A4.n4, E4.n4).n8.loop
track(:lead) { |c|
  c.synth(voices: 4) { |v|
    (v.hz.saw + v.hz.transpose(12).square.at(0.3))
      .lp4(400 + v.env(0.002, 0.3, 0.1, 0.3) * 3000, resonance: 0.4) * v.amp_env(0.005, 0.3, 0.5, 0.4)
  }.at(-12.db)
}
bg :lead, riff
```

The filter's cutoff here is 400 Hz plus a second envelope (`v.env`)
that opens it to 3400 Hz at each note and closes in 0.3 seconds: the
bright start of a pluck.

Things to put in a voice:

- Oscillators: `saw`, `square`, `triangle`, `sine`, `pulse`; `noise`;
  `unison(5, detune: 0.2)` for width; `wavetable(...)` for shapes that
  morph (`help :wavetables`).
- FM: `v.hz.fm(v.hz.transpose(19).at(400))` (a sine changing another's
  pitch makes bells and electric pianos).
- Filters: `lp4` (warm four-pole), `diode` (squelchy, a 303's),
  `filter(:highpass, cutoff: 200)`, `formant(:a, :o)` (vowels).
- Drive: `softclip`, `shape_db(:fuzz)`.
- Movement: `4.hz.lfo.at(-0.1..0.1)` is a slow wave you can add to a
  pitch or a cutoff; `v.mod` is the keyboard's mod wheel.

## Drawing a curve

A curve is drawn by its points, each an x and the value there.  `.lfo`
plays one again and again, here in frequencies for the filter and once a
bar:

<!-- check: bars=2 -->
```ruby
wob = Curve[0 => 200.hz, 0.2 => 3000.hz, 0.6 => 600.hz, 1 => 200.hz]
bg :lead, A1.saw.at(-16.db).lp4(wob.lfo(1.bar), resonance: 0.4)
```

`plot wob` shows it.  Between the points it goes straight.  Add `curve:
:through` after them for a smooth line through every one, or `curve:
:hold` for steps, which on a filter is the pattern-controlled filter of
a lot of techno.  A shape in a point is for the way from there to the next:
`0.2 => [3000.hz, :hold]`.

The x can have units too, and then the curve says itself how long it is:

<!-- check: bars=2 -->
```ruby
wob = Curve[0 => 200.hz, 1.beat => [3000.hz, :fast], 3.beats => [600.hz, :hold], 1.bar => 200.hz]
bg :lead, A1.saw.at(-16.db).lp4(wob.lfo, resonance: 0.4)
```

Read fast enough, a curve is a sound.  `wavetable` plays it as one cycle
of an oscillator:

<!-- check: bars=1 -->
```ruby
wave = Curve[0 => 0, 0.1 => 1, 0.4 => -0.4, 0.6 => 0.7, 0.8 => -1, curve: :through]
bg :lead, A1.wavetable(wave).at(-16.db)
```

While it plays, every point is a knob, counted from 1: its height, and
how it goes on to the next point (`joint`: 0 holds it, 0.5 is a straight
line, 1 is smooth).  Turn them by name, or `design :lead` and find them
under SOURCE; on a control surface the eight faders are the wave:

<!-- check: bars=2 -->
```ruby
wave = Curve[0 => 0.1, 0.125 => 0.9, 0.25 => 0.5, 0.375 => 0.7, 0.5 => -0.6, 0.625 => -0.2, 0.75 => -0.9, 0.875 => -0.4]
track(:lead) { |c| c.synth(voices: 2) { |v| v.hz.wavetable(wave).at(-16.db) * v.amp_env } }
bg :lead, seq(A1, A1, A2, A1).n8.loop
turn :"lead/wave/3", 0 => 0.5, 1.bar => -0.9
turn :"lead/wave/3/joint", 1
```

The same kind of curve says how much a setting follows the keys, its x
in notes.  This filter closes quickly below C4 and barely opens above:

<!-- check: bars=2 -->
```ruby
track(:lead) { |c|
  c.synth(voices: 4) { |v|
    v.hz.saw.at(-15.db).lp4(v.keytrack.around(1200.hz, 2.oct, curve: Curve[C2 => -1, C4 => 0, C6 => 0.2])) * v.amp_env
  }
}
bg :lead, seq(A1, A2, A3, A4, A5, A4, A3, A2).n8.loop
```

If you give a curve to something that can't read its units, the console
says so, and shows the same line with `.fit`, which stretches the curve
over what is there.  A sweep of eight bars can be under your hand:

<!-- check: bars=1 -->
```ruby
knob :scrub, 0.3
open = Curve[0 => 200.hz, 8.bars => 6000.hz]
bg :lead, A1.saw.at(-16.db).lp4(knob(:scrub).aease(open.fit))
```

`help :curves` has more: jumps, tremolos, and distortion you draw.

## How notes meet

A bass or a lead plays one note at a time, and what happens between two
notes is half its character.  There are two cases.  With a gap, however
small, the new note is *struck*: its envelopes start again.  With no gap
it is *legato*: they go on, and a `glide` slides to the new pitch.

A clip's notes sound for 0.99 of their length, so a plain line strikes
every note.  `legato(1)` joins them, and `~` slides from one note to the
next:

<!-- check: bars=2 -->
```ruby
line = seq(A1, A1, C2, G1).n8.loop
track(:bass, line) { |c|
  c.synth(voices: 1) { |v| v.hz.glide(60.ms).saw.lp4(500 + v.env(0.002, 0.2, 0.2, 0.1) * 2000) * v.amp_env(0.003, 0.3, 0.6, 0.05) }.at(-12.db)
}
stop :lead
bg :bass
```

<!-- check: bars=1 -->
```ruby
turn :"bass/legato", 1          # one long note that slides
turn :"bass/legato", 0.4        # short
turn :"bass/glide/retrigger", 0 # now it slides to every note, gap or not
```

Each part says for itself what it does.  `retrigger:` is for struck
notes: an envelope starts from where it is (0) or from zero (1), a glide
slides (0) or jumps (1), and `.saw.retrigger` starts the wave over
too.  That puts a click on each note, the knock some basses want.
`legato: false` has a part treat joined notes as struck.  An acid line is
from zero at each: `v.hz.glide(60.ms).saw * v.amp_env(0.003, 0.4, 0.3, 0.05,
retrigger: 1)`.  With a sustain of 0 instead of 0.3 a joined
line is one note that dies away: `.legato(false)` on that envelope plucks
every note.  `c.synth(voices: 1, legato: false)` says it for all of them,
as the library's house bass does, and is one knob:
`turn :"bass/synth/legato", true`.

An echo is a note too, and in one voice it runs into the next ones, so
a pluck dies away under it.  `.legato(false)` on its envelope, or
`synth(voices: 1, retrigger: :string)`, whose strikes always sound,
brings the echoes out.

Go far past 1 and each note is still held when the next ones start.
Give that to an arpeggiator, and the line plays its own chords:

<!-- check: bars=2 -->
```ruby
line = seq(C3, G3, Eb3, Bb3).n4.loop
track(:arp, line.arp(:up, 16, gate: 0.6)) { |c|
  c.synth(voices: 6) { |v| v.hz.saw.lp4(1400) * v.amp_env(0.002, 0.15, 0.4, 0.1) }.at(-12.db)
}
stop :bass
bg :arp
```

<!-- check: bars=2 -->
```ruby
turn :"arp/legato", 3           # a chord of the last three notes, one new each beat
turn :"arp/legato", 4           # all four
turn :"arp/legato", 8.bars.lfo.at(0.5..4)
```

Back to the first line:

<!-- check: bars=2 -->
```ruby
stop :arp
bg :lead, riff
```

## Seeing inside a sound

`draw(waves: true)` draws a sound as its modules, each one a scope, all
showing the same moment:

<!-- check: quiet -->
```ruby
110.hz.fm(220.hz.sine.at(500)).draw(waves: true)
```

The sine on the left swings the pitch of the oscillator on the right by
500 Hz each way, and you can see where the wave bunches up and where it
turns around.  An instrument works too; give it a note to play:

<!-- check: quiet -->
```ruby
bass = L.inst.house_bass.(seq(A1).n1).draw(waves: true)
bass.near(:lp4)         # the filter, what feeds it, and what it feeds
bass.near(:lp4).right   # one box further along the cable
bass.lens(:lp4)         # the filter alone, large
```

A filter shows what went in, dim, behind what came out, with its curve
below: the dotted line is its cutoff now, the bar how far the envelope
moves it.  Slow signals show the whole note instead.  Lenses are best on
distortion, where you see the wave go into the curve and come out bent:

<!-- check: quiet -->
```ruby
110.hz.sine.at(4).softclip(0.25, 1).draw(waves: true).lens
```

A wave drawn in red goes over full scale at the output.  The picture
comes from a copy of the sound, so drawing never disturbs what plays.  On
the sound-design screen below, `ui.show :wiring` keeps it open beside the
voice.

## Knobs on a voice

Every number a track gives a filter or an envelope is a knob already,
named by its place (more below).  Make one yourself to give it a short
name and a range, or to use it in several places:

<!-- check: bars=2 -->
```ruby
knob :bright, (300.hz..6000.hz).at(1200.hz)
knob :reso, 0.4
track(:lead) { |c|
  c.synth(voices: 4) { |v|
    (v.hz.saw + v.hz.transpose(12).square.at(0.3))
      .lp4(knob(:bright), resonance: knob(:reso)) * v.amp_env(0.005, 0.3, 0.5, 0.4)
  }.at(-12.db)
}
```

<!-- check: bars=2 -->
```ruby
turn :bright, 4000, over: 2.bars
```

`learn :bright` puts it on a MIDI controller: move a knob on your
keyboard and it follows.

## The sound-design screen

<!-- check: skip opens the sound-design screen -->
```ruby
design :lead
```

`design :lead` opens the track on the sound-design screen: the voice laid
out in sections like a synth's front panel (SOURCE, FILTER, AMP, MOD,
FX), a preview of the part you picked (a filter's curve, an envelope's
shape), the voice's code, and one rendered note.  The track keeps playing
while you work.

- `s` `f` `a` `o` `x` jump to a section; Up and Down step through every
  setting; Left and Right turn it (Shift for fine steps).
- Enter types a value, `0` puts back the default, `m` learns a MIDI
  controller.
- A number the code gives a filter or an envelope is a knob already
  (every track's are: `knobs :lead, :all` lists them).  Another number
  written in the code (not a knob yet) shows dim; Left and Right make it
  a knob and turn it, the same sound until you move it.
- `P` shows only the knobs, side by side, like a front panel.
- `design off` puts the screen back.

With nothing else playing and no clip on the track, it plays a phrase for
its sound: held chords for a pad, a line for a bass, a figure for a pluck.
The first note you play stops it.

If a MIDI keyboard is armed (`arm :pad`, chapter 7), it follows you:
`design :bass` puts its keys on the bass, and `design off` gives them back
to the pad.  A chord you are holding rings on where you played it until
you let go.  Any other keyboard stays on its track, so you can play along
on one while you shape another sound.  `design :bass, keys: 'nanoKEY'`
moves that keyboard instead, and `design :bass, keys: false` moves none.
With a keyboard armed on the bass itself, `design :bass` leaves its clip
to you: `bg :bass` starts it.

Every turn is a console line: you can undo it, and it lands in your take.

`design :bass, L.inst.house_bass, riff` makes a track from a library
instrument and opens it, and `design :pad` with a name that isn't a track
yet starts from a blank voice: two morphing oscillators, FM, sync, a
filter, every number already a knob.  In the
screen, NAV `l` opens the library: `/` searches, `a` auditions, Enter
loads an instrument or effect into the track.

## Turning a number you wrote

Every number in a track's sound is a knob, named by where it is.  Three
detuned saws, each with a filter of its own:

<!-- check: bars=1 -->
```ruby
track :wide, riff do |c|
  synth(c, voices: 4) { |v|
    v.hz.unison(3, detune: 0.2) { |p, i| p.saw.lp4(600 + i * 300) }.at(-16.db) * v.amp_env(0.01, 0.3, 0.5, 0.4)
  }
end
bg :wide
turn :"wide/lp4[1]/cutoff", 2000       # one of the three
turn :"wide/unison/lp4/cutoff", 1200   # all of them, keeping their distance
```

`knobs :wide, :all` lists them.  When it sounds right, `ruby :wide` prints
the code with your numbers in it.

<!-- check: quiet -->
```ruby
stop :wide, fade: 0
```

## Keeping a voice as an instrument

An instrument is a rack that turns notes into sound.  Name it, and save
it to your library:

<!-- check: quiet -->
```ruby
irack :glass_lead do |notes|
  knob :bright, (300.hz..6000.hz).at(1500.hz)
  notes.synth(voices: 4) { |v|
    (v.hz.saw + v.hz.transpose(12).square.at(0.3)).lp4(knob(:bright), resonance: 0.4) * v.amp_env(0.01, 0.3, 0.5, 0.4)
  }.at(-12.db)
end
save :glass_lead, rack(:glass_lead)
```

From now on it is in the library, in this console and the next:

<!-- check: bars=2 -->
```ruby
stop :lead, fade: 0
track :glass, :glass_lead
bg :glass, riff
```

<!-- check: quiet -->
```ruby
help L.inst.glass_lead
```

describes it like the built-in ones, and
`turn :"glass_lead/bright", 3000` turns its knob.

## Matching a sound by ear

The tuner helps you get close to a sound you have a recording of:

<!-- check: skip opens the tuner screen -->
```ruby
tuner 'my_references/'
```

Pick a reference (a listens to it), pick a starting voice (the library,
a blank sine, the init voice), and you are on the sound-design screen with
the reference one key away: `b` flips between your sound and the
reference at matched loudness, so you compare by ear.  `S` saves your
knobs, and `refine` lets the computer nudge your settings toward the
reference while you keep playing.  `help :hand_tune` describes every
step.

Next: [knobs you can turn](11-knobs.md): faders, cables, links, and
snapshots for every number you just heard.
