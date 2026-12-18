# Filter banks (`GraphNode::FilterBank`)

<!-- summary -->
`sig.filter_bank(freqs, width:, gain:, pan:, normalize:)` (`GraphNode::FilterBank`) runs N SVF sections in one node and one C kernel (`include/mb_filter_bank.h`, `FastFilter.filter_bank`, exact Ruby mirror `FilterBank.process_ruby`), each band with its own type, frequency, width, gain, and pan, summed into C output channels (stereo now, written for N) or chained (`serial: true`).  `bandpass_series`, `peq_series`, `peq`, and `formant` are built on it; widths are unit-typed (`30.cents` octaves, `40.hz` Hz, a number Q) and any per-band argument takes `per_harmonic(a..b, curve:)`, a bare Range, a list, or a Proc; `per_harmonic(0.2.hz.lfo, phase: 0...1, rate: 1..2)` gives each band its own copy of an LFO (moving pans per band).  A plan op (`Plan::Op::FilterBank`) fuses it and lane-groups it across voices.
<!-- /summary -->

## Quick reference

- `sig.filter_bank([300, 900, 2400], width: 50.cents, gain: [1, 0.5, 0.25], pan: per_harmonic(-0.8..0.8), normalize: true)`; `sig.bandpass_series(f0, count: 32, width: 15.cents..90.cents, pan: -1..1)`; `sig.peq_series(f0, count: 8, gain: -6.db)`; `sig.peq(200.hz => -6.db)`; `sig.formant(:a, :o, morph:)`.
- Widths: an Interval is an octave bandwidth (`30.cents`, `0.25.oct`; the cookbook's digital bandwidth, so Q follows a moving band), a Pitch a bandwidth in Hz (`40.hz`: Q = f / 40 on every change), a number or node Q (`quality:` too; `peq`/`peq_series` keep plain numbers as octaves).
- Per band: `per_harmonic(a..b, curve: :exp)` (band i of N at a + (b - a) curve(i / (N - 1)); `a...b` at curve(i / N), evenly around a cycle; Intervals, Pitches, Decibels, numbers), `per_harmonic(v1, v2, ...)` (one per band, cycling), a bare Range (`per_harmonic` with the linear curve), an Array, or a Proc of the band index.
- Moving pans per band: `pan: per_harmonic(0.2.hz.lfo, phase: 0...1, rate: 1..2)` (a copy of the tone per band, `Tone#per_band_copy`; any LFO Tone or a Pitch; `rate:` for fixed frequencies).
- Code `lib/mb/sound/graph_node/filter_bank.rb` (node, router, outputs), `lib/mb/sound/per_harmonic.rb`, kernel `ext/mb/sound/include/mb_filter_bank.h` (fast_filter, fast_plan's `plan_filter_bank.c`), plan op `lib/mb/sound/plan/filter_bank_op.rb`; spec `spec/lib/mb/sound/graph_node/filter_bank_spec.rb`; help `help :filters`.

## Intent

Many filters at once as one thing: banks of bands in parallel or in series give harmonic resonances, parametric EQ, and vowels, which are front ends of it, never separate engines beside it.  It is built "with the future possibilities of multichannel/surround and a filter-to-graphnode refactor in mind", so it works on any number of channels and shows the way older filters become ordinary graph nodes.

## Current design

It is one node, one kernel, and one plan op for any set of SVF sections; outputs are written for N channels, and the node is the pattern filters follow as they become native GraphNodes.

### Bands

Each band is one SVF section (`mb_svf.h`'s design and step, the same as `filter(:bandpass, ...)`): a type (any `Filter::SVF` type, `:bandpass` by default; `:peak`, `:notch`, shelves, and passes for EQs), a frequency, a width, and a linear gain (Decibels read exactly), each a number or a node read every sample.  Frequencies have a harmonic layout, f = F (1 + R h): F a frequency, R a ratio (numbers or nodes, shared by every band or per band), h the band's harmonic offset (its index for `bandpass_series`/`peq_series`, 0 for explicit frequencies), so a moving fundamental is one signal read by every band rather than N multipliers.  Widths are kept as (mode, value): Q, octaves (Q = 0.5 / sinh(bw w0 ln 2 / (2 sin w0)), Cookbook's), or Hz (Q = f / bw).

### Outputs, written for N channels

The bank mixes every band into C output channels with a per-band gain vector.  C is 1 unless `pan:` or `channels:` says otherwise.  Stereo pans are positions -1..1 with a `ChannelMixer::PanLaws` law (`pan_law: :equal_power` default, `:linear`, `:minus_4_5db`): constant pans become the band's gain vector (PanLaws.gains), node pans are recomputed by the kernel with the same formulas whenever the pan moves.  For C > 2 the kernel already takes any constant gain vector per band, so nothing in the kernel or the plan op assumes two channels (surround placement is Open).  With C > 1 the DSL returns a `Channels` bundle of `FilterBank::Output`s whose `FilterBank::Router` (a `MultiOutput`, `Plan::MultiDescribable`) computes every channel in one kernel call, as multichannel Dynamics does.

### Topology

`:parallel` (the default) sums the bands (in double, one float32 rounding per output sample).  `serial: true` chains them (`peq`, `peq_series`): each band's output is rounded to float32 and fed to the next, as a `Filter::FilterChain` of SVFs does, so peq renders match the SVF chain the bank replaced bit for bit (Measurements).  Serial banks are mono and take no `normalize:`.  For the direct form, chain `filter(:peak, ..., structure: :biquad)`; the bank's front ends take no `structure:`.

### Normalization

`normalize: true` scales the output so pink noise (equal power per octave) keeps its power over 100 Hz-10 kHz (Formant's reference band): scale² = ln(100) / Σ g² P(Q), with P(Q) = 2 atan(√(4Q² - 1)) / √(4Q² - 1) the power an analog bandpass of peak gain 1 passes from pink noise (2 at Q 0.5, the atanh form below; ~π/2Q for narrow bands), so the level holds when bands are added, widened, or narrowed (`:bandpass` and `:bandpass_skirt` bands only).  The kernel keeps each band's term and recomputes the scale only on samples where a width or gain moves.  Overlap between bands is ignored (a sum of powers), so overlapping fixed-Q bands come out louder than the reference (Measurements).

### Front ends: band lists and morph tables (Formant)

The band settings come from one of two front ends in the same kernel: the band list above, or morph tables (Formant): S snapshots of each band's (ln f, ln Q, ln g), a morph position (0..1 across the snapshots, clamped), a shift in semitones added to ln f, and a width scale subtracted from ln Q (with Formant's normalization, -ln(scale) / 2 added to ln g).  `Formant` is a `FilterBank` subclass that builds the tables from its vowels; its kernel loop is the bank's morph front end.  Formant keeps its own normalization (each vowel's table normalized from its analytic response at construction, plus the width law); the bank's live rule is the general form of the same idea (a narrower band passes power in proportion to 1/Q) but ignores the overlap Formant's table normalization measures, so switching Formant to it would move its levels (Open).

### Moving pans per band (`per_harmonic` of a tone)

One LFO given to `pan:` moves every band together, so the bank swings as one sound; the maintainer, hearing that: "Break pan moving sounds like a normal pan.  It needs multiple lfos."  So `per_harmonic` has a third form, a tone with spreads: `per_harmonic(0.2.hz.lfo, phase: 0...1, rate: 1..2)` (the conservative API; alternatives in Open).

- Each band gets its own copy of the tone (`Tone#per_band_copy`): the same settings and a fresh state, reading the tone's inputs through new branches (a moving rate, a tempo LFO's timeline ports), `phase` cycles added to its starting phase and its frequency times `rate` (fixed frequencies only: tempo LFOs and node rates raise, pointing at a list of tones).
- Spreads are a number, a Range (an exclusive Range `0...1` spaces the bands evenly around the cycle: band i of N at i / N, so the first and last bands differ; inclusive Ranges reach their end), a list, or a per_harmonic Range or list.
- Random-phase and noise seeds of the copies are derived from the tone's own (seed + 1 + band, as unison copies), so the tone's printed seed rebuilds every copy.  A Pitch plays as its sine (`per_harmonic(0.3.hz, phase: 0...1)`).
- The value prints as written (`PerHarmonic#to_ruby`, the tone through the graph writer), and documents load it bit for bit; the tone itself is a pattern and isn't played (a tempo LFO's pattern keeps three unread Tee branches of the tempo node, as abandoned branches do elsewhere).
- Copying: `dup`, then GraphNode::IvarPreset's variables (names, recipe, Tee, plan membership) cleared, every Tee branch or knob reader replaced by a new branch of the same source, and the running state and caches reset.  A guard spec (`per_harmonic_spec.rb`, "shares no running state") samples six kinds of tones and their copies and fails for any instance variable a copy shares with its tone that isn't a value, frozen, or listed (`@tempo`, wavetables), so a new Tone variable holding running state is caught (checked by removing one reset: the spec named it).

### Kernel and rules

- `include/mb_filter_bank.h` (`mb_fbank_run`) is shared by fast_filter (`FastFilter.filter_bank(outs, x, config, signals, state, rate)`) and fast_plan (`OP_FILTER_BANK`, `plan_filter_bank.c`), with the exact Ruby mirror `FilterBank.process_ruby`.
- The node keeps its settings in a DFloat (`@config`: a header, then each band's type, parameter slots, constants, and channel gains, then any morph tables) and its state in another (2 integrator states per band, then the flush grid count, `MB_FLUSH_GRID`), both read by the C op each block, so sample-rate changes and rebuilds need no recompile.
- Node parameters are sampled once per block into a signal list (one entry per distinct node: a fundamental shared by 32 bands is read once) and bands refer to them by slot.
- Coefficients are recomputed only on samples where a signal changes, and only what reads it: a design setting (frequency, ratio, width, gain, morph settings) recomputes the designs; a pan recomputes once per distinct pan signal (bands sharing a pan node share its gains: the first band reading it computes them).  So one moving pan costs little more than a constant one (Measurements).  Specs compare the kernel with the mirror for pans moving while the design holds still, shared pans, and a pan node also read as a gain.
- Same output at any buffer size (state carried; flushes on its own 800-sample grid).  `node_traits memory: :short, carry: :snapshot` (the state; a snapshot of another band count starts fresh).  The bank ends when its input or any parameter node ends.

### Plan

`Plan::Op::FilterBank` (one dst per channel, `extra_dsts` for C > 1; the node is the op's object) fuses the bank with its input and parameter nodes and runs it inside lane groups (a voice per lane, one `run_lanes` call; each lane runs the kernel in turn).  Mono banks are `Plan::Describable` nodes; multichannel banks plan through their router.

### Toward filters as graph nodes

The refactor "filter to graph node" makes filters native GraphNodes instead of `Filter` objects run by `Filter::SampleWrapper` (which samples inputs into Hashes, forwards unknown methods to the filter, and asks `Filter` classes for their state through `SampleWrapper.filter_state`).  FilterBank is the pattern: a node class owning its kernel's state and settings as DFloats, describing itself to the plan layer, carrying state by snapshot, with design math (coefficients, responses) in class methods.  `FilterChain` stays for what isn't a graph node: Butterworth, HilbertIIR, and NoiseColor are chains of biquads outside the plan layer, and filters used outside graphs (Butterworth, FIR, HilbertIIR, NoiseColor, FilterChain, the envelope followers) stay Array processors.  `structure: :biquad` (Cookbook) stays as the direct form (its thumps on drums), as a node of its own.  The next steps are in Open.

## Measurements

Build and plan costs (Mac container, against the tree before the bank, master-ai 3314d3af, which ran `bandpass_series` as a parallel sum of SVF filters in a SampleWrapper):
- 32-band `bandpass_series(f0, count: 32, quality: 14.14)` on 10 s of noise at 800-frame blocks, best of 3 (old / new): fixed f0 0.256 / 0.054 s unplanned, 0.217 / 0.054 s planned; f0 an LFO 0.480 / 0.274 s unplanned, 0.487 / 0.249 s planned.  The hand-built sum of 32 `filter(:bandpass)` nodes (the same in both trees): fixed 0.256 s unplanned, 0.120 s planned; moving 0.506 / 0.283-0.302 s.  A moving fundamental recomputes every band's coefficients each sample (a tan per band); fixed settings cost about 3.5 ns per band-sample.
- 8 synth voices of dense_modulated.mid, each `bandpass_series(v.hz, count: 24, quality: 30)`, 8 s at 128-frame blocks, best of 3 (old / new, % of realtime): plans off 173 / 69, planned without lane groups 156 / 36, lane groups 143 / 33.
- Allocations per 128-frame buffer in steady state (unplanned and planned alike): 32-band bandpass_series, fixed or moving, 257 objects / 0; peq and formant 0 / 0.
- jit_bench --quick (one repeat, each tree): render means within noise (tunnel_vision 47.6 / 47.3% at 128 frames YJIT on, night_bus_flow 9.7 / 9.9%, dense 33.9 / 32.7%); night_bus_flow's scene builds (its peq) in two more alternating rounds of 2 repeats, slowest block YJIT on at 128 frames 17.3, 15.4 ms (old) and 14.9, 15.7 ms (new).
- Null tests against that tree (96000 samples, blocks cycling 800/128/367): formant and peq/peq_series bit-identical (formant also against the five-section kernel it replaced: one vowel, a five-vowel morph, morph, shift, and width moving, unnormalized); bandpass_series -138 to -141 dB re peak (band sums in double, node fundamentals multiplied in double).

Normalization accuracy (`filter_bank_spec.rb`, analytic responses): narrow bands hold within 0.3 dB (8 harmonics of 150 Hz at Q 40); overlapping fixed-Q bands add between peaks: +0.9 dB at Q 10 over 8 harmonics of 150 Hz, +1.0 dB at Q 20 over 16, +1.7 dB at Q 3 over 4.

Moving pans (Mac container, 24-band `bandpass_series(110, count: 24, normalize: true)` on noise, 10 s at 800-frame blocks unplanned, best of 3, two alternating rounds against master-ai 0db820b1 (its filter bank, Tone, and PerHarmonic code as at 6bb30a5f, recomputing every design on any signal change), old / new):

| pan | width 20.cents | Q 40 |
|---|---|---|
| constant (`-1..1`) | 0.060-0.063 / 0.055 s | 0.060-0.067 / 0.055-0.056 s |
| one LFO | 0.575-0.618 / 0.077-0.079 s | 0.293-0.298 / 0.078 s |
| 24 LFOs (per band) | 0.665-0.680 / 0.338-0.342 s | 0.386-0.395 / 0.336-0.339 s |

The 24 LFOs alone take 0.083 s; the rest of the per-band case is the bank plus 24 equal-power pan laws (a cos and a sin) per sample: 3.4% of realtime for 24 moving pans, 0.8% for one.  Allocations per 128-frame buffer in steady state: 0.8 objects for constant, one-LFO, and per-band LFO pans alike.

## Open and deferred

- The per-band tone API is the conservative choice, an open question.  Alternatives: a build block (`per_harmonic(0...1) { |p| 0.2.hz.lfo.with_phase(p) }`, general but wordier, and blocks typed in the console don't print back); copying by replaying the tone's recorded DSL calls (exact for any recorded node, but sound would depend on recording being on and fail for graphs built inside library code); a Proc (works today, prints, but documents refuse it without `trust: :code`); a list of LFOs (works today; prints every LFO).
- Formant on the bank's live normalization instead of its table normalization: would move Formant's levels (not measured), so it waits for a Bench A/B.
- Surround placement: a `place:` computing per-band gain vectors from `ChannelMixer::Position`'s laws (moving surround pans then add a law id per channel count); the kernel and plan op already take C > 2; comes with the surround project.
- A lane-major kernel (lanes run the kernel in turn today): comes back if lane-grouped banks show up in profiles.
- Filters as graph nodes, in order of payoff: `filter(:lowpass, cutoff:, quality:)` as a one-band bank, so a filter and a bank of them share one node, one kernel, and one plan op (keeping `Op::FilterSvf`'s lane-major kernel as the one-band fast path); `GraphNode::FourPole`'s state moving onto the node the same way.  Waits for the filter-to-graph-node refactor.
