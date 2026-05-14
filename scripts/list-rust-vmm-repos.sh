#!/usr/bin/env bash
# Enumerate rust-vmm org repos with at least $MIN_STARS stars.
# Output is JSON suitable for pasting into repos.json (the operator should
# review and copy the matching block in).
#
# Usage:
#   scripts/list-rust-vmm-repos.sh [--org ORG] [--stars N]
#
# Defaults: org = rust-vmm, stars = 50

set -euo pipefail

ORG="rust-vmm"
MIN_STARS=50

while [[ $# -gt 0 ]]; do
  case "$1" in
    --org)   ORG="$2";       shift 2 ;;
    --stars) MIN_STARS="$2"; shift 2 ;;
    -h|--help) sed -n '2,11p' "$0"; exit 0 ;;
    *) echo "Unknown arg: $1" >&2; exit 2 ;;
  esac
done

if ! gh auth status >/dev/null 2>&1; then
  echo "gh is not authenticated. Run 'gh auth login' first." >&2
  exit 1
fi

gh api "orgs/$ORG/repos?per_page=100" --paginate \
  --jq --argjson min "$MIN_STARS" '
    .[]
    | select(.stargazers_count >= $min)
    | {repo: .full_name, name: ("'"$ORG"'-" + .name), stars: .stargazers_count}
  ' \
  | jq -s 'sort_by(-.stars) | .[] | {repo, name}'
