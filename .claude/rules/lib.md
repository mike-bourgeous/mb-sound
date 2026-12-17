---
paths:
  - "lib/**"
  - "presets/**"
  - "golden/**"
---
# Library code

Current design, each with its reason; the topic's note has the rest.  Where a guard spec checks a rule, its failure says how to fix it.

- **Sound changes:** changes to DSP, presets, or the plan layer run `rake golden:check`.  A moved piece goes to him as a Bench set; only his verdict re-approves (`rake golden:approve[name] RUN=dir`), and the report names the pieces a deliberate change moves (sound_guards.md).
- **Shared buffers:** every consumer calls `get_sampler` on nodes it stores, so reuse branches through a `Tee`.  `#sample` buffers may be reused and frozen: copy before in-place work only if `buf.frozen?` (`GraphNode::FrozenCopy`); steady-input caches key on `GraphNode::FrozenView::Key`, Tee-derived caches check `GraphNode::BranchWatch`, never `Tee.branch_changes` alone (graph_nodes.md).
- **Buffer sizes:** same output at any buffer size where it's cheap.  Self-changing state works on an 800-sample grid of the node's own time (`MB_FLUSH_GRID`, `Synth::SKIP_GRID`), within -80 dB if possible; existing invariance stays unless a change has a reason to give it up.
- **Plan layer:** an as-if transformation.  A node with `plan_describe` (`Plan::Describable`) gives its unfused samples bit for bit; call `Plan.changed(node)` after structural edits (plan_layer.md).
- **Session:** changes go through `Session#change`, landing on an exact sample under the render lock; new graphs, bus chains, and master chains are warmed in a sandbox first (`Session::Warming`).  Tracks, groups, knobs, buses, and racks share one namespace (`Session::Names`).  Sessions keep one instance-variable layout (`ivar_layout_spec.rb`).  Per-Session data goes in `Session::PerSession`, since a WeakKeyMap's values are strong.
- **Live paths** (console commands, the UI, saving): never fork (start processes through `MB::Sound::Starter`), never `require` at run time (`MB::Sound::RequireOnce`), never enable a TracePoint (YJIT drops compiled code; recipes use `FastRecipe.frame_binding`).  Errors that must not stop a live set go through `MB::Sound.live_error`.
- **Render path:** reuse buffers and Arrays, zero with `BufferHelper.zero`, do once-per-graph work in `Session#add`; budgets in `render_allocations_spec.rb`.  Integer frame counters on hot paths, Rationals for musical positions.  Remove a slow path's cost rather than caching around it.
- **Values:** dB arguments through `Decibels.gain_of` (bare numbers are linear gains; `db_gain:` keeps bare dB); phases in cycles; lengths accept Lengths and plain numbers in their usual unit.  Knob, option, and param declarations build a `MB::Sound::Param`.  Build-time tempo conversions read `Sequence.current_transport`.
- **Determinism:** randomness from `MB::Sound.seed`/`next_seed`, per-copy from `MB::Sound.with_seed`, counter-based draws (`Generative::Dice`), never a stateful `Random`.  Sorts whose ties matter sort by `[key, index]` (Ruby's sort differs by platform).  `!` is overridden on Note and Step: test with `nil?`, never `!x`.
- **Where mb-sound departs from the hardware that inspired it,** the playable version is `:musical` (default), the faithful one `:hardware` (filters.md).  Library instruments never look ahead on their input; feel belongs on a generator or a saved stream rack.
- **Readings** of memory, CPU, or load go through `MB::Sound::ProcessStats`; things closed at exit register with `ExitClose`, never their own `at_exit`.
- New `lib/` files are git-tracked before release tasks see them.  Siblings: `mb-math`, `mb-util` (git dependencies).
