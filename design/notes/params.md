# Params: one declaration record (`MB::Sound::Param`)

<!-- summary -->
`MB::Sound::Param` (`lib/mb/sound/param.rb`) is the one frozen declaration record: knob specs, MIDI control specs, script options, graph-document `param`/`knob` lines, rack knobs, ChannelMixer params, and ArgTypes signatures all build one.  Types and units come from the values (`2400.hz`, `-12.db`), names imply ranges, `(lo..hi).at(default)` is the canonical ranged default, Integer ranges are steps; one range mapping, `Param::Scale`, maps positions along range and curve for params, knobs, controllers, ramps, crossfades, and velocity peaks, and `MB::Sound::ValueSource` is the one coercer and reader of values that move (numbers, knob names, knobs, nodes, params; one `value_at(pos, frame:, transport:, stream:)`).  Checks run at declaration, load, build, and turn (never per sample), through `live_error`; a guard spec checks every declaration in lib/, presets/, and bin/.
<!-- /summary -->

## Quick reference

- Declare with `MB::Sound::Param` (knobs, options, document `param`/`knob` lines, rack knobs): units from values (`2400.hz`, `-12.db`), `(lo..hi).at(default)` ranged defaults, `Param::Scale` for positions.
- Read moving values through `MB::Sound::ValueSource` (`value_at(pos, frame:, transport:, stream:)`); checks run at declaration, load, build, and turn, never per sample.
- Guard `spec/lib/mb/sound/param_guard_spec.rb` checks every declaration in lib/, presets/, and bin/.
- A number the code wrote or left at its default gets its range from `Param.value_range(name, value, range, method:)` / `Param.for_value` (`param/settings.rb`: names table, time names, `Param::Settings` for DSL settings, envelope points, else a :guess); arrow keys step times and frequencies by `Param::KEY_RATIO` (`Param.key_step`, `UI::KnobTurns.turned`).

The summary block above feeds the generated index (`design/notes/README.md`, `rake docs:index`).  Update it when behavior changes.

## Intent

One description of what a setting means (its range, its unit, and how it moves), so every control (knobs, the inspector, the surface, MIDI controllers, script options, saved documents) agrees on what a value means and how a turn feels.  The unit is written once ("as long as it's not ambiguous or contradictory"), and values print back as the Ruby that declared them.  It must never cost anything per sample nor become a second schema beside itself: every way of declaring a setting builds this one description, and values are checked where they arrive.  How a declaration relates to the live value is open (below).

## Current design

Design sources: the library design draft (workbench `research/library-design/design-draft.md`, Params) and `typing-survey.md` (sections 3-4).  Library presets (Presettable classes, `Library::Index`, instruments as racks, shelves; library.md) build on the record.

### The record

`MB::Sound::Param` (`lib/mb/sound/param.rb`) is a frozen Data: `name, default, range, type, curve, unit, description, cc, implied, types, keyword, primary`.  `Param.declare(name, default, **opts)` is the line form every declaration shares; `ArgTypes::Param` is the same class (Signatures read `types`, `keyword`, `primary`, `default`).  Equality goes by `Param.value_key`, because Pitches are graph nodes compared by identity, so Data's own `==` wouldn't compare two 2400.hz defaults.

### Types, units, and ranges

