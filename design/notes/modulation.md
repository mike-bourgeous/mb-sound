# Modulation effects (flanger, rotary speaker, frequency shifter)

<!-- summary -->
`sig.flanger(:sweep | :jet | :sheen | :steel | :orbit | :tape_flange | rate, ...)` (`GraphNode::Flanger`, family `:flanger`) is a short delay swept by an LFO with signed feedback, built from `#delay`'s DelayLine and feedback loop; settings share names and meanings with `phaser`.  `sig.rotary(:cabinet | :whirl | :chorale, speed:, ...)` (`GraphNode::Rotary`, family `:rotary`) is a two-rotor rotary speaker (Doppler delays, tremolo, two microphones, gliding rotors).  `sig.freq_shift(hz, output: :up | :down, mix:)` (`GraphNode::FrequencyShifter`, kernel `FastFilter.freq_shift`) is a single-sideband shifter on `Filter::HilbertIIR`'s network (hz a number or node, through zero; `output: channels(:up, :down)`); with a block, `sig.freq_shift(hz, back:) { |s| fx }` runs an effect between a shift up and back down.  `dc_block: true` stops DC tones.  Buffer-size invariant; spirals in feedback loops.
<!-- /summary -->

## Quick reference

- `sig.flanger` (`:sweep`), `sig.flanger(:jet)` (hiss in the loop at 0.1), `sig.flanger(:jet, noise: nil)` (without it), `sig.flanger(2.bars, feedback: -0.7, spread: 0.25)`, `sig.flanger(:steel, range: 0.3.ms..3.ms)`, `sig.flanger(sweep: env * 2 - 1)`; presets `L.fx.flanger`.
- `sig.rotary`, `sig.rotary(:whirl)`, `sig.rotary(speed: knob(:spin))` (turn :spin 0/1), `rotary(crossover: 1200, spread: 0.5, doppler: 0.5)`; presets `L.fx.rotary`.
- `sig.freq_shift(-150)` (down 150 Hz), `sig.freq_shift(0.5, mix: 0.5)` (barber-pole phasing), `sig.freq_shift(0.05.hz.lfo.at(-40..40))` (through zero), `freq_shift(4, output: channels(:up, :down))` or `freq_shift(channels(4, -4))` (a mono input made stereo, up left, down right), `stereo.freq_shift(channels(3, -3))`; spirals `sig.feedback { |fb, x| x + fb.delay(0.375).freq_shift(25) * 0.7 }`; `sig.freq_shift(100, dc_block: true)` (no tone from a DC offset; `dc_block: 20` for a 20 Hz cutoff); `sig.freq_shift(300) { |s| s.phaser(:barberpole) }`, `sig.freq_shift(knob(:f, 300, range: 50..1000)) { |s| s.flanger(:steel) }`, `sig.freq_shift(300, back: 250) { |s| s.phaser }` (ends 50 Hz up), `stereo.freq_shift(channels(300, 310)) { |s| s.flanger }`.  Code `lib/mb/sound/graph_node/frequency_shifter.rb`, `freq_shift_methods.rb`, kernel `ruby_freq_shift` in `ext/mb/sound/fast_filter/fast_filter.c`; spec `spec/lib/mb/sound/graph_node/frequency_shifter_spec.rb`; the measurement script beside the private freq-shift-1 measurements (`measure.rb`).
- Code `lib/mb/sound/graph_node/flanger.rb` (`Flanger.build`), `rotary.rb` (`Rotary.build`), `modulation_methods.rb`, the shared LFO `modulation_lfo.rb` (`ModulationLfo.tone`); specs `spec/lib/mb/sound/graph_node/flanger_spec.rb`, `rotary_spec.rb`; help `help :effects`.

## Intent

The classic modulation effects (flanging, phasing, a spinning speaker, frequency shifting) as effects of their own, playable from knobs, tempo, and notes: "Add effects to the plan including phaser", "We should build a leslie sim in the effects project", and a frequency shifter to "replicate and build upon by wrapping the barberpole phaser in a pair of up and down frequency shifters".  Each is built from the library's own pieces, so ring-out, recipes, plans, and loops come with them; never a second delay engine or a second LFO.

## Current design

Each is a dedicated GraphNode with Params and presets, built from delays, feedback loops, Tone LFOs, and the Hilbert network; the one LFO is `ModulationLfo`.

### Flanger

