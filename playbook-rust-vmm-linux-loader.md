# rust-vmm/linux-loader Reviewer Playbook

_Generated from 1,300 entries (501 inline / 266 conversation / 64 summary / 113 description / 230 commit / 44 issue_body / 82 issue_comment) by 69 contributors. Last updated: 2026-07-09._

`linux-loader` parses and loads Linux kernel images (ELF/vmlinux, bzImage, ARM64/RISC-V PE/Image) into guest memory and stages boot parameters (Linux boot protocol, PVH `hvm_start_info`, FDT, e820, cmdline) for VMMs. Inputs are **untrusted kernel binaries** and **user-supplied command lines**, so every parse, arithmetic, and copy must be defensive. The recurring maintainer voices are `andreeaflorescu`, `alxiord`, `roypat`, `rbradford`, `sameo`, `bonzini`, `jiangliu`, `lauralt`.

## How to use this playbook
Walk every rule against the diff. Cite the rule number (e.g. R7) and link to an example from this repo when flagging an issue.

## Blocker

### R1. Treat kernel images and ELF/PE headers as untrusted — never trust offsets, sizes, or alignment fields — Memory safety
**Severity:** blocker
**Rule:** Any field read from a kernel image (`p_offset`, `p_filesz`, `p_align`, `n_namesz`, `n_descsz`, `code32_start`, PE `text_offset`, etc.) must be range-checked before use and combined only via `checked_add`/`checked_mul`/`checked_sub` (returning `Error::TooLarge`/`Error::Overflow`), never raw `+`/`*`/`as usize`.
**Why:** Two CVE-class fixes landed in this repo for malformed ELF inputs: a panic in `align_up` caused by unaligned `n_namesz`/`n_descsz`, and an infinite-hang from unchecked arithmetic in the ELF-note loop. A malformed image must produce a typed `Err`, not a panic, hang, OOM, or oversized read.
**How to spot:** Reading a field from a parsed header (`Elf64_Phdr`, `boot_params`, `setup_header`, `hvm_start_info`, PE `arm64_image_header`) and using it directly in `seek`, `read_exact`, slice indexing, `align_up`, or pointer arithmetic without a bounds check; `usize` casts of file offsets; `+ 1` on a length without `checked_add`.
**Examples:** linux-loader#? — `fix panic condition in align_up function`; `fix potential hang condition in Elf::load`; [linux-loader#125](https://github.com/rust-vmm/linux-loader/pull/125) (`Avoid reading beyond file end`, requires `read_exact`).

