# Chorus and tremolo

<!-- summary -->
`sig.chorus(:juno1 | :juno2 | :juno12 | :lush, rate:, depth:, mix:, bbd: false)` (`GraphNode::Chorus`, self-contained in `graph_node/chorus.rb` and `chorus_nodes.rb` for a later effects project) is a Juno-60-style two-tap chorus returning a stereo bundle: mono in like the Juno, clean by default, `bbd: true` adds the board's filters and hiss.  `sig.tremolo(rate, depth:, shape:, phase:, stereo_phase:, seam:, seam_mode:, law:, smooth:, mix:)` (aliases `trem`, `amplitude_modulation`; `GraphNode::Tremolo`) is amplitude modulation on the library's LFOs (Hz or tempo-synced; named shapes or a drawn cycle of points), depth in dB down to a floor, `law:` :db, :linear, a blend, or a Curve, `seam: true` (about 3 ms; a Length or a fraction of a cycle too), `:random` glided over 3 ms, `:smooth_random`, `stereo_phase:` for auto-pan; it reproduces Sony Amplitude Modulation's renders to -37..-112 dB.
<!-- /summary -->

## Quick reference

- `sig.chorus(:juno1 | :juno2 | :juno12 | :lush, rate:, depth:, mix:, bbd: false)` (alias `juno_chorus`) returns a stereo bundle from mono input.
- Code `lib/mb/sound/graph_node/chorus.rb` and `chorus_nodes.rb` (self-contained); spec `spec/lib/mb/sound/graph_node/chorus_spec.rb`; help `help :effects`.
- `sig.tremolo(5, depth: 12.db)`, `tremolo(1.n8, shape: :square, depth: 0, law: :linear, smooth: 3.ms)`, `trem(1.n16, shape: [[0, 1], [0.25, -1], [1, -1]], seam: true)` (= `seam: :auto`, about 3 ms; `seam: 5.ms`, `seam: 0.1` a fraction of a cycle), `tremolo(1.bar, stereo_phase: 0.5)` (auto-pan), `tremolo(1.n4, depth: 0, law: 0.3)` (a blend, 0 linear to 1 dB) or `law: :sqrt` (any Curve), `shape: :smooth_random`; code `lib/mb/sound/graph_node/tremolo.rb` (the node) and `tremolo_methods.rb` (the DSL, LFOs, drawn tables); spec `spec/lib/mb/sound/graph_node/tremolo_spec.rb`; help `help :tremolo`, `help :effects`.

The summary block above feeds the generated index (`design/notes/README.md`, `rake docs:index`).  Update it when behavior changes.

## Intent

(Proposed.)  Chorus and tremolo are library effects built from the library's own parts (delay lines, Tone LFOs, wavetables, curves, `blend`), never effect-private oscillators: "Build it on the existing LFO/wavetable shapes and `blend`; don't write a separate oscillator."  The chorus plays clean by default, with the hardware's color opt-in; the tremolo is both an instrument effect and what importers map foreign amplitude modulators onto, so it reproduces them closely.

## Current design

### Chorus (`GraphNode::Chorus`)

`sig.chorus(:juno1 | :juno2 | :juno12 | :lush, rate:, depth:, delay:, dry: 1, wet: 1, mix:, bbd: false, cutoff:, hiss:, seed:)` (alias `juno_chorus`; self-contained in `lib/mb/sound/graph_node/chorus.rb` and `chorus_nodes.rb` so a later effects project can move it) is a Juno-60-style chorus: one MultitapDelay (sinc reads) with two taps swept by triangle Tone LFOs, the right inverted, each added to the dry signal; returns a stereo bundle.

