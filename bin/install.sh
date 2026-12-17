#!/usr/bin/env bash
# Post-clone / post-pull install for Web XP.
# Copies skill files and standards into agent discovery directories.

set -euo pipefail

WEB_XP_DIR="$(cd "$(dirname "$0")/.." && pwd)"
MANIFEST_PATH="${WEB_XP_MANIFEST_PATH:-${WEB_XP_DIR}/web-xp-manifest.txt}"
MANIFEST_HEADER="# web-xp-manifest-v1"

CLAUDE_SKILLS_SRC="${WEB_XP_DIR}/adapters/claude"
CLAUDE_SKILLS_DEST="${HOME}/.claude/skills"
CODEX_SKILLS_SRC="${WEB_XP_DIR}/adapters/codex/skills"
CODEX_SKILLS_DEST="${HOME}/.agents/skills"

# Standards files that Claude skills reference via ${CLAUDE_SKILL_DIR}/../
STANDARDS_FILES=(
  "code-guidelines.md"
  "code-philosophy.md"
  "editorial-rules.md"
)
PRECOMMIT_SRC="${WEB_XP_DIR}/bin/pre-commit-check.sh"

desired_files_tmp="$(mktemp)"
previous_files_tmp="$(mktemp)"
trap 'rm -f "$desired_files_tmp" "$previous_files_tmp"' EXIT

append_manifest_path() {
  printf '%s\n' "$1" >> "$desired_files_tmp"
}

track_skill_files() {
  local src_dir="$1"
  local dest_dir="$2"

  while IFS= read -r src_file; do
    local rel_path
    rel_path="${src_file#$src_dir/}"
    append_manifest_path "$dest_dir/$rel_path"
  done < <(find "$src_dir" -type f | sort)
}

read_manifest_paths() {
  if [ ! -f "$MANIFEST_PATH" ]; then
    return
  fi

  grep -v '^[[:space:]]*#' "$MANIFEST_PATH" | sed '/^[[:space:]]*$/d'
}

prune_empty_parent_dirs() {
  local target_path="$1"
  local root_dir="$2"
  local dir
  dir="$(dirname "$target_path")"

  while [ "$dir" != "$root_dir" ] && [ "${dir#"$root_dir"/}" != "$dir" ]; do
    rmdir "$dir" 2>/dev/null || break
    dir="$(dirname "$dir")"
  done
}

