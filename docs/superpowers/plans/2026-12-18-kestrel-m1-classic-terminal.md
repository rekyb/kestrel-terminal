# Kestrel Terminal — M1 (classic terminal) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A daily-usable classic terminal for Windows: GPUI window, ConPTY sessions, colours, scrollback, selection/copy/paste, tabs, auto-detected profiles and a live-reloaded TOML config. No blocks and no input editor yet; this view is also the permanent fallback for tabs without shell markers (spec §5.2).

**Architecture:** Cargo workspace of four crates. `kestrel-pty` hides the PTY behind a trait (spec §5.5: the session layer must later accept a ConPTY created by someone else). `kestrel-term` owns one shell session: a reader thread feeding `alacritty_terminal`, a writer thread, and a coalescing "changed" channel (spike pattern, spec §5.1). It also produces a GPUI-free `Snapshot` of coloured runs. `kestrel-config` parses config, keymap and profiles. `kestrel-app` is the only crate that touches GPUI.

**Tech Stack:** Rust stable, `gpui` 0.3 + `gpui_platform` 0.3, `alacritty_terminal` 0.26, `portable-pty` 0.9, `async-channel` 2, `serde` + `toml`, `notify` (file watching), `dirs` (config path).

**Spec:** `docs/superpowers/specs/2026-12-18-kestrel-design.md`. Reference code for the exact library APIs (throwaway, do not copy wholesale): `C:\projects\term-spike\term-core\src\lib.rs`, `C:\projects\term-spike\gpui-spike\src\main.rs`.

## Global Constraints

