# Firecracker Reviewer Playbook

_Generated from 50,119 entries (30,321 inline / 4,811 conversation / 264 summary / 961 description / 7,909 commit / 1,396 issue_body / 4,457 issue_comment / 0 discussion_body / 0 discussion_comment) by 848 contributors. Last updated: 2026-07-09._

Recurring reviewers whose patterns dominate this playbook: `roypat`, `dianpopa`, `acatangiu`, `ShadowCurse`, `andreeaflorescu`, `pb8o`, `kalyazin`, `bchalios`, `zulinx86`, `alindima`, `alxiord`, `JonathanWoollett-Light`, `serban300`, `alexandruag`, `sandreim`, `dhrgit`, `iulianbarbu`. Firecracker is a security-sensitive Rust VMM that runs untrusted guest workloads; rules below reflect that threat model.

## How to use this playbook
Walk every rule against the diff. Cite the rule number (e.g. R7) and link to an example from this repo when flagging an issue. When in doubt about severity, assume the change runs on the hot path of an untrusted-guest emulation loop.

---

## Blocker

### R1. Every `unsafe` block needs a `// SAFETY:` comment that proves the preconditions — Memory safety / unsafe code
**Severity:** blocker
**Rule:** Each `unsafe` block (and each `unsafe fn`) must be preceded by a `// SAFETY:` comment that explicitly states which invariants make the operation sound. The same rule applies to `unwrap_unchecked`, `from_raw_parts`, `transmute`, raw pointer derefs, etc.
**Why:** Maintainers repeatedly push back on bare unsafe blocks. Examples: "It's nice to add comments explaining why `unwrap`s/`unsafe`s are ok to use even for trivial situations" and "I know it's tedious, but would be great to keep up with the convention of adding comments before `unsafe` blocks (and `unwrap`s etc.) explaining why they are safe". The canonical form used in tree is `// SAFETY: <invariant>` (see roypat/JonathanWoollett-Light comments).
**How to spot:** Search the diff for `unsafe {` / `unsafe fn` / `unwrap_unchecked` / `from_raw_parts` / `mem::transmute` / `ptr::read` / `ptr::write` / `MaybeUninit::assume_init` without an immediately preceding `// SAFETY:` line. Stale or obviously wrong safety comments ("This is safe since bound checks have already been performed…") count as violations.
**Examples:** firecracker#1015, firecracker#1176 (see "I know it's tedious…" thread).

### R2. Minimize unsafe; prefer safe alternatives (`vec!`, `from_le_bytes`, `ByteValued`, slice iteration) — Memory safety / unsafe code
**Severity:** blocker
**Rule:** Don't introduce new `unsafe` if a safe alternative exists. Specifically: use `u32::from_le_bytes` (or `read_obj`/`ByteValued`) instead of `mem::transmute`; use `vec![0; N]` instead of `Vec::with_capacity` + `set_len`; iterate a slice instead of pointer arithmetic; use `Vec<u8>` + `read_exact` instead of `mem::zeroed` + `read_struct`.
**Why:** Reviewers consistently refactor away unsafe in PRs: "I don't think you need the `unsafe` blocks", "You can use the `vec!` macro instead which guarantees that it allocates exactly `MAC_ADDR_LEN` bytes. In this case capacity will be equal to len and you won't need to use the unsafe `set_len` function", and the `ByteValued`/`from_le_bytes` substitutions appear repeatedly. The project converges on `vm-memory::ByteValued` for any guest-memory IO because it "does not copy the buffer, … has some extra safety checks: checks that the data is correctly aligned and checks the length of the byte slice".
**How to spot:** New `unsafe { mem::zeroed() }`, `unsafe { mem::transmute(...) }`, `unsafe { set_len(...) }`, manual `ptr::read`/`ptr::write` on guest data when `ByteValued::read_from`/`write_to` exists, or arithmetic-via-pointer that could be a slice loop.
**Examples:** firecracker#660 (transmute → from_le_bytes), firecracker (vsock packet / ByteValued threads).

### R3. Mark `fn`s taking `RawFd` (or any externally supplied integer pretending to be a resource) as `unsafe` — Memory safety / API design
**Severity:** blocker
**Rule:** Any function whose correctness depends on the caller passing a valid file descriptor (or other "raw" external handle whose validity Rust cannot check) must be `unsafe fn`, or must take a typed owning wrapper (`OwnedFd`, `&File`, `Arc<dyn AsRawFd>`). Prefer `FromRawFd` over `pub fn new(fd: RawFd)`.
**Why:** Recurring critique: "Functions that take `RawFd` as parameters should be declared unsafe", "All functions that take a `RawFd` should be marked unsafe", "This interface is very dangerous. The user provides a `RawFd` in the builder of `OwnedFd`, and that `RawFd` will be automatically closed". The idiomatic resolution is to implement `unsafe impl FromRawFd` rather than to expose a safe constructor that takes an integer.
**How to spot:** New `pub fn …(fd: RawFd, …)`/`pub fn from_fd(...)` that is not `unsafe`; safe `new` constructors stashing a `RawFd` field; APIs that return a `RawFd` borrowed from internal state without tying it to a lifetime.
**Examples:** firecracker#577, firecracker (Pollable / OwnedFd threads).

### R4. Add lifetime parameters (or `PhantomData`) when a struct holds raw pointers/slices into externally-owned memory — Memory safety / Lifetimes
**Severity:** blocker
**Rule:** If a struct stores `*const u8`/`*mut u8`/`UnsafeCell<u8>` pointing into guest memory or virtqueue descriptors, it MUST encode the borrow with a lifetime parameter (or `PhantomData<&'a T>`), so the compiler enforces that the backing memory outlives the struct. If that's impossible, every constructor and method that uses the pointer must be `unsafe`.
**Why:** "I have some general concerns with these pointers to memory: the backing memory could definitely go away at some point before the VsockPacket disappears. VsockPacket should not exceed the lifetime of the backing memory or all the operations done to it should be otherwise unsafe… I think adding a lifetime parameter to this type would improve things." This pattern bit the project around `VsockPacket` and the rust-vmm `GuestMemory` integration.
**How to spot:** Struct fields of type `*const T`/`*mut T`/`UnsafeCell<T>` with no associated lifetime parameter; `impl` blocks that dereference such pointers in safe methods.
**Examples:** firecracker (VsockPacket threads), firecracker#1176.

