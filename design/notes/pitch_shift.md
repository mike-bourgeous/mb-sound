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

**The match.**  First on a copy lowpassed and decimated to about 12 kHz, as 11-bit whole numbers (their sums are exact, so C and Ruby choose the same lag, and compilers make vectors of them), over 12 ms; then at the full rate over 8 ms around the winner, with a parabola between samples.  The first score is twice the product over the summed energies less half their difference, so it wants the same level as well as the same shape: with the plain correlation a jump back from the silence after a hit landed in the hit's tail.  Ties go to the longer jump.

**The crossfade** is 8 ms (less for a small window or a big shift up), its gains divided by the level the mix of two sounds this alike would have, so neither like nor unlike places dip.  It hurries if the old tap would run out of input or reach a new attack.  Peaks can rise by at most 3 dB, where the places don't match.

**Attacks.**  An attack is a level (or the slope's level, which hears a hat over a bass drum) more than 6 dB over what it was 2-4 ms ago or, falling away with 30 ms, before: a low saw's pulses are one sound, a roll's hits are many.  At one the tap jumps to where the attack plays 12 ms after it came in, whatever the shift; going up, no later jump lands before it.  One that hardly moves the level (the hat) may play up to 3 ms off, where the louder sound matches best.  Sounds without an attack trail the input by up to a window.

**At 0** the tap doesn't move.  Having rested there 20 ms it goes home, to 12 ms, by one 30 ms crossfade: at once if the two places are alike, else within a quarter second.  From then on the output is the input.  A number 0 starts there.

**mix:** crossfades linearly with the input delayed by the latency, so hits stay single and 0 semitones is transparent at any mix; `lead + lead.pitch_shift(7)` leaves the lead on time.  `blend` lines up through `#latency` too.

**Reading** is the delay lines' windowed sinc (`DelayLine::SINC_KERNEL`), its cutoff falling as the speed rises, so shifting up doesn't alias (to 24 semitones, the limit).  The loop is this kernel's own: `mb_delay_interp.h`'s divides once per tap to wrap its ring.

**Channels.**  `PitchShifter` is one node per channel (so each is a declared node with its input, and a track's two sides share one knob as a stereo filter's do); a `Link` they share runs the kernel for all when the first is read.  The attack detector and the match sum over the channels.  Per-channel amounts make separate shifters.

**Rebuilds and sleep.**  The link's rings and state move to a rebuilt shifter with the same channels, window, and rate (`carry: :adopt`).  A voice holding one may sleep once the taps can reach only silence (-90 dB).  When the input ends, the tap plays out what it holds.

## Measurements

48 kHz, `pitch_shifter_spec.rb` or the study's signals (branch research-pitch-shift, `research/pitch-shift/measure.rb`); junk is the energy off the wanted partials.

- Sines from 62 Hz to 2.2 kHz at +12, +7, +4, -5, -12: median -87 to -99 dB, worst -73; at 3-8 kHz -73 or better (-36 with the study's cubic reads).
- Three saws a chord: -9 to -17 dB; a low fifth -23 to -31 with the 50 ms window, -3 or worse with 25 ms.
- Hits over a tone, 16 at each shift: 11.75-12.0 ms late, none doubled.  After a 5 ms burst in silence, a scrap of its tail comes back at -17 dB or less an octave up, -8 dB two octaves up.

## Open and deferred

- **Two more modes**, in the order he picked: `:voice` (pitch-synchronous grains: the vowel stays, for one note at a time) and `:spectral` (a phase vocoder, for dense pads, 85 ms late).  `mode:` is there for them.
- **Inside feedback loops** (`fb.delay(0.375).pitch_shift(12)`): the kernel already steps a sample at a time; what is missing is the loop op (`Plan::Loop::Op`, `OP_*` in fast_loop, as `freq_shift`).  Its crossfade can add up to 3 dB for a moment, so a loop near 1 needs a check first.
- **The reverb's shimmer** keeps its own two-grain shifter.
- **A later attack** (more than 12 ms) would give shifts up more input to work with before the first jump back: an octave up, a 50 Hz tone under a hat still gets one badly matched jump.
- **An amount in the session's key** (a harmonizer) was prototyped with nodes, not built.
