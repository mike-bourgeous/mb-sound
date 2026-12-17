---
name: agent-brief
description: Write the brief for a background agent of the mb-builder type (a feature or fix branch, a design or research round, a follow-up). The agent already carries the standing rules, so the brief holds only the task, its intent, prior work, and scope.
---

# Briefing a background agent

Launch builders as the `mb-builder` agent type: it already has CLAUDE.md, the path rules, the hooks, and the standing rules for worktrees, tests, commits, privacy, and its one hand-back.  Don't repeat those.  A brief stands alone (the agent has no conversation), fits in about 40 lines, and lives in the project's workbench folder when it is longer than the prompt.

## Template

```markdown
# <topic>: <one-line goal>        class: execution | design | research     effort: low | medium | high

## The ask
His words (the shortest faithful quote) and, in a line or two, what he wants it for.

## Intent and prior work
- The Intent lines of the design notes this touches (copy them).
- Matching rows of the workbench research and project index, including deferred alternatives.
- Earlier rounds, reports, branches, and commits it builds on or may replace (exact paths and shas).

## Decided / open
- Decided: ...
- Open: build the option cheapest to undo that you'd recommend, keep the others reachable, and list each as a question with options.

## Widen first (design and research briefs)
Before building, write three or more framings of the problem: one that changes where the truth lives (which object owns the data, state, or identity), one from another field or tool, and one that removes the need.  Ask what must stay true for him while playing.  Prototype or argue the two strongest; say why the others lost.

## Scope, in order
Stop at a clean, tested commit if time runs out, and say what is left.

## Where
Branch <name> off master-ai <sha>.  Other agents' branches and files to avoid: ...
Outputs: report at <path>; private renders and data under the workbench data folder for <topic>.

## Measurements expected (when relevant)
What to measure and against what, worst case included (alternate old and new builds on one machine).
```

## Choosing the class

- **Execution** (fixes, answered questions, follow-ups, test infrastructure): scope and tests; it merges on a passing train, unless it sets a contract other work will build on before he has used it: then it waits like a design branch.
- **Design** (new concepts, APIs, names, defaults, where truth lives): include "Widen first".  Its deltas wait for him; truth-moving work stays off trunk until his own use confirms it.
- **Research**: a `research-<topic>` branch with its README (`.claude/rules/importers-research.md`), never merged as is; it ends with options and a recommendation, and a card for the research index.

## Effort

High for diagnosis, concurrency, and design; low for mechanical work.  Several agents at once only when the machine has room (check-mode suites and Valgrind are memory-heavy); heavy runs share the machine's run lock.
