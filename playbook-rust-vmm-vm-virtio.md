# rust-vmm/vm-virtio Reviewer Playbook

_Generated from 3,009 entries (1,235 inline / 708 conversation / 144 summary / 221 description / 445 commit / 79 issue_body / 177 issue_comment) by ~76 contributors. Last updated: 2026-07-09._

## How to use this playbook
Walk every rule against the diff. Cite the rule number (e.g. R7) and link
to an example from this repo when flagging an issue. vm-virtio implements
virtio queue and device primitives consumed by VMMs (Cloud Hypervisor,
Firecracker, virtiofsd, vhost-device crates). Many rules are anchored in
the virtio spec; many are anchored in fuzzing findings against the queue
parser. Spec citations (`MUST`/`MUST NOT`) carry weight: maintainers
(andreeaflorescu, lauralt, alexandruag, stefano-garzarella, jiangliu,
bonzini, slp) repeatedly invoke them.

## Blocker

### R1. Validate every guest-supplied queue field; never trust the driver — Memory safety / spec compliance
**Severity:** blocker
**Rule:** All driver-controlled inputs (queue `size`, `desc_table` / `avail_ring` / `used_ring` addresses, `avail.idx`, descriptor `next`, descriptor `len`, indirect-table size) must be range-checked against the spec at the point of ingestion. New code must not assume `is_valid()` was called.
**Why:** Maintainers explicitly model the deserialized/MMIO state as untrusted ("As per the threat model the deserialized state is not trusted because we cannot know where it originates from"). Fuzzing has repeatedly turned missing checks into panics or DoS (PR #196, PR #295, 0-sized queue regression).
**How to spot:** Setters that take a `u16`/`u64` from MMIO/`set_*` without bounds checks; new fields read from `GuestMemory` and used in arithmetic without `checked_add`/range comparison; `is_valid()` being weakened or relied upon as the sole guard.
**Examples:** [vm-virtio#112 setter validation](https://github.com/rust-vmm/vm-virtio/pull/112), [vm-virtio#149 invalid state on deserialize](https://github.com/rust-vmm/vm-virtio/pull/149), [vm-virtio#196 invalid avail idx DoS](https://github.com/rust-vmm/vm-virtio/pull/196), [Bo Chen's "Error out on invalid available ring index" commit](https://github.com/rust-vmm/vm-virtio/commit/27740a5118878b187fefe0b8be72b8ebd8742491).

### R2. No panic paths reachable from a malicious guest — Memory safety / fuzzing
**Severity:** blocker
**Rule:** Code on the descriptor-chain ingest path must not `unwrap`, `expect`, divide by an attacker-controlled value, do unchecked integer arithmetic, or call `panic!`. Use `checked_*`, return an `Error`, or document at the call site why overflow is impossible.
**Why:** Several PRs landed specifically because fuzzers found panics: division-by-zero with `size = 0`, descriptor-chain length overflow past `2^32`, self-referential descriptors causing wrap-around iteration. "I think this will still make the fuzzer fail because overflows are panics in debug mode."
**How to spot:** `unwrap()`/`expect()` on values derived from `GuestMemory`; `a + b`, `a - b`, `a * b`, `a / b`, `a % b` on indices, lengths, or counters without a justification comment or `checked_*`; missing `0`-divisor guards; arithmetic on `Wrapping<_>` mixed with non-wrapping arithmetic.
**Examples:** [vm-virtio#196 (DoS via avail idx)](https://github.com/rust-vmm/vm-virtio/pull/196), ["do not iterate over more than 2^32 bytes"](https://github.com/rust-vmm/vm-virtio/commit/27740a5118878b187fefe0b8be72b8ebd8742491), [vm-virtio#167 — usize→u32 spec mismatch](https://github.com/rust-vmm/vm-virtio/pull/167#discussion_r883370918), [unwrap-safety comment request](https://github.com/rust-vmm/vm-virtio/pull/103#discussion_r731161719).

### R3. Read each guest header field once into a local; avoid TOCTOU on shared memory — Memory safety
**Severity:** blocker
**Rule:** When the same virtio header / descriptor field is examined more than once during a single operation, copy it into a local (`PacketHeader`-style) struct first. Do not re-read `GuestMemory` after using a value for a bounds check.
**Why:** The VsockPacket abstraction was added precisely to "avoid potential time-of-check time-of-use problems that could occur if we'd read a header field directly from the underlying memory." Maintainers ask for this design choice to be called out in commit messages because it is easy to miss.
**How to spot:** Two `read_obj` / `load` calls for the same address in one logical operation; pattern `if mem.read_obj(addr)? > N { use(mem.read_obj(addr)?) }`; new code that reads a descriptor field both for validation and for use.
**Examples:** [VsockPacket abstraction commit](https://github.com/rust-vmm/vm-virtio/commits/main/crates/virtio-vsock), [vm-virtio#163 TOCTOU note request](https://github.com/rust-vmm/vm-virtio/pull/163#discussion_r865712739).

### R4. Use the right memory ordering — prefer Release/Acquire pairs over SeqCst, with explanatory comments — Concurrency
**Severity:** blocker
**Rule:** Atomic accesses to the avail/used rings, `used_event`, `avail_event`, and `flags` must use `Ordering::Release` on stores and `Ordering::Acquire` on loads (or `SeqCst` *fences* placed in the consumer before reading `avail_idx`). Never use `Ordering::SeqCst` on individual loads/stores; never use `Relaxed` where a fence is required. Add a comment explaining the producer/consumer pairing.
**Why:** Long thread in #18: Paolo and Gerry worked out the correct fence locations and bonzini wrote "Never use `SeqCst`, it's really hard to use and can lead to extremely complicated bugs… `SeqCst` fences are okay though." `AcqRel` is also explicitly rejected for the used-ring case ("AcqRel does not order previous stores against future loads"). Subtle bugs here corrupt guests under load and are hard to reproduce.
**How to spot:** Any new `Ordering::*` constant; `fence(...)` calls; `store`/`load` against guest memory ring indices; use of `write_obj` (non-atomic) where an atomic is expected.
**Examples:** [vm-virtio#18 memory ordering thread](https://github.com/rust-vmm/vm-virtio/pull/18#discussion_r438941027), [vm-virtio#18 SeqCst-not-AcqRel](https://github.com/rust-vmm/vm-virtio/pull/18#discussion_r482118132), [vm-virtio#18 add SeqCst fence before reading event](https://github.com/rust-vmm/vm-virtio/pull/18#discussion_r482137371).

### R5. Don't assume a `GuestMemory` access stays within one region — Memory safety
**Severity:** blocker
**Rule:** Do not use `get_slice` for ranges that may span regions (descriptor tables, indirect tables, ring areas can cross region boundaries). Use `read_obj` per element, `get_slices`, or `check_range`. Per the vm-memory 0.18 migration, prefer `check_range()` over `check_address()`.
**Why:** "The size of a virtio queue descriptor table is 16 * table_size, and the whole descriptor table may be bigger than a page (4K on x86). When the descriptor table crosses guest memory region boundary, `mem.get_slice(...)` will fail unexpectedly." Multiple commits revert/replace bulk-slice fetches with per-element reads to fix this.
**How to spot:** `mem.get_slice(addr, big_size)`; bulk casts of guest memory; relying on `address_in_range` only for the start address; new code using `check_address` instead of `check_range`.
**Examples:** ["Fix a possible guest memory access bug"](https://github.com/rust-vmm/vm-virtio/commits/main) (jiangliu, get_slice revert), ["Use check_range() instead of check_address()"](https://github.com/rust-vmm/vm-virtio/commits/main) (hreitz).

### R6. All virtio ring fields are little-endian on the wire — convert on every load/store — Endianness
**Severity:** blocker
**Rule:** Any field that lives in `Descriptor`, `VirtqUsedElem`, `avail`/`used` rings, or any other guest-visible virtqueue structure must go through `u{16,32,64}::from_le` on read and `::to_le` on write. New `ByteValued` fields must document their endianness; mock test helpers must convert too.
**Why:** Per the virtio spec, virtqueue values are little-endian regardless of host or guest. The repo has multiple "fix endianess in mock queue / used_idx / tests" commits to keep s390x working. `from_le`/`to_le` are no-ops on x86/aarch64 so there is no perf excuse.
**How to spot:** New `store`/`load` of a u16/u32/u64 from a virtqueue address without `to_le`/`from_le`; `read_obj` of a `repr(C)` struct whose fields aren't explicitly little-endian; assumption that host byte order applies inside ring memory.
**Examples:** ["queue: Add support for big-endian arches"](https://github.com/rust-vmm/vm-virtio/commits/main) (slp), ["virtio-queue: fix endianess issues in mock queue"](https://github.com/rust-vmm/vm-virtio/commits/main), [endianness in MockSplitQueue discussion](https://github.com/rust-vmm/vm-virtio/pull/118#discussion_r761821104).

### R7. Spec-mandated MUST/MUST NOT requirements must be enforced or have a negative test — Spec compliance
**Severity:** blocker
**Rule:** When a change touches queue or descriptor handling, cross-check against the virtio spec (1.1 / 1.2 / 1.3 csprd/csd). MUST/MUST NOT clauses get either enforcement code or a negative test verifying the device doesn't panic when a malicious driver violates them.
**Why:** Lauralt's "improve testing" series explicitly adds negative tests for spec MUSTs (e.g. "A driver MUST NOT decrement the available idx"). Reviewers cite spec sections by URL when correcting behavior ("The buffers in this test are device-readable, so from a spec point of view we shouldn't count those buffers as used").
**How to spot:** New behavior on driver-supplied fields with no spec citation in commit message; tests only covering the happy path; new flags handling that doesn't check for spec-defined invalid combinations.
**Examples:** [vm-virtio#132 spec-compliance test changes](https://github.com/rust-vmm/vm-virtio/pull/132#discussion_r794579398), [lauralt "improve testing" commit](https://github.com/rust-vmm/vm-virtio/commits/main).

### R8. Don't break the public crate API silently; document and version every change — API design / Release hygiene
**Severity:** blocker
**Rule:** Changes to the public surface (Queue, QueueT, DescriptorChain, traits, error variants, public fields) must be reflected in the CHANGELOG with a summary of what changed and why, and need a corresponding version bump per caret semver (0.x). Don't add `pub` fields to `Queue` — use setters/getters. Public traits that gain methods need a major bump.
**Why:** The repo is consumed by multiple downstream VMMs; sboeuf objected to repeated API churn ("At some point we have to stop breaking the API"). Multiple PR comments push back on vague changelog entries ("improve... is very vague, and not necessarily useful"). Public fields on `QueueState` are flagged as the root of many validation problems.
**How to spot:** New `pub` field on a struct that already has setters; renamed/removed public method without changelog entry; trait method added without version bump; mention of "improve X" in a changelog entry.
**Examples:** [vm-virtio#120 (API churn pushback)](https://github.com/rust-vmm/vm-virtio/pull/120), ["use caret requirements"](https://github.com/rust-vmm/vm-virtio/commit/1199627805b767979671d2a442e30f83b4bc3553), [QueueState public fields encapsulation thread](https://github.com/rust-vmm/vm-virtio/pull/149#discussion_r829182317).

## Major

### R9. Always justify or replace `unwrap`/`expect` — Error handling
**Severity:** major
**Rule:** In non-test code, `unwrap()` and `expect()` require a `// SAFETY:`-style comment proving the call cannot fail. Prefer combinators (`?`, `map_err`, `ok_or`, `and_then`), `try_into() as T` via the actual cast when safe, and returning a `Result`.
**Why:** "Please add a comment that explains why the `unwrap` is safe" and "We should explain why it is safe to unwrap here (even when it seems obvious)" are repeated maintainer asks. Even in tests, `assert!` is preferred when the failure mode matters; in production code, fuzzers turn unjustified `unwrap`s into crashes.
**How to spot:** Bare `.unwrap()`/`.expect("…")` outside `#[test]` / `#[cfg(test)]`; `try_into().unwrap()` followed by `as` cast (just use the cast); error-returning function that still uses `unwrap`.
**Examples:** [vm-virtio#162 unwrap → combinator](https://github.com/rust-vmm/vm-virtio/pull/162#discussion_r859596190), ["nit: use `as u64`" instead of `try_into().unwrap()`](https://github.com/rust-vmm/vm-virtio/issues), [vm-virtio#103 unwrap-safety comment](https://github.com/rust-vmm/vm-virtio/pull/103#discussion_r731161719).

### R10. Cover error paths and new public methods with unit tests — Testing
**Severity:** major
**Rule:** Every new public method needs a happy-path test and at least one negative test that exercises each error variant it can return. New error enum variants and new getters/setters require tests. Aim for stable/increasing kcov coverage.
**Why:** Maintainers reject "we'll add tests later" on the queue/device code. Coverage drops trigger explicit comments ("The coverage is dropping here quite a bit. Do we know what's getting missed?"). Multiple PRs were held until tests were added.
**How to spot:** New `pub fn` without a `#[test]` exercising it; new `Error::*` variant with no test producing it; PR drops the kcov coverage value without explanation; `Result`-returning function only tested on the `Ok` branch.
**Examples:** [vm-virtio#150 coverage drop discussion](https://github.com/rust-vmm/vm-virtio/pull/150#discussion_r920952190), ["Can you also add tests for the new setters/getters?"](https://github.com/rust-vmm/vm-virtio/pull/112), [vm-virtio#1 "Error cases aren't covered"](https://github.com/rust-vmm/vm-virtio/pull/1#discussion_r288085316).

### R11. Gate test helpers behind `feature = "test-utils"`, not raw `cfg(test)` — Testing / Cargo
**Severity:** major
**Rule:** Helpers consumed by other crates' tests (mock queue, chain builders, fixture types) live in a dedicated module behind a non-default `test-utils` feature. They cannot be under `#[cfg(test)]` (other crates can't import that), but they also must not leak into release builds.
**How to spot:** New `pub fn` with `#[cfg(test)]` that another crate's tests reference; introducing `GuestMemoryMmap` as a non-dev dependency to satisfy a test helper; adding `test-utils` items without `#[cfg(feature = "test-utils")]`.
**Why:** This pattern is borrowed from event-manager and re-emphasized in vm-virtio: "we should keep auxiliary logic separate from the 'main' functionality, so the latter is smaller and thus easier to review, test, and audit."
**Examples:** [test-utils feature discussion](https://github.com/rust-vmm/vm-virtio/pull/148#discussion_r819507525), [test-utilities for invalid-avail-idx test](https://github.com/rust-vmm/vm-virtio/pull/149).

### R12. Reject `pub` fields on `Queue`/`QueueState`; expose validated setters/getters — Encapsulation
**Severity:** major
**Rule:** Queue-like types must not have `pub` fields. Mutation goes through setters that validate per spec; reads go through getters with no `get_` prefix. State-only types meant for save/restore are the one exception, but their consumers must re-validate before constructing a runtime `Queue`.
**Why:** Public fields let callers bypass spec checks and were the root cause of multiple validation bugs ("the `QueueState`'s fields are public, which is okay for a state object, but since the `QueueState` *is* the `Queue`, the fact that its fields are public is no longer good"). Many fuzzing crashes trace back to setting fields directly.
**How to spot:** New `pub` field on `Queue`/`QueueState`/`DescriptorChain` family; getter named `get_x` instead of `x`; setter that just writes the field without bounds checking.
**Examples:** [vm-virtio#1 getter naming](https://github.com/rust-vmm/vm-virtio/pull/1#discussion_r288086424), [vm-virtio#149 public fields → invalid state](https://github.com/rust-vmm/vm-virtio/pull/149#discussion_r829182317), ["extend Queue setters and don't use pub fields"](https://github.com/rust-vmm/vm-virtio/commits/main).

### R13. Implement `std::error::Error` on all public error enums; name variants for what they describe — Error handling / API
**Severity:** major
**Rule:** Public errors implement `std::error::Error` (and `Display`). Variant names describe the failed invariant (`InvalidIndex`, `InvalidMemoryAccess`, `GuestMemoryError`) and do not name a specific call site. Use consistent word order across the crate (rust API guidelines C-WORD-ORDER).
**Why:** Multiple comments asking for `impl std::Error`, for renaming variants for clarity, and for word-order consistency (cited rust-lang/api-guidelines).
**How to spot:** New error enum without `impl std::error::Error` (or `thiserror` derive that provides it); variant names like `FailedToReadDesc` that bake in the call; inconsistent naming across siblings.
**Examples:** ["Can you implement std::Error for this one?"](https://github.com/rust-vmm/vm-virtio/pull/167), ["rename this to InvalidMemoryAccess"](https://github.com/rust-vmm/vm-virtio/pull/167) (API-guidelines link cited).

### R14. Relax trait bounds to what the body actually needs — API design / Generics
**Severity:** major
**Rule:** Don't require `M: GuestAddressSpace` when only `M: Deref<Target: GuestMemory>` is needed. Don't require `Sized` unless the function actually requires sizedness. Don't require both `Deref` and `DerefMut` (the latter implies the former).
**Why:** Several PRs explicitly relax these bounds. Tighter-than-needed bounds force downstream VMMs into awkward type plumbing and block memory-hotplug designs.
**How to spot:** New generic `M: GuestAddressSpace` bound on a queue/descriptor type whose impl only dereferences `M`; redundant `Deref + DerefMut`; spurious `?Sized` markers (or missing ones).
**Examples:** ["relax trait bounds for AvailIter & DescriptorChain"](https://github.com/rust-vmm/vm-virtio/commits/main), [vm-virtio#152 follow-up](https://github.com/rust-vmm/vm-virtio/issues/152), ["DerefMut implies Deref" comment](https://github.com/rust-vmm/vm-virtio/pull/148).

### R15. Define dependencies with both version and caret, never wildcards or path-only — Cargo
**Severity:** major
**Rule:** Inter-crate deps in this workspace use `{ version = "0.X", path = "../foo" }` for development, but the published `Cargo.toml` must always carry a caret version (`0.2`, not `*`, not path-only). For pre-1.0 crates, caret = compatible patch range.
**Why:** crates.io disallows wildcard dependencies; path-only deps can't be published. Caret semantics are required so a 0.x consumer doesn't accidentally pick up a breaking change. Discussed repeatedly.
**How to spot:** New dep with `version = "*"`; deps that only have a `path` (no version); `>=` ranges without an upper bound; missing `=` on the rare ser/state-crate-lockstep dependency.
**Examples:** ["use caret requirements for rust-vmm crates"](https://github.com/rust-vmm/vm-virtio/commit/1199627805b767979671d2a442e30f83b4bc3553), [crates.io wildcard ban citation](https://github.com/rust-vmm/vm-virtio/pull/1#discussion_r285573256).

### R16. Don't pull heavy or unmaintained crates as runtime deps — Cargo / Dependency hygiene
**Severity:** major
**Rule:** Avoid pulling `tempfile`, `cloudabi`, `winapi-*-pc-windows-gnu`, etc. into runtime closures. Test-only deps go to `[dev-dependencies]`; backend implementations (e.g. `vm-memory/backend-mmap`) live behind features or as dev-deps so consumers can pick their own.
**Why:** vm-virtio is consumed by multiple VMMs that each provide their own `vm-memory` backend; depending on a specific implementation breaks them. Maintainers also dislike pulling in Windows or wasm-target transitive deps.
**How to spot:** New entry in `[dependencies]` (not `[dev-dependencies]`) that is only used under `#[cfg(test)]`; depending on `vm-memory` features like `backend-mmap` from a library crate.
**Examples:** [vm-virtio#14 backend-mmap should be dev-only](https://github.com/rust-vmm/vm-virtio/pull/14#discussion_r395214894), ["I would not use tempfile because it pulls a lot of weird dependencies"](https://github.com/rust-vmm/vm-virtio/pull/1).

### R17. Commit messages explain *why*, follow 50/72, link issues with `Fixes:` URLs — Commit hygiene
**Severity:** major
**Rule:** Commit subject ≤ 50 chars; body wrapped at 72; body explains rationale (the *why*), not the diff. Reference issues with full URL (`Fixes: https://github.com/rust-vmm/vm-virtio/issues/NNN`) so GitHub auto-closes and `git log` is searchable. Squash review-fixup commits before merge; keep each commit independently bisectable.
**Why:** CI enforces commit-message format; many PRs fail it. "Just saying in the commit message that we're 'improving testing' is an understatement ;)" — reviewers regularly push back on vague subjects and ask for the *why*.
**How to spot:** Commit title > 50 chars; body that paraphrases the diff; `#NNN` shorthand instead of full URL; multiple fix-up commits not squashed; `--amend` not done when reviewer asked.
**Examples:** ["50/72 rule" comment](https://github.com/rust-vmm/vm-virtio/pull/132), ["Just saying in the commit message that we're 'improving testing' is an understatement"](https://github.com/rust-vmm/vm-virtio/pull/132), [commit-format test failures](https://github.com/rust-vmm/vm-virtio/pulls?q=commit+format).

### R18. Use `checked_add` / `checked_sub` / `checked_mul` (or document non-overflow) — Memory safety
**Severity:** major
**Rule:** Integer arithmetic on offsets, lengths, indices, and counters uses `checked_*` and returns an error on overflow. If the operation can provably not overflow, write a `// can't overflow because …` comment. Wrapping arithmetic uses `Wrapping<T>` explicitly.
**Why:** "We should not use unchecked operations, either use checked ones or explain why things can not overflow." Comments cite saturating/checked options with stdlib URLs. Fuzzing found one path that overflows usize when summing residual bytes.
**How to spot:** Bare `+` / `-` on `usize` derived from guest memory; mixing `Wrapping<u16>` with naked `u16`; new code with no comment about why it can't overflow.
**Examples:** ["use checked operations or explain"](https://github.com/rust-vmm/vm-virtio/pull/132#discussion_r791523785), ["2^32 byte cap"](https://github.com/rust-vmm/vm-virtio/commit/27740a5118878b187fefe0b8be72b8ebd8742491).

### R19. Document the public interface; `#[deny(missing_docs)]` on every crate — Documentation
**Severity:** major
**Rule:** All public items must have a `///` doc comment with at least one sentence + an example where non-obvious. Crates set `#![deny(missing_docs)]` at the root. URLs in docs use `<...>` so rustdoc treats them as links.
**Why:** "Please add `#[deny(missing-docs)]` and comment the public interface" is one of the earliest standing asks. Bare URLs were converted to angle-bracketed form to fix `rustdoc::bare_urls` clippy warning on the new `cargo doc` CI step.
**How to spot:** New `pub fn`/`pub struct`/`pub enum` with no doc comment; doc strings without `<...>` around URLs; missing `#![deny(missing_docs)]` on a new crate.
**Examples:** [vm-virtio#1 missing-docs request](https://github.com/rust-vmm/vm-virtio/pull/1#discussion_r285575631), ["fix hyperlink in documentation"](https://github.com/rust-vmm/vm-virtio/commits/main) (stefano-garzarella), [vm-virtio#392 rustdoc nits — intra-doc links, missing backticks, drop redundant URL paths](https://github.com/rust-vmm/vm-virtio/pull/392#discussion_r3274394784).

### R20. Don't reinvent `vm-memory` primitives — Memory safety / API
**Severity:** major
**Rule:** Use `VolatileRef<T>`, `VolatileSlice`, `AtomicRef`, `get_atomic_ref`, `check_range`, `read_obj`, `write_obj` from vm-memory. Don't roll local equivalents (e.g. `SomeplaceInMemory`). Use the `integer-atomics` feature for atomic guest-memory accesses, not `write_obj` for ordering.
**Why:** "I think this would be simpler if you just use `VolatileRef<Descriptor>`. Perhaps with that change SomePlaceInMemory is not needed at all" — Bonzini's later commit drops the parallel implementation. `mem.write_obj` is not atomic and was flagged for that reason.
**How to spot:** New offset-based load/store helpers; local wrapper types around guest pointers; using `write_obj` on a field that needs to be atomic relative to the guest.
**Examples:** [VirtqDesc → VolatileRef commit](https://github.com/rust-vmm/vm-virtio/commits/main), [vm-virtio#18 "use integer-atomics feature of vm-memory"](https://github.com/rust-vmm/vm-virtio/pull/18#discussion_r435149316).

### R21. Fuzz targets must compile against `path = ".."` deps and cover the full descriptor-chain ingest path — Testing / Security
**Severity:** major
**Rule:** New parsing logic (descriptors, packets, requests) gets a libfuzzer target. Targets use `path = "../.."` for in-tree deps so the fuzzer always tests the local code. Timeout is 60s, not the libfuzzer default 1200s. Use structure-aware fuzz inputs (Serialize/Deserialize) and add a Rust unit test that produces a valid input file.
**Why:** Fuzzing has surfaced multiple panics in this crate; documented practice is captured in commit messages and fuzz/README.
**How to spot:** New parser without a fuzz target; fuzz target depending on a crates.io version of the same workspace crate; default 1200s timeout in `cargo fuzz` invocation; no input-generation test.
**Examples:** ["use a timeout of 60 seconds"](https://github.com/rust-vmm/vm-virtio/commits/main), ["fuzz queue: split test case in multiple functions"](https://github.com/rust-vmm/vm-virtio/commits/main), ["generate custom fuzz input for virtio_queue"](https://github.com/rust-vmm/vm-virtio/commits/main).

### R22. Lock granularity belongs at the Queue level, not below it — Concurrency / API design
**Severity:** major
**Rule:** Do not introduce per-method `Arc<Mutex<…>>` wrappers that take `&mut self` and lock for the duration of a single operation. Concurrency primitives on queues must expose a guard that holds the lock across a coherent sequence (`iter`, `add_used`, `needs_notification`).
**Why:** PR #76 introduced `QueueStateSync` with extremely short critical sections "that do not make it possible to enforce any invariant on the virtqueue, making QueueStateSync more or less useless without other locking built outside the crate." Subsequent PR removed it in favor of Queue-level locking.
**How to spot:** New `Arc<Mutex<QueueState>>` field; per-getter lock; method named `lock(&mut self)`.
**Examples:** [vm-virtio#76 design critique](https://github.com/rust-vmm/vm-virtio/pull/76), follow-up commit "queue: ditch QueueStateSync".

### R23. `is_valid()` is not a substitute for real invariants — API design
**Severity:** major
**Rule:** Don't lean on `is_valid()` as the only validation seam. Checks belong in setters (spec MUSTs), in `try_from` for state→Queue conversions, and at deserialization. `is_valid()` is a convenience cross-check, not a guarantee that callers will invoke.
**Why:** "I personally dislike the pattern with `is_valid`. The callers of the interface should not know that they **have** to call `is_valid`." Multiple maintainers concur; the long-term direction is to make valid construction the only way.
**How to spot:** New validation logic added to `is_valid()` instead of the corresponding setter; comments saying "caller must call is_valid before X"; new code depending on the result of `is_valid()` for memory safety rather than just configuration sanity.
**Examples:** [vm-virtio#150 is_valid discussion](https://github.com/rust-vmm/vm-virtio/pull/150), [vm-virtio#149 thread](https://github.com/rust-vmm/vm-virtio/pull/149#discussion_r829182317).

### R24. Don't `log::error!` from the crate; surface events via a trait — Logging
**Severity:** major
**Rule:** Library crates do not pull in `log` and emit messages directly. Define a callback trait (cf. vm-superio's `Events` pattern) so the VMM decides how to handle misconfiguration, or return an `Error`.
**Why:** Tracked issue + comments cite the vm-superio precedent. Direct logging is a dependency burden on every consumer and makes the crate harder to embed.
**How to spot:** `error!(...)` / `warn!(...)` macro use inside the library code; new `log` dependency in `Cargo.toml`.
**Examples:** [vm-virtio issue: replace log crate with trait](https://github.com/rust-vmm/vm-virtio/issues/94), [logging-on-misconfig comment](https://github.com/rust-vmm/vm-virtio/pull/112).

### R25. Don't ship checked-in bindings that are arch-specific without explanation — virtio-bindings hygiene
**Severity:** major
**Rule:** `virtio-bindings` ships generated bindings checked into the repo, per arch (after build.rs experiment was reverted because libclang on the build host was onerous). When regenerating, do not edit by hand; if `bindgen` produces arch-different output, generate per-arch and document the matrix.
**Why:** Compile-time alignment asserts produced by bindgen 0.70 broke i686 builds (Fedora task 127997322). Repo went build.rs → reverted → checked-in per-arch with a `generate-bindings.sh` script.
**How to spot:** Hand-edited generated file; bindings regenerated on only one host arch; missing per-arch CI step.
**Examples:** ["check in generated bindings again"](https://github.com/rust-vmm/vm-virtio/commits/main) (alyssais), ["use bindgen library from build.rs"](https://github.com/rust-vmm/vm-virtio/commit/2c21f2536b0ab84589f011f3c3c395803bf9c6f1) (hajnoczi, later reverted).

### R26. Don't change behavior with a boolean flag parameter — API design
**Severity:** major
**Rule:** Functions that branch on a `bool` parameter to do meaningfully different things should be split into two functions sharing a private helper. Prefer enum parameters when more than two modes exist.
**Why:** Cited as an antipattern with a stackexchange reference; appeared in `build_desc_chain(... single: bool)` and was rejected.
**How to spot:** New `pub fn foo(..., bool)` where the bool toggles entire branches; reviewer-suggested refactor not yet applied.
**Examples:** [vm-virtio#132 boolean-parameter antipattern](https://github.com/rust-vmm/vm-virtio/pull/132).

## Minor

### R27. Replace magic numbers with named constants — Style
**Severity:** minor
**Rule:** Numeric literals like `16`, `0x10`, `4`, `2` in queue/descriptor code get a `const` with a spec-grounded name (`VIRTQ_USED_RING_HEADER_SIZE`, `VRING_DESC_ALIGN_SIZE`, `DEFAULT_DESC_TABLE_ADDR`).
**How to spot:** Bare hex/decimal literals in offset arithmetic; same number appearing in two places.
**Examples:** [vm-virtio#1 magic numbers](https://github.com/rust-vmm/vm-virtio/pull/1#discussion_r288086711), [issue: reduce magic numbers](https://github.com/rust-vmm/vm-virtio/issues).

### R28. Drop `get_` prefix on getters; keep names idiomatic — Style
**Severity:** minor
**Rule:** Rust getters are `foo()`, not `get_foo()`. Boolean checks are `is_…` or `has_…`; spec-anchored boolean checks may use `refers_to_…`. Setters that *don't* mutate self (atomic store via interior mutability) should be named with `store_` or document the choice.
**Examples:** [vm-virtio#1 get_ prefix](https://github.com/rust-vmm/vm-virtio/pull/1#discussion_r288086424), [has_indirect → refers_to_indirect_table](https://github.com/rust-vmm/vm-virtio/pull/103).

### R29. Comment lines ≤ 100 chars; code ≤ 80 — Style
**Severity:** minor
**Rule:** Wrap comments at 100 columns, code at 80. `cargo fmt` enforces some of this; the rest is reviewer eyeballs.
**Examples:** [vm-virtio#153 80-char nit](https://github.com/rust-vmm/vm-virtio/pull/153#discussion_r827809069).

### R30. Use edition-2018 idioms — Style
**Severity:** minor
**Rule:** No `extern crate` declarations (we're on edition 2018+). Prefer `use` over `extern crate`. Prefer `is_none_or` / `is_some_and` over `map_or(true/false, …)` once on a clippy-supporting toolchain.
**Examples:** [extern crate not needed](https://github.com/rust-vmm/vm-virtio/pull/110#discussion_r736333446), ["fix clippy warnings on Rust 1.85"](https://github.com/rust-vmm/vm-virtio/commit/1ec036a2db9491d7788947dde5d635032fa1ad02).

### R31. Clean clippy; fmt; combine related comments — Style
**Severity:** minor
**Rule:** `cargo fmt` and `cargo clippy -- -D warnings` must pass. Use `+=` instead of `x = x - 1`. Avoid redundant `to_string()` calls. Combine adjacent overflow-safety comments instead of repeating per line.
**Examples:** [clippy assign_op_pattern](https://github.com/rust-vmm/vm-virtio/pull/162), [combine overflow comments](https://github.com/rust-vmm/vm-virtio/pull/132).

### R32. Update CHANGELOG with the same link format as sibling crates — Release hygiene
**Severity:** minor
**Rule:** Match vm-memory / vm-superio CHANGELOG style: each entry links to the PR / issue, version-compatible-with notes for ser/state crates, and lockstep version statements where applicable.
**Examples:** [vm-virtio#165 CHANGELOG style](https://github.com/rust-vmm/vm-virtio/pull/165#discussion_r867877125), [version-compatibility note request](https://github.com/rust-vmm/vm-virtio/pull/166).

### R33. Examples live in `examples/`, not in rustdoc that rots — Documentation
**Severity:** minor
**Rule:** Non-trivial usage examples go in `crates/<crate>/examples/` so they compile in CI. Inline rustdoc examples are short and exercised by `cargo test --doc`.
**Examples:** [examples/ vs rotting rustdoc](https://github.com/rust-vmm/vm-virtio/pull/115).

### R34. Spell virtio consistently and fix typos — Style
**Severity:** minor
**Rule:** "virtio" (lowercase) in prose unless starting a sentence; "Virtio" only when sentence-initial or referring to a trademark; consistency with vm-memory/firecracker. Don't leave typos in commit messages — amend.
**Examples:** [Virtio vs virtio nit](https://github.com/rust-vmm/vm-virtio/pull/1#discussion_r285572618), [typo in commit s/flotaing/floating](https://github.com/rust-vmm/vm-virtio/pull/1#discussion_r288090988).

### R35. Use `path = "../.."` *and* a version on workspace siblings (with `=` for ser-crate lockstep) — Cargo
**Severity:** minor
**Rule:** Workspace siblings depend on each other with both `path` and `version` so local builds use the path but published crates carry the version constraint. Ser/state companion crates use `=` to lock to the exact runtime version they were generated against.
**Examples:** [virtio-queue vs virtio-vsock dep style](https://github.com/rust-vmm/vm-virtio/pull/170#discussion_r880546450), ["use `=` for ser↔runtime version mapping"](https://github.com/rust-vmm/vm-virtio/pull/166#discussion_r870253116).

### R36. Don't repurpose existing tests; add new ones — Testing
**Severity:** minor
**Rule:** When adding behavior, don't morph an existing test's assertions; add a new test next to it. Test helper functions are named `check_…`, not `test_…`. Add a `// purpose: …` line to each test.
**Examples:** [test helper naming](https://github.com/rust-vmm/vm-virtio/pull/140#discussion_r817459741), ["add comments at the start of each test"](https://github.com/rust-vmm/vm-virtio/pull/132).

### R37. Keep state separate from runtime computation — Serialization / API
**Severity:** minor
**Rule:** Save/restore state structs hold raw data only. Anything that's *computed* (e.g. wrapping arithmetic, derived indices) is not part of the state — save the raw u16, derive the `Wrapping<u16>` on restore.
**Examples:** ["The fact that this is wrapping is a matter of function, not state"](https://github.com/rust-vmm/vm-virtio/pull/149).

## Non-actionable (excluded)

Roughly 1,100 entries are pure social/process traffic: short approvals ("LGTM", "Thanks!", "Looks good!", emoji-only reacts), CI-bot rebase pings, `@dependabot rebase`, quoted-reply markdown without new content (598 empty bodies, 179 lines starting with `>` only), commit-format-failed reminders that simply re-paste the failure, and merge-queue scheduling chatter. These shape the playbook only inasmuch as their frequency confirms which behaviors maintainers actively police (commit-message format, `cargo fmt`, CHANGELOG style, dependency hygiene). They do not introduce reviewable patterns on a *diff*.

---

**Caveats.** This is a multi-crate workspace (virtio-queue, virtio-queue-ser, virtio-device, virtio-blk, virtio-vsock, virtio-bindings); many rules are queue-centric because queue churn dominates the data. Authors are not weighted, but recurrent reviewers (andreeaflorescu, lauralt, alexandruag, stefano-garzarella, bonzini, jiangliu, slp) drive the consensus reflected here. Spec-citation rules (R1, R6, R7) implicitly require a virtio-spec lookup that an automated reviewer can only approximate from cited URLs and constant names.
