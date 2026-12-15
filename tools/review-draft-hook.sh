#!/usr/bin/env bash
#
# review-draft-hook.sh — Claude Code PreToolUse hook on Edit, Write, MultiEdit,
# and NotebookEdit.
#
# Codex reviews each change before the user sees it. In manual permission mode
# the Write or Edit prompt shows the user the new code, so the review has to
# happen before that prompt. Claude Code runs PreToolUse hooks before the
# prompt. For a call that writes in-scope app code, this hook:
#
#   1. Builds the file content the call would write.
#   2. If Codex reviewed exactly that content (code-loop.sh --drafts recorded
#      its hash), gives no decision, so the call goes to the user's normal
#      permission prompt.
#   3. Otherwise saves the content as a draft in .web-xp-drafts/staged/ in the
#      worktree and blocks the call. The block message tells Claude the draft is
#      staged, not rejected, and gives the command that reviews the drafts.
#
# An Edit applies to the staged draft of the file when there is one, and to the
# file on disk when there is not. A call that applies a reviewed draft is
# matched against the file on disk.
#
# It acts only on in-scope app code (review-scope.sh) in a Web XP project with
# review on. Every other call passes with no decision. It refuses every write
# into .web-xp-drafts/, so only this hook writes drafts.
#
# Block: exit 2 with the reason on stderr. Pass: exit 0 with no output. It never
# returns "allow", which would skip the user's prompt. After the review round
# cap, a call that matches the drafts as last reviewed passes with a
# systemMessage that lists the open findings for the user.
#
set -uo pipefail