remove_stale_managed_paths() {
  local stale_path

  while IFS= read -r stale_path; do
    [ -n "$stale_path" ] || continue
    rm -f "$stale_path"

    case "$stale_path" in
      "$CLAUDE_SKILLS_DEST"/*)
        prune_empty_parent_dirs "$stale_path" "$CLAUDE_SKILLS_DEST"
        ;;
      "$CODEX_SKILLS_DEST"/*)
        prune_empty_parent_dirs "$stale_path" "$CODEX_SKILLS_DEST"
        ;;
    esac
  done < <(grep -Fvx -f "$desired_files_tmp" "$previous_files_tmp" || true)
}

write_manifest() {
  local tmp_manifest
  tmp_manifest="$(mktemp)"

  {
    printf '%s\n' "$MANIFEST_HEADER"
    sort -u "$desired_files_tmp"
  } > "$tmp_manifest"

  mv "$tmp_manifest" "$MANIFEST_PATH"
}

if [ ! -d "$CLAUDE_SKILLS_SRC" ]; then
  echo "error: Claude skill source not found at ${CLAUDE_SKILLS_SRC}" >&2
  exit 1
fi

if [ ! -d "$CODEX_SKILLS_SRC" ]; then
  echo "error: Codex skill source not found at ${CODEX_SKILLS_SRC}" >&2
  exit 1
fi

for skill_path in "$CLAUDE_SKILLS_SRC"/web-xp*/; do
  track_skill_files "$skill_path" "$CLAUDE_SKILLS_DEST/$(basename "$skill_path")"
done
for standards_file in "${STANDARDS_FILES[@]}"; do
  append_manifest_path "$CLAUDE_SKILLS_DEST/${standards_file}"
done
append_manifest_path "$CLAUDE_SKILLS_DEST/pre-commit-check.sh"

for skill_path in "$CODEX_SKILLS_SRC"/*; do
  track_skill_files "$skill_path" "$CODEX_SKILLS_DEST/$(basename "$skill_path")"
done

read_manifest_paths | sort -u > "$previous_files_tmp"
remove_stale_managed_paths

# Claude: clean previous Web XP install, then copy fresh
mkdir -p "$CLAUDE_SKILLS_DEST"
rm -rf "${CLAUDE_SKILLS_DEST}/web-xp-init" "${CLAUDE_SKILLS_DEST}/web-xp-remove" "${CLAUDE_SKILLS_DEST}/web-xp-apply"
for skill_path in "$CLAUDE_SKILLS_SRC"/web-xp*/; do
  skill_name="$(basename "$skill_path")"
  rm -rf "${CLAUDE_SKILLS_DEST}/${skill_name}"
  cp -r "$skill_path" "${CLAUDE_SKILLS_DEST}/${skill_name}"
done
rm -rf "${CLAUDE_SKILLS_DEST}/web-xp-init" "${CLAUDE_SKILLS_DEST}/web-xp-remove" "${CLAUDE_SKILLS_DEST}/web-xp-apply"
rm -f "$CLAUDE_SKILLS_DEST/code-guidelines.md" \
      "$CLAUDE_SKILLS_DEST/code-philosophy.md" \
      "$CLAUDE_SKILLS_DEST/pre-commit-check.sh"

# Claude: install standards files alongside skills
for standards_file in "${STANDARDS_FILES[@]}"; do
  cp "${WEB_XP_DIR}/${standards_file}" "${CLAUDE_SKILLS_DEST}/${standards_file}"
done
cp "$PRECOMMIT_SRC" "${CLAUDE_SKILLS_DEST}/pre-commit-check.sh"

# Codex: install skill directories (clean first, then copy)
mkdir -p "$CODEX_SKILLS_DEST"
rm -rf "${CODEX_SKILLS_DEST}/web-xp-init" "${CODEX_SKILLS_DEST}/web-xp-remove" "${CODEX_SKILLS_DEST}/web-xp-apply"
for skill_path in "$CODEX_SKILLS_SRC"/*; do
  skill_name="$(basename "$skill_path")"
  rm -rf "${CODEX_SKILLS_DEST}/${skill_name}"
  cp -r "$skill_path" "${CODEX_SKILLS_DEST}/${skill_name}"
done
rm -rf "${CODEX_SKILLS_DEST}/web-xp-init" "${CODEX_SKILLS_DEST}/web-xp-remove" "${CODEX_SKILLS_DEST}/web-xp-apply"

# Record the installed commit and date next to the installed standard, so agents
# can see the standard's real currency. WEB_XP_VERSION is a release label, not a
# content date, and must not be read as one.
install_info="${CLAUDE_SKILLS_DEST}/.web-xp-install-info"
{
  if git -C "$WEB_XP_DIR" rev-parse --git-dir >/dev/null 2>&1; then
    printf 'installed-commit: %s\n' "$(git -C "$WEB_XP_DIR" rev-parse --short HEAD 2>/dev/null)"
    printf 'installed-commit-date: %s\n' "$(git -C "$WEB_XP_DIR" log -1 --format=%ci 2>/dev/null)"
  fi
  printf 'installed-at: %s\n' "$(date '+%Y-%m-%d %H:%M:%S %z')"
} > "$install_info" 2>/dev/null || true
append_manifest_path "$install_info"

write_manifest

echo "Claude skills installed to ${CLAUDE_SKILLS_DEST}"
echo "Codex skills installed to ${CODEX_SKILLS_DEST}"

# --- code-loop: the Codex review Stop hook ---
# Register the Stop hook in Claude settings so the review runs at each turn-end.
# The hook RUNS Codex itself and blocks until Codex comes back clean. Codex takes a
# couple of minutes, so the registration carries a raised timeout — without it the
# hook would be killed mid-review and never block. Idempotent: a re-install both
# registers the hook and resets the timeout. Backs the settings file up first, and
# only registers when the hook script is actually present, so a registration can
# never point at a missing file and error on every turn.
echo "Installing code-loop (the Codex review gate)..."
CLAUDE_SETTINGS="${HOME}/.claude/settings.json"
STOP_HOOK_SCRIPT="${HOME}/.web-xp/tools/review-stop-hook.sh"
STOP_HOOK_CMD="bash ${STOP_HOOK_SCRIPT}"
STOP_HOOK_TIMEOUT=600
REVIEW_TASK_SCRIPT="${HOME}/.web-xp/tools/review-task.sh"

register_stop_hook() {
  local settings="$CLAUDE_SETTINGS" cmd="$STOP_HOOK_CMD" tmp
  if [ ! -f "$STOP_HOOK_SCRIPT" ]; then
    echo "note: ${STOP_HOOK_SCRIPT} not found — skipping hook registration (clone Web XP to ~/.web-xp)."
    return 0
  fi
  if ! command -v jq >/dev/null 2>&1; then
    echo "note: jq not found — add the code-loop Stop hook to ${settings} by hand (see tools/code-loop.md)."
    return 0
  fi
  mkdir -p "$(dirname "$settings")"
  [ -f "$settings" ] || printf '{}\n' > "$settings"
  tmp="$(mktemp)"
  # Drop any existing registration of this command, then add a fresh one carrying
  # the timeout — so re-installing both registers the hook and sets the timeout.
  if jq --arg c "$cmd" --argjson t "$STOP_HOOK_TIMEOUT" '
      .hooks.Stop = (((.hooks.Stop // [])
        | map(select(([.hooks[]?.command] | index($c)) | not)))
        + [{hooks: [{type: "command", command: $c, timeout: $t}]}])
    ' "$settings" > "$tmp"; then
    cp "$settings" "${settings}.web-xp-backup"
    mv "$tmp" "$settings"
    echo "Registered the code-loop Stop hook with a ${STOP_HOOK_TIMEOUT}s timeout in ${settings} (backup: ${settings}.web-xp-backup)"
    if [ -f "$REVIEW_TASK_SCRIPT" ]; then
      echo "  Per-task off-switch: run 'bash ${REVIEW_TASK_SCRIPT} off' in a task's folder to skip review for that task ('on' or 'status' to re-enable or check)."
    fi
  else
    rm -f "$tmp"
    echo "warning: could not register the code-loop Stop hook in ${settings}; add it by hand (see tools/code-loop.md)." >&2
  fi
  return 0
}

register_stop_hook

# --- PostToolUse hook: record which worktree each session edits ---
# The Stop hook reviews the worktree THIS session is editing. That worktree is
# recorded per session id by review-touch-hook.sh after each edit. Register it
# with a matcher so it fires only on the file-editing tools, not every tool.
TOUCH_HOOK_SCRIPT="${HOME}/.web-xp/tools/review-touch-hook.sh"
TOUCH_HOOK_CMD="bash ${TOUCH_HOOK_SCRIPT}"
TOUCH_HOOK_MATCHER="Edit|Write|MultiEdit|NotebookEdit"

register_touch_hook() {
  local settings="$CLAUDE_SETTINGS" cmd="$TOUCH_HOOK_CMD" matcher="$TOUCH_HOOK_MATCHER" tmp
  if [ ! -f "$TOUCH_HOOK_SCRIPT" ]; then
    echo "note: ${TOUCH_HOOK_SCRIPT} not found — skipping PostToolUse hook registration (clone Web XP to ~/.web-xp)."
    return 0
  fi
  if ! command -v jq >/dev/null 2>&1; then
    echo "note: jq not found — add the review PostToolUse hook to ${settings} by hand (see tools/code-loop.md)."
    return 0
  fi
  mkdir -p "$(dirname "$settings")"
  [ -f "$settings" ] || printf '{}\n' > "$settings"
  if jq -e --arg c "$cmd" '[.hooks.PostToolUse[]?.hooks[]?.command] | index($c) != null' "$settings" >/dev/null 2>&1; then
    echo "Review PostToolUse hook already registered in ${settings}"
    return 0
  fi
  tmp="$(mktemp)"
  if jq --arg c "$cmd" --arg m "$matcher" '.hooks.PostToolUse = ((.hooks.PostToolUse // []) + [{matcher: $m, hooks: [{type: "command", command: $c}]}])' "$settings" > "$tmp"; then
    cp "$settings" "${settings}.web-xp-backup"
    mv "$tmp" "$settings"
    echo "Registered the Web XP review PostToolUse hook in ${settings} (backup: ${settings}.web-xp-backup)"
  else
    rm -f "$tmp"
    echo "warning: could not register the review PostToolUse hook in ${settings}; add it by hand (see tools/code-loop.md)." >&2
  fi
  return 0
}

register_touch_hook

# --- PreToolUse hook: block edits on the default branch or in a shipped worktree ---
# The gate blocks a file edit on the default branch (new work belongs on a task
# branch in its own worktree), and a file edit in a worktree whose branch is already
# merged into the default branch while the default branch has moved past it (the task
# shipped and the worktree should have been removed). Same matcher as the touch hook
# — the file-editing tools only.
GATE_HOOK_SCRIPT="${HOME}/.web-xp/tools/worktree-finish-gate.sh"
GATE_HOOK_CMD="bash ${GATE_HOOK_SCRIPT}"
GATE_HOOK_MATCHER="Edit|Write|MultiEdit|NotebookEdit"

register_gate_hook() {
  local settings="$CLAUDE_SETTINGS" cmd="$GATE_HOOK_CMD" matcher="$GATE_HOOK_MATCHER" tmp
  if [ ! -f "$GATE_HOOK_SCRIPT" ]; then
    echo "note: ${GATE_HOOK_SCRIPT} not found — skipping PreToolUse hook registration (clone Web XP to ~/.web-xp)."
    return 0
  fi
  if ! command -v jq >/dev/null 2>&1; then
    echo "note: jq not found — add the worktree PreToolUse hook to ${settings} by hand."
    return 0
  fi
  mkdir -p "$(dirname "$settings")"
  [ -f "$settings" ] || printf '{}\n' > "$settings"
  if jq -e --arg c "$cmd" '[.hooks.PreToolUse[]?.hooks[]?.command] | index($c) != null' "$settings" >/dev/null 2>&1; then
    echo "Worktree-finish PreToolUse hook already registered in ${settings}"
    return 0
  fi
  tmp="$(mktemp)"
  if jq --arg c "$cmd" --arg m "$matcher" '.hooks.PreToolUse = ((.hooks.PreToolUse // []) + [{matcher: $m, hooks: [{type: "command", command: $c}]}])' "$settings" > "$tmp"; then
    cp "$settings" "${settings}.web-xp-backup"
    mv "$tmp" "$settings"
    echo "Registered the Web XP worktree-finish PreToolUse hook in ${settings} (backup: ${settings}.web-xp-backup)"
  else
    rm -f "$tmp"
    echo "warning: could not register the worktree PreToolUse hook in ${settings}; add it by hand." >&2
  fi
  return 0
}

register_gate_hook

# --- Review before the user sees the change: the staging and Bash hooks ---
# The staging hook (review-draft-hook.sh) runs before the permission prompt of
# each Write or Edit. It saves in-scope app code as a draft for Codex to review
# and blocks the call, and lets a call through to the prompt once Codex has
# reviewed exactly that content. "onFailure": "block" makes a timed-out or
# failed hook block the call instead of letting it through. The Bash hook runs
# before and after each Bash command and reports a command that changed app code
# outside the review. Each registration replaces an earlier one of the same
# command, so a re-install updates its settings.
DRAFT_HOOK_SCRIPT="${HOME}/.web-xp/tools/review-draft-hook.sh"
BASH_HOOK_SCRIPT="${HOME}/.web-xp/tools/review-bash-hook.sh"

# Register one hook command for one hook event.
#   $1 event (PreToolUse or PostToolUse), $2 matcher, $3 script path,
#   $4 command, $5 extra fields for the hook entry, as a JSON object
register_tool_hook() {
  local event="$1" matcher="$2" script="$3" cmd="$4" extra="$5" settings="$CLAUDE_SETTINGS" tmp
  if [ ! -f "$script" ]; then
    echo "note: ${script} not found — skipping its hook registration (clone Web XP to ~/.web-xp)."
    return 0
  fi
  if ! command -v jq >/dev/null 2>&1; then
    echo "note: jq not found — add the ${event} hook for ${script} to ${settings} by hand (see tools/code-loop.md)."
    return 0
  fi
  mkdir -p "$(dirname "$settings")"
  [ -f "$settings" ] || printf '{}\n' > "$settings"
  tmp="$(mktemp)"
  # Remove this command from every entry of the event (and drop entries left
  # empty), then add one entry with the matcher, the command, and the extra
  # fields.
  if jq --arg e "$event" --arg m "$matcher" --arg c "$cmd" --argjson x "$extra" '
      .hooks[$e] = (((.hooks[$e] // [])
          | map(.hooks |= map(select(.command != $c)))
          | map(select((.hooks | length) > 0)))
        + [{matcher: $m, hooks: [({type: "command", command: $c} + $x)]}])
    ' "$settings" > "$tmp"; then
    if cmp -s "$tmp" "$settings"; then
      rm -f "$tmp"
      return 0
    fi
    cp "$settings" "${settings}.web-xp-backup"
    mv "$tmp" "$settings"
    echo "Registered the ${event} hook ${cmd} in ${settings} (backup: ${settings}.web-xp-backup)"
  else
    rm -f "$tmp"
    echo "warning: could not register the ${event} hook ${cmd} in ${settings}; add it by hand (see tools/code-loop.md)." >&2
  fi
  return 0
}

register_tool_hook PreToolUse "Edit|Write|MultiEdit|NotebookEdit" "$DRAFT_HOOK_SCRIPT" \
  "bash ${DRAFT_HOOK_SCRIPT}" '{"timeout": 600, "onFailure": "block"}'
register_tool_hook PreToolUse "Bash" "$BASH_HOOK_SCRIPT" "bash ${BASH_HOOK_SCRIPT} before" '{}'
register_tool_hook PostToolUse "Bash" "$BASH_HOOK_SCRIPT" "bash ${BASH_HOOK_SCRIPT} after" '{}'
register_tool_hook PostToolUseFailure "Bash" "$BASH_HOOK_SCRIPT" "bash ${BASH_HOOK_SCRIPT} after" '{}'

# --- Permission rules: keep the agent from approving its own exclusions ---
# The code-loop trusts a review-exclusions ledger only in a version the user
# approved with web-xp-approve-exclusions; approved copies live under
# ~/.web-xp/state, outside the worktree. These rules stop the agent from running
# that command or writing into that folder. Deny rules apply in every permission
# mode. A Bash deny rule matches command text only, so the soft-deny entry asks
# the auto-mode classifier to block indirect writes (cp, mv, python). "$defaults"
# keeps the built-in soft-deny list. Idempotent: each rule is added once.
STATE_EDIT_DENY="Edit(~/.web-xp/state/**)"
APPROVE_BASH_DENY="Bash(*web-xp-approve-exclusions*)"
# Only the staging hook writes drafts. These rules stop Write and Edit calls into
# any worktree's .web-xp-drafts/ folder.
DRAFTS_EDIT_DENY="Edit(**/.web-xp-drafts/**)"
DRAFTS_WRITE_DENY="Write(**/.web-xp-drafts/**)"
# Claude writes its responses to review findings in this file at the worktree
# root. These rules let Write and Edit change it without asking, so a dispute
# does not show the user a prompt while the review is still running.
RESPONSES_EDIT_ALLOW="Edit(**/.web-xp-review-responses.md)"
RESPONSES_WRITE_ALLOW="Write(**/.web-xp-review-responses.md)"
APPROVE_SOFT_DENY="Writing, copying, moving, or deleting files in ~/.web-xp/state, or running web-xp-approve-exclusions: only the user approves review exclusions"

