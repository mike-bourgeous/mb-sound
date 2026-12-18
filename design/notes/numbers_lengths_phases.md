# Numeric Mixins

<!-- summary -->
`lib/mb/sound/numeric_sound_mixins.rb` adds `.hz`, `.db`, `.meters`, `.bits` to Numeric: `440.hz` is a `Pitch` (a sine when used as a signal; `Note < Pitch` follows the session `Tuning`), `-6.db` a `Decibels` (the linear gain that remembers its dB).  One rule for dB-valued arguments: Decibels read exactly, bare numbers are linear gains, bare negatives raise (live mode: dB with a warning).  Phases are in cycles everywhere (`MB::Sound::Phase`); lengths (`2.bars`, `250.ms`, `5.samples`) work wherever lengths do, plain numbers in each method's usual unit; `Interval`s and `Scale`s for pitch steps.
<!-- /summary -->

## Quick reference

- `440.hz` (a Pitch), `40.constant` (a value), `-6.db` (Decibels), `2.bars`, `250.ms`, `96.samples`, `0.25.cycles`, `7.semitones`.
- dB arguments: Decibels exactly, bare numbers linear gains, bare negatives raise (`Decibels.gain_of`).
- Code `lib/mb/sound/numeric_sound_mixins.rb`; specs `spec/lib/mb/sound/numeric_sound_mixins_spec.rb`, `spec/lib/mb/sound/decibels_spec.rb`, `spec/lib/mb/sound/phase_spec.rb`; help `help :tones`, `help :pitch`.

The summary block above feeds the generated index (`design/notes/README.md`, `rake docs:index`).  Update it when behavior changes.

## Intent

Numbers in mb-sound say what they are: a frequency, a level, a length, a phase, or a pitch step is a plain Ruby number written with its unit, and each kind means one thing everywhere it is accepted, so a bare number never means decibels in one place and a gain in the next.  Arithmetic on signals stays signal arithmetic; values change meaning "only when type-tagged".

## Current design

Tagged values: `440.hz`, `-6.db`, `2.bars`, `0.25.cycles`, `7.st`.

### Pitches and Decibels on Numeric

`lib/mb/sound/numeric_sound_mixins.rb` adds methods like `.hz`, `.db`, `.meters`, `.bits` to Numeric (e.g. `440.hz.sine`, `-20.db`).

