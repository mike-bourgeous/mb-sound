# Tempo sync

<!-- summary -->
`Sequence::Duration` lengths (`3.n16`, `2.bars`) work wherever lengths do; `1.beat.hz` is a Pitch from a `Sequence::TempoNode` whose tones lock their phase to the timeline, and `sig.delay(1.n8.dotted)` follows the tempo.  `Session` finds `TimelineNode`s in every graph.  The Transport's tempo is a `Sequence::TempoMap` of steps, ramps, and followed sources; "bpm = base, tempo = live": `bpm 140` sets the base (the tempo before the first change; later changes stay), `tempo 140, over: 4.bars` (`accel`, `rit`, `tempo :pace`) changes it from a position on, all journaled and undoable; seeks read the map at their target (into a ramp, the ramp plays on); `transport.position(frame)` says where it was or will be; moves in bars (`turn over:`, fades) arrive on their bar; meters are a map too (`meter 7, 8`).  Build-time conversions read `Sequence.current_transport`.
<!-- /summary -->

## Quick reference

- Lengths `3.n16`, `2.bars`, `1.n8.dotted`; `1.beat.hz` locks a tone to the timeline; the base tempo `bpm 128`; changes `tempo 140`, `tempo 140, over: 4.bars`, `accel`, `rit`, `tempo :pace`; scenes and sections `tempo: [160, over: 4]`; meters `meter 7, 8`.
- Where the song was, or will be: `transport.position(frame, unit: :whole_notes | :bars | :seconds)`, `transport.pieces(a...b)` (straight lines), the same on a `Clock` (Where the clock is, below).
- Build-time conversions read `Sequence.current_transport`, never the default transport.
- Counted lengths: `knob(:bars).bars.lfo`, `v.lfo(lfo_bars.bars)` (`Sequence::NodeDuration`, TempoNode `count:`): a tempo LFO whose cycle follows a node, phase-continuous (below).
- Code `lib/mb/sound/sequence/duration.rb`; specs `spec/lib/mb/sound/sequence/duration_spec.rb`, `spec/lib/mb/sound/session/tempo_changes_spec.rb`; demo `bin/songs/tempo_song.rb`; help `help :tempo`.

## Intent

Musical time is the native unit: lengths, LFOs, delays, and renders written in bars and notes follow the tempo, the meter, and every change to them, and a song plays the same live, in a render, in a take replay, after a jump, and at any buffer size.  "bpm = base, tempo = live": the song's tempo and a performed tempo change are two different things, so changing the base never erases what was performed, and jumping into a song hears what playing through would have played there.  Never a second clock or source of tempo, and never tempo math done by hand beside the shared helpers.

## Current design

The one clock and tempo source is the Transport and its tempo map; tempo arithmetic goes through its helpers, never inline.

### Durations and tempo-following nodes

`Sequence::Duration` (`lib/mb/sound/sequence/duration.rb`) is an exact musical length in whole notes (comparable, `+`/`-`, scaled by numbers, friendly `to_s` like "3 × n16"), accepted wherever lengths are (`on:`/`in:`/`at:`, `fade:`, `every`, `after`, `render(bars:)`, `.len`, `until`).

`1.beat.hz` is a Pitch whose frequency comes from a `Sequence::TempoNode` following the tempo, and `4.bars.lfo` a Tone from it.  Tones made from the pitch lock their phase to the timeline on jumps (start, seeks, resume) plus `with_phase`, top-down through two TempoNode ports that are inputs of each tone (`Tone#follow_timeline`; `jumps` is 1 on the first sample after a jump, `jump_phase` the timeline position in cycles there, shared frozen zeros otherwise), split and band-limited like resets.  They freeze while the timeline is paused unless `.freewheel` (per TempoNode; `Tone#timeline` is the TempoNode).  `Tone#lfo` means full range plus no MIDI retrigger.

