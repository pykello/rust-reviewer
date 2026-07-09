# quiche Reviewer Playbook

_Generated from 12,695 entries (4,696 inline / 1,830 conversation / 183 summary / 773 description / 2,464 commit / 676 issue_body / 2,073 issue_comment) by 663 contributors. Last updated: 2026-07-09._

Source: [cloudflare/quiche](https://github.com/cloudflare/quiche).

Dominant maintainers visible by recurrence: `ghedo` (~4.0k entries), `LPardue` (~2.5k), `junhochoi` (~880), `antoniovicente` (~840), `toidiu`, `normanmaurer`, `evanrittenhouse`, plus `gregor-cf` who now leads congestion-control / send-path reviews in the 2026-05 → 2026-07 window. Their patterns drove the rules below.

## How to use this playbook
Walk every rule against the diff. Cite the rule number (e.g. R7) and link to an example from this repo when flagging an issue. quiche is a QUIC + HTTP/3 library, exposed both as a Rust API and via a C FFI (`quiche.h`), with optional features (`qlog`, `ffi`, `sfv`, `boringssl-vendored`, `openssl`, ...). Reviewer focus is split between protocol correctness (RFC 9000 / 9114 / DPLPMTUD / congestion-control drafts) and API/FFI hygiene.

---

## Blocker

### R1. Cite the RFC/draft when implementing protocol behavior — Protocol correctness
**Severity:** blocker
**Rule:** Any code that implements wire format, state machine transitions, or normative behavior (MUST/SHOULD/MAY) must reference the specific RFC / draft section it implements, either inline or in the commit message; behavior that contradicts the spec without explanation is rejected.
**Why:** Maintainers (`ghedo`, `LPardue`, `junhochoi`) routinely quote RFC clauses ("From rfc9000.html#section-10.3.1-2 ...", "the algorithm in the draft is based on TCP ...") to argue for placement and timing of checks. Wire-level changes without an RFC pointer get pushback ("Can you add more information why? — this seems to contradict ... bbr_sender.cc and the RFC draft").
**How to spot:** New `match` arms on frame types, packet-parsing branches, `MAX_DATA`/`MAX_STREAMS`/`PATH_CHALLENGE`/`NEW_CONNECTION_ID`/`STATELESS_RESET` handling, congestion-control state transitions, or `///` docs that paraphrase normative text without a link.
**Examples:** [cloudflare/quiche#1037](https://github.com/cloudflare/quiche/pull/1037#discussion_r705231781), [#505](https://github.com/cloudflare/quiche/pull/505#discussion_r456330206), [#771](https://github.com/cloudflare/quiche/pull/771#discussion_r537080034), [#1473](https://github.com/cloudflare/quiche/pull/1473#discussion_r1156998710), [#2050](https://github.com/cloudflare/quiche/pull/2050#discussion_r2161732124).

### R2. Use constant-time comparison for secrets and tokens — Security
**Severity:** blocker
**Rule:** Compare stateless reset tokens, AEAD/HMAC tags, retry tokens, and any other secret-derived bytes with a constant-time primitive (`ring::constant_time::verify_slices_are_equal` or equivalent); never `==` on `&[u8]`/`Vec<u8>`.
**Why:** RFC 9000 §10.3.1 mandates constant-time for stateless reset tokens to avoid timing side channels; `ghedo` explicitly called this out and pointed at the `ring` API quiche already depends on.
**How to spot:** `==`, `!=`, `eq()`, or pattern matching on slices that originate from a secret (reset token, derived secret, label) — especially in `recv()`, packet ingress, retry validation, or token verification paths.
**Examples:** [#1380](https://github.com/cloudflare/quiche/pull/1380#discussion_r1071229782).

### R3. Don't introduce `unsafe` to work around the borrow checker — Memory safety
**Severity:** blocker
**Rule:** New `unsafe` blocks are only acceptable in the FFI layer (`*ffi.rs`) or for documented BoringSSL/`ex_data` bridging; they must be minimized in scope and accompanied by a comment justifying the safety invariant. Aliasing `&mut` references — even indirectly via callbacks or `ex_data` — is UB and must be split into disjoint state.
**Why:** Maintainer `ghedo` repeatedly nudges contributors to drop `unsafe` by changing `*mut` to `&mut` ("the previous suggestion is also to change `*mut` to `&mut` which should allow removing the `unsafe`"). `withoutboats` flagged a `do_handshake` callback path as UB precisely because it reborrowed `&mut Handshake` via `ex_data` while one was already live. Internal contributors prefer a `Mutex` over `UnsafeCell` even when single-threaded ("introducing `unsafe` into the codebase increases the barrier to entry for no relevant gain").
**How to spot:** New `unsafe` outside `quiche/src/ffi.rs` / `quiche/src/h3/ffi.rs`; `transmute`, `from_raw_parts`, `UnsafeCell` in core protocol code; callback-style code that stashes a `&mut` in TLS/BoringSSL `ex_data` and re-derives one in the callback.
**Examples:** [#1227](https://github.com/cloudflare/quiche/pull/1227#discussion_r875742750), [#1726](https://github.com/cloudflare/quiche/pull/1726#discussion_r1527391750), [#2196](https://github.com/cloudflare/quiche/pull/2196#discussion_r2434984256).

### R4. FFI boundary must validate pointers and drop owned allocations correctly — FFI / soundness
**Severity:** blocker
**Rule:** `pub extern fn` entry points must (a) check incoming `*const`/`*mut` pointers for `is_null()` / `len == 0` before dereferencing, (b) take `&Connection` / `&mut Connection` (not `*mut Connection`) when the C contract allows, (c) drop heap-owned objects with `drop(unsafe { Box::from_raw(p) });` rather than leaking, and (d) keep the Rust signature consistent with `quiche.h`.
**Why:** A consistent pattern from `ghedo` is converting `pub extern fn ... conn: *mut Connection` to `conn: &Connection` for `quiche_conn_is_*` accessors. `Box::from_raw` suggestions to fix leaks recur across `quiche_conn_free`, `quiche_config_free`, `quiche_path_event_*`. Missing null/length checks in FFI are flagged as memory-safety hazards.
**How to spot:** New `pub extern fn` in `ffi.rs`; raw-pointer parameters that are dereferenced unconditionally; allocations returned by `Box::into_raw` without a matching free; `*mut`/`*const` arguments for non-nullable values that could be `&`/`&mut`; mismatch between `quiche.h` and `ffi.rs` mutability/const qualifiers.
**Examples:** [#1544](https://github.com/cloudflare/quiche/pull/1544#discussion_r1233725555), [#1327](https://github.com/cloudflare/quiche/pull/1327#discussion_r977432752), [#1480](https://github.com/cloudflare/quiche/pull/1480#discussion_r1162200733), [#1662](https://github.com/cloudflare/quiche/pull/1662#discussion_r1406092394), commit [028f8ac](https://github.com/cloudflare/quiche/commit/028f8ac202035d306d89c2cc10bd1e9723c67c3f).

### R5. No `unwrap()` / `expect()` / `panic!()` in library code — Error handling
**Severity:** blocker
**Rule:** Inside `quiche/src/` (everything that ships as the library, including h3, qpack, recovery, congestion, ffi), failure paths must return a `Result<_, Error>` variant; `unwrap`, `expect`, `panic!`, and `unreachable!()` are reserved for tests, examples, and CLI tools. Prefer `unreachable!()` over `panic!` when truly impossible, but first ask whether a `Result` variant fits.
**Why:** `LPardue`: "I think we don't want the `unwrap()` in library code." `ghedo`: "It's probably best to avoid the panic on error anyway." Recurs across at least #133, #134, #1223, #1798, #1868. Saturating arithmetic is preferred over panicking on overflow in production paths ("we put in the saturating call if we experienced an underflow panic when running in more exotic environments" — `LPardue` #2075).
**How to spot:** `\.unwrap\(\)`, `\.expect\(`, `panic!\(`, `unreachable!\(`, `todo!\(`, `unimplemented!\(` in any file under `quiche/src/**` (excluding `#[cfg(test)]` and `tests/`); arithmetic on counters that can underflow without `saturating_*` / `checked_*`; `unwrap_or_default()` on numeric fields where the default silently is `0`.
**Examples:** [#133](https://github.com/cloudflare/quiche/pull/133#discussion_r317370264), [#134](https://github.com/cloudflare/quiche/pull/134#discussion_r317366985), [#1223](https://github.com/cloudflare/quiche/pull/1223#discussion_r875148223), [#1868](https://github.com/cloudflare/quiche/pull/1868#discussion_r1846671208), [#1983](https://github.com/cloudflare/quiche/pull/1983#discussion_r2023684365), [#2075](https://github.com/cloudflare/quiche/pull/2075#discussion_r2125077252).

### R6. Recovery / congestion timers must remain monotonic and bounded — Protocol correctness
**Severity:** blocker
**Rule:** Loss-detection / PTO / pacing timers and counters (`pto_count`, `bytes_in_flight`, `lost_bytes`, `cwnd`) must (a) be cleared/reset whenever the producing function returns `None`, (b) not be double-counted across `congestion_event` and `on_packets_acked`, and (c) use `saturating_*` math on any subtraction that can underflow. Use `now` (not a stored "next release time") for the BBR `time_sent` reference.
**Why:** Several long-form commit messages document real bugs: tight infinite loops on `pto_count` overflow when the PTO timer wasn't cleared (commit [10b4fd0](https://github.com/cloudflare/quiche/commit/10b4fd0e8096837178dc2bd72ec62989e9dd50f5)), BBR latching an artificially small minRTT because `time_sent` came from `get_next_release_time` (commit [0d2faa0](https://github.com/cloudflare/quiche/commit/0d2faa0a39ba8ddb8efa63da589b81b6e3f7c39f)), `lost_bytes` accounted twice in BBR recovery (#1473 thread). Underflow panics in "exotic environments" are a recurring concern.
**How to spot:** Edits to `quiche/src/recovery/**`, especially BBR/Cubic/HyStart/PMTUD; loss-timer assignments that branch on `Option<Instant>` without an `else` that clears; `cwnd`/`bytes_in_flight` arithmetic without `saturating_sub`; calls to `get_next_release_time()` mixed with `on_packet_sent` timing.
**Examples:** commit [10b4fd0](https://github.com/cloudflare/quiche/commit/10b4fd0e8096837178dc2bd72ec62989e9dd50f5), commit [0d2faa0](https://github.com/cloudflare/quiche/commit/0d2faa0a39ba8ddb8efa63da589b81b6e3f7c39f), [#2149](https://github.com/cloudflare/quiche/pull/2149#discussion_r2317153790), [#2536](https://github.com/cloudflare/quiche/pull/2536#discussion_r3551690684) (incomplete fix flagged: `saturating_pow` alone is not enough — need `saturating_mul` between `pto` and the pow result to fully close a PTO-exponent overflow window).

### R7. Reject unexpected frames per QUIC/H3 stream-type rules — Protocol correctness
**Severity:** blocker
**Rule:** Frame-handling code must enforce the per-stream-type rules (e.g. `RESET_STREAM` on a send-only stream → `STREAM_STATE_ERROR`; `DATAGRAM` received when `max_datagram_frame_size` wasn't sent → `PROTOCOL_VIOLATION`; unknown HTTP/3 frame types skipped, not parsed as data; GOAWAY direction asymmetry on client vs server). Use the appropriate transport error variant; do not silently drop.
**Why:** Direct RFC-driven critique threads. `LPardue` #771: "An endpoint that receives a RESET_STREAM frame for a send-only stream MUST terminate ... STREAM_STATE_ERROR." `xanathar` #595: handles the DATAGRAM-without-TP case as `Error::InvalidState`. `LPardue` #22: "We MUST ignore unknown HTTP/3 frame types so ... skip over the bytes in the stream."
**How to spot:** New cases in `frame::Frame::from_bytes`, `h3::stream::process_frame`, `Connection::process_frame`, or any `match frame` arm; new stream-type handling without an explicit reject branch; HTTP/3 control/push/QPACK stream parsers.
**Examples:** [#22](https://github.com/cloudflare/quiche/pull/22#discussion_r265521613), [#505](https://github.com/cloudflare/quiche/pull/505#discussion_r456300930), [#595](https://github.com/cloudflare/quiche/pull/595#discussion_r500966123), [#771](https://github.com/cloudflare/quiche/pull/771#discussion_r537080034).

### R8. Public API and FFI must stay in sync; breaking changes are flagged — API design
**Severity:** blocker
**Rule:** Every new public Rust API that is reachable from C must also be exposed in `quiche/src/ffi.rs` and `quiche/include/quiche.h`; renaming or changing the signature of an existing `pub` item is a breaking change and must be called out in the PR description. New `Error` variants belong at the end of the enum to preserve numeric error-code stability across the FFI.
**Why:** `LPardue` #1307: "we probably want to add equivalent capability to the C FFI, meaning adding `quiche_h3_config_enable_extended_connect` to ffi.rs and quiche.h." `ghedo` #1702: "could you also update `http3_tests` please?" `inikulin` #1236: "Seems to be a breaking change and would need a docs update?" `ghedo` on error codes: avoid hardcoded ints (`QUICHE_ERR_DONE - 1000`), preserve ordering.
**How to spot:** New `pub fn`, `pub struct`, `pub enum` (especially in `Connection`, `Config`, `Stats`, `h3::Connection`, `h3::Config`) without a sibling change to `ffi.rs` and `quiche.h`; reordering of `Error` variants; changes to numeric error constants; renaming a `pub` symbol.
**Examples:** [#1307](https://github.com/cloudflare/quiche/pull/1307#pullrequestreview-1094877207), [#1156](https://github.com/cloudflare/quiche/pull/1156#discussion_r807935140), [#1236](https://github.com/cloudflare/quiche/pull/1236#discussion_r879436859), [#1702](https://github.com/cloudflare/quiche/pull/1702#pullrequestreview-1809044000), [#1861](https://github.com/cloudflare/quiche/pull/1861#discussion_r1817500504).

---

## Major

### R9. Feature-gated code must compile (and skip cleanly) under every feature combination — Cargo / features
**Severity:** major
**Rule:** Any reference to `qlog`, `ffi`, `sfv`, `openssl`, `boringssl-vendored`, `boringssl-boring-crate`, etc. must be wrapped in `#[cfg(feature = "...")]` at the use site, including imports, fields, and method bodies (`self.qlog.streamer = None;` needs the gate). Dependencies that are only used by one feature should be optional and gated in `Cargo.toml`.
**Why:** Recurring fix from `LPardue` and `ghedo`: "need to move this within the qlog_with_type block or add an explicit feature check" (#1456), "This object is optional based on a feature, so we need to check for that" (#1629), "we probably want to limit this dependency to when the `ffi` feature is enabled" (#1769). 0-RTT isn't supported on openssl/quictls and needs `#[cfg(not(feature = "openssl"))]` guards.
**How to spot:** New types from `qlog`, `octets::OctetsMut::sfv_*`, `boring::ssl`, `ring`, `serde_json` used without `#[cfg(feature)]`; new optional dependencies in `Cargo.toml`; doc examples and tests that don't honor feature gating; `#[cfg_attr(docsrs, doc(cfg(feature = "...")))]` missing on feature-gated public items.
**Examples:** [#1157](https://github.com/cloudflare/quiche/pull/1157#discussion_r848440975), [#1456](https://github.com/cloudflare/quiche/pull/1456#discussion_r1148319214), [#1605](https://github.com/cloudflare/quiche/pull/1605#discussion_r1521915930), [#1629](https://github.com/cloudflare/quiche/pull/1629#discussion_r1413883662), [#1769](https://github.com/cloudflare/quiche/pull/1769#discussion_r1595191269).

### R10. Avoid allocations and copies on the send/recv hot path — Performance
**Severity:** major
**Rule:** On packet/frame ingress and egress and in qpack/qlog serialization, prefer (a) `serde_json::to_writer` over `serde_json::to_string` + `write_all`, (b) `write!()`/`fmt::Formatter` over `format!()` + `write_all`, (c) returning `&[u8]` (or a generic `AsRef<[u8]>`) instead of `Vec<u8>`, (d) `Vec::with_capacity(n)` when the size is known, (e) reusing `SendBuf`/`RangeBuf` rather than allocating fresh per write. Datagram and QPACK literal paths in particular should avoid intermediate `String`/`Vec` clones.
**Why:** `ghedo` and `vkrasnov` push back on alloc-per-call patterns repeatedly. `vkrasnov` #1291: "reallocating the entire datagram and copying it is extremely wasteful ... API should ... pass a generic that implements AsRef<[u8]>." Long-form commits ([0812aa2](https://github.com/cloudflare/quiche/commit/0812aa2aa8083b7fe14178c11e9fa185eb6ba9b7) "qpack: avoid multiple copies when decoding literals", [1746615](https://github.com/cloudflare/quiche/commit/174661560905422730c742baf1f30b866e58cd36) "allow RangeBuf to be partially consumed without splitting") document the cost.
**How to spot:** New `clone()` on a buffer in `send`/`recv`/`process_frame`/qpack/qlog paths; `format!()` followed by `write_all`; `Vec::new()` then `push` in a loop where `with_capacity` would fit; returning `Vec<u8>` from a function whose caller could take a slice; redundant `split_off` / re-push into a heap; `Vec::from(&secret)` when `&[u8]` would do.
**Examples:** [#1039](https://github.com/cloudflare/quiche/pull/1039#discussion_r720203393), [#1080](https://github.com/cloudflare/quiche/pull/1080#discussion_r748307176), [#1161](https://github.com/cloudflare/quiche/pull/1161#discussion_r848445890), [#1291](https://github.com/cloudflare/quiche/pull/1291#discussion_r1238615211), [#1491](https://github.com/cloudflare/quiche/pull/1491#discussion_r1387714283).

### R11. Add focused unit tests around every behavior change — Testing
**Severity:** major
**Rule:** Any change that alters packet/frame emission, stream state, congestion behavior, or flow-control accounting must come with a `testing::Pipe`-based unit test (or `rstest` matrix over `cubic`/`bbr2`/`bbr2_gcongestion`) that decodes the wire output with `testing::decode_pkt` and asserts on the exact `frame::Frame` sequence and packet count. Use `assert_eq!`/`assert!(matches!(...))` rather than booleans returning from helper functions, and prefer real `assert!`s over `catch_unwind`.
**Why:** Pattern is everywhere in inline reviews. `ghedo` #120: "we should just use `assert_eq!()` in these functions ... rather than returning a boolean ... instead of catching panics, it would probably be better to just let them crash." `antoniovicente` #2084: "Would be good to verify the full contents of the frames array. Either by also checking `assert_eq!(frames.len(), 2)` or `assert!(matches!(frames, {ACK, Padding}));`." `ghedo` #2054 includes a complete `Pipe`-based regression test inline. `LPardue` #1742: changes invalidating the CC tests need the test rewritten, not removed.
**How to spot:** New `match frame::Frame::` arm without a matching test in `quiche/src/lib.rs` test module; CC/recovery change with no `recovery::tests`; helper functions returning `bool` instead of asserting; tests that use `Result::ok()` or `Result::is_err()` instead of `assert_eq!(..., Err(Error::Foo))`.
**Examples:** [#120](https://github.com/cloudflare/quiche/pull/120#discussion_r318568442), [#1742](https://github.com/cloudflare/quiche/pull/1742#discussion_r1557600538), [#2054](https://github.com/cloudflare/quiche/pull/2054#discussion_r2109632354), [#2084](https://github.com/cloudflare/quiche/pull/2084#discussion_r2150996113).

### R12. Use `trace_id` in every log line and prefer `trace!`/`debug!` over `info!` — Observability
**Severity:** major
**Rule:** All internal log lines must include `self.trace_id` (or `conn.trace_id()`) as the first interpolation, because servers handle many connections concurrently and quiche runs inside QUIC-over-QUIC tunneling. Default to `trace!` for per-frame/per-packet detail and `debug!` for per-connection events; `info!` is reserved for application-level milestones (server listen, new connection).
**Why:** Repeated `LPardue` suggestion blocks adding `{} ... self.trace_id` to PMTUD/loss/path/qlog logs (#1635 has ~5 such suggestions in a row). `junhochoi` #1265: "`debug!()` is better?" — pushing trace down from `info!`. `ghedo` #1339 suggestion adds `conn.trace_id()` to a missing message.
**How to spot:** New `trace!`/`debug!`/`info!`/`warn!`/`error!` invocations that don't include `trace_id` for a function that has `&self.trace_id` or `&Connection` in scope; use of `println!`/`eprintln!` inside the library; `info!` for events that fire per-packet/per-stream.
**Examples:** [#1339](https://github.com/cloudflare/quiche/pull/1339#discussion_r989760136), [#1635](https://github.com/cloudflare/quiche/pull/1635#discussion_r1380308442), [#1265](https://github.com/cloudflare/quiche/pull/1265#discussion_r908659102).

### R13. Emit qlog events at the right point in the packet lifecycle — Observability / correctness
**Severity:** major
**Rule:** `qlog::events::Event`s must be emitted (a) outside the "frame-writing mode" of `QlogStreamer` (i.e. after `packet_received`/`packet_sent` is finalized), (b) wrapped in `qlog_with_type!` or an explicit `#[cfg(feature = "qlog")]` block, and (c) using the latest qlog schema types (e.g. `u64` identifier types for varints, `TraceSeq` JSON-SEQ for streaming).
**Why:** Commit [017e3b1](https://github.com/cloudflare/quiche/commit/017e3b1385c89c7276e26d2e1177488346cc030b) "fix qlog metrics_updated on recv" — events were silently dropped because the streamer was mid-packet. `LPardue` #1080 thread argues for atomic event writes ("we avoid problems today when event writes quietly fail because the serializer is stuck in 'frame-writing mode'"). `ghedo` #1001/#1013 push to return `EventData`/`Event` directly rather than mutate.
**How to spot:** New `streamer.add_event(...)` inside a `for frame in ...` loop nested under `packet_received_event_start` / `start_frames`; qlog write that isn't gated by `cfg(feature = "qlog")`; qlog struct fields typed as `u32`/`i64` instead of `u64` for varint-derived data.
**Examples:** commit [017e3b1](https://github.com/cloudflare/quiche/commit/017e3b1385c89c7276e26d2e1177488346cc030b), [#1080](https://github.com/cloudflare/quiche/pull/1080#discussion_r755617534), [#1310](https://github.com/cloudflare/quiche/pull/1310#discussion_r962770188).

### R14. New `pub` items need rustdoc; one-line summary + detail lines — Documentation
**Severity:** major
**Rule:** Every new `pub fn`/`pub struct`/`pub enum`/constant must carry a `///` doc comment whose first line is a one-sentence summary and whose subsequent lines describe behavior, RFC reference (if applicable), and error/panic conditions. `#![warn(missing_docs)]` is enforced; the project's `pub` doc style is "single-line description, then blank, then detail." Mirror the docstring to `quiche.h`.
**Why:** `LPardue` #1361 explicitly states the house style. `antoniovicente` #1960 flagged a PR for "missing doc comments ... new public types ... lack doc comments, which will trigger warnings in CI." `LPardue` #1156 ("could just be `// See QUICHE_ERR_...`") shows the preferred way to keep two languages in sync without duplicating prose.
**How to spot:** New `pub` items without `///`; mismatch between `///` in Rust and the comment in `quiche.h`; multi-line summaries; missing `# Errors`/`# Panics` sections; doc comment that paraphrases the type instead of explaining behavior.
**Examples:** [#1361](https://github.com/cloudflare/quiche/pull/1361#discussion_r1020344776), [#1156](https://github.com/cloudflare/quiche/pull/1156#discussion_r809110785), [#1820](https://github.com/cloudflare/quiche/pull/1820#pullrequestreview-2190404573), [#1960](https://github.com/cloudflare/quiche/pull/1960#discussion_r2963214356).

### R15. Don't expose internals just because the diff touched them — API design
**Severity:** major
**Rule:** Methods used only within the crate must stay `pub(crate)` / `pub(super)` / private. Public types should be stable, minimal, and consistent with siblings (`is_*` boolean accessors, `_v4`/`_v6` pairs returning the same shape, `Stats` for read-only metrics rather than per-field getters). Prefer stuffing new read-only info into existing structs (`Stats`, `PathStats`) over adding new top-level methods.
**Why:** `ghedo` #1155: "You don't need this (and `is_stream_collected()`) to be public methods." `ghedo` #1044: "I'd rather keep this API simple. But we could add `max_tx_data` / `max_rx_data` to `Stats`." `qdeconinck` #1310 path-stats thread: add fields to `PathStats` instead of new accessors. `normanmaurer` #1316 / `LPardue` #1307: name `is_*` consistently. `ghedo` #1820: audit public surface for h3i.
**How to spot:** New `pub fn` returning an internal type; getters that duplicate a `Stats` field; `pub` items in the prelude that have no rustdoc example; non-`is_*` naming for boolean accessors; per-axis APIs (`_v4`/`_v6`) returning subtly different shapes.
**Examples:** [#1044](https://github.com/cloudflare/quiche/pull/1044#discussion_r709131546), [#1149](https://github.com/cloudflare/quiche/pull/1149#discussion_r797441030), [#1155](https://github.com/cloudflare/quiche/pull/1155#discussion_r868000443), [#1256](https://github.com/cloudflare/quiche/pull/1256#discussion_r902452531), [#1316](https://github.com/cloudflare/quiche/pull/1316#discussion_r967082934), [#1502](https://github.com/cloudflare/quiche/pull/1502#discussion_r1184026602).

### R16. CI gates: warnings are errors, clippy + rustfmt run, MSRV documented — CI / build
**Severity:** major
**Rule:** PRs must build clean under `RUSTFLAGS="-D warnings"` on stable, pass `cargo clippy` and `cargo fmt --check`, and not raise the effective MSRV silently. Adding a transitive crate with a higher MSRV requires either bumping `rust-version` in `Cargo.toml` and the README's "minimum Rust version" line in lockstep, or pinning to a compatible version.
**Why:** `ghedo` #120 instituted `RUSTFLAGS="-D warnings" cargo test --no-run --verbose` and clippy/rustfmt. `junhochoi` #1157 walks through how `sfv` pulled in `rust-decimal` and bumped MSRV; "If minimum version is changed we need to bump README too." Doc warnings (`unresolved link to ...`) are also blocking (#1613, #1361).
**How to spot:** New dependencies in `Cargo.toml` without an MSRV check; `#[allow(unused_mut)]` / `#[allow(dead_code)]` / `#[allow(clippy::...)]` without a comment explaining why; broken intra-doc links; CI matrix removed for a target without explanation.
**Examples:** [#120](https://github.com/cloudflare/quiche/pull/120#discussion_r319998575), [#1157](https://github.com/cloudflare/quiche/pull/1157#discussion_r814324726), [#1480](https://github.com/cloudflare/quiche/pull/1480#discussion_r1161886918), [#1530](https://github.com/cloudflare/quiche/pull/1530#discussion_r1219501771), [#1613](https://github.com/cloudflare/quiche/pull/1613#discussion_r1318815636).

### R17. Use `debug_assert!` / `assert!` to encode invariants — Defensive coding
**Severity:** major
**Rule:** Stateful structs (recovery, PMTUD, scheduler, send buffers) should encode their invariants as `debug_assert!` in test/dev builds and `assert!` only when the invariant is cheap and definitely true. Don't use `assert!` in hot prod paths; do use it when the alternative is silent corruption. Cite the invariant in a comment ("if `!enabled`, then `!should_probe`").
**Why:** `antoniovicente` #2083 lists out exact PMTUD invariants. `toidiu` #2110: "Can you add a `debug_assert!(self.write_state.selected_path.is_none())` to catch future mistakes." `ehaydenr` #1414 / `antoniovicente` #1983 push for asserts to document ordering requirements. Pushback from `ghedo` #2110 reminds reviewers that `debug_assert` shouldn't be sprinkled — only on real invariants.
**How to spot:** New stateful struct with method preconditions not expressed in code; comments like "must be called after X" without an assert; mixed `assert!`/`debug_assert!` choice in the same module without rationale; a cached counter that mirrors an expensive-to-recompute quantity (e.g. `tx_buffered` mirroring `sum(stream.send.len)`) without a `debug_assert!` at every mutation point tying the cache to the recomputation.
**Examples:** [#2083](https://github.com/cloudflare/quiche/pull/2083#discussion_r2148789298), [#2110](https://github.com/cloudflare/quiche/pull/2110#discussion_r2285821179), [#2503](https://github.com/cloudflare/quiche/pull/2503#discussion_r3392057108) (debug_assert plus a `(stream_id, bytes_buffered)` panic message caught a missed `send.ack_and_drop` case in download integration tests).

### R18. Use `StreamIdHashMap` / typed stream-id keys — Type discipline
**Severity:** major
**Rule:** Maps and sets keyed by stream IDs must use `StreamIdHashMap<V>` (the project's identity-hasher alias) or an equivalent typed alias; never `HashMap<u64, V>` directly in stream/flow paths. New typedefs should live next to the existing aliases. Apply the same to other domain `u64`s (path IDs, packet numbers) when they recur.
**Why:** `ghedo` #1149 introduced `StreamIdHashMap` precisely "so we don't need to repeat `BuildStreamIdHasher` all over the place, and so we can also enforce the fact that the key is a `u64` so this doesn't get accidentally misused." Recurs whenever a contributor reaches for a bare `HashMap`.
**How to spot:** `HashMap<u64, _>` or `HashSet<u64>` in `quiche/src/stream*`, `h3/`, `recovery/`; new `BuildHasher` usages; `BTreeMap<u64, _>` where a hash map would do (or vice versa where in-order iteration matters — see #1340).
**Examples:** [#1149](https://github.com/cloudflare/quiche/pull/1149#discussion_r797441030), [#1340](https://github.com/cloudflare/quiche/pull/1340#discussion_r1128593734).

### R19. Avoid `Option<T>` where a sensible default exists — API design / ergonomics
**Severity:** major
**Rule:** Fields and parameters that always have a sensible value (e.g. `Instant::now()`, `Vec::new()`, a tunable default) should not be `Option<T>`; this avoids `unwrap()` chains downstream. Use `Option<T>` only when "absent" is a semantically distinct state.
**Why:** `ghedo` #1158: "Why are these fields `Option<>`? It seems like they could just be initialized to `Instant::now()` by default, and then updated when needed." `ghedo` #1161: "I don't think there's much point in making this an Option, as `qlog_with_type!()` will already skip the push calls if there is no qlog streamer." `LPardue` #1861: "I don't see much value in allowing a caller to disable it. Therefore I think we can just make this a value without wrapping in an option."
**How to spot:** New `Option<Instant>`, `Option<Vec<T>>`, `Option<usize>` fields; `unwrap_or(default)` chains where the default is the only realistic value; double-wrapped `Option<Option<T>>`.
**Examples:** [#1158](https://github.com/cloudflare/quiche/pull/1158#discussion_r818663145), [#1161](https://github.com/cloudflare/quiche/pull/1161#discussion_r815854536), [#1861](https://github.com/cloudflare/quiche/pull/1861#discussion_r1817500504).

### R20. Commit messages explain why, not what; PRs do one thing — Commit hygiene
**Severity:** major
**Rule:** Commit messages follow `<area>: <imperative summary>` (e.g. `recovery: clear loss timer when no PTO timeout is calculated`, `h3: prevent multiple calls to send_response`, `tq: add monitoring of time taken to flush response headers`). The body explains the motivation, the prior bug or scenario, and trade-offs. PRs are split per-change ("This PR is currently a kitchen sink approach" is the failure mode).
**Why:** Inspection of commits >800 chars on this repo shows a remarkably uniform style: subject line as `<area>: ...`, blank line, multi-paragraph motivation, scenario walk-through, alternatives considered, and explicit notes about behavior changes or remaining TODOs. `LPardue` #1080: pushes back on "kitchen sink" PRs. `LPardue` #1079: "I've dropped this commit from the PR because there isn't an easy resolution right now, we can fix it seperately."
**How to spot:** Commit subject without an area prefix; one-line commit messages on non-trivial changes; PRs that change recovery + h3 + ffi in a single commit; "applied review comments" commits left unsquashed (the project rewrites history before merge).
**Examples:** commits [10b4fd0](https://github.com/cloudflare/quiche/commit/10b4fd0e8096837178dc2bd72ec62989e9dd50f5), [06c0d49](https://github.com/cloudflare/quiche/commit/06c0d497a4e08da31e8d3684a7bcf03cca38448d), [0976433](https://github.com/cloudflare/quiche/commit/0976433e68ea1926aa9cf581e1a5846aba6da672), [#1080](https://github.com/cloudflare/quiche/pull/1080#discussion_r755617534).

---

## Minor

### R21. Prefer `cmp::min`/`cmp::max` and saturating arithmetic over hand-rolled clamps — Style
**Severity:** minor
**Rule:** Use `std::cmp::min` / `max`, `Ord::clamp`, and `saturating_{add,sub,mul}` rather than `if a < b { a } else { b }` blocks; reach for `Iterator` adaptors over manual loops when readability wins.
**Why:** Stylistic preference recurs in suggestions ("This whole thing can be simplified as ... `cmp::max(...)`"). Saturating math is preferred for production counters (#2075).
**How to spot:** New `if x < min` / `if x > max` clamp helpers; per-element `for` loops where `.iter().filter().sum()` would do; manual saturation.
**Examples:** [#1171](https://github.com/cloudflare/quiche/pull/1171#discussion_r815794742), [#2075](https://github.com/cloudflare/quiche/pull/2075#discussion_r2125077252).

### R22. House code style: blank line between match arms; group `is_*` accessors — Style
**Severity:** minor
**Rule:** Leave a blank line between non-trivial `match` arms; group `is_established`/`is_closed`/`is_draining`/`is_timed_out` next to each other in `Connection`; same for their FFI counterparts and `quiche.h` declarations.
**Why:** `LPardue` #1223: "house style prefers blank line between match cases." `ghedo` #1029: "move this whole method after the `is_closed()` one (so the various `is_*` methods are grouped together). Same for `ffi.rs` and `quiche.h`."
**How to spot:** Dense `match` arms with no blank lines; new `is_*` accessor added at the bottom of `Connection` rather than alongside siblings.
**Examples:** [#1029](https://github.com/cloudflare/quiche/pull/1029#discussion_r697307881), [#1223](https://github.com/cloudflare/quiche/pull/1223#discussion_r875107696).

### R23. Naming: short, precise, and consistent with existing siblings — Style
**Severity:** minor
**Rule:** Drop redundant verb prefixes (`pop_len` → `len`, `out_len` → `cap`), prefer `is_*` for booleans, prefer `_count` / `_bytes` units on numeric fields, and avoid abbreviations that don't appear elsewhere in the module (`rs_` → `sample_`). CLI flag names should describe intent (`--enable-active-migration` rather than `--migration`).
**Why:** `ghedo` repeatedly suggests rename pairs in early PRs (#12) and on FFI accessors (#1327, #1480). `LPardue` #1223 / `qdeconinck`: "`--enable-active-migration` actually better describes what this option does." `LPardue` #2503: `cache` is a mislabel when the field holds a *size* rather than a cached object — renamed to `tx_buffered` (see also #2503's rename of `self.len` → `buffered_len` on send buffers).
**How to spot:** Variable names that duplicate the function name; CLI flags that overload existing semantics; new field with a non-standard unit suffix; a field named `foo_cache` that stores a scalar rather than a lookup structure.
**Examples:** [#12](https://github.com/cloudflare/quiche/pull/12#discussion_r250561970), [#1158](https://github.com/cloudflare/quiche/pull/1158#discussion_r819109519), [#2503](https://github.com/cloudflare/quiche/pull/2503#discussion_r3377255039).

### R24. Doc comments: typo-free, link to RFC, no redundant prose — Documentation
**Severity:** minor
**Rule:** Fix typos in `///` comments; link RFC sections with full `https://www.rfc-editor.org/rfc/rfcNNNN.html#section-X` URLs; don't restate self-evident behavior ("Returns true if X" where the function is named `is_x`).
**Why:** A long tail of suggestion-style nits from `ghedo` and `LPardue` fixing single-character typos, linking to RFC sections, or deleting redundant comments ("This is kinda self evident, no need to comment."). `LPardue` #1033: "can we change the document reference to ... please?" when a draft was renumbered.
**How to spot:** Typos in `///` comments; doc lines that paraphrase the function signature; stale `draft-ietf-...-NN` references.
**Examples:** [#1033](https://github.com/cloudflare/quiche/pull/1033#discussion_r701402785), [#1158](https://github.com/cloudflare/quiche/pull/1158#discussion_r818683594), [#1355](https://github.com/cloudflare/quiche/pull/1355#discussion_r1005748375).

### R25. Don't silence clippy unless you've justified it — Style
**Severity:** minor
**Rule:** `#[allow(clippy::...)]`, `#[allow(unused_mut)]`, etc. require either a comment explaining why or a follow-up issue to remove them; prefer rewriting the code to satisfy clippy unless readability really suffers.
**Why:** `ghedo` #1006: silenced a clippy lint to keep readability and wrote out the reasoning. `LPardue` #1480: "surprised Clippy didn't complain ..." indicates the bar is "clippy-clean by default." `LPardue` #1694: large-enum-variant lint squelched only when the size argument is real.
**How to spot:** Bare `#[allow(...)]` attributes; `#[allow(dead_code)]` on `pub` items; lint-silencing in CI rather than in code.
**Examples:** [#1006](https://github.com/cloudflare/quiche/pull/1006#discussion_r666449644), [#1480](https://github.com/cloudflare/quiche/pull/1480#discussion_r1161886918), [#1694](https://github.com/cloudflare/quiche/pull/1694#discussion_r1430103846).

---

### R26. New tunables default to preserve-existing behavior, and defaults require an explicit rationale — API design
**Severity:** minor
**Rule:** When adding a new `Config` field (probing cadence, PMTUD cap, congestion tunable), the default value must reproduce the library's prior behavior — never silently opt users into a new algorithm. Call the choice out in the PR body / commit message. `0` / `usize::MAX` / `None` are only acceptable defaults when they document "off" or "unbounded" and the doc comment says so.
**Why:** `cf-rhett` #2514 explicitly pushed on a `packets_between_probes` field defaulting to `0`: "opt-in-off means nobody's protected unless they know to flip it." `jeniksv` clarified the default was chosen to preserve existing library behavior — that rationale needs to live in the doc comment and PR body, not just in the reviewer thread. Similar pattern showed up in #2500 (`unset_qlog_sink` added to let callers back out of a mode they had opted into).
**How to spot:** New `pub` field on `Config` with a magic-number default (`0`, `u32::MAX`) and no doc comment stating the equivalence to prior behavior; a change of `Default::default()` for an existing tunable; a new opt-in feature whose "off" state doesn't map to what the library did before.
**Examples:** [#2514](https://github.com/cloudflare/quiche/pull/2514#discussion_r3550837035), [#2500](https://github.com/cloudflare/quiche/pull/2500#discussion_r3337743316).

### R27. Detect BoringSSL / crypto-backend versions at build time, not via runtime feature toggles — Build / cross-version
**Severity:** minor
**Rule:** When quiche must fork behavior between BoringSSL major versions (RPK API, PQ hybrid group flags, `BORINGSSL_API_VERSION` gaps), do the detection in `quiche/src/build.rs` (via a build-time env var exported by the boring/boring-sys crate, or crate-version parsing) and emit `cargo:rustc-cfg=...` — do not add runtime feature flags that split the public API. Assume the previous major by default and detect newer; never make the newer default a breaking change for the C library.
**Why:** #2446 is a long thread walking through every option: `build-info-build` (rejected — only reads cargo metadata), `BORINGSSL_API_VERSION` from `boring-sys` as build dep (partial — doesn't cover intra-major API drift), and finally a new env var proposal to `cloudflare/boring` (kornelski's PR 506) as the right long-term fix. `ghedo` #2446: "To avoid this being a breaking change, I think it'd be better to assume v4 by default, and check for v5."
**How to spot:** New Cargo feature named after a boring version (`boringssl-v5`); runtime `cfg!()` fork on a crypto-API version; hard-coded assumption of a single BoringSSL major in `build.rs` without a corresponding `println!("cargo:rustc-cfg=…")`; adding `boring-sys` as a non-optional build dep just to inspect one constant.
**Examples:** [#2446](https://github.com/cloudflare/quiche/pull/2446#discussion_r3286684799), [#2446](https://github.com/cloudflare/quiche/pull/2446#discussion_r3312305841).

## Non-actionable (excluded)

Roughly **5,650** entries were classified as non-actionable for review purposes and did not generate rules:

- ~2,066 `issue_comment` + ~665 `issue_body` — user support questions, bug reports requiring repro, build issues on niche toolchains (mingw, Android targets), Cargo/curl link-order debugging. Useful as background but not reviewable signal.
- ~1,818 `conversation` entries are dominated by "ping for review", "rebased onto master", screenshot replies, `LGTM`s, and merge-coordination ("we'll hold on merging just this moment in order to batch up some other qlog-related changes").
- ~736 `description` entries (PR descriptions) — mostly project-management metadata; the substantive design content is duplicated into the commit bodies covered by R20.
- The bulk of ~2,442 `commit` entries are routine version bumps, dependency updates (`Cargo.lock`), CI config tweaks, and release commits with templated bodies; only the longer (>400-char) commits surfaced design-decision patterns.
- ~172 `summary` entries are mostly review verdicts ("LGTM", "Added some minor comments") with low specificity; the actionable ones are already absorbed into the rules above.

Caveats:
- Recurrence is strongly biased toward two maintainers (`ghedo` ~32%, `LPardue` ~20%); rules reflect their preferences, validated where possible by independent recurrence from `junhochoi`, `antoniovicente`, `evanrittenhouse`, and `toidiu`.
- quiche has a sister sub-crate `tokio-quiche` and a debug tool `h3i`; some rules (especially R12, R14, R15) apply across all three but examples mostly come from the main `quiche` crate.
- `unsafe`/FFI traffic is concentrated in a handful of PRs (#1227, #1544, #1662, #1726, #2196); R3/R4 derive much of their weight from those threads.
- The 2026-05 → 2026-07 refresh added ~275 entries dominated by send-path / congestion-control review threads (#2453, #2492, #2493, #2503, #2536) and the multi-round boring 4→5 migration (#2446). One PR (#2507) had a run of clearly off-topic comments from an outside user that were ignored for signal.