- `-20.db` is a `MB::Sound::Decibels`: a Numeric that acts as its linear gain (0.1) in arithmetic, comparisons, Numo (registered in Numo's UPCAST tables like Float; untyped `Numo::NArray[-6.db]` and `Numo::NMath` on a bare Decibels still see an object), and C extensions (`to_f`), returns plain Floats from arithmetic, keeps its dB value (`#decibels`, `#db_value`) for dB-taking parameters, and prints as `-20.db` (`inspect`, `to_ruby`; `to_s` is the gain).
- `440.hz` is a `Pitch` (`lib/mb/sound/pitch.rb`): a light frequency source whose oscillator methods (`sine`, `ramp`, `at`, `fm`, `pm`, `lfo`, `tone`/`hz`, `phasor`) make a new `Tone` each call; it plays as a full-scale sine when used directly as a signal, and sequences can hold it as a fixed frequency (`seq(C4, 440.hz)`).  `Note < Pitch` (C4 = 60) gets its frequency from the session `Tuning` (`tuning b4: 480`, live; in a scheduled block it changes on the block's time, `Session#at_time`).
- `Pitch#period` and `Tone#period` (`pitch.period`) return a `Length::Seconds` (`220.hz.period`, for Karplus-Strong delays and `adsr(hold:)`; `.to_f` for the number), `#period_samples` a `Length::Samples` at the pitch's rate; both remember their origin (`Length::Quantity#origin`, [object, method]) so graph export prints `220.hz.period` / `A4.period` / `osc.period_samples` as the code wrote it (provenance rather than Rational seconds; Float values).  `Notes#period` and `Clip#period` stay seconds-valued nodes (pluck multiplies them, and node-valued Lengths don't do arithmetic).
- `Pitch#within(range)` moves a pitch into a note or frequency range by octaves (`A4.within(E1..E2)` is A1, a Note; sequences.md, Registers).  Octave marks (`Pitch#up`/`dn`/`oct`, Step and Seq marks) and `peak(octaves:)` take Intervals (`A4.up(1.oct)`, `up(7.st)`) through `Interval.octave_semitones`.

### dB-valued arguments: one rule (`Decibels.gain_of`)

A Decibels value is read as exactly its dB, a bare number is a linear gain, and a bare negative number raises `ArgumentError` in scripts and specs ("for -20 dB write -20.db"); in live mode it is read as dB with a warning once per call site.  A bare 0 is -inf dB where that means a full cut, else goes through `live_error` (live: 0 dB).  (`Decibels.gain_of`, `.db_of`; above-full-scale warnings with `above_one:`.)

Why: "everything dB-valued" follows one rule, so a level reads the same in dynamics, drums, reverbs, EQs, and help, and a bare number is never silently a gain in one place and dB in another; a bare negative can only have meant dB, so it raises with the fix rather than becoming a negative gain.  Graph documents before format 3 load with their old meaning, converted to Decibels with one warning (`GraphIO::OldDecibels`).

Where it applies:
- The rule: dynamics levels, gains, and compand points (dynamics.md, Units); drum `accent:` (kit-wide and per voice; a gain, `6.db`, so a bare 2 is about 6 dB) and tr808 `more_cowbell:` (`true` or a gain); reverb `duck:` and dynamics `duck(amount:)` (`Decibels.reduction_db`: any dB amount ducks by its magnitude, `-12.db` and `12.db` alike, never boosting; a bare linear gain at most 1 by its dB, a bare number above 1 raises with the `.db` hint (live mode: dB of ducking); a reverb duck node still gives dB of reduction); chorus `hiss:` (a level, default `-72.db`); custom formant vowels' level column (`[[500, 0.db, 50], ...]`); onset detection `threshold:` (9.db rise) and `floor:` (-45.db below the loudest frame); `filter(..., gain:)`, `peq`, `peq_series`, `bandpass_series`, `Pitch#peak`/`Tone#peak` gains (linear; Decibels exact rather than measured with `to_db`); `help.level(-20.db)`; genre `true_peak` (read exactly).
- Decibels accepted, bare numbers keep their meaning (a linear reading makes no sense or the name says dB): envelope curves and every curve shape (signed dB: `curve: 60.db`, bare 60 too; `Envelope.curve_values`, `Curve.db`, `Curve.s`, so glides, tweens, `ease`, `smooth`, drum hit curves too); `db_gain:` of `Filter::Cookbook`/`SVF` (their linear twin is `gain:`) and `SimpleEnvelopeFollower` `decay_db:`; `Noise.spectral_power_noise` slope (dB/octave).
- Not gains, left as numbers: LUFS targets (`loudness`, `render(loudness:)`, genre `loudness`), Loudness `Target` dBTP, plot floors and dB-axis ranges, compand `over:`/`step:`/blocks and knee widths, fm_chain's `velocity_range` width, script options typed in dB (converted with `.db` where used: `-a`, `-c`, `-C`, `--hiss`, ...).

### Phases are in cycles (`MB::Sound::Phase`)

Plain numbers and nodes given as phases count cycles (0.25 = 90°) in `with_phase` (`Tone.new(phase:)`, `Tone#phase`, `#phi`), `pm` and its index (an un-`at` Tone modulator plays at 1 cycle), `fm_feedback` amounts, `reset(to:)`, unison `phase:`, `ping(phase:)`, `harmonics(phases:)`, `Wavetable.from_harmonics` phases, `Tone.value_at`.  Why: one unit across oscillators, PM, wavetables, and resets, the unit the oscillators' own phase runs in, so a phase number means the same thing in every method and reads as a fraction of a cycle.

- `MB::Sound::Phase` (`lib/mb/sound/phase.rb`) states a unit: `0.25.cycles` (`.cyc`, `.cycle`), `1.5.radians` (`.rad`, `.radian`, `Phase.radians(x)`; replaces mb-math's identity `Numeric#radians`; keeps its radians exactly, so `to_radians` round-trips), `90.degrees` (`.degree`, `Phase.degrees(90)`).
- mb-sound overrides mb-math's `Numeric#degrees`, which returned radians, for real numbers (Complex keeps mb-math's); `#to_radians`/`#to_f` give mb-math's radians, and `Phase#rotation` and a prepended `MB::M.parse_complex` patch keep mb-math's callers working.  For trigonometry write `30.degrees.to_f` (radians).
- `node.cycles` / `node.radians` (a node of radians: × 1/2π, one Multiplier); `to_cycles`/`to_radians`/`to_degrees`, arithmetic like Interval; `Phase.cycles(x)` converts any phase input to cycles, `Phase.to_radians(x)` to radians.
- Kernels take phase modulation and feedback amounts in cycles (band-limited and wavetable kernels add pm to the phase directly; shape and feedback kernels add pm × 2π to their radians, exact for 0).

### Tone: the one oscillator node

`Tone` (`lib/mb/sound/tone.rb`) is the one oscillator node (no separate Oscillator or Phasor classes; `pitch.phasor` is a Tone with wave type `:phasor` that outputs its phase in cycles, no `at`).  Its DSL methods configure it before it plays (afterwards they raise `FrozenError`, or warn and change nothing in live mode; values that change come from input nodes; `sample_rate=` works any time), and everything that changes per sample (phase in cycles, band-limiting history, queued jump step, random-phase seed and draws) is one `Tone::State` (`lib/mb/sound/tone/state.rb`; plain-value `to_h`, chosen with `bin/osc_state_benchmark.rb`).  The class comment maps each buffer's steps to plan-layer ops (inputs, SPLIT at resets/timeline jumps, PHASE, SHAPE, GAIN, JUMP, PORTS).

### Lengths: any length where a length goes

Every method that takes a length accepts all of the length types plus plain numbers in its usual unit (seconds for delays, envelopes, `until`, `silence`, `render(seconds:)`; bars for fades and schedules; samples for `with_buffer`), via `Length.seconds`/`Length.samples` or `Duration.bars`/`Duration.whole_notes`.  Why: musical and clock time mix freely (`delay(1.n8)`, `adsr(250.ms, ...)`), and the plain number keeps the short form where the unit is obvious.

- `Sequence::NumericDurations` adds musical lengths (`2.bars`, `3.beats`, `3.n16`, `3.sixteenths`, `1.n8.dotted`) returning `Sequence::Duration`s (tempo_sync.md).
- `MB::Sound::Length` (`lib/mb/sound/length.rb`) adds `Length::Seconds` (`4.seconds`, `250.ms`) and `Length::Samples` (`5.samples`, counted at the sample rate where used, so inside `oversample` too), sharing one protocol with Duration (`to_seconds`/`to_samples`/`to_whole_notes`; a Duration at another tempo is `to_seconds(transport:)`, since `x.seconds` means a Length on numbers and nodes).
- `node.samples` / `node.seconds` mark a node's unit; `node.bars` (`GraphNode#bars`) is a `Sequence::NodeDuration`, 1.bar times the node read live, for tempo LFO rates and pitches (`v.lfo(lfo_bars.bars)`, `x.bars.hz`; tempo_sync.md, Counted lengths); documents print `lfo_bars.bars`.
- `0.5.attack` (`Numeric#attack`, `Length::Attack`) is a length in a patch's attack times, resolved where the patch is known (a track's `lead:`); it has no time of its own, so it is not a Length and other length-taking methods reject it.
- Changing lengths (delay times) go through `Length::Source`, which keeps the unit and converts per buffer at the current rate.
- Signed lengths: Durations may be negative (`-1.n8` is the literal `(-1).n8`; `-len`, `1.n8 - 1.n4`, `#abs`, `#negative?`; printed `-1.n8`, `(-2).bars`) for offsets that move earlier: `Clip#shift`/`#rotate` and Kit's (`Clip.offset_of` also reads Seconds/Samples at the current tempo).
- Lengths of time refuse negatives of any unit with one line (`Length.check_time`, `Duration#check_length`), so a negative never passes silently into a delay, envelope, or smoother: `Length::Source` (delays, multitaps, ping-pong, envelope and dynamics times), `Duration.whole_notes` (note lengths, legato, feel grids and rates, tweens), TempoNode (`-1.bar.lfo`), smooth, echo, stream note lengths, `events(length:)`, arp rates, harmony keys, gesture times, slice grids, lookahead, launch `in:`/`on:`.

