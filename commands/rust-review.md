---
description: Review the current branch (or a given PR) against this repo's playbook.
argument-hint: "[PR number or empty for current branch]"
---

Run a code review on changes in a Rust repo using both general code review skills and the playbook in `${CLAUDE_PLUGIN_ROOT}/playbook-<name>.md` corresponding to the current repository.

## Determine the repo

1. Inspect `git config --get remote.origin.url` (or fall back to any GitHub remote). Parse `owner/name`.
2. Read `${CLAUDE_PLUGIN_ROOT}/repos.json`. Find the entry whose `.repo == "<owner>/<name>"`.
3. If found, the playbook to use is `${CLAUDE_PLUGIN_ROOT}/playbook-<entry.name>.md`.
4. If not found, warn the user that this repo isn't in the index, and either:
   - Ask which playbook to use (offer the list), or
   - Walk *every* `playbook-*.md` as a best-effort fallback.

## Determine what to review

- If `$ARGUMENTS` is a PR number, fetch its diff with `gh pr diff <number>` and metadata via `gh pr view <number> --json title,body,baseRefName,headRefName,author`.
- Otherwise, review the current branch against its merge base:
  - `base=$(git merge-base HEAD origin/main 2>/dev/null || git merge-base HEAD origin/master 2>/dev/null || git merge-base HEAD main || git merge-base HEAD master)`
  - `git diff $base...HEAD`
  - List changed files (`git diff --name-only $base...HEAD`) and commit messages (`git log $base..HEAD --oneline`).

If neither succeeds, stop and tell the user.

## Run the review

Delegate to the `rust-reviewer` subagent. Pass it:
- The diff (full, single block)
- The list of changed files
- The PR title/body or recent commit messages
- The path to the playbook(s) it should walk

The subagent reads the playbook(s) itself and produces structured findings.

## Present results

Relay the subagent's findings to the user verbatim. Don't add your own opinions beyond what the subagent reported. If it flagged zero issues, say so plainly — don't pad.
