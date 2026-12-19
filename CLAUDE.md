# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

Kestrel Terminal: a Windows-first terminal in Rust with Warp's workflow (blocks, input editor) and
no network, accounts or AI by default. The design is `docs/superpowers/specs/2026-12-18-kestrel-design.md`
(binding). Milestone plans are in `docs/superpowers/plans/`. Research behind the rules below, with
sources and a note on what is unverified, is in `docs/research/`.

## Commands

```
cargo build --workspace                       # debug build
cargo run --release -p kestrel-app            # run the terminal (binary: kestrel.exe)
cargo test --workspace                        # all tests
cargo test -p kestrel-term --test session     # one test file
cargo test -p kestrel-term --test session text_appears_on_screen   # one test
cargo fmt --check
cargo clippy --workspace -- -D warnings
powershell -File scripts/check-no-network.ps1 # privacy gate, must print "privacy check: ok"
```

CI (`.github/workflows/ci.yml`, windows-latest) runs fmt, clippy, test and the privacy check.
Run all four before saying a change is done. GitHub Actions are pinned to a full commit SHA
with the tag in a comment (SonarCloud fails the PR otherwise), and workflows keep
`permissions: contents: read`. Performance budgets are checked by `scripts/bench.ps1`
(added in M1 Task 12) against a release build.

## Architecture

Cargo workspace, `crates/*`, shared versions in the root `[workspace.dependencies]`.

- `kestrel-pty`: the `Pty` trait plus the ConPTY backend (`portable-pty`) and a `FakePty` behind
  the `test-support` feature. Sessions hold a `Box<dyn Pty>`, never a concrete ConPTY, so a ConPTY
  created by another process (Windows default-terminal handoff, later) can be attached.
- `kestrel-term`: one shell session. A reader thread feeds bytes to `alacritty_terminal`, a writer
  thread owns the PTY writer, and one bounded `async_channel` carries `SessionEvent`s to the UI.
  `Changed` is coalesced through an `AtomicBool` so at most one is ever queued. Produces a GPUI-free
  `Snapshot` of coloured runs. Later this crate also scans the byte stream for OSC 133/7 markers
  before the parser sees them (alacritty_terminal ignores OSC 133).
- `kestrel-config`: TOML config, keymap, profile auto-detection. No GPUI, no I/O beyond the config file.
- `kestrel-app`: the only crate that depends on `gpui`. Views, tabs, rendering, config watching.

Keep that boundary: logic that can be tested without a window goes in the lower crates.

## Performance

Before designing or writing a function on a hot path (PTY read, byte scan, parse, snapshot, render,
key input, startup, anything per frame or per cell), read `docs/performance.md` and design against
its numbered rules. Name the rules a design relies on in the plan or PR ("P2, P11, P18"), and record
before/after numbers for any change that claims to be faster (P38). Off the hot paths, clarity wins.

## Rust rules

Code style lives in `.claude/rules/rust-style.md`; it loads automatically when a `.rs` or
`Cargo.toml` file is opened. Read it before writing Rust if it has not loaded. The non-negotiables:

- No `unwrap()`, `expect()` or unchecked slice indexing on external input. Propagate with `?`.
- Never discard a `Result` with `let _ =`. Handle it, propagate it, or log it explicitly.
- Library crates return `thiserror` error enums; only `kestrel-app` may use `anyhow`.
- No `mod.rs` files: use `src/foo.rs` next to `src/foo/`.
- `unsafe` only in Windows FFI modules, each block with a `// SAFETY:` comment. Platform code goes
  behind `#[cfg(windows)]` with a non-Windows stub so the workspace still builds elsewhere.
- Every crate uses `license.workspace = true` (MIT OR Apache-2.0) and takes dependency versions from
  the workspace table. `gpui` and `gpui_platform` stay pinned with `=`; bump them in a commit of their own.
- New dependencies: check the privacy script still passes. Denied: reqwest, hyper, h2, ureq, curl,
  isahc, rustls, native-tls, openssl, tungstenite, async-tungstenite, quinn, surf. Type-only crates
  (`http`, `url`, `gpui_http_client`) are allowed. AI code goes in a separate crate behind a cargo
  feature and is never on the startup path.

## GPUI (pre-1.0, pinned 0.3.0)

- The API changes between versions and most online examples target Zed's in-repo gpui. Check
  signatures on docs.rs for 0.3.0 or in `C:\projects\term-spike\gpui-spike` before writing code.
- `Window` is not a context: pass `&mut Window` explicitly. Inside `entity.update(cx, |this, cx| ..)`
  use the inner `cx`; updating an entity that is already being updated panics.
- Call `cx.notify()` only when rendered state changed. Redraws are driven by `SessionEvent::Changed`
  through an async task awaiting the channel. No polling and no timers while idle (idle CPU budget ~0 %).
