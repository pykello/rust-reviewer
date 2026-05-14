# rust-reviewer

A Claude Code plugin that reviews Rust code changes against per-repo playbooks distilled from each project's PR, issue, and discussion history.

Currently indexed:
- `cloud-hypervisor/cloud-hypervisor`
- `firecracker-microvm/firecracker`
- `cloudflare/quiche`
- `jdx/mise`
- 13 `rust-vmm/*` repos with 50+ stars (vmm-sys-util, vm-memory, vm-virtio, kvm-bindings, vhost, …)

Add or remove repos by editing `repos.json`.

## Install (team members)

```sh
# In Claude Code
/plugin marketplace add <git-url-of-this-repo>
/plugin install rust-reviewer@rust-reviewer
```

Then, from inside a checkout of any indexed repo:

```
/rust-review            # review current branch vs main/master
/rust-review 1234       # review PR #1234
```

The reviewer auto-detects which repo you're in via `git remote get-url origin`, looks it up in `repos.json`, and uses the matching `playbook-<name>.md`.

### Fetching the latest playbooks

```
/plugin marketplace update rust-reviewer
/plugin install rust-reviewer@rust-reviewer    # reinstall to pick up new playbooks
```

## How it works

- **`repos.json`** — the index. Each entry is `{repo, name}`. `repo` is `owner/name` on GitHub; `name` is the slug used for `playbook-<name>.md` and `data/<name>.jsonl`. Edit this file to add or remove repos.
- **`scripts/fetch.sh`** — fetches data from every repo in the index (or a specific one with `--repo`). Output per-repo at `data/<name>.jsonl`. Incremental on subsequent runs.
- **`scripts/list-rust-vmm-repos.sh`** — helper to enumerate `rust-vmm/*` repos with ≥ 50 stars; copy the output into `repos.json` to refresh the rust-vmm portion.
- **`commands/rust-distill.md`** — `/rust-distill [name]` — maintainer command that turns the JSONL files into `playbook-<name>.md`. Pass a `name` to distill one; omit to distill all.
- **`commands/rust-review.md`** — `/rust-review [PR#]` — user-facing review command.
- **`agents/rust-reviewer.md`** — the subagent that does the actual walking.

## Nine "review surfaces"

The fetcher captures nine kinds of data per repo, all from any author (bots excluded):

| `kind` | Endpoint | Has code context? |
|---|---|---|
| `inline` | `repos/{R}/pulls/comments` | yes (`path`, `diff_hunk`) |
| `conversation` | `repos/{R}/issues/comments` (PR URLs only) | no |
| `summary` | `repos/{R}/pulls/{n}/reviews` (per PR) | no |
| `description` | `search/issues is:pr` (PR body) | no |
| `commit` | `repos/{R}/commits` (no `number`) | no |
| `issue_body` | `repos/{R}/issues` (non-PR only) | no |
| `issue_comment` | `repos/{R}/issues/comments` (issue URLs only) | no |
| `discussion_body` | GraphQL `repository.discussions` | no |
| `discussion_comment` | GraphQL discussion comments + replies | no |

Discussions are skipped silently for repos that have the feature disabled.

## Maintaining the playbooks

```sh
git clone <this-repo>
cd rust-reviewer
gh auth login                              # if not already

# 1. Fetch comments. First run per repo is full; subsequent runs are incremental.
scripts/fetch.sh                           # all repos in repos.json
# or:
scripts/fetch.sh --repo cloudflare/quiche
scripts/fetch.sh --full                    # force full refetch from scratch
scripts/fetch.sh --limit 5000              # cap per (repo, surface) on first seed

# 2. In Claude Code, from inside this repo:
/rust-distill                              # all repos
# or:
/rust-distill quiche                       # just one

# 3. Review and ship.
git diff playbook-*.md
git commit -am "Refresh playbooks"
git push
```

`/rust-distill` does **not** call the fetch script — run it yourself first.

## Adding a new repo

1. Add `{ "repo": "owner/name", "name": "<slug>" }` to `repos.json`. The slug should be unique; use kebab-case.
2. Fetch: `scripts/fetch.sh --repo owner/name`.
3. Distill: `/rust-distill <slug>`.
4. Commit `repos.json`, `data/<slug>.jsonl` (gitignored — don't actually commit), and the new `playbook-<slug>.md`.

## Removing a repo

1. Delete the entry from `repos.json`.
2. Delete `playbook-<slug>.md`.
3. Optionally delete `data/<slug>.jsonl`.

## Layout

```
rust-reviewer/
├── .claude-plugin/
│   ├── marketplace.json
│   └── plugin.json
├── agents/
│   └── rust-reviewer.md
├── commands/
│   ├── rust-review.md
│   └── rust-distill.md
├── scripts/
│   ├── fetch.sh                # the main fetcher (all repos, all surfaces)
│   └── list-rust-vmm-repos.sh  # helper to refresh the rust-vmm portion of repos.json
├── data/                       # gitignored: per-repo JSONL
│   ├── cloud-hypervisor.jsonl
│   ├── firecracker.jsonl
│   ├── quiche.jsonl
│   ├── mise.jsonl
│   └── rust-vmm-*.jsonl
├── repos.json                  # the index — edit to add/remove repos
├── playbook-cloud-hypervisor.md
├── playbook-firecracker.md
├── playbook-quiche.md
├── playbook-mise.md
├── playbook-rust-vmm-*.md
└── README.md
```

## Development notes

- Playbooks are referenced via `${CLAUDE_PLUGIN_ROOT}` so the agent works when installed as a plugin (cached outside the user's working directory).
- Distillation runs inside the Claude Code session — no separate API key needed.
- `data/*.jsonl` is gitignored; only the curated playbooks are committed.
- `repos.json` is the single source of truth — both the fetcher and the reviewer read it.
