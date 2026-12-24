# Buses, sends, and bus sidechains

<!-- summary -->
`bus(:verb) { |sig| sig.reverb(:hall, mix: 1) }` (`Session::Buses`, console `BusMethods`) makes a named bus, a master-like chain (`Master::Chain`) with its own input, into the master or another bus (`to:`; loops refused).
Its effects, and the master's, are a sound with knobs, by the tracks' code (`Session::ChainSounds`: `turn :"verb/reverb/decay", 4`, `design :verb`).
Routing belongs to player names: `track(:keys, send: { verb: -12.db })`, `bg ..., send:` (post-fader; `pre_send:`, `pre_mute_send:`), `track(:kick, to: :drums)`; `feed :keys, :verb, -6.db, over: 2` is an undoable `:send` change.
Readers (`GraphNode::BusTap`: `duck(:drums, only: :kick)`, `bus(:drums)`) work anywhere, pre-fader (`key_level`); buses ring out and sleep on the 800-frame grid, so output is the same at any buffer size; `render(stems:)` stems sum to the pre-master mix.
<!-- /summary -->

## Quick reference

- `bus(:verb) { |sig| sig.reverb(:hall, mix: 1) }`, `buses`, `routes`; routing on players: `track(:keys, send: { verb: -12.db })`, `track(:kick, to: :drums)`, `feed :keys, :verb, -6.db, over: 2` (undoable); `unfeed :keys, :verb`, `unbus :verb` ("Taking one out" below).
- Every number in a bus's or the master's effects is a knob: `turn :"verb/reverb/decay", 4`, `learn`, `link`, `wire`, `compare :verb`, `knobs :verb, :all`, `design :verb`, `ruby :verb` ("The effects are a sound" below).
- Pre-fader and pre-mute sends: `track(:lead, pre_send: { verb: -6.db })` (`level :lead, 0` leaves only the reverb; mute cuts it), `pre_mute_send:` (muted, still sends); live `feed :lead, :verb, -6.db, pre: true` (`pre: :mute`, `pre: false`; level optional) ("Pre-fader and pre-mute sends" below).  They tap before the strip's pan; post-fader sends follow it (`pan :lead, 0.3`).
- Readers anywhere: `duck(:drums)`, `duck(:drums, only: :kick)`, `bus(:drums)`, pre-fader; `key_level :kick, -6.db` (knob `:"kick/key"`) is how hard a track drives its readers; `render(stems:)` stems sum to the pre-master mix.
- Resamplers in bus, master, and stem chains and in graphs reading a tap run `:min_phase` when given no `mode:` (latency 0, live and in renders: the same samples); given a mode they read ahead and the chain is `Chain#latency` frames late (`buses` shows it; PDC is a later project).  "Chains that read ahead" below.
- Spec `spec/lib/mb/sound/session/buses_spec.rb`; help `help :buses`.

The summary block above feeds the generated index (`design/notes/README.md`, `rake docs:index`).  Update it when behavior changes.

## Intent

Buses are where effects are shared and parts are grouped: "bus and send should be the same thing unlike in some DAWs", so a bus is one concept, a named chain that parts reach with some of their sound or all of it.  A part can feed an effect without being heard dry ("also very important"), any part can key another's dynamics, and stems come out as "final versions of stems through all non-mastering processing".  Buses must never become a second mixer beside the set's own channels: they reuse its faders, mutes, knobs, and chains.

## Current design

### API

```ruby
bus(:verb) { |sig| sig.reverb(:hall, mix: 1) }        # a named bus: its own effect chain, into the master
bus(:slap, to: :verb) { |sig| sig.delay(1.n8) }       # into another bus (no loops)
bus(:drums) { |sig| sig.compress(threshold: -18.db) } # the same kind of bus, used as a group
track(:keys, send: { verb: -12.db }) { |c| ... }      # sends (post-fader), per player name
track(:lead, pre_send: { verb: -6.db }) { |c| ... }   # a pre-fader send: `level :lead, 0` keeps feeding it
track(:pad, pre_mute_send: { verb: -6.db }) { |c| ... } # a pre-mute send: `mute :pad` keeps feeding it
feed :lead, :verb, -6.db, pre: true                   # switch a send live (pre: :mute pre-mute, pre: false post)
track(:kick, to: :drums) { |k| tr808(k) }             # the track's main out goes into a bus
bg :pad, graph, send: { verb: -6.db, slap: :space }   # bg too; a knob name follows the knob
feed :keys, :verb, -6.db, over: 2, on: :bar           # change a send (journaled, undoable)
feed :keys, :verb, 0                                  # off
unfeed :keys, :verb; unfeed :keys                     # taken out: one send, all of them
unbus :verb                                           # the bus, with what feeds it (undo brings it back)
bass.duck(:drums)                                     # sidechain from a bus or a track
bass.duck(:drums, only: :kick)                        # one named node inside a track's graph
pad.compress(sidechain: bus(:drums))                  # bus(:name) reads a bus or track anywhere
master { |mix| mix.duck(:kick_bus) }                  # master chains read them too
mute :verb; solo :verb                                # buses are strip names
buses; routes                                         # listings
render('x.flac', stems: 'stems/') { ... }             # one stem per bus too
```

