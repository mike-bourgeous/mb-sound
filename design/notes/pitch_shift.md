# Pitch shifting

<!-- summary -->
`sig.pitch_shift(semitones, mix:, window: 0.05, mode: :splice)` (`GraphNode::PitchShifter`, kernel `FastDelay.pitch_shift` in `include/mb_pitch_shift.h`, exact Ruby mirror `PitchShifter::RubyKernel`) moves any sound's pitch and keeps its length: one delay tap read at the shift's speed that jumps, up to a window, where the waveform matches.  Attacks play once, 12 ms (`#latency`) late, at any shift; at rest at 0 the output is the input that much later, bit for bit; a bundle's channels jump together (`PitchShifter::Link`).  Buffer-size invariant.  A plan boundary; not a loop op yet.
<!-- /summary -->

## Quick reference

- `lead + lead.pitch_shift(7)` (the lead on time), `pitch_shift(7, mix: 0.5)` (both 12 ms late, hits together), `beat.pitch_shift(-5)`, `pad.pitch_shift(channels(-0.1, 0.1))`, `sig.pitch_shift(5.hz.lfo.at(-0.3..0.3))`.
- Knobs in a track: `turn :"lead/pitch_shift/semitones", 7`, `turn :"lead/pitch_shift/mix", 0.5` (one for both sides of a stereo track).
- `window: 0.05` (0.01..0.1 s, or a length): longer for low chords, shorter to trail the input less.
- Specs: `spec/lib/mb/sound/graph_node/pitch_shifter_spec.rb`; `node.link[:jumps]`, `node.link[:attacks]` say what it did.

## Intent

One word that shifts the pitch of anything (a lead, chords, drums, later the sound inside a loop), played live.  What must stay true for the person playing it:

- The interval typed is the interval heard, at every note.
- A hit plays once, and always equally late.
- It can move while it plays, through 0, without a click, and renders the same at any buffer size.
- At 0 it changes nothing but the time.
- It never gets loud by itself.

## Current design

**The tap.**  A shift by a ratio r reads the input r times as fast, so the tap's delay shrinks (up) or grows (down) by r - 1 a sample.  Near its limit it jumps by the lag whose waveform matches best and crossfades: within a crossfade of the newest input going up, a window behind going down.  Between jumps the sound is the input read at another speed, so its partials are exact; how good a jump is depends on how nearly the sound repeats within the window.  50 ms holds two periods of a low fifth (55 and 83 Hz).

It doesn't wait for its limit.  From 0.4 of a window before it, the tap looks for a match now and then (at most 16 times) and takes the first good one: 0.98 alike at first, 0.93 near the end, and 0.8 over the 36 ms before, which hold two pulses of a low tone (between its pulses any two places look alike).  So it comes to a change of note with room to ride through the glide, where nothing matches.  Waiting for the limit put 2 or 3 forced jumps into the glide; one by half a period cancelled the fundamental for 20 ms, which was heard as a blip.  An early jump never puts the tap further behind than a late one could.

