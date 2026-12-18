---
name: agent-brief
description: Write the brief for a background agent - choose mb-builder (build, fix, merge to spec) or mb-explorer (design and research - options, not merges) - with only the task, its intent, prior work, and scope.
---

# Briefing a background agent

Two agent types carry the standing context (CLAUDE.md, the path rules, the hooks, and the local setup), so a brief holds only the task.  A brief stands alone (the agent has no conversation) and fits in about 40 lines; when longer than the prompt, save it where the local setup keeps briefs.

## Which type

| Work | Type | Why |
|---|---|---|
| Fixes, answered questions, follow-ups, test infrastructure, replays of his takes and notes, merge trains | `mb-builder` | Follows the conventions and the `taste` skill; builds, tests, commits on its branch |
| New concepts, APIs, names, defaults, where truth lives, a stuck area, studies of other tools or formats | `mb-explorer` | Holds the mission and values; treats conventions as defaults it may argue against; returns options with a recommendation; never merges |
| A design that is answered and now needs building | `mb-builder`, with the explorer's chosen option as "Decided" | Keeps exploring and building separate, so a frame question isn't buried under code |

When unsure, or when an area has had several rounds of interaction fixes, start with `mb-explorer`: a round of options costs less than another round in the wrong frame.

Before choosing a design's basis, a fresh-context reader (only the question and the code, none of the history) can show what the current framing hides; worth it for anything that will take more than a round.

## Template

```markdown
# <topic>: <one-line goal>        type: mb-builder | mb-explorer     effort: low | medium | high

## The ask
His words (the shortest faithful quote) and, in a line or two, what he wants it for.

## Intent and prior work
- The Intent lines of the design notes this touches (copy them).
- Earlier rounds, studies, reports, branches, and commits it builds on or may replace (exact paths and shas), including alternatives left open.

## Decided / open
- Decided: ...
- Open: (builder) build the option cheapest to undo that you'd recommend, keep the others reachable, list each as a question with options.  (explorer) the questions to answer.

## Scope, in order
Stop at a clean, tested commit if time runs out, and say what is left.

## Where
Branch <name> off master-ai <sha>.  Other agents' branches and files to avoid: ...
Outputs: report at <path>; private renders and data where the local setup keeps them.

## Measurements expected (when relevant)
What to measure and against what, worst case included (alternate old and new builds on one machine).
```

## Merging what a brief produced

- **Builder** branches merge on a passing train, unless one sets a contract other work will build on before he has used it: then it waits like a design.
- **Explorer** output is options, prototypes, and a study branch (`research-<topic>`, `.claude/rules/importers-research.md`).  Nothing from it merges until he picks; the chosen option becomes a builder brief.  Work that moves where truth lives lands whole, after his own use confirms it.

## Effort

High for diagnosis, concurrency, and design; low for mechanical work.  Several agents at once only when the machine has room (check-mode suites and Valgrind are memory-heavy).
