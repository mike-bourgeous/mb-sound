---
paths:
  - "spec/**"
---
# Specs

Reference (tiers, commands, timings, fuzzers, guards): `design/notes/testing.md`.  The guards in `spec/support/` fail with the fix in their message.

- Run specs in your own worktree; save suite output to a file and grep it.
- Sessions: `Session.new(realtime: false)` with `#process_buffer`, or `NullOutput.new(..., sleep: :virtual)`.  Never `sleep: false` (a render thread spins without bound); wall-clock pacing only where timing is what's tested.  Close realtime Sessions and screens in `after`; specs on the shared transport call `MB::Sound.rewind`.
- Temp files through `tmp_path`, never fixed names under `tmp/`.  Limits like `Session::MAX_TAIL_SECONDS`: `stub_const` where they're defined instead of rendering the tail.
- Data: synthetic MIDI (`spec/support/midi_writer.rb`), SoundFonts (`spec/support/sf2_writer.rb`), and SysEx, never the maintainer's files or real hardware banks.  Specs stubbing `GraphIO.presets_dir` call `Library.reload!`.  Short audio input: `spec/test_data/arp_a7.flac`; test MIDI files start within 0.2 s.
- Derive expected notes and offsets from constants (C4 = 60), not by hand.  `#sample` returns reused, maybe frozen buffers: `.dup` each one you collect.
- Sweeps over many buffer sizes use `slow_tier`; never move a check of what he hears at the played settings into the slow tier.  A `fork_script` spec also runs its script once as a real process.
- A fix gets its own regression spec, and adds its case to a sweep or fuzz where one fits (graph sweep factory, `plan_compare`, smoke row, recipe round trip, relation or session fuzz).  A new guard spec is a proposal he approves, not part of the fix.
- The dummy JACK server is one per machine, behind a lock that makes JACK specs skip after 300 s: a loop that uses it releases it between iterations, and a run's pending count is read, since a lock skip isn't a pass.
- Failures: investigate at once, never rerun to see a pass.  "Load" needs a number, and a flake a failure rate over seeds.  Before calling a failure order-dependent, run the file alone with the same `SLOW` setting.
- A slow spec is often a slow library path: profile it before adding a reason to `spec/time_budgets.yml`.  Wait on conditions, never fixed sleeps.  `kill -QUIT <pid>` prints every thread's backtrace.
