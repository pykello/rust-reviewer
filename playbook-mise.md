# mise Reviewer Playbook

_Generated from 13,966 entries (2,208 inline / 3,438 conversation / 18 summary / 1,473 description / 6,829 commit / 0 issue_body / 0 issue_comment / 0 discussion_body / 0 discussion_comment) by 869 contributors. Last updated: 2026-07-09._

_Repo: `jdx/mise`. Dominant voices: jdx (7,172 entries), risu729 (1,636), mise-en-dev (572), roele (478), JamBalaya56562 (193), hverlin (124). No GitHub Discussion data was fetched for this repo — issue and discussion buckets remain empty, so all signal comes from PRs and commits. Maintainer preferences surface most clearly in jdx's and risu729's inline reviews; the 2026-07 refresh added ~1,940 entries dominated by AI-assisted PR review/reply traffic (Claude Code, greptile) that reshaped R20._

## How to use this playbook
Walk every rule against the diff. Cite the rule number (e.g. R7) and link
to an example from this repo when flagging an issue.

## Blocker

### R1. Don't silently swallow errors with `.ok()` or unscoped `?` in fallible flows — Error handling
**Severity:** blocker
**Rule:** When an operation can legitimately fail at runtime (HTTP, filesystem, registry resolution, hook execution, version parsing), pick *one* explicit policy — propagate with `?` + context, `warn!()` and continue, or return `None` — and document the choice. Never paper over errors with a bare `.ok()` or `let _ = …`.
**Why:** jdx repeatedly pushes back when reviewers see error returns being discarded ("not clear to me why you're swallowing the error here") and when `.ok()` hides failures that change behavior (e.g. aqua SLSA URL resolution falling back to the short form without warning, defeating the PR's purpose). On the flip side, for non-fatal subsystems (hook runners, version-check warnings, `ls-remote` fallbacks) the established pattern is `warn!("…failed: {e}")` and continue rather than aborting the whole command.
**How to spot:** `.ok()` on a `Result` whose `Err` carries meaningful info; `let _ = foo()?;`; a `?` inside a loop that should keep running; `Result<()>` returned but every caller ignores it.
**Examples:** [jdx/mise#1440](https://github.com/jdx/mise/pull/1440#discussion_r1450841023), [jdx/mise#8058](https://github.com/jdx/mise/pull/8058#discussion_r2779700883), [jdx/mise#8982](https://github.com/jdx/mise/pull/8982#pullrequestreview-4086652159), [jdx/mise#142](https://github.com/jdx/mise/pull/142#discussion_r1109898888).

### R2. Validate env-var / setting inputs everywhere they enter the system — Configuration
**Severity:** blocker
**Rule:** When the same MISE env var is read in more than one place (e.g. `MISE_LIBC` in both `platform.rs` and `config.rs`), validate it identically at *every* entry point. Don't `to_lowercase()` and pass through unknown values.
**Why:** Inconsistent validation produces "silently wrong" behavior — `MISE_LIBC=typo` selecting the wrong tool, custom registry env vars never reaching the backend, etc. jdx has called this out explicitly as a merge blocker.
**How to spot:** A new `env::var("MISE_*")` read that uses different parsing logic than the existing read of the same var; `Some(val.to_lowercase())` with no whitelist of valid values; settings deserialized from TOML but not from env (or vice versa).
**Examples:** [jdx/mise#8825](https://github.com/jdx/mise/pull/8825#pullrequestreview-4036749269), [jdx/mise#2899](https://github.com/jdx/mise/pull/2899#discussion_r1835394149).

### R3. Breaking changes to settings, CLI flags, and config file layout need a deprecation path — API stability
**Severity:** blocker
**Rule:** If a setting, flag, file path, or registry behavior is changing, either: (a) keep the old name/path working with a deprecation warning, (b) gate the change behind a setting, or (c) confirm the surface is marked experimental. Adding a `--only` flag that shadows a user-defined task flag is a breaking change. Renaming or removing a config key is a breaking change. Changing the lockfile shape is a breaking change.
**Why:** jdx is "very stingy" about adding new flags that could collide with user task names and routinely requests that PRs preserve old paths or env-var names. Even rename suggestions (`MISE_TIMEOUT` → `MISE_HTTP_TIMEOUT`) come with explicit migration thought. Removing fallback logic without a "look in both locations" check is consistently flagged.
**How to spot:** Deleted code that read a legacy file or env var; renamed setting without an alias; new clap flag with a common short name; lockfile schema change; removal of an `asdf`-compat code path.
**Examples:** [jdx/mise#4476](https://github.com/jdx/mise/pull/4476#discussion_r1965118093), [jdx/mise#6894](https://github.com/jdx/mise/pull/6894#discussion_r2508298662), [jdx/mise#2899](https://github.com/jdx/mise/pull/2899#discussion_r1835394149), [jdx/mise#2224](https://github.com/jdx/mise/pull/2224#discussion_r1621510626), [jdx/mise#1763](https://github.com/jdx/mise/pull/1763#discussion_r1527176726), [jdx/mise#6496](https://github.com/jdx/mise/pull/6496#discussion_r2404515676).

### R4. Edit the source-of-truth, not the generated artifact — Generated files
**Severity:** blocker
**Rule:** mise generates `README.md`, `schema/mise.json`, `docs/cli/*.md`, completion files, `mise.usage.kdl`, fig spec, and per-command markdown from sources: clap doc-comments in `src/cli/*.rs`, `*.hbs` templates, `xtasks/`, and the `mise-docs` repo. Diffs touching the generated artifact directly will be regenerated away on next release.
**Why:** Recurring correction from jdx and risu729: "you need to change the help in shell.rs. the readme is autogenerated", "schema/mise.json is generated from schema/mise.json.hbs by the `render:settings` task", "you need to change it [in mise-plugins/registry] or it will just get overwritten on the next release".
**How to spot:** Diff edits `README.md`, `docs/cli/**`, `schema/mise.json`, completion scripts, or the `mise.usage.kdl` file without a corresponding change to clap attributes / `.hbs` template / `registry.toml` / docstring.
**Examples:** [jdx/mise#2896](https://github.com/jdx/mise/pull/2896#discussion_r1826948442), [jdx/mise#85](https://github.com/jdx/mise/pull/85#discussion_r1095222694), [jdx/mise#3400](https://github.com/jdx/mise/pull/3400#discussion_r1874831279).

### R5. Don't `.unwrap()` on user-derived data — Error handling
**Severity:** blocker
**Rule:** `.unwrap()` is acceptable only on (a) static program invariants (e.g. `env!("CARGO_PKG_VERSION")` parse), (b) `Mutex::lock()` where deadlock would already be a bug, or (c) tests. It is not acceptable on values flowing from URLs, paths, version strings, registry JSON, or any external input — even when "the format should always be correct."
**Why:** jdx explicitly: "unwraps make me uncomfortable and I've found if nothing else they're actually very noisy. I've recently started to attempt to remove them whenever I can." Real bugs land via this — registry URLs with unusual hostnames, version strings without dots, archives with unexpected directory layouts — and `.unwrap()` panics make mise look broken to users.
**How to spot:** `.unwrap()` after `split_once`, `parse`, `to_str`, `from_str`, `canonicalize`, `read_dir`, `first()`, `find()`, `as_table_mut()`, env reads, or any HTTP/JSON path. Also flag `OsStr::to_string_lossy().to_string()` on filesystem entries where `into_string().ok()` and skip is the right fix — see #10123 for non-UTF-8 shim filenames.
**Examples:** [jdx/mise#1381](https://github.com/jdx/mise/pull/1381#discussion_r1443782337), [jdx/mise#5402](https://github.com/jdx/mise/pull/5402#discussion_r2164626960), [jdx/mise#10123](https://github.com/jdx/mise/pull/10123#discussion_r3318837697).

### R6. Windows / cross-platform: gate platform-specific code, prefer `cfg!` over `cfg`, and forward-slash paths through hot paths — Cross-platform
**Severity:** blocker
**Rule:** New OS-specific code must use `if cfg!(target_os = "…")` (or `#[cfg(linux)]` etc.) and the unsupported branch must compile. Don't assume `\\` vs `/` in path comparisons (`Path::starts_with` compares components, not separators). Don't shell out to external converters (`cygpath`) per-call on Windows — cache the discovery in a `Lazy`. asdf plugins are unix-only — don't add asdf-only logic that breaks Windows builds.
**Why:** Windows support is a stated goal. jdx prefers `if cfg!()` over `#[cfg]` ("performance benefits and a good habit"). Recurring corrections: PRs introducing `\\`-aware path logic that breaks because the comparison is component-wise; per-call `cygpath` invocations that "ruin performance on windows"; aqua/registry entries gated on `.os = ['linux','macos']` that should "just work".
**How to spot:** Diff has unconditional `Command::new("…")` of a unix-only binary, hardcoded `/` or `\\` in path comparisons, missing `#[cfg(windows)]`/`#[cfg(unix)]`, or platform-specific code paths in plugin install logic.
**Examples:** [jdx/mise#5361](https://github.com/jdx/mise/pull/5361#discussion_r2157175491), [jdx/mise#5581](https://github.com/jdx/mise/pull/5581#discussion_r2202498163), [jdx/mise#3716](https://github.com/jdx/mise/pull/3716#discussion_r1892967623), [jdx/mise#1381](https://github.com/jdx/mise/pull/1381#discussion_r1443781456), [jdx/mise#1708](https://github.com/jdx/mise/pull/1708#discussion_r1527181504).

### R7. Tool / version logic must not assume tarball layout, version string format, or filesystem shape — Backend correctness
**Severity:** blocker
**Rule:** When implementing or modifying a backend (`asdf`, `aqua`, `cargo`, `ubi`, `npm`, `gem`, `pipx`, `spm`, `go`, `http`) or core plugin: don't prune files unless you have a specific reason; don't bake patch-level versions into binstubs or paths that surface to users; expect symlinks and canonicalization to differ between macOS and Linux; support `ref:<sha>` and the existing version conventions. Use `ctx.tv.cache_path()` / `download_path()` / `install_path()` — not ad-hoc paths.
**Why:** Many of mise's longest-running bugs come from layout assumptions (Go's `/go/go.env` vs `/go.env`, Ruby gem binstubs with patch-level paths, Zig "master" treated as a literal version). jdx: "in general in mise we always just leave all the files that tools put into their tarballs and don't prune anything unless we have a good reason."
**How to spot:** Diff in `src/backend/*.rs`, `src/plugins/core/*.rs`, or `src/forge/*.rs` that: hardcodes a path under `install_path()`, calls `canonicalize()` on an install dir, special-cases a single OS, parses versions with `split('.')` and `unwrap`, or adds/removes a layout-shifting step.
**Examples:** [jdx/mise#1661](https://github.com/jdx/mise/pull/1661#discussion_r1486277017), [jdx/mise#1657](https://github.com/jdx/mise/pull/1657#discussion_r1554728208), [jdx/mise#1708](https://github.com/jdx/mise/pull/1708#discussion_r1527181848), [jdx/mise#1958](https://github.com/jdx/mise/pull/1958#discussion_r1581376166).

### R8. Cache the env-var override and `Lazy` carefully — don't write tests that just test `to_lowercase()` — Testing
**Severity:** blocker
**Rule:** Settings that go through `Lazy<…>` / `LazyLock` cannot be meaningfully re-tested for env-var override in-process. Don't add tests whose entire content is "verify Rust's `eq_ignore_ascii_case` works." Conversely, real behavior must be tested end-to-end via e2e, not just unit-tested at the parse layer.
**Why:** jdx has rejected several PRs for adding tautology tests around config parsing. The reverse is also true — e2e is the integration surface and the tests there must actually load and exercise the config path, not just assert against the constant.
**How to spot:** Test function name mentions `env_var_parsing` or `env_var_accepted`; test asserts `assert_eq!("MUSL", "musl".to_ascii_uppercase())`; new setting added with only a unit test, no `e2e/` test.
**Examples:** [jdx/mise#8825](https://github.com/jdx/mise/pull/8825#pullrequestreview-4036749269).

## Major

### R9. Use ordered collections for output / serialization paths — Determinism
**Severity:** major
**Rule:** When the value will be iterated for user-visible output, a snapshot, a lockfile, or a serialized config, prefer `BTreeMap` / `IndexMap` over `HashMap`. Apply explicit sorts on registry entries, generated lists, and snapshot fixtures. Keep `registry.toml` and similar inventories alphabetized.
**Why:** Repeated request from jdx ("can we go with BTreeMap? I think the output will look a little cleaner being not randomized by HashMap"; "just change this to IndexMap or BTreeMap instead"; "please alphabetize this (it's the order that will be shown to the user, so it matters)"; "I thought we had a linter to check this, but these should be sorted alphabetically").
**How to spot:** New `HashMap` whose values flow into `println!`, `info!`, `serde::Serialize`, a snapshot, or a CLI table. Unsorted insertions into `registry.toml`, the settings list, or alias maps.
**Examples:** [jdx/mise#1528](https://github.com/jdx/mise/pull/1528#discussion_r1467094746), [jdx/mise#3640](https://github.com/jdx/mise/pull/3640#discussion_r1888516765), [jdx/mise#159](https://github.com/jdx/mise/pull/159#discussion_r1112416291), [jdx/mise#7560](https://github.com/jdx/mise/pull/7560#discussion_r2680533506).

### R10. Snapshots and e2e tests are the test surface — keep them updated and add them with new commands — Testing
**Severity:** major
**Rule:** New CLI commands and new visible output require an `assert_cli_snapshot!` test plus, for command-line behavior, an `e2e/cli/test_*` script. Run `mise run snapshots` (`cargo insta test --accept` if needed) to refresh. e2e tests should use lightweight stand-ins (`tiny 3.1.0`, `dummy 1`) rather than real toolchains like `ruby 3.3.3` which cost CI minutes.
**Why:** Maintainers consistently ask contributors to add `assert_cli_snapshot!` modules and to run `mise run snapshots` to regenerate. risu729 and jdx both flag e2e gaps. Heavy real-toolchain installs in e2e are repeatedly called out as a CI cost.
**How to spot:** New `src/cli/*.rs` command without a `#[cfg(test)] mod tests` block; new `mise run`/`mise install` behavior with no e2e script; e2e script that installs node/ruby/python just to test something orthogonal.
**Examples:** [jdx/mise#1440](https://github.com/jdx/mise/pull/1440#discussion_r1450838028), [jdx/mise#8876](https://github.com/jdx/mise/pull/8876#pullrequestreview-4058892748), [jdx/mise#3995](https://github.com/jdx/mise/pull/3995#discussion_r1907434125).

### R11. Tests for new tools / registry entries belong in `registry.toml` — Tooling
**Severity:** major
**Rule:** For tool additions, declare `.depends`, `.test`, and other metadata in `registry.toml` rather than wiring custom test code. Use `mise test-tool <tool>` to verify locally. Normalize version-suffix differences in the test expression (e.g. `{{ version | split(pat="-") | first }}`).
**Why:** jdx: "this should go into registry.toml, not here." risu729 has refined the pattern further (handling `2.4.0-1` build suffixes via Tera filters).
**How to spot:** PR adds a new tool's tests outside `registry.toml`; PR adds a registry entry without `.test`; tool version with prerelease/build suffix tested with naive equality; new `github:` fallback backend on Windows where the binary name is version- or platform-suffixed (`shfmt_v3.13.1.exe`, `yq_windows_amd64.exe`) and the registry entry doesn't add a `[[backends]]` table with `rename_exe = "<short>"`; `ubi:` used inside a registry entry (deprecated per `AGENTS.md`); redundant `os = [...]` filter when the tool ships for linux/macos/windows already.
**Examples:** [jdx/mise#7475](https://github.com/jdx/mise/pull/7475#discussion_r2644762091), [jdx/mise#10000](https://github.com/jdx/mise/pull/10000#discussion_r3269943181), [jdx/mise#10520](https://github.com/jdx/mise/pull/10520#discussion_r3437564568).

### R12. Async / tokio / threading additions need justification — Concurrency
**Severity:** major
**Rule:** mise is largely synchronous by design. Don't add `tokio` or convert sync code to async without articulating the user-visible win. When threading is needed, prefer rayon (`par_iter`) for batch work. Don't switch `std::sync::Mutex` to `tokio::sync::Mutex` for short critical sections with no `.await` inside the lock — synchronous `Drop` release is preferred. `.unwrap()` on a `Mutex::lock()` is acceptable.
**Why:** jdx explicitly chose `reqwest::blocking` over async to avoid pulling in tokio. He's OK with `.unwrap()` on mutexes "since we lock them so little the idea of a deadlock is pretty much impossible." Maintainer guidance on a recent PR: kept `StdMutex` instead of `tokio::sync::Mutex` because "release happens from `Drop`, where a synchronous lock is straightforward and reliable."
**How to spot:** New `tokio::` import; `async fn` added to a previously sync code path; `Arc<RwLock<…>>` where a clone or `OnceLock` would suffice; new dependency tree pulling tokio transitively.
**Examples:** [jdx/mise#142](https://github.com/jdx/mise/pull/142#discussion_r1109888519), [jdx/mise#1536](https://github.com/jdx/mise/pull/1536#discussion_r1469924402), [jdx/mise#8439](https://github.com/jdx/mise/pull/8439#discussion_r2874840423).

### R13. Avoid HTTP calls / unbounded work on the cold path; cache discovery — Performance
**Severity:** major
**Rule:** Anything that runs on every mise invocation (config load, `hook-env`, version probing) must check file existence before reading, cache external-binary lookups in a `Lazy<bool>`, set short timeouts on HTTP, and not spawn external processes for the common case. Error construction is expensive — guard with an `exists()` check first.
**Why:** jdx: "you should detect if the file exists before attempting to read it. Creating errors (even if they're handled) takes a truly massive amount of time so it will noticeably slow down mise if the file isn't there"; "shelling out to an external command is probably going to ruin performance on windows"; reqwest must have a "short timeout. We don't want to block on this for any significant amount of time. … Make the timeout 1 second."
**How to spot:** `fs::read_to_string` without prior `.exists()`; `Command::new("xxx")` invoked in a hot path; `reqwest::Client::new()` without a timeout config; `which("…")` called in a loop; any new HTTP client wrapper that does not consult `Settings::get().offline()` before opening a connection (#10142, #10341 both regressed by omitting an offline-mode short-circuit inside a new `send()` helper).
**Examples:** [jdx/mise#5378](https://github.com/jdx/mise/pull/5378#discussion_r2200894241), [jdx/mise#10142](https://github.com/jdx/mise/pull/10142#discussion_r3327120098), [jdx/mise#10341](https://github.com/jdx/mise/pull/10341#discussion_r3401300458).

### R14. Show `version` immediately; warnings are debug-friendly; preserve "later wins" merge semantics — UX & Correctness
**Severity:** major
**Rule:** User-facing output ordering matters: `show_version()` first, then network calls. New env-merge / config-merge logic must compare values, not just key presence — `HashSet<&str>` of seen keys silently drops value changes and breaks "later directive wins." Don't bail on legitimate failures of update-check / version-banner type code paths; just skip the warning.
**Why:** Two distinct but recurring patterns. UX: jdx asks for `show_version()` to run before remote checks so users always see the version. Merge correctness: PR #8682 had a specific bug where module-a / Val override / module-b couldn't be merged because only key presence was tracked, not value equality.
**How to spot:** New merge logic using a `HashSet` for tracked keys; user-facing output reordering that puts I/O before the answer; `bail!` in a "best-effort" warning path.
**Examples:** [jdx/mise#142](https://github.com/jdx/mise/pull/142#discussion_r1109900062), [jdx/mise#8682](https://github.com/jdx/mise/pull/8682#discussion_r2969716778).

### R15. Trait-object indirection: `&dyn Trait` not `&Box<dyn Trait>` — API design
**Severity:** major
**Rule:** Function parameters taking trait objects should be `&dyn Trait`, not `&Box<dyn Trait>`. Avoid `Arc<Box<dyn Trait>>` — collapse to `Arc<dyn Trait>` where possible. Clippy flags `borrowed_box`; respect it.
**Why:** A whole 44-file commit (`chore(clippy): replace &Box<dyn SingleReport> with &dyn SingleReport`) was dedicated to this; it's a maintained project convention.
**How to spot:** Function signature `fn foo(x: &Box<dyn Trait>)`, or call sites passing `&pr` where `pr: Box<dyn Trait>`.
**Examples:** [jdx/mise#6465 commit](https://github.com/jdx/mise/commit/) (chore(clippy): replace &Box<dyn SingleReport>).

### R16. Match maintainer style on Rust idioms: `is_some_and`, `let ... else`, `if let`, `unwrap_or_default` — Style
**Severity:** major
**Rule:** Use `Option::is_some_and`, `let chains`, `if let Some(mut x) = ...` patterns, and `unwrap_or_default` / `unwrap_or_else` rather than longer pattern-matches. Use the `versions` crate for semver compare, not ad-hoc parsing. Pattern matching `Option<…>` with three or four arms where `is_some_and` would do is repeatedly cleaned up.
**Why:** Direct jdx suggestions across many PRs ("use is_some_and for this", "I think this would be a bit better: `split_once('.').unwrap_or_default(…)`", "use [demand]", "we already use the `versions` crate for semver comparisons").
**How to spot:** Verbose `match` over an `Option` whose arms only check `Some(true)` vs `_`; manual semver parsing; hand-rolled prompt code instead of `demand`.
**Examples:** [jdx/mise#1111](https://github.com/jdx/mise/pull/1111#discussion_r1419417066), [jdx/mise#1381](https://github.com/jdx/mise/pull/1381#discussion_r1443782267).

### R17. Use mise's helpers, not the std equivalents — Internal API
**Severity:** major
**Rule:** Prefer `file::` helpers from `src/file.rs`, `style::` from `src/ui/style.rs`, `HTTP_FETCH` for HTTP, and the existing settings accessors (`SETTINGS.arch`, etc.) over direct `std::fs`, ad-hoc `ANSI` codes, raw `reqwest`, or fresh env reads. There is a `regex!` macro; use it rather than constructing `Regex::new` ad hoc.
**Why:** Recurring style nits: "this is nitpicky, but I've been trying to move towards [these helpers]"; "There is a `regex!` macro that does this"; "use SETTINGS.arch"; for env paths use `env::split_paths` rather than custom colon splitting.
**How to spot:** `std::fs::read_to_string` (use `file::read_to_string`); `Regex::new(…)` inline; `colored::Colorize` use; PATH parsing on `:`.
**Examples:** [jdx/mise#1524](https://github.com/jdx/mise/pull/1524#discussion_r1466630618), [jdx/mise#3969](https://github.com/jdx/mise/pull/3969#discussion_r1905594886).

### R18. Don't add a dependency just for one feature — Cargo hygiene
**Severity:** major
**Rule:** Adding a crate needs justification. mise can't use git dependencies (build constraint). When a feature is achievable with existing deps (`xx`, `versions`, `demand`, `console`, `serde_*`), do that instead.
**Why:** jdx: "I don't this feature is worth adding crates for, if we were already using them it'd be fine"; "I forget the exact reason but I am pretty sure we can't use git dependencies."
**How to spot:** New `Cargo.toml` entry; new transitive bringing in heavy trees (tokio, hyper, etc.); a git URL dependency.
**Examples:** [jdx/mise#2290](https://github.com/jdx/mise/pull/2290#discussion_r1742083712).

### R19. Mark experimental features as experimental; remove them when stable — Release process
**Severity:** major
**Rule:** New tool backends, new task-execution modes, and new config surfaces should be added to the experimental list "for a few months while we beta test it" if they could change. Once stable, remove the experimental gate.
**Why:** jdx: "we should also put this under the experimental list (see erlang below) for a few months while we beta test it"; "it's experimental so we don't need to worry about breaking changes."
**How to spot:** New backend / runner / settings without `experimental = true` in the registry/metadata; experimental flag still present long after feature is stable.
**Examples:** [jdx/mise#1708](https://github.com/jdx/mise/pull/1708#discussion_r1527182453), [jdx/mise#8535](https://github.com/jdx/mise/pull/8535#discussion_r2905357845).

### R20. PR description must show the *why*, not just the *what*; AI-generated code/reviews must be flagged and independently verified — PR hygiene
**Severity:** major
**Rule:** Long commit messages should explain the design choice, not paraphrase the diff. AI-authored content — inline comments, PR descriptions, commit bodies, review suggestions — must be labeled (`_This comment was generated by an AI coding assistant._`, `_🤖 Addressed by [Claude Code](https://claude.com/claude-code)_`, `AI assistance was used to prepare this change.`, `Co-authored-by: Claude`) and cross-checked before landing. Greptile / Cursor / Claude Code review suggestions must be independently validated — "AI is hallucinating a bit" is a real review category, and jdx routinely reverses agent-driven "fixes" (e.g. #10326 initially accepted a bail loop that permanently blocked installs and was reverted in the same PR after Greptile pointed at the sharper failure mode). Don't merge an AI-suggested behavior change without a human-verified regression test.
**Why:** By the 2026-07 refresh, a majority of inline review traffic on this repo is either an AI-generated suggestion or an AI-generated reply. The project has adopted attribution footers as convention; agent-produced claims of "verified" / "all tests pass" / "comprehensive testing" are rejected when the underlying assertion is wrong (tony-sol #10456: pasted a screenshot proving the AI-recommended pattern didn't exist upstream). Multi-paragraph commit bodies that paraphrase the diff remain a recurring correction.
**How to spot:** Uncredited AI-style commit body ("comprehensive testing", "ensures consistency", multi-paragraph restatement of the diff); LLM-suggested behavior change with no human-verified test; suppressor phrases like "I verified this on Windows" without evidence attached; a `_🤖 Addressed_` reply that changes semantics without a corresponding e2e / unit-test diff; auto-generated PR description body missing the "Why".
**Examples:** [jdx/mise#7682](https://github.com/jdx/mise/pull/7682#discussion_r2699559846), [jdx/mise#10326](https://github.com/jdx/mise/pull/10326#discussion_r3401643707), [jdx/mise#10456](https://github.com/jdx/mise/pull/10456#discussion_r3414208126).

## Minor

### R21. Use `if cfg!(target_os = "…")` instead of `#[cfg(target_os = "…")]` for runtime branches — Style
**Severity:** minor
**Rule:** When the branch *could* exist at runtime (and isn't gating an entire `impl` or `use`), prefer `if cfg!()`. The compiler still removes the dead branch and the code typechecks on all platforms.
**Why:** Explicit jdx preference, stated multiple times: "I think it has some performance benefits which are clearly useless here but a good habit for us to be in."
**How to spot:** `#[cfg(target_os = "macos")] fn foo()` paired with `#[cfg(not(target_os = "macos"))] fn foo()` where one body is a single line.
**Examples:** [jdx/mise#1381](https://github.com/jdx/mise/pull/1381#discussion_r1443781456), [jdx/mise#1708](https://github.com/jdx/mise/pull/1708#discussion_r1527181504).

### R22. Avoid noise conversions: `String::from(s).as_str()` and similar — Style
**Severity:** minor
**Rule:** Don't convert `&str → String → &str` (or `PathBuf` ↔ `Path` round-trips) for no semantic reason. The compiler accepts the simpler form.
**Why:** jdx: "what you're doing here is taking `env!("CARGO_PKG_VERSION")`, converting it from a `&str` into a String, then calling `as_str()` which converts it back again. There's no need to do that conversion."
**How to spot:** `.to_string().as_str()`; `PathBuf::from(p.as_path())`; `format!("{}", s).as_str()`.
**Examples:** [jdx/mise#142](https://github.com/jdx/mise/pull/142#discussion_r1109885014).

### R23. Naming follows mise vocabulary — Naming
**Severity:** minor
**Rule:** Use the project's terms: "tool" (not "plugin", except for the asdf-style plugin system), "version" (not "release"), "backend" (cargo/npm/aqua/ubi/asdf/vfox/spm/http etc.), "registry", "activate" (not "enable"). When naming a static path, name it for what it contains (`REMOTE_TASK_CACHE_DIR`, not `RemoteTaskHttp`).
**Why:** jdx is "trying to be careful about being consistent and using 'activated' instead of 'enabled' everywhere"; "The registry contains tools, not plugins"; corrections about "core plugins" vs "core tools" recur.
**How to spot:** Diff uses "plugin" for what is actually a registry entry, or "enabled" for activation. New struct named with implementation detail rather than role (`HttpTaskFileProvider` for what's really a remote task).
**Examples:** [jdx/mise#2891](https://github.com/jdx/mise/pull/2891#discussion_r1826570639), [jdx/mise#3234](https://github.com/jdx/mise/pull/3234#discussion_r1861053782), [jdx/mise#4160](https://github.com/jdx/mise/pull/4160#discussion_r1929544843).

### R24. Style: keep `pub` minimal, avoid trailing-commaless lists, prefer mutable-then-assign over rebinds — Style
**Severity:** minor
**Rule:** Don't add `pub` unless callers in another module need it. Keep trailing commas (rustfmt enforces this in many places). Where chained `.env(...)` calls would re-bind, prefer `let mut runner = ...; runner = runner.env(…);` for ease of later edits.
**Why:** Recurring nits from jdx ("these shouldn't use `pub` (unless I'm missing something)", "I prefer making it mutable and doing it this way, makes later edits simpler", "I'd prefer keeping the trailing comments. `rust fmt` might enforce this—not sure.").
**How to spot:** `pub fn` on a function only used locally; long builder chain on a single binding.
**Examples:** [jdx/mise#2090](https://github.com/jdx/mise/pull/2090#discussion_r1598896617).

### R25. Comments only where they explain non-obvious *why*; don't leave commented-out code — Comments
**Severity:** minor
**Rule:** Add a comment when the reason for code isn't visible from the code ("why would this happen? mind adding a comment?"). Don't leave commented-out blocks behind; either delete or open an issue. TODOs are fine if they reference an actual follow-up.
**Why:** Direct jdx asks for comments on non-obvious branches and for the removal of dead code/commented blocks.
**How to spot:** A new branch that looks defensive without explanation; commented `let x = …;` lines; TODO without a description of what's needed.
**Examples:** [jdx/mise#180](https://github.com/jdx/mise/pull/180#discussion_r1114868598), [jdx/mise#4609](https://github.com/jdx/mise/pull/4609#discussion_r1990093774).

### R26. Logging level discipline: `trace!` for plumbing, `debug!` for non-fatal failures, `info!` for user-visible, `warn!` for actionable, `error!` only for fatal — Logging
**Severity:** minor
**Rule:** Recurring requests to lower log levels ("these should all be trace level"), to use `warn_once!` for first-time-only messages (with state-dir persistence), to use `info!` rather than raw `println!`, and to keep user-facing logs on stderr.
**Why:** jdx: "let's wrap this in `style::edim()` also we should only display it if there are >1 tasks. Lastly, let's put it on stderr." "these should all be trace level." Excess `info!` is noise.
**How to spot:** New `info!` for plumbing/loop iterations; `println!` from a library code path; first-run banners with no de-dup state.
**Examples:** [jdx/mise#1536](https://github.com/jdx/mise/pull/1536#discussion_r1470491338), [jdx/mise#4446](https://github.com/jdx/mise/pull/4446#discussion_r1960070669).

### R27. Don't manually parse where derive will do — Style
**Severity:** minor
**Rule:** Use `serde_derive`, clap derive, or `parse_bool`-style typed parsers from mise's helpers instead of hand-written `from_str`/`match` blocks. Where parsing errors exist, surface them rather than treating any failure as "default."
**Why:** jdx: "can you change this to parse via derive? I'm trying to get rid of the manual parsing"; "this will need to be refactored as the parsing has been moved to serde_derive"; "this should be p.parse_bool('prefix')? otherwise parsing errors won't be displayed."
**How to spot:** Hand-written `Deserialize` impl or `from_str` for a config struct; ignored parsing error with `unwrap_or(false)`.
**Examples:** [jdx/mise#1589](https://github.com/jdx/mise/pull/1589#discussion_r1476481395).

### R28. Conditional logic that's "always true" — simplify — Style
**Severity:** minor
**Rule:** If a conditional's two branches collapse (e.g. splitting on a delimiter that always produces ≥1 element), remove the conditional. Don't add `else { }` to do nothing — return early instead.
**Why:** jdx: "This conditional isn't necessary if I'm reading the code right, if there are no colons then splitting would just give us a Vec of length 1"; "you can just get rid of these else conditions and do nothing."
**How to spot:** `if x.contains(":") { … split … } else { handle single … }` where the split arm already handles size 1; empty `else {}` blocks.
**Examples:** [jdx/mise#2511](https://github.com/jdx/mise/pull/2511#discussion_r1733325437).

### R29. Don't allocate when borrowing works — Performance/style
**Severity:** minor
**Rule:** Avoid `.to_string()` on a value that's only being compared / passed by `&str`. Use `&'static str` where the lifetime allows. mise treats string allocations as cheap *but* the habit is worth keeping.
**Why:** jdx: "I use `&'static str` purely just to stay in the habit in case code I write ever *does* benefit from that consideration but it's probably not something in this project is ever (or at least very rarely) important."
**How to spot:** `format!("{}", x)` where `x.to_string()` would do; `&Vec<T>` parameters instead of `&[T]`.
**Examples:** [jdx/mise#1708](https://github.com/jdx/mise/pull/1708#discussion_r1527181933).

### R30. Markdown / docs links use `mise.jdx.dev`, not GitHub paths — Docs
**Severity:** minor
**Rule:** When documenting a setting or behavior, link to `https://mise.jdx.dev/configuration/settings.html#…` rather than a GitHub source URL. Docs source lives in the `mise-docs` repo for some pages.
**Why:** jdx routinely substitutes the canonical docs URL into review suggestions.
**How to spot:** Link to `github.com/jdx/mise/blob/…` in user-facing docs/help.
**Examples:** [jdx/mise#1460](https://github.com/jdx/mise/pull/1460#discussion_r1451740238), [jdx/mise#4178](https://github.com/jdx/mise/pull/4178#discussion_r1925497950).

### R31. Sanitize external strings before using them as filesystem paths — Security / correctness
**Severity:** blocker
**Rule:** Any user- or network-derived string (HTTP `http:` backend version, tag name, extracted-archive top-level, plugin metadata field) that flows into a directory or file name must be normalized: reject or map `.` and `..`, replace path separators (`/`, `\`) with a safe character, treat empty strings as a distinct install path (not the installs root), and when normalization *changes* the string, disambiguate collisions with a short content hash (e.g. SHA-256 prefix of the raw input). Never join a raw external string onto `install_path()` with `PathBuf::push`.
**Why:** #10245 landed multiple round-trips because sanitization was incomplete: empty HTTP versions joined to the installs root, `..` escaped the tool tree, Windows-style `a\b` collided with `a/b` on Linux, and the `latest` alias pointed at the wrong directory. jdx's fixes explicitly normalize backslashes, remap `..`, and append a hash suffix when normalization changes the name so `a/b` and `a-b` stay distinct.
**How to spot:** New `PathBuf::from(external_string)` or `.join(external_string)` inside a backend/install path without a normalization pass; version/name strings from HTTP or plugin metadata written to disk without a `..`/`/`/`\` check; empty-string branches that fall through to the installs root; alias symlinks (`latest`, `stable`) created without confirming the target resolves to the sanitized install directory.
**Examples:** [jdx/mise#10245](https://github.com/jdx/mise/pull/10245#discussion_r3365984007), [jdx/mise#10245](https://github.com/jdx/mise/pull/10245#discussion_r3366000934).

### R32. Don't shell out to `mise` from inside `mise` — Internal API
**Severity:** major
**Rule:** When one mise subsystem needs behavior that another subsystem already exposes as a Rust function, call the in-process function; do not spawn `mise <cmd>` as a child process. `mise reshim`, `mise install`, `mise trust` etc. all have callable equivalents (`shims::reshim`, `install::install_all`, etc.). Shelling out changes error semantics, doubles startup cost, and breaks offline / env-var isolation.
**Why:** jdx #10152: "we avoid shelling out to mise like this" — the immediate fix was to call `shims::reshim` in-process instead of spawning `mise reshim --force`. The same pattern (in-process helper preferred over `Command::new("mise")`) shows up in several 2026-06/07 reviews.
**How to spot:** `Command::new(mise_bin)` / `Command::new("mise")` from anywhere inside `src/`; new `duct::cmd!("mise", ...)` in a code path that has a Rust-visible equivalent.
**Examples:** [jdx/mise#10152](https://github.com/jdx/mise/pull/10152#discussion_r3329683896).

## Non-actionable (excluded)
~11,000 entries were excluded as non-reviewer-actionable in the current refresh: the 6,829 commit messages are mostly auto-generated release notes (registry tool additions by `mise-en-dev`, version bumps, Claude/Cursor-generated multi-paragraph summaries) — only a small fraction encode design intent and those were sampled for rules above. PR descriptions (1,473) overlapped heavily with commit messages, and the 2026-07 batch is heavily AI-authored (see R20). Most `conversation` entries are status pings ("rebased", "ready for review"), bot output (Codecov, Cursor Bugbot, Claude AI auto-reviews), or end-user questions on closed issues. Of the 2,208 inline comments, a growing majority in the 2026-05 → 2026-07 window are `_This comment was generated by an AI coding assistant._` acknowledgement replies with no reviewer signal of their own — the actionable inline pool remains ~600–700 human-authored comments. **The dataset still contains zero `issue_body`, `issue_comment`, `discussion_body`, or `discussion_comment` entries**; the fetch script may need `--include-discussions` for the next regeneration.
