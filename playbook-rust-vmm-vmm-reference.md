# rust-vmm/vmm-reference Reviewer Playbook

_Generated from 1,759 entries (1,029 inline / 123 conversation / 61 summary / 91 description / 235 commit / 82 issue_body / 138 issue_comment / 0 discussion_body / 0 discussion_comment) by ~30 contributors. Top voices: andreeaflorescu, lauralt, alxiord, alexandruag, gabhijit. Last updated: 2026-07-09._

## How to use this playbook
Walk every rule against the diff. Cite the rule number (e.g. R7) and link
to an example from this repo when flagging an issue. vmm-reference is a
minimal VMM that stitches rust-vmm crates together as a *working reference*;
maintainers consistently push back on anything that would degrade its value
as didactic, upstream-ready code (unjustified unsafe, hidden panics, magic
numbers, sloppy commits, tests that don't actually exercise the VMM).

## Blocker

### R1. Document why every `unsafe` block is sound — Memory safety / FFI
**Severity:** blocker
**Rule:** Every `unsafe { ... }` block (including `libc::*` calls and KVM ioctls like `set_user_memory_region`) must be accompanied by a comment that explains how each safety precondition is upheld; don't rely on the upstream rust-vmm safety doc — restate it locally.
**Why:** Reviewers repeatedly require a "this is safe because..." comment for `libc::mkfifo`, `set_user_memory_region`, and `as` casts; the function "cannot check that `userspace_addr` points to a valid memory region, nor that the memory region lives long enough."
**How to spot:** `unsafe {` without a preceding `// SAFETY:` comment; calls to `set_user_memory_region`, `mkfifo`, raw-pointer dereferences, `from_raw_parts*`, `as_ptr() as *const i8`.
**Examples:** [#111](https://github.com/rust-vmm/vmm-reference/pull/111#discussion_r600589604), [#11](https://github.com/rust-vmm/vmm-reference/pull/11#discussion_r509095499).

### R2. Don't `unwrap()` / `expect()` in non-test code without proving infallibility — Error handling
**Severity:** blocker
**Rule:** Production code must either propagate with `?` or be accompanied by a comment that proves the call cannot fail (e.g. "safe because the address allocator guarantees X"). `unwrap()` is acceptable in `#[test]` code and in tightly-scoped, documented infallible cases only.
**Why:** Recurring maintainer pushback: "Why is this `unwrap` safe?", "Can we use `?` instead of `unwrap` similar to `fn add_block_device()`?", "We shouldn't unwrap here and propagate the error. This allows us to write negative tests as well as printing nice errors to the user."
**How to spot:** `.unwrap()` or `.expect("...")` outside `#[cfg(test)]` / `tests/`; missing `// unwrap is safe because ...` comment; functions returning `Result` that could return an error via `?` instead.
**Examples:** [#11](https://github.com/rust-vmm/vmm-reference/pull/11#discussion_r510240790), [#161](https://github.com/rust-vmm/vmm-reference/pull/161#discussion_r715488547), [#197](https://github.com/rust-vmm/vmm-reference/pull/197#discussion_r766653554), [#219](https://github.com/rust-vmm/vmm-reference/pull/219#discussion_r911847633).

### R3. No silent panics in the VMM hot path — Error handling
**Severity:** blocker
**Rule:** `panic!`, `assert!`, array indexing (`gdt_table[x]`), `libc::exit`, and clap's panicking variants are forbidden on paths reachable from `main` after CLI parsing succeeds. Return a typed error and let the caller decide. CLI parsing should use `get_matches_from()` (which prints help + exits cleanly) rather than `expect(...)` that prints an ANSI-coloured stack trace.
**Why:** "I don't think the code should panic here. It's just an error that can be propagated further up." "We should return an error instead of panic. Same for all the panics in this file." The default panic handler exits with 0 — a panic in a forked child silently looks like success.
**How to spot:** `panic!(`, `unreachable!(`, raw indexing where `.get(...).ok_or(...)?` would do, `libc::exit`, `process::exit` outside of `main`/error-path teardown.
**Examples:** [#11](https://github.com/rust-vmm/vmm-reference/pull/11#discussion_r493331535), [#21](https://github.com/rust-vmm/vmm-reference/pull/21#discussion_r522812264).

### R4. Use checked arithmetic on guest-controlled or boundary values — Memory safety / Correctness
**Severity:** blocker
**Rule:** Additions, multiplications, and subtractions involving sizes/addresses/irq counts must use `checked_*` (or have a comment proving they cannot overflow) and return an error on overflow. Tests should exercise `u32::MAX`/`u8::MAX` to lock the behaviour in.
**Why:** "We should check that this addition does not overflow and return an error in case it does." "You should add a test where the max is `u32::MAX` and check for overflow." "We should also have a test for checking the extreme values as well so that in the future if the check is gone we still don't get an overflow."
**How to spot:** `a + b`, `a * b`, `last_addr - first_addr` involving `GuestAddress`, sizes, vcpu counts, irq numbers without a `checked_` variant or accompanying overflow proof; absence of a max-value unit test.
**Examples:** [#222](https://github.com/rust-vmm/vmm-reference/pull/222#discussion_r921047152), [#227](https://github.com/rust-vmm/vmm-reference/pull/227#discussion_r943514967), [#184](https://github.com/rust-vmm/vmm-reference/pull/184#discussion_r742031556).

### R5. Justify every numeric cast (`as u32`, `as i32`, etc.) — Memory safety / Correctness
**Severity:** blocker
**Rule:** Every `as` cast that can truncate or change sign (`u64 as u32`, `usize as u32`, `u32 as i32`) must have a comment explaining why it is safe, or be replaced with `try_into()` + error propagation. Prefer choosing the right type upstream (e.g. `u8` for vcpu id) over compensating with casts.
**Why:** "Would it be better to have `vcpu_id` and `cpu_count` as `u8` for example, so we would avoid possible unsafe `as u32`s below?" "Converting from a `usize` to a `u32` is not implicitly safe, we should explain why it is safe or in case it's not, think about how to make things safe." "Can we add a comment here explaining why the conversion from `u64` to `u32` is safe?"
**How to spot:** `as u8`, `as u16`, `as u32`, `as i32`, `as usize` in non-test code without a justifying comment; types chosen wider than necessary at struct definitions that force casts at call sites.
**Examples:** [#227](https://github.com/rust-vmm/vmm-reference/pull/227#discussion_r943516090), [#222](https://github.com/rust-vmm/vmm-reference/pull/222#discussion_r921076488).

### R6. Tests must actually exercise the code under test — Testing
**Severity:** blocker
**Rule:** Integration tests cannot use `subprocess.Popen` and assume success; they must wait for completion and assert on exit code/output. Replacing `--memory` with `blah` must make the test fail. Add a panic hook that exits forked children with a non-zero code.
**Why:** "I checked again, the test is still passing if, for example, we replace `run` with `blah` in `vmm_cmd`. In this case, the test is not useful." "The default panic handler exited with 0, so the parent process thought the child was on the happy path."
**How to spot:** `subprocess.Popen` without `.wait()` + return-code assert; tests that pass on obviously-broken inputs; `fork()` without `panic::set_hook` that exits non-zero; assertions placed *after* `fork()` instead of before.
**Examples:** [#11](https://github.com/rust-vmm/vmm-reference/pull/11#discussion_r486953491), [#11](https://github.com/rust-vmm/vmm-reference/pull/11#discussion_r487037732).

### R7. Every public `Error` type implements `std::error::Error` — Error handling / API design
**Severity:** blocker
**Rule:** Every error enum exported from a crate in this workspace must `impl std::error::Error` (typically via `thiserror::Error` or manual `Display` + `Error`), so callers can wrap it in `anyhow::Error` or chain it via `source()`.
**Why:** Codified by maintainer commit message: "Every error type in Rust should implement `std::error::Error` otherwise they can be wrapped in `anyhow::Error` (or make a wrapper easily)." This is a recurring rust-vmm publishing requirement.
**How to spot:** `pub enum Error { ... }` without `derive(thiserror::Error)` or manual `impl Error for ...`; missing `Display` impl; inner errors stored as `String` instead of the typed source error.
**Examples:** commit `impl std::error::Error for Error types of vm-vcpu` by cecton.

### R8. Don't add binary blobs (kernels, rootfs images) to git — Build / hygiene
**Severity:** blocker
**Rule:** Built kernels, rootfs images, or any binary artifact go to S3 / `resources/` build scripts, not into the git tree. `Cargo.lock` for library crates likewise stays out.
**Why:** "We should not add binary blobs to GitHub: vmlinux-hello-busybox, vmlinux-hello-busybox-halt". "I think this `Cargo.lock` should be removed because `cli` is a library crate."
**How to spot:** New large binary files in `resources/`, `src/`; `Cargo.lock` added inside a library crate (only the workspace root / binary crate should commit it).
**Examples:** [PR #11 review summary](https://github.com/rust-vmm/vmm-reference/pull/11), Cargo.lock discussion in #21.

## Major

### R9. Replace magic numbers with named `const`s — Style / Correctness
**Severity:** major
**Rule:** Hard-coded addresses (`0x60`, `0x64`, mmio offsets), queue indices, irq numbers, vcpu counts, and serial line numbers must be named `const`s, ideally co-located with the device they belong to and reused (don't define the same constant twice across `vmm` and a device crate).
**Why:** "Can you add a comment here saying that the magic number 4 is the typical line number used for serial port 1?" "Since it's hardcoded, it would be better to declare it `const` somewhere." "I would use the values from `vmm`, and rename them if needed. Defining the constants twice is a bit confusing IMHO." "Let's define constants for the queue index, same as we do for the net device."
**How to spot:** Bare numeric literals in non-test code (especially in `mmio`, `vcpu`, `boot`, device-handler files); identical numbers re-declared in two places; constants without a doc comment explaining the magic value.
**Examples:** [#11](https://github.com/rust-vmm/vmm-reference/pull/11#discussion_r510165245), [#215](https://github.com/rust-vmm/vmm-reference/pull/215#discussion_r838582413), [#229](https://github.com/rust-vmm/vmm-reference/pull/229#discussion_r955015587).

### R10. One commit = one logical change; obey rust-vmm commit-message rules — Commit hygiene
**Severity:** major
**Rule:** Each commit does *one* thing, has a short imperative subject, a body explaining *why*, references issues via `Fixes #N`, ends with `Signed-off-by:`. Unrelated changes go in a separate commit even if it means a rebase. PR mixing refactor + feature + dep bump must be split.
**Why:** "Would be nice to move this fix to a separate commit and explain a bit what is it about." "When doing the squash, please leave this change in a separate commit as it is only mildly related to the rest of the changes." "Can you also update the commit message to say 'Fixed the build resources pipeline' in the summary, and then add details in the description as well..." "nit: would be nice to mention in the commit message that it `Fixes ...`."
**How to spot:** PRs with one giant commit mixing concerns; commit subjects that say *what* changed but not *why*; commits without `Signed-off-by:`; missing `Fixes #N` when the PR resolves an issue.
**Examples:** [#168](https://github.com/rust-vmm/vmm-reference/pull/168#discussion_r727987889), [#197](https://github.com/rust-vmm/vmm-reference/pull/197#discussion_r766567590), [#217](https://github.com/rust-vmm/vmm-reference/pull/217#discussion_r915937728).

### R11. Return errors from CLI / config parsing; don't smush every failure into one string — Error handling / UX
**Severity:** major
**Rule:** CLI / config parsers must produce typed errors that distinguish error cases. Don't `map_err(|_| "Failed to parse command line arguments")`. Use clap's `get_matches_from()` (not `get_matches_from_safe()` + `expect`) so the user sees a useful message. `validator()` errors must be propagated, not swallowed.
**Why:** "I think it's a pretty bad user experience if we log only 'Failed to parse command line arguments' for each type of command line error." "The errors returned by `validator()`s should be propagated here." "Call `get_matches_from()` instead of `get_matches_from_safe()` which will nicely log an error message."
**How to spot:** `map_err(|_| "literal string")?`; `expect(` in `main`; CLI errors that collapse multiple variants into one; `clap` `validator` closures whose error string is thrown away.
**Examples:** [#21](https://github.com/rust-vmm/vmm-reference/pull/21#discussion_r520541843), [#21](https://github.com/rust-vmm/vmm-reference/pull/21#discussion_r522812264).

### R12. `#[cfg(target_arch = "...")]` belongs at the smallest scope and in the right place — Build / cross-compilation
**Severity:** major
**Rule:** Don't `#[cfg]`-gate a whole module when only one `use` needs gating; conversely, don't leave shared code under an arch-specific `cfg`. Top-level crate manifests already gate `x86_64`-only crates — don't re-gate inside. The `vm-vcpu-ref` x86_64 vs aarch64 split is canonical.
**Why:** "Is it the goal that `#[cfg]` is applied only to `use vm_vcpu_ref::x86_64::gdt::{...}` and not to `use vm_vcpu_ref::x86_64::mptable;`? Or both `use`'s should be conditionally compiled?" "I don't think this is needed, the top-level crate configuration is already set to `x86_64`-exclusive."
**How to spot:** `#[cfg(target_arch = "x86_64")]` inside a crate whose `Cargo.toml` already restricts to x86_64; arch-gated `use` statements that are inconsistent with the items they import; missing `#[cfg]` on items only valid on one arch.
**Examples:** [#167](https://github.com/rust-vmm/vmm-reference/pull/167#discussion_r735680485), [#161](https://github.com/rust-vmm/vmm-reference/pull/161#discussion_r716639808).

### R13. Pin and update rust-vmm dependencies as a single, explained commit — Cargo / dependency hygiene
**Severity:** major
**Rule:** Bumping `linux-loader`, `vm-memory`, `vmm-sys-util`, `kvm-ioctls`, `kvm-bindings`, `event-manager`, `vm-virtio`, `vm-device`, `vm-superio` requires (a) a single commit covering all coordinated bumps, (b) a commit body listing each crate and why, (c) removal of any `[patch]` once the upstream version is published, (d) the same version everywhere in the workspace.
**Why:** Modelled by maintainer commits like `update dependencies to the latest available ver` enumerating each bump and reason. "Hmm looks like we are using two different `vm-memory` versions right now. Can you update to using only 0.8.0 (preferably in a separate commit or even PR)?"
**How to spot:** Multiple rust-vmm crates bumped across separate commits without rationale; lingering `[patch.crates-io]` entries pointing at git; conflicting versions of the same dep in different workspace members.
**Examples:** commit `update dependencies to the latest available ver`; vm-virtio path-update commit by bornablazevic.

### R14. Don't pull in heavyweight deps for trivial wrappers — Cargo / dependency hygiene
**Severity:** major
**Rule:** Don't add a new top-level dependency to do something `libc` (already present) can do with a tiny safe wrapper. If you do, justify it in the commit message and consider whether the wrapper belongs in the local `utils` crate.
**Why:** "I think `nix` is a pretty big (new) dependency to pull in just for named pipes. `libc` is already a dependency and a basic safe wrapper over `libc::mkfifo` could be added to the `utils` crate." "Since this is a pretty huge dependency [clap], a future improvement here would be to have our own arg parser."
**How to spot:** New entries in `Cargo.toml` that overlap functionally with already-present deps; one-call wrappers around `libc::*` that justify a whole new crate.
**Examples:** [#111](https://github.com/rust-vmm/vmm-reference/pull/111) (nix vs libc + utils wrapper).

### R15. Add unit tests next to the code — Testing
**Severity:** major
**Rule:** New public functions, new error variants, and new device features need unit tests in the same crate. The integration tests in `tests/test_run_reference_vmm.py` are *not* a substitute for crate-level tests. Coverage config (`coverage_config_*.json`) must be updated when coverage changes.
**Why:** Recurring: "Should we write some tests for these ones?" "Can we add tests for these, similar to the serial ones?" "Would it be possible to test other error conditions as well, e.g. `WriteMpfIntel`, `WriteMpcCpu`?" "Can you please update the coverage value in the coverage config file to 61.4 so we can merge the PR?"
**How to spot:** New `pub fn` without a corresponding `#[test]`; new `enum Error { ... }` variant unreachable from any test; PR that adds code but doesn't touch `coverage_config_*.json`.
**Examples:** [#37](https://github.com/rust-vmm/vmm-reference/pull/37#discussion_r530296790), [#56](https://github.com/rust-vmm/vmm-reference/pull/56#discussion_r556559311).

### R16. Hold shared KVM/VM resources behind `Arc` so devices can register fds — API design / Concurrency
**Severity:** major
**Rule:** `VmFd`, the device bus, and similar shared resources should be held as `Arc<...>` and exposed via a `clone()` accessor so devices can register `irqfd`/`ioeventfd` themselves rather than going through a giant central `Vmm` method.
**Why:** "Can we hold this as an `Arc<VmFd>`, and add a method that allows creating clones from the outside? I think it's sometimes useful to pass an `Arc<VmFd>` to other entities as well, so they can register irqfds, ioeventfds, and maybe perform other calls as well on their own?"
**How to spot:** `VmFd` owned by `Vmm` and only accessed via opaque wrapper methods; device constructors that take a `&mut Vmm` instead of `Arc<VmFd>` + `Arc<Mutex<Bus>>`.
**Examples:** [#32 design discussion](https://github.com/rust-vmm/vmm-reference/pull/32) referenced in inline comments.

### R17. Treat vmm-reference as upstreaming pipeline; refactor towards crates.io-shape — API design
**Severity:** major
**Rule:** Code in `vm-vcpu-ref`, `vm-vcpu`, `arch`, `devices` is being prepared for crates.io. New public APIs must look upstream-ready: small surface, documented, no leaking of vmm-reference-internal types. The newtype pattern is only for single-inner-type wrappers — use a named struct with named fields for two-field wrappers.
**Why:** Maintainer commit: "create vm-vcpu-ref crate ... This is going to be eventually published to crates.io." "This is making the code hard to read. We've been using the newtype pattern only for when we have one type as inner type. Since we are now having 2 types here, we should define it as a struct with named fields." "It's not a good practice to have phantom functions (functions that do not belong to any object)."
**How to spot:** `pub struct Foo(pub A, pub B)` with two unrelated fields; free functions taking `(serial: &Foo, ...)` that should be `impl Foo`; public APIs returning internal types like `Vmm`-specific configs.
**Examples:** [#111 serial wrapper refactor](https://github.com/rust-vmm/vmm-reference/pull/111#discussion_r600617832), [#149 mod.rs split](https://github.com/rust-vmm/vmm-reference/pull/149).

### R18. Validate / propagate errors from internal helpers; don't leave UB-shaped APIs — API design / Soundness
**Severity:** major
**Rule:** If an internal helper produces undefined VMM state on failure, document that "errors from this function must be immediately returned" and prefer designs that make the contract enforceable in types. Consider consuming `self` for state-mutating constructors so a malformed object is never returned.
**Why:** "Since this is an internal function, I think I would rather add a comment instead and say that the errors coming from this function must be immediately return because otherwise you end up in an undefined state." "I wonder if it's safer to have this method consume `self` instead of mutating it in place. ... a malformed object is never returned."
**How to spot:** `fn configure(&mut self) -> Result<...>` where partial mutation leaves the object in a bad state; missing docs on functions whose errors must be fatal.
**Examples:** vcpu `from_state` discussion in `src/vm-vcpu/src/vcpu/mod.rs`.

### R19. Don't paper over clippy warnings — silence them properly — Style / clippy
**Severity:** major
**Rule:** `cargo clippy --all-targets --workspace` must pass on x86_64 and aarch64. When a clippy lint conflicts with cross-arch needs (e.g. `unnecessary_mut`), use the smallest-scope `#[allow(clippy::...)]` with a comment explaining why. Don't disable clippy globally or skip it on tests — clippy must run on tests too.
**Why:** "I've decided to keep `mut` here, because otherwise the clippy check would fail for x86 due to the unnecessary `mut` when defining the kvm object" (with a CI link). "I don't think clippy runs on tests..." Recurring `nit: clippy warning` comments on small things (digit grouping, single-char patterns).
**How to spot:** New `#![allow(clippy::...)]` at crate root; clippy warnings ignored; clippy not configured for the `tests/` target.
**Examples:** [#184](https://github.com/rust-vmm/vmm-reference/pull/184#discussion_r741951979), [#37](https://github.com/rust-vmm/vmm-reference/pull/37#discussion_r530296790).

### R20. Tighten clean-up / lifetime of KVM-mapped resources — Resource management
**Severity:** major
**Rule:** Shadowing a `KvmRunWrapper` (or any wrapper around an mmap'd region or fd) does **not** drop the previous instance until end-of-scope. Use explicit scopes (`{ ... }`) or `drop()` to force teardown between iterations, especially in tests that loop over vcpu counts.
**Why:** "I put a breakpoint in `KvmRunWrapper::drop` and it's never called until the end of the function, unless we explicitly enforce scopes." Important because the 256th vcpu mmap may `ENOMEM`.
**How to spot:** `let x = ...; ...; let x = ...;` in a loop where `x` wraps a mapped region/fd; absence of `drop(x)` or `{}`-block around hot-mapped resources in stress tests.
**Examples:** vcpu stress tests in `src/vm-vcpu/src/vcpu/mod.rs`.

### R21. Don't reinvent rust-vmm building blocks; depend on them — Architecture
**Severity:** major
**Rule:** Before adding helpers for memory layout, irq allocation, GDT, mptable, etc., check whether the upstream rust-vmm crate (`vm-memory`, `vm-allocator`, `linux-loader`, `vm-fdt`, `vm-superio`) covers it. If it doesn't, open an issue in *that* crate first.
**Why:** "Some of the functions part of the `Environment` trait are provided for other products via the `vm-allocator`, we should see if this is still compatible with the trait." "I think we can now use the upstream one. I'll update it." "Hmm I think we are already checking this thing in the upstream function, do we need to do this in two places?" Repeated tracking issues to "use upstream X once published."
**How to spot:** New helper modules whose names overlap with rust-vmm crates (`memory.rs`, `allocator.rs`, `fdt.rs`); duplicate validation already done upstream.
**Examples:** [issue #120](https://github.com/rust-vmm/vmm-reference/issues/120) (dependabot config), [issue #125](https://github.com/rust-vmm/vmm-reference/issues/125), [issue #129](https://github.com/rust-vmm/vmm-reference/issues/129).

## Minor

### R22. Use `&str` (or `&[String]`) for read-only string args — Performance / Style
**Severity:** minor
**Rule:** Function parameters that are read-only strings should be `&str`; collections of strings should be `&[String]` rather than `Vec<String>` or owned `String`. Avoid `.to_string()` / `.clone()` chains in argument plumbing.
**Why:** "Using `&str` instead of `String` is a really nice change, good catch! It would be nice to have it as a separate commit since it is not directly related to the Builder." "Can we avoid this `map()` and have a `&[String]` for `cmdline_args` argument type?"
**How to spot:** `fn foo(s: String)` where `s` is never mutated; `args.iter().map(|s| s.to_string())` chains; constructors taking `String` when `Into<String>` or `&str` would do.
**Examples:** [#67 Builder refactor](https://github.com/rust-vmm/vmm-reference/pull/67).

### R23. Reserve `test_` prefix for actual tests — Testing / Style
**Severity:** minor
**Rule:** Functions named `test_*` are reserved for `#[test]` items. Helper functions inside or outside tests should use `check_`, `verify_`, `assert_*_helper` etc.
**Why:** "nit: rename to `check_` or some other name. We reserve `test_` for tests."
**How to spot:** `fn test_something(...)` that is *not* annotated with `#[test]`; helper called from multiple `#[test]` functions that itself starts with `test_`.
**Examples:** [#37](https://github.com/rust-vmm/vmm-reference/pull/37#discussion_r530305523).

### R24. Use the `_err` / `unwrap_err` convention for failure tests — Testing / Style
**Severity:** minor
**Rule:** When asserting on a failing call in tests, name the binding `something_err` and prefer `let err = foo(...).unwrap_err(); assert_eq!(err, ExpectedError::X);` instead of `assert!(foo().is_err())`.
**Why:** "We typically name these `something_err` (replacing something with the appropriate name) and call `unwrap_err` on the initialization line. Would you mind updating this so that we are consistent with the existing coding style?" "We don't need to explicitly check `is_ok` because `unwrap` will panic in case of an error."
**How to spot:** `assert!(result.is_err())`, `assert!(result.is_ok())`, or `let _ = foo(); assert!(...)`-style negative checks.
**Examples:** [#67](https://github.com/rust-vmm/vmm-reference/pull/67) test naming discussion.

### R25. Group digit literals consistently — Style / clippy
**Severity:** minor
**Rule:** Numeric literals should use `_` for readability per clippy's `inconsistent_digit_grouping` / `large_digit_groups`. Hex constants for addresses are conventionally `0x1000_0000`.
**Why:** "nit: I think clippy is suggesting to group the bytes like this: `0x1000_0000`" with link to clippy lints.
**How to spot:** `0x10000000`, `1000000000`, mixed `0x1000_00` and `0x1_000_000` in the same diff.
**Examples:** [#56](https://github.com/rust-vmm/vmm-reference/pull/56#discussion_r556562741).

### R26. Doc comments accurate, no leftover comments — Documentation
**Severity:** minor
**Rule:** Doc comments and inline comments must match the current code: rename when the parameter is renamed (`focal` -> `version`), drop leftover `TODO` markers that are no longer relevant, update arg lists when args change. `cargo doc --open` must produce no broken intra-doc references.
**Why:** "This comment doesn't seem accurate since we are checking here an invalid arg (`foobar`), not an invalid kernel config error case." "nit: leftover comment?" "The arguments list should be updated with this one." "Running `cargo doc --open` seems to raise a few warnings because of the references here." "Is the comment above still accurate?"
**How to spot:** Doc comments referring to old parameter names; TODOs already addressed; `cargo doc` warnings; arg lists out of sync with signatures.
**Examples:** [#149](https://github.com/rust-vmm/vmm-reference/pull/149#discussion_r677546905), [#111](https://github.com/rust-vmm/vmm-reference/pull/111#discussion_r600609870).

### R27. Choose descriptive type-parameter / generic names — Style / Readability
**Severity:** minor
**Rule:** Prefer descriptive generic names over single-letter names when the type carries meaning (`W: Write` is fine; `M` for "memory or whatever" is not). Pick one case style (`f` vs `F`) and be consistent.
**Why:** "`M` is not very descriptive, I prefer to use types that are more descriptive to what they actually represent." "nit: for consistency I would go with either `f` or `F` everywhere."
**How to spot:** `<M, T, U>` where the names don't say what they're for; mixed-case single-letter generics in the same signature.
**Examples:** scattered nits in [#111](https://github.com/rust-vmm/vmm-reference/pull/111).

### R28. Whitespace, formatting, trailing punctuation — Style
**Severity:** minor
**Rule:** `rustfmt` and Python `black`/`flake8`-clean. End full-sentence comments with a full stop. White space before fn definitions. Avoid stray `println!` debug leftovers.
**Why:** Steady drip of `nit: full stop.`, `nit: white space needed before function definition.`, `nit: missing ")"`, `Apparently that's how we merged the arm POC, but I'll still delete this println`.
**How to spot:** `rustfmt --check` diff; debug `println!` / `dbg!` in source; missing blank line before `fn`.
**Examples:** [#161](https://github.com/rust-vmm/vmm-reference/pull/161).

### R29. Prefer `?` chaining and combinators over nested `match` — Style
**Severity:** minor
**Rule:** Use `?`, `and_then`, `ok_or_else`, `map_err` instead of explicit `match { Ok(_) => ..., Err(e) => return Err(...) }`. Watch out for clippy's preference of `ok_or_else(|| ...)` over `ok_or(...)` when the error construction is non-trivial.
**Why:** "We can chain an `and_then` here to simplify the code that initializes the `SerialConfig`." "Somehow `clippy` always complains that I should use `.ok_or_else(|| {...})` with a closure instead of creating an error value."
**How to spot:** `match foo() { Ok(v) => v, Err(e) => return Err(e.into()) }`; `.ok_or(MyError::new(format!(...)))` with allocation in the eager arg.
**Examples:** [#67](https://github.com/rust-vmm/vmm-reference/pull/67), [#161](https://github.com/rust-vmm/vmm-reference/pull/161#discussion_r715491323).

### R30. Group `cfg` blocks deliberately; consider `if cfg!(...)` only where appropriate — Style
**Severity:** minor
**Rule:** When you have `if arch == "x86_64" { ... } else if arch == "aarch64" { ... }`, prefer constructing the config from the arch value or `#[cfg]`-gating the whole block. Keep `#[cfg]` blocks visually grouped at the top of the file or per-module.
**Why:** "I think you can construct `KERNEL_CFG` based on the arch value, instead of having this if else." "This if/elseif is missing formatting. The code inside the blocks should be aligned with one tab more to the right."
**How to spot:** Long `if/else if` chains on `target_arch`; mis-indented blocks under `#[cfg]`.
**Examples:** kernel config script discussions in [#158](https://github.com/rust-vmm/vmm-reference/pull/158).

### R31. Logging is configurable and level-appropriate — Logging / observability
**Severity:** minor
**Rule:** Log levels are not hard-coded; init takes a parameter (default `LevelFilter::Debug`). Don't `println!` for errors or info — use the `log` macros.
**Why:** "We can have this as a parameter for the init function, and have a default for it (which can be `LevelFilter::Debug`). This would make it easier to extend it."
**How to spot:** Hard-coded `LevelFilter::Info` at init; `println!`/`eprintln!` used in lieu of `log::error!`/`log::info!`.
**Examples:** logging init discussion across PRs.

## Non-actionable (excluded)
Approximately 200–230 entries are non-actionable for a code reviewer: pure conversational acknowledgements ("Done.", "Updated.", "Thanks!"), `LGTM`-style summary reviews (~15 in `summary`), partial-review progress markers ("Review still in progress", "I'll finish the review tomorrow"), PR descriptions that are pure narrative without normative content (most of the 91 descriptions), and tracking issues that are pure todo lists (many of `82` issue_body entries — e.g. "Add aarch64 PE image support", "Bump vm-superio") which describe work items rather than review patterns. These were skimmed for recurring topics (which informed R12, R13, R21) but produced no standalone rules. Long expository commit messages were sampled for *why* (R7, R10, R13, R17) and otherwise treated as project-state context.
