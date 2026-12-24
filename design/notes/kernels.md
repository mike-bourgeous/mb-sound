# Kernel registry (C kernels and their Ruby mirrors)

<!-- summary -->
`MB::Sound::Kernels` (`lib/mb/sound/kernels.rb`) registers every C kernel beside its Ruby mirror, and one switch picks which runs: `MB::Sound.kernels = :c` (default) `| :ruby | :check`, `Kernels.set(fast_plan: :ruby)` per kernel or group, `Kernels.with(:ruby) { ... }`, `MB_SOUND_KERNELS=ruby` (or `check`, `c,fast_ui=ruby`).  `:check` runs the mirror on deep copies, then C on the originals (so results are `:c`'s), and raises `Kernels::Mismatch` on any difference (exact unless the entry's tolerance; a composed kernel, e.g. a plan, within its parts' largest).  Call sites dispatch through `Kernels.svf(...)` or the owner's method (`Tone#run_kernel`); lib/ calls C only from `*_c` methods.  Guards: `kernels_guard_spec.rb` (every Fast* function registered or in `UNMIRRORED` with a reason), `kernels_check_spec.rb` (check mode over the graph sweep and extra scenes).
<!-- /summary -->

## Quick reference

- Switch: `MB::Sound.kernels = :c | :ruby | :check`, `Kernels.set(fast_plan: :ruby)`, `Kernels.with(:ruby) { ... }`, `MB_SOUND_KERNELS=check` (or `ruby`, `c,fast_ui=ruby`).
- Register a new kernel with its mirror beside it (`Kernels.register :name, c:, ruby:`); lib/ calls C only from `*_c` methods.
- Guards: `spec/lib/mb/sound/kernels_guard_spec.rb`, `spec/lib/mb/sound/kernels_check_spec.rb` (also: plan ops declare toleranced kernels, `Op::Base#mirror_kernels`; check-mode adoption), `kernels_recipe_quiet_spec.rb`.
- Whole suite in check mode: `rake spec:check` (realtime examples tagged `check_skip: 'reason'`).

## Intent

Every C kernel has a Ruby mirror beside it, and one switch decides which runs, everywhere at once.  The mirror is the readable reference for what the C computes, a full-Ruby mode for debugging and teaching, and the oracle the C is checked against, so C bugs and drift between the two both surface in tests.  His rule for switches: "I'd generally prefer avoiding split realities.  Change something once across the board."  There is never a separate way per subsystem to pick C or Ruby, and never a C call the switch can't reach.

## Current design

Ruled out: a per-subsystem environment variable, keyword, or class flag for picking C or Ruby, and a C call from lib/ that the switch can't reach.

### One switch

```ruby
MB::Sound.kernels               # => :c
MB::Sound.kernels = :ruby       # every kernel's Ruby mirror (a full-Ruby reference mode)
MB::Sound.kernels = :check      # both, compared; Kernels::Mismatch names the kernel and first difference
MB::Sound::Kernels.set(fast_plan: :ruby, svf: :check)   # entry names or groups (the extension's name)
MB::Sound::Kernels.with(:ruby) { node.sample(800) }     # scoped; also with(:c, fast_ui: :ruby)
MB::Sound::Kernels.mode_of(:svf)                        # => :c
MB::Sound::Kernels.listing                              # one line per kernel: kind, group, mirror, exact or tolerance
MB::Sound::Kernels.checked / .declined / .nested        # counts from check mode (reset_checked)
```

`MB_SOUND_KERNELS` is read at load: a bare word sets the default mode, `name=mode` overrides an entry or group (`MB_SOUND_KERNELS=c,fast_plan=ruby`; names not registered yet apply when they register; `Kernels.unknown_overrides` lists leftovers).  Groups are the extension names (`fast_filter`, `fast_plan`, `fast_loop`, `fast_ui`, `fast_generative`, ...): `fast_plan=ruby` runs the plan layer's mirror, `reverb_network=ruby` the reverb's, `fast_generative=ruby` the dice's, `fast_ui=ruby` the plots' and screens', `notes_fast=ruby` the Notes reference path.  `spec_helper` calls `Kernels.reset!` before every example (back to the environment's modes), so `Kernels.set` inside an example lasts until it ends.

