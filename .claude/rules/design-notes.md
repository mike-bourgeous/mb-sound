---
paths:
  - "design/**"
  - "docs/**"
---
# Design notes and docs

- A note describes the subsystem as it is: a `<!-- summary -->` block (feeds `design/notes/README.md`), a `## Quick reference`, then **Intent** (what it is for and must never become), **Current design** (today's answer, present tense, with reasons), and **Open and deferred** (alternatives not taken, each with what would bring it back).
- Rewrite a section when behavior changes; don't append "until X it was Y" paragraphs.  History lives in commit messages: write the why there, and find it with `git log -S'<phrase>' -- design/notes/`.  No dates or branch names in design text, except as a measurement's provenance.
- A decision changes everywhere it is stated, in the same commit: the note's summary and design, its Quick reference, a guard's message, a rules file.
- `design/catalog.md` and `design/notes/README.md` are generated: edit doc comments, help topics, or summary blocks, then `rake docs:index`.
- The guide (`docs/guide/`) speaks to a musician who writes a little code; every example runs as written and is checked by a spec.