### R5. Validate every value coming from the guest (virtqueue descriptors, MMIO writes, config space) before using it — Security / Input validation
**Severity:** blocker
**Rule:** Never trust descriptor lengths, offsets, addresses, or config-space writes from the guest. Use `checked_add`/`checked_sub`/`checked_mul` (or `saturating_*`) for any arithmetic on guest-supplied numbers, bounds-check against the backing region's size, and reject (don't `panic!`) when out-of-spec input arrives. Use `GuestMemory::read_obj`/`write_obj` which check alignment and length.
**Why:** Heavily recurring: "Seems like we should guard against large values of `offset` which cause the addition to wrap around, so the check passes, but then we panic due to `split_at_mut` failing", "I think we should check alignment, and thus return a `Result<Self>`, to be extra careful against buggy/malicious guests", "The byteorder crate seems crazy and according to documentation it might panic instead of returning a result, if data is not the right size. Checking this beforehand is probably recommended, since a badly written driver could try to write an u64 instead". Firecracker's threat model treats the guest as adversarial.
**How to spot:** `+`/`-`/`*` on `u32`/`u64`/`usize` values that originate from `Descriptor`, `kvm_run`, config-space writes, MMDS payloads, or `kvm_userspace_memory_region`; `as usize` casts of guest data; slicing using guest-provided lengths without explicit bounds checks; `panic!`/`unwrap()`/`expect()` in any code path reachable from a guest event.
**Examples:** firecracker (DescriptorChain / vsock packet threads), firecracker#603, firecracker#882.

### R6. Don't `unwrap()`/`expect()`/`panic!` on guest-reachable or runtime-input paths — Error handling
**Severity:** blocker
**Rule:** In production (non-test) code, `unwrap`, `expect`, `panic!`, `assert!`, `unreachable!`, slice indexing `[i]`, integer division/modulo on guest-supplied values, and arithmetic without `checked_*`/`saturating_*` are forbidden on any path reachable from API input, virtio device emulation, KVM event handling, or signal handlers. Return a proper `Error` variant and let the caller decide.
**Why:** Recurring across hundreds of comments: "Error here instead of `unwrap` would be nice", "in general, I think it would be best if we don't overuse expect() and unwrap(), and return some errors instead when things can be expected to fail", "We are trying to avoid using unwrap's in our code and when we do we add a comment specifying why it is safe to do so (i.e. will never cause a crash)". A panic in a vCPU thread takes down the whole microVM.
**How to spot:** New `.unwrap()`, `.expect("…")`, `panic!(…)`, `unreachable!()`, raw slice indexing, or `as` casts that can truncate, in code under `src/vmm/`, `devices/`, `api_server/`, `mmds/`, `seccomp/`, `pci/`, `vfio/`, anywhere reachable from a virtio queue handler, HTTP request handler, or hotplug/attach path (device-reported values like MSI-X geometry and BAR sizes are treated as adversarial too). Tests are exempt, but `unwrap` in a `#[cfg(test)]` block that fakes "guest input" still gets a comment explaining invariants.
**Examples:** firecracker#603, firecracker#1015, and recent PCI-attach threads flagging `mmio_bus.insert().unwrap()` / `RangeInclusive::new(...).unwrap()` / `set_bar_32` power-of-two asserts as VMM-abort footguns on device-reported inputs.

### R7. Every kept `unwrap`/`expect` (test or not) needs a justification comment AND a meaningful message — Error handling
**Severity:** blocker
**Rule:** When an `unwrap`/`expect` is unavoidable (early in `main`, post-validation, in `const`-like initialization), prefix it with a `// PANIC:` or `// This unwrap is safe because …` comment and use `expect("descriptive message")` rather than `unwrap()`. Empty `expect("")` is never acceptable.
**Why:** "Add a comment about why this unwrap is safe. Or specifically when this unwrap is unsafe", "I'd still add a comment before the unwraps saying: `// This is safe since we make sure target and patch are objects.`", "It's nice to add comments explaining why `unwraps/unsafes` are ok to use even for trivial situations". Reviewers consistently block PRs lacking these.
**How to spot:** `.unwrap()` (no preceding comment), `.expect("")`, `.expect("foo")` where "foo" doesn't identify the invariant, or repeated `unwrap` chains.
**Examples:** firecracker#603 (Mmds patch_data thread), firecracker#1015.

### R8. Use `checked_*`/`saturating_*` arithmetic for any address or length math — Security / Numeric safety
**Severity:** blocker
**Rule:** `addr + len`, `len - 1`, `n * size`, and similar must use `checked_add`/`checked_sub`/`checked_mul`/`saturating_*` and produce a typed error on overflow. Watch especially for `descriptor.addr + descriptor.len`, `offset + VSOCK_PKT_HDR_SIZE`, `base + image_size`, and IRQ vector arithmetic.
**Why:** "for safety, it could be a good idea to use `checked_add` here", "If the length of a descriptor + its base address overflows `usize`, we will have a descriptor_end_addr < descriptor_start_addr, which is nonsensical, and also will panic, so that is why I make this check". Overflow on these values turns into out-of-bounds memory access.
**How to spot:** Bare `+`/`-`/`*`/`<<`/`>>` on `u32`/`u64`/`usize` near descriptor/guest-address code; `unwrap()` on a `checked_*` result without justification (see R7); `as usize` widening that could be wrong on 32-bit hosts.
**Examples:** firecracker (DescriptorChain::is_valid threads), firecracker (kernel image_size threads).

### R9. Use the Firecracker-curated error type per module; do not paper over inner errors with `map_err(|_| …)` — Error handling
**Severity:** blocker
**Rule:** Define a `#[derive(Debug, …)]` enum `Error` per module (or `thiserror`-style, per recent direction); wrap underlying errors as enum variants that carry the inner error (`Variant(io::Error)`, not `Variant`). When converting between errors use `?` + `From`, or `map_err(Error::Variant)`, never `map_err(|_| Error::Variant)`.
**Why:** "Not related to this PR, but it looks like we are ignoring the error message returned by `read_exact` by doing `map_err(|_| Error::ReadStruct)?;`. We should propagate the inner error by changing `ReadStruct` error definition…". Recurring: lost error context makes production debugging impossible.
**How to spot:** `map_err(|_| …)`, `map_err(|_e| …)`, `.ok()?` on a `Result`, unit-variant errors that subsume distinct underlying failures, `format!("{}", e)` flattening before propagation.
**Examples:** firecracker (Error::ReadStruct thread), firecracker#637.

