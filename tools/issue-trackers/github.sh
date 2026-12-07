#!/usr/bin/env bash
#
# github.sh — print a GitHub issue for the code-loop's deferral pass.
#
# Usage: github.sh <#N | N | https://github.com/OWNER/REPO/issues/N>
# Prints the title, state, and body. Exits non-zero, printing nothing, when the
# reference is not a GitHub issue or the issue cannot be fetched. A bare number
# is looked up in the repository of the current directory.
#
set -euo pipefail

ref="${1:-}"
[[ "$ref" =~ ^#?[0-9]+$ || "$ref" =~ ^https://github\.com/[^/]+/[^/]+/issues/[0-9]+$ ]] || exit 1
command -v gh >/dev/null 2>&1 || exit 1

gh issue view "${ref#\#}" --json title,state,body \
  -q '"Title: \(.title)\nState: \(.state)\n\(.body)"' 2>/dev/null
