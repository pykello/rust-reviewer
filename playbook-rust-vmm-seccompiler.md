# rust-vmm/seccompiler Reviewer Playbook

_Generated from 497 entries (226 inline / 86 conversation / 20 summary / 34 description / 84 commit / 18 issue_body / 29 issue_comment) by ~39 contributors. Last updated: 2026-07-09._

seccompiler is a small library that compiles seccomp-bpf programs from either an in-Rust IR (`SeccompFilter`, `SeccompRule`, `SeccompCondition`, `SeccompAction`) or a JSON frontend, then installs them via the `seccomp(2)` / `prctl(2)` syscalls. The reviewer base is small and dominated by `@alindima` (216 comments) and `@andreeaflorescu` (93). Recurrence is therefore a strong-but-narrow signal: a critique that appears more than once almost always reflects an explicit project standard.

## How to use this playbook
Walk every rule against the diff. Cite the rule number (e.g. R4) and link to an example from this repo when flagging an issue. With < 500 entries the signal is thin — treat the rules below as the recurring patterns, not an exhaustive style guide.

## Blocker

### R1. Document every `unsafe` block and keep it minimal — Memory safety / unsafe code
**Severity:** blocker
**Rule:** Each `unsafe` block must have a `// SAFETY:` comment justifying why it's sound, and must wrap only the libc/raw operations — not surrounding pure-Rust logic or argument checks.
**Why:** Maintainers explicitly require this; large `unsafe` blocks can't carry a meaningful safety argument and risk being treated as "trusted" without justification.
**How to spot:** A new `unsafe { ... }` that (a) lacks a safety comment, (b) wraps more than the raw syscall/FFI call, or (c) does argument validation inside the block. Also: any `libc::__errno_location()`-style raw `errno` access — use `std::io::Error::last_os_error()` instead.
**Examples:** [seccompiler#7 (r682420685)](https://github.com/rust-vmm/seccompiler/pull/7#discussion_r682420685), [seccompiler#7 (r685136947)](https://github.com/rust-vmm/seccompiler/pull/7#discussion_r685136947).

### R2. Check syscall return values explicitly and read `errno` correctly — Error handling / FFI correctness
**Severity:** blocker
**Rule:** When calling `libc::prctl`/`libc::syscall`, treat any negative return as failure (`rc < 0`), not just `-1`. Read the error via `std::io::Error::last_os_error()` or an equivalent — do not assume `errno == 0` implies success, and clear `errno` before calls that don't set it (e.g. `getpid`). For TSYNC, the syscall return value carries a thread id and needs a distinct error variant.
**Why:** Multiple bugs caught by reviewers: silently treating a negative-but-not-`-1` return as `Ok`, conflating the `PR_SET_NO_NEW_PRIVS` failure with `SET_FILTER` failure under one error variant, and asserting `errno == 0` after a call that doesn't touch `errno`.
**How to spot:** `if rc == -1` or `if rc != 0` instead of `rc < 0`; reading errno without clearing it first; a single `Error::Prctl` variant covering multiple distinct syscall failure modes; missing thread-id payload on TSYNC errors.
**Examples:** [seccompiler#58 (r1318144067)](https://github.com/rust-vmm/seccompiler/pull/58#discussion_r1318144067), [seccompiler#7 (r685868986)](https://github.com/rust-vmm/seccompiler/pull/7#discussion_r685868986), commit "Fix getpid errno assertions in multi_thread test".

### R3. Bound BPF programs by the documented kernel limit, not by integer cast — Correctness
**Severity:** blocker
**Rule:** Validate filter length against the documented 4096-instruction kernel limit (`BPF_MAX_LEN`) and convert with `len.try_into::<u16>().map_err(...)?` — never with `as u16`. Reject oversize filters at compile time with a clear error, not by truncating.
**Why:** `sock_fprog::len` is a `u16`; an `as` cast silently wraps and would install a truncated filter. The kernel rejects > 4096 instructions, so the user-facing error must match that contract.
**How to spot:** `as u16` / `as u32` on a length, capacity, or instruction count; missing length check before constructing `sock_fprog`; an "EINVAL from kernel" being surfaced instead of a typed compile-time error.
**Examples:** [seccompiler#65 (r1368195719)](https://github.com/rust-vmm/seccompiler/pull/65#discussion_r1368195719).

## Major

### R4. Single, focused, kernel-aligned public API — API design
**Severity:** major
**Rule:** Keep the public surface minimal. Don't expose internal helpers (`Backend*`, raw flag wrappers, audit values, the `Result` alias re-export) "just in case". When exposing a syscall flag, prefer narrow helpers (`apply_filter_all_threads`) over a generic `apply_filter_with_flags(u64)` whose return type varies by flag (e.g. `SECCOMP_FILTER_FLAG_NEW_LISTENER` returns an fd).
**Why:** The maintainers explicitly push back on leaking implementation details. `apply_filter` is meant as a default-case helper; flag combinations with different return semantics belong in caller code that wants full control.
**How to spot:** A new `pub` item that is only used internally; a `pub` API taking raw `u64` flags or returning a different type per input; a new top-level `Result<T>` alias; re-exporting backend or frontend error types as public.
**Examples:** [seccompiler#58 (r1318132865)](https://github.com/rust-vmm/seccompiler/pull/58#discussion_r1318132865), [seccompiler#9 (r706049072)](https://github.com/rust-vmm/seccompiler/pull/9#discussion_r706049072), [seccompiler#66 (r1368197790)](https://github.com/rust-vmm/seccompiler/pull/66#discussion_r1368197790).

### R5. New optional functionality must be feature-gated and dependency-light — Cargo / dependency hygiene
**Severity:** major
**Rule:** Frontends (JSON) and any new direction that pulls in serde / serde_json / serde_with / `nix` / new crates must sit behind a Cargo feature. Don't add a dependency to work around a minor ergonomic gap if a few lines of std-only code suffice. Pin dependency ranges so a major-version bump can't be implicit (`^1.0.27`, not `>=1.0.27`).
**Why:** Consumers (firecracker, cloud-hypervisor) need to import seccompiler without inheriting an opinionated dependency tree, and serde version mismatches can break downstream builds. Multiple PRs reaffirmed "avoid the dep, work around it" (serde_with, nix flag wrappers, the libc-replacement crate).
**How to spot:** A new entry in `[dependencies]` that isn't gated by a feature; a `>=x.y.z` requirement with no upper bound; reaching for a wrapper crate when a `try_into` + `?` would do.
**Examples:** [seccompiler#9 (r694864749, json feature discussion)](https://github.com/rust-vmm/seccompiler/pull/9), conversation on `serde_with`/dependabot scope, conversation on the libc-alternative PR.

### R6. Names must reflect Rust conventions and code purpose, not C macros or storage location — Style / API design
**Severity:** major
**Rule:** Functions are `snake_case` even if their kernel counterpart is `ALL_CAPS` (that's a C macro convention). Names should describe what a thing *is*, not where it came from: `FilterConfiguration`/`JsonFilterMap`, not `FilterFile`; `build_arch_validation_sequence`, not `validate_arch`. Pair antonymic fields (`match_action`/`mismatch_action`) so callers can't transpose two same-typed arguments. Drop redundant prefixes in JSON keys (`args[].op`, not `args[].arg_op`).
**Why:** Reviewers repeatedly flagged: uppercase fn names look like consts; "validator"-named builders look like checks; `default_action` vs `filter_action` is genuinely confusing because both are `SeccompAction`, and that confusion crossed multiple PRs.
**How to spot:** `fn ALL_CAPS_NAME(`; struct/field names containing `File` / `Path` for in-memory data; two same-typed adjacent fields with non-antonymic names; redundant prefixes (`arg_op` inside an `args` object).
**Examples:** [seccompiler#7 (r682521988, casing)](https://github.com/rust-vmm/seccompiler/pull/7#discussion_r682521988), [seccompiler#3 (default_action/filter_action thread)](https://github.com/rust-vmm/seccompiler/pull/3#discussion_r657930456), `build_arch_validation_sequence` rename.

### R7. Implement `std::error::Error` and use real error types — Error handling
**Severity:** major
**Rule:** Every public error type must `impl std::error::Error` (trivial when `Display + Debug` are present). Don't reach for `PartialEq` on errors by stuffing the raw errno into the variant — wrap `std::io::Error` and only add `PartialEq` if there's a concrete need. Provide `From<BackendError> for Error` / `From<JsonFrontendError> for Error` so call sites can use `?` instead of `.map_err(Error::Backend)`.
**Why:** Without `Error`, callers can't use `?`/`Box<dyn Error>`; raw-errno variants make `Display` output unreadable; the `map_err` boilerplate was cited as concrete friction by downstream users.
**How to spot:** A `pub enum *Error` with no `impl Error`; an errno stored as a bare `i32`/`u32` field; repeated `.map_err(Error::Backend)?` chains in the diff.
**Examples:** [seccompiler#9 (Error trait)](https://github.com/rust-vmm/seccompiler/pull/9#discussion_r694864749), [seccompiler#7 (r682523696)](https://github.com/rust-vmm/seccompiler/pull/7#discussion_r682523696), issue #38 / "Implements From for BackendError" PR.

### R8. Tests must exercise behavior, not duplicate code — Testing
**Severity:** major
**Rule:** Don't add tests that simply re-type the `Display` strings, re-cast the same constants, or assert that an enum variant equals itself — they're coverage-padding, brittle to Rust-version changes, and rust-vmm explicitly avoids them. Do add an integration test for any new public behavior (e.g. TSYNC), and exclude `tests/integration_tests.rs` from coverage so it doesn't inflate the metric.
**Why:** Multiple reviews asked for these "code-mirror" tests to be deleted; meanwhile, real integration tests (running under `fork()` to isolate from cargo's threads, asserting both the allowed and denied syscall paths) are the bar.
**How to spot:** A test whose body restates the `match` arms of a `Display` impl or replays a numeric constant; a new public function landing without an integration test; tests that install a TSYNC filter in-process without `libc::fork` to avoid affecting cargo's test threads.
**Examples:** [seccompiler#7 (r682410692)](https://github.com/rust-vmm/seccompiler/pull/7#discussion_r682410692), [seccompiler#7 (r682530607)](https://github.com/rust-vmm/seccompiler/pull/7#discussion_r682530607), [seccompiler#58 (r1318155439, fork before TSYNC)](https://github.com/rust-vmm/seccompiler/pull/58#discussion_r1318155439).

### R9. Auto-generated syscall tables follow their own rules — Tooling / commit hygiene
**Severity:** major
**Rule:** Don't hand-edit `src/syscall_table/{x86_64,aarch64,riscv64}.rs`. Regenerate via `tools/generate_syscall_tables.sh` inside the rust-vmm container so sort order, header format, and copyright notice are reproducible; let `cargo fmt` handle indentation instead of `printf`-ing spaces in the script. New architecture support requires CI coverage for that arch before merge — community-supported-without-CI is not enough.
**Why:** Mismatched sort orders produced wrong syscall numbers (x86 numbers appearing in aarch64); manual indentation breaks on rustfmt updates; merging untested arch code means releasing code that the project can't verify.
**How to spot:** A diff touching `syscall_table/*.rs` outside of a regenerate-everything commit; a new arch table without a matching rust-vmm-ci entry; `printf "    "` style alignment in a generator script.
**Examples:** [seccompiler#7 (table sort & generator refactor thread)](https://github.com/rust-vmm/seccompiler/pull/7), discussion on riscv64 support, "Update syscall table" commits.

## Minor

### R10. Commit and PR hygiene — Commit & PR hygiene
**Severity:** minor
**Rule:** Squash to logically scoped commits, each `Signed-off-by`'d (`git commit -s`), with a first line ≤ 60 chars and body lines ≤ 75. Significant features (JSON frontend, TSYNC, new error variants) need a body explaining *why*, not just *what*. Public-facing changes need a CHANGELOG entry under "Upcoming Release" using the rust-vmm verbs (`Changed`/`Fixed`/`Added` — not `Changes`/`Fixes`). Mention breaking changes explicitly. Reference issues with `Fixes: #N` so they auto-close.
**Why:** This is enforced in PR template checklists and shows up repeatedly in review ("please add a Signed-off-by", "please squash", "please flesh out the commit message", "this is a breaking change, mention it in the changelog").
**How to spot:** Bare one-line commits for substantive changes; missing `Signed-off-by`; CHANGELOG using `Changes`/`Fixes`; no mention of breakage when public types/signatures change.
**Examples:** [seccompiler#9 (r694864749)](https://github.com/rust-vmm/seccompiler/pull/9#discussion_r694864749), CHANGELOG verb threads, multiple "please squash"/`-s` reminders.

## Non-actionable (excluded)
Roughly 180 entries (≈ 36%) are short acknowledgements ("done", "good idea", ":+1:", "removed", "fixed", "LGTM"), rubber-stamp approvals, dependabot/CI noise, release-mechanics chatter ("publish 0.4.0", "@dependabot rebase", buildkite link drops), and end-user help requests on issues (`how do I monitor all syscalls?`, cross-compile-for-mips, `BpfMap not found`). They confirm reviewer presence but don't translate into reviewable rules.

## Caveats
- **Thin signal.** 496 entries, ~39 unique authors, with two maintainers writing > 60% of all comments. Rules below R5 lean on single-PR threads more than on broad recurrence — treat them as "the project's explicit position when the question came up" rather than "a pattern across dozens of PRs."
- **Narrow surface area.** The crate is small (one IR, one optional frontend, one installer), so categories like concurrency, lifetimes, generics, async, and lock ordering have effectively no signal here. Reviewers evaluating diffs touching those areas should fall back to general Rust best practice.
- **Architecture-specific.** Several rules (R2, R3, R9) only fire when the diff touches `unsafe` FFI, the BPF compiler, or `syscall_table/`. Pure-Rust IR or JSON-frontend diffs will mostly trigger R4–R8, R10.
