#!/usr/bin/env bash
# PreToolUse guard for mb-sound: the project's mechanical rules, checked when
# a tool is about to run instead of remembered from prose.  Reads the hook's
# JSON on stdin and prints a deny (or ask) decision whose reason says what to
# do instead, or nothing to let the call through.  Needs jq (in the
# Dockerfile); without it, the guard steps aside.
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

# The main checkout is the folder holding the shared .git (worktrees share it)
common=$(git -C "$cwd" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)
main=${common%/.git}
if [ -z "$common" ] || [ "$main" = "$common" ]; then main=/app; common=/app/.git; fi
shared="$main/.claude-shared"

# --- File tools -------------------------------------------------------------
case "$tool" in Write|Edit|MultiEdit|NotebookEdit)
  path=$(jq -r '.tool_input.file_path // .tool_input.notebook_path // empty' <<<"$input")
  case "$path" in
    */design/catalog.md|*/design/notes/README.md)
      deny "$path is generated: edit the doc comments, help topics, or a note's summary block, then run rake docs:index." ;;
    "$main"/tmp/*)
      deny "$main/tmp holds his sessions' files and builds: read them in place, and write your output to your scratch folder or the workbench data folder." ;;
    "$main"/lib/*.so|"$main"/lib/*.bundle)
      deny "The main checkout's builds are his: build in your own worktree." ;;
  esac
  exit 0 ;;
esac

[ "$tool" = Bash ] || exit 0
cmd=$(jq -r '.tool_input.command // empty' <<<"$input")
[ -n "$cmd" ] || exit 0
# Checks read the command with quoted text blanked, so `echo "git push"` or a
# grep pattern doesn't look like the command it names
bare=$(sed -E "s/'[^']*'/''/g; s/\"[^\"]*\"/\"\"/g" <<<"$cmd")
has() { grep -qP -- "$1" <<<"$bare"; }
raw_has() { grep -qP -- "$1" <<<"$cmd"; }   # quoted variables still count
# A git subcommand: `${G}commit\b` matches `git commit`, `git -C dir commit`
G='\bgit\s+(?:-[Cc]\s+\S+\s+|--[\w-]+(?:=\S+)?\s+)*'

# Split the command into simple commands, following `cd`, and note which ones
# run in the main checkout (their folder, or a git -C folder, is in it)
main_segs=''; other_segs=''
dir=$cwd
while IFS= read -r seg; do
  if [[ $seg =~ ^[[:space:]\(]*cd[[:space:]]+([^[:space:]\)]+) ]]; then
    t=${BASH_REMATCH[1]}; t=${t//[\"\']/}; t=${t/#\~/$HOME}
    [[ $t = /* ]] || t="$dir/$t"
    dir=$t
    continue
  fi
  d=$dir
  if [[ $seg =~ git[[:space:]]+-C[[:space:]]+([^[:space:]]+) ]]; then
    d=${BASH_REMATCH[1]//[\"\']/}; [[ $d = /* ]] || d="$dir/$d"
  fi
  top=$(git -C "$d" rev-parse --show-toplevel 2>/dev/null)
  if [ "$top" = "$main" ]; then main_segs+="$seg"$'\n'; else other_segs+="$seg"$'\n'; fi
done < <(sed -E 's/(&&|\|\||;|\|)/\n/g' <<<"$cmd")
in_main() { grep -qP -- "$1" <<<"$main_segs"; }
elsewhere() { grep -qP -- "$1" <<<"$other_segs"; }

# --- Builds, specs, consoles ------------------------------------------------
has '\brake\b[^;&|\n]*\bclobber\b' \
  && deny "rake clobber deletes all of tmp/, his data included. To drop one extension's build, remove tmp/<platform>/<extension> in your own worktree."
in_main '\brspec\b|\brake\b[^\n]*\b(compile|clean|spec|memcheck|merge:|golden:|plan:|release:|default)\b|\brake\s*$|\bbin/sound\.rb\b' \
  && deny "The main checkout ($main) holds his native builds and sits on a network mount: build, run specs, and run the console in your own worktree (git -C $main worktree add --lock --reason \"<machine>: <branch>\" /claude/worktrees/<branch> -b <branch> master-ai)."
if elsewhere '\bbin/sound\.rb\b' && ! has 'MB_SOUND_CHECKOUT_TMP='; then
  deny "Put MB_SOUND_CHECKOUT_TMP=<your scratch folder> in this same command (shell variables don't carry between tool calls); otherwise notes, fits, and Bench sets land in the main checkout's tmp/."
fi
in_main "${G}(checkout|switch|restore|clean|stash)\b|${G}reset\s+--hard\b" \
  && deny "Never change the main checkout's branch or files: he chooses its branch and edits there. Work in a worktree; merges happen in a detached worktree (post-merge skill)."

# --- Nothing leaves the machine ---------------------------------------------
has "${G}push\b" && deny "No push: development is local, and he publishes himself."
has '\bgh\s+(issue|pr|release|repo|gist)\s+(create|comment|review|edit|close|merge|delete)\b|\bgh\s+api\b[^;&|\n]*(-X\s*(POST|PUT|PATCH|DELETE)|--method\s*(POST|PUT|PATCH|DELETE))|\bgit\s+remote\s+(add|set-url)\b' \
  && deny "Nothing goes upstream from an agent: gather the material in a file and he posts it himself."

# --- Shared .git ------------------------------------------------------------
has "${G}worktree\s+prune\b" \
  && deny "Never prune: the other machine's worktrees look missing from here. Remove your own with git worktree remove <literal path>."
if has "${G}stash\b" && ! has "${G}stash\s+(list|show)\b"; then
  deny "No git stash: the stash is shared by every session and worktree. Set work aside with a WIP commit on your branch."
fi
if has "${G}(commit|merge|checkout|switch|rebase|reset|cherry-pick|revert|am|update-ref|branch\s+-[dDmM]|worktree\s+(add|remove|move))\b(?![-:])" \
  && [ -e "$common/index.lock" ]; then
  deny "$common/index.lock exists: another git process, maybe on the other machine, is writing. Wait and try again; don't delete the lock."
fi
if has '\bupdate-ref\s+refs/heads/master-ai\b'; then
  has 'update-ref\s+refs/heads/master-ai\s+[0-9a-fA-F]{7,40}\s+[0-9a-fA-F]{7,40}\b' \
    || deny "Move master-ai only with the old tip as a check: git update-ref refs/heads/master-ai <new sha> <old sha>."
  at=$(git -C "$main" worktree list --porcelain 2>/dev/null | awk '/^worktree /{w=$2} /^branch refs\/heads\/master-ai$/{print w}')
  [ -n "$at" ] && deny "master-ai is checked out at $at: if that checkout is clean, git -C $at merge --ff-only <sha> instead (moving the ref under it leaves its files stale)."
fi

# --- Commits and merges -----------------------------------------------------
committing=no
if has "${G}commit\b"; then
  committing=yes
  has "${G}commit\b[^;&|\n]*\s(-[a-zA-Z]*m|--message)\b" \
    && deny "Write the commit message to a file with the Write tool and commit with git commit -F <file>: a shell slip once left a title-only commit."
  has "${G}commit\b[^;&|\n]*\s(-[a-zA-Z]*a\b|--all\b)" \
    && deny "Stage named paths (git add <paths>) and commit those, never -a: others' changes may sit in the tree."
fi
if has "${G}merge\b(?![-:])"; then
  has "${G}merge\b[^;&|\n]*(--abort|--continue|--quit|--ff-only|--no-commit|--squash|\s-F\s|--file)" \
    || deny "Write the merge message to a file and merge with git merge --no-ff -F <file> <branch>."
  has "${G}merge\b[^;&|\n]*(--abort|--quit|--no-commit|--ff-only|--continue)" || committing=merge
fi

# Private names, conflict markers, banned files: before anything commits
if [ $committing != no ]; then
  wd=$cwd
  cdir=$(grep -oP '(?:(?:^|[;&|(])\s*cd\s+|\bgit\s+-C\s+)\K[^\s;&|)]+' <<<"$cmd" | tail -1)
  [ -n "$cdir" ] && [ -d "$cdir" ] && wd=$cdir
  if [ $committing = yes ]; then
    added=$(git -C "$wd" diff --cached -U0 2>/dev/null | grep '^+' | grep -v '^+++')
    files=$(git -C "$wd" diff --cached --name-only 2>/dev/null)
    if [ -e "$(git -C "$wd" rev-parse --git-path MERGE_HEAD 2>/dev/null)" ]; then
      check=$(git -C "$wd" diff --cached --check 2>&1 | head -5)
      [ -n "$check" ] && deny "Conflict markers or whitespace errors are staged; resolve them first: $check"
    fi
  else
    branch=$(grep -oP "${G}merge\b[^;&|\n]*" <<<"$cmd" | grep -oP '\bmerge\b.*' | tr ' ' '\n' | grep -v '^-' | grep -vx 'merge' | tail -1)
    if [ -n "$branch" ] && git -C "$wd" rev-parse -q --verify "$branch^{commit}" >/dev/null 2>&1; then
      added=$(git -C "$wd" diff "HEAD...$branch" -U0 2>/dev/null | grep '^+' | grep -v '^+++'; git -C "$wd" log --format=%B "HEAD..$branch" 2>/dev/null)
      files=$(git -C "$wd" diff --name-only "HEAD...$branch" 2>/dev/null)
    else
      added=''; files=''
    fi
  fi
  msgfile=$(grep -oP '(?:\s-F\s*|\s--file[= ])\K[^\s;&|]+' <<<"$cmd" | head -1)
  [ -n "$msgfile" ] && [ "${msgfile#/}" = "$msgfile" ] && msgfile="$wd/$msgfile"
  [ -n "$msgfile" ] && [ -f "$msgfile" ] && added+=$'\n'$(cat "$msgfile")
  grep -qiE '\.syx$' <<<"$files" && deny "SysEx banks (.syx) and anything derived from them never enter a commit: unstage them."
  if [ -d "$shared" ]; then
    patterns="$shared/private-names.regex"
    [ -s "$patterns" ] || ask "Missing $patterns (one extended regex per line for his song, project, loop, and file names; # for comments). Ask him for it before committing."
    hits=$(grep -oiEf <(grep -vE '^[[:space:]]*(#|$)' "$patterns") <<<"$added" | sort -u | head -5 | tr '\n' ' ')
    [ -n "$hits" ] && deny "Private names in the staged text or message: $hits. Use general words (\"a drum loop\", \"the first study project\") and try again."
  fi
fi

# --- Processes, waits, destructive commands ---------------------------------
has '\b(pkill|killall)\b' && deny "Kill only processes you started, by PID (kill <pid>): other sessions run their own suites, Valgrind, and JACK."
if has '\b(while|until)\b' && has 'pgrep\s+-[a-zA-Z]*f\s+(?!\S*\[)'; then
  deny "pgrep -f in a wait loop matches its own shell: wait on a PID (or run_in_background), or bracket the pattern ('[m]y_script')."
fi
if has '\b(while|until)\b' && has '\bsleep\b' && ! has '\btimeout\s+\d'; then
  deny "Every wait needs a bound: wrap the loop in timeout <seconds> bash -c '...', or wait on a PID."
fi
raw_has '(^|[;&|(])\s*(sudo\s+)?((rm|mv)\b|git\s+(clean|restore|branch\s+-D|worktree\s+remove)\b|git\s+checkout\s+--(?=\s)|git\s+reset\s+--hard\b)[^;&|\n]*(\$|`|\*)' \
  && deny "Destructive commands take literal paths, one target each, no variables or globs: spell the path out."
if has "${G}worktree\s+remove\b" && has "${G}status\b"; then
  deny "Read the worktree's git status as its own step, then remove it in a separate command, never with --force in a chain."
fi
has '\b(sed\s+-[a-zA-Z]*i|perl\s+-[a-zA-Z]*i)[^;&|\n]*(^|[\s/])Rakefile\b' \
  && deny "Use the Edit tool on the Rakefile: sed -i on the case-insensitive mount once left a stale lowercase rakefile that rake loads first."

# --- Things only he approves ------------------------------------------------
has '\bgolden:approve\b' && ask "Golden approvals follow his verdict on the Bench set: approve only what he chose."
has '(^|[;&|(])\s*(sudo\s+)?(apt(-get)?\s+(install|remove|purge)|dpkg\s+-i|brew\s+install|snap\s+install|systemctl\s|sysctl\s+-w|pip3?\s+install|npm\s+(i|install)\s+-g|gem\s+install)\b' \
  && ask "Package and system changes need his own OK in this session, not a peer's or an agent's."

exit 0