### R10. Don't impl `Send`/`Sync` manually to silence the borrow checker — Concurrency
**Severity:** blocker
**Rule:** Adding `unsafe impl Send for Foo {}` or `unsafe impl Sync for Foo {}` requires a SAFETY comment and a real argument. If a type isn't thread-safe (e.g. `Rc`, raw `*mut`), the answer is not to `unsafe impl Sync` to fit it into a `lazy_static`; redesign instead so the unsynchronized type is owned by a single thread, or use `Mutex`/atomics.
**Why:** "If the type is not thread safe then `Sync` should not be implemented for it. Otherwise we're breaking the Rust safety principles and Rust cannot protect and benefit of the 'fearless concurrency' anymore… the problem seems to be that we're doing more things than we should be doing in a context of the signal handler". Maintainers reject `unsafe impl Send/Sync` workarounds.
**How to spot:** New `unsafe impl Send`/`unsafe impl Sync` lines; `lazy_static!` or `static mut` holding types that contain non-`Sync` interior; signal-handler code touching `Mutex`/heap allocation (which is not async-signal-safe).
**Examples:** firecracker (Metrics + signal handler threads).

### R11. Update seccomp filters in lockstep with syscall changes (including those introduced by toolchain updates) — Security / Seccomp
**Severity:** blocker
**Rule:** Any change that introduces a new syscall to the Firecracker binary — even transitively (rustc upgrade, dependency upgrade) — must update `resources/seccomp/*.json` filters in the same PR. Adding raw syscalls (`libc::syscall`, `nix`, `mio` upgrades) requires explicit reasoning in the commit message.
**Why:** Repeated commits like "chore: Update seccomp filters to include sched_yield — With rust 1.67.0, the implementation for `std::sync::mpmc` got switched out for crossbeam's implementation, which includes a `sched_yield` syscall", "fix seccomp tests — Starting with rust toolchain 1.49.0 Command::exec() calls poll/ppoll. So we whitelist these syscalls", "chore: Update seccomp filters — We need to add fstat/newfstatat to the seccomp filter list due to the call to File::metadata()". Filter mismatches kill Firecracker at runtime with SIGSYS.
**How to spot:** Diff touches `Cargo.toml`/`Cargo.lock` for a runtime dep, `rust-toolchain` bumps, `std::fs::*`/`std::process::Command`/`mio`/`tokio` new calls, but does NOT touch `resources/seccomp/*.json` or `tests/integration_tests/security/test_seccomp*.py`.
**Examples:** firecracker (multiple "chore: Update seccomp filters" commits).

### R12. Persistence / snapshot format changes need a version bump, backward-compat plan, and CHANGELOG entry — Snapshot compatibility
**Severity:** blocker
**Rule:** Any change to a `Versionize`/serde-serialized struct that lives in a snapshot, to the API request/response shape, or to the CPU template format requires: (a) a version bump (snapshot version or API version per `docs/api-change-runbook.md`), (b) a compatibility/migration story documented in the commit message, (c) a `CHANGELOG.md` entry under `[Unreleased]` in the appropriate section (`Added` / `Changed` / `Deprecated` / `Removed` / `Fixed`).
**Why:** "User-facing changes are mentioned in `CHANGELOG.md`" appears in every PR template checkbox. "API changes follow the [Runbook for Firecracker API changes]". And recurring inline review comments: "Please also add an entry about this fix to the CHANGELOG.md file", "Is the format of the log entries changed? If yes, then you should also update the CHANGELOG.md file".
**How to spot:** Diff modifies any struct under `vmm/src/persist*`, `vmm/src/version_map.rs`, `*State` types serialized to a snapshot, `api_server` request/response models, or anything resembling CPU templates, but doesn't touch `CHANGELOG.md` and the version map. Removing/renaming a field in a versionized struct without a `default_fn` is an immediate blocker.
**Examples:** firecracker#4680 (cherry-pick changelog thread), API change runbook references throughout.

---

## Major

### R13. Don't expose `pub` more than necessary — API design / Visibility
**Severity:** major
**Rule:** Default to `pub(crate)`. Only mark items `pub` when they are part of the crate's documented API. Helpers and intermediate parsing functions should not be `pub`.
**Why:** "Does this function need to be public?" and "Hmmm, if it isn't actually doing cloning, it shouldn't be implemented as `Clone`. We can instead have a function … called `soft_clone`" recur frequently. Maintainers tighten visibility on most PRs.
**How to spot:** New `pub fn`/`pub struct`/`pub mod` that is only used within the same crate; `pub` fields where an accessor would do; `pub use` re-exports of internal helpers.
**Examples:** firecracker#603 (Mmds::check_data_store_initialized thread).

### R14. Avoid unnecessary `.clone()`; prefer borrows, moves, or `Arc` reuse — Performance / Idiom
**Severity:** major
**Rule:** Don't `.clone()` a `String`/`Vec`/`PathBuf`/owned value just to satisfy ownership; pass `&str`/`&[T]`/`&Path` or move. For `Arc`-wrapped state, clone the `Arc` (cheap) but don't deep-clone the inner. Don't `impl Clone` for `Clone` to mean something else (do not deep-clone a `DeviceManager` only to extract one field — make a method).
**Why:** "Doesn't need cloning. You're already cloning when calling this function", "Haven't looked at the implications, but would like to see this returning a reference instead of a clone", "you should not clone in a getter. This is hugely wasteful". The `MmioDeviceManager.clone()` regression (where `clippy::redundant_clone` removed a meaningful clone) is repeatedly cited as why `Clone` should match semantics.
**How to spot:** `.clone()` in function arguments that could be borrows; `Foo::new(x.clone(), y.clone())` chains; clones followed by an immediate move; getters returning `T` instead of `&T`.
**Examples:** firecracker (MmioDeviceManager soft_clone thread).

### R15. Don't `#[allow(clippy::…)]` without comment or PR justification — Style / Clippy
**Severity:** major
**Rule:** Clippy lints are enforced. Suppressing one needs (a) a comment explaining why the lint is wrong here, OR (b) a refactor that resolves the lint. `#[allow(clippy::too_many_arguments)]` in particular should usually be replaced by a config struct.
**Why:** "Maybe we could have a struct for both json files (metadata and config) to declutter a bit this function's header and not be required to accept `clippy::too_many_arguments` warning?", "We should we have a struct holding all limits. This function's header will get too large… (we have already crossed the limit imposed by clippy)", "Allowing assertions on constants is necessary because we cannot implement…" (with comment, good). Bare allows are pushed back on.
**How to spot:** New `#[allow(clippy::…)]`, `#[allow(dead_code)]`, `#[allow(unused_imports)]`, `#[allow(unused)]`, `#[allow(must_use)]` without an adjacent comment. Old `#[allow(...)]` for a now-fixed lint should be removed (reviewers ask for it).
**Examples:** firecracker (clippy::redundant_clone, too_many_arguments threads).

