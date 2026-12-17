#!/usr/bin/env bats
#
# The hooks target the worktree a session is editing, found from a per-session
# record written by the PostToolUse hook, not the directory the session was
# launched in.

load 'test_helper'

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  TOUCH_HOOK="$REPO_ROOT/tools/review-touch-hook.sh"
  STOP_HOOK="$REPO_ROOT/tools/review-stop-hook.sh"
  # Resolve symlinks (macOS /var -> /private/var) so paths match what
  # `git rev-parse --show-toplevel` records.
  TMP="$(cd "$(mktemp -d)" && pwd -P)"
  STATE="$TMP/state"; mkdir -p "$STATE"
  # A stub codex so the Stop hook's `command -v codex` gate passes. code-loop.sh
  # runs it; the empty stub makes the run return nothing, which the hook treats as
  # "review did not complete" and blocks — the stop-hook tests below rely on that.
  BIN="$TMP/bin"; mkdir -p "$BIN"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$BIN/codex"; chmod +x "$BIN/codex"
  # A HOME holding the standard file the Stop hook checks for.
  HOME_DIR="$TMP/home"; mkdir -p "$HOME_DIR/.web-xp"; : > "$HOME_DIR/.web-xp/code-guidelines.md"
}

teardown() {
  rm -rf "$TMP"
}

# A git repo on main with one committed app file and a CLAUDE.md marker.
make_repo() {
  local d="$1"; mkdir -p "$d"
  (
    cd "$d"
    git init -q
    git symbolic-ref HEAD refs/heads/main
    : > CLAUDE.md
    printf 'const a = 1;\n' > a.js
    git -c user.email=t@t -c user.name=t add -A
    git -c user.email=t@t -c user.name=t commit -qm base
  )
}

touch_hook() {
  # $1 json on stdin
  printf '%s' "$1" | env WEB_XP_STATE_DIR="$STATE" bash "$TOUCH_HOOK"
}

@test "touch hook records the worktree of the edited file for the session" {
  make_repo "$TMP/proj"
  touch_hook '{"session_id":"s1","tool_name":"Edit","tool_input":{"file_path":"'"$TMP/proj/a.js"'"}}'
  [ "$(cat "$STATE/s1.wt")" = "$TMP/proj" ]
}

@test "touch hook ignores a non-edit tool" {
  make_repo "$TMP/proj"
  touch_hook '{"session_id":"s1","tool_name":"Bash","tool_input":{"command":"ls"}}'
  [ ! -f "$STATE/s1.wt" ]
}

@test "touch hook records the feature worktree, not the main checkout" {
  make_repo "$TMP/main"
  git -C "$TMP/main" worktree add -q -b feat "$TMP/feat"
  touch_hook '{"session_id":"s1","tool_name":"Write","tool_input":{"file_path":"'"$TMP/feat/a.js"'"}}'
  [ "$(cat "$STATE/s1.wt")" = "$TMP/feat" ]
}

@test "concurrent sessions keep separate worktree records" {
  make_repo "$TMP/main"
  git -C "$TMP/main" worktree add -q -b feat "$TMP/feat"
  touch_hook '{"session_id":"sA","tool_name":"Edit","tool_input":{"file_path":"'"$TMP/main/a.js"'"}}'
  touch_hook '{"session_id":"sB","tool_name":"Edit","tool_input":{"file_path":"'"$TMP/feat/a.js"'"}}'
  [ "$(cat "$STATE/sA.wt")" = "$TMP/main" ]
  [ "$(cat "$STATE/sB.wt")" = "$TMP/feat" ]
}

@test "stop hook blocks on the session's unreviewed worktree and names it" {
  make_repo "$TMP/main"
  git -C "$TMP/main" worktree add -q -b feat "$TMP/feat"
  printf 'const b = 2;\n' >> "$TMP/feat/a.js"   # uncommitted change in the feature WT
  echo "$TMP/feat" > "$STATE/s1.wt"

  run env HOME="$HOME_DIR" PATH="$BIN:$PATH" WEB_XP_STATE_DIR="$STATE" \
    bash "$STOP_HOOK" <<< '{"session_id":"s1","cwd":"'"$TMP/main"'"}'
  [ "$status" -eq 0 ]
  echo "$output" | jq -e '.decision == "block"' >/dev/null
  echo "$output" | grep -qF "$TMP/feat"
}

