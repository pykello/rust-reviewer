#!/usr/bin/env bash
# Multi-repo PR/issue/discussion fetcher. Reads repos.json and writes per-repo
# JSONL under data/<name>.jsonl. Captures nine surfaces, all authors:
#   1. Inline review comments    — repos/{R}/pulls/comments
#   2. PR conversation comments  — repos/{R}/issues/comments     (PR URLs only)
#   3. PR review summaries       — repos/{R}/pulls/{n}/reviews   (per PR)
#   4. PR descriptions           — search/issues is:pr           (PR body)
#   5. Commit messages           — repos/{R}/commits
#   6. Issue bodies              — repos/{R}/issues              (non-PR only)
#   7. Issue comments            — repos/{R}/issues/comments     (issue URLs only)
#   8. Discussion bodies         — GraphQL repository.discussions (if enabled)
#   9. Discussion comments       — GraphQL repository.discussions.comments
#
# Bot accounts (user.type == "Bot") are excluded everywhere.
#
# Usage:
#   scripts/fetch.sh [--index PATH] [--repo OWNER/NAME] [--limit N] [--full]
#
# Defaults:
#   index = repos.json
#   limit = 1000000  (effectively unlimited; bounded by API caps, not the script)
#
# Behavior:
#   - First run (or --full) for a given repo: seeds up to $LIMIT per surface.
#   - Subsequent runs: per-(repo, kind) `since=<max created_at>` filter; for
#     summary/description, uses search API's `updated:>=<date>` / `created:>=<date>`.
#   - Search API caps results at 1000 internally; that bounds summary +
#     description surfaces regardless of $LIMIT.
#
# Output JSONL fields:
#   { number?, kind, path?, diff_hunk?, body, user, created_at, html_url }
#   kind ∈ inline | conversation | summary | description | commit
#        | issue_body | issue_comment | discussion_body | discussion_comment
#   path and diff_hunk are only present for kind == "inline".
#   number is the PR / issue / discussion number (absent for kind == "commit").

set -euo pipefail

INDEX="repos.json"
LIMIT_PER_SURFACE=1000000
TARGET_REPO=""
FULL=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --index) INDEX="$2";   shift 2 ;;
    --repo)  TARGET_REPO="$2"; shift 2 ;;
    --limit) LIMIT_PER_SURFACE="$2"; shift 2 ;;
    --full)  FULL=1; shift ;;
    -h|--help) sed -n '2,28p' "$0"; exit 0 ;;
    *) echo "Unknown arg: $1" >&2; exit 2 ;;
  esac
done

if ! gh auth status >/dev/null 2>&1; then
  echo "gh is not authenticated. Run 'gh auth login' first." >&2
  exit 1
fi

[[ -f "$INDEX" ]] || { echo "Index not found: $INDEX" >&2; exit 1; }

OUT=""  # set per repo in fetch_repo

max_created_at() {
  local kind=$1
  if [[ ! -s "$OUT" ]]; then echo ""; return; fi
  jq -rs --arg k "$kind" \
    'map(select(.kind == $k) | .created_at) | (max // "")' "$OUT"
}

append_bounded() {
  local filtered=$1 cur=$2 cap=$3
  [[ -z "$filtered" ]] && { echo "$cur"; return; }
  local n
  n=$(printf '%s\n' "$filtered" | wc -l | tr -d ' ')
  local remaining=$((cap - cur))
  if (( n > remaining )); then
    printf '%s\n' "$filtered" | head -n "$remaining" >> "$OUT"
    echo "$cap"
  else
    printf '%s\n' "$filtered" >> "$OUT"
    echo $((cur + n))
  fi
}

JQ_INLINE='
  .[]
  | select(.user.type != "Bot")
  | {
      number: (.pull_request_url | capture("/pulls/(?<n>[0-9]+)") | .n | tonumber),
      kind: "inline",
      path: .path, diff_hunk: .diff_hunk,
      body: .body, user: .user.login,
      created_at: .created_at, html_url: .html_url
    }
'

JQ_PR_CONVO='
  .[]
  | select(.user.type != "Bot")
  | select(.html_url | test("/pull/"))
  | {
      number: (.html_url | capture("/pull/(?<n>[0-9]+)") | .n | tonumber),
      kind: "conversation",
      body: .body, user: .user.login,
      created_at: .created_at, html_url: .html_url
    }
'

JQ_ISSUE_COMMENT='
  .[]
  | select(.user.type != "Bot")
  | select(.html_url | test("/issues/"))
  | {
      number: (.html_url | capture("/issues/(?<n>[0-9]+)") | .n | tonumber),
      kind: "issue_comment",
      body: .body, user: .user.login,
      created_at: .created_at, html_url: .html_url
    }
'

