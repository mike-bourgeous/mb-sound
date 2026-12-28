# Envelopes

<!-- summary -->
`MB::Sound::Envelope` (`fast_envelope`, mirror `Envelope.process_ruby`) is a state machine over curved segments landing exactly on target at whole samples: curves in signed dB (presets `:analog` default, `:snappy`, `:pad`, ...), shapes `:exp`/`:s`, multi-segment `env([[level, time, curve, shape], ...], release_at:, loop:)`, inputs `gate:`/`trigger:`/`velocity:`/`choke:`, and `.sensitivity(range | nil)` / `.no_velocity` in chains.  Constructors `adsr`, `env`, `amp_env`, `fm_env`, `filter_env`, `sq80_env`.  Kernel "runs" (stretches without per-sample parameter reads) apply while a parameter holds its value, whether a number or a held knob.  States carried into another envelope (rebuilds, plan check mode) go through `#restore_state`: as they are for the same segment layout, by stage and level for another.
<!-- /summary -->

## Quick reference

- `adsr`, `env([[level, time, curve, shape], ...], release_at:, loop:)`, `amp_env`, `fm_env`, `filter_env`, `sq80_env`; curves `:analog` (default), `:snappy`, `:pad`; shapes `:exp`, `:s`; inputs `gate:`, `trigger:`, `velocity:`, `choke:`; `.sensitivity(range)`, `.no_velocity`; `.legato` (overlapping notes and ties don't strike), `.legato(:touching)` (nor those end to end).
- Code `lib/mb/sound/envelope.rb` (kernel `fast_envelope`, mirror `Envelope.process_ruby`); spec `spec/lib/mb/sound/envelope_spec.rb`; plot one with `bin/plot_envelope.rb`; help `help :envelopes`.
- Carried state: `Envelope#restore_state(state, layout)`, `#state_layout`, snapshots carry their layout (`lib/mb/sound/envelope_plan.rb`); sweep `spec/lib/mb/sound/envelope_carry_spec.rb`.

The summary block above feeds the generated index (`design/notes/README.md`, `rake docs:index`).  Update it when behavior changes.

## Intent

Envelopes give notes their shape, and one engine stands behind every envelope in the library: every way of writing one, every voice, and every importer build the same thing, so an envelope means the same everywhere.  Segments land exactly on their level at their time, with curves in musical units.  Envelopes are played live, so any setting may be a knob, and a knob at rest should cost what a number costs ("holding = constant").

## Current design

### State machine and segments

`MB::Sound::Envelope` (`lib/mb/sound/envelope.rb`; kernel in `fast_envelope`, exact Ruby mirror `Envelope.process_ruby`) is a state machine (idle, attack, decay, sustain, release, choke, ended) over curved segments (a segment list with a release node) that land exactly on their targets at their times (whole samples).  Times, sustain, and curves take numbers, Lengths (Durations follow the tempo), or nodes; a change mid-segment re-plans the rest from the current level.

### Curves and shapes

- Curves are signed dB (bare numbers, or Decibels read as their dB: `curve: 60.db`), SuperCollider's curvature (`c = -d ln 10 / 20`): +60 falls like a 60 dB exponential, 0 is linear, negative swells; presets `:linear`, `:analog` [12, 60, 60] (default), `:snappy`, `:gentle`, `:swell`, `:dx`; `curve: 60`, `{ release: 30 }`, `[a, d, r]`, or `.curve(...)`.  There is no `GraphNode#db`: write `10 ** (node / 20)` to turn a dB node into gain (`Numeric#db` makes Decibels).
- Segment shapes (`shape:` `:exp` default or `:s`, per stage `{ attack: :s }`/`[a, d, r]`, or `.shape(...)`): `:s` is smoothstep of the dB-warped phase (zero slope at both ends); a time change re-rates the phase so it still lands on time, target/curve changes re-anchor at the current level and phase, and after a re-plan, release, or retrigger a short Hermite slope carry (≤ 2 ms, `S_SLOPE_TIME`; ≤ 1% of the step, `S_OVERSHOOT`) avoids corners.  Presets `:smooth` (S, [0, 0, 0]: plain smoothstep) and `:pad` (S, [0, 12, 12]); a curve preset name also sets the shapes (`CURVE_SHAPES`), `shape:` applies after `curve:`.  S code is out of line in the kernel (`env_plan_s`/`env_sample_s`) so the exp loop stays fast (Measurements).
- Envelopes don't take tweening Curves: their segments are dB exponentials or smoothsteps in the C kernel.  A Curve's name given as an envelope curve (`adsr(curve: :quad_in)`, a song writer's guess) raises with `Envelope::Curves.tween_hint`: the preset bending the same way by the Curve's midpoint (:swell slow first, :snappy fast first, :smooth for S-curves, :linear), dB curves, and `adsr(...).ease(:quad_in)`, which bends the whole envelope's level.

### Multi-segment envelopes

Every constructor and the Notes versions take `env([[level, time, curve, shape], ...], release_at: k, loop: j)`: segments `:t1..:tN` (2-16), levels relative to the velocity peak (bipolar fine), the level before `release_at` (default: the last segment) is the sustain.  `loop:` (index, name, or true) makes the segment before the release jump back while held (kernel config's optional 10th value; a loop at the release index runs straight into the release, the SQ-80's CYC; at most 16 loop jumps per sample, so zero-length loops sustain).  Curves/shapes not given per segment come from the preset by role (`Envelope.segment_role`: first = attack, others before the release = decay, rest = release; Hash keys may be roles or names); `[[1, a], [s, d], [0, r]]` is sample-identical to ADSR (specs per preset).  `Envelope#set_time`/`set_level`/`segments`/`names`; NoteEnvelope GM scaling goes through `set_time` by role.  Specs: `spec/lib/mb/sound/envelope_segments_spec.rb` (also in memcheck).

SQ-80 panel units: `MB::Sound::SQ80` (`lib/mb/sound/sq80.rb`: `.time` from the manual's chart, `.level`, `.env_options` with LV lin/exp, T1V, TK via `SQ80::TimeScale` nodes, second release, cycle, loop; UNVERIFIED values are constants), `sq80_env(**panel)` and `v.sq80_env(**panel)` (`restart: true` = `retrigger: :zero`: every note starts from 0, the SQ-80's ENV restart; kernel flag `FLAG_ZERO`, off by default).

### Inputs, notes, and endings

- Inputs are signals: `gate:` (edges), `trigger:` (rising edges to > 0; negative values reserved), `velocity:` (read at the note start, mapped by a `sensitivity:` Range, `velocity_scale: :linear`/`:db`), `choke:` (3 ms, linear), `lift:` (release velocity at the release start: release time × 2 ** ((0.5 - lift) × 2), off by default); `.legato`.
- `retrigger: :add` (or `.retrigger(:add)`) makes a note that starts while sounding attack to the energy sum sqrt(level² + peak²) (capped by `ADD_LIMIT`, so rolls level off within +3 dB of one strike; never below the current level) instead of its own peak (the default), so soft re-strikes of ringing notes don't drop (`#velocity_peak`/`#retrigger_peak` predict peaks).  Its knob shows 0, from where it is; turned away and back it adds again (`Unsaid`).
- Without a gate, notes release `hold:` seconds after they start (default 2 × (attack + decay), at least 0.1; `false` forever); without gate or trigger it's a one-shot (then `#sample` returns nil); gated and triggered ones never end (`#idle?`); Notes envelopes end their graph on an 800-sample grid once their stream is over and every envelope of the Notes is idle (`midi.md`, Envelopes and Synths).
- `hold_last: true` (every constructor and the Notes versions, or `.hold_last`; kernel flag `FLAG_HOLD_LAST`/`ENV_HOLD_LAST` = 256, in `fast_envelope`, the Ruby mirror, and the plan op, whose quiet-idle skip writes the held level): idle and ended stages keep the level where the last segment (or a choke, so 0) landed instead of outputting 0, from the landing sample on, frozen even if that segment's level is a moving node; the next note starts from it (a zero-length first segment jumps).  It exists for knob-driven pitch dives such as `v.env([[0, 0], [0, 0.01], [knob(:dive), 0.25]], release_at: 2, hold_last: true)`.  Off by default.  With it, `#idle?` is true at any held level once the envelope has finished (so Notes/Synth voice reuse is unchanged; the amp envelope decides), and a held one-shot reaches `:ended` (`#ended?`) but `#sample` keeps returning its level instead of nil, so it never ends a graph.  The name: `hold:` is already the time to the release of gateless notes, so the option says what is held.
- Velocity helpers: `#sensitivity` reads the range without arguments and sets it with one (`.sensitivity(0.8..1)`, `.sensitivity(-12.db..0.db, scale: :db)`, `nil`/`false`/`0` to ignore velocity; alias `velocity_range`, since `#velocity` is the input reader), `#no_velocity` clears it; both chain and work on Notes envelopes before they play (a pitch dive of `[-1, ...]` lands on exactly -1 instead of -1 × the velocity peak, e.g. -0.875 from `v.env`'s 0.5..1 range).  Why a helper rather than a new default: "Pitch env on attack might want velocity, so I would just change this call site. Maybe add a fast helper to change or clear velocity sensitivity."

### Constructors and recipes

- Constructors (`EnvelopeMethods`, defaults 5 ms / 0.2 s / 0.7 / 0.3 s): `adsr` (generic, sensitivity 0..1; `node.adsr` multiplies; `hold:` and `curve:` for the gateless release and the shape), `env` (0.5..1), `amp_env` (release +40, -18..0 dB velocity), `fm_env` (`:dx`, sustain 0), `filter_env`/`filt_env` (outputs the cutoff multiplier 2 ** (env × `depth:` octaves; a number, `#to_octaves`, or a node), default 2).
- **How notes meet** (midi.md, "How notes meet"): an envelope on notes strikes at a struck note and goes on through a legato one.  `#legato`, a knob of each (`turn :"bass/env/legato", false`): false takes a legato note as a struck one.  Unsaid it is true (or what `synth(legato:)` says), whatever the envelope's shape: a joined line on one whose sustain is 0 dies away as one note, and a sound that shouldn't has a sustain or `.legato(false)` in its definition.  `#retrigger` 0..1 says how far down it starts when struck while the last note still sounds: 0 from where it is, 1 from zero; unsaid, by the attack, 1 - 10 ms / attack (`QUICK_ATTACK`; 0 up to 10 ms), the number its knob shows.  The dip is the choke before the strike (3 ms from full to zero; `Notes::Strikes` works it out from the notes and the envelope's times, so its own inputs and the waves, which start over from silence, agree at any buffer size); the kernel is as it was.  An envelope with a gate and trigger of its own strikes at every trigger, or with `legato` at none while its gate is up.
- Recipes (graph-io) record Envelope's and NoteEnvelope's chained setters (`Recipe::Surface.classes`: `.hold_last`, `.legato`, `.retrigger`, `.curve`/`.curves`, `.shape`/`.shapes`, `.sensitivity`/`.velocity_range`/`.no_velocity`/`.set_sensitivity`, `.set_time`, `.set_level`, NoteEnvelope `.gm`; readers and plumbing exempt), so they print back in `to_ruby` and graph documents.
- Plot with `bin/plot_envelope.rb` (`--compare`, `--print`, `--shape s,exp,exp`).

### Kernel runs: held parameters count

The kernel's runs (the samples until a segment lands, computed without per-sample parameter reads and re-plan checks; `mb_envelope.h`, shared by FastEnvelope and fast_plan) apply while an exp segment's time, curve, and level (and the hold without a gate) hold their value, a sustain's level does, or the envelope is idle; the gate, trigger, and choke are still read every sample.  A parameter given as a signal (a knob, a Constant) counts while it holds the value it has where the run starts (`env_steady_end`): the run ends where it moves, and the per-sample path takes over, bit for bit the same either way (the Ruby mirror has no runs).  Why: "holding = constant": a knob at rest should cost what a number costs, so binding an envelope literal to a knob doesn't make a patch slower.  A run requires an exp segment: a running segment whose shape became `:s` (a `.shape` change mid-segment, or a carry from an exp envelope into an S one of the same layout) re-plans in C as in the mirror.  Spec: `envelope_segments_spec.rb`, "runs on held signal parameters" (numbers vs held Constants vs the mirror, and a mid-block move), and a spec comparing numbers against the same values as signals.

### Carried states (`#restore_state`)

A kernel state's segment index means something only in its own segment list, and Notes envelopes' lists vary (a SoundFont preset's volume envelope has three to five segments: a delay and a hold only where the zone has them).  Plan snapshots carry the envelope's layout (`#state_layout`: segment count, release node, loop node) as their extra, and every restore (Session::Carry's rebuilds, plan check mode, the render pane's copies) goes through `#restore_state`, the one place state enters an envelope from outside:
- The same layout copies the state as it is (sample for sample).
- Another layout translates it by meaning: a segment before the release maps to the one as far before the new release (a decay stays a decay; earlier ones clamp to the first), a release segment to the same place in the new release (clamped to the last), a sustain becomes the new decay (gliding to the new sustain level instead of jumping), each from the level the note has and over the new segment's whole time (position 0, re-planned); idle, ended, choking, and pending states keep their stage.
- The index is clamped to the list at the end, so the kernels never see one outside it; both still refuse one given directly (`Segment index N out of range in envelope state`).

Why: a playing track given another SoundFont preset (`track :vox, sf2(font, preset: 42)` after one with a hold segment) would otherwise carry lanes idle at segment 3 of a four-segment envelope into a three-segment one; the plan's quiet-idle skip never runs the kernel, so the error would come bars later, on the first note the allocator gives such a lane, and stop the player.  Specs: `envelope_carry_spec.rb` (every stage of seven layouts carried into every other, played on under `Kernels :check`), carry_spec's two-preset SoundFont swap, and SessionFuzz's redefinition to synth or sampler patches with other envelope layouts.

### Inspection and the preview

`lib/mb/sound/envelope_preview.rb`, details in sound_design_ui.md, The envelope preview: `#param_info` lists the segment times in seconds (knobs by name, Notes envelopes before GM2 scaling) and the levels that aren't fixed; `#preview_data` the settings as plain values; `#playhead_state` a note's stage, segment, and position from the kernel state.  `Plot::Panels::EnvelopeView` draws a copy rendered at a low rate (2048 points) with the sustain held for 35% of the plot, breakpoints named in ms and dB, a playhead, and a velocity trace.  Envelope times, sustain, and release given as numbers in a track's patch can be bound to knobs (`bind :bass, amp_env: :attack`; sound_design_ui.md, Live literals): the same samples at the knob's starting value.

## Measurements

- Kernel cost per sample: exp 17.5 ns, S 22.5 ns (the S path out of line).  Runs on constant parameters: 9.2 → 3.5-3.9 ns/sample; signal parameters that move cost the per-sample path as before (GM-scaled synth envelopes have signal times).  (Measured when runs and S shapes landed; the old note gives no command.)
- The cost runs on held parameters target: every envelope literal of tine_piano bound as a knob cost +12% buffer CPU before held parameters counted.

## Open and deferred

- tine_piano with every envelope literal as a knob, re-measured with held runs: not recorded in this note; the +12% is the before figure.
- SQ-80 panel units marked UNVERIFIED (`SQ80` constants): wait for checks against his SQ-80 (sq80.md).
- `trigger:` negative values are reserved: no meaning given yet; comes back if a trigger needs a second kind of edge.
- Envelopes taking tweening Curves for their segments: not built (the kernel has dB exponentials and smoothsteps); `ease` covers bending the whole level.