@test "stop hook ignores on-disk review state and re-runs the review" {
  make_repo "$TMP/main"
  git -C "$TMP/main" worktree add -q -b feat "$TMP/feat"
  printf 'const b = 2;\n' >> "$TMP/feat/a.js"
  echo "$TMP/feat" > "$STATE/s1.wt"

  # Old-style "already reviewed" markers the agent could write itself. The hook no
  # longer reads them — it runs the review every turn — so they grant no free pass.
  (
    cd "$TMP/feat"
    gd="$(git rev-parse --git-dir)"
    h="$(bash "$REPO_ROOT/tools/review-diff.sh" | git hash-object --no-filters --stdin)"
    printf '%s\n' "$h" > "$gd/.web-xp-review-hash"
    printf '0\n' > "$gd/.web-xp-review-findings"
  )

  run env HOME="$HOME_DIR" PATH="$BIN:$PATH" WEB_XP_STATE_DIR="$STATE" \
    bash "$STOP_HOOK" <<< '{"session_id":"s1","cwd":"'"$TMP/main"'"}'
  [ "$status" -eq 0 ]
  echo "$output" | jq -e '.decision == "block"' >/dev/null
}

@test "the per-task off-switch exempts the task and lets the stop pass" {
  make_repo "$TMP/main"
  git -C "$TMP/main" worktree add -q -b feat "$TMP/feat"
  printf 'const b = 2;\n' >> "$TMP/feat/a.js"
  echo "$TMP/feat" > "$STATE/s1.wt"

  # Set the off-switch with review-task.sh, run from inside the task's worktree
  # (it keys the marker by `git rev-parse --show-toplevel`). The marker lives in
  # the state dir, outside the worktree, so the agent cannot set its own.
  ( cd "$TMP/feat" && env WEB_XP_STATE_DIR="$STATE" bash "$REPO_ROOT/tools/review-task.sh" off >/dev/null )

  run env HOME="$HOME_DIR" PATH="$BIN:$PATH" WEB_XP_STATE_DIR="$STATE" \
    bash "$STOP_HOOK" <<< '{"session_id":"s1","cwd":"'"$TMP/main"'"}'
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "stop hook allows when the session has no worktree record" {
  run env HOME="$HOME_DIR" PATH="$BIN:$PATH" WEB_XP_STATE_DIR="$STATE" \
    bash "$STOP_HOOK" <<< '{"session_id":"unknown","cwd":"'"$TMP"'"}'
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

# A codex stub that COMPLETES a review with one finding: the general pass's prompt
# names the JSON file to write and has no "verdict" key, so it gets one finding; the
# deferral and naming passes (their prompts carry "verdict") get []. So code-loop
# returns findings rather than failing, as the ask-user escape tests need (the empty
# setup stub makes the review fail instead).
#   $1 stub folder, $2 the trigger the finding carries (default "": a finding
#   Claude can fix)
make_findings_codex() {
  local dir="$1"; mkdir -p "$dir"
  cat > "$dir/codex" <<STUB
#!/usr/bin/env bash
prompt="\$*"
out="\$(printf '%s\n' "\$prompt" | grep -oE 'JSON array to [^ ]+' | head -1 | sed -E 's/^JSON array to //; s/[.;,]\$//')"
[ -n "\$out" ] || exit 0
case "\$prompt" in
  *verdict*) printf '%s' '[]' > "\$out" ;;
  *) printf '%s' '[{"file":"a.js","line":1,"rule":"Test rule","problem":"p","fix":"f","trigger":"${2:-}"}]' > "\$out" ;;
esac
exit 0
STUB
  chmod +x "$dir/codex"
}

