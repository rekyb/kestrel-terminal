# Kestrel Terminal — design

Date: 2026-12-18 · Status: draft for approval

**Name:** Kestrel Terminal · repo and crate `kestrel-term` · command `kestrel` · config `%APPDATA%\kestrel\`.
Known collision: ASP.NET Core's web server is also called Kestrel; "Terminal" in the product name keeps it findable.

## 1. Intent

A terminal for Windows that feels like **Windows Terminal with Warp's UI/UX**, without Warp's
AI and cloud layer, which the author finds makes Warp slow. Written in Rust. The author will
use it as their daily terminal and publish it as open source.

The pitch, in one line: *Warp's way of working, at native-terminal speed, with nothing phoning home.*

## 2. Goals, non-goals, anti-goals

**Goals**
- Fast: opens fast, types without lag, idles at ~0 CPU, small memory. Measured, not claimed (§7).
- Warp-style workflow: a real input editor at the bottom, command **blocks**, a status footer,
  keyboard-first navigation.
- A workspace around the terminal: folder tree, file viewer (Markdown, images, source code), git diff review.
- Runs the shells people already use on Windows: PowerShell 5.1, PowerShell 7, cmd, Git Bash, WSL.
- Good open-source citizen: clear license, plain-text config, easy to build.

**Non-goals (for now)**
- macOS/Linux releases. Code stays portable (§5.1) so contributors can port it later.
- Accounts, sync, sharing, collaboration, "drive" features.
- A plugin marketplace.
- Being a code editor. The viewer is read-only.

**Anti-goals: failure even if it "works"**
- Any network call, telemetry or login in the default build or default config.
- AI code anywhere on the startup path, or running when the user hasn't turned it on.
- Startup or typing latency that regresses past the budgets in §7 without anyone noticing.
- Breaking real shell usage (vim, ssh, password prompts, PSReadLine-dependent scripts) to make the editor work.

## 3. Constraints

- Windows 11 first; ConPTY is the only PTY on Windows and is the throughput ceiling (spike: ~3 s
  to dump 50k lines in every UI tried).
- Rust stable (GPUI tracks latest stable; no MSRV promise).
- GPUI is pre-1.0: expect breaking changes on upgrades; pin versions, upgrade deliberately.
- Low-end hardware matters: reference machine for budgets is a Ryzen 5 5500U with integrated Radeon graphics and 16 GB RAM.
- License: dual MIT / Apache-2.0.

## 4. Approaches considered (UI foundation)

| | Approach | Trade-off |
|---|---|---|
| **A ✔** | **GPUI (Zed's framework) + `gpui-component`** | Same model as Warp (Rust, GPU, retained). Ready widgets: input/editor, tree, tabs, docks, Markdown. Pre-1.0 API churn; thin docs. |
| B | iced 0.14 | Stable, friendly. Fewer editor-grade widgets → more built by hand. On its GPU backend used ~200 MB on the reference machine. |
| C | Own framework on wgpu + winit | Full control; roughly a year of UI plumbing before features. |
| ✗ | Tauri / Electron / webview | Reintroduces the slowness this project exists to avoid. |
| ✗ | egui | Weaker for a polished, text-heavy app and IME. |

**Picked: A.** Chosen by the author after a throwaway spike (`C:\projects\term-spike`, same
terminal core under both UIs, reference machine):

| | GPUI | iced (wgpu) | iced (software) |
|---|---|---|---|
| First frame | ~155 ms | ~420 ms | ~52 ms |
| Idle memory | 38 MB | ~200 MB | 24 MB |
| Peak memory, 50k-line dump | 67 MB | ~234 MB | 53 MB |
| CPU for 50k-line dump | 1.8–2.0 s | ~2.2 s | 4.0–4.4 s |
| Idle CPU | ~1.2 % of one core | 0 % | 0 % |

Known GPUI issue to chase early: two GPUI-internal threads use ~1.2 % of a core while idle (§9, risk R1).

## 5. Decided design

### 5.1 Core stack
- **PTY:** `portable-pty` (ConPTY on Windows, Unix PTYs elsewhere).
- **Terminal emulation:** `alacritty_terminal` (VT parsing, grid, scrollback, reflow).
- **UI:** `gpui` + `gpui_platform`, with `gpui-component` for widgets.
- One PTY reader thread and one writer thread per session; UI is woken through a coalescing
  channel (at most one pending "screen changed" message), never by polling. This pattern is proven in the spike.

### 5.2 Shell integration (required)
Small hook scripts, shipped inside the binary and injected when a shell starts, emit **OSC 133**
markers (prompt start, command start, output start, command end + exit code) and **OSC 7**
(current directory).

| Shell | Support |
|---|---|
| PowerShell 5.1 / 7 | Full (override `prompt`, PSReadLine-aware) |
| bash (Git Bash, WSL) | Full (`PROMPT_COMMAND` + DEBUG trap / `PS0`) |
| zsh, fish (WSL) | Full |
| cmd | Reduced: prompt marker via `PROMPT` `$E` escapes only, so no reliable command-end/exit code. Blocks are approximate and the editor still works. |

`alacritty_terminal` ignores OSC 133, so the PTY byte stream is **scanned for OSC 133/7 before it
reaches the parser**. Markers drive the block model and the input mode.

**When no markers arrive** *(Claude's call)*: hooks fail to load (Constrained Language Mode,
AppLocker, a broken rc file), a profile runs something unhooked (Python REPL, nushell, serial),
or a nested shell is started from a hooked one (`wsl` typed in pwsh). The tab then falls back to
a **classic terminal view**: one plain grid with no blocks and no editor, keys going straight to
the PTY, exactly like Windows Terminal. This is a first-class view, not an error state. M1
builds it first, and blocks/editor are layered on top in M2/M3. When markers return (the nested
shell exits), the tab switches back. Injecting hooks into nested shells, as Warp does, is out of
tier 1.

### 5.3 Blocks
- A block = one command + its output + metadata (command text, cwd, start/end time, exit code).
- Rendered as a vertical list of blocks above the input editor: header (cwd, command, ✓/✗,
  duration), body (output), red accent on failure.
- Interactions: click to select; copy command / output / both; jump prev/next block; collapse;
  re-run; edit-and-run; search within one block.
- Only on-screen blocks are laid out and drawn (virtualised list).
- Full-screen programs (alternate screen: vim, htop, less) take over the whole pane while they
  run; when they exit, the block shows a one-line summary.

### 5.4 Input editor (Warp style)
- A real multi-line text editor pinned at the bottom: mouse selection, standard shortcuts,
  undo/redo, Shift+Enter for a new line.
- **Two modes, switched automatically:**
  - *Editor mode:* when a prompt marker says the shell is waiting. Keys go to the editor;
    Enter sends the command to the shell.
  - *Raw mode:* while a command runs, or when an alternate-screen app is active. Every key goes
    straight to the PTY (vim, ssh, password prompts, interactive installers).
- **The user's prompt and profile (decided by the author):** profiles and rc files load in full,
  as normal. The hook loads **after** them and **wraps** the user's existing prompt (oh-my-posh,
  Starship, posh-git, custom), adding the markers. By default the wrapped prompt's output is
  hidden and the editor's context line (cwd, git branch) takes its place. A setting
  (`show_shell_prompt = true`) shows the user's own prompt above the editor instead. Hook
  injection therefore has to run after the user's profile in every shell (e.g. pwsh
  `-NoExit -Command` after profile, bash `--rcfile` that sources `~/.bashrc` first, zsh
  via a temporary `ZDOTDIR` that sources the real one).
- **Completions (tier 1):** file paths, command history, executables on PATH. Shell-native
  completions (asking PowerShell/bash) come later.
- Accepted trade-off: PSReadLine features (prediction, its key bindings) don't apply in editor mode.

### 5.5 Window, tabs, profiles
- Tabs with keyboard navigation; each tab is one shell session. Split panes are out of tier 1.
- **Windows default-terminal handoff** (opening when PowerShell or cmd is launched from Start
  or Win+R, via the COM interface Windows Terminal uses) is **later, not tier 1** (decided by the
  author). The session layer must still allow it: a session wraps a PTY handle behind a trait, so
  it can later attach to a ConPTY created by someone else, not only one made by `portable-pty`.
- **Profiles** auto-detected: PowerShell 5.1, PowerShell 7, cmd, Git Bash, each WSL distro;
  plus custom profiles in config.
- **Status footer:** shell name, cwd, git branch + dirty state, last exit code. An "AI" indicator
  appears **only** if an AI plugin is enabled.
- Git info is computed off the UI thread and refreshed when the cwd changes or files change.

### 5.6 Keyboard shortcuts
Every action is a named command, bound in a keymap file. Defaults follow Windows Terminal and
VS Code habits (e.g. Ctrl+Shift+T new tab, Ctrl+Tab next tab, Ctrl+Shift+P command palette,
Ctrl+↑/↓ previous/next block, Ctrl+B folder tree). Ctrl+C copies when there's a selection and
interrupts otherwise, as in Windows Terminal. A command palette lists every command.

### 5.7 Workspace panels (tiers 2–3)
- **Folder tree:** side panel, follows the active tab's cwd. Opening a file shows it in the viewer.
- **Viewer (read-only):** Markdown rendered, images, source code with syntax highlighting.
- **Code review panel:** git diff of the working tree vs HEAD, file by file. Read-only in tier 3; staging comes later.
- Panels are **loaded only when first opened** and cost nothing before that.

### 5.8 Themes (tier 3)
VS Code-style theme files (decided by the author, "for now"): JSON files that define the UI
colours and the 16 ANSI colours, close to VS Code's theme format. Importing existing VS Code
themes (their `terminal.ansi*` and editor colours) is a goal, so the large catalogue of existing
themes works. The format may change later.

### 5.9 Optional AI (tier 4)
- Lives in a separate crate behind a **cargo feature** and a **runtime opt-in**. The default build
  has no AI code and no networking crates.
- Local (e.g. an Ollama/llama.cpp HTTP endpoint) or online (user-supplied API key) model.
- The agent can read blocks and propose commands. **Nothing runs without the user confirming.**
- Never started at launch; loaded when the user first invokes it.

### 5.10 Config
- One TOML file in `%APPDATA%\kestrel\config.toml` (profiles, keymap, font, theme, scrollback);
  reloaded live when saved.
- No hidden state beyond history and window layout, stored next to it.

### 5.11 Privacy promise (README)
No account, no telemetry, no update pings, no network access unless an AI plugin is turned on.
CI enforces it: the default build's dependency tree must not contain networking crates.

## 6. Delivery tiers

Each tier ends with a terminal the author can use daily.

1. **Tier 1: daily-usable terminal.** In milestone order:
   - M1: GPUI window, ConPTY session, colour rendering, scrollback, selection/copy/paste, tabs, profiles, config.
   - M2: shell hooks, block model and block UI, raw/editor mode switching.
   - M3: input editor, completions, status footer, keymap and command palette.
2. **Tier 2:** folder tree, file viewer.
3. **Tier 3:** code review panel, themes.
4. **Tier 4:** optional AI plugin.

## 7. Performance budgets (reference machine, release build)

| Metric | Budget |
|---|---|
| Launch → first frame | ≤ 200 ms (spike: ~155 ms) |
| Keypress → on screen, editor mode | ≤ 1 frame at 60 Hz (local echo) |
| Keypress → on screen, raw mode | measured and published, not a release gate (round trip through ConPTY and the shell) *(Claude's call)* |
| Idle CPU, one tab at the prompt | ~0 % (see R1) |
| Idle memory, one tab | ≤ 60 MB |
| 50k-line dump | no worse than ConPTY's ceiling; UI stays responsive |
| Scrollback | capped per tab (default 10k lines); old blocks compressed or spilled to disk |

Budgets are checked by a benchmark script (derived from the spike's `measure.ps1`). The author
runs it on the reference machine before each release and commits the results to the repo. A
self-hosted CI runner can come later *(Claude's call)*. Hosted CI runs the same script on every
PR as a rough regression signal, not a hard gate.

## 8. Testing
- Unit: OSC 133/7 stream scanner (including markers split across reads), key → byte mapping,
  completion sources, config parsing.
- Integration: real ConPTY sessions with each shell hook, checking that blocks and exit codes come out right.
- Mode-switch cases: vim, ssh, `Read-Host -AsSecureString`, a long-running command reading stdin.
- Performance: the §7 benchmark.

## 9. Risks
- **R1. GPUI idle CPU (~1.2 % of a core).** Investigate in M1; if not fixable via settings,
  report upstream or patch.
- **R2. GPUI API churn.** Pin versions; upgrade on purpose, one bump at a time.
- **R3. ConPTY quirks:** it rewrites some sequences, re-sends the screen on resize and can
  reorder markers relative to output. The marker scanner must tolerate this; test early in M2.
- **R4. Multi-line commands in editor mode.** Sending them to PowerShell/bash without partial
  execution needs care (bracketed paste or per-shell handling).
- **R5. No-GPU machines** (VMs, some remote desktops). GPUI's behaviour is untested there; a
  software fallback may be needed later.

## 10. Open: for the author
Nothing open.

## 11. Left to the builder
Crate/module layout, choice of syntax highlighter (tree-sitter vs syntect), git library (gix vs
git2), Markdown renderer (gpui-component's vs pulldown-cmark), history storage format, exact
default keymap, block-to-grid mapping (one grid per block vs one grid with marker ranges).
