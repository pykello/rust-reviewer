---
description: Distill per-repo PR/issue/discussion data into one playbook per repo (maintainers only).
argument-hint: "[repo name slug, or empty for all]"
---

You are regenerating the per-repo playbooks used by `/rust-review`. This is a **maintainer command** that should be run from inside a clone of the `rust-reviewer` source repo, because it writes the playbook files back into the working tree to be committed.

## Prerequisite

The operator is responsible for fetching data **before** running this command:

```sh
gh auth login                         # if not already
scripts/fetch.sh                      # fetches every repo in repos.json
# or, scope to one:
scripts/fetch.sh --repo rust-vmm/vm-virtio
```

If `data/<name>.jsonl` is missing or empty for a given repo, skip that repo (don't error). **Do not run the fetch script yourself.**

## What you're working with

`repos.json` indexes the repos. Each entry: `{repo, name}`. Read it with `jq -c '.repos[]' repos.json` and iterate.

For each repo entry, the corresponding data file is `data/<name>.jsonl`. Each line is JSON with these fields:

```
{ number?, kind, path?, diff_hunk?, body, user, created_at, html_url }
```

`kind` is one of:
- **`inline`** — comment on a specific diff line. Has `path` + `diff_hunk`. **Any author.**
- **`conversation`** — comment on a PR conversation tab. Any author.
- **`summary`** — body of a PR review (Approve / Request changes / Comment). Any author.
- **`description`** — body of a PR when opened. Any author.
- **`commit`** — commit message. No `number`. Any author.
- **`issue_body`** — body of a non-PR issue. Any author.
- **`issue_comment`** — comment on a non-PR issue. Any author.
- **`discussion_body`** — body of a GitHub Discussion (title + body, if discussions enabled). Any author.
- **`discussion_comment`** — comment or reply on a Discussion. Any author.

Unlike the ubicloud playbook, these projects don't have a single authoritative reviewer to weight by — instead, **look for recurring critiques from the same set of names** (maintainers tend to appear across many comments). The distill step should organically surface maintainer patterns via recurrence.

## Argument

If `$ARGUMENTS` is a non-empty repo name (the `name` field in repos.json, e.g. `quiche`, `firecracker`, `rust-vmm-vm-virtio`), distill **only that one**. Otherwise distill every repo whose data file exists.

## Steps (per repo)

1. **Locate.** Look up the entry in repos.json. Note the `repo` (for example links) and `name` (for the output filename: `playbook-<name>.md`).

2. **Load.** Read `data/<name>.jsonl`. Use `jq` to slice — don't dump 20MB into context. Strategy:
   - Read the playbook spec format below before slicing.
   - Bucket by `kind` first (`jq -r '.kind' file | sort | uniq -c`).
   - Use keyword clusters (`unsafe`, `clippy`, `unwrap`, `lifetime`, `async`, `panic`, `Result`, `trait`, `clone`, `lock`, `MaybeUninit`, `cfg`, `#[must_use]`, etc.) to sample bodies thematically. Read 10–30 full bodies per cluster.
   - For commit messages specifically, sample longer commits (`jq 'select(.kind == "commit" and (.body | length) > 200)'`) — they explain *why*.

3. **Categorize.** Topical categories appropriate to the repo. Examples for Rust systems projects:
   - Memory safety / unsafe code
   - Error handling (Result/Option, `?` operator, anyhow vs thiserror)
   - Concurrency / locking
   - Lifetimes & borrowing
   - API design (traits, generics, type-state)
   - Performance (allocations, inlining, async)
   - Testing & coverage
   - Logging / tracing / observability
   - Cargo / dependency hygiene
   - CI / build / cross-compilation
   - Style / clippy / formatting
   - Commit & PR hygiene

4. **Assign severity per rule.**
   - **blocker** — correctness, soundness (unsafe), data-integrity, security, or a recurring violation maintainers consistently push back on.
   - **major** — likely problem, missing test, clear project standard.
   - **minor** — style preference, naming nit, small ergonomic suggestion.

   The non-inline kinds lack `diff_hunk`, so derive the "How to spot" pattern from the body itself. For commit and discussion data especially, focus on patterns that *apply to a reviewer evaluating new code*, not the specific incident.

5. **Cluster into rules.** Group by underlying principle. Recurrence strengthens severity. **Do not cap the number of rules**; produce as many as the data warrants.

6. **Write `playbook-<name>.md`** with this structure:

   ```markdown
   # <Repo> Reviewer Playbook

   _Generated from N entries (<inline / conversation / summary / description / commit / issue_body / issue_comment / discussion_body / discussion_comment counts>) by … contributors. Last updated: YYYY-MM-DD._

   ## How to use this playbook
   Walk every rule against the diff. Cite the rule number (e.g. R7) and link
   to an example from this repo when flagging an issue.

   ## Blocker

   ### R1. <Short imperative title> — <Category>
   **Severity:** blocker
   **Rule:** <one-sentence rule>
   **Why:** <rationale from the comments>
   **How to spot:** <pattern in a Rust diff>
   **Examples:** [<repo>#NNN](url) …

   ### R2. …

   ## Major
   ### R<n>. …

   ## Minor
   ### R<n>. …

   ## Non-actionable (excluded)
   _<count> entries were classified as conversation/non-actionable …_
   ```

   Sort top-level by severity. Within a severity, by recurrence (most-cited first). Number rules sequentially **per playbook** (`R1, R2, …`) — each repo's playbook starts at R1.

7. **Report back.** After each playbook, summarize: counts by kind, rules by severity, non-actionable count, any caveats. After processing all repos, give a one-line per-repo summary. Suggested next step: `git diff playbook-*.md`, review, commit, push.

## Notes

- **Skip silently** if a repo's data file is missing — don't ask the operator to fetch. They know.
- **Each playbook is repo-specific.** Don't copy rules across playbooks; let recurrence in each repo's data dictate severity.
- **For repos with very low signal** (e.g. < 100 entries total), it's fine to produce a short playbook with just a handful of rules and note the data is thin.