- Modes are Pendragon's Juno-60 measurements (I 0.513 Hz, II 0.863 Hz, both 1.66-5.35 ms; I+II 9.75 Hz over 3.3-3.7 ms, alias `:juno_i_ii`); `:lush` (`:juno3`, `:stacked`; not on the hardware) runs I and II at once, four taps, two per side at equal power (`rate:` an Array of two or a number for the first).
- Mono in like the Juno: a stereo input is averaged for the delay line while the dry keeps its sides (not run per channel; >2 channels raise).
- `rate:` takes Hz, Pitches, Durations (tempo sync), or nodes; `depth:` scales the sweep (number or node); `mix:` (0 dry .. 1 wet, number or node) multiplies `dry:` by 1 - mix and `wet:` by mix.
- Clean by default (the maintainer's choice); `bbd: true` adds the Juno-60 board's fifth-order lowpasses before and after the delay (all-pole cascades from Holters and Parker, DAFx-18, table 1; wet path -3 dB at 5.42 kHz, `cutoff:` moves it, scaling every pole) and -72 dBFS hiss (`hiss:` a level, `-72.db`, bare numbers linear).  Both sides' hiss derive from one seed (`seed:` or one drawn from MB::Sound.seed, the right side seed + 1), so graph-io prints one `seed:`.
- When the input ends the chorus plays the delay tail (+50 ms) and ends; the hiss fades out then, or once every Ringdown/Synth upstream ended, so script file renders stop on time.

### Tremolo (`GraphNode::Tremolo`)

Amplitude modulation as a library effect, and the node the .acd converter maps Sony Amplitude Modulation onto (it had built one from looping dB tweens, `acd/map/effects/amplitude_mod.rb` on `research-acd-format-linux`).

- **Gain.**  `GraphNode::Tremolo` multiplies its input by a gain that a modulator m (-1..1, clamped, so a band-limited square's ripple never lifts the gain over unity) moves between unity (m = 1) and the trough (m = -1); u = (1 - m) / 2.  `law: :db` (default): gain dB = trough dB x u, the trough stopping at `floor:` (-80 dB); `law: :linear`: gain = 1 - (1 - trough) x u, the classic tremolo, which reaches silence for a full cut.  Stateless (`node_traits memory: :none`), Numo in reused buffers, a plan boundary (no `plan_describe`).  Ends with its input.
- **Law blends and curves.**  `law:` also takes a number from 0 (`:linear`) to 1 (`:db`), blending the two laws' gains ((1 - b) linear + b dB, each with its own trough: the dB one stops at the floor), and a Curve or curve name (`Curve.from`; `:sqrt` (`Curve.power(0.5)`), `:sine_out`, `:bounce`, `Curve[:back, overshoot: 0.3]`): gain = trough + (1 - trough) x curve((m + 1) / 2), the curve mapping the LFO from its bottom to its top onto the way from the trough to unity, so `Curve[:linear]` is `:linear` (within float rounding) and overshooting curves pass unity (the gain stops at 0 below).  Why: "More likely I'd want to blend somewhere between the two modes' extremes, or use other easing curves like sqrt, bounce, etc."
- **Depth.**  `depth:` reads like a ducking amount (`Decibels.reduction_db`, as `duck(amount:)`): -12.db and 12.db are 12 dB down, a bare number is the trough's linear gain (0.25 = 12.04 dB down, 0 = a full cut, above 1 raises), `(-Float::INFINITY).db` a full cut; a node gives the trough's linear gain per sample.
- **Rates** are read by `ModulationLfo.rate_tone`, the one rate reader for phaser, flanger, rotary, and tremolo, which adds a Length per cycle (`tremolo(0.25.seconds)`).
- **The LFO is a library Tone**: `Tone#lfo` for Hz (a number, Pitch, or node; band-limited shapes fade their band-limiting in above 15 Hz as for any LFO), `Duration#lfo`/`NodeDuration#lfo` for musical lengths (locked to the timeline), in the per-voice LFO's shapes (`Notes::LFO_SHAPES`: `:sine` default, `:triangle`, `:saw`, `:square`, `:random` = a square through `sample_hold`, seeded), with `phase:` (`Tone#with_phase`; every named shape is at its middle rising at phase 0) and `smooth:` (`GraphNode#smooth` on the LFO).  One LFO per distinct channel phase, shared through Tees.
- **Random shapes.**  `shape: :random` glides over 3 ms (`TremoloMethods::RANDOM_SMOOTH`, through `#smooth`'s S-curve): each held level is reached 144 samples after its edge; `smooth:` overrides it (`smooth: 10.ms`), `smooth: 0` keeps the hard steps.  Why: plain sample and hold stepped audibly ("random seems like it might not be smoothing"; "I was looking for 3ms smooth originally").  `shape: :smooth_random` (alias `:wander`): the same seeded values glided along `#smooth`'s S-curve over one cycle, so each value is reached at the end of its cycle and nothing steps; it needs a fixed rate (a node rate raises, pointing to `:random` with `smooth:`).  These are Tremolo's own names (`TremoloMethods::SMOOTH_RANDOM`).
- **Drawn shapes**: `shape: [[x, y], ...]`, x in 0..1 (rising; two points at one x jump), y from -1 (trough) to 1 (unity), straight lines between points (so straight in dB under `:db`, as Sony draws them), wrapping from the last point to the first.  `TremoloMethods.drawn_table` samples the shape into a 16000-sample cycle `Wavetable` (`mips: false`, `:linear`; a multiple of 1000 so Sony's thousandths and the seam's ends land on samples), kept per shape and seam (64 at most), read by `Tone#wavetable`; a jump takes one table step (1/16000 cycle, 3 samples at 1 Hz).  No band-limiting: at audio rates the gain aliases like Sony's.  `drawn_value`/`seamed_value` are the exact evaluators the table comes from; `drawn_table` takes no `true` seam (no rate there).
- **Seams** (`seam:`, drawn shapes only) blend the wrap so a jump at the wrap doesn't click.  `seam_cycles` (`TremoloMethods.seam_cycles`): `true`/`:auto` give `TremoloMethods.auto_seam(rate)` = (0.1^-4 + (0.003 s x rate)^-4)^(-1/4) cycles (about 3 ms with a smooth knee: "Like 3ms-ish ... a default of 3ms if .1 is longer, or .1 if .1 is shorter than 3ms, maybe with a smooth knee"); a Length (`3.ms`, `1.n64`) that long at the rate (a tempo rate at the current tempo), at most a whole cycle; both rounded to an even number of table samples (at least 2), raising for a node rate (`:auto` on a node rate gets 0.1); a number stays a fraction of a cycle.  `:auto` is computed from the rate when built.
- **Seam modes.**  `seam_mode: :line` (default): a straight line from the shape's value seam/2 before the cycle's end to its value seam/2 after its start, whatever the shape does in between.  `seam_mode: :jump`: takes out only the jump between the graph's last and first values, as Sony's "blend graph edges" does: the shape's value plus `-J (x - (1 - h)) / seam` before the wrap and `J (h - x) / seam` after it (J = last value - first value, h = seam/2), clamped to -1..1, so both sides meet at the ends' average (`TremoloMethods.seamed_value`, `.end_value`); a graph whose ends meet plays as drawn.  Sony's "blend graph edges" is `seam: 0.1, seam_mode: :jump`; the two modes agree only on a sawtooth (Measurements).  The converter's `AmplitudeMod.blended` (extra points) becomes this option.
- **Stereo.**  `stereo_phase:` (cycles): the right channel's LFO leads (Sony: right(t) = left(t + phase)); a mono input becomes a stereo bundle when it is nonzero; N channels lead by k/(N-1) of it.  Excluded from per-channel dispatch (`ChannelDispatch::EXCLUDED`) since it builds the per-channel LFOs itself.
- `mix:` goes through `#blend` (linear crossfade); without it no blend nodes are built.  Settings read graph document params at build time (`GraphNode.build_setting`: phase, stereo_phase, seam, points).
- Same samples at 800, 367, and 1-sample buffers (spec).

## Measurements

Chorus cost, % of realtime at 128/512-sample buffers: 2.7/2.5 (`bbd` 4.3/3.3, `:lush` 6.0/5.2, `interpolation: :cubic` 1.0/0.7).

Tremolo cost (thread CPU, Linux 7950X under other load, `1.constant` source): 800-sample buffers 17 ns/sample (sine, `:db`), 25 (drawn with a seam), 32 (`:linear`), 36 (depth node); 128-sample buffers 77-110 (a plain `src * 5.hz.lfo` costs 8 / 38).

Tremolo rates through `ModulationLfo.rate_tone`: the same samples as the tremolo's own rate reading for every rate kind (Hz, Pitches, musical lengths, nodes, `knob.bars`, drawn shapes, :noise, stereo, and a 96 kHz input), checked when the readers were unified.

Random shapes, on the Bench pad at 18 dB depth: sample and hold steps up to 0.64 a sample; `:smooth_random` largest step 2e-4 a sample.

`auto_seam`: 3.00 ms up to 8 Hz, 2.96 ms at 16 Hz, 2.53 ms at 33 Hz (the knee), 1.54 ms at 64 Hz, 0.1 of a cycle from about 200 Hz.

Against Sony Amplitude Modulation: the maintainer's one-knob reference renders of the effect (16 tracks; private) through the converter's dry lanes (`AudioRender.build(fx: false)`), the decoded settings mapped as `tremolo(sync ? 1.n4 * period_beats : rate, depth: amplitude.db or 0, shape: points.map { |x, y| [x, 1 + y / 50.0] }, stereo_phase:, seam: blend_edges, law: :db) * wet`, then the converter's one-pole lowpass and dry, nulled against his stems (seconds 12-20 left out: a probe segment there doesn't null even through a constant gain, a dry-lane difference).  The scripts are scratch (not in git); the comparison is reproducible from the converter's decoder and these mappings.
- Every track -37 to -112 dB (the converter's tween mapping: -11 to -45 dB, its levels +0.7 dB on blended tracks and -1.7 dB at -inf), levels within 0.03 dB.
- Amplitude -inf plays as -80 dB (the trough slope on the -inf render, 158 dB per cycle; the converter used -120 dB): the `floor:` default.
- Unsynced rates run at an integer period of floor(48000 / rate) samples (the 6.5 Hz preset: -15.7 dB at 6.5 Hz, -42.1 dB at 48000/7384 Hz, -11.5 at 48000/7385); tempo-synced periods at 120 bpm are whole samples already.
- `stereo_phase:` lead measured on the 0.2 render.
- Seams: the `:line` reading matched Sony's 1 Hz ramp render only (-24..0 dB: -1.2 dB at 0.95 to -22.8 dB at 0.05 in a dB-straight line).  The .acd study's readouts (four render sets) show the plug-in takes out only the jump, over the last and first 5% of the cycle, and plays a graph whose ends meet as drawn (one on/off pair nulls at -95 dB); the straight line cut 7.4 dB off a trough at the wrap.

## Open and deferred

- `seam_mode:` default: `:line` stays; `:jump` (Sony's behavior) is held for his choice.
- The .acd research's FX map emits `seam: true` for Sony's "blend graph edges" and needs `seam: 0.1, seam_mode: :jump` when it next renders through the library.
- Tremolo `law:` default: `:db` stays, though he'd pick linear at full depth "90% of the time"; a default change waits for a Bench A/B.  Which way the blend number runs (0 linear, 1 dB) is also his question.
- `:smooth_random` on `Notes#lfo` (per-voice LFOs): not there; his question.
- Tremolo `plan_describe` (fusing it into plans): not built; comes back if tremolo shows up in plan profiles.
- Chorus `bbd:` hiss level -72 dBFS is UNVERIFIED (no measured noise floor found); comes back with a measured Juno-60.
- Moving the chorus into an effects project's own module (why it is self-contained): waits for that project.
- Band-limited drawn tremolo shapes at audio rates: not built (Sony aliases too); comes back if audio-rate drawn tremolo is used as a sound.