### R16. Run `cargo clippy` for every supported target (gnu + musl, x86_64 + aarch64) — CI / Style
**Severity:** major
**Rule:** Clippy fixes must be verified to apply to all target tuples Firecracker ships against. PRs that only fix clippy on one target are incomplete.
**Why:** "CI failed the clippy test, I guess I have not run it manually with the right parameters" and "Here I am rather fixing a bug since we were not running clippy on gnu code (see seccomp crate) so I will mention it in the commit message". Per-target conditional code is the most common source of clippy regressions.
**How to spot:** Clippy-only PR that touches only one of `x86_64`/`aarch64` cfg gates, or doesn't run the tools/devtool clippy invocation for both targets.
**Examples:** firecracker (clippy + seccomp crate threads).

### R17. Don't introduce `#[cfg(target_arch)]` divergence without explaining it in the commit message — Architecture-specific code
**Severity:** major
**Rule:** When code branches on `target_arch`/`target_os`/`target_env`, the commit message must explain why the branch is needed (kernel API difference, ISA constraint, kvm-bindings difference). Architecture-specific imports should be grouped at the top of the file using stacked `#[cfg]` attributes (see R20).
**Why:** "Creating the irqchip after calling `create_vcpus` is mandatory for aarch64 not x86_64 which is the reason behind carving out the `create_vcpus` logic from `start_vcpus`. No aarch64 logic was added yet. That will come in following PRs", "Maybe it's explained in the missing part of the commit message, but it's not clear why these two setup steps are so different. Is it an error on x86_64 to create the vcpus earlier?".
**How to spot:** New `#[cfg(target_arch = "…")]` blocks without an explanatory comment or commit-message paragraph; mirrored functions in `arch/x86_64/` and `arch/aarch64/` that don't agree on signature.
**Examples:** firecracker (start_vcpus/create_vcpus split thread).

### R18. Tests must accompany every new public function and every bug fix — Testing
**Severity:** major
**Rule:** A PR that adds a public function, a new error variant, or fixes a bug must include either a unit test or an integration test (`tests/integration_tests/`) that exercises the new path / regressions. Use `assert!`/`assert_eq!` in tests with explicit asserted values rather than `is_ok()` checks where useful diagnostics are available; but `assert!(x.is_ok())` is acceptable for terseness when the error variant is uninteresting.
**Why:** "All added/changed functionality is tested" is in every PR checkbox. "Since this function now can return an Error, we should also have a unit test for the error case", "I suppose the unit test was added as a regression test. I am fine with not testing this with unit tests as long as we have an integration test that checks for regressions". The preferred forms of unit vs integration are well established (signal handlers → integration; pure logic → unit).
**How to spot:** Diff adds a `pub fn`, a new `Error::Variant`, or fixes a `fix(…)` in the commit subject but doesn't add lines under `mod tests`, `tests/`, `integration_tests/`, or `#[test]`.
**Examples:** firecracker (test_signals migration to integration, many).

### R19. Don't add metrics that are inherently 0/1 or duplicative — Observability
**Severity:** major
**Rule:** New metrics must have a plausible non-binary range and provide signal that existing metrics don't. Binary "did this ever happen" events that are already captured by exit codes, logs, or other metrics should be merged rather than added. Where you do add a new metric, document its semantics (per-period vs cumulative) in the name.
**Why:** "These metrics don't look useful because their value will always be 0 or 1. You can get this information from the exit status of Firecracker as we already use different exit codes for SIGBUS and SIGSEGV", "Our number of metrics keeps increasing and I think we should start being selective on what is truly useful and what is just fluff", "We might want binary metrics that are persistent throughout the whole lifetime of the process … and we might want binary metrics that should have the scope of a single metrics-report-period … These are differently behaving metrics and their particular flavor should be present in the name".
**How to spot:** New `METRICS.<x>.inc()` whose only callers are at most one site, or new metrics named identically across "did happen" and "happened N times".
**Examples:** firecracker (sigbus_sigsegv metric, MMDS metric threads).

### R20. Pick the right log level; don't promote routine guest-driven events to `error!`/`warn!` — Observability
**Severity:** major
**Rule:** Use `error!` only for unrecoverable VMM-side conditions. Guest misbehavior that we recover from (closed vsock, invalid packet, malformed config-space write) is `debug!` (and a metric increment). Logger floods caused by guest input are themselves a bug — add or use the per-callsite rate limiter (`LogRateLimiter`).
**Why:** "While I definitely agree that a metric for this is warranted, I fear that bumping it to more than a debug message would quickly come to pollute the logs", "I would argue that this is misbehavior from the guest and might be worth a warning, but not an error. I think errors should be reserved for non-recoverable states of the VMM", "Shouldn't this qualify for an `error!` level log message?".
**How to spot:** New `error!`/`warn!` in a virtio device handler, vsock muxer, MMDS request path, or any per-packet hot path. `error!` in a path where the user only got a 400.
**Examples:** firecracker (logger rate-limiter commit, vsock connection-state threads).

### R21. Don't write to MMDS / config space / shared state behind a `Mutex` from a signal handler — Concurrency / Safety
**Severity:** major
**Rule:** Signal handlers must use only async-signal-safe operations: no heap allocation, no `Mutex`, no `format!`, no Rust I/O. Use raw `write(2)` on pre-allocated buffers; flush metrics via lock-free / atomic counters; do all expensive work in a normal thread woken via `signalfd` or `eventfd`.
**Why:** "the usage of the metrics system in signal handlers needs a redesign with thread-safety in mind", "[`write` is safe according to signal-safety(7)], and the formatting [doesn't use any of the unsafe `sprintf` family]". The project explicitly carries scars from doing too much in `sigbus_sigsegv_handler`.
**How to spot:** New code in `signal_handler.rs` (or under `extern "C" fn` callbacks) that calls `.lock()`, `format!`, `println!`/`eprintln!`, or any allocating macro.
**Examples:** firecracker (signal_handler.rs threads).

### R22. Use the right idiom for `Result`/`Option`: `?`, `map`/`map_err`, `if let`, not nested `match` — Idiom
**Severity:** major
**Rule:** Prefer `?` for propagation; `map`/`map_err`/`and_then` for transformation; `if let Some(x) = …` over `match … { Some(x) => …, None => () }`; `unwrap_or_else(|e| { error!(…); process::exit(…) })` over a 5-line match in `main`.
**Why:** "In cases like this, when you need to convert a `Result` to another `Result`, the idiomatic Rust way would be to transform one into the other with `map`", "I would return a `Result` here instead… then propagate the error with the `?` operator", "I would rewrite this in a more rusty fashion: …unwrap_or_else(|err| { error!(…); process::exit(…); })".
**How to spot:** Multi-arm `match` on `Result`/`Option` where each arm has one line; explicit `if x.is_ok() { x.unwrap() } …`; `Result.ok().unwrap()`.
**Examples:** firecracker (Mmds::validate_data thread, main `from_slice` thread).

