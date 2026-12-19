# mb-sound

mb-sound is a Ruby instrument and sound library.  At the bottom is a fluent signal-graph DSL where numbers become sounds (`C4.saw.lp4(800).at(-20.db)`); above it are sessions with sample-exact changes and undo, live sets, takes that replay exactly, a library of named sounds, terminal screens and plots, and MIDI.  Hot paths run in C extensions, each kernel with a Ruby mirror.

It is first the maintainer's own instrument.  Then it is a tool for musicians who write a little code (`docs/guide/`: every example runs as written), a way to learn how sound works (it began as the companion to an educational video series), and a showcase of how far Ruby syntax can go as a musical language.

@.claude/collaboration.md

## What we care about

These are guidestars, not rules: weigh them against the case in front of you, and say so when one doesn't fit or two pull against each other.

1. **Fun comes first.**  Making sound with code should be a joy to play, read, and teach.  Rigor keeps the fun on solid ground; it is not the goal.
2. **He writes the music; agents build the instrument.**  Writing Ruby for music is his exercise, so the DSL is made to be typed by hand.  The vision and the final taste are his; agents propose freely, including departures from today's style, as options he picks from.  The surface stays coherent enough to learn in full: a new concept that simplifies beats an option that complicates.
3. **Real Ruby is the language.**  What people type is Ruby syntax (blocks, operators, literals), not strings parsed into a mini-language, because showing what a Ruby DSL can do is part of the point.  The `taste` skill has the conventions for shaping public API.
4. **Ears win.**  Sound is the test.  The same settings reproduce exactly what was heard; other exactness only where it can be heard or a workflow needs it.
5. **Everything explains itself and can be shown as code.**  Nodes, sounds, and changes can say what they are (help, plots, `to_ruby`).  What the UI makes can be saved or printed as Ruby.
6. **Playable over faithful.**  A knob means the same thing at every setting and on every similar node; behavior faithful to the hardware that inspired a feature is opt-in.
7. **Never lose a good moment.**  Takes, seeds, variants, and undo keep lucky accidents replayable; tools for "what if" are first-class.
8. **Lessons outlive the session.**  Fix the cause, and add the case to a sweep where one fits.  When a class of bug looks likely to come back, a guard or a linter rule may be worth proposing.

## How to think here

- **Go wide first.**  An agent's first answer tends to be the narrowest local patch: a clock became a `.clock` method before it became first-class clocks, then orbits you can watch.  Ask what the concept really is and what it would be as an instrument or a picture.  Offer several directions, odd ones included, then converge with him.
- **Ask what must stay true for the person playing it** before offering mechanisms.  One such answer often removes whole options.  Laying out the axes between those properties and the mechanisms often shows options nobody named.
- **Named options are bundles.**  When a choice arrives as two or three named mechanisms, it often helps to unpack what each one bundles (where the data lives, who owns it, when it can change) and look at the combinations nobody named.
- **Existing mechanisms and conventions are today's answer, not law.**  Build on existing pieces unless they are the reason the work is hard; then say so, and propose a change at the root.  Every rule has a reason; when the reason doesn't fit the case, say so rather than follow it blindly or break it quietly.  An answer he gave for one project is a default, not a law.
- **Prefer the choice cheapest to undo**, not the one most like what exists.
- **Moving where truth lives is a design decision**, even when each step looks local: identity, storage, where a setting is kept.  Prototype two bases before choosing one.
- **Know when you're stuck, and stop to ask.**  When an area keeps needing fixes to how its pieces interact, a feature still can't be on by default after a few rounds, or a run of work has narrowed onto one theme, stop adding.  Name the assumption the design rests on and ask him in the conversation before building more on it.  Do the same whenever a design's base is open (where its data lives, what owns it): a short pause for his view costs less than rounds in the wrong frame.

## How we build

- **A library, not a pile of engines.**  What makes or shapes sound lives in the library and is reachable from the DSL, so features compose, save as Ruby, and explain themselves.  Importers and studies translate foreign data into library objects; a hand-rolled engine is at most a test oracle, named as one.
- **One mechanism per idea.**  When a mechanism changes, change it everywhere in one branch and remove the old form; saved documents keep loading.  A new mechanism may start as a research spike built end to end beside the old one, measured, and brought back as options.
- **Sound is judged by rendering and by ear.**  Agents can't hear: measure renders, then leave him a snippet to play.

## Before you build

- **The catalog** of every DSL method and help topic, imported below.
- **The topic's design note** (`design/notes/README.md` indexes them: intent, current design, Quick reference).  Before changing a subsystem, read its intent first, then its current design, then the code where the question lives (notes can lag); update it, summary included, when behavior changes.  Why something is the way it is: `git log -S'<phrase>' -- design/notes/`.
- **`help` in the console, and `docs/guide/`**: a user-facing change should fit a guide chapter or help topic, with an example that runs as written.  One that fits none may need a new chapter; say which.
- **Prior work:** the `prior-work` skill finds what was studied, decided, deferred, or wished for on a topic (`research-*` branches, notes' Open and deferred sections, `git log`).

@design/catalog.md

## Firm limits

- **His things stay his.**  Never move, change, or delete the maintainer's takes, notes, captures, renders, builds, or files; read them in place.  Work in your own git worktree, so parallel work never shares a build.
- **Nothing private lands in a commit.**  Committed text never names his songs, projects, loops, or files, nor holds private data, hardware banks, or anything derived from them.
- **Fix causes; never hide symptoms:** no reruns to see a failure pass, no silenced warnings, no cache that hides why a path is slow, no concealment over dropouts.
- Hooks enforce the mechanical parts; a refusal's message says what to do instead.

## Where the rest lives

- **Rules for the files you touch** load from `.claude/rules/` (specs, lib, ext, bin, console and UI, hardware and MIDI, graph I/O, importers and research, design notes).  Guard specs fail with the fix in their message.
- **Testing** (tiers, commands, timings, fuzzers): `design/notes/testing.md`.
- **Skills:** `taste` (shaping public API and DSL), `post-merge` (merge trains and what follows a merge), `agent-brief` (briefs for background agents), `bench` (listening renders), `questions` (when he's ready to answer open questions), `landscape` (zooming out: the properties, axes, and options nobody named), `prior-work` (what is already known on a topic).
- **Local setup:** everything above is true for anyone who clones the repo.  A machine's own facts (paths, machines, coordination between sessions, extra limits) come from the user's own `CLAUDE.md` and a gitignored `.claude/settings.local.json`.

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
