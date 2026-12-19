---
paths:
  - "**/*.rs"
  - "**/Cargo.toml"
---

# Rust style

Distilled from rust-analyzer's style guide, Zed's AGENTS.md, matklad's posts, the Rust API
Guidelines and the contributing guides of uv, Alacritty, Helix and WezTerm. Sources, and the
points where those projects disagree, are in `docs/research/2026-12-19-rust-style.md`.
Clarity comes first everywhere except the hot paths in `docs/performance.md`, where that file's rules win.

## Functions and control flow

- Return early instead of nesting: `let Some(row) = rows.get(i) else { return };`, not a pyramid of `if let`.
- If a `bool` or `Option` argument is a literal at every call site, make two functions. `draw(true)` is a smell.
- More than three optional or boolean parameters: pass an options struct, which does not implement `Default`.
- Check a precondition where it is used, and encode it in the type instead of taking `Option<T>` and bailing inside.
- Put the branch in the caller when every caller takes it; don't hide it in a helper.
- Prefer a free function `do_thing(a, b)` over `ThingDoer::new(a, b).run()`.
- A helper with one caller is a `{ }` block unless it needs `return` or `?`.
- Name complex conditions: `let at_prompt = marker == Marker::B && !alt_screen;`.
- Use `match` over `if let ... else`. On our own enums, list every variant (no `_ =>`), so a new variant breaks the build.
- No `ref` keyword (use match ergonomics), and no local `use Enum::*`.
- Prefer a plain `if` or `match` over `bool::then` / `Option::filter` chains when it reads more simply.
- Ascribe the type instead of a turbofish: `let runs: Vec<Run> = ...collect();`.

## Naming

- Full words: `snapshot`, `grid_size`, `reader`, never `s`, `gs`, `rdr`. Short names only for `cx`, `window`, `i` in tiny loops.
- Terminal acronyms are fine as words: `Pty`, `Osc`, `Sgr`, `Csi` (`OscScanner`, not `OSCScanner`).
- No `get_` prefix on getters. Conversions: `as_` for cheap borrows, `to_` for costly ones, `into_` when consuming.
- Constructors are `new` / `with_*`. GPUI parameters go in the order `window`, `cx`, then callbacks.
- Use newtypes for values that are easy to mix up (columns vs rows, viewport row vs grid line) where the plan's interfaces allow.

## Modules, files and visibility

- No `mod.rs`: use `src/foo.rs` plus `src/foo/bar.rs`.
- File order: `mod` declarations, then public items, then private items. Types come before impls, and callers before helpers.
- Default to private, then `pub(crate)`. Only a crate's deliberate API is `pub`. No `pub use` re-exports except those the plan names (`kestrel-term` re-exports `GridSize`).
- Struct fields are public only when there is no invariant to protect. Fields with an invariant are private, enforced in the constructor, and read through a getter that returns a borrow (`&str`, not `&String`). No setters.
- Accept the general type: `&[T]`, `&str`, `&Path`, `Option<&T>`, never `&Vec<T>`, `&String`, `&PathBuf` or `&Option<T>`.
- No generics at crate boundaries for convenience (`impl AsRef<Path>`): take `&Path`. Generics are fine inside hot loops.
- A trait needs at least two real implementations, or a test seam that a test actually uses. `Pty` with `ConPty` and `FakePty` qualifies.
- No builder, manager or wrapper layers around a single call site, and no options or features the task didn't ask for.

## Types

- Make illegal states unrepresentable: `enum Mode { Classic, Editor, Raw }`, not `bool editor` plus `bool raw`.
- `#[derive(Debug)]` on every type. Also derive `Clone`, `PartialEq` and `Eq` where they are cheap and meaningful.
- Implement `Default` when there is a real default; no dummy "empty" states. Use `Vec::new()`, not `vec![]`.
- Use bitflags for flag sets, not a bag of bools.

## Errors

