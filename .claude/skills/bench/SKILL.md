---
name: bench
description: Listening renders for the maintainer - Bench sets, A/B of default-sound changes, DSP method sign-off evidence, demo references, reading his verdicts. Use whenever work changes or produces sound he should hear.
---

# Listening Bench

Agents can't hear; he decides by ear.  Anything that changes or produces sound he should hear goes on the Bench, published without waiting to be asked.  Where sets are written and how the page is published belong to the local setup.

## A set

- Write sets into `$MB_SOUND_BENCH_DIR/<topic>/`, never the main checkout's `tmp/`, with a `bench_set.py`: a new set id, and per variant a `code` panel that runs as written (console Ruby pasteable into `bin/sound.rb`, with real `seq(...)` calls and note constants, or a complete shell command; evaluate it before publishing), at most 5 variants per item, gains listed.  New sounds go in a new set, newest first, never added to an older set.
- Songs include per-track stems (`render(..., stems:)`).  Library presets: `bin/preset_bench.rb <kind> -d <sets dir>` (loudness-matched, `--vs master-ai`).
- A default-sound change is an A/B he chooses from before the default is committed.  Golden failures go to him as the set `golden:check` writes.

## Evidence for a DSP method decision

Per-band difference tables against today, split into level, phase, and unrelated change; a high-quality reference render; CPU cost.  Alternate old and new builds on one machine instead of comparing with remembered numbers.

## Demos

Musical references inform, never copy: list your choices against the reference.  Sounds he has banned from demos stay out of songs, templates, sets, and persona briefs until he lifts the ban.  Drum synthesis compares against several acoustic kits per piece, credited as inspiration, never shipped.

## After he listens

When he says "listened" or "notes are in", read his notes on the newest sets: act on clear bugs and preferences at once, and turn real decisions into questions.

Reading one note: `marks` (`{ version label in lower case: "good" | "bad" }`) has every version he marked, any number of each; a version not in it was left alone, and all of them bad means none was good.  `verdict` is one word for the whole item: `good` (all good), `same` (no clear difference), `problem` (something's wrong; read the text), else the first good version (its label in lower case, or its role in an item of two).  Notes without `marks` are older, and `verdict` is all there is.  `blind: true` means he marked it without seeing the names.  `letters` (`{ "X": version label in lower case }`) says which version a letter in his text means.