The registry is the only switch: plans, reverbs, envelopes, dice, plots, notes, tones, meters, smoothers, unison detune, and UI screens all dispatch through it, with no per-object `native:`/`kernel:`/`ruby:` keywords, since several separate switches meant no way to run everything in Ruby.

### Registering

Each kernel registers once, beside its mirror (so the guard can load everything and see them all):

```ruby
# a module function: Kernels.svf(...) is FastFilter.svf or SVF.process_ruby (same arguments and result)
Kernels.register :svf, c: FastFilter.method(:svf), ruby: SVF.method(:process_ruby)

# methods of a class (or a module's singleton class): the dispatcher is an alias of the C or Ruby method
Kernels.register :tone, on: Tone, as: :run_kernel, c: :kernel_c, ruby: :kernel_ruby,
  state: %i[kernel_state restore_kernel_state], check_if: :kernel_checkable?, tolerance: :kernel_tolerance,
  covers: %w[FastSynth.oscillate_bl ...]

# a class: Kernels.reverb_network is FastReverb::Network or the mirror class (check mode: a class running both)
Kernels.register :reverb_network, c: MB::Sound::FastReverb::Network, ruby: Reverb::Network::RubyKernel

# a Ruby fast path with a reference path (no C): Kernels.notes_fast? is false only in :ruby
Kernels.register :notes_fast, path: true
```

Options: `tolerance:` (0, a Float, or for methods a receiver method name; the plan kernels use `:kernel_tolerance`, below; complex Tone shapes 1e-15 across platforms, the old cookbook coefficients 1e-9, its moving-cutoff biquad 1e-6, fast_sound's logarithms 1e-5; function entries may give a Proc of the call's arguments: `:osc` is 1e-15 for complex wave types, 0 for real ones), `state:` (instance variables, `%i[@x1 @y1]`, or `[save, restore]` method names: the receiver's state check mode saves, restores between the halves, and compares), `check_if:`, `check: 'reason'` (check mode runs C only: grids that blit into grids, FastSound.shape's rounding at edges), `declines: true` (the C function returns nil for arguments it can't take and the caller falls back to its own Numo code: FastArithmetic, the sync pulse kernels; check mode compares only calls C took), `covers:` (C functions a method or class entry stands for), `group:`.

Existing kernels keep exact mirrors (the same operations, float32 reads of signal inputs included); new kernels may compare within a stated tolerance where an exact mirror is costly.

### Dispatch costs nothing in `:c`

Function dispatchers are generated methods (`def svf__c(...) = ::MB::Sound::FastFilter.svf(...)`) that `Kernels.svf` aliases, so `:c` costs one Ruby frame and no allocation (`(...)` forwarding; a leading receiver argument would allocate two objects per call, which is why method kernels alias on the owner instead); mode changes re-alias only the entries whose mode changed.

### Mirrors behave like C

Mirrors match the C kernels' in-place rules (`Kernels.inplace_result`: an inplace contiguous SFloat is written where it is, as `mb_ensure_inplace_sfloat` does; `Kernels.inplace_buffer` for outputs), declines (`Kernels::Arithmetic`'s type and shape checks), and return values (nil where C returns nil).  A buffer from `Numo::SFloat.new` has no memory until written: the C kernels' write pointer allocates it, while Numo's range stores raise "cannot read/write unallocated NArray", so the mirrors of the write-only kernels (`fill_range`, `copy`, `copy_range`, `cast_copy`, `complex_part`, `circular_read`, `ease_plain`, `knob_ramp`, `wet_dry`, `pan`, `matrix_mix`) call `Arithmetic.write_ready` (Numo's `#allocate`, a no-op on a buffer with memory) after their checks.  Kernel state that C consumes is part of the check state (the tone kernel's pending clean reset target, `@sync_reset`).

### Bad numbers

A NaN or an infinity in a node's input must not stay in the node.  A kernel takes a carried value that isn't finite as 0 where it reads its state at the start of a buffer: `mb_finite`, `mb_finite_entry`, `mb_finite_state` (`mb_ext_helpers.h`), `MB::Sound::Finite` in the mirrors.  Finite values pass bit for bit, and the per-sample loops don't change.  The rest of the buffer after the bad sample may still be bad: a node is itself again from the next buffer's start, so how long it is bad, and the sound right after, depend on the buffer size (a take with a bad number in it, replayed at another size, differs there and nowhere else).