### One concept, one namespace

A bus is a named chain; a player reaches it with a level (`send:`, `feed`) or with all of its sound (`to:`).  There are no aux, return, or group kinds: the routing tree, the buses pane, and the meters (`Snapshot#bus_levels`, `#send_levels`, terminal_ui.md "UI round 4") show one kind of bus with its sends and sources.  Buses share the Session namespace with tracks, groups, and knobs (`Names#claim(name, :bus)`), so a bus can't be named like a track; `:master` stays reserved.  `send` is `Object#send` (every object, used all over the library), so the console command is `feed` (aliases `send_level`, `fx_send`); `send:` stays the keyword on `track`/`bg`.

Buses have no fader: `Faders#fader_levels` applies to players only, so `level :bus, x` is refused, naming `mute :bus` and `feed :track, :bus, 0` (a level would make a knob nothing reads).  The master gain applies to the sum of players' main outs and bus outputs (pre-chain by default).

### The bus is a master-like chain with its own input

A bus reuses `Session::Master`'s chain machinery (`Master::Chain`, `build_master`, spill/fade/cut handover): the block gets the bus input as a bundle (one parameter) or per channel, `bus :verb { ... }` again swaps the chain at a launch point with the old one spilling over (or `fade:`), and undo rebuilds the previous chain from its block (`:bus` changes, `BusState`).  Bus chains are installed as plans like players (`Plan.install`): the `MixSource` channels are boundaries, the chain behind them fuses.

A new bus's chain is built again in a sandbox and played there before its change is queued (`Session::Warming`, arrangement.md "Warming changes before they land"), so its landing buffer doesn't stall on YJIT compiling.  The first routed span sets no new instance variable on the Session (`@ui_bus_meter` is preset), which would make YJIT recompile every Session method.  Per-span bookkeeping (send rows, chain and bus snapshots, reader keys, segment positions) reuses its Arrays (graph_nodes.md, Allocation on the render path).

Bus chains for stem copies are built on the render thread inside `Session.with_context(session: self)`, so blocks that call console commands such as `knob(:x)` find the rendering Session.

### The effects are a sound

"Buses should be containers using the same code that gives tracks knobs, if at all possible": the effects of a bus, and of the master, are a sound as a track's instrument is (`Session::ChainSounds`).  Each chain carries a `Session::Container` (`Master::Chain#container`) named by the bus or `:master`, built by the call a patch is built by (`Arrangement.building_sound`), so every number is a cell, a `param` in the block is a panel knob, and turns, `compare`, `revert`, `update!`, `link`, `wire`, snapshots, scenes, controllers, `ruby`, the inspector, the surface's DESIGN pages, and saved sets work by the bus's name.  There is no second table and no copy for buses.

