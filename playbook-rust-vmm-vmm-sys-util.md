# rust-vmm/vmm-sys-util Reviewer Playbook

_Generated from 1,758 entries (865 inline / 305 conversation / 60 summary / 137 description / 232 commit / 63 issue_body / 96 issue_comment / 0 discussion_body / 0 discussion_comment) by ~30 distinct contributors (top: andreeaflorescu, stefano-garzarella, roypat, liujing2, jiangliu, alxiord, lauralt, uran0sH, serban300). Last updated: 2026-07-09._

## How to use this playbook

vmm-sys-util is a Linux/Unix syscall, ioctl, eventfd, signal, fd-handling, and FAM-struct toolkit consumed by every other rust-vmm crate (and Firecracker / Cloud Hypervisor / vhost-device / kvm-ioctls). Because it sits at the bottom of the stack, **soundness of `unsafe` is the dominant review concern** — a bug here corrupts callers. Walk every rule against the diff. Cite the rule number (e.g. R7) and link an example from this repo when flagging an issue.

Two reviewer instincts that recur across this dataset:

- Maintainers (especially roypat, stefano-garzarella, andreeaflorescu, jiangliu) consistently push back on `unsafe` blocks whose safety comment only restates the invariant ("fd is valid") without saying *why* it holds, on functions that take `RawFd`/`AsRawFd` without being `unsafe`, and on any code path where a fd or allocation can leak on the error path.
- Anything that changes a public surface (signature, visibility, `unsafe`-ness, returned error type) is treated as a breaking change: it needs a CHANGELOG entry under `Unreleased` and a minor-version bump (or a major bump if `unsafe` is added/removed).

---

## Blocker

