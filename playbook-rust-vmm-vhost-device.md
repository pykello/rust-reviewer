# rust-vmm/vhost-device Reviewer Playbook

_Generated from 6,924 entries (3,320 inline / 1,662 conversation / 333 description / 985 commit / 96 issue_body / 287 issue_comment / 241 summary; 0 discussion) by 82 contributors. Top voices: stefano-garzarella, epilys, vireshk, Ablu, dorindabassey, MatiasVara, mz-pdm, stsquad, bilelmoussaoui, andreeaflorescu. Last updated: 2026-07-09._

## How to use this playbook
Walk every rule against the diff. Cite the rule number (e.g. R7) and link
to an example from this repo when flagging an issue. This is a monorepo of
independent vhost-user backend daemons (i2c, gpio, vsock, rng, scsi, sound,
scmi, gpu, console, input, spi, can, video, ...). Maintainers reuse the
same patterns across crates, so rules apply tree-wide unless noted.

## Blocker

### R1. Replace `.unwrap()` / `.expect()` outside of tests with proper error propagation — Error handling
**Severity:** blocker
**Rule:** In non-test code (especially `main.rs`, queue handlers, request parsers, backend `new()`, and any code path reachable from a guest) do not use `.unwrap()`, `.expect(...)`, or `process::exit(1)`. Return a typed `Result` and let `main` print the error before exiting non-zero.
**Why:** Maintainers (vireshk, stefano-garzarella, epilys, andreeaflorescu, Ablu) repeatedly reject `.unwrap()` because it kills the daemon abruptly with no diagnostic and silently drops in-flight requests. `calling exit(1) here is not a good idea, not different from panic()`; `Don't use unwrap() on the main process, they better not be used for code we are putting out`.
**How to spot:** `.unwrap()`, `.expect(...)`, `process::exit(...)`, `std::panic!`, or `unreachable!()` outside `#[cfg(test)]` / `#[test]`. Pay extra attention to inside `handle_event`, `process_*_queue`, command-line parsing in `try_from`, file/path opens, and backend constructors.
**Examples:** [vhost-device#12](https://github.com/rust-vmm/vhost-device/pull/12#discussion_r699245363) · [vhost-device#216](https://github.com/rust-vmm/vhost-device/pull/216#discussion_r992024062) · [vhost-device#561](https://github.com/rust-vmm/vhost-device/pull/561#discussion_r1411142990) · [vhost-device#640](https://github.com/rust-vmm/vhost-device/pull/640#discussion_r1559076902).

### R2. Validate untrusted input from the guest before indexing or arithmetic — Memory safety / security
**Severity:** blocker
**Rule:** Anything that originates from the virtqueue (descriptor index, length, LUN, client id, queue index, offset, capacity) must be bounds-checked, overflow-checked, and width-converted with `try_into()` (or `checked_*` / `saturating_*`) before it is used to index, allocate, or compute. Never trust that a value coming from a descriptor fits in a smaller integer type.
**Why:** "Should validate `client < MAX_I2C_VDEV` before accessing `adapter_map[client]`? Otherwise a malicious vm may crash the daemon." Recurrent across crates: `socket_count == 0` panic, `max_queue_size` not a power of two, `data <= num_queues() as u64` off-by-one for `BACKEND_EVENT`, integer overflow in `used_len` arithmetic. A vhost-user daemon serves untrusted guests; a panic is a guest-triggerable DoS.
**How to spot:** Array/slice indexing with a guest-supplied value, `as u32`/`as usize` casts of guest data, additions on lengths without `checked_add`, missing `0`/empty checks on command-line counts that map to queue sizing, `<=` versus `<` on queue bounds.
**Examples:** [vhost-device#1](https://github.com/rust-vmm/vhost-device/pull/1#discussion_r662838239) · [vhost-device#22](https://github.com/rust-vmm/vhost-device/pull/22#discussion_r707052646) · [vhost-device#409](https://github.com/rust-vmm/vhost-device/pull/409#discussion_r1275887528) · [vhost-device#811](https://github.com/rust-vmm/vhost-device/pull/811#discussion_r1955799021).

### R3. Justify, minimise, and document every `unsafe` block — Memory safety / unsafe code
**Severity:** blocker
**Rule:** Prefer a safe wrapper (`vmm-sys-util`, `vm-memory::ByteValued`, `kvm-ioctls`-style abstractions) over a raw `unsafe { ... }`. When `unsafe` is truly required, keep the block as small as possible, add a `// SAFETY:` comment explaining the invariants, and make sure types like `!Send`/`!Sync` are not subverted with bare `unsafe impl Send/Sync`. Dropping no-longer-needed `unsafe impl` markers is required when a refactor makes the type auto-`Send/Sync`.
**Why:** "I would suggest to not work with raw pointers because that will make the code inherently unsafe." Multiple maintainer-driven fixes: `gpio: drop no-longer required unsafe Send/Sync impls`, `gpio: disallow concurrent use on PhysLineState` (RwLock→Mutex because libgpiod is not Sync), `sound: Put AlsaTestHarness static in a LazyLock` instead of mutable shared static. epilys: "Why use unsafe here when you could instantiate the struct with 0? avoids an unnecessary unsafe".
**How to spot:** `unsafe fn` taking raw fds (must be marked `unsafe` per the trait contract), `unsafe impl Send/Sync` on opaque C-library wrappers (libgpiod, rutabaga, pipewire), `unsafe { std::mem::zeroed() }` where `Default` / explicit init suffices, `static mut`, `*mut`/`*const` pointer arithmetic when `ByteValued::as_slice()` would work.
**Examples:** [vhost-device#1](https://github.com/rust-vmm/vhost-device/pull/1#discussion_r662778847) · [vhost-device#785 fix commit "sound: Put AlsaTestHarness in LazyLock"] · `gpio: drop no-longer required unsafe Send/Sync impls` (issue #442).

### R4. Use the project error pattern: `thiserror`-derived enum, descriptive `Display`, no boolean returns — Error handling
**Severity:** blocker
**Rule:** Each crate defines its own error `enum Error { ... }` deriving `thiserror::Error` and `Debug`. Public functions return `Result<T, Error>` (or a per-module wrapper), not `bool`, not `Result<(), String>`, not stringly-typed errors. `Display` messages must be human-readable sentences, not the enum variant name. New errors that wrap source errors use `#[from]` / `{0}`.
**Why:** Maintainers consistently require this — andreeaflorescu: "We have moved to use thiserror crate, please migrate to it"; "It is a bit atypical to return a boolean. Can we return an Error instead?"; commit "vhost-device: Don't return bool unnecessarily" sweeps the pattern repo-wide. The `Display` impl must not simply print the variant name: "The `Display` implementation is expected to have human readable errors".
**How to spot:** Functions returning `bool` to signal success/failure; `Result<(), String>` / `Result<(), &str>`; hand-rolled `impl fmt::Display for Error` that prints `{:?}`; `error!("...")` immediately followed by `return Err(...)` (fold the message into the `Display`); missing `#[derive(thiserror::Error, Debug)]` on a new error enum.
**Examples:** [vhost-device#22](https://github.com/rust-vmm/vhost-device/pull/22#discussion_r707054412) · [vhost-device#29](https://github.com/rust-vmm/vhost-device/pull/29#discussion_r738953220) · [vhost-device#48](https://github.com/rust-vmm/vhost-device/pull/48#discussion_r735109288) · [vhost-device#7](https://github.com/rust-vmm/vhost-device/pull/7#discussion_r781772424).

### R5. Don't break bisectability: every commit must build and pass tests on its own — Commit hygiene
**Severity:** blocker
**Rule:** Split work into self-contained commits that each compile and pass `cargo test` (and `cargo clippy`). Refactoring and behaviour change go in separate commits. The commit body must explain *why*, not *what*, ideally including reproducer / spec link / `Fixes:` trailer where applicable, and end with `Signed-off-by:`.
**Why:** Stefano: "IMO we should keep tests running to avoid breaking the bisectability, so better to move this commit or squash"; "each commit should build and pass tests". Maintainers routinely ask to squash temporary or revert-style commits before merge. The DCO sign-off is enforced.
**How to spot:** Commit titled "fixup", "address review", "wip", commits that revert/re-add within the same PR, commits whose body is empty or just a re-statement of the diff, missing `Signed-off-by:`, missing prefix tag (e.g. `vsock: `, `gpio: `, `tree-wide: `).
**Examples:** [vhost-device#937](https://github.com/rust-vmm/vhost-device/pull/937#discussion_r3116423475) · [vhost-device#798](https://github.com/rust-vmm/vhost-device/pull/798#discussion_r1919787799) · [vhost-device#943 (patch 2 mixes refactor + feature)](https://github.com/rust-vmm/vhost-device/pull/943#issuecomment-4460804560) · [vhost-device#965 (unrelated changes / leftover files)](https://github.com/rust-vmm/vhost-device/pull/965#discussion_r3324227237).

### R6. Avoid panicking joins, blocking locks held across long calls, and circular `Arc` references in thread plumbing — Concurrency
**Severity:** blocker
**Rule:** Acquire a `Mutex`/`RwLock` only long enough to clone out the `Arc` of the resource you need, then drop the guard *before* a potentially blocking call (`read_edge_events`, `wait_for_interrupt`, audio callbacks). Use a notification channel + `std::panic::catch_unwind` for worker threads so that one panicking thread causes the daemon to exit, not deadlock. Do not store `Arc<VringEpollHandler>` (or anything that owns back to `VhostUserBackend`) inside the per-thread struct — it creates a leak so `Drop` never runs.
**Why:** Repeated bugs and fixes: `vsock: avoid circular references` (closes #438 — CID never freed because `Drop` never ran); `vsock: exit if some threads terminate with errors/panics`; "We can't drop Arc/Mutex here, please see wait_for_interrupt() for explanation on this. This was designed this way to avoid deadlock"; `tree-wide: continue unwinds on join failures` (a panicked thread should propagate, not be swallowed by a misleading `join failure` message).
**How to spot:** `Arc<Mutex<...>>` whose guard is held across an `.await`, blocking I/O, or callback into a foreign library; per-thread structs that hold a strong reference to the backend that spawned them; `.join().unwrap()` in the main thread without `catch_unwind`; `RwLock` chosen when only one of read/write is exercised (then use `Mutex`).
**Examples:** [vhost-device#460](https://github.com/rust-vmm/vhost-device/pull/460#discussion_r1351535906) · `vsock: avoid circular references` commit · `vsock: exit if some threads terminate with errors/panics` commit · `gpio: guard libgpiod::Chip with Mutex` (issue #442).

### R7. Honour the virtio / vhost-user spec exactly — Protocol correctness
**Severity:** blocker
**Rule:** Every feature flag, message length, queue index, and LUN/address layout must match the relevant spec (virtio-spec, vhost-user.rst, SAM-6, virtio-i2c.tex, etc.). When you cannot do that easily (a missing kernel driver, unfinished QEMU side), document it in the README and add a `TODO` referencing the spec section. Quote the spec section in commit messages and inline comments.
**Why:** Pattern across PRs: `vsock: fix wrap-around detection in allocate_local_port`, `vhost-device-input: Fix set_config offset handling` (kernel writes byte-by-byte, not in one 2-byte buffer), `scsi: WRITE SAME(16)`, `vsock: require virtio-vsock 0.2.1` for kernel ≥ 6.3. `clippy::precedence` regression hit because `1 << X | 1 << Y` was mis-grouped in the feature bitmap (`tree-wide: VIRTIO_F_*` parenthesisation fix).
**How to spot:** Hard-coded queue size / max-len with no spec reference, feature-bit `OR` chains without parentheses, byte offsets parsed by index rather than per-field with offset checks, missing range-checks on guest descriptor lengths, deviation from `virtio_*` constants supplied by `virtio-bindings`.
**Examples:** `vhost-device-input: Fix set_config offset handling` commit · `vsock: fix wrap-around detection` commit · `clippy: Fix clippy::precedence` commit · [vhost-device#1](https://github.com/rust-vmm/vhost-device/pull/1#discussion_r662778847).

### R8. New devices live in `staging/` first; main-workspace promotion requires coverage, tests, README, and stable CLI — Project structure
**Severity:** blocker
**Rule:** New device crates are added under `staging/<vhost-device-name>` with a README that documents the CLI, the QEMU command line, and what is still missing. Promotion to the main workspace requires: stable CLI, tests, coverage close to other devices' (>= ~80% has been the target), no unreleased dependencies, and a `cargo audit` clean tree. Files that move must keep their `LICENSE-*` symlinks intact.
**Why:** Project convention enforced by maintainers (epilys, stefano-garzarella, vireshk). Multiple commits codify it: `vhost-device-console: promote to main workspace`, `Move vhost-device-can on main workspace`, `console: fix broken symlinks`. `staging/tests: make the build blocking for CI` was added precisely so staging crates don't silently break.
**How to spot:** New `vhost-device-foo/` directly in the workspace root without entering staging; promotion PR that doesn't update CI / coverage thresholds / main `README.md`; missing or broken `LICENSE-APACHE` / `LICENSE-BSD-3-Clause` symlinks.
**Examples:** [vhost-device#668](https://github.com/rust-vmm/vhost-device/pull/668#discussion_r1793139399) · [vhost-device#455](https://github.com/rust-vmm/vhost-device/pull/455#discussion_r1336031493) · `console: fix broken symlinks` commit.

## Major

### R9. Prefer typed configuration over `String`/`bool` flags, with validation in `TryFrom` — API design
**Severity:** major
**Rule:** Command-line arguments parse into a typed config struct that derives `Clone, Debug, PartialEq` (and is `clap::Parser`). Validation lives in `TryFrom<Args> for Config` so that invalid configurations cannot be constructed. Avoid `Option<...>` fields whose `None` value means "default" — use a real default constant (`DEFAULT_GUEST_CID`, `DEFAULT_TX_BUFFER_SIZE`, `DEFAULT_GROUP_NAME`) and keep the field non-optional when possible.
**Why:** "Disallow invalid configurations of I2cMap"; "I would avoid writing this test and hence making socket_path an Option"; "We should return an error in case the count is zero". The pattern improves testability (you can build configs programmatically in tests) and eliminates classes of bugs.
**How to spot:** Newly added field of type `Option<String>` where a sentinel default would do, validation done inside the daemon's `new()` instead of `TryFrom`, free-form `String`/`bool` arguments for things with a small enum of valid values.
**Examples:** [vhost-device#22 builder/config split discussion] · [vhost-device#357](https://github.com/rust-vmm/vhost-device/pull/357#discussion_r1221134661) · `[i2c] separate parsing of strings from device` commit.

### R10. Use `vm-memory::ByteValued` + `Reader`/`Writer` rather than hand-rolled byte juggling — Memory safety
**Severity:** major
**Rule:** Wire structures coming from / going to guest memory are `#[repr(C)]`, derive `Copy`, and `unsafe impl ByteValued`. Read them with `read_obj` / `as_slice` and write with `write_obj`; do not hand-roll byte shifting (`buf[1] as u16 | ((buf[2] as u16) << 8)`). For request bodies that span multiple descriptors, use `descriptor_utils.rs` `Reader`/`Writer` so the parsing is descriptor-layout independent.
**Why:** epilys/Ablu: "With ByteValued this can be a `write_obj()`"; "you can use `ByteValued::as_slice()` to convert the config to a `&[u8]` and copy its offset...offset+size range". `sound: Use descriptor_utils.rs to manipulate requests` and `sound: Use Reader/Writer for tx/rx queue` are direct enactments.
**How to spot:** Manual shift/or sequences building integers from `&[u8]`, `[u8; N]` initialised by `unsafe { mem::zeroed() }`, raw pointer arithmetic to lay out a struct on guest memory, parsing that breaks when descriptors are split differently by the guest.
**Examples:** `sound: Use Reader/Writer for tx/rx queue` commit · `sound: use descriptor_utils.rs to manipulate requests` commit · [vhost-device#561](https://github.com/rust-vmm/vhost-device/pull/561#discussion_r1411126973).

### R11. Use `?` and `map_err` instead of nested `match` and `if-else` ladders — Style / idiomatic Rust
**Severity:** major
**Rule:** Convert error-prone code paths into `expr.map_err(Error::Variant)?` chains. Avoid `if let Err(_)` early-returns where `?` would do, and avoid `match` ladders that only distinguish `Ok`/`Err`.
**Why:** Repeatedly requested by vireshk, andreeaflorescu, Ablu: "Basically use map_err() and ? to sort out Ok/Err"; "These kind of `match`es can be simplified by using `ok_or().map_err(...)?`"; "the else branch could be a `.map_err(...)?`". Improves readability and helps with test coverage measurement (LOC per branch decreases).
**How to spot:** `match expr { Ok(v) => v, Err(_) => return Err(...) }`, `if let Err(e) = expr { return Err(...); }`, deeply nested `if`/`else` returning `Result`, multi-line constructions assembling a `Result` at the end of a function.
**Examples:** [vhost-device#12 map_err/?] · [vhost-device#22](https://github.com/rust-vmm/vhost-device/pull/22#discussion_r707054412) · [vhost-device#1 SmbusMsg match→?].

### R12. Use `info!` / `warn!` / `error!` / `debug!`, never `println!` / `eprintln!`; initialise `env_logger` in `main` — Logging
**Severity:** major
**Rule:** Daemon code logs through the `log` crate. Bare `println!` and `eprintln!` belong only in tests and in `cargo`-error messages from build scripts. Severity matches semantics (`warn!` for recoverable, `error!` for failed-and-bubbled, `debug!` for verbose internals). Don't both `error!` *and* return an `Err` for the same condition unless the caller cannot reproduce the context — instead encode the context in the `Display`.
**Why:** `vsock: clean up comments and fix log messages` ("Avoid println!() to print messages and replaced with dbg!(), info!(), or error!()"); recurrent inline review: "Use info! and warn! macros for reporting so we can follow the same standard reporting as the other daemons"; "Instead of accompanying the return of an error with a `error!` print, we should try to see if we can instead make the `Error` variant more descriptive".
**How to spot:** `println!` / `eprintln!` outside `tests/`, `dbg!` left in committed code, `log::error!("...")` immediately followed by `Err(...)?`, missing `env_logger::init()` in `main`.
**Examples:** [vhost-device#12](https://github.com/rust-vmm/vhost-device/pull/12#discussion_r699254598) · `vsock: clean up comments and fix log messages` commit · [vhost-device#506](https://github.com/rust-vmm/vhost-device/pull/506#discussion_r1374563440).

### R13. CI must stay green: clippy, rustfmt nightly, coverage, `cargo audit`, musl — CI / build
**Severity:** major
**Rule:** Code must pass the rust-vmm-ci pipeline: `cargo clippy -D warnings` for both stable and the lints declared in each crate's `lib.rs`, nightly `rustfmt` using the workspace `rustfmt.toml`, coverage threshold (set per-crate), `cargo audit --deny warnings`, musl build where supported. Disabling a lint requires either an `#[allow(...)]` with a comment justifying it or an issue link.
**Why:** Multiple maintainers gate-keep CI. `staging/tests: make the build blocking for CI`; `gpio: silence (valid) clippy warning for now` (with issue link); `Cargo.lock: Move back rustix to version 0.38.32` after `cargo audit` flagged a yanked dep; `build(deps): bump rustix to prevent build error`. Lint policy per crate, as in `vhost-device-sound/src/lib.rs`: maintainers explicitly recommend adopting it elsewhere.
**How to spot:** New `#[allow(clippy::...)]` without rationale, formatting that fails `cargo +nightly fmt -- --config-file rustfmt.toml`, dependencies updated without `Cargo.lock` regeneration, CI logs showing musl failures the PR didn't address, `cargo audit` warning on a yanked/insecure crate.
**Examples:** `clippy: Fix clippy::precedence` commit · `Cargo.lock: Move back rustix to version 0.38.32` commit · `vhost-device-vsock: update serde_yaml dependency` commit · [vhost-device#514](https://github.com/rust-vmm/vhost-device/pull/514#discussion_r1379755038).

### R14. Test coverage must not drop; add unit tests with PartialEq+Debug on errors, integration tests for backends — Testing
**Severity:** major
**Rule:** New behaviour requires a test. Errors that the test must compare against should derive `PartialEq` and `Debug` (or be matched with the `assert_matches` crate when nesting external error types prevents `Eq`). Use mock implementations for hardware/syscall layers (`MockGpioDevice`, mock `Read`/`Write` random source) so tests run without root/special devices. Tests that need an environment fixture (alsa, dbus, pipewire) use `rusty_fork` to avoid mutating global process state.
**Why:** "We should not merge code without unit tests anymore"; project-wide goal: "for the other crates we've published coverage was at least 80%"; `tree-wide: drop the Eq trait from Error` introduces `assert_matches`; `sound: use rusty_fork_test for env-modifying tests` fixes flaky tests; `vsock/tests: panic if vsock_loopback is not available` makes prerequisites loud.
**How to spot:** New `process_*_queue`, parser, or state-machine code without a corresponding `#[test]`; tests that depend on the host having a specific device file but don't `skip` cleanly; assertions on `Err(_)` that print a useless message because `Debug` is missing; tests that mutate `env::set_var` running on the default multi-threaded runner.
**Examples:** [vhost-device#22 testing/coverage thread] · `vsock: Skip tests causing CI failure` commit · `sound: use rusty_fork_test for env-modifying tests` commit · `tree-wide: drop the Eq trait from Error` commit.

### R15. Document configuration in the README and reference the upstream spec — Documentation
**Severity:** major
**Rule:** Each crate's `README.md` includes: synopsis, all CLI options with defaults, a working QEMU (and where relevant, Firecracker/crosvm) command line, the virtio spec link, build prerequisites (libgpiod, virglrenderer, rutabaga env vars, kernel modules), and known limitations. Public types deserve `///` doc comments. New features explicitly state if they require kernel ≥ X or QEMU branch Y.
**Why:** Recurrent maintainer feedback: "Documentation is welcomed here"; "I think as long as we document the limitation along with a working QEMU command line in the README"; `vsock/README: improve structure and add backend details`; `gpu: Make some formatting changes to README.md`. Useful tip: README in the package root, not the source file, is what crates.io shows.
**How to spot:** A new `--flag` not documented in README; a missing or stale "Features" section after adding capability gating; `pub` types without `///` comments; broken/dead links to spec or kernel docs.
**Examples:** [vhost-device#216](https://github.com/rust-vmm/vhost-device/pull/216#discussion_r991895670) · `vsock/README: improve structure and add backend details` commit · `gpu: Make some formatting changes to README.md` commit.

### R16. Feature-gate optional backends; do not require system libraries that distros may not ship — Cargo / portability
**Severity:** major
**Rule:** A backend that depends on a heavy or non-portable system library (`gfxstream`, `virglrenderer`, `libgpiod`, alsa, pipewire, dbus) is opt-in via a Cargo feature, with default features chosen so a typical user can `cargo build` out of the box. Use `#[cfg(feature = "...")]` (or `#[cfg(target_os = "linux")]` for musl-unfriendly code) on the dependent code paths. Compile-time errors for unsupported targets use `compile_error!("musl is not supported yet")`.
**Why:** `gpu: guard gfxstream dependency with a feature` ("which helps in cases it is not packaged in a distro"); `mock_gpio` feature for tests/CI; "I am not in favor of this being supported by default. This is only for special purposes, like testing".
**How to spot:** New required dependency on a system library that lacks a Cargo feature; `#[cfg(test)]` impl block that breaks the non-test build; `mock_*` enabled in default features; `default-run` / `default-features` that drag in a heavy backend.
**Examples:** `gpu: guard gfxstream dependency with a feature` commit · [vhost-device#313 mock_gpio discussion] · `vhost-device-gpu: update rutabaga_gfx, CI and README` commit.

### R17. Define magic numbers as named `const`s with a comment pointing to the spec or kernel header — Style / readability
**Severity:** major
**Rule:** No bare numeric literals for protocol values, buffer sizes, feature bits, or queue indices. Use a `const NAME: T = ...;` with a one-line comment quoting the spec section or kernel header path. Compute related constants from each other (`const BACKEND_EVENT: u16 = NUM_QUEUES + 1;`) instead of duplicating the literal.
**Why:** "What is `1 << 16`? Is this magic number defined in a specification? Can we define a `const` for it and add some links to where it is defined?"; "`64 * 1024` seems to be a magic number, can this be extracted to a constant?"; "We should use `NUM_QUEUES` here and not `QUEUE_SIZE` like you write in the comment above".
**How to spot:** Inline `1 << N`, hex masks, struct sizes (`8`, `16`, `1024`, `65536`, `0xC1`), queue indices written as `0`/`1`/`2` repeatedly; `BACKEND_EVENT = 3` literal next to `EVT_QUEUE_EVENT = 2`.
**Examples:** [vhost-device#22](https://github.com/rust-vmm/vhost-device/pull/22#discussion_r707056746) · [vhost-device#324](https://github.com/rust-vmm/vhost-device/pull/324#discussion_r1168325392) · [vhost-device#409](https://github.com/rust-vmm/vhost-device/pull/409#discussion_r1276369695).

### R18. Use `PathBuf` / `&Path` for filesystem paths — API design
**Severity:** major
**Rule:** Function signatures that take a path use `&Path` / `PathBuf` (or `impl AsRef<Path>`), not `String`. Never round-trip a path through `Path::display().to_string()` — `display()` is lossy and is only meant for logging. Construct paths with `PathBuf::push` rather than format-string concatenation.
**Why:** "Tbh, at this point the device and the rest should just a PathBuf, the display/to_string dance is not great"; "this is wrong with both .clone or with to_owned as it converts a Path to String through `.display()` which is obviously not great". Several commits move sockets/paths from `String` to `PathBuf`.
**How to spot:** New parameter typed `String` representing a path, `format!("{}_{}", a.display(), b)` to compose paths, `&str` socket paths in newly added daemon CLI parsing.
**Examples:** [vhost-device#445](https://github.com/rust-vmm/vhost-device/pull/445#discussion_r1325877857) · [vhost-device#601](https://github.com/rust-vmm/vhost-device/pull/601#discussion_r1450184320).

### R19. Use `#[derive(Debug, Clone, Copy, PartialEq, Eq)]` (or `Default`, `Hash`) where it costs nothing — API hygiene
**Severity:** major
**Rule:** Types — especially configuration and error enums — should derive the standard set of traits unless there's a reason not to. Always `Debug`. Prefer `Eq + PartialEq` together (clippy warns otherwise). Derive `Clone` on small `Copy` types. Implement `Default` rather than writing a `new()` that takes no arguments.
**Why:** "I am sure clippy complains about deriving PartialEq without Eq"; "you can apply API guidelines: https://rust-lang.github.io/api-guidelines/interoperability.html"; "The important ones are Debug, Clone, and PartialEq for testing".
**How to spot:** `#[derive(PartialEq)]` without `Eq` on a value type with no float fields; new `enum Error` missing `Debug`; struct with `pub fn new() -> Self` returning `Self { ... }` of all defaults (use `#[derive(Default)]` and remove `new()`).
**Examples:** [vhost-device#22 derive guidelines thread] · `sound: Add Direction enum` commit (adds `Clone, Copy, Debug, PartialEq`).

### R20. Use `Arc::clone(&x)` instead of `x.clone()` for `Arc`; don't clone when a move/borrow works — Performance / readability
**Severity:** major
**Rule:** Per the Rust book, write `Arc::clone(&handle)` (and `Rc::clone(...)`) so the reader knows this is a cheap refcount bump, not a deep clone. Don't clone unnecessarily — `clippy::redundant_clone` is the test. Don't call `Option::take()` on a temporary value.
**Why:** mathieupoirier: "I can certainly follow this recommendation but the Rust manual, section 15-04 is quite clear about the convention to use for Rc<T> types"; "I'd suggest checking better other instances where you're cloning it, but it's not needed, `-D clippy::redundant_clone` can help"; `video: don't needlessly clone Waker` fixes `clippy::needless_option_take`.
**How to spot:** `.clone()` on `Arc<...>` / `Rc<...>` directly (use `Arc::clone(&x)`), `.clone()` immediately preceding a move into a single call site, `self.field().take()` where `self.field` is a temporary.
**Examples:** [vhost-device#22](https://github.com/rust-vmm/vhost-device/pull/22#discussion_r707654709) · `video: don't needlessly clone Waker` commit.

### R21. Don't ship commented-out / dead code; finish or remove TODOs before merge — Code hygiene
**Severity:** major
**Rule:** Remove commented-out code blocks, `println!` debug prints, and unused fields before submitting. TODOs are acceptable only when they reference an issue (`// TODO(#NNN): ...`).
**Why:** "superfluous commented out code?"; "please remove commented out code"; "These are defined, but then not really later used anywhere apart from the enum definition. I would just drop them".
**How to spot:** Hunks consisting of `//` lines that look like real code, `_unused`-prefixed fields newly introduced, `dbg!` macros, leftover `Option<T>` fields that always end up `None`.
**Examples:** [vhost-device#216 dead code threads] · [vhost-device#668](https://github.com/rust-vmm/vhost-device/pull/668#discussion_r1802701711) · [vhost-device#965 (accidental `.codex` file from cargo nightly)](https://github.com/rust-vmm/vhost-device/pull/965#discussion_r3324232530).

### R22. Each crate has its own SPDX-licensed source files (Apache-2.0 OR BSD-3-Clause) and symlinked LICENSE files — Licensing
**Severity:** major
**Rule:** Every source file starts with the `// SPDX-License-Identifier: Apache-2.0 OR BSD-3-Clause` header (or the dual matching what the rest of the crate uses). Each crate folder has `LICENSE-APACHE` and `LICENSE-BSD-3-Clause` *symlinks* to the workspace-root files (so that `cargo package` includes them). New crates' `Cargo.toml` sets `license = "Apache-2.0 OR BSD-3-Clause"`.
**Why:** `Symlink license files into crate folders` commit; `console: fix broken symlinks` commit; "Consider changing the license to `license = "Apache-2.0 OR BSD-3-Clause"` like the other crates in the workspace".
**How to spot:** New `.rs` file without an SPDX header; a crate that uses a different license string; `LICENSE-*` shipped as a copy rather than a symlink; missing `repository`, `keywords`, and `categories` in `Cargo.toml`.
**Examples:** `Symlink license files into crate folders` commit · `console: fix broken symlinks` commit · [vhost-device#419](https://github.com/rust-vmm/vhost-device/pull/419#discussion_r1301468882).

### R23. Use existing rust-vmm crates instead of rolling your own (`vmm-sys-util`, `vm-memory`, `virtio-queue`, `virtio-bindings`) — Reuse
**Severity:** major
**Rule:** Before adding a dependency or writing infrastructure code, check whether `vmm-sys-util` (epoll, eventfd, tempfile, ioctl macros), `vm-memory` (`ByteValued`, guest memory traits), `virtio-queue` (mock vrings, descriptor chain iteration), `virtio-bindings` (kernel constants), or `vhost-user-backend` (`VhostUserDaemon`, `VringRwLock`) already provides what you need. Open an issue upstream if functionality is missing.
**Why:** "Can you use vmm-sys-util instead? We have an epoll wrapper there that is relatively safer than the `epoll` as it checks the results of unsafe functions"; recurrent referrals to `ByteValued`, virtio-queue's `MockSplitQueue`, `virtio-bindings::virtio_ids.h`. PRs open follow-up issues in `vhost-user-backend` / `vm-virtio` when the upstream gap is found.
**How to spot:** Direct `libc::epoll_*` / `nix::sys::epoll` use, hand-rolled eventfd, hand-rolled byte deserialization, duplicate constants for `VIRTIO_F_*` defined locally instead of imported from `virtio-bindings`, new tempfile/process spawning helper.
**Examples:** [vhost-device#1 epoll discussion] · `vhost-device-console: use worker's epoll for input events` commit · [vhost-device#22 virtio-queue testing thread].

## Minor

### R24. Use `pub(crate)` in binary crates, plain `pub` in libraries; ensure newly `pub` items have `///` comments — Visibility
**Severity:** minor
**Rule:** In binary-only crates (the daemons), prefer `pub(crate)` over `pub` for items not part of an actual library export; this avoids "unused-pub" lint noise. Once a crate gains a `lib.rs` (e.g. for shared use in tests or examples), `pub` items need `///` doc comments.
**Why:** Long thread between vireshk and maintainers concluding that `pub(crate)` is the safe default for binaries even though the compiler treats them similarly. "This is applicable to other pub types too. I think ideally an pub type must be documented with `///` type comment as well".
**How to spot:** A binary crate's struct fields and functions all marked `pub` (review whether `pub(crate)` would do), `pub fn` exported from a library crate without `///`.
**Examples:** [vhost-device#216](https://github.com/rust-vmm/vhost-device/pull/216#discussion_r991895670) · [vhost-device#445](https://github.com/rust-vmm/vhost-device/pull/445#discussion_r1361923065).

### R25. Imports grouped: std, then external crates, then crate-local — Style
**Severity:** minor
**Rule:** Organise imports into the three rustfmt groups (`StdExternalCrate`): std/core/alloc, then external crates alphabetised, then `crate::` / `super::` / `self::`. Use nightly `cargo +nightly fmt -- --config-file rustfmt.toml` to enforce automatically.
**Why:** "Can you also organize this in the 3 sections mentioned here: https://rust-lang.github.io/rustfmt/?version=v1.6.0#StdExternalCrate"; `Move rustfmt.toml to workspace dir` commit.
**How to spot:** A `use std::...` mixed with `use serde::...` in the same `use` block; missing nightly formatting on import re-orderings.
**Examples:** [vhost-device#445 imports thread] · `Move rustfmt.toml to workspace dir` commit.

### R26. Match the project's argument-naming and crate-naming conventions — Style
**Severity:** minor
**Rule:** New crates are named `vhost-device-<protocol>` (not `vhost-user-<protocol>`, not `vhost-device-<protocol>-daemon`). Long CLI flags use kebab-case (`--socket-path`, `--tx-buffer-size`); short flags follow the established letters where possible. Constructor methods named `from_<src>` not `create_from_<src>` for trivial conversions; reserve `new` for non-trivial construction.
**Why:** Long naming threads ("vhost-user-vsock-daemon vs vhost-user-vsock-device"), "Usually, this type of constructors/factory methods are called just `from_` instead of `create_from_`". `README: replace master with frontend` for vhost-user terminology updates.
**How to spot:** `vhost-user-foo-daemon`, snake_case CLI flag, `create_from_`/`make_` constructor, leftover `master`/`slave` terms in new code (use `frontend`/`backend`).
**Examples:** [vhost-device#370](https://github.com/rust-vmm/vhost-device/pull/370#discussion_r1238716713) · `README: replace master with frontend` commit.

### R27. Prefer `info!` (and lower) for routine messages; only `error!` for unrecoverable conditions — Logging
**Severity:** minor
**Rule:** Use `info!` for lifecycle messages (daemon start, listening on socket, accepted connection), `debug!` for per-packet diagnostics, `warn!` for recoverable anomalies, `error!` only for actual errors. The default `RUST_LOG` level should make the daemon usefully observable; if you increase the default level only for a `mock_*` feature, document why.
**Why:** Recurrent inline nits about choosing the right macro: "Is this a warning or should it be `log::error!` instead?"; "Hmm, why do we want to add such info!() in the global routines? Maybe just add them in the dummy implementation only".
**How to spot:** `error!` used for routine events, `info!` for noisy per-request logs, default RUST_LOG mismatched to the feature gating.
**Examples:** [vhost-device#313 logging defaults] · [vhost-device#506](https://github.com/rust-vmm/vhost-device/pull/506#discussion_r1374563440).

### R28. Don't add `Cargo.lock` files inside individual crate directories — Cargo
**Severity:** minor
**Rule:** The workspace has one root `Cargo.lock`. Don't commit per-crate `Cargo.lock` files. (The `vhost-device-gpu` workspace member historically needed one for musl, but that is a documented exception.)
**Why:** "There shouldn't be a crate specific Cargo.lock file"; consistent maintainer feedback. Workspace docs link in the same threads.
**How to spot:** A new `crates/foo/Cargo.lock` checked in; PR that re-introduces a crate-local lock when refactoring directory layout.
**Examples:** [vhost-device#4 Cargo.lock placement thread] · [vhost-device#313 gpio musl exception].

### R29. dependabot updates are grouped; bump dependencies with a one-commit-per-bump that explains why — Cargo
**Severity:** minor
**Rule:** Dependabot is configured to group updates (per `dependabot: enable update grouping` commit). Manual bumps for security advisories (`cargo audit`) are their own commit with the advisory link in the message. When bumping a major rust-vmm dependency (`vhost-user-backend`, `vm-memory`, `virtio-queue`), update all consumers in the same PR and note any renamed APIs in the commit body.
**Why:** `Update vhost-user-backend to 0.11 series` commit lists the API renames (`slave` → `backend`); `vhost-device-vsock: update serde_yaml dependency` shows the audit advisory inline; `Cargo.lock: Move back rustix to version 0.38.32` shows handling a yanked crate.
**How to spot:** A bump PR that doesn't update every affected crate, audit warnings in CI, mass-rename diffs done in the same commit as a behaviour change.
**Examples:** `Update vhost-user-backend to 0.11 series` commit · `dependabot: enable update grouping` commit.

### R30. Don't introduce no-op `Eq`/`Hash`/`Default` impls that obscure intent — API design
**Severity:** minor
**Rule:** Don't implement `Default` just so a struct *has* one; if there is no sensible default, don't. Avoid `unreachable!()` in match arms that are reachable in error paths; return a typed error instead. When `Eq` cannot be derived (because of nested external errors), reach for the `assert_matches` crate rather than relaxing the test.
**Why:** "This is not intended to have a default value really. It's a constructor and it may become not completely trivial in future"; `tree-wide: drop the Eq trait from Error` discussion settled on `assert_matches`.
**How to spot:** `Default` impl that delegates to `Self::new(...)` of fixed args, `unreachable!()` in command-dispatch arms, tests using `assert_eq!(Err(...), result)` that hide which variant differed.
**Examples:** [vhost-device#419](https://github.com/rust-vmm/vhost-device/pull/419#discussion_r1306566945) · `tree-wide: drop the Eq trait from Error` commit.

### R31. Prefer iterator chains and short closures, avoid early variable declaration C-style — Style
**Severity:** minor
**Rule:** Declare let-bindings where they are first used, not at the top of the function. Prefer `iter().map(...).collect()` over manual `for`+`push` when allocating a fresh `Vec`. Drop redundant `return` at the end of function bodies.
**Why:** "We don't need to define variables at the beginning of the function. They can be initialized later on"; "using return here instead cargo clippy says is an unneeded statement"; "Just chaining the iterators and collecting them into the vector would probably be faster since the correctly sized allocation could be done from the start".
**How to spot:** A C-style function with all `let mut` at the top; explicit `return expr;` as the last statement; loops that push into a pre-allocated vector when `collect` would do.
**Examples:** [vhost-device#1 C-like function thread] · [nit comments scattered across PRs].

### R32. New device CLIs must accept a pre-opened socket FD alongside `--socket-path` — API design / CLI convention
**Severity:** major
**Rule:** New backend CLIs should accept an already-open Unix socket file descriptor via `--fd <N>` (or the crate-local equivalent, matching sibling crates) as an alternative to `--socket-path`. The management layer that spawns the daemon often creates the socket itself and does not want to race daemon-side socket creation.
**Why:** epilys: "We are starting to add the ability to pass an already opened file descriptor for the socket via CLI in other crates (not all yet). We should also do this here." — a tree-wide convention being rolled out; useful for management layers that don't want to wait for socket creation.
**How to spot:** A new `vhost-device-*` daemon whose `Args` accepts only `--socket-path`; a CLI that unconditionally calls `UnixListener::bind` on startup without a `--fd` short-circuit.
**Examples:** [vhost-device#944](https://github.com/rust-vmm/vhost-device/pull/944#discussion_r3504207885).

## Non-actionable (excluded)

About 2,300 entries — predominantly `conversation`, `description`, `summary`, status replies, "LGTM!", "done", thanks notes, rebase coordination, and CI-pass/build-failure pings — were treated as non-actionable because they do not describe a transferable code pattern (e.g. "Resolved by Manos's clippy patch", "Please rebase your work over main"). They are still useful as recurrence signal for which maintainers gate-keep which areas, and that signal is folded into the severity assignments above. PR descriptions and review summaries were skimmed for design context but not turned into individual rules.
