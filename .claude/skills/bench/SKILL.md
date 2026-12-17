---
name: bench
description: Listening renders for the maintainer - Bench sets, A/B of default-sound changes, DSP method sign-off evidence, demo references, reading his verdicts. Use whenever work changes or produces sound he should hear.
---

# Listening Bench

Agents can't hear; he decides by ear.  Anything that changes or produces sound he should hear goes on the Bench, published without waiting to be asked.

## A set

- Write sets into the workbench data folder's `bench/sets/<topic>/` (`MB_SOUND_BENCH_DIR`), never the main checkout's `tmp/`, with a `bench_set.py`: a new set id, and per variant a `code` panel that runs as written (console Ruby pasteable into `bin/sound.rb`, with real `seq(...)` calls and note constants, or a complete shell command; evaluate it before publishing), at most 5 variants per item, gains listed.
- Songs include per-track stems (`render(..., stems:)`).  Library presets: `bin/preset_bench.rb <kind> -d <sets dir>` (loudness-matched, `--vs master-ai`).
- A default-sound change is an A/B he chooses from before the default is committed.  Golden failures go to him as the set `golden:check` writes.

## Evidence for a DSP method decision

Per-band difference tables against today, split into level, phase, and unrelated change; a high-quality reference render; CPU cost.  Measure timing on the slower machine; alternate old and new builds instead of comparing with remembered numbers.

## Demos

Musical references inform, never copy: list your choices against the reference.  Sounds he has banned from demos stay out of songs, templates, sets, and persona briefs until he lifts the ban (his memory notes list current bans).  Drum synthesis compares against several acoustic kits per piece, credited as inspiration, never shipped.

## After he listens

When he says "listened" or "notes are in", read the Bench database's notes for the newest sets: act on clear bugs and preferences at once, and turn real decisions into REVIEW.md questions.
