#!/usr/bin/env bash
# Removes a Web XP install from the current user's machine.

set -euo pipefail

WEB_XP_DIR="$(cd "$(dirname "$0")/.." && pwd)"
MANIFEST_PATH="${WEB_XP_MANIFEST_PATH:-${WEB_XP_DIR}/web-xp-manifest.txt}"
CLAUDE_SKILLS_GLOB="${HOME}/.claude/skills/web-xp*"
CODEX_SKILLS_GLOB="${HOME}/.agents/skills/web-xp*"

print_plan() {
  echo "This will remove:"
  echo "- ${WEB_XP_DIR}"

  if [ -f "$MANIFEST_PATH" ]; then
    echo "- ${MANIFEST_PATH}"
    read_manifest_paths | while IFS= read -r manifest_path; do
      [ -n "$manifest_path" ] || continue
      echo "- ${manifest_path}"
    done
  else
    echo "- ${CLAUDE_SKILLS_GLOB}"
    echo "- ${CODEX_SKILLS_GLOB}"
  fi
}

confirm() {
  local reply
  printf 'Continue uninstall? [y/N] '
  read -r reply || reply=""
  case "$reply" in
    y|Y|yes|YES)
      return 0
      ;;
    *)
      echo "Uninstall cancelled."
      return 1
      ;;
  esac
}

remove_matches() {
  local pattern="$1"
  shopt -s nullglob
  local matches=( $pattern )
  shopt -u nullglob

  if [ "${#matches[@]}" -eq 0 ]; then
    return 0
  fi

  rm -rf "${matches[@]}"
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

remove_manifest_paths() {
  local manifest_path

  while IFS= read -r manifest_path; do
    [ -n "$manifest_path" ] || continue
    rm -f "$manifest_path"

    case "$manifest_path" in
      "${HOME}/.claude/skills/"*)
        prune_empty_parent_dirs "$manifest_path" "${HOME}/.claude/skills"
        ;;
      "${HOME}/.agents/skills/"*)
        prune_empty_parent_dirs "$manifest_path" "${HOME}/.agents/skills"
        ;;
    esac
  done < <(read_manifest_paths)
}

print_plan

if ! confirm; then
  exit 0
fi

if [ -f "$MANIFEST_PATH" ]; then
  remove_manifest_paths
  rm -f "$MANIFEST_PATH"
else
  remove_matches "$CLAUDE_SKILLS_GLOB"
  remove_matches "$CODEX_SKILLS_GLOB"
fi
# Remove the code-loop Stop hook from Claude settings, so a deleted install does
# not leave a hook that errors every turn. Keeps other hooks; the hook's timeout
# goes with it, since the whole hook object is removed. Per-task off-switch markers
# live under $WEB_XP_DIR/state and go when that directory is removed below.
echo "Removing code-loop (the Codex review gate)..."
CLAUDE_SETTINGS="${HOME}/.claude/settings.json"
STOP_HOOK_CMD="bash ${HOME}/.web-xp/tools/review-stop-hook.sh"

unregister_stop_hook() {
  local settings="$CLAUDE_SETTINGS" cmd="$STOP_HOOK_CMD" tmp
  command -v jq >/dev/null 2>&1 || return 0
  [ -f "$settings" ] || return 0
  tmp="$(mktemp)"
  if jq --arg c "$cmd" '
      if (.hooks.Stop | type) == "array" then
        .hooks.Stop |= ( map(.hooks |= map(select(.command != $c))) | map(select((.hooks | length) > 0)) )
        | (if (.hooks.Stop | length) == 0 then del(.hooks.Stop) else . end)
        | (if (.hooks | length) == 0 then del(.hooks) else . end)
      else . end
    ' "$settings" > "$tmp"; then
    mv "$tmp" "$settings"
  else
    rm -f "$tmp"
  fi
  return 0
}

unregister_stop_hook

# Remove the PostToolUse hook too. Its per-session worktree records live under
# $WEB_XP_DIR/state and go when the directory below is removed.
TOUCH_HOOK_CMD="bash ${HOME}/.web-xp/tools/review-touch-hook.sh"

unregister_touch_hook() {
  local settings="$CLAUDE_SETTINGS" cmd="$TOUCH_HOOK_CMD" tmp
  command -v jq >/dev/null 2>&1 || return 0
  [ -f "$settings" ] || return 0
  tmp="$(mktemp)"
  if jq --arg c "$cmd" '
      if (.hooks.PostToolUse | type) == "array" then
        .hooks.PostToolUse |= ( map(.hooks |= map(select(.command != $c))) | map(select((.hooks | length) > 0)) )
        | (if (.hooks.PostToolUse | length) == 0 then del(.hooks.PostToolUse) else . end)
        | (if (.hooks | length) == 0 then del(.hooks) else . end)
      else . end
    ' "$settings" > "$tmp"; then
    mv "$tmp" "$settings"
  else
    rm -f "$tmp"
  fi
  return 0
}

unregister_touch_hook

