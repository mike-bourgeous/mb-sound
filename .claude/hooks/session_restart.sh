#!/usr/bin/env bash
# SessionStart hook (startup, clear, resume, compact).  Every start: which
# machine this is, whether the shared checkout is mounted as expected, its
# branch and git lock, and the status board's head, so no session has to ask.
# After a resume or a compaction it also repeats "How to think here", "How we
# build", and the collaboration spirit: a summary keeps the task but tends to
# lose the project's habits.  Output stays short; it goes into the context.
set -uo pipefail
dir="${CLAUDE_PROJECT_DIR:-$(cd "$(dirname "$0")/../.." && pwd)}"
source=$(jq -r '.source // empty' 2>/dev/null || true)

common=$(git -C "$dir" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)
main=${common%/.git}
if [ -z "$common" ] || [ "$main" = "$common" ]; then main=/app; fi
shared="$main/.claude-shared"
board="$main/workbench/STATUS.md"

# Machine: the CPU model, named by the gitignored .claude-shared/machines.tsv
# (lines: CPU model substring <TAB> name <TAB> expected filesystem of the
# shared checkout, or -)
cpu=$(grep -m1 'model name' /proc/cpuinfo 2>/dev/null | sed 's/^[^:]*: //')
fs=$(awk -v m="$main" '$5 == m { for (i = 6; i <= NF; i++) if ($i == "-") { print $(i + 1); exit } }' /proc/self/mountinfo 2>/dev/null)
name=''; want=''
if [ -f "$shared/machines.tsv" ]; then
  while IFS=$'\t' read -r pat n w; do
    [ -n "$pat" ] && [[ $pat != \#* ]] && [[ $cpu == *"$pat"* ]] && { name=$n; want=$w; break; }
  done < "$shared/machines.tsv"
fi
echo "Machine: ${name:-unknown} (${cpu:-no CPU model}); shared checkout $main on ${fs:-local disk}."
if [ -n "$want" ] && [ "$want" != - ] && [ "$want" != "$fs" ]; then
  echo "WARNING: $main should be $want here but is ${fs:-not a mount}: it may be a stale local copy. Stop and tell the maintainer before writing anything."
fi

# Checkout state
branch=$(git -C "$main" branch --show-current 2>/dev/null)
trunk=$(git -C "$main" rev-parse --short master-ai 2>/dev/null)
here=$(git -C "$dir" branch --show-current 2>/dev/null)
line="Main checkout on ${branch:-a detached HEAD}; master-ai = ${trunk:-?}"
[ "$dir" != "$main" ] && line+="; this session works in $dir (${here:-detached})"
[ -e "$main/.git/index.lock" ] && line+="; .git/index.lock present (a git write is in progress)"
echo "$line."

# The status board's head: trunk, running, held (each line cut short)
if [ -f "$board" ]; then
  echo "Status board ($board, edit lines in place):"
  awk '/^## / { keep = ($0 ~ /^## (Trunk|Running|Held)/) } keep && NF' "$board" | cut -c1-220 | head -20
  echo "Questions and listening for him: $main/workbench/REVIEW.md."
fi
# Open and deferred alternatives across projects, research, and notes (generated)
if [ -f "$main/workbench/OPEN.md" ]; then
  echo "Open and deferred (workbench/OPEN.md):"
  grep -v '^<!--' "$main/workbench/OPEN.md" | grep . | cut -c1-200 | head -25
fi

# After a resume or compaction: the habits a summary loses
case "$source" in resume|compact)
  echo
  echo "Session restarted: the project's habits, again."
  for h in 'How to think here' 'How we build'; do
    awk -v h="## $h" '$0 == h { p = 1; print; next } /^## / { p = 0 } p' "$dir/CLAUDE.md"
  done
  awk '/^## Fun is the point/ { p = 1; print; next } /^## / { p = 0 } p' "$dir/.claude/collaboration.md"
  echo "Next: re-read the task's intent and his latest words on it.  If the work has narrowed or stalled, step back and ask him before writing more code."
  ;;
esac
exit 0