- **Types from values** (`ArgTypes.classify`): 2400.hz is `:frequency`, 2.4.seconds `:seconds`, -12.db `:decibels`, 1.n16 `:duration`, notes `:frequency`; plain numbers `:number`, plus `:boolean`, `:string`, `:name` (Symbols).  `type:` is optional and types plain numbers (`type: :frequency` on 2400.0 means Hz); `unit:` is only for plain numbers.
- **Ranges**: endpoints of one type, going up; the default of the range's type and inside it (checked at declaration; a plain 2400 in a frequency range suggests `2400.hz`).  An Integer range with an Integer (or nil) default is stepped (`#stepped?`; graph documents' loose `20..10000` with a Float default stays continuous); an Array is a list of choices (an enum when Symbols).  Half-open ranges are allowed (script options like `2..`); knobs need both ends.  Continuous values use Float ranges ("Floats for continuous"; cutoffs typed, `(150.hz..8000.hz).at(2400.hz)`), and Integer ranges are for truly stepped values (seeds, voices, counts), so saved documents don't drift continuous values to Integers.
- **Ranged defaults**: `(lo..hi).at(default)` (`Range#at`, the canonical and printed spelling) and `default.in(lo..hi)` (on Numeric and the unit values: Pitch, Seconds, Samples, Interval, Phase, Duration, Tempo) make a `Param::Ranged` (its types checked when made; the declaration checks the default against the range), which every declaration unpacks.  No collisions: Pitch#at (amplitude) and Curve#in are other classes'; Tempos compare (`Tempo#<=>`), so tempo ranges build (`0.5.bpm..2.bpm`).
- **Units once**: `Param.unify_units` (in `Ranged#initialize` and `Param#initialize`, so every entry point: knobs, document lines, script options (their `allowed` range too), rack knobs, ChannelMixer params, ArgTypes signatures) gives plain Integers and Floats the one unit type among the range ends and the default: `(100..8000).at(150.hz)`, `(100.hz..8000).at(150)`, `150.hz.in(100..8000)`, `declare(:cut, 2400, range: 150.hz..8000.hz)` are all Hz; Rationals count as plain beside a non-ratio unit (`(1/16r..1).at(1.n8)`); plain numbers beside Decibels are linear gains (the dB rule; 0 or below raises: write it in dB).  Two unit types raise naming both (`100.hz..8000 with 2.seconds mixes a frequency (100.hz) and a length in seconds (2.seconds)`), and `type:`/`unit:` disagreeing with a typed value raise.  Printed forms stay fully typed.  `retype` of a Duration makes a Duration.
- **Names imply ranges** (`Param.names`, `NAME_KEYS`): without a `range:`, a param named like a common control takes the table's range and curve when its default has the entry's type.  Plain numbers never take typed entries (their unit is unknown: scripts use `gain:` in dB and `rate:` for sample rates) unless `type:` says the unit.  An explicit range always wins; `#implied` marks the rest, and printed forms leave implied ranges out.  Rack knob names look up their last segment (`:"dub/mix"` is `mix`).  The table (below; `morph` the newest entry):

| name | range | type |
|---|---|---|
| cutoff, frequency (freq) | 20.hz..20000.hz | frequency, exp |
| rate | 0.01.hz..50.hz | frequency, exp |
| resonance (reso) | 0.0..1.0 | number (lp4 scale) |
| quality (q) | 0.1..20.0 | number, exp |
| drive | -24.db..36.db | decibels |
| gain | -60.db..12.db | decibels |
| threshold | -60.db..0.db | decibels |
| mix, depth, sustain, morph | 0.0..1.0 | number |
| pan, feedback | -1.0..1.0 | number |
| width | 0.0..2.0 | number |
| detune | 0.cents..150.cents | interval |
| voices | 1..32 | number, stepped |
| attack | 0.1.ms..10.seconds | seconds, exp (also on MIDI CC) |
| decay, release | 0.1.ms..30.seconds | seconds, exp (also on MIDI CC) |

- **Times by name**: `Param.time_entry(name)` is the names-table entry of a setting named as a time (`Param::TIME_NAME`: attack, decay, release, or time, alone or at a name's end: `sweep_time`, `index_decay`; not `glide` (semitones in `resonate`) or `hold` (steps in `beats`)), the decay's for decays and releases, else the attack's; the fit patcher's widened times and the inspector's bound times use it.

### Curves

Canonical `:linear`, `:exp`, `:switch`, `:fader`; aliases `:lin`, `:exponential`, `:log`, `:db` (dB-linear), `:enum` (of `:switch`) (`Param::CURVES`, shared by Knob and ControlSpec).  Defaults by type: `:exp` for frequencies and times (seconds, samples, durations, tempos), dB-linear for Decibels (which is `:exp` over the gains they stand for), `:switch` for booleans, `:linear` otherwise.  A range touching 0 falls back to `:linear` unless `curve: :exp` is asked for (an error).

`:fader` is the "dB curve" for level knobs: `lo + (hi - lo) * pos * |pos|`, so a 0..4 level is 0 dB mid-travel, silence at the bottom, +12 dB on top, 12 dB per halving of the position.  Level and key level knobs always use it, so arrow keys, controllers, and meters step in dB; ramps and crossfades on it move evenly in position (C ramps through `Kernels.knob_ramp_fader`).

### Checks and `clamp: false`

Checks run where values arrive, never per sample: declaration (`Param::Error`, an `ArgTypes::ArgumentTypeError` whose suggestions print as did-you-mean), `#check(value, what:)` at load (document param overrides) and build (ChannelMixer settings), and at `turn` the Session's own range check (`Session::Knobs#warn_clamp`, not `Param#check`: it names the knob's range and the `knob ..., range:` line that widens it).  All go through `MB::Sound.live_error`: raise in scripts and specs, warn and limit live.  Defaults outside their range go the same way (limited live), so a wrong starting value shows where it is declared instead of being clamped silently.

