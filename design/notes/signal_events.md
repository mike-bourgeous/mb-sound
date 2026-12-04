# Signal events

<!-- summary -->
Moments in a waveform's shape as signals and notes: `ev = sig.detect(lookahead: 50.ms, hysteresis:, holdoff:, detect:, impulse:, heights:)` (`GraphNode::SignalDetector`: named outputs on one clock: crossings, half-cycle peaks, turns, mid-travel, levels, limits, onsets, gates, dividers, `hz`/`pitch`, `phase`, `sync`, `dry`), `ev.notes(*kinds)` (a sample-exact MIDI stream), `sig.on(*kinds) { |e| voice }` (alias `on_event`), the stream transforms `divide`/`euclid`/`step`, `SignalEvents.find` offline.  One core, `SignalEvents::Detector` (pure Ruby, buffer-size invariant): Schmitt crossings at the true crossing, parabolic extremes, holdoff per kind, onsets armed by the envelope (one event per kick); `PitchFollower` matches crossings over several periods.  On it: `torn_woofer` (a physical cone, live levels) and `wavesets`.  Help `help :signal_events`, `:torn_woofer`.
<!-- /summary -->

## Quick reference

- `ev = sig.detect(lookahead: 50.ms, hysteresis: -60.db, holdoff: 0, detect: nil, impulse: :sample | :bandlimited, heights: :values | :unit | :amplitude | :slope | :accel | :swing)`: `lib/mb/sound/graph_node/signal_detector.rb`; DSL `graph_node/signal_event_methods.rb` (`detect`, `on`, thin shortcuts).
- Outputs (memoized by name): `up down both(crossings) peak trough extremes local_peak local_trough turns mid mid_up mid_down level(x, dir) above(x) limit(x, side) past(x, side) onset(x, jump:, hold:) gate flip divide(n) count(n) period hz pitch amplitude phase sync delayed(dry) detected notes(*kinds)`; `ev.latency`, `ev.late_events`.
- Core: `SignalEvents::Detector.new(sink, hysteresis:, holdoff:, window:, sample_rate:, turns:)`, `#add_level`, `#add_limit`, `#add_onset`, `#run(buf, n)`, `#finish`; the sink's `signal_event(kind, n, idx, t, value, amplitude, slope, accel)` plus `#last_swing`, `#last_hz`, `#last_interval`, `#last_count` (`lib/mb/sound/signal_events/detector.rb`).
- Notes: `ev.notes(:peak, level:, jump:, hold:, notes:, note: :pitch, velocity:, scale:, pressure:, length: | :next, channel:)` → `SignalEvents::EventStream` (`#dry`, `#hits`, `#clip(bars)`); `SignalEvents::KINDS` (names), `NOTES` (General MIDI defaults), `ATTRIBUTES`; `SignalEvents.find(data, *kinds, lookahead:, ...)` → `Hit`s.
- Stream transforms (`midi/transform/count.rb`): `stream.divide(n, phase:)`, `stream.euclid(k, n, rotate:)`, `stream.step(*notes, velocity:)`.
- Specs: `spec/lib/mb/sound/graph_node/signal_detector_spec.rb`, `spec/lib/mb/sound/signal_events_spec.rb`, `spec/lib/mb/sound/midi/transform/count_spec.rb`; graph sweep "signal events ..."; Bench set `signal-events-build-1-2026-12-04`.  On it: `torn_woofer`, `wavesets` (below).

## Where it came from

