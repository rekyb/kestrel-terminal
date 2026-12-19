# Kestrel Terminal

Warp's way of working, at native-terminal speed, with nothing phoning home.

Kestrel is a terminal for Windows, written in Rust. It aims to feel like Windows Terminal
with Warp's workflow: a real input editor at the bottom, command output grouped into blocks,
a status footer and keyboard-first navigation. It leaves out the account, cloud and built-in
AI layers that make other terminals heavy.

**Status:** early development. Nothing is usable yet. The first milestone (M1) is a classic
terminal: one window, tabs, PowerShell / cmd / Git Bash / WSL sessions, colours, scrollback,
selection and copy/paste, and a plain-text config file.

## Goals

- **Fast.** Opens in under 200 ms, types without lag, idles at close to 0 % CPU and under
  60 MB of memory on a mid-range laptop. Budgets are measured by a benchmark script and the
  results are committed, not just claimed.
- **Warp-style workflow.** Command blocks, an input editor, a status footer and a command palette.
- **A workspace around the terminal.** Folder tree, read-only file viewer and git diff review.
- **The shells you already use.** PowerShell 5.1, PowerShell 7, cmd, Git Bash and WSL,
  detected automatically.
- **Plain configuration.** One TOML file in `%APPDATA%\kestrel\config.toml`, reloaded when saved.

## Privacy

No account, no telemetry, no update pings, no network access unless an AI plugin is turned on.

CI enforces this: the default build fails if its dependency tree contains a networking crate
(`scripts/check-no-network.ps1`). Any AI support will live in a separate, opt-in cargo feature
and is never loaded unless you turn it on.

## Roadmap

1. **Daily-usable terminal**
   - M1: window, ConPTY sessions, colours, scrollback, selection, tabs, profiles, config.
   - M2: shell integration (OSC 133 / OSC 7), command blocks, automatic switching between
     the editor and raw keyboard input.
   - M3: input editor, completions, status footer, keymap and command palette.
2. Folder tree and file viewer.
3. Code review panel and themes (VS Code-style theme files).
4. Optional AI plugin, off by default.

The full design is in [`docs/superpowers/specs/2026-12-18-kestrel-design.md`](docs/superpowers/specs/2026-12-18-kestrel-design.md).

## Building

Requirements:

- Windows 11
- Rust stable (installed automatically from `rust-toolchain.toml` by rustup)
- Visual Studio C++ build tools and the Windows 11 SDK

```
cargo build --release
```

The binary is `target\release\kestrel.exe`.

Checks run by CI:

```
cargo fmt --check
cargo clippy --workspace -- -D warnings
cargo test --workspace
powershell -File scripts/check-no-network.ps1
```

## Built on

- [GPUI](https://github.com/zed-industries/zed/tree/main/crates/gpui), Zed's UI framework
- [alacritty_terminal](https://github.com/alacritty/alacritty) for terminal emulation
- [portable-pty](https://github.com/wezterm/wezterm/tree/main/pty) for ConPTY sessions

## License

Dual-licensed under either of

- MIT license ([`LICENSE-MIT`](LICENSE-MIT))
- Apache License, Version 2.0 ([`LICENSE-APACHE`](LICENSE-APACHE))

at your option. Unless you state otherwise, any contribution you submit for inclusion in this
project is dual-licensed as above, without any additional terms or conditions.