register_permission_rules() {
  local settings="$CLAUDE_SETTINGS" tmp
  if ! command -v jq >/dev/null 2>&1; then
    echo "note: jq not found — add the exclusions permission rules to ${settings} by hand (see tools/code-loop.md)."
    return 0
  fi
  mkdir -p "$(dirname "$settings")"
  [ -f "$settings" ] || printf '{}\n' > "$settings"
  tmp="$(mktemp)"
  if jq --arg e "$STATE_EDIT_DENY" --arg b "$APPROVE_BASH_DENY" --arg s "$APPROVE_SOFT_DENY" \
      --arg de "$DRAFTS_EDIT_DENY" --arg dw "$DRAFTS_WRITE_DENY" \
      --arg re "$RESPONSES_EDIT_ALLOW" --arg rw "$RESPONSES_WRITE_ALLOW" '
      def add($x): if index($x) then . else . + [$x] end;
      .permissions.deny = ((.permissions.deny // []) | add($e) | add($b) | add($de) | add($dw))
      | .permissions.allow = ((.permissions.allow // []) | add($re) | add($rw))
      | .autoMode.soft_deny = ((.autoMode.soft_deny // ["$defaults"]) | add($s))
    ' "$settings" > "$tmp"; then
    if cmp -s "$tmp" "$settings"; then
      rm -f "$tmp"
      echo "Review permission rules already present in ${settings}"
      return 0
    fi
    cp "$settings" "${settings}.web-xp-backup"
    mv "$tmp" "$settings"
    echo "Added the review permission rules to ${settings} (backup: ${settings}.web-xp-backup)"
  else
    rm -f "$tmp"
    echo "warning: could not add the exclusions permission rules to ${settings}; add them by hand (see tools/code-loop.md)." >&2
  fi
  return 0
}

register_permission_rules

# Report whether the loop can actually run, so a fresh install is not a mystery.
if command -v codex >/dev/null 2>&1 && command -v jq >/dev/null 2>&1; then
  echo "Review Workflow Loop: active (codex and jq found)."
else
  loop_missing=""
  command -v codex >/dev/null 2>&1 || loop_missing="codex"
  command -v jq >/dev/null 2>&1 || loop_missing="${loop_missing:+$loop_missing, }jq"
  echo "Review Workflow Loop: dormant until you install: ${loop_missing}. The Stop hook stays a silent no-op until then."
fi
