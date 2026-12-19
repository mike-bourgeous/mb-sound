---
name: post-merge
description: Merging branches into master-ai (the merge train) and what finishes a merge, unprompted - gate and batch tests, publishing master-ai safely, a one-line report, a "did you know" note, cleanup.
---

# Merging into master-ai

A merge isn't finished until these steps are done, without being asked.  Reference for the test tiers: `design/notes/testing.md`.  A local setup may add where trains run, which lock heavy runs share, and where reports go.

## 1. Merge

- Never switch the main checkout's branch.  Merge in a detached worktree at master-ai's tip (`git worktree add --detach --lock <worktrees dir>/train-<n> master-ai`), with the message in a file (`git merge --no-ff -F <file> <branch>`).  Resolve conflicts, then `git diff --cached --check` before committing.
- After each merge, in that worktree: `bundle exec rake -f Rakefile merge:gate` (under the machine's heavy-run lock, if it has one).  A failure is investigated right away, never rerun first.
- When several projects are in flight, batch their merges so one suite run covers them.  Merge what passes unless breakage is likely.  What waits for him (sound, saved formats, names, where truth lives) is in `.claude/collaboration.md`.

## 2. Batch end (one batch can be one merge)

- `.claude/skills/post-merge/postmerge_tests.sh <worktree>` in the background: clean compile, `rake merge:batch`, `memcheck:status`.  Add `memcheck:changed` when a merge touched ext/, and `plan:changed`.  `FULLMC=1` (full memcheck) only when he asks.  Skip a tree identical to one already tested.
- A batch failure: `.claude/skills/post-merge/find_merge.sh <commit before the batch> 'spec/x_spec.rb:42'` names the first merge that fails it.  Fix it in that branch's area, or queue it for the next fix batch, and add the case to a sweep or a gate rule.
- About every two weeks, at a pause: `rake spec:check`, and record the date where shared facts live.

## 3. Publish master-ai

- `git worktree list`.  If master-ai is checked out somewhere, that checkout must be clean: `git -C <path> merge --ff-only <sha>` there (stop and report if it isn't clean).  Only when it is checked out nowhere: `git update-ref refs/heads/master-ai <new> <old>`.
- Never leave master-ai attached to a worktree of yours.  Remove the train's worktree when done (status first, as its own step).
- A merge touching ext/ says "native compile needed" wherever shared facts live.
- A merge that settles a study or a deferred item: record the outcome where the item lived (the note's `Open and deferred` line, the study's card or README), then regenerate the local setup's index of past work, if it has one (`prior-work` skill).

## 4. Report

- One line to him per landing: train number, sha, pass or fail, anything stopped or surprising, the log folder, and a link to each merged project's report.  Open questions stay where questions live, never re-listed in chat.
- If the batch was mostly fixes to how the same pieces interact, say so in the report line, ask him the frame question in the conversation, and queue no more work on that area until he answers (the stuck signal in CLAUDE.md).

## 5. "Did you know" note

Two paragraphs on something from audio, Ruby, or a nearby field that the project doesn't use yet, tangential to what merged and ideally useful for what's next: something to play with, not a lecture.  It is the one ritual that points sessions outward, so keep it, but one per batch at most, and skip it while his usage quota runs low.  Check the notes already published so the topic is new; where they are published is the local setup's.  The report carries the title and link, not the text.

## 6. Clean up

Preserve research before removing a worktree (`.claude/rules/importers-research.md`), then remove merged worktrees you made.
