#!/usr/bin/env bats
#
# Wiring for review before the user sees the change: web-xp-on's .gitignore
# lines, install and uninstall of the hooks, and the Stop hook's handling of
# changes the staged-drafts loop already reviewed.

load 'drafts_helper'

@test "web-xp-on adds the review's working files to .gitignore once" {
  cd "$TMP"
  printf 'node_modules/' > .gitignore
  run bash "$REPO_ROOT/bin/web-xp-on"
  [ "$status" -eq 0 ]
  run bash "$REPO_ROOT/bin/web-xp-on"
  [ "$(grep -cx '.web-xp-drafts/' .gitignore)" -eq 1 ]
  [ "$(grep -cx '.web-xp-review-responses.md' .gitignore)" -eq 1 ]
  [ "$(grep -cx 'node_modules/' .gitignore)" -eq 1 ]
}

@test "install registers the staging hook with onFailure block, so a timed-out or failed hook blocks the call" {
  mkdir -p "$HOME/.web-xp/tools"
  : > "$HOME/.web-xp/tools/review-draft-hook.sh"
  env WEB_XP_MANIFEST_PATH="$TMP/manifest.txt" bash "$REPO_ROOT/bin/install.sh" >/dev/null
  env WEB_XP_MANIFEST_PATH="$TMP/manifest.txt" bash "$REPO_ROOT/bin/install.sh" >/dev/null
  jq -e --arg c "bash $HOME/.web-xp/tools/review-draft-hook.sh" '
    [.hooks.PreToolUse[] | select(.hooks[].command == $c)]
    | length == 1 and .[0].matcher == "Edit|Write|MultiEdit|NotebookEdit"
      and .[0].hooks[0].onFailure == "block" and .[0].hooks[0].timeout == 600' "$HOME/.claude/settings.json"
}

@test "install registers the Bash hooks before and after each command" {
  mkdir -p "$HOME/.web-xp/tools"
  : > "$HOME/.web-xp/tools/review-bash-hook.sh"
  env WEB_XP_MANIFEST_PATH="$TMP/manifest.txt" bash "$REPO_ROOT/bin/install.sh" >/dev/null
  s="$HOME/.claude/settings.json"
  cmd="bash $HOME/.web-xp/tools/review-bash-hook.sh"
  jq -e --arg c "$cmd before" '[.hooks.PreToolUse[] | select(.matcher == "Bash" and .hooks[0].command == $c)] | length == 1' "$s"
  jq -e --arg c "$cmd after" '[.hooks.PostToolUse[] | select(.matcher == "Bash" and .hooks[0].command == $c)] | length == 1' "$s"
  jq -e --arg c "$cmd after" '[.hooks.PostToolUseFailure[] | select(.matcher == "Bash" and .hooks[0].command == $c)] | length == 1' "$s"
}

@test "uninstall removes the staging and Bash hooks" {
  mkdir -p "$HOME/.web-xp/tools" "$HOME/.web-xp/bin"
  : > "$HOME/.web-xp/tools/review-draft-hook.sh"
  : > "$HOME/.web-xp/tools/review-bash-hook.sh"
  env WEB_XP_MANIFEST_PATH="$TMP/manifest.txt" bash "$REPO_ROOT/bin/install.sh" >/dev/null
  # uninstall deletes the install it runs from, so run a copy.
  cp "$REPO_ROOT/bin/uninstall.sh" "$HOME/.web-xp/bin/uninstall.sh"
  : > "$HOME/skill.md"
  printf '# web-xp-manifest-v1\n%s\n' "$HOME/skill.md" > "$HOME/.web-xp/web-xp-manifest.txt"
  printf 'y\n' | env WEB_XP_MANIFEST_PATH="$HOME/.web-xp/web-xp-manifest.txt" \
    bash "$HOME/.web-xp/bin/uninstall.sh" >/dev/null
  run jq '[.. | .command? // empty | select(test("review-(draft|bash)-hook"))] | length' "$HOME/.claude/settings.json"
  [ "$output" = "0" ]
}

@test "the Stop hook does not review again changes the loop already reviewed" {
  stage_edit css/a.css red blue
  review
  cp "$P/.web-xp-drafts/staged/css/a.css" "$P/css/a.css"
  echo "$P" > "$WEB_XP_STATE_DIR/s1.wt"
  before="$(codex_calls)"
  run env PATH="$TMP/bin:$PATH" TMP_DIR="$TMP" bash "$STOP_HOOK" <<< '{"session_id":"s1"}'
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ "$(codex_calls)" -eq "$before" ]
}

@test "the Stop hook reviews a change that differs from the reviewed drafts" {
  stage_edit css/a.css red blue
  review
  printf '.price {\n  color: pink;\n}\n' > "$P/css/a.css"
  echo "$P" > "$WEB_XP_STATE_DIR/s1.wt"
  before="$(codex_calls)"
  run env PATH="$TMP/bin:$PATH" TMP_DIR="$TMP" WEB_XP_CG="$HOME/.web-xp/code-guidelines.md" bash "$STOP_HOOK" <<< '{"session_id":"s1"}'
  [ "$status" -eq 0 ]
  [ "$(codex_calls)" -gt "$before" ]
}