# Sibling scripts, located by this script's own directory: the scope filter, the
# review runner (named in the block message), and the drafts paths.
script_dir="$(cd "${0%/*}" 2>/dev/null && pwd)"
scope_filter="${script_dir}/review-scope.sh"
loop="${script_dir}/code-loop.sh"
drafts_lib="${script_dir}/review-drafts.sh"
findings_lib="${script_dir}/review-findings.sh"

# Stop the call: give Claude the reason on stderr and exit 2.
block() {
  printf '%s\n' "$1" >&2
  exit 2
}

# The nearest folder on disk that holds the path. A Write can create a file in a
# folder that does not exist yet, so go up until a folder exists.
nearest_existing_dir() {
  local dir
  dir="$(dirname "$1")"
  while [ ! -d "$dir" ]; do
    dir="$(dirname "$dir")"
  done
  printf '%s' "$dir"
}

# Succeeds when the worktree is a Web XP project with review on. These are the
# same checks the Stop hook makes: a contract file, codex and the standard
# installed, review-loop not off in prd/project.md, and no per-task .noreview
# marker in the state dir.
review_is_on() {
  local top="$1"
  [ -f "$top/AGENTS.md" ] || [ -f "$top/CLAUDE.md" ] || [ -f "$top/CODEX.md" ] || return 1
  command -v codex >/dev/null 2>&1 || return 1
  [ -f "$HOME/.web-xp/code-guidelines.md" ] || return 1
  [ -f "$scope_filter" ] || return 1
  [ -f "$loop" ] || return 1
  [ -f "$drafts_lib" ] || return 1
  [ -f "$findings_lib" ] || return 1
  if [ -f "$top/prd/project.md" ] && grep -iqE 'review-loop:[[:space:]]*off' "$top/prd/project.md"; then
    return 1
  fi
  [ -f "$(drafts_state_file "$top" noreview)" ] && return 1
  return 0
}

# Succeeds when the path is in scope for review, decided by review-scope.sh run
# from the worktree root, as the other review scripts run it.
in_scope() {
  local top="$1" rel="$2" kept
  kept="$(printf '%s\0' "$rel" | (cd "$top" && bash "$scope_filter") | tr -d '\0')"
  [ -n "$kept" ]
}

# Succeeds when the call's tool_input has the fields the tool needs, with the
# right types.
input_is_valid() {
  case "$tool" in
    Write)
      printf '%s' "$input" | jq -e '.tool_input.content | type == "string"' >/dev/null 2>&1
      ;;
    Edit)
      printf '%s' "$input" | jq -e '.tool_input
        | (.old_string | type == "string") and (.new_string | type == "string")
          and ((.replace_all // false) | type == "boolean")' >/dev/null 2>&1
      ;;
    *)
      return 1
      ;;
  esac
}

# Write the content a Write call would put in the file.
#   $1 output file
write_result() {
  printf '%s' "$input" | jq -j '.tool_input.content' > "$1" 2>/dev/null
}

# Apply the Edit call to a base file and write the result, the way the Edit tool
# does: old_string must occur exactly once, or at least once with replace_all.
# An empty old_string creates a file that does not exist yet. On failure, print
# the reason and return 1.
#   $1 base file (may be missing), $2 output file
edit_result() {
  local base="$1" out="$2" old_empty replace_all count
  old_empty="$(printf '%s' "$input" | jq -r '.tool_input.old_string == ""' 2>/dev/null)"
  if [ ! -f "$base" ]; then
    if [ "$old_empty" = "true" ]; then
      printf '%s' "$input" | jq -j '.tool_input.new_string' > "$out" 2>/dev/null
      return 0
    fi
    printf 'the file does not exist, and old_string is not empty'
    return 1
  fi
  if [ "$old_empty" = "true" ]; then
    printf 'old_string is empty, but the file already exists'
    return 1
  fi
  # Count the places old_string occurs. jq's split on a string is a literal
  # split, not a regular expression: n occurrences give n + 1 parts.
  count="$(printf '%s' "$input" | jq -r --rawfile base "$base" '
    .tool_input.old_string as $old
    | if $base == "" then 0 else ($base | split($old) | length) - 1 end' 2>/dev/null)"
  replace_all="$(printf '%s' "$input" | jq -r '.tool_input.replace_all // false' 2>/dev/null)"
  case "$count" in
    ''|*[!0-9]*)
      printf 'the hook could not read the file'
      return 1
      ;;
  esac
  if [ "$count" -eq 0 ]; then
    printf 'old_string was not found'
    return 1
  fi
  if [ "$count" -gt 1 ] && [ "$replace_all" != "true" ]; then
    printf 'old_string was found %s times; it must be unique, or set replace_all' "$count"
    return 1
  fi
  # Replace every occurrence: split on old_string, join with new_string.
  printf '%s' "$input" | jq -j --rawfile base "$base" '
    .tool_input as $t | $base | split($t.old_string) | join($t.new_string)' > "$out" 2>/dev/null
}

# The content this call would write, built against a base file (Write ignores
# the base). Prints the reason and returns 1 when an Edit cannot be applied.
#   $1 base file, $2 output file
call_result() {
  if [ "$tool" = "Write" ]; then
    write_result "$2"
  else
    edit_result "$1" "$2"
  fi
}

# The findings the loop left open, in Codex's words, one per line, for the user.
open_findings_list() {
  findings_for_user "$(drafts_state_file "$top" drafts-open.json)"
}

# --- read the call ---

command -v jq >/dev/null 2>&1 || exit 0
input="$(cat 2>/dev/null || true)"
[ -n "$input" ] || exit 0

tool="$(printf '%s' "$input" | jq -r '.tool_name // empty' 2>/dev/null || true)"
case "$tool" in Edit|Write|MultiEdit|NotebookEdit) ;; *) exit 0 ;; esac
file="$(printf '%s' "$input" | jq -r '.tool_input.file_path // .tool_input.notebook_path // empty' 2>/dev/null || true)"
[ -n "$file" ] || exit 0

# --- find the worktree and the file's path in it ---

# The physical path of the file: the nearest existing folder with symlinks
# resolved, plus the rest of the path. git prints the worktree root with
# symlinks resolved, so both sides of the comparison below match.
dir="$(nearest_existing_dir "$file")"
phys_dir="$(cd "$dir" 2>/dev/null && pwd -P)" || exit 0
phys_file="${phys_dir}${file#"$dir"}"
top="$(git -C "$phys_dir" rev-parse --show-toplevel 2>/dev/null)" || exit 0
[ -n "$top" ] || exit 0
rel="${phys_file#"$top"/}"
[ "$rel" != "$phys_file" ] || exit 0

# Only this hook writes drafts. Refuse a call that writes into the drafts folder.
case "$rel" in
  .web-xp-drafts/*)
    block "Web XP: do not write into .web-xp-drafts/. Only the review hook writes drafts there. Send the Write or Edit call to the target file instead, and the hook stages it."
    ;;
esac

# shellcheck source=review-drafts.sh
[ -f "$drafts_lib" ] || exit 0
[ -f "$findings_lib" ] || exit 0
. "$drafts_lib"
# shellcheck source=review-findings.sh
. "$findings_lib"
review_is_on "$top" || exit 0
in_scope "$top" "$rel" || exit 0

# --- an in-scope call: build the content it would write ---

if ! input_is_valid; then
  block "Web XP: this ${tool} call targets ${rel}, which Codex reviews before the user sees it, and the hook cannot read the call's input to stage it. Send a Write call (the whole file) or an Edit call (old_string, new_string) for this file instead."
fi

staged_dir="$(drafts_staged_dir "$top")"
draft="${staged_dir}/${rel}"
on_disk="${top}/${rel}"
candidate="$(mktemp 2>/dev/null)" || exit 0
proposed="$(mktemp 2>/dev/null)" || exit 0
trap 'rm -f "$candidate" "$proposed"' EXIT

# Applying a reviewed draft: build the call against the file on disk and look
# its hash up in the review record. "clean" passes with no decision. "open" (the
# loop ended with findings open) passes and shows the user the open findings,
# each labeled with its kind.
if call_result "$on_disk" "$candidate" >/dev/null; then
  # A call that changes nothing on disk passes, unless a draft is staged for
  # this file: then the call replaces the draft, below.
  if [ ! -f "$draft" ] && [ -f "$on_disk" ] && cmp -s "$candidate" "$on_disk"; then
    exit 0
  fi
  status="$(drafts_reviewed_status "$top" "$rel" "$(git hash-object --no-filters "$candidate" 2>/dev/null)")"
  if [ "$status" = "clean" ]; then
    exit 0
  fi
  if [ "$status" = "open" ]; then
    message="Web XP: this change is NOT reviewed clean. The review loop ended with findings still open. This change to ${rel} is the version the loop ended on. Codex's open findings, each labeled with its kind:
$(open_findings_list)"
    jq -n --arg m "$message" '{systemMessage: $m}'
    exit 0
  fi
fi

# Staging: build the call against the staged draft when there is one, else the
# file on disk.
base="$on_disk"
[ -f "$draft" ] && base="$draft"
if ! reason="$(call_result "$base" "$proposed")"; then
  where="the file on disk"
  [ "$base" = "$draft" ] && where="the staged draft ${draft}"
  block "Web XP: this Edit of ${rel} was not staged: ${reason} in ${where}. To change the staged draft, send an Edit whose old_string matches the staged draft. To apply a draft Codex reviewed clean, send one Edit against the file on disk, or one Write, whose result equals the draft."
fi

# The new draft equals the file on disk: the call takes back the staged change
# to this file. Remove the draft; the file on disk stays as it is.
if [ -f "$on_disk" ] && cmp -s "$proposed" "$on_disk"; then
  rm -f "$draft" 2>/dev/null
  rm -f "$(drafts_state_file "$top" drafts-reviewed)" 2>/dev/null
  block "Web XP: the staged draft of ${rel} is removed, because this ${tool} gives the file its content on disk. The file on disk is not changed, and it needs no review. Run the review again for the other staged drafts, if any: bash ${loop} --drafts \"${top}\""
fi

# Drafts that equal their file on disk were applied. When none is left, the last
# change is done, and this draft starts a new change with no review rounds.
drafts_prune_applied "$top" 2>/dev/null
drafts_any_staged "$top" || drafts_start_new_change "$top"

# Save the draft. The review record no longer describes the staged set, so it is
# removed; the staged set is reviewed again before anything is applied.
mkdir -p "$(dirname "$draft")" 2>/dev/null || exit 0
cp "$proposed" "$draft" 2>/dev/null || exit 0
rm -f "$(drafts_state_file "$top" drafts-reviewed)" 2>/dev/null

block "STAGED, NOT REJECTED. This is the normal Web XP step, not an error. The ${tool} of ${rel} is saved as a draft at ${draft}, so Codex reviews it before the user sees it.

Next:
1. Stage the other files of this change the same way: send their Write or Edit calls now. Each one is staged.
2. Then have Codex review all staged drafts together:
   bash ${loop} --drafts \"${top}\"
3. When the review loop ends, apply each draft: send one call per file whose result equals the draft (an Edit against the file on disk for an existing file, a Write for a new file). Those calls go to the user's normal permission prompt."
