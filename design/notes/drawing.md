# Drawing: graphs, racks, and lanes on one path

<!-- summary -->
Every terminal drawing goes one way: Plot builds cells into an `MB::Term` grid, the console prints a grid's lines, and UI panes blit a grid into the screen's grid (`Plot::Live#draw`, `Plot::Graph#draw`).  `Plot.graph(node)` (`node.draw`, `rack(:dub).draw`, scripts' `-g/--graph`) lays a graph out by rank: boxes from inputs on the left to the output on the right, typed wires (audio solid, control dotted, notes dashed, feedback double under the boxes), port names on slots, constants inline.  The layout (`Plot::Graph`, frozen, generic) is built once off the painter; the `:rack` pane (`ui :session`, under the racks) draws a rack instance's ports, knobs, slots, and inner graph from its `RackInfo`.  `node.draw(waves: true)` puts a scope in every box, heard from a second copy (`Plot::Wiring`).  Lanes (`view`/`lanes`) are not built yet.
<!-- /summary -->

## Quick reference

- `node.draw` (any Traversable) or `MB::Sound::Plot.graph(node)` returns a `Plot::Graph` that prints itself in Pry; `#lines(color:)`, `#to_s`, `#show`, `#save('g.txt' | 'g.ans' | 'g.html')`, `#size`; `rack(:dub).draw` draws a rack's inside on stand-ins, its ports as the left edge; `Session#graph_view.draw` the session (players into the master chain; `Plot.graph(replace: { node => node })`); scripts' `-g/--graph` print the graph (or the song's session) at the start.
- `node.draw(waves: true)` returns a `Plot::Wiring::View`: the map; `.near(:lp4)`, `.right`, `.left`; `.lens(:lp4)`; `.strips`; `lines(width:, height:)`, `save`.  `Plot.wiring(node)` gives only the data (a frozen `Wiring::Snapshot`).  The pane: `ui.show :wiring` on the sound-design screen (arrows, Enter, `n`).
- The rack pane: under the racks in `ui :session`, or `ui.show :rack` in other tiles (it follows the racks pane's picked knob's instance; in its mode arrows pan the drawing, Shift by a quarter of the pane, Home back, `n`/`p` the next or previous instance).
- Code: `lib/mb/sound/plot/graph.rb` (generic layout and text drawing), `lib/mb/sound/plot/graph_view.rb` (mb-sound's side: graph walks to boxes and wires); `lib/mb/sound/ui/rack_pane.rb` (`Panes::RackDetail`); `lib/mb/sound/plot/wiring.rb` and `plot/wiring/` (the diagram), `lib/mb/sound/ui/wiring_pane.rb`; specs `spec/lib/mb/sound/plot/wiring/`, `spec/lib/mb/sound/plot/graph_spec.rb` (every graph sweep factory lays out and draws), `spec/lib/mb/sound/ui/rack_pane_spec.rb`; help `help :racks`, `help :plots`.

## Intent

Everything mb-sound draws (plots, live screens, racks, pictures of graphs, lanes on a timeline) is one kind of drawing, so a picture looks the same in the console and in a pane, and is written in the same words as the sound it shows.  It never writes its own terminal bytes, and drawing a graph never depends on an outside tool again.

## Current design

It began as "One UI code path for plots, `vis`, racks, graph drawings and lanes: a rack pane, `Plot.graph` rank layout, `view`/`lanes` stacked on one time axis, the live lanes pane" (phase V of the racks proposal, `research-racks`, `research/racks/PROPOSAL.md` section 5 and row V of section 7, which the maintainer approved: "Racks look good; go ahead").  A drawing is cells in a grid, drawn in DSL words.

### The one drawing path

| Drawing | Built by | Cells from | Console | Pane |
|---|---|---|---|---|
| charts and figures (plots, `vis`, spectra, previews) | `Plot.chart`/`figure`, presets, `Plot::Panels` | `Text::Frame` (layout once, marks per frame) | `Renderable#show`/`lines` | `Plot::Live#draw(chart, grid, x:, y:)` blits |
| graph drawings | `Plot.graph(node)` -> `Plot::Graph` (layout and picture once) | `Plot::Graph#draw` (runs of styled cells, `put_run` as `UI::Canvas` writes) | `Plot::Graph#show`/`lines` (a `MB::Term::Cells` grid) | `Plot::Graph#draw(grid, x:, y:, w:, h:, scroll:)` writes the window into the screen's grid |
| lanes (Open) | `view`/`lanes` -> a Figure of lanes sharing one `Plot::Scale::Time` and gutter | `Text::Frame`, `Mark::Notes` | as charts | `Plot::Live#draw` |

- A drawing never writes terminal bytes: it fills a grid of the screen's class (`Kernels.cell_grid`, or the class of the pane's grid), and the screen's one frame writer sends the changed cells (terminal_ui.md: panes never write their own bytes).  The console prints the same grid's lines in the terminal's color mode, so a pane and `node.draw` show the same picture.
- Colors are UI roles (`MB::Term::Themes`, the theme the tiles use: `:text`, `:dim`, `:name`, `:key`, `:warn`, `:band_mod`), resolved when the drawing fills its grid: a graph drawn in the console wears the current UI theme, and `color: :none` gives plain text for specs and `.txt` files.
- Static vs. per frame (the UI owner's contract, racks.md "Agreed follow-ups"): `Plot::Graph` holds the layout (boxes, columns, rows, wire routes) built once, frozen and Ractor-shareable, off the painter (a rack's comes from its stand-in build, remembered per Rack beside its latency); per frame a pane only blits a window of it.  Live values in the boxes (taps with Session stamps) come with lanes and will redraw only the cells they own.
- A drawing copies the text it is given (`Internal.plain_copy`): a graph document's Strings lead through their file context to the document's graph and the transport, and `Ractor.make_shareable` freezes all it reaches (draw-freeze-1).  Every frozen snapshot (`param_snapshot`, the inspector's params) is made the same way; a node in one raises `TypeError` with nothing frozen.  `draw_library_sweep_spec` draws every library sound.
- `node.draw` is the only graph drawing: `graphviz` (DOT text and a PNG through the system's `dot`) is retired, and the `graphviz` package isn't a dependency (Dockerfile, CI, README).  The script runner's `-g/--graph` prints the drawing; `Session#graph_view` draws through `#draw`.
- `UI::TreeText` (the buses pane's routing tree) stays a tree.  The racks pane stays the list of instances with their knobs to turn; the rack pane is its detail, as the clip detail is the matrix's.

### `Plot.graph`: the walk

`Plot::Graph` is generic (plot boundary: no mb-sound types) and takes boxes and wires; `Plot.graph` (mb-sound's side, `graph_view.rb`) walks a graph into them, from the node, or every channel of a bundle, through `#sources` and `#feedback_sources`:

- Plumbing folds away: Tees and their branches (a node read in several places is one box with a wire per reader), knob readers into their knob, and the outputs of a multi-output node into one box with an output slot each (`port_info[:out]`: `out_1`, `out_2`, ...), its own edges to and from its outputs left out.
- Numbers and Constants read by one input show inline on the input's slot (`cutoff 1200`); a Constant read in several places is a box.  Knobs stay boxes.
- Boxes say what the node is in DSL words: its name, else the recipe's method (`filter`, `delay`, `duck`), arithmetic as `+`/`×`/the operator, a tone's wave, a knob's name, else its type in words (`Traversable.words_of` at depth 0); never a class name.
- Input slots are `port_info[:in]` in order (main inputs first as the node lists them), each wire typed by its edge (`:audio`, `:control`, `:notes`) and dimmed when `port_active?` is false.  Feedback edges (`feedback_sources`; a feedback loop's variable reads its loop as one) get slots after the others.
- A rack's stand-ins become port boxes at the left edge, named by the port (`sig`, `side`, `keys`), their main and side wires typed by the port's declared type (`port_types:`; a stand-in is a Constant, which would read as control), and its result feeds an `out` box at the right (an input per channel of a bundle).

### The layout (Sugiyama-style, deterministic)

1. Columns by the longest path to an output (feedback edges and any cycle's back edges left out), so a node sits as close to what reads it as its other readers allow, inputs on the left; port boxes in the first column, the output last.
2. A wire skipping columns passes through one-row placeholders in the columns between (drawn faded: "wires that skip ranks drawn faded and behind").
3. Order within columns: start from the walk's order (main inputs first), then barycenter sweeps toward the output and back.
4. Rows: boxes stacked in column order with a blank row between, each pulled toward the rows of the wires it connects (a straight wire where there is room), columns padded so the drawing is about as tall as its tallest column.
5. Gaps between columns hold one vertical track per net (a source slot's wires of one style, so fan-outs branch with `┬├┤`, and an audio and a control wire from one slot keep their looks); crossings of different nets draw the horizontal wire over the vertical.
6. Feedback wires leave the source's output into the gap after it, run along their own lane below every box, and come up the gap before the target into its feedback slot.  Forward wires that close a cycle are drawn as feedback the same way (`graph_spec` "draws a cycle among forward wires as feedback").

### The look

A box is a frame with its title set in the top rule, one row per input slot (an arrowhead `▸` where a wire arrives, the slot's name, an inline value in the value color), and output slots on its right edge (`├` where a wire leaves; several outputs numbered).  Wires: audio `─│` solid, control `┄┆` dotted, notes `╌╎` dashed in the note hue, feedback `═║` double in the warning color, skipped ranks dim.  `glyphs: :ascii` draws `- | + > =`.  Titles and slot names are cut to 18 and 14 columns with an ellipsis.

### Modules that are plots (`Plot::Wiring`)

For understanding a sound: "seeing the input waveforms into an FM or distortion and the resulting output" (the maintainer).  What must stay true: what goes into a module and what comes out are shown at the same instants; the picture is of this sound; looking never disturbs what plays.

- **The data stands apart from any drawing.**  `Plot.wiring(node)` gives a `Wiring::Snapshot`: parts (title, kind, settings, wave over the note, curve), cables, and the window the scopes show.  It is frozen and holds no graph node, so slides or a graphical view read the same thing.
- **The sound comes from a second copy** (`Wiring::Copy`): the graph's own document (`GraphIO.dump`) loaded in a Session of its own that never renders, playing its clip from the start; live MIDI becomes one held note.  Nothing is tapped on the audio thread and the node drawn is never sampled.  What can't be copied (a live input, a Ruby block, which a drawing never runs) is drawn without waves, saying why.  The pane copies one voice as RENDER does (`UI::WiringRender`).
- **Which nodes get a box** (`Wiring::Reader`): what makes or shapes sound, and a sum or product of two moving signals.  A gain folds into a label where it lands, a scaled envelope into the range it sweeps, note plumbing into nothing, a sum only another sum reads into that sum.  A synth is the voice that played the first note.  Each synth has its own voice.  Arithmetic that bends a wave (`** 2`, `1 / x`) is a box; what only scales or adds is a label (`-6.02 dB +0.5`, `×-0.5` turned over).  A node with several outputs shows them over each other, and a reader's input is the one it reads; an oversampled part is put back on the clock that is heard.  Copies of the same title wired alike fold by shape (`ramp ×7`).
- **Inside a feedback loop** nothing can listen (it runs a sample at a time in C), but the loop's output is all its inside needs: in one more copy the loop's variable is given that output, early by the loop's latency, and the body runs as a plain graph.
- **Two clocks:** a pitched sound shows three periods from a rising zero, 0.15 s into the note; slow signals show the whole note with a mark at that moment; sounds without a pitch (kits, noise) show 120 ms.
- **Scale:** each box fits its wave and prints the scale.  A wave over full scale *at the output* spills out of its box in red with its level; inside the sound a level over 1 clips nothing, so it only prints its scale.
- **Fit** (`Wiring::Layout.fit`): width depends on the faces' width and height on their height, all but the cable tracks, so three small layouts foretell the size and a few settle it.  A map too big leaves out its modulators (each setting still says how far it moves), then sums and products, and says so; one still too wide shows the last box with its neighbors.
- **The lens** (`Wiring::Lens`): a shaper's curve with the input turned below it and the output beside it; FM as pitch, wave, and partials; a filter's response over the partials in and out; a large scope for the rest.  **Strips** (`Wiring::Strips`): every module across the whole width on one time axis, cables in a gutter, for a narrow, tall terminal.
- **The pane** reads on a `PatchRender::Worker` when the voice, its note, or a knob it reads changes, and draws on a `ChartWorker`; a frame copies cells.  It follows the inspector's row by recipe key.  A number in the code that was turned is a knob in its copy (`PatchRender::TurnedCells`), so its box says the value now; the others read as written.  A knob that a live cable or an LFO moves is drawn at one moment, taken when the LFO went on or something else turned.

### The rack pane

`Panes::RackDetail` (`:rack`, a set pane beside `:racks`, so not on the `:wall`; the lower half of `ui :session`'s racks column; elsewhere `ui.show :rack`): the instance the racks pane's pick is on (else the first), drawn from `Snapshot#racks` (`Rack::RackInfo`, Poll, no render lock) and knob values from `Snapshot#knobs`:

- header: path (or name), kind, signature, latency;
- ports: typed, optional ones marked `?` (`sig:audio side:audio?`);
- knobs: one row each with its value and range (read-only here: turning stays in the racks pane, which journals `turn` lines);
- slots: `RackInfo#slots` (empty until racks have slots: the line says so);
- the inner graph: `RackInfo#graph`, a `Plot::Graph` of the rack's stand-in build (the rack's definition, the same for every instance), its window written into the screen's grid below the header (a dim `…` in the corner while more lies beyond an edge); in the pane's mode arrows pan it (Shift: a quarter of the pane; Home: back) and `n`/`p` change the instance with a flash (view state only: no Session change, so nothing to journal).
- Lines whose segments run past the edge end in an ellipsis (`RackDetail.line`; `text_fit_spec`).

`RackInfo#graph` is nil when the stand-in build fails (a default, so other constructors keep working); `Rack#graph` builds it once per Rack value from the same stand-in build as the latency (`Rack::GRAPHS` beside `Rack::LATENCIES`).  `Racks.selected` is the instance whose knob the racks pane picked while in its mode (per process, like `Clips.selected`).
### Known gaps

What graphviz drew that `node.draw` doesn't, and other limits:
- Image files (SVG/PNG): `Plot::Graph#save` writes .txt, .ans, and .html, whose colored text is the closest to a picture.
- One box per per-channel DSL call: `ChannelGroup` keeps the call's members, inputs, per-channel arguments, and argument nodes for such a fold (LiteralBinding reads `bundle`); `node.draw` draws every channel.
- A reverb's network inside its box: `Reverb#layout` has it.
- A per-node detail line (a filter's type and Q, a delay's interpolation): slot values and the typed panels cover part.  Settings a node keeps as plain numbers rather than inputs don't show (`lp4(1200)` lists no cutoff in `#sources`; the typed panels from `param_snapshot`/`preview_data` will show them).
- A Synth draws every lane (an irack's drawing is ~150 boxes: owner groups would collapse them).
- Long rank-skipping wires make drawings wide (owner groups and panning help; no compaction).
- The layout is only as good as a few barycenter sweeps (no transposition step).

## Measurements

- Instance drawing relayout (the dub rack's definition boxes with each knob's value as an inline slot, `Plot::Graph.new` with the boxes changed): ~5 ms for the 17-box dub rack on the Mac, so it would be built off the painter when values change, not per frame.  Captures in the private UI notes (2026-11-21-racks-v-2-captures: `rack_dub_instance.txt` beside `rack_dub_definition_graph.txt`).

- The wiring diagram, Mac container at load 9-11: reading a library sound 0.1 to 2.5 s (a second copy of all its voices), a pane's reading of one voice about 0.55 s paced beside a playing session, drawing 236x63 about 60 ms there.  A normal-priority thread beside a playing session woke 1.0 ms late at p99 with no pane working, 2.2 with RENDER nonstop, 3.6 with the wiring pane reading nonstop, 4.0 with it drawing nonstop.

## Open and deferred

- The wiring diagram: the score (the Ruby with a scope under each call; reads on a phone, chains only so far) comes back when it is wanted for teaching or slides; taps on what plays only for live input; a picked copy among folded ones when the graph names its copies.
- Lanes: `view`/`lanes` stacked on one time axis and the live lanes pane, with live values in boxes (taps with Session stamps); the next slice of the drawing path.
- Owner groups (collapsing a Synth's lanes or a rack's inside into one box), typed panels inside the boxes (`param_snapshot`/`preview_data`), `highlight: :plan`: next slices.
- The instance drawing in the rack pane (knob values as an inline slot on each knob box, relaid out off the painter when a value changes) vs. the definition drawing it shows: his question, with the captures above; the definition stays until he picks.
- Image files of drawings (SVG/PNG through Plot's renderers, for the blog and videos), or are `.html`/`.ans` enough: his question.
- `ChannelGroup`'s per-channel call fields, read only by the old graphviz drawing: fold each per-channel call into one box in `Plot.graph`, or drop the unread fields: his question.
- Reverb's network inside its box (the old `show_internals:`): draw it in `Plot.graph`, or leave it gone: his question.
- The rack pane's NAV number in `ui :session` (it moved the panes after it up by one: clip matrix 8 to 9, clip detail 9 to 10, MIDI 10 to 11, landed 11 to 12): keep, or give the rack pane the last number: his question.
- The buses pane drawn by `Plot.graph` instead of `UI::TreeText`: he said "If it ever supports loops"; it does (cycles draw as feedback), and bus routing can't loop anyway (`to:`, `feed`, and readers refuse a loop through `live_error`; one that slipped through warns and reads silence; buses.md).  A note for later, not built.
- Knobs inline instead of boxes: "knobs can stay boxes for now".
- Layout compaction for long rank-skipping wires and a transposition step after the barycenter sweeps: come back if drawings of real songs are too wide or tangled.
