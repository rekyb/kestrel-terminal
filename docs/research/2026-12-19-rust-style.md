# Rust style rules for Kestrel Terminal (distilled from real projects)

Sources (S#): 
- S1 rust-analyzer style.md https://raw.githubusercontent.com/rust-lang/rust-analyzer/master/docs/book/src/contributing/style.md
- S2 Zed AGENTS.md https://raw.githubusercontent.com/zed-industries/zed/main/AGENTS.md
- S3 matklad ARCHITECTURE.md https://matklad.github.io/2021/02/06/ARCHITECTURE.md.html
- S4 matklad How to test https://matklad.github.io/2021/05/31/how-to-test.html
- S5 matklad Delete Cargo Integration Tests https://matklad.github.io/2021/02/27/delete-cargo-integration-tests.html
- S6 matklad Large Rust Workspaces https://matklad.github.io/2021/08/22/large-rust-workspaces.html
- S7 matklad Inline In Rust https://matklad.github.io/2021/07/09/inline-in-rust.html
- S8 uv CONTRIBUTING https://raw.githubusercontent.com/astral-sh/uv/main/CONTRIBUTING.md
- S9 Rust API Guidelines https://rust-lang.github.io/api-guidelines/checklist.html
- S10 Alacritty CONTRIBUTING https://raw.githubusercontent.com/alacritty/alacritty/master/CONTRIBUTING.md
- S11 Helix CONTRIBUTING https://raw.githubusercontent.com/helix-editor/helix/master/docs/CONTRIBUTING.md
- S12 WezTerm CONTRIBUTING https://raw.githubusercontent.com/wezterm/wezterm/main/CONTRIBUTING.md
NOT useful / no style content: ripgrep CONTRIBUTING (only AI policy), tokio CONTRIBUTING (only MSRV/semver; its detailed guide docs/contributing/README.md NOT read [unverified]). Any ripgrep/BurntSushi error-handling or docs rule below would be [unverified]; none are claimed.

## Naming
- Local variable = long plain lowercased type name: `global_state: GlobalState`, not `gs`. Short ok only: `cx`, `ctx`, `acc`. (S1, S2 "full words, no `q` for queue")
- Counts `n_foos`, indices `foo_idx`, function result `res`, don't-care `it`. (S1) -- optional for us; pick one and be consistent.
- Keyword clashes: `krate`, `enum_`, `func`, `module`, `ty`, `trait_`. (S1)
- No `get_` prefix on getters: `fn name(&self)`, not `get_name`. Conversions: `as_` (cheap borrow), `to_` (costly), `into_` (consume). (S9)
- Constructors are inherent `fn new()` / `fn with_x()` static methods; iterators `iter/iter_mut/into_iter`. (S9)
- No ad-hoc acronyms; American spelling. (S1) Exception: well-known terminal terms (PTY, VT, SGR, CSI).
- Pass GPUI contexts as `cx`, `window` before `cx`, callbacks after `cx`. (S2)

## Functions: size, shape, control flow
- Early return to cut nesting: `let Some(x) = foo else { return };`, never a pyramid of `if let`. (S1)
- Push `if`/`for` up to the caller; don't hide a branch in a helper that a caller always takes. (S1)
- Check a precondition and use it in the same place; encode it in the type, don't take `Option<T>` and bail inside the callee. (S1)
- If a `bool`/`Option` arg is always a literal at call sites, split into two functions. `draw(true)` is a smell. (S1, S9)
- >3 optional/bool params -> a `Config`/options struct passed explicitly; do not `impl Default` for it, do not store it in state. (S1)
- Prefer `do_thing(a, b)` over `ThingDoer::new(a,b).do()`. Internal context structs ok. (S1)
- No single-use helper fn: use a `{ }` block, unless you need `return`/`?`. Local helpers go at end of the enclosing fn, nested max one level. (S1)
- Introduce named intermediate variables for complex conditions (easier to debug). (S1)
- Params order: context first, accumulators first (`&mut Vec` first), then data. (S1)
- Comparisons: write `lo <= x && x <= hi`, `0 < x` (<, <= only). (S1) -- low value for us; follow rustfmt/clippy instead if they disagree.
- `match` over `if let ... else`; use `None`/`Err(_)` not `_` in the last arm, so new variants break the build. (S1)
- No `ref` keyword; rely on match ergonomics. Empty arm `=> (),`. Don't `use Enum::*` locally. (S1)
- Prefer `if`/`match` over clever `bool::then`/`Option::filter` chains. (S1)
- Type-ascribe instead of turbofish: `let v: Vec<Cell> = it.collect();`. (S1)
- Careful with slice indexing `buf[i]` in input-handling code: it panics; use `.get(i)` where `i` comes from outside (PTY bytes, config). (S2)

## Module and file organisation
- Prefer existing files; new file only for a new logical component; avoid many tiny files. (S2)
- No `mod.rs`; use `foo.rs` + `foo/bar.rs`. (S2) Zed rule; rust-analyzer uses same style. Adopt.
- Order inside a file: `mod` decls first, then public items, then private; types before fns/impls; most important first, top-down; helpers below callers. (S1)
- Flat workspace: `crates/<name>/` one level deep, dir name == crate name, no nested crate trees, no `utils`/`common` dumping crate. (S6) Keep `src/` even for one-file crates. (S6)
- Internal crates `version = "0.0.0"`, `publish = false`. (S6)
- Put build/repo tasks in Rust (`cargo xtask`) not Makefile/shell. (S6) [Optional: only when scripts appear; PowerShell is fine on Windows-first.]
- No circular crate deps; check with `cargo depgraph`. (S8) Layering invariant (write it in ARCHITECTURE.md): `kestrel-pty`, `kestrel-term`, `kestrel-config` never depend on `kestrel-app`/GPUI. (S3 "invariants are often absences")
- Don't describe crate architecture/module maps in CLAUDE.md/AGENTS.md - goes stale; put coarse codemap in ARCHITECTURE.md (short, only stable things, names not hyperlinks); CLAUDE.md warns of traps. (S2, S3)
- Add an AGENTS/CLAUDE rule only if: non-obvious, repeatedly hit, specific. (S2)

## Visibility and API surface
- Default to private; widen to `pub(crate)` only when another module needs it; `pub` only for the crate's deliberate API. (S1 "scale of changes": new `pub` = scrutiny.)
- Struct fields: public if no invariant; if invariant -> private field, document, enforce in constructor, getter returns borrowed (`&str`, not `&String`). Never write setters. (S1)
- Avoid `pub use` re-exports in non-library code. (S1)
- Accept general types: `&[T]` not `&Vec<T>`, `&str` not `&String`, `&Path` not `&PathBuf`, `Option<&T>` not `&Option<T>`. (S1)
- Newtypes for distinct meanings (`Cols(u16)`, `Rows(u16)`, `PtyId`), not bare ints/bools. Flag sets via `bitflags`, not enums. (S9)
- Derive `Debug` on all types; `Debug` output never empty. (S9)
- Crate-level `#![deny(unreachable_pub)]` [unverified: not from sources; my suggestion] to make `pub(crate)` rule checkable.

## Error handling
- Libraries (`kestrel-pty/-term/-config`): `thiserror` enum per crate, variants describe what failed + carry source (`#[from]`/`#[source]`). Binary (`kestrel-app`): `anyhow::Result` + `.context("...")`. rust-analyzer uses anyhow everywhere (S1); Zed propagates with `?` (S2). Split is the common convention [unverified for thiserror, not in fetched sources].
- Messages lowercase-ish, no trailing period: `.context("failed to open ConPTY")`. (S1)
- `return Err(e)`, not `Err(e)?`. Prefer `anyhow::format_err!`/`bail!` over `anyhow!`. (S1)
- No `unwrap()`/`expect()` on fallible runtime input; propagate with `?`. `expect("reason")` only for true invariants. (S2)
- Never `let _ = fallible();`. Propagate, or log (`if let Err(e) = ... { tracing::warn!(...) }`), or match. Exception: `tx.send()` into a channel whose receiver closed at shutdown - comment why. (S2; exception is mine)
- Errors from background threads must reach the UI/log; a dead reader thread must not fail silently. (S2 "errors reach the UI")
- Validate args at boundaries (config parse, FFI, PTY input); return `Err`, don't panic. (S9, S1 "doesn't panic on bad input")

## Comments and docs
- Comment only WHY (non-obvious reason, platform quirk, spec reference), never what: `// increment i` is banned. No section-banner comments (`// ---- helpers ----`). (S2)
- Inline comments: full sentence, capital, final period. Same for doc comments (alacritty). (S1, S10)
- Doc comment on every `pub` item that isn't self-evident; document `# Errors`, `# Panics`, `# Safety` sections where relevant. (S9, S10)
- Every `unsafe` block gets `// SAFETY:` naming the invariant; wrap Win32/ConPTY FFI in a small safe wrapper module. [unverified: standard practice, not in fetched sources]
- Doc examples/doctests: skip in internal crates; set `doctest = false` (slow link per doctest). (S5)
- Markdown docs: one sentence per line. (S1)
- Don't edit CLAUDE.md inline during feature work; propose additions in PR text. (S2)

## Tests
- Unit tests: `#[cfg(test)] mod tests;` in a separate `tests.rs` file for internal crates (avoids recompiling lib when only tests change). (S5) Small files can keep inline `mod tests {}` - low stakes.
- Integration tests: one binary `tests/it/main.rs` with submodules, not N files in `tests/`. (S5)
- Data-driven: one `check(input, expected)` helper; each test is a 1-3 line call: `check(b"\x1b[31mA", &[cell('A', Red)])`. (S4)
- Expect/snapshot tests (`insta`/`expect-test`) for grid dumps and escape-sequence output. (S4, S8)
- Test behaviour at the boundary (feed bytes -> read grid), not private helpers; tests must survive internal rewrites. (S4)
- Keep the core pure (bytes in -> state out), I/O at the edge, so tests are fast and need no PTY. (S4)
- NO `sleep`/timeouts to wait for threads. Provide a join/flush/`recv_timeout` with a generous bound only as failure cutoff, or a sync handle. (S4) In GPUI tests use `cx.background_executor().timer()`, not `smol::Timer`. (S2)
- No `#[should_panic]`: assert `Err`/`None`. No `#[ignore]`: assert current behaviour + `// FIXME:` explanation. (S1)
- Minimal fixtures; raw unindented strings `r#"..."#` for multi-line. (S1)
- Slow/real-ConPTY tests behind env var or feature (`KESTREL_SLOW_TESTS`), run on CI; not `cfg`-hidden. (S4)
- Bug fix = regression test that fails before the fix. (S10 ref tests)
- Perf-sensitive code: benchmark throughput/latency on stable before and after (vtebench-style, typometer-style); don't claim speedups without numbers. (S10)
- Prefer `cargo nextest`; `--locked` in CI. (S8)

## Abstraction, generics, trait objects
- Functions and plain structs first; introduce a trait only with >=2 real implementors or a test seam you actually use. [synthesis of S1 "functions over objects", S9 "Functions with a clear receiver are methods"]
- Avoid generics at crate boundaries: they re-monomorphize in each caller. Take `&Path` not `impl AsRef<Path>`; keep a generic shell thin and delegate to a non-generic inner fn. (S1, S7)
- Prefer `&mut dyn FnMut(..)` over `impl FnMut` in non-hot cross-crate APIs; keep generics inside hot loops (grid ops). (S1) Disagreement note below.
- No builder/factory/manager/wrapper layers for a single call site. [mine, consistent with S1/S2 "avoid creative additions unless requested"]
- Don't add features, config options or abstractions beyond the task. (S2)
- Avoid tiny helper crates/deps; add a dependency only with a reason in the PR. Exceptions rust-analyzer allows: `itertools`, `either`. (S1)

## Struct / enum design
- Make illegal states unrepresentable: `enum Mode { Normal, AltScreen(AltState) }` not `bool alt + Option<AltState>`. (S1 "encode in types", S9 newtypes)
- Don't fake defaults with dummy states; `#[derive(Default)]` or no default. Prefer `Default` over zero-arg `new()`. `Vec::new()` not `vec![]`. (S1)
- Exhaustive matches on our own enums (no `_ =>`) so new variants force a compile error; `#[non_exhaustive]` unneeded in an app. (S1)
- Eagerly derive `Debug, Clone, PartialEq` where cheap; `Send + Sync` where possible (needed for thread/channel use). (S9)

## Allocation, clone, performance
- No `.clone()` to silence the borrow checker; fix ownership. Allowed: `Arc::clone`, handles (`Entity`, channel `Sender`). In async/closures scope clones in a block: `let tx = tx.clone(); move || ...`. (S2)
- Push allocation to the caller: take `String`/`Vec` by value if you'll store it; take `&str` if you only read; pass `&mut Vec` accumulators instead of returning fresh ones. (S1)
- Prefer iterators over collect-then-iterate; no `collect::<Vec<_>>()` just to count/check. (S1)
- `rustc_hash::FxHashMap/FxHashSet` over std maps for internal, non-attacker-controlled keys. (S1) Fits a terminal.
- Hot paths (PTY read -> parser -> grid -> render): no per-byte/per-cell allocation, no `format!`, no logging above `trace` inside loops; reuse buffers. [mine; consistent with S1 Performance]
- `#[inline]`: add reactively after profiling, only on small hot fns that cross crate boundaries; use `lto`/`codegen-units=1` in release profile instead of blanket inline. (S7)
- Zed: "correctness and clarity first; speed secondary unless specified" (S2) vs alacritty: benchmark every perf-affecting change (S10). Pick: clarity default, measure on the hot path.

## Concurrency (threads + channels)  [mostly synthesis; S2 for GPUI]
- All GPUI entity/UI state touched only on the foreground thread; background threads send messages, never hold `Entity` refs; use `WeakEntity` for back-references. (S2)
- Dropping a GPUI `Task` cancels it: store it in a field, `.detach()`, or await it. (S2)
- Bounded channels for PTY output unless backpressure is handled deliberately; document the choice. [mine, unverified]
- Every spawned thread: named (`thread::Builder::name`), has a documented shutdown path (channel close / flag), and is joined or its detachment justified. (S4 "don't spawn detached background work")
- Don't update an entity while it's being updated (panics). (S2)

## Imports
- Groups separated by a blank line: `std`, external crates (incl. workspace crates), `crate::`; `super::` avoided in favour of `crate::`. (S1) rustfmt `group_imports = "StdExternalCrate"` and `imports_granularity = "Module"` are nightly-only; checkable only by review.
- One `use` per crate (merge braces). `use std::fmt;` then `impl fmt::Display` (qualify `fmt`/`ops`/`io`). Qualify domain names (`ast::Struct`). (S1)
- No glob imports except `use super::*;` in test modules and preludes. (S1 implies)

## Macros
- Avoid declaring new macros unless a function/generic can't do it; follow API guidelines if you do (input resembles output, composes with attributes). (S9)
- Use `tracing`/`log` macros for output; no `println!`/`dbg!` in committed code. (S11)

## Logging
- Use one facade (`tracing` or `log`) with levels: `error` = user-visible failure, `warn` = recovered, `info` = lifecycle (spawned shell, resize), `debug/trace` = per-event. (S11; level semantics mine)
- Log-and-continue where an error is deliberately ignored (see Error handling). (S2 `.log_err()`)
- Log file location on Windows: `%LOCALAPPDATA%\Kestrel\logs` [mine].

## Assertions and invariants
- Assert liberally; internal invariants -> `debug_assert!` (free in release) in hot paths; in non-hot code prefer a recoverable check that logs (rust-analyzer's `never!`: log + continue in release, panic in tests). (S1)
- Never `assert!` on external input (PTY bytes, config, OS handles) - return `Err`. (S1)
- Document invariants where the field is declared; enforce in constructor. (S1)
- Checks as tests: formatting, no unused deps, license check, doc coverage can be `#[test]`s or CI steps. (S4, S8)

## Cargo.toml / dependency hygiene
- `[workspace.lints.clippy]` (and `[lints] workspace = true` in each crate); disable annoying lints centrally, with comment why. (S1)
- `[workspace.dependencies]` for every shared dep; crates use `dep = { workspace = true }` [mine, standard].
- Pin `Cargo.lock` in git (app); build/lint/test with `--locked`; review lockfile diff for surprise transitive deps. (S1, S8)
- Run `cargo-shear` (unused deps) and `cargo deny` (licenses/advisories) in CI. (S8; deny mine)
- Warnings = errors in CI: `cargo clippy --workspace --all-targets --all-features --locked -- -D warnings`, `cargo fmt --all --check`. (S8, S10, S12)
- Keep MSRV / `rust-toolchain.toml` explicit; bump deliberately. (S10, S11)
- `[profile.release]`: `lto`, `codegen-units = 1`, `panic = "abort"` only if no catch_unwind need [mine]. Dev: `[profile.dev.package."*"] opt-level` for parser-heavy deps if tests are slow [mine].
- Windows-only deps under `[target.'cfg(windows)'.dependencies]`; isolate `#[cfg(windows)]` code in one module per crate, not sprinkled. [mine]
- Don't hand-bump dep versions to "latest" in unrelated changes. [mine]

## Process / review comments that recur
- Style nits should not block; fix in follow-up. Extend the style doc instead of leaving one-off comments. (S1)
- Small PRs; split public-API changes into their own PR. (S1)
- Commit/PR titles describe user-visible effect, imperative, no trailing period; Zed forbids conventional-commit prefixes while rust-analyzer encourages `feat:/fix:` - our repo already uses conventional prefixes (git log), keep them. (S1, S2)
- Zed hard rule: never silently discard errors; never `unwrap`. Most-repeated reviewer theme. (S2)
- Don't @mention people in commit messages. (S1)

## Where sources disagree -> recommendation for Kestrel
- anyhow everywhere (rust-analyzer) vs typed errors: use thiserror in the three lib crates, anyhow in app.
- Inline `mod tests` vs separate `tests.rs`: separate file for crates > ~1k lines; inline for small files.
- `super::` vs `crate::`: use `crate::` (S1), but `use super::*;` in `#[cfg(test)]` modules.
- Comparison-direction (`<` only), `n_foos`, keyword renames (`strukt`): ignore as too pedantic; not machine-checkable.
- Speed vs clarity: Zed clarity-first; alacritty benchmark-first. For us: clarity everywhere except the PTY->grid->render path.
- Alacritty and ripgrep ban/limit AI contributions (S10, S8 policy) - irrelevant for a solo project, but implies: agent output must be human-reviewed; keep diffs minimal.
- "Avoid generics at boundaries" (S1) vs idiomatic `impl AsRef<Path>`: follow S1 inside the workspace (single owner, compile time matters).

## Not read / unverified
- tokio detailed contributing guide, ruff-specific docs, ripgrep source & BurntSushi's error-handling blog: not read.
- helix `docs/architecture.md`, wezterm internals: not read.
- Items tagged [mine]/[unverified] above are my synthesis, not found in a fetched source.
