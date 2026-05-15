# rust-vmm/vm-memory Reviewer Playbook

_Generated from 3107 entries (1288 inline / 746 conversation / 159 summary / 215 description / 399 commit / 79 issue_body / 221 issue_comment) by 107 contributors. Last updated: 2026-05-15._

vm-memory is a Rust library providing guest memory abstractions (GuestMemory, GuestRegion, VolatileSlice, ByteValued, Bitmap) for VMMs. The dominant review concerns are soundness of `unsafe` code, volatile/atomic access discipline, alignment, address-arithmetic overflow, dirty-page bitmap tracking, API/semver hygiene for a downstream-heavy library, and consistent CI/clippy/Miri practice. Recurring maintainer voices (recurrence drives severity): bonzini, roypat, jiangliu, alexandruag, andreeaflorescu, XanClic, Ablu, lauralt, vireshk.

## How to use this playbook
Walk every rule against the diff. Cite the rule number (e.g. R7) and link to an example from this repo when flagging an issue.

## Blocker

### R1. Mark any function that places its safety invariants on the caller as `unsafe fn` — Memory safety / unsafe code
**Severity:** blocker
**Rule:** If a function's `SAFETY` documentation requires the caller to uphold invariants (valid pointer, non-overlapping ranges, length bounds, alignment, FD validity, etc.), the function MUST be declared `unsafe fn`. Wrapping the body in an `unsafe { ... }` block alone is not sufficient — `unsafe` is part of the function's interface, not a compile-time opt-out.
**Why:** Recurring complaint from Ablu, andreeaflorescu, roypat. Allowing fully safe-looking call sites to violate invariants (e.g. bad `dst` pointer, FD that does not satisfy `AsRawFd`'s assumed safety) is how soundness holes leak out of vm-memory and become CVE-class bugs in firecracker/cloud-hypervisor. "If a function takes a pointer argument, it should almost always be marked unsafe."
**How to spot:** A `/// # Safety` block, a `// SAFETY:` comment inside the body, a `*const`/`*mut`/`RawFd`/`unsafe { from_raw_parts… }` argument, or a precondition phrased "caller must ensure…" on a non-`unsafe` `fn`. Bonus red flag: changing a function from `unsafe` to safe without removing the precondition.
**Examples:** [vm-memory#231](https://github.com/rust-vmm/vm-memory/pull/231#discussion_r1203792466), [vm-memory#231](https://github.com/rust-vmm/vm-memory/pull/231#discussion_r1209094556), [vm-memory#321](https://github.com/rust-vmm/vm-memory/pull/321#discussion_r2176893926), [vm-memory#69](https://github.com/rust-vmm/vm-memory/pull/69#discussion_r373015827).

### R2. Every `unsafe` block/function must have a `// SAFETY:` / `# Safety` comment justifying invariants — Memory safety / unsafe code
**Severity:** blocker
**Rule:** Each `unsafe { ... }` block needs a preceding `// SAFETY:` comment explaining why the pointer, slice, length, alignment, lifetime, and aliasing invariants hold. Each `pub unsafe fn` needs a `# Safety` doc section enumerating preconditions. Generic "looks fine" reasoning is not acceptable — even when "the reasoning seems trivial or it gets repetitive."
**Why:** Repeated request (alexandruag, andreeaflorescu, alxiord). Without SAFETY comments, reviewers and future maintainers cannot tell whether the invariant is still upheld after refactors, and Miri/CI regressions are hard to diagnose.
**How to spot:** `unsafe { ... }` with no preceding `// SAFETY:` comment, or an `unsafe fn` whose doc-comment lacks `# Safety`. Also flag SAFETY comments that handwave ("obviously ok") rather than naming the invariants.
**Examples:** [vm-memory#1](https://github.com/rust-vmm/vm-memory/pull/1#discussion_r266240008), [vm-memory#69](https://github.com/rust-vmm/vm-memory/pull/69#discussion_r373015827), [vm-memory#7](https://github.com/rust-vmm/vm-memory/pull/7#discussion_r269668777), [vm-memory#235](https://github.com/rust-vmm/vm-memory/pull/235#discussion_r1209714040).

### R3. Never hand out a Rust reference (`&T`/`&mut T`/`&[u8]`/`&mut [u8]`) into guest memory — Memory safety / unsafe code
**Severity:** blocker
**Rule:** Guest memory is volatile (the guest can mutate it concurrently from another vCPU). Constructing a Rust reference to it — including via `slice::from_raw_parts[_mut]`, `as_slice`/`as_mut_slice`, or by passing a `VolatileSlice`'s underlying bytes to arbitrary `Read`/`Write` impls — violates Rust's aliasing rules and is undefined behavior. Use `VolatileSlice` / `VolatileRef` / `VolatileArrayRef` + `read_volatile`/`write_volatile`, or the `ReadVolatile`/`WriteVolatile` traits, or a `*mut u8` from `ptr_guard()`.
**Why:** This is the foundational soundness rule of the crate. The `AsSlice` trait was removed precisely because it leaked references that could be reborrowed by safe `Read` impls and trigger UB (Miri demonstrated it). The `Read/WriteVolatile` traits exist to replace `read_from`/`write_to`, which used to slip references through arbitrary `Read`/`Write`.
**How to spot:** New uses of `as_slice`/`as_mut_slice`, `slice::from_raw_parts[_mut]` on a guest pointer, `&buf[..]` derived from a `VolatileSlice`, `read_from`/`write_to` introduced on a guest buffer, or any `impl Read/Write for SomethingWithGuestMemory`.
**Examples:** [vm-memory@7b16aeb (Remove the AsSlice trait)](https://github.com/rust-vmm/vm-memory/commit/7b16aeb121e50f055aece4061c71cc79133e158a), [vm-memory@0173112 (Introduce Read/WriteVolatile)](https://github.com/rust-vmm/vm-memory/commit/0173112301cafb2f0d5fd072ebba67995095dd7a), [vm-memory@641d08f (use pointers, not slices)](https://github.com/rust-vmm/vm-memory/commit/641d08f96db7fa375ecdf294b6d2cd2cd2ad2767).

### R4. Use `read_volatile`/`write_volatile` (or `Atomic*`) for every guest-memory access — Memory safety / unsafe code
**Severity:** blocker
**Rule:** Non-volatile loads/stores on guest memory (raw `ptr::read`, `*ptr`, `memcpy` via `&mut [u8]`, `ptr::copy*` without justification, `Vec::extend_from_slice` etc.) may be elided or reordered by the compiler, and racing with the guest is a data race. Use `ptr::read_volatile`/`ptr::write_volatile`, the `VolatileSlice` accessors, or `Atomic*` operations.
**Why:** alexandruag and bonzini repeatedly flagged this in early PRs; it is the reason `copy_slice`/`copy_to`/`copy_from` use `read_volatile`/`write_volatile` in a loop rather than `ptr::copy_nonoverlapping`. Mixing volatile and non-volatile accesses to the same bytes is also forbidden ("don't mix atomic and non-atomic accesses to the same location").
**How to spot:** Raw `ptr::read`/`*ptr`/`ptr::write` on `self.addr` or any guest-derived pointer; `memcpy`/`ptr::copy` on guest memory without a comment explaining preserved volatile semantics; conversion of guest memory to `&[u8]` followed by safe Rust operations.
**Examples:** [vm-memory#1](https://github.com/rust-vmm/vm-memory/pull/1#discussion_r266242044), [vm-memory#1](https://github.com/rust-vmm/vm-memory/pull/1#discussion_r266242835), [vm-memory#19](https://github.com/rust-vmm/vm-memory/pull/19#discussion_r289745193).

### R5. `read_volatile`/`write_volatile` require natural alignment — check or use `read_unaligned` — Memory safety / unsafe code
**Severity:** blocker
**Rule:** `ptr::read_volatile::<T>(p)` is UB if `p` is not aligned to `align_of::<T>()`. For `VolatileRef`/`aligned_as_ref`/`get_atomic_ref` you MUST check (or guarantee structurally via `#[repr(C, packed)]`/byte-granular API) alignment before deref. For naturally unaligned access use `read_unaligned`/`write_unaligned` plus a compiler barrier, or wrap the value in `#[repr(C, packed)] Packed<T>`.
**Why:** Multiple maintainers (alexandruag, jiangliu, bonzini) flagged this; Miri caught it for tests that assumed `Vec<u8>` was 8-byte aligned. Atomics inherit the same requirement, with the additional rule that atomic ops must not straddle page boundaries.
**How to spot:** `read_volatile::<T>(self.addr.add(off))` where `off` is not a multiple of `align_of::<T>()`; `aligned_as_ref`/`aligned_as_mut` callers that don't sanity-check the address; new `#[repr(C)]` structs holding `u16`/`u32`/`u64` accessed at byte offsets.
**Examples:** [vm-memory#1](https://github.com/rust-vmm/vm-memory/pull/1#discussion_r266242044), [vm-memory#19](https://github.com/rust-vmm/vm-memory/pull/19#discussion_r291660849), [vm-memory@146a8ea (miri: fix alignment)](https://github.com/rust-vmm/vm-memory/commit/146a8ea50453f4f208c47690ce9341811e67ac8d).

### R6. Address and offset arithmetic must use `checked_*`/`wrapping_*` — never `as` casts that can truncate or `+`/`-`/`*` that can overflow — Error handling
**Severity:** blocker
**Rule:** All arithmetic on `GuestAddress`/`usize`/`u64` lengths must use `checked_add`/`checked_mul`/`checked_offset`/`saturating_*` (returning an error or `None`) or explicit `wrapping_*` with a justification comment. `(x as usize)` from a `u64` is forbidden on 32-bit targets without a bounds check; `(usize * usize) as u64` can overflow and panic in debug, silently wrap in release. `ptr::add`/`ptr::offset` are UB if the result overflows `isize`.
**Why:** Recurring (jiangliu, lauralt, alexandruag, roypat, Ablu, XanClic). `check_range()` was added specifically because `checked_offset` was being misused to mean "whole range valid." A `usize` cast from `u64` motivated CVE-style audits; `try_access` callback overflow bugs surfaced as crashes.
**How to spot:** `as usize`/`as u64`/`as isize` on a value that could exceed the target type; bare `+`/`-`/`*` on user-derived sizes; `ptr.add(off)`/`ptr.offset(off)` where `off` is not provably `<= isize::MAX`; `region.len() + start_addr` without `checked_add`.
**Examples:** [vm-memory#32](https://github.com/rust-vmm/vm-memory/pull/32#discussion_r294659626), [vm-memory#145](https://github.com/rust-vmm/vm-memory/pull/145#discussion_r590483820), [vm-memory#7](https://github.com/rust-vmm/vm-memory/pull/7#discussion_r269799952), [vm-memory#19](https://github.com/rust-vmm/vm-memory/pull/19#discussion_r289652026), [vm-memory#260](https://github.com/rust-vmm/vm-memory/pull/260#discussion_r1383342679).

### R7. `ByteValued` impls require `#[repr(C)]` (or `#[repr(transparent)]`) and types with no padding holes / no UB bit-patterns — Memory safety / unsafe code
**Severity:** blocker
**Rule:** `ByteValued` (or its planned `zerocopy` successor) means "any bit pattern of `size_of::<Self>()` bytes is a valid instance." Implementations must be `Copy + Send + Sync + 'static`, `#[repr(C)]` (or `repr(transparent)`), and contain no types whose set of valid bit-patterns is restricted. Forbidden: `bool`, `AtomicBool`, `char`, references, `NonZero*`, enums without explicit `repr` + exhaustive discriminants, padding bytes that may be read.
**Why:** alexandruag explicitly excluded `AtomicBool` from `AtomicInteger` because non-`{0,1}` bytes are UB to interpret as `bool`. Reading guest-controlled bytes as `ByteValued` is the crate's main attack surface.
**How to spot:** `impl ByteValued for X { }` on a struct without `#[repr(C)]`, on enums, on tuples, on types containing `bool`, references, or unions; absence of test that round-trips arbitrary bytes.
**Examples:** [vm-memory#115](https://github.com/rust-vmm/vm-memory/pull/115#discussion_r494957125), [vm-memory#19](https://github.com/rust-vmm/vm-memory/pull/19#discussion_r289737448), [vm-memory#307](https://github.com/rust-vmm/vm-memory/pull/307#discussion_r1939238659).

### R8. Mark every write to guest memory in the dirty-page bitmap — Memory safety / unsafe code
**Severity:** blocker
**Rule:** Any code path that produces a writable view of guest memory — `as_ptr`/`as_mut_ptr`, `aligned_as_mut`, `get_atomic_ref`, `subslice`, `ptr_guard_mut`, an `IoMemory::get_slices()` write iterator — must call `bitmap.mark_dirty(offset, len)` for the bytes that may be written, OR document loudly that the caller is responsible. Live migration / vhost-user IOTLB correctness depends on this.
**Why:** Recurring from likebreath, alexandruag, lauralt. Missing dirty-tracking calls caused cloud-hypervisor live-migration corruption on virtio-blk. New `IoMemory`/IOMMU support added a second IOVA bitmap that ALSO must be marked.
**How to spot:** New write-capable API on `VolatileSlice`/`VolatileRef`/`VolatileArrayRef` without a corresponding `bitmap()` interaction; new `IoMemory` impl whose `try_access(write=true, ...)` closure doesn't dirty the bitmap; new `MmapRegion`-style backend that returns `*mut u8` without bitmap hookup.
**Examples:** [vm-memory#125](https://github.com/rust-vmm/vm-memory/pull/125#discussion_r621752853), [vm-memory#125](https://github.com/rust-vmm/vm-memory/pull/125#discussion_r629443462), [vm-memory@3fd7249 (IoMemory IOVA bitmap)](https://github.com/rust-vmm/vm-memory/commit/3fd7249f001ac07dffac92e0e5705f23ced63445).

### R9. Honor cross-region / cross-mapping boundaries: respect `try_access`'s `count` parameter and never read/write across the boundary — Memory safety / unsafe code
**Severity:** blocker
**Rule:** When a `Bytes` access spans multiple `GuestMemoryRegion`s (or, in the IOMMU/virtual-memory model, multiple pages), the closure passed to `try_access` is given a slice valid for *up to* `count` bytes, not more. Implementations must clamp to `count` and aggregate the total. `get_slice(addr, len)` is NOT guaranteed to return a slice of length `len` — always assert/clamp on the returned slice's `.len()`. Prefer `get_slices()` for new code.
**Why:** XanClic fixed a silent over-read/over-write in `Bytes::read`/`Bytes::write` because they ignored `count`; roypat made `get_slices()` panic when an impl violates its contract because "we almost had a CVE because of that once."
**How to spot:** New `Bytes`/`GuestMemory` impl that doesn't loop until `total == count`; `get_slice(addr, n).unwrap()` followed by `slice[..n]` without checking the returned length; assumption that `region.len() >= addr + count`.
**Examples:** [vm-memory@1d3c09b (Bytes: Fix read()/write())](https://github.com/rust-vmm/vm-memory/commit/1d3c09b554bcb233800d7eb30586e3396ef57ba8), [vm-memory@7c28b6c (get_slices panic on contract violation)](https://github.com/rust-vmm/vm-memory/commit/7c28b6cd9f8ba15d45653eaf87c665de52b763d2), [vm-memory#349](https://github.com/rust-vmm/vm-memory/pull/349#discussion_r2388829012).

### R10. Don't trust `AsRawFd`/`RawFd` — take an owned/borrowed FD type or mark the API `unsafe` — Memory safety / unsafe code
**Severity:** blocker
**Rule:** A `RawFd` (or even `T: AsRawFd`) is not enough to safely `mmap`/`read`/`write`: the implementor of `AsRawFd` could return an invalid or aliased FD. Either take `OwnedFd`/`BorrowedFd`/`&File` (the new Rust "I/O safety" types), or declare the entry-point `unsafe fn` with a `# Safety` clause about FD validity and lifetime.
**Why:** roypat and andreeaflorescu reached this conclusion in #321; older APIs like `read_volatile_as_raw_fd` had to either be marked `unsafe` or migrated to typed FDs.
**How to spot:** Public API that takes `RawFd`, `i32` file descriptor, or `T: AsRawFd` without being `unsafe fn`; `libc::mmap`/`pread`/etc. fed by an externally-provided integer FD.
**Examples:** [vm-memory#321](https://github.com/rust-vmm/vm-memory/pull/321#discussion_r2176893926), [vm-memory#321](https://github.com/rust-vmm/vm-memory/pull/321#discussion_r2176975685).

### R11. `mmap`/`MAP_FIXED`/`munmap`/`dealloc` constructors must be `unsafe` with documented lifetime contracts — Memory safety / unsafe code
**Severity:** blocker
**Rule:** Any constructor that takes a raw `addr: *mut u8` and calls `mmap(..., MAP_FIXED, ...)`, or that wraps an externally-owned mapping (`build_raw`, `from_raw_pointer`, `MmapRegion::build_raw`), must be `unsafe fn` and document that the caller owns the mapping for the region's lifetime and that no aliasing mapping exists. `Drop` calling `munmap` is sound only if construction enforced uniqueness.
**Why:** sboeuf, bonzini and others worked through this for `MmapRegionRaw`/`MmapRegion::build_raw`; the contract for atomic remapping at a fixed address can only be expressed via an `unsafe` constructor.
**How to spot:** `MAP_FIXED`/`MAP_FIXED_NOREPLACE` calls in non-`unsafe` functions; `from_raw_pointer(addr, len)` on `MmapRegion`/`VolatileSlice` that is `pub fn` not `pub unsafe fn`; missing safety contract on a constructor that consumes a pointer the caller obtained elsewhere.
**Examples:** [vm-memory#1](https://github.com/rust-vmm/vm-memory/pull/1#discussion_r266196416), [vm-memory#109](https://github.com/rust-vmm/vm-memory/pull/109#discussion_r477098540), [vm-memory#264](https://github.com/rust-vmm/vm-memory/pull/264#discussion_r1399442181).

### R12. Don't introduce silent panics in library code — return `Result` or document the precondition that prevents the panic — Error handling
**Severity:** blocker
**Rule:** `unwrap`/`expect`/`unreachable!`/array indexing/`x / 0`/arithmetic overflow on user-derived inputs in library code is forbidden unless paired with a `// SAFETY:`/`// PRECONDITION:` comment explaining why it cannot fail. Replace with `?`, `ok_or(Error::…)`, `checked_*`, `try_into`. Tests and benches are exempted (panic on bad usage is desirable there).
**Why:** roypat, Ablu, andreeaflorescu have pushed back on panics-in-library-code throughout `bitmap`, `guest_memory.rs`, `address.rs`. Even page-size-of-zero division was elevated to a type-state design.
**How to spot:** `.unwrap()`/`.expect()` in `src/**/*.rs` (not tests/benches), bare `/`/`%` on user input, `arr[i]` where `i` is not bounded by a prior check, `panic!("…")`.
**Examples:** [vm-memory#258](https://github.com/rust-vmm/vm-memory/pull/258#discussion_r1380043732), [vm-memory#258](https://github.com/rust-vmm/vm-memory/pull/258#discussion_r1383293792), [vm-memory#150](https://github.com/rust-vmm/vm-memory/pull/150#discussion_r648041227).

### R13. Don't widen a non-`unsafe` trait's contract such that implementing it can cause UB — Memory safety / unsafe code
**Severity:** blocker
**Rule:** `GuestMemory`, `GuestMemoryRegion`, `Bitmap`, `Iommu` are safe traits — anyone can implement them. Therefore `vm-memory` internal code must defensively re-check any invariant they rely on (returned slice lengths, region overlap, alignment) before doing anything `unsafe`. Alternatively, mark the trait or the specific method `unsafe` if you genuinely require the invariant.
**Why:** roypat's `get_slices` panic, the `read_volatile`/`write_volatile` assertion removal, and the IOMMU bitmap design all hinge on this principle: "if we have to guard against people implementing trait methods in a non-conforming way, where is the line? The hard line is whenever `unsafe` is involved."
**How to spot:** `unsafe { ... }` block whose soundness depends on a trait-method return value (length, alignment, region bounds) with no defensive `assert!`/`debug_assert!`/`if`-check beforehand.
**Examples:** [vm-memory#307](https://github.com/rust-vmm/vm-memory/pull/307#discussion_r1839833801), [vm-memory#349](https://github.com/rust-vmm/vm-memory/pull/349#discussion_r2391552499), [vm-memory@7c28b6c](https://github.com/rust-vmm/vm-memory/commit/7c28b6cd9f8ba15d45653eaf87c665de52b763d2).

## Major

### R14. Public API changes need a `CHANGELOG.md` entry and a semver bump plan — Cargo / dependency hygiene
**Severity:** major
**Rule:** vm-memory is consumed by firecracker, cloud-hypervisor, vhost, virtiofsd, vm-virtio, qemu-rs, etc. Every change to a `pub` item — added, removed, renamed, signature changed, trait bound widened — must come with a `CHANGELOG.md` entry under `[Unreleased]` describing the breaking-vs-additive nature, and (for breaking) a discussion of whether to bundle with the next release. Deprecation via `#[deprecated(since = "x.y.z", note = "…")]` should precede removal.
**Why:** Recurring (andreeaflorescu, jiangliu, lauralt). The crate has had multiple painful API cleanups (`AsSlice` removal, `Read/WriteVolatile`, deprecated `as_ptr`) and downstream stalls because changes weren't paced and announced.
**How to spot:** Diff touches `pub fn`/`pub trait`/`pub struct` signatures or exports without modifying `CHANGELOG.md`; new `#[deprecated]` without a `note` pointing at the replacement; removal of an item that was never marked `#[deprecated]`.
**Examples:** [vm-memory#125](https://github.com/rust-vmm/vm-memory/pull/125#discussion_r626471857), [vm-memory#144](https://github.com/rust-vmm/vm-memory/pull/144#discussion_r589254011), [vm-memory#115](https://github.com/rust-vmm/vm-memory/pull/115#discussion_r494791464).

### R15. Run tests under Miri for any change to `unsafe`/volatile/atomic/pointer code — Testing & coverage
**Severity:** major
**Rule:** New `unsafe`, pointer arithmetic, `VolatileSlice`/`VolatileRef`/`AtomicInteger`/`Bytes` code must be exercised by `cargo miri test --features backend-mmap` (or the feature relevant to the change). When Miri does not support a syscall (mmap, mremap, real FDs), gate the test with `#[cfg(not(miri))]` and provide an `alloc_zeroed`-based mock for the path under Miri.
**Why:** roypat invested heavily in making the suite Miri-clean (commit 6e0d46f); follow-up commits (146a8ea, 56309752) caught real UB (alignment, retag) that production builds didn't surface.
**How to spot:** New `unsafe` block / `ptr::*` arithmetic / `Volatile*` API with no test path that touches it, or tests that are unconditionally `#[cfg(not(miri))]` without justification, or `Vec<u8>`-backed tests that implicitly rely on the system allocator's alignment.
**Examples:** [vm-memory@6e0d46f (miri ready)](https://github.com/rust-vmm/vm-memory/commit/6e0d46f3800d6f99af6fa4d885af01ff63b5ddc8), [vm-memory@146a8ea](https://github.com/rust-vmm/vm-memory/commit/146a8ea50453f4f208c47690ce9341811e67ac8d), [vm-memory@56309752 (Fix UB in MockBytesContainer)](https://github.com/rust-vmm/vm-memory/commit/56309752d7a91b52df4c9d1fdc323f31cbd44dd2).

### R16. Use interior-mutability traits (`&self`, not `&mut self`) for backend hooks — API design
**Severity:** major
**Rule:** `Bitmap`, `GuestMemoryRegion`, `Iommu`, and similar backend traits take `&self`. Mutation must go through `AtomicU64`/`Atomic*`/`Mutex`/`RwLock`/`RefCell` (test-only). Don't add a `&mut self` method to one of these traits — it forces every container to wrap in `Mutex` and breaks `Sync` for downstream.
**Why:** jiangliu, alxiord: "`Bitmap` is designed with interior mutability. So we could remove `bitmap_mut()`."
**How to spot:** New `fn foo(&mut self)` on a `Bitmap`/`GuestMemory`/`GuestMemoryRegion`/`Iommu` trait; `&mut` borrow taken at a layer that the rest of the trait uses by `&self`.
**Examples:** [vm-memory#125](https://github.com/rust-vmm/vm-memory/pull/125#discussion_r551438989), [vm-memory#125](https://github.com/rust-vmm/vm-memory/pull/125#discussion_r562529192).

### R17. Errors must be richly typed; don't `PartialEq` an `io::Error` or collapse syscall errors — Error handling
**Severity:** major
**Rule:** Library errors should preserve syscall context (`std::io::Error`, errno) and be exposed as a `thiserror`-style enum. Don't `derive(PartialEq)` on errors that wrap `io::Error` — it's not implementable truthfully and comparing two `NotFound`s from different files is wrong. Custom variants must enumerate the cause; "`Unknown` + string" is not enough.
**Why:** andreeaflorescu repeatedly pushed back on `PartialEq` for `io::Error`-wrapping errors. "It cannot be implemented truthfully."
**How to spot:** `#[derive(PartialEq, Eq)]` on an error enum that has an `Io(io::Error)` variant; new error variants with no fields when context exists; `unwrap_or_else` that throws away the underlying `io::Error`.
**Examples:** [vm-memory#206](https://github.com/rust-vmm/vm-memory/pull/206#discussion_r995763706).

### R18. Don't add a public method that returns a long-lived reference/pointer into guest memory without a lifetime guard — API design
**Severity:** major
**Rule:** Returning `*mut u8`/`*const u8`/`&VolatileSlice` from an API that maps memory on-demand (Xen grant, IOMMU, lazy mapping) is unsound without a guard type that owns the mapping for its lifetime. Use `ptr_guard()`/`ptr_guard_mut()` returning an RAII guard, or a `FnOnce(&VolatileSlice) -> R` closure-based API. Plain `as_ptr()`-style methods are deprecated.
**Why:** vireshk, Ablu, roypat extensively discussed this in #231/#235/#241 for Xen on-demand mapping; the same pattern is now needed for protected-KVM and IOMMU. The deprecated `as_ptr` family was removed in commit 51245be.
**How to spot:** New `pub fn as_ptr(&self) -> *mut u8` style API on a `VolatileSlice`/region wrapper; raw-pointer return whose lifetime is not tied to a guard or an `&self` borrow that holds the mapping; new `unsafe` API for zero-copy without a guard scaffolding.
**Examples:** [vm-memory#231](https://github.com/rust-vmm/vm-memory/pull/231#discussion_r1235087108), [vm-memory#241](https://github.com/rust-vmm/vm-memory/pull/241#discussion_r1243532757), [vm-memory@51245be (chore: remove deprecated methods)](https://github.com/rust-vmm/vm-memory/commit/51245beedec0ed1901096d81ac1f6fdca2cb3358).

### R19. Atomic operations across page/region boundaries are not atomic — guard with the alignment + region invariant — Memory safety / unsafe code
**Severity:** major
**Rule:** `AtomicU64::load`/`store`/CAS only behaves atomically when the value is naturally aligned AND fits inside a single page. Atomic accessors on `VolatileSlice` must reject cross-region/cross-page access. With virtual memory / IOMMU, prefer `get_slices()` and verify the requested object fits in a single returned slice.
**Why:** XanClic and bonzini in #339: "for atomic accesses, the reason why they shouldn't go across boundaries is that they should be naturally aligned, which automatically prevents them from crossing page boundaries."
**How to spot:** `get_atomic_ref::<T>(addr)`-style API without a `Result`/bounds check; atomic op in a `try_access` closure that doesn't assert single-slice coverage; new `Bytes`-level atomic op (`read_obj_atomic`-ish) that calls multi-region `try_access` underneath.
**Examples:** [vm-memory#339](https://github.com/rust-vmm/vm-memory/pull/339#discussion_r2315828501), [vm-memory@64bcad5 (Bytes: Do not use to_region_addr)](https://github.com/rust-vmm/vm-memory/commit/64bcad5981a16b7e3f7145c852fb945524a60b50).

### R20. Handle `ErrorKind::Interrupted` (EINTR) on every `Read`/`Write`/syscall loop — Error handling
**Severity:** major
**Rule:** Per `std::io::Read::read`, an `ErrorKind::Interrupted` error guarantees zero bytes were transferred and the operation must be retried. vm-memory's I/O wrappers (`read_from`/`write_to`/`ReadVolatile`/`WriteVolatile` impls) must loop on EINTR rather than propagate it.
**Why:** jiangliu's commit 257d7c7 added this; the bug was silently failing live-migration transfers under signal pressure.
**How to spot:** `let n = reader.read(buf)?;` (no retry on `Interrupted`); `libc::read`/`write`/`pread`/`pwrite` wrapped without an `EINTR` retry; new `impl ReadVolatile/WriteVolatile` that hands EINTR straight back to the caller.
**Examples:** [vm-memory@257d7c7 (handle ErrorKind::Interrupted)](https://github.com/rust-vmm/vm-memory/commit/257d7c76ec4072e7cc6d73fce2c4ef38b8975bf3).

### R21. CI gate: `cargo clippy --all -- -D warnings`, `cargo fmt --check`, and `--all-features` build must stay green — CI / build
**Severity:** major
**Rule:** Treat clippy warnings as errors. Don't merge code that requires a new `#[allow(...)]` without a justification comment and a matching CHANGELOG entry. Don't merge code that breaks `cargo build --no-default-features` or `cargo check --all-features`. `cargo fmt` is mandatory.
**Why:** andreeaflorescu, jiangliu, lauralt repeatedly. Many merged commits exist purely to satisfy new clippy lints (long-literal separators, hidden lifetimes, `map_err(|e| Variant(e))` -> `map_err(Variant)`, `redundant_closure`). Several CHANGELOGs reference "fix CI" PRs.
**How to spot:** Diff adds an `#[allow(clippy::…)]` with no comment; clippy/CI logs in the PR show warnings that the diff doesn't address; new optional dep without exercising `--no-default-features`.
**Examples:** [vm-memory#25](https://github.com/rust-vmm/vm-memory/pull/25#discussion_r290303438), [vm-memory#37](https://github.com/rust-vmm/vm-memory/pull/37#discussion_r302842969), [vm-memory@276c395 (libc dep with backend-bitmap)](https://github.com/rust-vmm/vm-memory/commit/276c3958dd6ce5ad5ab80f2880d796c225c9c138), [vm-memory@4757a4a (don't backdoor-enable in tests)](https://github.com/rust-vmm/vm-memory/commit/4757a4aafbed0e7c6ab4ea5c1fc7e7ec6df9376d).

### R22. Conditional compilation must produce code that compiles AND is testable on each platform — CI / build
**Severity:** major
**Rule:** `#[cfg(unix)]`/`#[cfg(windows)]`/`#[cfg(feature = "xen")]` blocks need parallel implementations, not silent absence. Doc examples gated on a feature must use the `# #[cfg(feature = "…")]\n# {` pattern so they compile in `cargo test --doc`. Don't mix mutually-exclusive cfgs in a single function body — split into two `fn`s gated by `cfg`.
**Why:** XanClic, andreeaflorescu, lauralt; vireshk added explicit `*-no-xen` CI lanes.
**How to spot:** A single function body with branching `#[cfg]` that pretends to be one function but does two unrelated things (e.g. Miri vs. real mmap); doc example with bare `let mem = GuestMemoryMmap::…` and no feature gate; missing `#[cfg]` on a unit test that uses a feature-gated symbol.
**Examples:** [vm-memory#264](https://github.com/rust-vmm/vm-memory/pull/264#discussion_r1399442181), [vm-memory#120](https://github.com/rust-vmm/vm-memory/pull/120#discussion_r561843016), [vm-memory@01063cf (Xen CI)](https://github.com/rust-vmm/vm-memory/commit/01063cff1d4d907ab63d718716f290a9a56f6b42).

### R23. Public types/methods/macros need rustdoc; `# Safety`/`# Errors`/`# Examples`/`# Panics` sections where applicable — Documentation
**Severity:** major
**Rule:** `#![deny(missing_docs)]` is intentional. Every `pub` item needs a doc comment. `unsafe fn` requires a `# Safety` section enumerating preconditions; functions returning `Result` should document the conditions for each error; functions that may panic need `# Panics`. Doc examples are preferred over plain comments because they are tested by `cargo test --doc`.
**Why:** andreeaflorescu: "I am for `deny(missing_docs)`. Warnings are too easy to ignore"; followed up across many PRs for `# Safety` sections, examples, and clarity.
**How to spot:** `pub fn`/`pub struct`/`pub trait` with no `///`; `unsafe fn` without `# Safety`; `Result<_, Error>` return type without explanation of when each variant occurs; macros without doc.
**Examples:** [vm-memory#1](https://github.com/rust-vmm/vm-memory/pull/1#discussion_r261656184), [vm-memory#1](https://github.com/rust-vmm/vm-memory/pull/1#discussion_r266712153), [vm-memory#69](https://github.com/rust-vmm/vm-memory/pull/69#discussion_r373015827).

### R24. Don't widen trait bounds (`Copy`, `Default`, `Sized`) without justification; lean toward `Clone` and zeroed-init — API design
**Severity:** major
**Rule:** Trait bounds in public traits leak. `BitmapSlice: Copy` was relaxed to `Clone` to accomodate ref-counted bitmap impls. `ByteValued: Default` was dropped in favor of `ByteValued::zeroed()` because not all arrays implement `Default`. Adding a `Copy`/`Default`/`'static` bound to a public trait is breaking.
**Why:** Erik Schilling (commit 447d945), alexandruag (commit 1d15af0). Existing downstream impls break when bounds widen.
**How to spot:** New `T: Copy` / `T: Default` / `T: 'static` bound on a public trait or function; new `where T: Send + Sync + 'static` on something that used to be just `Send + Sync`.
**Examples:** [vm-memory@1d15af0](https://github.com/rust-vmm/vm-memory/commit/1d15af0b1ba17407874b9196959fcf70a4a60b14), [vm-memory@447d945](https://github.com/rust-vmm/vm-memory/commit/447d9453b5df5e1fb68fd27344ee85a5e8b41c2b).

### R25. Don't `cfg`-fork tests with mocks unless the test cannot run otherwise — Testing & coverage
**Severity:** major
**Rule:** Tests should ideally run unchanged under Miri and on Linux/macOS/Windows. Use `TempFile` rather than `/dev/null` if cross-platform; gate with `#[cfg(not(miri))]` only when the test really requires `mmap`/`pread`/etc. When mocking syscalls (e.g. `MAP_ANONYMOUS` -> `alloc_zeroed`), keep the mock in a dedicated `#[cfg(miri)] mod` rather than interleaved with prod code.
**Why:** roypat, XanClic, Daniel-Aaron-Bloom, lauralt: long thread in #134/#264/PRs around Miri.
**How to spot:** A test using a raw `/dev/null` or `/tmp/...` path that won't work cross-platform; a single function that mixes `#[cfg(miri)]` and prod logic; new test under `#[cfg(not(miri))]` whose Miri coverage is now zero.
**Examples:** [vm-memory#264](https://github.com/rust-vmm/vm-memory/pull/264#discussion_r1399442181), [vm-memory#134](https://github.com/rust-vmm/vm-memory/pull/134#discussion_r558163507).

### R26. Don't include `Cargo.lock` for library crates; vendor dev-dependencies minimally — Cargo / dependency hygiene
**Severity:** major
**Rule:** `vm-memory` is a library; `Cargo.lock` is in `.gitignore`. New runtime dependencies require a license/audit discussion and ideally a feature flag. Dev-deps that pull a long transient tree (e.g. `tempfile`) should be kept lean.
**Why:** bonzini and andreeaflorescu set this policy in PR #1; jiangliu's `dbs-arc-swap` etc. were carefully discussed.
**How to spot:** Diff adds `Cargo.lock`; adds a new entry under `[dependencies]` without a feature gate or CHANGELOG mention; pulls in a transitively-heavy crate.
**Examples:** [vm-memory#1](https://github.com/rust-vmm/vm-memory/pull/1#discussion_r261430635), [vm-memory#1](https://github.com/rust-vmm/vm-memory/pull/1#discussion_r261596576).

### R27. Page-size / hugetlbfs / region-flag info must use `Option<bool>` (or equivalent) for "unknown" — API design
**Severity:** major
**Rule:** When a region's property isn't always determinable (e.g. `is_hugetlbfs` on Windows, file-backed metadata not yet set), the getter returns `Option<bool>` (or `Option<usize>`) with `None == "no information available."` Don't default to `false` and silently lie.
**Why:** alexandruag explicitly designed `is_hugetlbfs` as `Option<bool>` for this reason; the same pattern is now expected for other region properties.
**How to spot:** New `fn is_xxx(&self) -> bool` on `GuestMemoryRegion`/`MmapRegion` for a property that isn't universally observable; defaulted-`false` initialization with no setter.
**Examples:** [vm-memory#120](https://github.com/rust-vmm/vm-memory/pull/120#discussion_r552112384), [vm-memory#120](https://github.com/rust-vmm/vm-memory/pull/120#discussion_r561706396).

### R28. Use `From::from` over `Into::into`; prefer `map_err(Variant)` over `map_err(|e| Variant(e))`; prefer named conversions over `as` — Style / clippy
**Severity:** major
**Rule:** Standard idioms: implement `From`, not `Into`. Pass error-variant constructors directly to `map_err`/`ok_or_else`. Use `TryFrom`/`try_into` instead of lossy `as` casts. Use `u64::from(x)` for widening, `usize::try_from(x)?` for narrowing.
**Why:** bonzini, andreeaflorescu in PR#1 and later. Clippy enforces several of these.
**How to spot:** `impl Into<X> for Y` rather than `impl From<Y> for X`; `.map_err(|e| Foo::Bar(e))`; `x as u32`/`x as usize` where the source type can grow.
**Examples:** [vm-memory#1](https://github.com/rust-vmm/vm-memory/pull/1#discussion_r261753927), [vm-memory#104](https://github.com/rust-vmm/vm-memory/pull/104#discussion_r460886614).

### R29. Test boundary, zero-length, end-of-region, and overflow cases — Testing & coverage
**Severity:** major
**Rule:** Anything that splits, copies, or iterates over a range needs tests for `mid = 0`, `mid = len`, `mid = len + 1`, `mid = len - 1`, empty input, and last-byte-of-`u64`-address. `try_access`/`read_volatile_from`/etc. need tests where `count == 0`, `count` exceeds region, and `count` straddles regions.
**Why:** jiangliu, lauralt repeatedly asked for these in #125/#126/#260.
**How to spot:** New `try_access`/`split_at`/`subslice`/`copy_*` API with tests only on the happy path.
**Examples:** [vm-memory#126](https://github.com/rust-vmm/vm-memory/pull/126#discussion_r540957500), [vm-memory#125](https://github.com/rust-vmm/vm-memory/pull/125#discussion_r626396079), [vm-memory#125](https://github.com/rust-vmm/vm-memory/pull/125#discussion_r626287523).

### R30. Commit messages must explain the *why*, be Signed-off-by, and stay below 72 columns in the body — Commit & PR hygiene
**Severity:** major
**Rule:** Follow the kernel-style format: imperative first line < 72 chars, blank line, wrapped body explaining motivation/correctness reasoning, blank line, `Signed-off-by: Name <email>`. Reference Miri/CVE/CHANGELOG when relevant. The CI runs a commit-message test.
**Why:** Observed across nearly every commit; bonzini, jiangliu, roypat, XanClic, alexandruag all write expansive commit-body explanations (see e.g. commits 7b16aeb, 5b6bf8d, 64bcad5, 8aaddc2). The repo has an explicit commit-message CI test (commit 47663db).
**How to spot:** A merge commit / squashed commit with no body, or a body that just restates the subject; missing `Signed-off-by`.
**Examples:** [vm-memory@7b16aeb](https://github.com/rust-vmm/vm-memory/commit/7b16aeb121e50f055aece4061c71cc79133e158a), [vm-memory@47663db (commit-message CI)](https://github.com/rust-vmm/vm-memory/commit/47663dbfe58a0208b9a6c75a0761b2950aa0ddbb).

### R31. Don't `derive(Send)`/`derive(Sync)` or hand-implement them on a type containing `*mut`/`*const` without justification — Concurrency
**Severity:** major
**Rule:** `MmapRegion`, `VolatileSlice`, `MmapXen`, etc. store raw pointers; their `Send`/`Sync` implementations are manual `unsafe impl`s with a SAFETY comment. New raw-pointer-holding types need the same treatment, and should default to NOT being `Send`/`Sync` unless the access pattern is genuinely thread-safe (atomic + bounds).
**Why:** Recurring soundness review topic; e.g. `RawFd` not being `Send` while `File` is, drove API choices in #20.
**How to spot:** `unsafe impl Send/Sync for Foo` without a SAFETY comment; new struct containing `*mut T`/`*const T`/`NonNull<T>` that auto-implements neither and is then forced into a `Send`+`Sync` bound elsewhere.
**Examples:** [vm-memory#20](https://github.com/rust-vmm/vm-memory/pull/20#discussion_r288424568).

## Minor

### R32. Prefer `slice.is_empty()` over `slice.len() == 0`; `Option::map_or`/`map_or_else` over `.map().unwrap_or()` — Style / clippy
**Severity:** minor
**Rule:** Use idiomatic, clippy-clean forms: `if slice.is_empty()`, `opt.map_or(default, f)`, `if let Some(x) = opt`, `iter.cloned()` over `iter.map(Clone::clone)`.
**Why:** alexandruag and roypat in many PRs.
**How to spot:** `x.len() == 0`/`x.len() > 0`; `opt.map(|x| f(x)).unwrap_or(d)`; `vec.iter().map(|x| x.clone())`.
**Examples:** [vm-memory#1](https://github.com/rust-vmm/vm-memory/pull/1#discussion_r266247453), [vm-memory#349](https://github.com/rust-vmm/vm-memory/pull/349#discussion_r2391552499).

### R33. Use `io::Result`/`io::Error` (via `use std::io;`) rather than aliasing as `IoResult`/`IoError` — Style / clippy
**Severity:** minor
**Rule:** Prefer `use std::io;` then `io::Result<T>`, `io::Error`. Don't introduce per-module type aliases for the standard library.
**Why:** alexandruag in PR#1.
**How to spot:** `type IoResult<T> = std::io::Result<T>;`, `use std::io::Result as IoResult;`.
**Examples:** [vm-memory#1](https://github.com/rust-vmm/vm-memory/pull/1#discussion_r266239240).

### R34. Use long-literal separators (`0x0123_4567_89AB_CDEF`, `1_024`) — Style / clippy
**Severity:** minor
**Rule:** Clippy's `unreadable_literal` lint is on; group hex by 4, decimal by 3.
**Why:** jiangliu cleaned this up in commit 57b2943.
**How to spot:** `0x0123456789ABCDEF`, `4096000000`.
**Examples:** [vm-memory@57b2943](https://github.com/rust-vmm/vm-memory/commit/57b2943c6639900a0911264633b29518907191a8).

### R35. Document `unwrap()` in tests/internals with a short comment — Style / clippy
**Severity:** minor
**Rule:** Even when an `unwrap()` is in a `#[cfg(test)]` block or a path where panic is acceptable, add a brief comment ("safe: we just inserted") so the reviewer doesn't have to re-derive the invariant.
**Why:** lauralt, alexandruag.
**How to spot:** Bare `.unwrap()` after a fresh `Mutex::lock()`, `Vec::first()`, etc., with no `// ok: …` comment.
**Examples:** [vm-memory#150](https://github.com/rust-vmm/vm-memory/pull/150#discussion_r648041227), [vm-memory#1](https://github.com/rust-vmm/vm-memory/pull/1#discussion_r266240008).

### R36. Use elided lifetimes consistently — don't hide one lifetime while spelling another — Style / clippy
**Severity:** minor
**Rule:** Recent clippy (`mismatching_type_param_order`/`elided_lifetimes_in_paths`) flags signatures like `fn as_bytes(&mut self) -> VolatileSlice` when `VolatileSlice<'_>` carries an elided lifetime; spell it consistently with the input.
**Why:** phi-nguyendp's commit 5c70bbd.
**How to spot:** New clippy `hiding a lifetime that's elided elsewhere` warning.
**Examples:** [vm-memory@5c70bbd](https://github.com/rust-vmm/vm-memory/commit/5c70bbd199c043c0f78dff618c98173d2ae28c51).

### R37. Each new file needs the SPDX/license/copyright header — Style / clippy
**Severity:** minor
**Rule:** New `.rs` files start with the `// Copyright … Apache-2.0/BSD-3-Clause` header used by the rest of the crate.
**Why:** jiangliu in #115 and #160.
**How to spot:** New file without license header.
**Examples:** [vm-memory#115](https://github.com/rust-vmm/vm-memory/pull/115#discussion_r494791706), [vm-memory#160](https://github.com/rust-vmm/vm-memory/pull/160#discussion_r677410471).

### R38. Doc examples should not wrap in helper functions that hide the error path — Documentation
**Severity:** minor
**Rule:** Inline doc examples should `let mem = …?;` so failure shows up in `cargo test --doc`. Avoid `fn main() -> Result<…>` wrappers that silently discard errors.
**Why:** andreeaflorescu in #52: "if you just return an Error … failures go unnoticed."
**How to spot:** Doc example with `fn helper() -> Result<…> { … Ok(()) }` and no assertion; doc example that ignores the `Result` of `from_ranges`.
**Examples:** [vm-memory#52](https://github.com/rust-vmm/vm-memory/pull/52#discussion_r360360169).

### R39. Avoid coverage-driven tests that don't actually exercise behavior — Testing & coverage
**Severity:** minor
**Rule:** Don't add a test purely to lift a coverage number; prefer to delete the dead variant or write a behavioral test. Coverage is a hint, not a goal.
**Why:** andreeaflorescu in #109: "I would rather decrease the coverage than duplicate the code in the test."
**How to spot:** Test named `test_xxx_coverage` / a test that constructs a value just to drop it; tests for `Debug`/`Display` impls that don't verify the formatted string.
**Examples:** [vm-memory#109](https://github.com/rust-vmm/vm-memory/pull/109#discussion_r475442841).

### R40. Use `///` doc comments, not `// ` comments, on public items — Documentation
**Severity:** minor
**Rule:** Public items use `///` so the text reaches rustdoc. Internal commentary is `//`. Rephrase comment-style notes that read like public API documentation into `///` form, and vice versa.
**Why:** andreeaflorescu in #120.
**How to spot:** `// This method returns…` above a `pub fn`.
**Examples:** [vm-memory#120](https://github.com/rust-vmm/vm-memory/pull/120#discussion_r561846362).

## Non-actionable (excluded)

Approximately 1100+ entries — including most of the 746 `conversation`, the 215 `description` bodies, the 159 `summary` (LGTM/Approved) reviews, the 221 `issue_comment` entries, and ~30% of `inline` comments — are repo-specific design debates (e.g. should `GuestMemoryMmap` be `Arc`-wrapped, how `try_access` should be defined, virtio-fs DAX semantics, Xen grant-mapping APIs, the long-running `IoMemory`/IOMMU/`vhost-user` redesign in PRs #307/#327/#339/#349), historical CI/buildkite plumbing, dependency-bot updates, "done"/"thanks"/"fixed" acknowledgments, typo nits in DESIGN.md, and ecosystem-coordination messages between vm-memory and downstream crates (firecracker, cloud-hypervisor, vhost, virtiofsd). These are valuable as context but do not yield reviewer-applicable rules for new code. Discussions about future zerocopy migration (#246/#307) and the IOMMU/IoMemory model are noted but excluded as rules until the APIs stabilize.

Caveats: the data spans 2019–2026 and includes very early architectural debates that have since been resolved (Cargo.lock, address-space layering, Drop semantics for `MmapRegion`). Where a thread reached a conclusion, the resulting rule above reflects current practice; where the debate is ongoing (e.g. IoMemory's `get_slices()` vs. `try_access()`, deprecation pace of `Bytes` non-volatile methods), no rule is asserted.