**The match.**  First on a copy lowpassed and decimated to about 12 kHz, as 11-bit whole numbers (their sums are exact, so C and Ruby choose the same lag, and compilers make vectors of them), over 12 ms; then at the full rate over 8 ms around the winner (both stretches reach into what the crossfade will play, as far as it has come in), with a parabola between samples.  The first score is twice the product over the summed energies less half their difference, so it wants the same level as well as the same shape: with the plain correlation a jump back from the silence after a hit landed in the hit's tail.  The lowpassed copy can't hear a hat, so a different amount of edge (the slope's energy over the same 12 ms) counts against a match too: without that, jumps back over a bass landed in the last hat and played it again.  Ties go to the longer jump.

**The crossfade** is 8 ms (less for a small window or a big shift up), its gains divided by the level the mix of two sounds this alike would have, so neither like nor unlike places dip.  It hurries if the old tap would run out of input or reach a new attack, or an attack needs a place.  It adds at most 3 dB, where the places don't match; reading between samples adds a little to a peak besides (about 2 dB on a square).

**Attacks** play 12 ms after they came in.  Just before one is due (3 ms of crossfade and its first moment) the tap jumps to where it then plays on time, by the shift of that moment, so a shift that moves in between doesn't matter.  Until then the tap keeps clear of it: one that would run into it early jumps to that place at once, or, where that would play the last hit again, back into what came since.  No jump lands before a hit that has played or passes one that hasn't.  Going down, the tap never trails so little that a hit coming now couldn't wait.  Two hits can wait at once.

**What an attack is.**  A level (or the slope's level, which hears a hat over a bass drum) over 6 dB above what it was 2-10 ms ago.  Under a sound that goes on, the slope must also beat what it held (falling away with 18 ms), or the beating of a low chord would count.  It is watched for 1.5 ms, then compared with the rises before it, all of which are noted: if two of them had the same slope over 3 ms, in shape and level, and as much edge, it is a pulse of a low tone, and a low saw stays one sound.  Each earlier place is tried at the rise noted there and as far from it as this rise is from the newest one, since what is noted of a pulse isn't always the same swing.  How far back to look is the choice between bass and rolls, since copies of one hat 27 ms apart *are* a 37 Hz tone.  Bass wins: 84 ms (tones down to 24 Hz), and 110 ms for a dull sound, since a low fifth beats at half its lower note.  So one sample repeated less than 42 ms apart (55 if dull) shifts as a tone: the roll itself speeds up or slows down.  Looking back only 50 ms where the level leaps kept those rolls and was tried: resonant, highpassed, and burst-like basses under about 60 Hz then kept their old pitch, note by note.  A rise less than 12.5 ms after an attack is that sound still growing: each pulse of a note that swells in leaps in level, and a second attack there jumped the tap to a place that didn't match.  An attack that hardly moves the level (the hat) may play up to 3 ms off, where the louder sound matches best.  Sounds without an attack trail the input by up to a window.

**At 0** the tap doesn't move.  Having rested there 20 ms it goes home, to 12 ms, by one 30 ms crossfade: at once if the two places are alike, else within a quarter second.  From then on the output is the input.  A number 0 starts there.

**mix:** crossfades linearly with the input delayed by the latency, so hits stay single and 0 semitones is transparent at any mix; `lead + lead.pitch_shift(7)` leaves the lead on time.  `blend` lines up through `#latency` too.

**Reading** is the delay lines' windowed sinc (`DelayLine::SINC_KERNEL`), its cutoff falling as the speed rises, so shifting up doesn't alias (to 24 semitones, the limit); with too little input ahead for the wider sinc (a leap from a small shift to a big one) it uses a narrower one, since moving the tap would click.  The loop is this kernel's own: `mb_delay_interp.h`'s divides once per tap to wrap its ring.

**Channels.**  `PitchShifter` is one node per channel (so each is a declared node with its input, and a track's two sides share one knob as a stereo filter's do); a `Link` they share runs the kernel for all when the first is read.  The attack detector and the match sum over the channels.  Per-channel amounts make separate shifters.

**Rebuilds and sleep.**  The link's rings and state move to a rebuilt shifter with the same channels, window, and rate (`carry: :adopt`).  A voice holding one may sleep once the taps can reach only silence (-90 dB).  When the input ends, the tap plays out what it holds at the same speed, the last 12 ms in one piece.

## Measurements

- 101 library instruments on one phrase (A3 to G4, 4 s, mono) against the input read at the shift's speed, 21 ms spectra at the best delay; a blip is a frame over a quarter off, weighted by level.  Before and after early jumps, blips at +12 / +7 / +1 / -5 / -12: 1045 / 282 / 80 / 117 / 204 and 807 / 174 / 63 / 77 / 184.  At +24 there is hardly any input in hand: 3487 and 3375.  CPU for one mono shifter at +7, Ruby included, on the same sounds: 1.4-1.6% and 2.0% of real time.
48 kHz, `pitch_shifter_spec.rb` or the study's signals (branch research-pitch-shift, `research/pitch-shift/measure.rb`); junk is the energy off the wanted partials.

- Sines from 62 Hz to 2.2 kHz at +12, +7, +4, -5, -12: median -87 to -99 dB, worst -73; at 3-8 kHz -73 or better (-36 with the study's cubic reads).
- Three saws a chord: -9 to -17 dB; a low fifth -23 to -31 with the 50 ms window, -3 or worse with 25 ms.
- Hits over a tone, 16 at each shift: 11.75-12.0 ms late, none doubled.  After a 5 ms burst in silence, a scrap of its tail comes back at -17 dB or less an octave up, -8 dB two octaves up.
- Rolls in silence: 60 noise strokes 20 to 60 ms apart, levels over 9 dB, times jittered 10%, -24 to +12: each once.  One sample repeated: each once from 45 ms on; the 909's closed hat at 1/32 (140 bpm, 54 ms) each once, -12 to +12, and at 1/48 (36 ms) 45 hits become 23 at -12 and 88 at +12.  Flams of 15 ms and more: both strokes on time, -24 to +12.
- Hats over a saw bass (55, 82, 110 Hz, lowpassed at 600 Hz, louder than the hats), 1/16 at 120 bpm: all heard, within 4 ms; at +7 a few come again.  Strokes 45 ms apart over a loud 137 Hz tone: 51 of 60 seen.  A drum mix under a 55 Hz saw louder than it is worse: of a 909 beat's 1/16 steps 5 of 20 go unseen at 100 bpm and 15 of 34 at 172, and trail (over nothing, or a sine, none).
- An 808 kick on 1/8 notes at 120 bpm still rings when it is struck again: 5 of 8 go unseen, and their clicks come 22-39 ms late going down, 5 ms early going up.  Four on the floor, and the 909's kick, are on time.
- One hit at 150 places in the splice cycle, +2 to +24: nothing of it before its time over -50 dB.
- Steady tones shifted for 2 s (saws, squares, and pulses from 27 to 220 Hz; saws and squares through resonant, diode, and highpass filters at every note from A0 to G3; bursts of a higher sine): 1 to 4 attacks seen, the first pulses.  Three saws on A1 C2 E2 6, two pulse waves a fifth apart 6, a 25% pulse at 73 Hz 13, three pulse waves 11, a reese 19 (its beats).  A fifth of sines under 45 Hz splices badly downward (-12 to -20 dB off its partials), one under 40 Hz either way: its beat is as long as the window.

## Open and deferred

- **Two more modes**, in the order he picked: `:voice` (pitch-synchronous grains: the vowel stays, for one note at a time) and `:spectral` (a phase vocoder, for dense pads, 85 ms late).  `mode:` is there for them.
- **Inside feedback loops** (`fb.delay(0.375).pitch_shift(12)`): the kernel already steps a sample at a time; what is missing is the loop op (`Plan::Loop::Op`, `OP_*` in fast_loop, as `freq_shift`).  Its crossfade can add up to 3 dB for a moment, so a loop near 1 needs a check first.
- **The reverb's shimmer** keeps its own two-grain shifter.
- **A later attack** (more than 12 ms) would give shifts up more input to work with before the first jump back: an octave up, a 50 Hz tone under a hat still gets one badly matched jump, and a fast roll of long hats gets scraps between them.
- **A clap's bursts** (8-11 ms apart) are heard as one attack, so an octave down its last burst is 30 ms late.  Hearing them apart (levels compared over 6 ms) made low sines and pads full of attacks.
- **An amount in the session's key** (a harmonizer) was prototyped with nodes, not built.
