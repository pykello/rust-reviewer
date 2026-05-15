# rust-vmm/rust-vmm-container Reviewer Playbook

_Generated from 825 entries (235 inline / 216 conversation / 39 summary / 106 description / 147 commit / 34 issue_body / 48 issue_comment) by 47 contributors. Last updated: 2026-05-15._

## How to use this playbook
This repo is the shared CI base image used by every `rust-vmm` crate.
Almost all changes are Dockerfile / shell / GitHub-Actions plumbing —
**not** Rust source — so the rules below are about CI hygiene,
toolchain discipline, and multi-architecture parity.

Walk every rule against the diff. Cite the rule number (e.g. R3) and
link to an example from this repo when flagging an issue.

The recurring reviewer voices in the data are
**stefano-garzarella, roypat, andreeaflorescu, RuoqingHe, alxiord, sameo, epilys** —
when in doubt, weight their style.

## Blocker

### R1. Pin the Rust toolchain; never install "latest" — Toolchain / reproducibility
**Severity:** blocker
**Rule:** The image must install an explicit Rust version (e.g. `1.80.1`,
not `stable`/`latest`). The version lives in `docker.env`
(`RUST_TOOLCHAIN=...`) and is consumed by `Dockerfile`, `Dockerfile.aarch64`,
`Dockerfile.riscv64`, and `Dockerfile.windows.x86_64` via
`ARG RUST_TOOLCHAIN` (+ `ENV RUST_TOOLCHAIN=${RUST_TOOLCHAIN}` where
nested scripts need it).
**Why:** Floating toolchains break every downstream crate the next time
the container rebuilds. The whole reason this repo exists is
reproducible CI — "Install fixed version of rust" (issue #5) is the
founding constraint. Reviewers repeatedly push back when a Dockerfile
picks up "the latest" Python, Rust, cargo-audit, etc.
**How to spot:** `rustup-init.sh ... --default-toolchain stable`,
`cargo install <tool>` with no `--version`, `apt-get install python3`
without a pinned package, or a new `Dockerfile.<arch>` that hard-codes a
different Rust version than the others.
**Examples:**
[#5](https://github.com/rust-vmm/rust-vmm-container/issues/5),
[#125](https://github.com/rust-vmm/rust-vmm-container/pull/125),
[#38](https://github.com/rust-vmm/rust-vmm-container/issues/38).

### R2. Keep every Dockerfile in sync across architectures — Multi-arch parity
**Severity:** blocker
**Rule:** Any package install, toolchain change, component
(`clippy`, `rustfmt`, `rust-src`), or build-arg added to one Dockerfile
must be mirrored in every other Dockerfile it logically applies to
(`Dockerfile`, `Dockerfile.aarch64`, `Dockerfile.riscv64`,
`Dockerfile.windows.x86_64`). The only legitimate asymmetries are
documented architecture limits (e.g. `clippy`/`rustfmt` were x86-only
while aarch64 was tier-2; `kani` is x86+arm only, not riscv64).
**Why:** Drift between arch-specific Dockerfiles is the single most
common review hit. Reviewers say "This needs to be added to
Dockerfile.aarch64 as well", "also in Dockerfile.riscv64", "would it be
possible to also build the Windows container with the same version?".
The "Unify Dockerfiles for aarch64 and x86_64" effort (#39, #40) and
the recurring `RUST_TOOLCHAIN` plumbing thread in #125 exist precisely
to stop this.
**How to spot:** A diff that touches only one of N Dockerfiles. A new
`apt-get install` line, `RUN cargo install`, or `ARG`/`ENV` declaration
that is not echoed in the sibling files. An arch-conditional `if`
block that omits one architecture without a comment explaining why.
**Examples:**
[#125](https://github.com/rust-vmm/rust-vmm-container/pull/125),
[#39](https://github.com/rust-vmm/rust-vmm-container/pull/39),
[#40](https://github.com/rust-vmm/rust-vmm-container/pull/40),
[#73](https://github.com/rust-vmm/rust-vmm-container/pull/73).

### R3. Shell scripts must actually fail on error — Build correctness
**Severity:** blocker
**Rule:** Every `build_container.sh` / `docker.sh` style script keeps
`set -e` at the top **and** avoids `&&`-chaining of commands inside
`RUN` blocks or shell helpers, because `set -e` does not propagate
through the right-hand side of `&&`. Prefer one command per line, or
add explicit `|| exit 1` where chaining is unavoidable.
**Why:** This caused real silent failures: a broken `pip install ...`
or `apt-get` step inside `RUN ... && ... && ...` left CI green while
shipping a half-installed image. PR #97 and the follow-up #99 exist
purely to remove `&&` chains; the discussion explicitly verifies the
bug by stripping `ARCH=` and watching the build now fail. Same rule
applies to `RUN echo a && echo b` inside Dockerfiles.
**How to spot:** New `&&` between non-trivial commands in any `.sh`
under this repo or inside a multi-line `RUN`. Missing `set -e` (or
`set -euo pipefail`) at the top of a new shell script. `pip install ...
&& something_else` patterns.
**Examples:**
[#97](https://github.com/rust-vmm/rust-vmm-container/pull/97),
[#99](https://github.com/rust-vmm/rust-vmm-container/pull/99),
[#100](https://github.com/rust-vmm/rust-vmm-container/pull/100).

### R4. Don't break the publish workflow — CI / release
**Severity:** blocker
**Rule:** Changes to `.github/workflows/docker-publish.yml` must keep
working: (a) the `Generate next docker tag` step writes to
`$GITHUB_ENV` before any later step references `${{ env.VERSION }}`;
(b) `build-args: RUST_TOOLCHAIN=...` (single `=`, not `==`) is passed
to every `build-push-action` job (x86, arm64, riscv); (c) any
attestation / signing step is fed a fully-qualified image name, not an
empty string or `-arg`-looking suffix; (d) `paths-ignore` (not `paths`)
is used to decide when to trigger, so the default is "build too many"
rather than "build too few".
**Why:** Every one of these has bitten the project: empty cosign
image-name silently signed nothing, `${next_version}` (variable) vs
`$(next_version)` (function call) produced `rustvmm/dev:g` with no
hash, missing QEMU/binfmt step broke aarch64 cross-build, and a stale
`paths:` allowlist meant container changes weren't rebuilt
(see #132 referenced from `paths-ignore` commit).
**How to spot:** Workflow edits that move env-setting and env-reading
into the same step; `==` in `build-args`; `${func_name}` where a
function call `$(func_name)` is meant; new push/sign steps that don't
include the version tag.
**Examples:**
[#112](https://github.com/rust-vmm/rust-vmm-container/pull/112),
[#114](https://github.com/rust-vmm/rust-vmm-container/pull/114),
[#117](https://github.com/rust-vmm/rust-vmm-container/pull/117),
[#125](https://github.com/rust-vmm/rust-vmm-container/pull/125),
[#132 referenced](https://github.com/rust-vmm/rust-vmm-container/issues/132).

## Major

### R5. Justify every new apt package and image-size bump — Dockerfile hygiene
**Severity:** major
**Rule:** New `apt-get install` entries (and especially "build from
source" sections like `aemu`/`virglrenderer`/`rutabaga_gfx`) need a
commit message that says **which downstream crate** needs them and
**why the distro package isn't enough**. Pin source builds to a tagged
release where possible — `roypat` flagged building `gfxstream` from
HEAD as a regression risk. Combine package installs into the existing
`RUN apt-get` block to avoid blowing the layer count (the publish step
has actually run out of disk in the past — see d1a36b4).
**Why:** This image is huge and slow; downstream CI minutes are real
money. Reviewers consistently demand a paper trail tying every new
library back to a specific consumer crate.
**How to spot:** A `RUN apt-get install` with no commit-message
rationale; a new `RUN git clone ... && make install` against a moving
branch; a new standalone `RUN` layer where an existing one would do.
**Examples:**
[#90](https://github.com/rust-vmm/rust-vmm-container/pull/90),
[#107](https://github.com/rust-vmm/rust-vmm-container/pull/107),
[#138](https://github.com/rust-vmm/rust-vmm-container/pull/138),
commit d1a36b4.

### R6. Single source of truth for shared values — Config hygiene
**Severity:** major
**Rule:** Values consumed by more than one place (Rust toolchain
version, image name, registry, next-version tag) live in **one** file
— typically `docker.env` or a small helper in `docker.sh`
(`print-rust-toolchain`, `print-image-name`, `print-registry`,
`print-next-version`) — and other consumers `source` it or shell out
to it. Do **not** hard-code the same constant in `docker.sh`,
`docker.ps1`, `docker-publish.yml`, and the Dockerfile.
**Why:** The "Define RUST_TOOLCHAIN in docker.env" thread and the
`print-*` helper additions are direct responses to the same constant
being copy-pasted into three places and then drifting. Stefano's
review keeps repeating: "something we can include with `source` …
one place to edit them."
**How to spot:** A new constant introduced in two files in the same
PR; a workflow that hard-codes `rustvmm/dev` instead of calling
`./docker.sh print-image-name`; a Windows script that duplicates a
toolchain version already in `docker.env`.
**Examples:**
[#114](https://github.com/rust-vmm/rust-vmm-container/pull/114),
[#125](https://github.com/rust-vmm/rust-vmm-container/pull/125).

### R7. Commits must be atomic, signed-off, and wrapped — Commit hygiene
**Severity:** major
**Rule:** Every commit has a `Signed-off-by:` trailer (DCO is enforced
project-wide). Title ≤ ~60 chars, body wrapped at ~75 cols. Fixups
belong in the commit that introduced the bug — reviewers will ask you
to squash. Don't modify in commit B code that was added in commit A
of the same PR; merge them. Strip stray `Change-Id:` Gerrit trailers
and accidental "test" commits. Update related files (README, sibling
Dockerfile, workflow YAML) in the **same** commit, not a later one.
**Why:** Recurring maintainer asks — "please organize the commits
better", "merge this with the commit where you introduced
Dockerfile.riscv64", "please check patch 3 description, try to keep
lines around 75 columns", "amend the commit message - the Change-Id
looks a bit weird". The PR template makes the column limits explicit.
**How to spot:** Missing `Signed-off-by`; a "fix typo from previous
commit" commit in the same PR; a commit that touches only one of a
matched pair of files; long title lines.
**Examples:**
[#125](https://github.com/rust-vmm/rust-vmm-container/pull/125),
[#107](https://github.com/rust-vmm/rust-vmm-container/pull/107),
[#106](https://github.com/rust-vmm/rust-vmm-container/pull/106).

### R8. Test locally before sending — Verification
**Severity:** major
**Rule:** Before publishing a PR that changes the container, build it
locally (the README has the procedure) and ideally smoke-test with at
least one downstream crate. For aarch64/riscv64 changes that you
can't run natively, say so in the PR description so a reviewer can
take it through CI. For Windows changes, attach a screenshot or
output snippet — reviewers without Windows machines explicitly ask
for this.
**Why:** Several outages came from PRs that obviously hadn't been
built (`apt-get -y rpm2cpio` missing `install`; aarch64 musl broken
by a Rust bump; CI YAML changes that crashed on the next push).
**How to spot:** PR description has empty checklist items; no mention
of local build; arch-conditional code where the author only has one
arch.
**Examples:**
[#7](https://github.com/rust-vmm/rust-vmm-container/pull/7),
[#28](https://github.com/rust-vmm/rust-vmm-container/pull/28),
[#49](https://github.com/rust-vmm/rust-vmm-container/issues/49).

### R9. Bump versions deliberately, not opportunistically — Toolchain bumps
**Severity:** major
**Rule:** A Rust-version or base-image (Ubuntu) bump is its own PR
(or its own commit) with a body saying why now: what downstream
broke, which lints/features are needed, whether the new version was
"stable for long enough". When in doubt, prefer `X.Y.Z` patch
versions over `X.Y` (see "1.80 breaks some things ... 1.80.1"). When
a bump can't go to the latest stable due to tier-2 arch breakage
(aarch64-musl, riscv64), say so and pin to the last known good
version.
**Why:** Every Rust bump in the history (1.33→1.34, 1.46, 1.66.1,
1.80.1, ...) ships with a one-paragraph rationale. Casual bumps that
broke aarch64 musl (#38, 1.49→1.46 rollback) are the cautionary tale.
**How to spot:** A Dockerfile diff that bumps `RUST_TOOLCHAIN` with no
commit-body explanation; a bump combined with an unrelated feature
change in the same commit.
**Examples:**
[#38](https://github.com/rust-vmm/rust-vmm-container/issues/38),
commits "Update Rust Toolchain to 1.80.1", "update rust version to 1.66.1".

## Minor

### R10. Run shellcheck on shell scripts — Style
**Severity:** minor
**Rule:** Shell scripts in this repo (`docker.sh`,
`build_container.sh`, `build_rootfs*`) should pass `shellcheck` —
which is itself installed in the container. Prefer `$(cmd)` to
backticks; quote variable expansions; pick `$(func)` over `${func}`
for function calls (Stefano's catch in #51).
**Why:** Repeated nits from `roypat` and `stefano-garzarella` to the
effect of "shellcheck points out several more style nits". The
container *contains* shellcheck — embarrassing not to run it.
**How to spot:** Unquoted `$var` in script context, `${func_name}`
where the intent is a function call, missing `set -e`,
backtick-style command substitution.
**Examples:**
[#51](https://github.com/rust-vmm/rust-vmm-container/pull/51),
[#56](https://github.com/rust-vmm/rust-vmm-container/pull/56).

### R11. Keep the README current — Docs
**Severity:** minor
**Rule:** PRs that change tag scheme (`vNN` → `gSHA`), introduce a new
build target (Windows, riscv64), or change `docker.sh` usage must
update `README.md` in the **same** commit. PRs that bump the
container version must also update any version examples in the
README. Use the `latest` tag or `gSHA` examples — not stale `v38`
fragments.
**Why:** Constant maintainer ask ("Please, can you update README.md
too?", "Can you please also update the readme?"). The README is the
contract with downstream consumers.
**How to spot:** A user-visible change in `docker.sh` / Dockerfile /
workflow with no README touch in the PR.
**Examples:**
[#117](https://github.com/rust-vmm/rust-vmm-container/pull/117),
[#103](https://github.com/rust-vmm/rust-vmm-container/pull/103).

### R12. Don't gratuitously add QEMU / binfmt / `--platform` cruft — Workflow simplicity
**Severity:** minor
**Rule:** `docker/setup-qemu-action` (or `qemu-user-static`,
`--platform linux/amd64`) only belongs in jobs that **cross-build**.
Native builds on a matching runner (x86 build on x86, arm64 on arm64)
don't need it. Strip it back out when copy-pasting workflow
snippets.
**Why:** "Mh, why do we need this new QEMU step now?" — the riscv64
PRs accidentally added QEMU setup to the native x86/arm64 jobs by
copy-paste. It works but slows builds and confuses readers.
**How to spot:** A `setup-qemu-action` step in a job that already
runs on a native runner for that arch.
**Examples:**
[#117](https://github.com/rust-vmm/rust-vmm-container/pull/117).

### R13. Capitalize headings, terminate sentences, backtick code — Documentation style
**Severity:** minor
**Rule:** Capitalize the first letter of Markdown headings; end full
sentences with a period; backtick code identifiers (`x86_64`,
`aarch64`, `cargo`, file paths) — but **don't** backtick free-text
references to architectures or commands (e.g. when "aarch64" is the
subject of a sentence, not a tag). Don't over-use backticks in the
README; they underline in rendered output and become noisy.
**Why:** Andreea's nit pattern across the early PRs and the more
recent README cleanups.
**How to spot:** Lowercase first-word headings; missing trailing
periods on bullets/comments meant to be full sentences; aggressive
backticking in prose.
**Examples:**
[#1](https://github.com/rust-vmm/rust-vmm-container/pull/1),
[#40](https://github.com/rust-vmm/rust-vmm-container/pull/40).

## Non-actionable (excluded)

Approximately 250–300 entries are non-actionable for review purposes:
short acknowledgements ("LGTM", ":tada:", "Thanks!", "Noted"),
rebase / CI-failure pings, screenshots-of-success comments, repository
access announcements, and historical issues that simply track status
(e.g. "There are several requests to support RISC-V"). These were
deliberately excluded — they confirm community norms (DCO, signed-off,
rebase requests) but aren't independently flaggable rules.

## Caveats

- This is a CI base-image repo, not a Rust crate — there is **no**
  Rust source code reviewed here, so the usual `unsafe` / lifetime /
  `Result` / trait-design rules from sibling rust-vmm playbooks do
  **not** apply. Reviewers using `/rust-review` against an actual
  rust-vmm crate should reach for that crate's playbook instead.
- Long-term signal is dominated by toolchain bumps, package adds,
  CI workflow churn, and the multi-year riscv64 onboarding effort.
- "Recurring maintainer" weight: `andreeaflorescu` (founder, 154
  entries), `stefano-garzarella` (current most-active reviewer, 148),
  `roypat` (80), `RuoqingHe` (60, riscv64 lead). Rules above lean on
  their repeated asks.
