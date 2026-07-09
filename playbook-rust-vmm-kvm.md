# rust-vmm/kvm Reviewer Playbook

_Generated from 2,551 entries (1,018 inline / 482 conversation / 105 summary / 242 description / 463 commit / 67 issue_body / 174 issue_comment) by 115 contributors. Last updated: 2026-07-09._

This is the umbrella repo for `kvm-ioctls` and `kvm-bindings`. The crate is intentionally a thin, low-level wrapper around the KVM ioctl API — reviewers expect "what the kernel does" plus a Rust-idiomatic skin (no business logic, no extra validation that KVM already performs). Recurring reviewers: `andreeaflorescu`, `roypat`, `RuoqingHe`, `alxiord`, `acatangiu`, `sboeuf`, `rbradford`, `lauralt`, `dianpopa`.

## How to use this playbook
Walk every rule against the diff. Cite the rule number (e.g. R7) and link to an example from this repo when flagging an issue.

## Blocker

### R1. Any function that can violate memory safety must be `unsafe` — Memory safety / unsafe code
**Severity:** blocker
**Rule:** A safe Rust function must never let a caller cause UB. If correctness of a wrapper depends on size/layout assumptions the compiler cannot check (e.g. generic `get_one_reg::<T>`, raw pointer math into `kvm_run`, `mem::zeroed`/`MaybeUninit` of a `T`), either constrain `T` with an `unsafe` marker trait that the implementer must uphold, validate at runtime, or mark the function `unsafe` with a `# Safety` section.
**Why:** Multiple PRs (#190, #196, #201, #324) found soundness holes where a safe API let callers stack-corrupt or alias mutable references. Cloud Hypervisor shipped with an ARM memory-safety bug because of one such hole. `clippy::missing_safety_doc` is enforced in CI.
**How to spot:** New `pub fn` whose body contains `unsafe { ... }`, raw pointer casts, `ioctl_with_*`, `mem::zeroed::<T>()`, `MaybeUninit::<T>::uninit().assume_init()`, or a generic `T` passed by pointer to the kernel. Public traits whose impls govern unsafe behavior must themselves be `unsafe trait`.
**Examples:** [rust-vmm/kvm#190](https://github.com/rust-vmm/kvm/pull/190), [rust-vmm/kvm#196](https://github.com/rust-vmm/kvm/pull/196), [rust-vmm/kvm#201](https://github.com/rust-vmm/kvm/pull/201)

### R2. Every `unsafe { }` block needs a `// SAFETY:` comment — Memory safety / unsafe code
**Severity:** blocker
**Rule:** Place a `// SAFETY:` (with the literal `SAFETY:` prefix, not just "safe because") comment immediately before each `unsafe` block in non-test code explaining which invariants make it sound. Apply the same to `unsafe impl` and `unsafe trait`.
**Why:** A dedicated commit added the `SAFETY:` suffix project-wide; clippy's `undocumented_unsafe_blocks` / `missing_safety_doc` lints gate CI. Reviewers consistently push back when the prefix or rationale is missing.
**How to spot:** `unsafe {` without an adjacent `// SAFETY:` line; `unsafe fn` without a `# Safety` doc section; `unsafe impl` / `unsafe trait` without a justification comment. Tests are exempted.
**Examples:** [rust-vmm/kvm#190](https://github.com/rust-vmm/kvm/pull/190), [rust-vmm/kvm#201](https://github.com/rust-vmm/kvm/pull/201)

### R3. Don't widen kernel pointers or trust `mmap_size` you didn't compute — Memory safety / unsafe code
**Severity:** blocker
**Rule:** When dereferencing fields of `kvm_run` (especially `sync_regs`, IO data slices keyed by `data_offset` + `count * size`, or other variable-sized regions), prove the access stays within the `mmap`'d region whose size is owned by `KvmRunWrapper`. Don't mint `&mut` from `&` of the `kvm_run` pointer, and don't let users construct a `KvmRunWrapper` with an arbitrary `mmap_size`.
**Why:** Reviews on #190/#196 found that minting mutable refs from const refs is unsound and that `sync_regs` access has no guarantee the mmap was large enough; the agreed invariant is "`KvmRunWrapper::mmap_size` is correct, and all downstream code may rely on it."
**How to spot:** New code computing offsets into `kvm_run` via `as *mut u8 + offset`, new constructors for `KvmRunWrapper`, `&mut *(ptr as *const _ as *mut _)` patterns, or `slice::from_raw_parts_mut` over `kvm_run`.
**Examples:** [rust-vmm/kvm#190](https://github.com/rust-vmm/kvm/pull/190), [rust-vmm/kvm#196](https://github.com/rust-vmm/kvm/pull/196)

### R4. Prefer `EventFd` over raw `RawFd` in public APIs — API design
**Severity:** blocker
**Rule:** If a function takes an event file descriptor, accept `&EventFd` (from `vmm-sys-util`) rather than `RawFd`. Functions taking `RawFd` must be marked `unsafe` because the caller has to uphold the fd's validity and ownership invariants.
**Why:** Commit "replace RawFd with EventFd" makes this explicit: "Functions that receive RawFds need to be declared unsafe. In this particular case the functions were the ones handling EventFds for which we already have a safe wrapper."
**How to spot:** New signatures with `fd: RawFd` / `i32` for event-like fds; passing them through to `ioctl_with_ref` without an `unsafe fn` boundary.
**Examples:** commit "replace RawFd with EventFd" in the repo history.

### R5. Don't redefine constants or structs that live in `kvm-bindings` — Bindings hygiene
**Severity:** blocker
**Rule:** Pull `KVM_*` constants, `kvm_*` structs, and `KVM_CAP_*` IDs from `kvm-bindings`. Don't shadow them in `kvm-ioctls`.
**Why:** Reviewers consistently push back: "We don't need to redefine this here. It is already defined in `kvm-bindings`. To use it, we can import it." Duplication drifts from the kernel UAPI.
**How to spot:** `const KVM_MAX_CPUID_ENTRIES: u32 = …` (or any `KVM_*` name) defined in a PR; new `repr(C)` structs that mirror kernel ones.
**Examples:** inline comments on PR#12 and others.

### R6. New ioctl wrappers must gate on the correct `target_arch` — Architecture gating
**Severity:** blocker
**Rule:** Every method that wraps an architecture-specific ioctl needs a `#[cfg(target_arch = "…")]` that matches what the kernel actually supports. Doc examples, tests, and `Cap` variants follow the same gating. Don't carry `target_arch = "x86"` (32-bit) — rust-vmm dropped 32-bit support.
**Why:** A whole bundle of reviews (#275/#280/#288/#344/#345/#352) deal with RISC-V enablement and fixing wrong arch gates (e.g. `KVM_CAP_EXIT_HYPERCALL` was inadvertently allowed on ARM). 32-bit ARM KVM was removed upstream in 5.7.
**How to spot:** New `pub fn` near KVM ioctls without `#[cfg(any(target_arch = ...))]`; the cfg listing `"x86"` alongside `"x86_64"`; doc tests that won't compile on aarch64/riscv64.
**Examples:** [rust-vmm/kvm#275](https://github.com/rust-vmm/kvm/pull/275), [rust-vmm/kvm#344](https://github.com/rust-vmm/kvm/pull/344), commit "Drop x86 architecture support".

### R7. Don't panic on unknown VM exit reasons — Error handling
**Severity:** blocker
**Rule:** `VcpuFd::run()` must surface unknown `KVM_EXIT_*` reasons via a `VcpuExit::Unsupported(u32)` (or equivalent) variant rather than panicking. Same for other ioctls that may add reasons in newer kernels.
**Why:** Commit "ioctls: Don't panic on unsupported exit reason" — "in case the underlying KVM version is more recent than what is known and supported by the kvm-ioctls crate, … we don't want the vCPU run() to panic. A more elegant way of handling such situation is by propagating the exit reason up."
**How to spot:** `match exit_reason { … _ => panic!(...) }` or `unreachable!()` over kernel-supplied integers.
**Examples:** commit "ioctls: Don't panic on unsupported exit reason".

### R8. Add the relevant `CHANGELOG.md` entry in the same commit — Release hygiene
**Severity:** blocker
**Rule:** New public functions, `Cap` variants, breaking signature changes, and behavior changes must be recorded in `CHANGELOG.md` in the introducing commit (Added / Changed / Removed). Marking a previously-safe function `unsafe` is a breaking change and requires a version bump.
**Why:** "Just add the changelog entries in the commit that introduces the respective functions." Releases (#324, "Prepare new release for kvm-ioctls", `set_xsave` unsafe-marking) bumped the minor on breaking changes.
**How to spot:** PR adds a new `pub fn` / `pub enum` variant / changes a signature without touching `CHANGELOG.md`.
**Examples:** commit "Prepare new release for kvm-ioctls", [rust-vmm/kvm#324](https://github.com/rust-vmm/kvm/pull/324).

## Major

### R9. Use safe FAM wrappers (`FamStructWrapper`) for variable-length kernel structs — API design
**Severity:** major
**Rule:** Wrap any `kvm_*` struct that ends in a flexible array member with `FamStructWrapper<T>`. Don't roll a bespoke `Vec`-of-struct + manual length tracking.
**Why:** Commits "use safe fam-wrapper CpuId from kvm-bindings" and "kvm_irq_routing: add FamStruct wrapper" and follow-ups make this the project pattern (gated behind the `fam-wrappers` feature). Manual versions failed `PartialEq`/`Default` bound checks.
**How to spot:** A new ioctl wrapper accepting `Vec<kvm_foo_entry>` or `*mut kvm_foo` + length; missing `Default`/`FamStruct` impls on the wrapped type.
**Examples:** commits "use safe fam-wrapper CpuId from kvm-bindings", "kvm_irq_routing: add FamStruct wrapper", [rust-vmm/kvm#163](https://github.com/rust-vmm/kvm/pull/163).

### R10. Match Rust method names to the KVM ioctl — Naming
**Severity:** major
**Rule:** Strip the `KVM_` prefix, lowercase, snake_case. `KVM_CREATE_VCPU` → `create_vcpu`, `KVM_ARM_PREFERRED_TARGET` → `arm_preferred_target`, `KVM_GET_VCPU_MMAP_SIZE` → `get_vcpu_mmap_size`. Document the ioctl name in the doc comment.
**Why:** Stated repeatedly: "We should try to name methods as close as possible to the KVM ioctls that they provide wrappers for. Usually the names of all methods strip the `KVM_` prefix and use lower case." Exceptions (e.g. `register_irqfd`) are explicitly granted; new methods don't get them by default.
**How to spot:** New methods named after the concept rather than the ioctl, or that drop the architecture prefix where the ioctl carries one.
**Examples:** inline on PR#12 and PR#111.

### R11. Drop `get_` from idiomatic Rust getters — Naming
**Severity:** major
**Rule:** Use `foo()` / `foo_mut()` rather than `get_foo()` for accessors on structs we control. The KVM-ioctl-mirroring methods (R10) keep the kernel's `get_` because the ioctl itself is named that way (`KVM_GET_*`).
**Why:** Commit "kvm-bindings: get_nested_state -> nested_state" ("In Rust, it is uncommon to prefix getters with 'get'") and several inline nits.
**How to spot:** New non-ioctl method named `get_*` returning `&T` / `&mut T` / `T`.
**Examples:** commit "get_nested_state -> nested_state", PR#111 nit "getters usually lack the `get_` prefix in Rust".

### R12. Public methods need full rustdoc: summary, description, `# Arguments`, `# Examples`, `# Returns`, KVM ioctl name — Documentation
**Severity:** major
**Rule:** Every public function needs (1) a one-line summary, (2) a description blank-line-separated, (3) explicit naming of the KVM ioctl it wraps, (4) `# Arguments` if there are parameters, (5) `# Returns` if the return shape isn't obvious, (6) a runnable `# Examples` block. Unsafe functions need a `# Safety` section.
**Why:** Repeatedly demanded in reviews (#100, #12, #111, #190, commit "Build docs.rs documentation with features enabled"). Examples double as doc tests and the maintainers don't accept "easier to just look at the kernel docs" — the crate targets users who are *not* KVM experts.
**How to spot:** New `pub fn` lacking any of those sections; doc that only links to `api.txt` without a usable example.
**Examples:** [rust-vmm/kvm#12](https://github.com/rust-vmm/kvm/pull/12), [rust-vmm/kvm#100](https://github.com/rust-vmm/kvm/pull/100).

### R13. Doc examples must demonstrate the API, not bypass it — Documentation
**Severity:** major
**Rule:** If the only example is `let _ = foo();` with a TODO, or it requires an entire VMM to be useful, either build a small real example (running guest code, using `KVM_CAP_*` to gate) or drop it. Use `unwrap_err()` with a comment when the call is *expected* to fail.
**Why:** "The way the example looks now, I'm not so sure it's useful as it doesn't show some minimal use case scenario. I would either call `unwrap_err()` instead and explain in a comment why this call fails … or drop the whole example."
**How to spot:** Doc example body is a single import or trivial constructor; example fenced as ```ignore` without justification.
**Examples:** PR#100, PR#15 review threads.

### R14. Don't add validation the kernel already does — API design
**Severity:** major
**Rule:** `kvm-ioctls` is a thin proxy. Don't reproduce arch-/capability-/range-checks that KVM performs and that would just duplicate kernel logic. Surface KVM's `errno` instead.
**Why:** "We've used kvm-ioctls as a proxy crate that just forwards calls to KVM and checks the result. … This crate is not the right place to validate this very much arch (and in some cases model) specific structure." (review on `set_guest_debug`).
**How to spot:** Pre-call `if x > KVM_MAX_*` / arch flag inspection / per-field validation of a kernel-defined struct. Note: clamping or capability gating in tests / examples is fine (R20).
**Examples:** review on `set_guest_debug` PR; `get_supported_cpuid` discussion.

### R15. Avoid function parameters used as out-params; return values — API design
**Severity:** major
**Rule:** "Function parameters that act as output are to be avoided unless there is a good reason." Prefer `fn foo(...) -> Result<T>` over `fn foo(out: &mut T) -> Result<()>`. When the ioctl uses an in/out struct (e.g. `KVM_GET_DEVICE_ATTR` where `group`/`attr` go in and `addr` comes out), document the dual role and consider exposing only the output piece.
**Why:** First inline comment on PR#100 and recurring throughout: easy to use, hard to misuse.
**How to spot:** New signature `fn foo(&self, out: &mut SomeStruct) -> Result<()>` where the struct doesn't carry input fields the kernel needs.
**Examples:** [rust-vmm/kvm#100](https://github.com/rust-vmm/kvm/pull/100).

### R16. Don't expose internals "for future extension" — API design
**Severity:** major
**Rule:** Make functions, fields, and constructors `pub` only when there's a concrete user. "Maybe someone will need it" isn't enough; YAGNI applies because every `pub` becomes part of the semver surface.
**Why:** Multiple threads pruning `pub` (e.g. `check_extension_int` kept private; `new_vmfd` intentionally not exported; "Why do we need to export this?"). When something is exposed, its doc comment must justify why and how.
**How to spot:** `pub fn` whose only caller in the diff is a test or another method in the same module; `pub` added with rationale "for possible future extension."
**Examples:** PR review threads around `check_extension_int`, `new_vmfd`.

### R17. Use typed `Cap` enum, `libc::E*` constants, idiomatic enums for state — API design
**Severity:** major
**Rule:** Use the `Cap` enum (not raw `u32`) for capability args; use `libc::EFAULT`/`EINVAL`/etc. (not magic numbers like `14`); model state machines as `enum` with explicit transitions, not `impl From<StateA> for StateB`. When a new `KVM_CAP_*` becomes available in `kvm-bindings`, add a matching `Cap::*` variant so callers use `check_extension(Cap::…)`.
**Why:** "More of a nit, but can you use `libc::EFAULT` instead of magic numbers (i.e. 14)?"; SEV-launch review: "Modelling the state transitions with the `From` trait is a bit weird … an `Enum` here and explicit transition functions between the states would make the code clearer."
**How to spot:** Numeric literals where named constants exist; multiple zero-sized types representing states with `impl From<…>` chains; a `check_extension(<u32-literal>)` where the constant already exists in kvm-bindings.
**Examples:** PR#100, [rust-vmm/kvm#111](https://github.com/rust-vmm/kvm/pull/111), [rust-vmm/kvm#378](https://github.com/rust-vmm/kvm/pull/378).

### R18. Gate optional kernel features behind opt-in Cargo features — Cargo / dependencies
**Severity:** major
**Rule:** New optional functionality (AMD SEV, `fam-wrappers`, serde support) goes behind a non-default Cargo feature. Don't add it to `default`. Also restrict feature-specific deps to the right `target = ` if they don't build everywhere.
**Why:** SEV review (#111): "I don't think this should be a default feature"; "maybe you should also restrict the `sev` dependencies to `target=x86_64` as they won't build on ARM." Commits "use a 'fam-wrappers' feature to gate the FamStructWrappers" and "test: test with-serde feature in CI" formalize this.
**How to spot:** New `default = [...]` entry; new optional dep without a feature; conditional compilation by ad-hoc cfg instead of a feature flag.
**Examples:** [rust-vmm/kvm#111](https://github.com/rust-vmm/kvm/pull/111), commit "use a 'fam-wrappers' feature".

### R19. Don't depend on unpublished crates — Cargo / dependencies
**Severity:** major
**Rule:** A new dependency must be on crates.io (or a pinned, fetchable git rev with a clear plan to publish before release). Git-only deps from another organization's workspace are a release blocker.
**Why:** PR#111 SEV thread: "This would be a blocker in publishing a new version of `kvm-ioctls` with `sev` support: the `sev` crate needs to be published first."
**How to spot:** New `Cargo.toml` entry `pkg = { git = "https://github.com/..." }` without a published version requirement.
**Examples:** [rust-vmm/kvm#111](https://github.com/rust-vmm/kvm/pull/111).

### R20. Every new ioctl method needs at least one unit test that gates on the capability — Testing
**Severity:** major
**Rule:** Add a unit test that calls the wrapper. Gate it with `if kvm.check_extension(Cap::Foo) { ... }` when the ioctl needs a capability or recent kernel — don't let CI fail on older hosts. Add a negative test (passing a faulty fd or bad args, asserting the right `errno`).
**Why:** "Can this ioctl be tested in any way? The coverage drops by 1%."; "For the hosts that are missing these capabilities we could test that `set/get` return an error."; the `test_faulty_*` pattern is used throughout.
**How to spot:** New `pub fn` in `system.rs`/`vm.rs`/`vcpu.rs`/`device.rs` without a corresponding `tests::test_*`; tests that assert success of an ioctl without checking the capability first.
**Examples:** PR#100, PR#190, PR#196 test conversations.

### R21. Update the coverage threshold when coverage changes — Testing / CI
**Severity:** major
**Rule:** Adjusting `tests/coverage_config_*.json` is part of any PR that adds or removes code. Don't leave the CI red.
**Why:** Almost every PR has a coverage-update reminder ("the coverage needs to be updated", "coverage drops by 1%"). It's an enforced CI gate and a frequent ping from reviewers.
**How to spot:** PR changes `.rs` files but `tests/coverage_config_*.json` is untouched and CI is failing on the coverage step.
**Examples:** PR#100, PR#190, multiple summary reviews.

### R22. Each commit must compile and pass tests — Commit hygiene
**Severity:** major
**Rule:** Split mechanical changes (license headers, unrelated rename) into separate commits. Don't introduce merge commits in a PR. Each commit is buildable.
**Why:** "Adding the license is an unrelated change. Can you please add it in a new commit?"; "Please split the `run_size()` change into at least its own commit. Also, one of the commit is a merge point, and we should avoid that."
**How to spot:** A single commit that mixes a feature + lint cleanup + license header; a merge commit inside a PR.
**Examples:** PR#12, PR#190 review summaries.

### R23. Sign off commits (DCO) and use accurate messages — Commit hygiene
**Severity:** major
**Rule:** Every commit needs `Signed-off-by:` (`git commit -s`). Commit messages must accurately describe what changed (don't say "export X" if you didn't export X) and explain *why*.
**Why:** Standard rust-vmm DCO policy enforced by CI; specific call-outs in many reviews ("Can you also please sign off your commit?", "the commit message is not accurate as we're not exporting `new_vmfd`").
**How to spot:** Commit lacking `Signed-off-by:`; subject line that mismatches the diff; missing rationale for non-obvious changes.
**Examples:** repeated across many summary reviews.

### R24. Doc tests must build on every supported arch — Testing / CI
**Severity:** major
**Rule:** A doc example that uses an x86_64-only construct (CPUID, MSRs) needs `#[cfg(target_arch = "x86_64")]` inside the example or a separate `aarch64`/`riscv64` example. Avoid duplicating the same example across arches — pick one as the doc example and put the others in unit tests. Use `#` line prefixes to hide setup that shouldn't appear on docs.rs.
**Why:** Recurring RISC-V enablement reviews (#275, #344, #345, #352) — doc tests broke until each cfg was gated. Also: `cfg`s do show up on docs.rs.
**How to spot:** Doc example referencing `KVM_X86_*` / `kvm_xsave` / `KvmRegList` / etc. without an arch cfg; the same example body repeated under different `#[cfg(...)]` blocks.
**Examples:** [rust-vmm/kvm#275](https://github.com/rust-vmm/kvm/pull/275), [rust-vmm/kvm#344](https://github.com/rust-vmm/kvm/pull/344), [rust-vmm/kvm#380](https://github.com/rust-vmm/kvm/pull/380#discussion_r3450150475).

### R25. Cite the kernel API doc, not paste it — Documentation
**Severity:** major
**Rule:** Doc comments should *reference* the KVM API documentation (`https://www.kernel.org/doc/html/latest/virt/kvm/api.html#…`) rather than copy-paste the description. Link to the canonical anchor.
**Why:** "It looks like the description above contains the whole `KVM_KVMCLOCK_CTRL` documentation … I would either try to summarize a bit the description … or remove this line."; "Could we do the same thing (put a link to the elixir sources) for the `VpuExit` documentation."
**How to spot:** A doc comment longer than ~10 lines that reads like the kernel docs verbatim.
**Examples:** PR#12, PR#190 inline.

## Minor

### R26. Use `unwrap()` over `expect("...")` in tests — Style
**Severity:** minor
**Rule:** In test code (and doc examples), prefer `.unwrap()` to `.expect("some message")` — the messages are usually boilerplate and clutter. Reserve `expect` for production code where the message aids debugging, and avoid `expect` in libraries (let the consumer handle errors).
**Why:** "We can change this expect into unwrap to get rid of the 'bla'." "I agree with Rob here. I think it's better to avoid expects in libraries and let the consumer handle the error."
**How to spot:** Test bodies sprinkled with `.expect("cannot create vm")`-style filler messages.
**Examples:** PR#12 and others.

### R27. Object names are nouns, not verbs — Naming
**Severity:** minor
**Rule:** Variables and fields name a thing, not an action. `gic_attr_get` → `gic_attr`. Tests get descriptive names too: `create_vcpu_different_ids`, not `cpuid_test` (avoid name collisions with `cpuid`).
**Why:** "Objects should have substantives as names. This one should probably be named `gic_attr`."
**How to spot:** Variables named after the operation being performed on them.
**Examples:** PR#100, PR#190 inline.

### R28. Use `///` doc comments, not `//` — Style
**Severity:** minor
**Rule:** All comments documenting items must be `///` (or `//!` for crate/module level). Plain `//` comments on items get caught by the doc lint.
**Why:** "nit: these should be converted to [doc comments]."
**How to spot:** `//` immediately above a `pub` item.
**Examples:** PR#111.

### R29. Use `MaybeUninit::<T>::uninit()` over `mem::zeroed::<T>()` for kernel out-params — Style
**Severity:** minor
**Rule:** When allocating a temporary on the stack that the kernel will fill (`KVM_GET_ONE_REG`, `KVM_GET_REGS`, etc.), use `MaybeUninit` and `assume_init()` after the ioctl. Don't zero memory the kernel will overwrite.
**Why:** "`MaybeUninit` is actually better - this is what it was designed for. Using `std::mem::zeroed` is also wasteful as we don't need to zero the memory being handed to the kernel as it will overwrite it anyway." Note: combine with R1 — `assume_init` may itself need to be `unsafe`.
**How to spot:** `let mut x: kvm_foo = mem::zeroed();` immediately before an ioctl that initializes `x`.
**Examples:** [rust-vmm/kvm#201](https://github.com/rust-vmm/kvm/pull/201).

### R30. Match existing module structure for new ioctl wrappers — Style
**Severity:** minor
**Rule:** The crate is organized as `system.rs` (KVM ioctls), `vm.rs` (VM ioctls), `vcpu.rs` (vCPU ioctls), `device.rs` (device ioctls). New methods go in the file matching the underlying ioctl type. Helpers shared by multiple submodules go in `ioctls/mod.rs`.
**Why:** "The current structure of kvm-ioctls is to have 3 sub-modules in the `ioctls` module that correspond to the KVM ioctls: system, vm and vcpu. … if they're used by only one sub-module than they should be added to the sub-module that uses them."
**How to spot:** A new file under `src/ioctls/` containing one ioctl; or a vCPU ioctl wrapper added to `vm.rs`.
**Examples:** PR#12.

### R31. Whitespace and section formatting in doc comments — Style
**Severity:** minor
**Rule:** Blank `///` line between summary and description; blank `///` line before each `# Section`; consistent phrasing ("Wrapper for X" not "A wrapper for X"); enum docs phrased as "The list of …".
**Why:** Multiple inline nits; PR#12 summary listed concrete examples of inconsistencies in the rendered docs.
**How to spot:** `cargo doc --open` reveals inconsistencies; missing blank `///` between summary and details.
**Examples:** PR#12 summary, PR#100 inline.

## Non-actionable (excluded)

Approximately 530 entries (almost all `conversation`, plus generic `summary` LGTMs, `issue_comment` chat, and `commit` messages that are pure bumps / "updated rust-vmm-ci" / merge commits) carry no reviewable rule — they are status pings, thanks, CI re-runs, version bumps, and "I rebased" notes. Roughly half of the 457 commit messages are short subjects with no design rationale; only the ~250 with bodies > 200 chars informed rules. The 173 `issue_comment` entries trend toward triage and end-user help (e.g. "how do I support mips64", build failures with `vmm-sys-util` version pins) rather than code-review patterns. Discussion / discussion_comment kinds are absent (GitHub Discussions not enabled on this repo).

## Caveats

- The repo is the *umbrella* tracker for `kvm-ioctls` + `kvm-bindings`. Many older PR URLs point at `rust-vmm/kvm-ioctls` (since merged into `rust-vmm/kvm`) — those links should still resolve via GitHub redirects.
- This crate is intentionally low-level; rules emphasize "do exactly what KVM does, but in idiomatic Rust" (see R14). Don't import rules that ask for higher-level abstraction.
- Architecture support evolves: ARM 32-bit was dropped; RISC-V 64-bit was added; expect more reviews to focus on cfg correctness as new kernels land.
