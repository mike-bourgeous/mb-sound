# Type-dispatched parameters (`MB::Sound::ArgTypes`)

<!-- summary -->
`MB::Sound::ArgTypes` (`lib/mb/sound/arg_types.rb`) classifies argument values by type (tempo, ratio, seconds, samples, frequency including tagged `v.freq`, name, ...) from one ordered table, matches them against Signatures (keyword > type > position; canonical forms print keywords), and dispatches one method name to meanings by type through per-receiver Dispatch tables (`clip.clocked(x)`, `clip.at(x)`, `clip.over(x)`).  Errors and `help :at`/`:over` pages come from the tables, and a guard spec covers every row; the toolkit methods will adopt it ("Adopting it in a method" below).
<!-- /summary -->

## Quick reference

- `ArgTypes.classify(value)` names a value's type from `ArgTypes::TYPES`; `ArgTypes::Signature` binds arguments keyword > type > position; `ArgTypes::Dispatch` tables give one method name meanings by type (`clip.clocked(x)`, `clip.at(x)`, `clip.over(x)`).
- Code `lib/mb/sound/arg_types.rb`; spec `spec/lib/mb/sound/arg_types_spec.rb` (a guard covers every table row).
- Errors and the `help :at` / `help :over` pages come from the tables; new methods adopt it as in "Adopting it in a method" below.

## Intent

A value should say what it is by how it was written, so a musician can hand a method its arguments in whatever order reads naturally, and one short word can do the right thing with whatever it is given.  Reading arguments by their kind is one shared library piece that the toolkit's methods adopt, so they read alike and explain their own errors.  It never guesses between two values of the same kind ("Keyword args can also disambiguate when types do not"), and what it prints back is always one canonical form.

## Current design

Values say what they are by their Ruby type (`138.75.bpm`, `5/4r`, `250.ms`, `v.freq`), so `rain.peq(h, midi.freq)` knows `h` is a partial series and `midi.freq` a frequency, and one name (`at`, `over`) can mean the right thing for what it is given.  Errors and help print from the classifier's tables.  The toolkit ideas behind it are in `/mb-sound/workbench/research/au5-color-bass/toolkit-ideas.md`.

### The classifier

`ArgTypes.classify(value)` names a value's type from one ordered table (`ArgTypes::TYPES`; each row a name, words, an example, a test):

| type | values |
|---|---|
| `:tempo` | `MB::Sound::Tempo` (`138.75.bpm`) |
| `:ratio` | `Rational` (`5/4r`) |
| `:seconds` | `Length::Seconds` (`19.7.seconds`, `250.ms`) |
| `:samples` | `Length::Samples` |
| `:duration` | `Sequence::Duration` (`2.bars`, `1.n8`) |
| `:decibels` | `Decibels` (`-6.db`), before plain numbers |
| `:interval` | `Interval` (`7.semitones`) |
| `:phase` | `Phase` (`0.25.cycles`) |
| `:curve` | `Curve` |
| `:frequency` | `Pitch` (Notes too), `Notes::Frequency` (`v.freq`), nodes tagged `:frequency` (`node.freq`) |
| `:notes` | `Clip`, `Notes`, `MIDI::Stream` |
| `:name` | `Symbol` (presets, clock and knob names) |

Untyped: plain numbers (`:number`) and graph nodes nothing tagged (`:node`) keep their positional meaning.  A new type is a row in `TYPES`.

Tags: `ArgTypes.tag(node, :frequency)` marks a node in a weak identity table (`TAGS`, an `ObjectSpace::WeakMap`): no instance variables (shape variations fail specs), nothing printed, nothing kept alive.  `GraphNode#freq` (`SynthesisMethods`) tags its result; `Notes::Frequency` (`v.freq`, `v.hz.freq`, `clip.freq`) is a frequency by class.

### Signatures: keyword > type > position

`ArgTypes::Signature.new(name, receiver:, params: [Param.new(name:, types: { type => meaning }, keyword:, default:, primary:)])` declares a method's typed parameters, keywords settling what types can't:

1. Keywords place values outright (plain numbers and untagged nodes included).
2. Typed values go to the one open parameter taking their type, wherever they were written; a type two open parameters take raises (`ArgumentTypeError`) with the keywords to write; a type no parameter takes raises with the table.
3. Untyped values fill the remaining parameters in declared order.

`#bind(args, kwargs)` returns `{ param => value, rest: { other keywords } }`.  `#canonical(values)` gives the printed form (his words: "Canonical forms should probably use keywords"): the primary parameter positional (a preset, a pattern, a length), the others as keywords in declared order, only when they differ from their defaults: `resonate(:bowl, root: 220.hz, decay: 3.seconds)`.

### Dispatch tables: one name, meanings by type

