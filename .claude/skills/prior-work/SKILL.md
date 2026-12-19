---
name: prior-work
description: Before starting design, research, or a new feature on a topic, find what was already studied, decided, deferred, or wished for on it - the local setup's index and open list, the design notes, research branches, and idea notes - and report it with paths.  Use when a brief or request opens a topic, when he says "didn't we try this", "what did we decide about", "was this deferred", or before proposing options on an area you haven't read.
---

# Finding prior work

Deferred alternatives and finished studies get lost when nothing brings them back: an idea parked in one note can cost weeks when the same question returns from another side.  Ten minutes here, before the first proposal, puts what is already known in front of you.

1. **The topic's words.**  Write down three to six search words: the subsystem, the DSL words, the concept's other names (a "knob" is also a param, a control, a slot), and the hardware or tool that inspired it.
2. **The local setup's index**, if it has one (its local instructions name the files and the tool that regenerates them): read the open and deferred list in full, and grep the index of studies and projects for your words.  If its check line says the index is stale, regenerate it first.
3. **Design notes** (`design/notes/README.md` indexes them): read the topic's note (intent, current design, Quick reference) and its `## Open and deferred` section, then `rg -n -i '<word>' design/notes/` for the other notes that touch it.  Why something is the way it is: `git log -S'<phrase>' -- design/notes/`.
4. **Research branches:** each `research-*` branch has `research/<study>/README.md`.  Search them all at once, one hit per study folder, newest round first:

   ```bash
   git grep -i -l -E '<word1>|<word2>' $(git for-each-ref --sort=-committerdate --format='%(refname:short)' 'refs/heads/research-*') -- 'research/*/README.md' | awk -F: '!seen[$2]++'
   ```

   Then read the hits with `git show <branch>:<path>`.  Rounds of one study share a folder, and the newest round usually summarizes the earlier ones; a branch also carries the trunk's research folders, so a hit is the study's own only when the folder matches the branch's name.
5. **Merged history:** `git log master-ai --oneline -i --grep='<word>' | head -20`.
6. **The setup's own folders** (idea notes, project folders, research leftovers, design queues), wherever its local instructions put them: `rg -n -i -E '<word1>|<word2>' <folders>`.  Idea notes are wishes in his words: quote them, don't paraphrase.

## Report

At most a dozen lines, each with a path (`branch:path`, `design/notes/x.md "Section"`, a commit, or a file):

- **Studied:** what was asked and found, with its headline number.
- **Decided:** what he chose, and where the decision is recorded.
- **Deferred:** what was parked, why, and what was meant to bring it back; say whether that condition now holds.
- **Wished for:** his open ideas on the topic, in his words.
- **Nothing found** is a result too: say which words and places you searched.

Then go on with the work, building on what was found.  When the work settles a study or a deferred item, record the outcome where the item lives (the note's section, the study's card or README) so the next search finds the answer, not the question.
