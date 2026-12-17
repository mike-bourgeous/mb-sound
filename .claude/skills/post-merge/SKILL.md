---
name: post-merge
description: Merging branches into master-ai (the merge train) and what finishes a merge, unprompted - gate and batch tests, publishing master-ai safely, a one-line report, a "did you know" note, cleanup.
---

# Merging into master-ai

A merge isn't finished until these steps are done, without being asked.  Reference for the test tiers: `design/notes/testing.md`.

## 1. Merge

- Check which branch the main checkout is on; never switch it.  Merge in a detached worktree at master-ai's tip (`git -C /app worktree add --detach --lock /claude/worktrees/train-<n> master-ai`), with the message in a file (`git merge --no-ff -F <file> <branch>`).  Resolve conflicts, then `git diff --cached --check` before committing.
- After each merge, in that worktree: `PARALLEL=8 flock /claude/heavy-run.lock bundle exec rake -f Rakefile merge:gate`.  A failure is investigated right away, never rerun first.
- Merge what passes unless breakage is likely.  What waits for him (sound, saved formats, names, where truth lives) is in `.claude/collaboration.md`.

## 2. Batch end (one batch can be one merge)

- `.claude/skills/post-merge/postmerge_tests.sh <worktree>` in the background, under the heavy-run lock (or the test runner when it is free; the `coordinate` skill has its protocol): clean compile, `rake merge:batch`, `memcheck:status`.  Add `memcheck:changed` when a merge touched ext/, and `plan:changed`.  `FULLMC=1` (full memcheck) only when he asks.  Skip a tree identical to one already tested.
- A batch failure: `.claude/skills/post-merge/find_merge.sh <commit before the batch> 'spec/x_spec.rb:42'` names the first merge that fails it.  Fix it in that branch's area, or queue it for the next fix batch, and add the case to a sweep or a gate rule.
- About every two weeks, at a pause: `rake spec:check`; record the date on the status board.

## 3. Publish master-ai

- `git -C /app worktree list`.  If master-ai is checked out somewhere, that checkout must be clean: `git -C <path> merge --ff-only <sha>` there (stop and report if it isn't clean).  Only when it is checked out nowhere: `git update-ref refs/heads/master-ai <new> <old>`.
- Never leave master-ai attached to a worktree of yours.  Remove the train's worktree when done (status first, as its own step).
- A merge touching ext/ adds "native compile needed" to the status board.

## 4. Report

- One line to him per landing: train number, sha, pass or fail, anything stopped or surprising, the log folder.  The status board's Landed list gets the same line; open questions stay in REVIEW.md, never re-listed in chat.
- If the batch was mostly fixes to how the same pieces interact, say so in the report line, ask him the frame question in the conversation, and queue no more work on that area until he answers (the stuck signal in CLAUDE.md).
- Every few features, add a short backlog checkpoint to REVIEW.md: clusters, dependencies, what could come next.

## 5. "Did you know" note

Two paragraphs on something from audio, Ruby, or a nearby field that the project doesn't use yet, tangential to what merged and ideally useful for what's next: something to play with, not a lecture.  One note per batch.

- Grep the codebase and `.claude/skills/post-merge/topics.md` (topics already used, one line each) so it is new: `grep -i '<word>' .claude/skills/post-merge/topics.md`.
- Publish to the Did You Know page (https://claude.ai/artifact/1a5voMUcBSrtTmCUG4JyUM): read the live `notes.json` first (`Artifact` read with `path: "notes.json"`; both machines publish), append an entry with every field its README requires (`id`, `title`, `date`, `after`, `body`, `tags`, optional `links`), and republish from the real `/app/workbench/pages/did_you_know/` paths, never a symlink.
- Append one line to `topics.md` (topic, a few words of what it is, after what); it travels with the next repo commit.  The report carries the title and link, not the text.
- Before planning a project, read the page's `marks` (notes he marked "Try this" or "Note for later", with comments).

## 6. Clean up

Preserve research before removing a worktree (`.claude/rules/importers-research.md`), then remove merged worktrees you made.  Refresh the workbench research index if a study branch changed.