JQ_ISSUE_BODY='
  .[]
  | select(.user.type != "Bot")
  | select(.pull_request == null)
  | select(.body != null and (.body | length) > 0)
  | {
      number: .number,
      kind: "issue_body",
      body: .body, user: .user.login,
      created_at: .created_at, html_url: .html_url
    }
'

fetch_paged() {
  # Args: repo path-suffix jq-program kind
  local repo=$1 path=$2 jqp=$3 kind=$4
  local since
  since=$(max_created_at "$kind")
  local direction extra cap
  if [[ -n "$since" ]]; then
    direction="asc"; extra="&since=$since"; cap=999999999
    echo "  [$kind] incremental since $since..." >&2
  else
    direction="desc"; extra=""; cap=$LIMIT_PER_SURFACE
    echo "  [$kind] full seed (up to $cap)..." >&2
  fi
  local collected=0 page=1 per_page=100
  while [[ $collected -lt $cap ]]; do
    local batch rows filtered
    batch=$(gh api -H "Accept: application/vnd.github+json" \
      "repos/$repo/$path?per_page=$per_page&sort=created&direction=$direction&page=$page$extra" 2>/dev/null) || break
    rows=$(jq 'length' <<<"$batch")
    [[ "$rows" -eq 0 ]] && break
    filtered=$(jq -c "$jqp" <<<"$batch")
    collected=$(append_bounded "$filtered" "$collected" "$cap")
    [[ "$rows" -lt "$per_page" ]] && break
    page=$((page + 1))
  done
  echo "  [$kind] +$collected" >&2
}