- **A new line is a new sound,** as another instrument is (`Sounds`): typed names mean it at once, hands move the one heard until its bar, the tail that spills over keeps its own numbers, and undo puts the old sound back whole.  It goes on with the edits that a patch block typed again keeps, by the same rule (`Container#again`): a `param`'s or named node's while the code's number is the same; an unnamed node's start fresh, and the line that puts one back is printed.  Controllers and live cables come along.
- **What still asks which it is** (`#chain_name?`, `#sound_kind`): saving and printing (a `bus` line is written, not a `track`), `design` (no instrument, clip, or keyboard to give), a number read as the effects are built (the chain is built again, `#rebuild_chain`, and can't carry its running state), a per-note source (`wire ..., :velocity` is refused: no notes), and the surface's PREV, NEXT, AUDITION, and SAVE keys (no library entry).
- **What a set saves of the line** (`#chain_definition`) goes back with undo; `panic` and `clear_set`'s undo build the chain again in the same sound.
- **A bus's `:"verb/level"`** isn't there: buses have no fader.
- **Cost:** a held number costs what it does in a track.  A multiplication that no plan takes in reads its knob from Ruby, which makes more objects: a set with a bus that is one `x * 0.5` went from 23 to 55 a block, one with four buses of four effects each from 114 to 192; twelve other single chains made the same or fewer.  In CPU, 4 buses with 8 or 24 tracks showed no steady difference in three alternating runs on a busy machine, which would hide about 15%.

### The table of rows

Every connection is a `Session::Rows::Row` (live knobs M6; `session/rows.rb`): `from` a track, a `bg` player, or a bus, `to` a bus or the master, `level`, where it taps (`point`), `gate` while it is muted.  A name's rows are its `Route` (main outs, sends), replaced and never changed when rows come or go; what a graph reads by name (`duck`, `bus(:x)`) is a row too, from what it reads to its reader, with no level.  The render order (`#bus_ranks`), the mix, stems, solo, saving, and undo all read this one table.  Each container keeps its own graph, plan, mute, and ring-out.

- **Changes go through the change queue** (`:route`, `Rows#apply_route`).  `to:` and `send:` on a playing track's line land at its launch point with its new sound, last in the line's command, each row gliding over the declick time, and undo brings routing and sound back together.  Before, they changed when the line was typed, with a hard step, and undo left the sends.  A name nobody hears has its rows in place at once.  A take from before replays the change with the rest of its line.
- **While a main out moves there are two rows,** the old one fading out and the new one in; `#settle_rows` drops silent ones and takes the multiplication off the one that has come up, so a steady main out costs what it did.  Where the old and new rows together would make a loop, the change has no glide.
- **A bus sends like a track** (`feed :slap, :verb, -6.db`), after its mute; it has no fader, so `pre:` is refused.
- **A send's name is `:"keys>verb"`,** also its amount's knob: `turn :"keys>verb", -6.db`, a controller, a snapshot, the surface's send pages.  Its fader has 0 dB in the middle of 0..16 (the `:send` curve, params.md); its glides stay linear in gain.  `mute :"keys>verb"` keeps the level, `unwire :"keys>verb"` takes the send out.
- Guards: `rows_spec.rb`; the change to rows was compared bit for bit with the code before it (24 routed sets at 128 and 512, stems too).

### Taking one out

`unfeed :pad, :echo` (or `unfeed :pad`, every one) and `unbus :echo` (the maintainer, 2026-12-23: "need a way to remove a bus"; "unfeed would match the un* pattern"), each one undo step.  `Session::BusRemoval`.

- **`unbus` takes everything of the bus with it:** the sends into it, its own rows, its mute and solo, its knobs, what waits for its bar (a new chain, a send), and its line in the saved set.  A track whose main out it was plays where the bus went, so nothing falls silent.  A sidechain or graph that reads it hears silence, and the line says which.
- **Refused while a scene gives the bus or a send into it a value,** as `untrack` is, since the scene's launch would find nothing; a controller on such a send goes with it (undo brings it back).
- **The sound fades over 5 ms** (`DECLICK_SECONDS`) once what feeds it has glided away, as `untrack`'s: an echo with much feedback would ring on for a minute from a bus that is gone.  Meanwhile the Bus is in `@leaving_buses`, rendered before the others with rows of its own, and in no table that anything else reads.
- **It lands at once,** as `feed` does.  Undo builds the chain anew (its tails are gone) in its old place among the buses, at the next bar; until then `#returning_buses` lets a save and a `feed` see it.

### Routing belongs to names

Like mute flags, routing belongs to player names: a graph replacing `:keys` keeps its sends.  Each player has a main out (the master, or a bus with `to:`) and any number of sends.  Armed monitors (`:"lead/live"`) use their track's routes.

Sends are post-fader by default: after the fade ramps, the level (`level :keys, -6.db`; arrangement.md "Track levels"), and mute/solo (contract K7's order: fade, gain, mute/solo, then routes), so a muted or faded track sends nothing, and a ringing-out track keeps sending its tail.  The strip's pan (arrangement.md "The channel strip and track pans") sits with the level: post-fader sends hear each side's panned product, as the main out does; pre-fader and pre-mute sends and readers hear the track before the pan.  The level is two gains (the base `level` and a scene's automation level `:"x/auto"`, multiplied; arrangement.md, "Two gains"): post-fader sends hear both, pre-fader sends and readers neither.

Send levels are linear gains (`-12.db` reads as its gain) or a knob (a name or `knob(:x)`) to follow.  Each send's level is a Session knob, so ramps land on exact frames at any buffer size, `over:` takes bars, Durations, or Lengths with any `curve:`, and undo restores the level the same way knob turns do.  Ramps are linear in gain, like every fade.  `feed` lands right away (with the knob glide) unless given a launch point.  Negative numbers raise (write `-6.db`).

### Pre-fader and pre-mute sends

For playing audio into an effect without hearing the dry sound (a reverb lead-in, a sidechain feed); the .acd converter needs them (42 of his 431 ACID projects use send mode 2, pre-fader).

- **Keywords.** `track(:lead, pre_send: { verb: -6.db })`, `pre_mute_send: { verb: -6.db }` beside `send:`, the same on `bg`, `Session#add`/`#route`, and set documents; genre roles take the same keywords (`Genre::Role#pre_sends`, `#pre_mute_sends`).  Pre-mute ignores solo-away as well as mute (both are the strip's mute stage).  A bus may appear in only one of the three (raises: "one send per bus: pick where it taps the track"); giving any of them replaces all of the name's sends.  `routes` and `Session#route_definitions` list them under `:pre_send`/`:pre_mute_send` keys present only when used (`:send` always); the buses pane prints "-12.0 pre"/"-12.0 prm" and "lead (pre-fader send)"/"(pre-mute send)".
- **Live:** `feed :lead, :verb, -6.db, pre: true` (pre-fader), `pre: :mute` (pre-mute), `pre: false` (post-fader), nil keeping the mode; the level may be left out to switch only the tap point.  The switch lands on its exact frame at any buffer size and glides over the declick time (5 ms), journaled (`pre:` in the `:send` change), undone and redone with the level (`SendState`).
- **Tap points:** post-fader hears fade x level x mute/solo x CUE's MAIN share; pre-fader skips the level (so `level :lead, 0` keeps sending; a muted or soloed-away track sends nothing: pre-fader, post-mute); pre-mute skips the mute and solo too (a muted track keeps sending, and keeps rendering for it, waking and sleeping on the exact frames its pre-mute send turns on, like a source a reader reads).  Fades apply to all three; a cue player sends nothing (CUE stays dry, MAIN 0).  A bus soloed away is quiet whatever feeds it (solo-in-place keeps only what the soloed tracks feed).  Readers (`duck`, `bus(:x)`) tap before the mute too, with their key level instead.
- **Mechanism: one send row, three tap points.** A send is a row of `Buses#send_rows`: the bus input, the send's level knob, the stem shadow, and what the row hears the player through: the post-fader `ramp` or one of the strip's other tap points (`Faders#pre_fader_levels`: fade x mute/solo x MAIN, or fade x MAIN for pre-mute; computed only for routes with such sends).  `Buses#deliver_player`/`#deliver_fast` add every row with the same kernel (`Kernels.accumulate`).  The tap point is a hidden 0..2 `GraphNode::Knob` per send (`Row#point`, `Session::Name.send_mode_knob`: `:"lead>verb/pre"`, 0 post, 1 pre, 2 pre-mute; made only for sends that left post-fader, advanced with the send levels); while it glides, the row blends neighboring tap points (`Buses#send_factor`).  A muted player with a pre-mute send renders from the first frame its mode is past 1 (`Buses#pre_mute_from`, merged with `bus_read_from` in `Session#render_player`), stays awake at the span's end while one is on (`#pre_mute_on?` in `finish_player`), and stops on the frame the last one turns off (`#pre_mute_off_at`, like a mute ramp's end), so its graph sleeps and wakes on the same frames at any buffer size.
- **Set documents:** GraphIO format 10 (`:prefader_sends`) writes `pre_send:` and `pre_mute_send:`; older mb-sound refuses the format line instead of the keywords.
- A muted track ringing out with a pre-mute send stops ringing at once, like a muted source a reader reads ("A muted player has nothing to ring out", Session#render_player).

### Order

Each span renders players and buses in dependency order: a player before the buses it feeds, a bus before the bus it feeds, any source before a graph that reads it (`bus(:x)`, `duck(:x)`).  Ranks come from the longest path; equal ranks keep the existing order, so sessions without buses or readers keep their summation order.  A cycle goes through `live_error` when it is made (`bus`, `track`, `bg`, a reader added) and is broken at render time (the reader gets silence) if one appears anyway.

**One order for everything that runs** (`Session::WireOrder`, off by default: `MB_SOUND_CONTAINERS=1` in the environment).  Without the switch, the sources of `wire` lines and the knobs all run before the first track, so a wire from a track or bus gets silence and says so.  With it, the Session is a container that runs what it holds in one list: sources, knobs, tracks, buses, and last the master.  A wire whose source reads a track puts that source and its knob after the track and before what the knob moves, a track, a bus, or the master's effects:

```ruby
wire :"lead/lp4/cutoff", bus(:k).mono.abs, 4.oct   # :k, the source, the cutoff, :lead
```

- It plays as the same source written in the code, sample for sample, at any buffer size; a loop is refused as it is typed.
- The rows are read off the wires and the graphs that play whenever either changes, never kept by hand, so undo and a new sound need no word of their own.
- The list is made between two blocks on the render thread, so it makes almost no objects: only a knob with a wire on it, or one that follows another, can wait, and the rest are passed over (11,344 objects each time at 24 tracks before that, with up to 87 ms of the garbage collector; 111 and about 1.3 ms now, `c7ca25046`).

### Readers

`GraphNode::BusTap`: `bus(:name)` is a bundle of the Session's channels; `bus(:name, only: :kick)` is mono.  They read the current span's signal of their source: a bus's output (before its mute), a player name's output (after its fades, before its level, mute, solo, and routing), or with `only:` a node inside the named track's graph (a drum `Voice` named like it, or a node given `.named(:kick)`), read through a spy as the track renders (before the track's fade and mute: it's the voice itself).  Exact at any buffer size (the source renders first in the same span).  A reader outside a Session reads silence.  Readers are plan boundaries, so a `duck(:drums)` fuses with its sidechain as a boundary input.

- **Pre-fader:** readers hear players before their level, so pulling a kick's fader down doesn't weaken its duck.  A trigger track keeps its level in the tap, since that is its only fader (`level :pump, 0` turns a pump off).  `only:` readers read the node itself, before the track's fade too.
- **Key levels:** each player name has a key level, the Session knob `:"kick/key"` (`Session::Name::KEY`, a reserved leaf like `level`; a linear gain `0..4` like levels, made at unity when first set: `key_level :kick, -6.db`, `turn :"kick/key", 0.5`, scene and section values `"kick/key": 0`, all launch points and ramps), how hard the player drives every reader of its name, `only:` readers included.  It multiplies the readers' signal on exact frames (`Faders#reader_levels`: fade, a trigger's fader, key; `#key_fader_levels` in `Buses#bus_only_write`), independent of the fader and fade.  A session that never sets one makes no knob.  A track knob rather than a reader-side option (`duck(:kick, key: 0.5)`), so one turn moves every reader of the track, scenes and `learn` reach it, and set documents save it like levels; `duck`'s `amount:` stays the reader's depth.
- **Crossfading players add up:** `only:` spies add into the reader's signal (zeroed at each span's first use) instead of copying, so two same-named graphs playing at once (a crossfade's old and new kits) both key the reader.  A single player's reads never overlap, so its samples are unchanged (0 + x).
- **Spies on every start:** spies attach to every graph as it starts under the read name (`Session#start_player` -> `Buses#start_player_spies`, idempotent) as well as to the graphs playing when the reader is bound, so a graph queued before its reader (a scene swapping the drums' kit on the bar as it starts the ducked bass) or brought back by undo/resume is read too.
- **Sources keep rendering:** a source that something reads keeps rendering while muted or not soloed, so soloing a ducked bass keeps it pumping (its muted kick's CPU stays spent while read).  It does so from the frame a player's reader first starts (a bus or master chain: from its binding), and on from there, since readers stay bound; binding (which a scheduled block does ahead of its time, on a buffer that depends on the buffer size) doesn't wake a held or muted source, so its clip doesn't chase from another frame at other buffer sizes (`Buses#bus_read_from`, buses_spec "wakes a held source").
- **Partial reads:** a bus chain's input (`GraphNode::MixSource`) serves consecutive pieces of the span's buffer to reads of fewer samples, so a Synth in a bus chain whose lanes wake inside a buffer (read in windows) works (buses_spec, mix_source_spec, a SessionFuzz step).

### Trigger tracks

A trigger route (`route(name, trigger: true)`, made by `sidechain :pump, clip` or `track(..., trigger: true)`) is a player name whose sound goes only to its readers: no main out, sends, stems, CUE, or meters; `to:`/`send:`/`feed` raise.  Readers read it like any source (before its mute; it keeps rendering while read), and any trigger route turns on the routed render.  Its level is its fader, the Session knob `:"name/level"` like every track's (`Session::Faders`, arrangement.md "Track levels"): `level :pump, 0` turns it off, and the track's name stands for it where a knob is meant (`turn :pump, 0`, scenes `pump: 0`; arrangement.md, "Names that stand for controls").  A scene's `pump: 0` / `pump: 1` turns its automation level (`:"pump/auto"`), which multiplies the level a hand set: scenes switch a pump off and on, but a hand's `level :pump, 0` holds it off through them (arrangement.md, "Two gains").  Template bus steps keyed by `:sidechain` (`[:duck, :sidechain, { amount: -6.db }]`, `Template#bus_chain`) read the template's sidechain, so dnb's :hall follows `sidechain :pump, :pump` ("follow the pump").  `Session#trigger_tracks`, `#trigger_track?`, `#bus_readers_of` (source => reader names, for `sidechains`).  Details and measurements in dynamics.md ("Trigger tracks").

### Mute and solo

A muted bus sleeps (its senders' sends are dropped, their direct sound is untouched).  Solo is solo-in-place through the routing: a soloed track keeps the buses it feeds audible (so its reverb stays), and a soloed bus keeps the tracks feeding it audible (dry too: a track's sends and main out are one strip).  Tracks sending to the same bus that aren't soloed are silent as usual.  Sidechain sources keep feeding readers when muted (above).

### Tails and sleep

A bus processes while anything is sent to it and rings out after its senders stop, sleep, or ring out, so delays and reverbs on buses finish on their own (no delay discovery).  It sleeps once its input and output have both stayed below `QuietRun::QUIET` (-90 dB) for `QuietRun::QUIET_SECONDS` (1 s), checked on the 800-frame session grid (`Buses::SLEEP_GRID`, `QuietRun::GRID`, as `Synth::SKIP_GRID`), and wakes on the exact frame its input reaches the threshold, so output and CPU decisions are the same at any buffer size.  On waking, its chains' timeline nodes (clips, tweens, tempo LFOs) restart at the song position, from where the chain started (with the bus, not with its first signal), so a chain's `tween(..., loop: false)` plays what the same tween on a track from bar 1 plays there (curves.md).  No cap: a frozen reverb rings until muted.  `render` keeps rendering after the last player until buses and master chains are quiet (at most `MAX_TAIL_SECONDS`).

### Shared nodes

A bus chain may share nodes with players (`lfo = 3.hz.lfo; bg :a, lfo * 0.5; bus(:fx) { |sig| sig * (lfo * 0.5 + 1) }`), like master chains (`master_effects.md`).  Bus chains run in segments of a span (split on the sleep grid), sleep while nothing is sent or while muted, and a chain may start in a later segment, so each part of the bookkeeping applies:
- Every non-bypass bus chain (stem copies' too) is a Session graph for `Strip#span_graphs` (`Buses#bus_chain_graphs`), so a muted player sharing a node only with a bus chain still reads its branch.
- `:bus` changes (a new bus or chain, an undo's restore) carry the chain's `ChainGraph`, and chains landed but not started are waiting graphs for `Strip#catch_up_waiting`: their shared branches skip to the Tees' leaders at the start of every span.
- `Buses#bus_read_shared` keeps `Chain#read_to` (the session frame a chain read its shared branches up to): before each segment the chains read the frames they missed (asleep before waking, or before starting in this span) on their shared branches only, and after the last segment the frames they slept through (falling asleep on the grid, a mute ramp's end, asleep all span), like a sleeping player's `read_while_asleep`.  The chains' own nodes still sleep.
- Stem copies (`#stem_shadow`) are made at the start of the span, before players render (`#prepare_stem_shadows`, for the same sends `#deliver_player` uses), so their new branches start on the span's first frame.

### Stems

A track's stem is the track as heard before the master chain: its main out if that goes to the master, plus its own share of every bus it sends or plays into, rendered by its own copy of each bus it reaches (`Buses#stem_shadow`: a chain built from the bus's block, fed only by that track, following the bus's chain swaps and mute, routed through its own copies of downstream buses).  So stems sum to the pre-master mix (exactly for buses linear in their input, like delays, reverbs, and ducks by a sidechain; up to the nonlinearity of compressors and clippers on buses), and nothing counts twice.  `render(stems:, bus_stems: true)` also writes each bus's output ("<bus>.flac").  Costs a copy of each bus per sending track, in stems renders only.

### Chains that read ahead

A resampler pair in a bus chain once played its input a buffer or two late (a drum bus "gallop" in a converted song), because libsamplerate reads ahead of its output and the chain's span-fed source repeated a buffer for it.

- **Read-ahead is declared and summed:** nodes that read ahead say how far (`#read_ahead`, frames at their source's rate, at any buffer size: `Resample` libsamplerate's lookahead + 18 (its sinc filter's half length, measured by `Resample.lookahead`), the Ruby interpolators 2, `BufferAdapter` its block less one), `GraphNode::ReadAhead.frames` sums them along each path from a chain's outputs to its span-fed source (through rate changes; paths not reaching it don't count), and the source starts that many frames late: `MixSource#read_ahead` (a FIFO; set in `build_master`, so bus, master, and stem chains), `BusTap#read_ahead` (set in `bind_bus_taps` from the graph reading it).  A read past the written frames raises (a node reading ahead without saying so) instead of repeating a buffer.  A track's sources can be pulled early, so a track isn't late.
- **Resample feeding:** `Resample`'s libsamplerate callback asks for what the read consumes plus the lookahead (at least 2 frames: the linear converter gave wrong samples fed one frame at a time), then 16 at a time; `FastResample` copies each block after the previous block's last frame, so libsamplerate never holds a pointer into an upstream buffer and one-frame blocks are exact (`fast_resample_spec.rb` "blocks given to libsamplerate").  Output is bit-identical to big-chunk reads at any read size (all four converters, ratios 2, 0.5, 2.8, 0.919).  Tees read only the frames a branch lacks.
- **`:min_phase` in chains, live and in renders:** `build_master` (bus, master, stem chains) and `bind_bus_taps` (graphs reading a tap) call `ReadAhead.prepare`, which switches every resampler on a path to the span-fed source that was given no `mode:` and hasn't started to `:min_phase` (`ReadAhead.use_min_phase`), then measures what still reads ahead (`ReadAhead.frames`).  `:min_phase` reads nothing ahead, so the chain's latency is 0 and its samples are the same graph's on a track with `:min_phase` given.  One rule for realtime and offline Sessions, so a chain rendered offline is bit-identical to the same chain live.  A resampler given a mode keeps it; resamplers on tracks and in bare graphs keep the default (they can read ahead).  `:min_phase` itself: graph_nodes.md "Resampling modes".
- **Latency:** chains whose resamplers were given a libsamplerate or Ruby mode hear their input `Chain#latency` frames late, the same at any buffer size (`buses` shows "315 frames late" for the best-sinc pair: 6.6 ms); a track playing the same graph isn't late.
- **MixSource and tap history:** MixSource channels keep frames a read leaves for the next read (a `:min_phase` resampler reads just what its output covers, a frame behind the span now and then), and a channel nothing read since the last write drops all but its last `read_ahead` frames (chains that don't read the mix, or skip a buffer).  Bus taps address the source by session frame (the span's frames plus `read_ahead` + 256 frames before them), so a graph whose reads lag or lead a little continues where it left off, and one starting or waking reads from its own frame.  Taps whose graphs read ahead get every span: such a graph doesn't read in every span (a BufferAdapter's block covers several short spans), so a tap with `read_ahead` registers on its first read (`BusTap#keep_spans` -> `Session#keep_tap_spans`); after each routed span the Session calls `BusTap#catch_up`, which keeps the span in every channel no read kept, and drops the tap once no channel has been read for `read_ahead + KEEP` frames (its graph stopped or sleeps; a read registers it again; `read_ahead_spec.rb` "a tap read through a BufferAdapter").
- **SFloat outputs:** chain outputs, routed players, triggers, and CUE cast to SFloat, since a DFloat output (the Ruby-mode resamplers) added into an SFloat view makes a new array (`o[r].inplace + d`) and played silence.
- **Guards:** `spec/lib/mb/sound/graph_node/read_ahead_spec.rb` (`spec/support/read_ahead_sweep.rb`: 11 chains, every resampler mode, a 44.1 kHz round trip, a filter between, an oversample region, a BufferAdapter, a dry path beside a resampled one, each as a bus, master, and tap chain against the track at 800, 367, and 128/801/7 frames (slow tier), equal to the track (for chains given no mode, `TWINS`: the same chain with `:min_phase` given) `latency` frames later within -80 dB, `ZERO_LATENCY` chains declaring 0; live and offline Sessions switching alike, and a bus chain live and offline bit for bit; the latency the same at every size; a guard fails for a new class with `#read_ahead` the sweep doesn't build), and a SessionFuzz command (an oversampled `:ovs` bus fed by a melodic part, sometimes read through a tap).

### Set documents

`Session#bus_definitions` (each bus's block, destination, and description as last defined, whether its chain started or waits) and `#route_definitions` (each player name's `to:` and sends: the level a send will hold after the changes queued so far, from `Knob#queued_state`, or the Session knob name it follows) feed `GraphIO::SetWriter`, which prints `bus(:hall, to: :verb) { |sig| ... }` / `bus :plain, to: :master` and `track(:keys, to: :group, send: { hall: -24.db, echo: :space })`; graph_io.md has the rest.  What no track line can say is a line of its own after the tracks (format 41): a bus's sends (`feed :slap, :verb, -6.db`) and muted sends (`mute :"keys>verb"`).  A send's knob has a line only where it has a range or a controller of its own.  Genre templates declare buses and routes as data (genres.md).

### Demo

`bin/songs/tunnel_vision.rb` (buses by default, `--no-buses` for Kez's original): the pad and liquid pluck dry, sending to a `:hall` bus ducked by the kick and an `:echo` bus (the `:space` knob is its send), and the basses ducked by the drums' own kick voice; small hall sends from the drums, Reese, neuro, boom, and riser, with the hall input highpassed at 250 Hz so the kick's body stays out.  The :hall return gain is `-H` dB, after his "Buses, way more hall (-30dBFS or more?)": +18 dB with lift 0 ("18 sounds right during the notes"), the return at about -35 dBFS RMS in the breakdown with the breakdown at the original's -9.1 LUFS.  A `:lift` knob (`-U`, on by default, with the lifted return 6 dB down, so +12 dB: "With the lift I might take the wet mix down 6dB or so") blends in an upward compressor on the return that lifts the hall's decaying tail (+6..+12 dB in the outro's thin bars; the breakdown's sustained pad keeps it above the threshold).  The pullup riser that plays on after the others ring out is Kez's arrangement, identical in both versions.

## Measurements

- **CPU per 800-frame stereo buffer** (Linux desktop, no YJIT, median of 600 after 60 warm-up buffers, two rounds agreeing within 5%; `/tmp/buses-1/bench.rb` in the branch report, not kept): 16 constant players 120 us; the same sending to one passthrough bus 209 us (~5.5 us per send: one multiply-add per channel); routed `to:` a passthrough bus 133 us; plus four asleep reverb buses nothing is sent to 101 us (asleep buses cost nothing, and the routed path's in-place adds are a little faster than the plain mix); 16 noise players each with their own `:hall` 1543 us vs sending to one `:hall` bus 544 us (the point of buses); a pad ducked by `duck(:drums, only: :kick)` 253 us vs the same pad ducked by a ghost kick 290 us (the reader replaces a second kick voice).  Worst case per send stays one vector multiply-add per channel per buffer; a bus costs its chain while awake and nothing asleep.
- **Shared-node bookkeeping** (`buses_spec` 'nodes shared with players', 9 examples; mono, 120 bpm, 128/801/7, 800, and 7-frame buffers): within 1.2e-7 everywhere; without it a chain queued 0.3 s ahead read the LFO 0.155-0.176 off, 1.5 s raised `BranchBufferOverflow`, and a track's stem copy read the LFO a span ahead (0.039 off in a 0.25 stem).  Cost: 16 players sending to one bus with four asleep reverb buses, 800-frame stereo buffers, 311/320 us vs 307/308 without it (alternating, within noise; measured on master-ai b6b06139).
- **Warm-up:** the landing buffer of a new `:hall` bus 6.5 ms with YJIT when warmed in a sandbox, 66 ms (63 ms of it YJIT compiling) without, for ~250 ms more at the prompt.
- **Woken chains:** one-shot, looping, and `align: :launch` tweens, `1.bar.lfo`, `1.beat.hz`, and `x.bars` LFOs in a chain fed from bar 2, off the bar, or after a gap it slept through match the track (equal, the `x.bars` LFO within 3e-8), at 800 and 367 frames, plans on and off (buses_spec).
- **Read-ahead** (a click at frame 24000 through `resample(96000).resample(48000)`, measured on master-ai 026d2fe1 before the read-ahead declarations; the converted song's drum bus came out 66.6 ms late): bus and master chains and a bus tap played it 1600 frames late at 800-frame buffers and 734 at 367 (two buffers), and a click in the first buffer three times; the same pair on a track or in a bare graph, 0 frames.  libsamplerate's lookahead: 145 input frames upsampling 48 to 96 kHz, 286 at 96 kHz downsampling.  Chain latency with modes given: the best-sinc pair 315 frames, `resample(44100).resample(48000)` 351, the oversample region `resample(96000).lp4(9000).oversample(2).resample(48000)` 391, `:libsamplerate_fastest` pairs 67, libsamplerate linear and zoh pairs 27, Ruby-mode pairs 3 (each libsamplerate resampler's 18-frame rounding margin is part of it).  The read-ahead sweep: bit-identical, the 44.1 kHz round trip within 3.6e-7.  Dropping a read's leftover frames put a 44.1 kHz round trip 2.2 dB off.
- **tunnel_vision:** same loudness as the original (-7.5 LUFS); the drop nulls to -44 dB against the ghost-kick version (the private Bench set buses-1).
- Pre-fader and pre-mute sends changed no golden piece (17/17); specs: `buses_spec.rb` "pre-fader and pre-mute sends" (level 0; the same samples as a unity post-fader send with fades at 800/367/7-128-333-frame buffers; mute and solo; the both-keyword refusal; feed switching on the exact frame at any buffer size; a muted LFO woken by `pre: :mute` on its frame at any buffer size; CUE; ramps; journal/undo/redo; feed refusals; knob follows; stems; set documents; the buses pane), `genre_spec.rb` (roles), `faders_spec.rb` (pre-fader, key levels on exact frames at any buffer size, `only:` key levels, crossfade sums, scene names).  SessionFuzz draws a `:wet` bus fed pre-fader or pre-mute (by `feed` or a `bg` with the keyword) with the level pulled to 0, sometimes switched or muted (drawn last: seeds keep their songs), and a key level, a pulled fader, and a crossfaded kit for a ducked part's source.

## Open and deferred

- Built by agents and open to his review (cheap to change): the bus as a master-like chain with its own input; routing kept by player names; send levels as linear gains with linear ramps; render order by longest-path rank; readers tapping before the level with a separate key level; buses ringing out with no cap; the master gain on the sum of main outs and buses.  His review of any of these would bring a change.
- A bus level (a fader of its own): `level :bus` is refused today; the block can scale, and a bus fader comes back if mixing wants one knob per bus.
- Latency compensation (PDC, live and renders) for chains whose resamplers or lookahead read ahead: a later project; with it, chain renders could return to best-sinc resampling.
- Sends from buses (buses have only `to:`): not built; a bus feeding a shared reverb as well as the master brings it.
- Scene keys for send levels: sends following knobs cover scenes today; a request to set send levels in scenes directly brings it.
- Bus readers in plans (`p.param`): readers are plan boundaries; a reader-heavy patch showing up in profiles brings it.
- A muted source keeps rendering (and costing CPU) while something reads it, and a muted track with a pre-mute send stops ringing at once: both kept for exactness; a CPU complaint or a lost tail would bring them back.