- Smoothers (`mb_smooth.h`, `Notes::Smoother`) hold the last finite value they gave, settled, at the end of the segment, so the next one glides on from there to the input (`mb_smooth_held`); one that never had a good value starts on its input (a cutoff gliding up from 0 would be a second accident).
- A loop writes 0 to its delay line in place of a bad number (`mb_finitef`), which would come around again: `FastLoop`'s rings and histories, `FastDelay.network`, the reverb's lines.  The bound that keeps a gain over 1 from running away (`loop_bound`, `bounded_echo`; `Plan::Loop.bound`) does the same: an infinity taken as the bound came back as an echo at 8.0.
- An envelope whose level, plan, or velocity scale is bad goes on from 0 with a new plan (`mb_envelope.h`): connected notes never start it anew, so a bad sustain level stayed for good.
- A NaN (or -Infinity) in an SVF's or filter bank's cutoff, quality, or gain comes out as NaN (`mb_svf_at_least`), so the track is silent for the block and named; clamped to the lowest settings instead (1 Hz, quality 1e-10), it turned the energy in the filter's states into a peak of 2700.  Biquads and four-poles read a NaN cutoff as 1 Hz (a biquad then peaks up to 5 times its usual level at quality 0.9, a four-pole no louder than before), and a loop's pitch track measures a bad SVF at its lowest settings, since its own state is carried.
- Oscillators wrap a bad phase to 0 (`mb_wrap_phase`); a complex BLIT tone starts again from its steady state, and a synced one from phase 0 with a clean ring (their pitch, phase, and sync ratio get a bad number in `finite_spec.rb`, in check mode).
- The SVF, four-poles, phasers, and frequency shifters also flush such states on their 800-sample grid (filters.md, "Denormal flushing"), within a buffer.
- Nodes whose Ruby arithmetic raises on such a number (`Float#floor`, a table index) read their input through `Finite.clean`: `SpeakerCone`, `SignalEvents::Detector`, the four-pole's tuning tables.
- `Convolver` gives its engine 0 for a bad sample, which would come back for the impulse's length, and puts NaN out where it came in, so the track is still silent for that block and named.
- A mirror that runs a loop one sample at a time (`Plan::Loop`'s) lets go of a bad number a sample later instead of at the next buffer, so `:check` mode can report a mismatch there after one.

The graph sweep gives every node class one NaN and one infinity (testing.md).  What a track, bus, or master chain that makes them plays, and what is said: arrangement.md, "Bad numbers in a track".

### Check mode

Check mode is generic: arguments are deep-copied (`Kernels.deep_copy`: NArrays keeping inplace and frozen flags, Arrays, Hashes, Strings; objects with `#kernel_copy`/`#kernel_state`, like DelayLine and Plot::Raster, copy and compare themselves; identity within the arguments is kept), the mirror runs first on the copies, then C on the originals, and results, every array argument, and the state are compared by value (NaN equals NaN; a zero's sign isn't compared, which the feedback loop check accepts; complex scalars compare within a tolerance part by part).  Frozen buffers are shared with the mirror's half instead of copied, since they can't change during a check and copies hide their identity from caches keyed on frozen buffers.  A copy of a fresh (unallocated) buffer zero-fills the caller's first, so a partial write compares defined values.  A kernel called inside another kernel's check runs the half in progress (`Kernels.nested` counts these: compared through the outer kernel).

The harness's own work runs out of the recipe recorder's sight (`Kernels.harness` = `Recipe.quietly` around the mirror's half, copies, state saves and restores, compares; the C half runs as in `:c` mode), so documents saved after a check-mode render match those saved before (`kernels_recipe_quiet_spec.rb`).  Kernel classes hand each half its own object when a call or constructor gets another check wrapper (`Kernels.unwrap`: a rebuilt convolver's engines swap C with C, Ruby with Ruby); a feedback loop's adoption resets the `loop_pitch` mirror's latency memo as it does the C's input cache.

Specs that assert the C path's allocation counts or realtime timing skip that part outside `:c` (`AllocationBudget.c_kernels_only` / `.kernel_modes`: `feed_spec` MasterMeter, `plot/live_spec` scope, `channel_mixer_spec` moving pan, `meta_invariance_spec`, `tone/state_spec` jump steps' steady state, `clip_pregenerate_spec` landings, `painter_timing_spec`, `session_panes_spec`'s demo pump), since check mode changes both by design.  Realtime and timing examples are tagged `check_skip: 'reason'` (spec_helper's `SPEC_CHECK`, set when `MB_SOUND_KERNELS` includes `check`), never given looser budgets.  `rake spec:check` runs the whole suite that way (time budgets reported, not failed) and prints the mismatch count by kernel; it runs about every two weeks, not per batch, since trains run check mode only near each change and composed-kernel drift went unseen that way.

