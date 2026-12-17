#!/usr/bin/env bash
# SessionStart hook (resume, compact).  A summary keeps the task but tends to
# lose the project's habits, so after a resume or a compaction this repeats
# "How to think here", "How we build", and the collaboration spirit from the
# files themselves.  A local setup prints its own startup facts with its own
# hook (.claude/settings.local.json).  Output goes into the context: keep it
# to these sections.
set -uo pipefail
dir="${CLAUDE_PROJECT_DIR:-$(cd "$(dirname "$0")/../.." && pwd)}"
source=$(jq -r '.source // empty' 2>/dev/null || true)

case "$source" in resume|compact)
  echo "Session restarted: the project's habits, again."
  for h in 'How to think here' 'How we build'; do
    awk -v h="## $h" '$0 == h { p = 1; print; next } /^## / { p = 0 } p' "$dir/CLAUDE.md"
  done
  awk '/^## Fun is the point/ { p = 1; print; next } /^## / { p = 0 } p' "$dir/.claude/collaboration.md"
  echo "Next: re-read the task's intent and his latest words on it.  If the work has narrowed or stalled, step back and ask him before writing more code."
  ;;
esac
exit 0