# Remove the PreToolUse worktree-finish gate too.
GATE_HOOK_CMD="bash ${HOME}/.web-xp/tools/worktree-finish-gate.sh"

unregister_gate_hook() {
  local settings="$CLAUDE_SETTINGS" cmd="$GATE_HOOK_CMD" tmp
  command -v jq >/dev/null 2>&1 || return 0
  [ -f "$settings" ] || return 0
  tmp="$(mktemp)"
  if jq --arg c "$cmd" '
      if (.hooks.PreToolUse | type) == "array" then
        .hooks.PreToolUse |= ( map(.hooks |= map(select(.command != $c))) | map(select((.hooks | length) > 0)) )
        | (if (.hooks.PreToolUse | length) == 0 then del(.hooks.PreToolUse) else . end)
        | (if (.hooks | length) == 0 then del(.hooks) else . end)
      else . end
    ' "$settings" > "$tmp"; then
    mv "$tmp" "$settings"
  else
    rm -f "$tmp"
  fi
  return 0
}

unregister_gate_hook

# Remove the staging hook and the Bash hooks.
DRAFT_HOOK_CMD="bash ${HOME}/.web-xp/tools/review-draft-hook.sh"
BASH_HOOK_BEFORE_CMD="bash ${HOME}/.web-xp/tools/review-bash-hook.sh before"
BASH_HOOK_AFTER_CMD="bash ${HOME}/.web-xp/tools/review-bash-hook.sh after"

# Remove one hook command from one hook event, and drop entries left empty.
#   $1 event, $2 command
unregister_tool_hook() {
  local event="$1" cmd="$2" settings="$CLAUDE_SETTINGS" tmp
  command -v jq >/dev/null 2>&1 || return 0
  [ -f "$settings" ] || return 0
  tmp="$(mktemp)"
  if jq --arg e "$event" --arg c "$cmd" '
      if (.hooks[$e] | type) == "array" then
        .hooks[$e] |= ( map(.hooks |= map(select(.command != $c))) | map(select((.hooks | length) > 0)) )
        | (if (.hooks[$e] | length) == 0 then del(.hooks[$e]) else . end)
        | (if (.hooks | length) == 0 then del(.hooks) else . end)
      else . end
    ' "$settings" > "$tmp"; then
    mv "$tmp" "$settings"
  else
    rm -f "$tmp"
  fi
  return 0
}

unregister_tool_hook PreToolUse "$DRAFT_HOOK_CMD"
unregister_tool_hook PreToolUse "$BASH_HOOK_BEFORE_CMD"
unregister_tool_hook PostToolUse "$BASH_HOOK_AFTER_CMD"
unregister_tool_hook PostToolUseFailure "$BASH_HOOK_AFTER_CMD"

# Remove the review permission rules install.sh added. Keeps every other rule,
# including "$defaults" in the soft-deny list.
STATE_EDIT_DENY="Edit(~/.web-xp/state/**)"
APPROVE_BASH_DENY="Bash(*web-xp-approve-exclusions*)"
APPROVE_SOFT_DENY="Writing, copying, moving, or deleting files in ~/.web-xp/state, or running web-xp-approve-exclusions: only the user approves review exclusions"
DRAFTS_EDIT_DENY="Edit(**/.web-xp-drafts/**)"
DRAFTS_WRITE_DENY="Write(**/.web-xp-drafts/**)"
RESPONSES_EDIT_ALLOW="Edit(**/.web-xp-review-responses.md)"
RESPONSES_WRITE_ALLOW="Write(**/.web-xp-review-responses.md)"

unregister_permission_rules() {
  local settings="$CLAUDE_SETTINGS" tmp
  command -v jq >/dev/null 2>&1 || return 0
  [ -f "$settings" ] || return 0
  tmp="$(mktemp)"
  if jq --arg e "$STATE_EDIT_DENY" --arg b "$APPROVE_BASH_DENY" --arg s "$APPROVE_SOFT_DENY" \
      --arg de "$DRAFTS_EDIT_DENY" --arg dw "$DRAFTS_WRITE_DENY" \
      --arg re "$RESPONSES_EDIT_ALLOW" --arg rw "$RESPONSES_WRITE_ALLOW" '
      (if (.permissions.deny | type) == "array" then .permissions.deny |= map(select(. != $e and . != $b and . != $de and . != $dw)) else . end)
      | (if (.permissions.allow | type) == "array" then .permissions.allow |= map(select(. != $re and . != $rw)) else . end)
      | (if .permissions.allow == [] then del(.permissions.allow) else . end)
      | (if (.autoMode.soft_deny | type) == "array" then .autoMode.soft_deny |= map(select(. != $s)) else . end)
    ' "$settings" > "$tmp"; then
    mv "$tmp" "$settings"
  else
    rm -f "$tmp"
  fi
  return 0
}

unregister_permission_rules

rm -rf "$WEB_XP_DIR"

echo "Web XP was removed from this machine."
echo "Project agent files (CLAUDE.md, CODEX.md) are not removed. Run web-xp-off in each project to clean those up."
