---
name: coordinate
description: Working across the two machines that share the mb-sound checkout - the status board and review page, messages between sessions, the test runner, shared-tree hazards. Use when starting work that the other machine may touch, queuing a merge train, messaging the other session, or editing STATUS.md or REVIEW.md.
---

# Two machines, one checkout

One machine hosts the checkout; the other mounts it over sshfs.  Both run containers and Claude sessions at once, and the maintainer also works natively on the host, unseen.  Session start prints which machine this is, whether the mount is right, and the status board's head.  Each machine's own facts (cores, run lock, runner paths) live in its local memory.

## Where things go

| What | Where |
|---|---|
| Facts both sessions need: trunk, train queue, running, held, landed | `workbench/STATUS.md`, edited in place, about 60 lines, Landed kept to about 10 |
| What he should hear, try, or decide | `workbench/REVIEW.md`, grouped by project with stable ids; delete a line once answered and put the answer where it applies (the note, the project card, the brief) |
| A multi-round project | its workbench project folder (card, briefs, reports), owned by one session end to end |
| Ideas for later | his idea notes in memory, not REVIEW.md |

## Messages between sessions

Only when the other session must act or decide: train this tip, a hold on the checkout, a failure in its branch, a question only it can answer.  At most three lines, pointing to STATUS.md or a report.  No acknowledgements, no result relays, no relays of his words unless they change the other's work.  To queue a train: add a row to STATUS.md and send "queue updated".

Own concepts, not machines: one session owns a feature across library, UI, and surface, or owns the contract both sides read, agreed before building.

## Shared-tree hazards

- Re-read a file right before editing it: the other machine may have changed it, and sshfs caches listings for a few seconds.
- Git writes share one `.git`: wait while `index.lock` exists; never `git stash`; never `git worktree prune` (the other machine's worktrees look missing from here; `--lock` protects them).
- Never create paths that differ only in case: the host's filesystem is case-insensitive.  Don't coordinate with `flock` or stamp files across machines.
- The checkout's builds (`lib/**/*.so`, `tmp/x86_64-linux/`, native `*.bundle` and `tmp/x86_64-darwin*/`) are his; containers build in worktrees on local disk.  `rake clobber` deletes all of `tmp/`.
- Stuck wait loops you can't kill: list their PIDs for him.

## Test runner

The faster machine runs committed code from a local clone: `TEST <id> <sha> <tasks> [base:<ref>] [K=V ...]` (tasks: suite, smoke, plan:full, memcheck:changed, memcheck, specs:<paths>), `CANCEL <id>`.  It answers with the id, then `PASS|FAIL`, failures, minutes, and the summary path.  Benchmarks compare old and new on one machine only, and timing judgments use the slower machine as the reference.
