#!/usr/bin/env bats
#
# The finish command and the PreToolUse worktree-finish gate.

load 'test_helper'

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  FINISH="$REPO_ROOT/tools/finish.sh"
  GATE="$REPO_ROOT/tools/worktree-finish-gate.sh"
  TMP="$(cd "$(mktemp -d)" && pwd -P)"
}

teardown() { rm -rf "$TMP"; }

# A git repo on `main` with one commit.
make_main() {
  local d="$1"; mkdir -p "$d"
  git -C "$d" init -q
  git -C "$d" symbolic-ref HEAD refs/heads/main
  printf 'a\n' > "$d/a.txt"
  git -C "$d" -c user.email=t@t -c user.name=t add -A
  git -C "$d" -c user.email=t@t -c user.name=t commit -qm base
}

commit() { git -C "$1" -c user.email=t@t -c user.name=t commit -qam "$2"; }

# Feed the gate a hook JSON for a file edit; prints its stderr, returns its status.
gate() {
  local f="$1" tool="${2:-Edit}"
  printf '{"tool_name":"%s","tool_input":{"file_path":"%s"}}' "$tool" "$f" | bash "$GATE"
}

# A shipped, stale feature worktree: branch merged into main, then main moved on.
make_shipped() {
  make_main "$TMP/main"
  git -C "$TMP/main" worktree add -q -b feat "$TMP/feat"
  printf 'b\n' >> "$TMP/feat/a.txt"; commit "$TMP/feat" b
  git -C "$TMP/main" merge -q --ff-only feat
  printf 'c\n' >> "$TMP/main/a.txt"; commit "$TMP/main" c
}

@test "gate blocks an edit in a shipped, stale worktree" {
  make_shipped
  run gate "$TMP/feat/a.txt"
  [ "$status" -eq 2 ]
  echo "$output" | grep -qi "finished"
}

@test "gate allows an edit on an in-progress branch (has commits main lacks)" {
  make_main "$TMP/main"
  git -C "$TMP/main" worktree add -q -b feat "$TMP/feat"
  printf 'b\n' >> "$TMP/feat/a.txt"; commit "$TMP/feat" b
  run gate "$TMP/feat/a.txt"
  [ "$status" -eq 0 ]
}

@test "gate allows an edit on a fresh branch at main's tip" {
  make_main "$TMP/main"
  git -C "$TMP/main" worktree add -q -b feat "$TMP/feat"
  run gate "$TMP/feat/a.txt"
  [ "$status" -eq 0 ]
}

@test "gate blocks an edit on the default branch itself" {
  make_main "$TMP/main"
  run gate "$TMP/main/a.txt"
  [ "$status" -eq 2 ]
  echo "$output" | grep -qi "default branch"
}

@test "gate allows an edit outside any git repo" {
  printf 'x\n' > "$TMP/loose.txt"
  run gate "$TMP/loose.txt"
  [ "$status" -eq 0 ]
}

@test "gate allows a non-edit tool even in a shipped worktree" {
  make_shipped
  run gate "$TMP/feat/a.txt" Bash
  [ "$status" -eq 0 ]
}

@test "finish integrates the branch, removes the worktree, deletes the branch" {
  make_main "$TMP/main"
  git -C "$TMP/main" worktree add -q -b feat "$TMP/feat"
  printf 'b\n' >> "$TMP/feat/a.txt"; commit "$TMP/feat" b

  run bash "$FINISH" "$TMP/feat"
  [ "$status" -eq 0 ]
  [ ! -d "$TMP/feat" ]
  ! git -C "$TMP/main" show-ref --verify --quiet refs/heads/feat
  git -C "$TMP/main" log --oneline | grep -q "b"
}

@test "finish refuses a worktree with uncommitted changes" {
  make_main "$TMP/main"
  git -C "$TMP/main" worktree add -q -b feat "$TMP/feat"
  printf 'b\n' >> "$TMP/feat/a.txt"; commit "$TMP/feat" b
  printf 'dirty\n' >> "$TMP/feat/a.txt"

  run bash "$FINISH" "$TMP/feat"
  [ "$status" -eq 2 ]
  [ -d "$TMP/feat" ]
  echo "$output" | grep -qi "uncommitted"
}

@test "install registers the PreToolUse worktree-finish hook with an edit matcher" {
  TMP_HOME="$TMP/installhome"
  mkdir -p "$TMP_HOME/.web-xp/tools"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$TMP_HOME/.web-xp/tools/review-stop-hook.sh"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$TMP_HOME/.web-xp/tools/review-touch-hook.sh"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$TMP_HOME/.web-xp/tools/worktree-finish-gate.sh"
  run env HOME="$TMP_HOME" WEB_XP_MANIFEST_PATH="$TMP_HOME/web-xp-manifest.txt" bash "$REPO_ROOT/bin/install.sh"
  [ "$status" -eq 0 ]
  cmd="bash $TMP_HOME/.web-xp/tools/worktree-finish-gate.sh"
  run jq -e --arg c "$cmd" '[.hooks.PreToolUse[]?.hooks[]?.command] | index($c) != null' "$TMP_HOME/.claude/settings.json"
  [ "$status" -eq 0 ]
  run jq -r '.hooks.PreToolUse[0].matcher' "$TMP_HOME/.claude/settings.json"
  [ "$output" = "Edit|Write|MultiEdit|NotebookEdit" ]
}
