#!/usr/bin/env bash
# PreToolUse guard for mb-sound: the project's own mechanical rules, checked
# when a tool is about to run.  Prints a deny (or ask) decision whose reason
# says what to do instead, or nothing to let the call through.  Checks that
# belong to one machine's setup live in that setup's own hook
# (.claude/settings.local.json).  Needs jq; without it, the guard steps aside.
set -uo pipefail
command -v jq >/dev/null 2>&1 || exit 0

input=$(cat)
tool=$(jq -r '.tool_name // empty' <<<"$input")
cwd=$(jq -r '.cwd // empty' <<<"$input")
[ -n "$cwd" ] || cwd=$PWD

decide() { # decide deny|ask "reason"
  jq -n --arg d "$1" --arg r "$2" \
    '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: $d, permissionDecisionReason: $r}}'
  exit 0
}
deny() { decide deny "$1"; }
ask() { decide ask "$1"; }

# --- Generated files --------------------------------------------------------
case "$tool" in Write|Edit|MultiEdit|NotebookEdit)
  path=$(jq -r '.tool_input.file_path // .tool_input.notebook_path // empty' <<<"$input")
  case "$path" in
    */design/catalog.md|*/design/notes/README.md)
      deny "$path is generated: edit the doc comments, help topics, or a note's summary block, then run rake docs:index." ;;
  esac
  exit 0 ;;
esac

[ "$tool" = Bash ] || exit 0
cmd=$(jq -r '.tool_input.command // empty' <<<"$input")
[ -n "$cmd" ] || exit 0
# Checks read the command with quoted text blanked, so `echo "rake clobber"`
# or a grep pattern doesn't look like the command it names
bare=$(sed -E "s/'[^']*'/''/g; s/\"[^\"]*\"/\"\"/g" <<<"$cmd")
has() { grep -qP -- "$1" <<<"$bare"; }
G='\bgit\s+(?:-[Cc]\s+\S+\s+|--[\w-]+(?:=\S+)?\s+)*'

# --- Builds and sound approvals ---------------------------------------------
has '\brake\b[^;&|\n]*\bclobber\b' \
  && deny "rake clobber deletes all of tmp/, where the console saves takes, notes, and fits. To drop one extension's build, remove tmp/<platform>/<extension>."
has '\bgolden:approve\b' \
  && ask "Golden approvals follow a listener's verdict on the Bench set: approve only what he chose."

# --- What enters a commit ---------------------------------------------------
committing=no
has "${G}commit\b" && committing=yes
if has "${G}merge\b(?![-:])" && ! has "${G}merge\b[^;&|\n]*(--abort|--quit|--no-commit|--ff-only|--continue)"; then
  committing=merge
fi
if [ $committing != no ]; then
  wd=$cwd
  cdir=$(grep -oP '(?:(?:^|[;&|(])\s*cd\s+|\bgit\s+-C\s+)\K[^\s;&|)]+' <<<"$cmd" | tail -1)
  [ -n "$cdir" ] && [ -d "$cdir" ] && wd=$cdir
  if [ $committing = yes ]; then
    files=$(git -C "$wd" diff --cached --name-only 2>/dev/null)
    if [ -e "$(git -C "$wd" rev-parse --git-path MERGE_HEAD 2>/dev/null)" ]; then
      check=$(git -C "$wd" diff --cached --check 2>&1 | head -5)
      [ -n "$check" ] && deny "Conflict markers or whitespace errors are staged; resolve them first: $check"
    fi
  else
    branch=$(grep -oP "${G}merge\b[^;&|\n]*" <<<"$cmd" | grep -oP '\bmerge\b.*' | tr ' ' '\n' | grep -v '^-' | grep -vx 'merge' | tail -1)
    files=''
    if [ -n "$branch" ] && git -C "$wd" rev-parse -q --verify "$branch^{commit}" >/dev/null 2>&1; then
      files=$(git -C "$wd" diff --name-only "HEAD...$branch" 2>/dev/null)
    fi
  fi
  grep -qiE '\.syx$' <<<"$files" \
    && deny "SysEx banks (.syx) and anything derived from them never enter a commit: unstage them."
fi

exit 0