### R23. Use trait abstractions for filtering/transforming pipelines (e.g. CpuId templates) — API design
**Severity:** major
**Rule:** When the same shape of operation applies to multiple variants (CPU vendor filters, CPU templates, snapshot versions), define one trait and several implementations, chained at runtime, rather than enum-matching at each step.
**Why:** "Why not have a single transforming / filtering trait, that ingests a `CpuId` struct and outputs a 'fixed' `CpuId`? Then, different vendors / templates / whatever else might affect cpuid, could provide an implementation for that trait, and we could chain these transformations together". The maintainers steered the cpuid crate this direction.
**How to spot:** New big `match` on vendor / template / version that does largely the same work in each arm; copy-pasted filter functions; `if vendor == "Intel" { … } else if vendor == "AMD" { … }` chains.
**Examples:** firecracker#1015 (CpuidTransformer thread).

### R24. Don't leak crate-internal abstractions across module boundaries — API design
**Severity:** major
**Rule:** Don't take a parameter whose type is a private implementation detail of another module ("transformer" in `vstate` is bad — `vstate` calls into `cpuid::filter()`, period). Keep public APIs minimal and stable; push the dispatch / type selection inside the providing crate.
**Why:** "I don't particularly like this part. We shouldn't care in `vstate` that `cpuid` has a transformer because this is an implementation detail of the `cpuid` crate", and the Dependency Inversion citation in that same review.
**How to spot:** Function signatures in `vmm`/`api_server` that mention types from a sub-crate which are only used internally; cross-crate `pub use` of helper types.
**Examples:** firecracker#1015.

### R25. Keep dependencies minimal; question every new `crate` — Cargo hygiene
**Severity:** major
**Rule:** New entries in `Cargo.toml` need justification. Prefer in-tree `utils`/`vmm-sys-util`/`vm-memory` over external crates when functionality already exists. Removing dependencies and replacing them with `core`/`std` equivalents is preferred (Firecracker explicitly does this for `chrono`, `byteorder`, `bitflags`).
**Why:** "There's no need for the extra dependency on `sysconf`. You can do something like: `unsafe { libc::sysconf(libc::_SC_PAGESIZE) }`", "There's already the `bitflags` crate for that, but I just wanted a clean, simple, and easy to follow way of handling some specific bit ops. However, down the road, we could probably replace `bitflags` too, in our effort to get rid of external dependencies", "You also need to remove the dependency from `rate_limiter/Cargo.toml`".
**How to spot:** Diff adds a line to `Cargo.toml` `[dependencies]` without an accompanying note in the description / commit message about why it's preferred over existing utilities. Re-exports from `vmm-sys-util` that are never used.
**Examples:** firecracker (chrono removal, byteorder threads, vmm-sys-util re-export thread).

### R26. Functionality candidate for `rust-vmm` should be discussed in a rust-vmm issue first — Cargo / project hygiene
**Severity:** major
**Rule:** Per the PR template "[ ] This functionality cannot be added in `rust-vmm`". If the function/type could live in `vm-memory`, `kvm-bindings`, `vmm-sys-util`, `linux-loader`, `vhost`, etc., propose it there instead of duplicating in Firecracker.
**Why:** PR template explicit checkbox; "Can you add this example to the vm-memory repository instead of deleting it altogether?" and similar redirections appear regularly. Firecracker explicitly tracks rust-vmm convergence.
**How to spot:** New utility module under `utils/`/`vmm-sys-util` that mirrors something already in rust-vmm; new low-level KVM / vsock / virtio helper that isn't Firecracker-specific.
**Examples:** firecracker (vm-memory example threads).

### R27. Use `vmm-sys-util::tempfile::TempFile` (and helpers) for temp paths; do not hard-code `/tmp/...` — Testing / Style
**Severity:** major
**Rule:** Test code creating temporary files/sockets must use `TempFile`/`TempDir` so cleanup is automatic and tests are parallel-safe. Production code likewise must not hard-code `/tmp` paths.
**Why:** "`/tmp` is very often used. We should probably define it in a constant or have a macro that calls `TempFile::new('/tmp/')`", "we don't use hard coded paths any more, and use `tempfile` instead", and the LriHashMap / socket leakage discussions.
**How to spot:** New string literals starting with `"/tmp/"` (especially `"/tmp/firecracker"`), `File::create("/tmp/…")`, or unit tests creating sockets at fixed paths.
**Examples:** firecracker#1413.

### R28. Don't put assertions about the host's specific path / process state in unit tests — Testing
**Severity:** major
**Rule:** Unit tests must be hermetic. Don't assert on `/proc`, sleep for fixed durations to "wait for `main`", or kill the binary under test via PID. Flaky paths belong in integration tests.
**Why:** "So, the problem is that we are doing the assert on path here and it might not exist, but we do not kill the thread in which we spawned the Firecracker process, so if the test fails it will leave behind /tmp/firecracker.socket"; flaky signal test commit "test(signal): remove flaky unit test — The signal handler unit test … is a very complicated test for a unit test, and it's already covered in the integration test test_signals.py". `KCOV_TEST` environment-gated tests show the same.
**How to spot:** Unit tests with `sleep`/`thread::sleep`, `kill(getpid(), …)`, `assert!(Path::new("/…").exists())`, or process-of-tests assumptions.
**Examples:** firecracker (signal handler flaky test commit), firecracker (kcov env var commit).

### R29. Commit messages explain the *why*, not just the *what*; use Conventional Commit prefixes — Commit hygiene
**Severity:** major
**Rule:** Each commit subject uses one of `feat`, `fix`, `chore`, `refactor`, `test`, `docs`, `ci`, optionally scoped (`fix(test)`, `refactor(vmm)`, `feat(memfd)`). The body explains *why* (mechanism, motivation, references). Trailers include `Signed-off-by:` (DCO).
**Why:** Conventional Commit prefixes dominate the history (539 `test:`, 365 `chore:`, 307 `fix:`, etc.). Recurring review feedback: "Please explain in the commit message why are you adding the `cpu_vendor_id`", "Is the commit message complete?", "Please add some more details to the commit message so we know why we made it 4 instead of 8", "It would be nice to have a link to the documentation in the commit message". Every commit ends with `Signed-off-by:`.
**How to spot:** Commits without a Conventional prefix; subjects like "Update foo" / "fix bug"; missing `Signed-off-by:`; bodies that restate the subject; missing rationale for non-obvious constants/value changes.
**Examples:** firecracker (many "Please add … to the commit message" threads).

