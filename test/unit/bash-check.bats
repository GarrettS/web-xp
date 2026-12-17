#!/usr/bin/env bats
#
# The Bash change check (review-bash-hook.sh): it reports a Bash command that
# changed uncommitted app code outside the review.

load 'drafts_helper'

# Run the Bash hook in one mode with a call id and a command.
#   $1 before|after, $2 tool_use_id, $3 command, $4 cwd (default the repo)
bash_hook() {
  local input
  input="$(jq -cn --arg id "$2" --arg c "$3" --arg d "${4:-$P}" \
    '{session_id: "s1", prompt_id: "p1", tool_name: "Bash", tool_use_id: $id, cwd: $d, tool_input: {command: $c}}')"
  run env PATH="$TMP/bin:$PATH" bash "$BASH_HOOK" "$1" <<< "$input"
}

@test "a command that changes in-scope uncommitted code is reported to Claude and the user" {
  bash_hook before toolu_1 "edit js/a.js"
  printf 'const a = 2;\n' > "$P/js/a.js"
  bash_hook after toolu_1 "edit js/a.js"
  [ "$status" -eq 0 ]
  echo "$output" | jq -e '.decision == "block" and (.reason | test("Codex has not reviewed")) and (.systemMessage | test("js/a.js"))' >/dev/null
  [ ! -d "$WEB_XP_STATE_DIR/bash-check/toolu_1" ]
}

@test "a command that changes no app code is not reported" {
  bash_hook before toolu_2 "ls"
  printf 'notes\n' > "$P/notes.md"
  bash_hook after toolu_2 "ls"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ ! -d "$WEB_XP_STATE_DIR/bash-check/toolu_2" ]
}

@test "git checkout moves HEAD and the files together and is not reported" {
  git -C "$P" checkout -qb other
  printf 'const a = 3;\n' > "$P/js/a.js"
  git_t -C "$P" commit -qam other
  git -C "$P" checkout -q feat
  bash_hook before toolu_3 "git checkout other"
  git -C "$P" checkout -q other
  bash_hook after toolu_3 "git checkout other"
  [ -z "$output" ]
}

@test "the worktree comes from the call's cwd" {
  bash_hook before toolu_4 "true" "$TMP"
  [ ! -d "$WEB_XP_STATE_DIR/bash-check/toolu_4" ]
  bash_hook before toolu_5 "true" "$P/js"
  [ "$(cat "$WEB_XP_STATE_DIR/bash-check/toolu_5/worktree")" = "$P" ]
}

@test "one run of the review script is not checked; a chained command is" {
  bash_hook before toolu_6 "bash $REPO_ROOT/tools/code-loop.sh --drafts \"$P\""
  [ ! -d "$WEB_XP_STATE_DIR/bash-check/toolu_6" ]
  bash_hook before toolu_7 "bash $REPO_ROOT/tools/code-loop.sh; echo x > js/a.js"
  assert_dir_exists "$WEB_XP_STATE_DIR/bash-check/toolu_7"
}

@test "snapshots are kept per call id" {
  bash_hook before toolu_8 "true"
  printf 'const a = 5;\n' > "$P/js/a.js"
  bash_hook before toolu_9 "true"
  bash_hook after toolu_9 "true"
  [ -z "$output" ]
  bash_hook after toolu_8 "true"
  echo "$output" | jq -e '.decision == "block"' >/dev/null
}

@test "a command that changes code records the write for the turn" {
  bash_hook before toolu_10 "edit js/a.js"
  printf 'const a = 2;\n' > "$P/js/a.js"
  bash_hook after toolu_10 "edit js/a.js"
  [ "$(cat "$WEB_XP_STATE_DIR/s1.wrote")" = "p1 $P" ]
}

@test "moving files without changing them is not reported or recorded" {
  bash_hook before toolu_11 "git mv"
  mkdir "$P/js/a"
  git -C "$P" mv js/a.js js/a/index.js
  mv "$P/css/a.css" "$P/css/b.css"
  bash_hook after toolu_11 "git mv"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ ! -f "$WEB_XP_STATE_DIR/s1.wrote" ]
}

@test "moving a file that has an uncommitted change is not reported" {
  printf 'const a = 2;\n' > "$P/js/a.js"
  bash_hook before toolu_12 "mv js/a.js js/b.js"
  mv "$P/js/a.js" "$P/js/b.js"
  bash_hook after toolu_12 "mv js/a.js js/b.js"
  [ -z "$output" ]
}

@test "moving a file and changing it is reported and recorded" {
  bash_hook before toolu_13 "mv and edit"
  git -C "$P" mv js/a.js js/b.js
  printf 'const b = 2;\n' >> "$P/js/b.js"
  bash_hook after toolu_13 "mv and edit"
  echo "$output" | jq -e '.decision == "block" and (.systemMessage | test("js/b.js"))' >/dev/null
  [ -f "$WEB_XP_STATE_DIR/s1.wrote" ]
}

@test "committing a change is not reported; deleting a file is" {
  printf 'const a = 2;\n' > "$P/js/a.js"
  bash_hook before toolu_14 "git commit"
  git_t -C "$P" commit -qam change
  bash_hook after toolu_14 "git commit"
  [ -z "$output" ]
  bash_hook before toolu_15 "rm js/a.js"
  rm "$P/js/a.js"
  bash_hook after toolu_15 "rm js/a.js"
  echo "$output" | jq -e '.decision == "block"' >/dev/null
}