### Intervals and scales

- `MB::Sound::Interval` (`lib/mb/sound/interval.rb`) is the pitch interval: `4.octaves` (`.oct`), `7.semitones` (`.st`, `.semi`), `50.cents` (whole cents exact; `1200.cents == 1.oct`), with `#to_semitones`/`#to_octaves`/`#to_cents`/`#ratio` and arithmetic; methods taking an interval also accept plain numbers in their usual unit via `Interval.semitones`/`Interval.octaves` (semitones for `transpose` on Notes, Pitches, clips, and seqs).
- `MB::Sound::Scale` (`lib/mb/sound/scale.rb`; `scale(:minor, :a)`, `Scale[name, root]`, `Scale.new([0, 204.cents, 7.st], period:)`, `Scale.steps([2, 2, 1, ...])`) maps degrees to note numbers (`#note`, `#[]` → Notes, so Tuning applies; degree 0 is the root note, `:a` = A4, `root: A3` = A3), `#transpose(note, degrees)` (off-scale notes keep their distance above the scale note below), `#snap`, `#degree`, `#chord`, `#notes(range)`, `#mode(n)`.  `Scale::CHROMATIC` is every transform's default, so degrees are semitones unless a scale is given (`pitch:` is always in scale degrees).

### Pitch arithmetic: operators are signal arithmetic

