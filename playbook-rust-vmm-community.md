# rust-vmm/community Reviewer Playbook

_Generated from 1,298 entries (311 inline / 68 conversation / 21 summary / 47 description / 82 commit / 134 issue_body / 635 issue_comment / 0 discussion) by ~60 contributors. Last updated: 2026-05-15._

## How to use this playbook
The `rust-vmm/community` repo holds project-wide governance docs (README, MAINTAINERS, CONTRIBUTING, crate-release runbooks, security policy, PR templates, OSPP files). It contains essentially no Rust source code, so the signal here is **cross-crate conventions** that apply when reviewing PRs in *any* rust-vmm crate (`vm-memory`, `kvm-ioctls`, `vhost`, `vm-virtio`, `vhost-device`, `seccompiler`, `vmm-sys-util`, `vfio`, `linux-loader`, etc.). Walk every rule against the diff. Cite the rule number (e.g. R7) and link to an example from this repo when flagging an issue.

The vast majority of discussion is process/governance (crate-addition RFCs, license choice, publishing requirements, MSRV bumps, CI/Docker setup, maintainer policy). Inline review comments are dominated by docs-prose nits on the very files that *define* these rules — so the most defensible inferences here are about repository hygiene, not about Rust code patterns.

Recurring reviewer voices to weight: `andreeaflorescu`, `sameo`, `lauralt`, `stefano-garzarella`, `roypat`, `jiangliu`, `sboeuf`, `bonzini`, `rbradford`, `alexandruag`.

## Blocker