### R30. Each commit is one self-contained, reviewable change; squash fixups; split unrelated changes — Commit hygiene
**Severity:** major
**Rule:** Don't ship "address review comments" or "wip" commits in the merge tree. Don't bundle unrelated changes (a chrono removal + a `Cargo.lock` regeneration + a doc fix) into one commit; split or rebase. Move stylistic-only refactors out of feature commits.
**Why:** "Looks like this commit (ba3d225…) is just moving the code from the previous commit. … is there any reason for not squashing these two commits together?", "Please move this file to a different commit, as the changes are unrelated to the `chrono` dependency removal", "This is a rather big change. I would put it in a separate commit and explain in the commit message why you decided to make the change", "We talked about this commit, the changes aren't significant on their own so I think it would be better squashed".
**How to spot:** PRs with `fixup!`/`wip`/`address comments` commit subjects; one commit touching unrelated subsystems; long-running branches without rebase.
**Examples:** firecracker#882 (squash thread), many.

### R31. Every public item (`pub fn`/`pub struct`/`pub mod`) needs a `///` doc comment — Documentation
**Severity:** major
**Rule:** Public items get `///` rustdoc with at least one sentence and, where relevant, a `# Safety` / `# Panics` / `# Errors` section. `#![deny(missing_docs)]` is the goal for crates with stable surface.
**Why:** "Please add documentation for everything `pub`. Add `#![deny(missing_docs)]` to `virtio/mod.rs` to make sure everything public is documented", and recurring `///` suggestion blocks via GitHub suggestion comments.
**How to spot:** New `pub fn`/`pub struct`/`pub mod`/`pub enum`/`pub trait` without a `///` block above it; doc comments that only restate the function name.
**Examples:** firecracker (virtio/mod.rs deny missing_docs thread).

