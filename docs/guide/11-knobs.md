# 11. Knobs you can turn

Nearly every number in a track's sound is a knob while it plays: its
filters, envelopes, levels, and effects.  Turn one from the console, put it on a fader, let a slow wave or the mod wheel move it,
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

<!-- check: quiet -->
```ruby
turn :"bass/cutoff", 300, over: 2
```

- `knobs :bass, :all` lists the rest: every number inside its filter,
  envelopes, and effects.
- `knobs :attack` finds knobs by part of a name, in every sound;
  `knobs /attack|release/` takes a Regexp.
- `turn :bass, cutoff: 500, env: 3` turns two at once.
- `turn :"bass/cutoff", 0.2.hz.lfo.at(200..2000)` lets an LFO turn it;
  a number takes the LFO off again.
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
motor fader on a surface you connected (`surface 'BCF2000'`) moves there
by itself.  `unlearn :"bass/cutoff"` lets it go.

`learn` waits half a minute.  It passes by keys, the pitch wheel, and
aftertouch, but on a keyboard mb-sound doesn't know it takes a mod wheel
or a pedal like any other control, so touch only the one you mean.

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

<!-- check: quiet -->
```ruby
wire :"pad/cutoff", 0.25.hz.lfo, 1.oct
```

The knob still turns; the wave goes with it.  How far it swings is a knob
of its own, named after the cable:

<!-- check: quiet -->
```ruby
turn :"pad/cutoff/lfo.amount", 0.5.oct
```

- `mute :"pad/cutoff/lfo"` rests the cable, `unmute` brings it back.
- `unwire :"pad/cutoff"` takes every cable off that knob.
- `wires` lists the cables.

A cable can come from your playing too.  `:velocity` is how hard each
note is struck, `:modwheel` the wheel on the keyboard, and there are
`:key` (higher notes further), `:gate` (while a key is down), `:aftertouch`, `:breath`, `:sustain`, `:bend`, and `cc(74)` for any other
controller by number:

<!-- check: quiet -->
```ruby
unwire :"pad/cutoff"
wire :"pad/cutoff", :modwheel, 2.oct
```

Push the wheel while you play the pad.

Where every note has a filter of its own, as in `:dnb_pad`, each follows
its own velocity, and a chord's soft notes stay dark beside the hard ones.
Where all the notes go through one filter, that follows the newest note,
and letting a key go changes nothing.  Only a drum kit and a bus take none
of these; a slow wave reaches them all the same, and so does a fader.

## Play a rhythm into a knob

Any clip can move a knob.  `.env` opens on each of its notes, as an
envelope does on a synth: here five hits spread over sixteen steps, each
opening the pad's filter and letting it fall shut.

<!-- check: bars=1 -->
```ruby
unwire :"pad/cutoff"
turn :"pad/cutoff", 500
pulse = euclid(5, 16).loop.env(0, 0.12, 0, 0.05)
wire :"pad/cutoff", pulse, 3.oct
```

- `euclid(5, 16, rotate: 2)` starts the same rhythm two steps on.
- A `grid` or a `seq` works as well, and louder notes open it further:
  `grid(16, 'X..3..x.').loop.env(0, 0.12, 0, 0.05)`.
- The four numbers are attack, decay, sustain, and release, as for any
  envelope (chapter 1).

In a sound of your own, `around` does what `wire` does: it starts at the
number you give and goes up from there.  Times the sound itself, the same
rhythm is a gate:

<!-- check: bars=1 -->
```ruby
bg :stab, A2.saw.lp4(pulse.around(200.hz, 4.oct)).at(-16.db) * pulse
```

- `.at(200..4000)` is for waves that swing both ways, like an `lfo`.  An
  envelope would rest in the middle, at 2100, and never close.
- For a hard chop, multiply by
  `euclid(5, 16).loop.gate.smooth(5.ms)` instead.

Now two rhythms against each other: five on the pad's filter still, and
three on its loudness.

