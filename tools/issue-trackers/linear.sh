#!/usr/bin/env bash
#
# linear.sh — print a Linear issue for the code-loop's deferral pass.
#
# Usage: linear.sh <TEAM-N>
# Prints the title, state, and description. Exits non-zero, printing nothing,
# when the reference is not a Linear key or the issue cannot be fetched.
#
# The API key comes from LINEAR_API_KEY, or else from the file named by
# LINEAR_API_KEY_FILE (default ~/.linear-token).
#
set -euo pipefail

ref="${1:-}"
[[ "$ref" =~ ^[A-Z][A-Z0-9]*-[0-9]+$ ]] || exit 1
command -v curl >/dev/null 2>&1 && command -v jq >/dev/null 2>&1 || exit 1

key="${LINEAR_API_KEY:-}"
if [ -z "$key" ]; then
  key="$(cat "${LINEAR_API_KEY_FILE:-$HOME/.linear-token}" 2>/dev/null)" || exit 1
fi
[ -n "$key" ] || exit 1

query='query($id: String!) { issue(id: $id) { identifier title state { name } description } }'
payload="$(jq -n --arg q "$query" --arg id "$ref" '{query: $q, variables: {id: $id}}')"
response="$(curl -sS --max-time 20 https://api.linear.app/graphql \
  -H "Authorization: ${key}" \
  -H 'Content-Type: application/json' \
  --data "$payload" 2>/dev/null)" || exit 1

printf '%s' "$response" | jq -er '.data.issue | select(. != null)
  | "Title: \(.identifier) \(.title)\nState: \(.state.name)\n\(.description // "")"'