### R32. Document `# Panics` / `# Safety` / `# Errors` sections for any function with non-trivial preconditions — Documentation
**Severity:** major
**Rule:** Functions that may panic (and aren't expected to in normal operation) get a `# Panics` section. `unsafe fn`s get a `# Safety` section listing each caller obligation. Functions returning `Result` whose error variants matter get `# Errors`.
**Why:** Repeatedly seen: "I've updated this function to be more safe and with additional documentation: `/// # Panics /// On allocation failure.`", "/// Wrapper over `libc::clockid_t` to specify Linux Kernel clock source.", and the SAFETY comments on unsafe blocks (R1) extend to function-level docs.
**How to spot:** `pub fn` with `.unwrap()`/`.expect()`/`panic!`/`unreachable!` inside, no `# Panics`; `unsafe fn` with no `# Safety`.
**Examples:** firecracker (RawKvmCpuidEntry::pop thread).

### R33. Production host setup, integration testing dependencies, and prerequisites must be documented — Documentation
**Severity:** major
**Rule:** When a test or behavior depends on a host package (`nping`, `tcpdump`, kernel module, sysctl), document the dependency in `docs/` (preferably `prod-host-setup.md` or `tests/README.md`); ideally fail the test fast with a clear message rather than skipping silently.
**Why:** "This causes the test_read_write to fail if nping is not installed. If we can't generate packages with another command, we should have a dependency list of programs that need to be installed", and the prod-host-setup discussion thread.
**How to spot:** Tests calling external binaries via `subprocess`/`Command::new` without an existence check / docs update.
**Examples:** firecracker (prod-host-setup thread, nping thread).

---

## Minor

### R34. Use `u32::from(x)` over `x as u32` for widening casts — Style / Numeric safety
**Severity:** minor
**Rule:** Prefer the infallible `From`/`Into` conversions (`u64::from(u32_val)`, `usize::from(u8_val)`) over `as` casts; for fallible conversions use `try_into()` with a typed error. `as` is reserved for the few cases where neither works, and gets a comment.
**Why:** "Why not `u64::from(self.acked_features)` in order to avoid the `#[allow(clippy::cast_lossless)]`?", and the iovec u32/usize threads where reviewers backed away from `as` casts in favor of `try_into`.
**How to spot:** Bare `as u32`/`as u64`/`as usize`/`as i64` outside of bit-twiddling.
**Examples:** firecracker (acked_features cast_lossless thread).

### R35. Group architecture-specific imports with stacked `#[cfg]` attributes at the top of the file — Style
**Severity:** minor
**Rule:**
```rust
#[cfg(target_arch = "x86")]
use std::arch::x86::{__cpuid_count, CpuidResult};
#[cfg(target_arch = "x86_64")]
use std::arch::x86_64::{__cpuid_count, CpuidResult};
```
Keep all cfg-gated `use`s together; don't sprinkle `#[cfg]` over individual statements.
**Why:** Verbatim recurring suggestion: "nit for improving code readability: You can group architecture specific imports as follows:".
**How to spot:** Multiple `#[cfg(target_arch = …)] use …;` blocks separated by un-gated imports; cfg-gated single imports scattered through the file.
**Examples:** firecracker (CpuidResult import thread).

### R36. Name constants for what they represent, not for their value or for their unit name in shorthand — Style / Naming
**Severity:** minor
**Rule:** Prefer `NANOS_PER_SEC` / `SEC_TO_NANOS_MULTIPLIER` over `SECONDS_TO_NANOS`. Don't use `nr` as shorthand for "number" — say `num`/`no`. Function/variable names should describe role, not type (`reg_offset` not `i`, `decimal_start` not `n`).
**Why:** "`SECONDS_TO_NANOS` is not the best name for that constant", "Nit: 'nr' is not short for number. I suggest either 'num' or 'no'", "nit: I would prefix these two with VENDOR_ID_*", "nit: rename this to `decimal_start` or something more explanatory".
**How to spot:** Single-letter/cryptic identifiers in non-trivial scopes; constants whose name doesn't disambiguate direction (`SECONDS_TO_NANOS` vs `NANOS_TO_SECONDS`); `i`/`n`/`val` in long functions.
**Examples:** firecracker (SECONDS_TO_NANOS thread, many).

### R37. Don't `use foo::self`; import the crate directly — Style
**Severity:** minor
**Rule:** `use devices::virtio::net::Error as VirtioNetError;` not `use net::{self}; net::Error`. Don't `use self::…` inside the same module unnecessarily.
**Why:** "These uses are not needed, please delete them. The code can be simplified by importing what is actually needed from those crates by using the crate name directly instead of `self`".
**How to spot:** `use foo::{self, …}` where `self` is unused; `use self::Foo`.
**Examples:** firecracker (memory_model + self import thread).

### R38. Don't leave commented-out code or stale `TODO`s — Style
**Severity:** minor
**Rule:** Remove dead commented code. Every `TODO`/`FIXME` must link to a GitHub issue (per PR template: "New TODOs link to an issue").
**Why:** "Please remove the commented code", "This TODO should be removed and we should add an issue on GitHub for running the latest rustfmt", "It was outdated. Clippy got fixed in the meantime, and we'd removed the clippy bypass, but forgot to also removed the comment".
**How to spot:** Lines starting with `// ` that are actually code; `TODO:`/`FIXME:` without a `#NNNN` or URL.
**Examples:** firecracker (rustfmt TODO thread, many).

### R39. Update or remove stale doc comments alongside the code change — Style / Documentation
**Severity:** minor
**Rule:** When you change a function's behavior, signature, parameters, or return type, update its doc comment in the same commit. Comments that lie are worse than no comment.
**Why:** "We also need to update the comment above the function as it doesn't seem relevant anymore", "It doesn't return a bool anymore. Please update comment", "This function's comment says it should return `NotFound` — why has the return type changed?", "The comment is outdated. Also, can you use the same style for comments throughout the code?".
**How to spot:** Diff changes a function signature/return but leaves the `///` block untouched; doc says "returns the …" for something that no longer returns.
**Examples:** firecracker (Mmds::check_data_store_initialized thread, many).

### R40. Use `error!`/`info!`/etc. macros instead of `println!`/`eprintln!` — Style
**Severity:** minor
**Rule:** No `println!`/`eprintln!`/`dbg!` in committed code. Use the `log` macros (`error!`, `warn!`, `info!`, `debug!`, `trace!`).
**Why:** "Looks like this should be an `error!`", "Looks like `error!` again", consistent across the logger threads.
**How to spot:** New `println!`/`eprintln!`/`dbg!`/`std::io::stderr().write` outside of `main.rs` panic-fallback paths.

### R41. Prefer `assert_eq!`/`assert!` with explicit values to debug-formatting workarounds — Testing / Style
**Severity:** minor
**Rule:** Don't `format!("{:?}", x)` only to compare strings. Implement `PartialEq` (or derive it) on the type and compare directly. If the type can't easily be `PartialEq`, use `matches!(x, Pattern)`.
**Why:** "I personally am not a fan of this workaround (i.e using match on enum items for which we do not implement PartialEq). I prefer using the things that we do implement (i.e the Debug trait) and so I would rewrite this to: `assert_eq!(format!('{:?}', …), 'Err(BadActivate)'.to_string())`" — and the further discussion that converged on adding `PartialEq` or `matches!`.
**How to spot:** `format!("{:?}", x) == "Err(...)"` style assertions in tests.
**Examples:** firecracker (BadActivate format thread).

### R42. Strip-debug-info via `strip --discard-locals --strip-debug`, not by removing all symbols — Build / Release
**Severity:** minor
**Rule:** Release-binary stripping should preserve enough symbols for readable stack traces. Use `strip --discard-locals --strip-debug` rather than blanket symbol removal, and prefer `strip` over linker flags so toolchain differences don't bite.
**Why:** "This removes all symbols, not only debug symbols. This means stack traces would be difficult to read. Keeping a small subset of symbols via `strip --discard-locals --strip-debug` would allow you to remove most symbols without breaking stack traces. It also means you don't have to change the linking, which doesn't work the same on all toolchains".
**How to spot:** Changes to `tools/devtool` / `release.sh` / linker flags that pass `-s` or `strip-all`.
**Examples:** firecracker (devtool stripping thread).

### R43. CHANGELOG entries go under `[Unreleased]`, in the right section (`Added` / `Changed` / `Deprecated` / `Removed` / `Fixed`) — Documentation
**Severity:** minor
**Rule:** All user-facing changes (per R12) get a CHANGELOG bullet under `## [Unreleased]`, in the appropriate section. Don't put new entries under a frozen release header.
**Why:** "We do need two additional entries in the changelog: in `Changed`: …; in `Added`: PATCH for machine-config", "Please add a subsection called `[Unreleased]` above", "Uh, I see. The aforementioned commit modifies the wrong section of the Changelog. I moved the changes to the 'Added' and 'Changed' section release 0.17.0".
**How to spot:** `CHANGELOG.md` diff that edits a versioned release section rather than `[Unreleased]`, or that puts an "Added" bullet in "Fixed".

### R44. Add `# Reason` and link to the issue/runbook in the PR description — PR hygiene
**Severity:** minor
**Rule:** The PR description has `## Changes` + `## Reason` sections (per the template). Link the closing issue with `Closes #NNNN`. API-affecting changes cite `docs/api-change-runbook.md`. Cherry-picks note `(cherry picked from commit …)`.
**Why:** Every Firecracker PR description follows the template; reviewers ask for the missing reason. Cherry-pick attribution is consistent in description bodies in the dataset.
**How to spot:** PR description without `## Reason`, or with only checkboxes and no narrative; cherry-pick PRs missing the `(cherry picked from commit …)` line.

---

## Blocker (continued)

### R45. Prefer RAII for multi-step resource acquisition; don't hand-roll rollback on every error path — Memory safety / API design
**Severity:** blocker
**Rule:** When a setup path acquires several coupled resources (PCI device-ID slot, allocator range, `mmio_bus` hole, KVM memory slot, DMA mapping, `msix_group` GSIs), wrap each acquisition in a type whose `Drop` releases it, and compose them so a `?` mid-sequence unwinds the pieces already built. Don't duplicate the release logic across every error branch, and don't leave the "success" and "failure" cleanup paths asymmetric.
**Why:** VFIO attach/hotplug threads produced concrete resource-leak findings — `next_device_sbdf()` reserves a PCI slot that no error path returns, `mmio_bus.insert().unwrap()` and `RangeInclusive::new(...).unwrap()` on teardown are lifecycle-fragile aborts, and reviewers explicitly suggested "can we use RAII? We're repeating the same things in so many error paths, when really it should just [be] cleaned up on `Drop` automatically." Manual cleanup also drifts when a new error site is added; there are only `NUM_DEVICE_IDS` (32) PCI slots, so a leaking attach path permanently exhausts the segment.
**How to spot:** A `pub fn init_*` / `pub fn attach_*` that touches ≥ 2 of {allocator, bus, KVM slot, DMA container, GSI}, has a matching `deinit_*` that mirrors it, and `?`-returns without releasing the pieces already acquired. `unwrap()` on the teardown side that assumes attach-side invariants. Container/DMA resources that "leak until process exit" as implicit cleanup.
**Examples:** firecracker (VFIO PCI attach thread — `PCI device-slot leak on failed hot-plug`, `mmio_bus.insert().unwrap()` intra-device overlap, non-power-of-two BAR assert; `VfioManager`/`VfioContainer`/`BarMapping` RAII sketch).

## Major (continued)

### R46. Watch temporary-drop timing when calling a `Drop`-based scope guard — Correctness / Idiom
**Severity:** major
**Rule:** RAII guards whose `Drop` records elapsed time / logs / releases state must be **bound to a `let`**. `foo.record_latency_metrics();` (statement) drops the returned guard at the semicolon, so `Drop` fires immediately and the elapsed time is ~0. Use `let _guard = foo.record_latency_metrics();` (or better, `let _metric = …` — an underscore-only binding is *also* dropped at the statement end). Mark guard-returning constructors `#[must_use]` so a bare-statement call is a compile-time warning.
**Why:** Recurring (High) inline finding on the metrics refactor: "Latency metric records ~0 here. The return value of `record_latency_metrics()` is no longer bound, so the `LatencyMetricsRecorder` is dropped at the end of this statement" — reported across `mem`/`net`/`block` handlers with concrete before/after suggestions. Reviewers also proposed `#[must_use]` on the constructor as belt-and-braces.
**How to spot:** Bare-statement calls (`self.metrics.foo.record_latency_metrics();`) with no `let`; `let _ = guard(...)` (underscore-only, immediately dropped); scope guards documented as "records at drop" whose callers ignore the return; guard constructors without `#[must_use]`.
**Examples:** firecracker (LatencyMetricsRecorder threads on virtio-mem plug/unplug/state paths — "Only `mem` regressed — `net/device.rs` and `block/virtio/request.rs` still bind with `let _metric = …`").

### R47. Use the `Entry` API / `unwrap_or_default` on map lookups — Error handling / Idiom
**Severity:** major
**Rule:** Don't `map.get(&k).unwrap()` / `map.remove(&k).unwrap()` on a `HashMap`/`BTreeMap` unless the key is a compile-time invariant. On the snapshot-restore path in particular, use `entry(k).or_insert_with(...)`, `unwrap_or_else(|| Arc::new(Default::default()))`, or match on `Option` and return an error — a missing entry crafted by a construction-order change or an unexpected snapshot must not take down the VMM on the host restore path.
**Why:** Recurring inline: "`metrics_guard.remove(&state.cid).unwrap()` will panic during snapshot restore if there is no entry for `state.cid`, taking down the VMM on the host restore path (e.g. a construction-order change or an unexpected snapshot). `connection.rs` already uses the graceful `entry(...).or_insert_with(...)` pattern — consider the `Entry` API or `unwrap_or_else(|| Arc::new(VsockDeviceMetrics::default()))` here." The project has explicit "connection resolves metrics from the global CID-keyed map" threads showing how easy it is to accidentally overwrite.
**How to spot:** `.get(&k).unwrap()`, `.get_mut(&k).unwrap()`, `.remove(&k).unwrap()` on a map whose keys come from serialized state, snapshot fields, or user-facing identifiers; direct `insert(k, v)` where `entry(k).or_insert_with(...)` is idiomatic.
**Examples:** firecracker (vsock per-device metrics refactor threads — CID map `remove().unwrap()` and duplicate-key insertion).

### R48. Tests must not share global state (`OnceLock`, `static` maps); construct local instances — Testing
**Severity:** major
**Rule:** Unit tests must not read from or write to global singletons (`METRICS`, `LOGGER`, `OnceLock`, `static Mutex<HashMap<_, _>>`) as a way to observe the code under test. Have the module accept an owning `Arc<Metrics>` (or similar) parameter and let tests pass a fresh instance. `let _ = METRICS.set(...)` is a smell; the exact `assert_eq!(counter == 5)` becomes order-dependent under `cargo test` parallelism.
**Why:** The per-device metrics refactor produced multiple inline blockers: "`test_rng_dev_metrics` drives the global `OnceLock` (`METRICS.set(...)` + `METRICS.get().unwrap()`), which isn't parallel-safe: whichever test initializes the `OnceLock` first wins the slot, so the exact `assert_eq!(host_rng_fails == 5)` becomes order-dependent" — repeated across `test_balloon_dev_metrics`, `test_max_pmem_dev_metrics`, `test_max_net_dev_metrics`, `test_signle_net_dev_metrics`, `test_vsock_default`. Reviewers point to `test_vsock_metrics_serialization` / `_aggregation` as the target pattern.
**How to spot:** Test bodies that call `METRICS.set(...)` / `METRICS.get()`; `drop(METRICS.read()/write())` "fighting shared state" dances; identical CID/PEER constants across tests that all touch the same global map; assertions like `assert_eq!(GLOBAL.field.load(), N)`.
**Examples:** firecracker#4709 (vsock metrics refactor, "Test — depends on global METRICS" thread series).

### R49. Snapshot restore is defense-in-depth: validate cross-field invariants — Snapshot compatibility / Security
**Severity:** major
**Rule:** Snapshot files are trusted input (per `docs/snapshotting/snapshot-support.md`), but the restore path must still reject state combinations that are unreachable via the live API — e.g. `device_activated=true` together with `driver_status != DRIVER_OK`, or `queue_select` values past the device's queue count. Return a typed error; don't `unwrap`/`assert!` on restore.
**Why:** Recent commit: "`virtio: pci: Validate driver_status consistency on snapshot restore — Reject snapshots where device_activated is true but driver_status is not DRIVER_OK. This combination is unreachable during normal operation but could be crafted in a modified snapshot to bypass the queue configuration write gate in update_queue_field()`. This could potentially allow post-activation queue mutations that lead to stale-pointer accesses. This change is merely an additional defense-in-depth hardening measure." Inline reviews on `send_transport_reset_event` / EVQ threads reinforce the pattern.
**How to spot:** New fields added to a `*State` (serde/`Versionize`) struct without a cross-field validation step in the restore constructor; `Persist::restore` that unconditionally `unwrap`s into `Ok(Self { … })` with no consistency check; two related fields (active vs status, queue count vs queue_select) restored independently.
**Examples:** firecracker (driver_status snapshot-restore validation commit; vsock EVQ transport-reset persistence thread).

---

## Non-actionable (excluded)

Approximately 5,200 entries (the bulk of the 4,811 `conversation` entries, plus a portion of the 264 `summary` entries that were single-word approvals like "lgtm" or "Thanks!", plus issue/PR template boilerplate copied through 960+ descriptions) are not actionable for code review. Specifically:

- **PR-template boilerplate** (~960 descriptions × identical License Acceptance + PR Checklist blocks).
- **Approvals and acknowledgements** ("LGTM", "Thanks!", "Done", "Will do", "Good catch", "Ack done in next revision") across `conversation` and `summary`.
- **CI bot, dependabot, and release-bot updates** for version bumps and rerun-CI nudges.
- **Off-topic Q&A in issues** (users asking how to run Docker in microVMs, how to install nping, kernel-config questions) — these aren't reviewer guidance.
- **Long debugging transcripts** in issue bodies and inline comments (stack traces, kvm_sregs dumps) — context, not rules.

These were excluded from rule extraction; rules R1–R49 were sourced from the substantive inline / commit / non-templated description / non-trivial summary subset (≈ 31,000 entries).