<!-- check: bars=1 -->
```ruby
stop :stab, fade: 0
fx :pad, ->(s) { s * euclid(3, 8).loop.env(0, 0.2, 0, 0.05) }
```

And back to a plain pad:

<!-- check: quiet -->
```ruby
fx :pad, nil
unwire :"pad/cutoff"
turn :"pad/cutoff", 2600
```

## One knob for many

`link` makes one knob that moves others, each across a range of its own.
Written high to low, a range runs backwards: here the bass closes as the
pad opens.

<!-- check: bars=1 -->
```ruby
link :bright, "pad/cutoff" => 400.hz..6000.hz, "bass/cutoff" => 1800.hz..150.hz
```

<!-- check: quiet -->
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

<!-- check: quiet -->
```ruby
recall :smooth, over: 1
```

- `"pad/lp4"` is the pad's filter.  `snap :pad, :soft` remembers all
  the pad's own knobs (not its sends), `snap :verse` every knob there is.
- A knob that follows a link stays with its link.
- `snaps` lists them.

## More voices, or fewer

How many notes a sound plays at once is a knob too, while it plays:

<!-- check: bars=1 -->
```ruby
turn :"pad/voices", 12
```

<!-- check: quiet -->
```ruby
undo
```

- What sounds goes on; the new voices wait for the next notes.
- With fewer voices than you hold, the oldest notes stop.
- A bass or a lead that plays one note at a time has no such knob: type
  its line again with the `voices:` you want.

## Sends are cables too

A send to a bus (chapter 6) has a name, `:"pad>echo"`, and that name is a
knob:

<!-- check: quiet -->
```ruby
bus(:echo) { |s| s.delay(1.n8.dotted, feedback: 0.5, dry: 0) }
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
feed :echo, :hall, -12.db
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

<!-- check: quiet -->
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

<!-- check: quiet -->
```ruby
compare :bass
```

And when you typed the line itself again, or put an effect on, was it
better before?  `compare` with `:before` plays the bass as it was then, in
the same place of the clip, and again as it is after:

<!-- check: bars=2 -->
```ruby
fx :bass, ->(sig) { sig.phaser }
```

<!-- check: bars=1 -->
```ruby
compare :bass, :before
```

<!-- check: bars=1 -->
```ruby
compare :bass, :before
```

Turn what you like on each: it stays with it.  The louder one often seems
the better one, so the line says which it is once you have heard both, and
`match: true` plays them alike while you compare.  The one you hear is the
one you have; `undo` brings the other one back.

- `revert :bass` gives up your changes for good (`undo` has them back).
- `update! :bass` makes them the sound's own: what `compare` and `revert`
  go back to from now on.  (A knob that follows a link keeps its old
  number there.)
- `ruby :bass` prints the track as code, your numbers in it.

## Save it, and what comes back

<!-- check: quiet -->
```ruby
save :evening, set
```

(`save! :evening, set` saves over it.)  Next time, or after `clear_set`,
`preset` loads it and `play` starts what was playing.  `clear_set` waits
for you to take your hands off, so `disarm` comes first:

<!-- check: bars=1 -->
```ruby
disarm
clear_set
preset :evening
play
```

- What comes back: the tracks and their clips, every knob where you left
  it, the links and cables (a muted one still muted), the buses and
  sends, the `snap`s, and the faders you taught with `learn`.  A keyboard
  that isn't plugged in yet joins when it is.
- What doesn't: the `undo` history, a track's own `mute` or
  `solo`, and which track is armed.  A change still waiting for its bar
  isn't in the file either, and a slow turn is saved where it has got to,
  so save after they land.
- `save :my_pad, :pad` keeps the pad with its front knobs, the ones
  `knobs :pad` shows, as an instrument for any set (chapter 5).  Numbers
  further inside and cables stay with the set; the console names them.
- Some can't be saved alone yet: `:house_bass`, `:acid`, the 808s, the
  bells and bars, and sounds you wrote in a track's block.  The console
  says so, and the set keeps their numbers.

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