### Composed kernels

A kernel whose Ruby half calls other registered kernels (nested: they run their Ruby halves too) compares within the largest of their tolerances, since its mirror can differ by no less: the plan kernels (`:plan`, `:plan_lanes`) call ops' mirrors, which call the complex Tone shapes (within 1e-15) and the `narray_log*` kernels (within 1e-5).  A plan program with a complex tone inherits the tone's (`Op::Tone#mirror_tolerance` is the tone's `kernel_tolerance`); logs keep a tolerance (Ruby has no float logarithm to mirror `logf` exactly; Numo's double log rounded to float32 differs by an ulp on about 1% of inputs, and libm float logs differ between platforms).  The complex sine's Ruby mirror computes C's `cexp(I * (phi - pi/2))` as cos and sin of `phi - pi/2`, bit for bit on Linux, but the Tone keeps its registered 1e-15 for complex shapes, since libm's `cexp` against `cos`/`sin` (which clang may merge into `sincos`) can differ by an ulp across platforms.

The rule as code: `Plan::Op::Base#mirror_kernels` (the toleranced kernels an op's mirror calls and inherits: `Op::Unary`'s logs, which fail an exact compare), or its second form `#mirror_exact_despite` (`{ kernel => reason }`: the op stays exact, with a spec proving it over a sweep; `Op::FilterBiquad` calls `cookbook` and `cookbook_dynamic`, registered within 1e-9 and 1e-6 but the same double operations; where they differ the op should inherit instead; an exact compare that passes is not loosened; registered tolerances stay, on Linux evidence alone; the exactness specs skip off Linux), `Program#mirror_tolerance` (`Kernels.composed_tolerance`, which refuses per-receiver tolerances), `Region#kernel_tolerance`/`LaneGroup#kernel_tolerance`.  Guard: `Kernels.probe { }` records the kernels called inside a check's Ruby half; `Plan::Program.record_mirror_kernels` attributes them to op kinds over `kernels_check_spec.rb`'s planned sweep, and an example fails for a toleranced kernel an op kind declares neither way.  The sweep has a factory reaching both differences (a complex sine's real part from phase 0, logs of noise), which fails with the plan tolerance forced to 0.  Blind spots: op kinds and functions the sweep never plans, kernels called outside check mode's Ruby half, and downstream amplification of a difference past the part's tolerance (that fails loudly).

### What is registered

By extension:

- fast_filter: `svf`, `four_pole`, `diode_ladder`, `formant`, and the curve helpers exposed for specs (`filter_tan`, `filter_tanh`, `filter_secant`, `resonance_curve`, `self_osc_gain`, `tuning_scale`, `diode_*`).
- fast_sound: `osc`, `fast_shape` (C only in check mode), `biquad`, `biquad_complex`, `biquad_process` (Filter::Biquad#process), `cookbook` and `cookbook_dynamic` (Cookbook#set_coefficients, #dynamic_process), `number_to_freq`, `matrix_mix`, `narray_log`/`log2`/`log10`, `smoothstep_buf`, `smootherstep_buf` (mirrors in `Kernels::Buffers`); Tone's `phasor`/`oscillate` through `tone`.
- fast_synth: `tone` (Tone#run_kernel, every shape kernel), `sync_pulse_edges`, `sync_running_phases`, `jump_queue` and `jump_add` (Tone::State#queue_jump, #add_jump: mb_jump_step.h; mirrors #queue_jump_ruby, #add_jump_ruby).
- FastSound::ComplexSynthesis: `csc_int`, `csc_int_int`, `cot_int` (mirrors mb-math's, within 1e-12).
- fast_arithmetic: all 21 functions (mirrors in `Kernels::Arithmetic`, the Numo operations the C was written to match).
- fast_envelope `envelope`; fast_resonator `ping`, `modes`; fast_texture `dust`, `drift`; fast_lofi `decimate`, `crush`; fast_dynamics `compand`, `limit`, `crossover`; fast_control `smooth`, `smooth_adaptive`, `smooth_curve`, `smooth_damped`, `smooth_reset_run`, `slew`; fast_clip `shape`, `shape_dither`, `shape_curve`, `curve_lookup`; fast_unison `unison_exact`/`interp`/`scale`; fast_delay `delay_read`, `delay_network`; fast_sampler `sampler_play`, `grains`; fast_wavetable `wavetable_*` (Wavetable#oscillate, #sync, #lookup, #play, #shape_at), `harmonic_spectra` (within 1e-16), `half_means`; fast_loudness `true_peak`, `meter_block`, `sum_squares`, `peak_sumsq`; fast_generative `dice_*`; fast_reverb `reverb_network`; fast_convolve `convolve_engine` (FastConvolve::Engine or Convolution::RubyEngine, within 1e-6); fast_plan `plan` (Region#run_program), `plan_lanes` (LaneGroup#run_lanes); fast_loop `loop` (FeedbackLoop#run_program), `loop_pitch`; fast_ui `plot_decimate`, `plot_monotonic`, `plot_polyline`, `plot_area`, `plot_project`, `plot_wave` (a bare Braille wave into a grid, mirror `Plot::Wave.draw_ruby`), `plot_response` (a filter's dB response from z^-1 polynomial coefficients into a reused SFloat, mirror `Plot::Response.db_ruby` within 1e-4 dB), `plot_trace` (a live scope's line projected and regularly decimated into a `Plot::Live::Trace`'s buffers, exactly `project` then `decimate`; mirror `Trace#points_ruby`), `plot_copy` (`Raster#restore_dots`, FastUI.copy; mirror the indexed assignment), `cell_grid` (NativeCells or MB::Term::Cells, also driving mb-term's `Grid.native`); mb-term's fast_term `term_vt` (MB::Term::NativeVT or RubyVT, driving `MB::Term::VT.native`; registered in `ui.rb`); fast_latency `latency_bucket`, `latency_bucket_floor`, `latency_percentile`; the `notes_fast` path.

Without a mirror (`Kernels::UNMIRRORED`, with reasons): FastAudio (device and JACK I/O; its concealer runs on the device thread, compared with `Concealment::Reference` by its spec), FastMIDI, FastResample (libsamplerate), FastLatency's probe, clocks, and machine readings, FastUI::GVLProbe and GVLYield, FastRecipe.frame_binding (the VM debug inspector; the TracePoint alternative, `Recipe.locals_mode :trace`, is a different behavior, not a mirror), the plan/loop enum tables, and FastSound.fast_math=/?.

### Guards

- `spec/lib/mb/sound/kernels_guard_spec.rb` (`spec/support/kernels_guard.rb`): loads lib/, lists every C function and class of every Fast* module (MB::FastSound, MB::Sound::Fast*, MB::Term::FastTerm), and fails for one neither covered by an entry nor in UNMIRRORED (and for stale names in either); walks lib/ with Prism and fails for a C call outside a method named `*_c` (the C path of a registered kernel, or a helper it calls: Program#run_c, Wavetable#oscillate_c, ...); requires every kernel the check sweep doesn't reach to name the spec that compares it (`KernelsGuard::COMPARED_ELSEWHERE`).
- `spec/lib/mb/sound/kernels_check_spec.rb`: every graph sweep factory, planned and unplanned, at 128-sample buffers (7 and 800 in the slow tier) under `Kernels.with(:check)`, plus scenes the sweep doesn't build (a session with buses, plots of every mark kind, the UI meters, dice, wavetable sync and sample playback, unison detune modes, biquad steps, fresh output buffers, a check-mode adoption sweep over every `carry: :adopt` node the graph sweep builds); then that every checkable kernel was compared (`checked`, `declined`, `nested`) or is listed.  The graph sweep itself never builds a fresh output buffer (nodes allocate with `zeros`), hence the scene.
- The graph sweep runs every factory with Notes nodes once more on the Notes reference path at 1-sample buffers (`GraphSweep::NOTES_REFERENCE`), since the reference path rewrites buffers the fast paths hand out frozen (a `Drums::Voice::Tap` handing its source's reused buffer to the voice graph failed there; drums.md).
- `spec/valgrind/memcheck_selection.rb` maps `Kernels.<name>` in changed lib/ lines to the extension behind the kernel (`MemcheckSelection.kernel_modules`, read from the registrations without loading lib/), since call sites don't name the Fast* module.

## Measurements

- Registered entries: 134 (`MB::Sound::Kernels.listing.size` with `mb/sound` and the UI loaded).
- `:c` mode is the pre-registry code path plus one Ruby frame per function-kernel call: every graph sweep factory, planned and unplanned, at 128- and 37-sample buffers (1020 cases) gave bit-identical samples against master-ai 61eb4353; `bin/graph_profile.rb` objects per buffer identical (fm_bass 88.1 at 128 frames, 394.8 at 800; dnb 84.2 / 365.8) and CPU within run-to-run noise in alternating runs (fm_bass at 128 frames 24.4-28.3% of realtime before, 21.3-25.1% after; dnb 5.4-7.1% vs 5.6-5.9%).  Mac container, i9-9880H, under the heavy-run lock with other agents running.
- Over the graph sweep factories at 128-sample buffers, three buffers, planned and unplanned (CPU seconds): `:c` 1.46, `:ruby` 6.4-7.0 (4.6x), `:check` 10.8-11.1 (7.5x).  Fine for specs, sweeps, and debugging, not for playing.
- `kernels_check_spec.rb`: about 25 s on the Mac container (the plain graph sweep: 10 s at its three buffer sizes).  The full-Ruby graph sweep: 61 s against 14 s for `:c`.
- The relation fuzz's `:kernel_check` relation over 80 more seeds (1000-1079): no mismatches.
- A leading receiver argument in a dispatcher allocates two objects per call (measured when choosing aliases on the owner).
- The complex sine mirror: bit for bit over a sweep of 8 frequencies, 23 start phases at and within 1e-9/1e-12 of the quarter-cycle edges, with and without phase modulation, 1- and 333-sample buffers (368736 values per shape for the complex sine, triangle, square, and ramp).  `:osc`: bit for bit for real shapes over 150000 phases, complex within 8.9e-16.
- `Op::FilterBiquad`: 0 differences between the cookbook kernels' halves over all 9 filter types, 72000 samples and 6000 coefficient sets each, on Linux.
- Whole suite in check mode (`MB_SOUND_KERNELS=check rake spec:parallel`, PARALLEL=6): 89 minutes, 15801 examples, 24 failures before the check-mode fixes (`:osc`'s scalar shape mirror wrapped with `%` and scaled by `phi * 2.0 / pi` against C's `mb_wrap` and `M_2_PI`; `loop_pitch` re-evaluating every block where C held, its first point an ulp from the held value, -3.7648395069475753 vs ...744; recipes recording the check's `restore_state` calls on envelope nodes; `Convolution::RubyEngine#swap_state` handed a check wrapper; scripts' timing, live demos' busy warnings, the GC-off soak's RSS cap).  After them (`rake spec:check`, PARALLEL=12, 45 min): 15868 examples, 0 failures, 0 mismatches.

## Open and deferred

- Check mode and the complex shapes' cross-platform ulp are not measured on macOS; a native-build follow-up, which could tighten or confirm the 1e-15.
- `mirror_exact_despite` rests on Linux evidence: where a platform shows the cookbook halves differing, `Op::FilterBiquad` should inherit their tolerance instead.
- The full-Ruby graph sweep's coverage guard misses Notes::EnvelopeInputs in `:ruby` mode (only the fast path builds it); a reference-path factory would close it.
- Check-mode blind spots (op kinds the sweep never plans, kernels called outside a check's Ruby half): a new sweep factory when a plan op or kernel lands outside the sweep.
