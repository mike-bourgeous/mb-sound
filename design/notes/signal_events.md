# Signal events

<!-- summary -->
Moments in a waveform's shape as signals and notes: `ev = sig.detect(lookahead: 50.ms, hysteresis:, holdoff:, detect:, impulse:, heights:)` (`GraphNode::SignalDetector`: named outputs on one clock: crossings, half-cycle peaks, turns, mid-travel, levels, limits, onsets, gates, dividers, `hz`/`pitch`, `phase`, `sync`, `dry`), `ev.notes(*kinds)` (a sample-exact MIDI stream), `sig.on(*kinds) { |e| voice }` (alias `on_event`), the stream transforms `divide`/`euclid`/`step`, `SignalEvents.find` offline.  One core, `SignalEvents::Detector` (pure Ruby, buffer-size invariant): Schmitt crossings at the true crossing, parabolic extremes, holdoff per kind, onsets armed by the envelope (one event per kick); `PitchFollower` matches crossings over several periods.  Help `help :signal_events`.
<!-- /summary -->

## Quick reference

- `ev = sig.detect(lookahead: 50.ms, hysteresis: -60.db, holdoff: 0, detect: nil, impulse: :sample | :bandlimited, heights: :values | :unit | :amplitude | :slope | :accel | :swing)`: `lib/mb/sound/graph_node/signal_detector.rb`; DSL `graph_node/signal_event_methods.rb` (`detect`, `on`, thin shortcuts).
- Outputs (memoized by name): `up down both(crossings) peak trough extremes local_peak local_trough turns mid mid_up mid_down level(x, dir) above(x) limit(x, side) past(x, side) onset(x, jump:, hold:) gate flip divide(n) count(n) period hz pitch amplitude phase sync delayed(dry) detected notes(*kinds)`; `ev.latency`, `ev.late_events`.
- Core: `SignalEvents::Detector.new(sink, hysteresis:, holdoff:, window:, sample_rate:, turns:)`, `#add_level`, `#add_limit`, `#add_onset`, `#run(buf, n)`, `#finish`; the sink's `signal_event(kind, n, idx, t, value, amplitude, slope, accel)` plus `#last_swing`, `#last_hz`, `#last_interval`, `#last_count` (`lib/mb/sound/signal_events/detector.rb`).
- Notes: `ev.notes(:peak, level:, jump:, hold:, notes:, note: :pitch, velocity:, scale:, pressure:, length: | :next, channel:)` → `SignalEvents::EventStream` (`#dry`, `#hits`, `#clip(bars)`); `SignalEvents::KINDS` (names), `NOTES` (General MIDI defaults), `ATTRIBUTES`; `SignalEvents.find(data, *kinds, lookahead:, ...)` → `Hit`s.
- Stream transforms (`midi/transform/count.rb`): `stream.divide(n, phase:)`, `stream.euclid(k, n, rotate:)`, `stream.step(*notes, velocity:)`.
- Specs: `spec/lib/mb/sound/graph_node/signal_detector_spec.rb`, `spec/lib/mb/sound/signal_events_spec.rb`, `spec/lib/mb/sound/midi/transform/count_spec.rb`; graph sweep "signal events ..."; Bench set `signal-events-build-1-2026-12-04`.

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

Pure Ruby; per-event work allocates no objects beyond Floats, but each buffer allocates a handful of Numo views and arrays (not under the allocation budgets).  A C kernel with the Ruby core as its mirror is for later.

## Open

- Prototype 2's pad breaths (mid-travel of a 0.25 Hz swell lands late); not rebuilt.
- Stereo notes read the mix of the detection channels.
- Quadratic crossing interpolation for a lower alias floor of band-limited trains (-46 dB measured in prototype 1).
