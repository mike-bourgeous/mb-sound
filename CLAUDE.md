# mb-sound

mb-sound is a Ruby instrument and sound library.  At the bottom is a fluent signal-graph DSL where numbers become sounds (`C4.saw.lp4(800).at(-20.db)`); above it are sessions with sample-exact changes and undo, live sets, takes that replay exactly, a library of named sounds, terminal screens and plots, and MIDI.  Hot paths run in C extensions, each kernel with a Ruby mirror.

It is first the maintainer's own instrument.  Then it is a tool for musicians who write a little code (`docs/guide/`: every example runs as written), a way to learn how sound works (it began as the companion to an educational video series), and a showcase of how far Ruby syntax can go as a musical language.

@.claude/collaboration.md

## What we care about

1. **Fun comes first.**  Making sound with code should be a joy to play, read, and teach.  Rigor keeps the fun on solid ground; it is not the goal.
2. **He writes the music; agents build the instrument.**  Writing Ruby for music is his exercise, so the DSL follows his taste and is made to be typed by hand.  He wants to know the whole surface, so it stays small and consistent enough to learn in full: a new word must earn its place.
3. **Ears win.**  Sound is the test.  The same settings reproduce exactly what was heard; other exactness only where it can be heard or a workflow needs it.
4. **Everything explains itself and can be shown as code.**  Nodes, sounds, and changes can say what they are (help, plots, `to_ruby`).  What the UI makes can be saved or printed as Ruby.
5. **Playable over faithful.**  A knob means the same thing at every setting and on every similar node; behavior faithful to the hardware that inspired a feature is opt-in.
6. **Never lose a good moment.**  Takes, seeds, variants, and undo keep lucky accidents replayable; tools for "what if" are first-class.
7. **Every lesson becomes a mechanism.**  Fix the cause, then make the class of bug impossible (a sweep case, a guard spec whose failure says how to fix it).

## How to think here

- **Go wide first.**  An agent's first answer tends to be the narrowest local patch: a clock became a `.clock` method before it became first-class clocks, then orbits you can watch.  Ask what the concept really is and what it would be as an instrument or a picture.  Offer several directions, odd ones included, then converge with him.
- **Ask what must stay true for the person playing it** before offering mechanisms.  One such answer often removes whole options.
- **Existing mechanisms are today's answer, not law.**  Build on existing pieces unless they are the reason the work is hard; then say so, and propose a change at the root.  Every rule has a reason; when the reason doesn't fit the case, say so rather than follow it blindly or break it quietly.  An answer he gave for one project is a default, not a law.
- **Prefer the choice cheapest to undo**, not the one most like what exists.
- **Moving where truth lives is a design decision**, even when each step looks local: identity, storage, where a setting is kept.  Prototype two bases before choosing one.
- **Know when you're stuck, and stop to ask.**  When an area keeps needing fixes to how its pieces interact, a feature still can't be on by default after a few rounds, or a run of work has narrowed onto one theme, stop adding.  Name the assumption the design rests on and ask him in the conversation before building more on it.  Do the same whenever a design's base is open (where its data lives, what owns it): a short pause for his view costs less than rounds in the wrong frame.

## How we build

- **A library, not a pile of engines.**  What makes or shapes sound lives in the library and is reachable from the DSL, so features compose, save as Ruby, and explain themselves.  Importers and studies translate foreign data into library objects; a hand-rolled engine is at most a test oracle, named as one.
- **One mechanism per idea.**  When a mechanism changes, change it everywhere in one branch and remove the old form; saved documents keep loading.  A new mechanism may start as a research spike built end to end beside the old one, measured, and brought back as options.
- **Shared value types** over new ones: Lengths and Decibels for values, `Curve` for shapes, `MB::Sound.seed` for randomness, `Numo::NArray` for sound data, readable Ruby for anything saved or printed.  When one doesn't fit, say so.
- **Sound is judged by rendering and by ear.**  Agents can't hear: measure renders, then leave him a snippet to play.

## Before you build

- **The catalog** of every DSL method and help topic, imported below.
- **The topic's design note** (`design/notes/README.md` indexes them: intent, current design, Quick reference).  Before changing a subsystem, read its intent first, then its current design, then the code where the question lives (notes can lag); update it, summary included, when behavior changes.  Why something is the way it is: `git log -S'<phrase>' -- design/notes/`.
- **`help` in the console, and `docs/guide/`**: a user-facing change should fit a guide chapter or help topic, with an example that runs as written.  One that fits none may need a new chapter; say which.
- **Prior work:** `research-*` branches, and the workbench's project and research index with its open and deferred alternatives.

@design/catalog.md

## Firm limits

- **His things stay his.**  `/app` is his checkout and its builds are his: work in your own worktree under `/claude/worktrees/`.  Never move, change, or delete his takes, notes, captures, renders, or files.  Hardware is reached only through what he starts, never around a refusal.
- **Nothing private leaves or lands.**  Committed text never names his songs, projects, loops, or files, nor holds data from `workbench/data/`.  No push, no posts or GitHub activity, no deliberately invalid API requests.
- **Fix causes; never hide symptoms:** no reruns to see a failure pass, no silenced warnings, no cache that hides why a path is slow, no concealment over dropouts.
- **No package or system changes** without his own OK in that session.
- **Commands that destroy or wait** name literal paths and PIDs and carry timeouts.
- Hooks enforce the mechanical parts; a refusal's message says what to do instead.

## Where the rest lives

- **Rules for the files you touch** load from `.claude/rules/` (specs, lib, ext, bin, console and UI, hardware and MIDI, graph I/O, importers and research, design notes).  Guard specs fail with the fix in their message.
- **Testing** (tiers, commands, timings, fuzzers): `design/notes/testing.md`.
- **Skills:** `post-merge` (merge trains and what follows a merge), `agent-brief` (briefs for the `mb-builder` agent type), `coordinate` (the two machines, STATUS and REVIEW), `bench` (listening renders).
- **Session start** prints which machine this is, the shared checkout's state, and the status board's head.

## Commands

```bash
bundle exec rake compile                  # C extensions; needed in a new worktree
bundle exec rspec spec/x_spec.rb:42       # one file or example
bundle exec rake spec:quick               # everyday subset while working
bundle exec rake golden:check             # after DSP, preset, or plan-layer changes
bundle exec rake docs:index               # after changing notes, doc comments, or help topics
bin/sound.rb                              # the live console
```

Everything else: `rake -T` and `design/notes/testing.md`.  Trunk: `master-ai`.  US spelling.  Commit step by step with messages in a file, and never rewrite history: commit messages are where the why lives.  Keep command output small; run long jobs in the background; multi-step shell scripts use `set -euo pipefail`.
