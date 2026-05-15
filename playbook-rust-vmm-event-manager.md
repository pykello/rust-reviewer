# rust-vmm/event-manager Reviewer Playbook

_Generated from 629 entries (261 inline / 101 conversation / 19 summary / 60 description / 108 commit / 29 issue_body / 51 issue_comment) by ~20 contributors. Top voices: andreeaflorescu (231), alexandruag (106), jiangliu (79), alxiord (36), roypat (21), JonathanWoollett-Light (19), acatangiu (19). Last updated: 2026-05-15._

## How to use this playbook
Walk every rule against the diff. Cite the rule number (e.g. R7) and link
to an example from this repo when flagging an issue. event-manager is a small
epoll-based crate; reviewers reliably push back on anything that leaks epoll
internals across the public surface, mishandles fd lifetimes, or breaks the
generic `EventManager<S>` shape.

## Blocker

### R1. Translate transient epoll errors (EINTR) inside `run`/`run_with_timeout` instead of returning them — Error handling
**Severity:** blocker
**Rule:** Calls into `epoll_wait` (and any other syscall wrapper used in the run loop) MUST treat `EINTR` as a non-error early return. Don't propagate it as `Error::Epoll(io::Error)` to the caller.
**Why:** EINTR is a normal kernel behavior on signal delivery; forcing every consumer (Firecracker and friends) to re-implement the same handling is a recurring source of bugs. This is repeatedly fixed in this repo.
**How to spot:** `epoll.wait(...).map_err(Error::Epoll)?` or `match` arms over `io::Error` that don't filter `raw_os_error() == Some(libc::EINTR)`. Doc comments that don't mention "may return early due to EINTR" on `run`/`run_with_timeout`.
**Examples:** [event-manager#11](https://github.com/rust-vmm/event-manager/pull/11#discussion_r418259741), [event-manager#8](https://github.com/rust-vmm/event-manager/issues/8), commit "do not return error on EINTR on run".

### R2. Never close the same `RawFd` twice — fd lifetime / soundness
**Severity:** blocker
**Rule:** Tests and helpers that synthesize a subscriber from an existing fd MUST NOT result in two owners both calling `close(2)` on the same descriptor. Wrap with `into_raw_fd`/`ManuallyDrop`, or share via `dup`.
**Why:** Double-close is undefined behavior; in this repo it caused intermittent test failures because a re-issued fd from the kernel was then operated on by an unrelated test, with one of the two owners later closing it out from under everyone. This is one of the rare unsafety bugs in the crate's history.
**How to spot:** `unsafe { File::from_raw_fd(other.as_raw_fd()) }`, `EventFd::from_raw_fd`-style constructions where both source and clone are still alive and will drop. Tests called `test_add_invalid_subscriber`-style that "create a duplicate subscriber".
**Examples:** commit "tests/manager: fixed intermittent failures" (2c112b1).

### R3. Re-use of a closed/removed fd's number must not misfire callbacks — Concurrency / event dispatch
**Severity:** blocker
**Rule:** When a subscriber `remove`s an fd and a new `EventFd` is added inside the same dispatch window, no stale ready event for the old number may dispatch to the new subscriber. Always purge ready-events for an fd at the moment it leaves the interest set, and dispatch the endpoint event last.
**Why:** The kernel always reuses the lowest free fd, so an unrelated subscriber can silently receive another's event. This race was discovered and fixed; reviewers (jiangliu, KarthikNedunchezhiyan, alexandruag) keep this as a load-bearing invariant.
**How to spot:** New code in `dispatch_events` / `EventOps::remove` paths that doesn't filter `ready_events` against the live `fd_dispatch` map, or that processes endpoint/control events in the same loop as subscriber events.
**Examples:** [event-manager#41](https://github.com/rust-vmm/event-manager/issues/41), [event-manager#43](https://github.com/rust-vmm/event-manager/pull/40#pullrequestreview-477357739), commit `752503b`.

### R4. Don't panic on a runtime "fd has no subscriber" condition — Error handling
**Severity:** blocker
**Rule:** `dispatch_events` and friends must surface "received event on fd not owned by a subscriber" as an `Err` containing the offending events, NOT `panic!`/`expect`. The user is not forced to handle `RHUP`, so this path is reachable from safe code.
**Why:** Maintainers explicitly rejected `panic!("Received event on fd from subscriber that does not exist")` because library users can legitimately drop an fd without acting on RHUP first.
**How to spot:** `.expect("...subscriber that does not exist")`, `panic!` inside the dispatch loop, `unwrap()` on `epoll_context.subscriber_id(fd)`.
**Examples:** [event-manager#35](https://github.com/rust-vmm/event-manager/pull/35#discussion_r468388454), [event-manager#35](https://github.com/rust-vmm/event-manager/pull/35#discussion_r468799208).

### R5. Reject out-of-range `ready_events_capacity` before it reaches the kernel — Input validation
**Severity:** blocker
**Rule:** `EventManager::new_with_capacity(n)` must validate `n` against `MAX_READY_EVENTS_CAPACITY` in `usize` space (the kernel's `INT_MAX / sizeof(epoll_event)` bound) and return `Error::InvalidCapacity` — not panic in the epoll wrapper.
**Why:** Casting `usize` to `i32` without a check makes `usize::MAX` panic inside `epoll.rs`; the public API must be panic-free for any user input.
**How to spot:** `n as i32` on user-supplied capacity without a prior bounds check. Comparing `usize` against an `i32` constant.
**Examples:** [event-manager#51](https://github.com/rust-vmm/event-manager/pull/51#discussion_r509077125), [event-manager#52](https://github.com/rust-vmm/event-manager/issues/52).

### R6. Keep the `EventManager<S: MutEventSubscriber>` generic surface — API design
**Severity:** blocker
**Rule:** Don't replace the generic parameter `S` with a hardcoded `Arc<Mutex<dyn EventSubscriber>>` (or any other concrete container). Single-threaded users must keep paying zero abstraction cost.
**Why:** Repeatedly defended by andreeaflorescu and alexandruag against proposals to inline `Arc<Mutex<>>`. The generic is the crate's main value proposition; `.lock().unwrap()` everywhere is both slower and a worse ergonomic story for VMMs that don't share subscribers across threads.
**How to spot:** PRs that delete the `<T>`/`<S>` on `EventManager`, or that change a method signature from `T: MutEventSubscriber` to `Arc<Mutex<dyn ...>>`. Removing the `impl` blocks for `Box<T>`, `Rc<RefCell<T>>`, `Arc<Mutex<T>>` wrappers.
**Examples:** [event-manager#2](https://github.com/rust-vmm/event-manager/pull/2#discussion_r402302951), [event-manager#2](https://github.com/rust-vmm/event-manager/pull/2#discussion_r402019107), [event-manager#28](https://github.com/rust-vmm/event-manager/pull/28#discussion_r451489250).

### R7. Don't add `Send`/`Sync` bounds to `EventSubscriber`/`MutEventSubscriber` traits themselves — API design
**Severity:** blocker
**Rule:** Thread-safety bounds belong on the `EventManager<S>` type parameter (`S: ... + Send`), not on the subscriber traits. Adding `Send` to the trait forces all single-threaded users to pay.
**Why:** Same rationale as R6 — `Send` on the trait would break single-threaded users who legitimately use `Rc<RefCell<dyn EventSubscriber>>`. The crate intentionally supports both threading models.
**How to spot:** `pub trait EventSubscriber: Send` or `pub trait MutEventSubscriber: Send + Sync`. New `+ Send` bounds inside `lib.rs` trait definitions.
**Examples:** [event-manager#2](https://github.com/rust-vmm/event-manager/pull/2#discussion_r376748752), [event-manager#2](https://github.com/rust-vmm/event-manager/pull/2#discussion_r404693126).

## Major

### R8. `Error::Display` must surface the inner OS error / source — Error handling
**Severity:** major
**Rule:** `Display` for `Error` should print the contained `io::Error` (e.g. `write!(f, "failed to manage epoll fd: {}", inner)`), not hide it behind a static string. `source()` should also point to the inner error.
**Why:** EPOLL_CREATE returns EINVAL/EMFILE/ENOMEM; without surfacing the inner error users can't troubleshoot. Repeatedly fixed (commit "Don't hide underlying errors", PR 102 changelog mentions it).
**How to spot:** `Display` arms that drop `_e`/`err` from the inner variant, or that hardcode a message without `{}`-substituting the source.
**Examples:** [event-manager#28](https://github.com/rust-vmm/event-manager/pull/28#discussion_r454858367), commit 1768663 ("Don't hide underlying errors").

### R9. Use exhaustive `match` arms over `Error` variants, no wildcard `_` — Error handling
**Severity:** major
**Rule:** In `Display::fmt` and `Error::source`, enumerate every variant explicitly. No `_ => ...` catch-all.
**Why:** A wildcard silently swallows new variants — when `Error` grows, the formatter/source no longer reflects reality. Maintainers prefer the compiler to flag the gap.
**How to spot:** `_ => None,` or `_ => write!(...)` at the bottom of an `Error` match.
**Examples:** [event-manager#28](https://github.com/rust-vmm/event-manager/pull/28#discussion_r453912674).

### R10. No trailing punctuation in `Display` messages — Error handling
**Severity:** major
**Rule:** Error messages emitted by `Display::fmt` for the crate's `Error` enum should not end with `.` (or `!`), so they compose cleanly into "context: error" chains.
**Why:** Stated convention in this repo; matters because callers prefix their own context.
**How to spot:** `write!(f, "event_manager: failed to ... .")` — trailing dot.
**Examples:** [event-manager#28](https://github.com/rust-vmm/event-manager/pull/28#discussion_r455359793).

### R11. `Box<dyn EventSubscriber>` impls go through `EventSubscriber`, not `MutEventSubscriber` — API design
**Severity:** major
**Rule:** When adding blanket impls for smart-pointer wrappers, implement `EventSubscriber` for `Box<T>`/`Arc<T>` etc., and let the existing `impl<T: EventSubscriber + ?Sized> MutEventSubscriber for T` blanket carry it. Don't duplicate impls for every `+ Send`/`+ Sync` combination.
**Why:** Implementing `MutEventSubscriber` directly for `Box<dyn ...>` collides with the blanket impl (E0119); writing a separate impl per marker-trait combo is boilerplate-heavy and was rejected. Pattern is non-obvious enough that it has bitten the same contributors twice.
**How to spot:** Four near-identical `impl MutEventSubscriber for Box<dyn MutEventSubscriber + ...>` blocks for each Send/Sync combination. New `impl<T: MutEventSubscriber + ?Sized> MutEventSubscriber for Box<T>` that triggers E0119.
**Examples:** [event-manager#28](https://github.com/rust-vmm/event-manager/pull/28#discussion_r451430651), [event-manager#28](https://github.com/rust-vmm/event-manager/pull/28#discussion_r452264225), [event-manager#28](https://github.com/rust-vmm/event-manager/pull/28#discussion_r452680680).

### R12. Don't leak `EpollContext` / raw `EpollEvent` across the public API — API design
**Severity:** major
**Rule:** Keep `EpollContext` `pub(crate)`. Subscribers interact with the manager via `EventOps`/`Events`, not `EpollEvent` directly. The `Events` wrapper exists so users can stash a 32-bit token alongside the fd safely.
**Why:** "Context" is meaningless at the interface; using `EpollEvent` directly forces users to do bit-shifting on `epoll_data` and reintroduces bugs we've already fixed. Reviewers explicitly want the abstraction layer.
**How to spot:** New `pub use ... EpollContext`, `pub fn ...(ev: EpollEvent)` on a trait, or removal of the `Events` wrapper in favor of `EpollEvent`.
**Examples:** [event-manager#2](https://github.com/rust-vmm/event-manager/pull/2#discussion_r402779244), [event-manager#2](https://github.com/rust-vmm/event-manager/pull/2#discussion_r404706402), [event-manager#2](https://github.com/rust-vmm/event-manager/pull/2#discussion_r403964014).

### R13. `unwrap`-only helpers must say so in the name — API design / soundness
**Severity:** major
**Rule:** Internal accessors that `unwrap()` without checking preconditions MUST be named `*_unchecked` (e.g. `get_mut_unchecked`). Code that calls them must justify the precondition in a comment immediately above.
**Why:** Naming is the only signal that the caller is responsible for validity; missing `_unchecked` suffix has caused reviewers to flag PRs and propose name changes.
**How to spot:** `pub(crate) fn get_mut(...) -> &mut T` whose body unconditionally calls `.unwrap()`/`.expect()`. Callsites without a preceding `// safe: we checked subscriber_id in ...` comment.
**Examples:** [event-manager#2](https://github.com/rust-vmm/event-manager/pull/2#discussion_r389664695).

### R14. Don't drop the event-count return from `run`/`run_with_timeout` — API design
**Severity:** major
**Rule:** `run` and `run_with_timeout` return `Result<usize>` (number of events handled). Don't change them to `Result<()>`.
**Why:** Downstream consumers (Firecracker tests, IO thread priority tuning in Dragonball) depend on the count. Reviewers (acatangiu, jiangliu) blocked an earlier attempt to drop it.
**How to spot:** Signature changes from `Result<usize>` to `Result<()>` on `run`/`run_with_timeout`. Internal `event_count` discarded with `let _ = ...`.
**Examples:** [event-manager#11](https://github.com/rust-vmm/event-manager/pull/11#discussion_r419322108), [event-manager#11](https://github.com/rust-vmm/event-manager/pull/11#discussion_r419960189).

### R15. Subscribers must be explicitly removed before they're dropped externally — Lifecycle
**Severity:** major
**Rule:** Documentation and examples should make it clear that `remove_subscriber` is required when the owner of an fd outlives its registration. Just dropping the `EventManager` is not always equivalent.
**Why:** `remove` also removes fds from the kernel epoll set, not just from internal maps. Repeatedly emphasized by andreeaflorescu in code review.
**How to spot:** Examples / new tests that drop a subscriber without calling `remove_subscriber`, especially with long-lived `EventManager`s. Docs that say "no explicit cleanup needed".
**Examples:** [event-manager#26](https://github.com/rust-vmm/event-manager/pull/26#discussion_r450234147), [event-manager#26](https://github.com/rust-vmm/event-manager/pull/26#discussion_r450237029).

### R16. `init` on `MutEventSubscriber` takes `&mut self`, not `&self` — API design
**Severity:** major
**Rule:** For `MutEventSubscriber`, `init(&mut self, ops: &mut EventOps)` — symmetric with `process`. Don't add a separate `&self`-taking variant.
**Why:** Most subscribers need to mutate state during init (e.g. cache the SubscriberId). Inconsistency with `process` is friction.
**How to spot:** `fn init(&self, ops: &mut EventOps)` on a `MutEventSubscriber` impl. New trait variants that split `init` from `process` over mutability.
**Examples:** [event-manager#2](https://github.com/rust-vmm/event-manager/pull/2#discussion_r402620143).

### R17. Re-exports from `vmm-sys-util` document what the type *is*, not where it came from — Documentation
**Severity:** major
**Rule:** When `pub use vmm_sys_util::epoll::EventSet`, the doc comment must describe `EventSet` itself ("A set of `EPOLL*` event flags ..."), not say "Re-export of `EventSet` from `vmm_sys_util::epoll`".
**Why:** That string is the rendered crate docs. Saying it's a re-export adds nothing — the source already shows that.
**How to spot:** `/// Reexport <X> from <crate>::<mod>.` above a `pub use`. New `pub use` without any docstring at all.
**Examples:** [event-manager#27](https://github.com/rust-vmm/event-manager/pull/27#discussion_r450736805).

### R18. Use caret (`^x.y.z`) version requirements in `Cargo.toml`, not pinned/loose — Cargo / dependency hygiene
**Severity:** major
**Rule:** Dependencies in `Cargo.toml` use caret requirements so the main branch keeps building when transitive crates publish; widen rather than bump for patch releases.
**Why:** Stated rust-vmm-wide policy (PR 102 added the caret-deps section to the changelog; PR 134 review insisted that a patch release widen `vmm-sys-util` to `">=0.12.1,<=0.14.0"` rather than bump it).
**How to spot:** `version = "=0.12.1"`, `version = "0.12"` without caret intent. Patch-release PRs that bump rather than widen the lower/upper bound.
**Examples:** [event-manager#134](https://github.com/rust-vmm/event-manager/pull/134#discussion_r2115876958), [event-manager#134 summary](https://github.com/rust-vmm/event-manager/pull/134#pullrequestreview-2881277986), commit 2e48eb7 ("use caret dependencies").

### R19. Test-only dependency bumps don't belong in the user-facing CHANGELOG — Project hygiene
**Severity:** major
**Rule:** Don't list `criterion`/`bench`/test-only deps in `CHANGELOG.md`. The changelog is for library consumers.
**Why:** Roypat enforces this consistently across rust-vmm.
**How to spot:** A CHANGELOG entry whose underlying diff is bench/test-only (criterion, vmm-sys-util test feature).
**Examples:** [event-manager#134](https://github.com/rust-vmm/event-manager/pull/134#discussion_r2116103393).

### R20. `coverage_config_<arch>.json` uses regex syntax for `exclude_path` — CI
**Severity:** major
**Rule:** New rust-vmm-ci ingests `exclude_path` as a regex (`tests|benches|utilities`), not a comma-separated list.
**Why:** A comma-separated value silently disables exclusions on the new container, which then trips coverage.
**How to spot:** `"exclude_path": "tests/,benches/,utilities/"` in a coverage config touched by the PR.
**Examples:** [event-manager#118](https://github.com/rust-vmm/event-manager/pull/118#discussion_r1410948211).

### R21. Update `coverage_score` together with code changes — CI
**Severity:** major
**Rule:** When a PR raises or lowers coverage, update `coverage_config_x86_64.json` (and aarch64) in the same PR, with the new score in the commit message.
**Why:** CI fails otherwise and the contributor gets pulled into a second cycle.
**How to spot:** PR with source diff but no `coverage_config_*.json` change, or vice-versa with mismatched numbers.
**Examples:** [event-manager#120 (CI comment)](https://github.com/rust-vmm/event-manager/pull/120#issuecomment-1810372213).

### R22. `#![deny(missing_docs)]` and `#![deny(missing_debug_implementations)]` are baseline — Lints
**Severity:** major
**Rule:** Every new public type / variant must have rustdoc. Every new `pub` struct/enum needs a `Debug` impl (free-derived is fine).
**Why:** Both lints are denied at crate level on purpose, after multiple PRs had to retrofit them.
**How to spot:** New `pub struct Foo { ... }` without `#[derive(Debug, ...)]`. New public items without `///` docs.
**Examples:** [event-manager#120](https://github.com/rust-vmm/event-manager/pull/120#issuecomment-1810269776), commit 54e10b7 ("derive Debug for multiple types").

### R23. Feature-gate `cfg_attr(docsrs, doc(cfg(feature = "...")))` on feature-gated public items — Documentation
**Severity:** major
**Rule:** Items behind `#[cfg(feature = "remote_endpoint")]` (and other features) need a matching `#[cfg_attr(docsrs, doc(cfg(feature = "remote_endpoint")))]`, and `Cargo.toml` should set `[package.metadata.docs.rs] all-features = true` with `rustdoc-args = ["--cfg", "docsrs"]`.
**Why:** docs.rs only renders feature-gated items correctly when both pieces are in place. JonathanWoollett-Light maintained this pattern across rust-vmm.
**How to spot:** A new `#[cfg(feature = "...")]` on a `pub` item with no matching `doc(cfg(...))`.
**Examples:** [event-manager#119](https://github.com/rust-vmm/event-manager/pull/119#pullrequestreview-1720133426).

### R24. Test helpers live in `tests/<name>/mod.rs`, not `tests/<name>.rs` — Testing
**Severity:** major
**Rule:** Shared test scaffolding (`common`) must be a `mod.rs` directory module so that `cargo test` doesn't compile it as its own integration test binary.
**Why:** Otherwise every helper function looks like a test and `#[allow(dead_code)]` hacks are needed.
**How to spot:** `tests/common.rs` containing helpers but no `#[test]`; PRs adding `#![allow(dead_code)]` to a `tests/` file with a comment about clippy complaining.
**Examples:** [event-manager#26](https://github.com/rust-vmm/event-manager/pull/26#pullrequestreview-437257671), [event-manager#26](https://github.com/rust-vmm/event-manager/pull/26#discussion_r444021650).

### R25. Add a regression test alongside any fix — Testing
**Severity:** major
**Rule:** Any fix to a dispatch/registration race, panic, or off-by-one must come with a test that fails without the fix. Use `UnixStream`, `EventFd`, and `CounterSubscriberWithData`-style helpers from `utilities`.
**Why:** Repeatedly requested across PRs (jiangliu in #41/#43, andreeaflorescu in #35).
**How to spot:** Bugfix PRs with no new `#[test]` and no new `utilities` subscriber.
**Examples:** commit 1ddb1c9 ("add negative test for EventSet errors"), [event-manager#41](https://github.com/rust-vmm/event-manager/issues/41#issuecomment-683656429).

### R26. `expect` / `unwrap` error messages must describe the actual error path — Diagnostics
**Severity:** major
**Rule:** Don't paste the same `.expect("Cannot register event.")` after a `remove` call.
**Why:** Misleading messages waste debugging time. Caught multiple times by andreeaflorescu.
**How to spot:** Copy-pasted `expect` strings whose verb doesn't match the operation (`remove` followed by `"Cannot register"` or vice versa).
**Examples:** [event-manager#43](https://github.com/rust-vmm/event-manager/pull/43#discussion_r481857470).

### R27. Verify error-returning calls with explicit `assert_eq!(..., Err(Variant))` not just `.is_err()` — Testing
**Severity:** major
**Rule:** Test assertions against `Result<_, Error>` should match against the specific variant (`assert_eq!(x, Err(Error::InvalidId))`), not `assert!(x.is_err())`.
**Why:** Otherwise the test passes for the wrong reason. Why we derive `Eq, PartialEq` on `Error`.
**How to spot:** New tests using `is_err()`/`is_ok()` when the variant is checkable.
**Examples:** [event-manager#69](https://github.com/rust-vmm/event-manager/pull/69#discussion_r1168310485), [event-manager#101](https://github.com/rust-vmm/event-manager/pull/101#discussion_r1020246273).

## Minor

### R28. Constants live in the scope where they're used — Style
**Severity:** minor
**Rule:** Things like `DEFAULT_READY_EVENTS_CAPACITY` belong inside `impl<S: MutEventSubscriber> EventManager<S>` as an associated `const`, not at module top level.
**Why:** Scoping makes intent obvious; was specifically called out.
**How to spot:** Module-level `const FOO_FOR_EVENT_MANAGER: ... = ...`.
**Examples:** [event-manager#38](https://github.com/rust-vmm/event-manager/pull/38#discussion_r475482277).

### R29. Commit messages explain *why* and call out behavioral diffs — Commit hygiene
**Severity:** minor
**Rule:** Each commit needs a `Signed-off-by:`. Commit messages must mention any new derive, public-API rename, or coverage delta that will affect the changelog.
**Why:** Pattern is mechanical across rust-vmm; reviewers fish changelog entries out of commit bodies.
**How to spot:** Commits that derive a new trait (`Eq`, `Debug`) or rename a public type without saying so in the message.
**Examples:** [event-manager#101](https://github.com/rust-vmm/event-manager/pull/101#discussion_r1020246273).

### R30. Rust suggestion blocks for trivial wording fixes — Style
**Severity:** minor
**Rule:** Accept ```suggestion``` blocks for grammar, formatting, and comment wording; don't push back on typo-class nits.
**Why:** Dominant pattern in this corpus — reviewers use the GitHub suggestion UI extensively and contributors accept silently.
**How to spot:** Pushing back on a grammar/wording nit.
**Examples:** [event-manager#21](https://github.com/rust-vmm/event-manager/pull/21#discussion_r429935131), [event-manager#26](https://github.com/rust-vmm/event-manager/pull/26#discussion_r450648295), many others.

### R31. Don't use `bool as u64` for assertions — Style
**Severity:** minor
**Rule:** Prefer `if cond { assert_eq!(x, 1) } else { assert_eq!(x, 0) }` over `assert_eq!(x, cond as u64)`.
**Why:** Stated preference; the boolean cast is hard to read.
**How to spot:** `assert_eq!(counters[i], <bool expr> as u64)`.
**Examples:** [event-manager#26](https://github.com/rust-vmm/event-manager/pull/26#discussion_r444011130).

### R32. Match `EventSet` with `contains()`, not equality — Correctness
**Severity:** minor
**Rule:** `events.event_set() == EventSet::IN` is wrong if HUP/ERROR can be combined with IN. Use `events.event_set().contains(EventSet::IN)` and order the branches so error/hangup fire even when paired with IN.
**Why:** epoll can deliver combined event sets; equality silently ignores combined cases.
**How to spot:** `match` arms against `EventSet::IN`/`EventSet::ERROR` using `==` rather than `.contains()`.
**Examples:** [event-manager#26](https://github.com/rust-vmm/event-manager/pull/26#discussion_r444028086).

### R33. Variable names describe role, not ordinal — Style
**Severity:** minor
**Rule:** Prefer `subscriber_clone`/`counter_subscriber_2_handle` to `subscriber2`/`x2`.
**Why:** Trivial readability nit but applied consistently.
**How to spot:** `let foo2 = foo.clone();`.
**Examples:** [event-manager#35](https://github.com/rust-vmm/event-manager/pull/35#discussion_r468382167).

### R34. Add blank line before `# Arguments` / before code blocks in rustdoc — Style
**Severity:** minor
**Rule:** Rustdoc sections (`# Arguments`, `# Errors`, fenced code blocks) need a blank line before and after.
**Why:** Renders correctly only with the blank lines.
**How to spot:** Doc lines like `* foo bar\n# Arguments` without separation.
**Examples:** [event-manager#38](https://github.com/rust-vmm/event-manager/pull/38#discussion_r475481110), [event-manager#31](https://github.com/rust-vmm/event-manager/pull/31#discussion_r466944686).

### R35. CHANGELOG headings follow the rust-vmm-wide format — Project hygiene
**Severity:** minor
**Rule:** `## Upcoming` (not "Upcoming version"), with `### Changed / ### Added / ### Fixed / ### Removed` sub-sections kept in that order, matching sibling rust-vmm crates.
**Why:** Consistency across the org.
**How to spot:** PRs renaming the heading away from this layout, or omitting required subsections.
**Examples:** [event-manager#122](https://github.com/rust-vmm/event-manager/pull/122#discussion_r1439580019).

### R36. Use `#![doc(hidden)]` for test-only modules instead of inventing new docs.rs gymnastics — Documentation
**Severity:** minor
**Rule:** `utilities`/`test_utilities` and similar internal-but-pub modules should be hidden from rustdoc via `#![doc(hidden)]`, not excluded ad-hoc via feature flags in `docs.rs` metadata.
**Why:** Simpler and consistent.
**How to spot:** PRs adding `package.metadata.docs.rs` exclusions for a module that could just be `#[doc(hidden)]`.
**Examples:** [event-manager#119](https://github.com/rust-vmm/event-manager/pull/119#issuecomment-1803640231).

### R37. Bench code is for measuring the event manager, not the subscriber — Performance
**Severity:** minor
**Rule:** New criterion benches should isolate the cost of `event_manager.run()`. Use the simplest subscriber type for the headline numbers; only add `Arc<Mutex<_>>`/`dyn` variants as explicit comparison cases with comments explaining the axis being measured.
**Why:** Otherwise the noise of subscriber synchronization masks regressions in the manager itself.
**How to spot:** New `bench_function` whose body wraps subscribers in `Arc<Mutex<_>>` without a comment explaining why.
**Examples:** [event-manager#31](https://github.com/rust-vmm/event-manager/pull/31#discussion_r464610303), [event-manager#31](https://github.com/rust-vmm/event-manager/pull/31#discussion_r466296494).

## Non-actionable (excluded)

~150 entries are conversation/non-actionable: short LGTM/approvals (`"LGTM"`, `"Looks good!"`, `"done"`, `"Done"`, `"Sounds good."`, `"@dependabot rebase"`), thanks/apology lines, scheduling chatter ("will start Monday China time"), back-and-forth on which PR to merge first, milestone/publish bookkeeping ("Published: https://crates.io/crates/event-manager"), CI-unblocking pings ("will get unblocked by rust-vmm-ci#203"), and external-user help requests in issues (e.g. issue #73 "I'm having trouble running the example"). These don't surface a reviewable code pattern.

A further ~25 entries are deep design dialogues that landed in the codebase (the `EventOps` rename from `ControlOps`, `Box<T>` blanket-impl saga, `u128` vs `u64` for `SubscriberId`, `LocalEndpoint` proposal that was deferred) — interesting historical context but already encoded as R6/R11/R12/R16 above.

### Caveats
- This is a small, mature crate (~10 active contributors, 629 corpus entries spread across 5 years). Rule recurrence is thinner than for Firecracker or vm-virtio.
- Most "blocker" rules come from one or two specific incidents (the EINTR fix, the fd-reuse race, the double-close in tests). They are blockers because correctness is at stake, not because of high recurrence.
- The codebase is feature-gated (`remote_endpoint`, `test_utilities`); review checks for `#[cfg]` consistency are over-represented relative to logic checks.
- No `unsafe` blocks of consequence appear in the corpus — the crate stays in safe Rust by leaning on `vmm-sys-util` and `nix`/`libc` wrappers.
