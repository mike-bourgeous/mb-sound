# 11. Knobs you can hold

Every number in a track's sound is a knob while it plays.  Turn one from
the console, put it on a fader, let a slow wave or the mod wheel move it,
tie several to one hand, and get back to where you were.

## Turn any number

Two tracks to work on, a pad and a bass:

<!-- check: bars=1 -->
```ruby
track :pad, seq(C3, G3, E3, B2).n1.loop, L.inst.dnb_pad
track :bass, seq(D2, D2, F2, A1).n8.loop, L.inst.house_bass
level :pad, -15.db
level :bass, -15.db
bg :pad
bg :bass
```

`knobs` shows what an instrument puts in front of you, with the range of
each:

<!-- check: quiet -->
```ruby
knobs :bass
```

A knob's name is its track, a slash, and the setting.  `turn` moves it
now, or over some bars:

<!-- check: bars=1 -->
```ruby
turn :"bass/cutoff", 900
```

<!-- check: bars=1 -->
```ruby
turn :"bass/cutoff", 300, over: 2
```

- `knobs :bass, :all` lists the rest: every number inside its filter,
  envelopes, and effects.
- `turn :bass, cutoff: 500, env: 3` turns two at once.
- `undo` puts a turn back.

The same goes for sounds you write yourself: a `lp4(800)` in a track's
block is `:"lead/lp4/cutoff"` (chapter 10).

## Put it on a fader

Type `learn`, then move a knob or a fader on any MIDI controller:

<!-- check: skip needs a MIDI controller -->
```ruby
learn :"bass/cutoff"
```

The console says what it caught, and from then on that fader is the
bass's cutoff.  If the fader stands somewhere else than the knob, nothing
happens until it passes the knob's value, so the sound never jumps; a
motor fader moves there by itself.  `unlearn :"bass/cutoff"` lets it go.

`learn` passes by keys, wheels, and pedals: those are for playing.

## Play over a clip

Arm a track, and your keyboard plays the same synth its clip plays: one
filter, one set of knobs.

<!-- check: skip needs a MIDI keyboard -->
```ruby
arm :pad
```

- On a sound that plays chords, your notes join the clip's.
- On a bass, which plays one note at a time, your hands win: the clip
  steps back while you hold a key and returns at its next note.
- `stop :pad` stops the clip and leaves you the keys.  `disarm :pad`
  takes the keys off.
- With more than one keyboard, name it: `arm :pad, input: 'nanoKEY'`
  (part of its name will do).

## Shape one sound, then go back

`design` opens a track on the sound-design screen (chapter 10) and brings
your keyboard along:

<!-- check: skip opens the sound-design screen -->
```ruby
design :bass
```

Play the bass and turn it, by arrow keys or by fader.  A pad chord you
were holding rings on until you let go.  When you are done:

<!-- check: skip closes the sound-design screen -->
```ruby
design off
```

The screen you had comes back, and your keys are on the pad again.

## Let something else turn it

`wire` runs a cable to a knob.  Here a slow wave moves the pad's cutoff
an octave up and down, around wherever the knob is:

<!-- check: bars=1 -->
```ruby
wire :"pad/cutoff", 0.25.hz.lfo, 1.oct
```

The knob still turns; the wave goes with it.  How far it swings is a knob
of its own, named after the cable:

<!-- check: bars=1 -->
```ruby
turn :"pad/cutoff/lfo.amount", 0.5.oct
```

- `mute :"pad/cutoff/lfo"` rests the cable, `unmute` brings it back.
- `unwire :"pad/cutoff"` takes every cable off that knob.
- `wires` lists the cables.

A cable can come from your playing too.  `:velocity` is how hard each
note is struck, `:modwheel` the wheel on the keyboard, and there are
`:aftertouch`, `:breath`, `:sustain`, `:bend`, and `cc(74)` for any other
controller by number:

<!-- check: bars=1 -->
```ruby
unwire :"pad/cutoff"
wire :"pad/cutoff", :modwheel, 2.oct
```

Push the wheel while you play the pad.

These follow each note, so they reach only what each note has for
itself.  In `:dnb_pad`, `:dnb_sub`, and `:init` every note has its own
filter.  In `:house_bass` and `:acid` all the notes go through one, and
the console answers "no voice reads" that knob.  A slow wave reaches it
all the same, and so does a fader.

## One knob for many

`link` makes one knob that moves others, each across a range of its own.
Written high to low, a range runs backwards: here the bass closes as the
pad opens.