- Library crates: one `thiserror` enum per crate. Each variant says what failed and keeps its source (`#[source]` / `#[from]`). `kestrel-app` uses `anyhow` with `.context("opening config file")`.
- Error messages are lowercase with no trailing period, and name the thing involved: `could not start {program}: {e}`.
- Never `unwrap()` or `expect()` on input from outside: PTY bytes, config, OS handles, user paths. `expect("reason")` only for a true invariant.
- Never `let _ = fallible();`. Propagate it, handle it, or log it. Exception: a `send` to a channel whose receiver is gone at shutdown, with a comment saying so.
- Errors on background threads must reach the log or the UI. A reader thread that dies silently is a bug.
- Return `Err` on bad external input. `assert!` only for our own invariants; use `debug_assert!` on hot paths.

## Comments and docs

- Comment why, not what: platform quirks, spec references ("ConPTY repaints on resize"), non-obvious invariants. No `// increment i`, no banner comments.
- Comments are full sentences with a capital and a final period.
- Doc comments on `pub` items whose behaviour isn't obvious from the signature. Add `# Errors`, `# Panics` and `# Safety` sections where they apply.
- Every `unsafe` block has a `// SAFETY:` comment naming the invariant it relies on, inside a small safe wrapper module.
- No doctests in internal crates (each one is a separate link): set `doctest = false` once a crate has doc comments with code.

## Tests

- Test behaviour at the crate boundary (bytes in, grid or events out), not private helpers, so tests survive rewrites.
- Keep the core pure (bytes in, state out) and push I/O to the edges, so most tests need no real PTY.
- Data-driven tests: one `check(input, expected)` helper, with each test a 1-3 line call.
- Use snapshot-style expected output (`expect-test` or `insta`) for grid dumps once they exceed a few lines.
- No `sleep`. Wait on a channel with `recv_timeout`, where the timeout is only a failure cutoff.
- No `#[should_panic]` (assert `Err` or `None` instead), and no `#[ignore]` (assert today's behaviour and add a `// FIXME:` saying why).
- A bug fix starts with a test that fails before the fix.
- Test file layout follows the plan (`crates/<crate>/tests/<area>.rs`). `use super::*;` is fine in `#[cfg(test)]` modules.

## Ownership and allocation

- Don't `.clone()` to silence the borrow checker; fix the ownership. Cloning `Arc`, `Entity`, `Sender` and other handles is fine, scoped in a block before a `move` closure.
- Push allocation to the caller: take `String` or `Vec` by value only when storing it, otherwise borrow. Pass `&mut Vec` accumulators instead of returning fresh vectors in loops.
- Iterate instead of collect-then-iterate. Never `collect::<Vec<_>>()` just to count or test.

## Imports, macros, logging

- Import groups separated by blank lines: `std`, external crates (workspace crates included), then `crate::`. Prefer `crate::` over `super::` outside tests. Merge imports per crate.
- Qualify generic module names at use: `use std::fmt;` then `fmt::Display`; same for `io`.
- No glob imports except `use super::*;` in tests.
- Don't write new `macro_rules!` when a function or generic would do.
- No `println!` or `dbg!` in committed code. Log levels: `error` is a user-visible failure, `warn` is recovered, `info` is lifecycle (spawn, exit, resize), `debug`/`trace` is per-event.

## Threads

- Every thread is named (`thread::Builder::new().name("pty-reader".into())`), has a documented shutdown path, and is joined, or the reason it is detached is commented.
- Background threads never touch GPUI entities. They send messages; the UI owns the state.

## Cargo

- Dependencies come from `[workspace.dependencies]` (`foo = { workspace = true }`). Windows-only dependencies go under `[target.'cfg(windows)'.dependencies]`.
- Don't bump dependency versions as a side effect of unrelated work, and review `Cargo.lock` diffs for surprise transitive crates.
- A new dependency needs a reason in the commit message and a passing privacy check.