The maintainer: "Only when type-tagged.  Arithmetic on the signal should be the default for operators, with method chaining normally used for frequency changes (this differs if the node outputs a frequency value rather than an oscillator)."  So `440.hz * 2` is signal arithmetic (twice the sine's amplitude); frequency changes are `pitch.transpose(n)` or `(f * 2).hz`, and frequency-valued operators would need a tagged type (as Decibels tags gains).  Pitch has no operators of its own.

Pitches taken as frequencies are the likely slip (a filter's `cutoff: it.hz + 150` sits near 150 Hz, not keytracked, because `it.hz + 150` is the note's sine plus 150; `it.freq + 150` was meant).  `GraphNode::ArithmeticMethods.check_pitch`, called by `+` and `-` (where Pitch arithmetic is defined: Pitch's operators are GraphNode's), keeps the operators rule (the sum is still built) and says what was likely meant:

- a Pitch and a number (`it.hz + 150`, `150 + it.hz` through `coerce`, `440.hz - 20`, a Constant too): `Internal.warn_once_per_site` naming the frequency form (`it.freq + 150` for a voice's pitch, a node of Hz as `cutoff:` takes, `(it.freq + 150).tone` for an oscillator; `590.hz` for a fixed pitch; `C4.freq + 7` for a Note) and, for steps up to 24, `transpose` for semitones;
- two Pitches (`it.hz + 150.hz`, `440.hz + 660.hz`) or a frequency node and a Pitch (`it.freq + 150.hz`): `MB::Sound.live_error` (scripts and specs raise, live mode warns and sums) naming `it.freq + 150` (or `1100.hz` for two fixed pitches) and, for two Pitches, `a.sine + b.sine` to mix two sines on purpose.  Which suggestion: `it.freq + 150.hz` adds a full-scale 150 Hz sine to the frequency node (so it is an error itself), and nodes have no `.hz`, so `(it.freq + 150).hz` doesn't exist; `it.freq + 150` is the form that means 150 Hz above the note.

`*` and `/` stay silent (`440.hz * 2` doubles the amplitude, as documented; two Pitches multiplied ring-modulate), as do Tones and other nodes (`it.hz.saw + 150.hz.sine`).  Spec: `spec/lib/mb/sound/pitch_arithmetic_spec.rb` sweeps the four operators over voice pitches, fixed pitches, Notes, numbers, Constants, frequency nodes, Tones, and other nodes (each pair warns, raises, or stays quiet as above), the messages, once per line, and live mode.

### Tempo values and type dispatch

`138.75.bpm` is a `MB::Sound::Tempo` (clocks; tempo_sync.md, arrangement.md).  Type-dispatched parameters use `MB::Sound::ArgTypes` (`design/notes/arg_types.md`): it classifies values (tempo, ratio, seconds, frequency including tagged `v.freq`, name, ...), with Signatures (keyword > type > position; canonical forms print keywords) and per-receiver Dispatch tables (errors and `help :at`/`:over` come from them; a guard spec covers every row).

## Measurements

- dB rule: `Pitch#peak`/`Tone#peak` and the filter gains read Decibels exactly instead of through `to_db`, and every bin script rendered identically with the change (the old note records the result, not the comparison command).
- Phases in cycles: bin/ FM scripts were retuned from radians to round cycle indices within 0.6% (e.g. fm_bass depth 0.16..0.32 for 1..2 rad); non-PM renders null-tested exact against 391c5cce.

## Open and deferred

- `Phase#to_f` returns radians (mb-math's meaning); cycles would match the rest of the library, but mb-math callers depend on it.  Comes back with the mb-math move below.
- The `Numeric#degrees` override belongs in mb-math (TODO in the code); waits for an mb-math upstreaming round.
- Delay `seconds:` keyword: deprecated, not yet removed (`delay(250.ms)` replaces it).
- `Filter#weighted_process`/`double_process`: old Array-processing helpers still in `lib/mb/sound/filter.rb`; remove when filters become graph nodes.
- Smoothstep/HaasPan length pairs (separate seconds/samples options) and Transport methods taking Durations: not moved to Lengths yet.
- `freq_estimate` returning a Pitch instead of a number.
- Frequency-valued operators on Pitch (a tagged frequency type, as Decibels tags gains): not built; the warnings above cover the slip.  Comes back if keytracked arithmetic on pitches turns out common.
- The toolkit methods adopting `ArgTypes` Signatures and Dispatch tables (arg_types.md).