<!-- check: bars=1 -->
```ruby
unwire :"pad/cutoff"
link :bright, "pad/cutoff" => 400.hz..6000.hz, "bass/cutoff" => 1800.hz..150.hz
```

<!-- check: bars=1 -->
```ruby
turn :bright, 1, over: 4
```

- `:bright` goes from 0 to 1.  It starts where the first one in the list
  is, and the others move to match, so put the sound you don't want to
  disturb first.
- It is a knob like any other: `learn :bright` puts both filters under
  one finger, and `wire :bright, 0.1.hz.lfo, 0.3` moves both.
- Turn one of the others by its own name and it leaves the link; `undo`
  puts it back.
- `links` lists them.

## Remember a section

`snap` remembers knobs, and `recall` goes back to them.  Give it a part of
a sound, and only that part goes back:

<!-- check: bars=1 -->
```ruby
snap :"pad/lp4", :smooth
turn :"pad/lp4/resonance", 0.6
```

<!-- check: bars=1 -->
```ruby
recall :smooth, over: 1
```

- `"pad/lp4"` is the pad's filter.  `snap :pad, :soft` remembers the
  whole pad, `snap :verse` every knob there is.
- A knob that follows a link stays with its link.
- `snaps` lists them.

## Sends are cables too

A send to a bus (chapter 6) has a name, `:"pad>echo"`, and that name is a
knob:

<!-- check: bars=1 -->
```ruby
bus(:echo) { |s| s.delay(1.n8.dotted, feedback: 0.5) }
feed :pad, :echo, -9.db
```

<!-- check: bars=1 -->
```ruby
turn :"pad>echo", -3.db, over: 2
```

So everything above works on it: `learn :"pad>echo"`, or a wave that
swells it.  And one bus can feed another, here the echoes into a hall:

<!-- check: bars=1 -->
```ruby
bus(:hall) { |s| s.reverb(:hall, mix: 1) }
feed :echo, :hall, -6.db
wire :"pad>echo", 0.5.hz.lfo, 0.3
```

- `mute :"pad>echo"` lets nothing more in; what is in there rings out.
- `unfeed :pad, :echo` takes the send out, `unfeed :pad` all of the pad's.
- `unbus :echo` takes the whole bus out, with everything that feeds it.

## Try another instrument, and come back

Each instrument has its own knobs.  Give the bass another one and the
clip plays on, with the new sound from the next bar:

<!-- check: bars=1 -->
```ruby
track :bass, L.inst.dnb_sub
```

Until that bar, your faders stay on the sound you hear, and a line you
type is for the one coming.  Not better?  `undo` brings the old one back
as you left it, with its knobs, cables, and links:

<!-- check: bars=1 -->
```ruby
undo
```

## Is it better?

`compare` plays a sound the way it came, without your turns and cables,
until you type it again:

<!-- check: bars=1 -->
```ruby
turn :"bass/env", 4
compare :bass
```

<!-- check: bars=1 -->
```ruby
compare :bass
```

- `revert :bass` gives up your changes for good (`undo` has them back).
- `update! :bass` makes them the sound's own: what `compare` and `revert`
  go back to from now on.
- `ruby :bass` prints the track as code, your numbers in it.

## Save it, and what comes back

<!-- check: quiet -->
```ruby
save :evening, set
```

Next time, or after `clear_set`, `preset` loads it and `play` starts
what was playing:

<!-- check: bars=1 -->
```ruby
clear_set
preset :evening
play
```

- What comes back: the tracks and their clips, every knob where you left
  it, the links and cables (a muted one still muted), the buses and
  sends, and the faders you taught with `learn`.
- What doesn't: `snap`s, the `undo` history, and a track's own `mute`.
  A change still waiting for its bar isn't in the file either, so save
  after it lands.
- `save :my_pad, :pad` keeps just the pad, as an instrument for any set
  (chapter 5).  A few, `:house_bass` among them, can't be saved alone
  yet: the console says so, and the set keeps their numbers.

<!-- check: quiet -->
```ruby
outro
```

## Where next

- `help :knobs`, `help :wire`, and `help :buses` have every option.
- `help` and `help.topics` for everything else: wavetables, granular
  clouds and stretches, generative music, MIDI, tracker modules, analysis.
- `lesson` for the guided lessons.
- `demo` loads a whole example set to take apart: `tracks`, `scenes`,
  `go :groove`, `play_form demo.form`.
