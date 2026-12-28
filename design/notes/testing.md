# Testing: tiers, merge trains, fuzzers, spec conventions

<!-- summary -->
Specs run in tiers: affected files and `rake spec:quick` (a 95% covering set plus changed units) while working; `rake merge:gate` after each merge into master-ai; `rake merge:batch` (the whole suite with the slow tier, smoke, golden, a fuzz soak) once per batch; `rake spec:check` (every kernel beside its Ruby mirror) about every two weeks.
Fixes add their case to a sweep or fuzz where one fits, so the covering set reaches them.  Guards in `spec/support/` fail examples that leak state, threads, warnings, time, or memory, and their messages name the fix.
Each agent runs specs in its own worktree: spec tasks compile first, so agents sharing one checkout would overwrite each other's builds.
<!-- /summary -->

## Quick reference

- Working: `bundle exec rspec spec/x_spec.rb:42`, `rake spec:quick` (`spec/quick_selection.rb`), `SLOW=1` for the slow tier of the files you changed; `rake spec:parallel` / `spec:full` (`spec/parallel_specs.rb`, `PARALLEL=N`).
- Before handing back a branch: `spec:quick` saved and grepped; `--tag smoke` for bin/ or input-buffer changes; `golden:check` for DSP, presets, plan; `docs:check` for notes and help; `memcheck:changed` for ext/.  Not `spec:full`, `merge:batch`, or a full memcheck.
- Merge train: `rake merge:gate` per merge (`spec/merge_gate.rb`), `rake merge:batch` + `plan:changed` + `memcheck:changed` per batch; the post-merge skill runs it.
- Sweeps and fuzz: `spec/support/graph_sweep.rb`, `spec/support/relation_fuzz.rb`, `spec/support/session_fuzz.rb`, `spec/support/history_fuzz.rb`, `plan_compare`; `FUZZ=N`, `FUZZ_SEED=n`.
- Budgets: `spec/time_budgets.yml`, `spec/support/render_budget.rb`, `spec/support/rss_cap.rb`, `render_allocations_spec.rb`.
- Memcheck: `rake memcheck:changed` (`MEMCHECK_DRY=1`), `memcheck:map`, `memcheck:status`; selection in `spec/valgrind/memcheck_selection.rb`.

## Intent

Tests exist so the maintainer can trust what he plays: what he heard renders the same, nothing he runs regresses, and a class of bug that was fixed stays fixed.  The suite should stay fast enough that agents run the right part of it without being told, and a slow spec is treated as a sign of a slow library path before it is given a budget.

## Tiers