- Platform: Windows 11 first. Use only crates that also build on macOS/Linux, except behind `#[cfg(windows)]`.
- Product name in UI: "Kestrel Terminal". Crate prefix `kestrel-`. Binary name `kestrel`. Config: `%APPDATA%\kestrel\config.toml`.
- License: dual MIT / Apache-2.0 (`license = "MIT OR Apache-2.0"` in every crate).
- Pin `gpui = "=0.3.0"` and `gpui_platform = "=0.3.0"` (spec R2: upgrade deliberately).
- **Privacy:** the default build must not depend on any network-transport crate. Deny list: `reqwest hyper h2 ureq curl isahc rustls native-tls openssl tungstenite async-tungstenite quinn surf`. Type-only crates (`http`, `url`, `gpui_http_client`) are allowed. No AI code in M1.
- Budgets (spec §7, reference machine Ryzen 5 5500U, release build): launch → first frame ≤ 200 ms; idle memory one tab ≤ 60 MB; idle CPU ~0 %; default scrollback 10 000 lines.
- Text files are UTF-8. Never print to a console assuming the GBK code page.
- Commits: no Claude attribution lines (author's global rule).

## Review Focus

1. **Profile command missing** (pwsh uninstalled but still in config, typo in a custom profile): the tab shows "Could not start <program>: <error>" and the app keeps running. Pinned in Task 2 (spawn error) and Task 10 (error tab).
2. **Window resized to zero or minimised:** no panic; the grid is clamped to at least 2 columns × 1 row. Pinned in Task 8.
3. **CJK, emoji and IME input** (the author's system code page is GBK): typed text goes to the shell as UTF-8, and wide characters take 2 cells without shifting the rest of the line. Pinned in Tasks 6 and 7.
4. **Paste of hostile or multi-line text:** CRLF is normalised to CR, and an embedded `ESC[201~` cannot end bracketed paste early. Pinned in Task 7.
5. **Config file invalid at startup or during a live edit:** start with defaults (or keep the last good config) and show the error in a banner. Never crash. Pinned in Tasks 3 and 11.

---

### Task 1: Workspace, licences, README, CI and privacy check

**Files:**
- Create: `Cargo.toml`, `rust-toolchain.toml`, `.gitignore`, `LICENSE-MIT`, `LICENSE-APACHE`, `README.md`
- Create: `crates/kestrel-pty/Cargo.toml` + `src/lib.rs`, same for `kestrel-term`, `kestrel-config`, `kestrel-app` (`src/main.rs`, `[[bin]] name = "kestrel"`)
- Create: `scripts/check-no-network.ps1`, `.github/workflows/ci.yml`

**Interfaces:**
- Produces: workspace members `crates/*`; `[workspace.dependencies]` holding every external version used by later tasks; release profile `lto = "thin"`, `codegen-units = 4`, `strip = true`.

- [ ] **Step 1:** Write the workspace files. `rust-toolchain.toml` → `channel = "stable"`. `.gitignore` → `/target`. Licence texts are the standard MIT (copyright "Kestrel Terminal contributors") and Apache-2.0.
- [ ] **Step 2:** Write `README.md`: one-paragraph pitch ("Warp's way of working, at native-terminal speed, with nothing phoning home"), status "M1: classic terminal", build instructions (`cargo build --release`, needs VS C++ build tools + Windows 11 SDK), and this privacy promise verbatim: "No account, no telemetry, no update pings, no network access unless an AI plugin is turned on."
- [ ] **Step 3:** Write `scripts/check-no-network.ps1`. It runs `cargo tree --workspace -e normal --prefix none`, collects crate names, and exits 1, listing the offenders, if any name is in the deny list from Global Constraints. Otherwise it prints `privacy check: ok` and exits 0.
- [ ] **Step 4:** Verify the check fails: temporarily add `ureq = "2"` to `kestrel-app`. Run `powershell -File scripts/check-no-network.ps1`. Expected: exit 1, output names `ureq`. Remove `ureq`, run again. Expected: `privacy check: ok`.
- [ ] **Step 5:** Write `.github/workflows/ci.yml` on `windows-latest` with steps `cargo fmt --check`, `cargo clippy --workspace -- -D warnings`, `cargo test --workspace`, `powershell -File scripts/check-no-network.ps1`.
- [ ] **Step 6:** Run `cargo build --workspace`. Expected: builds with no warnings.
- [ ] **Step 7:** Commit: `chore: workspace, licences, README and privacy check`.

### Task 2: `kestrel-pty`, the PTY trait and ConPTY backend

**Files:**
- Create: `crates/kestrel-pty/src/lib.rs`, `src/conpty.rs`, `src/fake.rs` (behind feature `test-support`)
- Test: `crates/kestrel-pty/tests/conpty.rs`

**Interfaces:**
- Produces:
  ```rust
  #[derive(Clone, Copy, Debug, PartialEq, Eq)] pub struct GridSize { pub cols: u16, pub rows: u16 }
  #[derive(Clone, Debug, Default)] pub struct SpawnSpec { pub program: String, pub args: Vec<String>, pub cwd: Option<PathBuf>, pub env: Vec<(String, String)> }
  pub trait Pty: Send {
      fn take_reader(&mut self) -> io::Result<Box<dyn Read + Send>>;   // callable once
      fn take_writer(&mut self) -> io::Result<Box<dyn Write + Send>>;  // callable once
      fn resize(&self, size: GridSize) -> io::Result<()>;
      fn try_wait(&mut self) -> io::Result<Option<u32>>;               // exit code once exited
      fn kill(&mut self) -> io::Result<()>;
  }
  pub fn spawn_conpty(spec: &SpawnSpec, size: GridSize) -> io::Result<Box<dyn Pty>>;
  // test-support:
  pub struct FakePty; impl FakePty { pub fn new() -> (FakePty, FakePtyHandle) }
  pub struct FakePtyHandle { pub fn feed(&self, bytes: &[u8]); pub fn written(&self) -> Vec<u8>; pub fn exit(&self, code: u32); pub fn last_size(&self) -> Option<GridSize> }
  ```

- [ ] **Step 1: Write the failing tests** in `tests/conpty.rs`:
  - `spawn_echo_reaches_reader`: spawn `cmd.exe` with args `["/c", "echo kestrel-ok"]` at 80×24; read until EOF or 5 s; assert the output contains `kestrel-ok`.
  - `exit_code_is_reported`: spawn `cmd.exe /c exit 3`; poll `try_wait` for up to 5 s; assert `Some(3)`.
  - `resize_succeeds`: spawn `cmd.exe /k`, `resize(GridSize { cols: 100, rows: 30 })` is `Ok`, then `kill()`.
  - `missing_program_is_an_error`: `spawn_conpty` with program `definitely-not-a-real-exe-kestrel` returns `Err`, and the error message contains the program name.
- [ ] **Step 2:** Run `cargo test -p kestrel-pty`. Expected: FAIL (items not defined).
- [ ] **Step 3:** Implement `spawn_conpty` in `conpty.rs` on `portable_pty::native_pty_system()`. Wrap the error with the program name: `format!("could not start {program}: {e}")`. Implement `FakePty` with `std::sync::mpsc` channels behind the reader and writer.
- [ ] **Step 4:** Run `cargo test -p kestrel-pty`. Expected: PASS.
- [ ] **Step 5:** Commit: `feat(pty): Pty trait with ConPTY backend and fake for tests`.

### Task 3: `kestrel-config`, config file and keymap

**Files:**
- Create: `crates/kestrel-config/src/lib.rs`, `src/keymap.rs`, `src/paths.rs`
- Test: `crates/kestrel-config/tests/config.rs`

**Interfaces:**
- Produces:
  ```rust
  pub struct Config { pub default_profile: Option<String>, pub scrollback: usize, pub font: FontConfig, pub profiles: Vec<ProfileConfig>, pub keymap: Keymap }
  pub struct FontConfig { pub family: String, pub size: f32 }
  pub struct ProfileConfig { pub name: String, pub command: String, pub args: Vec<String>, pub cwd: Option<PathBuf> }
  #[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)] pub enum Action { NewTab, CloseTab, NextTab, PrevTab, OpenProfile(u8 /*1..=9*/), Copy, Paste, ScrollPageUp, ScrollPageDown, ScrollTop, ScrollBottom }
  pub struct Keymap; impl Keymap { pub fn lookup(&self, chord: &str) -> Option<Action> }   // chord like "ctrl+shift+t", lowercase, mods in order ctrl,alt,shift
  pub fn parse(text: &str) -> Result<Config, ConfigError>;     // ConfigError: Display includes line/column
  pub fn config_path() -> PathBuf;                             // %APPDATA%\kestrel\config.toml
  pub fn load_or_default(path: &Path) -> (Config, Option<ConfigError>); // writes a commented default file if missing
  pub const DEFAULT_CONFIG: &str;                              // the commented default file
  ```
  `Default for Config`: `scrollback = 10_000`, font `"Cascadia Mono"` at `14.0`, no custom profiles, and the default keymap below.
  Default keymap *(Claude's call, following Windows Terminal)*: `ctrl+shift+t` NewTab, `ctrl+shift+w` CloseTab, `ctrl+tab` NextTab, `ctrl+shift+tab` PrevTab, `ctrl+shift+1`…`9` OpenProfile(1…9), `ctrl+shift+c` Copy, `ctrl+shift+v` Paste, `shift+pageup` ScrollPageUp, `shift+pagedown` ScrollPageDown, `ctrl+shift+home` ScrollTop, `ctrl+shift+end` ScrollBottom. Ctrl+C / Ctrl+V are handled in the app (Task 9), not in the keymap. Action names in TOML are `tab.new`, `tab.close`, `tab.next`, `tab.prev`, `profile.open.N`, `copy`, `paste`, `scroll.page_up`, `scroll.page_down`, `scroll.top`, `scroll.bottom`. A `[keymap]` table in user config overrides single chords, and `"none"` unbinds.

- [ ] **Step 1: Write the failing tests:**
  - `empty_file_gives_defaults`: `parse("")` equals `Config::default()`; `scrollback == 10_000`, `font.family == "Cascadia Mono"`.
  - `default_config_text_parses`: `parse(DEFAULT_CONFIG)` is `Ok` and equals the default.
  - `profiles_and_overrides`: TOML with `default_profile = "Git Bash"`, one `[[profiles]]` (`name = "Py", command = "python.exe"`), and `[keymap] "ctrl+shift+t" = "none"`, `"alt+n" = "tab.new"`. Assert the profile is present, `lookup("ctrl+shift+t") == None`, `lookup("alt+n") == Some(Action::NewTab)`, and `lookup("ctrl+tab") == Some(Action::NextTab)` (other defaults kept).
  - `unknown_action_is_error`: `"[keymap]\n\"alt+x\" = \"tab.explode\""` gives `Err` whose message contains `tab.explode` and `line 2`.
  - `invalid_toml_is_error_with_position`: `"scrollback = ["` gives `Err` mentioning `line 1`.
  - `load_or_default_creates_missing_file` (temp dir): returns the default config and `None`, and the file now exists with `DEFAULT_CONFIG` contents.
  - `load_or_default_keeps_running_on_bad_file`: the file contains `"scrollback = ["`. Returns `(Config::default(), Some(err))`.
- [ ] **Step 2:** Run `cargo test -p kestrel-config`. Expected: FAIL.
- [ ] **Step 3:** Implement with `serde` + `toml` (raw structs with `#[serde(default)]`, then convert, validating actions). Use `dirs::config_dir()` for `%APPDATA%`.
- [ ] **Step 4:** Run `cargo test -p kestrel-config`. Expected: PASS.
- [ ] **Step 5:** Commit: `feat(config): TOML config, keymap and defaults`.

### Task 4: Profile auto-detection

**Files:**
- Create: `crates/kestrel-config/src/profiles.rs`
- Test: `crates/kestrel-config/tests/profiles.rs`

**Interfaces:**
- Consumes: `ProfileConfig`, `Config` (Task 3).
- Produces:
  ```rust
  pub trait Probe { fn exists(&self, path: &Path) -> bool; fn on_path(&self, exe: &str) -> Option<PathBuf>; fn wsl_list(&self) -> Option<Vec<u8>> /* raw `wsl.exe -l -q` stdout */; }
  pub struct SystemProbe;  // real implementation
  pub fn detect_profiles(probe: &dyn Probe) -> Vec<ProfileConfig>;
  pub fn resolve_profiles(config: &Config, detected: Vec<ProfileConfig>) -> Vec<ProfileConfig>; // config entries replace detected ones with the same name, else appended
  pub fn default_profile<'a>(config: &Config, profiles: &'a [ProfileConfig]) -> &'a ProfileConfig;  // config.default_profile if present, else first
  ```
  Detection order and exact values:
  1. `PowerShell`: `powershell.exe`, args `["-NoLogo"]` (always present on Windows).
  2. `PowerShell 7`: `pwsh.exe` on PATH, or `C:\Program Files\PowerShell\7\pwsh.exe`; args `["-NoLogo"]`.
  3. `Command Prompt`: `cmd.exe`.
  4. `Git Bash`: `C:\Program Files\Git\bin\bash.exe`; args `["--login", "-i"]`.
  5. One `WSL: <distro>` per distro: command `wsl.exe`, args `["-d", "<distro>"]`.

- [ ] **Step 1: Write the failing tests** using a `FakeProbe`:
  - `minimal_system`: nothing exists and `wsl_list` is `None`. Result is exactly `PowerShell`, `Command Prompt`, in that order.
  - `full_system`: pwsh on PATH, Git Bash exists, and `wsl_list` is UTF-16LE bytes with BOM for `"Ubuntu\r\nDebian\r\n"`. Assert names in order `PowerShell`, `PowerShell 7`, `Command Prompt`, `Git Bash`, `WSL: Ubuntu`, `WSL: Debian`, and the Ubuntu args are `["-d", "Ubuntu"]`.
  - `wsl_output_with_nuls_and_blank_lines`: the UTF-16LE list includes an empty line. No empty distro is produced.
  - `config_overrides_detected`: config has a profile `Git Bash` with different args, plus `Py`. Resolved list has `Git Bash` in its detected position with the config args, and `Py` last.
  - `default_profile_falls_back_to_first`: `default_profile = "Nope"` returns `PowerShell`.
- [ ] **Step 2:** Run `cargo test -p kestrel-config --test profiles`. Expected: FAIL.
- [ ] **Step 3:** Implement. `SystemProbe::wsl_list` runs `wsl.exe -l -q` with a 2 s timeout and returns `None` on any failure. Decode UTF-16LE, strip the BOM and NULs.
- [ ] **Step 4:** Run the test. Expected: PASS.
- [ ] **Step 5:** Commit: `feat(config): detect PowerShell, pwsh, cmd, Git Bash and WSL profiles`.

### Task 5: `kestrel-term` session core

**Files:**
- Create: `crates/kestrel-term/src/lib.rs`, `src/session.rs`
- Test: `crates/kestrel-term/tests/session.rs` (dev-dependency `kestrel-pty` with `test-support`)

**Interfaces:**
- Consumes: `Pty`, `GridSize`, `FakePty` (Task 2).
- Produces:
  ```rust
  #[derive(Clone, Debug, PartialEq)] pub enum SessionEvent { Changed, Title(String), Bell, Exited(Option<u32>) }
  pub struct Session;
  impl Session {
      pub fn new(pty: Box<dyn Pty>, size: GridSize, scrollback: usize) -> io::Result<(Session, async_channel::Receiver<SessionEvent>)>;
      pub fn write(&self, bytes: &[u8]);
      pub fn resize(&self, size: GridSize);
      pub fn size(&self) -> GridSize;
      pub fn plain_lines(&self) -> Vec<String>;   // visible screen, trailing spaces trimmed (tests + debugging)
  }
  ```
  Rules: one `async_channel::bounded(64)` carries all events. `Changed` is coalesced through an `AtomicBool` "pending" flag: the reader sends `Changed` only when it flips the flag from false to true, and `snapshot()`/`plain_lines()` reset it. So at most one `Changed` is ever queued, however much output arrives. `Title`, `Bell` and `Exited` are never dropped: blocking send from the reader thread. `Event::PtyWrite` replies go to the writer. `Exited` is sent once, after the reader hits EOF, with `pty.try_wait()`. Re-export `GridSize` from `kestrel-term` so the app needn't depend on `kestrel-pty` for it.

- [ ] **Step 1: Write the failing tests** (FakePty, 80×24):
  - `text_appears_on_screen`: feed `b"hello\r\nworld"`; wait for `Changed`; `plain_lines()[0] == "hello"`, `[1] == "world"`.
  - `cursor_position_query_is_answered`: feed `b"\x1b[6n"`; within 1 s, `handle.written()` contains `b"\x1b[1;1R"`.
  - `title_event`: feed `b"\x1b]0;my title\x07"`; receive `SessionEvent::Title("my title".into())`.
  - `exit_event`: `handle.exit(0)`; receive `SessionEvent::Exited(Some(0))`.
  - `resize_reaches_pty`: `session.resize(GridSize{cols:100,rows:30})`; `handle.last_size() == Some(GridSize{cols:100,rows:30})` and `session.size()` matches.
  - `flood_does_not_block` (Review Focus 2): feed 100 000 lines of 60 chars from a thread without reading events. The feeding thread finishes within 10 s, and the last line is on screen.
- [ ] **Step 2:** Run `cargo test -p kestrel-term --test session`. Expected: FAIL.
- [ ] **Step 3:** Implement, following the spike's `Terminal::spawn` thread layout (spike `term-core/src/lib.rs`), with `Term` behind `Arc<Mutex<_>>`.
- [ ] **Step 4:** Run the test. Expected: PASS.
- [ ] **Step 5:** Commit: `feat(term): session with reader/writer threads and events`.

### Task 6: Coloured snapshot, palette and scrollback

**Files:**
- Create: `crates/kestrel-term/src/snapshot.rs`, `src/palette.rs`
- Modify: `crates/kestrel-term/src/session.rs` (add methods below)
- Test: `crates/kestrel-term/tests/snapshot.rs`

**Interfaces:**
- Consumes: `Session` (Task 5).
- Produces:
  ```rust
  #[derive(Clone, Copy, Debug, PartialEq, Eq)] pub struct Rgb(pub u8, pub u8, pub u8);
  pub struct Palette { pub ansi: [Rgb; 16], pub foreground: Rgb, pub background: Rgb, pub cursor: Rgb, pub selection_bg: Rgb }
  impl Palette { pub fn campbell() -> Palette; pub fn indexed(&self, i: u8) -> Rgb; }  // 16..=231 cube, 232..=255 greys (xterm formula)
  #[derive(Clone, Debug, PartialEq)] pub struct Run { pub text: String, pub start_col: usize, pub cols: usize, pub fg: Rgb, pub bg: Rgb, pub bold: bool, pub italic: bool, pub underline: bool, pub strike: bool, pub selected: bool }
  pub struct Row { pub runs: Vec<Run> }
  pub struct Cursor { pub line: usize, pub col: usize, pub visible: bool }
  pub struct Snapshot { pub rows: Vec<Row>, pub cursor: Cursor, pub display_offset: usize, pub has_selection: bool }
  pub enum ScrollCmd { Lines(i32), PageUp, PageDown, Top, Bottom }
  impl Session { pub fn snapshot(&self, palette: &Palette) -> Snapshot; pub fn scroll(&self, cmd: ScrollCmd); }
  ```
  Default palette *(Claude's call: Windows Terminal "Campbell", so it looks familiar on Windows)*: black `#0C0C0C`, red `#C50F1F`, green `#13A10E`, yellow `#C19C00`, blue `#0037DA`, magenta `#881798`, cyan `#3A96DD`, white `#CCCCCC`, bright black `#767676`, bright red `#E74856`, bright green `#16C60C`, bright yellow `#F9F1A5`, bright blue `#3B78FF`, bright magenta `#B4009E`, bright cyan `#61D6D6`, bright white `#F2F2F2`; foreground `#CCCCCC`, background `#0C0C0C`, cursor `#FFFFFF`, selection background `#264F78`.
  Run rules: adjacent cells merge into one run while every style field is equal. Inverse swaps fg/bg. Dim multiplies fg by 0.66. Hidden sets fg = bg. Wide-char spacer cells are skipped, and the wide cell has `cols` 2. OSC colour overrides from `term.colors()` win over the palette.

- [ ] **Step 1: Write the failing tests** (FakePty-backed Session, 20×5):
  - `plain_line_is_one_run`: feed `"abc"`. Row 0 has 1 run: text `"abc"`, cols 3, fg `#CCCCCC`, bg `#0C0C0C`.
  - `sgr_red_splits_runs`: feed `"a\x1b[31mb\x1b[0mc"`. Runs `a`, `b` (fg `#C50F1F`), `c`.
  - `indexed_and_truecolor`: `"\x1b[38;5;196mX\x1b[38;2;1;2;3mY"`. X fg `Rgb(255,0,0)`, Y fg `Rgb(1,2,3)`. Also `Palette::campbell().indexed(232) == Rgb(8,8,8)`.
  - `inverse_swaps`: `"\x1b[7mZ"`. fg `#0C0C0C`, bg `#CCCCCC`.
  - `wide_chars_take_two_cells` (Review Focus 3): feed `"漢字ab"`. Runs cover start_cols 0, 2, 4, and `"a"` is at `start_col == 4`.
  - `scrollback_and_offset`: feed 30 numbered lines into 5 rows, then `scroll(ScrollCmd::PageUp)`. `display_offset > 0`, and row 0 shows an earlier line than before. `scroll(ScrollCmd::Bottom)` sets `display_offset == 0`.
  - `scrollback_limit`: session with `scrollback = 10`. After 100 lines, `scroll(Top)` gives `display_offset <= 10`.
- [ ] **Step 2:** Run `cargo test -p kestrel-term --test snapshot`. Expected: FAIL.
- [ ] **Step 3:** Implement from `term.renderable_content()` (it already applies `display_offset` and the selection range).
- [ ] **Step 4:** Run the test. Expected: PASS.
- [ ] **Step 5:** Commit: `feat(term): coloured snapshot, Campbell palette and scrollback`.

### Task 7: Keyboard and paste encoding

**Files:**
- Create: `crates/kestrel-term/src/input.rs`
- Test: `crates/kestrel-term/tests/input.rs`

**Interfaces:**
- Produces:
  ```rust
  #[derive(Clone, Copy, Debug, Default, PartialEq, Eq)] pub struct Mods { pub ctrl: bool, pub alt: bool, pub shift: bool }
  #[derive(Clone, Debug, PartialEq, Eq)] pub enum Key { Char(char), Enter, Backspace, Tab, Escape, Up, Down, Left, Right, Home, End, PageUp, PageDown, Insert, Delete, F(u8) }
  pub struct InputMode { pub app_cursor: bool }
  pub fn encode_key(key: &Key, mods: Mods, mode: InputMode) -> Option<Vec<u8>>;
  pub fn encode_text(text: &str) -> Vec<u8>;                 // IME / composed text, UTF-8
  pub fn encode_paste(text: &str, bracketed: bool) -> Vec<u8>;
  impl Session { pub fn input_mode(&self) -> InputMode; pub fn bracketed_paste(&self) -> bool; }
  ```

- [ ] **Step 1: Write the failing table test** `key_table`. Each row is `(key, mods, app_cursor) → bytes`:
  `Enter → \r`; `Backspace → \x7f`; `ctrl+Backspace → \x08`; `Tab → \t`; `shift+Tab → \x1b[Z`; `Escape → \x1b`; `Char('c')+ctrl → \x03`; `Char('[')+ctrl → \x1b`; `Char(' ')+ctrl → \x00`; `Char('x')+alt → \x1bx`; `Up → \x1b[A`; `Up` app_cursor `→ \x1bOA`; `ctrl+Left → \x1b[1;5D`; `shift+Right → \x1b[1;2C`; `Home → \x1b[H`; `End → \x1b[F`; `PageUp → \x1b[5~`; `Delete → \x1b[3~`; `Insert → \x1b[2~`; `F(1) → \x1bOP`; `F(5) → \x1b[15~`; `F(12) → \x1b[24~`; `Char('a')` with no mods → `None` (plain text arrives via `encode_text`).
- [ ] **Step 2: Write** `text_is_utf8` (Review Focus 3): `encode_text("你好") == "你好".as_bytes()`.
- [ ] **Step 3: Write the paste tests** (Review Focus 4):
  - `paste_crlf_normalised`: `encode_paste("a\r\nb\nc", false) == b"a\rb\rc"`.
  - `paste_bracketed_wraps`: `encode_paste("x", true) == b"\x1b[200~x\x1b[201~"`.
  - `paste_cannot_end_bracket_early`: `encode_paste("a\x1b[201~rm -rf /", true)` contains exactly one `\x1b[201~`, at the end.
- [ ] **Step 4:** Run `cargo test -p kestrel-term --test input`. Expected: FAIL.
- [ ] **Step 5:** Implement. Modifier parameter = 1 + shift·1 + alt·2 + ctrl·4. `InputMode` reads `TermMode::APP_CURSOR`, and `bracketed_paste` reads `TermMode::BRACKETED_PASTE`.
- [ ] **Step 6:** Run the test. Expected: PASS.
- [ ] **Step 7:** Commit: `feat(term): key, text and paste encoding`.

### Task 8: Selection, plus geometry helpers

**Files:**
- Modify: `crates/kestrel-term/src/session.rs`
- Create: `crates/kestrel-term/src/geometry.rs`
- Test: `crates/kestrel-term/tests/selection.rs`, `crates/kestrel-term/tests/geometry.rs`

**Interfaces:**
- Produces:
  ```rust
  #[derive(Clone, Copy, Debug, PartialEq, Eq)] pub enum SelectKind { Simple, Word, Line }
  #[derive(Clone, Copy, Debug, PartialEq, Eq)] pub struct CellPoint { pub line: usize /* viewport row */, pub col: usize, pub right_half: bool }
  impl Session {
      pub fn select_start(&self, at: CellPoint, kind: SelectKind);
      pub fn select_update(&self, at: CellPoint);
      pub fn selection_text(&self) -> Option<String>;
      pub fn clear_selection(&self);
  }
  #[derive(Clone, Copy, Debug, PartialEq)] pub struct CellMetrics { pub width: f32, pub height: f32 }
  pub fn grid_size_for(viewport_w: f32, viewport_h: f32, padding: f32, m: CellMetrics) -> GridSize; // min 2 cols × 1 row
  pub fn cell_at(x: f32, y: f32, padding: f32, m: CellMetrics, size: GridSize) -> CellPoint;      // clamped into the grid
  ```
  Selection points are viewport rows. Convert to grid lines with `Line(row as i32 - display_offset as i32)` so a selection survives scrolling.

- [ ] **Step 1: Write the failing tests:**
  - `simple_selection_text`: screen `"hello world"`; select (0,0)→(0,4, right_half) gives `"hello"`.
  - `word_selection`: `select_start((0,7), Word)` gives `"world"`.
  - `line_selection_spans_rows`: two lines, Line selection from row 0 to row 1 gives `"line1\nline2"`.
  - `selection_marks_snapshot`: after selecting, `snapshot().has_selection` is true, and the selected run has `selected == true`.
  - `clear_selection_clears`: `selection_text() == None`.
  - `zero_viewport_is_clamped` (Review Focus 2): `grid_size_for(0.0, 0.0, 8.0, m) == GridSize{cols:2, rows:1}`.
  - `grid_size_normal`: `grid_size_for(1000.0, 640.0, 8.0, CellMetrics{width:8.0,height:18.0}) == GridSize{cols:123, rows:34}`.
  - `cell_at_clamps`: negative x/y give (0,0); a point past the right edge gives `col == cols-1`; x in the right half of a cell gives `right_half == true`.
- [ ] **Step 2:** Run `cargo test -p kestrel-term`. Expected: the new tests FAIL.
- [ ] **Step 3:** Implement with `alacritty_terminal::selection::{Selection, SelectionType}` and `Term::selection_to_string`.
- [ ] **Step 4:** Run `cargo test -p kestrel-term`. Expected: PASS.
- [ ] **Step 5:** Commit: `feat(term): selection and viewport geometry`.

### Task 9: GPUI terminal view (single tab)

**Files:**
- Create: `crates/kestrel-app/src/main.rs`, `src/terminal_view.rs`, `src/keys.rs`, `src/metrics.rs`
- Test: `crates/kestrel-app/tests/keys.rs`

**Interfaces:**
- Consumes: `Session`, `Snapshot`, `Palette`, `encode_*`, `grid_size_for`, `cell_at`, `select_*` (Tasks 5–8); `Config`, `Keymap`, `Action` (Task 3).
- Produces:
  ```rust
  pub fn chord_string(k: &gpui::Keystroke) -> String;                         // "ctrl+shift+t" format of Task 3
  pub fn to_term_key(k: &gpui::Keystroke) -> Option<(kestrel_term::Key, kestrel_term::Mods)>;
  pub enum CtrlC { Copy, Interrupt }  pub fn ctrl_c_behaviour(has_selection: bool) -> CtrlC;
  pub struct TerminalView;  // gpui view: owns Session + its event task; emits TerminalViewEvent { TitleChanged(String), Exited(Option<u32>) }
  impl TerminalView { pub fn new(session: Session, events: Receiver<SessionEvent>, config: &Config, cx: &mut Context<Self>) -> Self; pub fn apply_config(&mut self, config: &Config, cx: &mut Context<Self>); pub fn run_action(&mut self, a: Action, window: &mut Window, cx: &mut Context<Self>) -> bool; }
  // metrics.rs: env-gated timing used by the benchmark
  pub fn mark_start(); pub fn metric(name: &str); // appends "name=ms" to $KESTREL_METRICS if set; no-op otherwise
  ```
  Behaviour:
  - Each snapshot row renders as one `StyledText::new(text).with_runs(runs)`. Each `Run` maps to a `gpui::TextRun` with `background_color`. The cursor is a filled block in `Palette.cursor` drawn over its cell.
  - Cell metrics come from `window.text_system()`: `resolve_font` + `ch_advance` for the width, and line height = `round(font.size * 1.3)`. If the configured family doesn't resolve, use `"Consolas"`.
  - On every render, compute `grid_size_for(viewport, padding 8.0)` and call `session.resize` only when the size changed.
  - Keys go through the keymap first (`chord_string` → `Action`). Ctrl+C copies the selection and clears it, or sends `\x03` when nothing is selected (spec §5.6). Ctrl+V pastes. Otherwise `to_term_key` → `encode_key`, and typed or IME text → `encode_text`. Any key sent to the PTY scrolls to bottom and clears the selection.
  - Mouse: left-down starts a Simple selection (double-click Word, triple-click Line), drag updates it, mouse wheel → `ScrollCmd::Lines(±3)`.
  - Redraw only on `SessionEvent::Changed`, via `cx.notify()` from an async task awaiting the receiver (the spike's pattern). Never poll.
  - Window title: "Kestrel Terminal". Call `metric("first_frame_ms")` on the first render.
  - The keyboard focuses the view on open.

- [ ] **Step 1: Write the failing tests** in `tests/keys.rs` (build `gpui::Keystroke` values directly):
  - `chord_format`: ctrl+shift+"t" gives `"ctrl+shift+t"`; alt+"n" gives `"alt+n"`.
  - `named_keys_map`: key `"enter"` gives `Key::Enter`, `"pageup"` gives `Key::PageUp`, `"f5"` gives `Key::F(5)`, and ctrl+`"left"` gives `(Key::Left, Mods{ctrl:true,..})`.
  - `ctrl_c_rule`: `ctrl_c_behaviour(true) == CtrlC::Copy`; `ctrl_c_behaviour(false) == CtrlC::Interrupt`.
- [ ] **Step 2:** Run `cargo test -p kestrel-app`. Expected: FAIL.
- [ ] **Step 3:** Implement `keys.rs`, `metrics.rs`, `terminal_view.rs`, and a `main.rs` that opens one window with one `TerminalView` on the default profile.
- [ ] **Step 4:** Run `cargo test -p kestrel-app`. Expected: PASS.
- [ ] **Step 5: Manual check**, with `cargo run --release -p kestrel-app`:
  1. Prompt shows. `Get-ChildItem` output is coloured.
  2. `vim` or `less` works, including arrow keys.
  3. Select text with the mouse, Ctrl+C copies it, and it pastes into Notepad.
  4. Ctrl+C with no selection interrupts `ping -t localhost`.
  5. Paste a multi-line block. Each line runs once.
  6. Type Chinese with the Windows IME. It shows correctly.
  7. Resize the window, minimise and restore. No panic, and the text reflows.
  8. Scroll back with the mouse wheel and Shift+PageUp.
- [ ] **Step 6:** Commit: `feat(app): GPUI terminal view with colours, selection, clipboard and scrolling`.

### Task 10: Tabs and profiles

**Files:**
- Create: `crates/kestrel-app/src/workspace.rs`, `src/tab_bar.rs`, `src/tabs.rs`
- Modify: `crates/kestrel-app/src/main.rs`
- Test: `crates/kestrel-app/tests/tabs.rs`

**Interfaces:**
- Consumes: `TerminalView` (Task 9); `resolve_profiles`, `default_profile`, `detect_profiles` (Task 4); `spawn_conpty` (Task 2).
- Produces:
  ```rust
  // tabs.rs: pure model, no GPUI
  pub struct Tabs<T> { /* items + active index */ }
  impl<T> Tabs<T> { pub fn new() -> Self; pub fn push(&mut self, t: T) -> usize /* becomes active */; pub fn close(&mut self, i: usize) -> Option<T>; pub fn active(&self) -> Option<usize>; pub fn set_active(&mut self, i: usize); pub fn next(&mut self); pub fn prev(&mut self); pub fn len(&self) -> usize; pub fn get(&self, i: usize) -> Option<&T>; }
  pub enum TabContent { Terminal(Entity<TerminalView>), Error { profile: String, message: String } }
  pub struct Workspace;  // root gpui view: tab bar + active tab, routes Actions
  ```
  Rules:
  - Closing the active tab activates the tab to its right, or the left one if it was last. Closing the last tab quits the app.
  - A spawn failure opens an Error tab that shows `Could not start <program>: <error>` (Review Focus 1).
  - Shell exit: code 0 closes the tab. A non-zero or unknown code keeps the tab and appends `[process exited with code N]` in grey *(Claude's call, like Windows Terminal's "graceful" close)*.
  - The tab title is the shell's OSC title, else the profile name, truncated to 24 chars with `…`.
  - The tab bar has the tabs, plus a `+` button that opens the default profile and a `▾` dropdown listing profiles.
  - `ctrl+shift+N` opens profile N.

- [ ] **Step 1: Write the failing tests** for `Tabs<T>`:
  - `push_activates`: push a, b. `active() == Some(1)`.
  - `close_active_moves_right`: [a, b, c], active 1. `close(1)` makes c active.
  - `close_last_moves_left`: [a, b], active 1. `close(1)` makes a active.
  - `close_only_tab_empties`: `len() == 0`, `active() == None`.
  - `next_prev_wrap`: next from the last tab goes to 0, prev from 0 goes to the last.
  - `title_truncation`: `tab_title("a very long powershell title here", "PowerShell")` is 24 chars ending with `…`; `tab_title("", "PowerShell") == "PowerShell"` (put `pub fn tab_title(osc: &str, profile: &str) -> String` in `tabs.rs`).
- [ ] **Step 2:** Run `cargo test -p kestrel-app --test tabs`. Expected: FAIL.
- [ ] **Step 3:** Implement `tabs.rs`, then `Workspace` and `tab_bar.rs` on top of it.
- [ ] **Step 4:** Run `cargo test -p kestrel-app`. Expected: PASS.
- [ ] **Step 5: Manual check:**
  1. Ctrl+Shift+T opens a tab. Ctrl+Tab and Ctrl+Shift+Tab cycle tabs.
  2. The `▾` menu lists PowerShell, PowerShell 7 (if installed), Command Prompt, Git Bash, and WSL distros. Each one opens.
  3. A custom profile with command `nope.exe` shows the error tab and the app keeps running.
  4. `exit` in a tab closes it. `cmd /c exit 2` keeps the tab with the exit-code line.
  5. Closing the last tab quits the app.
- [ ] **Step 6:** Commit: `feat(app): tabs, profile menu and error tabs`.

### Task 11: Config loading and live reload

**Files:**
- Create: `crates/kestrel-app/src/config_watch.rs`, `src/banner.rs`
- Modify: `crates/kestrel-app/src/main.rs`, `src/workspace.rs`
- Test: `crates/kestrel-app/tests/config_reload.rs`

**Interfaces:**
- Consumes: `config_path`, `load_or_default`, `parse` (Task 3); `TerminalView::apply_config` (Task 9).
- Produces:
  ```rust
  pub enum Reload { Applied(Config), Rejected { keep: Config, error: String } }
  pub fn reload(current: &Config, new_text: &str) -> Reload;
  pub fn watch(path: PathBuf) -> async_channel::Receiver<()>;  // notify-based, debounced 200 ms, never polls
  ```
  - At startup: `load_or_default(config_path())`. If that returns an error, show it in a banner at the top of the window: red background, dismissible, text `Config error: <message> — using defaults`.
  - On file change: `reload`. Applied → push the font and keymap to every `TerminalView` and the profile list to the tab bar. Rejected → keep the old config and show the banner with `— keeping previous config`. Changing scrollback only affects new tabs.

- [ ] **Step 1: Write the failing tests:**
  - `valid_reload_applies`: current default; new text `"[font]\nsize = 16.0"` gives `Applied` with `font.size == 16.0`.
  - `invalid_reload_keeps_old` (Review Focus 5): current has font size 16. New text `"[font]\nsize = \"big\""` gives `Rejected`, `keep.font.size == 16.0`, and the error mentions `size`.
- [ ] **Step 2:** Run `cargo test -p kestrel-app --test config_reload`. Expected: FAIL.
- [ ] **Step 3:** Implement `reload`, `watch` (`notify` crate, recommended watcher on the parent directory, filtered to the file name) and the banner.
- [ ] **Step 4:** Run the test. Expected: PASS.
- [ ] **Step 5: Manual check:**
  1. Delete `%APPDATA%\kestrel\config.toml` and start the app. The file is recreated.
  2. Set `size = 18.0` and save. The text grows without a restart.
  3. Type broken TOML and save. The banner appears and the app keeps working.
  4. Fix it and save. The banner goes away.
- [ ] **Step 6:** Commit: `feat(app): config file with live reload and error banner`.

### Task 12: Benchmark script, budgets check and GPUI idle-CPU investigation

**Files:**
- Create: `scripts/bench.ps1`, `docs/perf/README.md`, `docs/perf/2026-12-m1.md`
- Modify: `crates/kestrel-app/src/main.rs` (env hooks only)

**Interfaces:**
- Consumes: `metrics::metric` (Task 9).
- Produces: `scripts/bench.ps1 [-Runs 3] [-Exe path]`, which writes `docs/perf/results-<date>.csv` and prints a pass/fail line per budget.
  Env hooks, inactive unless set: `KESTREL_METRICS=<file>` (timings) and `KESTREL_BENCH_FILE=<file>`. When the bench file variable is set, the first tab runs `cmd /c type "<file>"` once the prompt appears, then logs `bench_done_ms` when `BENCH_DONE` shows on screen. Same approach as the spike's `term-core`.

- [ ] **Step 1:** Port the spike's `C:\projects\term-spike\measure.ps1` to `scripts/bench.ps1`. Measure first frame, idle CPU % over 10 s, idle working set and private bytes, and the 50k-line dump time with its CPU ms and peak memory. Kill only the launched process tree (`taskkill /T /F /PID`). Generate the 50k-line file into `%TEMP%` (`line N the quick brown fox jumps over the lazy dog 0123456789`).
- [ ] **Step 2:** Add budget checks: first frame ≤ 200 ms, idle working set ≤ 60 MB, idle CPU ≤ 0.5 % of one core. Print `PASS`/`FAIL` for each.
- [ ] **Step 3:** Run `powershell -File scripts/bench.ps1 -Runs 3` against a release build. Expected: a results table and a CSV. Record the numbers in `docs/perf/2026-12-m1.md`.
- [ ] **Step 4: R1 investigation.** With the app idle, find which threads use CPU, the way the spike did by sampling per-thread CPU time. Then try, in order:
  1. Check whether GPUI is requesting frames while idle (an animation frame or cursor-blink equivalent).
  2. Check whether the time comes from the DirectX/DirectComposition vsync thread.
  3. Search GPUI's Windows platform code for a timer or polling loop.
  Write the findings, and any fix or upstream issue link, into `docs/perf/2026-12-m1.md`. If a fix is possible in our code or a GPUI setting, apply it and re-run Step 3. If not, the idle-CPU budget stays FAIL with a link to the write-up. M1 can still finish.
- [ ] **Step 5:** Write `docs/perf/README.md` explaining how to run the benchmark, that results are committed before each release, and that hosted CI numbers are only a rough signal (spec §7).
- [ ] **Step 6:** Commit: `perf: benchmark script, M1 results and GPUI idle-CPU findings`.

---

## Not in M1 (next plans)
- **M2:** shell hooks (OSC 133/7, wrapping the user's prompt after their profile), blocks, editor/raw mode switching.
- **M3:** input editor, completions, status footer (cwd, git, exit code), command palette.
- **Tiers 2–4:** see the spec §6.