The maintainer (2026-12-04): "There's an effect I have always wanted to build ... It's a trigger generator for events like zero crossings, peaks between crossings (has to operate with some latency to get absolute peaks of course), etc.  The initial idea came from modeling the behavior of a damaged woofer cone, with pieces of cone material flapping on the changes in direction, and wind rushing through holes in the cone at the midpoint of travel, but it could be used much more broadly."  It is on the original roadmap (GitHub #64: "Zero-crossing and peak detectors that generate single sample impulses to feed into convolution etc.").

Three research prototypes (branches `research-signal-events-1` 7921e7268, `-2` ec28213fe, `-3` 4e823d358, never merged) tried a detector bundle, events as notes with an `on` builder, and a physical speaker with wavesets.  His decisions (2026-12-04): build the whole combination; one Detector core; prototype 1's bundle as the public face, renamed `detect`; prototype 2's notes adapter, `on` (plus `on_event`) and counting transforms; prototype 3's physical cone inside `torn_woofer` (branch `torn-woofer-1`, on this core); default lookahead "50ms for 20Hz?  Probably won't use live unless on a recorded/coded track".

## The core (signal-events-1, 2026-12-04)

`SignalEvents::Detector` runs one detection channel sample by sample.  Each event goes to a sink the moment it is known, with `n` (the sample at which it became known), `idx` (the sample it belongs to: one-sample impulses and steps land at `idx + latency`), `t` (its fractional time: band-limited impulses, sync pulses, the phase ramp), and attributes.  Decisions depend only on sample indices, so a signal read in buffers of any size gives the same events (specs at 1, 128, 367/368, 800).  The bundle, the notes adapter and `find` each run their own Detector with the same settings, so they agree.

- Crossings: a Schmitt trigger; an event counts once the signal is `hysteresis` past the level, placed at the last real crossing of the level before that, linearly interpolated (prototypes 1 and 3).  A signal starting past the level has no crossing until it comes back; one starting at zero (a sine from 0) has one at 0.  Measured (prototype 1): clean sines 97 Hz to 5 kHz, max error 0.0071 samples.
- Half-cycle peaks and troughs: the largest sample between confirmed crossings, refined by a parabola (value, time, and curvature as `accel`; swing from the previous extreme).  In a half-cycle longer than the window (the lookahead less 2), the running extreme counts once it has held for the window and the signal came back by the hysteresis, and only a value beating it counts again (prototype 2): with 50 ms every half-cycle down to 20 Hz lands on its sample; slower ones land on time as local extremes.  With no lookahead they land at the next crossing (late, counted).
- Turning points and mid-travel (prototype 1's tracker, only when an output asks for them): a turn is confirmed when the signal comes back by the hysteresis (a holdoff merges wiggles here: the one place where it blocks a confirmation); the fastest slope of each swing between turns is its midpoint, known at the next turn, so a slow swell's mid lands late (prototype 2's pad breaths, which "didn't seem to work", landed about half a second late; not rebuilt).
- Levels and limits: level crossings with the hysteresis around the level; limits are excursions past ±level, reported once the excursion ends or the window passes (with the largest magnitude so far) and released where the signal comes back.
- Holdoff: per kind; an event sooner than the holdoff after the last of its kind is not reported, but every state machine keeps following the signal (prototype 1 lost every other kick when its first holdoff blocked confirmations).  `hz` counts dropped events, so a holdoff thins events without changing their pitch.
- Latency: one constant per detector, the lookahead (plus 9 samples for band-limited impulses).  An event known later than that lands where it became known, counted in `late_events` (bundle) or `Hit#late`.

### Onsets: one event per kick

His Bench note on prototype 1: "The 150ms holdoff retriggered mid-kick."  A level crossing with a holdoff fires again on every cycle of a long kick's body once the holdoff runs out (reproduced: the TR-808 pattern `X...x...X..x.x..` at 112 BPM, level 0.3, 150 ms holdoff gave 26 events for 11 kicks in 4.3 s).  An onset is armed by the envelope instead:

- armed, the magnitude crossing the level fires, placed at the attack's foot (the last sample under an eighth of the level, or the half-cycle's start if later);
- it re-arms once the magnitude has stayed under the level for `hold` (50 ms: a 20 Hz cycle), the hit being over;
- once the hit has stopped growing (a half-cycle smaller than the last of its polarity), a half-cycle reaching the level whose steepest slope is `jump` (+6 dB) above the steepest of the two half-cycles before it is a new hit over the ring of the last one, placed at its first steep step.  Slope, not level: two decaying kicks beating against each other swell in level by more than 2x but not in slope (first theory, an amplitude jump against the quietest half-cycle, fired on that beating: 14 events for 6 synthetic kicks); a new kick's attack is steep (3.9x the body's slope in the synthetic case).

Result on the 808 pattern: 11 events for 11 kicks, each within 11 samples of the grid; on the jungle break's low band (level 0.15) the same kicks as prototype 1's level crossing with an 80 ms holdoff, and at level 0.05 its snares too.  Synthetic kicks four deep at a sixteenth apart (amplitude 1.2, 0.3 s decay) still trip it: at +6 dB one is missed, at +3 dB three extra fire; real patterns are sparser.

### Pitch over several crossings

His Bench note on the grains: "Probably need to calculate pitch over multiple crossings for this voice sample to work."  Measured on a sung-like line (a saw with vibrato through a formant, A3 to E4): with no sidechain, the time since the last upward crossing is a median 1767 cents off (formants add crossings); averaging it over 4 cycles, 668 cents; with a two-stage 350 Hz lowpass sidechain, 10.6 cents, but averaging over more cycles only adds error at note changes (8 cycles: 50 of 817 crossings over 50 cents).  `SignalEvents::PitchFollower` matches crossings: the period back to the most recent earlier upward crossing whose slope and preceding trough are both within 20%, the median of the last three such periods.  On the raw line: a median 10.8 cents (the vibrato is 15), 90% under 15 cents.  It is `ev.pitch`, `Hit#pitch`, and what `notes(note: :pitch)` plays; `ev.hz` stays the plain crossing rate.

### Followers that hold

His note on prototype 2's sub-octave follower: "Don't hear the square".  Measured: the square peaked at 0.075 under a 0.33 rms line.  Two causes: a new note on every cycle restarted the voice's 5 ms attack every 4.5 ms, and the velocity came from the lowpassed sidechain's amplitude (about 0.06).  A pitch follower (`note: :pitch, length: :next`) now holds its note while the pitch stays within half a semitone and ends it 50 ms after the crossings stop (`NoteSource::FOLLOW_TOLERANCE`, `FOLLOW_GAP`); with `velocity: 1` the square is 0.38 rms.  Velocity still follows the detection signal's amplitude by default.

## The bundle

`GraphNode::SignalDetector` (prototype 1, renamed from `events`): outputs made on demand and memoized by key, so `ev.up` twice is one node; the first output read in a frame advances the detector and renders every output (all outputs must be read with one count a frame).  Impulse outputs accumulate in a ring of absolute output positions (one sample at `idx + latency`, or a Blackman-windowed sinc of 17 taps at `t + latency`, normalized to the height); step outputs keep their changes in reused arrays; delayed outputs keep a history of the latency.  Stereo: one detector per channel and every event output a Channels bundle; a mono `detect:` links them.  Level, limit, and onset outputs must be asked for before the graph starts.  `ev.notes` reads the detection signal through a Tee branch with its own Detector (the mix of the detection channels for several).

Not planned (a plan boundary), no carry (`fresh:`), recorded (the class is on `Recipe::Surface.classes`: `ev.peak` prints as `sig.detect(...).peak`, graph documents load it); `ev.notes` streams are not recorded, as `Clip#stream` (so `kit.(ev.notes(...))` prints with an input placeholder), `on` is (a BUILD_BLOCK).

## Notes and on

`SignalEvents::NoteSource` (prototype 2's Source on the shared core): a MIDI::Source that samples the detection signal as far as the stream reads and turns Hits into note events on exact frames (the same at 1, 128, 800-sample buffers), default notes by kind (General MIDI: kicks on onsets and peaks, snares on troughs, hats on crossings), velocity and poly pressure from attributes, `length: :next` legato, limits lasting their excursion.  `EventStream#clip(bars)` captures offline, lined up with the input.  `sig.on(*kinds, **options) { |e| voice }` = `detect` + `notes` + `synth` + the delayed input (`dry:`); drum augmentation is `drums.on(:onset, level:, detect: drums.filter(:lowpass, cutoff: 110)) { |e| kick.play(e) }`, a Sample playing whole on every event.

## Cost (Mac container, i9-9880H, light load, best of 3, 10 s of a saw bass, 512-sample buffers)

| Graph | CPU per second of audio, YJIT on | YJIT off |
|---|---|---|
| the bass alone | 0.006 | 0.010 |
| detect, one output + dry | +0.007 | +0.027 |
| turns, mid, peak + dry (what a woofer reads) | +0.013 | +0.050 |
| onset + dry | +0.013 | +0.042 |
| pitch + dry | +0.008 | +0.026 |
| every kind, one-sample impulses | +0.038 | +0.123 |
| every kind, band-limited | +0.042 | +0.131 |
| `on(:extremes) { ping }` | +0.029 | +0.074 |

Pure Ruby.  The Detector allocates no objects in steady state (torn-woofer-1: #parabola's results go to instance variables instead of an Array, #run reads Numo buffers in place; a guard in `signal_events_spec.rb` allows one per buffer), and `ImpulseRing` renders through `Kernels.copy_range` (single precision, no Numo views); the bundle's other outputs still allocate a few views per buffer.  A C kernel with the Ruby core as its mirror is for later.

## Open

- Prototype 2's pad breaths (mid-travel of a 0.25 Hz swell lands late); not rebuilt.
- Stereo notes read the mix of the detection channels.
- Quadratic crossing interpolation for a lower alias floor of band-limited trains (-46 dB measured in prototype 1).

## The torn woofer (torn-woofer-1, 2026-12-04)

`sig.torn_woofer(preset, driver:, ...)` (his name; alias `blown_speaker`) is the seed effect: prototype 3's physical cone with prototype 2's presets, on this core.  `GraphNode::SpeakerCone` integrates x'' = w^2 (Bl(x) drive input - k(x) x) - (w / q) d(x) x' per sample (semi-implicit Euler, x in units of xmax, w = 2 pi fs), with a stiffening suspension k(x) = 1 + stiffen x^2, a force factor Bl(x) = 1 / (1 + bl x^2), 85% of the damping electrical (following Bl^2), and a hard stop at 1.4 xmax (times the `xmax` setting) with a 0.3 rebound and a 0.02 re-arm.  Two `SignalEvents::Detector`s run on its displacement (turns: flaps, pops) and velocity (turns of the velocity: the fastest point of each swing, chuffs); `events:` leaves out the ones a speaker doesn't play.  Impulses go through `SignalEvents::ImpulseRing` (the bundle's placer, shared since this branch), band-limited at their fractional times, all outputs 2 ms late (late events counted in `stats[:late]`).  Per-event jitter reads seeded tables (counter-based; no Dice call per slip, whose splat allocates).

The damage voices are library nodes on the cone's outputs (`ping`, `resonate` with mode lists, `noise`, filters, `filter_bank`); every part's level is live (a number, dB, a node, a knob, or a knob name), times `damage:` (live too), times its calibration in `TornWoofer::GAINS`; a number 0 leaves the part (and its detector) out.  `drive:` may be a node, read per sample.  Stereo runs one cone per channel.

His Bench notes on the prototypes (2026-12-04), and what was done:
- "Bottoming out should operate on the bass peaks as well, rather than the voltage peaks.  E.g. every cycle should pop the surround."  `pops`: every turnaround of the cone's own excursion past `pop_start` (0.3) of the way to the stop gives an impulse of height sqrt(how far past), into a 170 Hz thump and a short noise snap, so every big cycle pops; the hard stop (`stop`) keeps its thud and clack.
- "The rub is too noise-like ... metallic scraping with the wire winding spacing influencing the stick-slip scraping frequency and texture."  `rub`: a slip each time the excursion crosses a multiple of `winding` (0.04 xmax, a 0.3 mm wire on an 8 mm xmax; a ladder of level crossings computed inside the model loop, since 70 Schmitt triggers per sample would cost too much), so the slip rate is speed / pitch (spec: one slip each 30 samples at mid-travel of a 20 Hz, 0.5 xmax swing; half the pitch, twice the slips); height = contact force, from a floor (a misaligned coil rubs everywhere, `misalign:` above 0.5) rising to 1 from the rub start to the stop; the slips ring six inharmonic metallic modes (`RUB_MODES`, a former and basket, 50 ms) plus a little highpassed click.
- "Would intermodulation also distort the higher sounds in this broken speaker scenario?"  Yes.  Research summary (Klippel's large-signal loudspeaker work): the main mechanisms by which bass excursion modulates the highs are the force factor Bl(x) falling as the coil leaves the gap (amplitude modulation of the highs at twice the bass frequency for a symmetric Bl curve), the voice coil inductance Le(x) changing with position (asymmetric amplitude and phase modulation; not modeled), the suspension's compliance (mostly the bass's own compression, already in k(x)), and Doppler: the cone, moving by up to xmax, moves the source of the highs (phase modulation, a delay of x / c: 23 us per 8 mm, 1.1 samples at 48 kHz).  Built: `bl:` in the model (spec: sidebands at 3000 +- 80 Hz above -60 dB with bl 0.5, under -90 dB with none) and `doppler:` as a 4-point cubic read of the radiated sound at a delay of doppler * x (samples per xmax from the driver's `xmax_mm`; spec: sidebands at 3000 +- 40 Hz); `intermod:` scales both (1 = the driver's physical values).  A torn cone's breakup (paper modes rocking) is not modeled beyond the breakup peak.
- ":wrecked introduces some inharmonic screeching on the higher notes that I would like to hear on all the notes."  Measured first (prototype 2's wrecked flaps rebuilt on `on`): on E1 the flap ticks were 66% harmonic of the note (a periodic tick train), on E4 44% (baseline 1.5%): the screech came from several voices with random spreads ringing at once when turnarounds come faster than the 3-9 ms ring.  `screech`: torn edges grinding, a stick-slip train whose rate is `screech_rate` (900 per second) times the cone's acceleration (in xmax w^2, about flat across notes above fs: spec, the rates at 160 and 640 Hz within 15%), ringing five inharmonic paper modes at prototype 2's ratios (1 : 1.37 : 1.74 : 2.11 : 2.48), so low notes screech too (spec: low and high notes within 9 dB).
- "Port chuffing often sounds more tonal but this seems useful."  `port`: the cone velocity bandpassed at the box tuning (`box:`, 40 Hz), past 0.15, squared and smoothed (turbulence), opening noise through the port pipe's first three modes (`port_tone:`, 620 Hz, Q 18).  Off in every preset (level 0); the chuffs stay noisy.
- "I'd want dynamic level controls on everything."  Every part and `damage:` take nodes and knobs (spec: numbers, dB, nodes, and a knob name give the same samples; a level moving from 0 to 1 while playing).

Presets (library family `:torn_woofer`): healthy, loose_dust_cap (alias dusty), pinholes, loose, torn, torn_cone, rubbing_coil, blown, shredded, wrecked, kicked_in, on drivers woofer_12 (default), woofer_15, woofer_8, guitar_12, sub_18.  His Bench picks keep prototype 3's part levels (torn_cone on the break, sub, and mix; loose_dust_cap on the 808; blown on the riff with guitar_12 and drive 3; the damage sweep at 2.5); prototype 2's names (loose, torn, shredded, wrecked) are translated into the physical model.  The default is :torn_cone, his most picked (a question for him; :torn was the other candidate).

Cost (Mac container, i9-9880H, YJIT, 800-sample buffers, best of 3 runs of 10 s, the small mix input at 0.026 s per second of audio): healthy +0.08, torn_cone +0.11, torn +0.11, wrecked +0.14, wrecked with port and cap +0.15 (before `events:` dropped unused detectors); the cone alone on a saw: model loop 0.026, the two detectors 0.028, the Doppler read 0.012.  After `events:` and the allocation work, the Bench renders averaged 2.1 s of CPU per 8 s render (85 renders, wavesets and chains included).  The cone allocates nothing per buffer beyond its input (guard in `speaker_cone_spec.rb`, at most 2); wavesets about 7 (the output buffer protocol and arrays of crossings).  A C kernel for the cone loop (with this Ruby as its mirror) would take most of the time.

## Wavesets (torn-woofer-1, 2026-12-04)

`sig.wavesets(...)` (prototype 3's processor on this core): units start at the Detector's upward crossings (hysteresis -60 dB by default, as `detect`), with `min`/`max` lengths (a crossing too soon merges; a unit reaching `max` is cut at that exact sample), `group`, a `detect:` sidechain; keep-time output (`latency` late: the longest unit, the replace and shuffle windows, the interpolation's next unit, a 64-sample margin) or `stretch: true` (everything plays, no latency).  Units come from a pool and are read from the input ring through position mappings (reverse, multiply, divide, harmonics, averaging, substitution), so no unit allocates.

- Fractions are keywords (his answer, 2026-12-04: "keywords"): `omit_every: n` (one of every n, the last), `[a, b]` (the last a of every b), `omit_chance: p` (seeded per unit); the same for reverse.  `omit:`/`reverse:` and other guesses raise naming the working form.
- Shuffle is local (his note: "Shuffle units too far apart and too large in this example"): windows of at most `shuffle` units spanning `shuffle_span` (25 ms); units longer than `shuffle_max` (12 ms: kick cycles) stay in place and start a new window (spec: the 10 ms loudness envelope stays within 25%).
- Divide and multiply stay ("both seem interesting"); repeat and substitute stay ("both good").

### From the Composers Desktop Project

His note: "Composers desktop is an existing software that is a treasure trove of per-cycle manipulation algorithms."  Studied from CDP's DISTORT documentation (composersdesktop.com/docs/html/cdistort.htm, the program descriptions only; no CDP code used).  Taken, as described there and fitted to the keep-time pipeline:
- REPLACE ("the strongest wavecycle in a group replaces the others"): `replace: N`;
- HARMONIC ("superimposing harmonics onto wavecycles"): `harmonics: [a1, a2, ...]`, scaled to sum to at most 1;
- FILTER ("time-contracts a sound by filtering out wavecycles" below or above frequencies): `band: lo..hi`, silence instead of contraction to keep time;
- QUIRK ("raising sample values to a power", per half-waveset): `quirk: p` against each unit's peak, keeping the sign;
- ENVEL ("imposes an envelope over each group of wavecycles": rising, falling, troughed): `envelope: :rise | :fall | :trough | :peak` over `envelope_units`;
- INTERPOLATE ("timestretches by repeating and interpolating wavecycles"): `interpolate: true` morphs each repeat toward the next unit (with `stretch: true`, CDP's time stretch).
Already here: AVERAGE, OMIT, REVERSE, SHUFFLE (local; CDP's uses a domain-image pattern), MULTIPLY, DIVIDE, REPEAT and REPEAT2 (stretch and keep-time), REFORM's square, triangle and sine (`substitute`).

Later candidates (not built): DELETE and TELESCOPE (time contraction: keep strongest, N into 1), REPLIM (repeat only cycles below a frequency), CLIP and OVERLOAD (per-half-cycle clipping, noise clipping), REFORM's other modes (fixed-level shapes, inverted half-cycles, click streams, exaggerated contour), PITCH and DISTWARP (per-cycle pitch warps), FRACTAL (miniature copies of a cycle on itself), DISTSHIFT (shift or swap alternate groups), SCRAMBLE (orders by size or level), SPLINTER (repeat and shrink a group), DISTMORE BRIGHT/DOUBLE/SEGSBKWD/SEGZIG, PULSED (pulsations), INTERACT (interleave two sounds' cycles, or impose one's lengths on the other: a two-input node), DISTCUT, DISTMARK, CYCLECNT (an analysis).  Band-limited substitutes (the square and saw alias) are also for later.

Cost (same setup): wavesets alone +0.025 s per second of audio on the mix; repeat 3 +0.025; substitute :sine, group 2 +0.029; average 8 +0.073; shuffle 4 with reverse_chance +0.022; replace 4 with three harmonics +0.055.