### R1. Every commit must be DCO-signed off — Commit & PR hygiene
**Severity:** blocker
**Rule:** Every commit in a rust-vmm PR must carry a `Signed-off-by: Name <email>` trailer, produced with `git commit -s`. The sign-off certifies the Developer Certificate of Origin (DCO 1.1), the same one used by the Linux kernel.
**Why:** The PR template (every `description` entry in this dataset includes "All commits in this PR are signed (with `git commit -s`)") and bonzini's clarification on [#134](https://github.com/rust-vmm/community/issues/134) establish DCO as the licensing/IP gate for accepting contributions.
**How to spot:** In a PR diff, view each commit's full message; reject if any commit lacks `Signed-off-by:`. Real-name + reachable email expected (not a noreply alias). Contributors from companies must confirm they have rights to sign off on the company's behalf.
**Examples:** [community#134](https://github.com/rust-vmm/community/issues/134), [community#143](https://github.com/rust-vmm/community/pull/143) — and every PR `description` body in this dataset.

### R2. New `unsafe` code must be documented with a SAFETY justification — Memory safety / unsafe code
**Severity:** blocker
**Rule:** Any newly added `unsafe` block or `unsafe fn` must carry a comment explaining why the invariants required by the called API hold. The PR template line "Any newly added `unsafe` code is properly documented" must be checkable truthfully.
**Why:** rust-vmm crates are foundational to security-sensitive VMMs (Firecracker, Cloud Hypervisor); unsoundness propagates to every consumer. Publishing requirements were explicitly "extended ... and added a new section about unsafe code" (commit [19964328](https://github.com/rust-vmm/community/commit/19964328d4ee008ea9abc1e5d907f089c7d57384)).
**How to spot:** Look for `unsafe {` or `unsafe fn` with no preceding `// SAFETY:` (or equivalent) comment. Also flag `unsafe` wrapped around ioctl/raw-pointer/`from_raw_parts`/`MaybeUninit::assume_init` without a per-call rationale.
**Examples:** publishing requirements update [community@19964328](https://github.com/rust-vmm/community/commit/19964328d4ee008ea9abc1e5d907f089c7d57384); PR template ([description entries throughout](https://github.com/rust-vmm/community/blob/main/.github/pull_request_template.md)).

### R3. License header / file must be Apache-2.0 (and BSD-3-Clause if derived from crosvm) — Licensing
**Severity:** blocker
**Rule:** New crates and new source files must carry an SPDX license header. The project standard is **Apache-2.0** (often dual-licensed with BSD-3-Clause when the code originated in crosvm, since crosvm is BSD-3). Pure-new code may be Apache-2.0 alone; do not introduce GPL-incompatible or non-OSI licenses. Every crate ships an explicit `LICENSE` file.
**Why:** Long thread on [community#14](https://github.com/rust-vmm/community/issues/14) settled licensing (`sameo`: "strongly recommend Apache 2. Or at least an OSI approved license"; `bonzini`: Apache-2 incompatible with GPLv2; `jiangliu`: "Could we also add Apache2 license files to the template?"; `sameo`: "And the BSD-3 Clause one"). Publishing requirements list `LICENSE` as mandatory.
**How to spot:** New `.rs` files without an SPDX header (`// SPDX-License-Identifier: Apache-2.0` or `Apache-2.0 OR BSD-3-Clause`). New `Cargo.toml` entries without a `license` field, or with a non-Apache/BSD-3 value. Files copied from crosvm that drop the BSD-3-Clause notice.
**Examples:** [community#14](https://github.com/rust-vmm/community/issues/14) (full licensing decision), [community#64](https://github.com/rust-vmm/community/issues/64#issuecomment-499836706) (template asked to ship Apache-2 + BSD-3 license files).

### R4. Public-facing changes require a `CHANGELOG.md` entry under "Upcoming Release" — Release hygiene
**Severity:** blocker
**Rule:** Every PR that changes public API or user-visible behaviour must add an entry to the crate's `CHANGELOG.md` under an `## Upcoming Release` (or `## [Unreleased]`) section — creating that section if it does not exist. This is item 3 on the project PR template.
**Why:** rust-vmm crates are consumed by external VMMs; without a curated changelog, downstream upgraders cannot tell breaking from non-breaking changes (which compounds the semver pain discussed in [community#111](https://github.com/rust-vmm/community/issues/111)). Tooling-only changelogs were explicitly rejected (`epilys`: "Changelogs do require some human input I think, otherwise people will not read them at all").
**How to spot:** PR touches `src/lib.rs` public items, `pub` re-exports, error types, or trait signatures — but `CHANGELOG.md` is unchanged. Or the change *is* in `CHANGELOG.md` but appended to a section for an already-released version.
**Examples:** PR template (every `description` in the dataset), changelog discussion [community#157](https://github.com/rust-vmm/community/issues/157)-style threads referenced via `epilys`/`JonathanWoollett-Light`.

### R5. New/changed functionality must come with a test — Testing
**Severity:** blocker
**Rule:** "All added/changed functionality has a corresponding unit/integration test" (PR template item 2). New behaviour without a test is a request for changes, full stop. Unit tests live alongside the code; cross-crate integration tests are an explicit publishing requirement ([community#14](https://github.com/rust-vmm/community/issues/14)).
**Why:** Coverage is enforced by `rust-vmm-ci` and historically tracked in a per-repo coverage file; the project tolerated dropping the *strict pass/fail bar* only because most PRs naturally moved coverage by <0.5pp (see `andreeaflorescu`'s analysis on [community#187/code_coverage](https://github.com/rust-vmm/community/commit/a41031633b5de3254340ad2bb57a2c33bd80cb4b)). The expectation that *new code is tested* never relaxed.
**How to spot:** `+` lines in `src/` with no corresponding `+` lines under `#[cfg(test)]`, `tests/`, or a doctest. New public functions without doctest examples.
**Examples:** [community#14](https://github.com/rust-vmm/community/issues/14) (publishing requirements list unit + integration tests), code-coverage doc [community@a4103163](https://github.com/rust-vmm/community/commit/a41031633b5de3254340ad2bb57a2c33bd80cb4b).

### R6. Do not break a published crate's public API without a semver-major bump — API / semver
**Severity:** blocker
**Rule:** Once a crate is on crates.io, breaking changes (removed items, changed signatures, narrowed bounds, new required trait methods, changed re-exports) require a minor bump pre-1.0 (`0.x` → `0.(x+1)`) or a major bump post-1.0. Do not slip breaking changes into a patch release. Pre-1.0 minor bumps are the project's convention for breaking changes (`andreeaflorescu` on [community#14](https://github.com/rust-vmm/community/issues/14#issuecomment-465699449)).
**Why:** [community#111](https://github.com/rust-vmm/community/issues/111) is entirely about silent breaking changes in `vhost` taking down `vhost-user-backend`; the agreed mitigation is workspaces *plus* honest version bumps once published. `Gaelan`: "in the worst case, it would cause compiler errors because types defined in different versions of the same crate are considered different types."
**How to spot:** `Cargo.toml` version bump is a patch (`0.1.2` → `0.1.3`) but the diff removes/renames a `pub` item, changes a function signature, adds a non-defaulted trait method, or changes a re-exported public type from an upstream crate.
**Examples:** [community#111](https://github.com/rust-vmm/community/issues/111) (breakage discussion), [community#68](https://github.com/rust-vmm/community/issues/68) (versioning scheme), [community#103](https://github.com/rust-vmm/community/issues/103) (semver thread referenced by `georgepisaltu`/`andreeaflorescu`).

## Major

### R7. Commit subject ≤ 60 chars, body wrapped at ≤ 75 chars, imperative mood — Commit & PR hygiene
**Severity:** major
**Rule:** Commit subject line: max 60 characters. Body lines: max 75 characters. Imperative present-tense ("add X", not "added X" or "adds X"). PR template item 1 spells out the 60/75 limits; the older `community#94`-era guidance used 50/72 (kernel-style) and was tightened.
**Why:** The PR template is the consistently enforced format; reviewers do call this out (e.g. `andreeaflorescu`: "Can you keep the 80 chars per line as it's done for the rest of the file? I know it's a rather outdated number..."). Long subjects clip in `git log --oneline` and changelog tooling.
**How to spot:** Run `git log --pretty=%s` over the PR's commits — flag any subject > 60. Flag body paragraphs that don't wrap. Flag past-tense subjects.
**Examples:** PR template across every `description` entry, plus [community#94](https://github.com/rust-vmm/community/issues/94)-era contributing-guidelines discussion.

### R8. Each commit is self-contained and bisectable; split large PRs — Commit & PR hygiene
**Severity:** major
**Rule:** A PR should be a series of focused, individually compilable commits — not one giant squash. New crates should land incrementally rather than as a single "huge first PR." `sboeuf`: "please make sure we don't receive a huge PR as the first PR, otherwise it'll be impossible to review. ... the code should be properly split, and don't expect the crate to be fully functional after the first PR has been merged." `sameo` agreed and asked for this in CONTRIBUTING.
**Why:** Bisectability and review tractability. The project explicitly accepts that an in-progress crate is fine across multiple PRs.
**How to spot:** A single commit touching dozens of files and thousands of lines mixing refactor + feature + tests; flag and ask for splitting. A new crate landed as one monolithic commit.
**Examples:** [community#41](https://github.com/rust-vmm/community/pull/41) (`sboeuf` / `sameo` exchange in README inline review).

### R9. Public items must be documented; deny missing docs at the crate level — Documentation
**Severity:** major
**Rule:** Every `pub` item (function, struct, enum, trait, method, module) carries a rustdoc comment. New crates should add `#![deny(missing_docs)]` at the crate root so this is mechanically enforced. The crate root needs a high-level `//!` doc explaining what the crate does and a usage example.
**Why:** Publishing requirements explicitly call out "Mandatory documentation for public functions ... we can enforce this rule by using `#![deny(missing-docs)]`" ([community#14](https://github.com/rust-vmm/community/issues/14)). External VMM authors read these docs as the primary integration guide.
**How to spot:** New `pub fn`, `pub struct`, `pub trait`, etc. without `///` above. New crate without `#![deny(missing_docs)]` (or `#![warn(missing_docs)]`) and without a crate-level `//!` block.
**Examples:** [community#14](https://github.com/rust-vmm/community/issues/14), `andreeaflorescu` doc-comment threads on inline review entries.

### R10. Wire CI through `rust-vmm-ci` (submodule), not hand-rolled per repo — CI / build
**Severity:** major
**Rule:** New repos and new workspaces consume the shared `rust-vmm-ci` submodule rather than rolling their own pipeline. Coverage, style, clippy, build matrix, and integration-test harnesses come from there. Updating it follows a documented runbook (commit [d30acb09](https://github.com/rust-vmm/community/commit/d30acb0741be352170b6e89946e5fac149601151)).
**Why:** `andreeaflorescu`: "I would have rust-vmm-ci as a git submodule in every repository. The `rust-vmm-ci` directory will have all the things that are shareable by all repository like a common-pipeline.yml and the coverage test." Drift causes the cross-crate breakage class described in [community#111](https://github.com/rust-vmm/community/issues/111).
**How to spot:** A new repo PR lands `.buildkite/` or `.github/workflows/` configs that duplicate (or diverge from) rust-vmm-ci instead of `git submodule add` of rust-vmm-ci plus a thin `buildkite-agent pipeline upload rust-vmm-ci/common-pipeline.yml` step. A bare `rust-vmm-ci` submodule that wasn't updated through Dependabot or the documented manual flow.
**Examples:** rust-vmm-ci runbook commit [d30acb09](https://github.com/rust-vmm/community/commit/d30acb0741be352170b6e89946e5fac149601151), CI architecture decisions on [community#103](https://github.com/rust-vmm/community/issues/103).

### R11. New crates start from `crate-template`; multi-crate efforts use a workspace — Repository layout
**Severity:** major
**Rule:** A new crate is created by stamping out `rust-vmm/crate-template` (or, for a family of related crates such as vhost devices, by adding to an existing workspace like `vhost-device` / `vm-virtio`). Workspaces are preferred when the crates evolve together, so a breaking change and its consumers move in one PR.
**Why:** [community#111](https://github.com/rust-vmm/community/issues/111) settled on workspaces as the primary defence against silent ecosystem breakage. `andreeaflorescu`: "I definitely in favor of using more workspaces where it makes sense." Multiple commits land documenting this ([43820d37](https://github.com/rust-vmm/community/commit/43820d37ee7888ebe8be6cf164da8ab8f554ffcb)).
**How to spot:** A new crate that ships its own `Cargo.toml`, `LICENSE`, README, but missing the template's CI submodule, codeowners, or PR template. A second device crate landing as a brand-new repo instead of as a member of `vhost-device`/`vm-virtio`.
**Examples:** [community#64](https://github.com/rust-vmm/community/issues/64) (template proposal), [community#108](https://github.com/rust-vmm/community/issues/108) (vhost-device workspace rationale), [community#111](https://github.com/rust-vmm/community/issues/111).

### R12. Honour the documented MSRV; don't carry workarounds for older Rust versions — Toolchain
**Severity:** major
**Rule:** Each crate has an MSRV pinned via the rust-vmm Docker image and `rust-version` in `Cargo.toml`. New PRs should target that MSRV (and remove workarounds — `cfg`-gated alternatives, hand-rolled `AtomicU*`/`TryFrom` shims — for versions older than the current floor). The MSRV-bump procedure is documented and involves publishing a new docker container ([community#142](https://github.com/rust-vmm/community/issues/142)).
**Why:** `bonzini` on [community#84](https://github.com/rust-vmm/community/issues/84): "It would be nice to have a clear statement of the earliest supported version of the language, so that people know when such workarounds have become obsolete." Drift between `rust-version` and the CI container causes spurious local-vs-CI failures.
**How to spot:** A PR uses a stabilised-recently feature with no `rust-version` bump (or vice-versa: adds a workaround feature-gated on `cfg`s for a Rust version older than the documented MSRV). Code conditional on `#[cfg(feature = "...try_from...")]` style flags for pre-1.34 Rust.
**Examples:** [community#84](https://github.com/rust-vmm/community/issues/84) (MSRV statement), [community#142](https://github.com/rust-vmm/community/issues/142) (Rust-version bump runbook).

### R13. Release tags include the crate name (`crate-name-vX.Y.Z`), and leaf crates release first — Release process
**Severity:** major
**Rule:** When tagging a release from a workspace, the tag must be `crate-name-vX.Y.Z`, not just `vX.Y.Z`. Releases proceed leaf-first: release crates with no internal dependencies, then update internal consumers in a follow-up PR, then release those.
**Why:** Commit [d1bca2d7](https://github.com/rust-vmm/community/commit/d1bca2d75626ef5a313612e7b0e81688e12cd0fb) unifies the runbook around `crate-name-vX.Y.Z`. Inline review thread on the same PR (andreeaflorescu): "Basically, that it's important to first release the leaf crates that have no dependencies on crates from the same workspace, then submit a PR with updating the version in the crates from the same workspace that depend on them."
**How to spot:** A release PR proposes a tag of just `v1.2.3` from a workspace, or releases a consumer crate before its dependency. `git push --tags` in instructions (use `git push origin <tag>` instead — see commit [089d3584](https://github.com/rust-vmm/community/commit/089d35847c798370fd4105cdc7a0ddb3bf1d8bed)).
**Examples:** [community@d1bca2d7](https://github.com/rust-vmm/community/commit/d1bca2d75626ef5a313612e7b0e81688e12cd0fb), [community@089d3584](https://github.com/rust-vmm/community/commit/089d35847c798370fd4105cdc7a0ddb3bf1d8bed).

### R14. Don't publish a crate to crates.io until it meets the publishing checklist — Release process
**Severity:** major
**Rule:** Before `cargo publish`, the crate has: high-level crate docs, `#![deny(missing_docs)]` (or equivalent enforcement), unit tests, integration tests via `rust-vmm-ci`, a `README.md`, a `LICENSE`, a populated `CHANGELOG.md`, and an `unsafe`-code section if any. Maintainers must be added to the crate on crates.io (see [community#144](https://github.com/rust-vmm/community/pull/144) / commit on "maintainers need to be added to crates.io").
**Why:** [community#14](https://github.com/rust-vmm/community/issues/14) is the canonical list, repeatedly referenced and updated. `andreeaflorescu`: "we should aim on having crates in a good shape before publishing them on crates.io."
**How to spot:** A PR bumps a crate from `path`/`git` dep to a real published version, or runs `cargo publish` in a release commit, while the checklist items are visibly missing (e.g. README is a stub, no CHANGELOG, no integration test).
**Examples:** [community#14](https://github.com/rust-vmm/community/issues/14), commits [19964328](https://github.com/rust-vmm/community/commit/19964328d4ee008ea9abc1e5d907f089c7d57384) and [feb36160](https://github.com/rust-vmm/community/commit/feb36160c2d6e6285a00791ed0dda4476af4ab46).

### R15. Two distinct CODEOWNERS approvals are needed; gatekeepers approve org-level changes — Review process
**Severity:** major
**Rule:** Merging requires reviews from CODEOWNERS of the affected crate. The Gatekeepers team is reserved for org-wide / cross-crate changes. Code-owner inactivity (no review activity for 1 year) triggers removal per the policy in commit [5fa0193e](https://github.com/rust-vmm/community/commit/5fa0193ec67a1aea1bbd62b36e37cf3956362965).
**Why:** Documented in `MAINTAINERS.md` and the inactive-CODEOWNERS policy. Code owners who are not gatekeepers cannot add the gatekeepers team as a code owner (commit [58914720](https://github.com/rust-vmm/community/commit/58914720714836bf9afc9f2637fb0626263657ac)).
**How to spot:** A PR with one approval from the author's colleague being merged. A PR touching `CODEOWNERS` or workflow files without gatekeeper review.
**Examples:** [community@5fa0193e](https://github.com/rust-vmm/community/commit/5fa0193ec67a1aea1bbd62b36e37cf3956362965), [community@e0b29077](https://github.com/rust-vmm/community/commit/e0b290775990cb6dd570f405777129fba0aebb5c).

### R16. Default branch is `main`; don't reintroduce `master` references — Repository conventions
**Severity:** major
**Rule:** Default branch is `main` across rust-vmm. PRs target `main`. Documentation should not reference `master` except for historical/deprecation notes.
**Why:** Commit [dc043ff3](https://github.com/rust-vmm/community/commit/dc043ff36706062b1c8941742fc93affca9584ab) — "We updated the default branch to be main. As such a few documentation updates are needed."
**How to spot:** New docs / CI configs / submodule URLs pinned to `master` or `refs/heads/master`. README badges pointing at `master`.
**Examples:** [community@dc043ff3](https://github.com/rust-vmm/community/commit/dc043ff36706062b1c8941742fc93affca9584ab).

### R17. SECURITY policy is centralised — don't fork it per-repo — Security
**Severity:** major
**Rule:** Per-repo `SECURITY.md` redirects to `rust-vmm/.github/SECURITY.md`. Vulnerabilities go through the documented disclosure process, not GitHub issues.
**Why:** Commit [4a9fd00a](https://github.com/rust-vmm/community/commit/4a9fd00a8031b32351ac5cfd5e4f63ad3716e6a8) — "This avoid us having to maintain two copies of the same document." `JonathanWoollett-Light` adds the disclosure-handling doc.
**How to spot:** A new repo / PR lands a full per-repo SECURITY.md with inlined contact addresses instead of a one-line redirect. A security-related issue filed publicly on a regular issue tracker.
**Examples:** [community@4a9fd00a](https://github.com/rust-vmm/community/commit/4a9fd00a8031b32351ac5cfd5e4f63ad3716e6a8), [community@98d8bbfe](https://github.com/rust-vmm/community/commit/98d8bbfea9de1fedf8221cf51925e8edb3ae3dbf).

## Minor

### R18. Crate names use the `vm-*`, `vhost-*`, `kvm-*` family conventions — Naming
**Severity:** minor
**Rule:** A new crate's name should fit the existing taxonomy: `vm-*` for VM-internal abstractions, `vhost-*` for vhost-user related, `kvm-*` for KVM bindings/ioctls, `vmm-*` for VMM-wide helpers. If the bare name (`pci`, `kvm`) is already taken on crates.io, prefix with `vm-` rather than inventing a new style.
**Why:** [community#103](https://github.com/rust-vmm/community/issues/103) — `andreeaflorescu`: "`pci` is already taken on crates.io. The other crates are named `vm-something`. Should we use the same naming convention?" `sameo`: "I vote for `vm-pci`."
**How to spot:** A new crate proposal under a bare/generic name, or with an inconsistent prefix.
**Examples:** [community#103](https://github.com/rust-vmm/community/issues/103), [community#34](https://github.com/rust-vmm/community/issues/34) (kvm → kvm-ioctls).

### R19. Wrap markdown / docs at ~80 columns and keep MAINTAINERS / CODEOWNERS lists sorted — Style
**Severity:** minor
**Rule:** Markdown files (READMEs, MAINTAINERS, runbooks) wrap at ~80 columns. Lists of contributors / code owners / gatekeepers stay sorted by GitHub handle. Headings keep a consistent verb order ("Set up X", not "X setup" / "Setup X" mixed).
**Why:** Recurring inline-review nits: `andreeaflorescu`: "Can you keep the 80 chars per line as it's done for the rest of the file?" "Can we keep this list sorted by github handle as it was previously?" `lauralt` filing format suggestions across `MAINTAINERS.md`, `SECURITY.md`, `setup_new_repo.md`.
**How to spot:** Long unwrapped paragraphs in markdown diffs. Newly added MAINTAINERS entries appended at the bottom rather than inserted alphabetically. Inconsistent heading verb form.
**Examples:** Inline reviews on [community#143](https://github.com/rust-vmm/community/pull/143), [community#149](https://github.com/rust-vmm/community/pull/149).

### R20. Use `Fixes: <issue-url>` trailer when a commit closes an issue — Commit hygiene
**Severity:** minor
**Rule:** Commits that close an issue use a `Fixes:` trailer with the full issue URL (or `#NN` for same-repo). Sits after the body, before `Signed-off-by:`.
**Why:** Used consistently in maintainer commits: [community@2cb85d7c](https://github.com/rust-vmm/community/commit/2cb85d7ce23427fc98bd84907da953409ed30b1f) ("Fixes: https://github.com/rust-vmm/community/issues/94"), [community@f1979dd8](https://github.com/rust-vmm/community/commit/f1979dd872a3ea4d3a27739a28e133ce927aa84f).
**How to spot:** A PR description says "fixes #N" but commits lack the trailer; or commits reference issues in prose without the structured trailer.
**Examples:** [community@2cb85d7c](https://github.com/rust-vmm/community/commit/2cb85d7ce23427fc98bd84907da953409ed30b1f), [community@f1979dd8](https://github.com/rust-vmm/community/commit/f1979dd872a3ea4d3a27739a28e133ce927aa84f).

### R21. Prefer `log` crate macros — leave severity choice to the consumer where ambiguous — Logging
**Severity:** minor
**Rule:** Library crates use the `log` crate (`debug!`, `info!`, `warn!`, `error!`) rather than `println!`/`eprintln!`. Be conservative about logging level: an event that's "error" for one consumer is "info" for another, so for ambiguous events prefer `debug!`/`trace!` and document the contract.
**Why:** [community#100](https://github.com/rust-vmm/community/issues/100)-era discussion (alexandruag): "A problem with directly using log macros is that the attributed severity (i.e. error, warning or info) depends on the use case of the consumer."
**How to spot:** New `println!`/`eprintln!` in library code. `error!` calls for events that are recoverable / expected (e.g. EAGAIN, a guest-supplied bad descriptor).
**Examples:** [community#100](https://github.com/rust-vmm/community/issues/100) (logging crate discussion).

### R22. PR description follows the project template (Summary + Requirements checklist) — PR hygiene
**Severity:** minor
**Rule:** PR descriptions follow the `.github/pull_request_template.md` shape: a "Summary of the PR" section, then a "Requirements" checklist (signed commits, tests, CHANGELOG, unsafe docs). Boxes should reflect reality — don't tick "tests added" if there are none.
**Why:** Every `description` body in the dataset uses this template; reviewers visibly skim it first.
**How to spot:** PR description is a single sentence with no summary section or checklist. All boxes ticked but the diff doesn't add tests / CHANGELOG.
**Examples:** Any `description` entry in this dataset; canonical: PRs by `andreeaflorescu`, `roypat`.

## Non-actionable (excluded)

~700 entries are not actionable as code-review rules:

- **All 134 `issue_body` entries + most of the 635 `issue_comment` entries** are RFC-style threads proposing new crates, debating repo layout, scheduling OSPP/GSoC projects, debating Docker hosting, Slack invitations, sync-meeting logistics, and historical org-formation decisions. Useful background context, but they describe *what the project decided*, not patterns a reviewer applies to a Rust diff.
- **~250 of 311 `inline` comments** are markdown-prose nits on README / MAINTAINERS / SECURITY / runbook files — `suggestion` blocks fixing typos, link targets, wording. The pattern (R19 above) is captured; the individual nits are not.
- **~50 `commit` messages** are pure doc-edit commits ("updated readme", "fix broken link", "add Linaro to contributors") that don't generalise into a rule.
- **All `summary` / `conversation` entries** are short "LGTM" / "ping" / "merging" exchanges with no reviewable content.

**Caveat for downstream playbook users:** because this repo contains no Rust source, every rule above is *inferred* from policy documents, PR-template usage, and meta-discussion. They are project-wide expectations that should be cross-checked against the per-crate playbooks (`playbook-vm-memory.md`, `playbook-kvm-ioctls.md`, etc.) for the specific patterns each crate's maintainers actually flag in code.