**`clamp: false`** (on any declaration: `knob :wild, (0.0..1.0).at(0.5), clamp: false`, `param ..., clamp: false`) lets defaults, turns, follows, `#mod`, and checked values leave the range ("sometimes going out of bounds is interesting"); the range still scales MIDI controllers and the TUI.  Printed as `clamp: false`.

### Printing and saved forms

`#to_ruby` (`param :cutoff, (150.hz..8000.hz).at(2400.hz), description: "..."`) comes from `#declaration_args` (the argument texts; `Knob::Spec#call_args` is it with the knob's name, learned `cc:`, `takeover:`, `smooth:`, and the description only when asked: one declaration printer).  Values print through `Param.literal` (`MB::Sound::RubyValue` with `gains: true`, no writer state).  `#document_line(value)` writes a graph-document line in the same canonical spelling, typed as declared, at the document's value (GraphIO format 5, `:typed_params`, and later: `knob :cut, (150.hz..8000.hz).at(2400.hz)`); `#help_line` is the help text.  `#magnitude_range`, `Param.magnitude(v)` (base-unit numbers: Hz, seconds, gains, whole notes, semitones), and `#typed(number)` convert.  The repo's presets were rewritten to this form by `bin/save_presets.rb`.

### The declaration forms

| form | how it builds the record |
|---|---|
| `ArgTypes::Param` | is `MB::Sound::Param` |
| `Knob::Spec` | builds and carries `#param` (validation, typed values, names-table ranges) and its `#scale` (`Param::Scale` over its Float range: the hot paths' numbers; 0..1 and linear when the declaration has no range, :switch read as linear); adds only takeover and smooth; typed knobs print typed through `Param#declaration_args`; `#respec` keeps the declaration when only takeover/smooth change |
| graph-document `param`/`knob` lines | build Params at load (`spec[:param]`, `Document#declarations`; `spec[:value]` the base-unit number); documents write the canonical spelling with typed values, and format 4's `range:` lines still load |
| rack knobs (`knob :space, 0.3, ...` in a rack block) | through Knob::Spec, description in the Param |
| `ScriptRunner::Param` | carries `#param`; help text and option checks read its range (names-table ranges included); typed defaults parse; `ScriptRunner.declarations_of(path)` reads a script's declarations without running it |
| `MIDI::ControlSpec` | builds and carries `#param` (the mapped value's declaration; canonical curve names, `:exponential` an alias); `.from_param` builds one from a declaration |
| `ChannelMixer` class DSL (`param :position, default: 0, range: -1.0..1.0`) | builds Params; settings checked through `#check` |
| genre template `knob` tuples | `[default, options]`, built through Knob::Spec (the guard covers them) |
| Presettable classes | declare Params with `param` (built on first read; library.md); each preset entry carries them with the preset's values as defaults |

### Positions and one range mapping (`Param::Scale`)

`Param#position(value)` and `#value(position)` map values to 0..1 along the range and curve and back, so morphs, randomizing, and macros can work in position space and a cutoff moves evenly in pitch: `:exp` logarithmic (Decibels: even in dB), linear and stepped linear (stepped values round), choices by index, booleans at 0.5; outside 0..1 gives values outside the range.

`Param::Scale` (`lib/mb/sound/param/scale.rb`) is the one range mapping, so a knob, a controller, and a param on one range answer alike: a span `lo..hi` (may fall: inverted controllers, falling velocity ranges) along `:exp` or linear.  Class functions `.value(pos, lo, hi, curve)` and `.position(v, lo, hi, curve)` (Floats or DFloats, no allocation) serve hot paths; a Scale adds `#ramp_terms(from, to)` (`[k, a, b]`: the value `t` of the way is `exp((t * k + a) + b)` or `t * k + a`; what `FastArithmetic.knob_ramp`, `Knob#ramp_values`, and `Knob#value_at` compute, once per ramp in `Knob::Ramp#terms`), `#between(a, b, t)` (crossfades, `xfade` crossfaders, `Gesture#value_at`, rack follow maps), and `#shift(x, by, amount)` (`Knob#mod`, numbers or nodes).

| user | through |
|---|---|
| `Param#position`/`#value` | `Scale.position`/`.value` (choices, booleans, steps, and typing on top) |
| `Knob::Spec#position`/`#value` | its `#scale` (`#position` takes DFloats) |
| `MIDI::ControlSpec.map`/`#position`/`.from_param` | `Scale.value`/`.position`; a centered controller is two scales from its center |
| knob ramps (C and Ruby), `Knob#value_at` ramps | `#ramp_terms` |
| crossfades, gestures | `#between` |
| `Knob#mod` | `#shift` |
| `Envelope.velocity_peak` (the C `env_peak`'s mirror) | `Scale.value` |

Formulas are the ones the kernels and the controller map use: `value` is `lo * (hi / lo) ** pos` on `:exp`, `lo + (hi - lo) * pos` linear; `position` `log(v / lo) / log(hi / lo)` or `(v - lo) / (hi - lo)`.  Position 1 lands exactly on the range's end.  `spec/lib/mb/sound/param/scale_spec.rb` sweeps seeded ranges through Param, Knob::Spec, ControlSpec, and velocity peaks (the same values at the same positions) and checks the C ramp against `#between`.

### Values that move (`ValueSource`)

`MB::Sound::ValueSource` (`lib/mb/sound/value_source.rb`) is the one coercer and reader of values that may be "a number, a knob name, a knob, a Reader, or a node" (turn values, send levels, scene and section knob values, rack control ports, document params bound to caller values, clock speeds, followed tempos):

- `.coerce(value, what, read: :sample | :decision, numbers: (Range, Proc, or false), number_hint:, names: :keep | :check | :knob | false, knobs: session, channels:)`: numbers real, finite, and within `numbers`; knob names kept, checked, or resolved through `Session#knob!` (so aliases, track levels, primary controls, and did-you-mean come along); Knobs and Readers as they are; nodes followed per sample (`:sample`), or wrapped by `MIDI::Param.wrap` (`:decision`: knobs, tempo LFOs, constants, sums and products, clips, params; audio-rate nodes raise `NotAParam` with the follow-a-knob hint).  One message: `turn :cut takes a number, a knob name, knob(:x), or a node (got nil)`.
- `.value_at(x, pos, frame:, transport:, stream:, knobs:, now:)`: the one reader.  Symbols are plain values (lock styles, modes) unless `knobs:` names a Session whose knobs they are; `now: true` reads knobs at their current value (`Clock::Free`, a clock outside a Session).
- One signature for everything that moves: `value_at(pos, frame: nil, transport: nil, stream: nil)` (Knob, Knob::Reader, every `MIDI::Param` class, `Clip#value_at`); `Param::Graph` passes `frame:` to the knobs in its tree, so `knob(:x) * 2` as a clock speed reads its knob at the exact frame like a bare knob.
- Outside it: the per-node "must be a number or a node" checks inside DSL methods (their messages name the method's own argument) and `Knob::Reader` unwrapping outside these readers (`ValueSource.knob_of` for new code).

### Unit values on plain-number knobs

A preset's params are plain-number knobs (`cutoff 2400.0`), and help :knobs teaches `turn :cut, 3000.hz`.  `Session::Knobs#knob_value` reads a unit value of another type than the knob's by the knob's implied unit (`Param.implied_unit`: the spec's unit, else the names table's for its name or a time name like `sweep_time`, the rule the inspector shows units by): a Pitch on an Hz knob is its frequency, a Length on a seconds knob its seconds; anything else is refused through `MB::Sound.live_error` ("nothing was changed"), rather than followed as a sine and limited silently.  A typed value follows as a signal only with `follow:`; tagged signals (`v.freq`) follow.  Sweep: `knob_units_sweep_spec.rb` over every presets/ document's params.

### Ranges for a code's numbers

One function gives a number the code wrote (a `bind`, the inspector's entries) or left at its default its range and curve: `Param.value_range(name, value, range = nil, method: nil)` returns `[(lo..hi).at(value), from]` (`Param.for_value` the first).  Order: a declared range (:declared); the names table (:names); a time name (:time: every time reaches 0.1 ms..10 s); `Param::Settings` (:setting, `lib/mb/sound/param/settings.rb`: a DSL method's own setting, then the name alone; continuous settings without range metadata, from a compressor's knee and makeup to a reverb's room size, a tremolo's floor, a resonator's beat, chebyshev amounts; what's left out are counts, sample rates, Ranges, or arithmetic operands); envelope points (:envelope); else 0..4x the value (:guess).  The range widens to hold the value.

A tempo length (a `Sequence::Duration`, `3.n16`) gets the :musical kind instead ("Stepped musical values: 1/64 to 1 bar, straight, dotted, triplet; one value per detent"): `Param.musical_lengths`, the straight, dotted, and triplet notes from 1/64 to a whole note in order (19), as a list of choices with the value added where it isn't one, so a position step of one choice is one detent.

### Arrow-key steps

Arrow keys (`UI::KnobTurns.turned`) step a time or frequency knob (`Param.ratio_kind?`: typed seconds or Hz, or a plain number its name implies them for, `filter_decay`, `cutoff`) by a ratio of its value, `Param::KEY_RATIO` (a quarter tone, 2.9%; Shift a tenth of that; `Param.key_step`), instead of 2% of its position, to "tune within 50ms or better at 750ms" (Measurements).  A value at zero steps its position (a ratio can't leave zero).  Surfaces' faders and encoders keep position steps, which are fine already at their resolution.

### Declared parameters and cells (live knobs M1a)

Node classes declare their parameters (`GraphNode::Declared`, `lib/mb/sound/graph_node/declared.rb`; his pick, 2026-12-18: `param` and `option` on the class, as ChannelMixer's): each a Param (built on first read, so units exist; a Proc taking the node for units that depend on it, a map node's base), a tier (when a change lands: `:live`, `:switch`, `:note`, `:swap`), a role (how panels group it), an off value where 0 is special, `place:` (where the DSL call takes it: an argument index or a keyword, for printing values in place), and `read:`/`write:` (the node's value as written; how it reads a node instead).  `node[:cutoff]` is a `GraphNode::Parameter` (value, written, cell, path).  Declared so far: FourPole cutoff, resonance, drive; an ADSR Envelope's attack, decay, sustain, release (a NoteEnvelope's times before GM2 scaling; multi-segment envelopes none yet); a wavetable Tone's scan; Notes::Glide's time; MapNode's base and amount (`around`, graph_io and modulation).

**A cell is a Session knob named by its path** (`Session::Container`, `session/containers.rb`; plan.md section 1): inside a container (every track, from M3b; a named console player without graph documents) each declared parameter holding a number gets the knob `:"lead/filter/drive"` at that number, and the node reads it through `#attach_cell` before plans install, so a turn lands at the next block with no re-plan; a parameter given a knob (the instrument's panel param, `knob(:x)`) is that knob.  The knob carries a `Knob::Cell` (what the code wrote, what the definition holds), so COMPARE, REVERT, and `update!` work in situ (`session/sound_edits.rb`; his answer 1: "the baseline lives in each parameter").  Paths: the panel (`lead/cutoff`), a `.named` node (`lead/filter/drive`), a node by its recorded call and ordinal (`lead/env/attack`, `lead/lp4[1]/...`, counted from 0), a written cable's amount (`lead/filter/cutoff/env.amount`).  A Synth's lanes are the container's members: one cell every lane reads, matched by recorded call (build order); a lane of another shape keeps its numbers (container_lanes_sweep_spec over every shipped synth preset; it raised while only designed tracks had cells).  The channel copies of one call (a stereo bundle's `.lp4(800)`, a `ChannelGroup`) share one path and cell the same way, so a turn reaches every channel; a parameter the code gave per-channel numbers (`drive: channels(1, 2)`) stays as written, kind `:per_channel` (per-member cells wait for the shared core).  Live cables (`wire`, `GraphNode::Knob::Cable`, `knob_cables.rb`) live on the knob, computed once per span, so a patch never re-plans either.

**At the console** (live knobs M1a's UX test, 2026-12-19): a container's knobs show their values in their units as `ruby` prints them (`Knob#typed_text`: `6.db`, `900.hz`, `2.oct`, in notices, inspect, `knobs`, and clamp messages) and take them (a knob whose unit is `oct` takes `3.oct`, `dB` takes `3.db`); a panel knob passed straight into a declared time takes musical lengths and the exponential curve the other times have (`Container.time_unit`, `#time_curve`: the init voice's fdecay).  Paths may be Strings; one naming nothing suggests by its last segment, the shortest path first (`Session::Knobs#path_suggestions`), and lists only its sound's knobs.  `ruby :pad` prints a console player as its `bg` line with its values in place and its cables as `wire` lines; `ruby :"lead/filter"` prints a section as the `turn` and `wire` lines that set it.  A cell attaches unrecorded (`Recipe.quietly` in `Declared#attach_cell`), so a designed track prints, in `ruby` and in set documents, as its code wrote it (`env(0.002, 0.3, 0, 0.2)`, not `set_time(:attack, knob(...))` chains); a whole number prints as an Integer where the code wrote one.  A set saved with designed tracks reloads them designed (graph_io.md, Loading), the code's numbers their definition.  A save of a designed track keeps every edit playing (`Container#same_sound`) and says what the entry leaves out (inner edits and cables, until M1b's `with`).  `mute` on a cable's path is refused until M4.

Plans read a cell as they read any knob, a register read in C while it holds; while a cell made from a number holds (`Knob::Cell#literal?`), the four-pole's cutoff, resonance, and drive and an envelope's times and levels read its double, unplanned too, so it plays bit for bit as the number it replaced (plan_layer.md, Held params read in C; `plan/held_scalar_spec.rb`).  Measured against the numbers (console players, 40 blocks of 256): glide times and map nodes' bases and amounts were already bit for bit (their kernels take float32); a wavetable scan cell is within -135 dB (the tone kernel takes a double scan; its C reads a held register for free, its unplanned Tone path and mirror don't yet), and lp4's drive in the saturating modes within -135 dB (self-oscillation) and -143 dB (:feedback), since the cell goes through the `aclip` that keeps a live drive above MIN_LIVE_DRIVE.  Cells exist only in containers (every track's, and console players').

**Operands are cables** (live knobs M3, `session/operands_spec.rb`; plan.md section 5, his "map node = cable"): while a designed sound builds (`MapNode.operands_here?`: a container whose inner numbers are cells), an operator with a plain number makes a map node (`MapNode.operator`): `x * a` is `x.around(0, a)`, `x + b` is `x.around(b, 1)`, `x - b` and `b - x` likewise, and `x * a + b` or `b + x * a` composes into one node, `x.around(b, a)`, taking the intermediate's branch (it takes a new one if used after all).  The float steps are the Multiplier's and Mixer's (s × a, then + b; no + 0 for a base of 0), so a designed sound plays bit for bit.  A number on the left goes through the Constant `coerce` made (`@coerced_number`), so the recorder prints it where it was written.  Plain `at(lo..hi)` is a linear map node everywhere (`MapNode.at_numbers`: the knob at the center, the amount half the span); on an oscillator the range stays inside it outside a designed sound.  Written arithmetic (`MapNode#arithmetic?`) has cells only where it drives a declared parameter (its chain: the base the parameter's knob, `lp4/cutoff`, the amount the cable's, `lp4/cutoff/env.amount`) or is a level on a declared node's audio input (`Container#adopt_strip`: `lp4/input/saw.level`); an output level keeps its number.  A panel knob through arithmetic is a cable named by the knob (`lp4/cutoff/bright.amount`) around a trim.  A chain's base knob keeps the declaration of the parameter it drives (`Container#adopt_chain`: lp4's resonance 0..1, its cutoff in Hz), and a map node driving nothing guesses around its value (its declaration once asked the names table for `base`, a frequency: a resonance knob of 0.35..20000 Hz, the M3 UX test's bug 1).  An operator on something already arithmetic (`b - x * a`, `x * a + y * c + b`, `(x * a + b) * c`: `MapNode.arithmetic_node?`) builds today's Multiplier or Mixer, its numbers as they were, until he picks how such chains compose (the M3 UX test's design item 3); as map nodes they made knobs named by the operator (`lp4/cutoff/*.amount`) and a cutoff knob at 0 Hz.  `ContainerPrinter#print_arithmetic` prints turned operands in place (`* 1800 + 400`, `at(0.25..0.45)`, `500 + bright * 2000`).  `mod_scale`/`mod_sum` are gone: their slots are `around` cables.  Outside designed sounds operators build today's nodes (until M5 prints all arithmetic from map nodes).

**Every track is a container** (live knobs M1b and M3b, `every_track_spec.rb`, `every_track_ux_spec.rb`): `Session#container_track` gives every track one, so `compare`, `revert`, and `update!` work on kits, genre patches, struck and 808 instruments, graph documents, bound literals, graph tracks, and a track's own code through one path.  Its panel is the track's knobs ("track knobs counting as the panel until M5"): every knob TrackKnobs made for it (an entry's params, a kit's voices `:"drums/kick/decay"`, a build knob such as the init voice's sync) and every bound literal's knob, the literal being what the code wrote (`Container#panel_scan` at each build's end).  Its inner numbers (declared parameters) are cells from its first build, designed or not (live knobs M3b, his K2/K4: "every track's inner numbers are knobs now (no `design` needed first)"; `Containers.every_track`, a switch back that isn't public API: off, they are cells once `design` opens the track, in a console player, a graph track typed at the console, or where a `with` writes them, M1b's rule; specs of binding a node's number run so, tagged `every_track: false`).  `design` is the screen, and marks the track designed (`Session#designed_track?`: `ruby :name` prints its built graph).  **Listings zoom:** `knobs`, `knobs :lead`, the knobs pane, the poll's knob specs, set summaries (`clear_set`, `demo`, `now`), the inspector's knob list, and a keyboard's slider columns (`Controls::Layer#panel_knobs`) show the panel (`Session::Knobs.panel_knob?`: not a cell of a named or unnamed node); `knobs :lead, :all` and `knobs :all` add the inner numbers (his word, "all"), and a section path (`knobs :"lead/filter"`) lists everything under it.  The inspector's and the surface's DESIGN pages show inner numbers on their node rows as before, now live instead of bound on the first touch.  A voice of another shape than voice 0 keeps its numbers rather than refusing the track; voices whose nodes match voice 0's in class and order share its keys even when their calls were counted elsewhere (a live monitor's lanes).  A new instrument resets the cells' definition to its own values, said nowhere (his "Always reset"), its inner cells' new values landing with it as its param knobs do (`Container#reset!`'s moves, TrackKnobs' landings: until then the playing build reads the same cells); the same instrument or code again is a re-run (on a track `design` didn't open, the panel's knobs carry quietly as before: `rerun!(panel: :carry)`).  An attack lead (`lead: :attack`) reads an attack cell's definition.  COMPARE and REVERT count a turn still on its way (in the same block, queued for a launch point, a kit tune waiting for its rebuild: `SoundEdits#edit_value`, the queued turn's value) and land with it; on a build knob (a kit's tune) they rebuild its tracks through `Arrangement#turn_build_knob`, as a turn does (setting the knob alone changed nothing heard: the kit played on tuned).  A build knob's queued turn says so: `lands 2:1 (queued); rebuilds :drums there`.

### Guard

`spec/lib/mb/sound/param_guard_spec.rb` (lib: ArgTypes signatures, every ControlSpec, ChannelMixer params, genre knobs, the names table, and every literal `knob` call in lib/ and bin/ (song blocks, racks, help; `ParamGuard.source_knobs`, skipping calls whose arguments are variables); presets/: every document's param and knob lines) and `spec/bin/param_declarations_spec.rb` (every bin/ script's options, read in forks with `ScriptRunner.declarations_of`; `bin/sound.rb` and `bin/alloc_audit.rb` have no helper) check each Param with `spec/support/param_guard.rb`: default in range, a help line, a knob (numbers with a bounded range or a default inside 0..1), a document line that loads back equal (numbers and unit values), and `to_ruby` that parses.

### What each mechanism rules out

| lesson | mechanism | class ruled out |
|---|---|---|
| Six declaration forms disagreed (`:exp` vs `:exponential`, units in descriptions, unchecked defaults) | one record built by every form, one curve table | drifting schemas and curve names |
| Pitches are identity-compared graph nodes | Param/Ranged compare `value_key`s | equal declarations comparing unequal |
| Data#with re-runs initialize with every member, including the carried Param | pass changes as arguments (`to_control_spec(cc)`), `Spec#respec` rebuilds | stale nested records after `with` |
| Marked strings from documents carry ivars that `Ractor.make_shareable` deep-freezes | copy with `String.new` before freezing | freezing the loader's state through a description |
| Names applied to plain numbers would misread units (`gain:` in dB, `rate:` a sample rate) | typed table entries only for typed values or `type:` | silent unit mistakes from names |
| Declarations made while mb-sound loads (ControlSpecs, mixer classes) | fast paths before ArgTypes, `NAME_KEYS` before building the table | load-order NameErrors |
| Every declaration needs a reader check | guard spec over lib/, presets/, bin/ | params that can't become knobs, help, or document lines |
| Silent clamps hid a wrong default (moving_params `:hits` 0 in 1..3) | defaults checked where declared, through live_error | wrong starting values |
| Knobs declared inside song blocks never reach a script-option guard | Prism scan of every literal `knob` call in lib/ and bin/, read as a document knob line | bad knob declarations outside script options |
| A nil default with an Integer range printed values as Integers (stepped) | documents declare params with their value; continuous ranges written as Floats | Integer drift through saved documents |
| Nine copies of the exp/linear range math answered differently on one range | `Param::Scale` | knobs, controllers, and params disagreeing |

## Measurements

- Guard coverage (counted with `param_guard_spec.rb`'s selections at 8af19c6a5): 8 ArgTypes params, 23 ControlSpecs, 8 mixer params, 15 genre knobs in 6 genres, 328 param and knob lines in 88 preset documents, 53 literal `knob` calls checked and 6 skipped (variables).  bin/ options (ec6e515e6, not recounted: `spec/bin/param_declarations_spec.rb` reads them in forks): 521 options in 137 scripts (239 knobs, 195 document lines, 9 with names-table ranges, 239 without a range).
- Format 5 rewrite (da2bdcdec): all 47 presets then in the repo rendered the same as their format-4 files (60 buffers of 800, md5 per preset), and set/rack presets' knobs kept their numbers.
- `Param::Settings` (c7a883ffe): the audit found 93 continuous DSL settings without range metadata, all now in the table; 18 left out (counts, sample rates, Ranges, arithmetic operands).
- Arrow keys at 750 ms (c7a883ffe; arithmetic): 2% of position was +194 ms on a 0.1 ms..10 s exp range (`750 * (1e5 ** 0.02 - 1)`) and +40 ms on a declared linear 0.01..2 s one; `KEY_RATIO` (1.0293) steps 22 ms, 2.2 ms with Shift.  A 10-bit surface fader steps 8.5 ms there and a 14-bit encoder 0.5 ms (`750 * (1e5 ** (1.0 / 1023) - 1)`, `/ 16383`).

## Open and deferred

- Whether the declaration and the live value are one object, and where a value lives while it plays: decided by the knobs plan (the value in each parameter, a cell; built in M1a as Session knobs with a Knob::Cell, research-knobs-s1 measuring a light cell behind the same API).
- A generic parameter API on nodes: `node[:cutoff]` on declared classes since M1a (his pick: array syntax for now, accessors a possible later step); `node.params` and `param_info` still read only :param inputs (Traversable), and Multiplier, Mixer, and Channels keep their own `#[]`.
- Knob stepping: stepped params are metadata for knobs (`Knob::Spec` on `1..8` gives 4.5 at position 0.5 where `Param#value` gives 5; only musical lengths step by detent).  Comes back when a stepped knob should click through its values live.
- Genre templates building Params directly instead of `[default, options]` tuples: not needed while Knob::Spec builds and the guard covers them; comes back with the next genre template change.
- A Param-backed help page per node: library entries' help pages list their Params (`Help` entry pages, `entry.params`); DSL methods' pages don't.  Comes back with a generic parameter API.
- Unit values on plain-number knobs convert by the implied unit rather than being refused: the conservative choice, open to his review.  Refusing every unit value on a plain knob is the alternative.
- DSL methods' own "must be a number or a node" checks stay outside ValueSource, since their messages name the method's argument; they fold in if ValueSource learns to name it.