`ArgTypes::Dispatch.new(name, receiver:, rows: { type => [canonical method, meaning] }, fallback:, fallback_meaning:, note:)` is a preposition whose meaning depends on its argument's type, one table per receiver.  `#call(receiver, value)` sends the row's canonical method (which is what recipes record, so graphs print `clocked(...)`, never `at`/`over`/`%`); a type without a row goes to the fallback (Sample#at's sample offsets) or raises with the table and, for plain numbers, the spellings that would work (`.at(2.bpm)`, `.at(2r)`, `.at(2.seconds)`).  Help pages are generated from the tables (`help :at`, `help :over`; `Help.arg_type_section`).

Every table registers in `ArgTypes::REGISTRY` under `[receiver kind, method]`; the guard spec (`spec/lib/mb/sound/arg_types_spec.rb`) calls every row with an example of its type and checks it reaches its canonical method.

Tables (clocks: `clip.clocked(x)`, `clip.at(x)`, `clip.over(x)`, `clip % x`; see arrangement.md "Clocks"):

| receiver | `at` | `over` | `%` |
|---|---|---|---|
| clip | tempo, ratio, seconds (period), name | seconds (period), name | tempo, ratio, seconds, name |
| sample | tempo, ratio, name; else offsets | seconds, name | tempo, ratio, seconds, name |

Decibels on clips are not in the table: clip velocities go through each patch's velocity curve, so a dB "velocity gain" would mean different things per patch (the error says to use `.vel` or the patch's gain).

### Adopting it in a method

- Declare the Signature next to the method (`SIGNATURE = ArgTypes.register([:node, :peq], ArgTypes::Signature.new(...))`), bind in the method (`vals = SIGNATURE.bind(args, kwargs)`), and keep a positional fallback for plain numbers so positional calls keep their meaning.
- Print canonically: when a method adopts the classifier, its recipe printing changes to `#canonical`'s keywords in the same branch, keeping round trips exact (recipe and graph-document specs); existing printers change only as each method adopts it.
- Tag new frequency-producing node methods with `ArgTypes.tag(..., :frequency)` (or make their class a frequency in `ArgTypes.frequency?`).
- Add a guard row example in `arg_types_spec.rb` for each new type.

### Either order for disjoint types

His note on a take where `clip.echo(3, 1.n32, pitch: 10)` raised while `echo(1.n32, 3, ...)` worked: "dwim argument order".  The rule: two positional arguments may come in either order only when their types are disjoint, never two of one type, and what prints (to_ruby, set documents, graph views, stream lineage) is always the one canonical order.  `MIDI::Stream::ARGUMENT_ORDER` names the transforms and a Proc giving their arguments in canonical order; Stream's argument-help wrapper, unattached chains (`Transform::Spec`), and the recipe recorder all reorder through it before recording, so no saved text changes.

- echo (`Transform::Echo::SIGNATURE`): a typed length (Duration, Length, Rational, or an Array of one type: `Signature.new(..., lists: true)`) is the delay wherever written, the plain number beside it the count.  Two plain numbers keep their order (seconds, then the count; `echo(3)` is still a 3-second delay); `echo(3, 0.25)` and two delays are refused with the spelling.
- arp (`Stream::ARP_SIGNATURE`) and strum (`STRUM_SIGNATURE`): a lone Symbol (the mode, the direction) written in the other's place swaps; everything else stays as written, since rates and spreads may be clips or MIDI params.

### Params

`ArgTypes::Param` is `MB::Sound::Param` (`design/notes/params.md`), the one declaration record (range, curve, unit, description, and cc too); Signatures read the same `types`, `keyword`, `primary`, and `default` fields, and `types` defaults to the default's type.

### Why tables, canonical calls, and weak tags

- A preposition (`at`) means different things on different receivers, and prose docs drift: one declared table per receiver, errors and help printed from it, and a guard calling every row keep docs and errors in step with dispatch.
- Recording an alias would record the alias's name: aliases and prepositions call the canonical method unrecorded (they're outside the recorded surface: `Surface.mixin_surface` lists only `clocked`), so graphs never print several spellings of one call.
- Tagging nodes with instance variables would add shape variations (`:performance` warnings): tags live in a weak identity table.

## Measurements

None: the design rests on the guard spec (`bundle exec rspec spec/lib/mb/sound/arg_types_spec.rb`, every table row called with an example of its type) and the recipe and graph-document round-trip specs, not on numbers.

## Open and deferred

- Partials (a partial series) as a type: the first row the toolkit adds, when `peq`/`resonate` adopt typed arguments.
- The toolkit methods (`.resonate`, `.peq`, ...) adopting Signatures: each adopts it when it is next changed, printing canonically in the same branch.
- Either order for console commands such as `turn 0.5, :knob` or `level -30.db, :drums` (a Symbol beside a value, clear-cut by type): not adopted, since no take has shown it; a take that types it brings it back.
- `scale(:a, :phrygian)` in either order: two Symbols, so not by type; a did-you-mean is the alternative.
- Decibels on clips (`clip.at(-6.db)`): left out for the reason under Dispatch tables; returns if velocity curves become one shared law.
