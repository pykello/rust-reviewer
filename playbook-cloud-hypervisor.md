# cloud-hypervisor/cloud-hypervisor Reviewer Playbook

_Generated from 39,366 entries (13,981 inline / 8,075 conversation / 1,280 summary / 1,003 description / 8,368 commit / 1,397 issue_body / 5,262 issue_comment) by ~528 contributors. Last updated: 2026-07-09._

## How to use this playbook
Walk every rule against the diff. Cite the rule number (e.g. R7) and link
to an example from this repo when flagging an issue. This is a Rust VMM
project (KVM/MSHV hypervisor, virtio devices, live migration, multi-arch),
so review patterns blend Rust idioms with VMM-specific safety/spec concerns.

## Blocker

### R1. Every `unsafe` block needs a `// SAFETY:` comment — Memory safety
**Severity:** blocker
**Rule:** Every `unsafe { ... }` block (and every `unsafe fn`) must carry an immediately-adjacent `// SAFETY:` comment that names the invariants being upheld — not what the call does.
**Why:** The project enforces `clippy::undocumented_unsafe_blocks` as `-D warnings` in CI. Maintainers repeatedly request safety comments and have rewritten existing ones that confused "what the code does" with "why the invariants hold" (e.g. mutable-static races behind `MONITOR`/`TRACER`).
**How to spot:** A new `unsafe` token without a `// SAFETY:` on the previous lines, or a SAFETY comment that only describes behaviour ("FFI call to libc") without justifying the invariant ("...whose return value is checked and which has no thread-unsafe side effects").
**Examples:** [cloud-hypervisor#4642](https://github.com/cloud-hypervisor/cloud-hypervisor/pull/4642), [#4901](https://github.com/cloud-hypervisor/cloud-hypervisor/pull/4901), [#5517](https://github.com/cloud-hypervisor/cloud-hypervisor/pull/5517), [#1225](https://github.com/cloud-hypervisor/cloud-hypervisor/pull/1225), [#384](https://github.com/cloud-hypervisor/cloud-hypervisor/pull/384), [#6156](https://github.com/cloud-hypervisor/cloud-hypervisor/pull/6156).

### R2. Minimize and isolate `unsafe` scope — Memory safety
**Severity:** blocker
**Rule:** An `unsafe` block must wrap *only* the unsafe operation. Pull the safe surrounding work outside, and prefer safe wrappers (`File::from_raw_fd` over manual FD math, `read_at`/`write_at` over `pread`/`pwrite`, `libc` constants over hand-rolled `#define`s).
**Why:** Maintainers repeatedly push back on `unsafe` blocks that swallow large blocks of safe code, and on hand-rolled raw FD / packed-borrow patterns. Wrapping raw FDs in `File` also delegates closing to `Drop`, eliminating FD leaks.
**How to spot:** Multi-statement `unsafe { ... }` blocks; `unsafe` wrapping a value that could be returned out of the block; manual `close()` calls on raw FDs; `&packed_struct.field as *const _` patterns.
**Examples:** [cloud-hypervisor#315](https://github.com/cloud-hypervisor/cloud-hypervisor/pull/315), [#1181](https://github.com/cloud-hypervisor/cloud-hypervisor/pull/1181), [#1648](https://github.com/cloud-hypervisor/cloud-hypervisor/pull/1648), [#490](https://github.com/cloud-hypervisor/cloud-hypervisor/pull/490), [#2168](https://github.com/cloud-hypervisor/cloud-hypervisor/pull/2168).

### R3. Don't panic from VMM/device code — propagate errors — Error handling
**Severity:** blocker
**Rule:** A function that returns `Result<_>` (or can be changed to) must never `unwrap()` a fallible operation, call `panic!`/`unimplemented!`/`todo!`, or rely on an `assert!` that user input can trip. Propagate with `?` or `map_err`.
**Why:** Cloud Hypervisor is moving toward hosting multiple VMs in a single process — a panic anywhere in the VMM thread can kill unrelated guests. Maintainers explicitly flag every `unwrap()` on a returnable error path and have refactored the VMM thread itself to return a `Result` instead of panicking. `unimplemented!` on a migration path was called out as a blocker.
**How to spot:** `.unwrap()` / `.expect("…")` on a `Result` from any fallible call (parsing, ioctl, syscall, channel send, file I/O, vhost-user, KVM); `panic!`/`unimplemented!`/`todo!` introduced in non-test code; `assert!(...)` on user-controlled state. The narrow accepted exception is `MutexGuard`/`RwLockGuard` poisoning — `lock().unwrap()` is the project convention there (see R10).
**Examples:** [cloud-hypervisor#1925](https://github.com/cloud-hypervisor/cloud-hypervisor/pull/1925) (commit "Require socket when using vhost-user"); inline comments across `vmm/src/cpu.rs`, `vmm/src/vm.rs`, `block.rs`, FDT code; `aver_eq!().unwrap()` SIGILL discussion.

### R4. Match the project error model: `thiserror`-style enums + `map_err` chaining — Error handling
**Severity:** blocker
**Rule:** New errors must be `thiserror`-derived enums local to the crate. Propagate cross-crate errors through `map_err(Error::Variant)` (point-free form preferred) — don't reach for `anyhow::Error` in library/VMM code, and never paper over with `unwrap()` because the source error isn't `pub`.
**Why:** The hypervisor / vm-migration crates established a `thiserror`-per-crate pattern with explicit `Hypervisor*Error` variants; maintainers consistently rewrite `map_err(|e| Err::Foo(e.into()))` to `map_err(Err::Foo)`, and reject `anyhow` in the hypervisor trait surface because it erases information across the KVM/MSHV/hyperv boundary.
**How to spot:** New `anyhow::Error` in a library/VMM error type; `unwrap()` paired with a comment that an upstream error type isn't `pub`; `map_err(|e| X::Y(e.into()))` where `X::Y(E)` would suffice; `String`-typed error variants.
**Examples:** [cloud-hypervisor#1433](https://github.com/cloud-hypervisor/cloud-hypervisor/pull/1433) and surrounding hypervisor-crate work; `vm-migration/src/lib.rs` cited as the canonical template.

### R5. Honour the virtio/PCI/KVM spec exactly — VMM correctness
**Severity:** blocker
**Rule:** When emulating hardware, do what the spec says: don't deviate from required structure layouts, capability traversal rules, deprecated message handling, or guest-visible defaults without an explicit, documented reason.
**Why:** Recurring bugs (PCI cap pointer = 0xff infinite loop, packed-struct claims that contradicted the virtio spec, snapshot state that omitted `queue_select`, deprecated `VHOST_USER_RESET_OWNER` causing firmware-driven resets to fail) were all flagged as blockers when they shipped.
**How to spot:** A struct annotated `#[repr(packed)]` for a virtio config that the spec says is naturally aligned; a snapshot/restore `State` struct missing fields used by the device; a guest-input loop without termination guards (cap pointer pointing at itself, count > queue size); using deprecated vhost-user / vhost protocol messages.
**Examples:** [cloud-hypervisor#4285](https://github.com/cloud-hypervisor/cloud-hypervisor/issues/4285) (RESET_OWNER), PCI cap pointer 0xff fix, virtio-balloon snapshot fields.

### R6. Don't trust guest-supplied indices/lengths/offsets — VMM correctness
**Severity:** blocker
**Rule:** Any value coming from the guest (descriptor lengths, MSI-X vector index, cap pointer, PCI BAR size, virtqueue size, ACPI/CPUID counts) must be range-checked or use `checked_*`/`saturating_*` before being used as an index, allocation size, or pointer offset.
**Why:** Several blockers were guest-trip-wires: PCI cap loop, balloon page math, table-entry overflow, queue size assumptions. Reviewers ask for `checked_add`/`checked_sub` and explicit bounds. "Bad practice as this function continues reading until \0. As such you're trusting the data you've been given."
**How to spot:** `+`/`-`/`*` on values derived from the guest with no overflow check; `as usize` on a guest-supplied u32 used to index a slice; reading until a delimiter without a length cap; loops driven by a guest-supplied count.
**Examples:** PCI cap pointer fix, balloon math, "should use `addr.checked_sub(0x61)` here" inline reviews.

### R7. Every commit must build, be DCO-signed, and stand on its own — Commit hygiene
**Severity:** blocker
**Rule:** Each commit needs `Signed-off-by:` (DCO is enforced), must build by itself (so `git bisect` works), and the commit message must explain *why* in addition to *what*. Split unrelated fixes; don't bundle a bug fix with a rename. No Gerrit `Change-Id`, no duplicate sign-offs, no trailing period on the subject of `build:`/`tests:`/etc.-prefixed subjects, follow the `crate: Imperative summary` subject form.
**Why:** Maintainers (rbradford, sboeuf, likebreath) consistently bounce PRs with missing DCO, duplicate sign-offs, leftover Change-Ids, bundled commits, and one-liner commit messages. The CI bot enforces DCO.
**How to spot:** Subject without `area:` prefix or with trailing `.`; body missing rationale; multiple unrelated changes in one commit; missing `Signed-off-by:`; Gerrit `Change-Id:`; typos that survive review (very high frequency of `typo:` / `s/.../.../` inline comments).
**Examples:** PRs #1395, #1223, #1433, hundreds of inline `typo in commit message:` and `Please prefix with "build:"` comments.

### R8. Don't break musl, aarch64, or non-KVM hypervisor builds — Cross-compilation
**Severity:** blocker
**Rule:** Conditional compilation must keep all supported targets (`x86_64`/`aarch64`/`riscv64`, kvm/mshv, glibc/musl) compiling. Don't sprinkle `#[cfg(target_arch = "...")]` through generic crates — push the arch-specific code into the `arch` / hypervisor backend.
**Why:** CI runs musl + aarch64 + multi-hypervisor builds; maintainers reject PRs that scatter cfgs through `pci/`, `devices/`, or `vmm/` when the abstraction belongs in the hypervisor or arch crate. The KVM/MSHV split exists precisely to avoid this.
**How to spot:** New `#[cfg(target_arch = ...)]` / `#[cfg(feature = "kvm")]` in a generic crate; a hard-coded `libc::SYS_open` (not present on aarch64); ioctl number types that differ between musl and glibc; tests gated incorrectly so they don't run on the non-default arch.
**Examples:** [cloud-hypervisor#1263](https://github.com/cloud-hypervisor/cloud-hypervisor/issues/1263) (libfdt-dev / arm64), discussions in #1395, #1433 around hypervisor crate split.

## Major

### R9. Add a `// SAFETY:` doc-comment on every new `unsafe fn` — Memory safety
**Severity:** major
**Rule:** A new `pub unsafe fn` (or any `unsafe fn`) needs a `/// # Safety` section in the doc comment listing the invariants the caller must uphold, not just what the function does.
**Why:** Repeated reviewer feedback that "A safety section in a doc comment is supposed to explain the invariants the function requires users to ensure — not just to explain what the function does."
**How to spot:** `unsafe fn` whose doc comment paraphrases the body instead of stating preconditions.

### R10. `lock().unwrap()` on `Mutex`/`RwLock` is fine; everything else isn't — Concurrency
**Severity:** major
**Rule:** `MutexGuard`/`RwLockGuard` poisoning is the accepted panic case (the project convention), but acquire the lock once at the top of a function rather than per-statement, and never extend the guard's lifetime across awaits or long blocking calls.
**Why:** Maintainers explicitly state `unwrap()` on a lock is acceptable ("nothing the user can do at runtime"), and refactor `foo.lock().unwrap()....bar.lock().unwrap()...foo.lock().unwrap()` chains into a single `let foo = foo.lock().unwrap();`. Holding two locks at once led to the E0502 borrow conflict in `device_manager.rs`.
**How to spot:** Repeated `.lock().unwrap()` on the same `Arc<Mutex<_>>` within a function; nested lock acquisitions that could deadlock; a lock guard captured into a long-running closure.
**Examples:** [cloud-hypervisor#1126](https://github.com/cloud-hypervisor/cloud-hypervisor/pull/1126) and related device_manager refactors.

### R11. Treat `cargo clippy --all-targets --all-features -- -D warnings` as gating; prefer `#[expect(...)]` over `#[allow(...)]` — Style/CI
**Severity:** major
**Rule:** A PR that doesn't pass the project clippy gate fails CI. Don't suppress lints with `#[allow(...)]` to avoid fixing the underlying issue, and don't bundle unrelated clippy fixes into a feature PR — submit those separately. When a suppression is genuinely necessary, use `#[expect(clippy::...)]` (edited: the project is systematically migrating `allow` → `expect` so that if a later change silences the lint, `expect` warns and the attribute is removed).
**Why:** CI runs `cargo clippy --all-targets --all-features -- -D warnings`. Recurring lints flagged: `inefficient_to_string`, `trivially_copy_pass_by_ref`, `identity_op`, `undocumented_unsafe_blocks`, packed-borrow. Maintainers explicitly note "Upstream recently removed almost all `allow()` in favor of `expect()` — this is a good improvement to code quality", and multiple `crate: replace #[allow(dead_code)] with expect()` commits landed across `pci`, `rate_limiter`, `virtio-devices`, `ch-remote`, etc.
**How to spot:** New `#[allow(clippy::...)]`/`#[allow(dead_code)]`/`#[allow(unused)]` when `#[expect(...)]` would work; a single PR mixing a feature with multiple unrelated clippy fixes; failing clippy CI; leftover `#[allow]` for lints that no longer fire.

### R12. Use the right log macro at the right level — Logging
**Severity:** major
**Rule:** Replace `println!`/`eprintln!` (and leftover debug prints) with `error!`/`warn!`/`info!`/`debug!`/`trace!` from `log`/`tracing`. `error!` is for VMM-level failures, `warn!` for recoverable anomalies, `info!` for lifecycle events, `debug!`/`trace!` for byte-level detail.
**Why:** Maintainers consistently rewrite `println!` to the appropriate level — and ask for `error!` (not panic) plus a returned error on suspicious guest behaviour, so operators can observe and act.
**How to spot:** `println!`/`eprintln!`/`dbg!` in non-test code; bare `error!` for something recoverable; `info!` for something tracing-level noisy.

### R13. Don't hard-code magic numbers — Maintainability
**Severity:** major
**Rule:** Replace literal hex/decimal constants (port numbers, MSR offsets, MTRR bits, virtio config offsets, PCI cap IDs) with a named `const`. Re-use existing `libc::*` constants instead of redefining them. Avoid arch-specific constants when both arches share the value.
**Why:** Recurring requests to introduce `MTRR_ENABLE`/`MTRR_WB`, `CONFIG_ACTUAL_OFFSET`, `libc::TIOCGWINSZ`. Hard-coded paths in tests caused fragility between regular and perf CI.
**How to spot:** Bare hex in I/O port / MSR / virtio code; locally-defined wrappers for constants that exist in `libc`; arch-gated constants whose values are identical.

### R14. Cover new device code with an integration test — Testing
**Severity:** major
**Rule:** Adding or modifying a device (virtio-fs, virtio-net, vsock, vfio, balloon, mem), a CLI option, or a snapshot/restore path must come with an integration test in `tests/`. Factor against the existing pattern (e.g. iterate over kernels like `test_simple_launch`) rather than duplicating.
**Why:** Maintainers ask for tests on most device changes and explicitly call out missing coverage on hotplug, multi-device, and migration paths. Factorising tests has caught real bugs (virtio-fs + memory hotplug).
**How to spot:** A device or CLI change with no diff under `tests/`; copy-pasted test bodies that should be a parametric loop.

### R15. Snapshot/restore state must round-trip every field — VMM correctness
**Severity:** major
**Rule:** New device state introduced anywhere must be added to the `*State` snapshot struct, restored, and the `Migratable`/`Snapshottable`/`Pausable`/`Transportable` traits implemented (even with an empty body if not migratable). Don't leak internally-generated device IDs into user-visible `VmConfig`.
**Why:** "Why don't we snapshot `queue_select`, etc?" / "I added a few fields I was missing." — every device PR in 2020-2022 went through this review. The device-tree + Migratable layering decision (#1126-era) is the project rule.
**How to spot:** A new field in a device struct without a corresponding entry in its `*State`; `unimplemented!` in `snapshot()`/`restore()`; user-settable `id=` on a non-hotpluggable device (rng/console/mem).

### R16. Don't `clone()`/`to_string()` on the hot path — Performance
**Severity:** major
**Rule:** Avoid `String::clone`/`Vec::clone`/`Arc::clone`+lock-in-a-loop where a reference, `Arc::clone` (cheap), or `Cow` would do. `&str` over `&String`, `&[T]` over `&Vec<T>` in signatures. Pass `Copy` types by value (clippy `trivially_copy_pass_by_ref`).
**Why:** Recurring clippy rewrites; specific calls to extend `DiskFile` with `pread64`/`pwrite64` rather than clone the file; explicit "we want one lock for the whole function" guidance.
**How to spot:** `.clone()` on a `String`/`Vec` immediately before a read-only use; `&VmState` in a setter signature (Copy type); deep cloning a config to mutate one field.

### R17. Shape the hypervisor trait so VMM code is hypervisor-agnostic — API design
**Severity:** major
**Rule:** New hypervisor capabilities (KVM/MSHV/hyperv) go in the `hypervisor` crate as trait methods with hypervisor-agnostic argument and return types. Don't leak `kvm_bindings`/`mshv_bindings` types out of the backend. Don't add `#[cfg(feature = "kvm")]` to VMM code that could call a trait method instead.
**Why:** The hypervisor/vm/cpu trait split is one of the project's load-bearing abstractions; sameo, sboeuf, rbradford repeatedly redirect PRs that import KVM types into `vmm/` or `devices/`. "We want the devices crate to be freed from kvm_ioctls and kvm_bindings dependencies."
**How to spot:** New `kvm_bindings::*` / `mshv_bindings::*` import in `vmm/`, `devices/`, `virtio-devices/`, `pci/`; `#[cfg(feature = "kvm")]` next to `#[cfg(feature = "mshv")]` doing the same thing twice.

### R18. Validate CLI input early in `config::*`, not deep in the device — API design
**Severity:** major
**Rule:** New CLI options must be parsed and validated in `vmm/src/config.rs` (returning a typed error), not silently ignored or first surfaced inside a device constructor. Don't `unwrap()` on `parser.get("...")`; use `if let Some(...) = parser.get(...)`.
**Why:** Maintainers repeatedly request `map_err` instead of `unwrap` in option parsing, and explicit checks for required-when-other-option-is-set parameters. "Thanks for adding this error, this would prevent the code from silently ignoring malformed `--fs` parameters."
**How to spot:** `parser.is_set(x).then(|| parser.get(x).unwrap())`; `.parse().unwrap()` on a CLI value; validation of one CLI option done inside a device's `new()`.

### R19. PR must be rebased on `main` (not merged) before review — PR hygiene
**Severity:** major
**Rule:** Force-pushing a rebased branch is the project workflow; never merge `main` into a feature branch. Each PR is reviewed against `git diff <base>...HEAD`. Apply review changes as commits, then squash/fixup before merge as instructed.
**Why:** rbradford / sboeuf cite reviewer-confusion from merge-commits; `git bisect` and the per-commit-builds rule rely on a linear history.
**How to spot:** Merge commits in the PR's commit list; CI rerun complaints about an out-of-date base.

## Minor

### R20. Subject lines and prose: imperative, no trailing period, consistent casing — Style
**Severity:** minor
**Rule:** Commit subject = `crate: Imperative summary` (no trailing `.`). Body uses `Cloud Hypervisor` (not `cloud-hypervisor`) in prose. `virtio-fs` not `FS`. Spelling matters — `s/lead/leaf/`, `s/gernal/generic/`, etc. are constantly flagged.
**Why:** Huge volume of `Typo:`/`s/.../.../`/`Nit:` comments in the data.
**How to spot:** Capitalisation inconsistencies, trailing period in subject, double `Signed-off-by:`, typos.

### R21. Match existing local style: getters as `foo()`, setters as `set_foo()` — Style
**Severity:** minor
**Rule:** Follow Rust API guidelines for naming (`foo()` / `set_foo()`, snake_case modules, `Error` enum variants without redundant suffix), and the project's existing argument ordering. Don't introduce `getFoo()`/`bar_get()`.
**Why:** "Some general nit: Idiomatic getter/setter names for rust are respectively `foo()` and `set_foo()`."

### R22. Prefer destructuring/`if let`/`match` over `is_some()` + `unwrap()` — Idiom
**Severity:** minor
**Rule:** `if let Some(x) = opt { ... }` over `if opt.is_some() { ... opt.unwrap() ... }`. `match` over a chain of `if x == A else if x == B`. `.map().unwrap_or(default)` over `if let` when the closure body is tiny.
**Why:** Recurring suggestions to replace `is_set()` + `.unwrap()`, and to switch parser code to `if let Some(fd) = parser.get("fd")`.

### R23. `#[derive(Default)]` and `..Default::default()` over hand-rolled `new()` boilerplate — Idiom
**Severity:** minor
**Rule:** When a struct has many fields and most have natural defaults, derive `Default` and use struct-update syntax in tests/constructors. Consider a macro only when a pattern truly repeats and adds nothing but indirection (the data showed reviewers rejecting a `device_node!` macro as not improving readability).
**Why:** Several inline suggestions ("Wouldn't `DeviceNode { id, ..Default::default() }` work as well?") plus the macro-vs-function discussion.

### R24. Document the *why*, not the *what*, in code comments — Maintainability
**Severity:** minor
**Rule:** New non-trivial blocks (especially mount sequences, FDT layout, ACPI table construction, vfio-user handshakes) need a top-of-block comment explaining *why* the sequence is what it is. Don't paste duplicate comments across similar functions.
**Why:** Recurring "this sequence of mounts is pure black magic" / "add a high-level explanation about what's happening in `setup_mounts()`" / "duplicated comments add nothing."

### R25. Reference the upstream issue/spec when porting code — Maintainability
**Severity:** minor
**Rule:** When porting from crosvm/QEMU/Linux or implementing a spec section, cite the source in a comment and the commit message. One file per commit when feasible.
**Why:** sboeuf's repeated requests to "explicitly say what each file's purpose is in each commit message" and "since we want to keep alignment with crosvm upstream..." reasoning.

### R26. Keep PR scope tight; spin follow-ups into a tracked issue — PR hygiene
**Severity:** minor
**Rule:** Defer larger refactors and "while we're here" cleanups into a follow-up PR with a tracking issue. Note the deferred work in the original PR description.
**Why:** Many reviews explicitly say "this should be a follow-up PR" / "open a separate issue for this" — the maintainers prefer narrow, mergeable PRs.

### R27. Trim LLM/AI-generated waffle before submitting; declare AI assistance in the commit trailer — PR hygiene / Style
**Severity:** major
**Rule:** If AI tooling (Claude, Codex, Copilot, GLM) contributed materially to a commit, add an `Assisted-by: <Tool>:<model>` trailer (one line per tool, matching the existing `Signed-off-by:` shape) so reviewers can weight scrutiny appropriately. Before submitting, strip AI tells: verbose "this function does X, then Y, then Z" doc-blobs that only restate the code, decorative separator comments (`// ─── SECTION ─────`), duplicated safety/rationale text pasted across similar sites, and one-line comments on obvious methods. The comment budget is *why*, not *what* (see R24).
**Why:** Reviewers now routinely bounce PRs with tags like "Claude slop!", "I don't think we need the waffley AI added comment", "This rather excessive comment is probably an LLM artifact", and "I'm going to stop the review here — please go through and trim the excessive comments whether they be AI generated or not." Maintainers also ask for consistent Assisted-by lines ("in this commit message you have your Assisted-by lines merged but in other commits each tool got its own line"). Undeclared AI content erodes trust; overly-verbose AI comments create maintenance debt and hide real design intent.
**How to spot:** Doc/comment prose that reads like a paragraph explaining the neighboring 5 lines of code; decorative Unicode/box-drawing separator comments; identical multi-line rationale duplicated across similar callers (see R24); commits touching non-trivial logic with no `Assisted-by:` trailer despite AI-shaped output; PR descriptions with checklist / marketing-style structure that doesn't match the project's PR template.
**Examples:** cloud-hypervisor "Claude slop! There is an `AtomicBitmap` you can reuse in vm-memory" thread, `Assisted-by: Claude:Opus-4.8` commit trailers now dominant in the log.

### R28. Trim fully-qualified `std::`/`core::` paths — Style
**Severity:** minor
**Rule:** Don't spell out `std::mem::size_of`/`std::result::Result`/`std::io::Error` at the use site when a top-of-file `use` would work. The crate-wide `#![expect(clippy::absolute_paths)]` bypasses that were added years ago are being systematically removed (`crate: trim qualified paths` commits across `hypervisor`, `vmm`, `arch`, `net_util`, `vhost_user_block`, `vhost_user_net`, `vm-virtio`, `pci`, `virtio-devices`). New code should not add more absolute paths.
**Why:** Recurring reviewer feedback: "Trying to avoid absolute paths (I will just flag this once and let you find and fix the others)", "All these PRs are trying to remove them so we should avoid adding more!", "nit: We're trying to get rid of absolute `std::` prefix calls". Absolute paths also visually clutter dense VMM code.
**How to spot:** Bare `std::...`/`core::...`/`std::result::Result` at a use site when a matching `use` already exists in the file; mixing `use std::mem::size_of;` with a later `std::mem::size_of::<T>()` call.
**Examples:** cloud-hypervisor `crate: trim qualified paths` series (hypervisor, vmm, arch, vm-virtio, net_util, virtio-devices, vhost_user_*).

### R29. Choose `std` over `core`; keep terminology and naming consistent within a change — Style
**Severity:** minor
**Rule:** Use `std::...` rather than `core::...` in this codebase (it is not `no_std`). Within one PR / one subsystem, pick one term (`worker` vs `thread`, `on-demand` vs `lazy` vs `fast`, `Owned` vs `Vmm` for an enum variant) and use it everywhere — including CLI parameters, log messages, doc comments, and event names.
**Why:** "this codebase just uses std over core (if we have code that might ever be no_std I can understand that but I would prefer std everywhere)", "Mix terminology here 'Migration worker' vs 'Migration thread' — in the codebase do we use worker or thread? Let's try and be consistent", "Mixing fast, lazy and on-demand all for the same thing. Pick one and use it consistently — we use `ondemand` in the code base right now."
**How to spot:** New `use core::...` or `core::mem::...` where `std::...` is available; the same concept referred to by different names in the same PR (parameter vs event vs comment); enum variants named after the holder in some places and the state in others.
**Examples:** cloud-hypervisor migration-worker/thread and `postcopy` mode-naming threads (PR #8021 / #8259), "Yuck! More core and explicit drop." recurring across the CPU-profile PR series.

## Non-actionable (excluded)

_Roughly 8,000–9,000 of the 39,366 entries are not actionable rules for a reviewer evaluating a Rust diff. They include:_

- ~5,200 `issue_comment` and most `conversation` entries that are user-support Q&A (Ubuntu version mismatches, `lsblk` dumps, networking setup help, "thanks, will fix").
- ~8,300 `commit` entries whose body is just `crate: One-line summary\n\nSigned-off-by:` with no review-applicable content (already digested into R7/R20).
- Most `description` entries (1,003) are simply PR descriptions that restate the diff.
- "Approved" / "LGTM" / emoji `summary` entries.
- Documentation-only PR threads (network config, hugepage setup) that produce no reviewer rule beyond R20/R24.
- `discussion_body` / `discussion_comment`: this repo has no GitHub Discussions enabled (0 entries of either kind), so RFC-style design rationale was harvested from long conversation threads instead.

These were sampled to confirm they don't change severity assignments, then excluded.