- **While working:** the affected spec files, then `rake spec:quick`: the cheapest spec files reaching 95% of the suite's lib/ branches (`spec/quick_map.json`, below; files newer than it always run), `QuickSelection::ALWAYS` (whole-library guards and property sweeps: buffer-size invariance, take replays, graph sweep, relation fuzz), and the spec files of units changed since master-ai (mirror path, file-name prefix, top-level describe).  `QUICK_DRY=1` lists the selection.  Regression specs outside it run when their unit changes, and at merges.
- **The quick map's age:** made 2026-12-27 on 8799f192e (680 of 1,120 files reach 95% of 73,302 branches).  Its `reach` names, for each lib/ file, the cheapest spec files that reach what those don't of it: they run when that file changes.  Every spec file added since runs in each `spec:quick`, so an old map makes quick the whole suite: the one of 2026-10-25 knew 457 files, and quick ran 954 of 1,110 (87% of the suite's example time; with the new one 28%, in 721 of 1,120 files, before what a change adds).  `spec:quick` prints the map's date and how many files are newer.  Renew it with `rake spec:quick:map` when about a third are, or after big changes: about 1.5 suite times, with nothing beside it.  `QUICK_COV=dir` keeps the coverage, and makes the map from it again without the run; spec files that coverage lacks (no everyday example, or a process that died) are listed as `uncovered` and always run.
- **Slow tier:** plain `rspec` and `spec:parallel` skip what guards rare regressions (exactness at other buffer sizes, long renders); `SLOW=1` (`rake spec:full`, the merge batch, CI, always under memcheck) runs it.  In sweeps, `slow_tier(list, keep: 1)` keeps the first entries (`[[800], *slow_tier([[367, 368], [64]])]`; `expect_invariant` applies it); whole examples are tagged `:slow` only when a cheaper example in their area stays.  A branch runs the slow tier of the spec files it changed, so a slow-only failure doesn't first appear in a merge batch.  Never move a check of what is heard at the played settings into the tier.
- **Merge gate** (`rake merge:gate`, about 1.5-3 min): compiles, then runs the specs of units changed on either side of the merge (from its parents' merge base), `QuickSelection::ALWAYS`, `MergeGate::GUARDS`, and the gems' specs; it prints what the batch end should add.  `merge:gate[sha]`, `MERGE_DRY=1`.
- **Merge batch** (`rake merge:batch`, `OUT=dir`, `BATCH_STEPS=suite,smoke,golden,soak`): `spec:full`, smoke, `golden:check`, and a soak (the fuzzers on fresh seeds, then `rake spec:sweeps`; `SOAK_SWEEPS=0` leaves those out), plus `plan:changed` and `memcheck:changed` against the batch's start.  A failure is traced to its merge (the post-merge skill's `find_merge.sh`) and fixed in that branch's area.
- **Check mode** (`rake spec:check`): the whole suite with every kernel beside its Ruby mirror (`MB_SOUND_KERNELS=check`; `check_skip` examples out), then the mismatch count (kernels.md).  About 45 min at PARALLEL=12; about every two weeks, at a pause.
- **Smoke** (`spec/bin/script_smoke_spec.rb`, `:smoke`, about 1.5 min): every bin/ script with `--help` and a short real render, shared-buffer checks raising (`MB_SOUND_CHECK_SHARED`).  New scripts join its tables.
- **Plan:** `rake plan:full` (all 21 block sizes, `MB_SOUND_PLAN_FULL=1`, about 35 s); `rake plan:changed` runs it when a branch changed the plan layer by 50+ lines (`PLAN_DRY=1`).  `MB_SOUND_PLAN_CHECK=1` suites when plan code changes.
- **Sound guards:** `rake golden:check` (sound_guards.md), with `MB_SOUND_GOLDEN_DIR` pointing at the approvals folder outside the repo.

## Running suites

- `rake spec:parallel` splits files by their last measured times (`tmp/spec_file_times.json`; SLOW runs keep `tmp/spec_file_times_full.json`), keeps each run's logs in `tmp/parallel/<run>/` (`latest` is the newest, 30 kept), and ends with the slowest files (over 8 s) and examples (over 2 s).  `PARALLEL=N`, else half the CPUs capped at 1.5 GB of available memory per process; `SPECS=` for a subset.  Concurrent spec processes are safe (per-process temp dirs and coverage files).
- Spec tasks compile first, and spec_helper stops a run whose C extensions are older than their sources (`MB_SOUND_STALE_EXT=run` overrides).
- Run specs from local disk: over a network mount every Ruby start costs about 5 s.  When several agents share a machine, serialize heavy runs (suites, golden, memcheck) with `flock <lock file> <cmd>`; a local setup names the lock.
- Coverage is opt-in: `SIMPLECOV=1` (about +20% suite time); scripts run by specs get `spec/subprocess_coverage_helper.rb`; `rm -rf coverage` is safe.
- Timings to expect (vary by machine and load): suite about 1 min at PARALLEL=12 on a 16-core desktop; about 3 min at PARALLEL=8 on an 8-core laptop, plus about 1.6 min for the slow tier.

## Sweeps and fuzzers

A fix adds its case to one of these where one fits, besides its own regression spec, so the covering set reaches the class of bug (a new guard spec or sweep is a proposal he approves):

- **Graph sweep** (`spec/support/graph_sweep.rb`): every GraphNode, multi-output, and Filter class, and every filter type, in small graphs with modulated inputs, MIDI clips, Synths, stereo bundles, and feedback loops, planned and unplanned at 1/128/800-sample buffers with `:check_shared`.  Its examples ask for no error and finite samples; they don't compare the sizes, or planned with unplanned, so "the same at any buffer size" is each node's own test (`BufferSizeHelpers#expect_invariant`).  A new node class fails its guard until the sweep builds it or `GraphSweep::EXEMPT` says why not.  It also gives every signal and control one NaN and one infinity (`GraphSweep::BadContext`): the graph must be finite 0.15 s later, no finite buffer on the way may be louder than 1.5 times the clean run, and it must end within 12 dB of it, and a class with inputs that no factory gives one fails its guard unless `GraphSweep::NOT_FED` says why.
- **Relation fuzz** (`spec/support/relation_fuzz.rb`): seeded random graphs checked planned == unplanned at `:exact`, `:fast` within -60 dB RMS, plan check mode, `to_ruby` and document round trips, buffer sizes within -80 dB.  Failures shrink to a minimal graph printed as Ruby.  `RelationFuzz::KNOWN` lists open bugs with reasons.
- **Session fuzz** (`spec/support/session_fuzz.rb`): seeded small songs as render scripts (tracks, scenes, drum grids, tweens, swaps, stops, mutes, solos, clip-matrix launches, knob turns) checked for errors and stray warnings, 367- vs 800-frame buffers within -80 dB, plans off vs on, and timeline-following parts launched mid-song vs from bar 1.  New commands append to `SessionFuzz::COMMANDS`; `SessionFuzz::KNOWN`; ties shuffle with `MB_SOUND_SHUFFLE_TIES=seed` (`spec/support/tie_shuffle.rb`).
- **History fuzz** (`spec/support/history_fuzz.rb`): random console lines on one track (instruments, kits, and blocks, turns, hands, live cables, refused lines, undo, redo, `untrack`), many inside the bar another waits for, compared as state (knobs, kinds, ranges, paths, cables, the saved set, the take's replay) with what a small model says.  A new way to change a track's sound appends to `HistoryFuzz::OPS` and `Model`.  `HistoryFuzz::KNOWN` is what isn't built yet (a patch block typed over a sound that plays shares its knobs until it lands); `HISTORY_KNOWN=1` counts it.  Another instrument is checked with nothing left out.
- **Undo fuzz** (`spec/support/undo_fuzz.rb`): random lines on two tracks, two buses, and two scenes, with `undo` and `redo!` several steps deep.  It has no model: after each line it notes the saved set and what sounds (clips, notes, level, sends, cables, mutes), and undo has to bring back what was there before the line, `redo!` what was there after it, and a refused line nothing.  A new option or command goes in `UndoFuzz::OPTIONS` or `LINES`.  `FUZZ_SEED=n` prints a failure with only the lines it needs; `UndoFuzz::KNOWN` is what is written down as known.
- **In-step fuzz** (`spec/support/in_step_fuzz.rb`): random seeks, stops, lines typed again, mutes, and undo about tracks that share a stereo sound; after every buffer the sound has made each frame once, and every started player's graph is where it is.
- **Port fuzz** (`spec/support/port_fuzz.rb`): random lines about a track of sines made inside `.oversample` (another reader of its LFO, the track typed again, muted, stopped, wires), against the same track without it and with the wires written in the code.  A new kind of source that crosses the edge goes in `PortFuzz::CODE`.
- Also: a `plan_compare` case, a script smoke row, a recipe round trip.
- `FUZZ=N` runs long, `FUZZ_SEED=n` reproduces.
- **Big sweeps** (`spec/support/sweep_sample.rb`, whose `FILES` lists them: every declared setting's states, pairs, and ends, the declared effects and filters, and the slow tiers of the route paths, library variants, page places, demos, reverb growth, and inspector binds): over an hour of CPU whole, so every suite runs a sample picked by a seed that is new each run, printed at the start of `spec:parallel` and beside a failure (`SWEEP_SEED=n` with the same `SLOW` repeats it).  `rake spec:sweeps` (`SWEEP=all`) runs them whole, in the merge batch's soak and after changing what a class declares (`SWEEP=all bundle exec rspec <file> -e FourPole` for one).

## Guards and budgets

Each fails the example that broke the rule, with the fix in its message:

- **State:** `spec/support/session_guard.rb` (a Session left playing or holding set state; `MB_SOUND_SESSION_CHECK=report|off`), `take_line_guard.rb` (`take.end_line`), `child_guard.rb` (starter children; `close_inputs(graph)`, `leaves_children: 'why'`), `transport_guard.rb` (`MB::Sound.rewind`), `ui_thread_guard.rb` (terminal UI threads; `leaves_ui_threads: 'why'`).
- **Warnings** (`spec/support/warning_guard.rb`): any Ruby warning reaching the real stderr fails, from subprocesses and `fork_script` children too, `:deprecated` and `:performance` included.  Expect deliberate ones with `expect { }.to output(/.../).to_stderr` or `expect_script_warnings(/.../)`; `WarningGuard::ALLOWED` is for gems only, with reasons.  Shape warnings: set every instance variable in the constructor (nil until used), or `GraphNode::IvarPreset.declare` in a GraphNode module.
- **Time:** `spec/time_budgets.yml` caps each file (20 s) and example (8 s) in runner seconds, scaled per machine by `spec/host_speed_bench.rb` (`MB_SOUND_SPEC_CALIBRATE=1`); entries need reasons.  `SpecBuffers.join` for buffers; `wait_until`, `wait_settled`, `Tiles#refresh` instead of sleeps (`spec/spec_hygiene_spec.rb`).
- **Renders and memory:** an unpaced NullOutput may render 60 s of audio per example (`render_budget: { seconds:, reason: }`); any example passing 6 GB resident fails (`spec/support/rss_cap.rb`, `MB_SOUND_SPEC_RSS_CAP`).
- **Allocation:** `render_allocations_spec.rb` caps steady-state objects and bytes per 128-frame buffer for four graphs (`spec/support/allocation_budget.rb`, `ALLOC_REPORT=1` names the sites).  Every Numo operation allocates a few objects (in place too: `FastArithmetic` helpers), and a return or break out of a block, `loop do`, and `each_with_index` allocate an imemo each (graph_nodes.md).  `bin/gc_soak.rb` plays a song live with GC off and reports the RSS slope and allocating lines; `spec/bin/gc_soak_spec.rb` caps it in the slow tier.
- **Forks:** `fork_script` children time out after `ForkScript::TIMEOUT` (300 s, `MB_SOUND_FORK_TIMEOUT`) and print diagnostics.

## Memcheck

- `rake memcheck:changed` selects specs from `spec/valgrind/memcheck_map.json`: changed extension dirs, users of changed shared headers, lib/ files naming a `Fast*` module, changed memcheck specs; the full list for suppression, `gc_stress_calls.rb`, `mb_ext_helpers.h`, or Rakefile memcheck changes, a new extension, or over half the extensions.  Every selection also runs the graph sweep (`MemcheckSelection::ALWAYS`).
- The map records the ext/ structure it was made from; a branch that changes that structure runs `rake memcheck:map` (about 5 min natively) and commits the map, or `memcheck_selection_spec.rb` fails naming the command.  New memcheck specs go in `MemcheckSelection::SPECS`.
- Memcheck runs set `MB_SOUND_MEMCHECK=1`: inputs that only add Ruby time shrink, and examples tagged `memcheck_skip: 'reason'` stay out; times go to `tmp/memcheck_times.json`.
- The full `rake memcheck` (`MEMCHECK_PARALLEL=N`, logs in `tmp/memcheck/<run>/`) is a pre-release step or a deliberate leak hunt, never "due" by merge count or age; it records a stamp `memcheck:status` reports.

## Open and deferred

- No guard yet for several prose rules: `TracePoint` or a stateful `Random` in lib/, `eval` in loaders, `sleep: false` and fixed `tmp/` names in specs, reopened core classes, unused `static inline` functions in `.c` files, look-ahead in library instruments.  Each would be a row in `spec/spec_hygiene_spec.rb`'s table of pattern, reason, and fix.
- Time budgets fail only when the machine was otherwise idle during the batch (`MB_SOUND_SPEC_BUDGET=idle`); a load-aware budget for branch runs is open.
