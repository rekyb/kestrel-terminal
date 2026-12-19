# Kestrel Terminal: Rust / GPUI / alacritty_terminal research
Legend: [V] = read in the cited source this session; [U] = general knowledge, NOT verified this session (re-check before relying on it).
Short refs: GPUI-docs = https://docs.rs/crate/gpui/0.3.0/source/docs/ ; ZED-AGENTS = https://raw.githubusercontent.com/zed-industries/zed/main/AGENTS.md

## 1. GPUI (gpui 0.3.0)
- [V] gpui is pre-1.0; the docs say breaking changes between versions are expected. Pin exact versions (`=0.3.x`) for gpui and gpui_platform and upgrade deliberately. https://docs.rs/gpui/0.3.0/gpui/
- [V] No official 0.2 -> 0.3 migration guide or CHANGELOG found. The 0.3.0 crate source has no CHANGELOG file. https://docs.rs/crate/gpui/0.3.0/source/
- [U] Community forks (gpui-ce) say `AppContext` is gone, `App` replaces it, and `Context<T>` replaces `ModelContext<T>`. This comes from a fork's notes and may not match crates.io gpui. https://docs.rs/crate/gpui-ce/0.3.3/source/AGENTS.md
- [V] Model: `App` owns all entity data. `Entity<T>` is a handle. `Context<T>` derefs to `App`. `Window` is NOT a context, so pass `&mut Window` explicitly into render and handlers. GPUI-docs/contexts.md
- [V] An entity that implements `Render` is a view. Views build element trees from plain Rust state (no virtual DOM). Mutate state, then call `cx.notify()` to schedule a redraw. https://docs.rs/gpui/0.3.0/gpui/
- [V] Call `cx.notify()` only when a change affects rendering. Zed does the same. ZED-AGENTS
- [V] Never update an entity that is already being updated. It panics at runtime (re-entrancy). Inside an `update` closure use the closure's inner `cx`, not the outer one. ZED-AGENTS
- [V] Use `cx.defer`/`defer_in` to move work to the end of the current effect cycle when re-entrancy is likely. https://docs.rs/gpui/0.3.0/gpui/struct.Context.html
- [V] Spawn: `cx.spawn(async move |this, cx| ...)` runs on the foreground (UI) thread. `this` is a `WeakEntity<T>` and `cx` is `&mut AsyncApp`. Use `cx.spawn_in(window, ...)` when you need a window. https://docs.rs/gpui/0.3.0/gpui/struct.Context.html
- [V] Anything heavy goes in `cx.background_spawn(...)`. A foreground task awaits it, then updates the entity. ZED-AGENTS
- [V] Dropping a `Task` cancels it immediately. Store it in a struct field, or call `.detach()` / `.detach_and_log_err(cx)`. https://docs.rs/gpui/0.3.0/gpui/struct.Task.html
- [V] Async contexts are fallible, because the app or window can be gone. `WeakEntity::update` returns `Result`. Propagate with `?` or log, never `unwrap`. GPUI-docs/contexts.md, ZED-AGENTS
- [V] Hold only `WeakEntity` in long-lived tasks so they don't keep views alive. `spawn_in` docs say this explicitly. https://docs.rs/gpui/0.3.0/gpui/struct.Context.html
- [V] Never `let _ =` a fallible result. Use `?`, `.log_err()` or `if let Err`. ZED-AGENTS
- [V] `uniform_list` renders only the visible subset of equal-height items. Give its container a bounded height. https://docs.rs/gpui/0.3.0/gpui/
- [V] `StyledText::new(text).with_runs(Vec<TextRun>)`: the caller must set the correct style per run. `with_font_family_overrides` ranges must be sorted, non-overlapping, and on char boundaries. https://docs.rs/gpui/0.3.0/gpui/struct.StyledText.html
- [U] A terminal grid is better drawn with a custom `Element` that paints per-line text runs and background rects (Zed's terminal_element), not a div tree per cell. Reuse buffers across frames. Zed source: https://github.com/zed-industries/zed/tree/main/crates/terminal_view/src (not opened this session)
- [V] Actions: `actions!(namespace, [A, B])` for unit actions, or `#[derive(Action)]`. Handle with `.on_action(cx.listener(|this, a, window, cx| ...))` and scope with `.key_context("Terminal")`. Keymap entries reference the action by "namespace::Name". GPUI-docs/key_dispatch.md
- [V] Design keyboard features as actions in a key context. Mouse features are click handlers. GPUI-docs/key_dispatch.md
- [U] Focus: keep a `FocusHandle` in the view (`cx.focus_handle()`), call `.track_focus(&handle)` in render, and focus with `window.focus(&handle)`. The key_dispatch.md page did not cover focus, so check the `focus_handle` docs. https://docs.rs/gpui/0.3.0/gpui/struct.FocusHandle.html (not opened)
- [V] Zed rule: no `mod.rs`, use `src/foo.rs`. Avoid `unwrap`, check indexing. ZED-AGENTS

## 2. alacritty_terminal 0.26 (docs: https://docs.rs/alacritty_terminal/0.26.0/alacritty_terminal/)
- [V] `Term::new(config, &dimensions, event_proxy)` where `event_proxy: impl EventListener`. `Config.scrolling_history` defaults to 10000, and the alt grid has 0 history. https://raw.githubusercontent.com/alacritty/alacritty/master/alacritty_terminal/src/term/mod.rs
- [V] `FairMutex`: `lock()` is fair. `lock_unfair()` and `try_lock_unfair()` are the unfair variants. `lease()` reserves the lock. The fair lock exists so the reader thread can't starve the UI thread. https://docs.rs/alacritty_terminal/0.26.0/alacritty_terminal/sync/struct.FairMutex.html
- [V] Alacritty's own PTY reader caps its lock hold: `MAX_LOCKED_READ` = 65535 bytes per lock hold, and `READ_BUFFER_SIZE` = 1 MiB. It uses `try_lock_unfair`, and only blocks once 1 MiB is buffered. Copy this pattern if you write your own reader loop. https://raw.githubusercontent.com/alacritty/alacritty/master/alacritty_terminal/src/event_loop.rs
- [V] Lock briefly in the UI. Lock, snapshot cells into an owned structure, unlock, then paint. Zed does the same: `sync()` locks, drains events, and builds `Content { cells, cursor, mode, selection, display_offset, ... }`. Rendering reads the cached `Content`. https://raw.githubusercontent.com/zed-industries/zed/main/crates/terminal/src/terminal.rs
- [V] Zed uses `lock_unfair()` for UI-side reads and `lock()` for user-input paths like `mouse_down`. Zed's events can't deadlock with the term lock because `EventListener::send_event` only pushes into an unbounded channel. Same source.
- [V] EventListener pattern: the listener forwards `Event` into an unbounded channel. Zed batches in a `cx.spawn` loop: handle the first event immediately, then drain for 4 ms or 100 events, coalesce `Wakeup`s, `terminal.update(...)`, then `yield_now()`. Copy this to keep idle CPU ~0% and bound redraw rate. Same source.
- [V] Event variants (0.26): `Wakeup`, `Title`, `ResetTitle`, `PtyWrite(String)`, `ColorRequest`, `ClipboardLoad`, `ClipboardStore`, `TextAreaSizeRequest`, `CursorBlinkingChange`, `MouseCursorDirty`, `Bell`, `Exit`, `ChildExit`. https://docs.rs/alacritty_terminal/0.26.0/alacritty_terminal/event/enum.Event.html
- [V] Gotcha, PtyWrite replies: `PtyWrite`, `ColorRequest`, `ClipboardLoad` and `TextAreaSizeRequest` all need a reply written to the PTY (DSR/CPR, OSC 10/11, etc.). If you ignore them, apps like vim and fish hang or misrender. Route them through the same ordered writer as user input. Zed does this via `write_to_pty`. Same Zed source.
- [V] Zed's `write_input` first scrolls to bottom and clears the selection, then writes. https://raw.githubusercontent.com/zed-industries/zed/main/crates/terminal/src/terminal.rs
- [V] `renderable_content()` returns `display_iter`, `selection`, `cursor`, `display_offset`, `colors`, `mode`. The iterator borrows the term, so collect into owned cells before dropping the lock. term/mod.rs
- [V] `display_offset` = scrollback offset. Cell lines are in grid coordinates (negative lines are scrollback). Convert with `point_to_viewport`/`viewport_to_point` and use the SAME offset snapshot for mouse hit-testing and painting. Zed reads `last_content.display_offset` in mouse handlers. term/mod.rs, Zed source.
- [V] Wide chars: a double-width char is a `WIDE_CHAR` cell followed by a `WIDE_CHAR_SPACER` cell. Skip spacer cells when painting and when extracting text. The cursor on a wide char is shifted onto the wide cell. Draw wide cells at 2 cell widths. term/mod.rs
- [V] Selection: `term.selection` is a pub field. Use `selection_to_string()` for copy. It clears on column resize and on alt-screen swap. Zed ignores drag under 2.0 px and computes copy text lazily. term/mod.rs, Zed source.
- [V] Damage: `term.damage()` then `reset_damage()` allow partial redraw. Vi cursor and selection are NOT included in damage, so track them yourself. Full damage is forced when `display_offset` changes. term/mod.rs
- [V] Resize: `Term::resize` is a no-op if unchanged. Zed coalesces pending resize events and skips PTY resize for sub-cell changes. Resize the PTY and the term together, from one place. Zed source.
- [V] Zed vendors a fork of alacritty_terminal via git (`zed-industries/alacritty`, pinned rev), not crates.io. Expect API drift vs crates.io 0.26. https://raw.githubusercontent.com/zed-industries/zed/main/Cargo.toml
- [V] `alacritty_terminal::event_loop::EventLoop` does its own PTY I/O via alacritty's `tty` module. With portable-pty you must run your own reader thread. Feed bytes through `vte::ansi::Processor::advance(&mut term, bytes)` under a brief lock. event_loop.rs confirms the lock pattern.
- [U] Exact `Processor` type and path in 0.26 not checked. Look at `alacritty_terminal::vte::ansi::Processor` in docs.
- [V] portable-pty: `MasterPty::try_clone_reader()` / `take_writer()`; the reader blocks. Put it on a dedicated `std::thread`, not the async executor. https://docs.rs/portable-pty/0.9.0/portable_pty/
- [U] ConPTY gotchas not verified: reader EOF only arrives after the child exits and the pty is dropped, so drop the master/writer on teardown to unblock the reader thread. Verify with a test.

## 3. Workspace conventions
- [V] Declare lints once: `[workspace.lints.clippy]` and `[workspace.lints.rust]`. Each member crate needs `[lints] workspace = true`. https://doc.rust-lang.org/cargo/reference/workspaces.html#the-lints-table (workspaces page, not opened; the lint table shape confirmed via clippy page)
- [V] Use `priority = -1` for lint groups so individual lints override them: `pedantic = { level = "warn", priority = -1 }`. https://doc.rust-lang.org/clippy/lint_configuration.html
- [V] Panic-avoidance lints (`unwrap_used`, `expect_used`, `indexing_slicing`, `panic`) are in `restriction` and off by default. Enable them at warn/deny. Use `allow-unwrap-in-tests` / `allow-expect-in-tests` / `allow-indexing-slicing-in-tests` in clippy.toml. https://doc.rust-lang.org/clippy/lint_configuration.html
- [V] Zed denies `dbg_macro`, `todo`, `redundant_clone`, and allows `type_complexity`, `too_many_arguments`. A sane baseline to copy. https://raw.githubusercontent.com/zed-industries/zed/main/Cargo.toml
- [V] Zed release profile: `lto = "thin"`, `codegen-units = 1`, `debug = "limited"`. Same Cargo.toml. Consider `panic = "abort"` only if you do not need catch_unwind; [U] it shrinks binaries and helps the 60 MB budget.
- [U] Errors: `thiserror` enums in libs (kestrel-pty/term/config) so callers can match. `anyhow` only in kestrel-app. Don't expose anyhow in lib APIs. https://rust-lang.github.io/api-guidelines/ (C-GOOD-ERR) (not opened)
- [V] Zed practice: propagate with `?`, never `let _ =` on a Result, `.log_err()` to ignore visibly, surface async failures to the UI. ZED-AGENTS
- [U] Unsafe: `unsafe_code = "forbid"` in kestrel-term/config/pty. Allow only in a small Windows FFI module with `// SAFETY:` comments and `clippy::undocumented_unsafe_blocks = "deny"`. https://rust-lang.github.io/rust-clippy/master/index.html#undocumented_unsafe_blocks (not opened)
- [U] Logging: `tracing` + `tracing-subscriber` with an `EnvFilter`. Log to a file under `%LOCALAPPDATA%` (non-blocking appender). Libs emit events only and never init a subscriber. gpui itself uses `log`, so also add `tracing-log` bridging if you want gpui's logs. https://docs.rs/tracing/ (not opened)
- [U] Tests for threaded code: no `sleep`. Use channels with `recv_timeout`, join handles with a bounded wait, and deterministic fake PTY/reader traits. Wrap every blocking wait in a timeout so CI fails instead of hangs. gpui's `TestAppContext` + `run_until_parked` is the Zed approach for UI tests. Zed source uses `simulate_random_delay()` under cfg(test) in its event batching.
- [U] Windows code: gate with `#[cfg(windows)]` in one module per crate (`mod windows;`) behind a trait, with a stub for other targets so `cargo check` works on CI Linux. Use `cfg(target_os = "windows")` for FFI deps in `[target.'cfg(windows)'.dependencies]`.
- [V] Avoid panics in UI paths: use `WeakEntity::update(..)?`, avoid indexing the grid by raw `usize`, handle `Option` from the renderer, never `unwrap` in handlers. ZED-AGENTS
- [U] Perf budget hygiene: no timers or polling when idle (event-driven wake from the PTY channel only; cursor blink via one gpui timer task that is dropped when unfocused). Measure first frame with a `tracing` span.

## Not verified / gaps
- gpui 0.2 -> 0.3 exact API diffs (no official guide found).
- Whether crates.io `gpui` 0.3 + `gpui_platform` 0.3 still needs a Windows-specific setup (e.g. `Application::new()` vs `gpui_platform::application()`). Check the 0.3.0 `examples/` dir: https://docs.rs/crate/gpui/0.3.0/source/examples/
- Focus-handle API details, key binding registration (`cx.bind_keys`) signatures in 0.3.
- Zed's `terminal_view` element (cell painting, batching of same-style cells) was not read.
- ConPTY-specific behaviours (resize races, EOF on exit, alt-screen quirks) are unverified.
- gpui-component compatibility with gpui 0.3.
- Several [U] items above are from memory; the rest of the repo docs 404'd on raw GitHub (`crates/gpui/docs/*` on main, `.rules`).