### R2. Use `Read::read_exact` (not `read`) for every header/segment read, and `seek` only within a validated range — Memory safety
**Severity:** blocker
**Rule:** Every read of a header, note, descriptor, segment, or boot-param struct must be `read_exact` (or `read_exact_volatile_from` on `Bytes`) so short reads error out. Seeks that depend on header-supplied offsets must first verify the target lies inside the file.
**Why:** PR #125 fixed a class of bugs where `read` returned short and the parser silently used uninitialised/zeroed bytes; the offset fields in an ELF header can point past EOF.
**How to spot:** `kernel_image.read(&mut buf)` without checking the returned count; `seek(SeekFrom::Start(field as u64))` where `field` came from the file with no `len`/`metadata` check beforehand.
**Examples:** [linux-loader#125](https://github.com/rust-vmm/linux-loader/pull/125); commit `fix: import Bytes trait` (use the `Bytes` trait's `read_exact_volatile_from`).

### R3. The kernel command line must be null-terminated when written to guest memory — Correctness
**Severity:** blocker
**Rule:** `load_cmdline` and any path that writes the cmdline to guest memory must emit a NUL byte; the public API for retrieving the cmdline must return a `CString` (`as_cstring`) — never a bare `&str` — when null termination matters.
**Why:** v0.4.0/v0.5.0 were yanked because PR #72 changed the cmdline API to return a plain Rust string; without a guaranteed terminator the kernel could read past the intended cmdline (it "worked" only because guest memory is usually zeroed). Maintainers fixed this by adding `as_cstring` and added a regression test that asserts null termination.
**How to spot:** A new accessor named `as_str`/`as_string`/`Display` used by `load_cmdline`; cmdline capacity math that does not reserve one byte for `\0`; missing test that explicitly asserts the trailing `\0`.
**Examples:** Commit `Changing as_str into as_cstring`; [linux-loader#119](https://github.com/rust-vmm/linux-loader/pull/119) (release that yanked 0.4/0.5).

### R4. Validate every command line parameter; never `assert!`/`unwrap`/`panic` on user input — Error handling
**Severity:** blocker
**Rule:** `Cmdline::insert`/`try_from` must validate ASCII, whitespace rules, quoting, and capacity, and return `Result`. Library code may use `assert!` only for true programmer invariants, never for malformed user data. `TryFrom` implementations must propagate errors rather than `unwrap`.
**Why:** Kernel parameter values can legitimately contain spaces inside double quotes and `=` characters; PR "Fixing kernel commandline parameter validation" tightened the parser to match the Linux kernel. Maintainers repeatedly pushed back on `assert!` and `unwrap` in `TryFrom`.
**How to spot:** `.unwrap()` inside `TryFrom` / `insert_*`; `assert!(cond)` validating a user-supplied length or character; `Err(())` instead of a specific `Cmdline::Error` variant.
**Examples:** "Don't `unwrap` in a `TryFrom`, propagate the error instead."; "Generally speaking we should never use asserts in library code for invalid input."; commit `Fixing kernel commandline parameter validation`.

### R5. Never dereference a reference to a packed-struct field; copy first or use `addr_of!` + `read_unaligned` — Memory safety
**Severity:** blocker
**Rule:** When touching fields of `#[repr(packed)]`/`#[repr(C, packed)]` types (`boot_params`, `screen_info`, `setup_header`), bind the field by value (`let x = s.field;`) or use `std::ptr::addr_of!(s.field).read_unaligned()`. References to packed fields are UB and are now a hard error.
**Why:** PR #127 ("Remove access to unaligned refs from bzImage tests") and issue #130 documented 121 future-incompat warnings; rustc 1.69 turned them into errors. Don't reintroduce the pattern.
**How to spot:** `&packed.field`, `assert_eq!(packed.field, _)` where `packed` is `#[repr(packed)]`, or `.field` used in a method call (auto-ref); `format!("{}", packed.field)` (the macro takes by ref).
**Examples:** [linux-loader#127](https://github.com/rust-vmm/linux-loader/pull/127); [linux-loader#130](https://github.com/rust-vmm/linux-loader/issues/130).

### R6. `unsafe` blocks must have a `// SAFETY:` comment; tests get a module-level `#[allow]` — Memory safety
**Severity:** blocker
**Rule:** Every `unsafe { ... }` outside of test modules needs an immediately preceding `// SAFETY:` comment explaining the invariants. Test modules may use `#![allow(clippy::undocumented_unsafe_blocks)]` at module top. The CI runs `clippy -D clippy::undocumented_unsafe_blocks`.
**Why:** Commit `Clear clippy's undocumented_unsafe_blocks warnings` and the rust-vmm-ci update made this a hard-failing lint.
**How to spot:** New `unsafe` block in non-test code with no `// SAFETY:` above it; SAFETY comment that just says "safe because Copy" without explaining the actual invariant.
**Examples:** Commit `Clear clippy's undocumented_unsafe_blocks warnings`; commit `benches: Introduce riscv64 architecture` (added `#[allow]` to appease the lint in benches).

### R7. ELF-note alignment is 4 bytes (gABI), not `p_align` — Correctness (parser semantics)
**Severity:** blocker
**Rule:** When computing the offset to the next ELF note, align `n_namesz` and `n_descsz` to **4 bytes**, not to the program header's `p_align`. `p_align` describes segment-in-memory alignment, not note-internal alignment.
**Why:** PR #70/#128 fixed boot regressions on Linux 6.0/6.1 caused by using `p_align` here. Citations: gABI §"Note Section", `include/linux/elfnote.h`. The previous code happened to work only because most `p_align` values were also 4.
**How to spot:** `align_up(nhdr.n_namesz, n_align)` / `align_up(nhdr.n_descsz, phdr.p_align)` anywhere in the PVH/ELF-note loop.
**Examples:** [linux-loader#70](https://github.com/rust-vmm/linux-loader/pull/70); [linux-loader#128](https://github.com/rust-vmm/linux-loader/pull/128) (`loader: fix incorrect alignment for ELF notes`).

### R8. Boot-protocol byte order is little-endian; document and decode explicitly — Correctness
**Severity:** blocker
**Rule:** Multi-byte fields in `arm64_image_header`, `boot_params`, ELF note descriptors, etc., must be decoded with `u32::from_le_bytes` / `u64::from_le_bytes` and documented as little-endian. Don't rely on host endianness for any on-disk structure.
**Why:** Recurring review nit ("Can you please add a comment here that all these are little endian?"). The PVH note descriptor parser uses `from_le_bytes` exactly because the spec mandates 32-bit LE.
**How to spot:** `as u32` / `as u64` cast over a `&[u8]`; missing comment that an on-disk struct is LE; using `from_ne_bytes`.
**Examples:** [linux-loader#11](https://github.com/rust-vmm/linux-loader/pull/11) (PVH note suggestion: `u32::from_le_bytes(pvh_addr_bytes)`); [linux-loader#16](https://github.com/rust-vmm/linux-loader/pull/16).

### R9. Don't assume ELF program headers are sorted by virtual address — Correctness
**Severity:** blocker
**Rule:** `kernel_end` must be computed as the **max** over loaded segments, not as the address of the last segment. Same applies to any other "find the highest used address" logic.
**Why:** Commit `Do not assume program header is sorted by VA` fixed a wrong-`kernel_end` bug that broke initrd placement.
**How to spot:** Iterating program headers and overwriting `kernel_end` on each pass, instead of `kernel_end.max(...)`.
**Examples:** Commit `Do not assume program header is sorted by VA` (`jiangliu`).

### R10. `KernelLoader` and configurator traits must be generic over `GuestMemory`, not `GuestMemoryMmap` — API design
**Severity:** blocker
**Rule:** Public load APIs take `M: GuestMemory` (or `GuestMemoryBackend` in newer vm-memory). Bolting `GuestMemoryMmap` into a public signature breaks consumers using a different backend (Firecracker vs. Cloud Hypervisor vs. libkrun).
**Why:** Repeated maintainer pushback ("If we depend on `GuestMemoryMmap` it will make the KernelLoader trait unusable by other VMMs that use a different memory backend.").
**How to spot:** A public `fn load(...)` or trait method with `GuestMemoryMmap` in its signature; same for configurator helpers.
**Examples:** PR #2 review thread between `andreeaflorescu`, `sameo`, `bjzhjing`.

## Major

### R11. Forbid raw, unbounded arithmetic on cmdline capacity, boot-param sizes, and image offsets — Memory safety
**Severity:** major
**Rule:** Length computations involving user-controlled input must use `checked_add(...).ok_or(Error::TooLarge)?` (or the equivalent for `checked_mul`). When a chain of additions is involved, fold via `and_then` and return one `Error::TooLarge`.
**Why:** Several reviews replaced `if x + y > cap` with `checked_add(...).ok_or(Error::TooLarge)?` and asked for "Options into Results for neat code".
**How to spot:** `len + 1`, `boot_args.len() + init_args.len() + SEPARATOR.len()` without `checked_*`; `.unwrap()` on a checked op (unwrap defeats the purpose).
**Examples:** Recurring `andreitraistaru`/`alxiord` review threads in `src/cmdline/mod.rs`.

### R12. Each `Error` variant must be specific; avoid `Err(())` and avoid losing data — Error handling
**Severity:** major
**Rule:** Errors should be specific enum variants (e.g. `InvalidPvhNote`, `InvalidMagicNumber`, `CommandLineOverflow`). Don't return `Result<_, ()>`; if useful, extend the error with the offending value (e.g. "include the bad magic number"). Prefer `thiserror` where new modules are introduced.
**Why:** Repeated nits: "This should be a specific error, not `()`."; "Would it be useful to extend the error with the bad magic number?"; "Maybe we can also use thiserror here at some point".
**How to spot:** `-> Result<_, ()>`; `Error::Generic`; `map_err(|_| Error::ReadFoo)` discarding an io error that would help debugging (in some cases keep the source).
**Examples:** [linux-loader#9](https://github.com/rust-vmm/linux-loader/pull/9) (magic-number error rename to `InvalidMagicNumber` + `InvalidPeImage`).

### R13. Public APIs need `///` docs, examples, and `#![deny(missing_docs)]`; rustdoc must not break — Documentation
**Severity:** major
**Rule:** Every public struct, function, and trait item gets a rustdoc comment with `# Arguments` (without `# Returns`, to match other rust-vmm crates). Documentation examples should compile (no `ignore` unless justified). Don't wrap items in `< >` (rustdoc reads as HTML) — use backticks. Use intra-doc links.
**Why:** Issue #17 ("`linux-loader` should have extensively documented public-facing APIs, with unit tested examples"); commits `Fix invalid HTML tag warnings in generated docs`, `Use automatic links in generated docs`, `docs: fix docs.rs build`, `Build docs.rs documentation with features enabled`. Comment: "documentation on public interface is not enforced with `#![deny(missing_docs)]` in `src/lib.rs`".
**How to spot:** New `pub fn`/`pub struct` without `///`; doc lines wrapping `Foo<Bar>` without backticks; doctests marked `ignore`; missing `# Arguments`.
**Examples:** Issue #17; multiple `andreeaflorescu` review comments.

### R14. Architecture- and feature-specific code must be `#[cfg]`-gated, and gating must be consistent — Build / cross-compilation
**Severity:** major
**Rule:** ELF/PVH symbols are `#[cfg(all(feature = "elf", any(target_arch = "x86", target_arch = "x86_64")))]`; PE is aarch64/riscv64; FDT is `any(target_arch = "aarch64", target_arch = "riscv64")`. Prefer chained `cfg(all(...))` over stacked `cfg`s. Re-exports at the crate root need matching gating. Avoid duplicating identical arch modules — `cfg` the file in.
**Why:** Reviewers (`alxiord`, `roypat`) repeatedly flagged missing cfgs ("The newly added error types are `aarch64`-specific, please add appropriate `cfg(target)`s") and asked for module deduplication ("This file is also a 1:1 copy of the one in the aarch64 module. Let's figure out a way to reuse these somehow").
**How to spot:** `pub use x86_64::elf::start_info;` without cfg; PE code visible to non-aarch64; copy-pasted `aarch64/` and `riscv64/` files that differ only in path.
**Examples:** [linux-loader#23](https://github.com/rust-vmm/linux-loader/issues/23) (default features per arch); RISC-V refactor commit "configurator: Re-organize module layout".

### R15. Keep `*_gen.rs` (bindgen-generated) files pristine; put hand-written constants elsewhere — Code organization
**Severity:** major
**Rule:** Anything inside `src/loader_gen/*` is regenerated by bindgen and any manual edits will be lost. Hand-written constants (`XEN_ELFNOTE_PHYS32_ENTRY` and friends) belong in a sibling non-generated module. Generated files must carry a header explaining how to regenerate them (bindgen invocation + source commit).
**Why:** Recurring review (`andreeaflorescu`, `sameo`): "This file is autogenerated by bindgen. I'd prefer avoiding to edit it directly."; "please add a comment like in the other generated files (elf.rs, bootparam.rs)".
**How to spot:** Manual edits to files under `src/loader_gen/`; new const added inside a generated module; missing bindgen header in a `loader_gen/*` file.
**Examples:** [linux-loader#11](https://github.com/rust-vmm/linux-loader/pull/11) discussion (PVH consts moved out of `elf.rs`).

### R16. Bisectability: every commit must build and test green; squash review-fix commits — Commit hygiene
**Severity:** major
**Rule:** Don't leave commits that "fix a typo from earlier in this PR". Squash review fixups into the originating commit; squash dependabot's commit with the follow-up build-fix into a single commit. Each commit message keeps subject ≤ 60 chars and body ≤ 75/line, ends with `Signed-off-by:`.
**Why:** Repeated maintainer asks: "this commit should not exist, tests should pass on each commit"; "Could you squash the last commit such that we don't have commits that modify code introduces in earlier commits"; the PR-template commit-format checkbox.
**How to spot:** Commits like "fix typo", "address review", "fixup" in a PR's series; commits that break the build but are "fixed" by the next one; multi-purpose commits that should be split (and vice versa).
**Examples:** PR #109 summary comments; dependabot-squash thread.

### R17. Breaking changes go in `CHANGELOG.md` (Upcoming Release / Changed), Cargo version bumps stay separate — Cargo / release hygiene
**Severity:** major
**Rule:** Any public-API change ("Changed", "Added", "Removed", "Fixed", "Deprecated") is recorded in the "Upcoming Release" section of `CHANGELOG.md`. New `From` impls go under "Added", not "Changed". Crate version bumps and feature-gating changes are called out.
**Why:** PR template checkbox; explicit reviews: "These are breaking changes and need to be mentioned in the changelog."; "Should this actually be part of the Changed section?".
**How to spot:** Public signature change, new pub item, removed pub item, default-features change with no CHANGELOG hunk in the diff.
**Examples:** Multiple `andreeaflorescu` and `alxiord` reviews; release commits (`prepare v0.5.0 release`, `release v0.6.0`, `chore: Prepare 0.13.0 release`).

### R18. New functionality needs unit/integration tests; coverage must stay green — Testing
**Severity:** major
**Rule:** Every added function gets a test. Coverage is checked by the rust-vmm-ci pipeline against `tests/coverage` thresholds; if you add benches or generated code, exclude them from coverage (`benches`, `loader_gen`). Don't lower the threshold to make CI pass — fix the missing tests.
**Why:** Recurring review nits about missing coverage; "Line 344/360 is missing coverage"; "you also need to exclude the autogenerated files: bootparams.rs and elf.rs"; the PR template's test checkbox.
**How to spot:** A new function without a `#[test]` in the same file; a coverage threshold reduction in the diff without a justification.
**Examples:** Multiple `aljimenezb`/`andreeaflorescu` threads; commit `aarch64: Remove redundant bench`.

### R19. Don't commit binary test artefacts to the repo; fetch or generate them — Testing / repo hygiene
**Severity:** major
**Rule:** Test images (bzImage, ELF, PE) are downloaded at test time via the post-checkout hook or built via documented instructions (`docs/TESTING.md`, ELFIO `.cpp` recipes). Don't `include_bytes!` a kernel binary — `cargo check` will fail when the path moves; and a committed binary may carry incompatible licensing.
**Why:** Commit `fix: delete accidentally commited binary file` (db0b391 reverted); commits `remove build.rs`, `regenerate the invalid PVH image using ELFIO`; issue thread about license incompatibility with bzImage.
**How to spot:** New binary blob in the diff (>4 KB, non-source extension); `include_bytes!("…big-binary…")`; build.rs reintroduction.
**Examples:** Commit `fix: delete accidentally commited binary file`; `docs/TESTING.md`.

### R20. `Cargo.toml` dependencies use caret requirements with an upper bound; vm-memory bumps are explicit — Cargo / dependency hygiene
**Severity:** major
**Rule:** External deps are written `version = ">=X.Y, <Z"` (or caret) so that downstream `Cargo.lock` resolution doesn't pin to two different versions of the same crate. When `vm-memory` trait surface changes (e.g. `read_exact_volatile_from` moved to `Bytes`; `GuestMemory` -> `GuestMemoryBackend`), bump the min version and update imports across the crate.
**Why:** Comments: "Wasn't this trait introduced in vm-memory 0.18.0? How does this work with the lower versions of vm-memory that are still marked as compatible?"; "vm-memory = `{ version = \">=0.16.0, <0.19\", default-features = false }`. Otherwise, when 0.18.1 comes out, it won't be considered compatible".
**How to spot:** Bare `0.x.y` requirement; missing upper bound; use of new vm-memory trait without min-version bump.
**Examples:** vm-memory bump threads (`roypat`, `alxiord`).

### R21. The CI pipeline uses `rust-vmm-ci` as a submodule; custom-tests are last-resort — CI / build
**Severity:** major
**Rule:** Build/test/cover/clippy/audit run via the shared `rust-vmm-ci` pipeline (`rustvmm/dev:vN` container). Per-crate `custom-tests.json` entries only exist for non-default feature combos (e.g. `--no-default-features`, `--features bzimage`) and must list **all** supported platforms (`x86_64`, `aarch64`, `riscv64` where applicable).
**Why:** Commit `remove custom-tests.json` ("subsumed by the default rust-vmm-ci configurations"); review "We should also run this on aarch64. To do that, you need to add aarch64 in the platforms array".
**How to spot:** New custom test missing `aarch64`/`riscv64`; a new bespoke pipeline file; pinning to a stale container version.
**Examples:** [linux-loader#109](https://github.com/rust-vmm/linux-loader/pull/109); commit `docs: Update container version`.

### R22. Reduce duplication across arches; reuse via `cfg`-gated single files — Code organization / Refactoring
**Severity:** major
**Rule:** When introducing a new arch (riscv64 mirroring aarch64), prefer renaming/widening the cfg on the existing file (`cfg(any(target_arch = "aarch64", target_arch = "riscv64"))`) over copying it. Identical bench/load/configurator modules between arches are a smell.
**Why:** Repeated reviewer pushback during RISC-V landing: "Instead of duplicating this entire benchmark, let's just rename the `aarch64.rs` file ..."; "This file is also a 1:1 copy of the one in the aarch64 module".
**How to spot:** Near-identical files under `src/loader/<arch1>/*` and `src/loader/<arch2>/*`; copy-pasted bench files.
**Examples:** PRs introducing riscv64 (`RuoqingHe`, `roypat`).

### R23. PE/Image loader: validate the magic, document fields, and surface a useful error — Correctness
**Severity:** major
**Rule:** The ARM64 Image magic (`b"ARM\x64"`) is checked with `u32::from_le_bytes(*b"ARM\x64")` and the error carries the bad value where possible. PE-vs-ELF dispatch is explicit; consumers fall back to bzImage only when the ELF magic is absent.
**Why:** Reviews on PR #9/#16; conversation about cloud-hypervisor expecting `linux-loader` to support an ELF→bzImage fallback flow.
**How to spot:** PE loader without magic check; magic check using a numeric literal without a comment of what bytes it represents; non-extensible `InvalidPeImage`/`InvalidMagicNumber` discarding the offending bytes.
**Examples:** [linux-loader#9](https://github.com/rust-vmm/linux-loader/pull/9); [linux-loader#16](https://github.com/rust-vmm/linux-loader/pull/16).

### R24. Asserts in library code only for programmer invariants — never for input — Error handling
**Severity:** major
**Rule:** Don't `assert!`, `assert_eq!`, `debug_assert!` against values that originate outside the crate. Convert to typed errors and propagate. Asserts inside docs examples are also discouraged for readability.
**Why:** "Generally speaking we should never use asserts in library code for invalid input."; "Can we drop these asserts? It makes the code example longer than it needs to be."
**How to spot:** `assert!(some_user_input < cap)`; lengthy `assert_eq!` chains inside a `///` example block; `assert!` after parsing a kernel image.
**Examples:** `andreeaflorescu` reviews in `src/cmdline/mod.rs`.

## Minor

### R25. Match the existing `Display` / `Error` style — Style
**Severity:** minor
**Rule:** Error types implement `Display` via `write!`, and `impl std::error::Error for Error {}` (not the deprecated `description` route). Be consistent across files within the same crate.
**How to spot:** New `impl std::error::Error for Error { fn description ... }`; `Display` written via `write!` calling `description()` (deprecated).
**Examples:** PRs around the deprecation of `description`/`cause` (`rbradford`, `michael2012z`).

### R26. Prefer `aarch64*` (not `arm64*`) feature/module names and keep them consistent with `target_arch` — Style
**Severity:** minor
**Rule:** Renames like `arm64_pe` -> `pe` (or `aarch64_pe`) where possible. Module names mirror `target_arch`.
**Examples:** PR #9 thread between `alxiord`, `michael2012z`.

### R27. Comments are full sentences, capitalized, ≤ 100 chars, in the same shape as their neighbours — Style
**Severity:** minor
**Rule:** "please rework this comment so that it matches other comments throughout the crate (e.g. start with a capital letter, don't exceed line length)." Run `cargo fmt`; clippy is `-D warnings`.
**Examples:** Many `nit:`-prefixed inline comments.

### R28. Replace magic numbers with named constants — Style
**Severity:** minor
**Rule:** Cmdline uses `INIT_ARGS_SEPARATOR`/`INIT_ARG_DELIMITER` rather than `" -- "` and bare `5`/`4` offsets.
**Examples:** Repeated `andreeaflorescu` reviews in `src/cmdline/mod.rs`.

### R29. Prefer `?` and explicit `let` bindings over deep nesting; format!-then-write! once for `Display` — Style
**Severity:** minor
**Rule:** Don't call `write!` twice in an error `Display`; build the string once. Avoid duplicate `write!` for performance in error paths.
**Examples:** Comment in `src/loader/x86_64/bzimage/mod.rs` review by `alxiord` (`use format! in the match block, and call write! once`).

### R30. Imports on one line when possible; remove dead `#[allow(dead_code)]` and stale `cfg`s — Style
**Severity:** minor
**Rule:** "nit: these can be imported on the same line." Remove `#[allow(dead_code)]` that was only added to silence early-bootstrap warnings on auto-generated modules once they're properly used / cfg'd.
**Examples:** Multiple `andreeaflorescu` review nits.

### R31. Match the rust-vmm crate ergonomics: derive `Debug`, `Clone`, `Default`, `PartialEq` on small public types — API ergonomics
**Severity:** minor
**Rule:** Follow the [Rust API guidelines](https://rust-lang.github.io/api-guidelines/interoperability.html). Don't restrict derives to `#[cfg(debug_assertions)]`; downstream VMMs need them in release.
**Examples:** Reviews on `KernelLoaderResult` / `BootParams` derives.

### R32. Keep doc examples minimal: no big setup, use `unwrap` over verbose `match` — Documentation
**Severity:** minor
**Rule:** Doc examples are illustrations, not full tests. Use `unwrap()` to keep flow visible; cover edge cases in `#[test]`.
**Examples:** Reviews on `src/cmdline/mod.rs` examples.

### R33. CODEOWNERS uses `@username` form, on one line, listing real owners (not just PullAssigner) — Repo hygiene
**Severity:** minor
**Rule:** `* @owner1 @owner2`. Inactive code-owners get pruned; the file is validated.
**Examples:** [linux-loader#131](https://github.com/rust-vmm/linux-loader/issues/131); PR #132 fix.

### R34. Don't gate `criterion` or other benchmark-only dependencies into the default build — Performance / build hygiene
**Severity:** minor
**Rule:** Put benchmark-only deps under `[dev-dependencies]` and feature-gate where needed; criterion roughly doubles debug build time when in the default profile.
**Examples:** Review thread on `Cargo.toml` (`andreeaflorescu`).

### R35. Spelling and grammar in commit messages and comments — Style
**Severity:** minor
**Rule:** `s/loose/lose`, `s/redundent/redundant`, etc. Commit message subject formatting: adjective before noun, max 60 chars.
**Examples:** Various `alxiord`/`roypat` review nits.

### R36. Hand-written kernel bindings must use fixed-width Rust types, not C-FFI aliases — Portability / Bindings hygiene
**Severity:** major
**Rule:** In `loader_gen/**/bootparam.rs`, `elf.rs`, `start_info.rs` and any struct that mirrors a Linux UAPI layout, prefer `u8`/`u16`/`u32`/`u64`/`i32` over `c_ulong`/`c_int`/`c_ulonglong`. The wire format is fixed by the kernel, but `unsigned long` is 64-bit on Linux and 32-bit on Windows — using the ffi alias silently changes the struct size and breaks cross-platform builds. Keep `#[repr(C)]` and add a comment linking to the source header.
**Why:** The bindgen-vs-manual-bindings debate on #236/#237 landed on manual translations with unambiguous fixed-width types precisely because bindgen output was not portable across host OSes.
**How to spot:** New/edited struct fields in `src/loader_gen/**` typed as `c_ulong`, `c_int`, `c_ulonglong`, `libc::c_*`; a `use std::os::raw::*` in a UAPI-mirror file; PRs that regenerate bindings without documenting the target platform.
**Examples:** [rust-vmm/linux-loader#236](https://github.com/rust-vmm/linux-loader/pull/236), [rust-vmm/linux-loader#237](https://github.com/rust-vmm/linux-loader/pull/237).

## Non-actionable (excluded)

Roughly **350+ entries** are non-actionable for a code reviewer flagging a new diff. These include:

- **Procedural PR descriptions** (~108 `description` entries): the rust-vmm PR template checklist, repeated almost verbatim, with no per-PR signal beyond the checklist itself.
- **Conversation pings / approvals** (~190 of 256 conversations): `@bonzini can you take a look at this PR?`, `rebased`, `force-push acknowledged`, `LGTM`, `rubber stamping after @roypat`, "Buildkite green" status.
- **Release-prep commits and CI submodule bumps** (large fraction of `commit`): `prepare vX release`, `update rust-vmm-ci`, dependabot bumps with no behavioural change.
- **Cross-repo coordination** (CI container version, `rust-vmm-container`, `rust-vmm-ci`, vendoring of `vm-memory`).
- **Slack/email handle wrangling** about CI access (`buildkite account`, `please ping on email/slack`).
- **Historical design discussions** for features that have since landed (PVH-vs-Linux boot tradeoffs, whether `cmdline` belongs in this crate, where to place `BootConfigurator`, kcov configuration nuances) — useful background, not rules.
- **CS-student-style issue claims** ("can I work on this?"), inactive-codeowner audits, license-discussion threads.

These do not yield a reviewable rule because they describe state transitions in the project, not patterns in a diff. The signal they do carry (the project values bisectability, churn-light dependabot flow, shared CI, and PR-template completeness) is folded into R16/R17/R20/R21.

## Caveats / how to read this playbook

1. **Data is bimodal.** ~40% of the inline corpus is cmdline-rework iterations on PR #115/#118/#120, and another ~30% is the PVH/ELF-note landing across #11/#29/#70/#125/#128. Rules R1/R3/R4/R7/R11 are heavily over-cited because of that; treat their importance as **at least** what the recurrence suggests.
2. **Author concentration.** `andreeaflorescu` (272 entries) and `alxiord`/Alexandra Iordache (~226 combined) drive most of the inline review style. `roypat` is the dominant voice for the recent rustc-warnings / dependabot / undocumented-unsafe push; `rbradford` is the main voice on packed-struct UB.
3. **No author filter applied** per the brief; recurrence across distinct names was the proxy for severity. Single-author one-off observations were not elevated to rules.
4. **No `unsafe`-heavy domain.** The codebase has only a handful of `unsafe` blocks (mostly `read_struct`, `addr_of!` in tests). The bigger risk surface is **defensive parsing** of untrusted on-disk structures; the playbook leans accordingly.
5. **Test fixtures matter more than usual** because the loader must demonstrably refuse malformed inputs — R18/R19 are not just hygiene.
