#!/usr/bin/env bash
#
# review-bash-hook.sh — Claude Code PreToolUse and PostToolUse hook on Bash.
#
# Codex reviews app code before the user sees it. Edit and Write calls go
# through the staging hook (review-draft-hook.sh), but a Bash command can write
# files without either tool. This hook reports when one does:
#
#   before  (PreToolUse):  save a snapshot of the change the review looks at
#                          (review-diff.sh) in the worktree of the call's cwd,
#                          under the call's tool_use_id.
#   after   (PostToolUse): take the snapshot again and compare. If the change
#                          is different, tell Claude the command changed app
#                          code Codex has not reviewed, and tell the user which
#                          files changed.
#
# git checkout and git merge move HEAD and the files together, so the change
# against HEAD stays the same and nothing is reported.
#
# The worktree comes from the call's cwd, never from the session: a session can
# work in several worktrees.
#
# Fail-safe: any missing piece (cwd not in a git worktree, review off, no saved
# snapshot, a git error) exits 0 with no output. It never blocks a command
# before it runs.
#
# Usage (from settings.json):  bash review-bash-hook.sh before|after
#
set -uo pipefail

script_dir="$(cd "${0%/*}" 2>/dev/null && pwd)"
scope_filter="${script_dir}/review-scope.sh"
diff_builder="${script_dir}/review-diff.sh"
loop="${script_dir}/code-loop.sh"
state_dir="${WEB_XP_STATE_DIR:-$HOME/.web-xp/state}"

# Succeeds when the worktree is a Web XP project with review on: the same checks
# the Stop hook makes.
review_is_on() {
  local top="$1"
  [ -f "$top/AGENTS.md" ] || [ -f "$top/CLAUDE.md" ] || [ -f "$top/CODEX.md" ] || return 1
  command -v codex >/dev/null 2>&1 || return 1
  [ -f "$scope_filter" ] || return 1
  [ -f "$diff_builder" ] || return 1
  if [ -f "$top/prd/project.md" ] && grep -iqE 'review-loop:[[:space:]]*off' "$top/prd/project.md"; then
    return 1
  fi
  [ -f "${state_dir}/$(printf '%s' "$top" | tr '/' '%').noreview" ] && return 1
  return 0
}

# Succeeds when the command is one run of the Web XP review script and nothing
# else: no second command, pipe, redirect, or substitution. The review script
# writes no app code, so it is not checked.
is_review_command() {
  local cmd="$1" tilde_loop=""
  case "$loop" in
    "$HOME"/*) tilde_loop="~${loop#"$HOME"}" ;;
  esac
  case "$cmd" in
    *';'*|*'&'*|*'|'*|*'<'*|*'>'*|*'$'*|*'`'*|*'('*|*')'*|*$'\n'*) return 1 ;;
  esac
  case "$cmd" in
    "bash $loop"|"bash $loop "*) return 0 ;;
  esac
  if [ -n "$tilde_loop" ]; then
    case "$cmd" in
      "bash $tilde_loop"|"bash $tilde_loop "*) return 0 ;;
    esac
  fi
  return 1
}

# Write a snapshot of the reviewed change in the worktree to a folder:
#   hash   the hash of the change as review-diff.sh builds it. It decides
#          whether the command changed anything.
#   files  one line per in-scope changed file: the hash of its content on disk
#          ("deleted" when it is gone), a tab, and its path. It names what
#          changed.
#   $1 worktree, $2 folder
take_snapshot() {
  local top="$1" out="$2" names path blob
  ( cd "$top" && bash "$diff_builder" ) > "$out/change.diff" 2>/dev/null || return 1
  git -C "$top" hash-object --no-filters "$out/change.diff" > "$out/hash" 2>/dev/null || return 1
  rm -f "$out/change.diff"
  names="$out/names"
  { git -C "$top" diff --name-only -z HEAD 2>/dev/null; git -C "$top" ls-files --others --exclude-standard -z 2>/dev/null; } \
    | ( cd "$top" && bash "$scope_filter" ) > "$names" 2>/dev/null
  while IFS= read -r -d '' path; do
    if [ -f "$top/$path" ]; then
      blob="$(git -C "$top" hash-object --no-filters "$top/$path" 2>/dev/null)"
    else
      blob="deleted"
    fi
    printf '%s\t%s\n' "$blob" "$path"
  done < "$names" | sort > "$out/files"
  rm -f "$names"
}

# The files whose line differs between two snapshots: a file that changed,
# appeared, or went away. A line in only one of the two lists is such a file.
#   $1 before folder, $2 after folder
changed_files() {
  sort "$1/files" "$2/files" | uniq -u | cut -f2- | sort -u
}

# --- read the call ---

mode="${1:-}"
command -v jq >/dev/null 2>&1 || exit 0
input="$(cat 2>/dev/null || true)"
[ -n "$input" ] || exit 0

tool="$(printf '%s' "$input" | jq -r '.tool_name // empty' 2>/dev/null || true)"
[ "$tool" = "Bash" ] || exit 0
call_id="$(printf '%s' "$input" | jq -r '.tool_use_id // empty' 2>/dev/null || true)"
[ -n "$call_id" ] || exit 0
# The id names a folder; accept only letters, digits, '_' and '-'.
case "$call_id" in *[!A-Za-z0-9_-]*) exit 0 ;; esac
snapshot_dir="${state_dir}/bash-check/${call_id}"

# --- after: compare with the snapshot taken before the command ---

if [ "$mode" = "after" ]; then
  [ -f "$snapshot_dir/hash" ] || exit 0
  top="$(cat "$snapshot_dir/worktree" 2>/dev/null)"
  after_dir="${snapshot_dir}/after"
  mkdir -p "$after_dir" 2>/dev/null || { rm -rf "$snapshot_dir"; exit 0; }
  if ! take_snapshot "$top" "$after_dir"; then
    rm -rf "$snapshot_dir"
    exit 0
  fi
  if cmp -s "$snapshot_dir/hash" "$after_dir/hash"; then
    rm -rf "$snapshot_dir"
    exit 0
  fi
  files="$(changed_files "$snapshot_dir" "$after_dir" | sed 's/^/  - /')"
  rm -rf "$snapshot_dir"
  reason="Web XP: this Bash command changed uncommitted app code in ${top}, and Codex has not reviewed that change. Changed files:
${files}
Have Codex review it before you continue:
  bash ${loop} \"${top}\"
To change app code, send Write or Edit calls instead; the review hook stages them for review before the user sees them."
  message="Web XP: a Bash command changed app code that Codex has not reviewed:
${files}"
  jq -n --arg r "$reason" --arg m "$message" '{decision: "block", reason: $r, systemMessage: $m}'
  exit 0
fi

# --- before: save a snapshot under the call's id ---

[ "$mode" = "before" ] || exit 0
cwd="$(printf '%s' "$input" | jq -r '.cwd // empty' 2>/dev/null || true)"
[ -n "$cwd" ] || exit 0
top="$(git -C "$cwd" rev-parse --show-toplevel 2>/dev/null)" || exit 0
[ -n "$top" ] || exit 0
review_is_on "$top" || exit 0
command_text="$(printf '%s' "$input" | jq -r '.tool_input.command // empty' 2>/dev/null || true)"
is_review_command "$command_text" && exit 0

rm -rf "$snapshot_dir"
mkdir -p "$snapshot_dir" 2>/dev/null || exit 0
printf '%s\n' "$top" > "$snapshot_dir/worktree"
take_snapshot "$top" "$snapshot_dir" || rm -rf "$snapshot_dir"
exit 0