### R1. Every `unsafe` block needs a SAFETY comment that explains *why* the invariants hold, not just *that* they hold — Memory safety / unsafe code
**Severity:** blocker
**Rule:** Each `unsafe { ... }` block and each `unsafe fn` must carry a `// SAFETY:` comment that names the preconditions and explains the local reason each one is satisfied at this call site. Copy-pasting "Safe because we check the fd is valid" across files is rejected.
**Why:** Reviewers (roypat in particular) repeatedly demand the "why". Generic comments like "the kernel gave us an fd that we own" or "the file descriptor is guaranteed to be valid by the AsRawFd trait contract" are flagged as wrong or load-bearing-false (`AsRawFd` is a safe trait and cannot be trusted). A safety comment should describe only the immediate conditions whose truth on entering the block makes it safe.
**How to spot:** `unsafe { ... }` with no preceding `// SAFETY:`, or a SAFETY comment that is identical across multiple unrelated sites, or one that re-states the invariant ("c_tempname is a null-terminated string") instead of justifying it ("…because we constructed it from `CString::new(...)`"). Also: nonsensical safety comments referring to variables that don't exist in the block.
**Examples:** [rust-vmm/vmm-sys-util#3 (r323609345)](https://github.com/rust-vmm/vmm-sys-util/pull/3#discussion_r323609345), [#32 (r315702931)](https://github.com/rust-vmm/vmm-sys-util/pull/32#discussion_r315702931), [#208 (r1383280539)](https://github.com/rust-vmm/vmm-sys-util/pull/208#discussion_r1383280539), [#208 (r1384571231)](https://github.com/rust-vmm/vmm-sys-util/pull/208#discussion_r1384571231), [#242 (r2174435515)](https://github.com/rust-vmm/vmm-sys-util/pull/242#discussion_r2174435515), [#244 (r2230636234)](https://github.com/rust-vmm/vmm-sys-util/pull/244#discussion_r2230636234), [#244 (r2230723684)](https://github.com/rust-vmm/vmm-sys-util/pull/244#discussion_r2230723684).

### R2. Any function that accepts a `RawFd` (or trusts an `AsRawFd` impl) and then dereferences/syscalls on it must be `unsafe fn`, with a `# Safety` section — Memory safety / unsafe code
**Severity:** blocker
**Rule:** If validity of an integer-typed file descriptor is required for soundness, the function takes ownership of that obligation: declare it `unsafe fn`, document the invariant in a `# Safety` rustdoc section, and have the caller justify the fd in its own SAFETY comment. Prefer accepting `&File`, `BorrowedFd`, or `impl AsFd` instead — these carry the invariant in the type system and let the function stay safe.
**Why:** `AsRawFd` is a safe trait, so `fd.as_raw_fd()` is a value chosen by arbitrary user code. `AsFd`/`BorrowedFd` instead carries the validity invariant. Several PRs (#242, #244) refactor `unsafe fn fcntl_setfl(fd: RawFd, ...)` to `fn fcntl_setfl(fd: &impl AsRawFd, ...)` (or pass `&File` references) specifically to drop the `unsafe`.
**How to spot:** Function signature takes `RawFd`/`i32` as a fd, body uses `libc::*(fd, ...)`, and the function is not `unsafe`. Or: function is `unsafe fn` but lacks a `/// # Safety` rustdoc section. Or: `from_raw_fd(some_safe_call().as_raw_fd())` — relying on a safe trait impl to ferry validity.
**Examples:** [#4 (r299254378)](https://github.com/rust-vmm/vmm-sys-util/pull/4#discussion_r299254378), [#244 (r2230547209)](https://github.com/rust-vmm/vmm-sys-util/pull/244#discussion_r2230547209), [#244 (r2230547569)](https://github.com/rust-vmm/vmm-sys-util/pull/244#discussion_r2230547569), [#244 (r2242368161)](https://github.com/rust-vmm/vmm-sys-util/pull/244#discussion_r2242368161), [#244 (r2243171974)](https://github.com/rust-vmm/vmm-sys-util/pull/244#discussion_r2243171974); commit `refactor: Avoid passing RawFds, and thus some unsafe`.

### R3. Maintain the 1:1 fd ↔ owning-handle invariant; never construct two owning `File`/`EventFd`/`OwnedFd` from one fd — Memory safety / fd ownership
**Severity:** blocker
**Rule:** A given OS-level fd must have exactly one owning Rust handle. Use `try_clone()` (which `dup()`s) or transfer ownership via `into_raw_fd()` + `from_raw_fd()`, never `as_raw_fd()` followed by `from_raw_fd()`. When wrapping a fresh fd, use `OwnedFd::from_raw_fd` and convert from there.
**Why:** When two `File` drops run on the same fd, the second drop aborts the process with "IO safety violation: owned file descriptor already closed, aborting". Multiple PRs (#242, #244) caught exactly this. Workarounds with `std::mem::forget` are also flagged as a smell — prefer `libc::eventfd` (raw) or proper ownership transfer.
**How to spot:** `Foo::from_raw_fd(x.as_raw_fd())` pattern, `mem::forget(evt)` to keep a fd alive, two `File`/`EventFd`/`OwnedFd` values constructed from the same numeric fd, or anything that closes a fd while a `File` still wraps it (e.g. `libc::close(fds[0])` after `File::from_raw_fd(fds[0])`).
**Examples:** [#242 (r2170899068)](https://github.com/rust-vmm/vmm-sys-util/pull/242#discussion_r2170899068), [#244 (around eventfd/pipe builder)](https://github.com/rust-vmm/vmm-sys-util/pull/244), [eventfd `IntoRawFd`/`try_clone` discussion](https://github.com/rust-vmm/vmm-sys-util/pull/244#discussion_r2200975747).

### R4. On every error path, close the fds you opened and free any unowned resources — Memory safety / leaks
**Severity:** blocker
**Rule:** Between `libc::pipe`/`libc::eventfd`/`libc::open` and the point where ownership is handed off to `File`/`OwnedFd`, the function is responsible for `libc::close`-ing the fds on every `return Err(...)`. Same for un-consumed ancillary-data fds received via `recvmsg` — close any trailing fds in `cmsg` past the slot the caller asked for. Prefer constructing `OwnedFd` as early as possible so drop handles it for you.
**Why:** Repeated catches in #125, #244, #245 of fd leaks on the error path. Reviewer comments: "If this fail, who close the fds we opened?" and "When `is_full` becomes true, should we close all un-copied RawFds? Otherwise those un-copied fds will get leaked." Excess fds returned by `recvmsg` with `MSG_CTRUNC` set must also be closed or the peer's open-fd table is silently consumed.
**How to spot:** Manual fd creation via libc with a `?` operator or `return Err` before an owning wrapper is built. Loops over received fds that `break` on the first failure without closing the rest. Comments like "// If an exception is thrown, the fds will be closed." that don't actually do that in safe Rust.
**Examples:** [#125 (r590900302)](https://github.com/rust-vmm/vmm-sys-util/pull/125#discussion_r590900302), [#244 (r2230574425)](https://github.com/rust-vmm/vmm-sys-util/pull/244#discussion_r2230574425), [#244 (r2237115889)](https://github.com/rust-vmm/vmm-sys-util/pull/244#discussion_r2237115889), [#245 (r2213077743)](https://github.com/rust-vmm/vmm-sys-util/pull/245#discussion_r2213077743).

### R5. `FamStruct` invariants must be enforced — header length must match the actual flexible array length, including on deserialize — Memory safety / FAM structs
**Severity:** blocker
**Rule:** Any method that lets a caller change the FAM header (notably `as_mut_fam_struct`) must be `unsafe` (because callers can break length invariants from safe Rust). `Serde::deserialize` for `FamStructWrapper<T>` must verify that the header's `len` field matches the deserialized flexible-array length, and must error otherwise. `T: FamStruct` must remain a POD with no pointer fields; do not add pointer-bearing types.
**Why:** CVE-class issue: a malformed serialized payload with `header.len > actual_array.len` lets safe Rust read out-of-bounds memory. Commit "fix: deserialization issue of FamStructWrapper with serde" addresses exactly this. The unsafe trait contract for `FamStruct` (POD, contains a flexible array of `Entry`, etc.) is reviewer-protected.
**How to spot:** New `pub` mutators on `FamStructWrapper` or `as_mut_fam_struct` not marked `unsafe`. Custom `Deserialize`/`Serialize` impl on a FAM type that doesn't cross-check `header.len()` against the entries vec. New `impl FamStruct for X` where `X` contains pointers, `Box`, references, or non-POD fields.
**Examples:** [#176 (r1026418618)](https://github.com/rust-vmm/vmm-sys-util/pull/176#discussion_r1026418618), [#215 (r1440056867)](https://github.com/rust-vmm/vmm-sys-util/pull/215#discussion_r1440056867); commits `fix(fam): make as_mut_fam_struct() public and unsafe`, `fix: deserialization issue of FamStructWrapper with serde` (GHSA-875g-mfp6-g7f9).

### R6. Functions writing to arbitrary caller-provided pointers (iovec/cmsg) must be `unsafe` — Memory safety / unsafe code
**Severity:** blocker
**Rule:** Any helper that ultimately performs writes into memory described by a `*mut T`, `iovec`, or `IoSliceMut` whose backing is the caller's choice must be `unsafe fn` with a Safety section explaining what the caller has to guarantee (well-aligned, valid for writes for the indicated len, not aliased, doesn't violate type invariants of the destination).
**Why:** Commit "sock_ctrl_msg: mark recv_with_fds as unsafe" by Alyssa Ross documents this principle: an iovec pointing at the result of `str::as_mut_ptr` would be unsound because strings can only hold UTF-8 bytes — the kernel writing arbitrary bytes is UB. Caller has to certify the destination tolerates arbitrary byte sequences.
**How to spot:** Public `fn` (safe) that calls `libc::recvmsg`/`readv`/anything with iovecs or `copy_nonoverlapping` writing into pointers derived from caller-supplied references that are not `&mut [u8]`/`&mut [MaybeUninit<u8>]`.
**Examples:** [#125 (r590900302)](https://github.com/rust-vmm/vmm-sys-util/pull/125#discussion_r590900302), [#125 (r595228079)](https://github.com/rust-vmm/vmm-sys-util/pull/125#discussion_r595228079); commit `sock_ctrl_msg: mark recv_with_fds as unsafe`.

### R7. Check `MSG_CTRUNC` / cap `cmsg_len` against your own buffer when parsing `recvmsg` ancillary data — Memory safety / cmsg parsing
**Severity:** blocker
**Rule:** After `recvmsg`, inspect `msghdr.msg_flags` for `MSG_CTRUNC`. Compute the number of fds as `(min(cmsg.cmsg_len, cmsg_capacity) - CMSG_LEN(0)) / size_of::<RawFd>()`. macOS does not clamp `cmsg_len` to the receiver's buffer the way Linux does, so trusting `cmsg.cmsg_len` directly produces an out-of-bounds read on Darwin.
**Why:** Multiple PRs hit this: receiver allocates a 2-fd buffer, sender sends 4, on macOS `cmsg_len` came back as 28 (= space for 4 fds), driving `fds_count = 4` and reading two `RawFd(0)` past the cmsg buffer.
**How to spot:** `cmsg.cmsg_len as usize - CMSG_LEN(0) as usize` without a `min(cmsg_capacity, ...)` clamp; missing check of `msg_flags & MSG_CTRUNC`; tests that only run on Linux.
**Examples:** [#125 (r593551869)](https://github.com/rust-vmm/vmm-sys-util/pull/125#discussion_r593551869), [#245 (r2212972857)](https://github.com/rust-vmm/vmm-sys-util/pull/245#discussion_r2212972857), [#245 cmsg_len/macOS investigation](https://github.com/rust-vmm/vmm-sys-util/pull/245); commit `sock_ctrl_msg: Drop unneeded loop`.

### R8. Read `errno` immediately after the syscall that set it — Error handling
**Severity:** blocker
**Rule:** Call `errno_result()`/`io::Error::last_os_error()` on the *very next* line after a failed libc call. Do not let allocations, `String::from`, format macros, or any other library call run between the failing syscall and the errno read — they can clobber `errno`.
**Why:** "This should be moved immediately after the call to mkstemp to make sure that the errno_result return is the appropriate one. It might be unlikely, but it can happen that in the meantime other errnos are returned that override the value."
**How to spot:** Any code between `if ret == -1 { ... }` and the `io::Error::last_os_error()`/`errno()` call that performs allocation, I/O, or calls another libc wrapper.
**Examples:** [#181 (r1064500956)](https://github.com/rust-vmm/vmm-sys-util/pull/181#discussion_r1064500956).

### R9. Use `checked_*` arithmetic for size/length computations driving allocations — Memory safety / overflow
**Severity:** blocker
**Rule:** Any computation that becomes an allocation size, a slice length, or a bound check (in particular FAM allocator sizing, `len * size_of::<T>()`, cmsg length math) must use `checked_mul`/`checked_add`/`try_into` and return an error on overflow, not silently wrap.
**Why:** `mem_allocator_len(fam_len) = fam_len.checked_mul(size_of::<T::Entry>())?` was added precisely because `usize` wrap turns a length-controlled overflow into an OOB. `size_of_value(out_fds) as u32` was rejected — reviewer asked for hoisted `try_into()` with an explicit error on overflow.
**How to spot:** `as u32`/`as usize` casts of products that involve untrusted input (deserialized lengths, length fields of FAM headers, `cmsg.cmsg_len`). `Vec::with_capacity(n * m)` where either operand isn't known small. Missing `checked_*` on sizes.
**Examples:** [#118](https://github.com/rust-vmm/vmm-sys-util/pull/118) (FAM allocator), [#245 (r2213261473)](https://github.com/rust-vmm/vmm-sys-util/pull/245#discussion_r2213261473).

### R10. Public API / `unsafe`-ness / visibility changes require a CHANGELOG entry and a version bump — Cargo / API stability
**Severity:** blocker
**Rule:** Adding/removing `unsafe`, changing return types, renaming public items, changing module visibility, or adding/removing trait bounds is a breaking change. It must (a) appear under `## [Unreleased]` in `CHANGELOG.md`, (b) be called out in its own commit when feasible, and (c) drive a minor (pre-1.0) or major version bump.
**Why:** Reviewers (andreeaflorescu, stefano-garzarella) consistently push for CHANGELOG entries on every user-visible change. Marking an access `unsafe` was flagged as needing a 0.13.0 bump (not 0.12.x). Accidentally privatizing `as_mut_fam_struct` broke vhost.
**How to spot:** Diff touches `pub fn`/`pub struct`/`pub use`/`unsafe fn` or removes a `pub` qualifier with no matching CHANGELOG hunk; PR has multiple unrelated breaking changes in one commit; no version bump in `Cargo.toml`.
**Examples:** [#174 (r987010116)](https://github.com/rust-vmm/vmm-sys-util/pull/174#discussion_r987010116), [#215 (r1440056867)](https://github.com/rust-vmm/vmm-sys-util/pull/215#discussion_r1440056867), [#215 (r1440200510)](https://github.com/rust-vmm/vmm-sys-util/pull/215#discussion_r1440200510), [#244 (r2207339711)](https://github.com/rust-vmm/vmm-sys-util/pull/244#discussion_r2207339711).

---

## Major

### R11. `#![deny(missing_docs)]` is on — every public item needs a rustdoc with a `# Safety` section if `unsafe` — API design / documentation
**Severity:** major
**Rule:** All `pub` items need rustdoc. `unsafe fn` and `unsafe trait` declarations need a `# Safety` section describing the caller's obligations. Split docs into a one-line summary, a blank line, and a description. Use intra-doc links (`` [`Foo`] ``) rather than `[Foo](struct.Foo.html)`. Examples on public functions are encouraged.
**Why:** The crate roots set `#![deny(missing_docs)]`; merging an undocumented `pub` item fails the build. Repeated comments push for `# Safety`, intra-doc links, summary/description split, and removal of duplicated/leaked implementation details from rustdoc.
**How to spot:** New `pub fn`/`pub struct`/`pub mod` with no `///` block; `unsafe fn` without `# Safety`; rustdoc that names internal helpers ("...calls `write_zeroes`") or that leaks KVM-only concepts in a generic module; `[foo](struct.foo.html)`-style links.
**Examples:** [#1 (r270338070)](https://github.com/rust-vmm/vmm-sys-util/pull/1#discussion_r270338070), [#16 (r306831586)](https://github.com/rust-vmm/vmm-sys-util/pull/16#discussion_r306831586), [#16 (r306834455)](https://github.com/rust-vmm/vmm-sys-util/pull/16#discussion_r306834455), [#110 (r528544057)](https://github.com/rust-vmm/vmm-sys-util/pull/110#discussion_r528544057), [#164 (r918587676)](https://github.com/rust-vmm/vmm-sys-util/pull/164#discussion_r918587676), [#208 (r1383280539)](https://github.com/rust-vmm/vmm-sys-util/pull/208#discussion_r1383280539).

### R12. Linux-only code goes under `src/linux/`; Unix-portable code under `src/unix/`; gate with `cfg(target_os = "linux")`, not `cfg(linux)` — CI / portability
**Severity:** major
**Rule:** Place Linux-only modules (eventfd, timerfd, epoll, signalfd, fallocate, seek_hole, SEEK_DATA/HOLE consumers, signal blocking on `SIGRTMIN`) in `src/linux/`. Anything that compiles on any unix (signal numbers, tempdir, tempfile, sock_ctrl_msg with care for macOS) goes in `src/unix/`. Conditional compilation must use `#[cfg(target_os = "linux")]` (or `any(target_os="linux", target_os="android")`) and `#[cfg(unix)]` — never `#[cfg(linux)]` (silently false). For Cargo, use `[target.'cfg(target_os = "linux")'.dependencies]`.
**Why:** macOS support is real (Cloud Hypervisor on M1, Patrick Roy's CI). musl builds break on Linux-only `SEEK_DATA`/`SEEK_HOLE` constants. `#[cfg(linux)]` was committed at one point, became always-false, and inflated coverage numbers because dead code went uncovered.
**How to spot:** New file with libc symbols not present on macOS placed in `src/unix/`; `#[cfg(linux)]` literal; Cargo target gates using `cfg(linux)`; doctest using `EventFd` (Linux-only) in a non-`#[cfg]`-gated example block.
**Examples:** [#188 (r1171071005)](https://github.com/rust-vmm/vmm-sys-util/pull/188#discussion_r1171071005), [#244 (r2195455519)](https://github.com/rust-vmm/vmm-sys-util/pull/244#discussion_r2195455519), [#244 (r2200858827)](https://github.com/rust-vmm/vmm-sys-util/pull/244#discussion_r2200858827); commit `sock_ctrl_msg: fix doc example` (Linux-only doctest broke macOS CI).

### R13. New syscall/ioctl/fd functionality needs a unit test that exercises both the happy and error paths — Testing
**Severity:** major
**Rule:** Add `#[test] fn test_*()` for every new public function. Cover error returns (`unwrap_err()` over `assert!(... .is_err())` for better failure output). Tests must not return `Result<...>`; use asserts so coverage is unambiguous. Prefix tests with `test_` for grep-ability.
**Why:** "Tests should not return results. Please use asserts to check the success of operations on files." Maintainers explicitly ask for negative-path tests, for unwrapping the expected error variant, and for `test_` prefix.
**How to spot:** New `pub fn` with no companion test; tests that return `Result` (and thus pass silently if early-return on error); tests that don't assert on the return value; tests not prefixed `test_`.
**Examples:** [#1 (r270338637)](https://github.com/rust-vmm/vmm-sys-util/pull/1#discussion_r270338637), [#20 (r307156264)](https://github.com/rust-vmm/vmm-sys-util/pull/20#discussion_r307156264), [#244 (r2216030531)](https://github.com/rust-vmm/vmm-sys-util/pull/244#discussion_r2216030531); commit `test: merge test cases in sock_ctrl_msg.rs`.

### R14. Prefer the standard library / `libc` over hand-rolled wrappers; if you reimplement, justify it — API design
**Severity:** major
**Rule:** Before adding a new abstraction, check `std::io::pipe`, `std::os::fd::{OwnedFd, BorrowedFd, AsFd}`, `libc::eventfd`, `libc::fcntl`, etc. Use them directly unless there is a concrete reason (older MSRV, missing functionality, abstraction across linux/non-linux primitives). The custom `errno::Error` exists *only* because `io::Error::raw_os_error()` round-trip is awkward; new types need similar justification.
**Why:** Comments repeatedly point to stdlib equivalents (e.g. `std::io::pipe` now sets `CLOEXEC` by default; `OwnedFd::from_raw_fd` replaces hand-rolled `mem::forget` dances). Conversely, replacing `errno::Error` with `io::Error` was rejected once the round-trip argument was made — the *reason* matters.
**How to spot:** New code calling `libc::*` for something stdlib already wraps; new types that duplicate `OwnedFd`/`BorrowedFd`; new error type that just wraps `i32` without explaining why `io::Error` is insufficient.
**Examples:** [#1 (r267261790, r267436624)](https://github.com/rust-vmm/vmm-sys-util/pull/1#discussion_r267261790), [#244 (r2217166892)](https://github.com/rust-vmm/vmm-sys-util/pull/244#discussion_r2217166892), [#244 (r2230752066)](https://github.com/rust-vmm/vmm-sys-util/pull/244#discussion_r2230752066).

### R15. Prefer references and owning fd wrappers over `RawFd` in signatures — API design
**Severity:** major
**Rule:** Public functions should take `&File`, `BorrowedFd<'_>`, `impl AsFd`, or a domain-specific owning wrapper. `RawFd` parameters indicate either an `unsafe fn` boundary or a leaky abstraction. Don't expose `AsRef<File>` on owning wrappers — let the type system encode the abstraction.
**Why:** "We can't use `AsRawFd`, because we cannot trust its implementation to return a valid fd — someone could do `impl AsRawFd for MyStruct { fn as_raw_fd(&self) -> RawFd { 42 } }`. But we could use `AsFd`, which returns a `BorrowedFd`." Also: leaking the underlying `File` defeats abstraction.
**How to spot:** New `pub fn foo(fd: RawFd, ...)`; `impl AsRef<File> for EventFd`; functions that convert immediately from `RawFd` to `File` internally (just take `&File`).
**Examples:** [#244 (r2244780096)](https://github.com/rust-vmm/vmm-sys-util/pull/244#discussion_r2244780096), [#244 (r2242368161)](https://github.com/rust-vmm/vmm-sys-util/pull/244#discussion_r2242368161); commit `refactor: Avoid passing RawFds, and thus some unsafe`.

### R16. ioctl-macro rustdoc must describe the fd as the *target of the ioctl* and link upstream `ioctl(2)` — Documentation / API design
**Severity:** major
**Rule:** `ioctl_*!`-generated wrappers and their hand-written cousins must describe `fd` as "an open file descriptor corresponding to the device on which to call the ioctl" (not "any open file descriptor"). Examples should use `File::open("/dev/kvm")` style, define KVM consts inline (don't depend on `kvm-bindings`/`kvm-ioctls` — that would be a cycle), and not transitively re-open the link without checking that it renders.
**Why:** Many threads on PR #17 about `[libc::ioctl]` rendering as a broken link in `cargo doc --open`, about example failing to compile, about avoiding kvm-bindings/kvm-ioctls dependency cycle. The repo is at the bottom of the dep tree.
**How to spot:** ioctl wrappers added without doc examples; examples importing `kvm_bindings::*` or `kvm_ioctls::*`; doc string says "any opened file descriptor"; `[libc::ioctl]` intra-doc links without verifying they render.
**Examples:** [#17 (r306251274)](https://github.com/rust-vmm/vmm-sys-util/pull/17#discussion_r306251274), [#17 (r306829622)](https://github.com/rust-vmm/vmm-sys-util/pull/17#discussion_r306829622), [#17 doc rendering thread](https://github.com/rust-vmm/vmm-sys-util/pull/17).

### R17. Don't `unwrap()`/`expect()` in library code paths; reserve panics for documented invariants with a SAFETY-style comment — Error handling
**Severity:** major
**Rule:** Public library code should propagate errors. Each remaining `.unwrap()`/`.expect()` needs a comment explaining why it is infallible at that call site. `assert!`-on-invariants is preferred over silent `unwrap` because it surfaces the contract. Examples and doctests *may* use `unwrap` (they're the documented "happy path" demonstration).
**Why:** "I want to avoid the `unwrap()` because if in the future `from_entries()` will return some other error as well, there's a high chance we're going to miss fixing this `unwrap()` and stuff will become risky." Several `try_into().unwrap()` calls on `Duration` subsec_nanos were flagged.
**How to spot:** New `.unwrap()`/`.expect()` in non-`#[test]` non-example code, especially right next to a `?` operator or in a path that can legitimately fail; `expect("...")` messages that don't identify the invariant.
**Examples:** [#118 unwrap thread](https://github.com/rust-vmm/vmm-sys-util/pull/118), [#181 (r1064514180)](https://github.com/rust-vmm/vmm-sys-util/pull/181#discussion_r1064514180); timerfd `subsec_nanos().try_into().unwrap()` discussion.

### R18. Commit messages: `<module>: short imperative subject` ≤ 50 chars, blank line, wrapped body explaining *why*, `Signed-off-by:` trailer — Commit & PR hygiene
**Severity:** major
**Rule:** Each commit has a `module: subject` subject (e.g. `tempfile: improve as_path() documentation`, `sock_ctrl_msg: fix doc example`) under 50 characters. Body lines wrap at 72, explain *why* the change is needed, and reference the related issue (`Fixes: https://github.com/rust-vmm/vmm-sys-util/issues/NNN`). Every commit needs `Signed-off-by:` (DCO). Don't squash unrelated changes; do split renames/typos from semantic changes; CHANGELOG updates may be a separate commit but should appear in the same PR.
**Why:** Maintainers (notably andreeaflorescu, stefano-garzarella) consistently reject overlong subjects, single-line bodies, and missing sign-offs. The 50/72 rule is cited explicitly. `Signed-off-by:` appears in 231/232 commit bodies — it is a hard requirement.
**How to spot:** Subject > 50 chars, missing module prefix, body empty or single line, no `Signed-off-by:`, unrelated changes squashed together, typos in subject line, renames mixed with logic changes.
**Examples:** [#101 commit format coaching](https://github.com/rust-vmm/vmm-sys-util/pull/), [#174 (r987010116)](https://github.com/rust-vmm/vmm-sys-util/pull/174#discussion_r987010116), [#20 (r307153947)](https://github.com/rust-vmm/vmm-sys-util/pull/20#discussion_r307153947).

### R19. CI green is mandatory: `cargo clippy --all-targets --all-features -- -D warnings`, `cargo doc`, `cargo build` on aarch64 and musl — CI
**Severity:** major
**Rule:** PRs must pass clippy with `-D warnings` on all architectures rust-vmm CI runs (x86_64 and aarch64). Build on musl. Run `cargo doc` and inspect that intra-doc links resolve. Bumping rustc in CI requires a coordinated PR in `rust-vmm/rust-vmm-container` and `rust-vmm/rust-vmm-ci`.
**Why:** Recurring CI fixes: `1000000000` → `1_000_000_000` (clippy `unreadable_literal`), `unused #[macro_use]` warnings on non-linux, `[libc::ioctl]` broken intra-doc link. `cargo build --target x86_64-unknown-linux-musl` failed on `SEEK_DATA`/`SEEK_HOLE` imports.
**How to spot:** New large numeric literals without `_` separators; new `extern crate` / `#[macro_use]` without `cfg`; doc examples that don't compile (`fn main() { ... }` boilerplate, missing imports); features that can't be combined.
**Examples:** [#1 clippy thread](https://github.com/rust-vmm/vmm-sys-util/pull/1#discussion_r276918131), musl build conversation on early PRs.

### R20. Tests must be deterministic across hosts; use `tempdir`/`TempFile` not `/tmp` literals, and gate platform-specific assumptions — Testing
**Severity:** major
**Rule:** Tests that touch the filesystem use the crate's own `TempFile`/`TempDir`. Tests that depend on platform-specific tools (`lsof`, `/proc/self/fd`) either install the tool in CI or get `#[cfg]`-gated to where they work; preferably check the property directly (`libc::fcntl(fd, F_GETFD) & FD_CLOEXEC`). Tests that race on signals/threads should join, not rely on sleep loops; tests that join threads should check `clear_*` actually took effect.
**Why:** `/proc/self/fd` and `lsof` discussions in #244; macOS Mac-mini failures in `rand`/`tempdir` unit tests in #113; signal/clear races in early signal tests.
**How to spot:** Test calls `/bin/sleep` or relies on real wall-clock delays; test parses `lsof` output; test reads `/proc/self/fd`; test only works on Linux but isn't `#[cfg(target_os = "linux")]`; test spawns a thread but never joins.
**Examples:** [#244 (r2230940315)](https://github.com/rust-vmm/vmm-sys-util/pull/244#discussion_r2230940315), [#244 (r2239392765)](https://github.com/rust-vmm/vmm-sys-util/pull/244#discussion_r2239392765), [#159 (r830132613)](https://github.com/rust-vmm/vmm-sys-util/pull/159#discussion_r830132613), [#113 macOS failures](https://github.com/rust-vmm/vmm-sys-util/pull/113#discussion_r566184749).

### R21. Doctests must compile on all supported targets; gate Linux-only examples — Testing / Documentation
**Severity:** major
**Rule:** Doctest snippets are run by `cargo test --doc`. Linux-only types (`EventFd`, `TimerFd`, `Epoll`) used in doctests under a `unix` or unconditional module must be `#[cfg]`-gated or moved to a Linux-only example. Use `vmm_sys_util::event::*` abstractions where appropriate to keep examples portable.
**Why:** Commit `sock_ctrl_msg: fix doc example`: `cargo test --doc -- unix::sock_ctrl_msg` failed on macOS because `EventFd` is linux-only. Doctests are not just docs — they run.
**How to spot:** ` ```rust ` doctest in a unix-portable module referencing linux-only items; doctest missing `# use ...;` setup; doctest using `fn main()` unnecessarily (reviewers ask for it removed).
**Examples:** [#17 (r306239343)](https://github.com/rust-vmm/vmm-sys-util/pull/17#discussion_r306239343); commit `sock_ctrl_msg: fix doc example`.

### R22. Builder/flag APIs over raw integer flags when crossing platform abstractions — API design
**Severity:** major
**Rule:** When a constructor takes platform-specific flag bits (`EFD_NONBLOCK`, `O_NONBLOCK`, `FD_CLOEXEC`, `TFD_NONBLOCK`), prefer either (a) a builder type with `.set_nonblock()`/`.set_cloexec()` methods, or (b) a `bitflags!` set with crate-defined synthetic bits translated internally. Don't make callers `cfg`-pick the right libc constant.
**Why:** "Pipe seems to use `libc::O_NONBLOCK` on mac, and eventfd uses `libc::EFD_NONBLOCK`" — different constants for the "same" property on different platforms. The `EventBuilder { set_nonblock, set_cloexec, build }` pattern was settled on in #244 for this reason.
**How to spot:** New `pub fn new(flags: i32)` with libc-specific bits in the doc; flag plumbing that has `#[cfg(target_os = ...)]` arms in the call site rather than the wrapper.
**Examples:** [#244 (r2170912003)](https://github.com/rust-vmm/vmm-sys-util/pull/244#discussion_r2170912003), [#244 builder discussion](https://github.com/rust-vmm/vmm-sys-util/pull/244#discussion_r2224950283); commit `timerfd: support TFD_NONBLOCK flag`.

### R23. Don't pull heavy/transitively-versioned deps; keep `vmm-sys-util` dependency-light — Cargo / dependency hygiene
**Severity:** major
**Rule:** Adding a dependency requires a clear justification (and ideally a comparison with what `std` provides). Avoid pulling crates that bring `rustix` or other duplicated dep trees. Don't depend on `kvm-bindings`/`kvm-ioctls` from this crate (cycle). Don't commit `Cargo.lock` (library crate). Update `audit.toml` when intentionally ignoring an advisory and link the upstream tracker.
**Why:** Commits `timerfd: support TFD_NONBLOCK flag` ("avoid pulling rustix"), `cargo/audit.toml: ignore RUSTSEC-2025-0141` (with link to upstream issue), Cargo.lock policy in #1.
**How to spot:** New entry in `[dependencies]` without rationale in commit; transitive `rustix` appearing in lockfile; `Cargo.lock` added; `audit.toml` entry without upstream issue link.
**Examples:** [#1 (r275105138)](https://github.com/rust-vmm/vmm-sys-util/pull/1#discussion_r275105138); commits `timerfd: support TFD_NONBLOCK flag`, `cargo/audit.toml: ignore RUSTSEC-2025-0141`.

### R24. `Drop` impls must not assume invariants that safe callers can break — Memory safety / RAII
**Severity:** major
**Rule:** If a type takes ownership of a resource (file, fd, allocation), its `Drop` must handle the case where the resource was already invalidated by other means. Never `panic!`/`abort` from `Drop` paths in normal operation. Conversely, callers must not let two `Drop` impls fire on the same OS handle.
**Why:** The `File`/`File` double-drop aborts the process with "IO safety violation, aborting" — surfaced multiple times in #242, #244. Aborting from drop is unrecoverable, so the *constructors* are where to enforce uniqueness.
**How to spot:** `impl Drop` that calls libc unconditionally without first checking validity; constructors that take `RawFd` without making fd-uniqueness a precondition; `mem::forget` used to "fix" a double-drop instead of changing ownership.
**Examples:** [#242 (r2170899068)](https://github.com/rust-vmm/vmm-sys-util/pull/242#discussion_r2170899068), [#244 (eventfd-into pipe wrapper)](https://github.com/rust-vmm/vmm-sys-util/pull/244).

### R25. Signal-handling tests must avoid global mutable state and join their threads — Testing / Concurrency
**Severity:** major
**Rule:** Per-test global flags like `static mut SIGNAL_HANDLER_CALLED: bool` should be replaced with an `AtomicBool` (or an array indexed by signal number), the handler function should be parametric on the signum (read from the first arg), and any thread that the test uses to receive a signal must be `join()`ed before the test exits.
**Why:** "It looks like right now the test will kinda automatically pass because we don't wait on the thread." Two similar globals and two similar handlers were called out as poor scaling.
**How to spot:** `static mut ...` in tests, `unsafe { GLOBAL_FLAG }` access, threads spawned without join, signal tests that don't assert pending/cleared state matches expectations, tests that block a signal then `clear_signal(N)` with mismatched signum (raw `1` vs `SIGRTMIN()+1`).
**Examples:** [Signal test thread](https://github.com/rust-vmm/vmm-sys-util/pull/) (multiple PRs around `linux::signal`).

### R26. `c_int`/`i32` consistency: pick one and use it across the module — Style / API design
**Severity:** major
**Rule:** Match `nix`/`libc` conventions: a syscall-facing signum is `c_int`; a numeric flag plumbed to/from libc is `c_int` (alias of `i32`). Don't mix `i32` and `c_int` in the same module's signatures. The same applies to other libc-typedef'd ints (`c_uint`, `socklen_t`).
**Why:** Repeated comments asking to standardize on `c_int` across signal/socket modules. Style consistency reduces review churn.
**How to spot:** A new function uses `i32` for a flag parameter while neighboring functions in the same module use `c_int`. `as i32`/`as c_int` casts between adjacent calls.
**Examples:** [#244 (r2230551366)](https://github.com/rust-vmm/vmm-sys-util/pull/244#discussion_r2230551366); signal module `c_int` discussion.

---

## Minor

### R27. Use `libc::EFD_*`, `libc::O_*` named constants instead of raw integers in calls and tests — Style
**Severity:** minor
**Rule:** Write `EventFd::new(libc::EFD_NONBLOCK)` not `EventFd::new(2048)`; write `EventFd::new(0)` only when "no flags" is genuinely meant (and consider naming it). The named constant tells the reader where the flag comes from and which man page documents its semantics.
**Why:** "nit: can you use `libc::EFD_CLOEXEC` instead of 0 here? It gives a hint on where to get the definition of flags from."
**How to spot:** Numeric literals passed where libc constants exist; magic numbers in tests.
**Examples:** [#18 (r306322908)](https://github.com/rust-vmm/vmm-sys-util/pull/18#discussion_r306322908).

### R28. Tests are prefixed `test_`; helpers aren't — Style / Testing
**Severity:** minor
**Rule:** `#[test] fn test_one_shot()` not `#[test] fn one_shot()`. Helper functions live without the prefix. Keeps `cargo test test_` filterable and makes the file scannable.
**Why:** Maintainer-enforced consistently from PR#1 onward.
**How to spot:** `#[test] fn name(...)` where `name` doesn't start with `test_`.
**Examples:** [#1 (r270338637)](https://github.com/rust-vmm/vmm-sys-util/pull/1#discussion_r270338637).

### R29. Numeric literals with many digits use `_` separators — Style
**Severity:** minor
**Rule:** `1_000_000_000` not `1000000000`. Clippy enforces this with `unreadable_literal`. If a constant is reused, give it a `const NAME: T = ...` binding.
**Why:** Recurring nit; clippy enforcement.
**How to spot:** Literal ≥ 5 digits without separators.
**Examples:** Early PRs in `timerfd`/`epoll` referencing nanoseconds.

### R30. Don't `pub use unix::*;` — re-export modules, not flat symbol soup — API design
**Severity:** minor
**Rule:** Re-export public modules (`pub mod foo;` or `pub use foo;`) rather than flattening with `pub use foo::*;`. Keeps the public surface logically grouped and intra-doc links predictable.
**Why:** Repeated discussion on PR #1 and #12: "I prefer having the functionality exported with modules because in this case the modules actually have the purpose of doing a logical separation of components."
**How to spot:** `pub use module::*;` in `lib.rs` or in module roots that re-export Linux/Unix submodule contents.
**Examples:** [#12 (r304345398)](https://github.com/rust-vmm/vmm-sys-util/pull/12#discussion_r304345398).

### R31. License headers and dual licensing — Style / Cargo hygiene
**Severity:** minor
**Rule:** New files carry the standard SPDX header (`// Copyright YYYY <Owner>. All Rights Reserved.` + `// SPDX-License-Identifier: Apache-2.0 AND BSD-3-Clause`). The crate is Apache-2.0 *and* BSD-3-Clause (not dual-licensed-MIT). License files are `LICENSE-APACHE` and `LICENSE-BSD-3-Clause`.
**Why:** Commit `Cargo: Fix license` and recurring license discussions on early PRs.
**How to spot:** New file with no SPDX header, or with `MIT` in the SPDX line; `LICENSE-MIT` referenced in `Cargo.toml`.
**Examples:** [#1 license discussion](https://github.com/rust-vmm/vmm-sys-util/pull/1#discussion_r275105186); commit `Cargo: Fix license`.

### R32. Naming follows English-and-stdlib conventions — Style
**Severity:** minor
**Rule:** `write_all_zeroes` not `write_zeroes_all` (mirrors `write_all`). `from_header` not `empty` for a constructor that consumes a header. Newtypes named after roles (`EventNotifier`/`EventConsumer`) not opaque (`Producer`/`Reader`). Reuse `from_*`/`into_*`/`as_*` conventions.
**Why:** PRs #110, #236, #244 had naming-rename-thread.
**How to spot:** New `pub fn` whose name doesn't mirror an analogous stdlib method; awkward English ordering.
**Examples:** [#110 (r527657763)](https://github.com/rust-vmm/vmm-sys-util/pull/110#discussion_r527657763), [#236 (r1987328953)](https://github.com/rust-vmm/vmm-sys-util/pull/236#discussion_r1987328953).

### R33. Don't leak implementation details into rustdoc — Documentation
**Severity:** minor
**Rule:** Public rustdoc describes observable behavior, not internal helpers. Move "internal" comments to regular `//` not `///`. Don't reference KVM-specific things in generic ioctl docs.
**Why:** "We shouldn't leak implementation details in the documentation (i.e. that we call `write_zeroes`). We can say instead that '... will continuously write zeroes'." Also: "This should not be part of the public documentation IMO, it is an implementation detail."
**How to spot:** Rustdoc that names private functions, references specific hypervisor concepts in generic code, or describes "how" rather than "what".
**Examples:** [#110 (r528544057)](https://github.com/rust-vmm/vmm-sys-util/pull/110#discussion_r528544057), [#164 (r918587676)](https://github.com/rust-vmm/vmm-sys-util/pull/164#discussion_r918587676).

### R34. Don't single out individuals in source/doc files — Style
**Severity:** minor
**Rule:** Don't add `# Author: NAME` lines or per-file attribution beyond the standard copyright header. `git log` is the source of truth.
**Why:** "We don't typically single out individual contributors in the files as this is very easy to miss and is not going to be updated."
**How to spot:** New file with an `Author:`/`Maintainer:` line; a "Thanks to ..." block.
**Examples:** Early PRs adding author blocks.

---

## Non-actionable (excluded)

~470 entries (PR descriptions that are mostly issue links, "LGTM" / "Thanks!" / "Will do" acknowledgements, GitHub auto-quote-reply threading noise where the same line is quoted 4–5 deep, CI / Buildkite plumbing chatter, mechanical release-prep commits like `Release 0.11.1`, dependabot/cargo-deny config tweaks, and conversation-tab notifications) were classified as non-actionable — they are project ceremony rather than reviewable Rust patterns.

The remaining ~1,260 entries (including all 865 inline comments and the substantive subset of conversation/summary/commit bodies) inform the rules above. Some thinly-cited rules (R6, R8, R24, R25) draw on 1–3 high-quality maintainer comments rather than broad recurrence; they are kept because they target soundness and a single witnessed mistake is enough.

### Caveats

- Discussions tab data is empty for this repo (0/0). All long-form rationale is in commit bodies and inline replies.
- The data set spans PR #1 (April 2019) through PR #245+ (mid-2026). API conventions tightened over time: early PRs accepted patterns later PRs reject (e.g. `unsafe fn` on RawFd inputs was once the norm; modern reviewers push for `AsFd`). When in doubt, weight the more recent maintainer voices (roypat, stefano-garzarella).
- Quote-reply chains inflate the apparent count of some short comments; the underlying assertion was usually made once.