`sig.delay(1.n8.dotted)` (or `sig.filter(3.n16.delay(...))`, `multitap(1.n8.d, ...)`) follows the tempo; `2.bars.lfo.square.at(3.n16..5.n16)` gives an alternating delay time (`Tone#musical_time?`).  Tempo-following nodes include `Sequence::TimelineNode` (shared with `MIDI::ClipSource`, found through the Notes nodes' streams), which `Session` finds in every graph (`timeline_nodes`).  `render(bars:)` counts bars on the timeline, so tempo changes during a render are followed; `tail: true` adds the master effects tail after the limit.  See `bin/songs/tempo_song.rb`.

Carrying rebuilds: a tempo-synced tone's TempoNode places it on the grid with a start jump whenever its graph starts (the phase from the exact Rational position).  TempoNode adopts on a carrying rebuild (`Session::Carry`; `node_traits carry: :adopt`, `#carry_adopt`): the carried start makes no jump, since the replaced node made its own, so the carried phase stays bit for bit instead of snapping by a float32 ulp; a seek landing before the rebuilt graph plays still jumps (`#carry_seeked`).  `carry_spec.rb` checks `3.bars.hz.lfo` and `1.bar.hz.sine` bit for bit.

### Build-time tempo: `Sequence.current_transport`

Conversions that read a tempo when a graph is built (Lengths and Durations to seconds or samples by default, `Numeric#bars`, `bounce`'s default `bpm:`, `render`'s default tempo, `Clip#bake`, `ghost_chords`' default span, `Sample#transport`) read `Sequence.current_transport`: the current Session context's transport (a `render` block, a scheduled block, a scene build), else the default `Sequence.transport`.  The reason: a song's `bpm 72` in a render sets only the render's own transport, so reading the default transport would build its bounces, spray densities, and envelope holds at 120.  Inside a scheduled block, `tempo n` (or `bpm n`) queues the change for the block's time, and the rest of the block reads it (`current_transport` is a Transport at the pending tempo, kept in the context), so a bounce or a length built after it counts at the tempo it will play at.  `TimelineNode#transport`'s fallback to the default is the one remaining default read, and Sessions replace it on start.  Spec: `spec/lib/mb/sound/sampler_spec.rb` ("bounces at the tempo...").

### Meter map

`Transport#meters` (`Meter(pos, bar_length, bar)`), `#meter(bar_length, at:)` (on a bar line; later entries dropped), `#meter_at`, `#bar_at(pos)` (Rational bar position from 1), `#bar_position(bar)`, `#next_bar_line(pos, every = 1)`, `#bars_length(pos, bars)`, `#bar_length(pos = position)`; console `meter 7, 8` (alias `time_signature`; arrangement.md).  Bar numbers count through the map (`bar(n)`, `at_bar`, `after`, `every`, `seek(n)`, `:bar`/N-bar alignments, `in: N`, stamps, `render(bars:)`, form sections given in plain bars, takes).  `bar_length=` sets one meter for the whole timeline.  `Numeric#bars` Durations stay whole notes at the current transport's bar length when created.

### Session time for clocks: run frames

Clocks (`MB::Sound::Clock`, arrangement.md "Clocks") count **run frames**, not bars and not raw session frames.  A run frame is a frame the Session rendered while its timeline was moving (`Session::Clocks#run_frame`): it advances with every span the timeline advances, keeps going through seeks and scene drops (a seek jumps the timeline, not the run count), and pauses whenever the timeline pauses (a live session with nothing playing).  Ratio clocks follow the matching odometer: whole notes the timeline advanced, seeks not counted.

Not raw frames since the session started, because a live session keeps rendering while it idles between commands, for however long the performer types, and a take replay doesn't reproduce those wall-clock gaps (its lines land on timeline positions); counting only frames where the timeline moved makes the live run and every replay agree on each clock's phase, exactly, at any buffer size.  Takes that start after the timeline already ran record the run frame and odometer (`run_frame:`, `odometer:` in the start state) and replays restore them.  Not bars, because a clock's whole point is to keep its own time through tempo changes, seeks, and relaunches (a bowl loop of 19.7 s comes back where it would have been).

### Where the clock is: `position(frame)` and `pieces(frames)`

What reads the song's time asks for it; nothing keeps a copy (tween-clock-2).  `Transport#position(frame)` and `Clock#position(frame)` are pure functions of a session frame, exact, in any order.  `#pieces(a...b)` gives the same for a block, as lines: from, to, the position at from, and the step per frame (0 while it stands).

- **Kept once:** `Sequence::Bends`, a row wherever the line bends or jumps (a tempo, a pause and its end, a seek, a meter, and in a ramp every 800 frames): frame, run frame, odometer, position, speed, meters.  The Session writes it at each span, before the knobs move (`Session::Clocks#note_bend`); clocks read their tempo points from it.  `Bends::LIMIT` 4,096 rows: a whole set at steady tempos, 68 s of a tempo that never rests, and as many cells of a clock whose speed moves (`Clock::MAX_CELLS`).  An older frame raises in scripts and specs; live, the oldest row answers and it is said once.
- **What comes** is walked through the tempo map as the Session will play it (`Transport#tempo_cells`, also `frames_to_position`), as if nothing were typed meanwhile.  A tempo or a clock that follows a knob can't be read ahead: it stays what it is.
- **Units:** whole notes, bars (through the meter map there was at that frame), bars and whole notes run (Moves in bars), and run frames, which are also what a tween in seconds counts.  What asks for a start that may be old asks `remembers?` first (the last 4,096 rows or cells exactly, so a take answers as the session did): a guess that looks like an answer moved tweens by seconds.
- Outside a Session, `Clock::Free` keeps the same log of the frames read.
- Measured on 240 random histories (tempos, ramps, a followed tempo, pauses, seeks, meters, waiting lines) in random buffers: 1.5 million frames asked afterwards, all as the Session had them then.

### Moves in bars: `Sequence::BarMove`

`turn over:`, `recall`, `xfade`, `level over:`, and the fades of `bg`, `stop`, `mute`, `fadeout`, `fadein`, and CUE, given in bars or beats, arrive on the bar they were written for; `over: 10.seconds` takes ten seconds.

- **How far it is** is the bars run since its first frame over the bars it takes, read from the clock's rows (`pieces(unit: :bars_run)`).  Bars run, not the place: a seek back would bring a faded-out pad back.  So a tempo, a ramp of it, or a meter in the middle changes its speed, never its value; a seek leaves it going on.
- **What it counts:** `8` and `8.bars` are bars of any meter (`Duration#in_bars`); beats, notes, and `over: :section` are whole notes (`:notes_run`).
- **What holds it:** `pause`, alone (`Bends::Row#paused`; a player fading out in bars is silent meanwhile, whatever is in it).  A move typed then says that it waits (`TransportPause#move_shown`); a stop typed then simply stops (`#stop_fade`).  A timeline that stands because nothing plays lets it run at the tempo there is, so a knob turned with no song moves.
- **One place each:** `Fades#move_length` makes a length a BarMove or a number of frames; `Bends::Row#pace` says what a standing timeline counts.
- Between two bends it is a line from its first frame (`#line`), so any buffer size gives the same samples, and a straight ramp goes through the same C kernel as one in frames (`Knob#ramp_into`: an endless ramp by its slope), and a smoothstep one as a ramp of whole frames at its speed there.  Other shapes take the Ruby path.  A switch holds what it was until its bar.
- Not moved: the crossfades of `fx`, `master`, bus chains, and slots with `fade:` (`Session::Handover`, a step a frame at the tempo where they start), `.glide(4.bars)`, `.smooth(4.bars)`, and a voice's envelopes.

### Tempo maps

The Transport's tempo is a function of timeline position: `Sequence::TempoMap` (a frozen value) holds segments, each from a position on: a **step** (a constant BPM), a **ramp** (from a BPM to a BPM over a length in whole notes, shaped by a Curve; afterwards the target holds), or a **follow** (a source read as BPM: a Session knob name, a Knob, or a `MIDI::Param` such as `4.bars.lfo.at(150..180)`).  A map with one step at `-Infinity` is a constant tempo, and every path then takes the constant-tempo route.

The Session integrates it as the clocks do (`Session::Clocks`): spans are split so that the tempo is constant inside each one.  While a ramp or a follow is in effect, a span ends at the next **tempo cell** boundary (every `TempoMap::CELL` = 800 run frames, the clocks' `Clock::CELL` grid) and at the frame where the position reaches the map's next breakpoint (a ramp's end, a later segment); the tempo for the span is the map's value at the span's first position, quantized to 1/1024 BPM (Rational positions keep bounded denominators).  So positions are exact Rationals, the tempo steps every cell during a ramp, and every buffer size and every take replay renders the same frames at the same tempos (run frames are restored by takes).  Everything that reads the tempo per span (clip sources and their quiet reads, TempoNodes and tempo LFOs, tempo-synced delays, launch-point landings, `at_bar`, the meter map, `render(bars:)`, clocks' tempo points) follows the map with no changes of its own; estimates made ahead of time (scheduler lookahead, `seek 32.seconds`) read the current tempo.  `render(bars:)`'s end bar is found in the span holding it (`Session#process_buffer(count, until_pos:)`: the buffer ends on the first frame at or past the position, at that span's cell tempo), so a followed tempo LFO ends a render on the same frame at any buffer size.

`Session::TempoChanges` (`change_tempo_map`, `change_tempo_base`, `tempo_cell`): the cell tempo is read at the cell's start, or where the map, its segment, or the timeline generation changed inside it, and again at the end of each moving span for the next frame and right after a :tempo change or its undo lands, so console lines typed between buffers and take replays at other buffer sizes (whose changes land inside spans) see the same tempo.  Ramps start from the map's own tempo at their start (not the cell's).

### Live changes: `tempo`

`tempo 140` (a step), `tempo 140, over: 4.bars` (a ramp; `tempo 140, over: 4.bars, curve:` with a shape), `accel` (`accelerando`) and `rit` (`ritardando`) (`tempo` with a required `over:`), `tempo :pace` (follows a knob), `tempo 4.bars.lfo.at(150..180)` (a tempo LFO), launch points, and scenes and sections' `tempo: [160, over: 4]` (arrangement.md) are one journaled `:tempo` change (subject `:tempo`): a timeline change like seeks, landing right away, at its launch point, or at a scheduled block's time, on its exact frame at the start of a span; undoable (restores the map as it was); exact in takes.  One path for every tempo change, so where it lands never depends on the buffer size.  It returns its journal entry (in a scheduled block, the tempo, which the rest of the block reads).  Outside any render or scheduled block it changes the default Session's transport.

- A ramp starts from the tempo in effect where it lands, so a new `tempo` mid-ramp replaces the ramp from the current tempo.
- Ramp shape: linear in BPM over musical position by default (a straight line on the bar ruler, as DAW tempo lanes draw it); `curve:` takes any Curve.  `over:` is bars (through the meter map), a Duration, or seconds (`over: 10.seconds`: the ramp's length in whole notes is solved from the curve so it lasts that long).
- Tempos are exact: a Float tempo is rationalized (`Tempo.exact`, within 1e-6); integer tempos are unchanged.
- `tempo 90..180` (and `bpm 90..180`) is an error, one line naming a ramp (`tempo 90; tempo 180, over: 4.bars`), a knob over the range, and a tempo LFO.
- Hz LFOs and other audio-rate nodes are refused by the param rule (`MIDI::Param::NotAParam`), pointing at a knob that follows them (`turn :pace, follow: 0.1.hz.lfo.at(90..180); tempo :pace`).  Tempo values compare (`Tempo#<=>`), so `90.bpm..180.bpm` ranges work for knobs.

### Base tempo: `bpm`

- `bpm 140` sets the song's base tempo: `TempoMap#with_base` rewrites the map's first segment (the tempo before any change), so every position that followed the base plays at 140, from bar 1 on, and later changes stay.  A ramp or followed source that started from the tempo in effect where it began (every one made live does; the test is `from == previous segment's tempo there`) starts from the new tempo there: a ramp from the base starts from the new base, a ramp that interrupted it from where that ramp now is.  A ramp keeps its length in whole notes (an `over: 10.seconds` ramp then lasts a different time); steps keep their tempos (a step equal to the new base stays as written, so a later base change doesn't swallow it).  A ramp that jumped from the tempo before it (a map from rows) keeps its `from`.  A base that follows a source (a map rewound while following) becomes a step.  `TempoMap#base` reads it (nil for a followed base).
- `bpm` is a journaled `:tempo_base` change (subject `:tempo`: undo restores the map as it was), a timeline change like seeks (`Session::Seeks#timeline_change?`), landing at once on its exact frame (in a scheduled block, at the block's time; the rest of the block reads it when the base is in effect there).  It is heard at once wherever the base is in effect; past a change, after a seek back.  A base has no position, so it has no launch point, ramp, or source (a change at a bar line is `tempo`): `bpm 140, on: :bar`, `bpm 140, over: 4.bars`, `bpm :pace` raise one line spelling the `tempo` form.  `bpm` and `tempo` with no argument both return the tempo now.
- At the start of a song the base is the tempo, so song setups' `bpm 124` behave as a constant tempo (on a constant map `with_base` is that constant).  A `tempo 140` at position 0 also replaces the whole map (a step at or before 0 does), so there the two differ only in whether later changes survive.
- `Transport#bpm=` is the base setter for fresh timelines and code (not journaled; a new transport, `--bpm`'s `override_bpm`, code driving a transport); `Transport#reset_tempo(bpm)` is one constant everywhere, forgetting changes (take replay starts, undo back to a constant map, the spec_helper reset).
- Scenes and sections: `tempo:` (a change where they land).  `bpm:` raises (`Arrangement.bpm_value_message`, pointing at `tempo:`) unless something is named :bpm, which scenes then turn like any knob.  `:tempo` is reserved in `Session::Names` (with :master, :cue), so `tempo:` always means the tempo; the follow idiom's knob is `:pace`.
- Name collisions: `MB::Sound::Tempo` (the value class) and `Numeric#bpm` (`138.75.bpm`) are values; `Structure::Result#tempo`/`#bpm`, `Genre::Template#tempo`, `genre(:dnb, tempo: 174)`, and clocked `tempo:` options are readers and keywords for a value (nouns).  The genre builder's `tempo 174, range: 170..176` is a declaration on its own receiver (`Genre::Builder`, the template's default tempo, applied by `Template#setup` with `bpm`).

### Seeks, history, and quiet maps

A tempo line that a seek jumps over (`at_bar(9) { tempo 60 }`, then `seek 17`) counts from its own bar: the map is the one of the song played through, so a seek back to bar 13 plays at 60 (`Transport#tempo_from`, the one place that says so; his to confirm).  Until tween-clock-2 it counted from where the seek landed, and from the next buffer on: the Session now runs jumped-over lines before the span they land in takes its tempo (`#run_jumped_lines`; a session with a scheduler thread still hears them when that thread has run them).

The map keeps its history (`TempoMap#with` forgets only segments at or after a new one, like the meter map; a step at or before position 0, or to the tempo already in effect, adds nothing), and `Transport#seek` sets the tempo the map has at the target: inside a ramp, the ramp's tempo there, and the ramp plays on; before a later change, the tempo before it, and the change again where it was.  The reason: "the tempo at a seek target is what the ramp reaches there, so seeks and takes agree".  A followed source in effect at the target is read on the next cell.  The key map still collapses on seeks (a key set live isn't undone by jumping back).  Maps assigned whole (`Transport#tempo_map=`, a MIDI file's) are read the same way as any other.

A tempo followed by name (`tempo :pace`) stays where it was while no knob has the name (`clear_set`, `untrack` of its track, a new sound without it), and follows again once one does (an undo, a new knob): `TempoChanges#read_tempo_source`.

A map that stops moving from the current position on (`TempoMap#quiet_after?`: no ramp or follow in effect, no later segment) is marked quiet (`Transport#settle_tempo`, until the map changes or the timeline jumps) instead of being replaced by a constant map, so spans go back to the constant-tempo path (no span splits) while the history stays for later seeks.

`rewind` is a reset, not a seek (`Transport#rewind`): it keeps the tempo in effect and drops the map's history, so `bpm 140; rewind` plays at 140 from the start (and the specs' `bpm 120; rewind` cleanup resets the tempo).

Form passes entered mid-way: a seek into a section (`Form::Playback#seek_position`) relaunches the pass playing there; its knobs turn where the seek lands, but tempo ramps from its scene or section values (and the scene's block) are placed from the pass's start (`Session::Context#tempo_anchor`, set by `begin_pass`; the journal entry's `anchor:`), from the map's tempo there, so the seek hears what the ramp reaches at its landing, as the uninterrupted run did.  Knob ramps of a pass entered mid-way still start where the seek lands.

### Saved forms

- Takes record the map when it isn't one constant (`tempo_map:` in the start state, `TempoMap#rows`/`.from_rows`: `[pos, bpm]` steps and `[pos, from, to, length, curve]` ramps, the first position nil for -Infinity, a followed source as the tempo it reads then, curves as `Curve[:name]`), so a take started mid-ramp plays the ramp on and its seeks read the live history.  Takes without `tempo_map:` replay from their tempo alone.  Takes have no format version: a take line typed `bpm 140` mid-song replays as a base change, which sounds the same unless an earlier change was in effect when it was typed or a seek later goes back before it.
- Set documents (format 9, `:tempo_live`, graph_io.md): the writer saves the base (`bpm`, warning "tempo changes after the start aren't saved" when the map has later changes, as for meters) and scene/section `tempo:` values; scene blocks hold `tempo` (`Loader::SCENE_COMMANDS`), `bpm` there raises.  Documents before 9 load scene/section `bpm:` values and scene-block `bpm` lines as `tempo:`/`tempo`.
- MIDI files: `Transport#tempo_map = TempoMap.steps([[whole_notes, bpm], ...])` is the hookup for the FileSource tempo-map reader (positions = ticks / (4 * ticks per quarter)).

### Time math

Every conversion between tempos, seconds, whole notes, and frames goes through Transport or TempoMap, so there is one place for each formula.  The helpers keep their arguments' types (exact for Rationals; Floats in the same order of operations as the inline forms they replaced, so results are bit for bit the same):

- `TempoMap::WHOLE_NOTE_SECONDS_AT_1_BPM` (240) and `TempoMap.whole_notes_per_second(bpm)`, `.bpm_of(wnps)`, `.seconds_at(whole_notes, bpm)` (`seconds_at(1.0, bpm)` is a 4/4 bar in Float seconds; also the scripts' spelling), `.whole_notes_at(seconds, bpm)`; at a rate held in a variable (a clock's or a captured tempo: ClipSource, MIDI import, `Clip#bake`): `.seconds_for(whole_notes, wnps)`, `.whole_notes_for(seconds, wnps)`.
- At the current (cell) tempo: `Transport#seconds_of(whole_notes)`, `#whole_notes_of(seconds)`, `#frames_of(whole_notes, rate)` (unrounded; a Rational rate for an exact result), `#whole_notes_per_frame(rate)` (exact, cached while the tempo and rate hold: the Session's span rate, clocks, knobs, loop players, time limits; `#seconds` stays the Float form).
- Within a span of constant tempo: `Transport.position_at(from, offset, per_frame)` and `Transport.frame_at(pos, from, per_frame)` (floored: an edge on an exact frame lands on it), for the renderer's player starts/stops/wakes, master chain and bus segments, MIDI input stamps, `Session::Span#stamp`, tails, and knob frames.

`spec/lib/mb/sound/sequence/time_math_guard_spec.rb` fails inline copies in lib/ and bin/ (arithmetic with `whole_notes_per_second`, a `wnps` variable, a literal 240, or the two span shapes), with an allowed list for 240s that aren't tempos (a UI frame step), and pins each helper to the inline form it replaced.  Lengths times a rate the Transport gave (`count * per_sample`, `(left / per_sample).ceil`) stay inline.  `MixReport`'s section windows find their first frame with the exact rate (a Float rate `wnps / 48000.0` floored a frame early at some exact edges).

### Counted lengths

`node.bars` (`GraphNode#bars`) is a `Sequence::NodeDuration`: 1.bar (of the current transport's bar length when made) times the node, read on every sample.  `#hz` is a Pitch of a TempoNode with `count:` (`#lfo` its LFO), and Notes#lfo takes it as a tempo rate (`v.lfo(lfo_bars.bars)`), so a param or knob sets a tempo LFO's cycle while playing ("LFO controls are things I will want to turn"; dnb_reese's `lfo_bars`, library.md).

- Output: per sample, Hz (or seconds) of count times the duration at the tempo, computed like a Duration's value (`count.to_r * whole notes / wnps`, exact Rationals unless the tempo is a Float), so a steady count of 2.0 plays exactly like `2.bars` (Rational and Float tempos, node_duration_spec).  A buffer whose count holds one value is one cached number and a frozen buffer, like a plain TempoNode; a moving count is computed in doubles, and each sample whose float32 might differ from the exact path (checked against twice the worst error) is computed exactly, so every sample is the same at any buffer size.  Counts below `TempoNode::MIN_COUNT` (1/256) and NaN read as it.  Counts that aren't dyadic (0.3) are read as their float32 value.
- Phase: the tone integrates the moving frequency (no phase jump: a step from 2 to 0.5 bars moves the LFO no further in one sample than the new slope).  While the count is steady the phase stays locked to the timeline as a Duration's does; after it moves, the LFO keeps its place in the cycle (it is not pulled back onto the bar grid) until the timeline jumps (start, seek, resume), where the jump phase is the timeline position in cycles of the count's value on that sample.
- Plans: a TempoNode with a count isn't a plan param (`plan_unsupported_reason`); tempo LFOs following the timeline aren't either.  Delays and other length settings don't take a NodeDuration (one-line error); graph export prints `x.bars`, `x.bars.hz` (Registry::VALUES), and graph sweep has a factory.

## Measurements

- Carry without adoption: the running phase and the grid differ by a float32 ulp at a rebuild point of `3.bars.hz.lfo` at 174 BPM (2.4e-7, -132.5 dB; both within 2.6e-7 of the exact sine), so a preset's notch LFO carried at -133 dB instead of bit for bit (`carry_spec.rb`).
- Build-time tempo audit: every `bin/songs` script rendered with a hook reporting default-transport reads under a render session at another tempo: 314 sites when conversions read the default transport, only `TimelineNode#transport`'s fallback with `current_transport`.  Only granular_song (its spray's `density: 1.n16` and its bounced sources) and wind_chimes (its section envelopes' default hold, now an explicit `hold:`) changed, both kept bit-identical to the Bench picks.
- Tempo cells: 800 run frames is 16.7 ms at 48 kHz; cell tempos quantized to 1/1024 BPM; Float tempos rationalized within 1e-6.
- End of `render(bars:)`: estimating the frames to the end from the tempo at the last buffer's start ended renders under a followed tempo LFO 1-2 frames apart at 367 and 800 frames (session fuzz seeds 52, 82, 127; session_fuzz_spec keeps them and a shrunk song); `until_pos:` ends them on the same frame.
- Time math: ~110 inline copies of `/ whole_notes_per_second`, the literal `240`, and the span's position/frame stamping were replaced by the helpers, bit for bit (time_math_guard_spec pins each helper).
- Counted lengths: a non-dyadic count (0.3) differs from `0.3.bars` (rationalized to 3/10) by about 1e-6 (node_duration_spec).

## Open and deferred

- Counted lengths re-locking to the bar grid after the count moves (glide the phase back over a bar, or snap at bar lines): the conservative choice keeps the LFO's place; comes back if a performer hears the drift.
- `seek 32.seconds` and scheduler lookahead convert at the current tempo, not through the map: fine while ramps are short; comes back if a seek by seconds across a ramp lands wrong.
- The genre builder's `tempo 174, range: 170..176` is kept as written (renaming it `bpm` would read like the base too); for his decision.
