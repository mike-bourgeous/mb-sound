#!/usr/bin/env bash
# The end of a merge batch for mb-sound: clean compile, then `rake
# merge:batch` (the full suite with the :slow tier, smoke, golden:check, and
# a fuzz soak; spec/merge_gate.rb), then the memcheck status; FULLMC=1 also
# runs the full memcheck (only when the maintainer asks).  Each merge of the
# batch already passed `rake merge:gate`.  Output files go in $OUT (default:
# a new temp dir), so results can be grepped instead of rerun.
# Usage: .claude/skills/post-merge/postmerge_tests.sh <worktree dir>
# The worktree must not be the main checkout: a clean compile there would
# replace its owner's builds.
set -uo pipefail
main=$(git -C "${1:-.}" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)
main=${main%/.git}
if [ -z "${1:-}" ] || [ "$(cd "$1" && pwd -P)" = "$(cd "$main" 2>/dev/null && pwd -P)" ]; then
  echo "usage: $0 <worktree dir> (a worktree, not the main checkout $main: its builds belong to its owner)" >&2
  exit 2
fi
cd "$1"
OUT="${OUT:-$(mktemp -d -t postmerge.XXXXXX)}"
export OUT
echo "output in $OUT"
bundle exec rake -f Rakefile clean compile > "$OUT/compile.txt" 2>&1 && echo "compile ok" || { echo "compile FAILED"; exit 1; }
bundle exec rake -f Rakefile merge:batch > "$OUT/batch.txt" 2>&1; echo "merge:batch exit $?"
grep -E "^merge:batch: |^  rspec " "$OUT/batch.txt"
bundle exec rake -f Rakefile memcheck:status 2>&1 | tail -5
if [ "${FULLMC:-0}" = 1 ]; then
  bundle exec rake -f Rakefile memcheck > "$OUT/memcheck.txt" 2>&1; echo "memcheck exit $?"
  grep -E "^[0-9]+ examples" "$OUT/memcheck.txt" | tail -1
  grep -cE "Invalid (read|write)|definitely lost: [1-9]" "$OUT/memcheck.txt"
  bundle exec rake -f Rakefile memcheck:status 2>&1 | tail -2
fi
