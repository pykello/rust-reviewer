# rust-vmm/vhost Reviewer Playbook

_Generated from 2,701 entries (889 inline / 803 conversation / 109 summary / 197 description / 485 commit / 43 issue_body / 175 issue_comment) by 91 contributors, 2019-02 through 2026-07. Last updated: 2026-07-09._

## How to use this playbook
Walk every rule against the diff. Cite the rule number (e.g. R7) and link to an example from this repo when flagging an issue. This crate implements the vhost (kernel ioctl) and vhost-user (Unix socket protocol) FFIs, so reviews concentrate on (a) protocol/spec conformance, (b) `unsafe` correctness around byte-blob structs and raw FDs, (c) feature-negotiation state machines, and (d) the cross-crate (`vhost` / `vhost-user-backend`) API surface that downstream daemons depend on. The dominant reviewer voice is `stefano-garzarella` (736 entries), with secondary recurring critique from `jiangliu`, `germag`, `Ablu`, `sboeuf`, `slp`, `XanClic`, `aesteve-rh`, and `epilys`.

## Blocker

### R1. Never construct a typed enum / repr struct from arbitrary wire bytes without validation — Memory safety / unsafe
**Severity:** blocker
**Rule:** `ByteValued` (`from_slice`, `transmute`, `ptr::read_unaligned`) may be used only on POD structs where every bit-pattern is valid. Never use it to materialise an `enum` (e.g. `MasterReq` / `BackendReq` / `SlaveReq`) or any type with a niche — validate the raw integer first and convert via `TryFrom`.
**Why:** Constructing an invalid enum discriminant is immediate UB. Two real soundness fixes in this repo (`vhost_user: fix UB on invalid master request`, `vhost_user: enforce ByteValued for recv-d structs`) plus `Remove non-standard request values` (NOOP / MAX_CMD) were specifically about closing this hole. Header `request` and `flags` fields must be range-checked before any cast.
**How to spot:** `transmute_copy::<u32, R>`, `mem::transmute(self.request)`, `Header::from_slice(...).get_code()`, `recv_header()` returning an enum directly, or any `ByteValued` impl on a type containing `enum`, `bool`, `NonZero*`, references, or `Option<NonZero>`.
**Examples:** [vhost#0152e88](https://github.com/rust-vmm/vhost/commit/0152e88b424b87c601effd0fb6a423b5015fcc03), [vhost#ccaf8c5](https://github.com/rust-vmm/vhost/commit/ccaf8c56bf157949d388bf359685a370bd8611ad), [vhost#eb452c8](https://github.com/rust-vmm/vhost/commit/eb452c89656cc254c3bb1f030d715931eb35f20b), [vhost#2599378](https://github.com/rust-vmm/vhost/pull/251#discussion_r2599378151).

### R2. `send_message` / `recv_message` payloads must be `ByteValued` + `repr(C, packed)` and free of padding — Memory safety / unsafe
**Severity:** blocker
**Rule:** Anything serialised onto the wire (request body, payload, header) must be `#[repr(C)]` (and `packed` when alignment can't be guaranteed) and have no Rust-uninitialised padding bytes; tighten generic bounds so the compiler enforces it.
**Why:** Rust struct padding is uninitialised — passing a padded struct as `&T` to a `send_*` helper that writes it as bytes is an uninitialised read (UB). The `vhost_user: fix unsound send_message functions` commit added these bounds; reviewers (`Ablu`, `stefano-garzarella`) repeatedly ask for `#[repr(packed)]` "to simplify reviews of unsafe `ByteValued` impls".
**How to spot:** new wire structs without `#[repr(C)]` / `#[repr(packed)]`; `unsafe impl ByteValued` without an accompanying packed/POD comment; `send_message<T>` / `recv_body<T>` generics that bound only `Sized`; `assert_eq!(request.len, map_request.len)` triggering `E0793 reference to packed field is unaligned`.
**Examples:** [vhost#f2ae511](https://github.com/rust-vmm/vhost/commit/f2ae51182df95171e89a261c03fe7da8e3f1618f), [vhost#488b3ad](https://github.com/rust-vmm/vhost/commit/488b3adc2f26d150def93949d51cfdd37528a37d), [vhost#1462878](https://github.com/rust-vmm/vhost/pull/203#discussion_r1462878695), [vhost#1462886](https://github.com/rust-vmm/vhost/pull/203#discussion_r1462886754), [vhost#1427950](https://github.com/rust-vmm/vhost/pull/218#discussion_r1427950480), [vhost#2606464](https://github.com/rust-vmm/vhost/pull/251#discussion_r2606464204).

### R3. `ioctl_with_ref` vs `ioctl_with_mut_ref` must match kernel mutation — Memory safety / unsafe
**Severity:** blocker
**Rule:** If the kernel writes to the argument (any `_IOR`/`_IOWR` ioctl, e.g. `GET_VRING_BASE`, `GET_FEATURES`), use `ioctl_with_mut_ref`; using `_ref` lets rustc assume the value is unchanged and miscompile the read-back.
**Why:** A concrete miscompilation landed in production: `get_vring_base()` returned the initial `0` because the immutable reference let the optimiser fold the load. See `vhost: fix undefined behavior in get_vring_base()`.
**How to spot:** any `ioctl_with_ref(..., VHOST_GET_*)` or `ioctl_with_ref` followed by reading a field of the argument; `let x = T::default(); ... ioctl_with_ref(&x); x.something`.
**Examples:** [vhost#93b2773](https://github.com/rust-vmm/vhost/commit/93b27733867b8b2e0572b67c40bccc738cf0d524).

### R4. Take ownership of FDs received over the socket — Memory safety / FD hygiene
**Severity:** blocker
**Rule:** Express FD ownership in types. Use `File` / `OwnedFd` for FDs the caller now owns, `BorrowedFd<'_>` when borrowing, and `EventFd::from_raw_fd` only inside an `unsafe` block with a SAFETY comment justifying unique ownership. Don't pass bare `RawFd` across module boundaries.
**Why:** Recurring critique: `Update VhostUserSlaveReqHandlerMut impl to take Files, not RawFds` was a whole commit and PR #268 generated 1.8KB of discussion on `OwnedFd` vs `BorrowedFd` for `get_shared_object`. Wrong choice leaks FDs or double-closes them.
**How to spot:** `RawFd` parameters in public APIs; `File::from_raw_fd(...)` / `EventFd::from_raw_fd(...)` outside `unsafe { ... }` with a `// SAFETY:` comment; `OwnedFd` returned when the producer must retain ownership (use `BorrowedFd`); missing `into_raw_fd()` before `from_raw_fd()` (leaks the original wrapper).
**Examples:** [vhost#5b8655c](https://github.com/rust-vmm/vhost/commit/5b8655cfe39fe66055607a33ad7be19367f3142b), [vhost#1816383](https://github.com/rust-vmm/vhost/pull/268#discussion_r1816383570), [vhost#1816407](https://github.com/rust-vmm/vhost/pull/268#discussion_r1816407684), [vhost#1816509](https://github.com/rust-vmm/vhost/pull/268#discussion_r1816509120), [vhost#1335676](https://github.com/rust-vmm/vhost/pull/189#discussion_r1335676371), [vhost#2812102](https://github.com/rust-vmm/vhost/pull/343#discussion_r2812102679).

### R5. Honour vhost-user negotiation gates before sending/expecting replies — Protocol conformance
**Severity:** blocker
**Rule:** A message that depends on a negotiated feature (`VHOST_USER_PROTOCOL_F_REPLY_ACK`, `F_MQ`, `F_LOG_SHMFD`, `F_PROTOCOL_FEATURES`, `F_DEVICE_STATE`, `F_XEN_MMAP`, `F_PAGEFAULT`, …) must check `acked_protocol_features` before being sent, and reply behaviour must match the spec exactly — some messages (e.g. `CHECK_DEVICE_STATE`, GPU socket messages) always reply regardless of `F_REPLY_ACK`.
**Why:** Real interop hang: `vhost_user: fix replies without GET_PROTOCOL_FEATURES` caused Cloud Hypervisor migrations to deadlock. `slave_req_handler: relax reply_ack_flag test` documents that guests may never even see `F_PROTOCOL_FEATURES`. PR #203 / #239 spent dozens of comments straightening out `send_ack_message` vs always-reply.
**How to spot:** new message helpers that call `send_ack_message` (which is gated on `F_REPLY_ACK`) for a message the spec says always replies; `assert!(features & X)` style runtime checks missing before sending; SET_LOG_BASE / CHECK_DEVICE_STATE / GPU messages routed through generic helpers; `ack` parameter defaulted without spec citation.
**Examples:** [vhost#14db3cd](https://github.com/rust-vmm/vhost/commit/14db3cd16531f4cf46ea33e0154e614cb7df58e7), [vhost#2e4396c](https://github.com/rust-vmm/vhost/commit/2e4396c9ccd38afa05078826e41857ed03559b23), [vhost#1399144](https://github.com/rust-vmm/vhost/pull/203#discussion_r1399144671), [vhost#1417100](https://github.com/rust-vmm/vhost/pull/206#discussion_r1417100518), [vhost#1611592](https://github.com/rust-vmm/vhost/pull/239#discussion_r1611592117), [vhost#1616792](https://github.com/rust-vmm/vhost/pull/239#discussion_r1616792681).

### R6. Validate every wire field for range, overflow and impossible-zero — Protocol conformance
**Severity:** blocker
**Rule:** Implement `VhostUserMsgValidator` (or equivalent `validate()`) for every received struct. Reject: `size != expected`, `len == 0` where the spec forbids it, `addr + len` wraparound (use `checked_add`), unknown flag bits, and untrusted padding (until the spec defines it).
**Why:** Trust boundary — the peer can be a buggy or malicious VMM/backend. Recurring asks: "Should we validate that `mmap_size + mmap_offset` doesn't wrap around?", `len==0` rejection in `VhostUserMMap`, `validate()` simplification with `checked_add` chains, and padding-must-be-zero discussion on PR #251.
**How to spot:** new `VhostUserMsg*` struct without a `validate()` / `VhostUserMsgValidator` impl; `+` instead of `checked_add`/`checked_mul` on user-supplied offsets/lengths; missing size check in message header dispatch; new flag fields without a known-bits mask.
**Examples:** [vhost#1251548](https://github.com/rust-vmm/vhost/pull/160#discussion_r1251548057), [vhost#682221](https://github.com/rust-vmm/vhost/pull/63#discussion_r682221103), [vhost#2602367](https://github.com/rust-vmm/vhost/pull/251#discussion_r2602367608), [vhost#2580549](https://github.com/rust-vmm/vhost/pull/251#discussion_r2580549173), [vhost#3b497e1](https://github.com/rust-vmm/vhost/commit/3b497e1fbea8740b4c502684b6f219104ac78d7f).

### R7. Use `recvmsg` with `MSG_WAITALL`; never assume one syscall delivers one message — Protocol / IO
**Severity:** blocker
**Rule:** vhost-user is message-framed over `SOCK_STREAM`; reads must use `MSG_WAITALL` so partial reads don't surface as `PartialMessage`. Don't merge ad-hoc "retry on EAGAIN" loops in lieu of this flag.
**Why:** Sporadic `PartialMessage` failures on virtio-fs CI led to `vhost-user: Wait for full request to be satisfied`. Several subsequent reviews (PR #173) discussed whether closure-time partial reads should be silently swallowed — answer: document the policy, don't paper over it.
**How to spot:** `recvmsg(...)` without `MSG_WAITALL`; new code returning `Error::PartialMessage` to the caller without context; silently mapping disconnect-ish errors to `Ok(())`.
**Examples:** [vhost#3741483](https://github.com/rust-vmm/vhost/commit/37414831aadde3c8d72f04c17da2f40aa2fbc2b1), [vhost#1259238](https://github.com/rust-vmm/vhost/pull/173#discussion_r1259238431), [vhost#1259472](https://github.com/rust-vmm/vhost/pull/173#discussion_r1259472901).

### R8. Acquire the connection mutex once per request/response pair — Concurrency
**Severity:** blocker
**Rule:** When a backend-to-frontend (or frontend-to-backend) round-trip needs both `send_message` and `recv_reply`, take the lock once and hold it for the whole exchange. Don't release between send and recv.
**Why:** `vhost: fix double-locking in Backend to Fronted req handlers` shows the bug: between the unlock and the second lock another caller can interleave a `send_message` and the reply gets demultiplexed to the wrong waiter. `XanClic` flagged the same hazard on PR #239.
**How to spot:** `self.node.lock().unwrap().send_message(...)` followed by `self.node.lock().unwrap().recv_reply(...)`; helper `send_message` that internally locks, called twice in a row; new `pub` method that takes `&self` and performs a send-then-recv without exposing a guard.
**Examples:** [vhost#9756a7d](https://github.com/rust-vmm/vhost/commit/9756a7d427aa0bffc23b45192eaa6ecc9daedaff), [vhost#1617147](https://github.com/rust-vmm/vhost/pull/239#discussion_r1617147160), [vhost#1617541](https://github.com/rust-vmm/vhost/pull/239#discussion_r1617541654).

### R9. Don't break the public API silently — bump version, update CHANGELOG, never reuse a yanked range — API design / release hygiene
**Severity:** blocker
**Rule:** Any change to a `pub` signature, trait method set, feature name, or wire enum variant in `vhost`, `vhost-user-backend` requires (a) a SemVer bump (major while pre-1.0, since these crates use `0.y.z`), (b) a `CHANGELOG.md` entry in the *correct* crate's changelog, and (c) consideration of downstream (cloud-hypervisor, virtiofsd, vhost-device).
**Why:** The crate has a published history of yanked releases (`vhost: yank v0.12.0`, `vhost-user-backend: yank v0.16.0`) caused by feature-unification footguns. `stefano-garzarella` repeatedly polices CHANGELOG entries; renames between `master/slave` → `frontend/backend` and feature renames were batched specifically to amortise breakage.
**How to spot:** modified public signatures with no `CHANGELOG.md` diff; new/renamed Cargo features without a changelog note in **both** affected crates; trait method addition/removal without an `### Changed` / `### Removed` entry; missing version bump in `Cargo.toml`.
**Examples:** [vhost#1196330](https://github.com/rust-vmm/vhost/pull/156#discussion_r1196330335), [vhost#1341087](https://github.com/rust-vmm/vhost/pull/187#discussion_r1341087528), [vhost#1340204](https://github.com/rust-vmm/vhost/pull/155#discussion_r1340204835), [vhost#9f82b5c](https://github.com/rust-vmm/vhost/commit/9f82b5c6c9603bb338658484d898b1137042d71b), [vhost#f107ee8](https://github.com/rust-vmm/vhost/commit/f107ee8f7acaf8d3bf2edcc355896a9072d4f7f3), [vhost#6b1cec2](https://github.com/rust-vmm/vhost/commit/6b1cec2e69cb76b9b47c2655b2b8a378863c7023).

## Major

### R10. Avoid Cargo-feature unification footguns — handle protocol variants at runtime when possible — Cargo / feature design
**Severity:** major
**Rule:** Prefer runtime feature negotiation over Cargo features that change struct layout or trait methods. When a Cargo feature is unavoidable, document that it's exclusive (e.g. `xen`), gate it from `--all-features` CI, and ensure it doesn't silently get unified on by a sibling crate.
**Why:** PR #160 (`xen`) and PR #218 (`postcopy`) showed that incompatible features compiled together produced unusable crates. `gpu-socket` was removed entirely (`Remove gpu-socket feature`, v0.12.0 yanked) because workspace feature unification defeated its purpose. Reviewers prefer runtime checks: "I'd prefer that the presence of a feature or not is handled at runtime if it's not too complicated".
**How to spot:** new `#[cfg(feature = "…")]` on struct fields or trait methods; new feature without a `compile_error!` for incompatible combinations; new feature without rust-vmm-ci pipeline carve-out; struct layout that differs by feature (`VhostUserMemoryRegion` vs `VhostUserMemoryRegionXen`).
**Examples:** [vhost#1251589](https://github.com/rust-vmm/vhost/pull/160#discussion_r1251589543), [vhost#1251601](https://github.com/rust-vmm/vhost/pull/160#discussion_r1251601495), [vhost#1461729](https://github.com/rust-vmm/vhost/pull/218#discussion_r1461729250), [vhost#64cc75a](https://github.com/rust-vmm/vhost/commit/64cc75a8ab64a0034a9547919401383053898763), [vhost#f9796316](https://github.com/rust-vmm/vhost/commit/f9796316103ae47edfdf14c08a39ffe0637cccd8).

### R11. Use `frontend` / `backend` terminology; `master` / `slave` is removed from the public API — Style / spec alignment
**Severity:** major
**Rule:** New code uses `Frontend`, `Backend`, `FrontendReq`, `BackendReq`, `VhostUserFrontendReqHandler`, etc. Don't introduce new `master`/`slave` identifiers — even internal — without justification.
**Why:** `vhost: release v0.9.0` and `vhost-user-backend: release v0.11.0` were dedicated breaking releases for this rename to match the upstream QEMU spec. Reviewers also picked on hyphenation: standardise on `back-end` / `front-end` in prose to match the spec, `backend` / `frontend` in code identifiers.
**How to spot:** new `Master*` / `Slave*` types, `master`/`slave` field names, `set_slave_request_fd`, `VhostUserSlaveReqHandler`; inconsistent `back end` vs `backend` in prose.
**Examples:** [vhost#1115711](https://github.com/rust-vmm/vhost/pull/142#discussion_r1115711387), [vhost#6b1cec2](https://github.com/rust-vmm/vhost/commit/6b1cec2e69cb76b9b47c2655b2b8a378863c7023), [vhost#c7e844c](https://github.com/rust-vmm/vhost/commit/c7e844ca0df727069272e59079e004d1772b2762), [vhost#1836730](https://github.com/rust-vmm/vhost/pull/203#pullrequestreview-1836730170).

### R12. Prefer `try_into()` + a typed conversion error over `as` casts — Error handling
**Severity:** major
**Rule:** Replace `value as T` with `value.try_into().map_err(...)?` whenever truncation is possible. Where width is provably safe (e.g. `u32 → usize` on a supported 64-bit host), still prefer `From` over `as`; if `as` is unavoidable, justify it in a comment.
**Why:** Reviewers (`stefano-garzarella`, `Ablu`, `epilys`) routinely flag bare `as`. PR #316: "we should change this type of casts to `.try_into().map_err(...)?`". PR #206: "I really prefer a `try_into()` over an unsafe cast".
**How to spot:** `as u32`, `as usize`, `as u64` on a value that came off the wire or from user input; `mem::transmute` for numeric conversion (`vhost: fix clippy transmute used without annotations`).
**Examples:** [vhost#1508875](https://github.com/rust-vmm/vhost/pull/206#discussion_r1508875297), [vhost#2343784](https://github.com/rust-vmm/vhost/pull/316#discussion_r2343784866), [vhost#2347386](https://github.com/rust-vmm/vhost/pull/316#discussion_r2347386151), [vhost#aceda54](https://github.com/rust-vmm/vhost/commit/aceda54de8557dcc92f97e3169330443053410c2).

### R13. Don't `unwrap()` on values that come from peer state — Error handling
**Severity:** major
**Rule:** Replace `.unwrap()` / `.expect()` on protocol state, `Option`s holding peer-supplied data, or `Mutex` results during request handling with a propagated `Error`. Exception: invariants that can't be violated by a buggy peer (document with a comment).
**Why:** `Not related to this PR ... but should we avoid self.backend.take().unwrap() in BackendListener::accept(), returning an error instead?` and similar comments recur. Inflight I/O bugs were traced to optimistic `unwrap`s on `Option<...>`.
**How to spot:** `.unwrap()` immediately after `lookup`/`get`/`take` on a peer-driven map; `.expect("...")` in a request-handling code path; `if let Some(x) = ... else { unreachable!() }` patterns when the peer can in fact produce `None`.
**Examples:** [vhost#2333344](https://github.com/rust-vmm/vhost/pull/321#discussion_r2333344298), [vhost#1417004](https://github.com/rust-vmm/vhost/pull/206#discussion_r1417004523).

### R14. Return rich, structured errors from the public API — Error handling
**Severity:** major
**Rule:** Don't hide context behind opaque variants like `Error::InvalidOperation`; either add a typed sub-variant or carry a `&'static str` reason. Prefer `thiserror` for new error enums; impl `From` so `?` works; never collapse to `Result<(), ()>` (clippy `result_unit_err`).
**Why:** `extending the error type with a static reason string` was a whole PR (#112). Clippy's `result_unit_err` was repeatedly hit (PR #203). Downstream daemons surface these errors to users — `HandleRequest(InvalidOperation)` is useless without context.
**How to spot:** `Result<T, ()>`; reused catch-all variant (`InvalidOperation`, `OtherError`) without a payload; `io::Error::from(custom)` discarding the original error (use `io::Error::other(e)` to preserve it); `unwrap_or_default()` swallowing protocol errors.
**Examples:** [vhost#1399291](https://github.com/rust-vmm/vhost/pull/203#discussion_r1399291605), [vhost#1399466](https://github.com/rust-vmm/vhost/pull/203#discussion_r1399466465), [vhost#1430167](https://github.com/rust-vmm/vhost/pull/203#discussion_r1430167346), [vhost#1495885](https://github.com/rust-vmm/vhost/pull/206#discussion_r1495885228).

### R15. New protocol code needs a unit test exercising it — Testing
**Severity:** major
**Rule:** Every new wire message helper, `validate()` impl, or ioctl wrapper lands with a focused unit test (mock socketpair for vhost-user, vdpa-sim / `MockVhostBackend` for vhost-kern). Adding a "test for the test" via a regression case is encouraged when fixing bugs.
**Why:** "A wrong ioctl request was used in get_iova_range(). Unfortunately, there was no test, otherwise the ioctl would fail" (PR #107). The repo has steady churn adding `vhost_kern: add more unit test cases` and explicit reviewer asks ("I'd like to add some test of `set_backend()`").
**How to spot:** new public function with no `#[test]` exercising it; new validation logic without a "rejects malformed input" test; bug-fix PR without a regression test.
**Examples:** [vhost#107](https://github.com/rust-vmm/vhost/pull/107), [vhost#728836](https://github.com/rust-vmm/vhost/pull/92#discussion_r728836684), [vhost#1462233](https://github.com/rust-vmm/vhost/pull/218#discussion_r1462233062).

### R16. Don't break the daemon reconnect loop — own `Listener` cleanly — API design / lifecycle
**Severity:** major
**Rule:** Avoid APIs that force the caller to drop and re-create a Unix socket listener on each reconnect; design `VhostUserDaemon` / `serve` to accept a pre-bound `Listener` and reuse it across reconnects.
**Why:** `vhost_user: don't take ownership of Listener` documents a real race where the frontend reconnected before the new socket was created. `vhost-user-backend: add convenience function serve` and `Initial support for handling slave requests` both reshape this surface to remove copy-paste in downstream daemons.
**How to spot:** new API consuming a `Listener` by value when it could borrow; `VhostUserDaemon::serve` callers in a `loop` that re-bind the socket; new helper that handles "one connection then return" without an obvious reconnect story.
**Examples:** [vhost#34b75fd](https://github.com/rust-vmm/vhost/commit/34b75fdae5fb6691a609f5f017d3a873cc1bf7f0), [vhost#3808f9d](https://github.com/rust-vmm/vhost/commit/3808f9d0032bf763d79ff94504ec756f9065c83a).

### R17. Pin generation order: register listeners only after both `SET_VRING_KICK` and `SET_VRING_CALL` — Protocol state machines
**Severity:** major
**Rule:** Don't assume an ordering of `SET_VRING_*` messages. Defer side-effects (epoll registration, vring enablement) until all FDs the side-effect needs are present; the spec does not pin the order.
**Why:** `Register listeners only with both call and kick` and `SET_VRING_KICK not disabling the vring` are dedicated commits fixing exactly this. `multiple calls of GET_VRING_BASE should...` (PR #161) is the same class of issue.
**How to spot:** new handler for a `SET_VRING_*` message that immediately registers an epoll source assuming peer FDs are set; ordering assumptions in commit messages ("after `SET_FEATURES`...").
**Examples:** [vhost#4feeb77](https://github.com/rust-vmm/vhost/commit/4feeb77a206f667cd1aaf264ac5aa10fcbcc0e9c), [vhost#2bba1c8](https://github.com/rust-vmm/vhost/commit/2bba1c8ab1ae84f6e523df3e74cec1acd599e629).

### R18. Cite the spec when introducing/modifying a message — Documentation
**Severity:** major
**Rule:** New `VhostUser*` request handlers, payload structs, or protocol-feature flags must link to the QEMU vhost-user spec section (or virtio-spec OASIS section for virtqueue concepts) in the doc comment, and call out non-spec extensions explicitly.
**Why:** 74 inline comments reference the spec; reviewers repeatedly ask for a spec citation when behaviour is ambiguous (PR #24, #45, #180, #203, #239, #268, #339). Several long debates would have been short if the spec link were inline.
**How to spot:** new `pub` fn in `vhost_user/` with a doc-comment that doesn't mention QEMU's `docs/interop/vhost-user.rst` (or a `lore.kernel.org` patch for in-flight extensions); new constant/enum variant without a spec section reference.
**Examples:** [vhost#583549](https://github.com/rust-vmm/vhost/pull/24#discussion_r583549322), [vhost#1288068](https://github.com/rust-vmm/vhost/pull/180#discussion_r1288068422), [vhost#1399135](https://github.com/rust-vmm/vhost/pull/203#discussion_r1399135847), [vhost#2683983](https://github.com/rust-vmm/vhost/pull/339#discussion_r2683983035).

### R19. Split unrelated changes into separate commits/PRs — Commit & PR hygiene
**Severity:** major
**Rule:** One logical change per commit. Mechanical clippy/rustfmt churn goes in its own commit (and frequently its own PR). Signed-off-by required (DCO).
**Why:** `stefano-garzarella` and `jiangliu` request commit splits constantly: "Please split this commit in 2", "Unrelated. Maybe better another commit", "I would also update the commit description", "let's do it in a separate commit, even within this PR". Mixed commits make `git bisect` useless on a protocol library.
**How to spot:** single commit touching both a clippy fix and a feature; commit message that's a stub (`Update`, `Fix`); missing `Signed-off-by:`; PR description that lists more than one independent change.
**Examples:** [vhost#989827](https://github.com/rust-vmm/vhost/pull/120#discussion_r989827559), [vhost#1055297](https://github.com/rust-vmm/vhost/pull/135#discussion_r1055297654), [vhost#1594138](https://github.com/rust-vmm/vhost/pull/239#discussion_r1594138090), [vhost#2161754](https://github.com/rust-vmm/vhost/pull/301#discussion_r2161754314), [vhost#395535](https://github.com/rust-vmm/vhost/pull/10#discussion_r395535766), [vhost#1888674](https://github.com/rust-vmm/vhost/pull/206#pullrequestreview-1888674974).

### R20. Don't pin dependencies tighter than SemVer requires; never use wildcards — Dependency hygiene
**Severity:** major
**Rule:** Dependencies use SemVer-respecting requirements (`"1.0"`, not `"*"` or pinned exact). Pinning is justified only when a known downstream breakage exists (and noted in the commit message and CHANGELOG), with a TODO to unpin.
**Why:** `Cargo: replace wildcard with 0.5 for serial_test` (crates.io rejects wildcards). `Pin vm-memory to 0.17.1` documents the rationale for the rare pin. PR #126 reviewer: "Does `vhost-user-backend` really need the latest version of `libc`?"
**How to spot:** `"*"` or `=x.y.z` in `Cargo.toml`; bumping the minimum version of a dependency without a compelling reason; pinning without a comment.
**Examples:** [vhost#38fae60](https://github.com/rust-vmm/vhost/commit/38fae60d815f9b8919dc2a53b73aa05156863af2), [vhost#449b8f5](https://github.com/rust-vmm/vhost/commit/449b8f58e8fd5e5e8243b69d28d684e09d306b83), [vhost#1023692](https://github.com/rust-vmm/vhost/pull/126#discussion_r1023692164).

### R21. SAFETY comments are required on every `unsafe` block — Memory safety
**Severity:** major
**Rule:** Every `unsafe { ... }` block and every `unsafe fn` / `unsafe impl` must carry a `// SAFETY:` comment stating which invariants make it sound. Restate them when the block is non-trivially extended.
**Why:** Reviewers (`Ablu`, `XanClic`, `epilys`) ask for these consistently; PR #206 reorganised `unsafe { from_raw_parts(...) }` specifically "to concentrate all the safety checks into this function" so the SAFETY comment could be tight.
**How to spot:** new `unsafe { ... }` without a comment; SAFETY comment that doesn't actually state the invariant (`// SAFETY: should be fine`); `unsafe impl ByteValued` without a comment naming the POD + no-padding properties.
**Examples:** [vhost#1494831](https://github.com/rust-vmm/vhost/pull/206#discussion_r1494831296), [vhost#1502298](https://github.com/rust-vmm/vhost/pull/206#discussion_r1502298884), [vhost#1611472](https://github.com/rust-vmm/vhost/pull/241#discussion_r1611472927), [vhost#2812102](https://github.com/rust-vmm/vhost/pull/343#discussion_r2812102679).

### R22. Don't grow generic type-parameter soup in public APIs — API design
**Severity:** major
**Rule:** When a public API needs more than ~2 generic type parameters with trait-bound clauses, look for an associated-type or trait-object restructuring before merging.
**Why:** `vhost-user-backend: simplify the use of generics` is a multi-paragraph commit explicitly motivated by "Juggling these three single letter generic parameters … does not feel very ergonomic" for downstream daemons. The cross-crate trait surface (`VhostUserBackend`, `VringT`, `Bitmap`) is the canonical example.
**How to spot:** new public `pub fn foo<A, B, C>(...) where A: ..., B: ..., C: ...`; trait method that adds a new generic parameter to the impl; downstream daemons forced to spell out triplets in `impl` headers.
**Examples:** [vhost#e117afb](https://github.com/rust-vmm/vhost/commit/e117afb739773ade21f8fb2a020595553c2a0397).

### R23. Cargo features must compile with both `--no-default-features` and the feature on its own — CI / cross-compilation
**Severity:** major
**Rule:** Every feature builds and tests in isolation; CI uses a custom pipeline (not `--all-features`) when features are mutually exclusive. Don't rely on the default rust-vmm-ci `--all-features` invocation for crates with `xen`/`postcopy`-style exclusives.
**Why:** `tests: add rust-vmm-ci-tests.json pipeline` was added precisely because `--all-features` is meaningless here. Multiple PR threads (#218 in particular) cycled on CI failures because of this.
**How to spot:** new feature without a CI pipeline update; `compile_error!()` inside `lib.rs` for impossible combinations without a corresponding `cfg(doc)` / `cfg(custom_doc)` escape (see `fix cargo doc CI step`); README/docs not mentioning that a feature is exclusive.
**Examples:** [vhost#bc087ad](https://github.com/rust-vmm/vhost/commit/bc087ad9fd976c8acdcf557369789be5e598fe9e), [vhost#f979631](https://github.com/rust-vmm/vhost/commit/f9796316103ae47edfdf14c08a39ffe0637cccd8), [vhost#1456061](https://github.com/rust-vmm/vhost/pull/218#discussion_r1456061028).

### R24. Fix new clippy lints rather than `#[allow]`ing them — Style / clippy
**Severity:** major
**Rule:** When rust-vmm-ci upgrades its toolchain and clippy fires new warnings, fix them — preferably in a standalone "clippy housekeeping" commit (R19). Don't merge `#[allow(...)]` without a comment justifying it.
**Why:** A long line of commits explicitly title themselves `fix clippy ...` (8+ commits). The maintainer pattern is "land the new lint fixes promptly, in one commit, with the original clippy error pasted in the body".
**How to spot:** new `#[allow(clippy::...)]` without an explanatory comment; mixed-purpose commit that incidentally silences clippy; PR description that doesn't mention a new clippy lint when the diff fixes one.
**Examples:** [vhost#33717b3](https://github.com/rust-vmm/vhost/commit/33717b3717c80fbfaf615d12a59cb3e3d3bc0dd6), [vhost#5790bed](https://github.com/rust-vmm/vhost/commit/5790bed767d43692dfabf667d1cd42043caa7bcc), [vhost#5a115dc](https://github.com/rust-vmm/vhost/commit/5a115dc7d4b895013ab32874f88859b224fd874d), [vhost#b5a117d](https://github.com/rust-vmm/vhost/commit/b5a117d5816b8f972641d4839eafd1d51a67406b), [vhost#d539be9](https://github.com/rust-vmm/vhost/commit/d539be999f79deb8dede0207d9bacf74f5c7284a), [vhost#f936944](https://github.com/rust-vmm/vhost/commit/f936944fd10d99e1eaa372fd25cc7d0bb118211e), [vhost#f574a20](https://github.com/rust-vmm/vhost/commit/f574a2056388fa785e4ec98bdf28c02f97920f99).

### R25. `impl From` rather than `impl Into`; use `io::Error::other` to preserve causes — Style / error handling
**Severity:** major
**Rule:** Implement `From` (which gives you `Into` for free). When wrapping an arbitrary error in `io::Error`, use `io::Error::other(e)` or the `IoTryInto`-style helper rather than discarding the inner error.
**Why:** `vhost_user: implement From instead of Into` is a dedicated commit fixing clippy `from_over_into`. PR #206 reviewer designed an `IoTryInto` to preserve the original error.
**How to spot:** `impl Into<X> for Y`; `io::Error::new(ErrorKind::Other, format!("..."))` losing the source error; `?` operator unable to compose because only `Into` is implemented.
**Examples:** [vhost#cc4da71](https://github.com/rust-vmm/vhost/commit/cc4da710ac68ca8ffe68cddcd80d562699445522), [vhost#1495845](https://github.com/rust-vmm/vhost/pull/206#discussion_r1495845247).

## Minor

### R26. Use precise scalar types: `usize` for sizes/counts, `u64` for guest addresses, `u32` for protocol fields — Style
**Severity:** minor
**Rule:** Don't widen `u32` protocol fields to `usize` in struct definitions; convert at use sites with `try_into()`. Use `NonZero<u64>` only for *internal* invariants, not directly for wire fields where peers may legitimately send 0.
**Why:** PR #187 swapped a constant from `u32`-via-cast to `usize` to match its usage. PR #251 explicitly rejected `NonZero<u64>` as a wire-field type because a peer can send 0 → UB.
**How to spot:** new struct field with `pub usize` mirroring a protocol `u32`; `NonZero*` used directly in a `ByteValued` struct.
**Examples:** [vhost#1321132](https://github.com/rust-vmm/vhost/pull/187#discussion_r1321132833), [vhost#2599378](https://github.com/rust-vmm/vhost/pull/251#discussion_r2599378151).

### R27. Prefer arrays to `vec![]` for compile-time-sized buffers — Style / clippy
**Severity:** minor
**Rule:** `[0x1, 0x2, 0x3, 0x4]` instead of `vec![0x1, 0x2, 0x3, 0x4]` when length is known and the data doesn't escape; `let x = a.unwrap_or_default()` instead of `let x = match a { Some(x) => x, _ => &[] }`.
**Why:** Reflects merged clippy fixes (`vhost/tests: avoid useless vec! usage`, `vhost: fix clippy match can be simplified`).
**How to spot:** `vec![…literals…]` in tests; verbose match-on-Option idioms.
**Examples:** [vhost#5790bed](https://github.com/rust-vmm/vhost/commit/5790bed767d43692dfabf667d1cd42043caa7bcc), [vhost#b5a117d](https://github.com/rust-vmm/vhost/commit/b5a117d5816b8f972641d4839eafd1d51a67406b).

### R28. Doc-list items need indentation; `///` comments include a one-paragraph summary — Style / docs
**Severity:** minor
**Rule:** Doc comments on public items begin with a single-sentence summary, then paragraphs separated by blank lines. Indented continuation lines for list items. Don't add doc-strings that merely restate the function signature — add intent or spec section.
**Why:** `vhost: fix clippy doc list item missing indentation` is a fix-commit for exactly this. PR #160: "most doc strings do not really add too much compared to what the function signature already gives away".
**How to spot:** new `pub fn` with `///` that paraphrases the type signature; multi-line `///` list without blank-line separators; missing summary sentence.
**Examples:** [vhost#5a115dc](https://github.com/rust-vmm/vhost/commit/5a115dc7d4b895013ab32874f88859b224fd874d), [vhost#1203769](https://github.com/rust-vmm/vhost/pull/160#discussion_r1203769588).

### R29. Lifetimes are elided when possible; trait impls drop explicit `'a` if compiler accepts — Style / clippy
**Severity:** minor
**Rule:** Don't introduce explicit lifetime parameters that the compiler can elide (clippy `needless_lifetimes`).
**Why:** `vhost-user-backend: fix clippy warnings` fixed exactly this on `WithBitmapSlice<'a>`.
**How to spot:** new `impl<'a> Trait<'a> for ...` where `'a` is mechanical and unused.
**Examples:** [vhost#f936944](https://github.com/rust-vmm/vhost/commit/f936944fd10d99e1eaa372fd25cc7d0bb118211e).

### R30. Use IOVA terminology, not GPA, in IOMMU/vDPA paths — Style / domain
**Severity:** minor
**Rule:** In vDPA / IOMMU contexts, doc comments and variable names use IOVA (which may differ from GPA) rather than GPA.
**Why:** PR #165: "I would replace GPA with IOVA (that can be mapped 1:1 with GPA, but if there is an iommu can be different)."
**How to spot:** new vDPA descriptor-table doc comments that say "GPA"; variables `gpa` in vDPA code paths.
**Examples:** [vhost#1217651](https://github.com/rust-vmm/vhost/pull/165#discussion_r1217651612).

### R31. Feature names are spelled consistently between sibling crates — Cargo
**Severity:** minor
**Rule:** When a Cargo feature spans `vhost` and `vhost-user-backend` (e.g. `gpu-socket`, `xen`, `postcopy`), use the same identifier in both crates.
**Why:** "how about naming the feature `gpu-socket` in both `vhost` and `vhost-user-backend`? This seem a bit more clear than `gpu` alone."
**How to spot:** mismatched feature names across crates' `Cargo.toml`; one crate exposes `xen`, the other `xen-support`.
**Examples:** [vhost#1599810](https://github.com/rust-vmm/vhost/pull/239#discussion_r1599810858), [vhost#1599816](https://github.com/rust-vmm/vhost/pull/239#discussion_r1599816535).

### R32. CHANGELOG entries cite the PR number — Docs
**Severity:** minor
**Rule:** Each `CHANGELOG.md` line includes a `[[#NNN]](https://github.com/rust-vmm/vhost/pull/NNN)` link, follows the `Added` / `Changed` / `Fixed` / `Removed` keep-a-changelog sections, and goes into the crate whose API changed.
**Why:** "we need to add the same line also in the vhost's changelog" / "we usually do in the changelog" repeats across PRs.
**How to spot:** CHANGELOG diff that adds bare prose; entry in the wrong crate's changelog; entry under the wrong section (Added vs Fixed).
**Examples:** [vhost#1196330](https://github.com/rust-vmm/vhost/pull/156#discussion_r1196330335), [vhost#1217650](https://github.com/rust-vmm/vhost/pull/165#discussion_r1217650217), [vhost#1341025](https://github.com/rust-vmm/vhost/pull/187#discussion_r1341025448), [vhost#1616863](https://github.com/rust-vmm/vhost/pull/241#discussion_r1616863287).

### R33. Don't duplicate `vec` allocations for fixed test buffers; avoid pointless `write_lock` — Style
**Severity:** minor
**Rule:** Use `&[u8; N]` for fixed test data; only take a write lock when you actually mutate.
**Why:** Low-volume but recurring nits.
**How to spot:** `let buf = vec![0u8; N];` for a test fixture; `lock().unwrap().write()` where the body never mutates.
**Examples:** [vhost#5790bed](https://github.com/rust-vmm/vhost/commit/5790bed767d43692dfabf667d1cd42043caa7bcc), [vhost#1288271](https://github.com/rust-vmm/vhost/pull/180#discussion_r1288271136).

### R34. Validate FDs received over the socket before wrapping them in owned Rust types — Memory safety / Protocol conformance
**Severity:** blocker
**Rule:** Any FD received from a peer (`SET_BACKEND_REQ_FD`, `SET_VRING_KICK`/`CALL`, shared-object handles, GPU sockets) must be validated for domain (`AF_UNIX`) and type (`SOCK_STREAM`/`SOCK_DGRAM`) via `getsockopt(SOL_SOCKET, SO_DOMAIN/SO_TYPE)` before being handed to `UnixStream::from_raw_fd`, `File::from_raw_fd`, or similar. Prefer `BorrowedFd`/`OwnedFd` in the validator's signature so the borrow-checker enforces the check; return a rich, specific error (`NotUnixSocket`, `NotStreamSocket`, `InvalidSocketFd(io::Error)`).
**Why:** `UnixStream::from_raw_fd` on the wrong socket type is a soundness / io-safety bug — the wrapper's invariants (blocking `read`, `shutdown`, `try_clone` semantics) are violated. Peers are untrusted.
**How to spot:** New code path calling `*::from_raw_fd(fd)` where `fd` was pulled from `recvmsg`/`cmsg`; a `RawFd` parameter that is immediately handed to a wrapper without a domain/type check; a validator that takes `RawFd` instead of `BorrowedFd`/`OwnedFd`.
**Examples:** [vhost#360](https://github.com/rust-vmm/vhost/pull/360), [vhost#349](https://github.com/rust-vmm/vhost/issues/349).

### R35. Protocol feature-bit constants must match the upstream vhost-user spec bit-for-bit — Protocol conformance
**Severity:** blocker
**Rule:** When adding or editing a `VHOST_USER_PROTOCOL_F_*` (or virtio feature) bit, cross-check the numeric bit against the current QEMU vhost-user spec — if the spec assigns bit N to feature X, the crate MUST use bit N for feature X. Concurrent-spec merges frequently reshuffle bits, so cite the spec URL in the CHANGELOG and add a comment linking to the assigning patch.
**Why:** A wrong bit silently negotiates a different feature with the peer — payload framing goes out of sync, leading to memory-safety issues in downstream code that trusts the negotiated set.
**How to spot:** A new/changed `= 1 << N` bit constant without a spec citation; a bit that shifts the assignments of neighbouring bits; a CHANGELOG entry that doesn't call out a wire-visible constant change.
**Examples:** [vhost#367 — SHMEM bit 21 vs 22](https://github.com/rust-vmm/vhost/pull/367).

## Non-actionable (excluded)
Approximately 900 entries in the corpus are non-actionable for a code reviewer: routine merge/dependabot commits ("Merge pull request #…", "Bump rust-vmm-ci from …"), release-preparation commits ("Prepare for publishing v0.X", changelog/version-only bumps), CODEOWNERS edits, bot-generated dependency upgrades, conversational LGTM/ack replies on PR threads, and historical discussions of the QEMU spec that don't resolve into a code-review rule. They are excluded from the rule set because they describe project workflow that the bot can't materially evaluate against a diff. Notable categories:

- ~480 commits include ~80 pure dependabot/merge entries, ~30 release/changelog-only commits, and ~20 README/CODEOWNERS housekeeping commits.
- ~777 conversation entries are mostly LGTM, "rebase please", and triage chatter; the high-signal subset surfaces in R5/R7/R9/R10/R18/R19.
- ~109 summary review entries are dominated by "Approved" / "Looks good, please squash" templates; substantive critiques here are captured in R11, R19, R32.
- The 43 issue_body / 174 issue_comment entries lean heavily toward feature requests and build-on-Mac/musl questions; one issue (#106 wrong ioctl in `get_iova_range`) seeded R15.

## Caveats
- Heavy reviewer skew: `stefano-garzarella` is in 28% of all entries and 33% of inline reviews. The playbook's tone reflects his preferences; rules surface only where at least one other recurring reviewer concurs (`Ablu`, `XanClic`, `jiangliu`, `germag`, `sboeuf`, `slp`, `epilys`).
- vhost vs vhost-user split: the corpus mixes `vhost` (ioctl FFI) and `vhost-user-backend` (socket protocol library). Rules R3, R30 are vhost-specific; R5-R8, R10, R16-R17 are vhost-user-specific; the rest apply to both.
- `master`/`slave` terminology (R11) — older PRs in the data legitimately use the old names; reviewers should only flag *new* code that introduces them.
- Spec links (R18) sometimes point to QEMU mailing-list patches for in-flight extensions (e.g. shared-object, DEVICE_STATE_FD, SHMEM region map); follow whichever location the cited PR uses.