- Dropping a `Task` cancels it: store it in a field or `.detach()` it. Long-lived tasks hold a
  `WeakEntity` and treat `update` failure as "view is gone", not as a panic.
- Heavy work (git status, file reads, history search) goes in `cx.background_spawn`; the UI thread
  only applies the result.
- Draw the grid from an owned snapshot: lock the terminal, copy what is needed, unlock, then build
  elements. Never hold the terminal lock while laying out or painting.
- Keyboard features are actions bound in a key context; mouse features are handlers.

## alacritty_terminal and the session threads

- The reader thread holds the `FairMutex` for short bursts only (alacritty caps one hold at 64 KiB of
  input). The UI side takes the lock briefly to build a snapshot.
- Feed raw bytes to the parser; never `String::from_utf8` a read. Reads split UTF-8 characters and
  escape sequences.
- `Event::PtyWrite` replies (cursor position reports, colour queries) must go back to the PTY through
  the same writer as user input, in order. Ignoring them hangs vim, fish and others.
- Use the same `display_offset` for hit-testing and painting. Wide characters are a `WIDE_CHAR` cell
  plus a `WIDE_CHAR_SPACER`; skip spacers when painting and when extracting text.
- Resize the `Term` and the PTY together from one place, only when the grid size actually changed.
  Clamp to at least 2 columns x 1 row (minimised or zero-sized windows).

## ConPTY

- Do not detect child exit from reader EOF; on Windows before 24H2 EOF may never come. Use the
  process exit (`try_wait`) and then drain the reader.
- Keep the PTY writer alive for the whole session; dropping it can kill the child.
- Never close the pseudoconsole from the reader thread, and keep draining output until the close
  returns (older Windows blocks forever otherwise).
- A resize makes ConPTY repaint the whole screen into the output stream. Do not treat it as new output.
- ConPTY can delay, reorder or duplicate OSC sequences relative to text. Marker handling must
  tolerate any order and never assume a marker's position equals the cursor at arrival.

## Terminal security

- Output bytes never turn into commands, process launches or file opens. No feature may write
  attacker-controlled text back to the PTY: do not answer title reports (CSI 20/21 t), and keep
  every query reply fixed-format.
- Paste: normalise CRLF to CR, and strip `ESC[200~` / `ESC[201~` from pasted text before wrapping it
  in bracketed paste. In editor mode, a paste goes into the editor buffer and runs only on Enter.
- Strip C0/C1 and bidi control characters from titles before showing them. Cap OSC payload sizes
  and drop oversize sequences.
- OSC 52: clipboard write only, with a size cap. Never answer clipboard reads.
- OSC 8 links open only on Ctrl+click, show the real URI, and allow http, https and mailto only.
- OSC 7 / OSC 9;9 paths and OSC 133 data are untrusted: validate paths, never interpolate them into a
  shell command.

## Shell integration (M2)

- Hooks load after the user's profile and wrap the existing prompt (oh-my-posh, Starship, posh-git);
  they never replace it. A guard env var makes them idempotent in nested shells.
- Markers: `A` prompt start, `B` command start (switch to editor mode), `C` output start (raw mode),
  `D;<exit>` command end. Entering the alternate screen forces raw mode whatever the markers say.
- bash needs 4.4+ for `PS0`; capture `$?` first in `PROMPT_COMMAND`, append to existing
  `PROMPT_COMMAND`, wrap escapes in `\[ \]`. cmd has no exit code. Use a per-session nonce in markers
  so output cannot fake them.
- No markers means the classic terminal view (spec section 5.2). That is a normal state, not an error.

## Tests

- Unit-test through `FakePty`; integration tests may spawn real `cmd.exe`. No `sleep` in tests: wait on
  channels with a timeout so a hang fails CI instead of stalling it.
- Parser and marker tests feed each fixture whole and split at every byte; results must match.
- Security payloads (title report, clipboard read, paste end marker) get regression tests asserting
  nothing attacker-controlled reaches the PTY.
- Manual GUI checks listed in a plan task are part of that task; report them as not done if skipped.

## Environment

- Windows 11, system code page GBK. Read and write files as UTF-8 explicitly. Scripts print ASCII
  only. Test CJK, emoji and IME input; wide characters take 2 cells.
- Reference machine for budgets: Ryzen 5 5500U, integrated graphics, 16 GB. Budgets: first frame
  <= 200 ms, idle memory <= 60 MB per tab, idle CPU ~0 %.
- Git remote: `https://github.com/rekyb/kestrel-terminal.git` (public). Work on branches; `main`
  changes through pull requests.

## Writing

- Commits and pull requests carry no Claude attribution: no `Co-Authored-By` trailer and no
  "Generated with Claude Code" line.
- No emojis in the README or other docs.
- When a rule here proves wrong or missing, propose the change in the PR description. Add a rule
  only if it is specific, non-obvious and has bitten us.
