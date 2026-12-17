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
- A research spike is one branch `research-<topic>` off master-ai, with `research/<topic>/README.md`, the prototypes and scripts, and small results (under about 1 MB each; say how to regenerate the rest).  The README opens with the question in his words, its status (open, built, rejected, deferred, kept on branch), the result in a sentence, where it lives now, and alternatives left open with what would bring them back: that is what an index of studies reads.  A spike may carry library code; the migration that adopts it is its own branch.  Preserve it before removing its worktree.
- `experiments/` holds work unlikely to be integrated; `research-*` branches hold work not published.