@test "the ask-user marker ends the turn for a user decision and shows the labeled finding" {
  make_repo "$TMP/main"
  git -C "$TMP/main" worktree add -q -b feat "$TMP/feat"
  printf 'const b = 2;\n' >> "$TMP/feat/a.js"
  echo "$TMP/feat" > "$STATE/s1.wt"
  make_findings_codex "$TMP/askbin" "a buyer with two carts"

  gd="$(git -C "$TMP/feat" rev-parse --absolute-git-dir)"
  : > "$gd/.web-xp-review-ask-user"            # the agent's request to stop and ask

  run env HOME="$HOME_DIR" PATH="$TMP/askbin:$BIN:$PATH" WEB_XP_STATE_DIR="$STATE" \
    bash "$STOP_HOOK" <<< '{"session_id":"s1","cwd":"'"$TMP/main"'"}'
  [ "$status" -eq 0 ]
  echo "$output" | jq -e '.decision == null' >/dev/null    # stop allowed
  echo "$output" | jq -e '.systemMessage | test("\\[user decision\\] a.js:1")' >/dev/null
  [ ! -f "$gd/.web-xp-review-ask-user" ]       # marker consumed (one request per use)
  [ "$(cat "$gd/.web-xp-review-asks")" = "1" ] # escape counted
}

@test "the ask-user marker does not end the turn when no open finding is a user decision" {
  make_repo "$TMP/main"
  git -C "$TMP/main" worktree add -q -b feat "$TMP/feat"
  printf 'const b = 2;\n' >> "$TMP/feat/a.js"
  echo "$TMP/feat" > "$STATE/s1.wt"
  make_findings_codex "$TMP/askbin"

  gd="$(git -C "$TMP/feat" rev-parse --absolute-git-dir)"
  : > "$gd/.web-xp-review-ask-user"

  run env HOME="$HOME_DIR" PATH="$TMP/askbin:$BIN:$PATH" WEB_XP_STATE_DIR="$STATE" \
    bash "$STOP_HOOK" <<< '{"session_id":"s1","cwd":"'"$TMP/main"'"}'
  [ "$status" -eq 0 ]
  echo "$output" | jq -e '.decision == "block" and (.reason | test("did not end the turn"))' >/dev/null
  [ ! -f "$gd/.web-xp-review-ask-user" ]
}

@test "the Stop hook counts a round only when a finding comes back" {
  make_repo "$TMP/main"
  git -C "$TMP/main" worktree add -q -b feat "$TMP/feat"
  printf 'const b = 2;\n' >> "$TMP/feat/a.js"
  echo "$TMP/feat" > "$STATE/s1.wt"
  make_findings_codex "$TMP/askbin"
  gd="$(git -C "$TMP/feat" rev-parse --absolute-git-dir)"

  stop() {
    run env HOME="$HOME_DIR" PATH="$TMP/askbin:$BIN:$PATH" WEB_XP_STATE_DIR="$STATE" \
      bash "$STOP_HOOK" <<< '{"session_id":"s1","cwd":"'"$TMP/main"'"}'
  }
  # First run: every finding is new, so the round does not count.
  stop
  echo "$output" | jq -e '.decision == "block" and (.reason | test("fix: f"))' >/dev/null
  [ ! -f "$gd/.web-xp-review-blocks" ]
  # The last run had a different finding: this run's finding is new again.
  printf '[{"file":"a.js","line":1,"rule":"Other rule","problem":"q","fix":"g","trigger":""}]' > "$gd/.web-xp-review-findings.json"
  stop
  [ ! -f "$gd/.web-xp-review-blocks" ]
  # The same finding comes back three times: rounds one, two, three.
  stop
  [ "$(cat "$gd/.web-xp-review-blocks")" = "1" ]
  stop
  [ "$(cat "$gd/.web-xp-review-blocks")" = "2" ]
  echo "$output" | jq -e '.decision == "block"' >/dev/null
  stop
  [ "$(cat "$gd/.web-xp-review-blocks")" = "3" ]
  echo "$output" | jq -e '.decision == null and (.systemMessage | test("round limit") and test("\\[not fixed by Claude\\]"))' >/dev/null
}

