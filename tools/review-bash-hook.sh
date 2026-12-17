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
#                          code Codex has not reviewed, tell the user which
#                          files changed, and record that this turn wrote code
#                          (review-turn.sh), so the Stop hook reviews it. It
#                          also runs on PostToolUseFailure, because a command
#                          can write files and then fail.
#
# A command that only moves or renames files, or commits them, writes no code:
# the same file contents exist before and after. Nothing is reported or recorded.
# App code moved to a path the review does not look at, such as a test folder,
# is a move too. A file moved from such a path into app code is reported,
# because Codex has not reviewed it.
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
turn_lib="${script_dir}/review-turn.sh"
[ -f "$turn_lib" ] || exit 0
# shellcheck source=review-turn.sh
. "$turn_lib"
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

# Read NUL-delimited paths and print one sorted line per file: the hash of its
# content on disk ("deleted" when it is gone), a tab, and its path. One git
# process hashes all the files, because this runs around every Bash command. A
# path that contains a newline cannot go through that process and is hashed alone.
#   $1 worktree
hash_files() {
  local path
  local present=()
  {
    while IFS= read -r -d '' path; do
      if [ ! -f "$1/$path" ]; then
        printf 'deleted\t%s\n' "$path"
      elif [[ "$path" == *$'\n'* ]]; then
        printf '%s\t%s\n' "$(git -C "$1" hash-object --no-filters "$1/$path" 2>/dev/null)" "$path"
      else
        present+=("$path")
      fi
    done
    if [ "${#present[@]}" -gt 0 ]; then
      paste <(printf '%s\n' "${present[@]}" | (cd "$1" && git hash-object --no-filters --stdin-paths) 2>/dev/null) \
        <(printf '%s\n' "${present[@]}")
    fi
  } | sort
}

# Write a snapshot of the reviewed change in the worktree to a folder:
#   hash   the hash of the change as review-diff.sh builds it. It decides
#          whether the command changed anything.
#   files  one line per in-scope changed file: the hash of its content on disk
#          ("deleted" when it is gone), a tab, and its path. It names what
#          changed.
#   others the same lines for changed web files that are out of scope (Node
#          scripts and test code). They show where a moved file went.
#   head   the commit the change is against.
#   $1 worktree, $2 folder
take_snapshot() {
  local top="$1" out="$2" names path
  ( cd "$top" && bash "$diff_builder" ) > "$out/change.diff" 2>/dev/null || return 1
  git -C "$top" hash-object --no-filters "$out/change.diff" > "$out/hash" 2>/dev/null || return 1
  rm -f "$out/change.diff"
  git -C "$top" rev-parse HEAD > "$out/head" 2>/dev/null || return 1
  names="$out/names"
  { git -C "$top" diff --no-renames --name-only -z HEAD 2>/dev/null; git -C "$top" ls-files --others --exclude-standard -z 2>/dev/null; } > "$names"
  ( cd "$top" && bash "$scope_filter" ) < "$names" 2>/dev/null | hash_files "$top" > "$out/files"
  while IFS= read -r -d '' path; do
    case "$path" in
      .web-xp-drafts/*) ;;
      *.js|*.mjs|*.ts|*.html|*.css) printf '%s\0' "$path" ;;
    esac
  done < "$names" | hash_files "$top" | comm -13 "$out/files" - > "$out/others"
  rm -f "$names"
}

# The files whose line differs between two snapshots: a file that changed,
# appeared, or went away. A line in only one of the two lists is such a file.
#   $1 before folder, $2 after folder, $3 list name (files or others)
changed_files() {
  sort "$1/$3" "$2/$3" | uniq -u | cut -f2- | sort -u
}

# Print the hash of a file's content at the time of a snapshot. A file the
# snapshot does not list had no uncommitted change, so it had its committed
# content. Print nothing when the file did not exist.
#   $1 worktree, $2 snapshot folder, $3 path
content_at() {
  local blob path
  while IFS=$'\t' read -r blob path; do
    if [ "$path" = "$3" ]; then
      [ "$blob" = "deleted" ] || printf '%s\n' "$blob"
      return 0
    fi
  done < <(cat "$2/files" "$2/others")
  git -C "$1" rev-parse --verify --quiet "$(cat "$2/head"):$3" 2>/dev/null
  return 0
}

# Print the content hashes of the listed files at the time of a snapshot, sorted.
#   $1 worktree, $2 snapshot folder, $3 paths, one a line
contents_at() {
  local path
  while IFS= read -r path; do
    [ -n "$path" ] && content_at "$1" "$2" "$path"
  done <<< "$3" | sort
}

# Succeeds when the command only moved, renamed, or committed app code:
#   - app code has no content it did not have before, and
#   - each content that left app code is now in an out-of-scope file that did
#     not have it before.
#   $1 worktree, $2 before folder, $3 after folder, $4 changed app-code paths,
#   one a line
only_moved() {
  local before after gained lost others others_gained
  before="$(contents_at "$1" "$2" "$4")"
  after="$(contents_at "$1" "$3" "$4")"
  [ -n "$before" ] || return 1
  gained="$(comm -13 <(printf '%s\n' "$before") <(printf '%s\n' "$after") | grep .)"
  [ -z "$gained" ] || return 1
  lost="$(comm -23 <(printf '%s\n' "$before") <(printf '%s\n' "$after") | grep .)"
  [ -n "$lost" ] || return 0
  others="$(comm -13 <(printf '%s\n' "$4") <(changed_files "$2" "$3" others))"
  others_gained="$(comm -13 <(contents_at "$1" "$2" "$others") <(contents_at "$1" "$3" "$others"))"
  [ -z "$(comm -23 <(printf '%s\n' "$lost") <(printf '%s\n' "$others_gained"))" ]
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
  changed="$(changed_files "$snapshot_dir" "$after_dir" files)"
  if only_moved "$top" "$snapshot_dir" "$after_dir" "$changed"; then
    rm -rf "$snapshot_dir"
    exit 0
  fi
  rm -rf "$snapshot_dir"
  turn_record_write \
    "$(printf '%s' "$input" | jq -r '.session_id // empty' 2>/dev/null)" \
    "$(printf '%s' "$input" | jq -r '.prompt_id // empty' 2>/dev/null)" \
    "$top"
  files="$(printf '%s\n' "$changed" | sed 's/^/  - /')"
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