fetch_summaries() {
  local repo=$1
  local since
  since=$(max_created_at "summary")

  local q="is:pr repo:$repo"
  if [[ -n "$since" ]]; then
    q="$q updated:>=${since:0:10}"
    echo "  [summary] incremental: PRs updated since ${since:0:10}..." >&2
  else
    echo "  [summary] full seed: all PRs (cap $LIMIT_PER_SURFACE; search API caps at 1000)..." >&2
  fi

  local pr_numbers
  pr_numbers=$(gh api --paginate -X GET 'search/issues' -f "q=$q" \
    --jq '.items[].number' 2>/dev/null \
    | awk -v n="$LIMIT_PER_SURFACE" 'NR<=n')

  local scanned=0 added=0
  for pr in $pr_numbers; do
    local reviews filtered
    reviews=$(gh api "repos/$repo/pulls/$pr/reviews?per_page=100" 2>/dev/null) || continue
    filtered=$(jq -c --argjson pr "$pr" '
      .[]
      | select(.user.type != "Bot")
      | select(.body != null and (.body | length) > 0)
      | {
          number: $pr,
          kind: "summary",
          body: .body, user: .user.login,
          created_at: .submitted_at, html_url: .html_url
        }
    ' <<<"$reviews")
    if [[ -n "$filtered" ]]; then
      local n
      n=$(printf '%s\n' "$filtered" | wc -l | tr -d ' ')
      printf '%s\n' "$filtered" >> "$OUT"
      added=$((added + n))
    fi
    scanned=$((scanned + 1))
  done
  echo "  [summary] scanned $scanned PRs, added $added review bodies" >&2
}

fetch_descriptions() {
  local repo=$1
  local since
  since=$(max_created_at "description")

  local q="is:pr repo:$repo"
  if [[ -n "$since" ]]; then
    q="$q created:>=${since:0:10}"
    echo "  [description] incremental: PRs created since ${since:0:10}..." >&2
  else
    echo "  [description] full seed: all PRs (cap $LIMIT_PER_SURFACE; search API caps at 1000)..." >&2
  fi

  local lines
  lines=$(gh api --paginate -X GET 'search/issues' -f "q=$q" \
    --jq '.items[]
          | select(.user.type != "Bot")
          | select(.body != null and (.body | length) > 0)
          | {
              number: .number,
              kind: "description",
              body: .body,
              user: .user.login,
              created_at: .created_at,
              html_url: .html_url
            }' 2>/dev/null \
    | awk -v n="$LIMIT_PER_SURFACE" 'NR<=n')
  if [[ -n "$lines" ]]; then
    local n
    n=$(printf '%s\n' "$lines" | wc -l | tr -d ' ')
    printf '%s\n' "$lines" >> "$OUT"
    echo "  [description] +$n" >&2
  else
    echo "  [description] +0" >&2
  fi
}

fetch_commits() {
  local repo=$1
  local since
  since=$(max_created_at "commit")
  local cap=$LIMIT_PER_SURFACE
  local extra=""
  if [[ -n "$since" ]]; then
    extra="&since=$since"; cap=999999999
    echo "  [commit] incremental since $since..." >&2
  else
    echo "  [commit] full seed (cap $LIMIT_PER_SURFACE)..." >&2
  fi

  local collected=0 page=1 per_page=100
  while [[ $collected -lt $cap ]]; do
    local batch rows filtered
    batch=$(gh api -H "Accept: application/vnd.github+json" \
      "repos/$repo/commits?per_page=$per_page&page=$page$extra" 2>/dev/null) || break
    rows=$(jq 'length' <<<"$batch")
    [[ "$rows" -eq 0 ]] && break
    filtered=$(jq -c '
      .[]
      | select(.author == null or .author.type != "Bot")
      | select(.commit.message != null and (.commit.message | length) > 0)
      | {
          kind: "commit",
          body: .commit.message,
          user: (.author.login // .commit.author.name),
          created_at: .commit.author.date,
          html_url: .html_url
        }
    ' <<<"$batch")
    collected=$(append_bounded "$filtered" "$collected" "$cap")
    [[ "$rows" -lt "$per_page" ]] && break
    page=$((page + 1))
  done
  echo "  [commit] +$collected" >&2
}

fetch_issue_bodies() {
  local repo=$1
  local since
  since=$(max_created_at "issue_body")
  local direction extra cap
  if [[ -n "$since" ]]; then
    direction="asc"; extra="&since=$since"; cap=999999999
    echo "  [issue_body] incremental since $since..." >&2
  else
    direction="desc"; extra=""; cap=$LIMIT_PER_SURFACE
    echo "  [issue_body] full seed (up to $cap)..." >&2
  fi
  local collected=0 page=1 per_page=100
  while [[ $collected -lt $cap ]]; do
    local batch rows filtered
    batch=$(gh api -H "Accept: application/vnd.github+json" \
      "repos/$repo/issues?state=all&per_page=$per_page&sort=created&direction=$direction&page=$page$extra" 2>/dev/null) || break
    rows=$(jq 'length' <<<"$batch")
    [[ "$rows" -eq 0 ]] && break
    filtered=$(jq -c "$JQ_ISSUE_BODY" <<<"$batch")
    collected=$(append_bounded "$filtered" "$collected" "$cap")
    [[ "$rows" -lt "$per_page" ]] && break
    page=$((page + 1))
  done
  echo "  [issue_body] +$collected" >&2
}

fetch_discussions() {
  local repo=$1
  local owner="${repo%%/*}"
  local name="${repo##*/}"
  local since
  since=$(max_created_at "discussion_body")
  # GraphQL discussions don't support `since`; we pull newest first and stop
  # when we see a discussion older than `since`. Comments inherit the parent's
  # createdAt for incremental purposes — good enough.
  local cap_d=$LIMIT_PER_SURFACE
  if [[ -n "$since" ]]; then
    echo "  [discussion] incremental: walking from newest until older than $since..." >&2
  else
    echo "  [discussion] full seed (up to $cap_d discussions)..." >&2
  fi

  local query='query($owner: String!, $name: String!, $cursor: String) {
    repository(owner: $owner, name: $name) {
      hasDiscussionsEnabled
      discussions(first: 50, after: $cursor, orderBy: {field: CREATED_AT, direction: DESC}) {
        pageInfo { hasNextPage endCursor }
        nodes {
          number title body url createdAt
          author { login __typename }
          comments(first: 100) {
            nodes {
              body url createdAt
              author { login __typename }
              replies(first: 100) { nodes { body url createdAt author { login __typename } } }
            }
          }
        }
      }
    }
  }'

  local cursor="null"
  local stop=0
  local bodies=0 comments=0 discussions_seen=0
  while [[ "$stop" -eq 0 && "$discussions_seen" -lt "$cap_d" ]]; do
    local response
    if [[ "$cursor" == "null" ]]; then
      response=$(gh api graphql -F "owner=$owner" -F "name=$name" -f "query=$query" 2>/dev/null) || break
    else
      response=$(gh api graphql -F "owner=$owner" -F "name=$name" -F "cursor=$cursor" -f "query=$query" 2>/dev/null) || break
    fi
    # Some repos have discussions disabled — bail silently.
    local enabled
    enabled=$(jq -r '.data.repository.hasDiscussionsEnabled // false' <<<"$response")
    if [[ "$enabled" != "true" ]]; then
      echo "  [discussion] not enabled for $repo, skipping" >&2
      break
    fi

    local nodes_count
    nodes_count=$(jq '.data.repository.discussions.nodes | length' <<<"$response")
    [[ "$nodes_count" -eq 0 ]] && break

    # Body lines (the discussion itself).
    local body_lines
    body_lines=$(jq -c --arg since "$since" '
      .data.repository.discussions.nodes[]
      | select(.author != null and .author.__typename != "Bot")
      | select(.body != null and (.body | length) > 0)
      | select($since == "" or .createdAt > $since)
      | {
          number: .number,
          kind: "discussion_body",
          body: ((.title // "") + "\n\n" + .body),
          user: .author.login,
          created_at: .createdAt,
          html_url: .url
        }
    ' <<<"$response")
    if [[ -n "$body_lines" ]]; then
      local n
      n=$(printf '%s\n' "$body_lines" | wc -l | tr -d ' ')
      printf '%s\n' "$body_lines" >> "$OUT"
      bodies=$((bodies + n))
    fi

    # Comment lines (top-level + nested replies).
    local comment_lines
    comment_lines=$(jq -c --arg since "$since" '
      .data.repository.discussions.nodes[]
      | . as $d
      | (.comments.nodes[]?
          | . as $c
          | (
              ( $c
                | select(.author != null and .author.__typename != "Bot")
                | select(.body != null and (.body | length) > 0)
                | select($since == "" or .createdAt > $since)
                | {
                    number: $d.number,
                    kind: "discussion_comment",
                    body: .body,
                    user: .author.login,
                    created_at: .createdAt,
                    html_url: .url
                  }
              ),
              ( $c.replies.nodes[]?
                | select(.author != null and .author.__typename != "Bot")
                | select(.body != null and (.body | length) > 0)
                | select($since == "" or .createdAt > $since)
                | {
                    number: $d.number,
                    kind: "discussion_comment",
                    body: .body,
                    user: .author.login,
                    created_at: .createdAt,
                    html_url: .url
                  }
              )
            )
        )
    ' <<<"$response")
    if [[ -n "$comment_lines" ]]; then
      local n
      n=$(printf '%s\n' "$comment_lines" | wc -l | tr -d ' ')
      printf '%s\n' "$comment_lines" >> "$OUT"
      comments=$((comments + n))
    fi

    # If incremental and any discussion in this page is older than $since,
    # we've gone far enough.
    if [[ -n "$since" ]]; then
      local oldest_in_page
      oldest_in_page=$(jq -r '.data.repository.discussions.nodes | map(.createdAt) | min' <<<"$response")
      if [[ "$oldest_in_page" < "$since" || "$oldest_in_page" == "$since" ]]; then
        stop=1
      fi
    fi

    discussions_seen=$((discussions_seen + nodes_count))

    local has_next next_cursor
    has_next=$(jq -r '.data.repository.discussions.pageInfo.hasNextPage' <<<"$response")
    next_cursor=$(jq -r '.data.repository.discussions.pageInfo.endCursor' <<<"$response")
    if [[ "$has_next" != "true" ]]; then break; fi
    cursor="$next_cursor"
  done
  echo "  [discussion] +$bodies bodies, +$comments comments (scanned $discussions_seen discussions)" >&2
}

fetch_repo() {
  local repo=$1 name=$2
  OUT="data/${name}.jsonl"

  echo "==> $repo  (→ $OUT)" >&2
  mkdir -p "$(dirname "$OUT")"
  if [[ "$FULL" -eq 1 ]]; then : > "$OUT"; fi
  [[ -f "$OUT" ]] || : > "$OUT"

  # Migrate legacy rows that predate the `kind` field.
  if [[ -s "$OUT" ]]; then
    jq -c 'if has("kind") then . else . + {kind: "inline"} end' "$OUT" > "$OUT.tmp" && mv "$OUT.tmp" "$OUT"
  fi

  local before
  before=$(wc -l < "$OUT" | tr -d ' ')

  fetch_paged "$repo" "pulls/comments"  "$JQ_INLINE"         "inline"
  fetch_paged "$repo" "issues/comments" "$JQ_PR_CONVO"       "conversation"
  fetch_paged "$repo" "issues/comments" "$JQ_ISSUE_COMMENT"  "issue_comment"
  fetch_summaries    "$repo"
  fetch_descriptions "$repo"
  fetch_commits      "$repo"
  fetch_issue_bodies "$repo"
  fetch_discussions  "$repo"

  jq -cs 'unique_by(.html_url) | .[]' "$OUT" > "$OUT.tmp" && mv "$OUT.tmp" "$OUT"

  local after
  after=$(wc -l < "$OUT" | tr -d ' ')
  echo "==> $repo: $after total (+$((after - before)))" >&2
}

# Iterate index. Each entry: {repo, name}.
while IFS= read -r entry; do
  repo=$(jq -r '.repo' <<<"$entry")
  name=$(jq -r '.name' <<<"$entry")
  if [[ -n "$TARGET_REPO" && "$repo" != "$TARGET_REPO" ]]; then
    continue
  fi
  fetch_repo "$repo" "$name"
done < <(jq -c '.repos[]' "$INDEX")

echo "" >&2
echo "All done." >&2
echo "Per-file breakdown:" >&2
for f in data/*.jsonl; do
  [[ -e "$f" ]] || continue
  echo "  $f: $(wc -l < "$f" | tr -d ' ') entries" >&2
done
