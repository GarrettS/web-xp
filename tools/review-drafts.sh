# review-drafts.sh — where staged drafts and their review state are kept.
#
# Sourced by review-draft-hook.sh (the staging hook), code-loop.sh (which
# reviews the drafts with --drafts), and review-stop-hook.sh, so they agree on
# every path.
#
# A draft is the full new content of one file, saved by the staging hook before
# the user sees the change. Drafts are kept in the task's worktree:
#   <worktree>/.web-xp-drafts/staged/<path in the worktree>
# and each review of them keeps an audit folder:
#   <worktree>/.web-xp-drafts/reviews/<time>-round-<n>/
# git worktree remove deletes the folder with the worktree, because web-xp-on
# adds .web-xp-drafts/ to .gitignore.
#
# One change is one set of staged drafts. It starts when a draft is staged and
# no other draft is staged, and it ends when every draft is applied (each staged
# draft equals its file on disk). Its review state is kept in the state dir,
# outside the worktree, where Claude cannot write with Edit or Write. Each file
# is keyed by the worktree path with '/' replaced by '%', like the per-task
# .noreview marker:
#   <key>.drafts-reviewed       one line per reviewed draft: status, blob hash,
#                               path. status is "clean", or "open" when the
#                               loop ended with findings open (not reviewed
#                               clean).
#   <key>.drafts-open.json      the open findings for the user, in Codex's
#                               words, when the loop ended with findings.
#   <key>.drafts-rounds         the counted rounds in this change (see
#                               review-findings.sh for which rounds count).
#   <key>.drafts-runs           the number of Codex runs in this change; it
#                               numbers the audit folders.
#   <key>.drafts-last.json      the findings of the last round.

drafts_folder_name=".web-xp-drafts"

drafts_state_dir() {
  printf '%s' "${WEB_XP_STATE_DIR:-$HOME/.web-xp/state}"
}

# The path of one state file for a worktree.
#   $1 worktree, $2 file suffix (for example drafts-rounds)
drafts_state_file() {
  printf '%s/%s.%s' "$(drafts_state_dir)" "$(printf '%s' "$1" | tr '/' '%')" "$2"
}

drafts_staged_dir() {
  printf '%s/%s/staged' "$1" "$drafts_folder_name"
}

drafts_reviews_dir() {
  printf '%s/%s/reviews' "$1" "$drafts_folder_name"
}

# Print the status ("clean" or "open") recorded for this path and blob hash in
# the worktree's review record. Print nothing when there is no match.
#   $1 worktree, $2 path in the worktree, $3 blob hash
drafts_reviewed_status() {
  local record status hash path
  record="$(drafts_state_file "$1" drafts-reviewed)"
  [ -f "$record" ] || return 0
  while IFS=' ' read -r status hash path; do
    if [ "$hash" = "$3" ] && [ "$path" = "$2" ]; then
      printf '%s' "$status"
      return 0
    fi
  done < "$record"
  return 0
}

# Remove every staged draft that equals its file on disk: it was applied.
#   $1 worktree
drafts_prune_applied() {
  local staged list rel
  staged="$(drafts_staged_dir "$1")"
  [ -d "$staged" ] || return 0
  list="$(mktemp)" || return 1
  ( cd "$staged" && find . -type f -print0 ) > "$list"
  while IFS= read -r -d '' rel; do
    rel="${rel#./}"
    if [ -f "$1/$rel" ] && cmp -s "$staged/$rel" "$1/$rel"; then
      rm -f "$staged/$rel"
    fi
  done < "$list"
  rm -f "$list"
}

# Succeeds when at least one draft is staged in the worktree.
drafts_any_staged() {
  local staged
  staged="$(drafts_staged_dir "$1")"
  [ -d "$staged" ] && [ -n "$(find "$staged" -type f | head -n 1)" ]
}

# Start a new change: remove the review state of the last one.
#   $1 worktree
drafts_start_new_change() {
  local suffix
  for suffix in drafts-reviewed drafts-open.json drafts-rounds drafts-runs \
                drafts-last.json; do
    rm -f "$(drafts_state_file "$1" "$suffix")"
  done
}

# Succeeds when every in-scope uncommitted file in the worktree has the content
# of a draft in the review record. The Stop hook uses this to skip a second
# review of drafts the loop already reviewed and the user approved.
#   $1 worktree, $2 file holding the NUL-delimited in-scope changed paths
drafts_all_reviewed() {
  local rel status
  [ -s "$2" ] || return 1
  while IFS= read -r -d '' rel; do
    [ -f "$1/$rel" ] || return 1
    status="$(drafts_reviewed_status "$1" "$rel" "$(git -C "$1" hash-object --no-filters "$1/$rel")")"
    [ -n "$status" ] || return 1
  done < "$2"
  return 0
}