The input plus a copy through a delay of a few milliseconds swept by an LFO.  Mixed equally, the two cancel where the delay is an odd number of half periods: notches at (2k + 1) / (2t) Hz, peaks at k / t, a comb whose teeth all move as t moves (the jet whoosh).  Feedback around the delay (`y = D_t(x + g y)`, output `dry * x + wet * y`) sharpens the peaks at k / t (positive g, 1 / (1 - g) over the wet level) or puts peaks where the notches were (negative g: hollow and metallic, the comb an octave up).  `MAX_FEEDBACK` is 0.95, as the phaser's.

**Built from the library's delay** ("no second delay engine"): one `#delay` per side with a node time in seconds, `smooth: false` (the LFO is smooth already, and the delay's slew limit of 0.5 s/s would bend fast sweeps), the given `interpolation:` (sinc by default); with feedback that is `#delay`'s feedback-loop engine (a FeedbackLoop around a Filter::Delay, a bare loop without compensation), so ring-out, latency, and recipes come with it.  Numeric dry and wet levels mix in C on the loop's output (`FeedbackLoop#output_mix`); feedback 0 is a plain swept delay with its dry/wet in the delay filter.

**Sweep law**: the delay is `delay * 2 ** (range / 2 * depth * sweep)` with the sweep in -1..1: `range` octaves of delay around `delay` (the geometric middle), so the notches move evenly in pitch (`law: :octaves`, the default, the same shape as the phaser's `center * 2 ** (range / 2 * depth * sweep)`).  `range:` may be a Range of delay times for the ends (`0.5.ms..8.ms`, center sqrt(lo hi), octaves log2(hi / lo)), as the phaser's Range of frequencies.  `law: :linear` moves the delay evenly in time between the same ends (around their arithmetic middle), the sweep of plug-ins whose depth is given in ms; it wants a fixed delay and range.

**Through zero** (`through_zero: true`, cheap: one more constant delay per side): the dry signal is delayed by the sweep's center (whole samples, read directly), so the wet passes it twice a cycle; around the crossing the comb's spacing runs off to infinity, the tape-flanging moment.  The output is `delay` later than the input (latency); feedback still runs around the swept delay's absolute time.

**Settings shared with the phaser** (`Phaser.build`): `rate` (Hz, a Pitch, a musical length per cycle that follows the tempo, a Length per cycle, or a node of Hz), `depth` 0..1, `feedback` signed, `mix` linear (`BlendMethods.gains(mix, :linear)`, multiplying `dry:`/`wet:`; 0.5 gives the deepest notches; a negative wet inverts), `spread` (the right LFO's phase offset in cycles; nonzero makes a mono input stereo; a stereo input is flanged per side), `shape` (:sine, :triangle), `phase`, `sweep:` (a -1..1 node replacing the LFO on both sides).  Its own: `delay` (the center, where the phaser has `center`), `range` (octaves of delay, or a Range of times), `law`, `through_zero`, `interpolation`, `noise`.

**Hiss in the loop** (from "Would this work better with input-dependent noise injected into the feedback chain?" on `:jet`): `noise:` (a level, number or node; needs feedback) adds white noise times the input's envelope (`Dynamics::SimpleEnvelopeFollower` on `aabs`: instant rise, `NOISE_DECAY_DB` -20 dB per `NOISE_DECAY_S` 0.1 s) inside the feedback loop, through `#delay`'s insert block (`{ |d| d + hiss }`: the loop's output and what it feeds back, times the feedback), so the comb rings the hiss while the sound plays and the hiss dies with it: silence in gives silence out (spec).  A bucket-brigade flanger's breath.  Seeded per side from `MB::Sound.next_seed`, the same at any buffer size; `seed:` fixes the noise (recordings write the drawn seed).  `:jet` builds with `noise: 0.1`, so it draws a seed when built and shifts the seeds of whatever is built after it unless seeded.

### The shared LFO (`ModulationLfo`)

`ModulationLfo.tone`, one helper for `phaser`, `flanger`, and `rotary`: the rate as a Tone LFO.  A `Sequence::Duration` is a Length and a `NodeDuration` may be a node, so they are matched first, or `1.bar` would freeze to its Hz at build time instead of following the tempo; `at_rate` only when the Tone's rate differs (with a node rate it would reach into the rate node's graph).  `tremolo` reads its rate through `ModulationLfo.rate_tone` too (the bare Tone LFO; it draws its own wavetables and sample-and-hold on it), the same samples as its own reader gave for every rate it took (checked: Hz, Pitch, musical length, node, `knob.bars`, drawn shape, :noise, stereo, 96 kHz), plus Lengths per cycle.  A musical length on an LFO is its whole cycle, so a square's halves are half of it (`8.bars.lfo.square.with_phase(0.5).at(0..1)` is 4 bars slow, 4 fast).

### Flanger presets

Family `:flanger`, effect kind; names are nouns that no effect preset uses as a tag; numbers chosen from common flanger settings, `:sweep`'s range and `:jet`'s noise picked by ear on the Bench:

| preset | rate | delay, range | feedback | mix | spread | shape | about |
|---|---|---|---|---|---|---|---|
| `:sweep` (default) | 0.2 Hz | 1 ms, 2 oct (0.5-2 ms) | 0.5 | 0.5 | 0 | triangle | classic, comby on drums |
| `:jet` | 0.08 Hz | 2.5 ms, 5 oct (0.44-14 ms) | 0.85 | 0.5 | 0 | triangle | resonant whoosh, `noise: 0.1` |
| `:sheen` | 0.35 Hz | 4 ms, 1.5 oct | 0.2 | 0.35 | 0.25 | sine | subtle stereo shimmer |
| `:steel` | 0.15 Hz | 1 ms, 3 oct (0.35-2.8 ms) | -0.85 | 0.5 | 0 | triangle | hollow, metallic |
| `:orbit` | 0.25 Hz | 3 ms, 3 oct | 0.4 | 0.5 | 0.5 | sine | sides opposite |
| `:tape_flange` | 0.12 Hz | 3 ms, 2 oct, through zero | 0 | 0.5 | 0 | sine | tape flanging |

`:sweep` stops at 2 ms (`delay: 0.001, range: 2.0`; the params' defaults follow): at 8 ms a pluck's copy separates from it ("The longest delay starts to sound echoey rather than comby with the percussive hit"; echoes start around 10 ms).

**Mapping a delay-depth-rate flanger plug-in** (Blue Cat's Flanger, which his projects use: controls rate, depth, delay, feedback, stereo, mix).  UNVERIFIED: the plug-in's units and laws are from its control names, not measured; his Windows reference renders (each plug-in at his settings on an impulse, drums, and a level-stepped sine) will settle them.

| plug-in control | flanger setting | conversion (to check against the reference renders) |
|---|---|---|
| Rate (Hz, or a tempo-synced note) | `rate:` | Hz as is; synced values as musical lengths (`1.bar`, `2.bars`, `1.n4`) |
| Delay (ms) | the sweep's low end | if Delay is the shortest delay: `range: d.ms..(d + w).ms` with w from Depth |
| Depth | the sweep's width | if Depth is ms of sweep: w = depth ms, `law: :linear`; if a share of Delay: w = depth * d |
| Feedback (%) | `feedback:` | percent / 100, signed, clamped to +-0.95 |
| Stereo (LFO phase between sides) | `spread:` | degrees / 360 (0.5 = opposite) |
| Mix (dry/wet %) | `mix:` | percent / 100 (assumes a linear crossfade) |

`bin/effects/flanger.rb` is an older script that builds its own flanger from a delay, a feedback loop, softclips, and oversampling, with audio-rate LFO examples (to 3300 Hz); its examples depend on the softclips in the loop and the oversampling, so it is not a front end of `flanger`.

### Rotary speaker

`sig.rotary(preset = :cabinet, speed:, crossover:, horn:, drum:, doppler:, tremolo:, spread:, ramp:, mix:)` (alias `rotary_speaker`; `GraphNode::Rotary`, library family `:rotary`) models the classic two-rotor organ cabinet (the Leslie 122/147 kind; help names no product): one input (a stereo input is averaged), a crossover, a treble horn and a bass drum spinning, two microphones.  Built from library pieces only:

- **Crossover**: Linkwitz-Riley 4th order at `crossover` (800 Hz, the cabinet's passive crossover) as two Butterworth SVFs per side (Q 1/sqrt(2)): flat sum (spec'd: 100 / 800 / 5000 Hz sines within 0.005 of their level with the rotors' effects off).  Not `#bands`: the Crossover's bands must be read in lockstep, and the input's end before the tail (a short read from `and_then`) put one band's Tee a frame ahead, printing "Crossover band 1 sampled again before the other bands".
- **Rotation**: each rotor's angle is a Tone LFO whose frequency is the rotor's speed, so the phase stays continuous when the speed changes.  `speed:` is :slow (:chorale, 0), :fast (:tremolo, 1), :stop (both rotors still, at the microphones' angles), a number 0..1, or a node of 0..1 (a knob): mapped to each rotor's slow..fast Hz and glided with `#clip_rate` (linear in Hz, like a motor's roughly constant torque) from the slow speed: horn 0.8 / 6.7 Hz, 1.0 s up and 1.6 s down; drum 0.67 / 5.7 Hz, 5.0 s up and 5.5 s down (`ramp:` scales the times).  In a track a word is a knob too, `turn :"lead/rotary/speed", :fast` (:stop, :slow, :fast): `Rotary::RotorSpeed`, a Constant that glides the same way and is the exact number once settled; :stop brakes at the slow-down's rate.  UNVERIFIED: speeds and times are the commonly published figures for the cabinet (about 48/400 rpm horn, 40/342 rpm drum; spin-up about 1 s and 5 s), not measured here.  A speed node switches on its own timeline: `rotary_spec.rb` pins a switch on bar 5 (rotor speed and the horn's level swing in the output), and the graph sweep has a tempo-synced speed.
- **Doppler**: per rotor and microphone a `#delay` with a node time `CENTER - depth * cos(angle)` (1.2 ms center; horn +-0.44 ms, a 15 cm radius at the speed of sound; drum +-0.15 ms), sinc reads, `smooth: false`.  At the fast speed a 6 kHz tone wavers by 2 pi f_rot A f = +-111 Hz (+-32 cents; spec'd within 15% from zero crossings).
- **Tremolo**: the level `1 - am/2 + am/2 cos(angle)` (horn am 0.5, drum 0.3 at `tremolo: 1`): loudest pointing at the microphone, when the delay is shortest (spec'd: a 5 kHz tone swings 0.5 to 0.25 at 0.8 Hz, the other microphone opposite at `spread: 0.5`).
- **Microphones** `spread` turns apart (0.25 default: 90 degrees; 0 mono, 0.5 opposite).  Both end together `TAIL` (10 ms) after the input: the input is followed by silence and the delays don't ring out on their own (each would end at its own longest read, a different frame per side).
- `horn:`/`drum:` levels (gains, Decibels, nodes), `mix:` linear (dry is the input's own sides).

Presets: `:cabinet` (slow, the defaults), `:whirl` (fast), `:organ_whirl` (fast and deeper, doppler 1.5 and tremolo 1.35: the house organ's; 2.2 and 1.7 were good too), `:chorale` (horn 0.9, doppler 0.6, tremolo 0.5, spread 0.4, mix 0.8: gentle and wide).

### Frequency shifter

`hilbert_iir` gives the analytic signal and complex Tones a quadrature oscillator, but a shift composed from them by hand is slow and allocates (see Measurements); the shifter is one node.

**The shifter** (`GraphNode::FrequencyShifter`, DSL `freq_shift`, long alias `frequency_shift`, printed as `freq_shift`): the input runs through `Filter::HilbertIIR`'s two chains of six first-order allpasses (the CSound/Hutchins pole sets scaled by 2.25; the coefficients come from the filter itself, `HilbertIIR#allpass_coefficients`, so there is one network), giving I and Q 90 degrees apart; the output is I cos(2 pi phase) - Q sin(2 pi phase), the upper sideband (the analytic signal times e^(j 2 pi phase), real part).  The phase in cycles integrates `sign * hz / rate` per sample in double and wraps to 0...1, so `hz` may be a node that passes through zero (the shift turns around without a jump; spec'd as the largest sample step of a 1 kHz sine under a 2 Hz LFO of -100..100 Hz).  `output: :down` is the shift by -hz (`direction: :down` on the node, a sign in the kernel, so a node needs no negation).  Up and down at once are per-channel values through ChannelDispatch (`output: :both` raises naming them): `output: channels(:up, :down)` (the form for a node hz, which both shifters read) or `channels(4, -4)` make a mono input a stereo bundle of two shifters, up left.  `mix:` (number or node, 0..1) crossfades linearly from the input to the shifted signal, the input not delayed (as on analog shifters: a small shift mixed half and half beats every frequency at hz, the barber-pole phasing).  Frequencies shifted past Nyquist fold back down and below 0 Hz fold back up.  Runs per channel (`channels(3, -3)` per side).  The shifted path's group delay is dispersive (see Measurements), so the shifter reports no `latency` (it is not a delay).

**Kernel** `FastFilter.freq_shift(out, x, hz, sign, mix, coeffs, state, rate)` in fast_filter (no new source or header: the memcheck map's structure is unchanged): the allpass sections in double from section to section (`y = b (y1 - u) + x1`, the network's Biquad(-b, 1, 0, -b, 0)), libm's sin and cos, the flush grid (`MB_FLUSH_GRID`) on the 24 allpass states, state `4 M + 2` doubles (sections, phase, flush count).  Ruby mirror `FrequencyShifter.process_ruby` (`Kernels.register :freq_shift`), the same operations; specs compare within 1e-6 because a compiler may merge sin and cos into one sincos call (on the Linux container the two are equal bit for bit).  `node_traits memory: :short, carry: :adopt` (the state, phase included, moves to a rebuilt shifter); `sample_rate=` rebuilds the coefficients.  A plan boundary (one C call per buffer).  Params `PARAMS` (hz -2000..2000 Hz, mix 0..1) through `params`/`param_info`, as Crusher.

**`freq_shift(hz, back: hz) { |s| effect }`**: `effect(sig.freq_shift(hz)).freq_shift(back, output: :down)`.  `shifted` and `frequency_shifted` are aliases, all printed as `freq_shift`; a build block in `Recipe::BUILD_BLOCKS`; freq_shift is in `ChannelDispatch::EXCLUDED` and calls `ChannelDispatch.call` itself for its plain form, so the block gets a bundle whole, as `blend`, while each shifter runs per channel.  `back:` may differ from hz, leaving the result shifted by the difference; hz and back: take per-channel values (`channels(300, 310)`, `spread(200..400)`) and nodes, each channel shifted back by its own.  `output: :down` shifts down first; a per-channel `output:` raises with a block.  `mix:` with a block ("Crossfade the round trip") crossfades the input (0) with the whole shift-effect-shift result (1), linearly like the plain form (`BlendMethods.gains(m, :linear)`), per channel (a number, node, or per-channel values); the input is delayed by any latency the effect reports (`BlendMethods.latency_of`, as `blend` aligns it; the shifters add none; spec'd equal to `blend(0.5) { |s| s.freq_shift(300) { limiter } }`).  The effect works on the signal hz higher, so what it puts at fixed frequencies (a phaser's notches, a comb, a resonance) lands hz lower on the input: a notch at 2000 Hz inside `shifted(500)` notches 1500 Hz (spec'd, 30 dB down) and passes 2000.  A phaser's notches, spaced by ratios, all move by the same Hz, so their spacing in pitch changes along the spectrum, and moving hz slides them where the bare phaser's sweep can't.  Whatever the effect adds (distortion's harmonics) comes back inharmonic.  `shifted` delays low frequencies by twice the network's group delay.

**Inside feedback loops**: the shifter is a loop op (`Plan::Loop::Op::FreqShift`, `OP_FREQ_SHIFT` in fast_loop with the shared step `include/mb_freq_shift.h`), so `sig.feedback { |fb, x| x + fb.delay(0.375).freq_shift(25) * 0.7 }` spirals: each repeat 25 Hz higher than the one before, like a Shepard tone (the loop equals the same echoes written out within -100 dB and rings on).  `sig.delay(t, feedback: g, dry: 1) { |d| d.freq_shift(hz) }` is the insert form (the first echo shifted and at full level).  Echo timing, sustain, DC, and band-limited spirals: feedback_loops.md, Frequency shifters on the loop.

**DC blocker** (opt-in, so the default sound is unchanged: "Opt-in dc_block: : a `dc_block: true` option; default sound unchanged."): the Hilbert network passes DC on both chains, so DC becomes a tone at hz.  `freq_shift(hz, dc_block: true | hz)` runs a one-pole highpass (`Filter::SVF :highpass1p`, the filter of `#hp1`, at `FrequencyShifter::DC_CUTOFF` = `Chebyshev::DC_CUTOFF`, 5 Hz, for true) on the input before the network, inside the node (printed and saved as the option, bit for bit `hp1(c).freq_shift(hz)`).  Inside feedback loops `#loop_describe` emits the SVF loop op before the shifter's, so no ext/ change; `#carry_adopt` swaps the filter's state contents too.  The dry part of `mix:` is the blocked input as well (one filter in and out of loops).  With a block, both shifters block (an effect's own offset would come back as a tone at -hz).

## Measurements

- Flanger cost (Mac container, YJIT, thread CPU ns per sample after the source's own cost, best of 3 x 4 s on a `110.hz.saw`, while another session's memcheck ran; % of realtime in parentheses): mono presets `:sweep` 292 (1.40%) at 128-sample buffers, 186 (0.89%) at 800; `:jet` 308 / 189; `:steel` 295 / 176; stereo presets `:sheen` 580 (2.78%) / 345 (1.66%), `:orbit` 559 / 336; `:tape_flange` (mono, through zero: one more delay and a Mixer) 494 (2.37%) / 327 (1.57%).  With hiss (128 / 800-sample buffers): `:jet` 314 / 179 without noise, 731 / 284 with it (the block makes the loop a FeedbackLoop with an insert and adds a follower and a noise source).
- Flanger hiss: 0.25 s after a gated saw stops, the added hiss is 1/20 of its level at the stop (measured with the effects-3 Bench set; `flanger_spec.rb` checks silence out and seeds).  Levels with the picked presets (integrated loudness, 24 s of alternating arp/beat/pad sections, against `:jet` without noise and `:sweep` at 0.5-8 ms): `:jet` +0.1 LU, `:sweep` +0.9 LU (Bench sets effects-3 and effects-4).
- Rotary cost (Mac container, YJIT, thread CPU per sample after a `110.hz.saw` source, while other sessions ran): 1658 ns (8.0% of realtime) at 128-sample buffers and 1165 ns (5.6%) at 800 for `:cabinet` and `:whirl` alike; a moving `speed:` node 1931 / 1254 ns.  Four moving sinc delays (two rotors x two microphones) are most of it.
- Rotary speed switch: with `16.bars.lfo.square.with_phase(0.5).at(0..1)` in a 9-bar (18 s) clip the switch comes at 16 s, the horn at full speed at 17 s (traced: horn 0.8 Hz until 16 s, 6.7 Hz a second later); `rotary_spec.rb` pins the 8-bar form's switch on bar 5.
- Frequency shifter, the other sideband (Mac container, i9-9880H, under his Ruby build, so CPU numbers are high-side; `measure.rb` beside the private freq-shift-1 measurements):

| input Hz | other sideband, shift +100 | shift -100 | shift +1000 |
|---:|---:|---:|---:|
| 50 | -63.0 dB | -63.0 | -63.0 |
| 70 | -58.2 | -58.2 | -58.2 |
| 100 | -67.0 | -71.8 | -71.8 |
| 200 | -67.5 | -67.5 | -67.5 |
| 500 | -55.9 | -55.9 | -55.9 |
| 1000 | -55.9 | -55.9 | -54.3 |
| 2000 | -56.0 | -56.0 | -56.0 |
| 3000 | -99.2 | -99.2 | -99.2 |
| 5000 | -59.8 | -59.8 | -59.8 |
| 10000 | -94.2 | -94.2 | -94.2 |
| 15000 | -63.5 | -63.5 | -63.5 |

  The network's own phase error sets it (the analysis from `cosine_response`/`sine_response` agrees: -24 dB at 20 Hz and 20 kHz, where the difference is 83 degrees, -40 dB at 30 Hz, -42 dB at 18 kHz); the wanted sideband is at 0.00 dB.
- Frequency shifter group delay (the cosine chain's, dispersive): 253 samples (5.3 ms) at 50 Hz, 145 at 100 Hz, 33 at 500, 16.8 at 1 kHz, 3.4 at 5 kHz, 1.8 at 15 kHz; an impulse peaks 3 samples late.
- Frequency shifter CPU (thread CPU after a `110.hz.saw`, YJIT, best of 3 x 2 s): `freq_shift(100)` 38 / 35 ns per sample at 128 / 512 frames (0.18% / 0.17% of realtime), a moving hz and mix 53 / 42; `shifted(300) { |s| s.phaser(:barberpole) }` 649 / 431 against the bare barber pole's 539 / 387; 0 objects per buffer.  A shift composed by hand from `hilbert_iir` and a complex Tone: 439 ns per sample at 128 frames and 85 objects per buffer.
- DC blocker (48 kHz, steady state, the shift +100; the spiral case is in `frequency_shifter_spec.rb`): 0.1 of DC gave the 100 Hz tone at -17.0 dBFS off, -279 dBFS on; a 0.5 sine at 20/50/100 Hz came out at 120/150/200 Hz at -6.04/-6.02/-6.02 dBFS off and -6.30/-6.06/-6.03 on.  A spiral `0.1.constant.feedback { |fb, x| x + fb.delay(0.25).freq_shift(30, dc_block: dc) * 0.7 }` (seconds 1-3): 30/60/90/120 Hz at -20.0/-23.2/-26.3/-29.5 dBFS off, -112/-106/-91/-65 on.
- The Weaver method, measured: a prototype built from nodes (x times cos and sin of the band center 12 kHz, two matched `Filter::FIR` lowpasses from 11 950 to 12 050 Hz, 4800 taps, times cos and sin of 12 kHz + hz, summed) beside the private freq-shift-2 measurements (`weaver.rb`, `measure.rb`), against this node at 0.5 amplitude, 3 s, the other sideband / everything but the wanted tone in dB re the wanted (shift +100; -100 and +1000 alike):

| input Hz | Hilbert (this node) | Weaver, FIR 100 Hz transition |
|---:|---:|---:|
| 20 | -24.2 | -40.0 |
| 30 | -40.6 | -60.0 |
| 50 | -63.0 | -100 (the measurement's floor) |
| 100 | -70.1 | -100 |
| 500-5000 | -55.9 to -59.8 | -100 |
| 15000 | -63.5 | -100 |
| 18000 | -42.4 | -100 |
| 20000 | -24.2 | -100 |

  A sweep through zero (100 sin(2 pi 0.5 t) Hz) on 100/1000/5000 Hz: Hilbert -71.8/-55.9/-59.8, Weaver -99.5/-99.9/-99.9.  But the Weaver's band is hard: inputs near 0 Hz (and Nyquist) land on the lowpasses' edge, their image only 2 f away, so the wanted tone falls off below the transition (shift +10: 50 Hz 0 dB, 40 Hz -10, 30 Hz -20, 20 Hz -30; this node -0.02 at 20 Hz, -1.1 at 23 kHz); a DC offset stays out (0.1 of DC: -64 dBFS at the shift, this node -17 dBFS).  Latency: the linear-phase FIR's 2400 samples (50 ms) at least (the prototype 13 985 with Filter::FIR's FFT blocks); this node none (dispersive: 253 samples at 50 Hz, 17 at 1 kHz).  CPU (Mac container under load 10): this node 90 ns per sample, the prototype 1924.  A narrower transition (40 Hz, 12 000 taps) measured worse at 30-70 Hz (-44 to -49) with the library's naive FIR design (a gain map).

## Open and deferred

- A third flanger sweep law, notches moving evenly in Hz like a bucket-brigade flanger whose clock follows a triangle: a question, not built; comes back if a plug-in mapping or his ear wants it.
- The Blue Cat Flanger mapping above is unverified: his Windows reference renders settle the units and laws.
- Flanger presets other than `:sweep` and `:jet` are numbers from common settings, not yet judged by ear: a Bench round when the flanger gets used in a set.
- Whether `bin/effects/flanger.rb` becomes a front end of `flanger`: a question; its examples need softclips in the loop and oversampling, which `flanger` lacks.
- Rotary: the horn's directivity filtering (a brighter sound pointing at the microphone), cabinet resonances, the amplifier's overdrive (a `softclip` before it does that), the brake, and a stereo input kept per side are not modeled (questions); speeds and spin-up times are unmeasured published figures.
- Rotary cost: `:cubic` reads, or one delay per rotor read at two positions, would cut the four sinc delays' cost; not built (a question), until a set runs several rotaries.
- `#bands` with a short read upstream and Tee'd bands trips "Crossover band 1 sampled again before the other bands" (a latent trap the rotary avoids by its own SVFs): recorded, not fixed.
- The name `back:` for the round trip's return shift is a question.
- The Weaver method (cleaner sidebands, but a hard band edge near 0 Hz, 50 ms latency, ~20x the CPU) is not built into the node; the Bench A/B items (bass 3 and 12 Hz down, a pad, a spiral) let ears decide whether -55 dB matters.  The cheaper improvement left on this node is a longer allpass network (the DC blocker is built).