@test "a completed review with findings and no marker still blocks" {
  make_repo "$TMP/main"
  git -C "$TMP/main" worktree add -q -b feat "$TMP/feat"
  printf 'const b = 2;\n' >> "$TMP/feat/a.js"
  echo "$TMP/feat" > "$STATE/s1.wt"
  make_findings_codex "$TMP/askbin"

  run env HOME="$HOME_DIR" PATH="$TMP/askbin:$BIN:$PATH" WEB_XP_STATE_DIR="$STATE" \
    bash "$STOP_HOOK" <<< '{"session_id":"s1","cwd":"'"$TMP/main"'"}'
  [ "$status" -eq 0 ]
  echo "$output" | jq -e '.decision == "block"' >/dev/null
}

@test "install registers the PostToolUse touch hook with an edit matcher" {
  TMP_HOME="$TMP/installhome"
  mkdir -p "$TMP_HOME/.web-xp/tools"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$TMP_HOME/.web-xp/tools/review-stop-hook.sh"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$TMP_HOME/.web-xp/tools/review-touch-hook.sh"
  run env HOME="$TMP_HOME" WEB_XP_MANIFEST_PATH="$TMP_HOME/web-xp-manifest.txt" bash "$REPO_ROOT/bin/install.sh"
  [ "$status" -eq 0 ]
  cmd="bash $TMP_HOME/.web-xp/tools/review-touch-hook.sh"
  run jq -e --arg c "$cmd" '[.hooks.PostToolUse[]?.hooks[]?.command] | index($c) != null' "$TMP_HOME/.claude/settings.json"
  [ "$status" -eq 0 ]
  run jq -r '.hooks.PostToolUse[0].matcher' "$TMP_HOME/.claude/settings.json"
  [ "$output" = "Edit|Write|MultiEdit|NotebookEdit" ]
}

# --- only a turn that wrote app code is reviewed ---

# Run the Stop hook for session s1 and one turn.
#   $1 prompt id
stop_turn() {
  run env HOME="$HOME_DIR" PATH="$BIN:$PATH" WEB_XP_STATE_DIR="$STATE" \
    bash "$STOP_HOOK" <<< '{"session_id":"s1","prompt_id":"'"$1"'"}'
}

@test "a turn that wrote app code is reviewed; a later turn that wrote none is not" {
  make_repo "$TMP/proj"
  printf 'const b = 2;\n' >> "$TMP/proj/a.js"
  touch_hook '{"session_id":"s1","prompt_id":"p1","tool_name":"Edit","tool_input":{"file_path":"'"$TMP/proj/a.js"'"}}'
  stop_turn p1
  echo "$output" | jq -e '.decision == "block"' >/dev/null
  # Claude tries to end the same turn again: still reviewed.
  stop_turn p1
  echo "$output" | jq -e '.decision == "block"' >/dev/null
  # The user's next message is a question. The change is still uncommitted.
  stop_turn p2
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  # Another edit in the same worktree: that turn is reviewed.
  touch_hook '{"session_id":"s1","prompt_id":"p3","tool_name":"Edit","tool_input":{"file_path":"'"$TMP/proj/a.js"'"}}'
  stop_turn p3
  echo "$output" | jq -e '.decision == "block"' >/dev/null
}

@test "a turn that edited only a document is not reviewed" {
  make_repo "$TMP/proj"
  printf 'const b = 2;\n' >> "$TMP/proj/a.js"
  touch_hook '{"session_id":"s1","prompt_id":"p1","tool_name":"Edit","tool_input":{"file_path":"'"$TMP/proj/CLAUDE.md"'"}}'
  [ "$(cat "$STATE/s1.wt")" = "$TMP/proj" ]
  stop_turn p1
  [ -z "$output" ]
}

@test "one turn that writes code in two worktrees has a record for each" {
  make_repo "$TMP/main"
  git -C "$TMP/main" worktree add -q -b feat "$TMP/feat"
  touch_hook '{"session_id":"s1","prompt_id":"p1","tool_name":"Edit","tool_input":{"file_path":"'"$TMP/main/a.js"'"}}'
  touch_hook '{"session_id":"s1","prompt_id":"p1","tool_name":"Edit","tool_input":{"file_path":"'"$TMP/feat/a.js"'"}}'
  grep -Fxq "p1 $TMP/main" "$STATE/s1.wrote"
  grep -Fxq "p1 $TMP/feat" "$STATE/s1.wrote"
}
