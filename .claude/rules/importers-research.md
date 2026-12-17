---
paths:
  - "research/**"
  - "experiments/**"
  - "lib/mb/sound/tracker.rb"
  - "lib/mb/sound/tracker/**"
  - "lib/mb/sound/meta.rb"
  - "lib/mb/sound/meta/**"
  - "lib/mb/sound/media_index.rb"
  - "lib/mb/sound/midi/import*"
  - "lib/mb/sound/sq80/**"
---
# Importers, studies, research spikes

Design: importers.md, metadata.md, analysis.md.

- Importers and studies translate foreign data into library objects (tracks, clips, scenes, Samples, instruments, patches) and render through the library.  A missing piece is a library change on its own branch; array code is at most a test oracle, named as one.
- Importers find a foreign project's files through `MB::Sound::MediaIndex.for(root)#resolve`, never a lookup of their own.
- Before reverse-engineering a format, search what is known (READMEs, FORMAT notes, handoff files, code); decoded facts go into code, a spec, and the format note the same day.
- Third-party material is reference only: credit it, never copy its code, structure, or audio into the repo.  Hardware ROMs and banks may be studied locally, never committed or derived into commits.
- A research spike is one branch `research-<topic>` off master-ai, with `research/<topic>/README.md` (the question in his words, method, result, what was decided, where it lives now), the prototypes and scripts, small results (under about 1 MB each; say how to regenerate the rest).  It may carry library code; the migration that adopts it is its own branch.  Preserve it before removing its worktree, and add or update the study's card so the research index finds it.
- `experiments/` holds work unlikely to be integrated; `research-*` branches hold work not published.
